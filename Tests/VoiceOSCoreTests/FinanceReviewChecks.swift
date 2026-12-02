import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

private final class CapturingFinanceReviewPort: FinanceReviewPort, @unchecked Sendable {
    let configuration = ModelConfiguration(provider: "fixture", model: "finance-review",
                                           promptVersion: "v1", schemaVersion: "v1", destination: .local)
    let reply: FinanceReview
    private(set) var captured: FinanceReviewInput?
    init(reply: FinanceReview) { self.reply = reply }
    func review(_ input: FinanceReviewInput) async throws -> FinanceReview {
        captured = input
        return reply
    }
}

final class FinanceReviewChecks: XCTestCase {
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
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-review-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func novemberStore() async throws -> VoiceOSStore {
        let store = try await openStore()
        _ = try await store.importFinanceCSV(sample)
        try await store.setFinanceMonthSettings(month: "2026-11", budgetCents: 200_000, savingsGoalCents: 600_000)
        return store
    }

    func testSnapshotMatchesTaskBookSampleAndExcludesTransfers() async throws {
        let store = try await novemberStore()
        let snapshot = try await store.financeReviewSnapshot(month: "2026-11")
        XCTAssertEqual(snapshot.incomeCents, 800_000)
        XCTAssertEqual(snapshot.expenseCents, -150_000)
        XCTAssertEqual(snapshot.balanceCents, 650_000)
        XCTAssertEqual(snapshot.budgetCents, 200_000)
        XCTAssertEqual(snapshot.budgetRemainderCents, 50_000)
        XCTAssertEqual(snapshot.savingsGoalCents, 600_000)
        XCTAssertEqual(snapshot.savingsProgressCents, 50_000)
        XCTAssertEqual(snapshot.categories, [
            FinanceReviewCategory(name: "工资", incomeCents: 800_000, expenseCents: 0),
            FinanceReviewCategory(name: "房租", incomeCents: 0, expenseCents: -120_000),
            FinanceReviewCategory(name: "餐饮", incomeCents: 0, expenseCents: -30_000)
        ], "类别为按类别合计，转账与 12 月交易不计入")

        let empty = try await store.financeReviewSnapshot(month: "2026-10")
        XCTAssertEqual(empty.incomeCents, 0)
        XCTAssertEqual(empty.expenseCents, 0)
        XCTAssertEqual(empty.balanceCents, 0)
        XCTAssertNil(empty.budgetCents)
        XCTAssertNil(empty.budgetRemainderCents)
        XCTAssertNil(empty.savingsGoalCents)
        XCTAssertEqual(empty.savingsProgressCents, 0)
        XCTAssertTrue(empty.categories.isEmpty)

        try await store.importFinanceCSV("""
        transaction_id,date,kind,amount,category
        refund-1,2026-12-10,refund,250.00,餐饮
        """)
        let refundMonth = try await store.financeReviewSnapshot(month: "2026-12")
        XCTAssertEqual(refundMonth.incomeCents, 0)
        XCTAssertEqual(refundMonth.expenseCents, 5000)
        XCTAssertNoThrow(try ResponsesFinanceReviewPort.validate(FinanceReviewInput(snapshot: refundMonth)))
    }

    func testGenerateSendsOnlyMonthlyAggregatesWithoutTransactionIdentity() async throws {
        let store = try await novemberStore()
        let snapshot = try await store.financeReviewSnapshot(month: "2026-11")
        let reply = FinanceReview(summary: "11 月结余 6,500 元，超出储蓄目标 500 元。",
                                  highlights: ["支出比预算少 500 元"],
                                  nextSteps: ["保持餐饮支出，继续核对固定开销"])
        let port = CapturingFinanceReviewPort(reply: reply)
        let review = try await store.generateFinanceReview(month: "2026-11", using: port)
        XCTAssertEqual(review, reply)

        let input = try XCTUnwrap(port.captured)
        XCTAssertEqual(input.month, snapshot.month)
        XCTAssertEqual(input.incomeCents, snapshot.incomeCents)
        XCTAssertEqual(input.expenseCents, snapshot.expenseCents)
        XCTAssertEqual(input.balanceCents, snapshot.balanceCents)
        XCTAssertEqual(input.budgetCents, snapshot.budgetCents)
        XCTAssertEqual(input.budgetRemainderCents, snapshot.budgetRemainderCents)
        XCTAssertEqual(input.savingsGoalCents, snapshot.savingsGoalCents)
        XCTAssertEqual(input.savingsProgressCents, snapshot.savingsProgressCents)
        XCTAssertEqual(input.categories, snapshot.categories)
        XCTAssertEqual(input.categories.map(\.name), ["工资", "房租", "餐饮"], "转账类别不进入模型输入")
        XCTAssertEqual(input.categories.reduce(0) { $0 + $1.expenseCents }, input.expenseCents)
        XCTAssertEqual(input.categories.reduce(0) { $0 + $1.incomeCents }, input.incomeCents)

        let data = try StableJSON.makeEncoder().encode(input)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys),
                       ["month", "incomeCents", "expenseCents", "balanceCents", "budgetCents",
                        "budgetRemainderCents", "savingsGoalCents", "savingsProgressCents", "categories"],
                       "载荷只含固定的月度汇总字段")
        let rows = try XCTUnwrap(object["categories"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows.allSatisfy { Set($0.keys) == ["name", "incomeCents", "expenseCents"] })
        let wire = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(wire.contains("t001"))
        XCTAssertFalse(wire.contains("t004"))
        XCTAssertFalse(wire.contains("transaction_id"))
        XCTAssertFalse(wire.contains("2026-11-02"))
        XCTAssertFalse(wire.contains("账户转账"))

        _ = try await store.generateFinanceReview(month: "2026-10", using: port)
        let emptyInput = try XCTUnwrap(port.captured)
        XCTAssertNil(emptyInput.budgetCents)
        let emptyObject = try XCTUnwrap(JSONSerialization.jsonObject(with: StableJSON.makeEncoder().encode(emptyInput)) as? [String: Any])
        XCTAssertEqual(Set(emptyObject.keys).count, 9, "未设置的金额仍以 null 占位，字段集合固定")
        XCTAssertTrue(emptyObject["budgetCents"] is NSNull)
    }
}