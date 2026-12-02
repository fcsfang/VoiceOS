import Foundation

/// 财务中心共同数据形状：账户、余额观测、导入候选、预留与总览快照。
/// 只定义契约，存取与计算由 F02 到 F05 各自实现。

public enum FinanceAccountKind: String, CaseIterable, Codable, Sendable {
    case cash, investment, otherAsset, liability
}

public enum FinanceAccountStatus: String, CaseIterable, Codable, Sendable {
    case active, archived
}

public struct FinanceAccount: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let kind: FinanceAccountKind
    public let status: FinanceAccountStatus
    public let currency: String

    public init(id: String, name: String, kind: FinanceAccountKind,
                status: FinanceAccountStatus, currency: String) {
        self.id = id
        self.name = name
        self.kind = kind
        self.status = status
        self.currency = currency
    }
}

public enum FinanceBalanceSource: String, Codable, Sendable {
    case manual, imported, migrated
}

public struct FinanceBalanceObservation: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let accountID: String
    /// 核对日，YYYY-MM-DD。
    public let day: String
    public let amountCents: Int64
    public let source: FinanceBalanceSource
    public let recordedAt: String

    public init(id: String, accountID: String, day: String, amountCents: Int64,
                source: FinanceBalanceSource, recordedAt: String) {
        self.id = id
        self.accountID = accountID
        self.day = day
        self.amountCents = amountCents
        self.source = source
        self.recordedAt = recordedAt
    }
}

public enum FinanceImportSource: String, Codable, Sendable {
    case alipay, wechat, genericCSV, voice, screenshot, manual
}

public struct FinanceImportCandidate: Equatable, Codable, Sendable {
    public let source: FinanceImportSource
    public let platformKey: String?
    public let kind: FinanceTransactionKind
    public let amountCents: Int64
    public let day: String
    public let accountHint: String?

    public init(source: FinanceImportSource, platformKey: String?, kind: FinanceTransactionKind,
                amountCents: Int64, day: String, accountHint: String?) {
        self.source = source
        self.platformKey = platformKey
        self.kind = kind
        self.amountCents = amountCents
        self.day = day
        self.accountHint = accountHint
    }
}

public enum FinanceReservationKind: String, CaseIterable, Codable, Sendable {
    case bill, livingCost, emergencyFund
}

public enum FinanceReservationSource: String, Codable, Sendable {
    case manual, bill, plan
}

public struct FinanceCoveragePeriod: Equatable, Codable, Sendable {
    public let startDay: String
    public let endDay: String?

    public init(startDay: String, endDay: String? = nil) {
        self.startDay = startDay
        self.endDay = endDay
    }
}

public struct FinanceReservation: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let kind: FinanceReservationKind
    public let amountCents: Int64
    public let coverage: FinanceCoveragePeriod
    public let source: FinanceReservationSource
    public let boundBillID: String?

    public init(id: String, kind: FinanceReservationKind, amountCents: Int64,
                coverage: FinanceCoveragePeriod, source: FinanceReservationSource,
                boundBillID: String?) {
        self.id = id
        self.kind = kind
        self.amountCents = amountCents
        self.coverage = coverage
        self.source = source
        self.boundBillID = boundBillID
    }
}

public enum FinanceSnapshotGap: String, CaseIterable, Codable, Sendable {
    /// 现金基线未确定，可分配资金需要核对。
    case balanceUnchecked
    /// 部分账户缺少核对余额。
    case incompleteAccounts
    /// 月收入为零或缺失，储蓄率不可计算。
    case incomeUnavailable
}

public struct FinanceSnapshot: Equatable, Codable, Sendable {
    public let month: String
    public let dataDay: String
    public let totals: FinanceMonthlyTotals
    /// 未知时留空，不填零。
    public let netWorthCents: Int64?
    public let allocatableCents: Int64?
    public let savingsRate: Decimal?
    public let missingAccountCount: Int
    public let gaps: [FinanceSnapshotGap]

