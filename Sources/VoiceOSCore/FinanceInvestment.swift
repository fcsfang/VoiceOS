import Foundation

/// 投资活动的口径。活动按账户记录，净投入与盈亏两条口径各自只计一次：
///
/// - 净外部投入 = externalIn − externalOut。账户内 buy/sell 只是现金与持仓互换，
///   分红留存与费用也不是外部投入，均不进入该式。
/// - 累计盈亏 = 组合价值（该账户最新一条已核对余额观测）− 净外部投入。
///   外部转入让价值和净投入同增，外部转出让两者同减，所以都不改变累计盈亏；
///   分红留存已经包含在组合价值里，不再按 dividend 金额加一次；分红转出记一条
///   externalOut，价值与净投入同减，也不改变累计盈亏；费用由账户支付时已经压低
///   组合价值，同样只在累计里计一次。
/// - 已实现盈亏 = Σ(卖出金额 − 卖出成本)。任一卖出缺少成本时，已实现与未实现都留空，
///   标为待补，不把未知成本按零处理。未实现盈亏 = 累计 − 已实现。
/// - 累计比例 = 累计盈亏 ÷ 净外部投入，仅在净投入为正且累计盈亏可用时给出。
///   bps 为整数：精确值按 NSDecimalRound(.plain) 四舍五入到整数，正向和负向都远离零；
///   图 7 的 65,000 / 1,200,000 = 541.666… bps，取 542 bps（+5.42%）。
///
/// 数据缺口一律显式列出，不用零顶替：
/// - 没有余额观测即缺估值；最新观测超过 defaultStaleAfterDays 天，或估值日早于任何
///   后续外部现金流（外部转入、外部转出、分红、费用）时，累计盈亏不硬算，仍展示最新
///   已知组合价值与数据日期。
/// - 账户没有任何活动却有非零估值，或首条活动不是 externalIn，视为投入历史早于记账起点；
///   这是启发式判断，净额数据无法识别更早的未记账投入。
/// - 估值与活动都未知时宁可留空，不按零。
public enum FinanceInvestmentGapKind: String, CaseIterable, Codable, Sendable {
    case missingValuation
    case staleValuation
    case missingContributionHistory
    case incompleteCostBasis
}

public struct FinanceInvestmentGap: Equatable, Codable, Sendable {
    public let kind: FinanceInvestmentGapKind
    public let accountID: String
    /// 缺估值时为 nil；估值过旧时为估值日；历史缺口为最早记录日；成本待补为卖出日。
    public let day: String?

    public init(kind: FinanceInvestmentGapKind, accountID: String, day: String? = nil) {
        self.kind = kind
        self.accountID = accountID
        self.day = day
    }
}

public struct FinanceInvestmentPosition: Equatable, Sendable {
    public let accountID: String
    public let accountName: String
    public let currency: String
    /// 该账户最新一条已核对余额观测；无观测时为 nil，不按零。
    public let portfolioValueCents: Int64?
    public let valuationDay: String?
    public let externalInCents: Int64
    public let externalOutCents: Int64
    public let dividendCents: Int64
    public let feeCents: Int64
    public var netInvestedCents: Int64 { externalInCents - externalOutCents }
    /// 任一卖出成本待补时为 nil，只覆盖已记录卖出。
    public let realizedPnlCents: Int64?
    /// 缺估值、估值过旧或投入历史不完整时为 nil。
    public let cumulativePnlCents: Int64?
    /// 累计与已实现任一为 nil 时为 nil。
    public let unrealizedPnlCents: Int64?
    /// 累计盈亏 ÷ 净外部投入，万分比；净投入不大于零或累计未知时为 nil。
    public let cumulativeBps: Int?
    public let pendingCostBasisSellCount: Int
    public let gaps: [FinanceInvestmentGap]

    public init(accountID: String, accountName: String, currency: String,
                portfolioValueCents: Int64?, valuationDay: String?,
                externalInCents: Int64, externalOutCents: Int64,
                dividendCents: Int64, feeCents: Int64,
                realizedPnlCents: Int64?, cumulativePnlCents: Int64?,
                unrealizedPnlCents: Int64?, cumulativeBps: Int?,
                pendingCostBasisSellCount: Int, gaps: [FinanceInvestmentGap]) {
        self.accountID = accountID
        self.accountName = accountName
        self.currency = currency
        self.portfolioValueCents = portfolioValueCents
        self.valuationDay = valuationDay
        self.externalInCents = externalInCents
        self.externalOutCents = externalOutCents
        self.dividendCents = dividendCents
        self.feeCents = feeCents
        self.realizedPnlCents = realizedPnlCents
        self.cumulativePnlCents = cumulativePnlCents
        self.unrealizedPnlCents = unrealizedPnlCents
        self.cumulativeBps = cumulativeBps
        self.pendingCostBasisSellCount = pendingCostBasisSellCount
        self.gaps = gaps
    }
}

