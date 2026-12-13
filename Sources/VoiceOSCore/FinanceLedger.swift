import Foundation

public enum FinanceTransactionKind: String, Codable, Sendable {
    case income, expense, transfer, refund
}

public struct FinanceTransaction: Equatable, Sendable {
    public let transactionID: String
    public let day: String
    public let kind: FinanceTransactionKind
    public let amountCents: Int64
    public let category: String
    public let originalTransactionID: String?
    public let detail: String?

    init(transactionID: String, day: String, kind: FinanceTransactionKind, amountCents: Int64,
         category: String, originalTransactionID: String? = nil, detail: String? = nil) {
        self.transactionID = transactionID
        self.day = day
        self.kind = kind
        self.amountCents = amountCents
        self.category = category
        self.originalTransactionID = originalTransactionID
        self.detail = detail
    }
}

public struct FinanceImportIssue: Equatable, Sendable {
    public let line: Int
    public let reason: String
}

public struct FinanceImportPreflight: Equatable, Sendable {
    /// 可入库的新行数，不含重复行。
    public let importableCount: Int
    /// 同 ID 同内容的重复行数，含本批内重复与已入库重复。
    public let duplicateCount: Int
    public let issues: [FinanceImportIssue]
    /// 整批级错误：表头不符或同 ID 核心字段冲突。
    public let blockingError: String?
    /// 证据充分的跨平台配对建议；确认前不改变任何统计口径。
    public let pairSuggestions: [FinancePairSuggestion]
    public var canImport: Bool { blockingError == nil && issues.isEmpty }

    init(importableCount: Int, duplicateCount: Int, issues: [FinanceImportIssue],
         blockingError: String?, pairSuggestions: [FinancePairSuggestion] = []) {
        self.importableCount = importableCount
        self.duplicateCount = duplicateCount
        self.issues = issues
        self.blockingError = blockingError
        self.pairSuggestions = pairSuggestions
    }
}

public struct FinanceImportResult: Equatable, Sendable {
    public let insertedCount: Int
    public let duplicateCount: Int
}

public struct FinanceMonthlyTotals: Equatable, Codable, Sendable {
    public let incomeCents: Int64
    public let expenseCents: Int64
}

public struct FinanceMonthSettings: Equatable, Sendable {
    public let month: String
    public let budgetCents: Int64?
    public let savingsGoalCents: Int64?
    public let updatedAt: String
}

/// 账单 CSV 的解析、金额换算与月份键规则；纯函数，不触库。
public enum FinanceLedger {
    /// 现行收支账本和资金预留均以人民币记账。
    public static let currency = "CNY"

    static let header = "transaction_id,date,kind,amount,category"

    struct ParsedRow {
        let line: Int
        let transaction: FinanceTransaction
    }

    struct ParseResult {
        var rows: [ParsedRow] = []
        var issues: [FinanceImportIssue] = []
        var blockingError: String?
        var channel: FinanceTransactionChannel = .genericCSV
    }

