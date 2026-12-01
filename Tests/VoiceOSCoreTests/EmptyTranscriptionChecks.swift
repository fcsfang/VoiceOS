import XCTest
import AVFoundation
@testable import VoiceOSCore
import VoiceOSPlatform

private struct SilentSpeech: SpeechPort {
    let backendIdentity = "Qwen3-ASR-empty-fixture"
    func transcribe(_ url: URL, locale: String) async throws -> SpeechText {
        SpeechText(text: " \n ")
    }
}

private struct SpeakingSpeech: SpeechPort {
    let backendIdentity = "Qwen3-ASR-empty-fixture"
    let text: String
    func transcribe(_ url: URL, locale: String) async throws -> SpeechText {
        SpeechText(text: text)
    }
}

extension CoreFlowTests {
    private func openStoreForEmptyTranscriptChecks() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }
    private func dictation(_ store: VoiceOSStore) async throws -> String {
        let intent = try await store.beginDictation()
        let format = AVAudioFormat(standardFormatWithSampleRate: 24000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 12000)!
        buffer.frameLength = 12000
        for i in 0..<12000 { buffer.floatChannelData![0][i] = 0.01 * sin(Float(i) * 0.1) }
        do { let file = try AVAudioFile(forWriting: intent.stagingURL, settings: format.settings); try file.write(from: buffer) }
        try await store.sealDictation(sourceID: intent.sourceID)
        return intent.sourceID
    }
    private func sourceRecord(_ store: VoiceOSStore, id: String) async throws -> SourceRecord {
        let sources = try await store.sources()
        return try XCTUnwrap(sources.first { $0.id == id })
    }

    func testEmptyTranscriptMarksJobForReview() async throws {
        let store = try await openStoreForEmptyTranscriptChecks()
        let id = try await dictation(store)
        try await store.processTranscriptions(using: SilentSpeech())
        let record = try await sourceRecord(store, id: id)
        XCTAssertEqual(record.jobState, "blocked")
        XCTAssertEqual(record.error, SourceRecord.emptyTranscriptJobError)
        XCTAssertNil(record.transcript)
        XCTAssertTrue(record.needsEmptyTranscriptionReview)

        // Rechecking the original can enqueue an unassigned job for a source
        // whose selected speech backend already produced an empty result.
        let verified = try await store.reverifySource(id: id)
        XCTAssertTrue(verified)
        let other = try await dictation(store)
        let db = await store.db
        let originalJobs = try db.query("SELECT id FROM jobs WHERE source_id=? AND state='blocked'", [id])
        let originalID = try XCTUnwrap(originalJobs.first?["id"])
        try await store.processTranscriptions(using: SilentSpeech(), sourceIDs: [id])
        let retried = try await sourceRecord(store, id: id)
        XCTAssertTrue(retried.needsEmptyTranscriptionReview)
        let jobs = try db.query("SELECT id,state,attempts FROM jobs WHERE source_id=?", [id])
        XCTAssertEqual(jobs.count, 1)
        XCTAssertEqual(jobs.first?["id"], originalID)
        XCTAssertEqual(jobs.first?["attempts"], "2")

        try await store.processTranscriptions(using: SpeakingSpeech(text: "下一份录音正常完成。"))
        let next = try await sourceRecord(store, id: other)
        XCTAssertEqual(next.jobState, "completed")
        let queued = try await store.queuedTranscriptionSourceIDs()
        XCTAssertTrue(queued.isEmpty)
    }

    func testNonEmptyTranscriptStaysCompleted() async throws {
        let store = try await openStoreForEmptyTranscriptChecks()
        let id = try await dictation(store)
        let text = "我认为检索质量比记忆容量更值得研究。"
        try await store.processTranscriptions(using: SpeakingSpeech(text: text))
        let record = try await sourceRecord(store, id: id)
        XCTAssertEqual(record.jobState, "completed")
        XCTAssertEqual(record.transcript, text)
        XCTAssertNil(record.error)
        XCTAssertFalse(record.needsEmptyTranscriptionReview)

        let db = await store.db
        try db.execute("""
            INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
            SELECT 'duplicate-placeholder',id,version_id,'transcription','pending-local-speech-v1','queued'
            FROM sources WHERE id=?
            """, [id])
        try await store.processTranscriptions(using: SilentSpeech())
        let preserved = try await sourceRecord(store, id: id)
        XCTAssertEqual(preserved.jobState, "completed")
        XCTAssertEqual(preserved.transcriptVersionID, record.transcriptVersionID)
        let queued = try await store.queuedTranscriptionSourceIDs()
        XCTAssertTrue(queued.isEmpty)
    }

    func testBlockedEmptyTranscriptRetriesThroughExistingChannel() async throws {
        let store = try await openStoreForEmptyTranscriptChecks()
        let id = try await dictation(store)
        try await store.processTranscriptions(using: SilentSpeech())
        try await store.retryTranscription(sourceID: id)
        let other = try await dictation(store)
        let text = "重新转写得到的文字。"
        try await store.processTranscriptions(using: SpeakingSpeech(text: text), sourceIDs: [])
        let stillQueued = try await sourceRecord(store, id: id)
        XCTAssertEqual(stillQueued.jobState, "queued")
        try await store.processTranscriptions(using: SpeakingSpeech(text: text), sourceIDs: [id, id])
        let record = try await sourceRecord(store, id: id)
        let unrelated = try await sourceRecord(store, id: other)
        XCTAssertEqual(record.jobState, "completed")
        XCTAssertEqual(record.transcript, text)
        XCTAssertFalse(record.needsEmptyTranscriptionReview)
        XCTAssertEqual(unrelated.jobState, "queued")
        XCTAssertNil(unrelated.transcript)

        let db = await store.db
        try db.execute("""
            INSERT INTO jobs(id,source_id,input_version_id,stage,config,state)
            VALUES('obsolete-queued-job',?,?,'transcription','fixture','queued')
            """, [id, UUID().uuidString])
        let eligible = try await store.queuedTranscriptionSourceIDs()
        XCTAssertEqual(eligible, [other])
        let currentRows = try await store.sourceRecords(ids: [id])
        XCTAssertEqual(currentRows.count, 1)
        XCTAssertEqual(currentRows.first?.jobState, "completed")
        try await store.processTranscriptions(using: SpeakingSpeech(text: text))
        let remaining = try await store.queuedTranscriptionSourceIDs()
        XCTAssertTrue(remaining.isEmpty)
    }

    func testHistoricalCompletedEmptyTranscriptIsIdentifiedAndReplaced() async throws {
        let store = try await openStoreForEmptyTranscriptChecks()
        let id = try await dictation(store)
        try await store.processTranscriptions(using: SpeakingSpeech(text: "第一版文字。"))
        let db = await store.db
        try db.execute("UPDATE transcript_versions SET text='',spans_json='[]' WHERE id=(SELECT current_version_id FROM transcripts WHERE source_id=?)", [id])
        try db.execute("UPDATE transcripts SET text='' WHERE source_id=?", [id])
        let historical = try await sourceRecord(store, id: id)
        XCTAssertEqual(historical.jobState, "completed")
        XCTAssertTrue(historical.needsEmptyTranscriptionReview)
        try await store.retryTranscription(sourceID: id)
        let text = "重新转写恢复的文字。"
        try await store.processTranscriptions(using: SpeakingSpeech(text: text))
        let record = try await sourceRecord(store, id: id)
        XCTAssertEqual(record.jobState, "completed")
        XCTAssertEqual(record.transcript, text)
        XCTAssertFalse(record.needsEmptyTranscriptionReview)
        let history = try await store.transcriptHistory(sourceID: id)
        XCTAssertEqual(history.count, 2)
        XCTAssertEqual(history.first?.text, text)
        XCTAssertTrue(history.first?.isCurrent == true)

        let package = root.appendingPathComponent("empty-transcript-package")
        let restoredRoot = root.appendingPathComponent("restored-empty-transcript")
        try await store.exportPackage(to: package)
        try await VoiceOSStore.restorePackage(from: package, to: restoredRoot, inspector: NativeMediaInspector())
        let restored = try VoiceOSStore(root: restoredRoot, inspector: NativeMediaInspector())
        try await restored.recover()
        let restoredRecord = try await sourceRecord(restored, id: id)
        let restoredHistory = try await restored.transcriptHistory(sourceID: id)
        XCTAssertEqual(restoredRecord.transcript, text)
        XCTAssertEqual(restoredHistory.map(\.id), history.map(\.id))
        XCTAssertEqual(restoredHistory.map(\.text), [text, ""])
        XCTAssertTrue(restoredHistory.first?.isCurrent == true)
    }
}
