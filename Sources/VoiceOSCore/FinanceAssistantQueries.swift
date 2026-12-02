import Foundation

/// 助手查询的时间范围：[startDay, endDay)，日期为 YYYY-MM-DD。
public struct FinanceAssistantRange: Codable, Equatable, Sendable {
    public let startDay: String
    public let endDay: String

    public init(startDay: String, endDay: String) throws {
        guard let start = TimestampFormatting.dayDate(startDay),
              TimestampFormatting.dayString(start) == startDay,
              let end = TimestampFormatting.dayDate(endDay),
              TimestampFormatting.dayString(end) == endDay else {
            throw VoiceOSError("日期不合法（应为 YYYY-MM-DD）")
        }
        guard startDay < endDay else { throw VoiceOSError("结束日必须晚于开始日") }
        self.startDay = startDay
        self.endDay = endDay
    }

    public init(month: String) throws {
        guard FinanceLedger.validMonthKey(month), let next = FinanceLedger.nextMonthKey(month) else {
            throw VoiceOSError("月份键不合法（应为 YYYY-MM）")
        }
        try self.init(startDay: month + "-01", endDay: next + "-01")
    }

    public func contains(day: String) -> Bool { day >= startDay && day < endDay }
}

public enum FinanceSpendComparisonBasis: String, Codable, Equatable, Sendable {
    case previousMonth = "previous_month"
    case yearAgo = "year_ago"
    case custom
}

/// 开支变化的比较口径；custom 自带一个独立的基线区间。
public enum FinanceSpendComparison: Equatable, Sendable {
    case previousMonth
    case yearAgo
    case custom(FinanceAssistantRange)

    public var basis: FinanceSpendComparisonBasis {
        switch self {
        case .previousMonth: return .previousMonth
        case .yearAgo: return .yearAgo
        case .custom: return .custom
        }
    }
}

/// 差额构成的一项：同一类别在本期与基线的开支净额、差额和逐笔来源。
/// 开支净额为正表示消费，退款冲减；转账与收入不进入开支。
public struct FinanceSpendDeltaItem: Codable, Equatable, Sendable {
    public let category: String
    public let currentSpendCents: Int64
    public let baselineSpendCents: Int64
    public let deltaCents: Int64
    public let currentTransactionIDs: [String]
    public let baselineTransactionIDs: [String]

    public init(category: String, currentSpendCents: Int64, baselineSpendCents: Int64,
                deltaCents: Int64, currentTransactionIDs: [String], baselineTransactionIDs: [String]) {
        self.category = category
        self.currentSpendCents = currentSpendCents
        self.baselineSpendCents = baselineSpendCents
        self.deltaCents = deltaCents
        self.currentTransactionIDs = currentTransactionIDs
        self.baselineTransactionIDs = baselineTransactionIDs
    }
}

public struct FinanceSpendDeltaReport: Codable, Equatable, Sendable {
    public let period: FinanceAssistantRange
    public let comparison: FinanceSpendComparisonBasis
    public let baseline: FinanceAssistantRange
    public let currentSpendCents: Int64
    public let baselineSpendCents: Int64
    public let deltaCents: Int64
    /// 按类别列出的差额构成，只含非零项；各项 deltaCents 之和恒等于 deltaCents。
    public let items: [FinanceSpendDeltaItem]
    public let gaps: [FinanceAssistantGap]

    public init(period: FinanceAssistantRange, comparison: FinanceSpendComparisonBasis,
                baseline: FinanceAssistantRange, currentSpendCents: Int64, baselineSpendCents: Int64,
                deltaCents: Int64, items: [FinanceSpendDeltaItem], gaps: [FinanceAssistantGap]) {
        self.period = period
        self.comparison = comparison
        self.baseline = baseline
        self.currentSpendCents = currentSpendCents
        self.baselineSpendCents = baselineSpendCents
        self.deltaCents = deltaCents
        self.items = items
        self.gaps = gaps
    }
}

public struct FinanceAssistantCashBalance: Codable, Equatable, Sendable {
    public let accountID: String
    public let accountName: String
    public let observationID: String
    public let day: String
    public let amountCents: Int64

