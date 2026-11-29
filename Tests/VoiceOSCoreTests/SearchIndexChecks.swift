import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

private struct ChangingCorpusRanker: LocalRetrievalPort {
    let change: @Sendable () async throws -> Void

    func rank(query: String, documents: [RetrievalDocument], semantic: Bool) async throws -> [RetrievalMatch] {
        let matches = documents.filter { $0.text.contains(query) }.map {
            RetrievalMatch(documentID: $0.id, score: 1, method: "exact")
        }
        try await change()
        return matches
    }
}

final class SearchIndexChecks: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-search-" + UUID().uuidString)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func now() -> String { ISO8601DateFormatter().string(from: Date()) }

    private func insertSource(_ db: Database, name: String, transcript: String? = nil,
                              kind: String = "external_text", localOnly: Bool = true,
                              state: String = "saved",
                              createdAt: String = "2026-11-14T00:00:00Z") throws -> String {
        let id = UUID().uuidString
        try db.execute("""
        INSERT INTO sources(id,command_id,input_fingerprint,asset_id,version_id,name,kind,speaker,origin,state,created_at,timezone,expected_bytes,expected_hash,relative_path,local_only)
        VALUES(?,?,?,?,?,?,?,'unknown','external',?,?,?, '0','0',?,?)
        """, [id, "source:" + id, "fixture:" + id, "asset:" + id, "version:" + id, name, kind,
              state, createdAt, TimeZone.current.identifier, "assets/" + id, localOnly ? "1" : "0"])
        if let transcript {
            let assetID = UUID().uuidString, jobID = UUID().uuidString, transcriptID = UUID().uuidString, versionID = UUID().uuidString
            try db.execute("INSERT INTO assets(id,source_id,relative_path,bytes,sha256,role) VALUES(?,?,?,?,'0','original')", [assetID, id, "assets/" + id, "0"])
            try db.execute("INSERT INTO jobs(id,source_id,input_version_id,stage,config,state) VALUES(?,?,?,'transcription','fixture','completed')", [jobID, id, "version:" + id])
            try db.execute("INSERT INTO transcripts(id,source_id,input_asset_id,input_version_id,job_id,kind,text,locale,backend,created_at) VALUES(?,?,?,?,?,'verbatim',?,'zh_CN','fixture',?)", [transcriptID, id, assetID, "version:" + id, jobID, transcript, createdAt])
            try db.execute("INSERT INTO transcript_versions(id,transcript_id,version_no,text,spans_json,reason,actor,created_at) VALUES(?,?,1,?,'[]','original','system',?)", [versionID, transcriptID, transcript, createdAt])
            try db.execute("UPDATE transcripts SET current_version_id=? WHERE id=?", [versionID, transcriptID])
        }
        return id
    }

    private func insertClaim(_ db: Database, statement: String, createdAt: String = "2026-11-14T00:00:00Z") throws -> String {
        let id = UUID().uuidString, contextID = UUID().uuidString, attemptID = UUID().uuidString
        try db.execute("INSERT INTO contexts(id,command_id,snapshot_json,digest,state,created_at) VALUES(?,?,?,?, 'current',?)", [contextID, "context:" + contextID, "{}", contextID, createdAt])
        try db.execute("INSERT INTO model_attempts(id,context_id,provider,model,prompt_version,schema_version,state,created_at) VALUES(?,?,?,?,?,?, 'completed',?)", [attemptID, contextID, "fixture", "fixture", "v1", "v1", createdAt])
        try db.execute("INSERT INTO claims(id,attempt_id,ordinal,statement,ownership,evidence_state,validity,refs_json,created_at) VALUES(?,?,0,?, 'external','unverified','current','[]',?)", [id, attemptID, statement, createdAt])
        return id
    }

    private func insertAction(_ db: Database, claimID: String, title: String, note: String, createdAt: String = "2026-11-14T00:00:00Z") throws -> String {
        let id = UUID().uuidString
        try db.execute("""
        INSERT INTO actions(id,claim_id,claim_review_version,title,kind,intent_actor,note,state,validity,command_id,input_fingerprint,created_at)
        VALUES(?,?,0,?,'task','user',?,'open','current',?,?,?)
        """, [id, claimID, title, note, "action:" + id, id, createdAt])
        return id
    }

    private func dirtyFlag(_ db: Database) throws -> Bool {
        try db.query("SELECT value FROM search_index_meta WHERE key='dirty'").first?["value"] == "1"
    }

    private func clearDirtyFlag(_ db: Database) throws {
        try db.execute("DELETE FROM search_index_meta WHERE key='dirty'")
    }

    private func writeCount(_ db: Database) throws -> String? {
        try db.query("SELECT total_changes() AS changes").first?["changes"]
    }

    private func setPresentation(_ db: Database, sourceID: String, _ presentation: RecordingPresentation) throws {
        try db.execute("UPDATE sources SET presentation_json=? WHERE id=?",
                       [String(decoding: try JSONEncoder().encode(presentation), as: UTF8.self), sourceID])
    }

    private func transcriptVersionID(_ db: Database, sourceID: String) throws -> String? {
        try db.query("SELECT current_version_id AS id FROM transcripts WHERE source_id=?", [sourceID]).first?["id"]
    }

    private func setSpans(_ db: Database, sourceID: String, text: String) throws {
        let spans = [TranscriptSpan(textStart: 0, textEnd: text.unicodeScalars.count)]
        try db.execute("UPDATE transcript_versions SET spans_json=? WHERE transcript_id IN (SELECT id FROM transcripts WHERE source_id=?)",
                       [String(decoding: try JSONEncoder().encode(spans), as: UTF8.self), sourceID])
    }

    func testMigrationCreatesSearchIndex() async throws {
        let store = try await openStore()
        let db = await store.db
        XCTAssertEqual(try db.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        for table in ["search_index", "search_index_meta"] {
            XCTAssertEqual(try db.query("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [table]).count, 1)
        }
    }

    func testChineseAndEnglishHits() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "季度规划会议", transcript: "会议材料整理与下次复盘会的时间安排")
        let titled = try insertSource(db, name: "无转写的材料")
        let claim = try insertClaim(db, statement: "项目复盘的关键结论")
        let action = try insertAction(db, claimID: claim, title: "Review the quarterly roadmap", note: "Ask the team about roadmap priorities")
        try await store.rebuildSearchIndex()

        let chinese = try await store.search(query: "复盘会")
        XCTAssertEqual(chinese.first(where: { $0.kind == .material })?.refID, material)
        XCTAssertTrue(chinese.contains(where: { $0.snippet.contains("复盘会") }))
        XCTAssertTrue(chinese.allSatisfy { !$0.title.contains(" ") && !$0.snippet.contains("复 盘") })

        let titleOnly = try await store.search(query: "无转写")
        XCTAssertEqual(titleOnly.map(\.refID), [titled])
        XCTAssertTrue(titleOnly.first?.snippet.contains("无转写") == true)

        let claims = try await store.search(query: "关键结论")
        XCTAssertEqual(claims.map(\.refID), [claim])
        XCTAssertEqual(claims.first?.title, "项目复盘的关键结论")

        let english = try await store.search(query: "roadmap")
        XCTAssertEqual(english.map(\.refID), [action])
        XCTAssertEqual(english.first?.kind, SearchHit.Kind.action)
    }

    func testRebuildDropsDeletedContent() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "旧内容的独特措辞")
        try await store.rebuildSearchIndex()
        let before = try await store.search(query: "独特措辞")
        XCTAssertEqual(before.map(\.refID), [claim])
        try db.execute("DELETE FROM claims WHERE id=?", [claim])
        try await store.rebuildSearchIndex()
        let after = try await store.search(query: "独特措辞")
        XCTAssertTrue(after.isEmpty)
    }

    func testEmptyQueryReturnsNoHits() async throws {
        let store = try await openStore()
        let db = await store.db
        _ = try insertClaim(db, statement: "项目复盘的关键结论")
        try await store.rebuildSearchIndex()
        let empty = try await store.search(query: "")
        let blank = try await store.search(query: " \n ")
        XCTAssertTrue(empty.isEmpty)
        XCTAssertTrue(blank.isEmpty)
        let emptyTotal = try await store.searchAll(query: "", perKindLimit: 20).total(for: .claim)
        XCTAssertEqual(emptyTotal, 0)
    }

    func testQueryWithoutMatchesReturnsNoHits() async throws {
        let store = try await openStore()
        let db = await store.db
        _ = try insertClaim(db, statement: "项目复盘的关键结论")
        try await store.rebuildSearchIndex()
        let hits = try await store.search(query: "不存在的词条")
        XCTAssertTrue(hits.isEmpty)
    }

    func testFingerprintChangeRebuildsIndexOnFirstQuery() async throws {
        let store = try await openStore()
        let db = await store.db
        let first = try insertClaim(db, statement: "第一阶段实验记录")
        try await store.rebuildSearchIndex()
        let added = try insertClaim(db, statement: "量子纠缠实验记录")

        let addedHits = try await store.search(query: "量子纠缠")
        XCTAssertEqual(addedHits.map(\.refID), [added])
        let firstHits = try await store.search(query: "第一阶段")
        XCTAssertEqual(firstHits.map(\.refID), [first])
        XCTAssertNil(try db.query("SELECT value FROM search_index_meta WHERE key='rebuild_pending'").first?["value"])
    }

    func testTwoCharacterChineseQueryKeepsRelevanceOrder() async throws {
        let store = try await openStore()
        let db = await store.db
        let old = try insertClaim(db, statement: "复盘", createdAt: "2020-01-01T00:00:00Z")
        let recent = try insertClaim(db, statement: "复盘", createdAt: now())
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "复盘")
        XCTAssertEqual(hits.map(\.refID), [recent, old])
        XCTAssertTrue(hits.allSatisfy { $0.snippet.contains("复盘") })
    }

    func testMixedShortTokenFiltersTrigramMatches() async throws {
        let store = try await openStore()
        let db = await store.db
        let both = try insertClaim(db, statement: "项目复盘 roadmap")
        _ = try insertClaim(db, statement: "项目复盘 记录")
        _ = try insertClaim(db, statement: "roadmap only")
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "复 roadmap")
        XCTAssertEqual(hits.map(\.refID), [both])
    }

    func testSingleCharacterQueryFallsBackWithTitleFirst() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "会")
        let action = try insertAction(db, claimID: claim, title: "周报", note: "会上讨论过预算")
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "会")
        XCTAssertEqual(Array(hits.prefix(2)).map(\.refID), [claim, action])
    }

    func testPerKindLimitCapsEachKindAndReportsTotals() async throws {
        let store = try await openStore()
        let db = await store.db
        let parent = try insertClaim(db, statement: "复盘 母记录")
        for index in 0..<3 { _ = try insertClaim(db, statement: "复盘 结论 \(index)") }
        for index in 0..<2 { _ = try insertAction(db, claimID: parent, title: "复盘 行动 \(index)", note: "复盘") }
        try await store.rebuildSearchIndex()

        let result = try await store.searchAll(query: "复盘", perKindLimit: 1)
        XCTAssertEqual(result.total(for: .claim), 4)
        XCTAssertEqual(result.hits(for: .claim).count, 1)
        XCTAssertEqual(result.total(for: .action), 2)
        XCTAssertEqual(result.hits(for: .action).count, 1)
        XCTAssertEqual(result.total(for: .material), 0)
        XCTAssertTrue(result.hits(for: .claim).allSatisfy { $0.kind == .claim })
        XCTAssertTrue(result.hits(for: .action).allSatisfy { $0.kind == .action })
        let limitedCount = try await store.search(query: "复盘", limit: 2).count
        XCTAssertEqual(limitedCount, 2)
    }

    func testInPlaceActionEditShowsUpOnNextQuery() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "整理材料")
        let action = try insertAction(db, claimID: claim, title: "整理材料", note: "旧备注")
        try await store.rebuildSearchIndex()

        try db.execute("UPDATE actions SET note='新的驻留词汇' WHERE id=?", [action])
        XCTAssertTrue(try dirtyFlag(db))
        let fresh = try await store.search(query: "驻留词汇")
        XCTAssertEqual(fresh.map(\.refID), [action])
        XCTAssertFalse(try dirtyFlag(db))
    }

    func testTrashedMaterialLeavesIndex() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "回收站材料", transcript: "独特回收站词汇")
        try await store.rebuildSearchIndex()
        let before = try await store.search(query: "独特回收站词汇")
        XCTAssertFalse(before.isEmpty)

        try db.execute("UPDATE sources SET state='trashed' WHERE id=?", [material])
        let after = try await store.search(query: "独特回收站词汇")
        XCTAssertTrue(after.isEmpty)
    }

    func testNarrowedTriggersIgnoreNonSearchWrites() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "触发器材料")
        let claim = try insertClaim(db, statement: "触发器结论")
        let action = try insertAction(db, claimID: claim, title: "触发器行动", note: "触发器备注")
        try await store.rebuildSearchIndex()
        XCTAssertFalse(try dirtyFlag(db))

        try db.execute("UPDATE sources SET followup_json='{}',policy_version=2 WHERE id=?", [material])
        XCTAssertFalse(try dirtyFlag(db), "跟进回执与策略切换不应置脏")

        try db.execute("UPDATE sources SET presentation_json='{}' WHERE id=?", [material])
        XCTAssertTrue(try dirtyFlag(db), "重命名与生成标题写在呈现 JSON 里，必须置脏")
        try clearDirtyFlag(db)

        try db.execute("UPDATE actions SET nature='goal',state='completed' WHERE id=?", [action])
        XCTAssertFalse(try dirtyFlag(db), "行动状态与性质不在索引列")

        try db.execute("UPDATE sources SET name='触发器材料改名' WHERE id=?", [material])
        XCTAssertTrue(try dirtyFlag(db))
        try clearDirtyFlag(db)

        try db.execute("UPDATE actions SET note='触发器备注更新' WHERE id=?", [action])
        XCTAssertTrue(try dirtyFlag(db))
        try clearDirtyFlag(db)

        try db.execute("UPDATE claims SET statement='触发器结论更新' WHERE id=?", [claim])
        XCTAssertTrue(try dirtyFlag(db))
    }

    func testNarrowedTriggersTrackTranscriptColumns() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "转写材料", transcript: "原始转写内容")
        try await store.rebuildSearchIndex()
        try clearDirtyFlag(db)

        let versionID = try db.query("SELECT id FROM transcript_versions WHERE transcript_id IN (SELECT id FROM transcripts WHERE source_id=?)", [material]).first!["id"]!
        try db.execute("UPDATE transcripts SET current_version_id=? WHERE source_id=?", [versionID, material])
        XCTAssertTrue(try dirtyFlag(db))
        try clearDirtyFlag(db)

        try db.execute("UPDATE transcripts SET locale='en_US' WHERE source_id=?", [material])
        XCTAssertFalse(try dirtyFlag(db), "转写表的非索引列不应置脏")
    }

    func testQuotedTokenDoesNotThrow() async throws {
        let store = try await openStore()
        let db = await store.db
        _ = try insertClaim(db, statement: "复盘")
        try await store.rebuildSearchIndex()
        let hits = try await store.search(query: "\"复盘 ")
        XCTAssertTrue(hits.isEmpty)
    }

    func testDirtyEmptyIndexRebuildsOnFirstSearch() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "首次查询即命中的结论")
        try db.execute("INSERT OR REPLACE INTO search_index_meta(key, value) VALUES('dirty', '1')")
        XCTAssertEqual(try db.query("SELECT COUNT(*) AS count FROM search_index").first?["count"], "0")

        let hits = try await store.search(query: "即命中")
        XCTAssertEqual(hits.map(\.refID), [claim])
        XCTAssertFalse(try dirtyFlag(db))
    }

    func testDirtyEmptyIndexRebuildsOnFirstSearchAll() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "汇报要点整理")
        let action = try insertAction(db, claimID: claim, title: "整理汇报要点", note: "汇报")
        try db.execute("INSERT OR REPLACE INTO search_index_meta(key, value) VALUES('dirty', '1')")

        let result = try await store.searchAll(query: "汇报", perKindLimit: 10)
        XCTAssertEqual(result.hits(for: .claim).map(\.refID), [claim])
        XCTAssertEqual(result.hits(for: .action).map(\.refID), [action])
        XCTAssertFalse(try dirtyFlag(db))
    }

    func testSecondQueryDoesNotRebuildAgain() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "重复查询不重建索引")
        try db.execute("INSERT OR REPLACE INTO search_index_meta(key, value) VALUES('dirty', '1')")

        let first = try await store.search(query: "不重建")
        XCTAssertEqual(first.map(\.refID), [claim])
        let writes = try writeCount(db)
        let second = try await store.search(query: "不重建")
        XCTAssertEqual(second.map(\.refID), first.map(\.refID))
        XCTAssertEqual(try writeCount(db), writes)
        XCTAssertNil(try db.query("SELECT value FROM search_index_meta WHERE key='rebuild_pending'").first?["value"])
    }

    func testCleanIndexQueryWritesNothing() async throws {
        let store = try await openStore()
        let db = await store.db
        let claim = try insertClaim(db, statement: "正常索引查询")
        try await store.rebuildSearchIndex()
        let writes = try writeCount(db)

        let hits = try await store.search(query: "正常索引")
        XCTAssertEqual(hits.map(\.refID), [claim])
        XCTAssertEqual(try writeCount(db), writes)
        XCTAssertFalse(try dirtyFlag(db))
        XCTAssertNil(try db.query("SELECT value FROM search_index_meta WHERE key='rebuild_pending'").first?["value"])
    }

    func testRebuildFailureSurfacesToCaller() async throws {
        let store = try await openStore()
        let db = await store.db
        _ = try insertClaim(db, statement: "索引表缺失时查询报错")
        try db.execute("DROP TABLE search_index")

        var thrown: Error?
        do { _ = try await store.search(query: "索引表缺失") } catch { thrown = error }
        XCTAssertNotNil(thrown as? VoiceOSError)
    }

    func testSearchAllFiltersFrozenClaimsAndClosedActionsBeforeCounting() async throws {
        let store = try await openStore()
        let db = await store.db
        let currentClaim = try insertClaim(db, statement: "复盘 当前结论")
        let frozenClaim = try insertClaim(db, statement: "复盘 冻结结论")
        try db.execute("UPDATE claims SET validity='frozen' WHERE id=?", [frozenClaim])
        let rejectedClaim = try insertClaim(db, statement: "复盘 已拒绝结论")
        try db.execute("UPDATE claims SET review_version=1 WHERE id=?", [rejectedClaim])
        try db.execute("""
        INSERT INTO claim_reviews(id,claim_id,version,from_version,decision,statement,ownership,reason,note,actor,command_id,input_fingerprint,created_at)
        VALUES(?,?,1,0,'rejected','复盘 已拒绝结论','external','explicit_rejection','','user',?,?,'2026-11-14T00:00:00Z')
        """, [UUID().uuidString, rejectedClaim, "review:" + rejectedClaim, rejectedClaim])
        let openAction = try insertAction(db, claimID: currentClaim, title: "复盘 待办", note: "复盘")
        let completedAction = try insertAction(db, claimID: currentClaim, title: "复盘 已完成", note: "复盘")
        try db.execute("UPDATE actions SET state='completed' WHERE id=?", [completedAction])
        let frozenAction = try insertAction(db, claimID: currentClaim, title: "复盘 已失效", note: "复盘")
        try db.execute("UPDATE actions SET validity='frozen' WHERE id=?", [frozenAction])
        try await store.rebuildSearchIndex()

        let result = try await store.searchAll(query: "复盘", perKindLimit: 20)
        XCTAssertEqual(result.hits(for: .claim).map(\.refID), [currentClaim])
        XCTAssertEqual(result.total(for: .claim), 1)
        XCTAssertEqual(Set(result.hits(for: .action).map(\.refID)), Set([openAction, completedAction, frozenAction]))
        XCTAssertEqual(result.total(for: .action), 3)
    }

    func testPerKindLimitAppliesAfterFiltering() async throws {
        let store = try await openStore()
        let db = await store.db
        var visible: [String] = []
        for index in 0..<3 { visible.append(try insertClaim(db, statement: "复盘 当前 \(index)")) }
        for index in 0..<5 {
            let frozen = try insertClaim(db, statement: "复盘 冻结 \(index)")
            try db.execute("UPDATE claims SET validity='frozen' WHERE id=?", [frozen])
        }
        try await store.rebuildSearchIndex()

        let result = try await store.searchAll(query: "复盘", perKindLimit: 2)
        XCTAssertEqual(result.total(for: .claim), 3)
        XCTAssertEqual(result.hits(for: .claim).count, 2)
        XCTAssertTrue(result.hits(for: .claim).allSatisfy { visible.contains($0.refID) })
    }

    func testSubstringFallbackFiltersFrozenClaims() async throws {
        let store = try await openStore()
        let db = await store.db
        let current = try insertClaim(db, statement: "会")
        let frozen = try insertClaim(db, statement: "会")
        try db.execute("UPDATE claims SET validity='frozen' WHERE id=?", [frozen])
        try await store.rebuildSearchIndex()

        let result = try await store.searchAll(query: "会", perKindLimit: 20)
        XCTAssertEqual(result.hits(for: .claim).map(\.refID), [current])
        XCTAssertEqual(result.total(for: .claim), 1)
    }

    func testMaterialTitleIndexesGeneratedTitle() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "原始文件名材料", transcript: "正文里没有的独特措辞")
        var presentation = RecordingPresentation()
        presentation.automatic = RecordingTitleProposal(sourceID: material, title: "多智能体协作的项目规划", summary: "摘要", quotes: [])
        presentation.transcriptVersionID = try transcriptVersionID(db, sourceID: material)
        try setPresentation(db, sourceID: material, presentation)
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "多智能体")
        XCTAssertEqual(hits.map(\.refID), [material])
        XCTAssertEqual(hits.first?.title, "多智能体协作的项目规划")
    }

    func testMaterialRowTitleIsWhatSearchShows() async throws {
        // A feedback material renders its transcript-derived title in the
        // library, never the stored "行动反馈 · ISO" name; search must index
        // the same title the row shows.
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "行动反馈 · 2026-10-14T12:28:35Z", transcript: "今天我想复盘一下昨天的会议记录，然后列出改进点。")
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "复盘")
        XCTAssertEqual(hits.map(\.refID), [material])
        let title = try XCTUnwrap(hits.first?.title)
        XCTAssertTrue(title.contains("复盘"), title)
        XCTAssertFalse(title.contains("行动反馈"), title)
    }

    func testMaterialStoredNameStillSearchesRawText() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "行动反馈 · 2026-10-14T12:28:35Z")
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "2026-10-14T12:28:35Z")
        XCTAssertEqual(hits.map(\.refID), [material])
    }

    func testRenamedMaterialTitleRefreshesOnNextQuery() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "旧名字材料")
        try await store.rebuildSearchIndex()

        try await store.renameRecording(sourceID: material, title: "新名字材料")
        XCTAssertTrue(try dirtyFlag(db))
        let hits = try await store.search(query: "新名字")
        XCTAssertEqual(hits.map(\.refID), [material])
        XCTAssertEqual(hits.first?.title, "新名字材料")
    }

    func testMaterialRowTitleFallsBackWhenExpressionIsInvalid() async throws {
        let store = try await openStore()
        let db = await store.db
        let first = try insertSource(db, name: "第一段原名", transcript: "第一段正文里的独特措辞")
        let second = try insertSource(db, name: "第二段原名", transcript: "第二段正文里的独特措辞")
        let firstVersion = try XCTUnwrap(try transcriptVersionID(db, sourceID: first))
        let secondVersion = try XCTUnwrap(try transcriptVersionID(db, sourceID: second))
        let expression = RecordingExpression(id: "expression-group", sourceIDs: [first, second],
                                             title: "连续讨论的分组标题", summary: "摘要", reason: "同一段表达",
                                             responseIDs: ["expression-response"],
                                             versions: [first: firstVersion, second: secondVersion],
                                             policies: [first: 1, second: 1], state: "completed",
                                             previousActionIDs: [])
        for id in [first, second] {
            var presentation = RecordingPresentation()
            presentation.expression = expression
            try setPresentation(db, sourceID: id, presentation)
        }
        try await store.rebuildSearchIndex()

        // Local-only members make the saved group unusable, as on the library list.
        let hits = try await store.search(query: "独特措辞")
        XCTAssertEqual(Set(hits.map(\.refID)), Set([first, second]))
        XCTAssertFalse(hits.contains { $0.title == "连续讨论的分组标题" })
        XCTAssertEqual(hits.first { $0.refID == first }?.title, "第一段正文里的独特措辞")
        XCTAssertEqual(hits.first { $0.refID == second }?.title, "第二段正文里的独特措辞")
    }

    func testMaterialRowTitlePrefersGroupTitleWhenExpressionIsValid() async throws {
        let store = try await openStore()
        let db = await store.db
        let first = try insertSource(db, name: "第一段原名", transcript: "第一段正文里的独特措辞", localOnly: false)
        let second = try insertSource(db, name: "第二段原名", transcript: "第二段正文里的独特措辞", localOnly: false)
        let firstVersion = try XCTUnwrap(try transcriptVersionID(db, sourceID: first))
        let secondVersion = try XCTUnwrap(try transcriptVersionID(db, sourceID: second))
        let expression = RecordingExpression(id: "expression-group", sourceIDs: [first, second],
                                             title: "连续讨论的分组标题", summary: "摘要", reason: "同一段表达",
                                             responseIDs: ["expression-response"],
                                             versions: [first: firstVersion, second: secondVersion],
                                             policies: [first: 1, second: 1], state: "completed",
                                             previousActionIDs: [])
        for id in [first, second] {
            var presentation = RecordingPresentation()
            presentation.expression = expression
            try setPresentation(db, sourceID: id, presentation)
        }
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "连续讨论")
        XCTAssertEqual(Set(hits.map(\.refID)), Set([first, second]))
        XCTAssertTrue(hits.allSatisfy { $0.title == "连续讨论的分组标题" })
    }

    func testDuplicateTranscriptionJobsKeepSearchAndRetrievalUsable() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "重复转写材料", transcript: "第一次转写正文", state: "reference_only")
        try setSpans(db, sourceID: material, text: "第一次转写正文")
        let assetID = try XCTUnwrap(try db.query("SELECT id FROM assets WHERE source_id=?", [material]).first?["id"])
        let jobID = UUID().uuidString
        let sourceVersionID = "version:" + material
        try db.execute("""
        INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
        VALUES(?,?,?,'transcription','second','completed')
        """, [jobID, material, sourceVersionID])
        try db.createTranscript(sourceID: material, assetID: assetID, inputVersionID: sourceVersionID,
                                jobID: jobID, speech: SpeechText(text: "第二次转写正文"),
                                backend: "fixture", createdAt: now())
        let secondTranscript = try XCTUnwrap(try db.query("SELECT id,current_version_id FROM transcripts WHERE job_id=?", [jobID]).first)

        try await store.rebuildSearchIndex()
        let hits = try await store.search(query: "重复转写材料")
        XCTAssertEqual(hits.map(\.refID), [material])

        let retrieval = NativeRetrieval()
        let first = try await store.retrieve("第一次", using: retrieval)
        let second = try await store.retrieve("第二次", using: retrieval)
        let firstHit = try XCTUnwrap(first.hits.first)
        let secondHit = try XCTUnwrap(second.hits.first)
        XCTAssertEqual(secondHit.document.transcriptVersionID, secondTranscript["current_version_id"])
        XCTAssertNotEqual(firstHit.document.transcriptVersionID, secondHit.document.transcriptVersionID)
        XCTAssertEqual(second.scannedSources, 1)
        XCTAssertEqual(second.matchingSources, 1)

        let secondID = try XCTUnwrap(secondTranscript["id"])
        _ = try db.appendTranscriptVersion(transcriptID: secondID, speech: SpeechText(text: "复核后的正文"),
                                           reason: .aiCorrection, createdAt: now())
        try await store.validateRetrievalHit(firstHit)
        do {
            try await store.validateRetrievalHit(secondHit)
            XCTFail("旧版检索结果应拒绝")
        } catch let error as VoiceOSError {
            XCTAssertTrue(error.message.contains("检索出处或权限已变化"))
        }
    }

    func testRetrievalRejectsCorpusChangesDuringRankingEvenWithoutHits() async throws {
        let store = try await openStore()
        let id = try await store.recordUserExpression("排序开始前的资料。")
        for query in ["排序开始", "当前没有这条结果"] {
            let record = try await store.sourceRecord(id: id)
            let versionID = try XCTUnwrap(record?.transcriptVersionID)
            let revisedText = try XCTUnwrap(record?.transcript) + query
            let ranker = ChangingCorpusRanker {
                _ = try await store.correctTranscript(sourceID: id, expectedVersionID: versionID, text: revisedText)
            }
            do {
                _ = try await store.retrieve(query, using: ranker)
                XCTFail("排序期间原话已经变化，旧检索结果应拒绝")
            } catch let error as VoiceOSError {
                XCTAssertEqual(error.message, "历史资料已变化，请重新查找")
            }
        }
    }

    func testTranscriptTitleRequiresExposedSourceState() async throws {
        let store = try await openStore()
        let db = await store.db
        let saved = try insertSource(db, name: "已保存原名", transcript: "已保存正文的独特措辞")
        let interrupted = try insertSource(db, name: "中断原名", transcript: "中断正文的独特措辞", state: "interrupted")
        try await store.rebuildSearchIndex()

        let savedHits = try await store.search(query: "已保存正文")
        XCTAssertEqual(savedHits.map(\.refID), [saved])
        XCTAssertEqual(savedHits.first?.title, "已保存正文的独特措辞")

        // The body stays searchable, but a transcript the library hides cannot name the row.
        let interruptedHits = try await store.search(query: "中断正文")
        XCTAssertEqual(interruptedHits.map(\.refID), [interrupted])
        XCTAssertEqual(interruptedHits.first?.title, "未命名外部资料")
    }

    func testMaterialTitleUsesTranscriptVersionNamedByPresentation() async throws {
        let store = try await openStore()
        let db = await store.db
        let material = try insertSource(db, name: "双任务材料", transcript: "旧的正文内容")
        let oldVersion = try XCTUnwrap(try transcriptVersionID(db, sourceID: material))
        let assetID = try XCTUnwrap(try db.query("SELECT id FROM assets WHERE source_id=?", [material]).first?["id"])
        let jobID = UUID().uuidString, transcriptID = UUID().uuidString
        let newVersion = "zzzz-" + UUID().uuidString
        try db.execute("""
        INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
        VALUES(?,?,?,'transcription','second','completed')
        """, [jobID, material, "version:" + material])
        try db.execute("""
        INSERT INTO transcripts(id,source_id,input_asset_id,input_version_id,job_id,kind,text,locale,backend,created_at)
        VALUES(?,?,?,?,?,'verbatim','新的正文内容','zh_CN','fixture','2026-11-15T00:00:00Z')
        """, [transcriptID, material, assetID, "version:" + material, jobID])
        try db.execute("""
        INSERT INTO transcript_versions(id,transcript_id,version_no,text,spans_json,reason,actor,created_at)
        VALUES(?,?,1,'新的正文内容','[]','original','system','2026-11-15T00:00:00Z')
        """, [newVersion, transcriptID])
        try db.execute("UPDATE transcripts SET current_version_id=? WHERE id=?", [newVersion, transcriptID])

        var presentation = RecordingPresentation()
        presentation.automatic = RecordingTitleProposal(sourceID: material, title: "旧版本自动标题", summary: "摘要", quotes: [])
        presentation.transcriptVersionID = oldVersion
        try setPresentation(db, sourceID: material, presentation)
        try db.execute("""
            INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
            VALUES('queued-material-retry',?,?,'transcription','000-pending','queued')
            """, [material, "version:" + material])
        let materialRows = try await store.sourceRecords(ids: [material])
        XCTAssertEqual(materialRows.map(\.id), [material])
        XCTAssertEqual(materialRows.first?.transcriptVersionID, oldVersion)
        XCTAssertEqual(materialRows.first?.jobState, "completed")
        let revisions = try await store.sourceTranscriptRevisions(ids: [material])
        XCTAssertEqual(revisions[material]?.versionID, oldVersion)
        let queued = try await store.queuedTranscriptionSourceIDs()
        XCTAssertEqual(queued, [material])
        try await store.rebuildSearchIndex()

        let hits = try await store.search(query: "旧版本")
        XCTAssertEqual(hits.map(\.refID), [material])
        XCTAssertEqual(hits.first?.title, "旧版本自动标题")
        let newTextHits = try await store.search(query: "新的正文")
        XCTAssertEqual(newTextHits.map(\.refID), [material])
    }

    func testGenerateTitlesSurvivesDuplicateTranscriptionJobs() async throws {
        let store = try await openStore()
        let db = await store.db
        let text = "这是唯一一段完整的录音正文。"
        let material = try insertSource(db, name: "录音", transcript: text, kind: "audio",
                                        localOnly: false, state: "reference_only")
        let assetID = try XCTUnwrap(try db.query("SELECT id FROM assets WHERE source_id=?", [material]).first?["id"])
        let jobID = UUID().uuidString, transcriptID = UUID().uuidString, versionID = UUID().uuidString
        try db.execute("""
        INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
        VALUES(?,?,?,'transcription','second','completed')
        """, [jobID, material, "version:" + material])
        try db.execute("""
        INSERT INTO transcripts(id,source_id,input_asset_id,input_version_id,job_id,kind,text,locale,backend,created_at)
        VALUES(?,?,?,?,?,'verbatim',?,'zh_CN','fixture','2026-11-14T00:00:00Z')
        """, [transcriptID, material, assetID, "version:" + material, jobID, text])
        try db.execute("""
        INSERT INTO transcript_versions(id,transcript_id,version_no,text,spans_json,reason,actor,created_at)
        VALUES(?,?,1,?,'[]','original','system','2026-11-14T00:00:00Z')
        """, [versionID, transcriptID, text])
        try db.execute("UPDATE transcripts SET current_version_id=? WHERE id=?", [versionID, transcriptID])
        try setSpans(db, sourceID: material, text: text)

        let saved = try await store.generateRecordingTitles(using: SplitTitlePort(validSourceID: material))
        XCTAssertEqual(saved, 1)
        let stored = try await store.sources().first { $0.id == material }
        XCTAssertEqual(stored?.presentation?.automatic?.title, "有效标题")
    }

    func testGeneratedTitlesCountOnlySavedProposals() async throws {
        let store = try await openStore()
        let db = await store.db
        let firstText = "这是第一段完整的录音正文。"
        let secondText = "这是第二段完整的录音正文。"
        let valid = try insertSource(db, name: "录音一", transcript: firstText,
                                     kind: "audio", localOnly: false, state: "reference_only")
        let invalid = try insertSource(db, name: "录音二", transcript: secondText,
                                       kind: "audio", localOnly: false, state: "reference_only")
        try setSpans(db, sourceID: valid, text: firstText)
        try setSpans(db, sourceID: invalid, text: secondText)

        let saved = try await store.generateRecordingTitles(using: SplitTitlePort(validSourceID: valid))
        XCTAssertEqual(saved, 1)
        let records = try await store.sources()
        XCTAssertEqual(records.filter { $0.presentation?.automatic != nil }.map(\.id), [valid])
        XCTAssertNil(records.first { $0.id == invalid }?.presentation?.automatic)
        XCTAssertEqual(records.first { $0.id == valid }?.presentation?.automatic?.title, "有效标题")
    }
}

private struct SplitTitlePort: RecordingTitlePort {
    let validSourceID: String
    func generate(_ input: RecordingTitleInput) async throws -> ([RecordingTitleProposal], [String]) {
        (input.context.sources.map { source in
            RecordingTitleProposal(sourceID: source.sourceID,
                                   title: source.sourceID == validSourceID ? "有效标题" : "。。。",
                                   summary: "摘要", quotes: [source.text])
        }, ["split-title-result"])
    }
}
