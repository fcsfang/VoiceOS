import Foundation

/// 目标资产口径的缺口；未知值不按零顶替。
public enum FinanceGoalGap: String, CaseIterable, Codable, Sendable {
    /// 目标尚未计入任何账户，资产口径不存在。
    case noIncludedAccounts
    /// 计入账户缺当前核对余额（或已归档），资产合计待核对。
    case missingAccountBalances
}

/// 单个目标在某一时点的计算结果。金额均为当前购买力的整数分。
public struct FinanceGoalProjection: Equatable, Sendable {
    public let goalID: String
    /// 目标资产 = 月预算 × 12 ÷ 年提取率；目标参数不成立时为 nil。
    public let targetAssetsCents: Int64?
    /// 计入账户最新已核对余额合计；没有计入账户或任一计入账户无法提供余额时为 nil。
    public let investableCents: Int64?
    /// 进度 = 合格可投资资产 ÷ 目标资产；未定义时为 nil。
    public let progress: Decimal?
    /// 月支出覆盖估算 = 合格可投资资产 × 年提取率 ÷ 12。
    public let monthlyCoverageCents: Int64?
    /// 无法提供当前余额的计入账户：缺失、已归档或负债账户。
    public let missingAccountIDs: [String]
    /// 计入账户最新观测日的最早值；资产合计未定义时为 nil。
    public let dataDay: String?
    public let gaps: [FinanceGoalGap]

    public init(goalID: String, targetAssetsCents: Int64?, investableCents: Int64?,
                progress: Decimal?, monthlyCoverageCents: Int64?, missingAccountIDs: [String],
                dataDay: String?, gaps: [FinanceGoalGap]) {
        self.goalID = goalID
        self.targetAssetsCents = targetAssetsCents
        self.investableCents = investableCents
        self.progress = progress
        self.monthlyCoverageCents = monthlyCoverageCents
        self.missingAccountIDs = missingAccountIDs
        self.dataDay = dataDay
        self.gaps = gaps
    }
}

/// 目标的纯计算：不触库，只把计入账户及其最新观测变成可展示的数值。
public enum FinanceGoals {
    /// 示意默认提取率 3%（万分比 300）。
    public static let defaultWithdrawalRateBps = 300

    /// 任一计入账户缺当前余额时资产合计为 nil：缺失账户不以零顶替，
    /// 部分合计会把进度错误地压向零。
    public static func projection(goal: FinanceGoal, accounts: [FinanceAccount],
                                  latest: [String: FinanceBalanceObservation]) -> FinanceGoalProjection {
        let accountsByID = Dictionary(accounts.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let included = Array(Set(goal.includedAccountIDs)).sorted()
        var investable: Int64 = 0
        var missingAccountIDs: [String] = []
        var observationDays: [String] = []
        for accountID in included {
            guard let account = accountsByID[accountID],
                  account.status == .active,
                  account.kind != .liability,
                  let observation = latest[accountID] else {
                missingAccountIDs.append(accountID)
                continue
            }
            investable += observation.amountCents
            observationDays.append(observation.day)
        }

        var gaps: [FinanceGoalGap] = []
        if included.isEmpty { gaps.append(.noIncludedAccounts) }
        if !missingAccountIDs.isEmpty { gaps.append(.missingAccountBalances) }
        let investableCents: Int64? = included.isEmpty || !missingAccountIDs.isEmpty ? nil : investable

        let targetAssetsCents: Int64? = goal.monthlySpendCents > 0 && goal.withdrawalRateBps > 0
            ? roundedCents(Decimal(goal.monthlySpendCents) * Decimal(120_000) / Decimal(goal.withdrawalRateBps))
            : nil
        let progress: Decimal? = {
            guard let investableCents, let targetAssetsCents, targetAssetsCents != 0 else { return nil }
            return Decimal(investableCents) / Decimal(targetAssetsCents)
        }()
        let monthlyCoverageCents: Int64? = {
            guard let investableCents, goal.withdrawalRateBps > 0 else { return nil }
            return roundedCents(Decimal(investableCents) * Decimal(goal.withdrawalRateBps) / Decimal(120_000))
        }()
        return FinanceGoalProjection(
            goalID: goal.id, targetAssetsCents: targetAssetsCents,
            investableCents: investableCents, progress: progress,
            monthlyCoverageCents: monthlyCoverageCents,
            missingAccountIDs: missingAccountIDs,
            dataDay: investableCents == nil ? nil : observationDays.min(),
            gaps: gaps)
    }

    /// 进度百分数保留两位小数，四舍五入（half away from zero）：0.00625 → 0.63。
    public static func progressPercent(_ progress: Decimal) -> Decimal {
        var source = progress * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 2, .plain)
        return rounded
    }

