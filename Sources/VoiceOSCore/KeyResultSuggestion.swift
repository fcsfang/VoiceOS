import Foundation

/// 一条已落库的进展建议。只有关键结果在候选集内、类型匹配且引文逐字存在于当前校正稿的
/// 模型输出才会成为建议。
public struct KeyResultSuggestionRecord: Identifiable, Sendable {
    public let id: String
    public let keyResultID: String
    public let goalID: String
    public let keyResultTitle: String
    public let keyResultKind: KeyResultKind
    public let unit: String?
    public let sourceID: String
    public let transcriptVersionID: String
    public let spanID: String?
    public let quote: String
    public let observedDay: String
    public let suggestedNumericValue: String?
    public let suggestedStatusValue: KeyResultStatus?
    public let reason: String
    public let state: String
    public let createdAt: String
    public let updatedAt: String
}

/// 一次材料分析运行；同一来源、校正稿版本与笔记版本只有一条。
public struct KeyResultSuggestionRunRecord: Identifiable, Sendable {
    public let id: String
    public let sourceID: String
    public let transcriptVersionID: String
    public let noteID: String
    public let observedDay: String
    public let state: String
    public let error: String?
    public let createdAt: String
    public let updatedAt: String
}

private struct ValidatedKeyResultSuggestion {
    let keyResultID: String
    let kind: KeyResultKind
    let numericValue: String?
    let statusValue: KeyResultStatus?
    let reason: String
    let quote: String
}

extension VoiceOSStore {
    // MARK: 入队与队列

    /// 笔记保存后的异步入口；只读取最近一版笔记并入队，不调用模型。
    public func enqueueKeyResultSuggestionRunsForLatestSavedNote() throws {
        guard let row = try db.query("SELECT id,expression_key FROM material_notes ORDER BY created_at DESC,rowid DESC LIMIT 1").first,
              let noteID = row["id"], let expressionKey = row["expression_key"] else { return }
        for sourceID in expressionKey.components(separatedBy: "|") where !sourceID.isEmpty {
            _ = try enqueueKeyResultSuggestionAnalysis(sourceID: sourceID, noteID: noteID)
        }
    }

    /// 幂等入队。返回 nil 表示该材料当前不满足分析条件：无云端许可、无已核对校正稿、
    /// 无当前笔记或无候选关键结果。
    @discardableResult
    func enqueueKeyResultSuggestionAnalysis(sourceID: String, noteID: String? = nil, allowStaleNote: Bool = false) throws -> KeyResultSuggestionRunRecord? {
        try expireStalePendingKeyResultSuggestions(sourceID: sourceID)
        guard let source = try sourceRecord(id: sourceID),
              ["saved", "reference_only"].contains(source.state), !source.localOnly, !source.needsTranscriptionReview,
              let transcript = source.transcript, !transcript.isEmpty, let version = source.transcriptVersionID,
              let note = try keyResultSuggestionNote(sourceID: sourceID, noteID: noteID),
              allowStaleNote || note.transcriptVersions[sourceID] == version,
              let observedDay = Self.keyResultSuggestionObservedDay(source) else { return nil }
        guard !(try keyResultSuggestionCandidates(observedDay: observedDay)).isEmpty else { return nil }
        if let existing = try db.query("SELECT * FROM key_result_suggestion_runs WHERE source_id=? AND transcript_version_id=? AND note_id=?",
                                       [sourceID, version, note.id]).first {
            return try Self.keyResultSuggestionRunRecord(existing)
        }
        let id = UUID().uuidString, now = Self.now()
        try db.execute("""
        INSERT INTO key_result_suggestion_runs(id,source_id,transcript_version_id,note_id,observed_day,state,error,created_at,updated_at)
        VALUES(?,?,?,?,?,'queued',NULL,?,?)
        """, [id, sourceID, version, note.id, observedDay, now, now])
        return try keyResultSuggestionRun(id: id)
    }

    public func pendingKeyResultSuggestionRuns() throws -> [KeyResultSuggestionRunRecord] {
        try db.query("SELECT * FROM key_result_suggestion_runs WHERE state='queued' ORDER BY created_at,rowid")
            .map(Self.keyResultSuggestionRunRecord)
    }

