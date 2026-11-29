import Foundation
import CryptoKit

extension Database {
    // Feedback and the read-only library use the current revision of the latest
    // transcription. The source in these projections is always aliased as s.
    static let latestTranscriptVersionForSource = """
        (SELECT t.current_version_id FROM transcripts t WHERE t.source_id=s.id
         ORDER BY t.created_at DESC,t.rowid DESC LIMIT 1)
        """

    enum TranscriptRevisionReason: String {
        case original
        case manualCorrection = "transcription_error"
        case aiCorrection = "ai_corrected"
    }

    // The caller's transaction also owns the source/job or correction ledger.
    func createTranscript(sourceID: String, assetID: String, inputVersionID: String, jobID: String,
                          speech: SpeechText, backend: String, createdAt: String) throws {
        let id = UUID().uuidString
        try execute("""
            INSERT INTO transcripts(id,source_id,input_asset_id,input_version_id,job_id,kind,text,locale,backend,created_at)
            VALUES(?,?,?,?,?,'verbatim',?,'zh_CN',?,?)
            """, [id, sourceID, assetID, inputVersionID, jobID, speech.text, backend, createdAt])
        _ = try appendTranscriptVersion(transcriptID: id, speech: speech, reason: .original, createdAt: createdAt)
    }

    func appendTranscriptVersion(transcriptID: String, speech: SpeechText,
                                 reason: TranscriptRevisionReason, createdAt: String) throws -> String {
        guard let transcript = try query("SELECT current_version_id,version FROM transcripts WHERE id=?", [transcriptID]).first,
              let version = transcript["version"].flatMap(Int.init), version < Int.max else {
            throw VoiceOSError("无法读取逐字稿版本")
        }
        let number = transcript["current_version_id"] == nil ? 1 : version + 1
        let id = UUID().uuidString
        let spans = try VoiceOSStore.relevanceJSON(speech.spans)
        let actor = reason == .manualCorrection ? "user" : "system"
        try execute("""
            INSERT INTO transcript_versions(id,transcript_id,version_no,text,spans_json,reason,actor,created_at)
            VALUES(?,?,?,?,?,?,?,?)
            """, [id, transcriptID, String(number), speech.text, spans, reason.rawValue, actor, createdAt])
        try execute("UPDATE transcripts SET current_version_id=?,version=? WHERE id=?", [id, String(number), transcriptID])
        return id
    }

    // Retried legacy empty results keep the original row and append a system
    // transcription. It is a new recognition result rather than a manual edit.
    func validateTranscriptVersionChain() throws {
        guard try query("""
        SELECT t.id FROM transcripts t LEFT JOIN transcript_versions v ON v.id=t.current_version_id
        WHERE v.id IS NULL OR v.transcript_id!=t.id OR v.version_no!=t.version
        UNION ALL
        SELECT t.id FROM transcripts t LEFT JOIN transcript_versions v ON v.transcript_id=t.id AND v.version_no=1
        WHERE v.id IS NULL OR v.text!=t.text OR v.reason NOT IN ('original','ai_corrected','ai_superseded') OR v.actor!='system'
        UNION ALL
        SELECT t.id FROM transcripts t JOIN transcript_versions v ON v.transcript_id=t.id GROUP BY t.id HAVING COUNT(v.id)!=t.version
        UNION ALL
        SELECT v.id FROM transcript_versions v JOIN transcripts t ON t.id=v.transcript_id
        LEFT JOIN transcript_revisions r ON r.to_version_id=v.id
        LEFT JOIN transcript_versions previous
          ON previous.transcript_id=t.id AND previous.version_no=v.version_no-1
        WHERE v.version_no<1 OR v.version_no>t.version OR (v.version_no>1 AND
        (r.id IS NULL OR v.reason!='transcription_error' OR v.actor!='user') AND
        NOT (v.actor='system' AND (
            v.reason LIKE 'qwen_audio_review:%' OR v.reason LIKE 'qwen_context_review:%'
            OR v.reason IN ('ai_corrected','ai_superseded')
            OR (v.reason='original' AND previous.id IS NOT NULL
                AND previous.reason='original' AND previous.actor='system'
                AND length(trim(previous.text))=0 AND length(trim(v.text))>0)
        )))
        UNION ALL
        SELECT r.id FROM transcript_revisions r JOIN transcript_versions f ON f.id=r.from_version_id
        JOIN transcript_versions n ON n.id=r.to_version_id
        WHERE f.transcript_id!=r.transcript_id OR n.transcript_id!=r.transcript_id OR n.version_no!=f.version_no+1
        """).isEmpty else { throw VoiceOSError("恢复的逐字稿版本链不一致") }
        for version in try query("SELECT v.*,s.duration FROM transcript_versions v JOIN transcripts t ON t.id=v.transcript_id JOIN sources s ON s.id=t.source_id") {
            let spans = try JSONDecoder().decode([TranscriptSpan].self, from: Data(version["spans_json"]!.utf8))
            try SpeechText(text: version["text"]!, spans: spans).validate(duration: version["duration"].flatMap(Double.init))
        }
    }
}

extension VoiceOSStore {
    static func isPrunedHistoricalTranscript(_ version: [String: String], historical: Bool) -> Bool {
        guard historical, let id = version["id"], let current = version["current_version_id"], id != current else { return false }
        return version["reason"] == "ai_superseded" && version["actor"] == "system"
            && version["text"] == "" && version["spans_json"] == "[]"
    }