    static func parse(_ csv: String) -> ParseResult {
        var result = ParseResult()
        var text = csv
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        text = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.blockingError = "账单为空，缺少表头"
            return result
        }
        let lines = text.components(separatedBy: "\n")
        guard lines[0].trimmingCharacters(in: .whitespaces) == header else {
            return FinancePaymentStatement.parse(text)
        }
        var firstById: [String: FinanceTransaction] = [:]
        for (index, line) in lines.enumerated() where index > 0 {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            let lineNumber = index + 1
            let fields = trimmed.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard fields.count == 5 else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "列数不是 5 列"))
                continue
            }
            guard !fields[0].isEmpty else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "交易标识为空"))
                continue
            }
            let day = fields[1]
            guard let date = TimestampFormatting.dayDate(day), TimestampFormatting.dayString(date) == day else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "日期不合法（应为 YYYY-MM-DD）"))
                continue
            }
            guard let kind = FinanceTransactionKind(rawValue: fields[2]) else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "类型不合法（应为 income/expense/transfer/refund）"))
                continue
            }
            guard !fields[3].isEmpty else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "金额为空"))
                continue
            }
            guard let cents = cents(from: fields[3]) else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "金额不合法（不接受千分位或科学计数，最多两位小数）"))
                continue
            }
            let signOK: Bool
            switch kind {
            case .income, .refund: signOK = cents > 0
            case .expense: signOK = cents < 0
            case .transfer: signOK = cents != 0
            }
            guard signOK else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "金额符号与类型不一致"))
                continue
            }
            guard !fields[4].isEmpty else {
                result.issues.append(FinanceImportIssue(line: lineNumber, reason: "类别为空"))
                continue
            }
            let transaction = FinanceTransaction(transactionID: fields[0], day: day, kind: kind,
                                                 amountCents: cents, category: fields[4])
            if let existing = firstById[transaction.transactionID] {
                if existing != transaction {
                    result.blockingError = "交易 \(transaction.transactionID) 在同一账单内内容不一致"
                }
            } else {
                firstById[transaction.transactionID] = transaction
            }
            result.rows.append(ParsedRow(line: lineNumber, transaction: transaction))
        }
        return result
    }

    /// 两位小数以内的十进制文本转整数分；拒绝千分位、科学计数与更多小数位。
    public static func cents(from text: String) -> Int64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard trimmed.range(of: #"^[+-]?[0-9]+(?:\.[0-9]{1,2})?$"#, options: .regularExpression) != nil else { return nil }
        var body = Substring(trimmed)
        let negative = body.first == "-"
        if body.first == "-" || body.first == "+" { body = body.dropFirst() }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        guard let whole = Int64(parts[0]), whole <= (Int64.max - 99) / 100 else { return nil }
        var cents = whole * 100
        if parts.count == 2 {
            let fraction = parts[1].count == 1 ? String(parts[1]) + "0" : String(parts[1])
            guard let value = Int64(fraction) else { return nil }
            cents += value
        }
        return negative ? -cents : cents
    }

    /// 整数分转展示文本：千分位分组、固定两位小数（如 "1,234.56"）。
    public static func formatAmount(cents: Int64) -> String {
        let sign = cents < 0 ? "-" : ""
        let magnitude = cents.magnitude
        let whole = magnitude / 100
        let fraction = magnitude % 100
        var grouped = ""
        for (offset, digit) in String(whole).reversed().enumerated() {
            if offset > 0 && offset % 3 == 0 { grouped.append(",") }
            grouped.append(digit)
        }
        return sign + String(grouped.reversed()) + "." + (fraction < 10 ? "0\(fraction)" : "\(fraction)")
    }

    static func validMonthKey(_ text: String) -> Bool {
        guard let date = TimestampFormatting.monthDate(text) else { return false }
        return TimestampFormatting.monthString(date) == text
    }

    static func nextMonthKey(_ month: String) -> String? {
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let number = Int(parts[1]), (1...12).contains(number) else {
            return nil
        }
        return number == 12 ? "\(year + 1)-01" : String(format: "%04d-%02d", year, number + 1)
    }
}

private struct StoredFinanceRecord {
    let transaction: FinanceTransaction
    let channel: String
    let confirmedOwnTransfer: Bool

    func matchesImportedKind(_ kind: FinanceTransactionKind) -> Bool {
        if transaction.kind == kind { return true }
        // Confirmation turns both legs into transfers. Preserve the imported
        // signed amount and day checks while accepting the original CSV kind.
        return confirmedOwnTransfer && transaction.kind == .transfer
            && (kind == .expense || kind == .income)
    }
}

private struct FinanceImportPlan {
    let preflight: FinanceImportPreflight
    let newRows: [FinanceTransaction]
    let detailUpdates: [(transactionID: String, detail: String)]
    let channelBackfills: [(transactionID: String, channel: FinanceTransactionChannel)]
    let channel: FinanceTransactionChannel
}

extension VoiceOSStore {
    public func preflightFinanceCSV(_ csv: String, pairWindowDays: Int = 3) throws -> FinanceImportPreflight {
        try financeImportPlan(csv, pairWindowDays: pairWindowDays).preflight
    }

    /// 整批导入：任一行无效或同 ID 核心字段冲突即整批拒绝；同 ID 同内容视为已导入。
    @discardableResult
    public func importFinanceCSV(_ csv: String, pairWindowDays: Int = 3) throws -> FinanceImportResult {
        let plan = try financeImportPlan(csv, pairWindowDays: pairWindowDays)
        guard plan.preflight.canImport else {
            let issue = plan.preflight.issues.first.map { "第 \($0.line) 行：\($0.reason)" }
            throw VoiceOSError(plan.preflight.blockingError ?? issue ?? "账单没有可导入的交易")
        }
        let now = TimestampFormatting.iso.string(from: Date())
        try db.transaction {
            for update in plan.detailUpdates {
                try db.execute("""
                UPDATE finance_transactions SET detail=? WHERE transaction_id=? AND (detail IS NULL OR detail='')
                """, [update.detail, update.transactionID])
            }
            for backfill in plan.channelBackfills {
                try db.execute("UPDATE finance_transactions SET channel=? WHERE transaction_id=? AND channel=''",
                               [backfill.channel.rawValue, backfill.transactionID])
            }
            for row in plan.newRows {
                try db.execute("""
                INSERT INTO finance_transactions(transaction_id,day,kind,amount_cents,category,imported_at,original_transaction_id,detail,channel)
                VALUES(?,?,?,?,?,?,?,?,?)
                """, [row.transactionID, row.day, row.kind.rawValue, String(row.amountCents), row.category, now,
                      row.originalTransactionID, row.detail, plan.channel.rawValue])
            }
            try financeInsertPairSuggestions(plan.preflight.pairSuggestions, createdAt: now)
        }
        return FinanceImportResult(insertedCount: plan.newRows.count, duplicateCount: plan.preflight.duplicateCount)
    }