    /// 启动或新 worker 接手时调用：进程中断留下的 running 运行转为可重试的失败。
    public func recoverKeyResultSuggestionRuns() throws {
        try db.execute("UPDATE key_result_suggestion_runs SET state='failed',error='建议分析因应用退出中断；可重试',updated_at=? WHERE state='running'",
                       [Self.now()])
    }

    // MARK: 分析

    /// 模型调用在事务外；落库前重验校正稿版本与原文，事务不跨 await。
    @discardableResult
    public func processQueuedKeyResultSuggestionRun(id: String, using port: any KeyResultSuggestionPort) async throws -> KeyResultSuggestionRunRecord? {
        guard let row = try db.query("SELECT * FROM key_result_suggestion_runs WHERE id=? AND state='queued'", [id]).first else { return nil }
        let run = try Self.keyResultSuggestionRunRecord(row)
        try db.execute("UPDATE key_result_suggestion_runs SET state='running',error=NULL,updated_at=? WHERE id=?", [Self.now(), id])
        do {
            guard let source = try sourceRecord(id: run.sourceID),
                  ["saved", "reference_only"].contains(source.state), !source.localOnly, !source.needsTranscriptionReview,
                  source.transcriptVersionID == run.transcriptVersionID,
                  let transcript = source.transcript, !transcript.isEmpty,
                  let observedDay = Self.keyResultSuggestionObservedDay(source) else {
                throw VoiceOSError("材料校正稿或授权已变化，建议分析未执行")
            }
            if observedDay != run.observedDay {
                try db.execute("UPDATE key_result_suggestion_runs SET observed_day=? WHERE id=?", [observedDay, id])
            }
            let targets = try keyResultSuggestionCandidates(observedDay: observedDay)
            let candidates = targets.map(\.candidate)
            let baselines = Dictionary(uniqueKeysWithValues: targets.map { ($0.candidate.id, $0.baseline) })
            guard !candidates.isEmpty else {
                try completeKeyResultSuggestionRun(id: id, sourceID: run.sourceID, transcriptVersionID: run.transcriptVersionID)
                return try keyResultSuggestionRun(id: id)
            }
            guard let noteText = try keyResultSuggestionNoteText(noteID: run.noteID) else {
                throw VoiceOSError("笔记版本不存在，建议分析未执行")
            }
            try validateKeyResultSuggestionNoteMembers(noteID: run.noteID, runSourceID: run.sourceID)
            let input = KeyResultSuggestionInput(transcript: transcript, note: noteText,
                                                observedDay: observedDay, keyResults: candidates)
            let proposals = try await port.suggest(input)
            guard let current = try sourceRecord(id: run.sourceID), current.transcriptVersionID == run.transcriptVersionID,
                  !current.localOnly, !current.needsTranscriptionReview,
                  Self.keyResultSuggestionObservedDay(current) == observedDay,
                  let currentText = current.transcript, currentText == transcript else {
                throw VoiceOSError("材料校正稿在分析期间有变化，结果未保存")
            }
            try validateKeyResultSuggestionNoteMembers(noteID: run.noteID, runSourceID: run.sourceID)
            let validated = Self.validateKeyResultSuggestionProposals(proposals, candidates: candidates, transcript: currentText)
            try db.transaction {
                guard try db.query("SELECT state FROM key_result_suggestion_runs WHERE id=?", [id]).first?["state"] == "running",
                      try db.query("SELECT current_version_id FROM transcripts WHERE source_id=?", [run.sourceID]).first?["current_version_id"] == run.transcriptVersionID else {
                    throw VoiceOSError("建议分析已暂停，不接纳后续结果")
                }
                try saveKeyResultSuggestions(validated, sourceID: run.sourceID,
                                             transcriptVersionID: run.transcriptVersionID, observedDay: observedDay,
                                             transcript: currentText, spans: current.spans, baselines: baselines)
                try db.execute("UPDATE key_result_suggestion_runs SET state='completed',updated_at=? WHERE id=? AND state='running'",
                               [Self.now(), id])
            }
        } catch {
            let message: String
            if case ModelPortFailure.rejected(let reason, _, _) = error { message = reason } else { message = error.localizedDescription }
            try db.execute("UPDATE key_result_suggestion_runs SET state='failed',error=?,updated_at=? WHERE id=? AND state='running'",
                           [message, Self.now(), id])
        }
        return try keyResultSuggestionRun(id: id)
    }