    // Automatic correction replaces the current text; it does not create a second full draft.
    @discardableResult
    public func applyReviewedQwenTranscript(sourceID: String, expectedVersionID: String, speech: SpeechText, responseID: String) throws -> String {
        guard !responseID.isEmpty else { throw VoiceOSError("转写核对缺少回执") }
        return try db.transaction {
            let encoder = StableJSON.makeEncoder()
            // A failed import can retry after the transcript was already saved.
            if let current = try db.query("SELECT v.* FROM transcript_versions v JOIN transcripts t ON t.current_version_id=v.id WHERE t.source_id=?", [sourceID]).first,
               current["reason"] == "ai_corrected", current["text"] == speech.text,
               try db.query("SELECT id FROM transcript_versions WHERE id=? AND transcript_id=? AND reason='ai_superseded'", [expectedVersionID,current["transcript_id"]]).first != nil,
               let saved = current["spans_json"], try encoder.encode(JSONDecoder().decode([TranscriptSpan].self, from: Data(saved.utf8))) == encoder.encode(speech.spans) {
                return current["id"]!
            }
            guard let row = try db.query("SELECT t.*,s.duration,v.text AS current_text FROM transcripts t JOIN sources s ON s.id=t.source_id JOIN transcript_versions v ON v.id=t.current_version_id WHERE s.id=? AND s.state='saved' AND t.current_version_id=?", [sourceID,expectedVersionID]).first,
                  row["backend"]?.hasPrefix("Qwen3-ASR") == true else { throw VoiceOSError("核对期间文字已变化，请重新整理") }
            try speech.validate(duration: row["duration"].flatMap(Double.init))
            guard !speech.text.isEmpty, speech.spans.allSatisfy({ $0.startMS != nil && $0.endMS != nil }) else { throw VoiceOSError("转写核对必须保留实际录音时间范围") }
            if speech.text == row["current_text"] { return expectedVersionID }
            try invalidateCognition(sourceID: sourceID)
            let id = try db.appendTranscriptVersion(transcriptID: row["id"]!, speech: speech, reason: .aiCorrection, createdAt: Self.now())
            // Keep only an identity placeholder for old references, not a second full transcript.
            try db.execute("UPDATE transcript_versions SET text='',spans_json='[]',reason='ai_superseded',actor='system' WHERE id=?", [expectedVersionID])
            if row["version"] == "1" { try db.execute("UPDATE transcripts SET text='' WHERE id=?", [row["id"]]) }
            return id
        }
    }

    public func transcriptHistory(sourceID: String) throws -> [TranscriptVersion] {
        try db.query("""
        SELECT v.*,t.current_version_id FROM transcript_versions v JOIN transcripts t ON t.id=v.transcript_id
        JOIN sources s ON s.id=t.source_id WHERE s.id=? AND s.state IN ('saved','reference_only') AND v.reason!='ai_superseded' ORDER BY v.version_no DESC
        """, [sourceID]).map { row in
            TranscriptVersion(id: row["id"]!, number: Int(row["version_no"]!)!, text: row["text"]!, reason: row["reason"]!, createdAt: row["created_at"]!, isCurrent: row["id"] == row["current_version_id"])
        }
    }
    @discardableResult
    public func correctTranscript(sourceID: String, expectedVersionID: String, text: String, commandID: String = UUID().uuidString) throws -> String {
        let input = try JSONSerialization.data(withJSONObject: [sourceID,expectedVersionID,text])
        let fingerprint = Digest.sha256(input)
        if let existing = try db.query("SELECT * FROM transcript_revisions WHERE command_id=?", [commandID]).first {
            guard existing["input_fingerprint"] == fingerprint else { throw VoiceOSError("同一更正命令不能更换内容") }
            return existing["to_version_id"]!
        }
        let result = try db.transaction {
            guard let row = try db.query("""
            SELECT t.*,v.text AS current_text FROM transcripts t JOIN sources s ON s.id=t.source_id
            JOIN transcript_versions v ON v.id=t.current_version_id
            WHERE s.id=? AND s.state IN ('saved','reference_only') AND t.current_version_id=?
            """, [sourceID,expectedVersionID]).first else { throw VoiceOSError("逐字稿已经更新，请重新打开当前版本再更正") }
            guard text != row["current_text"] else { throw VoiceOSError("文字未改变，无需保存更正") }
            // Editing changes text alignment. Keep the original timed version; do not invent new timestamps.
            let now = Self.now()
            let versionID = try db.appendTranscriptVersion(transcriptID: row["id"]!, speech: SpeechText(text: text),
                                                           reason: .manualCorrection, createdAt: now)
            try db.execute("INSERT INTO transcript_revisions(id,transcript_id,from_version_id,to_version_id,command_id,input_fingerprint,reason,actor,created_at) VALUES(?,?,?,?,?,?,'transcription_error','user',?)", [UUID().uuidString,row["id"],expectedVersionID,versionID,commandID,fingerprint,now])
            try invalidateCognition(sourceID: sourceID)
            try checkpoint(.correctionUncommitted)
            return versionID
        }
        try checkpoint(.correctionCommitted)
        return result
    }
}
