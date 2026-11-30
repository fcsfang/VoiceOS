import Foundation

public enum KeyResultKind: String, Codable, Sendable {
    case numeric, status
}

public enum KeyResultStatus: String, Codable, Sendable {
    case open, done
}

public enum ProgressOrigin: String, Codable, Sendable {
    case manual
    case noteSuggestion = "note_suggestion"
    case financeReview = "finance_review"
}

public struct GoalPeriod: Equatable, Sendable {
    public let goalID: String
    public let startDay: String
    public let endDay: String
    public let createdAt: String
    public let updatedAt: String
}

public struct KeyResult: Identifiable, Equatable, Sendable {
    public let id: String
    public let goalID: String
    public let title: String
    public let kind: KeyResultKind
    public let unit: String?
    public let startValue: String?
    public let targetValue: String?
    public let position: Int
    public let createdAt: String
    public let archivedAt: String?

    private static let decimalLocale = Locale(identifier: "en_US_POSIX")

    /// 数值只以规范十进制文本落库（"0"、"3.5"）；输入不合法返回 nil。
    public static func normalizeDecimal(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.range(of: "^[+-]?(?:[0-9]+(?:\\.[0-9]*)?|\\.[0-9]+)$", options: .regularExpression) != nil,
              let value = Decimal(string: trimmed, locale: decimalLocale), !value.isNaN else { return nil }
        var canonical = value
        return NSDecimalString(&canonical, decimalLocale)
    }

    public static func compareDecimal(_ lhs: String, _ rhs: String) -> ComparisonResult? {
        guard let left = Decimal(string: lhs, locale: decimalLocale),
              let right = Decimal(string: rhs, locale: decimalLocale) else { return nil }
        if left < right { return .orderedAscending }
        if left > right { return .orderedDescending }
        return .orderedSame
    }
}

public struct KeyResultProgress: Identifiable, Sendable {
    public let id: String
    public let keyResultID: String
    public let observedDay: String
    public let numericValue: String?
    public let statusValue: KeyResultStatus?
    public let recordedAt: String
    public let supersedesID: String?
    public let origin: ProgressOrigin
    public let evidenceKey: String?
    public let source: MaterialNote.Anchor?
}

public struct KeyResultCurrent: Equatable, Sendable {
    public let numericValue: String?
    public let statusValue: KeyResultStatus?
    public let observedDay: String?
    public let origin: ProgressOrigin?
    public let progressID: String?
}

extension VoiceOSStore {
    public func goalPeriod(goalID: String) throws -> GoalPeriod? {
        try db.query("SELECT goal_id,start_day,end_day,created_at,updated_at FROM goal_periods WHERE goal_id=?", [goalID]).first.map {
            GoalPeriod(goalID: $0["goal_id"]!, startDay: $0["start_day"]!, endDay: $0["end_day"]!,
                       createdAt: $0["created_at"]!, updatedAt: $0["updated_at"]!)
        }
    }

    public func setGoalPeriod(goalID: String, startDay: String, endDay: String) throws {
        try requireKeyResultGoal(goalID)
        guard Self.keyResultValidDay(startDay), Self.keyResultValidDay(endDay) else { throw VoiceOSError("目标周期日期不合法") }
        guard startDay <= endDay else { throw VoiceOSError("目标周期结束日早于开始日") }
        let now = TimestampFormatting.iso.string(from: Date())
        try db.execute("""
        INSERT INTO goal_periods(goal_id,start_day,end_day,created_at,updated_at) VALUES(?,?,?,?,?)
        ON CONFLICT(goal_id) DO UPDATE SET start_day=excluded.start_day,end_day=excluded.end_day,updated_at=excluded.updated_at
        """, [goalID, startDay, endDay, now, now])
    }

    public func keyResults(goalID: String) throws -> [KeyResult] {
        try db.query("SELECT * FROM key_results WHERE goal_id=? ORDER BY position,created_at,id", [goalID]).map(Self.keyResult)
    }