    /// 金额取整到分，四舍五入（half away from zero）。
    private static func roundedCents(_ value: Decimal) -> Int64 {
        var source = value
        var rounded = Decimal()
        NSDecimalRound(&rounded, &source, 0, .plain)
        return NSDecimalNumber(decimal: rounded).int64Value
    }
}

/// 默认目标模板；id 固定，createDefaultFinanceGoals 以 id 判定是否已创建。
private let financeDefaultGoalTemplates: [(id: String, name: String, targetYear: Int, monthlySpendCents: Int64)] = [
    ("goal-2036-basic", "2036 基础生活", 2036, 400_000),
    ("goal-2046-full", "2046 完整生活", 2046, 800_000)
]

extension VoiceOSStore {
    /// 全部目标；缺省按 active 在前、目标年份升序，调用方可按状态筛选。
    public func financeGoals(status: FinanceGoalStatus? = nil) throws -> [FinanceGoal] {
        let rows: [[String: String]]
        if let status {
            rows = try db.query("""
            SELECT id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status
            FROM finance_goals WHERE status=? ORDER BY target_year,id
            """, [status.rawValue])
        } else {
            rows = try db.query("""
            SELECT id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status
            FROM finance_goals
            ORDER BY CASE status WHEN 'active' THEN 0 ELSE 1 END,target_year,id
            """)
        }
        return try rows.map { try financeGoal($0) }
    }

    public func financeGoal(id: String) throws -> FinanceGoal? {
        try db.query("""
        SELECT id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status
        FROM finance_goals WHERE id=?
        """, [id]).first.map { try financeGoal($0) }
    }

    @discardableResult
    public func createFinanceGoal(name: String, targetYear: Int, monthlySpendCents: Int64,
                                  withdrawalRateBps: Int = FinanceGoals.defaultWithdrawalRateBps,
                                  includedAccountIDs: [String] = []) throws -> FinanceGoal {
        let inputs = try financeGoalInputs(name: name, targetYear: targetYear,
                                           monthlySpendCents: monthlySpendCents,
                                           withdrawalRateBps: withdrawalRateBps,
                                           includedAccountIDs: includedAccountIDs)
        let goal = FinanceGoal(id: UUID().uuidString.lowercased(), name: inputs.name,
                               targetYear: targetYear, monthlySpendCents: monthlySpendCents,
                               withdrawalRateBps: withdrawalRateBps, status: .active,
                               includedAccountIDs: inputs.accountIDs)
        try db.transaction {
            try db.execute("""
            INSERT INTO finance_goals(id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status)
            VALUES(?,?,?,?,?,?)
            """, [goal.id, goal.name, String(goal.targetYear), String(goal.monthlySpendCents),
                  String(goal.withdrawalRateBps), goal.status.rawValue])
            try financeSetGoalAccounts(goalID: goal.id, accountIDs: inputs.accountIDs)
        }
        return goal
    }

    /// 名称、年份、月预算、提取率与计入账户整体替换；状态保持调用前的值。
    @discardableResult
    public func updateFinanceGoal(id: String, name: String, targetYear: Int, monthlySpendCents: Int64,
                                  withdrawalRateBps: Int, includedAccountIDs: [String]) throws -> FinanceGoal {
        guard let existing = try financeGoal(id: id) else { throw VoiceOSError("目标不存在") }
        let inputs = try financeGoalInputs(name: name, targetYear: targetYear,
                                           monthlySpendCents: monthlySpendCents,
                                           withdrawalRateBps: withdrawalRateBps,
                                           includedAccountIDs: includedAccountIDs)
        try db.transaction {
            try db.execute("""
            UPDATE finance_goals SET name=?,target_year=?,monthly_spend_cents=?,withdrawal_rate_bps=?
            WHERE id=?
            """, [inputs.name, String(targetYear), String(monthlySpendCents),
                  String(withdrawalRateBps), id])
            try financeSetGoalAccounts(goalID: id, accountIDs: inputs.accountIDs)
        }
        return FinanceGoal(id: id, name: inputs.name, targetYear: targetYear,
                           monthlySpendCents: monthlySpendCents, withdrawalRateBps: withdrawalRateBps,
                           status: existing.status, includedAccountIDs: inputs.accountIDs)
    }

    /// 归档保留目标与关联行；重复归档收敛到同一状态。
    @discardableResult
    public func archiveFinanceGoal(id: String) throws -> FinanceGoal {
        guard let existing = try financeGoal(id: id) else { throw VoiceOSError("目标不存在") }
        try db.execute("UPDATE finance_goals SET status=? WHERE id=?",
                       [FinanceGoalStatus.archived.rawValue, id])
        return FinanceGoal(id: existing.id, name: existing.name, targetYear: existing.targetYear,
                           monthlySpendCents: existing.monthlySpendCents,
                           withdrawalRateBps: existing.withdrawalRateBps, status: .archived,
                           includedAccountIDs: existing.includedAccountIDs)
    }

