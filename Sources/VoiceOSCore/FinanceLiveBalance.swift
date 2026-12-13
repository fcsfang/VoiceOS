import Foundation

public struct FinanceRecentEntry: Identifiable, Sendable {
    public let id: String
    public let day: String
    public let title: String
    public let account: String?
    public let cents: Int64
    public let canUndo: Bool
}

extension VoiceOSStore {
    /// 只推算最后一次核对之后的账户变动，永不回写原始观测。
    public func financeLiveBalance(_ observation: FinanceBalanceObservation, kind: FinanceAccountKind,
                                   through day: String = TimestampFormatting.dayString(Date())) throws -> FinanceBalanceObservation {
        guard kind == .cash || kind == .liability,
              let checked = TimestampFormatting.parse(observation.recordedAt) else { return observation }
        let rows = try db.query("""
        SELECT day,occurred_at,amount_cents FROM finance_transactions t
        WHERE payment_account=? AND day BETWEEN ? AND ?
          AND NOT EXISTS (SELECT 1 FROM finance_transaction_pairs p WHERE p.status='confirmed'
              AND p.kind='samePurchase' AND p.second_transaction_id=t.transaction_id)
        """, [observation.accountID, observation.day, day])
        var amount = observation.amountCents
        for row in rows {
            if row["day"] == observation.day {
                guard TimestampFormatting.dayString(checked) == observation.day,
                      let stamp = row["occurred_at"].flatMap(TimestampFormatting.parse), stamp > checked else { continue }
            }
            guard let delta = row["amount_cents"].flatMap(Int64.init) else { continue }
            let (value, overflow) = kind == .liability
                ? abs(amount).subtractingReportingOverflow(delta) : amount.addingReportingOverflow(delta)
            guard !overflow, value != .min else { throw VoiceOSError("余额超出范围") }
            amount = value
        }
        return FinanceBalanceObservation(id: observation.id, accountID: observation.accountID, day: observation.day,
            amountCents: amount, source: observation.source, recordedAt: observation.recordedAt)
    }

    public func financeRecentEntries() throws -> [FinanceRecentEntry] {
        try db.query("""
        SELECT t.*, a.name AS account_name FROM finance_transactions t
        LEFT JOIN finance_accounts a ON a.id=t.payment_account
        WHERE NOT EXISTS (SELECT 1 FROM finance_transaction_pairs p WHERE p.status='confirmed'
            AND p.kind='samePurchase' AND p.second_transaction_id=t.transaction_id)
        ORDER BY t.day DESC,t.imported_at DESC,t.rowid DESC LIMIT 6
        """).map { row in
            let t = try Self.financeTransaction(row)
            return FinanceRecentEntry(id: t.transactionID, day: t.day, title: t.detail ?? t.category,
                account: row["account_name"], cents: t.amountCents,
                canUndo: row["channel"] == "manual" && row["occurred_at"] != nil)
        }
    }

    public func undoFinanceEntry(_ id: String) throws {
        try db.transaction {
            guard try db.query("""
            SELECT 1 FROM finance_transactions WHERE transaction_id=? AND channel='manual' AND occurred_at IS NOT NULL
            """, [id]).first != nil else { throw VoiceOSError("仅可撤销本次补录的流水") }
            try db.execute("""
            DELETE FROM finance_transaction_pairs WHERE status='suggested'
              AND (first_transaction_id=? OR second_transaction_id=?)
            """, [id,id])
            do {
                try db.execute("DELETE FROM finance_transactions WHERE transaction_id=?", [id])
            } catch { throw VoiceOSError("此流水已有配对或修改记录，无法直接撤销") }
        }
    }
}
