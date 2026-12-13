import Foundation

public struct FinanceCashFlowHorizon: Equatable, Sendable {
    public let dayCount: Int
    public static let month = FinanceCashFlowHorizon(dayCount: 30)
    public static let quarter = FinanceCashFlowHorizon(dayCount: 92)
    init(dayCount: Int) { self.dayCount = dayCount }
}

public enum FinanceCashFlowEntryStatus: String, Equatable, Sendable {
    case realized, planned, estimated, scenario
}

public struct FinanceCashFlowEntry: Identifiable, Equatable, Sendable {
    public let id: String
    public let day: String
    public let name: String
    public let direction: FinanceEventDirection
    /// 恒为正整数分；方向决定现金增减。
    public let amountCents: Int64
    public let status: FinanceCashFlowEntryStatus
    /// 来自或替代了某条周期款项时保留；未绑定的实际与情景为 nil。
    public let eventID: String?
    public let note: String?
}

public struct FinanceCashFlowActual: Equatable, Sendable {
    public let transactionID: String
    public let day: String
    public let name: String
    public let kind: FinanceTransactionKind
    public let amountCents: Int64

    init(transactionID: String, day: String, name: String,
         kind: FinanceTransactionKind, amountCents: Int64) {
        self.transactionID = transactionID
        self.day = day
        self.name = name
        self.kind = kind
        self.amountCents = amountCents
    }
}

public struct FinanceCashFlowScenarioItem: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let day: String
    public let direction: FinanceEventDirection
    public let amountCents: Int64

    public init(id: String, name: String, direction: FinanceEventDirection,
                amountCents: Int64, day: String) throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw VoiceOSError("情景名称不能为空") }
        guard amountCents > 0 else { throw VoiceOSError("情景金额必须为正整数分") }
        guard let date = TimestampFormatting.dayDate(day),
              TimestampFormatting.dayString(date) == day else {
            throw VoiceOSError("情景日期不合法（应为 YYYY-MM-DD）")
        }
        self.id = id
        self.name = trimmedName
        self.day = day
        self.direction = direction
        self.amountCents = amountCents
    }
}

public struct FinanceCashFlowScenario: Equatable, Sendable {
    public let items: [FinanceCashFlowScenarioItem]
    public static let none = FinanceCashFlowScenario(items: [])
    public init(items: [FinanceCashFlowScenarioItem] = []) { self.items = items }
}

public enum FinanceCashFlowGap: Equatable, Sendable {
    case openingBalanceUnchecked
    case cashAccountMissingObservation(accountID: String, accountName: String)
    case observationDaysDiffer(days: [String])
    case balanceStale(openingDay: String, ageDays: Int)
    case salaryUnconfirmed(eventID: String, eventName: String)
    case dueDayClamped(eventID: String, month: String, dayOfMonth: Int, placedDay: String)
    case foreignCurrencyEvents(count: Int)
    case ledgerCurrencyMismatch(ledgerCurrency: String)
    case scenarioItemOutsideWindow(itemID: String, day: String)
}

public struct FinanceCashFlowMonthSetting: Equatable, Sendable {
    public let month: String
    public let budgetCents: Int64?
    public let savingsGoalCents: Int64?
    init(month: String, budgetCents: Int64?, savingsGoalCents: Int64?) {
        self.month = month
        self.budgetCents = budgetCents
        self.savingsGoalCents = savingsGoalCents
    }
}

public struct FinanceCashFlowMonthSummary: Equatable, Sendable {
    public let month: String
    public let budgetCents: Int64?
    public let savingsGoalCents: Int64?
    public let windowIncomeCents: Int64
    /// <= 0，沿用账本符号。
    public let windowExpenseCents: Int64
    public let windowNetCents: Int64
    /// budgetCents + windowExpenseCents。
    public let budgetRemainderCents: Int64?
    /// windowNetCents - savingsGoalCents。
    public let savingsGapCents: Int64?
}

public struct FinanceCashFlowDay: Identifiable, Equatable, Sendable {
    public let day: String
    public let openingBalanceCents: Int64
    public let entries: [FinanceCashFlowEntry]
    public let closingBalanceCents: Int64
    public var id: String { day }
}

public struct FinanceCashFlowLowPoint: Equatable, Sendable {
    public let day: String
    public let balanceCents: Int64
    public let entries: [FinanceCashFlowEntry]
}

