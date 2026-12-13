import Foundation

public enum FinanceTransactionChannel: String, Codable, Sendable, Equatable, Hashable {
    case alipay, wechat, genericCSV, manual
}

public enum FinancePairKind: String, Codable, Sendable, Equatable, Hashable {
    case samePurchase, ownTransfer
}

public enum FinancePairStatus: String, Codable, Sendable, Equatable, Hashable {
    case suggested, confirmed, rejected
}

public struct FinancePairSuggestion: Equatable, Sendable {
    public let firstTransactionID: String
    public let secondTransactionID: String
    public let kind: FinancePairKind
    public let evidence: String
}

public struct FinanceTransactionPair: Equatable, Sendable {
    public let id: String
    public let firstTransactionID: String
    public let secondTransactionID: String
    public let kind: FinancePairKind
    public let status: FinancePairStatus
    public let evidence: String
    public let createdAt: String
    public let decidedAt: String?
}

public struct FinancePairReview: Identifiable, Sendable {
    public let pair: FinanceTransactionPair
    public let first: FinanceTransactionRecord
    public let second: FinanceTransactionRecord

    public var id: String { pair.id }
}

public enum FinanceTransactionField: String, Codable, Sendable, Equatable, Hashable {
    case category, note
}

public struct FinanceTransactionEdit: Equatable, Sendable {
    public let id: String
    public let transactionID: String
    public let field: FinanceTransactionField
    public let oldValue: String?
    public let newValue: String?
    public let editedAt: String
}

public struct FinancePairSummary: Equatable, Sendable {
    public let id: String
    public let kind: FinancePairKind
    public let status: FinancePairStatus
    public let counterpartTransactionID: String
}

/// 一笔账本记录及其支付渠道与配对状态；只读，供月度与类别钻取。
public struct FinanceTransactionRecord: Equatable, Sendable {
    public let transaction: FinanceTransaction
    public let channel: FinanceTransactionChannel?
    public let pair: FinancePairSummary?
}

/// 跨平台配对只生成建议。金额相等与时间接近不足以自动确认；
/// 确认前不改变任何统计口径，确认 samePurchase 后 second 侧退出收支汇总。
enum FinancePairing {
    struct Entry {
        let transaction: FinanceTransaction
        let channel: FinanceTransactionChannel?
        let isNew: Bool
        let order: Int
    }

    static let maximumWindowDays = 30

    static func validate(windowDays: Int) throws {
        guard (0...maximumWindowDays).contains(windowDays) else {
            throw VoiceOSError("配对时间窗不合法（应为 0 到 \(maximumWindowDays) 天）")
        }
    }

    static func suggestions(newRows: [FinanceTransaction], newChannel: FinanceTransactionChannel,
                            stored: [FinanceTransaction], storedChannels: [String: String],
                            pairedIDs: Set<String>, windowDays: Int) throws -> [FinancePairSuggestion] {
        try validate(windowDays: windowDays)
        guard !newRows.isEmpty else { return [] }
        var pool: [Entry] = stored.map {
            Entry(transaction: $0, channel: FinanceTransactionChannel(rawValue: storedChannels[$0.transactionID] ?? ""),
                  isNew: false, order: 0)
        }
        pool += newRows.enumerated().map { index, transaction in
            Entry(transaction: transaction, channel: newChannel, isNew: true, order: index)
        }
        var used = pairedIDs
        var suggestions: [FinancePairSuggestion] = []
        for entry in pool where entry.isNew {
            guard !used.contains(entry.transaction.transactionID) else { continue }
            var best: (entry: Entry, kind: FinancePairKind, gap: Int)?
            for other in pool {
                guard other.transaction.transactionID != entry.transaction.transactionID,
                      !used.contains(other.transaction.transactionID) else { continue }
                if let gap = samePurchaseGap(entry, other, windowDays: windowDays),
                   best == nil || gap < best!.gap {
                    best = (other, .samePurchase, gap)
                }
            }
            for other in pool {
                guard other.transaction.transactionID != entry.transaction.transactionID,
                      !used.contains(other.transaction.transactionID) else { continue }
                if let gap = ownTransferGap(entry, other, windowDays: windowDays),
                   best == nil || gap < best!.gap || (gap == best!.gap && best!.kind == .samePurchase) {
                    best = (other, .ownTransfer, gap)
                }
            }
            guard let best else { continue }
            let ordered = order(entry, best.entry)
            suggestions.append(FinancePairSuggestion(
                firstTransactionID: ordered.first.transaction.transactionID,
                secondTransactionID: ordered.second.transaction.transactionID,
                kind: best.kind,
                evidence: evidence(ordered.first, ordered.second, kind: best.kind, gap: best.gap)))
            used.insert(entry.transaction.transactionID)
            used.insert(best.entry.transaction.transactionID)
        }
        return suggestions
    }

