import XCTest
import Foundation
@testable import VoiceOSCore

final class FinanceScenarioChecks: XCTestCase {
    private func goal(monthlySpendCents: Int64 = 400_000,
                      withdrawalRateBps: Int = 300,
                      targetYear: Int = 2036) -> FinanceGoal {
        FinanceGoal(id: "goal-2036", name: "2036 基础生活", targetYear: targetYear,
                    monthlySpendCents: monthlySpendCents, withdrawalRateBps: withdrawalRateBps,
                    status: .active)
    }

    private func project(overrides: FinanceScenarioOverrides = FinanceScenarioOverrides(),
                         investableCents: Int64? = 2_000_000,
                         goal: FinanceGoal? = nil) throws -> FinanceLongTermScenarioResult {
        try FinanceScenario.project(goal: goal ?? self.goal(), referenceDay: "2026-12-02",
                                    investableCents: investableCents, overrides: overrides)
    }

    func testWithdrawalAndBudgetAssumptionsMoveTargetAssets() throws {
        let baseline = try project(overrides: FinanceScenarioOverrides(monthlyIncomeCents: 2_000_000))
        XCTAssertEqual(baseline.realTargetAssetsCents, 160_000_000, "¥4,000 × 12 ÷ 3% = ¥160 万")
        XCTAssertEqual(baseline.targetYearNominalTargetCents, 160_000_000, "通胀缺省为 0")

        let higherWithdrawal = try project(overrides: FinanceScenarioOverrides(
            monthlyIncomeCents: 2_000_000, withdrawalRateBps: 400))
        XCTAssertEqual(higherWithdrawal.realTargetAssetsCents, 120_000_000,
                       "提取率 3% → 4%，目标资产下降")
        XCTAssertLessThan(higherWithdrawal.realTargetAssetsCents, baseline.realTargetAssetsCents)

        let higherBudget = try project(overrides: FinanceScenarioOverrides(
            monthlyIncomeCents: 2_000_000, monthlyBudgetCents: 440_000))
        XCTAssertEqual(higherBudget.realTargetAssetsCents, 176_000_000, "预算 +10%，目标资产上升")
        XCTAssertGreaterThan(higherBudget.realTargetAssetsCents, baseline.realTargetAssetsCents)
    }

    func testInflationAssumptionMovesNominalTrajectory() throws {
        let noInflation = try project(overrides: FinanceScenarioOverrides(monthlyIncomeCents: 2_000_000))
        XCTAssertEqual(noInflation.years.count, 11, "2026 到 2036 逐年")
        XCTAssertEqual(noInflation.years.first?.year, 2026)
        XCTAssertEqual(noInflation.years.first?.projectedAssetsCents, 2_000_000, "第 0 年只含当前资产")
        XCTAssertEqual(noInflation.years.first?.annualSavingsCents, 0)
        XCTAssertEqual(noInflation.years.last?.projectedAssetsCents, 194_000_000,
                       "¥20,000 收入 − ¥4,000 预算，每年存 ¥192,000，十年后 ¥194,000")
        XCTAssertEqual(noInflation.reachedYear, 2035)

        let withInflation = try project(overrides: FinanceScenarioOverrides(
            monthlyIncomeCents: 2_000_000, inflationBps: 300))
        XCTAssertEqual(withInflation.years.first?.projectedAssetsCents, 2_000_000)
        XCTAssertEqual(withInflation.years.last?.projectedAssetsCents, 228_709_664,
                       "收入与预算按 3% 名义通胀同步放大后的 2036 年末资产")
        XCTAssertEqual(withInflation.years.last?.nominalTargetAssetsCents, 215_026_800,
                       "2036 年名义目标 = 当年名义预算 × 12 ÷ 3%")
        XCTAssertEqual(withInflation.reachedYear, 2036)
        XCTAssertEqual(withInflation.realTargetAssetsCents, 160_000_000,
                       "当前购买力目标不随通胀改变")
    }

    func testUnknownInputsDiscloseGapsInsteadOfZero() throws {
        let incomeUnknown = try project()
        XCTAssertEqual(incomeUnknown.years, [])
        XCTAssertNil(incomeUnknown.reachedYear)
        XCTAssertEqual(incomeUnknown.gaps, [.incomeUnknown])
        XCTAssertEqual(incomeUnknown.realTargetAssetsCents, 160_000_000,
                       "收入未知不影响目标资产口径")

        let investableUnknown = try project(
            overrides: FinanceScenarioOverrides(monthlyIncomeCents: 2_000_000),
            investableCents: nil)
        XCTAssertEqual(investableUnknown.years, [])
        XCTAssertEqual(investableUnknown.gaps, [.investableUnknown])

        let spendingAboveIncome = try project(
            overrides: FinanceScenarioOverrides(monthlyIncomeCents: 300_000))
        XCTAssertEqual(spendingAboveIncome.gaps, [.budgetExceedsIncome, .notReachedByTargetYear])
        XCTAssertEqual(spendingAboveIncome.years.last?.projectedAssetsCents, -10_000_000,
                       "每年净流出 ¥12,000，十年后资产为负")
        XCTAssertNil(spendingAboveIncome.reachedYear)
    }

    func testInvalidAssumptionsThrowStructuredErrors() {
        XCTAssertThrowsError(try project(overrides: FinanceScenarioOverrides(monthlyIncomeCents: -1))) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError, .invalidIncomeCents(-1))
        }
        XCTAssertThrowsError(try project(overrides: FinanceScenarioOverrides(monthlyBudgetCents: 0))) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError, .invalidBudgetCents(0))
        }
        XCTAssertThrowsError(try project(overrides: FinanceScenarioOverrides(withdrawalRateBps: 0))) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError, .invalidWithdrawalRateBps(0))
        }
        XCTAssertThrowsError(try project(overrides: FinanceScenarioOverrides(inflationBps: -10_000))) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError, .invalidInflationBps(-10_000))
        }
        XCTAssertThrowsError(try project(goal: goal(targetYear: 2026))) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError,
                           .targetYearNotAfterStartYear(startYear: 2026, targetYear: 2026))
        }
        XCTAssertThrowsError(try FinanceScenario.project(
            goal: goal(), referenceDay: "2026-12-02T00:00:00",
            investableCents: 2_000_000)) {
            XCTAssertEqual($0 as? FinanceScenarioValidationError,
                           .invalidReferenceDay("2026-12-02T00:00:00"))
        }
    }
}