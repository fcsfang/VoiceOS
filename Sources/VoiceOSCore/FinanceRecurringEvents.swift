import Foundation

/// 创建或编辑周期款项的输入；状态不在草稿里，暂停/恢复是独立生命周期操作。
public struct FinanceRecurringEventDraft: Equatable, Sendable {
    public var name: String
    public var kind: FinanceRecurringEventKind
    public var direction: FinanceEventDirection
    /// 金额恒为正整数分，方向由 direction 决定。
    public var amountCents: Int64
    public var currency: String
    /// 每月发生日，1...31；当月没有该日时由推演引擎压到月末并披露。
    public var dayOfMonth: Int
    public var startDay: String
    public var endDay: String?
    public var accountID: String?
    public var boundBillID: String?
    public var source: FinanceEventSource

    public init(name: String, kind: FinanceRecurringEventKind, direction: FinanceEventDirection,
                amountCents: Int64, currency: String = "CNY", dayOfMonth: Int,
                startDay: String, endDay: String? = nil, accountID: String? = nil,
                boundBillID: String? = nil, source: FinanceEventSource = .manual) {
        self.name = name
        self.kind = kind
        self.direction = direction
        self.amountCents = amountCents
        self.currency = currency
        self.dayOfMonth = dayOfMonth
        self.startDay = startDay
        self.endDay = endDay
        self.accountID = accountID
        self.boundBillID = boundBillID
        self.source = source
    }
}

private struct NormalizedFinanceRecurringEventDraft {
    let name: String
    let kind: FinanceRecurringEventKind
    let direction: FinanceEventDirection
    let amountCents: Int64
    let currency: String
    let dayOfMonth: Int
    let startDay: String
    let endDay: String?
    let accountID: String?
    let boundBillID: String?
    let source: FinanceEventSource
}

extension VoiceOSStore {
    public func financeRecurringEvents() throws -> [FinanceRecurringEvent] {
        try db.query("""
        SELECT id,name,kind,direction,amount_cents,currency,day_of_month,start_day,end_day,status,account_id,bound_bill_id,source
        FROM finance_recurring_events
        ORDER BY CASE status WHEN 'active' THEN 0 ELSE 1 END,day_of_month,name,id
        """).map { try Self.financeRecurringEvent($0) }
    }

    public func financeRecurringEvent(id: String) throws -> FinanceRecurringEvent? {
        try db.query("""
        SELECT id,name,kind,direction,amount_cents,currency,day_of_month,start_day,end_day,status,account_id,bound_bill_id,source
        FROM finance_recurring_events WHERE id=?
        """, [id]).first.map { try Self.financeRecurringEvent($0) }
    }

    /// 账单提醒联动按账单标识查找款项；唯一性只在写入路径成立，表上没有 UNIQUE。
    func financeRecurringEvents(boundBillID: String) throws -> [FinanceRecurringEvent] {
        try db.query("""
        SELECT id,name,kind,direction,amount_cents,currency,day_of_month,start_day,end_day,status,account_id,bound_bill_id,source
        FROM finance_recurring_events WHERE bound_bill_id=? ORDER BY id
        """, [boundBillID]).map { try Self.financeRecurringEvent($0) }
    }

    @discardableResult
    public func createFinanceRecurringEvent(_ draft: FinanceRecurringEventDraft) throws -> FinanceRecurringEvent {
        let normalized = try validatedFinanceRecurringEventDraft(draft, excludingID: nil)
        let id = UUID().uuidString.lowercased()
        try db.execute("""
        INSERT INTO finance_recurring_events(id,name,kind,direction,amount_cents,currency,day_of_month,start_day,end_day,status,account_id,bound_bill_id,source)
        VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
        """, [id, normalized.name, normalized.kind.rawValue, normalized.direction.rawValue,
              String(normalized.amountCents), normalized.currency, String(normalized.dayOfMonth),
              normalized.startDay, normalized.endDay, FinanceRecurringEventStatus.active.rawValue,
              normalized.accountID, normalized.boundBillID, normalized.source.rawValue])
        guard let created = try financeRecurringEvent(id: id) else { throw VoiceOSError("周期款项记录损坏") }
        return created
    }