    public init(accountID: String, accountName: String, observationID: String,
                day: String, amountCents: Int64) {
        self.accountID = accountID
        self.accountName = accountName
        self.observationID = observationID
        self.day = day
        self.amountCents = amountCents
    }
}

public struct FinanceAllocatableReport: Codable, Equatable, Sendable {
    /// 主币种，与首页一致优先 CNY；没有活动账户时为 nil。
    public let currency: String?
    public let cashCents: Int64?
    public let billCents: Int64
    public let livingCostCents: Int64
    public let emergencyFundCents: Int64
    public let allocatableCents: Int64?
    public let cashBalances: [FinanceAssistantCashBalance]
    public let reservationIDs: [String]
    /// 已核对现金观测日中最晚的一天；没有观测时为 nil。
    public let dataDay: String?
    public let gaps: [FinanceAssistantGap]

    public init(currency: String?, cashCents: Int64?, billCents: Int64, livingCostCents: Int64,
                emergencyFundCents: Int64, allocatableCents: Int64?,
                cashBalances: [FinanceAssistantCashBalance], reservationIDs: [String],
                dataDay: String?, gaps: [FinanceAssistantGap]) {
        self.currency = currency
        self.cashCents = cashCents
        self.billCents = billCents
        self.livingCostCents = livingCostCents
        self.emergencyFundCents = emergencyFundCents
        self.allocatableCents = allocatableCents
        self.cashBalances = cashBalances
        self.reservationIDs = reservationIDs
        self.dataDay = dataDay
        self.gaps = gaps
    }
}

/// 一个月的必要开支样本；necessarySpendCents 为支出减退款后的净额，消费为正、退款为负。
/// hasLedgerData 为假表示当月没有任何已计入账本的非转账交易，该月不参与月均。
public struct FinanceAssistantRunwaySample: Codable, Equatable, Sendable {
    public let month: String
    public let necessarySpendCents: Int64
    public let transactionIDs: [String]
    public let hasLedgerData: Bool

    public init(month: String, necessarySpendCents: Int64, transactionIDs: [String], hasLedgerData: Bool) {
        self.month = month
        self.necessarySpendCents = necessarySpendCents
        self.transactionIDs = transactionIDs
        self.hasLedgerData = hasLedgerData
    }
}

public struct FinanceAssistantRunwayReport: Codable, Equatable, Sendable {
    public let referenceMonth: String
    public let sampleMonths: [FinanceAssistantRunwaySample]
    /// 有账本数据的样本月的必要开支月均，四舍五入到分；样本缺失的月份不按零。
    public let averageNecessaryExpenseCents: Int64?
    public let cashCents: Int64?
    public let cashObservationIDs: [String]
    public let cashDay: String?
    /// 已核对现金 ÷ 月均必要开支；样本不足、现金待核对或月均不为正时为 nil。
    public let runwayMonths: Decimal?
    public let gaps: [FinanceAssistantGap]

    public init(referenceMonth: String, sampleMonths: [FinanceAssistantRunwaySample],
                averageNecessaryExpenseCents: Int64?, cashCents: Int64?,
                cashObservationIDs: [String], cashDay: String?,
                runwayMonths: Decimal?, gaps: [FinanceAssistantGap]) {
        self.referenceMonth = referenceMonth
        self.sampleMonths = sampleMonths
        self.averageNecessaryExpenseCents = averageNecessaryExpenseCents
        self.cashCents = cashCents
        self.cashObservationIDs = cashObservationIDs
        self.cashDay = cashDay
        self.runwayMonths = runwayMonths
        self.gaps = gaps
    }
}

public struct FinanceGoalGapItem: Codable, Equatable, Sendable {
    public let goalID: String
    public let name: String
    public let targetYear: Int
    public let targetAssetsCents: Int64?
    public let investableCents: Int64?
    /// 目标资产 − 合格可投资资产；两者任一未定义时为 nil。
    public let gapCents: Int64?
    public let progress: Decimal?
    public let monthlyCoverageCents: Int64?
    public let dataDay: String?
    public let missingAccountIDs: [String]
    public let gaps: [FinanceGoalGap]

