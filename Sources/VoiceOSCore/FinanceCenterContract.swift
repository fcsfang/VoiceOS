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