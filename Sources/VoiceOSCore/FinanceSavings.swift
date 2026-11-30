import Foundation

public enum FinanceSavingsSuggestionState: String, Sendable {
    case pending, adopted, dismissed
}

/// 当月净结余到一条储蓄关键结果的一次观测；(month, keyResultID) 唯一标识。
public struct FinanceSavingsSuggestion: Identifiable, Equatable, Sendable {
    public let id: String
    public let month: String
    public let keyResultID: String
    public let amountCents: Int64
    public let state: FinanceSavingsSuggestionState
    /// 建议当前负责的进展行：更正建议用它定位被更正的观测，采纳时再推进到新行。
    public let correctsProgressID: String?
    public let createdAt: String
    public let updatedAt: String
}

/// 净结余分与关键结果元文本的换算、月末观测日；纯函数，不触库。
public enum FinanceSavings {
    /// 整数分转规范十进制元文本："650000" → "6500"，"-12345" → "-123.45"。
    public static func yuanText(cents: Int64) -> String {
        let sign = cents < 0 ? "-" : ""
        let magnitude = cents.magnitude
        let whole = magnitude / 100
        let hundredths = magnitude % 100
        guard hundredths != 0 else { return sign + String(whole) }
        return sign + String(whole) + "." + (hundredths < 10 ? "0\(hundredths)" : String(hundredths))
    }

    /// 月份键对应月份的最后一个本地日，作为该月的观测日。
    public static func monthEndDay(_ month: String) -> String? {
        guard let start = TimestampFormatting.monthDate(month) else { return nil }
        let calendar = Calendar.current
        guard let days = calendar.range(of: .day, in: .month, for: start) else { return nil }
        var components = calendar.dateComponents([.year, .month], from: start)
        components.day = days.count
        guard let end = calendar.date(from: components) else { return nil }
        return TimestampFormatting.dayString(end)
    }
}

extension VoiceOSStore {
    /// 生成或刷新 (month, keyResultID) 的储蓄建议：待确认时刷新金额；已采纳且金额未变时复用；
    /// 金额变化时转为一条更正建议；已忽略的在重新生成时保持忽略，等用户显式重新邀请。
    @discardableResult
    public func suggestFinanceSavings(month: String, keyResultID: String) throws -> FinanceSavingsSuggestion {
        guard FinanceLedger.validMonthKey(month) else { throw VoiceOSError("月份键不合法（应为 YYYY-MM）") }
        guard let keyResult = try db.query("SELECT kind,archived_at FROM key_results WHERE id=?", [keyResultID]).first else {
            throw VoiceOSError("关键结果不存在")
        }
        guard keyResult["kind"] == KeyResultKind.numeric.rawValue else {
            throw VoiceOSError("储蓄建议只支持数值型关键结果")
        }
        guard keyResult["archived_at"] == nil else { throw VoiceOSError("关键结果已归档") }

        let totals = try financeMonthlyTotals(inMonth: month)
        let cents = totals.incomeCents + totals.expenseCents
        let amountText = FinanceSavings.yuanText(cents: cents)
        let now = Self.now()

        guard let row = try db.query("SELECT * FROM finance_savings_suggestions WHERE month=? AND key_result_id=?",
                                     [month, keyResultID]).first else {
            let id = UUID().uuidString
            try db.execute("""
            INSERT INTO finance_savings_suggestions(id,month,key_result_id,amount_cents,state,corrects_progress_id,created_at,updated_at)
            VALUES(?,?,?,?,'pending',NULL,?,?)
            """, [id, month, keyResultID, String(cents), now, now])
            return FinanceSavingsSuggestion(id: id, month: month, keyResultID: keyResultID, amountCents: cents,
                                            state: .pending, correctsProgressID: nil, createdAt: now, updatedAt: now)
        }

        let suggestion = try Self.financeSavingsSuggestion(row)
        switch suggestion.state {
        case .pending:
            // 账本回到建议负责的进展值时，这场尚未采纳的更正不再需要。
            if let progress = try financeSavingsGovernedProgress(suggestion),
               let value = progress.numericValue, Self.financeSavingsDecimalEqual(value, amountText) {
                try db.execute("UPDATE finance_savings_suggestions SET state='adopted',amount_cents=?,updated_at=? WHERE id=?",
                               [String(cents), now, suggestion.id])
                return FinanceSavingsSuggestion(id: suggestion.id, month: month, keyResultID: keyResultID,
                                                amountCents: cents, state: .adopted,
                                                correctsProgressID: suggestion.correctsProgressID,
                                                createdAt: suggestion.createdAt, updatedAt: now)
            }
            guard suggestion.amountCents != cents else { return suggestion }
            try db.execute("UPDATE finance_savings_suggestions SET amount_cents=?,updated_at=? WHERE id=?",
                           [String(cents), now, suggestion.id])
            return FinanceSavingsSuggestion(id: suggestion.id, month: month, keyResultID: keyResultID,
                                            amountCents: cents, state: .pending,
                                            correctsProgressID: suggestion.correctsProgressID,
                                            createdAt: suggestion.createdAt, updatedAt: now)
        case .adopted:
            let current = try currentValue(keyResultID: keyResultID)
            if let value = current.numericValue, Self.financeSavingsDecimalEqual(value, amountText) {
                return suggestion
            }
            let progress = try financeSavingsGovernedProgress(suggestion)
                ?? financeSavingsLedgerProgress(month: month, keyResultID: keyResultID)
            try db.execute("""
            UPDATE finance_savings_suggestions SET state='pending',amount_cents=?,corrects_progress_id=?,updated_at=? WHERE id=?
            """, [String(cents), progress?.id, now, suggestion.id])
            return FinanceSavingsSuggestion(id: suggestion.id, month: month, keyResultID: keyResultID,
                                            amountCents: cents, state: .pending,
                                            correctsProgressID: progress?.id,
                                            createdAt: suggestion.createdAt, updatedAt: now)
        case .dismissed:
            return suggestion
        }
    }

