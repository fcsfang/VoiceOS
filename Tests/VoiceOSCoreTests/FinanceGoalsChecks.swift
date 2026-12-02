import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceGoalsChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-goals-" + UUID().uuidString)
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

    private func expectError(_ message: String, file: StaticString = #filePath, line: UInt = #line,
                             _ body: () async throws -> Void) async {
        do {
            try await body()
            XCTFail("应为错误：\(message)", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, message, file: file, line: line)
        }
    }

    func testAcceptanceTargetsProgressAndMonthlyCoverage() async throws {
        let store = try await openStore()
        let investment = try await store.createFinanceAccount(name: "指数基金", kind: .investment)
        try await store.recordFinanceBalanceObservation(accountID: investment.id, day: "2026-11-30",
                                                        amountCents: 2_000_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))
        let basic = try await store.createFinanceGoal(name: "2036 基础生活", targetYear: 2036,
                                                      monthlySpendCents: 400_000,
                                                      includedAccountIDs: [investment.id])
        let full = try await store.createFinanceGoal(name: "2046 完整生活", targetYear: 2046,
                                                     monthlySpendCents: 800_000,
                                                     includedAccountIDs: [investment.id])
        XCTAssertEqual(basic.withdrawalRateBps, 300, "3% 为示意默认提取率")

        let basicProjection = try await store.financeGoalProjection(goalID: basic.id)
        XCTAssertEqual(basicProjection.targetAssetsCents, 160_000_000, "¥4,000 × 12 ÷ 3% = ¥160 万")
        XCTAssertEqual(basicProjection.investableCents, 2_000_000)
        XCTAssertEqual(basicProjection.progress, Decimal(string: "0.0125"))
        XCTAssertEqual(FinanceGoals.progressPercent(try XCTUnwrap(basicProjection.progress)),
                       Decimal(string: "1.25"))
        XCTAssertEqual(basicProjection.monthlyCoverageCents, 5_000, "¥20,000 × 3% ÷ 12 = ¥50")
        XCTAssertEqual(basicProjection.dataDay, "2026-11-30")
        XCTAssertEqual(basicProjection.missingAccountIDs, [])
        XCTAssertEqual(basicProjection.gaps, [])

        let fullProjection = try await store.financeGoalProjection(goalID: full.id)
        XCTAssertEqual(fullProjection.targetAssetsCents, 320_000_000, "¥8,000 × 12 ÷ 3% = ¥320 万")
        XCTAssertEqual(fullProjection.progress, Decimal(string: "0.00625"))
        XCTAssertEqual(FinanceGoals.progressPercent(try XCTUnwrap(fullProjection.progress)),
                       Decimal(string: "0.63"), "0.625% 四舍五入到两位小数")
        XCTAssertEqual(fullProjection.monthlyCoverageCents, 5_000)

        let roundingGoal = FinanceGoal(id: "rounding", name: "取整", targetYear: 2036,
                                       monthlySpendCents: 1, withdrawalRateBps: 3_200, status: .active)
        let rounding = FinanceGoals.projection(goal: roundingGoal, accounts: [], latest: [:])
        XCTAssertEqual(rounding.targetAssetsCents, 38, "1 × 120,000 ÷ 3,200 = 37.5 分，四舍五入到 38 分")
        XCTAssertEqual(FinanceGoals.progressPercent(Decimal(string: "0.006249")!), Decimal(string: "0.62"))
    }

    func testGoalLifecycleKeepsAssociationRowsAndRejectsInvalidInputs() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        let fund = try await store.createFinanceAccount(name: "指数基金", kind: .investment)
        let old = try await store.createFinanceAccount(name: "旧账户", kind: .cash)
        try await store.archiveFinanceAccount(id: old.id)
        let card = try await store.createFinanceAccount(name: "信用卡", kind: .liability)

        let goal = try await store.createFinanceGoal(name: "  2036 基础生活 ", targetYear: 2036,
                                                     monthlySpendCents: 400_000, withdrawalRateBps: 300,
                                                     includedAccountIDs: [fund.id, cash.id, fund.id])
        XCTAssertEqual(goal.name, "2036 基础生活")
        XCTAssertEqual(goal.status, .active)
        XCTAssertEqual(goal.includedAccountIDs, [cash.id, fund.id].sorted(), "去重且顺序稳定")
        let listed = try await store.financeGoals()
        XCTAssertEqual(listed, [goal])

        let updated = try await store.updateFinanceGoal(id: goal.id, name: "2037 基础生活",
                                                        targetYear: 2037, monthlySpendCents: 450_000,
                                                        withdrawalRateBps: 350,
                                                        includedAccountIDs: [fund.id])
        XCTAssertEqual(updated.targetYear, 2037)
        XCTAssertEqual(updated.monthlySpendCents, 450_000)
        XCTAssertEqual(updated.withdrawalRateBps, 350)
        XCTAssertEqual(updated.includedAccountIDs, [fund.id])
        let stored = try await store.financeGoal(id: goal.id)
        XCTAssertEqual(stored, updated)

        let archived = try await store.archiveFinanceGoal(id: goal.id)
        XCTAssertEqual(archived.status, .archived)
        let archivedAgain = try await store.archiveFinanceGoal(id: goal.id)
        XCTAssertEqual(archivedAgain, archived, "重复归档收敛")
        let activeGoals = try await store.financeGoals(status: .active)
        XCTAssertEqual(activeGoals, [])
        let archivedGoals = try await store.financeGoals(status: .archived)
        XCTAssertEqual(archivedGoals, [archived])

        let editedArchive = try await store.updateFinanceGoal(id: goal.id, name: archived.name,
                                                              targetYear: 2038, monthlySpendCents: 460_000,
                                                              withdrawalRateBps: 300,
                                                              includedAccountIDs: [cash.id])
        XCTAssertEqual(editedArchive.status, .archived, "编辑不改变归档状态")

        await expectError("请输入目标名称") {
            _ = try await store.createFinanceGoal(name: "  ", targetYear: 2036, monthlySpendCents: 400_000)
        }
        await expectError("目标年份应在 2000 到 2200 之间") {
            _ = try await store.createFinanceGoal(name: "越界", targetYear: 1999, monthlySpendCents: 400_000)
        }
        await expectError("目标年份应在 2000 到 2200 之间") {
            _ = try await store.createFinanceGoal(name: "越界", targetYear: 2201, monthlySpendCents: 400_000)
        }
        await expectError("月预算必须大于零") {
            _ = try await store.createFinanceGoal(name: "零预算", targetYear: 2036, monthlySpendCents: 0)
        }
        await expectError("月预算必须大于零") {
            _ = try await store.createFinanceGoal(name: "负预算", targetYear: 2036, monthlySpendCents: -1)
        }
        await expectError("提取率应在 0.01% 到 100% 之间") {
            _ = try await store.createFinanceGoal(name: "零提取率", targetYear: 2036,
                                                  monthlySpendCents: 400_000, withdrawalRateBps: 0)
        }
        await expectError("提取率应在 0.01% 到 100% 之间") {
            _ = try await store.createFinanceGoal(name: "越界提取率", targetYear: 2036,
                                                  monthlySpendCents: 400_000, withdrawalRateBps: 10_001)
        }
        await expectError("计入账户不存在") {
            _ = try await store.createFinanceGoal(name: "未知账户", targetYear: 2036,
                                                  monthlySpendCents: 400_000, includedAccountIDs: ["missing"])
        }
        await expectError("计入账户已归档") {
            _ = try await store.createFinanceGoal(name: "归档账户", targetYear: 2036,
                                                  monthlySpendCents: 400_000, includedAccountIDs: [old.id])
        }
        await expectError("负债账户不能计入目标") {
            _ = try await store.createFinanceGoal(name: "负债账户", targetYear: 2036,
                                                  monthlySpendCents: 400_000, includedAccountIDs: [card.id])
        }
        await expectError("目标不存在") {
            _ = try await store.updateFinanceGoal(id: "missing", name: "无", targetYear: 2036,
                                                  monthlySpendCents: 400_000, withdrawalRateBps: 300,
                                                  includedAccountIDs: [])
        }
        await expectError("目标不存在") {
            _ = try await store.archiveFinanceGoal(id: "missing")
        }
        await expectError("目标不存在") {
            _ = try await store.financeGoalProjection(goalID: "missing")
        }
    }

    func testInvestableStaysUndefinedWhenIncludedAccountsLackBalances() async throws {
        let store = try await openStore()
        let observed = try await store.createFinanceAccount(name: "基金", kind: .investment)
        let unchecked = try await store.createFinanceAccount(name: "待核对", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: observed.id, day: "2026-11-30",
                                                        amountCents: 2_000_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))

        let noAccounts = try await store.createFinanceGoal(name: "无账户目标", targetYear: 2036,
                                                          monthlySpendCents: 400_000)
        let noAccountsProjection = try await store.financeGoalProjection(goalID: noAccounts.id)
        XCTAssertNil(noAccountsProjection.investableCents)
        XCTAssertNil(noAccountsProjection.progress)
        XCTAssertNil(noAccountsProjection.monthlyCoverageCents)
        XCTAssertNil(noAccountsProjection.dataDay)
        XCTAssertEqual(noAccountsProjection.missingAccountIDs, [])
        XCTAssertEqual(noAccountsProjection.gaps, [.noIncludedAccounts])

        let partial = try await store.createFinanceGoal(name: "部分核对", targetYear: 2036,
                                                        monthlySpendCents: 400_000,
                                                        includedAccountIDs: [observed.id, unchecked.id])
        let partialProjection = try await store.financeGoalProjection(goalID: partial.id)
        XCTAssertNil(partialProjection.investableCents, "缺余额的账户不按零顶替")
        XCTAssertNil(partialProjection.progress)
        XCTAssertNil(partialProjection.monthlyCoverageCents)
        XCTAssertNil(partialProjection.dataDay)
        XCTAssertEqual(partialProjection.missingAccountIDs, [unchecked.id])
        XCTAssertEqual(partialProjection.gaps, [.missingAccountBalances])

        try await store.recordFinanceBalanceObservation(accountID: unchecked.id, day: "2026-11-29",
                                                        amountCents: 500_000,
                                                        recordedAt: timestamp("2026-11-29T12:00:00Z"))
        let completed = try await store.financeGoalProjection(goalID: partial.id)
        XCTAssertEqual(completed.investableCents, 2_500_000)
        XCTAssertEqual(completed.dataDay, "2026-11-29", "数据日期取最旧的计入观测")
        XCTAssertEqual(completed.progress, Decimal(string: "0.015625"))
        XCTAssertEqual(completed.monthlyCoverageCents, 6_250)
        XCTAssertEqual(completed.missingAccountIDs, [])
        XCTAssertEqual(completed.gaps, [])

        let archivedAccount = try await store.createFinanceAccount(name: "将归档", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: archivedAccount.id, day: "2026-11-30",
                                                        amountCents: 100_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))
        let archivedGoal = try await store.createFinanceGoal(name: "归档账户目标", targetYear: 2036,
                                                             monthlySpendCents: 400_000,
                                                             includedAccountIDs: [archivedAccount.id])
        try await store.archiveFinanceAccount(id: archivedAccount.id)
        let archivedProjection = try await store.financeGoalProjection(goalID: archivedGoal.id)
        XCTAssertNil(archivedProjection.investableCents, "归档账户不进入当前资产口径")
        XCTAssertEqual(archivedProjection.missingAccountIDs, [archivedAccount.id])
        XCTAssertEqual(archivedProjection.gaps, [.missingAccountBalances])

        let liability = FinanceAccount(id: "card", name: "信用卡", kind: .liability,
                                       status: .active, currency: "CNY")
        let liabilityGoal = FinanceGoal(id: "liability-goal", name: "负债口径", targetYear: 2036,
                                        monthlySpendCents: 400_000, withdrawalRateBps: 300,
                                        status: .active, includedAccountIDs: ["card"])
        let liabilityProjection = FinanceGoals.projection(
            goal: liabilityGoal, accounts: [liability],
            latest: ["card": FinanceBalanceObservation(id: "obs", accountID: "card", day: "2026-11-30",
                                                       amountCents: 480_000, source: .manual,
                                                       recordedAt: "2026-11-30T12:00:00Z")])
        XCTAssertNil(liabilityProjection.investableCents, "负债账户不是可投资资产")
        XCTAssertEqual(liabilityProjection.missingAccountIDs, ["card"])
    }

    func testDefaultGoalTemplatesAreIdempotentAndRespectEdits() async throws {
        let store = try await openStore()
        let first = try await store.createDefaultFinanceGoals()
        XCTAssertEqual(first.map(\.name), ["2036 基础生活", "2046 完整生活"])
        XCTAssertEqual(first.map(\.targetYear), [2036, 2046])
        XCTAssertEqual(first.map(\.monthlySpendCents), [400_000, 800_000])
        XCTAssertEqual(first.map(\.withdrawalRateBps), [300, 300])
        XCTAssertEqual(first.map(\.status), [.active, .active])
        XCTAssertTrue(first.allSatisfy { $0.includedAccountIDs.isEmpty })

        let second = try await store.createDefaultFinanceGoals()
        XCTAssertEqual(second, first, "重复创建收敛到同一组目标")
        let allAfterSecond = try await store.financeGoals()
        XCTAssertEqual(allAfterSecond.count, 2)

        let basic = first[0]
        _ = try await store.updateFinanceGoal(id: basic.id, name: basic.name,
                                              targetYear: basic.targetYear,
                                              monthlySpendCents: 450_000,
                                              withdrawalRateBps: 300,
                                              includedAccountIDs: [])
        _ = try await store.archiveFinanceGoal(id: first[1].id)
        let third = try await store.createDefaultFinanceGoals()
        XCTAssertEqual(third.map(\.monthlySpendCents), [450_000, 800_000], "用户修改不被模板覆盖")
        XCTAssertEqual(third.map(\.status), [.active, .archived], "已归档模板不重建")
        let allAfterThird = try await store.financeGoals()
        XCTAssertEqual(allAfterThird.count, 2)
    }
}