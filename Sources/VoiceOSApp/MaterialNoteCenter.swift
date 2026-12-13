import Foundation
import SwiftUI
import VoiceOSCore

/// Note generation state for one entry material, read by the material page.
enum MaterialNoteState: Equatable {
    case idle
    case unavailable(String)
    case generating
    case failed(String)
}

/// One generation run per expression; owning the registry entry means owning
/// the state writes for that source, so a vanished view cannot strand it.
struct MaterialNoteRun {
    let token: UUID
    let force: Bool
    let entrySourceID: String
    let task: Task<Void, Never>
}

/// One expression's note: readiness and permission gates, one in-flight
/// attempt per entry material, and a stale-result guard keyed on the member
/// transcript versions and policy versions captured before the model call.
extension ControlCenter {
    func setNoteReading(_ key: String, state: SourceReadingState, whenUnread: Bool = false) async {
        guard let store else { return }
        do {
            let actual = try await store.setNoteReadingState(expressionKey: key, state: state, whenUnread: whenUnread)
            if noteReadingStates[key] != actual { noteReadingStates[key] = actual }
        } catch {
            status = "无法更新阅读状态：" + error.localizedDescription
        }
    }

    /// Concurrent callers join the run in flight instead of starting a second
    /// model call. A forced request that joined a non-forced run starts its
    /// own run once that run finishes.
    func requestMaterialNote(sourceID: String, force: Bool = false, replacingEdited revisionID: String? = nil) async {
        // 单飞按「一篇笔记」键控：同一表达从任一分段进入都加入同一次运行。
        let memberIDs = independentNoteMemberIDs(sourceID: sourceID)
        let runKey = VoiceOSStore.materialNoteExpressionKey(memberIDs)
        if let run = Self.materialNoteRuns[runKey] {
            await run.task.value
            guard !Task.isCancelled else { return }
            if run.entrySourceID != sourceID, let state = materialNoteStates[run.entrySourceID] {
                materialNoteStates[sourceID] = state
            }
            guard force, !run.force else { return }
            guard Self.materialNoteRuns[runKey] == nil else { return }
        }
        guard !Task.isCancelled else { return }
        let token = UUID()
        let task = Task { await self.runMaterialNoteRequest(sourceID: sourceID, memberIDs: memberIDs, runKey: runKey, token: token, force: force, replacingEdited: revisionID) }
        Self.materialNoteRuns[runKey] = MaterialNoteRun(token: token, force: force, entrySourceID: sourceID, task: task)
        await task.value
        if Self.materialNoteRuns[runKey]?.token == token { Self.materialNoteRuns[runKey] = nil }
    }

