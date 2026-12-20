import SwiftUI
import VoiceOSCore

enum MaterialProcessingStage: String, CaseIterable {
    case transcription = "转写"
    case correction = "校正"
    case understanding = "理解"
    case note = "笔记"
}

enum MaterialStageStatus: Equatable {
    case waiting, running, completed, failed, paused, stopped, unknown, unavailable

    var label: String {
        switch self {
        case .waiting: "等待"
        case .running: "进行中"
        case .completed: "完成"
        case .failed: "未完成"
        case .paused: "暂停"
        case .stopped: "已停止"
        case .unknown: "结果待核对"
        case .unavailable: "无记录"
        }
    }

    var symbol: String {
        switch self {
        case .waiting: "clock"
        case .running: "circle.dotted"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        case .paused: "pause.circle"
        case .stopped: "stop.circle"
        case .unknown: "questionmark.circle"
        case .unavailable: "minus.circle"
        }
    }
}

struct MaterialStageTrace {
    let started: ContinuousClock.Instant
    let startedAt: Date
    let attempt: Int
    var source: SourceRecord? = nil
    var ended: ContinuousClock.Instant?
    var status: MaterialStageStatus = .running

    func durationLabel(now: ContinuousClock.Instant) -> String {
        let seconds = max(0, started.duration(to: ended ?? now).components.seconds)
        return (ended != nil && seconds == 0) ? "不足 1 秒" : Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated))
    }
}

extension ControlCenter {
    func measureProcessing<Value>(_ stage: MaterialProcessingStage, sourceIDs: [String],
                                  unpublishedSource: SourceRecord? = nil,
                                  outcome: (Value) -> MaterialStageStatus = { _ in .completed },
                                  _ operation: () async throws -> Value) async rethrows -> Value {
        let sources = Set(sourceIDs).filter { processingTraces[$0]?[stage]?.status != .running }
        let previous = sources.reduce(into: [String: MaterialStageTrace]()) { result, id in
            result[id] = processingTraces[id]?[stage]
        }
        let now = ContinuousClock.now
        let measurementID = UUID()
        let metricsRoot = libraryRoot
        if !sources.isEmpty { ProcessingMetrics.record(metricsRoot, stage.rawValue, "running", id: measurementID) }
        let startedAt = Date()
        var started = processingTraces
        for id in sources {
            let attempt = (previous[id]?.attempt ?? 0) + 1
            started[id, default: [:]][stage] = MaterialStageTrace(started: now, startedAt: startedAt,
                                                                  attempt: attempt, source: unpublishedSource)
        }
        if !sources.isEmpty { processingTraces = started }

        func finish(_ status: MaterialStageStatus) {
            guard !sources.isEmpty else { return }
            let ended = ContinuousClock.now
            ProcessingMetrics.record(metricsRoot, stage.rawValue, String(describing: status), id: measurementID, since: now)
            var updated = processingTraces
            for id in sources {
                if [.waiting, .unavailable, .running].contains(status) {
                    updated[id]?[stage] = previous[id]
                    if updated[id]?.isEmpty == true { updated[id] = nil }
                } else {
                    updated[id]?[stage]?.ended = ended
                    updated[id]?[stage]?.status = status
                }
            }
            let finished = updated.filter { $0.value.values.allSatisfy { $0.ended != nil } }
                .sorted { ($0.value.values.map(\.started).max() ?? now) > ($1.value.values.map(\.started).max() ?? now) }
            for (id, _) in finished.dropFirst(30) { updated[id] = nil }
            processingTraces = updated
        }

        do {
            let result = try await operation()
            finish(outcome(result))
            return result
        } catch {
            finish(error is CancellationError || Task.isCancelled ? .paused : .failed)
            throw error
        }
    }

    func processSourceTranscription(_ sourceID: String, using speech: any SpeechPort, store: VoiceOSStore) async throws {
        guard let source = try await store.sourceRecord(id: sourceID), source.jobState == "queued" else {
            try await store.processTranscriptions(using: speech, sourceIDs: [sourceID])
            return
        }
        let unpublished = sourcePageIndex.recordsByID[sourceID] == nil ? source : nil
        _ = try await measureProcessing(.transcription, sourceIDs: [sourceID], unpublishedSource: unpublished, outcome: { $0 }) {
            try await store.processTranscriptions(using: speech, sourceIDs: [sourceID])
            let status = Self.transcriptionStatus(try await store.sourceRecord(id: sourceID)?.jobState)
            return Task.isCancelled && status != .completed ? .paused : status
        }
    }