public struct FinanceCashFlowShortfall: Equatable, Sendable {
    public let day: String
    public let balanceCents: Int64
    public let causes: [FinanceCashFlowEntry]
    public let note: String
}

public struct FinanceCashFlowInput: Equatable, Sendable {
    public let currency: String
    public let openingDay: String
    public let openingBalanceCents: Int64?
    public let horizon: FinanceCashFlowHorizon
    public let timeZoneIdentifier: String
    public let events: [FinanceRecurringEvent]
    public let actuals: [FinanceCashFlowActual]
    public let monthSettings: [FinanceCashFlowMonthSetting]
    public let gaps: [FinanceCashFlowGap]

    init(currency: String, openingDay: String, openingBalanceCents: Int64?,
         horizon: FinanceCashFlowHorizon, timeZoneIdentifier: String,
         events: [FinanceRecurringEvent], actuals: [FinanceCashFlowActual],
         monthSettings: [FinanceCashFlowMonthSetting], gaps: [FinanceCashFlowGap]) {
        self.currency = currency
        self.openingDay = openingDay
        self.openingBalanceCents = openingBalanceCents
        self.horizon = horizon
        self.timeZoneIdentifier = timeZoneIdentifier
        self.events = events
        self.actuals = actuals
        self.monthSettings = monthSettings
        self.gaps = gaps
    }
}

public struct FinanceCashFlowForecast: Equatable, Sendable {
    public let currency: String
    public let openingDay: String
    public let openingBalanceCents: Int64?
    public let horizon: FinanceCashFlowHorizon
    public let days: [FinanceCashFlowDay]
    public let lowestPoint: FinanceCashFlowLowPoint?
    public let earliestShortfall: FinanceCashFlowShortfall?
    public let monthSummaries: [FinanceCashFlowMonthSummary]
    public let gaps: [FinanceCashFlowGap]

    init(currency: String, openingDay: String, openingBalanceCents: Int64?,
         horizon: FinanceCashFlowHorizon, days: [FinanceCashFlowDay],
         lowestPoint: FinanceCashFlowLowPoint?, earliestShortfall: FinanceCashFlowShortfall?,
         monthSummaries: [FinanceCashFlowMonthSummary], gaps: [FinanceCashFlowGap]) {
        self.currency = currency
        self.openingDay = openingDay
        self.openingBalanceCents = openingBalanceCents
        self.horizon = horizon
        self.days = days
        self.lowestPoint = lowestPoint
        self.earliestShortfall = earliestShortfall
        self.monthSummaries = monthSummaries
        self.gaps = gaps
    }
}

public struct FinanceRecurringOccurrence: Equatable, Sendable {
    public let day: String
    public let scheduledDayOfMonth: Int
    public let clampedToMonthEnd: Bool
    public var month: String { String(day.prefix(7)) }
}

public enum FinanceEventSchedule {
    public static func nextOccurrence(event: FinanceRecurringEvent, onOrAfter day: String,
                                      timeZone: TimeZone) -> FinanceRecurringOccurrence? {
        guard event.status == .active else { return nil }
        var month = financeMonthKey(day)
        let startMonth = financeMonthKey(event.startDay)
        guard FinanceLedger.validMonthKey(month), FinanceLedger.validMonthKey(startMonth) else { return nil }
        if startMonth > month { month = startMonth }
        for _ in 0..<24 {
            guard let lastDay = financeLastDayOfMonth(month, timeZone: timeZone) else { return nil }
            let placed = financeOccurrenceDay(month: month, dayOfMonth: event.dayOfMonth, lastDay: lastDay)
            if let endDay = event.endDay, placed > endDay { return nil }
            if placed >= event.startDay, placed >= day {
                return FinanceRecurringOccurrence(day: placed, scheduledDayOfMonth: event.dayOfMonth,
                                                  clampedToMonthEnd: event.dayOfMonth > lastDay)
            }
            guard let next = FinanceLedger.nextMonthKey(month), next > month else { return nil }
            month = next
        }
        return nil
    }