    private func runMaterialNoteRequest(sourceID: String, memberIDs: [String], runKey: String, token: UUID,
                                        force: Bool, replacingEdited revisionID: String?) async {
        guard let store else { materialNoteStates[sourceID] = .unavailable("资料库尚未打开"); return }
        do {
            let base = try await store.latestMaterialNote(memberSourceIDs: memberIDs)
            if let base, base.note.manuallyEdited == true, base.id != revisionID {
                materialNoteStates[sourceID] = .idle
                materialNotePresence[sourceID] = true
                return
            }
            guard let port = textModels?.note else { materialNoteStates[sourceID] = .unavailable("文本模型未配置"); return }
            let catalog = Dictionary(try await store.sources().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            if let reason = MaterialNoteGating.unavailableReason(memberIDs: memberIDs, catalog: catalog) {
                materialNoteStates[sourceID] = .unavailable(reason)
                return
            }
            let members = memberIDs.compactMap { catalog[$0] }
            let versions = MaterialNoteGating.transcriptVersions(memberIDs: memberIDs, catalog: catalog)
            if !force, let stored = base,
               await store.materialNoteIsCurrent(stored, currentTranscriptVersions: versions) {
                materialNoteStates[sourceID] = .idle
                materialNotePresence[sourceID] = true
                return
            }
            // 单飞已由 run 注册表保证；确认确实需要生成后才进入 generating，
            // 打开已有笔记的材料不再先闪一次生成态。
            materialNoteStates[sourceID] = .generating
            defer { materialNoteDrafts.removeValue(forKey: runKey) }
            let snapshots = members.map(MaterialNoteMemberSnapshot.init)
            let noteMembers = members.map { record in
                MaterialNoteMember(sourceID: record.id, title: record.displayTitle,
                                   transcriptVersionID: record.transcriptVersionID,
                                   transcript: record.transcript ?? "",
                                   spans: materialNoteSpans(for: record),
                                   origin: record.origin, speaker: record.speaker)
            }
            // 板上可引用的行动与观点快照：模型只能引用这些 id，不能发明。
            let memberSet = Set(memberIDs)
            var claimRefs: [NoteBoardClaimRef] = [], seenClaims = Set<String>()
            var allClaims: [String: CandidateClaim] = [:]
            for sourceID in memberIDs {
                for claim in currentClaimsBySource[sourceID] ?? [] {
                    guard claim.validity == "current", claim.reviewState != "rejected", seenClaims.insert(claim.id).inserted else { continue }
                    allClaims[claim.id] = claim
                    claimRefs.append(NoteBoardClaimRef(id: claim.id, statement: claim.statement))
                }
            }
            var seenActions = Set<String>()
            let actionRefs = actionRecords.compactMap { record -> NoteBoardActionRef? in
                guard record.validity == "current", record.state != "dismissed",
                      seenActions.insert(record.id).inserted,
                      let claim = allClaims[record.claimID],
                      !memberSet.isDisjoint(with: Set(claim.references.map(\.sourceID))) else { return nil }
                return NoteBoardActionRef(id: record.id, title: record.title, state: record.state)
            }
            let recordingContexts = memberIDs.compactMap {
                MaterialNoteGating.recordingContext(sourceID: $0, catalog: catalog)
            }.filter { memberSet.contains($0.externalSourceID) }
            let saved = try await measureProcessing(.note, sourceIDs: memberIDs,
                                                       outcome: { $0 == nil ? .failed : .completed }) {
                let note = try await port.writeNote(MaterialNoteRequest(members: noteMembers,
                    recordingContexts: recordingContexts, actions: actionRefs, claims: claimRefs)) { [weak self] paragraphs in
                        await self?.showNoteDraft(paragraphs, runKey: runKey, token: token)
                    }
                try Task.checkCancellation()
                let identity = port.identity
                // 快照比对与保存同在一个 actor 回合内，校验后到落库之间不会再有
                // 转写或许可变化挤进来。
                return try await store.saveMaterialNote(
                    memberSourceIDs: memberIDs, note: note, transcriptVersions: versions,
                    modelIdentity: identity.provider + " / " + identity.model + " / " + identity.promptVersion + " / " + identity.schemaVersion,
                    ifMembersStillMatch: snapshots, replacing: base?.id)
            }
            // 新笔记立刻进入首页缓存，生成后第一次返回首页就能用笔记标题渲染。
            if let saved { materialNoteRows[VoiceOSStore.materialNoteExpressionKey(memberIDs)] = saved }
            if saved != nil { materialNotePresence[sourceID] = true }
            if let saved {
                materialNoteDidSave()
                analyzeReading(saved)
            }
            materialNoteStates[sourceID] = saved == nil ? .failed("材料在生成期间有变化，请重试") : .idle
        } catch is CancellationError {
            materialNoteStates[sourceID] = .idle
        } catch {
            materialNoteStates[sourceID] = .failed(Self.materialNoteFailureMessage(error))
        }
    }

    func restoreReadingGuide(_ note: StoredMaterialNote) async {
        guard let store, readingGuides[note.id] == nil else { return }
        do {
            if let guide = try await store.readingGuide(for: note.id), readingGuides[note.id] == nil {
                readingGuides[note.id] = guide
            }
        } catch {
            readingFailures[note.id] = "无法读取保存的重点和路标，可重新分析"
        }
    }

    func analyzeReading(_ note: StoredMaterialNote) {
        guard let store, let port = textModels?.note else {
            readingFailures[note.id] = "请先在设置中配置文本模型"
            return
        }
        guard readingAnalyses.insert(note.id).inserted else { return }
        readingFailures[note.id] = nil
        Task {
            defer { readingAnalyses.remove(note.id) }
            do {
                let guide = try await store.analyzeReading(note, using: port)
                readingGuides[note.id] = guide
            } catch {
                readingFailures[note.id] = Self.materialNoteFailureMessage(error)
            }
        }
    }

    private func showNoteDraft(_ paragraphs: [String], runKey: String, token: UUID) {
        guard !Task.isCancelled, Self.materialNoteRuns[runKey]?.token == token,
              materialNoteDrafts[runKey] != paragraphs else { return }
        materialNoteDrafts[runKey] = paragraphs
    }

    /// 笔记首页的批量整理：每份先补做完整转写核对，再生成笔记；单份失败不阻断其余。
    func generateNotesSequentially(_ records: [SourceRecord]) async {
        guard !records.isEmpty else { return }
        guard modelConfigured else { status = "文本模型未配置，无法整理"; return }
        guard !fullRecordingBusy, organizingSourceID == nil else {
            status = "有整理任务正在进行，稍后再试"
            return
        }
        var made = 0, blocked = 0, failed = 0
        for (index, record) in records.enumerated() {
            status = "正在整理第 \(index + 1)/\(records.count) 份：\(record.displayTitle)"
            // 一篇笔记可能由本人录音与配对节目轨共同构成；门控要求每个成员都完成核对，
            // 只核对被选中的本人材料会让配对成员把笔记永远挡在门外。
            var reviewsNeeded: [String] = record.needsTranscriptionReview ? [record.id] : []
            var memberTitles: [String: String] = [record.id: record.displayTitle]
            if let store, let catalog = try? await store.sources() {
                let byID = Dictionary(catalog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let members = materialNoteMemberIDs(sourceID: record.id)
                for memberID in members where memberID != record.id { memberTitles[memberID] = byID[memberID]?.displayTitle }
                reviewsNeeded = members.filter { memberID in
                    memberID == record.id ? record.needsTranscriptionReview : byID[memberID]?.needsTranscriptionReview == true
                }
            }
            if !reviewsNeeded.isEmpty {
                var reviewFailure: String?
                for memberID in reviewsNeeded {
                    let name = memberTitles[memberID] ?? "配对成员"
                    transcriptReviewStatus = "第 \(index + 1)/\(records.count) 份 · 正在核对完整转写：\(name)"
                    do { try await ensureTranscriptReviewed(sourceID: memberID, retry: true) }
                    catch {
                        reviewFailure = "「\(name)」核对未完成：" + error.localizedDescription
                        break
                    }
                }
                if let reviewFailure {
                    failed += 1
                    transcriptReviewStatus = reviewFailure
                    continue
                }
            }
            await requestMaterialNote(sourceID: record.id)
            if let state = materialNoteStates[record.id] {
                switch state {
                case .idle:
                    if materialNotePresence[record.id] == true {
                        made += 1
                        // 生成笔记就是这份材料被处理完：从待处理里移出，下一批继续往前推进。
                        if let store { try? await store.setSourceReadingState(sourceID: record.id, state: .read) }
                    } else { failed += 1 }
                case .unavailable(let reason):
                    blocked += 1
                    status = "「\(record.displayTitle)」暂不能整理：" + reason
                case .generating, .failed:
                    failed += 1
                }
            } else { failed += 1 }
        }
        status = "已整理成笔记 \(made) 份"
            + (blocked > 0 ? "，\(blocked) 份被门控挡住" : "")
            + (failed > 0 ? "，\(failed) 份未完成" : "")
        await refresh()
    }

    @MainActor private static var materialNoteRuns: [String: MaterialNoteRun] = [:]

    /// The newest saved note for the expression that contains this material,
    /// with currentness judged against the member versions in the library now.
    func materialNoteForDisplay(sourceID: String, expressionKey: String? = nil) async -> (note: StoredMaterialNote, isCurrent: Bool)? {
        guard let store else { return nil }
        let independentIDs = expressionKey.map { $0.split(separator: "|").map(String.init) } ?? independentNoteMemberIDs(sourceID: sourceID)
        do {
            let independent = try await store.latestMaterialNote(memberSourceIDs: independentIDs)
            let legacyIDs = legacyNoteMemberIDs(sourceID: sourceID)
            let legacy = if expressionKey == nil, independent == nil, let legacyIDs {
                try await store.latestMaterialNote(memberSourceIDs: legacyIDs)
            } else {
                nil as StoredMaterialNote?
            }
            guard let stored = independent ?? legacy else {
                materialNotePresence[sourceID] = false
                return nil
            }
            let memberIDs = independent != nil ? independentIDs : legacyIDs ?? independentIDs
            materialNotePresence[sourceID] = true
            materialNoteRows[stored.expressionKey] = stored
            let catalog = Dictionary(try await store.sourceRecords(ids: memberIDs).map { ($0.id, $0) },
                                     uniquingKeysWith: { first, _ in first })
            let current = await store.materialNoteIsCurrent(stored, currentTranscriptVersions: MaterialNoteGating.transcriptVersions(memberIDs: memberIDs, catalog: catalog))
            return (stored, current)
        } catch { return nil }
    }

    func materialNoteMemberIDs(sourceID: String) -> [String] {
        let ids = independentNoteMemberIDs(sourceID: sourceID)
        if materialNoteRows[VoiceOSStore.materialNoteExpressionKey(ids)] == nil,
           let legacy = legacyNoteMemberIDs(sourceID: sourceID) { return legacy }
        return ids
    }

    func independentNoteMemberIDs(sourceID: String) -> [String] {
        if let pair = MaterialNoteGating.recordingContext(sourceID: sourceID, catalog: sourcePageIndex.recordsByID) {
            return [sourceID, pair.externalSourceID]
        }
        return [sourceID]
    }

    private func legacyNoteMemberIDs(sourceID: String) -> [String]? {
        guard let expression = sourcePageIndex.expression(for: sourceID), expression.sourceIDs.count > 1 else { return nil }
        return expression.sourceIDs + (expression.externalVersions ?? [:]).keys.sorted()
    }

    private func materialNoteSpans(for record: SourceRecord) -> [MaterialNoteSpan] {
        guard let transcript = record.transcript else { return [] }
        let scalars = Array(transcript.unicodeScalars)
        return record.spans.compactMap { span in
            guard span.textStart >= 0, span.textStart < span.textEnd, span.textEnd <= scalars.count else { return nil }
            return MaterialNoteSpan(id: span.id, startMS: span.startMS, endMS: span.endMS,
                                    text: String(String.UnicodeScalarView(scalars[span.textStart..<span.textEnd])),
                                    textRange: span.textStart..<span.textEnd)
        }
    }

    private static func materialNoteFailureMessage(_ error: Error) -> String {
        if case ModelPortFailure.rejected(let reason, _, _) = error { return reason }
        return error.localizedDescription
    }
}

// MARK: - 笔记进展建议

/// 笔记详情里的进展建议区。聚合该笔记各成员来源的待采纳建议，旧值在每次读取时
/// 从 store 派生；采纳或忽略后重新读取。没有建议也没有分析失败时整体不占位。
struct KeyResultSuggestionsSection: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var model: ControlCenter
    let sourceID: String
    let openSource: (String) -> Void

    @State private var suggestions: [KeyResultSuggestionRecord] = []
    @State private var currents: [String: KeyResultCurrent] = [:]
    @State private var loaded = false
    @State private var readError: String?
    @State private var actionError: String?
    @State private var busyID: String?
    @State private var editingID: String?
    @State private var editValue = ""
    @State private var editStatus: KeyResultStatus = .open
    @State private var editBaseline: KeyResultCurrent?
    @State private var retrying = false

    private var memberIDs: [String] { model.materialNoteMemberIDs(sourceID: sourceID) }
    private var shownError: String? { actionError ?? readError }
    private var memberFailure: String? {
        memberIDs.compactMap { model.keyResultSuggestionFailures[$0] }.first
    }
    private var reloadKey: String {
        sourceID + "|" + String(model.materialNotesRevision) + "|" + String(model.keyResultSuggestionsRevision)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if loaded, !suggestions.isEmpty {
                suggestionCard
            } else if loaded, retrying || shownError != nil || memberFailure != nil {
                failureCard
            } else {
                // 空宿主不会启动 .task；零尺寸占位让首次加载也能触发。
                Color.clear.frame(height: 0)
            }
        }
        .task(id: reloadKey) { await load() }
    }

