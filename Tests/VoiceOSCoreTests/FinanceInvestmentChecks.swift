import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceInvestmentChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceos-finance-investment-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func account(_ id: String, name: String = "券商",
                         kind: FinanceAccountKind = .investment,
                         status: FinanceAccountStatus = .active,
                         currency: String = "CNY") -> FinanceAccount {
        FinanceAccount(id: id, name: name, kind: kind, status: status, currency: currency)
    }

    private func observation(_ accountID: String, day: String, amountCents: Int64) -> FinanceBalanceObservation {
        FinanceBalanceObservation(id: accountID + "-" + day, accountID: accountID, day: day,
                                  amountCents: amountCents, source: .manual,
                                  recordedAt: day + "T12:00:00Z")
    }

    private func activity(_ id: String, accountID: String = "acc-investment",
                          kind: FinanceInvestmentActivityKind, amountCents: Int64, day: String,
                          costBasisCents: Int64? = nil, currency: String = "CNY",
                          note: String = "", source: FinanceInvestmentActivitySource = .manual) -> FinanceInvestmentActivity {
        FinanceInvestmentActivity(id: id, accountID: accountID, kind: kind, amountCents: amountCents,
                                  currency: currency, day: day, costBasisCents: costBasisCents,
                                  note: note, source: source)
    }

    private func gapKinds(_ position: FinanceInvestmentPosition) -> [FinanceInvestmentGapKind] {
        position.gaps.map(\.kind)
    }

    private func assertError(_ expected: String, _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应拒绝：\(expected)")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, expected)
        }
    }

    func testFigure7NetInvestedCumulativeGainAndBps() {
        let position = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01")],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_265_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(position.externalInCents, 1_200_000)
        XCTAssertEqual(position.externalOutCents, 0)
        XCTAssertEqual(position.netInvestedCents, 1_200_000)
        XCTAssertEqual(position.portfolioValueCents, 1_265_000)
        XCTAssertEqual(position.cumulativePnlCents, 65_000)
        XCTAssertEqual(position.realizedPnlCents, 0)
        XCTAssertEqual(position.unrealizedPnlCents, 65_000)
        XCTAssertEqual(position.cumulativeBps, 542)
        XCTAssertEqual(position.valuationDay, "2026-11-30")
        XCTAssertEqual(position.gaps, [])
    }

    func testTopUpAtUnchangedPriceLeavesCumulativeGain() {
        let position = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("in-2", kind: .externalIn, amountCents: 1_000_000, day: "2026-11-20")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 2_265_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(position.netInvestedCents, 2_200_000)
        XCTAssertEqual(position.portfolioValueCents, 2_265_000)
        XCTAssertEqual(position.cumulativePnlCents, 65_000, "充值且价格不变时盈亏变化为零")
        XCTAssertEqual(position.cumulativeBps, 295)
    }

    func testInternalTradesDoNotChangeNetInvested() {
        let position = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("buy-1", kind: .buy, amountCents: 500_000, day: "2026-11-02"),
                activity("sell-1", kind: .sell, amountCents: 200_000, day: "2026-11-03",
                         costBasisCents: 150_000)
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_265_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(position.netInvestedCents, 1_200_000, "账户内买卖不改变净外部投入")
        XCTAssertEqual(position.realizedPnlCents, 50_000)
        XCTAssertEqual(position.cumulativePnlCents, 65_000)
        XCTAssertEqual(position.unrealizedPnlCents, 15_000)
        XCTAssertEqual(position.cumulativeBps, 542)
        XCTAssertEqual(position.gaps, [])
    }

    func testDividendAndFeeCountExactlyOnceThroughValuation() {
        let retained = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("div-1", kind: .dividend, amountCents: 30_000, day: "2026-11-10")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_265_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(retained.netInvestedCents, 1_200_000)
        XCTAssertEqual(retained.dividendCents, 30_000)
        XCTAssertEqual(retained.cumulativePnlCents, 65_000, "留存分红已含在组合价值里，不另加")

        let paidOut = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("div-1", kind: .dividend, amountCents: 30_000, day: "2026-11-10"),
                activity("out-1", kind: .externalOut, amountCents: 30_000, day: "2026-11-20")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_235_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(paidOut.netInvestedCents, 1_170_000)
        XCTAssertEqual(paidOut.cumulativePnlCents, 65_000, "分红转出时价值与净投入同减，盈亏仍只计一次")

        let fee = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("fee-1", kind: .fee, amountCents: 5_000, day: "2026-11-10")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_260_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(fee.netInvestedCents, 1_200_000)
        XCTAssertEqual(fee.feeCents, 5_000)
        XCTAssertEqual(fee.cumulativePnlCents, 60_000, "费用只通过估值压一次")
    }

    func testMissingCostBasisLeavesRealizedAndUnrealizedUnknown() {
        let position = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
                activity("sell-1", kind: .sell, amountCents: 200_000, day: "2026-11-10",
                         costBasisCents: nil)
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_265_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(position.cumulativePnlCents, 65_000)
        XCTAssertNil(position.realizedPnlCents)
        XCTAssertNil(position.unrealizedPnlCents)
        XCTAssertEqual(position.cumulativeBps, 542, "成本缺口只影响已实现口径")
        XCTAssertEqual(position.pendingCostBasisSellCount, 1)
        XCTAssertEqual(position.gaps, [
            FinanceInvestmentGap(kind: .incompleteCostBasis, accountID: "acc-investment", day: "2026-11-10")
        ])
    }

    func testMissingStaleAndPostValuationCashFlowSuppressCumulative() {
        let activities = [activity("in-1", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01")]
        let missing = FinanceInvestment.position(
            account: account("acc-investment"), activities: activities,
            latestObservation: nil, referenceDay: "2026-11-30")
        XCTAssertNil(missing.portfolioValueCents)
        XCTAssertNil(missing.cumulativePnlCents)
        XCTAssertNil(missing.cumulativeBps)
        XCTAssertEqual(missing.realizedPnlCents, 0)
        XCTAssertEqual(missing.netInvestedCents, 1_200_000)
        XCTAssertEqual(missing.gaps, [
            FinanceInvestmentGap(kind: .missingValuation, accountID: "acc-investment")
        ])

        let fresh = FinanceInvestment.position(
            account: account("acc-investment"), activities: activities,
            latestObservation: observation("acc-investment", day: "2026-11-01", amountCents: 1_265_000),
            referenceDay: "2026-12-01")
        XCTAssertEqual(fresh.cumulativePnlCents, 65_000, "恰好 30 天仍按新鲜估值计算")

        let stale = FinanceInvestment.position(
            account: account("acc-investment"), activities: activities,
            latestObservation: observation("acc-investment", day: "2026-11-01", amountCents: 1_265_000),
            referenceDay: "2026-12-02")
        XCTAssertEqual(stale.portfolioValueCents, 1_265_000, "最新已知值仍展示")
        XCTAssertNil(stale.cumulativePnlCents, "过旧估值不硬算盈亏")
        XCTAssertEqual(stale.gaps, [
            FinanceInvestmentGap(kind: .staleValuation, accountID: "acc-investment", day: "2026-11-01")
        ])

        let postValuationFlow = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: activities + [
                activity("in-2", kind: .externalIn, amountCents: 1_000_000, day: "2026-12-01")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 1_265_000),
            referenceDay: "2026-12-02")
        XCTAssertNil(postValuationFlow.cumulativePnlCents, "估值早于后续现金流时不硬算")
        XCTAssertEqual(gapKinds(postValuationFlow), [.staleValuation])
    }

    func testMissingContributionHistoryIsExplicit() {
        let buyOnly = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [activity("buy-1", kind: .buy, amountCents: 500_000, day: "2026-11-02")],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 500_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(buyOnly.netInvestedCents, 0)
        XCTAssertNil(buyOnly.cumulativePnlCents)
        XCTAssertEqual(gapKinds(buyOnly), [.missingContributionHistory])
        XCTAssertEqual(buyOnly.gaps.first?.day, "2026-11-02")

        let noActivityWithValue = FinanceInvestment.position(
            account: account("acc-investment"), activities: [],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 100_000),
            referenceDay: "2026-11-30")
        XCTAssertNil(noActivityWithValue.cumulativePnlCents)
        XCTAssertEqual(gapKinds(noActivityWithValue), [.missingContributionHistory])

        let emptyZero = FinanceInvestment.position(
            account: account("acc-investment"), activities: [],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 0),
            referenceDay: "2026-11-30")
        XCTAssertEqual(emptyZero.cumulativePnlCents, 0)
        XCTAssertEqual(emptyZero.gaps, [])
        XCTAssertNil(emptyZero.cumulativeBps)
    }

    func testBpsRoundsHalfAwayFromZero() {
        func bps(valueCents: Int64, netInvestedCents: Int64 = 20_000) -> Int? {
            FinanceInvestment.position(
                account: account("acc-investment"),
                activities: [activity("in-1", kind: .externalIn, amountCents: netInvestedCents, day: "2026-11-01")],
                latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: valueCents),
                referenceDay: "2026-11-30").cumulativeBps
        }
        XCTAssertEqual(bps(valueCents: 20_001), 1, "0.5 bps 远离零取 1")
        XCTAssertEqual(bps(valueCents: 19_999), -1, "-0.5 bps 远离零取 -1")
        XCTAssertEqual(bps(valueCents: 20_000), 0)

        let netZero = FinanceInvestment.position(
            account: account("acc-investment"),
            activities: [
                activity("in-1", kind: .externalIn, amountCents: 20_000, day: "2026-11-01"),
                activity("out-1", kind: .externalOut, amountCents: 20_000, day: "2026-11-02")
            ],
            latestObservation: observation("acc-investment", day: "2026-11-30", amountCents: 20_000),
            referenceDay: "2026-11-30")
        XCTAssertEqual(netZero.netInvestedCents, 0)
        XCTAssertEqual(netZero.cumulativePnlCents, 20_000)
        XCTAssertNil(netZero.cumulativeBps, "净投入不大于零不出比例")
    }

    func testCurrencyAggregatesRecomputeRatioAndDoNotZeroMissingAccounts() {
        let accounts = [
            account("acc-a", name: "A", currency: "CNY"),
            account("acc-b", name: "B", currency: "CNY"),
            account("acc-usd", name: "美元账户", currency: "USD"),
            account("acc-archived", name: "旧账户", status: .archived),
            account("acc-cash", name: "活期", kind: .cash)
        ]
        let activities = [
            activity("a-in", accountID: "acc-a", kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01"),
            activity("b-in", accountID: "acc-b", kind: .externalIn, amountCents: 500_000, day: "2026-11-01"),
            activity("usd-in", accountID: "acc-usd", kind: .externalIn, amountCents: 100_000, day: "2026-11-01", currency: "USD"),
            activity("archived-in", accountID: "acc-archived", kind: .externalIn, amountCents: 900_000, day: "2026-11-01"),
            activity("cash-in", accountID: "acc-cash", kind: .externalIn, amountCents: 700_000, day: "2026-11-01")
        ]
        let latest = [
            "acc-a": observation("acc-a", day: "2026-11-30", amountCents: 1_265_000),
            "acc-b": observation("acc-b", day: "2026-11-28", amountCents: 550_000),
            "acc-usd": observation("acc-usd", day: "2026-11-29", amountCents: 110_000),
            "acc-archived": observation("acc-archived", day: "2026-11-30", amountCents: 999_999),
            "acc-cash": observation("acc-cash", day: "2026-11-30", amountCents: 700_000)
        ]
        let groups = FinanceInvestment.byCurrency(accounts: accounts, activities: activities,
                                                  latest: latest, referenceDay: "2026-11-30")
        XCTAssertEqual(groups.map(\.currency), ["CNY", "USD"])
        let cny = groups[0]
        XCTAssertEqual(cny.accountCount, 2)
        XCTAssertEqual(cny.positions.map(\.accountID), ["acc-a", "acc-b"])
        XCTAssertEqual(cny.portfolioValueCents, 1_815_000)
        XCTAssertEqual(cny.netInvestedCents, 1_700_000)
        XCTAssertEqual(cny.realizedPnlCents, 0)
        XCTAssertEqual(cny.cumulativePnlCents, 115_000)
        XCTAssertEqual(cny.cumulativeBps, 676, "组比例按总额重算，不是子账户平均")
        XCTAssertEqual(cny.dataDay, "2026-11-30")
        XCTAssertEqual(cny.missingValuationAccountCount, 0)
        XCTAssertEqual(cny.staleValuationAccountCount, 0)
        let usd = groups[1]
        XCTAssertEqual(usd.accountCount, 1)
        XCTAssertEqual(usd.cumulativePnlCents, 10_000)
        XCTAssertEqual(usd.cumulativeBps, 1_000)

        let missingAccount = account("acc-missing", name: "待核对", currency: "CNY")
        let withMissing = FinanceInvestment.byCurrency(
            accounts: accounts + [missingAccount],
            activities: activities + [
                activity("missing-in", accountID: "acc-missing", kind: .externalIn, amountCents: 100_000, day: "2026-11-01")
            ],
            latest: latest,
            referenceDay: "2026-11-30")
        let cnyWithMissing = withMissing[0]
        XCTAssertNil(cnyWithMissing.portfolioValueCents, "任一账户缺估值时不用部分和冒充总额")
        XCTAssertNil(cnyWithMissing.cumulativePnlCents)
        XCTAssertEqual(cnyWithMissing.netInvestedCents, 1_800_000)
        XCTAssertEqual(cnyWithMissing.missingValuationAccountCount, 1)
        XCTAssertEqual(cnyWithMissing.positions.first { $0.accountID == "acc-a" }?.portfolioValueCents,
                       1_265_000)
    }

    func testActivityCRUDValidatesAndPersists() async throws {
        let store = try await openStore()
        let investment = try await store.createFinanceAccount(name: "券商", kind: .investment)
        let cash = try await store.createFinanceAccount(name: "活期", kind: .cash)
        let archivedEmpty = try await store.createFinanceAccount(name: "空旧券商", kind: .investment)
        try await store.archiveFinanceAccount(id: archivedEmpty.id)

        let initial = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .externalIn, amountCents: 1_200_000,
            day: "2026-11-01", note: "  初始投入  ")
        XCTAssertEqual(initial.currency, "CNY")
        XCTAssertEqual(initial.note, "初始投入")
        XCTAssertNil(initial.costBasisCents)
        XCTAssertEqual(initial.source, .manual)

        let buy = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .buy, amountCents: 500_000, day: "2026-11-02")
        let sell = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .sell, amountCents: 200_000, day: "2026-11-03",
            costBasisCents: 150_000, note: "部分卖出")
        let imported = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .externalIn, amountCents: 1_000_000, day: "2026-11-04",
            source: .`import`)
        XCTAssertEqual(imported.source, .`import`)
        let pending = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .sell, amountCents: 100_000, day: "2026-11-05",
            costBasisCents: nil)
        XCTAssertNil(pending.costBasisCents)

        let listed = try await store.financeInvestmentActivities(accountID: investment.id)
        XCTAssertEqual(listed.map(\.id), [initial.id, buy.id, sell.id, imported.id, pending.id])
        let all = try await store.financeInvestmentActivities()
        XCTAssertEqual(all.count, 5)
        let loadedSeller = try await store.financeInvestmentActivity(id: sell.id)
        XCTAssertEqual(loadedSeller, sell)
        let missingRecord = try await store.financeInvestmentActivity(id: "missing")
        XCTAssertNil(missingRecord)

        let updated = try await store.updateFinanceInvestmentActivity(
            id: sell.id, kind: .sell, amountCents: 210_000, day: "2026-11-03",
            costBasisCents: 160_000, note: "更正")
        XCTAssertEqual(updated.id, sell.id)
        XCTAssertEqual(updated.amountCents, 210_000)
        XCTAssertEqual(updated.costBasisCents, 160_000)
        XCTAssertEqual(updated.source, .manual)
        let loadedUpdated = try await store.financeInvestmentActivity(id: sell.id)
        XCTAssertEqual(loadedUpdated, updated)

        let updatedImport = try await store.updateFinanceInvestmentActivity(
            id: imported.id, kind: .externalIn, amountCents: 1_100_000, day: "2026-11-04",
            costBasisCents: nil, note: "导入订正")
        XCTAssertEqual(updatedImport.source, .`import`)

        try await store.deleteFinanceInvestmentActivity(id: buy.id)
        let afterDelete = try await store.financeInvestmentActivities(accountID: investment.id)
        XCTAssertEqual(afterDelete.map(\.id), [initial.id, sell.id, imported.id, pending.id])
        await assertError("投资活动不存在") {
            try await store.deleteFinanceInvestmentActivity(id: buy.id)
        }
        await assertError("投资活动不存在") {
            _ = try await store.updateFinanceInvestmentActivity(
                id: "missing", kind: .externalIn, amountCents: 1, day: "2026-11-01",
                costBasisCents: nil, note: "")
        }
        await assertError("投资活动金额必须为正") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: investment.id, kind: .externalIn, amountCents: 0, day: "2026-11-01")
        }
        await assertError("投资活动金额必须为正") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: investment.id, kind: .externalIn, amountCents: -1, day: "2026-11-01")
        }
        await assertError("发生日期不合法（应为 YYYY-MM-DD）") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: investment.id, kind: .externalIn, amountCents: 1, day: "2026-13-01")
        }
        await assertError("只有卖出活动可以填写成本") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: investment.id, kind: .buy, amountCents: 1, day: "2026-11-01",
                costBasisCents: 0)
        }
        await assertError("成本金额不能为负") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: investment.id, kind: .sell, amountCents: 1, day: "2026-11-01",
                costBasisCents: -1)
        }
        await assertError("账户不存在") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: "missing", kind: .externalIn, amountCents: 1, day: "2026-11-01")
        }
        await assertError("仅投资账户可以记录投资活动") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: cash.id, kind: .externalIn, amountCents: 1, day: "2026-11-01")
        }
        await assertError("账户已归档，不能记录投资活动") {
            _ = try await store.createFinanceInvestmentActivity(
                accountID: archivedEmpty.id, kind: .externalIn, amountCents: 1, day: "2026-11-01")
        }

        let history = try await store.createFinanceAccount(name: "历史券商", kind: .investment)
        let historyActivity = try await store.createFinanceInvestmentActivity(
            accountID: history.id, kind: .externalIn, amountCents: 1_000_000, day: "2026-10-01")
        try await store.archiveFinanceAccount(id: history.id)
        let corrected = try await store.updateFinanceInvestmentActivity(
            id: historyActivity.id, kind: .externalIn, amountCents: 900_000, day: "2026-10-01",
            costBasisCents: nil, note: "归档后订正")
        XCTAssertEqual(corrected.amountCents, 900_000)
        let historyRecords = try await store.financeInvestmentActivities(accountID: history.id)
        XCTAssertEqual(historyRecords.map(\.id), [historyActivity.id])
        let allAfterHistory = try await store.financeInvestmentActivities()
        XCTAssertEqual(allAfterHistory.count, 5)

        let usd = try await store.createFinanceAccount(name: "美股", kind: .investment, currency: "usd")
        let usdActivity = try await store.createFinanceInvestmentActivity(
            accountID: usd.id, kind: .externalIn, amountCents: 100_000, day: "2026-11-01")
        XCTAssertEqual(usdActivity.currency, "USD")
    }

    func testStoreActivitiesAndLatestObservationFeedFigure7Position() async throws {
        let store = try await openStore()
        let investment = try await store.createFinanceAccount(name: "券商", kind: .investment)
        _ = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .externalIn, amountCents: 1_200_000, day: "2026-11-01")
        try await store.recordFinanceBalanceObservation(
            accountID: investment.id, day: "2026-11-30", amountCents: 1_265_000)

        let activitiesBefore = try await store.financeInvestmentActivities(accountID: investment.id)
        let latestBefore = try await store.latestFinanceBalanceObservation(accountID: investment.id)
        let before = FinanceInvestment.position(
            account: investment, activities: activitiesBefore,
            latestObservation: latestBefore, referenceDay: "2026-11-30")
        XCTAssertEqual(before.cumulativePnlCents, 65_000)
        XCTAssertEqual(before.cumulativeBps, 542)

        _ = try await store.createFinanceInvestmentActivity(
            accountID: investment.id, kind: .externalIn, amountCents: 1_000_000, day: "2026-12-01")
        try await store.recordFinanceBalanceObservation(
            accountID: investment.id, day: "2026-12-02", amountCents: 2_265_000)
        let activitiesAfter = try await store.financeInvestmentActivities(accountID: investment.id)
        let latestAfter = try await store.latestFinanceBalanceObservation(accountID: investment.id)
        let after = FinanceInvestment.position(
            account: investment, activities: activitiesAfter,
            latestObservation: latestAfter, referenceDay: "2026-12-02")
        XCTAssertEqual(after.netInvestedCents, 2_200_000)
        XCTAssertEqual(after.portfolioValueCents, 2_265_000)
        XCTAssertEqual(after.cumulativePnlCents, 65_000)
    }
}