    static func occurrences(event: FinanceRecurringEvent, fromDay: String, toDay: String,
                            timeZone: TimeZone) -> [FinanceRecurringOccurrence] {
        var result: [FinanceRecurringOccurrence] = []
        for month in FinanceCashFlow.months(spanning: fromDay, through: toDay) {
            guard let lastDay = financeLastDayOfMonth(month, timeZone: timeZone) else { continue }
            let placed = financeOccurrenceDay(month: month, dayOfMonth: event.dayOfMonth, lastDay: lastDay)
            guard placed >= event.startDay else { continue }
            if let endDay = event.endDay, placed > endDay { continue }
            guard placed >= fromDay, placed <= toDay else { continue }
            result.append(FinanceRecurringOccurrence(day: placed, scheduledDayOfMonth: event.dayOfMonth,
                                                     clampedToMonthEnd: event.dayOfMonth > lastDay))
        }
        return result
    }
}

public enum FinanceCashFlow {
    /// 唯一推演入口；情景只参与本次计算，绝不写账本，也不进入月预算读数。
    public static func forecast(_ input: FinanceCashFlowInput,
                                scenario: FinanceCashFlowScenario = .none) -> FinanceCashFlowForecast {
        guard let openingBalance = input.openingBalanceCents else {
            return FinanceCashFlowForecast(currency: input.currency, openingDay: input.openingDay,
                                           openingBalanceCents: nil, horizon: input.horizon, days: [],
                                           lowestPoint: nil, earliestShortfall: nil, monthSummaries: [],
                                           gaps: input.gaps)
        }
        let timeZone = TimeZone(identifier: input.timeZoneIdentifier) ?? TimeZone(secondsFromGMT: 0)!
        guard let startDay = day(byAdding: 1, to: input.openingDay, timeZone: timeZone),
              let endDay = day(byAdding: input.horizon.dayCount, to: input.openingDay,
                               timeZone: timeZone) else {
            return FinanceCashFlowForecast(currency: input.currency, openingDay: input.openingDay,
                                           openingBalanceCents: openingBalance, horizon: input.horizon,
                                           days: [], lowestPoint: nil, earliestShortfall: nil,
                                           monthSummaries: [], gaps: input.gaps)
        }
        var gaps = input.gaps
        func addGap(_ gap: FinanceCashFlowGap) {
            if !gaps.contains(gap) { gaps.append(gap) }
        }

        let events = input.events.filter { $0.currency == input.currency }
        let reservedBillIDs = Set(events.compactMap(\.boundBillID))
        if events.count < input.events.count {
            addGap(.foreignCurrencyEvents(count: input.events.count - events.count))
        }

        var usedActuals = Set<Int>()
        var entries: [FinanceCashFlowEntry] = []
        for event in events {
            let occurrences = FinanceEventSchedule.occurrences(event: event, fromDay: startDay,
                                                               toDay: endDay, timeZone: timeZone)
            var unreplacedOccurrences = 0
            for occurrence in occurrences {
                if occurrence.clampedToMonthEnd {
                    addGap(.dueDayClamped(eventID: event.id, month: occurrence.month,
                                          dayOfMonth: event.dayOfMonth, placedDay: occurrence.day))
                }
                var replaced = false
                var matchedIndex: Int?
                var matchedByBill = false
                if let billID = event.boundBillID {
                    matchedIndex = input.actuals.indices.first(where: { index in
                        !usedActuals.contains(index)
                            && input.actuals[index].transactionID == billID
                            && financeMonthKey(input.actuals[index].day) == occurrence.month
                    })
                    matchedByBill = matchedIndex != nil
                }
                if matchedIndex == nil {
                    matchedIndex = nearestActualIndex(for: occurrence, event: event,
                                                      actuals: input.actuals, used: usedActuals,
                                                      excludingTransactionIDs: reservedBillIDs,
                                                      timeZone: timeZone)
                }
                if let index = matchedIndex {
                    usedActuals.insert(index)
                    replaced = true
                    let actual = input.actuals[index]
                    if actual.day > input.openingDay, let direction = financeDirection(actual.kind) {
                        entries.append(FinanceCashFlowEntry(
                            id: "actual:\(actual.transactionID)", day: actual.day, name: event.name,
                            direction: direction, amountCents: actual.amountCents, status: .realized,
                            eventID: event.id,
                            note: matchedByBill ? "账单实际入账替代本月计划" : "同月同向实际入账替代计划（±3 天口径）"))
                    }
                }
                if !replaced {
                    unreplacedOccurrences += 1
                    entries.append(FinanceCashFlowEntry(
                        id: "event:\(event.id):\(occurrence.day)", day: occurrence.day, name: event.name,
                        direction: event.direction, amountCents: event.amountCents,
                        status: event.source == .manual ? .planned : .estimated, eventID: event.id,
                        note: occurrence.clampedToMonthEnd ? "当月无 \(event.dayOfMonth) 日，按月末" : nil))
                }
            }
            if event.kind == .salary && event.source == .plan && unreplacedOccurrences > 0 {
                addGap(.salaryUnconfirmed(eventID: event.id, eventName: event.name))
            }
        }

        for (index, actual) in input.actuals.enumerated()
        where !usedActuals.contains(index) && actual.day > input.openingDay && actual.day <= endDay {
            guard let direction = financeDirection(actual.kind) else { continue }
            entries.append(FinanceCashFlowEntry(id: "actual:\(actual.transactionID)", day: actual.day,
                                                name: actual.name, direction: direction,
                                                amountCents: actual.amountCents, status: .realized,
                                                eventID: nil, note: nil))
        }

        for item in scenario.items {
            if item.day > input.openingDay && item.day <= endDay {
                entries.append(FinanceCashFlowEntry(id: "scenario:\(item.id)", day: item.day,
                                                    name: item.name, direction: item.direction,
                                                    amountCents: item.amountCents, status: .scenario,
                                                    eventID: nil, note: nil))
            } else {
                addGap(.scenarioItemOutsideWindow(itemID: item.id, day: item.day))
            }
        }

        let entriesByDay = Dictionary(grouping: entries, by: { $0.day })
        var days: [FinanceCashFlowDay] = []
        var balance = openingBalance
        var lowestPoint = FinanceCashFlowLowPoint(day: input.openingDay, balanceCents: openingBalance,
                                                  entries: [])
        var cursor: String? = startDay
        while let currentDay = cursor, currentDay <= endDay {
            let dayEntries = (entriesByDay[currentDay] ?? []).sorted(by: Self.entryPrecedes)
            let opening = balance
            for entry in dayEntries {
                balance += entry.direction == .income ? entry.amountCents : -entry.amountCents
            }
            days.append(FinanceCashFlowDay(day: currentDay, openingBalanceCents: opening,
                                           entries: dayEntries, closingBalanceCents: balance))
            if balance < lowestPoint.balanceCents {
                lowestPoint = FinanceCashFlowLowPoint(day: currentDay, balanceCents: balance,
                                                      entries: dayEntries)
            }
            cursor = day(byAdding: 1, to: currentDay, timeZone: timeZone)
        }

        var earliestShortfall: FinanceCashFlowShortfall?
        if openingBalance < 0 {
            earliestShortfall = FinanceCashFlowShortfall(day: input.openingDay, balanceCents: openingBalance,
                                                         causes: [], note: "起算余额已为负")
        } else if let firstNegative = days.first(where: { $0.closingBalanceCents < 0 }) {
            let expenses = firstNegative.entries.filter { $0.direction == .expense }
            earliestShortfall = FinanceCashFlowShortfall(
                day: firstNegative.day, balanceCents: firstNegative.closingBalanceCents,
                causes: expenses.isEmpty ? firstNegative.entries : expenses, note: "当日支出使余额转负")
        }

        let settingsByMonth = Dictionary(input.monthSettings.map { ($0.month, $0) },
                                         uniquingKeysWith: { first, _ in first })
        let monthSummaries = months(spanning: startDay, through: endDay).map { month in
            let monthEntries = entries.filter { $0.status != .scenario && financeMonthKey($0.day) == month }
            let income = monthEntries.reduce(Int64(0)) {
                $0 + ($1.direction == .income ? $1.amountCents : 0)
            }
            let expense = monthEntries.reduce(Int64(0)) {
                $0 + ($1.direction == .expense ? -$1.amountCents : 0)
            }
            let net = income + expense
            let settings = settingsByMonth[month]
            let budget = settings?.budgetCents
            let savingsGoal = settings?.savingsGoalCents
            return FinanceCashFlowMonthSummary(
                month: month, budgetCents: budget, savingsGoalCents: savingsGoal,
                windowIncomeCents: income, windowExpenseCents: expense, windowNetCents: net,
                budgetRemainderCents: budget.map { $0 + expense },
                savingsGapCents: savingsGoal.map { net - $0 })
        }

        return FinanceCashFlowForecast(currency: input.currency, openingDay: input.openingDay,
                                       openingBalanceCents: openingBalance, horizon: input.horizon,
                                       days: days, lowestPoint: lowestPoint,
                                       earliestShortfall: earliestShortfall,
                                       monthSummaries: monthSummaries, gaps: gaps)
    }