public struct FinanceInvestmentCurrencyPosition: Equatable, Sendable {
    public let currency: String
    /// 任一子账户缺估值时为 nil，不用已知部分冒充总额。
    public let portfolioValueCents: Int64?
    public let netInvestedCents: Int64
    public let realizedPnlCents: Int64?
    public let cumulativePnlCents: Int64?
    public let unrealizedPnlCents: Int64?
    /// 按组内总额重算，不是子账户比例的算术平均。
    public let cumulativeBps: Int?
    /// 子账户估值日的最大值，沿用首页 dataDay 的展示口径。
    public let dataDay: String?
    public let accountCount: Int
    public let missingValuationAccountCount: Int
    public let staleValuationAccountCount: Int
    public let positions: [FinanceInvestmentPosition]
    public let gaps: [FinanceInvestmentGap]

    public init(currency: String, portfolioValueCents: Int64?, netInvestedCents: Int64,
                realizedPnlCents: Int64?, cumulativePnlCents: Int64?,
                unrealizedPnlCents: Int64?, cumulativeBps: Int?, dataDay: String?,
                accountCount: Int, missingValuationAccountCount: Int,
                staleValuationAccountCount: Int,
                positions: [FinanceInvestmentPosition], gaps: [FinanceInvestmentGap]) {
        self.currency = currency
        self.portfolioValueCents = portfolioValueCents
        self.netInvestedCents = netInvestedCents
        self.realizedPnlCents = realizedPnlCents
        self.cumulativePnlCents = cumulativePnlCents
        self.unrealizedPnlCents = unrealizedPnlCents
        self.cumulativeBps = cumulativeBps
        self.dataDay = dataDay
        self.accountCount = accountCount
        self.missingValuationAccountCount = missingValuationAccountCount
        self.staleValuationAccountCount = staleValuationAccountCount
        self.positions = positions
        self.gaps = gaps
    }
}

public enum FinanceInvestment {
    /// 估值超过该天数视为过旧。与月度核对节奏一致；调用方可显式传入其他阈值。
    public static let defaultStaleAfterDays = 30

    /// 单账户口径。activities 可混有其他账户的活动，按 account.id 过滤。
    public static func position(account: FinanceAccount,
                                activities: [FinanceInvestmentActivity],
                                latestObservation: FinanceBalanceObservation?,
                                referenceDay: String,
                                staleAfterDays: Int = defaultStaleAfterDays) -> FinanceInvestmentPosition {
        let accountActivities = activities.filter { $0.accountID == account.id }
        var externalIn: Int64 = 0
        var externalOut: Int64 = 0
        var dividend: Int64 = 0
        var fee: Int64 = 0
        var sells: [FinanceInvestmentActivity] = []
        for activity in accountActivities {
            switch activity.kind {
            case .externalIn: externalIn += activity.amountCents
            case .externalOut: externalOut += activity.amountCents
            case .buy: break
            case .sell: sells.append(activity)
            case .dividend: dividend += activity.amountCents
            case .fee: fee += activity.amountCents
            }
        }
        let netInvested = externalIn - externalOut
        let value = latestObservation?.amountCents
        let valuationDay = latestObservation?.day
        let stale = valuationIsStale(valuationDay: valuationDay, activities: accountActivities,
                                     referenceDay: referenceDay, staleAfterDays: staleAfterDays)
        let historyComplete = contributionHistoryIsComplete(accountActivities, valueCents: value,
                                                            valuationDay: valuationDay)
        let pendingSells = sells.filter { $0.costBasisCents == nil }
        let realized: Int64? = pendingSells.isEmpty
            ? sells.reduce(Int64(0)) { $0 + $1.amountCents - ($1.costBasisCents ?? 0) }
            : nil
        let cumulative: Int64? = {
            guard let value, !stale, historyComplete else { return nil }
            return value - netInvested
        }()
        let unrealized: Int64? = {
            guard let cumulative, let realized else { return nil }
            return cumulative - realized
        }()

        var gaps: [FinanceInvestmentGap] = []
        if value == nil {
            gaps.append(FinanceInvestmentGap(kind: .missingValuation, accountID: account.id))
        }
        if stale {
            gaps.append(FinanceInvestmentGap(kind: .staleValuation, accountID: account.id, day: valuationDay))
        }
        if !historyComplete {
            gaps.append(FinanceInvestmentGap(kind: .missingContributionHistory, accountID: account.id,
                                             day: earliestRecordDay(accountActivities, valuationDay: valuationDay)))
        }
        for sell in pendingSells {
            gaps.append(FinanceInvestmentGap(kind: .incompleteCostBasis, accountID: account.id, day: sell.day))
        }

        return FinanceInvestmentPosition(
            accountID: account.id, accountName: account.name, currency: account.currency,
            portfolioValueCents: value, valuationDay: valuationDay,
            externalInCents: externalIn, externalOutCents: externalOut,
            dividendCents: dividend, feeCents: fee,
            realizedPnlCents: realized, cumulativePnlCents: cumulative,
            unrealizedPnlCents: unrealized,
            cumulativeBps: cumulative.flatMap { bps(cumulative: $0, netInvested: netInvested) },
            pendingCostBasisSellCount: pendingSells.count,
            gaps: sortGaps(gaps))
    }

