/// A reading aid attached to the paragraph it explains.
public struct NoteVisual: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case comparison, timeline, relationship
    }

    public struct Item: Codable, Equatable, Sendable {
        public let label: String
        public let detail: String
        /// How this item leads to the next item, or how the chain feeds back.
        public let connection: String?

        public init(label: String, detail: String, connection: String? = nil) {
            self.label = label
            self.detail = detail
            self.connection = connection
        }
    }

    public let kind: Kind
    public let title: String
    public let items: [Item]

    public init(kind: Kind, title: String, items: [Item]) {
        self.kind = kind
        self.title = title
        self.items = items
    }
}
