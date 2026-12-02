import XCTest
import Foundation
@testable import VoiceOSCore

final class FinancePerformanceChecks: XCTestCase {
    private func activity(_ id: String, accountID: String = "acc-investment",
                          kind: FinanceInvestmentActivityKind, amountCents: Int64, day: String,
                          costBasisCents: Int64? = nil) -> FinanceInvestmentActivity {
        FinanceInvestmentActivity(id: id, accountID: accountID, kind: kind, amountCents: amountCents,
                                  currency: "CNY", day: day, costBasisCents: costBasisCents,
                                  note: "", source: .manual)
    }

    private func rateValue(_ result: FinanceXIRRResult) throws -> Double {
        NSDecimalNumber(decimal: try XCTUnwrap(result.annualizedRate)).doubleValue
    }

    func testXIRRReproducesFigure7AnnualizedRate() throws {
        let result = FinancePerformance.xirr(FinanceXIRRInput(
            flows: [FinancePerformanceFlow(day: "2025-01-01", amountCents: -1_200_000)],
            terminal: FinancePerformanceValuation(day: "2026-01-01", valueCents: 1_265_000)))

        XCTAssertEqual(try rateValue(result), 0.0541667, accuracy: 1e-4,
                       "¥12,000 投入一年后 ¥12,650，年化约 5.4167%")
        XCTAssertEqual(result.annualizedBps, 542)
        XCTAssertEqual(result.flowCount, 2, "含估值日终值")
        XCTAssertEqual(result.externalFlowCount, 1)
        XCTAssertEqual(result.spanDays, 365)
        XCTAssertEqual(result.firstFlowDay, "2025-01-01")
        XCTAssertEqual(result.valuationDay, "2026-01-01")
        XCTAssertFalse(result.multipleRootsFound)
        XCTAssertEqual(result.gaps, [])
    }

    func testXIRRStaysUncomputedWithoutValuationOrSignChange() {
        let missingValuation = FinancePerformance.xirr(FinanceXIRRInput(
            flows: [FinancePerformanceFlow(day: "2025-01-01", amountCents: -1_200_000)],
            terminal: nil))
        XCTAssertNil(missingValuation.annualizedRate)
        XCTAssertNil(missingValuation.annualizedBps)
        XCTAssertEqual(missingValuation.gaps, [.missingTerminalValuation])
        XCTAssertEqual(missingValuation.flowCount, 1)

        let allPositive = FinancePerformance.xirr(FinanceXIRRInput(
            flows: [FinancePerformanceFlow(day: "2025-01-01", amountCents: 100),
                    FinancePerformanceFlow(day: "2025-06-01", amountCents: 200)],
            terminal: FinancePerformanceValuation(day: "2026-01-01", valueCents: 300)))
        XCTAssertNil(allPositive.annualizedRate)
        XCTAssertEqual(allPositive.gaps, [.noSignChange])

        let allNegative = FinancePerformance.xirr(FinanceXIRRInput(
            flows: [FinancePerformanceFlow(day: "2025-01-01", amountCents: -100)],
            terminal: FinancePerformanceValuation(day: "2026-01-01", valueCents: 0)))
        XCTAssertNil(allNegative.annualizedRate)
        XCTAssertEqual(allNegative.gaps, [.noSignChange], "终值为零不构成正流")

        let valuationBeforeFlows = FinancePerformance.xirr(FinanceXIRRInput(
            flows: [FinancePerformanceFlow(day: "2025-01-01", amountCents: -100),
                    FinancePerformanceFlow(day: "2026-03-01", amountCents: -100)],
            terminal: FinancePerformanceValuation(day: "2026-02-01", valueCents: 300)))
        XCTAssertNil(valuationBeforeFlows.annualizedRate)
        XCTAssertEqual(valuationBeforeFlows.gaps, [.valuationBeforeFlows(day: "2026-03-01")])
    }

    func testExternalFlowsReuseInvestmentActivitySemantics() {
        let activities = [
            activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
            activity("buy-1", kind: .buy, amountCents: 500_000, day: "2026-11-02"),
            activity("sell-1", kind: .sell, amountCents: 200_000, day: "2026-11-03",
                     costBasisCents: 150_000),
            activity("div-1", kind: .dividend, amountCents: 30_000, day: "2026-11-10"),
            activity("fee-1", kind: .fee, amountCents: 5_000, day: "2026-11-10"),
            activity("out-1", kind: .externalOut, amountCents: 100_000, day: "2026-12-01"),
            activity("other-in", accountID: "acc-other", kind: .externalIn,
                     amountCents: 999_000, day: "2026-11-01")
        ]
        let flows = FinancePerformance.externalFlows(activities: activities,
                                                     accountID: "acc-investment")
        XCTAssertEqual(flows, [
            FinancePerformanceFlow(day: "2026-11-01", amountCents: -1_200_000),
            FinancePerformanceFlow(day: "2026-12-01", amountCents: 100_000)
        ], "只有外部净投入越过账户边界；买卖、分红与费用不进入 XIRR 现金流")
    }

    func testTimeWeightedReturnChainsSubPeriodReturns() throws {
        let result = FinancePerformance.timeWeighted(FinanceTWRInput(
            openingDay: "2026-01-01", openingValueCents: 1_000_000,
            periods: [
                FinanceTWRPeriod(endDay: "2026-07-01", endValueCents: 1_100_000),
                FinanceTWRPeriod(endDay: "2027-01-01", endValueCents: 1_210_000)
            ],
            flows: [FinancePerformanceFlow(day: "2026-03-01", amountCents: 100_000)]))

        XCTAssertEqual(result.subPeriods.count, 2)
        XCTAssertEqual(result.subPeriods[0].netExternalFlowCents, 100_000)
        XCTAssertEqual(result.subPeriods[0].returnRate, 0,
                       "期初 ¥10,000 加区间投入 ¥1,000，期末仍 ¥11,000，首期收益为 0")
        XCTAssertEqual(result.subPeriods[1].returnRate, Decimal(string: "0.1"))
        XCTAssertEqual(result.cumulativeReturn, Decimal(string: "0.1"))
        XCTAssertEqual(result.annualizedReturn, Decimal(string: "0.1"))
        XCTAssertEqual(result.spanDays, 365)
        XCTAssertEqual(result.gaps, [])
    }

    func testTimeWeightedStaysUncomputedWhenSubPeriodValuationMissing() {
        let result = FinancePerformance.timeWeighted(FinanceTWRInput(
            openingDay: "2026-01-01", openingValueCents: 1_000_000,
            periods: [
                FinanceTWRPeriod(endDay: "2026-07-01", endValueCents: 1_100_000),
                FinanceTWRPeriod(endDay: "2027-01-01", endValueCents: nil)
            ],
            flows: []))
        XCTAssertEqual(result.subPeriods, [])
        XCTAssertNil(result.cumulativeReturn)
        XCTAssertNil(result.annualizedReturn)
        XCTAssertEqual(result.spanDays, 365)
        XCTAssertEqual(result.gaps, [
            .missingSubPeriodValuation(startDay: "2026-07-01", endDay: "2027-01-01")
        ])
    }
}