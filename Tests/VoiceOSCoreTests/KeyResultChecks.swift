import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

final class KeyResultChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-key-result-" + UUID().uuidString)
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
        ], commandID: "key-result-claims-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let goal = try XCTUnwrap(actions.first { $0.claimID == claimID })
        if goal.nature != ActionNature.goal.rawValue {
            _ = try await store.setActionNature(id: goal.id, expectedVersion: goal.version, nature: .goal,
                                                commandID: "key-result-nature-" + goal.id)
        }
        return goal
    }

    func testMigrationFrom78AddsGoalTablesAndKeepsData() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "季度储蓄计划")
        let db = await store.db
        try db.execute("DROP TABLE key_result_progress")
        try db.execute("DROP TABLE key_results")
        try db.execute("DROP TABLE goal_periods")
        try db.execute("PRAGMA user_version=78")

        let databaseFile = LibraryLayout.database(in: root)
        let migrated = try Database(databaseFile)
        XCTAssertEqual(try migrated.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        let tables = Set(try migrated.query("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"] })
        XCTAssertTrue(["goal_periods", "key_results", "key_result_progress"].allSatisfy(tables.contains))
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM actions WHERE id=?", [goal.id]).first?["n"], "1")

        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "1000")
        let reopened = try Database(databaseFile)
        XCTAssertEqual(try reopened.query("SELECT start_day FROM goal_periods WHERE goal_id=?", [goal.id]).first?["start_day"], "2026-01-01")
        XCTAssertEqual(try reopened.query("SELECT title FROM key_results WHERE id=?", [keyResult.id]).first?["title"], "存下的钱")
        XCTAssertEqual(try reopened.query("SELECT start_value FROM key_results WHERE id=?", [keyResult.id]).first?["start_value"], "0")
    }

    func testLatestObservationWinsAndCorrectionsKeepHistory() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "读完十二本书")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-03-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "读完的书", kind: .numeric, unit: "本",
                                                     startValue: "0", targetValue: "12")
        let first = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-10", numericValue: "3")
        XCTAssertEqual(first.numericValue, "3")
        let second = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-20", numericValue: "5.0")
        XCTAssertEqual(second.numericValue, "5")
        var current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "5")
        XCTAssertEqual(current.observedDay, "2026-01-20")

        let corrected = try await store.correctProgress(progressID: second.id, newNumericValue: "6")
        current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "6")
        XCTAssertEqual(current.progressID, corrected.id)

        _ = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-05", numericValue: "2")
        current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "6")
        let asOf = try await store.valueAsOf(keyResultID: keyResult.id, day: "2026-01-15")
        XCTAssertEqual(asOf.numericValue, "3")
        let history = try await store.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(history.map(\.observedDay), ["2026-01-05", "2026-01-10", "2026-01-20", "2026-01-20"])
        XCTAssertEqual(history.last?.supersedesID, second.id)
        XCTAssertEqual(history.last?.numericValue, "6")

        let fresh = try await store.addKeyResult(goalID: goal.id, title: "尚未开始", kind: .numeric, unit: nil,
                                                 startValue: "3.5", targetValue: "10")
        let freshCurrent = try await store.currentValue(keyResultID: fresh.id)
        XCTAssertEqual(freshCurrent.numericValue, "3.5")
        let status = try await store.addKeyResult(goalID: goal.id, title: "完成体检", kind: .status)
        let statusCurrent = try await store.currentValue(keyResultID: status.id)
        XCTAssertEqual(statusCurrent.statusValue, .open)
    }

    func testProgressNeedsPeriodAndEvidenceIsIdempotent() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "春季跑步安排")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-01-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "跑量", kind: .numeric, unit: "公里",
                                                     startValue: "0", targetValue: "30")
        for day in ["2025-12-31", "2026-02-01"] {
            do {
                _ = try await store.recordProgress(keyResultID: keyResult.id, observedDay: day, numericValue: "1")
                XCTFail("周期外观测不应写入")
            } catch {
                XCTAssertEqual((error as? VoiceOSError)?.message, "观测日不在目标周期内")
            }
        }

        let periodless = try await addGoal(store, title: "没有周期的计划")
        let periodlessKeyResult = try await store.addKeyResult(goalID: periodless.id, title: "跑量", kind: .numeric, unit: "公里",
                                                               startValue: "0", targetValue: "30")
        do {
            _ = try await store.recordProgress(keyResultID: periodlessKeyResult.id, observedDay: "2026-01-10", numericValue: "1")
            XCTFail("无周期目标不应接受进展")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "观测日不在目标周期内")
        }

        let anchor = MaterialNote.Anchor(quote: "这周跑了五次", sourceID: "source-1", transcriptVersionID: "version-1", spanID: "span-1")
        let recorded = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-20", numericValue: "2",
                                                      origin: .noteSuggestion, source: anchor, evidenceKey: "evidence-1")
        let duplicate = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-21", numericValue: "9",
                                                       origin: .noteSuggestion, source: anchor, evidenceKey: "evidence-1")
        XCTAssertEqual(duplicate.id, recorded.id)
        let history = try await store.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.source, anchor)
        let current = try await store.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "2")
        XCTAssertEqual(current.observedDay, "2026-01-20")
    }
}