    static func months(spanning startDay: String, through endDay: String) -> [String] {
        guard startDay.count >= 7, endDay.count >= 7 else { return [] }
        var month = financeMonthKey(startDay)
        let lastMonth = financeMonthKey(endDay)
        guard FinanceLedger.validMonthKey(month), FinanceLedger.validMonthKey(lastMonth),
              month <= lastMonth else { return [] }
        var result: [String] = []
        while month <= lastMonth {
            result.append(month)
            guard let next = FinanceLedger.nextMonthKey(month), next > month else { break }
            month = next
        }
        return result
    }

    static func day(byAdding days: Int, to day: String, timeZone: TimeZone) -> String? {
        guard let date = TimestampFormatting.dayDate(day, timeZone: timeZone),
              TimestampFormatting.dayString(date, timeZone: timeZone) == day else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        guard let shifted = calendar.date(byAdding: .day, value: days, to: date) else { return nil }
        return TimestampFormatting.dayString(shifted, timeZone: timeZone)
    }

    static func daysBetween(from startDay: String, to endDay: String, timeZone: TimeZone) -> Int? {
        guard let start = TimestampFormatting.dayDate(startDay, timeZone: timeZone),
              TimestampFormatting.dayString(start, timeZone: timeZone) == startDay,
              let end = TimestampFormatting.dayDate(endDay, timeZone: timeZone),
              TimestampFormatting.dayString(end, timeZone: timeZone) == endDay else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        return calendar.dateComponents([.day], from: start, to: end).day
    }