    private static func samePurchaseGap(_ left: Entry, _ right: Entry, windowDays: Int) -> Int? {
        guard left.transaction.kind == .expense, right.transaction.kind == .expense,
              left.transaction.amountCents == right.transaction.amountCents,
              let leftChannel = left.channel, let rightChannel = right.channel,
              leftChannel != rightChannel,
              let gap = dayGap(left.transaction.day, right.transaction.day), gap <= windowDays else { return nil }
        return gap
    }

    private static func ownTransferGap(_ left: Entry, _ right: Entry, windowDays: Int) -> Int? {
        guard left.transaction.kind != .refund, right.transaction.kind != .refund,
              left.transaction.amountCents == -right.transaction.amountCents,
              left.transaction.amountCents != 0,
              transferClue(left) || transferClue(right),
              let gap = dayGap(left.transaction.day, right.transaction.day), gap <= windowDays else { return nil }
        return gap
    }

    private static func transferClue(_ entry: Entry) -> Bool {
        if entry.transaction.kind == .transfer { return true }
        let keywords = ["转账", "提现", "充值", "还款", "零钱"]
        let text = entry.transaction.category + " " + (entry.transaction.detail ?? "")
        return keywords.contains { text.contains($0) }
    }

    private static func dayGap(_ left: String, _ right: String) -> Int? {
        guard let leftDate = TimestampFormatting.dayDate(left),
              let rightDate = TimestampFormatting.dayDate(right) else { return nil }
        return abs(Calendar(identifier: .gregorian).dateComponents([.day], from: leftDate, to: rightDate).day ?? Int.max)
    }

    /// first 是保留在统计中的一侧：已有记录优先，同一批新行按行序。
    private static func order(_ left: Entry, _ right: Entry) -> (first: Entry, second: Entry) {
        if left.channel == .manual && right.channel != .manual { return (left, right) }
        if right.channel == .manual && left.channel != .manual { return (right, left) }
        if left.isNew != right.isNew { return left.isNew ? (right, left) : (left, right) }
        if left.isNew { return left.order <= right.order ? (left, right) : (right, left) }
        return left.transaction.transactionID <= right.transaction.transactionID ? (left, right) : (right, left)
    }

    private static func evidence(_ first: Entry, _ second: Entry, kind: FinancePairKind, gap: Int) -> String {
        let amount = FinanceLedger.formatAmount(cents: Int64(first.transaction.amountCents.magnitude))
        let channels = [first.channel?.rawValue, second.channel?.rawValue].compactMap { $0 }.joined(separator: " / ")
        switch kind {
        case .samePurchase:
            return "金额相同（¥\(amount)），日期相差 \(gap) 天，\(channels) 双平台同笔消费"
        case .ownTransfer:
            return "金额相等且方向相反（¥\(amount)），日期相差 \(gap) 天，含转账线索（\(channels)）"
        }
    }
}

extension VoiceOSStore {
    public func financeTransactionEdits(transactionID: String) throws -> [FinanceTransactionEdit] {
        try db.query("""
        SELECT id,transaction_id,field,old_value,new_value,edited_at
        FROM finance_transaction_edits WHERE transaction_id=? ORDER BY edited_at,id
        """, [transactionID]).map { try Self.financeTransactionEdit($0) }
    }