    public func financeTransactions(inMonth month: String) throws -> [FinanceTransaction] {
        try financeTransactions(inMonth: month, countedOnly: false)
    }

    /// 同一笔消费经配对确认后只计一次；分类汇总与月度总额共用该口径。
    package func financeCountedTransactions(inMonth month: String) throws -> [FinanceTransaction] {
        try financeTransactions(inMonth: month, countedOnly: true)
    }

    private func financeTransactions(inMonth month: String, countedOnly: Bool) throws -> [FinanceTransaction] {
        let bounds = try financeMonthBounds(month)
        let counted = countedOnly ? """
        AND NOT EXISTS (SELECT 1 FROM finance_transaction_pairs paired
                        WHERE paired.status='confirmed' AND paired.kind='samePurchase'
                          AND paired.second_transaction_id=entry.transaction_id)
        """ : ""
        return try db.query("""
        SELECT entry.transaction_id,entry.day,entry.kind,entry.amount_cents,
               COALESCE(original.category,entry.category) AS category,entry.detail,
               original.transaction_id AS original_transaction_id
        FROM finance_transactions entry
        LEFT JOIN finance_transactions original ON original.transaction_id=entry.original_transaction_id AND original.kind='expense'
        WHERE entry.day>=? AND entry.day<?
        \(counted)
        ORDER BY entry.day,entry.transaction_id
        """, [bounds.start, bounds.end]).map { try Self.financeTransaction($0) }
    }

    /// 收入及支出净额（支出为负，退款为正）；转账保留记录，但不计入收支/预算/储蓄口径。
    public func financeMonthlyTotals(inMonth month: String) throws -> FinanceMonthlyTotals {
        let bounds = try financeMonthBounds(month)
        let row = try db.query("""
        SELECT COALESCE(SUM(CASE WHEN entry.kind='income' THEN entry.amount_cents END),0) AS income,
               COALESCE(SUM(CASE WHEN entry.kind IN ('expense','refund') THEN entry.amount_cents END),0) AS expense
        FROM finance_transactions entry
        WHERE entry.day>=? AND entry.day<?
          AND NOT EXISTS (SELECT 1 FROM finance_transaction_pairs paired
                          WHERE paired.status='confirmed' AND paired.kind='samePurchase'
                            AND paired.second_transaction_id=entry.transaction_id)
        """, [bounds.start, bounds.end]).first
        return FinanceMonthlyTotals(incomeCents: Int64(row?["income"] ?? "0") ?? 0,
                                    expenseCents: Int64(row?["expense"] ?? "0") ?? 0)
    }

    public func financeMonthSettings(month: String) throws -> FinanceMonthSettings? {
        guard FinanceLedger.validMonthKey(month) else { throw VoiceOSError("月份键不合法（应为 YYYY-MM）") }
        return try db.query("SELECT month,budget_cents,savings_goal_cents,updated_at FROM finance_month_settings WHERE month=?", [month]).first.map {
            FinanceMonthSettings(month: $0["month"]!, budgetCents: $0["budget_cents"].flatMap(Int64.init),
                                 savingsGoalCents: $0["savings_goal_cents"].flatMap(Int64.init), updatedAt: $0["updated_at"]!)
        }
    }

    public func setFinanceMonthSettings(month: String, budgetCents: Int64?, savingsGoalCents: Int64?) throws {
        guard FinanceLedger.validMonthKey(month) else { throw VoiceOSError("月份键不合法（应为 YYYY-MM）") }
        if let budgetCents, budgetCents < 0 { throw VoiceOSError("月预算不能为负") }
        if let savingsGoalCents, savingsGoalCents < 0 { throw VoiceOSError("储蓄目标不能为负") }
        let now = TimestampFormatting.iso.string(from: Date())
        try db.execute("""
        INSERT INTO finance_month_settings(month,budget_cents,savings_goal_cents,updated_at) VALUES(?,?,?,?)
        ON CONFLICT(month) DO UPDATE SET budget_cents=excluded.budget_cents,savings_goal_cents=excluded.savings_goal_cents,updated_at=excluded.updated_at
        """, [month, budgetCents.map { String($0) }, savingsGoalCents.map { String($0) }, now])
    }

