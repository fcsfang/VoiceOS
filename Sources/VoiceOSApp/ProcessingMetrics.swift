import Foundation
import Darwin

/// A bounded local file per library. Random operation IDs pair starts with ends,
/// never with a source, user or model prompt. Diagnostics cannot fail processing.
enum ProcessingMetrics {
    private static let writer = DispatchQueue(label: "VoiceOS.local.metrics", qos: .utility)

    static func record(_ root: URL?, _ stage: String, _ status: String,
                       id: UUID = UUID(), since: ContinuousClock.Instant? = nil) {
        guard let root else { return }
        let interval = since?.duration(to: .now).components
        let timestamp = Date().timeIntervalSince1970
        let build = Bundle.main.infoDictionary?["VoiceOSRevision"] as? String ?? "dev"
        writer.async {
            let file = root.appendingPathComponent("processing-metrics.jsonl")
            var event: [String: Any] = ["stage": stage, "status": status, "id": id.uuidString,
                                        "at": timestamp, "build": build]
            if let interval {
                event["ms"] = Double(interval.seconds) * 1000 + Double(interval.attoseconds) / 1e15
            }
            do {
                var line = try JSONSerialization.data(withJSONObject: event)
                line.append(10)
                let fd = open(file.path, O_APPEND | O_CREAT | O_WRONLY | O_NOFOLLOW | O_NONBLOCK, 0o600)
                guard fd >= 0 else { return }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
                defer { try? handle.close() }
                var info = stat()
                guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else { return }
                if info.st_size >= 2_097_152 {
                    let previous = root.appendingPathComponent("processing-metrics.previous.jsonl")
                    guard rename(file.path, previous.path) == 0 else { return }
                    let next = open(file.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
                    guard next >= 0 else { return }
                    let output = FileHandle(fileDescriptor: next, closeOnDealloc: true)
                    try output.write(contentsOf: line)
                    try output.close()
                } else {
                    try handle.write(contentsOf: line)
                }
            } catch {
                // Best effort. Never copy a potentially sensitive error description into the event.
            }
        }
    }
}
