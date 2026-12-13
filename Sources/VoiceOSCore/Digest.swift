import Foundation
import CryptoKit

/// Hex-encoded SHA-256 is the one digest format used for identities,
/// fingerprints and receipts across the app, tools and asset checks.
public enum Digest {
    public static func sha256(_ data: Data) -> String {
        hex(of: SHA256.hash(data: data))
    }

    public static func sha256(file url: URL) throws -> (bytes: Int64, hash: String) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hasher = SHA256()
        var bytes: Int64 = 0
        // FileHandle can autorelease its read buffers. Drain them per chunk,
        // including when file verification runs on a long-lived dispatch worker.
        while try autoreleasepool(invoking: {
            guard let chunk = try file.read(upToCount: 1_048_576), !chunk.isEmpty else { return false }
            hasher.update(data: chunk)
            bytes += Int64(chunk.count)
            return true
        }) {}
        return (bytes, hex(of: hasher.finalize()))
    }

    public static func hex<S: Sequence>(of bytes: S) -> String where S.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }
}