    /// 读取时即校验版本：转写已更新的 pending 建议先冻结为 expired，只返回当前版本的建议。
    public func pendingSuggestions(sourceID: String) throws -> [KeyResultSuggestionRecord] {
        try expireStalePendingKeyResultSuggestions(sourceID: sourceID)
        guard let version = try db.query("SELECT current_version_id FROM transcripts WHERE source_id=?", [sourceID]).first?["current_version_id"] else {
            return []
        }
        return try db.query("""
        SELECT g.*,k.title AS key_result_title,k.kind AS key_result_kind,k.unit AS key_result_unit,k.goal_id AS goal_id
        FROM key_result_suggestions g JOIN key_results k ON k.id=g.key_result_id
        WHERE g.source_id=? AND g.state='pending' AND g.transcript_version_id=?
        ORDER BY g.created_at,g.rowid
        """, [sourceID, version]).map(Self.keyResultSuggestionRecord)
    }

    // MARK: 采纳、忽略与重试

    /// 采纳后进入进展历史；重复采纳由 evidence_key 收敛为同一条进展。
    @discardableResult
    public func adoptSuggestion(id: String, editedNumericValue: String? = nil, editedStatus: KeyResultStatus? = nil,
                                expectedCurrent: KeyResultCurrent? = nil) throws -> KeyResultProgress {
        try db.transaction {
            guard let row = try db.query("SELECT * FROM key_result_suggestions WHERE id=?", [id]).first else {
                throw VoiceOSError("建议不存在")
            }
            let state = row["state"] ?? ""
            if state == "adopted" {
                // 已采纳：同一 evidence_key 返回同一条进展，不重复写入。
                return try recordProgress(keyResultID: row["key_result_id"]!, observedDay: row["observed_day"]!,
                                          numericValue: row["suggested_numeric_value"],
                                          statusValue: row["suggested_status_value"].flatMap { KeyResultStatus(rawValue: $0) },
                                          origin: .noteSuggestion, source: Self.keyResultSuggestionAnchor(row),
                                          evidenceKey: "suggestion:\(id)")
            }
            guard state == "pending" else {
                throw VoiceOSError(state == "expired" ? "建议已过期，不能采纳" : "建议已忽略")
            }
            let sourceID = row["source_id"]!, version = row["transcript_version_id"]!
            guard let source = try sourceRecord(id: sourceID),
                  ["saved", "reference_only"].contains(source.state), !source.localOnly, !source.needsTranscriptionReview,
                  source.transcriptVersionID == version,
                  Self.keyResultSuggestionObservedDay(source) == row["observed_day"] else {
                throw VoiceOSError("材料日期、原文或许可已变化，请重新分析")
            }
            guard let kindRow = try db.query("SELECT kind,unit FROM key_results WHERE id=?", [row["key_result_id"]!]).first,
                  let kind = KeyResultKind(rawValue: kindRow["kind"] ?? "") else {
                throw VoiceOSError("关键结果不存在")
            }
            let current = try currentValue(keyResultID: row["key_result_id"]!)
            let manuallyConfirmed = (editedNumericValue != nil || editedStatus != nil) && expectedCurrent != nil
            let isCurrent = manuallyConfirmed
                ? expectedCurrent == current
                : row["progress_baseline"] == (try Self.keyResultSuggestionBaseline(current))
            if !isCurrent {
                let text: String
                switch kind {
                case .numeric:
                    let unit = kindRow["unit"] ?? ""
                    text = (current.numericValue ?? "") + (unit.isEmpty ? "" : " " + unit)
                case .status:
                    text = current.statusValue == .done ? "已完成" : "未完成"
                }
                throw VoiceOSError("建议生成后关键结果已有新进展，当前确认值为 \(text)；可编辑后采纳或重新分析")
            }
            let numeric: String?
            let status: KeyResultStatus?
            switch kind {
            case .numeric:
                guard let raw = editedNumericValue ?? row["suggested_numeric_value"],
                      let value = KeyResult.normalizeDecimal(raw) else {
                    throw VoiceOSError("采纳的数值不合法")
                }
                numeric = value; status = nil
            case .status:
                guard let value = editedStatus ?? row["suggested_status_value"].flatMap({ KeyResultStatus(rawValue: $0) }) else {
                    throw VoiceOSError("采纳的完成状态不合法")
                }
                numeric = nil; status = value
            }
            let progress = try recordProgress(keyResultID: row["key_result_id"]!, observedDay: row["observed_day"]!,
                                              numericValue: numeric, statusValue: status, origin: .noteSuggestion,
                                              source: Self.keyResultSuggestionAnchor(row),
                                              evidenceKey: "suggestion:\(id)")
            try db.execute("UPDATE key_result_suggestions SET state='adopted',updated_at=? WHERE id=?", [Self.now(), id])
            return progress
        }
    }

