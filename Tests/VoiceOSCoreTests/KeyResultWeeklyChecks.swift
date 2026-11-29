import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

final class KeyResultWeeklyChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-key-result-week-" + UUID().uuidString)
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
        ], commandID: "key-result-week-claims-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let goal = try XCTUnwrap(actions.first { $0.claimID == claimID })
        if goal.nature != ActionNature.goal.rawValue {
            _ = try await store.setActionNature(id: goal.id, expectedVersion: goal.version, nature: .goal,
                                                commandID: "key-result-week-nature-" + goal.id)
        }
        return goal
    }

    func testWeekWindowReportsStartEndValuesAndOnlyValidRecords() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "季度阅读目标")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-03-31")
        let reading = try await store.addKeyResult(goalID: goal.id, title: "读完的书", kind: .numeric, unit: "本",
                                                   startValue: "0", targetValue: "12")
        _ = try await store.recordProgress(keyResultID: reading.id, observedDay: "2026-01-05", numericValue: "2")
        _ = try await store.recordProgress(keyResultID: reading.id, observedDay: "2026-01-10", numericValue: "4")
        let original = try await store.recordProgress(keyResultID: reading.id, observedDay: "2026-01-12", numericValue: "5")
        _ = try await store.correctProgress(progressID: original.id, newNumericValue: "6")
        let outside = try await addGoal(store, title: "去年的计划")
        try await store.setGoalPeriod(goalID: outside.id, startDay: "2025-01-01", endDay: "2025-12-31")
        _ = try await store.addKeyResult(goalID: outside.id, title: "已结束", kind: .status)

        let actions = try await store.actions()
        let rows = try await KeyResultWeekly.rows(actions: actions, startDay: "2026-01-08", endDay: "2026-01-14", store: store)
        XCTAssertEqual(rows.count, 1)
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(row.goalID, goal.id)
        XCTAssertEqual(row.weekStart.numericValue, "2")
        XCTAssertEqual(row.weekEnd.numericValue, "6")
        XCTAssertEqual(row.latest.numericValue, "6")
        XCTAssertTrue(row.changed)
        XCTAssertEqual(row.weekRecords.map(\.numericValue), ["4", "6"])
        XCTAssertEqual(row.weekRecords.map(\.observedDay), ["2026-01-10", "2026-01-12"])

        let quiet = try await KeyResultWeekly.rows(actions: actions, startDay: "2026-02-01", endDay: "2026-02-07", store: store)
        XCTAssertEqual(quiet.count, 1)
        let quietRow = try XCTUnwrap(quiet.first)
        XCTAssertEqual(quietRow.weekStart.numericValue, "6")
        XCTAssertEqual(quietRow.weekEnd.numericValue, "6")
        XCTAssertFalse(quietRow.changed)
        XCTAssertTrue(quietRow.weekRecords.isEmpty)
    }
}