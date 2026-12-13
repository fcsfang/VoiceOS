import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceCashFlowChecks: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-cashflow-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let directory = base.appendingPathComponent("library-" + UUID().uuidString)
        let store = try VoiceOSStore(root: directory, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func timestamp(_ text: String) throws -> Date {
        try XCTUnwrap(TimestampFormatting.parse(text))
    }

    private func shanghai() throws -> TimeZone {
        try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
    }

    private struct Figure6Fixture {
        let store: VoiceOSStore
        let accountID: String
        let salaryID: String
        let rentID: String
        let input: FinanceCashFlowInput
    }

    private func figure6Fixture(includeSettings: Bool = true,
                                asOf: String = "2026-12-02T12:00:00Z") async throws -> Figure6Fixture {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "工资卡", kind: .cash, currency: "CNY")
        try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-02",
                                                        amountCents: 1_000_000,
                                                        recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let salary = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "工资", kind: .salary, direction: .income, amountCents: 800_000,
            dayOfMonth: 10, startDay: "2026-01-01", boundBillID: "bill-salary"))
        _ = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "房贷还款", kind: .repayment, direction: .expense, amountCents: 900_000,
            dayOfMonth: 16, startDay: "2026-01-01"))
        let rent = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "房租", kind: .rent, direction: .expense, amountCents: 320_000,
            dayOfMonth: 22, startDay: "2026-01-01", boundBillID: "bill-rent-dec"))
        if includeSettings {
            try await store.setFinanceMonthSettings(month: "2026-12", budgetCents: 1_000_000,
                                                    savingsGoalCents: 300_000)
        }
        let zone = try shanghai()
        let input = try await store.financeCashFlowInput(currency: "CNY", horizon: .month,
                                                         asOf: timestamp(asOf), timeZone: zone)
        return Figure6Fixture(store: store, accountID: account.id, salaryID: salary.id,
                              rentID: rent.id, input: input)
    }

    func testFigure6EventCurveAndSixHundredYuanScenario() async throws {
        let fixture = try await figure6Fixture()
        let forecast = FinanceCashFlow.forecast(fixture.input)

        XCTAssertEqual(forecast.openingDay, "2026-12-02")
        XCTAssertEqual(forecast.openingBalanceCents, 1_000_000)
        XCTAssertEqual(forecast.days.count, 30)
        XCTAssertEqual(forecast.days.first?.day, "2026-12-03")
        XCTAssertEqual(forecast.days.last?.day, "2027-01-01")

        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-09" }?.closingBalanceCents, 1_000_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-10" }?.closingBalanceCents, 1_800_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-16" }?.closingBalanceCents, 900_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 580_000)
        XCTAssertEqual(forecast.days.last?.closingBalanceCents, 580_000)

        let salaryDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-10" })
        XCTAssertEqual(salaryDay.entries.map(\.name), ["工资"])
        XCTAssertEqual(salaryDay.entries.map(\.status), [.planned])
        let repaymentDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-16" })
        XCTAssertEqual(repaymentDay.entries.map(\.name), ["房贷还款"])
        let rentDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-22" })
        XCTAssertEqual(rentDay.entries.map(\.name), ["房租"])
        XCTAssertEqual(rentDay.entries.map(\.status), [.planned])
        XCTAssertEqual(rentDay.entries.map(\.eventID), [fixture.rentID])

        let low = try XCTUnwrap(forecast.lowestPoint)
        XCTAssertEqual(low.day, "2026-12-22")
        XCTAssertEqual(low.balanceCents, 580_000)
        XCTAssertEqual(low.entries.map(\.name), ["房租"])
        XCTAssertNil(forecast.earliestShortfall)

        let december = try XCTUnwrap(forecast.monthSummaries.first { $0.month == "2026-12" })
        XCTAssertEqual(december.windowIncomeCents, 800_000)
        XCTAssertEqual(december.windowExpenseCents, -1_220_000)
        XCTAssertEqual(december.windowNetCents, -420_000)
        XCTAssertEqual(december.budgetRemainderCents, -220_000)
        XCTAssertEqual(december.savingsGapCents, -720_000)
        let january = try XCTUnwrap(forecast.monthSummaries.first { $0.month == "2027-01" })
        XCTAssertEqual(january.windowNetCents, 0)
        XCTAssertNil(january.budgetCents)
        XCTAssertNil(january.savingsGoalCents)
        XCTAssertEqual(forecast.gaps, [])

        let db = await fixture.store.db
        let tables = ["finance_transactions", "finance_recurring_events",
                      "finance_month_settings", "action_schedule_intents"]
        let countsBefore = try tables.map {
            try db.query("SELECT COUNT(*) AS n FROM \($0)").first?["n"]
        }

        let dinner = try FinanceCashFlowScenarioItem(id: "trial-dining", name: "聚餐",
                                                     direction: .expense, amountCents: 60_000,
                                                     day: "2026-12-18")
        let trial = FinanceCashFlow.forecast(fixture.input,
                                             scenario: FinanceCashFlowScenario(items: [dinner]))
        XCTAssertEqual(trial.days.first { $0.day == "2026-12-18" }?.closingBalanceCents, 840_000)
        XCTAssertEqual(trial.lowestPoint?.day, "2026-12-22")
        XCTAssertEqual(trial.lowestPoint?.balanceCents, 520_000)
        XCTAssertEqual(trial.monthSummaries.first { $0.month == "2026-12" }?.windowExpenseCents,
                       -1_220_000, "情景不进入预算口径")
        XCTAssertEqual(FinanceCashFlow.forecast(fixture.input, scenario: .none), forecast,
                       "试算不改变基础推演")

        let countsAfter = try tables.map {
            try db.query("SELECT COUNT(*) AS n FROM \($0)").first?["n"]
        }
        XCTAssertEqual(countsAfter, countsBefore, "情景试算不写账本")
        XCTAssertEqual(countsAfter, ["0", "3", "1", "0"])
    }

    func testActualTransactionsReplacePlanAndTransfersStayOut() async throws {
        let fixture = try await figure6Fixture()
        try await fixture.store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        bill-salary,2026-12-10,income,8100.00,工资
        t-grocery,2026-12-05,expense,-500.00,餐饮
        t-transfer,2026-12-08,transfer,-500.00,账户转账
        """)
        let zone = try shanghai()
        let input = try await fixture.store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-02T12:00:00Z"), timeZone: zone)
        let forecast = FinanceCashFlow.forecast(input)

        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-05" }?.closingBalanceCents, 950_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-10" }?.closingBalanceCents, 1_760_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-16" }?.closingBalanceCents, 860_000)
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 540_000)

        let salaryDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-10" })
        XCTAssertEqual(salaryDay.entries.map(\.name), ["工资"])
        XCTAssertEqual(salaryDay.entries.map(\.status), [.realized])
        XCTAssertEqual(salaryDay.entries.map(\.amountCents), [810_000])
        XCTAssertEqual(salaryDay.entries.map(\.eventID), [fixture.salaryID])
        let groceryDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-05" })
        XCTAssertEqual(groceryDay.entries.count, 1)
        XCTAssertEqual(groceryDay.entries.first?.name, "餐饮")
        XCTAssertEqual(groceryDay.entries.first?.status, .realized)
        XCTAssertNil(groceryDay.entries.first?.eventID)
        XCTAssertFalse(forecast.days.flatMap(\.entries).contains { $0.name == "账户转账" })
        XCTAssertFalse(forecast.days.flatMap(\.entries).contains { $0.id == "actual:t-transfer" })

        try await fixture.store.recordFinanceBalanceObservation(
            accountID: fixture.accountID, day: "2026-12-12", amountCents: 1_760_000,
            recordedAt: timestamp("2026-12-12T09:00:00Z"))
        let afterObservationInput = try await fixture.store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-12T12:00:00Z"), timeZone: zone)
        let afterObservation = FinanceCashFlow.forecast(afterObservationInput)
        XCTAssertEqual(afterObservation.openingDay, "2026-12-12")
        XCTAssertEqual(afterObservation.days.first?.day, "2026-12-13")
        let decemberEntries = afterObservation.days.filter { $0.day < "2027-01-01" }.flatMap(\.entries)
        XCTAssertFalse(decemberEntries.contains { $0.name == "工资" },
                       "账单实际已在基线内，12 月工资计划不再重放")
        XCTAssertFalse(decemberEntries.contains { $0.name == "餐饮" })
        XCTAssertEqual(afterObservation.days.first { $0.day == "2026-12-16" }?.closingBalanceCents, 860_000)
        XCTAssertEqual(afterObservation.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 540_000)

        try await fixture.store.recordFinanceBalanceObservation(
            accountID: fixture.accountID, day: "2026-12-21", amountCents: 500_000,
            recordedAt: timestamp("2026-12-21T09:00:00Z"))
        try await fixture.store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        bill-rent-dec,2026-12-20,expense,-3300.00,房租
        """)
        let suppressionInput = try await fixture.store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-21T12:00:00Z"), timeZone: zone)
        let suppression = FinanceCashFlow.forecast(suppressionInput)
        XCTAssertEqual(suppression.openingDay, "2026-12-21")
        let rentDay = try XCTUnwrap(suppression.days.first { $0.day == "2026-12-22" })
        XCTAssertFalse(rentDay.entries.contains { $0.name == "房租" },
                       "同月账单实际已在起算余额内，不再生成房租计划")
        XCTAssertEqual(suppression.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 500_000)
    }

    func testUnboundEventMatchesNearbyActualAndReplacesPlan() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        try await store.recordFinanceBalanceObservation(
            accountID: account.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let rent = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "房租", kind: .rent, direction: .expense, amountCents: 320_000,
            dayOfMonth: 22, startDay: "2026-01-01"))
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        t-rent-late,2026-12-21,expense,-3200.00,房租
        t-food,2026-12-22,expense,-3200.00,餐饮
        t-other-rent,2026-12-22,expense,-50.00,房租
        """)
        let zone = try shanghai()
        let input = try await store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-02T12:00:00Z"), timeZone: zone)
        let forecast = FinanceCashFlow.forecast(input)

        let actualDay = try XCTUnwrap(forecast.days.first { $0.day == "2026-12-21" })
        XCTAssertEqual(actualDay.entries.map(\.name), ["房租"])
        XCTAssertEqual(actualDay.entries.map(\.status), [.realized])
        XCTAssertEqual(actualDay.entries.map(\.amountCents), [320_000], "同额同名的唯一流水替代计划")
        XCTAssertEqual(actualDay.entries.map(\.eventID), [rent.id])
        XCTAssertFalse(forecast.days.flatMap(\.entries).contains {
            $0.id == "event:\(rent.id):2026-12-22"
        }, "计划日不再生成计划条目")
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 355_000)
    }

    func testBoundEventFallsBackToPlatformActualAndDoesNotDoubleCount() async throws {
        let fixture = try await figure6Fixture()
        try await fixture.store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        t-rent-platform,2026-12-20,expense,-3200.00,房租
        """)
        let zone = try shanghai()
        let input = try await fixture.store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-02T12:00:00Z"), timeZone: zone)
        let forecast = FinanceCashFlow.forecast(input)

        let rentEntries = forecast.days.filter { $0.day < "2027-01-01" }.flatMap(\.entries)
            .filter { $0.name == "房租" }
        XCTAssertEqual(rentEntries.count, 1, "绑定账单的同月平台单号实际交易必须替代计划，不能双计")
        XCTAssertEqual(rentEntries.first?.status, .realized)
        XCTAssertEqual(rentEntries.first?.amountCents, 320_000)
        XCTAssertEqual(rentEntries.first?.eventID, fixture.rentID)
        XCTAssertFalse(forecast.days.flatMap(\.entries).contains {
            $0.id == "event:\(fixture.rentID):2026-12-22"
        }, "计划日不再生成计划条目")
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 580_000)
        XCTAssertEqual(forecast.lowestPoint?.balanceCents, 580_000)
    }

    func testBoundBillActualIsNotStolenByAnotherEventFallback() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        try await store.recordFinanceBalanceObservation(
            accountID: account.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        _ = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "物业费", kind: .other, direction: .expense, amountCents: 50_000,
            dayOfMonth: 20, startDay: "2026-01-01"))
        let rent = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "房租", kind: .rent, direction: .expense, amountCents: 320_000,
            dayOfMonth: 22, startDay: "2026-01-01", boundBillID: "bill-x"))
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        bill-x,2026-12-21,expense,-3300.00,房租
        """)
        let zone = try shanghai()
        let input = try await store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-02T12:00:00Z"), timeZone: zone)
        let forecast = FinanceCashFlow.forecast(input)
        let december = forecast.days.filter { $0.day < "2027-01-01" }.flatMap(\.entries)
        XCTAssertEqual(december.filter { $0.name == "物业费" }.map(\.status), [.planned],
                       "无绑定事件的回落不能抢占绑定账单的实际交易")
        XCTAssertEqual(december.filter { $0.name == "房租" }.map(\.amountCents), [330_000])
        XCTAssertEqual(december.filter { $0.name == "房租" }.map(\.status), [.realized])
        XCTAssertEqual(december.filter { $0.name == "房租" }.map(\.eventID), [rent.id])
        XCTAssertFalse(december.contains { $0.id == "event:\(rent.id):2026-12-22" })
        XCTAssertEqual(forecast.days.first { $0.day == "2026-12-22" }?.closingBalanceCents, 620_000)
    }

    func testMissingFieldsAreDisclosedNotZeroed() async throws {
        let zone = try shanghai()
        let asOf = try timestamp("2026-12-02T12:00:00Z")

        let uncheckedStore = try await openStore()
        _ = try await uncheckedStore.createFinanceAccount(name: "工资卡", kind: .cash)
        let uncheckedInput = try await uncheckedStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        XCTAssertNil(uncheckedInput.openingBalanceCents)
        XCTAssertEqual(uncheckedInput.openingDay, "2026-12-02")
        XCTAssertEqual(uncheckedInput.gaps, [.openingBalanceUnchecked])
        let uncheckedForecast = FinanceCashFlow.forecast(uncheckedInput)
        XCTAssertTrue(uncheckedForecast.days.isEmpty)
        XCTAssertTrue(uncheckedForecast.monthSummaries.isEmpty)
        XCTAssertNil(uncheckedForecast.lowestPoint)
        XCTAssertNil(uncheckedForecast.earliestShortfall)

        let staleStore = try await openStore()
        let staleAccount = try await staleStore.createFinanceAccount(name: "工资卡", kind: .cash)
        try await staleStore.recordFinanceBalanceObservation(
            accountID: staleAccount.id, day: "2026-11-01", amountCents: 1_000_000,
            recordedAt: timestamp("2026-11-01T09:00:00Z"))
        let staleInput = try await staleStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        XCTAssertEqual(staleInput.openingDay, "2026-11-01")
        XCTAssertEqual(staleInput.openingBalanceCents, 1_000_000)
        XCTAssertTrue(staleInput.gaps.contains(.balanceStale(openingDay: "2026-11-01", ageDays: 31)))

        let mixedStore = try await openStore()
        let accountA = try await mixedStore.createFinanceAccount(name: "账户 A", kind: .cash)
        let accountB = try await mixedStore.createFinanceAccount(name: "账户 B", kind: .cash)
        try await mixedStore.recordFinanceBalanceObservation(
            accountID: accountA.id, day: "2026-11-30", amountCents: 1_000_000,
            recordedAt: timestamp("2026-11-30T09:00:00Z"))
        try await mixedStore.recordFinanceBalanceObservation(
            accountID: accountB.id, day: "2026-12-01", amountCents: 200_000,
            recordedAt: timestamp("2026-12-01T09:00:00Z"))
        let mixedInput = try await mixedStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        XCTAssertEqual(mixedInput.openingDay, "2026-12-01")
        XCTAssertEqual(mixedInput.openingBalanceCents, 1_200_000)
        XCTAssertEqual(mixedInput.gaps, [.observationDaysDiffer(days: ["2026-11-30", "2026-12-01"])])

        let incompleteStore = try await openStore()
        let observed = try await incompleteStore.createFinanceAccount(name: "已核对", kind: .cash)
        let unobserved = try await incompleteStore.createFinanceAccount(name: "未核对", kind: .cash)
        try await incompleteStore.recordFinanceBalanceObservation(
            accountID: observed.id, day: "2026-11-30", amountCents: 1_000_000,
            recordedAt: timestamp("2026-11-30T09:00:00Z"))
        let incompleteInput = try await incompleteStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        XCTAssertEqual(incompleteInput.openingBalanceCents, 1_000_000)
        XCTAssertEqual(incompleteInput.gaps,
                       [.cashAccountMissingObservation(accountID: unobserved.id,
                                                       accountName: unobserved.name)])

        let salaryStore = try await openStore()
        let salaryAccount = try await salaryStore.createFinanceAccount(name: "工资卡", kind: .cash)
        try await salaryStore.recordFinanceBalanceObservation(
            accountID: salaryAccount.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let planSalary = try await salaryStore.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "工资", kind: .salary, direction: .income, amountCents: 800_000,
            dayOfMonth: 10, startDay: "2026-01-01", source: .plan))
        let planInput = try await salaryStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        let planForecast = FinanceCashFlow.forecast(planInput)
        let salaryDay = try XCTUnwrap(planForecast.days.first { $0.day == "2026-12-10" })
        XCTAssertEqual(salaryDay.entries.map(\.status), [.estimated])
        XCTAssertTrue(planForecast.gaps.contains(
            .salaryUnconfirmed(eventID: planSalary.id, eventName: "工资")))
        _ = try await salaryStore.updateFinanceRecurringEvent(id: planSalary.id,
                                                              FinanceRecurringEventDraft(
            name: "工资", kind: .salary, direction: .income, amountCents: 800_000,
            dayOfMonth: 10, startDay: "2026-01-01", boundBillID: "bill-plan-salary",
            source: .plan))
        try await salaryStore.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        bill-plan-salary,2026-12-10,income,8000.00,工资
        """)
        let confirmedInput = try await salaryStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        let confirmedForecast = FinanceCashFlow.forecast(confirmedInput)
        let confirmedDay = try XCTUnwrap(confirmedForecast.days.first { $0.day == "2026-12-10" })
        XCTAssertEqual(confirmedDay.entries.map(\.status), [.realized])
        XCTAssertFalse(confirmedForecast.gaps.contains(
            .salaryUnconfirmed(eventID: planSalary.id, eventName: "工资")))

        let clampStore = try await openStore()
        let clampAccount = try await clampStore.createFinanceAccount(name: "工资卡", kind: .cash)
        try await clampStore.recordFinanceBalanceObservation(
            accountID: clampAccount.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let monthEnd = try await clampStore.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "月末扣款", kind: .other, direction: .expense, amountCents: 10_000,
            dayOfMonth: 31, startDay: "2026-01-01"))
        let clampInput = try await clampStore.financeCashFlowInput(
            currency: "CNY", horizon: .quarter, asOf: asOf, timeZone: zone)
        let clampForecast = FinanceCashFlow.forecast(clampInput)
        XCTAssertTrue(clampForecast.gaps.contains(
            .dueDayClamped(eventID: monthEnd.id, month: "2027-02",
                           dayOfMonth: 31, placedDay: "2027-02-28")))
        XCTAssertNotNil(clampForecast.days.first { $0.day == "2027-02-28" })
        XCTAssertEqual(clampForecast.days.count, 92)

        let foreignStore = try await openStore()
        let foreignAccount = try await foreignStore.createFinanceAccount(name: "工资卡", kind: .cash)
        try await foreignStore.recordFinanceBalanceObservation(
            accountID: foreignAccount.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let usdEvent = try await foreignStore.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "美元订阅", kind: .subscription, direction: .expense, amountCents: 1_000,
            currency: "USD", dayOfMonth: 5, startDay: "2026-01-01"))
        let foreignInput = try await foreignStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        let foreignForecast = FinanceCashFlow.forecast(foreignInput)
        XCTAssertTrue(foreignForecast.gaps.contains(.foreignCurrencyEvents(count: 1)))
        XCTAssertFalse(foreignForecast.days.flatMap(\.entries).contains { $0.eventID == usdEvent.id })

        let scenarioStore = try await openStore()
        let scenarioAccount = try await scenarioStore.createFinanceAccount(name: "工资卡", kind: .cash)
        try await scenarioStore.recordFinanceBalanceObservation(
            accountID: scenarioAccount.id, day: "2026-12-02", amountCents: 1_000_000,
            recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let scenarioInput = try await scenarioStore.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: asOf, timeZone: zone)
        let outside = try FinanceCashFlowScenarioItem(id: "trial-outside", name: "窗口外",
                                                      direction: .expense, amountCents: 100,
                                                      day: "2026-12-02")
        let scenarioForecast = FinanceCashFlow.forecast(
            scenarioInput, scenario: FinanceCashFlowScenario(items: [outside]))
        XCTAssertTrue(scenarioForecast.gaps.contains(
            .scenarioItemOutsideWindow(itemID: "trial-outside", day: "2026-12-02")))
        XCTAssertFalse(scenarioForecast.days.flatMap(\.entries).contains {
            $0.id == "scenario:trial-outside"
        })
    }

    func testForeignForecastUsesOnlyMatchingBalancesAndEvents() async throws {
        let store = try await openStore()
        let usd = try await store.createFinanceAccount(name: "美元现金", kind: .cash, currency: "USD")
        let cny = try await store.createFinanceAccount(name: "人民币现金", kind: .cash)
        for account in [usd, cny] {
            _ = try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-02",
                                                                amountCents: 100_000)
        }
        _ = try await store.importFinanceCSV("""
            transaction_id,date,kind,amount,category
            expense,2026-12-05,expense,-10.00,订阅
            """)
        try await store.setFinanceMonthSettings(month: "2026-12", budgetCents: 15_000, savingsGoalCents: 5_000)
        let subscription = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "美元订阅", kind: .subscription, direction: .expense, amountCents: 1_000,
            currency: "USD", dayOfMonth: 5, startDay: "2026-12-01"))

        let day = try timestamp("2026-12-04T00:00:00Z")
        let zone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let foreignInput = try await store.financeCashFlowInput(currency: " usd ", asOf: day, timeZone: zone)
        let foreign = FinanceCashFlow.forecast(foreignInput)
        XCTAssertTrue(foreignInput.actuals.isEmpty)
        XCTAssertTrue(foreignInput.monthSettings.isEmpty)
        XCTAssertEqual(foreign.openingBalanceCents, 100_000)
        let foreignEntries = foreign.days.flatMap(\.entries)
        XCTAssertEqual(foreignEntries.map(\.eventID), [subscription.id])
        XCTAssertEqual(foreignEntries.map(\.status), [.planned])
        XCTAssertTrue(foreign.gaps.contains(.ledgerCurrencyMismatch(ledgerCurrency: FinanceLedger.currency)))
        XCTAssertNil(foreign.monthSummaries.first?.budgetCents)

        let ledgerInput = try await store.financeCashFlowInput(asOf: day, timeZone: zone)
        let ledger = FinanceCashFlow.forecast(ledgerInput)
        XCTAssertEqual(ledgerInput.actuals.map(\.transactionID), ["expense"])
        XCTAssertEqual(ledger.monthSummaries.first?.budgetCents, 15_000)
        XCTAssertEqual(ledger.monthSummaries.first?.savingsGoalCents, 5_000)
        XCTAssertTrue(ledger.gaps.contains(.foreignCurrencyEvents(count: 1)))
    }

    func testBudgetAndSavingsAreReadoutOnly() async throws {
        let fixture = try await figure6Fixture(includeSettings: false)
        let baseForecast = FinanceCashFlow.forecast(fixture.input)
        let decemberBefore = try XCTUnwrap(baseForecast.monthSummaries.first { $0.month == "2026-12" })
        XCTAssertNil(decemberBefore.budgetCents)
        XCTAssertNil(decemberBefore.savingsGoalCents)
        XCTAssertEqual(decemberBefore.windowIncomeCents, 800_000)
        XCTAssertEqual(decemberBefore.windowExpenseCents, -1_220_000)
        XCTAssertEqual(decemberBefore.windowNetCents, -420_000)
        XCTAssertNil(decemberBefore.budgetRemainderCents)
        XCTAssertNil(decemberBefore.savingsGapCents)

        try await fixture.store.setFinanceMonthSettings(month: "2026-12", budgetCents: 1_000_000,
                                                        savingsGoalCents: 300_000)
        let zone = try shanghai()
        let withSettingsInput = try await fixture.store.financeCashFlowInput(
            currency: "CNY", horizon: .month, asOf: timestamp("2026-12-02T12:00:00Z"), timeZone: zone)
        let withSettings = FinanceCashFlow.forecast(withSettingsInput)
        XCTAssertEqual(withSettings.days, baseForecast.days, "设置只增加并列读数，不改变曲线")
        XCTAssertEqual(withSettings.lowestPoint, baseForecast.lowestPoint)
        XCTAssertEqual(withSettings.earliestShortfall, baseForecast.earliestShortfall)
        XCTAssertEqual(withSettings.gaps, baseForecast.gaps)
        XCTAssertEqual(withSettings.monthSummaries.count, baseForecast.monthSummaries.count)
        for (plain, readout) in zip(baseForecast.monthSummaries, withSettings.monthSummaries) {
            XCTAssertEqual(readout.month, plain.month)
            XCTAssertEqual(readout.windowIncomeCents, plain.windowIncomeCents)
            XCTAssertEqual(readout.windowExpenseCents, plain.windowExpenseCents)
            XCTAssertEqual(readout.windowNetCents, plain.windowNetCents)
        }
        let decemberAfter = try XCTUnwrap(withSettings.monthSummaries.first { $0.month == "2026-12" })
        XCTAssertEqual(decemberAfter.budgetCents, 1_000_000)
        XCTAssertEqual(decemberAfter.savingsGoalCents, 300_000)
        XCTAssertEqual(decemberAfter.budgetRemainderCents, -220_000)
        XCTAssertEqual(decemberAfter.savingsGapCents, -720_000)
    }
}