    /// 返回 nil 表示新旧值相同，不产生纠错记录。
    @discardableResult
    public func setFinanceTransactionCategory(transactionID: String, category: String) throws -> FinanceTransactionEdit? {
        let category = category.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !category.isEmpty else { throw VoiceOSError("类别不能为空") }
        guard let old = try db.query("SELECT category FROM finance_transactions WHERE transaction_id=?",
                                     [transactionID]).first?["category"] else {
            throw VoiceOSError("交易不存在")
        }
        guard old != category else { return nil }
        return try recordFinanceTransactionEdit(transactionID: transactionID, field: .category,
                                               oldValue: old, newValue: category,
                                               column: "category", storedValue: category)
    }

    /// 备注存放在交易详情的 detail 列；清空写 nil。
    @discardableResult
    public func setFinanceTransactionNote(transactionID: String, note: String?) throws -> FinanceTransactionEdit? {
        let note = note.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        guard let row = try db.query("SELECT detail FROM finance_transactions WHERE transaction_id=?",
                                     [transactionID]).first else {
            throw VoiceOSError("交易不存在")
        }
        let old = row["detail"]
        guard old != note else { return nil }
        return try recordFinanceTransactionEdit(transactionID: transactionID, field: .note,
                                               oldValue: old, newValue: note,
                                               column: "detail", storedValue: note)
    }

    public func financeTransactionPairs(status: FinancePairStatus? = nil) throws -> [FinanceTransactionPair] {
        let rows: [[String: String]]
        if let status {
            rows = try db.query("""
            SELECT id,first_transaction_id,second_transaction_id,kind,status,evidence,created_at,decided_at
            FROM finance_transaction_pairs WHERE status=? ORDER BY created_at,id
            """, [status.rawValue])
        } else {
            rows = try db.query("""
            SELECT id,first_transaction_id,second_transaction_id,kind,status,evidence,created_at,decided_at
            FROM finance_transaction_pairs ORDER BY created_at,id
            """)
        }
        return try rows.map { try Self.financeTransactionPair($0) }
    }

    public func financePendingPairReviews() throws -> [FinancePairReview] {
        let pairs = try financeTransactionPairs(status: .suggested)
        guard !pairs.isEmpty else { return [] }
        let rows = try db.query("""
        SELECT transaction_id,day,kind,amount_cents,category,original_transaction_id,detail,channel
        FROM finance_transactions
        WHERE transaction_id IN (
            SELECT first_transaction_id FROM finance_transaction_pairs WHERE status='suggested'
            UNION
            SELECT second_transaction_id FROM finance_transaction_pairs WHERE status='suggested'
        )
        """)
        let records = try Dictionary(uniqueKeysWithValues: rows.map { row in
            let transaction = try Self.financeTransaction(row)
            let channel = FinanceTransactionChannel(rawValue: row["channel"] ?? "")
            return (transaction.transactionID, FinanceTransactionRecord(transaction: transaction, channel: channel, pair: nil))
        })
        return try pairs.map { pair in
            guard let first = records[pair.firstTransactionID], let second = records[pair.secondTransactionID] else {
                throw VoiceOSError("配对缺少对应交易")
            }
            return FinancePairReview(pair: pair, first: first, second: second)
        }
    }

    public func confirmFinancePair(id: String) throws -> FinanceTransactionPair {
        try decideFinancePair(id: id, decision: .confirmed)
    }

    public func rejectFinancePair(id: String) throws -> FinanceTransactionPair {
        try decideFinancePair(id: id, decision: .rejected)
    }

