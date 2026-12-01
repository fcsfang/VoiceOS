import Foundation

/// 单一币种的净资产口径；负债按绝对值计入。
public struct FinanceCurrencyNetWorth: Equatable, Sendable {
    public let currency: String
    public let assetCents: Int64
    public let liabilityCents: Int64
    /// 缺少余额观测的 active 账户数；这些账户不计作零。
    public let missingAccountCount: Int
    public var netWorthCents: Int64 { assetCents - liabilityCents }

    public init(currency: String, assetCents: Int64, liabilityCents: Int64, missingAccountCount: Int) {
        self.currency = currency
        self.assetCents = assetCents
        self.liabilityCents = liabilityCents
        self.missingAccountCount = missingAccountCount
    }
}

public enum FinanceNetWorth {
    /// 只统计 active 账户，按币种分组，不引入汇率。归档账户保留历史观测但不进入当前口径：
    /// 归档表示账户已退出当前资产组合，继续计入会与已转出资金重复或让关闭账户长期污染总额。
    public static func breakdown(accounts: [FinanceAccount],
                                 latest: [String: FinanceBalanceObservation]) -> [FinanceCurrencyNetWorth] {
        var totals: [String: (asset: Int64, liability: Int64, missing: Int)] = [:]
        for account in accounts where account.status == .active {
            var values = totals[account.currency] ?? (asset: 0, liability: 0, missing: 0)
            if let observation = latest[account.id] {
                if account.kind == .liability {
                    values.liability += Int64(clamping: observation.amountCents.magnitude)
                } else {
                    values.asset += observation.amountCents
                }
            } else {
                values.missing += 1
            }
            totals[account.currency] = values
        }
        return totals.keys.sorted().map {
            FinanceCurrencyNetWorth(currency: $0, assetCents: totals[$0]!.asset,
                                    liabilityCents: totals[$0]!.liability,
                                    missingAccountCount: totals[$0]!.missing)
        }
    }

    /// 填充快照中与账户余额有关的字段；可分配资金与趋势留给后续单元。
    public static func snapshot(month: String, dataDay: String, totals: FinanceMonthlyTotals,
                                accounts: [FinanceAccount],
                                latest: [String: FinanceBalanceObservation]) -> FinanceSnapshot {
        let groups = breakdown(accounts: accounts, latest: latest)
        let missing = groups.reduce(0) { $0 + $1.missingAccountCount }
        let netWorth = groups.count == 1 && missing == 0 ? groups[0].netWorthCents : nil
        let hasObservedCash = accounts.contains {
            $0.status == .active && $0.kind == .cash && latest[$0.id] != nil
        }
        var gaps: [FinanceSnapshotGap] = []
        if !hasObservedCash { gaps.append(.balanceUnchecked) }
        if missing > 0 { gaps.append(.incompleteAccounts) }
        if totals.incomeCents == 0 { gaps.append(.incomeUnavailable) }
        let savingsRate: Decimal? = totals.incomeCents > 0
            ? (Decimal(totals.incomeCents) + Decimal(totals.expenseCents)) / Decimal(totals.incomeCents)
            : nil
        return FinanceSnapshot(month: month, dataDay: dataDay, totals: totals,
                               netWorthCents: netWorth, allocatableCents: nil, savingsRate: savingsRate,
                               missingAccountCount: missing, gaps: gaps)
    }
}