    /// 多账户口径：只统计 active 投资账户，按币种分组，不引入汇率。
    public static func byCurrency(accounts: [FinanceAccount],
                                  activities: [FinanceInvestmentActivity],
                                  latest: [String: FinanceBalanceObservation],
                                  referenceDay: String,
                                  staleAfterDays: Int = defaultStaleAfterDays) -> [FinanceInvestmentCurrencyPosition] {
        let investmentAccounts = accounts.filter { $0.status == .active && $0.kind == .investment }
        let grouped = Dictionary(grouping: investmentAccounts, by: { $0.currency })
        let activitiesByAccount = Dictionary(grouping: activities, by: { $0.accountID })
        return grouped.keys.sorted().map { currency in
            let currencyAccounts = (grouped[currency] ?? []).sorted {
                $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name
            }
            let positions = currencyAccounts.map { account in
                position(account: account,
                         activities: activitiesByAccount[account.id] ?? [],
                         latestObservation: latest[account.id],
                         referenceDay: referenceDay,
                         staleAfterDays: staleAfterDays)
            }
            let allValuesKnown = positions.allSatisfy { $0.portfolioValueCents != nil }
            let portfolioValue: Int64? = allValuesKnown
                ? positions.reduce(Int64(0)) { $0 + ($1.portfolioValueCents ?? 0) }
                : nil
            let netInvested = positions.reduce(Int64(0)) { $0 + $1.netInvestedCents }
            let realized: Int64? = positions.allSatisfy { $0.realizedPnlCents != nil }
                ? positions.reduce(Int64(0)) { $0 + ($1.realizedPnlCents ?? 0) }
                : nil
            let cumulative: Int64? = positions.allSatisfy { $0.cumulativePnlCents != nil }
                ? positions.reduce(Int64(0)) { $0 + ($1.cumulativePnlCents ?? 0) }
                : nil
            let unrealized: Int64? = {
                guard let cumulative, let realized else { return nil }
                return cumulative - realized
            }()
            return FinanceInvestmentCurrencyPosition(
                currency: currency,
                portfolioValueCents: portfolioValue,
                netInvestedCents: netInvested,
                realizedPnlCents: realized,
                cumulativePnlCents: cumulative,
                unrealizedPnlCents: unrealized,
                cumulativeBps: cumulative.flatMap { bps(cumulative: $0, netInvested: netInvested) },
                dataDay: positions.compactMap(\.valuationDay).max(),
                accountCount: positions.count,
                missingValuationAccountCount: positions.filter { $0.portfolioValueCents == nil }.count,
                staleValuationAccountCount: positions.filter { position in
                    position.gaps.contains { $0.kind == .staleValuation }
                }.count,
                positions: positions,
                gaps: sortGaps(positions.flatMap(\.gaps)))
        }
    }

    private static func valuationIsStale(valuationDay: String?, activities: [FinanceInvestmentActivity],
                                         referenceDay: String, staleAfterDays: Int) -> Bool {
        guard let valuationDay else { return false }
        if let age = dayDistance(from: valuationDay, to: referenceDay), age > staleAfterDays {
            return true
        }
        let latestCashFlowDay = activities
            .filter { isCashFlow($0.kind) }
            .map(\.day)
            .max()
        return latestCashFlowDay.map { $0 > valuationDay } ?? false
    }

