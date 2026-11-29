import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

private struct FakeKeyResultSuggestionPort: KeyResultSuggestionPort {
    let configuration = ModelConfiguration(provider: "fixture", model: "key-result-suggestion",
                                           promptVersion: "v1", schemaVersion: "v1", destination: .local)
    let proposals: [KeyResultSuggestionProposal]
    func suggest(_ input: KeyResultSuggestionInput) async throws -> [KeyResultSuggestionProposal] { proposals }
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
        let goal = try await addGoal(store, title: "季度储蓄计划")
        try await store.setGoalPeriod(goalID: goal.id, startDay: "2020-01-01", endDay: "2030-12-31")
        let keyResult = try await store.addKeyResult(goalID: goal.id, title: "存下的钱", kind: .numeric, unit: "元",
                                                     startValue: "0", targetValue: "1000")
        let sourceID = try await store.recordUserExpression(text)
        _ = try await store.setSourceLocalOnly(sourceID: sourceID, expectedVersion: 1, localOnly: false)
        let source = try await store.sourceRecord(id: sourceID)
        let version = try XCTUnwrap(source?.transcriptVersionID)
        _ = try await store.saveMaterialNote(memberSourceIDs: [sourceID], note: note("存钱进展"),
                                             transcriptVersions: [sourceID: version], modelIdentity: "fixture")
        return (sourceID, version, keyResult)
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
}