    /// 创建 2036 基础生活与 2046 完整生活两个默认目标；已有同标识目标时原样保留，
    /// 包括用户改过的金额与已归档状态。
    @discardableResult
    public func createDefaultFinanceGoals() throws -> [FinanceGoal] {
        try db.transaction {
            for template in financeDefaultGoalTemplates {
                guard try db.query("SELECT 1 FROM finance_goals WHERE id=?", [template.id]).isEmpty else { continue }
                try db.execute("""
                INSERT INTO finance_goals(id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status)
                VALUES(?,?,?,?,?,'active')
                """, [template.id, template.name, String(template.targetYear),
                      String(template.monthlySpendCents),
                      String(FinanceGoals.defaultWithdrawalRateBps)])
            }
            return try financeDefaultGoalTemplates.compactMap { try financeGoal(id: $0.id) }
        }
    }

    public func financeGoalProjection(goalID: String) throws -> FinanceGoalProjection {
        guard let goal = try financeGoal(id: goalID) else { throw VoiceOSError("目标不存在") }
        var latest: [String: FinanceBalanceObservation] = [:]
        for account in try financeAccounts() where goal.includedAccountIDs.contains(account.id) {
            let accountID = account.id
            if let observation = try latestFinanceBalanceObservation(accountID: accountID) {
                latest[accountID] = try financeLiveBalance(observation, kind: account.kind)
            }
        }
        return FinanceGoals.projection(goal: goal, accounts: try financeAccounts(), latest: latest)
    }

    private func financeGoalInputs(name: String, targetYear: Int, monthlySpendCents: Int64,
                                   withdrawalRateBps: Int, includedAccountIDs: [String])
        throws -> (name: String, accountIDs: [String]) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VoiceOSError("请输入目标名称") }
        guard (2000...2200).contains(targetYear) else {
            throw VoiceOSError("目标年份应在 2000 到 2200 之间")
        }
        guard monthlySpendCents > 0 else { throw VoiceOSError("月预算必须大于零") }
        guard (1...10_000).contains(withdrawalRateBps) else {
            throw VoiceOSError("提取率应在 0.01% 到 100% 之间")
        }
        let accountIDs = Array(Set(includedAccountIDs)).sorted()
        for accountID in accountIDs {
            guard let row = try db.query("SELECT kind,status FROM finance_accounts WHERE id=?",
                                         [accountID]).first else {
                throw VoiceOSError("计入账户不存在")
            }
            guard row["status"] == FinanceAccountStatus.active.rawValue else {
                throw VoiceOSError("计入账户已归档")
            }
            guard row["kind"] != FinanceAccountKind.liability.rawValue else {
                throw VoiceOSError("负债账户不能计入目标")
            }
        }
        return (name, accountIDs)
    }

    private func financeSetGoalAccounts(goalID: String, accountIDs: [String]) throws {
        try db.execute("DELETE FROM finance_goal_accounts WHERE goal_id=?", [goalID])
        for accountID in accountIDs {
            try db.execute("INSERT INTO finance_goal_accounts(id,goal_id,account_id) VALUES(?,?,?)",
                           [UUID().uuidString.lowercased(), goalID, accountID])
        }
    }

    private func financeGoal(_ row: [String: String]) throws -> FinanceGoal {
        guard let id = row["id"] else { throw VoiceOSError("财务目标记录损坏") }
        let accountIDs = try db.query("""
        SELECT account_id FROM finance_goal_accounts WHERE goal_id=? ORDER BY account_id
        """, [id]).compactMap { $0["account_id"] }
        return try Self.financeGoal(row, accountIDs: accountIDs)
    }

    private static func financeGoal(_ row: [String: String], accountIDs: [String]) throws -> FinanceGoal {
        guard let id = row["id"], let name = row["name"],
              let targetYear = row["target_year"].flatMap(Int.init),
              let monthlySpendCents = row["monthly_spend_cents"].flatMap(Int64.init),
              let withdrawalRateBps = row["withdrawal_rate_bps"].flatMap(Int.init),
              let status = FinanceGoalStatus(rawValue: row["status"] ?? "") else {
            throw VoiceOSError("财务目标记录损坏")
        }
        return FinanceGoal(id: id, name: name, targetYear: targetYear,
                           monthlySpendCents: monthlySpendCents,
                           withdrawalRateBps: withdrawalRateBps, status: status,
                           includedAccountIDs: accountIDs)
    }
}