    @discardableResult
    public func addKeyResult(goalID: String, title: String, kind: KeyResultKind, unit: String? = nil,
                             startValue: String? = nil, targetValue: String? = nil) throws -> KeyResult {
        try requireKeyResultGoal(goalID)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw VoiceOSError("关键结果标题为空") }
        let values = try Self.keyResultValues(kind: kind, startValue: startValue, targetValue: targetValue)
        let position = Int(try db.query("SELECT COALESCE(MAX(position),0)+1 AS next FROM key_results WHERE goal_id=?", [goalID]).first!["next"]!)!
        let now = TimestampFormatting.iso.string(from: Date())
        let id = UUID().uuidString
        try db.execute("INSERT INTO key_results(id,goal_id,title,kind,unit,start_value,target_value,position,created_at) VALUES(?,?,?,?,?,?,?,?,?)",
                       [id, goalID, title, kind.rawValue, unit, values.start, values.target, String(position), now])
        return KeyResult(id: id, goalID: goalID, title: title, kind: kind, unit: unit,
                         startValue: values.start, targetValue: values.target, position: position,
                         createdAt: now, archivedAt: nil)
    }

    public func updateKeyResult(id: String, title: String, unit: String? = nil,
                                startValue: String? = nil, targetValue: String? = nil) throws {
        let target = try keyResultRow(id)
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw VoiceOSError("关键结果标题为空") }
        let values = try Self.keyResultValues(kind: target.kind, startValue: startValue, targetValue: targetValue)
        try db.execute("UPDATE key_results SET title=?,unit=?,start_value=?,target_value=? WHERE id=?",
                       [title, unit, values.start, values.target, id])
    }

    @discardableResult
    public func recordProgress(keyResultID: String, observedDay: String, numericValue: String? = nil,
                               statusValue: KeyResultStatus? = nil, origin: ProgressOrigin = .manual,
                               source: MaterialNote.Anchor? = nil, evidenceKey: String? = nil) throws -> KeyResultProgress {
        let trimmedEvidence = evidenceKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let evidence = (trimmedEvidence?.isEmpty == false) ? trimmedEvidence : nil
        if let evidence, let existing = try db.query("SELECT * FROM key_result_progress WHERE evidence_key=?", [evidence]).first {
            guard existing["key_result_id"] == keyResultID else { throw VoiceOSError("该证据已用于其他关键结果的进展") }
            return try Self.keyResultProgress(existing)
        }
        let target = try keyResultRow(keyResultID)
        guard Self.keyResultValidDay(observedDay) else { throw VoiceOSError("观测日不合法") }
        guard let period = try goalPeriod(goalID: target.goalID), period.startDay <= observedDay, observedDay <= period.endDay else {
            throw VoiceOSError("观测日不在目标周期内")
        }
        // 财务回顾以证据键（月份与关键结果）标识出处，不依附原话；引文出处只约束笔记建议。
        if origin == .noteSuggestion, source == nil { throw VoiceOSError("非手工记录的进展需要出处") }
        let values = try Self.keyResultProgressValues(kind: target.kind, numericValue: numericValue, statusValue: statusValue)
        let now = TimestampFormatting.iso.string(from: Date())
        let id = UUID().uuidString
        try db.execute("""
        INSERT INTO key_result_progress(id,key_result_id,observed_day,numeric_value,status_value,recorded_at,origin,evidence_key,source_id,transcript_version_id,span_id,quote)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
        """, [id, keyResultID, observedDay, values.numeric, values.status?.rawValue, now, origin.rawValue, evidence,
              source?.sourceID, source?.transcriptVersionID, source?.spanID, source?.quote])
        return KeyResultProgress(id: id, keyResultID: keyResultID, observedDay: observedDay,
                                 numericValue: values.numeric, statusValue: values.status,
                                 recordedAt: now, supersedesID: nil, origin: origin, evidenceKey: evidence, source: source)
    }

    @discardableResult
    public func correctProgress(progressID: String, newNumericValue: String? = nil,
                                newStatusValue: KeyResultStatus? = nil) throws -> KeyResultProgress {
        guard let original = try db.query("SELECT * FROM key_result_progress WHERE id=?", [progressID]).first else {
            throw VoiceOSError("进展记录不存在")
        }
        let keyResultID = original["key_result_id"]!
        let target = try keyResultRow(keyResultID)
        guard try db.query("SELECT 1 AS hit FROM key_result_progress WHERE supersedes_id=? LIMIT 1", [progressID]).isEmpty else {
            throw VoiceOSError("该进展已被更正，不能再次更正")
        }
        let values = try Self.keyResultProgressValues(kind: target.kind, numericValue: newNumericValue, statusValue: newStatusValue)
        let observedDay = original["observed_day"]!
        let now = TimestampFormatting.iso.string(from: Date())
        let id = UUID().uuidString
        // 更正值由用户给出；出处与证据保留在原记录，不复制以免重复占用 evidence_key。
        try db.execute("""
        INSERT INTO key_result_progress(id,key_result_id,observed_day,numeric_value,status_value,recorded_at,supersedes_id,origin)
        VALUES(?,?,?,?,?,?,?,'manual')
        """, [id, keyResultID, observedDay, values.numeric, values.status?.rawValue, now, progressID])
        return KeyResultProgress(id: id, keyResultID: keyResultID, observedDay: observedDay,
                                 numericValue: values.numeric, statusValue: values.status,
                                 recordedAt: now, supersedesID: progressID, origin: .manual,
                                 evidenceKey: nil, source: nil)
    }

    public func progressHistory(keyResultID: String) throws -> [KeyResultProgress] {
        try db.query("SELECT * FROM key_result_progress WHERE key_result_id=? ORDER BY observed_day,recorded_at,rowid", [keyResultID]).map(Self.keyResultProgress)
    }

    public func currentValue(keyResultID: String) throws -> KeyResultCurrent {
        try derivedKeyResultValue(keyResultID: keyResultID, throughDay: nil)
    }

    public func valueAsOf(keyResultID: String, day: String) throws -> KeyResultCurrent {
        try derivedKeyResultValue(keyResultID: keyResultID, throughDay: day)
    }

    private func requireKeyResultGoal(_ goalID: String) throws {
        guard let row = try db.query("SELECT kind,nature FROM actions WHERE id=?", [goalID]).first else {
            throw VoiceOSError("目标不存在")
        }
        guard row["kind"] == "opportunity", row["nature"] == "goal" else {
            throw VoiceOSError("该行动不是目标，不能维护关键结果")
        }
    }

    private func keyResultRow(_ id: String) throws -> (goalID: String, kind: KeyResultKind, startValue: String?) {
        guard let row = try db.query("SELECT goal_id,kind,start_value FROM key_results WHERE id=?", [id]).first else {
            throw VoiceOSError("关键结果不存在")
        }
        guard let kind = KeyResultKind(rawValue: row["kind"] ?? "") else { throw VoiceOSError("关键结果类型无效") }
        return (row["goal_id"]!, kind, row["start_value"])
    }

    private func derivedKeyResultValue(keyResultID: String, throughDay day: String?) throws -> KeyResultCurrent {
        let target = try keyResultRow(keyResultID)
        let rows = try db.query("SELECT * FROM key_result_progress WHERE key_result_id=? ORDER BY observed_day,recorded_at,rowid", [keyResultID])
        let superseded = Set(rows.compactMap { $0["supersedes_id"] })
        var latest: [String: String]?
        for row in rows where !superseded.contains(row["id"]!) {
            if let day, row["observed_day"]! > day { continue }
            latest = row
        }
        guard let latest else {
            // 无有效进展：数值型回到起始值，完成状态型视为未完成。
            return KeyResultCurrent(numericValue: target.kind == .numeric ? target.startValue : nil,
                                    statusValue: target.kind == .status ? .open : nil,
                                    observedDay: nil, origin: nil, progressID: nil)
        }
        return KeyResultCurrent(numericValue: latest["numeric_value"],
                                statusValue: latest["status_value"].flatMap { KeyResultStatus(rawValue: $0) },
                                observedDay: latest["observed_day"],
                                origin: latest["origin"].flatMap { ProgressOrigin(rawValue: $0) },
                                progressID: latest["id"])
    }

    private static func keyResultValidDay(_ text: String) -> Bool {
        guard let date = TimestampFormatting.dayDate(text) else { return false }
        return TimestampFormatting.dayString(date) == text
    }

    private static func keyResultValues(kind: KeyResultKind, startValue: String?, targetValue: String?) throws -> (start: String?, target: String?) {
        switch kind {
        case .status:
            return (nil, nil)
        case .numeric:
            guard let start = startValue.flatMap(KeyResult.normalizeDecimal),
                  let target = targetValue.flatMap(KeyResult.normalizeDecimal) else {
                throw VoiceOSError("数值型关键结果需要合法的起始值和目标值")
            }
            return (start, target)
        }
    }

    private static func keyResultProgressValues(kind: KeyResultKind, numericValue: String?, statusValue: KeyResultStatus?) throws -> (numeric: String?, status: KeyResultStatus?) {
        switch kind {
        case .numeric:
            guard let numeric = numericValue.flatMap(KeyResult.normalizeDecimal) else {
                throw VoiceOSError("数值型关键结果需要合法数值")
            }
            return (numeric, nil)
        case .status:
            guard let status = statusValue else { throw VoiceOSError("完成状态型关键结果需要状态") }
            return (nil, status)
        }
    }

    private static func keyResult(_ row: [String: String]) throws -> KeyResult {
        guard let kind = KeyResultKind(rawValue: row["kind"] ?? "") else { throw VoiceOSError("关键结果类型无效") }
        return KeyResult(id: row["id"]!, goalID: row["goal_id"]!, title: row["title"]!, kind: kind,
                         unit: row["unit"], startValue: row["start_value"], targetValue: row["target_value"],
                         position: Int(row["position"]!)!, createdAt: row["created_at"]!, archivedAt: row["archived_at"])
    }

    private static func keyResultProgress(_ row: [String: String]) throws -> KeyResultProgress {
        guard let origin = ProgressOrigin(rawValue: row["origin"] ?? "") else { throw VoiceOSError("进展来源无效") }
        let source: MaterialNote.Anchor?
        if let sourceID = row["source_id"], let quote = row["quote"] {
            source = MaterialNote.Anchor(quote: quote, sourceID: sourceID,
                                         transcriptVersionID: row["transcript_version_id"], spanID: row["span_id"])
        } else {
            source = nil
        }
        return KeyResultProgress(id: row["id"]!, keyResultID: row["key_result_id"]!, observedDay: row["observed_day"]!,
                                 numericValue: row["numeric_value"],
                                 statusValue: row["status_value"].flatMap { KeyResultStatus(rawValue: $0) },
                                 recordedAt: row["recorded_at"]!, supersedesID: row["supersedes_id"],
                                 origin: origin, evidenceKey: row["evidence_key"], source: source)
    }
}