    public init(goalID: String, name: String, targetYear: Int, targetAssetsCents: Int64?,
                investableCents: Int64?, gapCents: Int64?, progress: Decimal?,
                monthlyCoverageCents: Int64?, dataDay: String?, missingAccountIDs: [String],
                gaps: [FinanceGoalGap]) {
        self.goalID = goalID
        self.name = name
        self.targetYear = targetYear
        self.targetAssetsCents = targetAssetsCents
        self.investableCents = investableCents
        self.gapCents = gapCents
        self.progress = progress
        self.monthlyCoverageCents = monthlyCoverageCents
        self.dataDay = dataDay
        self.missingAccountIDs = missingAccountIDs
        self.gaps = gaps
    }
}

public struct FinanceGoalGapReport: Codable, Equatable, Sendable {
    public let goals: [FinanceGoalGapItem]
    public let gaps: [FinanceAssistantGap]

    public init(goals: [FinanceGoalGapItem], gaps: [FinanceAssistantGap]) {
        self.goals = goals
        self.gaps = gaps
    }
}

/// 查询的缺失信息；未知值不按零，也不省略。
public enum FinanceAssistantGap: Codable, Equatable, Sendable {
    case periodWithoutTransactions(FinanceAssistantRange)
    case noCashAccounts
    case cashBalanceUnchecked
    case cashAccountsMissingObservation(accountIDs: [String])
    case cashObservationDaysDiffer(days: [String])
    case otherCurrencyAccountsExcluded(currencies: [String], usedCurrency: String)
    case insufficientRunwaySamples(presentMonths: [String], required: Int)
    case noNecessaryExpense
    case noActiveGoals
}

/// 开支变化与支撑月数的纯计算；数据读取与口径组装留在 VoiceOSStore 扩展。
public enum FinanceAssistant {
    /// 环比是上一个自然月，同比是去年同月；两者都要求本期是整月区间。
    public static func baseline(period: FinanceAssistantRange,
                                comparison: FinanceSpendComparison) throws -> FinanceAssistantRange {
        if case .custom(let range) = comparison { return range }
        let month = String(period.startDay.prefix(7))
        guard try FinanceAssistantRange(month: month) == period else {
            throw VoiceOSError("环比与同比需要整月时间范围")
        }
        let offset = comparison == .previousMonth ? -1 : -12
        guard let target = monthKey(byAdding: offset, to: month) else {
            throw VoiceOSError("比较月份超出范围")
        }
        return try FinanceAssistantRange(month: target)
    }

    public static func spendDelta(period: FinanceAssistantRange,
                                  comparison: FinanceSpendComparisonBasis,
                                  baseline: FinanceAssistantRange,
                                  currentTransactions: [FinanceTransaction],
                                  baselineTransactions: [FinanceTransaction]) throws -> FinanceSpendDeltaReport {
        let currentSpend = try categorySpend(currentTransactions)
        let baselineSpend = try categorySpend(baselineTransactions)
        let currentTotal = try sum(currentSpend.values.map(\.cents))
        let baselineTotal = try sum(baselineSpend.values.map(\.cents))
        let delta = try subtracting(currentTotal, baselineTotal)

        var items: [FinanceSpendDeltaItem] = []
        for category in Set(currentSpend.keys).union(baselineSpend.keys) {
            let current = currentSpend[category] ?? CategorySpend()
            let previous = baselineSpend[category] ?? CategorySpend()
            let itemDelta = try subtracting(current.cents, previous.cents)
            guard itemDelta != 0 else { continue }
            items.append(FinanceSpendDeltaItem(
                category: category, currentSpendCents: current.cents, baselineSpendCents: previous.cents,
                deltaCents: itemDelta, currentTransactionIDs: current.transactionIDs,
                baselineTransactionIDs: previous.transactionIDs))
        }
        items.sort { lhs, rhs in
            lhs.deltaCents == rhs.deltaCents ? lhs.category < rhs.category : lhs.deltaCents > rhs.deltaCents
        }
        guard try sum(items.map(\.deltaCents)) == delta else {
            throw VoiceOSError("差额构成与合计不一致")
        }

        var gaps: [FinanceAssistantGap] = []
        if currentTransactions.isEmpty { gaps.append(.periodWithoutTransactions(period)) }
        if baselineTransactions.isEmpty { gaps.append(.periodWithoutTransactions(baseline)) }
        return FinanceSpendDeltaReport(period: period, comparison: comparison, baseline: baseline,
                                       currentSpendCents: currentTotal, baselineSpendCents: baselineTotal,
                                       deltaCents: delta, items: items, gaps: gaps)
    }

