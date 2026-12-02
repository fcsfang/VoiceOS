import Foundation

/// Publishes complete strings from blocks[].paragraphs[].text while the JSON
/// response is still open. The final response is decoded separately for saving.
actor NoteDraftStream {
    private let onDraft: @Sendable ([String]) async -> Void
    private var paragraphs: [String] = []
    private var depth = 0
    private var insideBlocks = false
    private var insideParagraphs = false
    private var token: [UInt8]?
    private var escaped = false
    private var previousString: String?
    private var key: String?

    init(_ onDraft: @escaping @Sendable ([String]) async -> Void) { self.onDraft = onDraft }

    func receive(_ delta: String) async {
        let originalCount = paragraphs.count
        for byte in delta.utf8 {
            if token != nil {
                token?.append(byte)
                if escaped {
                    escaped = false
                } else if byte == 92 {
                    escaped = true
                } else if byte == 34 {
                    finishString()
                }
                continue
            }
            switch byte {
            case 34:
                token = [34]
            case 58:
                key = previousString
                previousString = nil
            case 91:
                if depth == 1 && key == "blocks" { insideBlocks = true }
                if insideBlocks && depth == 3 && key == "paragraphs" { insideParagraphs = true }
                depth += 1
                key = nil
            case 93:
                if depth == 4 { insideParagraphs = false }
                if depth == 2 { insideBlocks = false }
                depth -= 1
                key = nil
            case 123:
                depth += 1
                key = nil
            case 125:
                depth -= 1
                key = nil
            case 44:
                key = nil
                previousString = nil
            default:
                break
            }
        }
        if paragraphs.count != originalCount { await onDraft(paragraphs) }
    }

    private func finishString() {
        defer { token = nil; key = nil }
        guard let token, let value = try? JSONDecoder().decode(String.self, from: Data(token)) else { return }
        previousString = value
        if insideParagraphs && depth == 5 && key == "text" &&
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            paragraphs.append(value)
        }
    }
}
