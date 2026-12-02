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
}