    public func dismissSuggestion(id: String) throws {
        try db.transaction {
            guard let row = try db.query("SELECT state FROM key_result_suggestions WHERE id=?", [id]).first else {
                throw VoiceOSError("建议不存在")
            }
            switch row["state"] {
            case "dismissed": return
            case "pending": try db.execute("UPDATE key_result_suggestions SET state='dismissed',updated_at=? WHERE id=?", [Self.now(), id])
            case "adopted": throw VoiceOSError("建议已采纳，不能忽略")
            default: throw VoiceOSError("建议已过期")
            }
        }
    }

    /// failed/expired 场景重建：复用该材料最新的笔记（即使笔记记录的转写版本已旧），
    /// 按当前校正稿重新分析；引用仍须落在当前校正稿原文里。
    @discardableResult
    public func retrySuggestionAnalysis(sourceID: String) throws -> KeyResultSuggestionRunRecord {
        try expireStalePendingKeyResultSuggestions(sourceID: sourceID)
        guard let run = try enqueueKeyResultSuggestionAnalysis(sourceID: sourceID, allowStaleNote: true) else {
            throw VoiceOSError("当前材料没有可分析的笔记、校正稿或候选关键结果")
        }
        guard ["failed", "completed"].contains(run.state),
              let source = try sourceRecord(id: sourceID),
              let observedDay = Self.keyResultSuggestionObservedDay(source) else { return run }
        try db.execute("UPDATE key_result_suggestion_runs SET observed_day=?,state='queued',error=NULL,updated_at=? WHERE id=?",
                       [observedDay, Self.now(), run.id])
        return try keyResultSuggestionRun(id: run.id)
    }
}

extension VoiceOSStore {
    static func keyResultSuggestionObservedDay(_ source: SourceRecord) -> String? {
        let zone = TimeZone(identifier: source.timeZone) ?? .current
        if let recorded = source.presentation?.automaticInput?.recordedAt, let date = TimestampFormatting.parse(recorded) {
            return TimestampFormatting.dayString(date, timeZone: zone)
        }
        if let date = source.expressedDate { return TimestampFormatting.dayString(date, timeZone: zone) }
        guard let date = TimestampFormatting.parse(source.createdAt) else { return nil }
        return TimestampFormatting.dayString(date, timeZone: zone)
    }

    /// 目标必须是未归档的 goal 行动，周期覆盖材料本地日，关键结果未归档。
    private func keyResultSuggestionCandidates(observedDay: String) throws -> [(candidate: KeyResultSuggestionCandidate, baseline: String)] {
        let rows = try db.query("""
        SELECT k.id,k.title,k.kind,k.unit,k.start_value,k.target_value
        FROM key_results k
        JOIN actions a ON a.id=k.goal_id
        JOIN goal_periods gp ON gp.goal_id=k.goal_id
        WHERE a.kind='opportunity' AND a.nature='goal' AND a.removed=0
          AND a.validity='current' AND a.state='open' AND k.archived_at IS NULL
          AND gp.start_day<=? AND ?<=gp.end_day
        ORDER BY k.goal_id,k.position,k.created_at,k.id
        """, [observedDay, observedDay])
        var result: [(candidate: KeyResultSuggestionCandidate, baseline: String)] = []
        for row in rows {
            guard let id = row["id"], let title = row["title"],
                  let kind = KeyResultKind(rawValue: row["kind"] ?? "") else { continue }
            let current = try currentValue(keyResultID: id)
            let candidate = KeyResultSuggestionCandidate(
                id: id, title: title, kind: kind.rawValue, unit: row["unit"],
                currentValue: kind == .numeric ? current.numericValue : current.statusValue?.rawValue,
                targetValue: kind == .numeric ? row["target_value"] : nil)
            result.append((candidate, try Self.keyResultSuggestionBaseline(current)))
        }
        return result
    }

