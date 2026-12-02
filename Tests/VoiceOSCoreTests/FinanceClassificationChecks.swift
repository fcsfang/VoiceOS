import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceClassificationChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-classification-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func timestamp(_ text: String) throws -> Date {
        try XCTUnwrap(TimestampFormatting.parse(text))
    }

    private func reservation(_ id: String, kind: FinanceReservationKind, amountCents: Int64,
                             source: FinanceReservationSource, boundBillID: String? = nil) -> FinanceReservation {
        FinanceReservation(id: id, kind: kind, amountCents: amountCents,
                           coverage: FinanceCoveragePeriod(startDay: "2026-12-01", endDay: "2026-12-31"),
                           source: source, boundBillID: boundBillID)
    }

    private func observation(_ accountID: String, amountCents: Int64) -> FinanceBalanceObservation {
        FinanceBalanceObservation(id: accountID + "-observation", accountID: accountID, day: "2026-11-30",
                                  amountCents: amountCents, source: .manual, recordedAt: "2026-11-30T12:00:00Z")
    }

    func testNecessityAndMarksLeaveCategoryAccountsAndObservationsUntouched() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30",
                                                        amountCents: 1_000_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        t-purchase,2026-11-08,expense,-700.00,办公用品
        """)
        let accountsBefore = try await store.financeAccounts()
        let observationsBefore = try await store.financeBalanceObservations(accountID: cash.id)
        let totalsBefore = try await store.financeMonthlyTotals(inMonth: "2026-11")

        let classified = try await store.setFinanceTransactionNecessity(transactionID: "t-purchase", necessity: .necessary)
        XCTAssertEqual(classified.necessity, .necessary)
        XCTAssertEqual(classified.marks, [])
        let marked = try await store.setFinanceTransactionMarks(transactionID: "t-purchase",
                                                                marks: [.oneTime, .reflectionPending])
        XCTAssertEqual(marked.necessity, .necessary)
        XCTAssertEqual(marked.marks, [.oneTime, .reflectionPending])

        let november = try await store.financeTransactions(inMonth: "2026-11")
        let transaction = try XCTUnwrap(november.first { $0.transactionID == "t-purchase" })
        XCTAssertEqual(transaction.category, "办公用品", "必要性不改变类别")
        let accountsAfter = try await store.financeAccounts()
        let observationsAfter = try await store.financeBalanceObservations(accountID: cash.id)
        let totalsAfter = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(accountsAfter, accountsBefore)
        XCTAssertEqual(observationsAfter, observationsBefore)
        XCTAssertEqual(totalsAfter, totalsBefore)
        let necessaryAfter = try await store.financeNecessaryExpenseCents(inMonth: "2026-11")
        XCTAssertEqual(necessaryAfter, -70_000)

        try await store.setFinanceTransactionNecessity(transactionID: "t-purchase", necessity: .optional)
        let optionalNecessary = try await store.financeNecessaryExpenseCents(inMonth: "2026-11")
        XCTAssertEqual(optionalNecessary, 0)
        let afterOptional = try await store.financeTransactionClassification(transactionID: "t-purchase")
        XCTAssertEqual(afterOptional?.marks, [.oneTime, .reflectionPending], "必要性与标记相互独立")

        try await store.setFinanceTransactionMarks(transactionID: "t-purchase", marks: [])
        let afterClear = try await store.financeTransactionClassification(transactionID: "t-purchase")
        XCTAssertEqual(afterClear?.marks, [])
        let db = await store.db
        let storedMarks = try db.query("SELECT marks FROM finance_transactions WHERE transaction_id='t-purchase'").first?["marks"]
        XCTAssertEqual(storedMarks, "")

        do {
            try await store.setFinanceTransactionNecessity(transactionID: "missing", necessity: .necessary)
            XCTFail("未知交易必须拒绝")
        } catch {}
    }

    func testNecessaryExpenseCountsOnlyNecessaryAndNetsRefundsInTheirMonth() async throws {
        let store = try await openStore()
        try await store.importFinanceCSV("""
        支付宝交易记录明细
        交易时间,交易分类,交易对方,商品说明,收/支,金额,交易状态,交易订单号,商家订单号,
        2026-11-12 15:00:00,餐饮,店铺,午餐,支出,70.00,交易成功,order1,merchant1,
        2026-11-13 08:00:00,退款,店铺,部分退款,收入,20.00,退款成功,order1,merchant1,
        2026-11-14 12:00:00,餐饮,店铺,咖啡,支出,30.00,交易成功,order2,merchant2,
        2026-11-15 09:00:00,退款,店铺,咖啡退款,收入,10.00,退款成功,order2,merchant2,
        """)
        try await store.setFinanceTransactionNecessity(transactionID: "alipay:order1", necessity: .necessary)
        let november = try await store.financeNecessaryExpenseCents(inMonth: "2026-11")
        XCTAssertEqual(november, -5_000)

        try await store.importFinanceCSV("""
        支付宝交易记录明细
        交易时间,交易分类,交易对方,商品说明,收/支,金额,交易状态,交易订单号,商家订单号,
        2026-12-02 10:00:00,退款,店铺,延迟退款,收入,5.00,退款成功,order1,merchant1,
        """)
        let december = try await store.financeNecessaryExpenseCents(inMonth: "2026-12")
        XCTAssertEqual(december, 500, "退款按实际入账月冲减，即使原消费在上月")
        let novemberAgain = try await store.financeNecessaryExpenseCents(inMonth: "2026-11")
        XCTAssertEqual(novemberAgain, -5_000)
    }

    func testNecessaryExpenseExcludesConfirmedSamePurchaseSecondSide() async throws {
        let store = try await openStore()
        let alipay = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号,商品说明
        2026-11-12 12:00:00,餐饮,支出,70.00,交易成功,need-a,午餐
        """
        _ = try await store.importFinanceCSV(alipay)
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号,商品
        2026-11-12 12:10:00,商户消费,支出,70.00,支付成功,need-b,午餐
        """
        _ = try await store.importFinanceCSV(wechat)
        for id in ["alipay:need-a", "wechat:need-b"] {
            _ = try await store.setFinanceTransactionNecessity(transactionID: id, necessity: .necessary)
        }
        let pairs = try await store.financeTransactionPairs()
        let pair = try XCTUnwrap(pairs.first)
        XCTAssertEqual(pair.kind, .samePurchase)
        _ = try await store.confirmFinancePair(id: pair.id)

        let necessary = try await store.financeNecessaryExpenseCents(inMonth: "2026-11")
        XCTAssertEqual(necessary, -7_000, "确认的同笔配对第二侧不重复计入必要开支")
        let runway = try await store.financeAssistantRunway(referenceMonth: "2026-11", sampleMonthCount: 1)
        XCTAssertEqual(runway.sampleMonths.first?.necessarySpendCents, 7_000)
        XCTAssertEqual(runway.sampleMonths.first?.transactionIDs, ["alipay:need-a"])
    }

    func testReservationsCreateListAndRejectDuplicateBillBinding() async throws {
        let store = try await openStore()
        let bill = try await store.createFinanceReservation(
            kind: .bill, amountCents: 250_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-05"),
            source: .bill, boundBillID: "bill-1")
        let living = try await store.createFinanceReservation(
            kind: .livingCost, amountCents: 200_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-01", endDay: "2026-12-31"),
            source: .plan)
        let fund = try await store.createFinanceReservation(
            kind: .emergencyFund, amountCents: 300_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-01"),
            source: .manual)
        let all = try await store.financeReservations()
        XCTAssertEqual(all.count, 3)
        let storedBill = try XCTUnwrap(all.first { $0.id == bill.id })
        let storedLiving = try XCTUnwrap(all.first { $0.id == living.id })
        let storedFund = try XCTUnwrap(all.first { $0.id == fund.id })
        XCTAssertEqual(storedBill, bill)
        XCTAssertEqual(storedLiving, living)
        XCTAssertEqual(storedFund, fund)
        let bills = try await store.financeReservations(kind: .bill)
        XCTAssertEqual(bills, [bill])

        do {
            try await store.createFinanceReservation(kind: .bill, amountCents: 250_000,
                                                     coverage: FinanceCoveragePeriod(startDay: "2026-12-05"),
                                                     source: .plan, boundBillID: "bill-1")
            XCTFail("同一账单只能绑定一次预留")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "该账单已绑定预留")
        }
        do {
            try await store.createFinanceReservation(kind: .livingCost, amountCents: 1,
                                                     coverage: FinanceCoveragePeriod(startDay: "2026-12-31", endDay: "2026-12-01"),
                                                     source: .manual)
            XCTFail("覆盖结束日早于开始日必须拒绝")
        } catch {}
        do {
            try await store.createFinanceReservation(kind: .livingCost, amountCents: -1,
                                                     coverage: FinanceCoveragePeriod(startDay: "2026-12-01"),
                                                     source: .manual)
            XCTFail("预留金额不能为负")
        } catch {}

        try await store.deleteFinanceReservation(id: bill.id)
        let remaining = try await store.financeReservations()
        XCTAssertEqual(remaining.count, 2)
        XCTAssertTrue(remaining.contains { $0.id == living.id })
        XCTAssertTrue(remaining.contains { $0.id == fund.id })
        do {
            try await store.deleteFinanceReservation(id: bill.id)
            XCTFail("重复删除必须拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "预留不存在")
        }
    }

    func testAllocatableSampleDeduplicationAndGaps() throws {
        let cash = FinanceAccount(id: "cash-1", name: "活期", kind: .cash, status: .active, currency: "CNY")
        let unobserved = FinanceAccount(id: "cash-2", name: "备用现金", kind: .cash, status: .active, currency: "CNY")
        let latest = ["cash-1": observation("cash-1", amountCents: 1_000_000)]
        let bill = reservation("res-bill", kind: .bill, amountCents: 250_000, source: .bill, boundBillID: "bill-1")
        let living = reservation("res-living", kind: .livingCost, amountCents: 200_000, source: .plan)
        let fund = reservation("res-fund", kind: .emergencyFund, amountCents: 300_000, source: .manual)
        let baseReservations = [bill, living, fund]

        let sample = FinanceAllocation.breakdown(accounts: [cash], latest: latest, reservations: baseReservations)
        XCTAssertEqual(sample.cashCents, 1_000_000)
        XCTAssertEqual(sample.billCents, 250_000)
        XCTAssertEqual(sample.livingCostCents, 200_000)
        XCTAssertEqual(sample.emergencyFundCents, 300_000)
        XCTAssertEqual(sample.allocatableCents, 250_000)
        XCTAssertEqual(sample.gaps, [])

        let duplicates = baseReservations + [
            reservation("res-bill-plan", kind: .bill, amountCents: 250_000, source: .plan, boundBillID: "bill-1"),
            reservation("res-bill-manual", kind: .bill, amountCents: 250_000, source: .manual, boundBillID: "bill-1"),
            reservation("res-bill-smaller", kind: .bill, amountCents: 100_000, source: .manual, boundBillID: "bill-1")
        ]
        let deduped = FinanceAllocation.breakdown(accounts: [cash], latest: latest, reservations: duplicates)
        XCTAssertEqual(deduped.billCents, 250_000, "同账单多来源只扣一次")
        XCTAssertEqual(deduped.allocatableCents, 250_000)

        let excluded = FinanceAllocation.breakdown(accounts: [cash], latest: latest,
                                                   reservations: baseReservations,
                                                   emergencyFundExcludedFromBalance: true)
        XCTAssertEqual(excluded.emergencyFundCents, 0)
        XCTAssertEqual(excluded.allocatableCents, 550_000, "应急储备已从起算余额排除时不再扣减")

        let twoLivingCosts = baseReservations + [
            reservation("res-living-2", kind: .livingCost, amountCents: 200_000, source: .manual)
        ]
        let doubled = FinanceAllocation.breakdown(accounts: [cash], latest: latest, reservations: twoLivingCosts)
        XCTAssertEqual(doubled.livingCostCents, 400_000, "没有共同账单标识的义务各自计入")

        let negative = FinanceAllocation.breakdown(accounts: [cash],
                                                   latest: ["cash-1": observation("cash-1", amountCents: 100_000)],
                                                   reservations: [bill])
        XCTAssertEqual(negative.allocatableCents, -150_000, "缺口保留负号")

        let unchecked = FinanceAllocation.breakdown(accounts: [cash], latest: [:], reservations: baseReservations)
        XCTAssertNil(unchecked.allocatableCents)
        XCTAssertEqual(unchecked.gaps, [.balanceUnchecked, .incompleteAccounts])

        let incomplete = FinanceAllocation.breakdown(accounts: [cash, unobserved], latest: latest,
                                                     reservations: baseReservations)
        XCTAssertEqual(incomplete.gaps, [.incompleteAccounts])

        let snapshot = FinanceNetWorth.snapshot(month: "2026-12", dataDay: "2026-12-02",
                                                totals: FinanceMonthlyTotals(incomeCents: 500_000, expenseCents: -320_000),
                                                accounts: [cash], latest: latest, reservations: baseReservations)
        XCTAssertEqual(snapshot.allocatableCents, 250_000)
        XCTAssertEqual(snapshot.netWorthCents, 1_000_000)
    }

    func testMigrationFromSchema87AddsColumnsAndReservationsTable() async throws {
        let store = try await openStore()
        let db = await store.db
        try db.execute("DROP TABLE finance_reservations")
        try db.execute("ALTER TABLE finance_transactions DROP COLUMN necessity")
        try db.execute("ALTER TABLE finance_transactions DROP COLUMN marks")
        try db.execute("""
        INSERT INTO finance_transactions(transaction_id,day,kind,amount_cents,category,imported_at)
        VALUES('legacy-1','2026-11-20','expense',-9900,'旧账','2026-11-20T00:00:00Z')
        """)
        try db.execute("PRAGMA user_version=87")

        let databaseURL = root.appendingPathComponent("voiceos.sqlite")
        let migrated = try Database(databaseURL)
        XCTAssertEqual(try migrated.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        let columns = try migrated.query("PRAGMA table_info(finance_transactions)").compactMap { $0["name"] }
        XCTAssertTrue(columns.contains("necessity"))
        XCTAssertTrue(columns.contains("marks"))
        let legacy = try XCTUnwrap(try migrated.query("SELECT necessity,marks FROM finance_transactions WHERE transaction_id='legacy-1'").first)
        XCTAssertEqual(legacy["necessity"], "unclassified")
        XCTAssertEqual(legacy["marks"], "")
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name='finance_reservations'").first?["n"], "1")
        do {
            try migrated.execute("UPDATE finance_transactions SET necessity='unknown' WHERE transaction_id='legacy-1'")
            XCTFail("必要性取值必须受 CHECK 约束")
        } catch {}

        _ = try await store.createFinanceReservation(kind: .bill, amountCents: 250_000,
                                                     coverage: FinanceCoveragePeriod(startDay: "2026-12-05"),
                                                     source: .bill, boundBillID: "bill-1")
        let reopened = try Database(databaseURL)
        XCTAssertEqual(try reopened.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_transactions WHERE transaction_id='legacy-1'").first?["n"], "1")
        XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_reservations").first?["n"], "1")
        XCTAssertEqual(try reopened.query("PRAGMA table_info(finance_transactions)").filter { $0["name"] == "necessity" }.count, 1)
    }
}