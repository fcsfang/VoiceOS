import Foundation

public enum FinancePositionKind: String, CaseIterable, Sendable {
    case cash, asset, debt
}

public struct FinancePosition: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let kind: FinancePositionKind
    public let amountCents: Int64
    public let day: String
}

public struct FinanceScheduledCash: Sendable {
    public let date: Date
    public let amountCents: Int64

    public init(date: Date, amountCents: Int64) {
        self.date = date
        self.amountCents = amountCents
    }
}

public struct FinanceCashScenario: Sendable {
    public struct Month: Identifiable, Sendable {
        public let end: Date
        public let closingCents: Decimal
        public let lowestCents: Decimal
        public var id: Date { end }
    }

    public let months: [Month]
    public var lowestCents: Decimal? { months.map(\.lowestCents).min() }

    /// A rolling three-month projection from the entered cash date.
    /// Known movements use their day. Recurring amounts use a monthly boundary.
    public init(openingCents: Decimal, from date: Date, monthlyIncome: Int64, monthlyExpenses: Int64,
                scheduled: [FinanceScheduledCash], calendar: Calendar = .current) {
        let start = calendar.startOfDay(for: date)
        let events = Dictionary(grouping: scheduled) { calendar.startOfDay(for: $0.date) }
        var balance = openingCents
        var previous = start
        var months: [Month] = []
        for offset in 1...3 {
            guard let end = calendar.date(byAdding: .month, value: offset, to: start) else { break }
            var lowest = balance
            for day in events.keys.sorted() where (day > previous || (offset == 1 && day == start)) && day <= end {
                for event in events[day, default: []] {
                    balance += Decimal(event.amountCents)
                }
                if day == end { continue }
                lowest = min(lowest, balance)
            }
            balance += Decimal(monthlyIncome) - Decimal(monthlyExpenses)
            lowest = min(lowest, balance)
            months.append(.init(end: end, closingCents: balance, lowestCents: lowest))
            previous = end
        }
        self.months = months
    }
}

extension VoiceOSStore {
    public func financePositions() throws -> [FinancePosition] {
        try db.query("SELECT id,name,kind,amount_cents,day FROM finance_positions ORDER BY kind,name,id").map {
            guard let id = $0["id"], let name = $0["name"], let day = $0["day"],
                  let amount = $0["amount_cents"].flatMap(Int64.init),
                  let kind = $0["kind"].flatMap(FinancePositionKind.init(rawValue:)) else {
                throw VoiceOSError("账户记录无法读取")
            }
            return FinancePosition(id: id, name: name, kind: kind, amountCents: amount, day: day)
        }
    }

    public func saveFinancePosition(id: String? = nil, name: String, kind: FinancePositionKind,
                                    amountCents: Int64, day: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, amountCents >= 0, let date = TimestampFormatting.dayDate(day),
              TimestampFormatting.dayString(date) == day else {
            throw VoiceOSError("请输入账户名称、非负金额和有效日期")
        }
        try db.execute("""
        INSERT INTO finance_positions(id,name,kind,amount_cents,day) VALUES(?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET name=excluded.name,kind=excluded.kind,
                                   amount_cents=excluded.amount_cents,day=excluded.day
        """, [id ?? UUID().uuidString.lowercased(), name, kind.rawValue, String(amountCents), day])
    }

    public func removeFinancePosition(id: String) throws {
        try db.execute("DELETE FROM finance_positions WHERE id=?", [id])
    }
}