    private static func keyResultSuggestionBaseline(_ current: KeyResultCurrent) throws -> String {
        try relevanceJSON([current.progressID, current.numericValue, current.statusValue?.rawValue])
    }

    /// 该材料所在表达的最新笔记；指定 noteID 时校验成员归属。
    private func keyResultSuggestionNote(sourceID: String, noteID: String?) throws -> (id: String, transcriptVersions: [String: String])? {
        if let noteID {
            guard let row = try db.query("SELECT id,expression_key,transcript_versions_json FROM material_notes WHERE id=?", [noteID]).first else {
                return nil
            }
            return try Self.keyResultSuggestionNoteIdentity(row, sourceID: sourceID)
        }
        let rows = try db.query("""
        SELECT m.id,m.expression_key,m.transcript_versions_json FROM material_notes m
        WHERE m.rowid=(SELECT rowid FROM material_notes WHERE expression_key=m.expression_key
                       ORDER BY created_at DESC,rowid DESC LIMIT 1)
        ORDER BY m.created_at DESC,m.rowid DESC
        """)
        for row in rows where (row["expression_key"] ?? "").components(separatedBy: "|").contains(sourceID) {
            if let note = try Self.keyResultSuggestionNoteIdentity(row, sourceID: sourceID) { return note }
        }
        return nil
    }

    private static func keyResultSuggestionNoteIdentity(_ row: [String: String], sourceID: String) throws -> (id: String, transcriptVersions: [String: String])? {
        guard let id = row["id"], let expressionKey = row["expression_key"],
              expressionKey.components(separatedBy: "|").contains(sourceID),
              let versionsJSON = row["transcript_versions_json"],
              let versions = try? JSONDecoder().decode([String: String].self, from: Data(versionsJSON.utf8)) else {
            return nil
        }
        return (id, versions)
    }

    private func keyResultSuggestionNoteText(noteID: String) throws -> String? {
        guard let json = try db.query("SELECT note_json FROM material_notes WHERE id=?", [noteID]).first?["note_json"],
              let note = try? JSONDecoder().decode(MaterialNote.self, from: Data(json.utf8)) else { return nil }
        return note.searchableText
    }

    /// 笔记全文交给模型前，每个成员都必须仍可用于云端分析；除本次运行来源外，
    /// 成员转写还须与笔记保存时的版本一致，否则笔记内容已落后于成员校正稿。
    private func validateKeyResultSuggestionNoteMembers(noteID: String, runSourceID: String) throws {
        guard let row = try db.query("SELECT expression_key,transcript_versions_json FROM material_notes WHERE id=?", [noteID]).first,
              let expressionKey = row["expression_key"],
              let versionsJSON = row["transcript_versions_json"],
              let versions = try? JSONDecoder().decode([String: String].self, from: Data(versionsJSON.utf8)) else {
            throw VoiceOSError("笔记版本不存在，建议分析未执行")
        }
        for memberID in expressionKey.components(separatedBy: "|") where !memberID.isEmpty {
            guard let member = try sourceRecord(id: memberID),
                  ["saved", "reference_only"].contains(member.state), !member.localOnly else {
                throw VoiceOSError("合并笔记中来源 \(memberID) 的云端许可已撤回或材料已不可用，建议分析未执行")
            }
            guard !member.needsTranscriptionReview else {
                throw VoiceOSError("合并笔记中来源 \(memberID) 的校正稿已更新或待核对，笔记内容已落后，建议分析未执行")
            }
            if memberID != runSourceID {
                guard let noteVersion = versions[memberID], member.transcriptVersionID == noteVersion else {
                    throw VoiceOSError("合并笔记中来源 \(memberID) 的校正稿已更新，笔记内容已落后，建议分析未执行")
                }
            }
        }
    }

    /// 转写版本更新后，旧版本的 pending 建议冻结为 expired；无当前版本时全部冻结。
    private func expireStalePendingKeyResultSuggestions(sourceID: String) throws {
        let now = Self.now()
        guard let version = try db.query("SELECT current_version_id FROM transcripts WHERE source_id=?", [sourceID]).first?["current_version_id"] else {
            try db.execute("UPDATE key_result_suggestions SET state='expired',updated_at=? WHERE source_id=? AND state='pending'",
                           [now, sourceID])
            return
        }
        try db.execute("""
        UPDATE key_result_suggestions SET state='expired',updated_at=?
        WHERE source_id=? AND state='pending' AND transcript_version_id!=?
        """, [now, sourceID, version])
    }