    /// 按月与类别钻取逐笔记录；退款的类别沿原消费类别。
    public func financeTransactionRecords(inMonth month: String,
                                          category: String? = nil) throws -> [FinanceTransactionRecord] {
        let bounds = try financeMonthBounds(month)
        let category = category.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        var arguments: [String?] = [bounds.start, bounds.end]
        var filter = ""
        if let category {
            filter = "AND COALESCE(original.category,entry.category)=?"
            arguments.append(category)
        }
        let rows = try db.query("""
        SELECT entry.transaction_id,entry.day,entry.kind,entry.amount_cents,
               COALESCE(original.category,entry.category) AS category,entry.detail,
               original.transaction_id AS original_transaction_id,entry.channel
        FROM finance_transactions entry
        LEFT JOIN finance_transactions original ON original.transaction_id=entry.original_transaction_id AND original.kind='expense'
        WHERE entry.day>=? AND entry.day<?
        \(filter)
        ORDER BY entry.day,entry.transaction_id
        """, arguments)
        let transactions = try rows.map { try Self.financeTransaction($0) }
        let ids = Set(transactions.map(\.transactionID))
        var pairByTransaction: [String: FinanceTransactionPair] = [:]
        if !ids.isEmpty {
            for pair in try financeTransactionPairs() {
                for id in [pair.firstTransactionID, pair.secondTransactionID] where ids.contains(id) {
                    if let current = pairByTransaction[id], pairRank(current) <= pairRank(pair) { continue }
                    pairByTransaction[id] = pair
                }
            }
        }
        return rows.enumerated().map { index, row in
            let transaction = transactions[index]
            let channel = FinanceTransactionChannel(rawValue: row["channel"] ?? "")
            let pair = pairByTransaction[transaction.transactionID].map {
                FinancePairSummary(id: $0.id, kind: $0.kind, status: $0.status,
                                   counterpartTransactionID: $0.firstTransactionID == transaction.transactionID
                                       ? $0.secondTransactionID : $0.firstTransactionID)
            }
            return FinanceTransactionRecord(transaction: transaction, channel: channel, pair: pair)
        }
    }

    func financePairSuggestions(newRows: [FinanceTransaction], newChannel: FinanceTransactionChannel,
                                windowDays: Int) throws -> [FinancePairSuggestion] {
        try FinancePairing.validate(windowDays: windowDays)
        guard !newRows.isEmpty else { return [] }
        let days = newRows.map(\.day).sorted()
        guard let firstDay = days.first, let lastDay = days.last,
              let lower = shiftedDay(firstDay, by: -windowDays),
              let upper = shiftedDay(lastDay, by: windowDays) else { return [] }
        let storedRows = try db.query("""
        SELECT transaction_id,day,kind,amount_cents,category,original_transaction_id,detail,channel
        FROM finance_transactions WHERE day>=? AND day<=? ORDER BY day,transaction_id
        """, [lower, upper])
        var stored: [FinanceTransaction] = []
        var channels: [String: String] = [:]
        for row in storedRows {
            stored.append(try Self.financeTransaction(row))
            channels[row["transaction_id"]!] = row["channel"] ?? ""
        }
        var pairedIDs: Set<String> = []
        for row in try db.query("SELECT first_transaction_id,second_transaction_id FROM finance_transaction_pairs") {
            if let first = row["first_transaction_id"] { pairedIDs.insert(first) }
            if let second = row["second_transaction_id"] { pairedIDs.insert(second) }
        }
        return try FinancePairing.suggestions(newRows: newRows, newChannel: newChannel, stored: stored,
                                              storedChannels: channels, pairedIDs: pairedIDs,
                                              windowDays: windowDays)
    }

    func financeInsertPairSuggestions(_ suggestions: [FinancePairSuggestion], createdAt: String) throws {
        for suggestion in suggestions {
            try db.execute("""
            INSERT INTO finance_transaction_pairs(id,first_transaction_id,second_transaction_id,kind,status,evidence,created_at)
            VALUES(?,?,?,?,?,?,?)
            ON CONFLICT(first_transaction_id,second_transaction_id) DO NOTHING
            """, [UUID().uuidString.lowercased(), suggestion.firstTransactionID, suggestion.secondTransactionID,
                  suggestion.kind.rawValue, FinancePairStatus.suggested.rawValue, suggestion.evidence, createdAt])
        }
    }

    func financeNoteEditedIDs(in transactionIDs: [String]) throws -> Set<String> {
        var edited: Set<String> = []
        for start in stride(from: 0, to: transactionIDs.count, by: 400) {
            let chunk = Array(transactionIDs[start..<min(start + 400, transactionIDs.count)])
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            for row in try db.query("""
            SELECT DISTINCT transaction_id FROM finance_transaction_edits
            WHERE field='note' AND transaction_id IN (\(placeholders))
            """, chunk) {
                if let id = row["transaction_id"] { edited.insert(id) }
            }
        }
        return edited
    }