    public init(month: String, dataDay: String, totals: FinanceMonthlyTotals,
                netWorthCents: Int64?, allocatableCents: Int64?, savingsRate: Decimal?,
                missingAccountCount: Int, gaps: [FinanceSnapshotGap]) {
        self.month = month
        self.dataDay = dataDay
        self.totals = totals
        self.netWorthCents = netWorthCents
        self.allocatableCents = allocatableCents
        self.savingsRate = savingsRate
        self.missingAccountCount = missingAccountCount
        self.gaps = gaps
    }
}

public enum FinanceRecurringEventKind: String, CaseIterable, Codable, Sendable {
    case salary, rent, subscription, repayment, other
}

public enum FinanceEventDirection: String, CaseIterable, Codable, Sendable {
    case income, expense
}

public enum FinanceRecurringEventStatus: String, Codable, Sendable {
    case active, paused
}

public enum FinanceEventSource: String, Codable, Sendable {
    case manual, plan
}

public struct FinanceRecurringEvent: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let kind: FinanceRecurringEventKind
    public let direction: FinanceEventDirection
    /// 金额始终为正整数分，收支方向由 direction 决定。
    public let amountCents: Int64
    public let currency: String
    public let dayOfMonth: Int
    /// 生效起始日，YYYY-MM-DD。
    public let startDay: String
    /// nil 表示长期有效。
    public let endDay: String?
    public let status: FinanceRecurringEventStatus
    public let accountID: String?
    public let boundBillID: String?
    public let source: FinanceEventSource

    public init(id: String, name: String, kind: FinanceRecurringEventKind,
                direction: FinanceEventDirection, amountCents: Int64, currency: String,
                dayOfMonth: Int, startDay: String, endDay: String?,
                status: FinanceRecurringEventStatus, accountID: String?,
                boundBillID: String?, source: FinanceEventSource) {
        self.id = id
        self.name = name
        self.kind = kind
        self.direction = direction
        self.amountCents = amountCents
        self.currency = currency
        self.dayOfMonth = dayOfMonth
        self.startDay = startDay
        self.endDay = endDay
        self.status = status
        self.accountID = accountID
        self.boundBillID = boundBillID
        self.source = source
    }
}

public enum FinanceInvestmentActivityKind: String, CaseIterable, Codable, Sendable {
    case externalIn, externalOut, buy, sell, dividend, fee
}

public enum FinanceInvestmentActivitySource: String, Codable, Sendable {
    case manual
    case `import`
}

public struct FinanceInvestmentActivity: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let accountID: String
    public let kind: FinanceInvestmentActivityKind
    public let amountCents: Int64
    public let currency: String
    /// 发生日，YYYY-MM-DD。
    public let day: String
    /// 仅卖出有成本口径；nil 表示历史成本待补。
    public let costBasisCents: Int64?
    public let note: String
    public let source: FinanceInvestmentActivitySource

    public init(id: String, accountID: String, kind: FinanceInvestmentActivityKind,
                amountCents: Int64, currency: String, day: String,
                costBasisCents: Int64?, note: String, source: FinanceInvestmentActivitySource) {
        self.id = id
        self.accountID = accountID
        self.kind = kind
        self.amountCents = amountCents
        self.currency = currency
        self.day = day
        self.costBasisCents = costBasisCents
        self.note = note
        self.source = source
    }
}

public enum FinanceGoalStatus: String, Codable, Sendable {
    case active, archived
}

public struct FinanceGoal: Identifiable, Equatable, Codable, Sendable {
    public let id: String
    public let name: String
    public let targetYear: Int
    public let monthlySpendCents: Int64
    /// 年提取率，万分比。
    public let withdrawalRateBps: Int
    public let status: FinanceGoalStatus
    /// 计入目标进度的账户标识，顺序不参与口径。
    public let includedAccountIDs: [String]

    public init(id: String, name: String, targetYear: Int, monthlySpendCents: Int64,
                withdrawalRateBps: Int, status: FinanceGoalStatus,
                includedAccountIDs: [String] = []) {
        self.id = id
        self.name = name
        self.targetYear = targetYear
        self.monthlySpendCents = monthlySpendCents
        self.withdrawalRateBps = withdrawalRateBps
        self.status = status
        self.includedAccountIDs = includedAccountIDs
    }
}