    static func transcriptionStatus(_ state: String?) -> MaterialStageStatus {
        switch state {
        case "queued": .waiting
        case "running": .running
        case "completed": .completed
        case "failed", "blocked": .failed
        case "cancelled", "frozen": .paused
        default: .unavailable
        }
    }

    static func processingIntentOutcome(_ state: ExpressionProcessingIntentState) -> MaterialStageStatus {
        switch state {
        case .queued: .waiting
        case .running: .running
        case .completed: .completed
        case .blocked, .rejected: .failed
        case .frozen, .cancelled: .paused
        case .unknown: .unknown
        }
    }

    static func sourceUnderstandingOutcome(_ result: SourceUnderstandingContinuation) -> MaterialStageStatus {
        if result.reused { return .unavailable }
        switch result.state {
        case "completed": return .completed
        case "unknown", "inFlight": return .unknown
        case "cancelled", "frozen", "paused": return .paused
        default: return .failed
        }
    }

    static func processingBatchOutcome(_ state: SegmentedProcessingBatchState) -> MaterialStageStatus {
        switch state {
        case .queued: .waiting
        case .blocked, .rejected: .failed
        case .cancelled, .frozen: .paused
        case .unknown: .unknown
        }
    }
}

struct MaterialProcessingTimeline: View {
    @Environment(\.workspacePalette) private var palette
    @State private var showingAll = false
    let model: ControlCenter
    let intents: [ExpressionProcessingIntentRecord]
    let requests: [RecordingProcessingRequest]
    let reviewSources: [SourceRecord]
    let failedSources: [SourceRecord]
    let openSource: (String) -> Void

    @ViewBuilder var body: some View {
        let recent = model.processingTraces
        let byID = model.sourcePageIndex.recordsByID
        let intentBySource = Dictionary(grouping: intents, by: \.sourceID)
        let waitingIDs = Set(requests.filter { $0.state == "waiting" }.map(\.sourceID))
        let blockedIDs = Set(requests.filter { $0.state == "blocked" }.map(\.sourceID))
        let stoppedIDs = Set(model.recordingRequests.suffix(12).filter { $0.state == "cancelled" }.map(\.sourceID))
        let correctionFailures = Set(reviewSources.map(\.id))
        let pendingTranscription = model.records.filter { ["queued", "running"].contains($0.jobState ?? "") }
        let ids = Set(recent.keys).union(intentBySource.keys).union(waitingIDs).union(blockedIDs)
            .union(correctionFailures).union(failedSources.map(\.id))
            .union(pendingTranscription.map(\.id)).union(stoppedIDs)
        let activeIDs = Set(recent.filter { $0.value.values.contains { $0.status == .running } }.keys)
            .union(pendingTranscription.filter { $0.jobState == "running" }.map(\.id))
            .union(intents.filter { $0.state == .running }.map(\.sourceID))
        let pendingIDs = ids.subtracting(recent.keys).union(waitingIDs).union(blockedIDs)
            .union(correctionFailures).union(failedSources.map(\.id)).union(intentBySource.keys)
        let priority: (String) -> Int = { id in
            if activeIDs.contains(id) { return 0 }
            return pendingIDs.contains(id) ? 1 : 2
        }
        let sorted = ids.compactMap { byID[$0] ?? recent[$0]?[.transcription]?.source }
            .filter { !$0.isTrashed }.sorted { a, b in
            if priority(a.id) != priority(b.id) { return priority(a.id) < priority(b.id) }
            let aTime = recent[a.id]?.values.map(\.startedAt).max() ?? .distantPast
            let bTime = recent[b.id]?.values.map(\.startedAt).max() ?? .distantPast
            return (aTime, a.createdAt, a.id) > (bTime, b.createdAt, b.id)
        }

        if !sorted.isEmpty {
            let shown = Array(sorted.prefix(showingAll ? sorted.count : max(5, activeIDs.count)))
            WorkspaceSettingsCard(title: "材料处理进度") {
                ForEach(shown) { source in
                    let intent = intentBySource[source.id]?.max { $0.updatedAt < $1.updatedAt }
                    let traces = recent[source.id] ?? [:]
                    let audio = ["audio", "video"].contains(source.kind)
                    let job = ControlCenter.transcriptionStatus(source.jobState)
                    let reviewed: MaterialStageStatus = source.transcriptionReview != nil && !source.needsTranscriptionReview
                        ? .completed : correctionFailures.contains(source.id) ? .failed
                        : source.needsTranscriptionReview && waitingIDs.contains(source.id) ? .waiting : .unavailable
                    let understood = intent.map { ControlCenter.processingIntentOutcome($0.state) }
                        ?? (stoppedIDs.contains(source.id) ? .stopped
                            : source.recordingExpression?.state == "completed" ? .completed
                            : blockedIDs.contains(source.id) ? .failed
                            : waitingIDs.contains(source.id) ? .waiting : .unavailable)
                    let note: MaterialStageStatus = switch model.materialNoteStates[source.id] {
                    case .generating: .running
                    case .failed: .failed
                    default: model.materialNotePresence[source.id] == true ? .completed : .unavailable
                    }
                    let stages = MaterialProcessingStage.allCases.filter { audio || $0 == .understanding || $0 == .note }
                    let states: [MaterialProcessingStage: MaterialStageStatus] = [
                        .transcription: job, .correction: reviewed, .understanding: understood, .note: note
                    ]
                    row(source, stages: stages, states: states, traces: traces)
                    if source.id != shown.last?.id { WorkspaceListDivider() }
                }
                if sorted.count > max(5, activeIDs.count) {
                    Button(showingAll ? "收起其他材料" : "显示全部 \(sorted.count) 份材料") { showingAll.toggle() }
                        .buttonStyle(.workspaceQuietCompact)
                }
            }
        }
    }