    private static func isCashFlow(_ kind: FinanceInvestmentActivityKind) -> Bool {
        switch kind {
        case .externalIn, .externalOut, .dividend, .fee: return true
        case .buy, .sell: return false
        }
    }

    private static func contributionHistoryIsComplete(_ activities: [FinanceInvestmentActivity],
                                                      valueCents: Int64?,
                                                      valuationDay: String?) -> Bool {
        guard let first = activities.min(by: activityOrder) else {
            return (valueCents ?? 0) == 0
        }
        guard first.kind == .externalIn else { return false }
        if let valuationDay, let valueCents, valueCents != 0, valuationDay < first.day {
            return false
        }
        return true
    }

    private static func activityOrder(_ lhs: FinanceInvestmentActivity,
                                      _ rhs: FinanceInvestmentActivity) -> Bool {
        lhs.day == rhs.day ? lhs.id < rhs.id : lhs.day < rhs.day
    }

    private static func earliestRecordDay(_ activities: [FinanceInvestmentActivity],
                                          valuationDay: String?) -> String? {
        var days = activities.map(\.day)
        if let valuationDay { days.append(valuationDay) }
        return days.min()
    }

    private static func dayDistance(from startDay: String, to endDay: String) -> Int? {
        guard let start = TimestampFormatting.dayDate(startDay),
              let end = TimestampFormatting.dayDate(endDay) else { return nil }
        return Calendar.current.dateComponents([.day], from: start, to: end).day
    }

    private static func bps(cumulative: Int64, netInvested: Int64) -> Int? {
        guard netInvested > 0 else { return nil }
        var exact = Decimal(cumulative) * 10_000 / Decimal(netInvested)
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    private static func sortGaps(_ gaps: [FinanceInvestmentGap]) -> [FinanceInvestmentGap] {
        gaps.sorted { lhs, rhs in
            let lhsRank = gapRank(lhs.kind)
            let rhsRank = gapRank(rhs.kind)
            if lhsRank != rhsRank { return lhsRank < rhsRank }
            if lhs.accountID != rhs.accountID { return lhs.accountID < rhs.accountID }
            return (lhs.day ?? "") < (rhs.day ?? "")
        }
    }

    private static func gapRank(_ kind: FinanceInvestmentGapKind) -> Int {
        switch kind {
        case .missingValuation: return 0
        case .staleValuation: return 1
        case .missingContributionHistory: return 2
        case .incompleteCostBasis: return 3
        }
    }
}

extension VoiceOSStore {
    /// 全部投资活动，按账户、日期与标识排序；指定账户时只返回该账户。
    public func financeInvestmentActivities(accountID: String? = nil) throws -> [FinanceInvestmentActivity] {
        let rows: [[String: String]]
        if let accountID {
            rows = try db.query("""
            SELECT id,account_id,kind,amount_cents,currency,day,cost_basis_cents,note,source
            FROM finance_investment_activities WHERE account_id=? ORDER BY day,id
            """, [accountID])
        } else {
            rows = try db.query("""
            SELECT id,account_id,kind,amount_cents,currency,day,cost_basis_cents,note,source
            FROM finance_investment_activities ORDER BY account_id,day,id
            """)
        }
        return try rows.map { try Self.decodeFinanceInvestmentActivity($0) }
    }

    public func financeInvestmentActivity(id: String) throws -> FinanceInvestmentActivity? {
        try db.query("""
        SELECT id,account_id,kind,amount_cents,currency,day,cost_basis_cents,note,source
        FROM finance_investment_activities WHERE id=?
        """, [id]).first.map { try Self.decodeFinanceInvestmentActivity($0) }
    }

    /// 记录一条投资活动。金额恒正，方向由 kind 决定；币种随账户，不引入汇率。
    @discardableResult
    public func createFinanceInvestmentActivity(accountID: String,
                                                kind: FinanceInvestmentActivityKind,
                                                amountCents: Int64,
                                                day: String,
                                                costBasisCents: Int64? = nil,
                                                note: String = "",
                                                source: FinanceInvestmentActivitySource = .manual) throws -> FinanceInvestmentActivity {
        let account = try financeInvestmentAccount(accountID: accountID, requireActive: true)
        let activity = try Self.validatedInvestmentActivity(
            id: UUID().uuidString.lowercased(), account: account, kind: kind,
            amountCents: amountCents, day: day, costBasisCents: costBasisCents,
            note: note, source: source)
        try db.execute("""
        INSERT INTO finance_investment_activities(id,account_id,kind,amount_cents,currency,day,cost_basis_cents,note,source)
        VALUES(?,?,?,?,?,?,?,?,?)
        """, [activity.id, activity.accountID, activity.kind.rawValue, String(activity.amountCents),
              activity.currency, activity.day, activity.costBasisCents.map { String($0) },
              activity.note, activity.source.rawValue])
        return activity
    }

