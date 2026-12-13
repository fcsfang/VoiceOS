import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceAssistantChecks: XCTestCase {
    private var base: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceos-finance-assistant-" + UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: base.appendingPathComponent("library-" + UUID().uuidString),
                                     inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func timestamp(_ text: String) throws -> Date {
        try XCTUnwrap(TimestampFormatting.parse(text))
    }

    private func expectError(_ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应为错误")
        } catch {}
    }

    func testSpendDeltaCompositionSumsToDeltaAndCarriesTransactionEvidence() async throws {
        let store = try await openStore()
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        cur-food,2026-11-03,expense,-420.00,餐饮
        cur-transport,2026-11-05,expense,-200.00,交通
        cur-fun,2026-11-08,expense,-140.00,娱乐
        cur-salary,2026-11-01,income,8000.00,工资
        cur-transfer,2026-11-06,transfer,-500.00,账户转账
        prev-food,2026-10-04,expense,-100.00,餐饮
        prev-transport,2026-10-06,expense,-20.00,交通
        prev-fun,2026-10-09,expense,-20.00,娱乐
        prev-salary,2026-10-01,income,8000.00,工资
        """)
        let november = try FinanceAssistantRange(month: "2026-11")
        let october = try FinanceAssistantRange(month: "2026-10")
        let report = try await store.financeAssistantSpendDelta(month: "2026-11", comparison: .previousMonth)
        XCTAssertEqual(report.period, november)
        XCTAssertEqual(report.baseline, october)
        XCTAssertEqual(report.comparison, .previousMonth)
        XCTAssertEqual(report.currentSpendCents, 76_000)
        XCTAssertEqual(report.baselineSpendCents, 14_000)
        XCTAssertEqual(report.deltaCents, 62_000)
        XCTAssertEqual(report.items.map(\.category), ["餐饮", "交通", "娱乐"])
        XCTAssertEqual(report.items.map(\.deltaCents), [32_000, 18_000, 12_000], "¥620 = ¥320 + ¥180 + ¥120")
        XCTAssertEqual(report.items.reduce(0) { $0 + $1.deltaCents }, report.deltaCents, "构成求和等于差额")
        let food = try XCTUnwrap(report.items.first { $0.category == "餐饮" })
        XCTAssertEqual(food.currentSpendCents, 42_000)
        XCTAssertEqual(food.baselineSpendCents, 10_000)
        XCTAssertEqual(food.currentTransactionIDs, ["cur-food"])
        XCTAssertEqual(food.baselineTransactionIDs, ["prev-food"])
        XCTAssertEqual(report.gaps, [], "两期都有交易，无缺失样本")

        let sept = try FinanceAssistantRange(month: "2025-11")
        let yearAgo = try await store.financeAssistantSpendDelta(month: "2026-11", comparison: .yearAgo)
        XCTAssertEqual(yearAgo.baseline, sept)
        XCTAssertEqual(yearAgo.currentSpendCents, 76_000)
        XCTAssertEqual(yearAgo.baselineSpendCents, 0)
        XCTAssertEqual(yearAgo.deltaCents, 76_000)
        XCTAssertEqual(yearAgo.gaps, [.periodWithoutTransactions(sept)], "去年同月没有交易时显式披露，不当作真实的零")

        let september = try FinanceAssistantRange(month: "2026-09")
        let custom = try await store.financeAssistantSpendDelta(month: "2026-11",
                                                                comparison: .custom(september))
        XCTAssertEqual(custom.baseline, september)
        XCTAssertEqual(custom.deltaCents, 76_000)
        XCTAssertEqual(custom.gaps, [.periodWithoutTransactions(september)])

        let midMonth = try FinanceAssistantRange(startDay: "2026-10-15", endDay: "2026-11-15")
        let partial = try await store.financeAssistantSpendDelta(period: midMonth,
                                                                 comparison: .custom(september))
        XCTAssertEqual(partial.currentSpendCents, 76_000, "区间外的 10 月交易与转账、收入都不计入")
        await expectError {
            _ = try await store.financeAssistantSpendDelta(period: midMonth, comparison: .previousMonth)
        }
        XCTAssertThrowsError(try FinanceAssistantRange(startDay: "2026-11-02", endDay: "2026-11-01"))
        XCTAssertThrowsError(try FinanceAssistantRange(month: "2026-1"))
        XCTAssertThrowsError(try FinanceAssistantRange(startDay: "2026-02-30", endDay: "2026-03-01"))
    }

    func testAllocatableReusesAllocationSampleAndDisclosesMissingBalances() async throws {
        let store = try await openStore()
        let card = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        let observation = try await store.recordFinanceBalanceObservation(
            accountID: card.id, day: "2026-11-30", amountCents: 1_000_000,
            recordedAt: try timestamp("2026-11-30T12:00:00Z"))
        _ = try await store.createFinanceReservation(
            kind: .bill, amountCents: 250_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-05"), source: .bill, boundBillID: "bill-1")
        _ = try await store.createFinanceReservation(
            kind: .livingCost, amountCents: 200_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-01", endDay: "2026-12-31"), source: .plan)
        _ = try await store.createFinanceReservation(
            kind: .emergencyFund, amountCents: 300_000,
            coverage: FinanceCoveragePeriod(startDay: "2026-12-01"), source: .manual)

        let report = try await store.financeAssistantAllocatable()
        XCTAssertEqual(report.currency, "CNY")
        XCTAssertEqual(report.cashCents, 1_000_000)
        XCTAssertEqual(report.billCents, 250_000)
        XCTAssertEqual(report.livingCostCents, 200_000)
        XCTAssertEqual(report.emergencyFundCents, 300_000)
        XCTAssertEqual(report.allocatableCents, 250_000, "¥10,000 − ¥2,500 − ¥2,000 − ¥3,000 = ¥2,500")
        XCTAssertEqual(report.cashBalances, [
            FinanceAssistantCashBalance(accountID: card.id, accountName: "工资卡",
                                        observationID: observation.id, day: "2026-11-30",
                                        amountCents: 1_000_000)
        ])
        XCTAssertEqual(report.reservationIDs.count, 3)
        XCTAssertEqual(report.dataDay, "2026-11-30")
        XCTAssertEqual(report.gaps, [])

        let backup = try await store.createFinanceAccount(name: "备用现金", kind: .cash)
        let missing = try await store.financeAssistantAllocatable()
        XCTAssertEqual(missing.cashCents, 1_000_000, "未核对账户不进入已核对现金，也不按零顶替")
        XCTAssertEqual(missing.allocatableCents, 250_000)
        XCTAssertEqual(missing.gaps, [.cashAccountsMissingObservation(accountIDs: [backup.id])])

        _ = try await store.recordFinanceBalanceObservation(accountID: backup.id, day: "2026-11-29",
                                                            amountCents: 500_000)
        let twoDays = try await store.financeAssistantAllocatable()
        XCTAssertEqual(twoDays.cashCents, 1_500_000)
        XCTAssertEqual(twoDays.allocatableCents, 750_000)
        XCTAssertEqual(twoDays.gaps, [.cashObservationDaysDiffer(days: ["2026-11-29", "2026-11-30"])])
        XCTAssertEqual(twoDays.dataDay, "2026-11-30")

        let usd = try await store.createFinanceAccount(name: "美元现金", kind: .cash, currency: "USD")
        _ = try await store.recordFinanceBalanceObservation(accountID: usd.id, day: "2026-11-30",
                                                            amountCents: 10_000)
        let multi = try await store.financeAssistantAllocatable()
        XCTAssertEqual(multi.cashCents, 1_500_000, "无汇率来源时只按主币种计算")
        XCTAssertEqual(multi.gaps, [.otherCurrencyAccountsExcluded(currencies: ["USD"], usedCurrency: "CNY"),
                                    .cashObservationDaysDiffer(days: ["2026-11-29", "2026-11-30"])])

        let emptyStore = try await openStore()
        _ = try await emptyStore.createFinanceAccount(name: "基金", kind: .investment)
        let noCash = try await emptyStore.financeAssistantAllocatable()
        XCTAssertEqual(noCash.currency, "CNY")
        XCTAssertNil(noCash.cashCents)
        XCTAssertNil(noCash.allocatableCents)
        XCTAssertEqual(noCash.gaps, [.noCashAccounts])
    }

    func testForeignCashDoesNotFundLedgerReservationsOrRunway() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "美元现金", kind: .cash, currency: "USD")
        _ = try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30",
                                                            amountCents: 100_000)
        _ = try await store.createFinanceReservation(kind: .bill, amountCents: 20_000,
                                                     coverage: .init(startDay: "2026-12-05"), source: .manual)
        _ = try await store.importFinanceCSV("""
            transaction_id,date,kind,amount,category
            expense,2026-11-04,expense,-400.00,餐饮
            """)
        _ = try await store.setFinanceTransactionNecessity(transactionID: "expense", necessity: .necessary)

        let allocation = try await store.financeAssistantAllocatable()
        XCTAssertEqual(allocation.currency, FinanceLedger.currency)
        XCTAssertEqual(allocation.billCents, 20_000)
        XCTAssertNil(allocation.allocatableCents)
        XCTAssertTrue(allocation.cashBalances.isEmpty)
        XCTAssertEqual(allocation.gaps, [
            .otherCurrencyAccountsExcluded(currencies: ["USD"], usedCurrency: FinanceLedger.currency),
            .noCashAccounts
        ])
        let runway = try await store.financeAssistantRunway(referenceMonth: "2026-11", sampleMonthCount: 1)
        XCTAssertNil(runway.runwayMonths)
        XCTAssertTrue(runway.cashObservationIDs.isEmpty)
        XCTAssertEqual(runway.gaps, allocation.gaps)
    }

    func testRunwayDividesCheckedCashByNecessarySpendSamples() async throws {
        let store = try await openStore()
        let card = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        let observation = try await store.recordFinanceBalanceObservation(
            accountID: card.id, day: "2026-11-30", amountCents: 3_000_000,
            recordedAt: try timestamp("2026-11-30T12:00:00Z"))
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        sep-rent,2026-09-05,expense,-400.00,房租
        oct-rent,2026-10-05,expense,-500.00,房租
        nov-rent,2026-11-05,expense,-600.00,房租
        nov-fun,2026-11-08,expense,-1000.00,娱乐
        """)
        for id in ["sep-rent", "oct-rent", "nov-rent"] {
            _ = try await store.setFinanceTransactionNecessity(transactionID: id, necessity: .necessary)
        }

        let report = try await store.financeAssistantRunway(referenceMonth: "2026-11")
        XCTAssertEqual(report.sampleMonths.map(\.month), ["2026-09", "2026-10", "2026-11"])
        XCTAssertEqual(report.sampleMonths.map(\.necessarySpendCents), [40_000, 50_000, 60_000],
                       "只统计必要开支，娱乐不计入")
        XCTAssertEqual(report.sampleMonths.map(\.transactionIDs), [["sep-rent"], ["oct-rent"], ["nov-rent"]])
        XCTAssertTrue(report.sampleMonths.allSatisfy { $0.hasLedgerData })
        XCTAssertEqual(report.averageNecessaryExpenseCents, 50_000)
        XCTAssertEqual(report.cashCents, 3_000_000)
        XCTAssertEqual(report.cashObservationIDs, [observation.id])
        XCTAssertEqual(report.cashDay, "2026-11-30")
        XCTAssertEqual(report.runwayMonths, Decimal(60), "¥30,000 ÷ 月均 ¥500 = 60 个月")
        XCTAssertEqual(report.gaps, [])

        let oneMonth = try await store.financeAssistantRunway(referenceMonth: "2026-11", sampleMonthCount: 1)
        XCTAssertEqual(oneMonth.sampleMonths.map(\.month), ["2026-11"])
        XCTAssertEqual(oneMonth.averageNecessaryExpenseCents, 60_000)
        XCTAssertEqual(oneMonth.runwayMonths, Decimal(50))
        XCTAssertEqual(oneMonth.gaps, [], "显式要求一个样本月时样本充足")

        let insufficient = try await store.financeAssistantRunway(referenceMonth: "2027-01")
        XCTAssertEqual(insufficient.sampleMonths.map(\.month), ["2026-11", "2026-12", "2027-01"])
        XCTAssertEqual(insufficient.sampleMonths.map(\.hasLedgerData), [true, false, false])
        XCTAssertEqual(insufficient.averageNecessaryExpenseCents, 60_000, "只按有账本数据的月份平均，缺失月不按零")
        XCTAssertNil(insufficient.runwayMonths)
        XCTAssertEqual(insufficient.gaps,
                       [.insufficientRunwaySamples(presentMonths: ["2026-11"], required: 3)])

        let incomeStore = try await openStore()
        let cash = try await incomeStore.createFinanceAccount(name: "现金", kind: .cash)
        _ = try await incomeStore.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30",
                                                                  amountCents: 100_000)
        try await incomeStore.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        i1,2026-09-01,income,100.00,工资
        i2,2026-10-01,income,100.00,工资
        i3,2026-11-01,income,100.00,工资
        """)
        let noSpending = try await incomeStore.financeAssistantRunway(referenceMonth: "2026-11")
        XCTAssertEqual(noSpending.averageNecessaryExpenseCents, 0)
        XCTAssertNil(noSpending.runwayMonths)
        XCTAssertEqual(noSpending.gaps, [.noNecessaryExpense])
    }

    func testGoalGapsSubtractInvestableFromTargetAndKeepMissingValuationsExplicit() async throws {
        let store = try await openStore()
        let fund = try await store.createFinanceAccount(name: "指数基金", kind: .investment)
        _ = try await store.recordFinanceBalanceObservation(
            accountID: fund.id, day: "2026-11-30", amountCents: 2_000_000,
            recordedAt: try timestamp("2026-11-30T12:00:00Z"))
        let basic = try await store.createFinanceGoal(name: "2036 基础生活", targetYear: 2036,
                                                      monthlySpendCents: 400_000,
                                                      includedAccountIDs: [fund.id])
        let full = try await store.createFinanceGoal(name: "已覆盖目标", targetYear: 2046,
                                                     monthlySpendCents: 1_000,
                                                     includedAccountIDs: [fund.id])
        let pending = try await store.createFinanceAccount(name: "待估值", kind: .investment)
        let pendingGoal = try await store.createFinanceGoal(name: "待估值目标", targetYear: 2037,
                                                            monthlySpendCents: 400_000,
                                                            includedAccountIDs: [pending.id])

        let report = try await store.financeAssistantGoalGaps()
        XCTAssertEqual(report.goals.map(\.goalID), [basic.id, pendingGoal.id, full.id], "按目标年份排序")
        XCTAssertEqual(report.gaps, [])

        let basicItem = try XCTUnwrap(report.goals.first { $0.goalID == basic.id })
        XCTAssertEqual(basicItem.targetAssetsCents, 160_000_000, "¥4,000 × 12 ÷ 3% = ¥160 万")
        XCTAssertEqual(basicItem.investableCents, 2_000_000)
        XCTAssertEqual(basicItem.gapCents, 158_000_000, "¥160 万 − ¥2 万 = ¥158 万")
        XCTAssertEqual(basicItem.progress, Decimal(string: "0.0125"))
        XCTAssertEqual(basicItem.monthlyCoverageCents, 5_000)
        XCTAssertEqual(basicItem.dataDay, "2026-11-30")
        XCTAssertEqual(basicItem.gaps, [])

        let fullItem = try XCTUnwrap(report.goals.first { $0.goalID == full.id })
        XCTAssertEqual(fullItem.targetAssetsCents, 400_000)
        XCTAssertEqual(fullItem.gapCents, -1_600_000, "已超过目标时缺口的负号保留")
        XCTAssertEqual(fullItem.progress, Decimal(string: "5"))

        let pendingItem = try XCTUnwrap(report.goals.first { $0.goalID == pendingGoal.id })
        XCTAssertEqual(pendingItem.targetAssetsCents, 160_000_000)
        XCTAssertNil(pendingItem.investableCents, "缺估值的计入账户不按零顶替")
        XCTAssertNil(pendingItem.gapCents)
        XCTAssertEqual(pendingItem.missingAccountIDs, [pending.id])
        XCTAssertEqual(pendingItem.gaps, [.missingAccountBalances])

        for goal in [basic, full, pendingGoal] {
            _ = try await store.archiveFinanceGoal(id: goal.id)
        }
        let archived = try await store.financeAssistantGoalGaps()
        XCTAssertTrue(archived.goals.isEmpty)
        XCTAssertEqual(archived.gaps, [.noActiveGoals])
    }

    func testToolPortMatchesDirectQueriesAndWritesNothing() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        _ = try await store.recordFinanceBalanceObservation(
            accountID: cash.id, day: "2026-11-30", amountCents: 1_000_000,
            recordedAt: try timestamp("2026-11-30T12:00:00Z"))
        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        prev-food,2026-10-04,expense,-100.00,餐饮
        cur-food,2026-11-04,expense,-420.00,餐饮
        cur-rent,2026-11-05,expense,-600.00,房租
        """)
        for id in ["cur-food", "cur-rent"] {
            _ = try await store.setFinanceTransactionNecessity(transactionID: id, necessity: .necessary)
        }
        let fund = try await store.createFinanceAccount(name: "基金", kind: .investment)
        _ = try await store.recordFinanceBalanceObservation(accountID: fund.id, day: "2026-11-30",
                                                            amountCents: 2_000_000)
        _ = try await store.createFinanceGoal(name: "2036 基础生活", targetYear: 2036,
                                              monthlySpendCents: 400_000, includedAccountIDs: [fund.id])

        let port = LocalFinanceAssistantToolPort(store: store)
        XCTAssertEqual(port.definitions.map(\.name),
                       ["finance_spend_delta", "finance_allocatable", "finance_runway", "finance_goal_gaps"])
        for definition in port.definitions {
            let tool = try definition.responsesTool()
            XCTAssertEqual(tool["type"] as? String, "function")
            XCTAssertEqual(tool["name"] as? String, definition.name)
            XCTAssertNotNil(tool["parameters"] as? [String: Any])
        }
        let payload = try port.responsesToolPayload()
        XCTAssertEqual(payload.count, 4)
        XCTAssertTrue(payload.allSatisfy { $0["type"] as? String == "function" })

        let tables = ["finance_transactions", "finance_accounts", "finance_balance_observations",
                      "finance_reservations", "finance_goals", "finance_goal_accounts"]
        let db = await store.db
        let before = try tables.map { try db.query("SELECT COUNT(*) AS n FROM \($0)").first?["n"] }

        let spendDirect = try await store.financeAssistantSpendDelta(month: "2026-11",
                                                                     comparison: .previousMonth)
        let spendCall = try await port.call(FinanceAssistantToolInvocation(
            name: "finance_spend_delta",
            argumentsJSON: #"{"month":"2026-11","comparison":"previous_month"}"#))
        XCTAssertEqual(spendCall.result, .spendDelta(spendDirect))
        let spendJSON = try spendCall.encodedJSON()
        XCTAssertTrue(spendJSON.contains("\"tool\":\"finance_spend_delta\""))
        XCTAssertTrue(spendJSON.contains("\"deltaCents\":92000"))

        let allocatableDirect = try await store.financeAssistantAllocatable()
        let allocatableCall = try await port.call(FinanceAssistantToolInvocation(
            name: "finance_allocatable", argumentsJSON: "{}"))
        XCTAssertEqual(allocatableCall.result, .allocatable(allocatableDirect))

        let runwayDirect = try await store.financeAssistantRunway(referenceMonth: "2026-11")
        let runwayCall = try await port.call(FinanceAssistantToolInvocation(
            name: "finance_runway",
            argumentsJSON: #"{"referenceMonth":"2026-11","sampleMonths":3}"#))
        XCTAssertEqual(runwayCall.result, .runway(runwayDirect))

        let goalDirect = try await store.financeAssistantGoalGaps()
        let goalCall = try await port.call(FinanceAssistantToolInvocation(
            name: "finance_goal_gaps", argumentsJSON: "{}"))
        XCTAssertEqual(goalCall.result, .goalGaps(goalDirect))

        let allocatableJSON = try allocatableCall.encodedJSON()
        let functionOutput = try await port.call(callID: "call-1", name: "finance_allocatable",
                                                 argumentsJSON: "{}")
        XCTAssertEqual(functionOutput.callID, "call-1")
        XCTAssertEqual(functionOutput.responsesItem["type"] as? String, "function_call_output")
        XCTAssertEqual(functionOutput.responsesItem["call_id"] as? String, "call-1")
        XCTAssertEqual(functionOutput.responsesItem["output"] as? String, allocatableJSON)

        let after = try tables.map { try db.query("SELECT COUNT(*) AS n FROM \($0)").first?["n"] }
        XCTAssertEqual(after, before, "工具端口只读，不写账本")

        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(name: "finance_unknown",
                                                                   argumentsJSON: "{}"))
        }
        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(name: "finance_spend_delta",
                                                                   argumentsJSON: "not json"))
        }
        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(
                name: "finance_spend_delta",
                argumentsJSON: #"{"month":"2026-11","comparison":"custom"}"#))
        }
        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(
                name: "finance_spend_delta",
                argumentsJSON: #"{"month":"2026-13","comparison":"previous_month"}"#))
        }
        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(name: "finance_runway",
                                                                   argumentsJSON: "{}"))
        }
        await expectError {
            _ = try await port.call(FinanceAssistantToolInvocation(name: "finance_allocatable",
                                                                   argumentsJSON: #"{"x":1}"#))
        }
    }
}