import Foundation

/// 长期情景的有效假设。收入与预算都是当前购买力口径；通胀只用于把名义值折算到
/// 目标年份，名义收入与名义预算按同一通胀率放大，因此通胀不改变实际达成节奏。
public struct FinanceScenarioAssumptions: Equatable, Sendable {
    /// 当前购买力月收入；nil 表示收入未知，路径不硬算。
    public let monthlyIncomeCents: Int64?
    /// 当前购买力月预算（支出口径）。
    public let monthlyBudgetCents: Int64
    /// 名义年化通胀，万分比；0 表示名义值等于当前购买力。
    public let inflationBps: Int
    /// 年提取率，万分比。
    public let withdrawalRateBps: Int

    public init(monthlyIncomeCents: Int64?, monthlyBudgetCents: Int64,
                inflationBps: Int, withdrawalRateBps: Int) {
        self.monthlyIncomeCents = monthlyIncomeCents
        self.monthlyBudgetCents = monthlyBudgetCents
        self.inflationBps = inflationBps
        self.withdrawalRateBps = withdrawalRateBps
    }
}

/// 调用方对 F08 目标基线的逐项覆盖；nil 表示沿用目标值（通胀的缺省值为 0）。
public struct FinanceScenarioOverrides: Equatable, Sendable {
    public var monthlyIncomeCents: Int64?
    public var monthlyBudgetCents: Int64?
    public var inflationBps: Int?
    public var withdrawalRateBps: Int?

    public init(monthlyIncomeCents: Int64? = nil, monthlyBudgetCents: Int64? = nil,
                inflationBps: Int? = nil, withdrawalRateBps: Int? = nil) {
        self.monthlyIncomeCents = monthlyIncomeCents
        self.monthlyBudgetCents = monthlyBudgetCents
        self.inflationBps = inflationBps
        self.withdrawalRateBps = withdrawalRateBps
    }
}

/// 假设不成立时的结构化错误；文案供界面直接展示。
public enum FinanceScenarioValidationError: Error, Equatable, Sendable {
    case invalidIncomeCents(Int64)
    case invalidBudgetCents(Int64)
    case invalidInflationBps(Int)
    case invalidWithdrawalRateBps(Int)
    case invalidReferenceDay(String)
    case targetYearNotAfterStartYear(startYear: Int, targetYear: Int)

    public var message: String {
        switch self {
        case .invalidIncomeCents(let cents):
            return "月收入不能为负（分）：\(cents)"
        case .invalidBudgetCents(let cents):
            return "月预算必须大于零（分）：\(cents)"
        case .invalidInflationBps(let bps):
            return "通胀假设应在 -99.99% 到 100% 之间：\(bps) bps"
        case .invalidWithdrawalRateBps(let bps):
            return "提取率应在 0.01% 到 100% 之间：\(bps) bps"
        case .invalidReferenceDay(let day):
            return "数据日期不合法（应为 YYYY-MM-DD）：\(day)"
        case .targetYearNotAfterStartYear(let startYear, let targetYear):
            return "目标年份 \(targetYear) 必须晚于数据日期所在年 \(startYear)"
        }
    }
}

extension FinanceScenarioValidationError: LocalizedError {
    public var errorDescription: String? { message }
}

/// 情景本身的披露项；未知值不按零顶替。
public enum FinanceScenarioGap: Equatable, Sendable {
    case incomeUnknown
    case investableUnknown
    /// 预算高于收入，净储蓄为负，路径持续下降。
    case budgetExceedsIncome
    case notReachedByTargetYear
}

/// 单年轨迹行。金额均为该年名义值、整数分；第 0 年只含当前资产，不计储蓄。
public struct FinanceScenarioYear: Equatable, Sendable {
    public let year: Int
    public let monthlyIncomeCents: Int64
    public let monthlyBudgetCents: Int64
    public let annualSavingsCents: Int64
    public let projectedAssetsCents: Int64
    /// 按当年名义预算与提取率折算的目标资产，与同年资产同一口径比较。
    public let nominalTargetAssetsCents: Int64
    /// 当年年末资产是否达到当年名义目标。
    public let reached: Bool