    private func financeImportPlan(_ csv: String, pairWindowDays: Int) throws -> FinanceImportPlan {
        try FinancePairing.validate(windowDays: pairWindowDays)
        let parsed = FinanceLedger.parse(csv)
        guard parsed.blockingError == nil else {
            return FinanceImportPlan(preflight: FinanceImportPreflight(importableCount: 0, duplicateCount: 0,
                                                                       issues: parsed.issues, blockingError: parsed.blockingError),
                                     newRows: [], detailUpdates: [], channelBackfills: [], channel: parsed.channel)
        }
        var firstById: [String: FinanceTransaction] = [:]
        var candidates: [FinanceTransaction] = []
        var batchDuplicates = 0
        for row in parsed.rows {
            if firstById[row.transaction.transactionID] != nil {
                batchDuplicates += 1
            } else {
                firstById[row.transaction.transactionID] = row.transaction
                candidates.append(row.transaction)
            }
        }
        let stored = try storedFinanceRows(ids: candidates.map(\.transactionID))
        let noteEdited = try financeNoteEditedIDs(in: candidates.map(\.transactionID))
        var newRows: [FinanceTransaction] = []
        var detailUpdates: [(transactionID: String, detail: String)] = []
        var channelBackfills: [(transactionID: String, channel: FinanceTransactionChannel)] = []
        var storedDuplicates = 0
        for transaction in candidates {
            if let existing = stored[transaction.transactionID] {
                guard existing.transaction.day == transaction.day,
                      existing.matchesImportedKind(transaction.kind),
                      existing.transaction.amountCents == transaction.amountCents else {
                    return FinanceImportPlan(preflight: FinanceImportPreflight(importableCount: 0,
                                                                               duplicateCount: batchDuplicates + storedDuplicates,
                                                                               issues: parsed.issues,
                                                                               blockingError: "交易 \(transaction.transactionID) 与已导入交易内容不一致"),
                                             newRows: [], detailUpdates: [], channelBackfills: [], channel: parsed.channel)
                }
                storedDuplicates += 1
                if !noteEdited.contains(transaction.transactionID),
                   (existing.transaction.detail ?? "").isEmpty,
                   let detail = transaction.detail, !detail.isEmpty {
                    detailUpdates.append((transaction.transactionID, detail))
                }
                if existing.channel.isEmpty {
                    channelBackfills.append((transaction.transactionID, parsed.channel))
                }
            } else {
                newRows.append(transaction)
            }
        }
        let suggestions = try financePairSuggestions(newRows: newRows, newChannel: parsed.channel,
                                                     windowDays: pairWindowDays)
        return FinanceImportPlan(preflight: FinanceImportPreflight(importableCount: newRows.count,
                                                                   duplicateCount: batchDuplicates + storedDuplicates,
                                                                   issues: parsed.issues, blockingError: nil,
                                                                   pairSuggestions: suggestions),
                                 newRows: newRows, detailUpdates: detailUpdates,
                                 channelBackfills: channelBackfills, channel: parsed.channel)
    }

    private func storedFinanceRows(ids: [String]) throws -> [String: StoredFinanceRecord] {
        var stored: [String: StoredFinanceRecord] = [:]
        for start in stride(from: 0, to: ids.count, by: 400) {
            let chunk = Array(ids[start..<min(start + 400, ids.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            let rows = try db.query("""
            SELECT transaction_id,day,kind,amount_cents,category,original_transaction_id,detail,channel,
                   EXISTS (
                     SELECT 1 FROM finance_transaction_pairs pair
                     WHERE pair.status='confirmed' AND pair.kind='ownTransfer'
                       AND entry.transaction_id IN (pair.first_transaction_id,pair.second_transaction_id)
                   ) AS confirmed_own_transfer
            FROM finance_transactions entry WHERE transaction_id IN (\(placeholders))
            """, chunk)
            for row in rows {
                stored[row["transaction_id"]!] = StoredFinanceRecord(
                    transaction: try Self.financeTransaction(row), channel: row["channel"] ?? "",
                    confirmedOwnTransfer: row["confirmed_own_transfer"] == "1")
            }
        }
        return stored
    }

    func financeMonthBounds(_ month: String) throws -> (start: String, end: String) {
        guard FinanceLedger.validMonthKey(month), let next = FinanceLedger.nextMonthKey(month) else {
            throw VoiceOSError("月份键不合法（应为 YYYY-MM）")
        }
        return (month + "-01", next + "-01")
    }

    static func financeTransaction(_ row: [String: String]) throws -> FinanceTransaction {
        guard let kind = FinanceTransactionKind(rawValue: row["kind"] ?? ""),
              let cents = Int64(row["amount_cents"] ?? "") else {
            throw VoiceOSError("财务交易记录损坏")
        }
        return FinanceTransaction(transactionID: row["transaction_id"]!, day: row["day"]!, kind: kind,
                                  amountCents: cents, category: row["category"]!, originalTransactionID: row["original_transaction_id"], detail: row["detail"])
    }
}
