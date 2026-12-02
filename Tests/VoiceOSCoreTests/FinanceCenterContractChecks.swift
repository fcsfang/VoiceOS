import XCTest
@testable import VoiceOSCore

final class FinanceCenterContractChecks: XCTestCase {
    private func roundTrip<T: Codable & Equatable>(_ value: T) throws -> T {
        try JSONDecoder().decode(T.self, from: JSONEncoder().encode(value))
    }

    func testFinanceCenterValueShapesRoundTrip() throws {
        let account = FinanceAccount(id: "acc-cash", name: "工资卡", kind: .cash,
                                     status: .active, currency: "CNY")
        XCTAssertEqual(try roundTrip(account), account)

        let observation = FinanceBalanceObservation(
            id: "obs-1", accountID: account.id, day: "2026-11-30",
            amountCents: 1_000_000, source: .manual, recordedAt: "2026-11-30T12:00:00Z")
        XCTAssertEqual(try roundTrip(observation), observation)

        let candidate = FinanceImportCandidate(
            source: .alipay, platformKey: "alipay:order1", kind: .expense,
            amountCents: -7_000, day: "2026-11-12", accountHint: "花呗")
        XCTAssertEqual(try roundTrip(candidate), candidate)

        let reservation = FinanceReservation(
            id: "res-1", kind: .bill, amountCents: 250_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-05"),
            source: .bill, boundBillID: "bill-1")
        XCTAssertEqual(try roundTrip(reservation), reservation)

        let snapshot = FinanceSnapshot(
            month: "2026-11", dataDay: "2026-11-30",
            totals: FinanceMonthlyTotals(incomeCents: 500_000, expenseCents: -320_000),
            netWorthCents: 2_320_000, allocatableCents: 250_000,
            savingsRate: try XCTUnwrap(Decimal(string: "0.36")),
            missingAccountCount: 1, gaps: [.balanceUnchecked, .incompleteAccounts])
        XCTAssertEqual(try roundTrip(snapshot), snapshot)
    }

    func testSnapshotKeepsUnknownNumbersDistinctFromZero() throws {
        let snapshot = FinanceSnapshot(
            month: "2026-12", dataDay: "2026-12-02",
            totals: FinanceMonthlyTotals(incomeCents: 0, expenseCents: 0),
            netWorthCents: nil, allocatableCents: nil, savingsRate: nil,
            missingAccountCount: 3, gaps: [.balanceUnchecked, .incompleteAccounts, .incomeUnavailable])
        XCTAssertEqual(try roundTrip(snapshot), snapshot)
        XCTAssertNil(snapshot.netWorthCents)
        XCTAssertNil(snapshot.allocatableCents)
        XCTAssertNil(snapshot.savingsRate)
    }

    func testPhase2ValueShapesRoundTrip() throws {
        let event = FinanceRecurringEvent(
            id: "event-1", name: "房租", kind: .rent, direction: .expense,
            amountCents: 320_000, currency: "CNY", dayOfMonth: 22,
            startDay: "2026-12-01", endDay: "2027-11-30", status: .active,
            accountID: "acc-cash", boundBillID: "bill-22", source: .manual)
        XCTAssertEqual(try roundTrip(event), event)

        let openEnded = FinanceRecurringEvent(
            id: "event-2", name: "工资", kind: .salary, direction: .income,
            amountCents: 800_000, currency: "CNY", dayOfMonth: 10,
            startDay: "2026-12-01", endDay: nil, status: .active,
            accountID: nil, boundBillID: nil, source: .plan)
        let openRoundTrip = try roundTrip(openEnded)
        XCTAssertEqual(openRoundTrip, openEnded)
        XCTAssertNil(openRoundTrip.endDay)
        XCTAssertNil(openRoundTrip.accountID)
        XCTAssertNil(openRoundTrip.boundBillID)

        let activity = FinanceInvestmentActivity(
            id: "activity-1", accountID: "acc-investment", kind: .sell,
            amountCents: 120_000, currency: "CNY", day: "2026-11-20",
            costBasisCents: 100_000, note: "部分卖出", source: .manual)
        XCTAssertEqual(try roundTrip(activity), activity)

        let pendingCost = FinanceInvestmentActivity(
            id: "activity-2", accountID: "acc-investment", kind: .externalIn,
            amountCents: 1_000_000, currency: "CNY", day: "2026-11-01",
            costBasisCents: nil, note: "", source: .`import`)
        let pendingRoundTrip = try roundTrip(pendingCost)
        XCTAssertEqual(pendingRoundTrip, pendingCost)
        XCTAssertNil(pendingRoundTrip.costBasisCents)

        let goal = FinanceGoal(id: "goal-1", name: "2036 基础生活", targetYear: 2036,
                               monthlySpendCents: 400_000, withdrawalRateBps: 300,
                               status: .active, includedAccountIDs: ["acc-cash", "acc-investment"])
        XCTAssertEqual(try roundTrip(goal), goal)

        let emptyGoal = FinanceGoal(id: "goal-2", name: "2046 完整生活", targetYear: 2046,
                                    monthlySpendCents: 800_000, withdrawalRateBps: 300,
                                    status: .archived)
        let emptyRoundTrip = try roundTrip(emptyGoal)
        XCTAssertEqual(emptyRoundTrip, emptyGoal)
        XCTAssertEqual(emptyRoundTrip.includedAccountIDs, [])
    }
}