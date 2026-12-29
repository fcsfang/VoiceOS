import Foundation

/// 平台原始统计，转出是支出的一部分。缺项为 nil，禁止用月报生成交易。
public struct FinanceChannelStatement: Codable, Equatable, Sendable {
    public let month: String
    public let channel: String
    public let incomeCents: Int64?
    public let expenseCents: Int64?
    public let transferOutCents: Int64?
    public let source: String
    public let note: String?
}

package struct FinanceSpendingEntry: Sendable {
    package let transaction: FinanceTransaction
    package let channel: String
    package let pending: Bool
}

extension VoiceOSStore {
    /// 同渠道同月只保留一份来源明确的月报。重复导入原记录不会产生副本。
    public func saveFinanceChannelStatements(_ reports: [FinanceChannelStatement]) throws {
        try db.transaction {
            var keys = Set<[String]>()
            for report in reports {
                let channel = report.channel.trimmingCharacters(in: .whitespacesAndNewlines)
                guard FinanceLedger.validMonthKey(report.month), !channel.isEmpty,
                      !report.source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      keys.insert([report.month, channel]).inserted else { throw VoiceOSError("渠道月报缺少来源、月份无效或记录重复") }
                try db.execute("""
                INSERT INTO finance_channel_statements(month,channel,income_cents,expense_cents,transfer_out_cents,source,note)
                VALUES(?,?,?,?,?,?,?)
                ON CONFLICT(month,channel) DO UPDATE SET income_cents=excluded.income_cents,
                  expense_cents=excluded.expense_cents,transfer_out_cents=excluded.transfer_out_cents,
                  source=excluded.source,note=excluded.note
                """, [report.month, channel, report.incomeCents.map(String.init), report.expenseCents.map(String.init),
                      report.transferOutCents.map(String.init), report.source, report.note])
            }
        }
    }

    public func financeChannelStatements() throws -> [FinanceChannelStatement] {
        try db.query("SELECT * FROM finance_channel_statements ORDER BY month DESC,channel").map { row in
            guard let month = row["month"], let channel = row["channel"], let source = row["source"] else {
                throw VoiceOSError("月报记录不完整")
            }
            return FinanceChannelStatement(month: month, channel: channel,
                incomeCents: row["income_cents"].flatMap(Int64.init), expenseCents: row["expense_cents"].flatMap(Int64.init),
                transferOutCents: row["transfer_out_cents"].flatMap(Int64.init), source: source, note: row["note"])
        }
    }

    /// 已确认的重复消费只保留主记录。待配对的两侧都留给用户核对，不计入已核对收支。
    package func financeSpendingEntries(month: String) throws -> [FinanceSpendingEntry] {
        let bounds = try financeMonthBounds(month)
        let rows = try db.query("""
        SELECT t.transaction_id,t.channel,a.name AS account
        FROM finance_transactions t LEFT JOIN finance_accounts a ON t.payment_account=a.id
        WHERE t.day>=? AND t.day<?
        """, [bounds.start, bounds.end])
        var channels: [String: String] = [:]
        for row in rows {
            guard let id = row["transaction_id"] else { continue }
            switch FinanceTransactionChannel(rawValue: row["channel"] ?? "") {
            case .wechat: channels[id] = "微信"
            case .alipay: channels[id] = "支付宝"
            default:
                let source = row["channel"] ?? ""
                let known = ["交通银行", "招商银行", "美团月付", "京东白条", "抖音月付"]
                channels[id] = row["account"] ?? (known.contains(source) ? source : (source == "manual" ? "手动记账" : "其他导入"))
            }
        }
        let pending = Set(try financeTransactionPairs(status: .suggested).flatMap { [$0.firstTransactionID, $0.secondTransactionID] })
        return try financeCountedTransactions(inMonth: month).map {
            FinanceSpendingEntry(transaction: $0, channel: channels[$0.transactionID] ?? "其他",
                                 pending: pending.contains($0.transactionID))
        }
    }
}