    public init(year: Int, monthlyIncomeCents: Int64, monthlyBudgetCents: Int64,
                annualSavingsCents: Int64, projectedAssetsCents: Int64,
                nominalTargetAssetsCents: Int64, reached: Bool) {
        self.year = year
        self.monthlyIncomeCents = monthlyIncomeCents
        self.monthlyBudgetCents = monthlyBudgetCents
        self.annualSavingsCents = annualSavingsCents
        self.projectedAssetsCents = projectedAssetsCents
        self.nominalTargetAssetsCents = nominalTargetAssetsCents
        self.reached = reached
    }
}

public struct FinanceLongTermScenarioResult: Equatable, Sendable {
    public let goalID: String
    /// 数据日期，YYYY-MM-DD；轨迹从该日所在年开始。
    public let dataDay: String
    public let startYear: Int
    public let targetYear: Int
    public let assumptions: FinanceScenarioAssumptions
    /// 当前购买力目标，与 F08 的「月预算 × 12 ÷ 年提取率」一致。
    public let realTargetAssetsCents: Int64
    /// 目标年份的名义目标资产（按通胀折算后的当年预算）。
    public let targetYearNominalTargetCents: Int64
    public let startInvestableCents: Int64?
    public let years: [FinanceScenarioYear]
    public let reachedYear: Int?
    public let gaps: [FinanceScenarioGap]

    public init(goalID: String, dataDay: String, startYear: Int, targetYear: Int,
                assumptions: FinanceScenarioAssumptions, realTargetAssetsCents: Int64,
                targetYearNominalTargetCents: Int64, startInvestableCents: Int64?,
                years: [FinanceScenarioYear], reachedYear: Int?,
                gaps: [FinanceScenarioGap]) {
        self.goalID = goalID
        self.dataDay = dataDay
        self.startYear = startYear
        self.targetYear = targetYear
        self.assumptions = assumptions
        self.realTargetAssetsCents = realTargetAssetsCents
        self.targetYearNominalTargetCents = targetYearNominalTargetCents
        self.startInvestableCents = startInvestableCents
        self.years = years
        self.reachedYear = reachedYear
        self.gaps = gaps
    }
}

/// 长期情景的纯计算：不触库、不写账本。收入与预算按当前购买力输入，
/// 名义通胀同时放大收入和预算；路径只含储蓄累积，不含投资收益。
public enum FinanceScenario {
    /// 通胀缺省为 0，名义值与当前购买力一致，不替用户假设一个通胀率。
    public static let defaultInflationBps = 0