    private func expirePendingKeyResultSuggestions(sourceID: String, transcriptVersionID: String) throws {
        try db.execute("""
        UPDATE key_result_suggestions SET state='expired',updated_at=?
        WHERE source_id=? AND transcript_version_id=? AND state='pending'
        """, [Self.now(), sourceID, transcriptVersionID])
    }

    private func completeKeyResultSuggestionRun(id: String, sourceID: String, transcriptVersionID: String) throws {
        try db.transaction {
            guard try db.query("SELECT state FROM key_result_suggestion_runs WHERE id=?", [id]).first?["state"] == "running" else {
                throw VoiceOSError("建议分析已暂停，不接纳后续结果")
            }
            try expirePendingKeyResultSuggestions(sourceID: sourceID, transcriptVersionID: transcriptVersionID)
            try db.execute("UPDATE key_result_suggestion_runs SET state='completed',updated_at=? WHERE id=? AND state='running'",
                           [Self.now(), id])
        }
    }

    /// 逐条校验后的建议按 evidence_key upsert：保持既有 id 与状态，刷新内容；
    /// 本次未再出现的 pending 建议冻结为 expired，已被采纳或忽略的不动。
    private func saveKeyResultSuggestions(_ validated: [ValidatedKeyResultSuggestion], sourceID: String,
                                          transcriptVersionID: String, observedDay: String,
                                          transcript: String, spans: [TranscriptSpan], baselines: [String: String]) throws {
        let now = Self.now()
        func evidenceKey(_ keyResultID: String) -> String {
            "suggestion:\(sourceID):\(keyResultID):\(transcriptVersionID)"
        }
        for item in validated {
            let spanID = Self.keyResultSuggestionSpanID(quote: item.quote, transcript: transcript, spans: spans)
            try db.execute("""
            INSERT INTO key_result_suggestions(id,key_result_id,source_id,transcript_version_id,span_id,quote,observed_day,
              suggested_numeric_value,suggested_status_value,reason,state,evidence_key,created_at,updated_at,progress_baseline)
            VALUES(?,?,?,?,?,?,?,?,?,?,'pending',?,?,?,?)
            ON CONFLICT(evidence_key) DO UPDATE SET
              span_id=excluded.span_id,quote=excluded.quote,observed_day=excluded.observed_day,
              suggested_numeric_value=excluded.suggested_numeric_value,
              suggested_status_value=excluded.suggested_status_value,reason=excluded.reason,
              updated_at=excluded.updated_at,progress_baseline=excluded.progress_baseline,state='pending'
            WHERE key_result_suggestions.state IN ('pending','expired')
            """, [UUID().uuidString, item.keyResultID, sourceID, transcriptVersionID, spanID, item.quote, observedDay,
                  item.numericValue, item.statusValue?.rawValue, item.reason, evidenceKey(item.keyResultID), now, now, baselines[item.keyResultID]])
        }
        if validated.isEmpty {
            try expirePendingKeyResultSuggestions(sourceID: sourceID, transcriptVersionID: transcriptVersionID)
        } else {
            let keys = validated.map { evidenceKey($0.keyResultID) as String? }
            let placeholders = Array(repeating: "?", count: keys.count).joined(separator: ",")
            try db.execute("""
            UPDATE key_result_suggestions SET state='expired',updated_at=?
            WHERE source_id=? AND transcript_version_id=? AND state='pending'
              AND evidence_key NOT IN (\(placeholders))
            """, [now, sourceID, transcriptVersionID] + keys)
        }
    }

    /// 引文必须逐字出现在当前校正稿；只有完整落在一个时间片内才记录 span。
    static func keyResultSuggestionSpanID(quote: String, transcript: String, spans: [TranscriptSpan]) -> String? {
        let scalars = Array(transcript.unicodeScalars), needle = Array(quote.unicodeScalars)
        guard !needle.isEmpty, needle.count <= scalars.count else { return nil }
        for start in 0...(scalars.count - needle.count) where scalars[start..<(start + needle.count)].elementsEqual(needle) {
            let end = start + needle.count
            return spans.first(where: { $0.textStart <= start && end <= $0.textEnd })?.id
        }
        return nil
    }