    public static func runway(referenceMonth: String,
                              samples: [FinanceAssistantRunwaySample],
                              requiredSamples: Int,
                              cashCents: Int64?,
                              cashObservationIDs: [String],
                              cashDay: String?,
                              inheritedGaps: [FinanceAssistantGap]) throws -> FinanceAssistantRunwayReport {
        var gaps = inheritedGaps
        let present = samples.filter(\.hasLedgerData)
        if present.count < requiredSamples {
            gaps.append(.insufficientRunwaySamples(presentMonths: present.map(\.month),
                                                   required: requiredSamples))
        }
        let average: Int64?
        if present.isEmpty {
            average = nil
        } else {
            average = try roundedQuotient(try sum(present.map(\.necessarySpendCents)), present.count)
        }
        var runwayMonths: Decimal?
        if present.count >= requiredSamples, let cashCents, let average, average > 0 {
            runwayMonths = Decimal(cashCents) / Decimal(average)
        } else if let average, average <= 0 {
            gaps.append(.noNecessaryExpense)
        }
        return FinanceAssistantRunwayReport(referenceMonth: referenceMonth, sampleMonths: samples,
                                            averageNecessaryExpenseCents: average, cashCents: cashCents,
                                            cashObservationIDs: cashObservationIDs, cashDay: cashDay,
                                            runwayMonths: runwayMonths, gaps: gaps)
    }

    fileprivate struct CategorySpend {
        var cents: Int64 = 0
        var transactionIDs: [String] = []
    }

    fileprivate static func categorySpend(_ transactions: [FinanceTransaction]) throws -> [String: CategorySpend] {
        var result: [String: CategorySpend] = [:]
        for transaction in transactions {
            switch transaction.kind {
            case .income, .transfer:
                continue
            case .expense, .refund:
                let spend = try negated(transaction.amountCents)
                var entry = result[transaction.category] ?? CategorySpend()
                entry.cents = try adding(entry.cents, spend)
                entry.transactionIDs.append(transaction.transactionID)
                result[transaction.category] = entry
            }
        }
        return result
    }

    fileprivate static func monthKey(byAdding offset: Int, to month: String) -> String? {
        guard FinanceLedger.validMonthKey(month) else { return nil }
        let parts = month.split(separator: "-")
        guard parts.count == 2, let year = Int(parts[0]), let number = Int(parts[1]) else { return nil }
        let index = year * 12 + number - 1 + offset
        guard index >= 0 else { return nil }
        return String(format: "%04d-%02d", index / 12, index % 12 + 1)
    }

    fileprivate static func roundedQuotient(_ total: Int64, _ count: Int) throws -> Int64 {
        guard count > 0 else { throw VoiceOSError("样本数量不合法") }
        var value = Decimal(total) / Decimal(count)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }

    fileprivate static func adding(_ left: Int64, _ right: Int64) throws -> Int64 {
        let (value, overflow) = left.addingReportingOverflow(right)
        guard !overflow else { throw VoiceOSError("金额超出可计算范围") }
        return value
    }

    fileprivate static func subtracting(_ left: Int64, _ right: Int64) throws -> Int64 {
        let (value, overflow) = left.subtractingReportingOverflow(right)
        guard !overflow else { throw VoiceOSError("金额超出可计算范围") }
        return value
    }

    fileprivate static func negated(_ value: Int64) throws -> Int64 {
        try subtracting(0, value)
    }

