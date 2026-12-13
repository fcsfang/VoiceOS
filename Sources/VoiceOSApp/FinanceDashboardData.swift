import SwiftUI
import VoiceOSCore

// MARK: - 金额隐藏

private struct FinanceAmountsHiddenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var financeAmountsHidden: Bool {
        get { self[FinanceAmountsHiddenKey.self] }
        set { self[FinanceAmountsHiddenKey.self] = newValue }
    }
}

enum FinanceTab: String, CaseIterable, Identifiable {
    case overview = "总览", ledger = "收支", assets = "资产负债", planning = "现金流"
    var id: String { rawValue }
}

enum FinanceManagement: String, Identifiable, CaseIterable {
    case ledger = "月度收支", assets = "账户与余额", investment = "投资", planning = "规划"
    var id: String { rawValue }
}

struct BalancePoint: Identifiable {
    let day: String
    let cents: Int64
    var id: String { day }
}

struct FinanceDashboardData {
    struct Holding: Identifiable {
        let account: FinanceAccount
        let history: [FinanceBalanceObservation]
        let current: FinanceBalanceObservation?
        var id: String { account.id }
        var derived: Bool { current != history.last }
        var cents: Int64? {
            guard let value = current?.amountCents else { return nil }
            return account.kind == .liability ? Int64(clamping: value.magnitude) : value
        }
    }

    let holdings: [Holding]
    let groups: [FinanceCurrencyNetWorth]
    let reservations: FinanceAllocationBreakdown
    let statements: [FinanceChannelStatement]
    let recent: [FinanceRecentEntry]
    let input: FinanceCashFlowInput
    let days: [FinanceCashFlowDay]
    let payday: PaydayLow?
    let today: String

    var primary: String { groups.first { $0.currency == "CNY" }?.currency ?? groups.first?.currency ?? "CNY" }
    var upcoming: [FinanceCashFlowEntry] {
        days.flatMap(\.entries).filter { $0.status != .realized }
    }
    func isRepayment(_ entry: FinanceCashFlowEntry) -> Bool {
        entry.direction != .income && input.events.contains { $0.id == entry.eventID && $0.kind == .repayment }
    }

    // Reconstruct the last known value at each check, without applying later transactions.
    func history(currency: String) -> [BalancePoint] {
        let rows = holdings.filter { $0.account.currency == currency }
        let checks = Dictionary(grouping: rows.flatMap(\.history), by: \.day)
        var values: [String: FinanceBalanceObservation] = [:]
        var result: [BalancePoint] = []
        for day in checks.keys.sorted() {
            for check in checks[day] ?? [] { values[check.accountID] = check }
            guard values.count == rows.count,
                  let total = FinanceNetWorth.breakdown(accounts: rows.map(\.account), latest: values).first else { continue }
            result.append(BalancePoint(day: day, cents: total.netWorthCents))
        }
        return result
    }

    var balanceIssue: String? { Self.balanceIssue(input, today: today) }

    static func balanceIssue(_ input: FinanceCashFlowInput, today: String) -> String? {
        guard input.openingBalanceCents != nil, input.openingDay <= today else { return "先核对人民币现金余额" }
        for gap in input.gaps {
            switch gap {
            case .cashAccountMissingObservation, .observationDaysDiffer: return "请在同一天核对全部现金账户"
            case .balanceStale: return "现金余额已超过一周未核对"
            default: continue
            }
        }
        return nil
    }

    var curve: [BalancePoint] {
        guard balanceIssue == nil, let opening = input.openingBalanceCents else { return [] }
        var points = days.map { BalancePoint(day: $0.day, cents: $0.closingBalanceCents) }
        if input.openingDay == today && points.first?.day != today {
            points.insert(BalancePoint(day: today, cents: opening), at: 0)
        }
        return points
    }
}

extension VoiceOSStore {
    func financeDashboard() throws -> FinanceDashboardData {
        let accounts = try financeAccounts().filter { $0.status == .active }
        var latest: [String: FinanceBalanceObservation] = [:]
        let holdings = try accounts.map { account in
            let history = try financeBalanceObservations(accountID: account.id)
            let current = try history.last.map { try financeLiveBalance($0, kind: account.kind) }
            latest[account.id] = current
            return FinanceDashboardData.Holding(account: account, history: history, current: current)
        }
        let input = try financeCashFlowInput(horizon: .quarter)
        let today = TimestampFormatting.dayString(Date())
        let days = FinanceCashFlow.forecast(input).days.filter { $0.day >= today }
        return FinanceDashboardData(
            holdings: holdings, groups: FinanceNetWorth.breakdown(accounts: accounts, latest: latest),
            reservations: FinanceAllocation.breakdown(accounts: accounts, latest: latest, reservations: try financeReservations()),
            statements: try financeChannelStatements(), recent: try financeRecentEntries(), input: input, days: days,
            payday: PaydayLow(input, days: days), today: today)
    }
}

struct PaydayLow {
    let salary: String
    let day: String
    let balance: Int64

    init?(_ input: FinanceCashFlowInput, days: [FinanceCashFlowDay]) {
        let today = TimestampFormatting.dayString(Date())
        guard FinanceDashboardData.balanceIssue(input, today: today) == nil,
              let opening = input.openingBalanceCents else { return nil }
        let salaries = Set(input.events.filter {
            $0.kind == .salary && $0.direction == .income && $0.currency == input.currency
        }.map(\.id))
        var minimum = (today, opening)
        for point in days {
            if point.day < today { continue }
            if point.day > today, point.entries.contains(where: { salaries.contains($0.eventID ?? "") }) {
                salary = point.day
                (day, balance) = minimum
                return
            }
            if point.day == today || point.closingBalanceCents < minimum.1 {
                minimum = (point.day, point.closingBalanceCents)
            }
        }
        return nil
    }
}