    // MARK: 建议区

    private var suggestionCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceSectionHeading(title: "进展建议", count: "\(suggestions.count) 条") {
                retryControl
            }
            if retrying { retryingRow.padding(.top, 8) }
            if let shownError {
                WorkspaceNoticeText(message: shownError, severity: .danger)
                    .padding(.top, 8)
            } else if let memberFailure {
                WorkspaceNoticeText(message: memberFailure, severity: .warning)
                    .padding(.top, 8)
            }
            ForEach(suggestions) { suggestion in
                if suggestion.id != suggestions.first?.id { WorkspaceListDivider() }
                suggestionRow(suggestion)
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private var failureCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceSectionHeading(title: "进展建议") { retryControl }
            if retrying {
                retryingRow
            } else if let message = shownError ?? memberFailure {
                WorkspaceNoticeText(message: message, severity: .warning)
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private var retryControl: some View {
        Button("重新分析") { retry() }
            .buttonStyle(.workspaceQuietCompact)
            .disabled(retrying || busyID != nil)
            .help("按当前校正稿重新分析这份笔记的进展")
            .accessibilityLabel("重新分析这份笔记的进展建议")
    }

    private var retryingRow: some View {
        HStack(spacing: 9) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text("正在重新分析这份笔记的进展建议…")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: 单条建议

    private func suggestionRow(_ suggestion: KeyResultSuggestionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(suggestion.keyResultTitle)
                    .vosFont(WorkspaceText.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let observed = observedLabel(suggestion) {
                    Text(observed).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
                }
            }
            valueChangeLine(suggestion)
            Text(suggestion.reason)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
            quoteView(suggestion)
            if editingID == suggestion.id {
                editorView(suggestion)
            } else {
                actionRow(suggestion)
            }
        }
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func valueChangeLine(_ suggestion: KeyResultSuggestionRecord) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(currentText(suggestion))
                .vosFont(WorkspaceText.body, monospacedDigit: suggestion.keyResultKind == .numeric)
            Image(systemName: "arrow.right")
                .vosFont(WorkspaceText.caption.size, weight: .semibold)
                .foregroundStyle(palette.tertiaryText)
                .accessibilityHidden(true)
            Text(suggestedText(suggestion))
                .vosFont(WorkspaceText.body, monospacedDigit: suggestion.keyResultKind == .numeric)
                .foregroundStyle(palette.accent)
            Spacer(minLength: 0)
        }
        .help("旧值 → 建议值")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("当前 " + currentText(suggestion) + "，建议 " + suggestedText(suggestion))
    }

    private func quoteView(_ suggestion: KeyResultSuggestionRecord) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1)
                .fill(palette.secondaryText.opacity(0.25))
                .frame(width: 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 6) {
                Text("「" + suggestion.quote + "」")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .lineSpacing(2)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    if model.sourcePageIndex.recordsByID[suggestion.sourceID] != nil {
                        Button("查看原话") { openSource(suggestion.sourceID) }
                            .buttonStyle(.workspaceQuietCompact)
                            .accessibilityLabel("查看这条建议的原话")
                    }
                    if let (record, start, end) = playableSpan(suggestion) {
                        Button("回听原话") {
                            Task { _ = await model.playSpan(record, milliseconds: start, endMilliseconds: end) }
                        }
                        .buttonStyle(.workspaceQuietCompact)
                        .accessibilityLabel("回听这条建议的原话")
                    }
                }
            }
        }
        .padding(.leading, 2)
    }

    private func actionRow(_ suggestion: KeyResultSuggestionRecord) -> some View {
        HStack(spacing: 8) {
            Button("采纳") { adopt(suggestion) }
                .buttonStyle(.workspaceSecondaryCompact)
                .disabled(busyID != nil || retrying)
                .accessibilityLabel("采纳这条进展建议")
            Button("编辑") { beginEditing(suggestion) }
                .buttonStyle(.workspaceQuietCompact)
                .disabled(busyID != nil || retrying)
                .accessibilityLabel("编辑后采纳这条进展建议")
            Button("忽略") { dismiss(suggestion) }
                .buttonStyle(.workspaceQuietCompact)
                .disabled(busyID != nil || retrying)
                .accessibilityLabel("忽略这条进展建议")
            Spacer(minLength: 0)
            if busyID == suggestion.id {
                ProgressView().controlSize(.small).accessibilityHidden(true)
            }
        }
    }

    private func editorView(_ suggestion: KeyResultSuggestionRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            switch suggestion.keyResultKind {
            case .numeric:
                TextField("新的数值", text: $editValue)
                    .workspaceFieldSurface()
                    .disabled(busyID != nil)
                    .accessibilityLabel("采纳时使用的数值")
                if KeyResult.normalizeDecimal(editValue) == nil {
                    WorkspaceNoticeText(message: "请输入数字，例如 3 或 3.5。", severity: .danger)
                }
            case .status:
                Picker("完成状态", selection: $editStatus) {
                    Text("未完成").tag(KeyResultStatus.open)
                    Text("已完成").tag(KeyResultStatus.done)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(busyID != nil)
            }
            HStack(spacing: 8) {
                Button("取消") { editingID = nil }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .disabled(busyID != nil)
                Spacer(minLength: 0)
                Button("保存并采纳") { adopt(suggestion, edited: true) }
                    .buttonStyle(.workspacePrimary)
                    .disabled(busyID != nil || !editValid(suggestion))
                    .accessibilityLabel("保存并采纳这条进展建议")
            }
        }
    }

    private func editValid(_ suggestion: KeyResultSuggestionRecord) -> Bool {
        suggestion.keyResultKind == .numeric ? KeyResult.normalizeDecimal(editValue) != nil : true
    }

    // MARK: 读取与操作

    @MainActor
    private func load() async {
        guard let store = model.store else { return }
        let members = memberIDs
        var found: [KeyResultSuggestionRecord] = []
        var failure: String?
        for id in members {
            if Task.isCancelled { return }
            do {
                found += try await store.pendingSuggestions(sourceID: id)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        if Task.isCancelled { return }
        found.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        var values: [String: KeyResultCurrent] = [:]
        for keyResultID in Set(found.map(\.keyResultID)) {
            if Task.isCancelled { return }
            do {
                values[keyResultID] = try await store.currentValue(keyResultID: keyResultID)
            } catch {
                if failure == nil { failure = error.localizedDescription }
            }
        }
        if Task.isCancelled { return }
        suggestions = found
        currents = values
        loaded = true
        readError = failure
    }

    private func beginEditing(_ suggestion: KeyResultSuggestionRecord) {
        editBaseline = currents[suggestion.keyResultID]
        editingID = suggestion.id
        editValue = suggestion.suggestedNumericValue ?? ""
        editStatus = suggestion.suggestedStatusValue ?? .open
        actionError = nil
    }

    private func adopt(_ suggestion: KeyResultSuggestionRecord, edited: Bool = false) {
        guard busyID == nil, let store = model.store else { return }
        let expectedCurrent = edited ? editBaseline : nil
        guard !edited || expectedCurrent != nil else {
            actionError = "请重新打开编辑，获取当前确认值"
            return
        }
        let numeric: String?
        let status: KeyResultStatus?
        switch suggestion.keyResultKind {
        case .numeric:
            let raw = edited ? editValue : (suggestion.suggestedNumericValue ?? "")
            guard let value = KeyResult.normalizeDecimal(raw) else {
                actionError = "采纳的数值不合法"
                return
            }
            numeric = value
            status = nil
        case .status:
            let chosen: KeyResultStatus? = edited ? editStatus : suggestion.suggestedStatusValue
            guard let chosen else {
                actionError = "建议缺少完成状态"
                return
            }
            numeric = nil
            status = chosen
        }
        busyID = suggestion.id
        actionError = nil
        Task {
            defer { busyID = nil }
            do {
                _ = try await store.adoptSuggestion(id: suggestion.id, editedNumericValue: numeric, editedStatus: status,
                                                    expectedCurrent: expectedCurrent)
                editingID = nil
                await load()
            } catch {
                editingID = nil
                actionError = error.localizedDescription
                await load()
            }
        }
    }

    private func dismiss(_ suggestion: KeyResultSuggestionRecord) {
        guard busyID == nil, let store = model.store else { return }
        busyID = suggestion.id
        actionError = nil
        Task {
            defer { busyID = nil }
            do {
                try await store.dismissSuggestion(id: suggestion.id)
                if editingID == suggestion.id { editingID = nil }
                await load()
            } catch {
                actionError = error.localizedDescription
                await load()
            }
        }
    }

    private func retry() {
        guard !retrying else { return }
        retrying = true
        actionError = nil
        let members = memberIDs
        Task {
            defer { retrying = false }
            do {
                try await model.retryKeyResultSuggestions(sourceIDs: members)
            } catch {
                actionError = error.localizedDescription
            }
            await load()
        }
    }

    // MARK: 文案

    private func observedLabel(_ suggestion: KeyResultSuggestionRecord) -> String? {
        guard let date = TimestampFormatting.dayDate(suggestion.observedDay) else { return nil }
        return "观测 " + WorkspaceDateLabels.relativeDay(date)
    }

    private func currentText(_ suggestion: KeyResultSuggestionRecord) -> String {
        let current = currents[suggestion.keyResultID]
        switch suggestion.keyResultKind {
        case .numeric: return Self.numericText(current?.numericValue, unit: suggestion.unit)
        case .status: return Self.statusText(current?.statusValue)
        }
    }

    private func suggestedText(_ suggestion: KeyResultSuggestionRecord) -> String {
        switch suggestion.keyResultKind {
        case .numeric: return Self.numericText(suggestion.suggestedNumericValue, unit: suggestion.unit)
        case .status: return Self.statusText(suggestion.suggestedStatusValue)
        }
    }

    private static func numericText(_ value: String?, unit: String?) -> String {
        let text = value ?? "—"
        guard let unit, !unit.isEmpty else { return text }
        return text + " " + unit
    }

    private static func statusText(_ status: KeyResultStatus?) -> String {
        (status ?? .open) == .done ? "已完成" : "未完成"
    }

    private func playableSpan(_ suggestion: KeyResultSuggestionRecord) -> (SourceRecord, Int, Int)? {
        guard let record = model.sourcePageIndex.recordsByID[suggestion.sourceID],
              record.transcriptVersionID == suggestion.transcriptVersionID,
              ["audio", "video"].contains(record.kind),
              let spanID = suggestion.spanID,
              let span = record.spans.first(where: { $0.id == spanID }),
              let start = span.startMS, let end = span.endMS else { return nil }
        return (record, start, end)
    }
}