    @discardableResult
    public func updateFinanceRecurringEvent(id: String,
                                            _ draft: FinanceRecurringEventDraft) throws -> FinanceRecurringEvent {
        let normalized = try validatedFinanceRecurringEventDraft(draft, excludingID: id)
        try db.execute("""
        UPDATE finance_recurring_events
        SET name=?,kind=?,direction=?,amount_cents=?,currency=?,day_of_month=?,start_day=?,end_day=?,account_id=?,bound_bill_id=?,source=?
        WHERE id=?
        """, [normalized.name, normalized.kind.rawValue, normalized.direction.rawValue,
              String(normalized.amountCents), normalized.currency, String(normalized.dayOfMonth),
              normalized.startDay, normalized.endDay, normalized.accountID, normalized.boundBillID,
              normalized.source.rawValue, id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("周期款项不存在") }
        guard let updated = try financeRecurringEvent(id: id) else { throw VoiceOSError("周期款项记录损坏") }
        return updated
    }

    @discardableResult
    public func setFinanceRecurringEventStatus(id: String,
                                               status: FinanceRecurringEventStatus) throws -> FinanceRecurringEvent {
        guard let existing = try financeRecurringEvent(id: id) else { throw VoiceOSError("周期款项不存在") }
        guard existing.status != status else { return existing }
        try db.execute("UPDATE finance_recurring_events SET status=? WHERE id=?", [status.rawValue, id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("周期款项不存在") }
        guard let updated = try financeRecurringEvent(id: id) else { throw VoiceOSError("周期款项记录损坏") }
        return updated
    }

    @discardableResult
    public func deleteFinanceRecurringEvent(id: String) throws -> FinanceRecurringEvent {
        guard let existing = try financeRecurringEvent(id: id) else { throw VoiceOSError("周期款项不存在") }
        try db.execute("DELETE FROM finance_recurring_events WHERE id=?", [id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("周期款项不存在") }
        return existing
    }

    /// 创建与编辑共用的边界校验；`excludingID` 让编辑时的账单唯一性排除自身。
    private func validatedFinanceRecurringEventDraft(
        _ draft: FinanceRecurringEventDraft, excludingID: String?
    ) throws -> NormalizedFinanceRecurringEventDraft {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VoiceOSError("请输入款项名称") }
        guard draft.amountCents > 0 else { throw VoiceOSError("款项金额必须为正整数分") }
        let currency = draft.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            throw VoiceOSError("币种不合法（应为三位字母代码）")
        }
        guard (1...31).contains(draft.dayOfMonth) else { throw VoiceOSError("每月日期须在 1 到 31 之间") }
        guard let startDate = TimestampFormatting.dayDate(draft.startDay),
              TimestampFormatting.dayString(startDate) == draft.startDay else {
            throw VoiceOSError("开始日期不合法（应为 YYYY-MM-DD）")
        }
        var endDay: String?
        if let rawEndDay = draft.endDay {
            guard let endDate = TimestampFormatting.dayDate(rawEndDay),
                  TimestampFormatting.dayString(endDate) == rawEndDay else {
                throw VoiceOSError("结束日期不合法（应为 YYYY-MM-DD）")
            }
            guard rawEndDay >= draft.startDay else { throw VoiceOSError("结束日期不能早于开始日期") }
            endDay = rawEndDay
        }
        let trimmedAccountID = draft.accountID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let accountID = trimmedAccountID?.isEmpty == false ? trimmedAccountID : nil
        if let accountID {
            guard let account = try db.query("SELECT status,currency FROM finance_accounts WHERE id=?", [accountID]).first else {
                throw VoiceOSError("账户不存在")
            }
            guard account["status"] == FinanceAccountStatus.active.rawValue else {
                throw VoiceOSError("账户已归档，不能绑定周期款项")
            }
            guard account["currency"] == currency else { throw VoiceOSError("账户币种与款项币种不一致") }
        }
        let trimmedBillID = draft.boundBillID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let boundBillID = trimmedBillID?.isEmpty == false ? trimmedBillID : nil
        if let boundBillID {
            let rows: [[String: String]]
            if let excludingID {
                rows = try db.query("SELECT id FROM finance_recurring_events WHERE bound_bill_id=? AND id<>?",
                                    [boundBillID, excludingID])
            } else {
                rows = try db.query("SELECT id FROM finance_recurring_events WHERE bound_bill_id=?", [boundBillID])
            }
            guard rows.isEmpty else { throw VoiceOSError("该账单已绑定周期款项") }
        }
        return NormalizedFinanceRecurringEventDraft(
            name: name, kind: draft.kind, direction: draft.direction, amountCents: draft.amountCents,
            currency: currency, dayOfMonth: draft.dayOfMonth, startDay: draft.startDay, endDay: endDay,
            accountID: accountID, boundBillID: boundBillID, source: draft.source)
    }

    static func financeRecurringEvent(_ row: [String: String]) throws -> FinanceRecurringEvent {
        guard let id = row["id"], let name = row["name"],
              let kind = FinanceRecurringEventKind(rawValue: row["kind"] ?? ""),
              let direction = FinanceEventDirection(rawValue: row["direction"] ?? ""),
              let amountCents = row["amount_cents"].flatMap(Int64.init),
              let currency = row["currency"],
              let dayOfMonth = row["day_of_month"].flatMap(Int.init),
              let startDay = row["start_day"],
              let status = FinanceRecurringEventStatus(rawValue: row["status"] ?? ""),
              let source = FinanceEventSource(rawValue: row["source"] ?? "") else {
            throw VoiceOSError("周期款项记录损坏")
        }
        return FinanceRecurringEvent(id: id, name: name, kind: kind, direction: direction,
                                     amountCents: amountCents, currency: currency, dayOfMonth: dayOfMonth,
                                     startDay: startDay, endDay: row["end_day"], status: status,
                                     accountID: row["account_id"], boundBillID: row["bound_bill_id"],
                                     source: source)
    }
}

/// 同一收款方、同额且每月仅一笔的连续支出。保留日期供核对，不自动创建计划。
public struct FinanceRecurringSuggestion: Identifiable, Sendable {
    public let name: String
    public let amountCents: Int64
    public let days: [String]
    public let dayOfMonth: Int
    public let startDay: String
    public var id: String { "\(amountCents):\(name)" }
}

extension VoiceOSStore {
    public func financeRecurringSuggestions(asOf: Date = Date()) throws -> [FinanceRecurringSuggestion] {
        struct Key: Hashable {
            let name: String
            let cents: Int64
        }
        let today = TimestampFormatting.dayString(asOf)
        let month = TimestampFormatting.monthString(asOf)
        guard let first = TimestampFormatting.monthDate(month),
              let start = Calendar.current.date(byAdding: .month, value: -3, to: first) else { return [] }
        let months = FinanceCashFlow.months(spanning: TimestampFormatting.dayString(start), through: today)
        let history = try months.flatMap { try financeCountedTransactions(inMonth: $0) }.filter { $0.day <= today }
        let refunded = Set(history.filter { $0.kind == .refund }.compactMap(\.originalTransactionID))
        let existing = try financeRecurringEvents().filter {
            $0.currency == FinanceLedger.currency && $0.direction == .expense && ($0.endDay ?? today) >= today
        }
        var groups: [Key: [String: [String]]] = [:]
        for row in history where row.kind == .expense && !refunded.contains(row.transactionID) {
            let merchant = row.detail?.components(separatedBy: " · ").first ?? row.category
            guard !merchant.isEmpty, merchant != "未分类", row.amountCents < 0 else { continue }
            let key = Key(name: merchant, cents: Int64(clamping: row.amountCents.magnitude))
            groups[key, default: [:]][String(row.day.prefix(7)), default: []].append(row.day)
        }
        var suggestions: [FinanceRecurringSuggestion] = []
        for (key, byMonth) in groups {
            let recent = (byMonth[month] == nil ? months.dropLast() : months[...]).suffix(3)
            let days = recent.compactMap { byMonth[$0]?.count == 1 ? byMonth[$0]?.first : nil }
            let dates = days.compactMap { Int($0.suffix(2)) }.sorted()
            guard dates.count == 3, dates[2] - dates[0] <= 4,
                  !existing.contains(where: {
                      $0.amountCents == key.cents && $0.name == key.name
                  }),
                  let lastMonth = recent.last, let next = FinanceLedger.nextMonthKey(lastMonth) else { continue }
            suggestions.append(.init(name: key.name, amountCents: key.cents, days: days,
                                     dayOfMonth: dates[1], startDay: max(today, next + "-01")))
        }
        return suggestions.sorted { $0.id < $1.id }
    }
}