    fileprivate static func sum(_ values: [Int64]) throws -> Int64 {
        var total: Int64 = 0
        for value in values { total = try adding(total, value) }
        return total
    }
}

extension VoiceOSStore {
    public func financeAssistantSpendDelta(month: String,
                                           comparison: FinanceSpendComparison) throws -> FinanceSpendDeltaReport {
        let period = try FinanceAssistantRange(month: month)
        return try financeAssistantSpendDelta(period: period, comparison: comparison)
    }

    public func financeAssistantSpendDelta(period: FinanceAssistantRange,
                                           comparison: FinanceSpendComparison) throws -> FinanceSpendDeltaReport {
        let baseline = try FinanceAssistant.baseline(period: period, comparison: comparison)
        return try FinanceAssistant.spendDelta(
            period: period, comparison: comparison.basis, baseline: baseline,
            currentTransactions: try financeAssistantCountedTransactions(in: period),
            baselineTransactions: try financeAssistantCountedTransactions(in: baseline))
    }

    public func financeAssistantAllocatable() throws -> FinanceAllocatableReport {
        let accounts = try financeAccounts()
        let active = accounts.filter { $0.status == .active }
        var latest: [String: FinanceBalanceObservation] = [:]
        for account in active {
            if let observation = try latestFinanceBalanceObservation(accountID: account.id) {
                latest[account.id] = observation
            }
        }
        let reservations = try financeReservations()
        let groups = FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
        let currency = groups.first(where: { $0.currency == "CNY" })?.currency ?? groups.first?.currency
        guard let currency else {
            return FinanceAllocatableReport(currency: nil, cashCents: nil, billCents: 0, livingCostCents: 0,
                                            emergencyFundCents: 0, allocatableCents: nil, cashBalances: [],
                                            reservationIDs: reservations.map(\.id).sorted(), dataDay: nil,
                                            gaps: [.noCashAccounts, .cashBalanceUnchecked])
        }
        var gaps: [FinanceAssistantGap] = []
        let excluded = Set(active.map(\.currency)).sorted().filter { $0 != currency }
        if !excluded.isEmpty {
            gaps.append(.otherCurrencyAccountsExcluded(currencies: excluded, usedCurrency: currency))
        }
        let scoped = accounts.filter { $0.currency == currency }
        let cashAccounts = scoped.filter { $0.status == .active && $0.kind == .cash }
        let balances = cashAccounts.compactMap { account -> FinanceAssistantCashBalance? in
            guard let observation = latest[account.id] else { return nil }
            return FinanceAssistantCashBalance(accountID: account.id, accountName: account.name,
                                               observationID: observation.id, day: observation.day,
                                               amountCents: observation.amountCents)
        }.sorted { $0.accountID < $1.accountID }
        let missing = cashAccounts.filter { latest[$0.id] == nil }.map(\.id).sorted()
        let allocation = FinanceAllocation.breakdown(accounts: scoped, latest: latest, reservations: reservations)
        if cashAccounts.isEmpty {
            gaps.append(.noCashAccounts)
        } else if balances.isEmpty {
            gaps.append(.cashBalanceUnchecked)
        }
        if !missing.isEmpty { gaps.append(.cashAccountsMissingObservation(accountIDs: missing)) }
        let days = Set(balances.map(\.day)).sorted()
        if days.count > 1 { gaps.append(.cashObservationDaysDiffer(days: days)) }
        return FinanceAllocatableReport(currency: currency, cashCents: allocation.cashCents,
                                        billCents: allocation.billCents, livingCostCents: allocation.livingCostCents,
                                        emergencyFundCents: allocation.emergencyFundCents,
                                        allocatableCents: allocation.allocatableCents,
                                        cashBalances: balances,
                                        reservationIDs: reservations.map(\.id).sorted(),
                                        dataDay: days.last, gaps: gaps)
    }