    /// 按 id 全量替换可编辑字段；账户与来源不变，归档账户的历史仍可订正。
    @discardableResult
    public func updateFinanceInvestmentActivity(id: String,
                                                kind: FinanceInvestmentActivityKind,
                                                amountCents: Int64,
                                                day: String,
                                                costBasisCents: Int64?,
                                                note: String) throws -> FinanceInvestmentActivity {
        guard let existing = try financeInvestmentActivity(id: id) else {
            throw VoiceOSError("投资活动不存在")
        }
        let account = try financeInvestmentAccount(accountID: existing.accountID, requireActive: false)
        let activity = try Self.validatedInvestmentActivity(
            id: id, account: account, kind: kind, amountCents: amountCents, day: day,
            costBasisCents: costBasisCents, note: note, source: existing.source)
        try db.execute("""
        UPDATE finance_investment_activities
        SET kind=?,amount_cents=?,currency=?,day=?,cost_basis_cents=?,note=?
        WHERE id=?
        """, [activity.kind.rawValue, String(activity.amountCents), activity.currency, activity.day,
              activity.costBasisCents.map { String($0) }, activity.note, id])
        return activity
    }

    public func deleteFinanceInvestmentActivity(id: String) throws {
        try db.execute("DELETE FROM finance_investment_activities WHERE id=?", [id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("投资活动不存在") }
    }

    private func financeInvestmentAccount(accountID: String, requireActive: Bool) throws -> FinanceAccount {
        guard let row = try db.query(
            "SELECT id,name,kind,status,currency FROM finance_accounts WHERE id=?", [accountID]
        ).first else {
            throw VoiceOSError("账户不存在")
        }
        guard let id = row["id"], let name = row["name"], let currency = row["currency"],
              let kind = FinanceAccountKind(rawValue: row["kind"] ?? ""),
              let status = FinanceAccountStatus(rawValue: row["status"] ?? "") else {
            throw VoiceOSError("账户记录损坏")
        }
        guard kind == .investment else { throw VoiceOSError("仅投资账户可以记录投资活动") }
        if requireActive, status != .active {
            throw VoiceOSError("账户已归档，不能记录投资活动")
        }
        return FinanceAccount(id: id, name: name, kind: kind, status: status, currency: currency)
    }

    private static func validatedInvestmentActivity(id: String, account: FinanceAccount,
                                                    kind: FinanceInvestmentActivityKind,
                                                    amountCents: Int64, day: String,
                                                    costBasisCents: Int64?, note: String,
                                                    source: FinanceInvestmentActivitySource) throws -> FinanceInvestmentActivity {
        guard amountCents > 0 else { throw VoiceOSError("投资活动金额必须为正") }
        guard let date = TimestampFormatting.dayDate(day),
              TimestampFormatting.dayString(date) == day else {
            throw VoiceOSError("发生日期不合法（应为 YYYY-MM-DD）")
        }
        if let costBasisCents {
            guard kind == .sell else { throw VoiceOSError("只有卖出活动可以填写成本") }
            guard costBasisCents >= 0 else { throw VoiceOSError("成本金额不能为负") }
        }
        let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
        return FinanceInvestmentActivity(id: id, accountID: account.id, kind: kind,
                                         amountCents: amountCents, currency: account.currency,
                                         day: day, costBasisCents: costBasisCents,
                                         note: trimmedNote, source: source)
    }

    private static func decodeFinanceInvestmentActivity(_ row: [String: String]) throws -> FinanceInvestmentActivity {
        guard let id = row["id"], let accountID = row["account_id"],
              let kind = FinanceInvestmentActivityKind(rawValue: row["kind"] ?? ""),
              let amount = row["amount_cents"].flatMap(Int64.init),
              let currency = row["currency"], let day = row["day"],
              let source = FinanceInvestmentActivitySource(rawValue: row["source"] ?? "") else {
            throw VoiceOSError("投资活动记录损坏")
        }
        return FinanceInvestmentActivity(id: id, accountID: accountID, kind: kind,
                                         amountCents: amount, currency: currency, day: day,
                                         costBasisCents: row["cost_basis_cents"].flatMap(Int64.init),
                                         note: row["note"] ?? "", source: source)
    }
}