    private func row(_ source: SourceRecord, stages: [MaterialProcessingStage],
                     states: [MaterialProcessingStage: MaterialStageStatus], traces: [MaterialProcessingStage: MaterialStageTrace]) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 7) {
                if traces.values.contains(where: { $0.status == .running }) {
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        measurements(stages, states: states, traces: traces, now: .now)
                    }
                } else {
                    measurements(stages, states: states, traces: traces, now: .now)
                }
                Button("打开材料", systemImage: "arrow.up.right") { openSource(source.id) }
                    .buttonStyle(.workspaceQuietCompact)
            }
            .padding(.top, 8)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                Text(materialTitle(source)).vosFont(WorkspaceText.rowTitle).lineLimit(1)
                HStack(spacing: 10) {
                    ForEach(stages, id: \.self) { stage in
                        let state = stageStatus(stage, states: states, traces: traces)
                        if stage != stages.first {
                            Rectangle().fill(palette.border).frame(maxWidth: 20).frame(height: 1).accessibilityHidden(true)
                        }
                        Label(stage.rawValue, systemImage: state.symbol)
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(state == .failed ? palette.warning : state == .unavailable ? palette.secondaryText : palette.text)
                            .accessibilityLabel("\(stage.rawValue)，\(state.label)")
                            .help(state.label)
                    }
                }
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityIdentifier("processing.material.\(source.id)")
    }

    private func materialTitle(_ source: SourceRecord) -> String {
        if source.contentTitle == nil, source.origin == "external", ["audio", "video"].contains(source.kind) {
            return URL(fileURLWithPath: source.name).deletingPathExtension().lastPathComponent
        }
        return source.displayTitle
    }

    private func stageStatus(_ stage: MaterialProcessingStage, states: [MaterialProcessingStage: MaterialStageStatus],
                             traces: [MaterialProcessingStage: MaterialStageTrace]) -> MaterialStageStatus {
        let current = states[stage] ?? .unavailable
        if current == .running || traces[stage]?.status == .running { return .running }
        if [.waiting, .stopped].contains(current) { return current }
        return traces[stage]?.status ?? current
    }

    private func measurements(_ stages: [MaterialProcessingStage], states: [MaterialProcessingStage: MaterialStageStatus],
                              traces: [MaterialProcessingStage: MaterialStageTrace], now: ContinuousClock.Instant) -> some View {
        ForEach(stages, id: \.self) { stage in
            HStack {
                Text(stage.rawValue)
                Spacer()
                let status = stageStatus(stage, states: states, traces: traces)
                if status != .unavailable { Text(status.label) }
                if let trace = traces[stage], trace.status == status {
                    if trace.attempt > 1 { Text("第 \(trace.attempt) 次") }
                    Text(trace.durationLabel(now: now)).monospacedDigit()
                } else {
                    Text("无耗时记录")
                }
            }
            .vosFont(WorkspaceText.meta)
            .foregroundStyle(palette.secondaryText)
        }
    }
}
