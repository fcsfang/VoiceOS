import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class PackageRoundTripChecks: XCTestCase {
    private static let newTables = ["action_clarifications", "action_focus", "source_reading_states", "claim_notes", "topic_claim_confirmations", "source_capture_metadata", "source_attachments", "action_subtasks", "action_estimates", "source_chapters", "capture_templates"]
    private static let optionalTables = ["action_recurrence", "source_entities"]
    private static let addedIn50Tables = ["task_initiations"]
    private static let addedIn51Tables = ["panorama_attempts", "panorama_steps", "panorama_theme_replies", "panorama_themes", "panorama_theme_batches", "panorama_theme_appearances"]
    private static let addedIn52Tables = ["material_notes"]
    private static let addedIn53Tables = ["goal_periods", "key_results", "key_result_progress"]
    private static let addedIn55Tables = ["finance_positions"]
    private static let addedIn56Tables = ["note_reading_states"]
    private static let addedIn57Tables = ["finance_accounts", "finance_balance_observations"]
    private static let addedIn58Tables = ["finance_transaction_edits", "finance_transaction_pairs"]
    private static let addedIn59Tables = ["finance_reservations"]
    private static let addedIn60Tables = ["finance_recurring_events"]
    private static let addedIn61Tables = ["finance_investment_activities"]
    private static let addedIn62Tables = ["finance_goals", "finance_goal_accounts"]
    private static let addedIn54Tables = ["finance_transactions", "finance_month_settings", "finance_savings_suggestions"]
    private var base: URL!
    private var root: URL!
    private var input: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-package-round-trip-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
        input = base.appendingPathComponent("input")
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore(_ directory: URL? = nil) async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: directory ?? root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = input.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func makeFixture(_ store: VoiceOSStore) async throws -> (sourceID: String, claimID: String, actionID: String, attachment: SourceAttachment) {
        let text = "第一段观点。第二段说明。"
        let sourceID = try await store.recordUserExpression(text)
        let context = try await store.prepareLocalTranscriptContext(sourceIDs: [sourceID])
        let source = try XCTUnwrap(context.sources.first)
        let span = try XCTUnwrap(source.spans.first)
        let reference = ClaimReference(sourceID: source.sourceID, transcriptVersionID: source.transcriptVersionID, spanID: span.id)
        let claimIDs = try await store.importOrganizedClaims(context: context, proposals: [
            .init(statement: text, ownership: .userTentative, references: [reference], action: .init(title: "核对往返", kind: .task, quote: text))
        ], commandID: "package-round-trip-claims")
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let actionID = try XCTUnwrap(actions.first { $0.claimID == claimID }?.id)
        _ = try await store.addSubtask(actionID: actionID, title: "拆第一步")
        let second = try await store.addSubtask(actionID: actionID, title: "拆第二步")
        _ = try await store.setSubtaskDone(id: second.id, done: true)
        try await store.setActionEstimate(actionID: actionID, minutes: 30)
        try await store.replaceChapters(sourceID: sourceID, entries: [(title: "开场", startMS: 0), (title: "正题", startMS: 12000)])
        _ = try await store.saveCaptureTemplate(name: "会议模板", body: "要点：\n行动：")
        _ = try await store.saveClaimNote(claimID: claimID, body: "这里是旁注")
        try await store.attachCaptureMetadata(sourceID: sourceID, url: "https://example.com/source", context: "剪贴板历史")
        try await store.setSourceReadingState(sourceID: sourceID, state: .reading)
        _ = try await store.toggleActionFocus(actionID: actionID)
        _ = try await store.confirmTopicClaim(topicID: "topic-fixture", claimID: claimID)
        let db = await store.db
        try db.execute("INSERT INTO action_clarifications(action_id,decision,command_id,created_at) VALUES(?,'commit',?,?)", [actionID, "clarify:" + UUID().uuidString, "2026-11-14T00:00:00Z"])
        let attachment = try await store.attachSourceFile(sourceID: sourceID, fileURL: file("附件.png", Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])))
        return (sourceID, claimID, actionID, attachment)
    }

    private func insertTaskInitiation(_ store: VoiceOSStore, sourceID: String) async throws -> String {
        let sources = try await store.sources()
        let source = try XCTUnwrap(sources.first { $0.id == sourceID })
        let versionID = try XCTUnwrap(source.transcriptVersionID)
        let text = try XCTUnwrap(source.transcript)
        let db = await store.db
        let input = TaskInitiationInput(sourceID: sourceID, transcriptVersionID: versionID, text: text,
                                        answer: "", mode: .direct, preferredRoute: nil,
                                        recordedAt: "2026-11-15T00:00:00Z", timeZone: "Asia/Shanghai")
        let proposal = TaskInitiationProposal(isTaskInitiation: true, route: .guidedStart, title: "迁移往返启动包",
                                              objective: "验证任务启动记录随迁移包往返", firstAction: "打开终端",
                                              verification: "恢复后记录仍在")
        let id = UUID().uuidString
        try db.execute("""
        INSERT INTO task_initiations(id,command_id,source_id,transcript_version_id,state,route,input_json,proposal_json,created_at,updated_at)
        VALUES(?,?,?,?,?,?,?,?,?,?)
        """, [id, "package-round-trip-initiation", sourceID, versionID, "draft", "guided_start",
              String(decoding: try JSONEncoder().encode(input), as: UTF8.self),
              String(decoding: try JSONEncoder().encode(proposal), as: UTF8.self),
              "2026-11-15T00:00:00Z", "2026-11-15T00:00:00Z"])
        return id
    }

    func testPackageVersion49RoundTripPreservesNewTablesAndAttachments() async throws {
        let store = try await openStore()
        let fixture = try await makeFixture(store)
        let package = base.appendingPathComponent("package")
        try await store.exportPackage(to: package, includeMedia: true)
        try rewriteAsVersion49(package)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, 49)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, 49)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["sources"] as? Int, 1)
        for table in Self.newTables { XCTAssertNotNil(counts[table], table) }

        let restoredRoot = base.appendingPathComponent("restored")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let originalDB = await store.db
        let restoredDB = await restored.db
        for table in Self.newTables {
            XCTAssertEqual(try restoredDB.query("SELECT count(*) AS n FROM \(table)").first?["n"],
                           try originalDB.query("SELECT count(*) AS n FROM \(table)").first?["n"], table)
        }

        let subtasks = try await restored.subtasks(actionID: fixture.actionID)
        XCTAssertEqual(subtasks.map(\.title), ["拆第一步", "拆第二步"])
        XCTAssertEqual(subtasks.map(\.done), [false, true])
        let estimates = try await restored.actionEstimates()
        XCTAssertEqual(estimates[fixture.actionID], 30)
        let chapters = try await restored.chapters(sourceID: fixture.sourceID)
        XCTAssertEqual(chapters.map(\.title), ["开场", "正题"])
        XCTAssertEqual(chapters.map(\.startMS), [0, 12000])
        let templates = try await restored.captureTemplates()
        XCTAssertEqual(templates.first { $0.name == "会议模板" }?.body, "要点：\n行动：")
        let notes = try await restored.claimNotes()
        XCTAssertEqual(notes[fixture.claimID]?.body, "这里是旁注")
        let metadata = try await restored.captureMetadata()
        XCTAssertEqual(metadata[fixture.sourceID]?.url, "https://example.com/source")
        XCTAssertEqual(metadata[fixture.sourceID]?.context, "剪贴板历史")
        let states = try await restored.sourceReadingStates()
        XCTAssertEqual(states[fixture.sourceID], .reading)
        let focus = try await restored.focusedActionIDs()
        XCTAssertTrue(focus.contains(fixture.actionID))
        let clarifications = try await restored.actionClarifications()
        XCTAssertEqual(clarifications[fixture.actionID], "commit")
        let confirmations = try await restored.confirmedTopicClaimIDs(topicID: "topic-fixture")
        XCTAssertEqual(confirmations, [fixture.claimID])
        let attachment = try await restored.sourceAttachment(sourceID: fixture.sourceID)
        XCTAssertEqual(attachment?.relativePath, fixture.attachment.relativePath)
        XCTAssertEqual(attachment?.mime, "image/png")
        XCTAssertEqual(attachment?.bytes, fixture.attachment.bytes)
        let original = try Data(contentsOf: root.appendingPathComponent(fixture.attachment.relativePath))
        let copied = try Data(contentsOf: restoredRoot.appendingPathComponent(fixture.attachment.relativePath))
        XCTAssertEqual(copied, original)
    }

    func testPackageVersion51RoundTripPreservesTaskInitiations() async throws {
        let store = try await openStore()
        let fixture = try await makeFixture(store)
        let initiationID = try await insertTaskInitiation(store, sourceID: fixture.sourceID)
        let package = base.appendingPathComponent("package51")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["task_initiations"] as? Int, 1)

        let restoredRoot = base.appendingPathComponent("restored51")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let records = try await restored.taskInitiations()
        XCTAssertEqual(records.map(\.id), [initiationID])
        XCTAssertEqual(records.first?.state, "draft")
        XCTAssertEqual(records.first?.route, TaskInitiationRoute.guidedStart)
        XCTAssertEqual(records.first?.sourceID, fixture.sourceID)
        XCTAssertEqual(records.first?.proposal.title, "迁移往返启动包")
        XCTAssertEqual(records.first?.basisChanged, false)

        try rewriteAsVersion50(package)
        let olderRoot = base.appendingPathComponent("restored50")
        try await VoiceOSStore.restorePackage(from: package, to: olderRoot, inspector: NativeMediaInspector())
        let older = try await openStore(olderRoot)
        let olderDB = await older.db
        for table in Self.addedIn51Tables { XCTAssertEqual(try olderDB.query("SELECT count(*) AS n FROM \(table)").first?["n"], "0", table) }
        let olderRecords = try await older.taskInitiations()
        XCTAssertEqual(olderRecords.map(\.id), [initiationID])

        try rewriteAsVersion49(package)
        let oldestRoot = base.appendingPathComponent("restored49")
        try await VoiceOSStore.restorePackage(from: package, to: oldestRoot, inspector: NativeMediaInspector())
        let oldest = try await openStore(oldestRoot)
        let oldestRecords = try await oldest.taskInitiations()
        XCTAssertTrue(oldestRecords.isEmpty)
        let oldestDB = await oldest.db
        XCTAssertEqual(try oldestDB.query("SELECT count(*) AS n FROM task_initiations").first?["n"], "0")
    }

    func testVersion48PackageStillRestoresAndLeavesNewTablesEmpty() async throws {
        let store = try await openStore()
        let fixture = try await makeFixture(store)
        let package = base.appendingPathComponent("package48")
        try await store.exportPackage(to: package, includeMedia: true)
        try rewriteAsVersion48(package, attachment: fixture.attachment)

        let restoredRoot = base.appendingPathComponent("restored48")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let db = await restored.db
        for table in Self.newTables {
            XCTAssertEqual(try db.query("SELECT count(*) AS n FROM \(table)").first?["n"], "0", table)
        }
        let sources = try await restored.sources()
        XCTAssertEqual(sources.count, 1)
        let attachment = try await restored.sourceAttachment(sourceID: fixture.sourceID)
        XCTAssertNil(attachment)
    }

    func testReplacingAttachmentDeletesOldFile() async throws {
        let store = try await openStore()
        let sourceID = try await store.recordCapturedText("替换附件正文", title: "替换来源", ownership: .external)
        let first = try await store.attachSourceFile(sourceID: sourceID, fileURL: file("旧.png", Data(repeating: 1, count: 12)))
        let second = try await store.attachSourceFile(sourceID: sourceID, fileURL: file("新.jpg", Data(repeating: 2, count: 20)))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(first.relativePath).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent(second.relativePath).path))
        let stored = try await store.sourceAttachment(sourceID: sourceID)
        XCTAssertEqual(stored?.relativePath, second.relativePath)
        XCTAssertEqual(stored?.mime, "image/jpeg")
    }

    func testOversizedAttachmentIsRejectedOnWriteAndRead() async throws {
        let store = try await openStore()
        let sourceID = try await store.recordCapturedText("附件上限正文", title: "上限来源", ownership: .external)
        let big = input.appendingPathComponent("big.png")
        _ = FileManager.default.createFile(atPath: big.path, contents: nil)
        let handle = try FileHandle(forWritingTo: big)
        try handle.truncate(atOffset: UInt64(SourceAttachment.byteLimit + 1))
        try handle.close()
        do {
            _ = try await store.attachSourceFile(sourceID: sourceID, fileURL: big)
            XCTFail("超过 200MB 的附件必须被拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "附件过大")
        }
        let db = await store.db
        try db.execute("INSERT INTO source_attachments(source_id,relative_path,mime,bytes,created_at) VALUES(?,'assets/missing.png','image/png',?,?)", [sourceID, String(SourceAttachment.byteLimit + 1), "2026-11-14T00:00:00Z"])
        do {
            _ = try await store.sourceAttachment(sourceID: sourceID)
            XCTFail("超过 200MB 的附件记录不能读取")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "附件过大")
        }
    }

    private func rewriteAsVersion48(_ package: URL, attachment: SourceAttachment) throws {
        try rewriteManifest(package, version: 48, dropping: Self.newTables + Self.optionalTables + Self.addedIn50Tables + Self.addedIn51Tables + Self.addedIn52Tables + Self.addedIn53Tables + Self.addedIn54Tables + Self.addedIn55Tables + Self.addedIn56Tables + Self.addedIn57Tables + Self.addedIn58Tables + Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [attachment.relativePath])
    }

    private func rewriteAsVersion49(_ package: URL) throws {
        try rewriteManifest(package, version: 49, dropping: Self.addedIn50Tables + Self.addedIn51Tables + Self.addedIn52Tables + Self.addedIn53Tables + Self.addedIn54Tables + Self.addedIn55Tables + Self.addedIn56Tables + Self.addedIn57Tables + Self.addedIn58Tables + Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
    }

    private func rewriteAsVersion50(_ package: URL) throws {
        try rewriteManifest(package, version: 50, dropping: Self.addedIn51Tables + Self.addedIn52Tables + Self.addedIn53Tables + Self.addedIn54Tables + Self.addedIn55Tables + Self.addedIn56Tables + Self.addedIn57Tables + Self.addedIn58Tables + Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
    }

    private func rewriteManifest(_ package: URL, version: Int, dropping tables: [String], removing paths: [String]) throws {
        let manifestURL = package.appendingPathComponent("manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any],
              var counts = manifest["counts"] as? [String: Any],
              var files = manifest["files"] as? [[String: Any]] else { XCTFail("迁移清单格式错误"); return }
        for table in tables {
            counts.removeValue(forKey: table)
            try? FileManager.default.removeItem(at: package.appendingPathComponent("\(table).jsonl"))
        }
        files.removeAll { entry in
            guard let path = entry["path"] as? String else { return false }
            return tables.contains(String(path.dropLast(6))) || paths.contains(path)
        }
        for path in paths { try? FileManager.default.removeItem(at: package.appendingPathComponent(path)) }
        manifest["version"] = version
        manifest["databaseSchema"] = version
        manifest["counts"] = counts
        manifest["files"] = files
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestURL)
    }

    func testRestoreFreezesQueuedAssistantExecution() async throws {
        let store = try await openStore()
        let fixture = try await makeFixture(store)
        let actions = try await store.actions()
        let action = try XCTUnwrap(actions.first { $0.id == fixture.actionID })
        let execution = try await store.enqueueAssistantExecution(actionID: fixture.actionID, expectedVersion: action.version)
        XCTAssertEqual(execution.state, "queued")
        let package = base.appendingPathComponent("package-queued-execution")
        try await store.exportPackage(to: package, includeMedia: true)

        let restoredRoot = base.appendingPathComponent("restored-queued-execution")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let restoredDB = await restored.db
        let row = try XCTUnwrap(restoredDB.query("SELECT state,error FROM assistant_executions WHERE id=?", [execution.id]).first)
        XCTAssertEqual(row["state"], "failed")
        XCTAssertEqual(row["error"], "迁移前委托尚未完成，可手动重试")
        XCTAssertEqual(try restoredDB.query("SELECT count(*) AS n FROM assistant_executions WHERE state IN ('queued','running')").first?["n"], "0")
    }

    func testRestoreRejectsNewerPackageVersionWithDedicatedMessage() async throws {
        let store = try await openStore()
        _ = try await makeFixture(store)
        let package = base.appendingPathComponent("package-newer")
        try await store.exportPackage(to: package, includeMedia: true)
        let newerVersion = PackageLayout.currentVersion + 1
        try rewriteManifest(package, version: newerVersion, dropping: [], removing: [])
        let message = "此迁移包由更新版本的 VoiceOS 创建（包版本 \(newerVersion)），请升级后再恢复"

        do {
            _ = try VoiceOSStore.packageSummary(at: package)
            XCTFail("更新版本的迁移包必须在预览时被拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, message)
        }
        let restoredRoot = base.appendingPathComponent("restored-newer")
        do {
            try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
            XCTFail("更新版本的迁移包必须拒绝恢复")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, message)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: restoredRoot.path))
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
        ], commandID: "package-round-trip-goal-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let goal = try XCTUnwrap(actions.first { $0.claimID == claimID })
        if goal.nature != ActionNature.goal.rawValue {
            _ = try await store.setActionNature(id: goal.id, expectedVersion: goal.version, nature: .goal,
                                                commandID: "package-round-trip-goal-nature-" + goal.id)
        }
        return goal
    }

    func testPackageVersion54RoundTripPreservesGoalRecords() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "季度储蓄计划")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "10000")
        let first = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-10",
                                                   numericValue: "3.50", evidenceKey: " package-evidence-1 ")
        let corrected = try await store.correctProgress(progressID: first.id, newNumericValue: "4")
        let package = base.appendingPathComponent("package54")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["goal_periods"] as? Int, 1)
        XCTAssertEqual(counts["key_results"] as? Int, 1)
        XCTAssertEqual(counts["key_result_progress"] as? Int, 2)

        let restoredRoot = base.appendingPathComponent("restored54")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        try await assertGoalRecords(restored, goal: goal, keyResult: keyResult, first: first, corrected: corrected)

        let againRoot = base.appendingPathComponent("restored54-again")
        try await VoiceOSStore.restorePackage(from: package, to: againRoot, inspector: NativeMediaInspector())
        let restoredAgain = try await openStore(againRoot)
        try await assertGoalRecords(restoredAgain, goal: goal, keyResult: keyResult, first: first, corrected: corrected)
    }

    private func assertGoalRecords(_ restored: VoiceOSStore, goal: ActionRecord, keyResult: KeyResult,
                                   first: KeyResultProgress, corrected: KeyResultProgress) async throws {
        let storedPeriod = try await restored.goalPeriod(goalID: goal.id)
        let period = try XCTUnwrap(storedPeriod)
        XCTAssertEqual(period.startDay, "2026-01-01")
        XCTAssertEqual(period.endDay, "2026-12-31")

        let storedResults = try await restored.keyResults(goalID: goal.id)
        XCTAssertEqual(storedResults.map(\.id), [keyResult.id])
        let result = try XCTUnwrap(storedResults.first)
        XCTAssertEqual(result.goalID, goal.id)
        XCTAssertEqual(result.title, "存下的钱")
        XCTAssertEqual(result.kind, .numeric)
        XCTAssertEqual(result.unit, "元")
        XCTAssertEqual(result.startValue, "0")
        XCTAssertEqual(result.targetValue, "10000")
        XCTAssertEqual(result.position, 1)

        let history = try await restored.progressHistory(keyResultID: keyResult.id)
        XCTAssertEqual(history.count, 2)
        let byID = Dictionary(uniqueKeysWithValues: history.map { ($0.id, $0) })
        let storedFirst = try XCTUnwrap(byID[first.id])
        XCTAssertEqual(storedFirst.observedDay, "2026-01-10")
        XCTAssertEqual(storedFirst.numericValue, "3.5")
        XCTAssertEqual(storedFirst.evidenceKey, "package-evidence-1")
        let storedCorrected = try XCTUnwrap(byID[corrected.id])
        XCTAssertEqual(storedCorrected.numericValue, "4")
        XCTAssertEqual(storedCorrected.supersedesID, first.id)
        XCTAssertNil(storedCorrected.evidenceKey)

        let current = try await restored.currentValue(keyResultID: keyResult.id)
        XCTAssertEqual(current.numericValue, "4")
        XCTAssertEqual(current.progressID, corrected.id)

        let db = await restored.db
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM goal_periods").first?["n"], "1")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM key_results").first?["n"], "1")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM key_result_progress").first?["n"], "2")
    }

    private func importFinanceFixture(_ store: VoiceOSStore) async throws {
        let csv = """
        transaction_id,date,kind,amount,category
        t001,2026-11-02,income,8000.00,工资
        t002,2026-11-03,expense,-1200.00,房租
        t003,2026-11-05,expense,-300.00,餐饮
        t004,2026-11-06,transfer,-500.00,账户转账
        t005,2026-12-01,expense,-200.00,餐饮
        """
        let imported = try await store.importFinanceCSV(csv)
        XCTAssertEqual(imported.insertedCount, 5)
        try await store.setFinanceMonthSettings(month: "2026-11", budgetCents: 500_000, savingsGoalCents: 1_000_000)
        try await store.setFinanceMonthSettings(month: "2026-12", budgetCents: 300_000, savingsGoalCents: nil)
    }

    func testPackageRoundTripPreservesFinanceAndGoalRecords() async throws {
        let store = try await openStore()
        let goal = try await addGoal(store, title: "季度储蓄计划")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2026-01-01", endDay: "2026-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "10000")
        let first = try await store.recordProgress(keyResultID: keyResult.id, observedDay: "2026-01-10",
                                                   numericValue: "3.50", evidenceKey: " package-evidence-1 ")
        let corrected = try await store.correctProgress(progressID: first.id, newNumericValue: "4")
        try await importFinanceFixture(store)
        let suggestion = try await store.suggestFinanceSavings(month: "2026-11", keyResultID: keyResult.id)
        XCTAssertEqual(suggestion.amountCents, 650_000)
        XCTAssertEqual(suggestion.state, .pending)
        XCTAssertNil(suggestion.correctsProgressID)
        try await store.saveFinancePosition(name: "储蓄账户", kind: .cash, amountCents: 43_000, day: "2026-11-30")
        let positions = try await store.financePositions()
        let package = base.appendingPathComponent("package54-finance")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["finance_transactions"] as? Int, 5)
        XCTAssertEqual(counts["finance_month_settings"] as? Int, 2)
        XCTAssertEqual(counts["finance_savings_suggestions"] as? Int, 1)
        XCTAssertEqual(counts["finance_positions"] as? Int, 1)

        let restoredRoot = base.appendingPathComponent("restored54-finance")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        try await assertFinanceRecords(restored, suggestion: suggestion, keyResultID: keyResult.id)
        let restoredPositions = try await restored.financePositions()
        XCTAssertEqual(restoredPositions, positions)
        try await assertGoalRecords(restored, goal: goal, keyResult: keyResult, first: first, corrected: corrected)

        let againRoot = base.appendingPathComponent("restored54-finance-again")
        try await VoiceOSStore.restorePackage(from: package, to: againRoot, inspector: NativeMediaInspector())
        let restoredAgain = try await openStore(againRoot)
        try await assertFinanceRecords(restoredAgain, suggestion: suggestion, keyResultID: keyResult.id)
        try await assertGoalRecords(restoredAgain, goal: goal, keyResult: keyResult, first: first, corrected: corrected)
    }

    func testPackageVersion57RoundTripPreservesFinanceAccountsAndObservations() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash, currency: "CNY")
        let november = try XCTUnwrap(TimestampFormatting.parse("2026-11-30T12:00:00Z"))
        let december = try XCTUnwrap(TimestampFormatting.parse("2026-12-01T12:00:00Z"))
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30",
                                                        amountCents: 1_000_000, recordedAt: november)
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-12-01",
                                                        amountCents: 1_300_000, recordedAt: december)
        let card = try await store.createFinanceAccount(name: "花呗", kind: .liability)
        try await store.recordFinanceBalanceObservation(accountID: card.id, day: "2026-11-30",
                                                        amountCents: 480_000, recordedAt: november)
        try await store.archiveFinanceAccount(id: card.id)

        let package = base.appendingPathComponent("package57-finance")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["finance_accounts"] as? Int, 2)
        XCTAssertEqual(counts["finance_balance_observations"] as? Int, 3)

        let restoredRoot = base.appendingPathComponent("restored57-finance")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let originalAccounts = try await store.financeAccounts()
        let restoredAccounts = try await restored.financeAccounts()
        XCTAssertEqual(restoredAccounts, originalAccounts)
        let originalCashHistory = try await store.financeBalanceObservations(accountID: cash.id)
        let restoredCashHistory = try await restored.financeBalanceObservations(accountID: cash.id)
        XCTAssertEqual(restoredCashHistory, originalCashHistory)
        let restoredCardHistory = try await restored.financeBalanceObservations(accountID: card.id)
        XCTAssertEqual(restoredCardHistory.count, 1)
        XCTAssertEqual(restoredCardHistory.first?.amountCents, 480_000)

        // 旧版本包不携带新表；恢复后账户与观测为空，库仍迁移到当前版本。
        try rewriteManifest(package, version: 55, dropping: Self.addedIn56Tables + Self.addedIn57Tables + Self.addedIn58Tables + Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
        let olderRoot = base.appendingPathComponent("restored55-finance")
        try await VoiceOSStore.restorePackage(from: package, to: olderRoot, inspector: NativeMediaInspector())
        let older = try await openStore(olderRoot)
        let olderDB = await older.db
        XCTAssertEqual(try olderDB.query("SELECT count(*) AS n FROM finance_accounts").first?["n"], "0")
        XCTAssertEqual(try olderDB.query("SELECT count(*) AS n FROM finance_balance_observations").first?["n"], "0")
        XCTAssertEqual(try olderDB.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
    }

    func testPackageRoundTripPreservesFinanceReservations() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        let november = try XCTUnwrap(TimestampFormatting.parse("2026-11-30T12:00:00Z"))
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30",
                                                        amountCents: 1_000_000, recordedAt: november)
        let bill = try await store.createFinanceReservation(kind: .bill, amountCents: 250_000,
                                                            coverage: FinanceCoveragePeriod(startDay: "2026-12-05"),
                                                            source: .bill, boundBillID: "bill-1")
        let fund = try await store.createFinanceReservation(kind: .emergencyFund, amountCents: 300_000,
                                                            coverage: FinanceCoveragePeriod(startDay: "2026-12-01",
                                                                                            endDay: "2027-06-30"),
                                                            source: .manual)
        let package = base.appendingPathComponent("package-finance-reservations")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["finance_reservations"] as? Int, 2)

        let restoredRoot = base.appendingPathComponent("restored-finance-reservations")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let restoredReservations = try await restored.financeReservations()
        XCTAssertEqual(restoredReservations.count, 2)
        let restoredBill = try XCTUnwrap(restoredReservations.first { $0.id == bill.id })
        let restoredFund = try XCTUnwrap(restoredReservations.first { $0.id == fund.id })
        XCTAssertEqual(restoredBill, bill)
        XCTAssertEqual(restoredFund, fund)
        let restoredAccounts = try await restored.financeAccounts()
        let originalAccounts = try await store.financeAccounts()
        XCTAssertEqual(restoredAccounts, originalAccounts)

        // 旧版本包不得携带新表文件。
        try rewriteManifest(package, version: 58, dropping: Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
        let guardedRoot = base.appendingPathComponent("restored-guarded-reservations")
        do {
            try await VoiceOSStore.restorePackage(from: package, to: guardedRoot, inspector: NativeMediaInspector())
            XCTFail("旧版本包携带资金预留时必须拒绝恢复")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "旧迁移格式不能携带资金预留记录")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: guardedRoot.path))

        // 旧版本包不携带新表；恢复后预留为空，库仍迁移到当前版本。
        try rewriteManifest(package, version: 58, dropping: Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
        let olderRoot = base.appendingPathComponent("restored58-finance-reservations")
        try await VoiceOSStore.restorePackage(from: package, to: olderRoot, inspector: NativeMediaInspector())
        let older = try await openStore(olderRoot)
        let olderReservations = try await older.financeReservations()
        XCTAssertTrue(olderReservations.isEmpty)
        let olderDB = await older.db
        XCTAssertEqual(try olderDB.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
    }

    private func assertFinanceRecords(_ restored: VoiceOSStore, suggestion: FinanceSavingsSuggestion, keyResultID: String) async throws {
        let november = try await restored.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(november, [
            FinanceTransaction(transactionID: "t001", day: "2026-11-02", kind: .income, amountCents: 800_000, category: "工资"),
            FinanceTransaction(transactionID: "t002", day: "2026-11-03", kind: .expense, amountCents: -120_000, category: "房租"),
            FinanceTransaction(transactionID: "t003", day: "2026-11-05", kind: .expense, amountCents: -30_000, category: "餐饮"),
            FinanceTransaction(transactionID: "t004", day: "2026-11-06", kind: .transfer, amountCents: -50_000, category: "账户转账")
        ])
        let december = try await restored.financeTransactions(inMonth: "2026-12")
        XCTAssertEqual(december, [
            FinanceTransaction(transactionID: "t005", day: "2026-12-01", kind: .expense, amountCents: -20_000, category: "餐饮")
        ])
        let totals = try await restored.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totals.incomeCents, 800_000)
        XCTAssertEqual(totals.expenseCents, -150_000)

        let novemberSettingsRow = try await restored.financeMonthSettings(month: "2026-11")
        let novemberSettings = try XCTUnwrap(novemberSettingsRow)
        XCTAssertEqual(novemberSettings.budgetCents, 500_000)
        XCTAssertEqual(novemberSettings.savingsGoalCents, 1_000_000)
        let decemberSettingsRow = try await restored.financeMonthSettings(month: "2026-12")
        let decemberSettings = try XCTUnwrap(decemberSettingsRow)
        XCTAssertEqual(decemberSettings.budgetCents, 300_000)
        XCTAssertNil(decemberSettings.savingsGoalCents)

        let db = await restored.db
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_transactions").first?["n"], "5")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM (SELECT transaction_id FROM finance_transactions GROUP BY transaction_id HAVING count(*)>1)").first?["n"], "0")
        let rows = try db.query("SELECT transaction_id,amount_cents,typeof(id) AS id_type,typeof(amount_cents) AS amount_type FROM finance_transactions ORDER BY transaction_id")
        XCTAssertEqual(rows.map { $0["transaction_id"] }, ["t001", "t002", "t003", "t004", "t005"])
        XCTAssertEqual(rows.map { $0["amount_cents"] }, ["800000", "-120000", "-30000", "-50000", "-20000"])
        XCTAssertEqual(Set(rows.compactMap { $0["id_type"] }), ["integer"])
        XCTAssertEqual(Set(rows.compactMap { $0["amount_type"] }), ["integer"])
        let settings = try db.query("SELECT month,budget_cents,savings_goal_cents,typeof(savings_goal_cents) AS savings_type FROM finance_month_settings ORDER BY month")
        XCTAssertEqual(settings.map { $0["month"] }, ["2026-11", "2026-12"])
        XCTAssertEqual(settings.map { $0["budget_cents"] }, ["500000", "300000"])
        XCTAssertEqual(settings[0]["savings_goal_cents"], "1000000")
        XCTAssertNil(settings[1]["savings_goal_cents"])
        XCTAssertEqual(settings.map { $0["savings_type"] ?? "" }, ["integer", "null"])

        let storedSuggestionValue = try await restored.financeSavingsSuggestion(month: "2026-11", keyResultID: keyResultID)
        let storedSuggestion = try XCTUnwrap(storedSuggestionValue)
        XCTAssertEqual(storedSuggestion.id, suggestion.id)
        XCTAssertEqual(storedSuggestion.month, "2026-11")
        XCTAssertEqual(storedSuggestion.keyResultID, keyResultID)
        XCTAssertEqual(storedSuggestion.amountCents, 650_000)
        XCTAssertEqual(storedSuggestion.state, .pending)
        XCTAssertNil(storedSuggestion.correctsProgressID)

        let savingsRows = try db.query("SELECT id,month,key_result_id,amount_cents,state,corrects_progress_id,typeof(id) AS id_type,typeof(amount_cents) AS amount_type FROM finance_savings_suggestions")
        XCTAssertEqual(savingsRows.count, 1)
        let savingsRow = try XCTUnwrap(savingsRows.first)
        XCTAssertNotNil(UUID(uuidString: savingsRow["id"] ?? ""))
        XCTAssertEqual(savingsRow["id_type"], "text")
        XCTAssertEqual(savingsRow["month"], "2026-11")
        XCTAssertEqual(savingsRow["key_result_id"], keyResultID)
        XCTAssertEqual(savingsRow["amount_cents"], "650000")
        XCTAssertEqual(savingsRow["amount_type"], "integer")
        XCTAssertEqual(savingsRow["state"], "pending")
        XCTAssertNil(savingsRow["corrects_progress_id"])
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM (SELECT month,key_result_id FROM finance_savings_suggestions GROUP BY month,key_result_id HAVING count(*)>1)").first?["n"], "0")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_savings_suggestions s LEFT JOIN key_results k ON k.id=s.key_result_id WHERE k.id IS NULL").first?["n"], "0")
        XCTAssertTrue(try db.query("PRAGMA foreign_key_check").isEmpty)
    }

    private func importAlipayExpense(store: VoiceOSStore, day: String, cents: String,
                                     order: String, category: String = "餐饮") async throws {
        let csv = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号,商品说明
        \(day) 12:00:00,\(category),支出,\(cents),交易成功,\(order),午餐
        """
        _ = try await store.importFinanceCSV(csv)
    }

    func testPackageVersion58RoundTripPreservesPairAndCorrectionRecords() async throws {
        let store = try await openStore()
        try await importAlipayExpense(store: store, day: "2026-11-12", cents: "70.00", order: "pair-a")
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号,商品
        2026-11-13 12:00:00,商户消费,支出,70.00,支付成功,pair-b,午餐
        """
        _ = try await store.importFinanceCSV(wechat)
        let pairList = try await store.financeTransactionPairs()
        let pair = try XCTUnwrap(pairList.first)
        XCTAssertEqual(pair.kind, .samePurchase)
        XCTAssertEqual(pair.status, .suggested)
        let edit = try await store.setFinanceTransactionCategory(transactionID: "alipay:pair-a", category: "外卖")
        XCTAssertNotNil(edit)

        let package = base.appendingPathComponent("package58-finance")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["finance_transaction_pairs"] as? Int, 1)
        XCTAssertEqual(counts["finance_transaction_edits"] as? Int, 1)

        let restoredRoot = base.appendingPathComponent("restored58-finance")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let restoredPairs = try await restored.financeTransactionPairs()
        XCTAssertEqual(restoredPairs, [pair])
        let edits = try await restored.financeTransactionEdits(transactionID: "alipay:pair-a")
        XCTAssertEqual(edits.map(\.field), [.category])
        XCTAssertEqual(edits.first?.oldValue, "餐饮")
        XCTAssertEqual(edits.first?.newValue, "外卖")
        let records = try await restored.financeTransactionRecords(inMonth: "2026-11")
        let alipayRecord = try XCTUnwrap(records.first { $0.transaction.transactionID == "alipay:pair-a" })
        XCTAssertEqual(alipayRecord.channel, .alipay)
        XCTAssertEqual(alipayRecord.pair?.status, .suggested)
        let wechatRecord = try XCTUnwrap(records.first { $0.transaction.transactionID == "wechat:pair-b" })
        XCTAssertEqual(wechatRecord.channel, .wechat)
        XCTAssertEqual(wechatRecord.pair?.counterpartTransactionID, "alipay:pair-a")
    }

    func testVersion57PackageRejectsCorrectionRecordsAndRestoresThemEmpty() async throws {
        let store = try await openStore()
        try await importAlipayExpense(store: store, day: "2026-11-12", cents: "70.00", order: "guard-a")
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号,商品
        2026-11-13 12:00:00,商户消费,支出,70.00,支付成功,guard-b,午餐
        """
        _ = try await store.importFinanceCSV(wechat)
        _ = try await store.setFinanceTransactionCategory(transactionID: "alipay:guard-a", category: "外卖")
        let package = base.appendingPathComponent("package57-with-corrections")
        try await store.exportPackage(to: package, includeMedia: true)

        try rewriteManifest(package, version: 57, dropping: [], removing: [])
        let rejectedRoot = base.appendingPathComponent("restored57-rejected")
        do {
            try await VoiceOSStore.restorePackage(from: package, to: rejectedRoot, inspector: NativeMediaInspector())
            XCTFail("旧版本包不能携带纠错与配对记录")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "旧迁移格式不能携带纠错与配对记录")
        }

        try rewriteManifest(package, version: 57, dropping: Self.addedIn58Tables + Self.addedIn59Tables + Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
        let restoredRoot = base.appendingPathComponent("restored57-finance-empty")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let db = await restored.db
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_transaction_pairs").first?["n"], "0")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_transaction_edits").first?["n"], "0")
        XCTAssertEqual(try db.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
    }

    private func insertPhase2FinanceFixture(_ store: VoiceOSStore, accountID: String) async throws
        -> (event: String, openEvent: String, activity: String, sellActivity: String, goal: String) {
        let db = await store.db
        let event = UUID().uuidString
        let openEvent = UUID().uuidString
        try db.execute("""
        INSERT INTO finance_recurring_events(id,name,kind,direction,amount_cents,currency,day_of_month,start_day,end_day,status,account_id,bound_bill_id,source)
        VALUES(?,'房租','rent','expense',320000,'CNY',22,'2026-12-01','2027-11-30','active',?,?,'manual')
        """, [event, accountID, "bill-22"])
        try db.execute("""
        INSERT INTO finance_recurring_events(id,name,kind,direction,amount_cents,currency,day_of_month,start_day,status,source)
        VALUES(?,'订阅','subscription','expense',2900,'CNY',5,'2026-12-01','paused','plan')
        """, [openEvent])
        let activity = UUID().uuidString
        try db.execute("""
        INSERT INTO finance_investment_activities(id,account_id,kind,amount_cents,currency,day,note,source)
        VALUES(?,?,'externalIn',1000000,'CNY','2026-11-01','','manual')
        """, [activity, accountID])
        let sellActivity = UUID().uuidString
        try db.execute("""
        INSERT INTO finance_investment_activities(id,account_id,kind,amount_cents,currency,day,cost_basis_cents,note,source)
        VALUES(?,?,'sell',120000,'CNY','2026-11-20',100000,'部分卖出','import')
        """, [sellActivity, accountID])
        let goal = UUID().uuidString
        try db.execute("""
        INSERT INTO finance_goals(id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status)
        VALUES(?,'2036 基础生活',2036,400000,300,'active')
        """, [goal])
        try db.execute("INSERT INTO finance_goal_accounts(id,goal_id,account_id) VALUES(?,?,?)", [UUID().uuidString, goal, accountID])
        return (event, openEvent, activity, sellActivity, goal)
    }

    func testPackageRoundTripPreservesPhase2FinanceRecords() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "投资账户", kind: .investment)
        let fixture = try await insertPhase2FinanceFixture(store, accountID: account.id)
        let report = FinanceChannelStatement(month: "2025-02", channel: "微信", incomeCents: nil,
            expenseCents: 2400, transferOutCents: 300, source: "测试月报", note: nil)
        try await store.saveFinanceChannelStatements([report])
        let package = base.appendingPathComponent("package-phase2-finance")
        try await store.exportPackage(to: package, includeMedia: true)
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: package.appendingPathComponent("manifest.json"))) as? [String: Any]
        XCTAssertEqual(manifest?["version"] as? Int, PackageLayout.currentVersion)
        XCTAssertEqual(manifest?["databaseSchema"] as? Int, PackageLayout.currentVersion)
        let counts = try XCTUnwrap(manifest?["counts"] as? [String: Any])
        XCTAssertEqual(counts["finance_recurring_events"] as? Int, 2)
        XCTAssertEqual(counts["finance_investment_activities"] as? Int, 2)
        XCTAssertEqual(counts["finance_goals"] as? Int, 1)
        XCTAssertEqual(counts["finance_goal_accounts"] as? Int, 1)

        let restoredRoot = base.appendingPathComponent("restored-phase2-finance")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let reports = try await restored.financeChannelStatements()
        XCTAssertEqual(reports, [report])
        let db = await restored.db
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_recurring_events").first?["n"], "2")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_investment_activities").first?["n"], "2")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_goals").first?["n"], "1")
        XCTAssertEqual(try db.query("SELECT count(*) AS n FROM finance_goal_accounts").first?["n"], "1")

        let fullEvent = try XCTUnwrap(try db.query("SELECT * FROM finance_recurring_events WHERE id=?", [fixture.event]).first)
        XCTAssertEqual(fullEvent["name"], "房租")
        XCTAssertEqual(fullEvent["kind"], "rent")
        XCTAssertEqual(fullEvent["direction"], "expense")
        XCTAssertEqual(fullEvent["amount_cents"], "320000")
        XCTAssertEqual(fullEvent["day_of_month"], "22")
        XCTAssertEqual(fullEvent["start_day"], "2026-12-01")
        XCTAssertEqual(fullEvent["end_day"], "2027-11-30")
        XCTAssertEqual(fullEvent["status"], "active")
        XCTAssertEqual(fullEvent["account_id"], account.id)
        XCTAssertEqual(fullEvent["bound_bill_id"], "bill-22")
        XCTAssertEqual(fullEvent["source"], "manual")
        let openEvent = try XCTUnwrap(try db.query("SELECT * FROM finance_recurring_events WHERE id=?", [fixture.openEvent]).first)
        XCTAssertNil(openEvent["end_day"])
        XCTAssertNil(openEvent["account_id"])
        XCTAssertNil(openEvent["bound_bill_id"])
        XCTAssertEqual(openEvent["status"], "paused")
        XCTAssertEqual(openEvent["source"], "plan")
        let pendingCost = try XCTUnwrap(try db.query("SELECT cost_basis_cents FROM finance_investment_activities WHERE id=?", [fixture.activity]).first)
        XCTAssertNil(pendingCost["cost_basis_cents"])
        let knownCost = try XCTUnwrap(try db.query("SELECT kind,amount_cents,cost_basis_cents,note,source FROM finance_investment_activities WHERE id=?", [fixture.sellActivity]).first)
        XCTAssertEqual(knownCost["kind"], "sell")
        XCTAssertEqual(knownCost["amount_cents"], "120000")
        XCTAssertEqual(knownCost["cost_basis_cents"], "100000")
        XCTAssertEqual(knownCost["note"], "部分卖出")
        XCTAssertEqual(knownCost["source"], "import")
        let goal = try XCTUnwrap(try db.query("SELECT * FROM finance_goals WHERE id=?", [fixture.goal]).first)
        XCTAssertEqual(goal["name"], "2036 基础生活")
        XCTAssertEqual(goal["target_year"], "2036")
        XCTAssertEqual(goal["monthly_spend_cents"], "400000")
        XCTAssertEqual(goal["withdrawal_rate_bps"], "300")
        XCTAssertEqual(goal["status"], "active")
        XCTAssertEqual(try db.query("SELECT account_id FROM finance_goal_accounts WHERE goal_id=?", [fixture.goal]).first?["account_id"], account.id)
        XCTAssertEqual(try db.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
    }

    func testPackageRoundTripPreservesDefaultGoalIDs() async throws {
        let store = try await openStore()
        let goals = try await store.createDefaultFinanceGoals()
        XCTAssertEqual(goals.map(\.id), ["goal-2036-basic", "goal-2046-full"])
        let package = base.appendingPathComponent("package-default-goals")
        try await store.exportPackage(to: package, includeMedia: true)
        let restoredRoot = base.appendingPathComponent("restored-default-goals")
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try await openStore(restoredRoot)
        let restoredGoals = try await restored.financeGoals()
        XCTAssertEqual(restoredGoals.map(\.id), goals.map(\.id))
        XCTAssertEqual(restoredGoals.map(\.name), goals.map(\.name))
        XCTAssertEqual(restoredGoals.map(\.targetYear), goals.map(\.targetYear))
    }

    func testPhase2TablesRequireTheirPackageVersions() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "版本守卫账户", kind: .cash)
        _ = try await insertPhase2FinanceFixture(store, accountID: account.id)
        let package = base.appendingPathComponent("package-phase2-guards")
        try await store.exportPackage(to: package, includeMedia: true)

        try rewriteManifest(package, version: 59, dropping: [], removing: [])
        do {
            try await VoiceOSStore.restorePackage(from: package, to: base.appendingPathComponent("restored-phase2-v58"),
                                                  inspector: NativeMediaInspector())
            XCTFail("v58 迁移包不能携带周期款项记录")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "旧迁移格式不能携带周期款项记录")
        }

        try rewriteManifest(package, version: 60, dropping: Self.addedIn60Tables, removing: [])
        do {
            try await VoiceOSStore.restorePackage(from: package, to: base.appendingPathComponent("restored-phase2-v59"),
                                                  inspector: NativeMediaInspector())
            XCTFail("v59 迁移包不能携带投资活动记录")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "旧迁移格式不能携带投资活动记录")
        }

        try rewriteManifest(package, version: 61, dropping: Self.addedIn60Tables + Self.addedIn61Tables, removing: [])
        do {
            try await VoiceOSStore.restorePackage(from: package, to: base.appendingPathComponent("restored-phase2-v60"),
                                                  inspector: NativeMediaInspector())
            XCTFail("v60 迁移包不能携带财务目标记录")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "旧迁移格式不能携带财务目标记录")
        }

        try rewriteManifest(package, version: 59, dropping: Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"], removing: [])
        let olderRoot = base.appendingPathComponent("restored-phase2-v58-empty")
        try await VoiceOSStore.restorePackage(from: package, to: olderRoot, inspector: NativeMediaInspector())
        let older = try await openStore(olderRoot)
        let db = await older.db
        for table in Self.addedIn60Tables + Self.addedIn61Tables + Self.addedIn62Tables + ["finance_channel_statements", "note_reading_guides"] {
            XCTAssertEqual(try db.query("SELECT count(*) AS n FROM \(table)").first?["n"], "0", table)
        }
        XCTAssertEqual(try db.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
    }
}