    public func financeAssistantRunway(referenceMonth: String,
                                       sampleMonthCount: Int = 3) throws -> FinanceAssistantRunwayReport {
        guard FinanceLedger.validMonthKey(referenceMonth) else {
            throw VoiceOSError("月份键不合法（应为 YYYY-MM）")
        }
        guard (1...24).contains(sampleMonthCount) else {
            throw VoiceOSError("样本月数应在 1 到 24 之间")
        }
        var months: [String] = []
        for offset in stride(from: -(sampleMonthCount - 1), through: 0, by: 1) {
            guard let month = FinanceAssistant.monthKey(byAdding: offset, to: referenceMonth) else {
                throw VoiceOSError("样本月份超出范围")
            }
            months.append(month)
        }
        var samples: [FinanceAssistantRunwaySample] = []
        for month in months {
            let spend = try FinanceAssistant.negated(financeNecessaryExpenseCents(inMonth: month))
            let hasLedgerData = try financeCountedTransactions(inMonth: month).contains { $0.kind != .transfer }
            samples.append(FinanceAssistantRunwaySample(
                month: month, necessarySpendCents: spend,
                transactionIDs: try financeAssistantNecessaryTransactionIDs(inMonth: month),
                hasLedgerData: hasLedgerData))
        }
        let allocation = try financeAssistantAllocatable()
        return try FinanceAssistant.runway(
            referenceMonth: referenceMonth, samples: samples, requiredSamples: sampleMonthCount,
            cashCents: allocation.cashCents,
            cashObservationIDs: allocation.cashBalances.map(\.observationID),
            cashDay: allocation.dataDay, inheritedGaps: allocation.gaps)
    }

    public func financeAssistantGoalGaps() throws -> FinanceGoalGapReport {
        let goals = try financeGoals(status: .active)
        var items: [FinanceGoalGapItem] = []
        for goal in goals {
            let projection = try financeGoalProjection(goalID: goal.id)
            let gap: Int64?
            if let target = projection.targetAssetsCents, let investable = projection.investableCents {
                gap = try FinanceAssistant.subtracting(target, investable)
            } else {
                gap = nil
            }
            items.append(FinanceGoalGapItem(
                goalID: goal.id, name: goal.name, targetYear: goal.targetYear,
                targetAssetsCents: projection.targetAssetsCents, investableCents: projection.investableCents,
                gapCents: gap, progress: projection.progress,
                monthlyCoverageCents: projection.monthlyCoverageCents, dataDay: projection.dataDay,
                missingAccountIDs: projection.missingAccountIDs, gaps: projection.gaps))
        }
        return FinanceGoalGapReport(goals: items, gaps: goals.isEmpty ? [.noActiveGoals] : [])
    }

    /// 与 financeCountedTransactions 同口径（确认的同笔消费只计一次），按任意日区间过滤。
    fileprivate func financeAssistantCountedTransactions(in range: FinanceAssistantRange) throws -> [FinanceTransaction] {
        var transactions: [FinanceTransaction] = []
        for month in FinanceCashFlow.months(spanning: range.startDay, through: range.endDay) {
            transactions.append(contentsOf: try financeCountedTransactions(inMonth: month)
                .filter { range.contains(day: $0.day) })
        }
        return transactions.sorted {
            $0.day == $1.day ? $0.transactionID < $1.transactionID : $0.day < $1.day
        }
    }

    /// 与 financeNecessaryExpenseCents 同一 SQL 口径的必要开支来源交易标识。
    fileprivate func financeAssistantNecessaryTransactionIDs(inMonth month: String) throws -> [String] {
        let bounds = try financeMonthBounds(month)
        return try db.query("""
        SELECT entry.transaction_id FROM finance_transactions entry
        LEFT JOIN finance_transactions original
          ON original.transaction_id=entry.original_transaction_id AND original.kind='expense'
        WHERE entry.day>=? AND entry.day<?
          AND ((entry.kind='expense' AND entry.necessity='necessary')
            OR (entry.kind='refund' AND original.necessity='necessary'))
          AND NOT EXISTS (SELECT 1 FROM finance_transaction_pairs paired
                          WHERE paired.status='confirmed' AND paired.kind='samePurchase'
                            AND paired.second_transaction_id=entry.transaction_id)
        ORDER BY entry.day,entry.transaction_id
        """, [bounds.start, bounds.end]).compactMap { $0["transaction_id"] }
    }
}