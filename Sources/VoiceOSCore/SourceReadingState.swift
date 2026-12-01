import Foundation

public enum SourceReadingState: String, CaseIterable, Codable, Sendable {
    case unread, reading, read
}

extension VoiceOSStore {
    public func sourceReadingStates() throws -> [String: SourceReadingState] {
        var states: [String: SourceReadingState] = [:]
        for row in try db.query("SELECT source_id,state FROM source_reading_states") {
            guard let sourceID = row["source_id"], let state = row["state"].flatMap(SourceReadingState.init(rawValue:)) else { continue }
            states[sourceID] = state
        }
        return states
    }

    public func setSourceReadingState(sourceID: String, state: SourceReadingState) throws {
        guard try db.query("SELECT id FROM sources WHERE id=?", [sourceID]).first != nil else { throw VoiceOSError("来源不存在") }
        try db.execute("""
        INSERT INTO source_reading_states(source_id,state,updated_at) VALUES(?,?,?)
        ON CONFLICT(source_id) DO UPDATE SET state=excluded.state,updated_at=excluded.updated_at
        """, [sourceID, state.rawValue, TimestampFormatting.iso.string(from: Date())])
    }
}


extension VoiceOSStore {
    public func noteReadingStates() throws -> [String: SourceReadingState] {
        Dictionary(uniqueKeysWithValues: try db.query("SELECT expression_key,state FROM note_reading_states").compactMap { row in
            guard let key = row["expression_key"], let state = row["state"].flatMap(SourceReadingState.init(rawValue:)) else { return nil }
            return (key, state)
        })
    }

    /// Opening an article advances unread to reading. Explicit read status wins
    /// over a concurrent open, and the expression identity survives note revisions.
    @discardableResult
    public func setNoteReadingState(expressionKey: String, state: SourceReadingState,
                                    whenUnread: Bool = false) throws -> SourceReadingState {
        guard try db.query("SELECT 1 FROM material_notes WHERE expression_key=? LIMIT 1", [expressionKey]).first != nil else {
            throw VoiceOSError("笔记不存在")
        }
        try db.execute("""
        INSERT INTO note_reading_states(expression_key,state) VALUES(?,?)
        ON CONFLICT(expression_key) DO UPDATE SET state=excluded.state
        WHERE ?='0' OR note_reading_states.state='unread'
        """, [expressionKey, state.rawValue, whenUnread ? "1" : "0"])
        return try db.query("SELECT state FROM note_reading_states WHERE expression_key=?", [expressionKey])
            .first?["state"].flatMap(SourceReadingState.init(rawValue:)) ?? .unread
    }
}