    private func recordFinanceTransactionEdit(transactionID: String, field: FinanceTransactionField,
                                              oldValue: String?, newValue: String?,
                                              column: String, storedValue: String?) throws -> FinanceTransactionEdit {
        let edit = FinanceTransactionEdit(id: UUID().uuidString.lowercased(), transactionID: transactionID,
                                          field: field, oldValue: oldValue, newValue: newValue,
                                          editedAt: TimestampFormatting.iso.string(from: Date()))
        try db.transaction {
            try db.execute("""
            INSERT INTO finance_transaction_edits(id,transaction_id,field,old_value,new_value,edited_at)
            VALUES(?,?,?,?,?,?)
            """, [edit.id, transactionID, field.rawValue, oldValue, newValue, edit.editedAt])
            try db.execute("UPDATE finance_transactions SET \(column)=? WHERE transaction_id=?",
                           [storedValue, transactionID])
            guard db.lastChangeCount() > 0 else { throw VoiceOSError("交易不存在") }
        }
        return edit
    }

    private func decideFinancePair(id: String, decision: FinancePairStatus) throws -> FinanceTransactionPair {
        guard let row = try db.query("""
        SELECT id,first_transaction_id,second_transaction_id,kind,status,evidence,created_at,decided_at
        FROM finance_transaction_pairs WHERE id=?
        """, [id]).first else { throw VoiceOSError("配对不存在") }
        let pair = try Self.financeTransactionPair(row)
        if pair.status == decision { return pair }
        guard pair.status == .suggested else {
            throw VoiceOSError(decision == .confirmed ? "配对已拒绝，不能确认" : "配对已确认，不能拒绝")
        }
        let now = TimestampFormatting.iso.string(from: Date())
        try db.transaction {
            try db.execute("UPDATE finance_transaction_pairs SET status=?,decided_at=? WHERE id=? AND status='suggested'",
                           [decision.rawValue, now, id])
            guard db.lastChangeCount() > 0 else { throw VoiceOSError("配对状态已变化") }
            if decision == .confirmed, pair.kind == .ownTransfer {
                try db.execute("UPDATE finance_transactions SET kind='transfer' WHERE transaction_id IN (?,?)",
                               [pair.firstTransactionID, pair.secondTransactionID])
            }
        }
        guard let updated = try db.query("""
        SELECT id,first_transaction_id,second_transaction_id,kind,status,evidence,created_at,decided_at
        FROM finance_transaction_pairs WHERE id=?
        """, [id]).first else { throw VoiceOSError("配对记录损坏") }
        return try Self.financeTransactionPair(updated)
    }

    private func pairRank(_ pair: FinanceTransactionPair) -> Int {
        switch pair.status {
        case .confirmed: return 0
        case .suggested: return 1
        case .rejected: return 2
        }
    }

    private func shiftedDay(_ day: String, by days: Int) -> String? {
        guard let date = TimestampFormatting.dayDate(day),
              let shifted = Calendar(identifier: .gregorian).date(byAdding: .day, value: days, to: date) else {
            return nil
        }
        return TimestampFormatting.dayString(shifted)
    }

    private static func financeTransactionEdit(_ row: [String: String]) throws -> FinanceTransactionEdit {
        guard let id = row["id"], let transactionID = row["transaction_id"],
              let field = FinanceTransactionField(rawValue: row["field"] ?? ""),
              let editedAt = row["edited_at"] else { throw VoiceOSError("纠错记录损坏") }
        return FinanceTransactionEdit(id: id, transactionID: transactionID, field: field,
                                      oldValue: row["old_value"], newValue: row["new_value"], editedAt: editedAt)
    }

    private static func financeTransactionPair(_ row: [String: String]) throws -> FinanceTransactionPair {
        guard let id = row["id"], let first = row["first_transaction_id"],
              let second = row["second_transaction_id"],
              let kind = FinancePairKind(rawValue: row["kind"] ?? ""),
              let status = FinancePairStatus(rawValue: row["status"] ?? ""),
              let evidence = row["evidence"], let createdAt = row["created_at"] else {
            throw VoiceOSError("配对记录损坏")
        }
        return FinanceTransactionPair(id: id, firstTransactionID: first, secondTransactionID: second,
                                      kind: kind, status: status, evidence: evidence,
                                      createdAt: createdAt, decidedAt: row["decided_at"])
    }
}