    /// 采纳后进入进展历史：首次采纳记录月末观测，更正建议落在原观测上并保留 supersede 链；
    /// 重复采纳由证据键收敛到同一条进展。
    @discardableResult
    public func adoptFinanceSavingsSuggestion(id: String) throws -> KeyResultProgress {
        try db.transaction {
            guard let row = try db.query("SELECT * FROM finance_savings_suggestions WHERE id=?", [id]).first else {
                throw VoiceOSError("储蓄建议不存在")
            }
            let suggestion = try Self.financeSavingsSuggestion(row)
            let evidenceKey = Self.financeSavingsEvidenceKey(month: suggestion.month, keyResultID: suggestion.keyResultID)
            switch suggestion.state {
            case .adopted:
                if let progress = try financeSavingsGovernedProgress(suggestion)
                    ?? financeSavingsLedgerProgress(month: suggestion.month, keyResultID: suggestion.keyResultID) {
                    return progress
                }
                throw VoiceOSError("已采纳的储蓄建议缺少对应进展")
            case .dismissed:
                throw VoiceOSError("储蓄建议已忽略，不能采纳")
            case .pending:
                let amountText = FinanceSavings.yuanText(cents: suggestion.amountCents)
                let progress: KeyResultProgress
                if let progressID = suggestion.correctsProgressID {
                    progress = try correctProgress(progressID: progressID, newNumericValue: amountText)
                } else {
                    guard let observedDay = FinanceSavings.monthEndDay(suggestion.month) else {
                        throw VoiceOSError("月份键不合法（应为 YYYY-MM）")
                    }
                    progress = try recordProgress(keyResultID: suggestion.keyResultID, observedDay: observedDay,
                                                  numericValue: amountText, origin: .financeReview, evidenceKey: evidenceKey)
                }
                try db.execute("UPDATE finance_savings_suggestions SET state='adopted',corrects_progress_id=?,updated_at=? WHERE id=?",
                               [progress.id, Self.now(), id])
                return progress
            }
        }
    }

    public func financeSavingsSuggestion(month: String, keyResultID: String) throws -> FinanceSavingsSuggestion? {
        guard FinanceLedger.validMonthKey(month) else { throw VoiceOSError("月份键不合法（应为 YYYY-MM）") }
        return try db.query("SELECT * FROM finance_savings_suggestions WHERE month=? AND key_result_id=?",
                            [month, keyResultID]).first.map { try Self.financeSavingsSuggestion($0) }
    }

    /// 建议当前负责的进展行；拒绝建议时它仍是下一次更正的落点。
    private func financeSavingsGovernedProgress(_ suggestion: FinanceSavingsSuggestion) throws -> KeyResultProgress? {
        guard let id = suggestion.correctsProgressID else { return nil }
        return try progressHistory(keyResultID: suggestion.keyResultID).first { $0.id == id }
    }

    /// 建议行丢失指针时，用证据键找回首次采纳写入的进展。
    private func financeSavingsLedgerProgress(month: String, keyResultID: String) throws -> KeyResultProgress? {
        let evidence = Self.financeSavingsEvidenceKey(month: month, keyResultID: keyResultID)
        return try progressHistory(keyResultID: keyResultID).first { $0.evidenceKey == evidence }
    }

    private static func financeSavingsEvidenceKey(month: String, keyResultID: String) -> String {
        "finance:\(month):\(keyResultID)"
    }

    private static func financeSavingsDecimalEqual(_ lhs: String, _ rhs: String) -> Bool {
        KeyResult.compareDecimal(lhs, rhs) == .orderedSame
    }

    private static func financeSavingsSuggestion(_ row: [String: String]) throws -> FinanceSavingsSuggestion {
        guard let id = row["id"], let month = row["month"], let keyResultID = row["key_result_id"],
              let cents = row["amount_cents"].flatMap(Int64.init),
              let state = FinanceSavingsSuggestionState(rawValue: row["state"] ?? ""),
              let createdAt = row["created_at"], let updatedAt = row["updated_at"] else {
            throw VoiceOSError("储蓄建议记录损坏")
        }
        return FinanceSavingsSuggestion(id: id, month: month, keyResultID: keyResultID, amountCents: cents,
                                        state: state, correctsProgressID: row["corrects_progress_id"],
                                        createdAt: createdAt, updatedAt: updatedAt)
    }
}