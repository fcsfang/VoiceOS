import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

private struct FakeKeyResultSuggestionPort: KeyResultSuggestionPort {
    let configuration = ModelConfiguration(provider: "fixture", model: "key-result-suggestion",
                                           promptVersion: "v1", schemaVersion: "v1", destination: .local)
    let proposals: [KeyResultSuggestionProposal]
    var onRequest: (@Sendable () async throws -> Void)? = nil
    func suggest(_ input: KeyResultSuggestionInput) async throws -> [KeyResultSuggestionProposal] {
        try await onRequest?()
        return proposals
    }
}

private final class CountingKeyResultSuggestionPort: KeyResultSuggestionPort, @unchecked Sendable {
    let configuration = ModelConfiguration(provider: "fixture", model: "key-result-suggestion",
                                           promptVersion: "v1", schemaVersion: "v1", destination: .local)
    let proposals: [KeyResultSuggestionProposal]
    private(set) var callCount = 0
    init(proposals: [KeyResultSuggestionProposal]) { self.proposals = proposals }
    func suggest(_ input: KeyResultSuggestionInput) async throws -> [KeyResultSuggestionProposal] {
        callCount += 1
        return proposals
    }
}

final class KeyResultSuggestionChecks: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-key-result-suggestion-" + UUID().uuidString)
    }
    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: root) }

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
        ], commandID: "suggestion-claims-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        let goal = try XCTUnwrap(actions.first { $0.claimID == claimID })
        if goal.nature != ActionNature.goal.rawValue {
            _ = try await store.setActionNature(id: goal.id, expectedVersion: goal.version, nature: .goal,
                                                commandID: "suggestion-nature-" + goal.id)
        }
        return goal
    }

    private func note(_ title: String) -> MaterialNote {
        MaterialNote(title: title, lead: "导语", sections: [
            MaterialNote.Section(paragraphs: [MaterialNote.Paragraph(text: "记录 " + title)])
        ])
    }

    private func prepare(_ store: VoiceOSStore, text: String) async throws -> (sourceID: String, version: String, keyResult: KeyResult) {
        let fixture = try await prepare(store, texts: [text])
        return (fixture.sourceIDs[0], fixture.versions[fixture.sourceIDs[0]]!, fixture.keyResult)
    }

    private func prepare(_ store: VoiceOSStore, texts: [String]) async throws -> (sourceIDs: [String], versions: [String: String], keyResult: KeyResult) {
        let goal = try await addGoal(store, title: "季度储蓄计划")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2020-01-01", endDay: "2030-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "1000")
        var sourceIDs: [String] = [], versions: [String: String] = [:]
        for text in texts {
            let sourceID = try await store.recordUserExpression(text)
            _ = try await store.setSourceLocalOnly(sourceID: sourceID, expectedVersion: 1, localOnly: false)
            let source = try await store.sourceRecord(id: sourceID)
            let version = try XCTUnwrap(source?.transcriptVersionID)
            sourceIDs.append(sourceID)
            versions[sourceID] = version
        }
        _ = try await store.saveMaterialNote(memberSourceIDs: sourceIDs, note: note("存钱进展"),
                                             transcriptVersions: versions, modelIdentity: "fixture")
        return (sourceIDs, versions, keyResult)
    }

    func test引文校验与采纳幂等() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, text: "这个月我存了三百元，下个月打算先观望。")
        let queuedRun = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: fixture.sourceID)
        let run = try XCTUnwrap(queuedRun)
        let port = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "300.0", statusValue: nil,
                  reason: "本月已存三百元", quote: "这个月我存了三百元"),
            .init(keyResultID: fixture.keyResult.id, numericValue: "999", statusValue: nil,
                  reason: "编造的依据", quote: "这句话不在原文里")
        ])
        let processed = try await store.processQueuedKeyResultSuggestionRun(id: run.id, using: port)
        XCTAssertEqual(processed?.state, "completed")

        let pending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        XCTAssertEqual(pending.count, 1, "不在原文中的引文必须被丢弃")
        let suggestion = try XCTUnwrap(pending.first)
        XCTAssertEqual(suggestion.suggestedNumericValue, "300")
        XCTAssertEqual(suggestion.quote, "这个月我存了三百元")

        let first = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: nil, editedStatus: nil)
        XCTAssertEqual(first.numericValue, "300")
        let second = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: nil, editedStatus: nil)
        XCTAssertEqual(second.id, first.id, "重复采纳必须返回同一条进展")
        let history = try await store.progressHistory(keyResultID: fixture.keyResult.id)
        XCTAssertEqual(history.count, 1)
        XCTAssertEqual(history.first?.origin, .noteSuggestion)
        XCTAssertEqual(history.first?.source?.quote, "这个月我存了三百元")
        let afterAdopt = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        XCTAssertTrue(afterAdopt.isEmpty)
    }

    func test转写版本过期与重试重建() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, text: "初稿：我存了两百元。")
        let queuedRun = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: fixture.sourceID)
        let firstRun = try XCTUnwrap(queuedRun)
        let firstPort = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "200", statusValue: nil,
                  reason: "初稿记录两百元", quote: "我存了两百元")
        ])
        _ = try await store.processQueuedKeyResultSuggestionRun(id: firstRun.id, using: firstPort)
        let firstPending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        let oldSuggestion = try XCTUnwrap(firstPending.first)

        _ = try await store.correctTranscript(sourceID: fixture.sourceID, expectedVersionID: fixture.version,
                                              text: "更正：我存了五百元。")
        let afterCorrection = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        XCTAssertTrue(afterCorrection.isEmpty, "旧版本建议读取时不得返回")
        do {
            _ = try await store.adoptSuggestion(id: oldSuggestion.id, editedNumericValue: nil, editedStatus: nil)
            XCTFail("旧版本建议不可采纳")
        } catch { XCTAssertTrue(error is VoiceOSError) }

        let retry = try await store.retrySuggestionAnalysis(sourceID: fixture.sourceID)
        XCTAssertEqual(retry.state, "queued")
        let retryPort = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "500", statusValue: nil,
                  reason: "更正后记录五百元", quote: "我存了五百元")
        ])
        let processed = try await store.processQueuedKeyResultSuggestionRun(id: retry.id, using: retryPort)
        XCTAssertEqual(processed?.state, "completed")
        let rebuilt = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        XCTAssertEqual(rebuilt.count, 1)
        XCTAssertEqual(rebuilt.first?.suggestedNumericValue, "500")
        XCTAssertNotEqual(rebuilt.first?.id, oldSuggestion.id)
    }

    func test合并笔记任一成员撤回许可时不调用模型且不落建议() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, texts: ["这个月我存了三百元。", "下个月打算先观望。"])
        let runSourceID = fixture.sourceIDs[0], withdrawnID = fixture.sourceIDs[1]
        let withdrawnRecord = try await store.sourceRecord(id: withdrawnID)
        let withdrawn = try XCTUnwrap(withdrawnRecord)
        _ = try await store.setSourceLocalOnly(sourceID: withdrawnID, expectedVersion: withdrawn.policyVersion,
                                               localOnly: true)
        let queued = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: runSourceID)
        let run = try XCTUnwrap(queued)
        let port = CountingKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "300", statusValue: nil,
                  reason: "记录三百元", quote: "这个月我存了三百元")
        ])
        let processed = try await store.processQueuedKeyResultSuggestionRun(id: run.id, using: port)
        XCTAssertEqual(port.callCount, 0, "任一成员撤回云端许可后，笔记全文不得交给模型端口")
        XCTAssertEqual(processed?.state, "failed")
        XCTAssertTrue(processed?.error?.contains("许可已撤回") == true, "失败原因要点名许可撤回")
        let pending = try await store.pendingSuggestions(sourceID: runSourceID)
        XCTAssertTrue(pending.isEmpty, "校验失败时不得落建议")
    }

    func test建议生成后有新进展时采纳旧建议失败且当前值不变() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, text: "这个月我存了三百元。")
        let queued = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: fixture.sourceID)
        let run = try XCTUnwrap(queued)
        let port = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "3", statusValue: nil,
                  reason: "记录三", quote: "这个月我存了三百元")
        ])
        _ = try await store.processQueuedKeyResultSuggestionRun(id: run.id, using: port)
        let pending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        let suggestion = try XCTUnwrap(pending.first)
        _ = try await store.recordProgress(keyResultID: fixture.keyResult.id, observedDay: suggestion.observedDay,
                                           numericValue: "4")
        do {
            _ = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: nil, editedStatus: nil)
            XCTFail("建议生成后已有新进展，旧建议不得直接采纳")
        } catch {
            let message = error.localizedDescription
            XCTAssertTrue(message.contains("已有新进展"), "错误要点名建议基线过时")
            XCTAssertTrue(message.contains("4"), "错误要给出当前确认值")
        }
        let current = try await store.currentValue(keyResultID: fixture.keyResult.id)
        XCTAssertEqual(current.numericValue, "4", "手动确认的进展必须保持")
        let history = try await store.progressHistory(keyResultID: fixture.keyResult.id)
        XCTAssertEqual(history.count, 1, "采纳失败不得写入进展")
        let stillPending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        XCTAssertEqual(stillPending.map(\.id), [suggestion.id], "建议保持 pending，可编辑后重新采纳")

        let retried = try await store.retrySuggestionAnalysis(sourceID: fixture.sourceID)
        XCTAssertEqual(retried.state, "queued")
        _ = try await store.processQueuedKeyResultSuggestionRun(id: retried.id, using: port)
        let confirmed = try await store.currentValue(keyResultID: fixture.keyResult.id)
        let edited = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: "4", expectedCurrent: confirmed)
        XCTAssertEqual(edited.numericValue, "4")
    }

    func test模型运行中的手动进展优先且可用当前值明确编辑采纳() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, text: "这个月我存了三百元。")
        let queued = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: fixture.sourceID)
        let run = try XCTUnwrap(queued)
        let port = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "300", statusValue: nil,
                  reason: "记录三百", quote: "我存了三百元")
        ]) {
            _ = try await store.recordProgress(keyResultID: fixture.keyResult.id,
                                               observedDay: run.observedDay, numericValue: "400")
        }
        _ = try await store.processQueuedKeyResultSuggestionRun(id: run.id, using: port)
        let pending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        let suggestion = try XCTUnwrap(pending.first)
        do {
            _ = try await store.adoptSuggestion(id: suggestion.id)
            XCTFail("AI 请求期间已有进展，旧建议不得覆盖")
        } catch { XCTAssertTrue(error.localizedDescription.contains("已有新进展")) }
        let current = try await store.currentValue(keyResultID: fixture.keyResult.id)
        XCTAssertEqual(current.numericValue, "400")
        let edited = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: "450", expectedCurrent: current)
        XCTAssertEqual(edited.numericValue, "450")
    }

    func test补录按录制日归期而非导入日() async throws {
        let store = try await openStore()
        let fixture = try await prepare(store, text: "十月十三日我存了三百元。")
        let db = await store.db
        try db.execute("UPDATE sources SET name=?,created_at=? WHERE id=?",
                       ["20261130 120000.m4a", "2026-11-30T10:00:00Z", fixture.sourceID])
        try await store.registerAutomaticRecording(sourceID: fixture.sourceID, inbox: "fixture", recordedAt: "2026-10-13T04:00:00Z")
        let queued = try await store.enqueueKeyResultSuggestionAnalysis(sourceID: fixture.sourceID)
        let run = try XCTUnwrap(queued)
        XCTAssertEqual(run.observedDay, "2026-10-13", "观测日应优先取收件箱记录的实际录制日期")
        let port = FakeKeyResultSuggestionPort(proposals: [
            .init(keyResultID: fixture.keyResult.id, numericValue: "300", statusValue: nil,
                  reason: "记录三百元", quote: "十月十三日我存了三百元")
        ])
        let processed = try await store.processQueuedKeyResultSuggestionRun(id: run.id, using: port)
        XCTAssertEqual(processed?.state, "completed")
        let pending = try await store.pendingSuggestions(sourceID: fixture.sourceID)
        let suggestion = try XCTUnwrap(pending.first)
        XCTAssertEqual(suggestion.observedDay, "2026-10-13")
        let progress = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: nil, editedStatus: nil)
        XCTAssertEqual(progress.observedDay, "2026-10-13", "采纳后的进展沿用录制日")
    }
}