    public static func project(goal: FinanceGoal, referenceDay: String,
                               investableCents: Int64?,
                               overrides: FinanceScenarioOverrides = FinanceScenarioOverrides())
        throws -> FinanceLongTermScenarioResult {
        guard let referenceDate = scenarioDayDate(referenceDay) else {
            throw FinanceScenarioValidationError.invalidReferenceDay(referenceDay)
        }
        let startYear = scenarioYear(of: referenceDate)
        guard goal.targetYear > startYear else {
            throw FinanceScenarioValidationError.targetYearNotAfterStartYear(
                startYear: startYear, targetYear: goal.targetYear)
        }
        let budget = overrides.monthlyBudgetCents ?? goal.monthlySpendCents
        guard budget > 0 else {
            throw FinanceScenarioValidationError.invalidBudgetCents(budget)
        }
        let withdrawalRate = overrides.withdrawalRateBps ?? goal.withdrawalRateBps
        guard (1...10_000).contains(withdrawalRate) else {
            throw FinanceScenarioValidationError.invalidWithdrawalRateBps(withdrawalRate)
        }
        let inflation = overrides.inflationBps ?? defaultInflationBps
        guard (-9_999...10_000).contains(inflation) else {
            throw FinanceScenarioValidationError.invalidInflationBps(inflation)
        }
        if let income = overrides.monthlyIncomeCents, income < 0 {
            throw FinanceScenarioValidationError.invalidIncomeCents(income)
        }

        let assumptions = FinanceScenarioAssumptions(
            monthlyIncomeCents: overrides.monthlyIncomeCents,
            monthlyBudgetCents: budget,
            inflationBps: inflation,
            withdrawalRateBps: withdrawalRate)
        let realTarget = scenarioRoundedCents(Decimal(budget) * Decimal(120_000) / Decimal(withdrawalRate))
        let base = Decimal(1) + Decimal(inflation) / Decimal(10_000)
        var targetFactor = Decimal(1)
        for _ in 0..<(goal.targetYear - startYear) {
            targetFactor *= base
        }
        let targetBudget = scenarioRoundedCents(Decimal(budget) * targetFactor)
        let targetNominal = scenarioRoundedCents(Decimal(targetBudget) * Decimal(120_000) / Decimal(withdrawalRate))

        var gaps: [FinanceScenarioGap] = []
        if overrides.monthlyIncomeCents == nil {
            gaps.append(.incomeUnknown)
        }
        if investableCents == nil {
            gaps.append(.investableUnknown)
        }
        let years: [FinanceScenarioYear]
        var reachedYear: Int?
        if let income = overrides.monthlyIncomeCents, let investable = investableCents {
            if income < budget {
                gaps.append(.budgetExceedsIncome)
            }
            var factor = Decimal(1)
            var monthlyIncome = scenarioRoundedCents(Decimal(income) * factor)
            var monthlyBudget = scenarioRoundedCents(Decimal(budget) * factor)
            var assets = investable
            var rows: [FinanceScenarioYear] = []
            for year in startYear...goal.targetYear {
                if year > startYear {
                    factor *= base
                    monthlyIncome = scenarioRoundedCents(Decimal(income) * factor)
                    monthlyBudget = scenarioRoundedCents(Decimal(budget) * factor)
                    assets += 12 * (monthlyIncome - monthlyBudget)
                }
                let savings = year == startYear ? 0 : 12 * (monthlyIncome - monthlyBudget)
                let yearTarget = scenarioRoundedCents(
                    Decimal(monthlyBudget) * Decimal(120_000) / Decimal(withdrawalRate))
                let reached = assets >= yearTarget
                if reached, reachedYear == nil {
                    reachedYear = year
                }
                rows.append(FinanceScenarioYear(
                    year: year, monthlyIncomeCents: monthlyIncome,
                    monthlyBudgetCents: monthlyBudget, annualSavingsCents: savings,
                    projectedAssetsCents: assets, nominalTargetAssetsCents: yearTarget,
                    reached: reached))
            }
            years = rows
            if reachedYear == nil {
                gaps.append(.notReachedByTargetYear)
            }
        } else {
            years = []
        }

        return FinanceLongTermScenarioResult(
            goalID: goal.id, dataDay: referenceDay, startYear: startYear,
            targetYear: goal.targetYear, assumptions: assumptions,
            realTargetAssetsCents: realTarget,
            targetYearNominalTargetCents: targetNominal,
            startInvestableCents: investableCents, years: years,
            reachedYear: reachedYear, gaps: gaps)
    }
}

private let scenarioUTC = TimeZone(secondsFromGMT: 0)!

private func scenarioDayDate(_ day: String) -> Date? {
    guard let date = TimestampFormatting.dayDate(day, timeZone: scenarioUTC),
          TimestampFormatting.dayString(date, timeZone: scenarioUTC) == day else { return nil }
    return date
}

private func scenarioYear(of date: Date) -> Int {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = scenarioUTC
    return calendar.component(.year, from: date)
}

private func scenarioRoundedCents(_ value: Decimal) -> Int64 {
    var source = value
    var rounded = Decimal()
    NSDecimalRound(&rounded, &source, 0, .plain)
    return NSDecimalNumber(decimal: rounded).int64Value
}