    private static let statusRank: [FinanceCashFlowEntryStatus: Int] = [
        .realized: 0, .planned: 1, .estimated: 2, .scenario: 3
    ]

    private static func entryPrecedes(_ lhs: FinanceCashFlowEntry,
                                      _ rhs: FinanceCashFlowEntry) -> Bool {
        let leftRank = statusRank[lhs.status] ?? 0
        let rightRank = statusRank[rhs.status] ?? 0
        if leftRank != rightRank { return leftRank < rightRank }
        if lhs.name != rhs.name { return lhs.name < rhs.name }
        return lhs.id < rhs.id
    }

    private static func nearestActualIndex(for occurrence: FinanceRecurringOccurrence,
                                           event: FinanceRecurringEvent,
                                           actuals: [FinanceCashFlowActual],
                                           used: Set<Int>, excludingTransactionIDs: Set<String>,
                                           timeZone: TimeZone) -> Int? {
        var best: (index: Int, distance: Int, day: String, transactionID: String)?
        for (index, actual) in actuals.enumerated()
        where !used.contains(index) && !excludingTransactionIDs.contains(actual.transactionID) {
            guard financeMonthKey(actual.day) == occurrence.month,
                  financeDirection(actual.kind) == event.direction,
                  let offset = daysBetween(from: occurrence.day, to: actual.day,
                                           timeZone: timeZone) else { continue }
            let distance = abs(offset)
            guard distance <= 3 else { continue }
            let candidate = (index: index, distance: distance, day: actual.day,
                             transactionID: actual.transactionID)
            guard let current = best else {
                best = candidate
                continue
            }
            if candidate.distance < current.distance
                || (candidate.distance == current.distance && candidate.day < current.day)
                || (candidate.distance == current.distance && candidate.day == current.day
                    && candidate.transactionID < current.transactionID) {
                best = candidate
            }
        }
        return best?.index
    }

    private static func financeDirection(_ kind: FinanceTransactionKind) -> FinanceEventDirection? {
        switch kind {
        case .income, .refund: return .income
        case .expense: return .expense
        case .transfer: return nil
        }
    }
}

private func financeMonthKey(_ day: String) -> String { String(day.prefix(7)) }

private func financeLastDayOfMonth(_ month: String, timeZone: TimeZone) -> Int? {
    guard let first = TimestampFormatting.monthDate(month, timeZone: timeZone),
          TimestampFormatting.monthString(first, timeZone: timeZone) == month else { return nil }
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = timeZone
    return calendar.range(of: .day, in: .month, for: first)?.count
}

private func financeOccurrenceDay(month: String, dayOfMonth: Int, lastDay: Int) -> String {
    month + "-" + String(format: "%02d", min(dayOfMonth, lastDay))
}