    /// 不合法条目逐条丢弃：id 不在候选集、类型不匹配、数值不合法、理由为空或引文不在原文。
    private static func validateKeyResultSuggestionProposals(_ proposals: [KeyResultSuggestionProposal],
                                                     candidates: [KeyResultSuggestionCandidate],
                                                     transcript: String) -> [ValidatedKeyResultSuggestion] {
        let byID = Dictionary(candidates.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        var result: [ValidatedKeyResultSuggestion] = []
        for proposal in proposals {
            guard let candidate = byID[proposal.keyResultID],
                  let kind = KeyResultKind(rawValue: candidate.kind),
                  !seen.contains(proposal.keyResultID) else { continue }
            let reason = proposal.reason.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !reason.isEmpty, !proposal.quote.isEmpty, transcript.contains(proposal.quote) else { continue }
            switch kind {
            case .numeric:
                guard let numeric = proposal.numericValue.flatMap(KeyResult.normalizeDecimal) else { continue }
                seen.insert(proposal.keyResultID)
                result.append(ValidatedKeyResultSuggestion(keyResultID: candidate.id, kind: kind, numericValue: numeric,
                                                           statusValue: nil, reason: reason, quote: proposal.quote))
            case .status:
                guard let raw = proposal.statusValue, let status = KeyResultStatus(rawValue: raw) else { continue }
                seen.insert(proposal.keyResultID)
                result.append(ValidatedKeyResultSuggestion(keyResultID: candidate.id, kind: kind, numericValue: nil,
                                                           statusValue: status, reason: reason, quote: proposal.quote))
            }
        }
        return result
    }

    private static func keyResultSuggestionAnchor(_ row: [String: String]) -> MaterialNote.Anchor? {
        guard let quote = row["quote"], let sourceID = row["source_id"] else { return nil }
        return MaterialNote.Anchor(quote: quote, sourceID: sourceID,
                                   transcriptVersionID: row["transcript_version_id"], spanID: row["span_id"])
    }

    private func keyResultSuggestionRun(id: String) throws -> KeyResultSuggestionRunRecord {
        guard let row = try db.query("SELECT * FROM key_result_suggestion_runs WHERE id=?", [id]).first else {
            throw VoiceOSError("建议分析记录不存在")
        }
        return try Self.keyResultSuggestionRunRecord(row)
    }

    private static func keyResultSuggestionRunRecord(_ row: [String: String]) throws -> KeyResultSuggestionRunRecord {
        guard let id = row["id"], let sourceID = row["source_id"], let version = row["transcript_version_id"],
              let noteID = row["note_id"], let day = row["observed_day"], let state = row["state"],
              let created = row["created_at"], let updated = row["updated_at"] else {
            throw VoiceOSError("建议分析记录损坏")
        }
        return KeyResultSuggestionRunRecord(id: id, sourceID: sourceID, transcriptVersionID: version,
                                            noteID: noteID, observedDay: day, state: state,
                                            error: row["error"], createdAt: created, updatedAt: updated)
    }

    private static func keyResultSuggestionRecord(_ row: [String: String]) throws -> KeyResultSuggestionRecord {
        guard let id = row["id"], let keyResultID = row["key_result_id"], let sourceID = row["source_id"],
              let version = row["transcript_version_id"], let quote = row["quote"], let observedDay = row["observed_day"],
              let reason = row["reason"], let state = row["state"], let createdAt = row["created_at"],
              let updatedAt = row["updated_at"], let kind = KeyResultKind(rawValue: row["key_result_kind"] ?? "") else {
            throw VoiceOSError("建议记录损坏")
        }
        return KeyResultSuggestionRecord(
            id: id, keyResultID: keyResultID, goalID: row["goal_id"] ?? "", keyResultTitle: row["key_result_title"] ?? "",
            keyResultKind: kind, unit: row["key_result_unit"], sourceID: sourceID, transcriptVersionID: version,
            spanID: row["span_id"], quote: quote, observedDay: observedDay,
            suggestedNumericValue: row["suggested_numeric_value"],
            suggestedStatusValue: row["suggested_status_value"].flatMap { KeyResultStatus(rawValue: $0) },
            reason: reason, state: state, createdAt: createdAt, updatedAt: updatedAt)
    }
}