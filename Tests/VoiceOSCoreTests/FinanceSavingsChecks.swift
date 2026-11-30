import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceSavingsChecks: XCTestCase {
    private var base: URL!
    private var root: URL!
    private let sample = """
    transaction_id,date,kind,amount,category
    t001,2026-11-02,income,8000.00,工资
    t002,2026-11-03,expense,-1200.00,房租
    t003,2026-11-05,expense,-300.00,餐饮
    t004,2026-11-06,transfer,-500.00,账户转账
    t005,2026-12-01,expense,-200.00,餐饮
    """

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-savings-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func addGoal(_ store: VoiceOSStore, title: String) async throws -> ActionRecord {
        let source = try await store.recordUserExpression("需要核对的内容。")
        let context = try await store.prepareLocalTranscriptContext(sourceIDs: [source])
        let references = context.sources.map {
            ClaimReference(sourceID: $0.sourceID, transcriptVersionID: $0.transcriptVersionID, spanID: $0.spans[0].id)
        }
        let quote = try XCTUnwrap(context.sources.first?.text)
        let claimIDs = try await store.importOrganizedClaims(context: context, proposals: [
            .init(statement: title, ownership: .userTentative, references: references,
                  action: .init(title: title, kind: .opportunity, quote: quote))
        ], commandID: "finance-savings-claims-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let goal = try XCTUnwrap(actions.first { $0.claimID == claimID })
        if goal.nature != ActionNature.goal.rawValue {
            _ = try await store.setActionNature(id: goal.id, expectedVersion: goal.version, nature: .goal,
                                                commandID: "finance-savings-nature-" + goal.id)
        }
        return goal
    }

    private func effectiveProgress(_ history: [KeyResultProgress]) -> [KeyResultProgress] {
        let superseded = Set(history.compactMap(\.supersedesID))
        return history.filter { !superseded.contains($0.id) }
    }

    func test当月结余生成待确认建议并采纳为单一有效进展() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "年度储蓄")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2027-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "100000")
        _ = try await store.importFinanceCSV(sample)

        let pending = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(pending.state, .pending)
        XCTAssertEqual(pending.amountCents, 650_000, "11 月结余 = 8000 - 1500，转账与 12 月支出不计")
        XCTAssertNil(pending.correctsProgressID)
        let regenerated = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(regenerated.id, pending.id, "重复生成复用同一条待确认建议")

        let adopted = try await store.adoptFinanceSavingsSuggestion(id: pending.id)
        XCTAssertEqual(adopted.numericValue, "6500", "分转元文本")
        XCTAssertEqual(adopted.observedDay, "2026-11-30", "观测日取月末")
        XCTAssertEqual(adopted.origin, .financeReview)
        XCTAssertEqual(adopted.evidenceKey, "finance:2026-11:\(keyResult.id)")

        let repeated = try await store.adoptFinanceSavingsSuggestion(id: pending.id)
        XCTAssertEqual(repeated.id, adopted.id, "重复采纳收敛到同一条进展")
        let current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "6500")
        XCTAssertEqual(current.observedDay, "2026-11-30")

        let reused = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(reused.id, pending.id)
        XCTAssertEqual(reused.state, .adopted)
        XCTAssertEqual(reused.amountCents, 650_000)
        let history = try await store.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(effectiveProgress(history).count, 1)
    }

    func test账本变化生成更正建议并保留单笔有效进展() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "年度储蓄")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2027-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "100000")
        _ = try await store.importFinanceCSV(sample)
        let firstSuggestion = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        let first = try await store.adoptFinanceSavingsSuggestion(id: firstSuggestion.id)

        let extra = """
        transaction_id,date,kind,amount,category
        t006,2026-11-20,expense,-100.00,交通
        """
        _ = try await store.importFinanceCSV(extra)

        let correction = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(correction.id, firstSuggestion.id, "同一月份与关键结果仍是同一次观测")
        XCTAssertEqual(correction.state, .pending)
        XCTAssertEqual(correction.amountCents, 640_000)
        XCTAssertEqual(correction.correctsProgressID, first.id, "更正建议指向上一次采纳的进展")

        let corrected = try await store.adoptFinanceSavingsSuggestion(id: correction.id)
        XCTAssertEqual(corrected.numericValue, "6400")
        XCTAssertEqual(corrected.supersedesID, first.id)
        XCTAssertEqual(corrected.observedDay, "2026-11-30", "更正沿用原观测日")

        let current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "6400")
        XCTAssertEqual(current.observedDay, "2026-11-30")
        let history = try await store.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(history.count, 2, "历史保留更正链")
        XCTAssertEqual(effectiveProgress(history).map(\.id), [corrected.id], "有效进展只有一笔")

        let reused = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(reused.state, .adopted)
        let afterRegenerate = try await store.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(afterRegenerate.count, 2)
    }

    func test拒绝非法来源并保持库内不变() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "年度储蓄")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2027-12-31")
        let numeric = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                   startValue: "0", targetValue: "100000")
        let status = try await store.addKeyResult(goalID: goal.id, title: "完成体检", kind: .status)
        _ = try await store.importFinanceCSV(sample)

        do {
            _ = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: status.id)
            XCTFail("完成状态型关键结果不能作为储蓄出处")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("数值型"))
        }
        let statusSuggestion = try await store.financeSavingsSuggestion(month: "2026-11", keyResultID: status.id)
        XCTAssertNil(statusSuggestion)

        do {
            _ = try await store.suggestFinanceSavings(month: "2026-13", keyResultID: numeric.id)
            XCTFail("非法月份键必须拒绝")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("月份键"))
        }
        let numericSuggestion = try await store.financeSavingsSuggestion(month: "2026-11", keyResultID: numeric.id)
        XCTAssertNil(numericSuggestion)

        do {
            _ = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: "missing")
            XCTFail("不存在的关键结果必须拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "关键结果不存在")
        }

        let halfMonth = try await addGoal(store, title: "半月计划")
        try await store.setGoalPeriod(goalID: halfMonth.id, startDay: "2026-11-01", endDay: "2026-11-15")
        let halfKeyResult = try await store.addKeyResult(goalID: halfMonth.id, title: "半月存钱", kind: .numeric, unit: "元",
                                                         startValue: "0", targetValue: "10000")
        let pending = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: halfKeyResult.id)
        XCTAssertEqual(pending.state, .pending)
        do {
            _ = try await store.adoptFinanceSavingsSuggestion(id: pending.id)
            XCTFail("月末观测日不在目标周期内必须拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "观测日不在目标周期内")
        }
        let unchanged = try await store.financeSavingsSuggestion(month: "2026-11", keyResultID: halfKeyResult.id)
        XCTAssertEqual(unchanged?.state, .pending, "拒绝后建议保持待确认")
        let history = try await store.progressHistory(keyResultID: halfKeyResult.id)
        XCTAssertTrue(history.isEmpty, "拒绝后不得写入进展")
        let current = try await store.currentValue(keyResultID: halfKeyResult.id)
        XCTAssertEqual(current.numericValue, "0", "当前值仍是起始值")
    }
}