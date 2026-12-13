import AppKit
import Foundation
import SwiftUI
import VoiceOSCore

private struct NoteEvidenceControl: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    @State private var hovered = false
    @FocusState private var focused: Bool

    let evidence: MaterialNote.Anchor?
    let open: ((MaterialNote.Anchor) -> Void)?

    func body(content: Content) -> some View {
        if let evidence, let open {
            let label = evidence.spanID == nil ? "查看原文" : "查看这一段原文"
            content
                .padding(.trailing, 28)
                .overlay(alignment: .topTrailing) {
                    Button {
                        open(evidence)
                    } label: {
                        Image(systemName: "text.quote")
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspaceHoverHighlight()
                    .opacity(hovered || focused ? 1 : 0.16)
                    .focused($focused)
                    .help(label)
                    .accessibilityLabel(label)
                    .accessibilityIdentifier("note.paragraph.source")
                }
                .onHover { hovered = $0 }
        } else {
            content
        }
    }
}

private struct MaterialNoteReadKey: Hashable {
    let sourceID: String
    let transcriptVersionID: String?
    let policyVersion: Int
    let state: String
    let revision: Int
    let members: [String]
}

private struct MaterialNoteRequestKey: Hashable {
    let sourceID: String
    let members: [String]
}

private struct MaterialNoteDisplay: Equatable {
    let note: StoredMaterialNote
    let isCurrent: Bool
    let blocks: [NoteBlock]
    let readingAnchors: [String]

    let passages: [NoteReadingPassage]

    init(note: StoredMaterialNote, isCurrent: Bool) {
        self.note = note
        self.isCurrent = isCurrent
        blocks = NoteBoardAdapting.blocks(for: note.note)
        passages = NoteReadingPassage.passages(in: note.note)
        readingAnchors = ["note.title"] + passages.map(\.anchor)
    }
}

private struct NoteReadingPositionProbe: ViewModifier {
    struct Position: Equatable, Sendable {
        let noteID: String
        let hasReachedTop: Bool
    }

    // Match the restored paragraph's top alignment, with a small layout tolerance.
    private static let topTolerance: CGFloat = 8

    let noteID: String
    let update: (Position) -> Void

    func body(content: Content) -> some View {
        content.onGeometryChange(for: Position.self) { proxy in
            Position(noteID: noteID, hasReachedTop: proxy.frame(in: .scrollView(axis: .vertical)).minY <= Self.topTolerance)
        } action: { position in
            update(position)
        }
    }
}

private struct HistoryConnectorAnchors: PreferenceKey {
    enum Endpoint: Hashable {
        case paragraph(String)
        case card(String)
        case articleViewport
        case listViewport
    }

    static let defaultValue: [Endpoint: Anchor<CGRect>] = [:]

    static func reduce(value: inout [Endpoint: Anchor<CGRect>], nextValue: () -> [Endpoint: Anchor<CGRect>]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

enum NoteSidebarTab: String, Hashable {
    case history = "历史批注"
    case discussion = "AI 讨论"
}

/// Article-shaped reading surface for one expression's saved note. The center
/// owns generation and persistence; this view only reads the newest revision,
/// keeps it current against member transcript versions, and renders the note as
/// an article. Paragraph evidence opens the corresponding material and original
/// transcript position.
struct MaterialNoteReadingView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.vosTextScale) private var textScale
    @ObservedObject var model: ControlCenter
    let source: SourceRecord
    var expressionKey: String? = nil
    var openSource: (String) -> Void = { _ in }
    var openSourceAnchor: ((MaterialNote.Anchor) -> Void)? = nil
    var openTask: (String) -> Void = { _ in }
    var openDiscussion: (String) -> Void = { _ in }
    var openHistoryNote: ((String, String?) -> Void)? = nil
    var backToNotes: (() -> Void)? = nil
    var relatedActions: [ActionRecord] = []
    var relatedDiscussions: [ConversationRecord] = []
    @Binding var hasNote: Bool
    var sidebar: Binding<NoteSidebarTab?>? = nil
    var discussionPanel: AnyView? = nil
    var discussParagraph: ((String) -> Void)? = nil
    var materialReadingWidth: CGFloat? = nil
    private var materialReader: Bool { materialReadingWidth != nil }

    @State private var display: MaterialNoteDisplay?
    private var editing: MaterialNoteEditDraft? { model.materialNoteEdits[positionKey] }
    @FocusState private var focusedEditField: String?
    @State private var replacement: StoredMaterialNote?
    @State private var requested = false
    @State private var loadedOnce = false
    @AppStorage("voiceos.note.annotations.visible") private var annotationsVisible = true
    @State private var probeBox = NoteReadingProbeBox()
    @State private var hasRestored = false
    @State private var boardNotice: String?
    @State private var historyResult: NoteHistoryResult?
    @State private var historyRun = false
    @State private var historyNotice: String?
    @State private var historySelection: String?
    private var historyPresented: Bool { sidebar?.wrappedValue == .history }
    @State private var readingSelection = NoteReadingSelection()
    @State private var readerOpen = false
    @State private var currentPassage = 0
    @State private var focusedPassage: String?
    @State private var viewportHeight: CGFloat = 0
    @AppStorage("voiceos.note.reading.highlights") private var highlights = true
    @AppStorage("voiceos.note.reading.signs") private var signs = true
    @State private var articlePosition = ScrollPosition(edge: .top)

    private var catalog: [String: SourceRecord] { model.sourcePageIndex.recordsByID }
    private var expression: RecordingExpression? { model.sourcePageIndex.expression(for: source.id) }
    private var memberIDs: [String] {
        if let note = display?.note { return NoteHistoryMemory.members(note) }
        return model.materialNoteMemberIDs(sourceID: source.id)
    }
    private var memberRecords: [SourceRecord] { memberIDs.compactMap { catalog[$0] } }
    private var isLegacyCombinedNote: Bool {
        guard let note = display?.note else { return false }
        return NoteHistoryMemory.members(note).filter { catalog[$0]?.origin == "user" }.count > 1
    }
    private var noteState: MaterialNoteState? { model.materialNoteStates[source.id] }
    private var waitsForMaterialReview: Bool {
        materialReader && memberRecords.contains(where: \.hasProvisionalRecordingTranscript)
    }

    // Policy and local-only changes also matter: they can unblock or block the
    // next attempt even when no transcript changed.
    private var memberSignature: [String] {
        memberIDs.map { id in
            guard let record = catalog[id] else { return id + "|missing" }
            return id + "|" + (record.transcriptVersionID ?? "") + "|" + String(record.policyVersion) + "|" + (record.localOnly ? "local" : "cloud")
        }
    }

    private var readKey: MaterialNoteReadKey {
        MaterialNoteReadKey(sourceID: source.id, transcriptVersionID: source.transcriptVersionID,
                            policyVersion: source.policyVersion, state: Self.stateToken(noteState),
                            revision: model.materialNotesRevision, members: memberSignature)
    }

    private var requestKey: MaterialNoteRequestKey {
        MaterialNoteRequestKey(sourceID: source.id, members: memberSignature)
    }

    var body: some View {
        let history = historyPresented ? orderedHistory : []
        Group {
            if let backToNotes {
                HStack(spacing: 0) {
                    articleScroll(history: history, backToNotes: backToNotes)
                    .transformAnchorPreference(key: HistoryConnectorAnchors.self, value: .bounds) { value, anchor in
                        if !history.isEmpty { value[.articleViewport] = anchor }
                    }
                    if let sidebar, sidebar.wrappedValue != nil {
                        Divider()
                        VStack(spacing: 0) {
                            Picker("侧栏", selection: Binding(
                                get: { sidebar.wrappedValue ?? .history },
                                set: { sidebar.wrappedValue = $0 }
                            )) {
                                Text("历史批注").tag(NoteSidebarTab.history)
                                Text("AI 讨论").tag(NoteSidebarTab.discussion)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .padding(WorkspaceMetrics.containerPadding)
                            Divider()
                            if historyPresented {
                                historyInspector(history)
                            } else {
                                discussionPanel
                            }
                        }
                        .frame(width: 320)
                        .background(palette.canvas)
                    }
                }
                .overlayPreferenceValue(HistoryConnectorAnchors.self) { endpoints in
                    if !history.isEmpty { historyConnectors(endpoints, history: history) }
                }
            } else {
                articleScroll(history: [], backToNotes: nil)
            }
        }
        .onChange(of: historyPresented) { _, presented in
            if !presented { historySelection = nil }
        }
    }

    private func articleScroll(history: [NoteHistoryAnnotation], backToNotes: (() -> Void)?) -> some View {
        VStack(spacing: 0) {
            if readerOpen, editing == nil, let display, !display.passages.isEmpty {
                readingToolbar(display)
            }
            scrollBody(history: history, backToNotes: backToNotes)
        }
    }

    private func scrollBody(history: [NoteHistoryAnnotation], backToNotes: (() -> Void)?) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                if let backToNotes {
                    HStack {
                        Button("所有笔记", systemImage: "arrow.left", action: backToNotes)
                            .buttonStyle(.workspaceQuietCompact)
                        Spacer()
                        Button("查看材料与原文", systemImage: "books.vertical") { openSource(source.id) }
                            .buttonStyle(.workspaceQuietCompact)
                    }
                }
                readingContent(history: history)
            }
            .scrollTargetLayout()
            .frame(maxWidth: materialReadingWidth ?? WorkspaceMetrics.pageWidth, alignment: .leading)
            .padding(.horizontal, WorkspaceMetrics.pagePadding)
            .padding(.top, materialReader ? 16 : WorkspaceMetrics.pagePadding)
            .padding(.bottom, WorkspaceMetrics.pagePadding)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .coordinateSpace(name: "readingArticle")
            .padding(.vertical, focusedPassage == nil ? 0 : viewportHeight / 2)
        }
        .scrollPosition($articlePosition)
        .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, y in
            probeBox.scrollY = y
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
            viewportHeight = height
        }
        .onScrollPhaseChange { old, phase in
            if phase != .idle { probeBox.snap?.cancel() }
            else if old != .animating { settleReading() }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let editing { editControls(editing) }
        }
    }

    private func readingContent(history: [NoteHistoryAnnotation]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            if let boardNotice {
                Text(boardNotice)
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if materialReader && !loadedOnce {
                ProgressView().controlSize(.small).accessibilityLabel("正在读取笔记")
            } else {
                if waitsForMaterialReview && display == nil {
                    noteText("校正后可整理笔记")
                } else {
                    statusRows
                }
            }
            if editing == nil, let paragraphs = model.materialNoteDrafts[VoiceOSStore.materialNoteExpressionKey(model.independentNoteMemberIDs(sourceID: source.id))], !paragraphs.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    Text("草稿")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                    ForEach(paragraphs.indices, id: \.self) { index in
                        articleProse(paragraphs[index])
                    }
                }
                .accessibilityIdentifier("note.live-draft")
            } else if let display = editingDisplay {
                article(display, history: history)
            }
        }
        .task(id: readKey) { await load() }
        .task(id: display?.note.expressionKey) {
            guard let key = display?.note.expressionKey else { return }
            await model.setNoteReading(key, state: .reading, whenUnread: true)
        }
        .task(id: historyReadKey) { await loadHistory() }
        .task(id: historyRun) { if historyRun { await generateHistory() } }
        .task(id: requestKey) { await requestNote() }
        .alert("重新整理并替换手改笔记？", isPresented: Binding(get: { replacement != nil }, set: { if !$0 { replacement = nil } }), presenting: replacement) { base in
            Button("保留当前笔记", role: .cancel) {}
            Button("重新整理", role: .destructive) {
                Task { await model.requestMaterialNote(sourceID: source.id, force: true, replacingEdited: base.id) }
            }
        } message: { _ in Text("生成成功后，新笔记将成为阅读页显示的版本。") }
        .task(id: positionRestoreKey) { await restoreReadingPositionIfNeeded() }
        .task(id: display?.note.id) {
            guard let note = display?.note else { return }
            await model.restoreReadingGuide(note)
        }
        .onChange(of: activeGuide != nil) { _, available in
            if available { readerOpen = true }
        }
        .onChange(of: display?.note.id) {
            readingSelection.clear()
            currentPassage = 0
            focusedPassage = nil
            readerOpen = activeGuide != nil
        }
        .onChange(of: editing != nil) { _, editing in
            if editing { endFocus() }
        }
        .onDisappear {
            readingSelection.clear()
            probeBox.snap?.cancel()
            probeBox.pendingSave?.cancel()
            probeBox.pendingSave = nil
            recordReadingPosition()
        }
    }

    private var editingDisplay: MaterialNoteDisplay? {
        guard let editing, editing.base.id != display?.note.id else { return display }
        return MaterialNoteDisplay(note: editing.base, isCurrent: false)
    }

    private var activeGuide: NoteReadingGuide? {
        guard let id = display?.note.id else { return nil }
        return model.readingGuides[id]
    }

    private func readingToolbar(_ page: MaterialNoteDisplay) -> some View {
        NoteReadingToolbar(passages: page.passages, current: currentPassage, guide: activeGuide,
            busy: model.readingAnalyses.contains(page.note.id), failure: model.readingFailures[page.note.id],
            focusing: focusedPassage != nil, highlights: $highlights, signs: $signs,
            toggleFocus: {
                if focusedPassage == nil { focus(closestPassage() ?? currentPassage) }
                else { endFocus() }
            }, jump: focus, analyze: { model.analyzeReading(page.note) }, close: closeReader)
    }

    private func closeReader() {
        endFocus()
        readerOpen = false
    }

    private func endFocus() {
        probeBox.snap?.cancel()
        guard focusedPassage != nil else { return }
        let y = probeBox.scrollY - viewportHeight / 2
        focusedPassage = nil
        articlePosition.scrollTo(y: max(0, y))
    }

    private func closestPassage() -> Int? {
        guard let passages = display?.passages else { return nil }
        let center = probeBox.scrollY + (focusedPassage == nil ? viewportHeight / 2 : 0)
        var closest: Int?
        var distance = CGFloat.infinity
        for (index, passage) in passages.enumerated() {
            guard let rect = probeBox.frames[passage.anchor] else { continue }
            let gap = max(0, rect.minY - center, center - rect.maxY)
            if gap < distance { closest = index; distance = gap }
        }
        return closest
    }

    private func settleReading() {
        guard readerOpen, editing == nil else { return }
        probeBox.snap?.cancel()
        probeBox.snap = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(170)) } catch { return }
            guard !readingSelection.hasSelection, NSEvent.pressedMouseButtons == 0,
                  let index = closestPassage(), let passage = display?.passages[index],
                  let frame = probeBox.frames[passage.anchor] else { return }
            currentPassage = index
            guard focusedPassage != nil else { return }
            if frame.height > viewportHeight || abs(frame.midY - probeBox.scrollY) > viewportHeight * 0.6 {
                focusedPassage = passage.anchor
            } else {
                focus(index)
            }
        }
    }

    private func focus(_ index: Int) {
        guard let passages = display?.passages, passages.indices.contains(index), editing == nil else { return }
        let anchor = passages[index].anchor
        guard let frame = probeBox.frames[anchor] else { return }
        probeBox.snap?.cancel()
        currentPassage = index
        focusedPassage = anchor
        // The extra half viewport at each end cancels the half-height offset.
        let target = frame.minY + min(frame.height, viewportHeight) / 2
        withAnimation(.easeInOut(duration: 0.23)) { articlePosition.scrollTo(y: target) }
        scheduleReadingPosition()
    }

    private func passageText(_ text: String, anchor: String, marks: [MaterialNote.InlineMark] = [],
                             evidence: MaterialNote.Anchor? = nil) -> some View {
        let quotes = readerOpen && highlights ? activeGuide?.entries[anchor]?.quotes ?? [] : []
        let active = focusedPassage == anchor
        return NoteSelectableText(text: articleText(text, marks: marks, quotes: quotes),
                                  selection: readingSelection,
                                  sourceLabel: evidence.map { $0.spanID == nil ? "查看原文" : "查看这一段原文" },
                                  openSource: evidence.flatMap { anchor in openSourceAnchor.map { open in { open(anchor) } } },
                                  discuss: discussParagraph.map { discuss in { discuss(text) } },
                                  focusPassage: focusedPassage == nil ? nil : {
                                      if let index = display?.passages.firstIndex(where: { $0.anchor == anchor }) {
                                          focus(index)
                                      }
                                  })
            .frame(maxWidth: .infinity, alignment: .leading)
            .modifier(NotePassageFocus(active: active, dim: focusedPassage != nil && !active, marked: !quotes.isEmpty || !marks.isEmpty))
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("readingArticle")) } action: { frame in
                probeBox.frames[anchor] = frame
                if active, let index = display?.passages.firstIndex(where: { $0.anchor == anchor }) {
                    focus(index)
                }
            }
    }

    // MARK: - 阅读位置

    private struct PositionRestoreKey: Hashable {
        let expressionKey: String
        let ready: Bool
    }

    private var positionKey: String { VoiceOSStore.materialNoteExpressionKey(memberIDs) }

    private var positionRestoreKey: PositionRestoreKey {
        PositionRestoreKey(expressionKey: positionKey, ready: display != nil)
    }

    // Geometry only reports crossings of the reading line. Save once after
    // scrolling settles to keep preferences updates out of active scrolling.
    @MainActor
    private final class NoteReadingProbeBox {
        var scrollY: CGFloat = 0
        var frames: [String: CGRect] = [:]
        var snap: Task<Void, Never>?
        var reached: Set<String> = []
        var lastAnchor: String?
        var pendingSave: Task<Void, Never>?
    }

    private func readingPositionProbe(_ anchor: String, noteID: String) -> NoteReadingPositionProbe {
        NoteReadingPositionProbe(noteID: noteID) { position in
            guard position.noteID == (editing?.base.id ?? display?.note.id) else { return }
            if position.hasReachedTop { probeBox.reached.insert(anchor) }
            else { probeBox.reached.remove(anchor) }
            scheduleReadingPosition()
        }
    }

    private func scheduleReadingPosition() {
        guard hasRestored else { return }
        probeBox.pendingSave?.cancel()
        probeBox.pendingSave = Task { @MainActor in
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            guard !Task.isCancelled else { return }
            probeBox.pendingSave = nil
            recordReadingPosition()
        }
    }

    private func recordReadingPosition() {
        guard hasRestored, editing == nil, let display,
              let pick = focusedPassage ?? display.readingAnchors.last(where: { probeBox.reached.contains($0) }),
              pick != probeBox.lastAnchor else { return }
        probeBox.lastAnchor = pick
        MaterialNoteReadingPosition.record(pick, for: positionKey, noteID: display.note.id)
    }

    private func restoreReadingPositionIfNeeded() async {
        guard !hasRestored, let display else { return }
        guard backToNotes != nil,
              let anchor = MaterialNoteReadingPosition.anchor(for: positionKey, noteID: display.note.id) else {
            hasRestored = true
            scheduleReadingPosition()
            return
        }
        // 等首次布局完成再跳；恢复完成前探针不记录，避免把页面顶部写回。
        try? await Task.sleep(for: .milliseconds(120))
        guard !Task.isCancelled else { return }
        articlePosition.scrollTo(id: anchor, anchor: .top)
        currentPassage = display.passages.firstIndex(where: { $0.anchor == anchor }) ?? 0
        probeBox.lastAnchor = anchor
        hasRestored = true
    }

    // MARK: - Article

    private func article(_ display: MaterialNoteDisplay, history: [NoteHistoryAnnotation]) -> some View {
        let markers = Dictionary(history.enumerated().map { ($0.element.paragraphID, $0.offset + 1) },
                                 uniquingKeysWith: { first, _ in first })
        return HStack(alignment: .top, spacing: 18) {
            if !materialReader {
                Rectangle().fill(palette.border)
                    .frame(width: 1)
                    .frame(maxHeight: .infinity)
                    .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 26) {
                if !display.isCurrent { staleRow }
                if materialReader {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        noteHeading(display.note.note)
                        Spacer(minLength: 0)
                        noteControls
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        noteHeading(display.note.note)
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(palette.warning.opacity(0.35))
                            .frame(width: 88, height: 3)
                            .accessibilityHidden(true)
                            .modifier(readingPositionProbe("note.title", noteID: display.note.id))
                        metaLine
                    }
                }
                if let editing {
                    @Bindable var draft = editing
                    editField("导语", text: $draft.lead, id: "note.lead")
                } else if let lead = normalized(display.note.note.lead) {
                    passageText(lead, anchor: "note.lead")
                        .id("note.lead")
                        .modifier(readingPositionProbe("note.lead", noteID: display.note.id))
                }
                ForEach(editing?.blocks ?? display.blocks) { block in
                    blockView(block, noteID: display.note.id, markers: markers, draft: editableBlock(block.id))
                }
                if let editing {
                    Button("添加段落", systemImage: "plus") {
                        let id = editing.appendParagraph()
                        focusedEditField = "note.b.\(id).p0"
                    }
                    .buttonStyle(.workspaceQuietCompact)
                    .disabled(editing.saving)
                }
                KeyResultSuggestionsSection(model: model, sourceID: source.id, openSource: openSource)
                if !materialReader { relatedSection }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .textSelection(.enabled)
    }

    private func editableBlock(_ id: String) -> Binding<NoteBlock>? {
        guard let editing, let index = editing.blocks.firstIndex(where: { $0.id == id }) else { return nil }
        @Bindable var draft = editing
        return $draft.blocks[index]
    }

    private func editField(_ label: String, text: Binding<String>, id: String,
                           style: WorkspaceTextStyle = WorkspaceText.noteBody, color: Color? = nil) -> some View {
        TextField(label, text: text, axis: .vertical)
            .textFieldStyle(.plain)
            .vosFont(style)
            .foregroundStyle(color ?? palette.text)
            .lineSpacing(style.size * textScale * 0.36)
            .focusEffectDisabled()
            .focused($focusedEditField, equals: id)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.firstTextBaseline) { _ in style.size * textScale }
            .background {
                if focusedEditField == id {
                    RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius)
                        .strokeBorder(palette.border, lineWidth: 1)
                        .padding(-5)
                        .allowsHitTesting(false)
                }
            }
            .accessibilityLabel(label)
            .accessibilityIdentifier("note.edit.field." + id)
            .disabled(editing?.saving == true)
    }

    private func noteHeading(_ note: MaterialNote) -> some View {
        Group {
            if let editing {
                @Bindable var draft = editing
                editField("标题", text: $draft.title, id: "note.title", style: WorkspaceText.pageTitle)
            } else {
                articleProse(articleTitle(note), style: WorkspaceText.pageTitle)
                    .accessibilityLabel(articleTitle(note))
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .id("note.title")
    }

    private func paragraphView(_ paragraph: MaterialNote.Paragraph, anchor: String, markers: [String: Int],
                               draft: Binding<MaterialNote.Paragraph>?) -> some View {
        let selected = !markers.isEmpty && historySelection == anchor
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                let evidence = paragraph.anchors.first(where: { $0.spanID != nil }) ?? paragraph.anchors.first
                Group {
                    if let draft {
                        editField("正文段落", text: draft.text, id: anchor)
                            .padding(.trailing, evidence != nil && openSourceAnchor != nil ? 28 : 0)
                    } else {
                        passageText(paragraph.text, anchor: anchor, marks: paragraph.marks ?? [], evidence: evidence)
                            .modifier(NoteEvidenceControl(evidence: evidence, open: openSourceAnchor))
                            .background {
                                if selected {
                                    RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius)
                                        .fill(palette.selection)
                                        .padding(-5)
                                }
                            }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !markers.isEmpty {
                    Group {
                        if let number = markers[anchor] {
                            Button {
                                historySelection = anchor
                            } label: {
                                historyIndex(number, selected: selected)
                                    .frame(minWidth: 28, minHeight: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .workspaceHoverHighlight()
                            .accessibilityLabel("历史批注 \(number)")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .accessibilityIdentifier("note.history.marker")
                            .help("历史批注")
                            .anchorPreference(key: HistoryConnectorAnchors.self, value: .bounds) {
                                [.paragraph(anchor): $0]
                            }
                        } else {
                            Color.clear.frame(height: 0).accessibilityHidden(true)
                        }
                    }
                    .frame(width: 28)
                }
            }
            if let visual = paragraph.visual {
                NoteVisualView(visual: visual) {
                    articlePosition.scrollTo(id: anchor, anchor: .top)
                }
                if let draft {
                    Button("移除图解") { draft.visual.wrappedValue = nil }
                        .buttonStyle(.workspaceQuietCompact)
                        .disabled(editing?.saving == true)
                }
            }
            if paragraph.inferred == true {
                Text("整理时补充的关联")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .accessibilityLabel("这一段包含整理时补充的关联")
            }
            if let draft, let annotations = Binding(draft.annotations) {
                ForEach(annotations) { $annotation in
                    annotationView(annotation, text: $annotation.text, editID: anchor + "." + annotation.id)
                }
            } else if annotationsVisible, let annotations = paragraph.annotations {
                ForEach(annotations) { annotation in
                    annotationView(annotation)
                }
            }
        }
    }

    private func annotationView(_ annotation: MaterialNote.Annotation, text: Binding<String>? = nil,
                                editID: String = "") -> some View {
        let isReply = annotation.kind == "reply"
        let tint = isReply ? palette.noteGreen : annotationTint(annotation.kind)
        return VStack(alignment: .leading, spacing: 6) {
            if !isReply {
                HStack(spacing: 6) {
                    Text("AI 批注").vosFont(WorkspaceText.caption.size, weight: .semibold)
                        .foregroundStyle(tint.ink)
                    if let label = Self.annotationKindLabel(annotation.kind) {
                        Text(label).vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
                    }
                    if let voice = normalized(annotation.voice) {
                        Text("· " + voice).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
                    }
                }
            }
            let style = isReply ? WorkspaceText.noteBody : WorkspaceText.noteAnnotation
            if let text {
                editField(isReply ? "回应" : "批注", text: text, id: editID, style: style)
            } else {
                articleProse(annotation.text, style: style)
            }
            if !isReply, let source = normalized(annotation.source) {
                Text("来源：" + source)
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .padding(.leading, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.fill, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(tint.ink.opacity(0.60))
                .frame(width: 2)
                .padding(.vertical, WorkspaceMetrics.rowPadding)
                .padding(.leading, 10)
                .accessibilityHidden(true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isReply ? "回应" : "AI 批注" + (Self.annotationKindLabel(annotation.kind).map { "，" + $0 } ?? ""))
    }

    private func annotationTint(_ kind: String) -> WorkspacePalette.NoteTint {
        switch kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "question", "analysis", "distinction", "research_frame": return palette.noteBlue
        case "pattern", "theory", "insight", "reflection": return palette.noteViolet
        case "extension", "advice", "coaching", "suggestion": return palette.noteGreen
        case "assumption": return palette.noteRose
        default: return palette.noteAmber
        }
    }

    private static func annotationKindLabel(_ kind: String) -> String? {
        switch kind {
        case "pattern": return "照见模式"
        case "question": return "追问"
        case "assumption": return "隐含假设"
        case "theory": return "理论"
        case "extension": return "延伸"
        case "advice": return "建议"
        default: return kind.isEmpty ? nil : kind
        }
    }

    // MARK: - 笔记板

    /// 一块板的组件渲染。引用块（todo/claim/quote）解析到实时记录；目标
    /// 不存在的引用降级显示模型写下的文字；未知 kind 以降级卡片呈现。
    @ViewBuilder
    private func blockView(_ block: NoteBlock, noteID: String, markers: [String: Int], draft: Binding<NoteBlock>?) -> some View {
        switch block.kind {
        case "todo":
            todoBlockView(block, draft: draft)
        case "claim":
            claimBlockView(block, draft: draft)
        case "quote":
            quoteBlockView(block, draft: draft)
        case "insight":
            insightBlockView(block, draft: draft)
        case "callout":
            calloutBlockView(block, draft: draft)
        default:
            if let paragraphs = block.paragraphs, !paragraphs.isEmpty || block.heading != nil {
                textBlockView(block, noteID: noteID, markers: markers, draft: draft)
            } else {
                unknownBlockView(block, draft: draft)
            }
        }
    }

    @ViewBuilder
    private func textBlockView(_ block: NoteBlock, noteID: String, markers: [String: Int], draft: Binding<NoteBlock>?) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if normalized(block.heading) != nil || (draft != nil && block.heading != nil) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(palette.warning.opacity(0.4))
                        .frame(width: 3, height: 14 * vosLayoutScale(textScale))
                        .accessibilityHidden(true)
                    if let draft, let heading = Binding(draft.heading) {
                        editField("小标题", text: heading, id: block.id + ".heading", style: WorkspaceText.noteSectionTitle)
                    } else if let heading = normalized(block.heading) {
                        articleProse(heading, style: WorkspaceText.noteSectionTitle)
                            .opacity(focusedPassage == nil ? 1 : 0.48)
                            .accessibilityAddTraits(.isHeader)
                    }
                }
            }
            VStack(alignment: .leading, spacing: 18) {
                ForEach(Array((block.paragraphs ?? []).enumerated()), id: \.offset) { index, paragraph in
                    let anchor = NoteReadingPassage.anchor(block, index)
                    paragraphView(paragraph, anchor: anchor, markers: markers, draft: draft.flatMap { Binding($0.paragraphs) }?[index])
                        .id(anchor)
                        .modifier(readingPositionProbe(anchor, noteID: noteID))
                }
            }
        }
    }

    @ViewBuilder
    private func todoBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if let actionID = block.actionID, let action = model.sourcePageIndex.allAction(for: actionID), action.validity == "current", action.state != "dismissed" {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button {
                    guard action.state != "completed" else { return }
                    // 板上的勾选走通用完成入口：有提醒关联时同步并回读，没有时本地完成。
                    Task {
                        if await model.changeAction(action, state: .completed) == nil {
                            boardNotice = model.status.isEmpty ? "没能完成这条待办，请稍后重试" : model.status
                        }
                    }
                } label: {
                    Image(systemName: action.state == "completed" ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(action.state == "completed" ? palette.success : palette.accent)
                }
                .buttonStyle(.plain)
                .disabled(action.state == "completed")
                .help(action.state == "completed" ? "已完成" : "勾选完成这件事")
                .accessibilityLabel(action.state == "completed" ? "已完成" : "勾选完成")
                VStack(alignment: .leading, spacing: 3) {
                    articleProse(action.title)
                        .strikethrough(action.state == "completed", color: palette.secondaryText)
                    if action.state == "completed" {
                        Text("已完成").vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(WorkspaceMetrics.containerPadding)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
            .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1) }
        }
    }

    @ViewBuilder
    private func claimBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if let claimID = block.claimID, let claim = model.sourcePageIndex.claim(for: claimID), claim.validity == "current", claim.reviewState != "rejected" {
            VStack(alignment: .leading, spacing: 5) {
                articleProse(claim.statement)
                if let reference = claim.references.first {
                    Button("打开原话") { openSource(reference.sourceID) }
                        .buttonStyle(.workspaceQuietCompact)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(WorkspaceMetrics.containerPadding)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
            .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1) }
        }
    }

    @ViewBuilder
    private func quoteBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if let quote = normalized(block.quote) ?? normalized(block.text) ?? (draft?.wrappedValue.text != nil ? "" : nil) {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(palette.secondaryText.opacity(0.25))
                    .frame(width: 2)
                    .accessibilityHidden(true)
                if block.quote == nil, let draft, let text = Binding(draft.text) {
                    editField("引文", text: text, id: block.id + ".text", color: palette.secondaryText)
                } else {
                    articleProse(quote, color: palette.secondaryText)
                }
            }
            .padding(.leading, 2)
        }
    }

    @ViewBuilder
    private func insightBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if (annotationsVisible || draft != nil), let annotation = block.annotation {
            VStack(alignment: .leading, spacing: 6) {
                if let title = normalized(annotation.title) ?? normalized(block.titleOverride) {
                    articleProse(title, style: WorkspaceText.sectionTitle)
                }
                annotationView(annotation, text: draft.flatMap { Binding($0.annotation) }?.text,
                               editID: block.id + ".annotation")
            }
        }
    }

    @ViewBuilder
    private func calloutBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if let text = normalized(block.text) ?? normalized(block.titleOverride) ?? (draft?.wrappedValue.text != nil ? "" : nil) {
            Group {
                if let draft, let text = Binding(draft.text) {
                    editField("正文", text: text, id: block.id + ".text")
                } else {
                    articleProse(text)
                }
            }
                .padding(WorkspaceMetrics.containerPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(markTint(block.tone).fill, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        }
    }

    /// 引用失效或未知组件的降级卡片：保留模型写下的文字，不丢内容。
    @ViewBuilder
    private func unknownBlockView(_ block: NoteBlock, draft: Binding<NoteBlock>?) -> some View {
        if let text = normalized(block.titleOverride) ?? normalized(block.text) ?? normalized(block.quote) ?? (draft?.wrappedValue.text != nil ? "" : nil) {
            VStack(alignment: .leading, spacing: 4) {
                if !block.kind.isEmpty {
                    Text("AI 的 " + block.kind).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
                }
                if normalized(block.titleOverride) == nil, let draft, let text = Binding(draft.text) {
                    editField("正文", text: text, id: block.id + ".text")
                } else {
                    articleProse(text)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.tertiaryText.opacity(0.08), in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        }
    }

    private func articleProse(_ text: String, style: WorkspaceTextStyle = WorkspaceText.noteBody,
                              color: Color? = nil) -> some View {
        NoteSelectableText(text: articleText(text, style: style, color: color), selection: readingSelection)
            .alignmentGuide(.firstTextBaseline) { _ in style.size * textScale }
    }

    private func articleText(_ text: String, style: WorkspaceTextStyle = WorkspaceText.noteBody,
                             color: Color? = nil, marks: [MaterialNote.InlineMark] = [], quotes: [String] = []) -> NSAttributedString {
        let size = style.size * textScale
        let font = NSFont.systemFont(ofSize: size, weight: style.weight == .semibold ? .semibold : .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = size * 0.36
        let attributed = NSMutableAttributedString(string: text, attributes: [
            .font: font, .paragraphStyle: paragraph, .foregroundColor: NSColor(color ?? palette.text)
        ])
        for mark in marks where !mark.text.isEmpty {
            var search = text.startIndex..<text.endIndex
            while let found = text.range(of: mark.text, range: search) {
                let range = NSRange(found, in: text)
                switch (mark.style ?? "marker").lowercased() {
                case "underline":
                    attributed.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                case "bold":
                    attributed.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask), range: range)
                case "italic":
                    attributed.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask), range: range)
                default:
                    attributed.addAttribute(.backgroundColor, value: NSColor(markTint(mark.tone).highlight), range: range)
                }
                search = found.upperBound..<text.endIndex
            }
        }
        for quote in quotes {
            guard let match = text.range(of: quote, options: .literal) else { continue }
            let range = NSRange(match, in: text)
            attributed.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue,
                                      .underlineColor: NSColor(palette.noteAmber.ink)], range: range)
            attributed.enumerateAttribute(.backgroundColor, in: range) { existing, part, _ in
                if existing == nil {
                    attributed.addAttribute(.backgroundColor, value: NSColor(palette.noteAmber.highlight), range: part)
                }
            }
        }
        return attributed
    }

    private func markTint(_ tone: String?) -> WorkspacePalette.NoteTint {
        switch tone?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "accent", "cool", "blue", "sky", "cyan": return palette.noteBlue
        case "muted", "violet", "purple", "lavender": return palette.noteViolet
        case "green", "mint", "teal": return palette.noteGreen
        case "rose", "pink": return palette.noteRose
        default: return palette.noteAmber
        }
    }

    private var metaLine: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(metaText)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            noteControls
        }
    }

    private var noteControls: some View {
        HStack(spacing: 8) {
            if editing == nil, let note = display?.note {
                if display?.passages.isEmpty == false {
                    Button {
                        if readerOpen { closeReader() }
                        else { readerOpen = true; currentPassage = closestPassage() ?? 0 }
                    } label: {
                        Image(systemName: readerOpen ? "book.fill" : "book")
                    }
                    .buttonStyle(.workspaceQuietCompact)
                    .keyboardShortcut("r", modifiers: [.option, .shift])
                    .accessibilityLabel("阅读增强")
                    .help("阅读增强  ⌥⇧R")
                }
                Button {
                    readingSelection.clear()
                    model.materialNoteEdits[note.expressionKey] = MaterialNoteEditDraft(base: note)
                } label: {
                    Label("编辑", systemImage: "pencil")
                }
                .buttonStyle(.workspaceQuietCompact)
                .accessibilityLabel("编辑笔记")
                .accessibilityIdentifier("note.edit")
            }
            if editing == nil { noteActions }
        }
    }

    private func editControls(_ draft: MaterialNoteEditDraft) -> some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) {
                if let failure = draft.failure {
                    Text(failure).vosFont(WorkspaceText.meta).foregroundStyle(palette.danger)
                } else {
                    Label("编辑笔记", systemImage: "pencil")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer(minLength: 8)
                Button("取消") { finishEditing(draft) }
                    .buttonStyle(.workspaceQuietCompact)
                    .disabled(draft.saving)
                Button("保存") { Task { await saveEdit(draft) } }
                    .buttonStyle(.workspacePrimary)
                    .keyboardShortcut("s", modifiers: .command)
                    .accessibilityIdentifier("note.edit.save")
                    .disabled(!draft.canSave)
            }
            .frame(maxWidth: materialReadingWidth ?? WorkspaceMetrics.pageWidth)
            .padding(.horizontal, WorkspaceMetrics.pagePadding)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
        }
        .background(palette.canvas)
    }

    private func saveEdit(_ draft: MaterialNoteEditDraft) async {
        guard draft.canSave else { return }
        draft.saving = true
        draft.failure = nil
        defer { draft.saving = false }
        do {
            guard let store = model.store else { throw VoiceOSError("资料库尚未打开") }
            let saved = try await store.editMaterialNote(draft.materialNote(), replacing: draft.base)
            if positionKey == saved.expressionKey {
                let next = MaterialNoteDisplay(note: saved, isCurrent: display?.isCurrent ?? false)
                if let anchor = next.readingAnchors.last(where: { probeBox.reached.contains($0) }) {
                    MaterialNoteReadingPosition.record(anchor, for: saved.expressionKey, noteID: saved.id)
                }
                resetReadingProbes()
                display = next
            }
            model.materialNoteRows[saved.expressionKey] = saved
            finishEditing(draft)
            model.materialNoteDidSave()
            if model.readingGuides[draft.base.id] != nil || model.readingAnalyses.contains(draft.base.id) {
                model.analyzeReading(saved)
            }
        } catch {
            draft.failure = error.localizedDescription
        }
    }

    private func finishEditing(_ draft: MaterialNoteEditDraft) {
        focusedEditField = nil
        model.materialNoteEdits[draft.base.expressionKey] = nil
    }

    private var noteActions: some View {
        Menu {
            if let key = display?.note.expressionKey {
                Picker("阅读状态", selection: Binding(
                    get: { model.noteReadingStates[key] ?? .unread },
                    set: { state in Task { await model.setNoteReading(key, state: state) } }
                )) {
                    ForEach(SourceReadingState.allCases, id: \.self) { state in
                        Text(state.noteLabel).tag(state)
                    }
                }
                Divider()
            }
            Button(annotationsVisible ? "隐藏回应与批注" : "显示回应与批注") {
                annotationsVisible.toggle()
            }
            if !isLegacyCombinedNote {
                Button("重新整理笔记") { retry() }
                    .disabled(noteState == .generating || waitsForMaterialReview)
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .vosFont(WorkspaceText.meta.size)
                .foregroundStyle(palette.secondaryText)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(.plain)
        .help("笔记操作")
        .accessibilityLabel("笔记操作")
        .accessibilityIdentifier("note.actions")
    }

    private var metaText: String {
        var parts = [source.recordingSubtitle]
        let recordingCount = memberRecords.filter { $0.origin == "user" }.count
        if recordingCount > 1 { parts.append("本次表达 \(recordingCount) 段") }
        if let key = display?.note.expressionKey {
            parts.append((model.noteReadingStates[key] ?? .unread).noteLabel)
        }
        return parts.joined(separator: " · ")
    }

    private func articleTitle(_ note: MaterialNote) -> String {
        let title = note.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty { return title }
        if let expression { return expression.displayTitle(in: catalog) }
        return source.displayTitle
    }

    // MARK: - Related

    /// End-of-note entries, only for real associations: open actions that the
    /// source page already derives from this expression, and discussions that
    /// have not ended. With neither, the section renders nothing and the note
    /// simply ends.
    private var relatedOpenActions: [ActionRecord] {
        relatedActions.filter { $0.validity == "current" && $0.state == "open" }
    }

    private var ongoingDiscussions: [ConversationRecord] {
        relatedDiscussions.filter { $0.state == "active" && $0.validity == "current" }
    }

    @ViewBuilder
    private var relatedSection: some View {
        let shownActions = Array(relatedOpenActions.prefix(5))
        let remainingActions = relatedOpenActions.count - shownActions.count
        let discussions = ongoingDiscussions
        if !shownActions.isEmpty || !discussions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("相关")
                    .vosFont(WorkspaceText.caption.size, weight: .medium)
                    .foregroundStyle(palette.secondaryText)
                    .accessibilityAddTraits(.isHeader)
                ForEach(shownActions) { action in
                    MaterialNoteRelatedRow(title: action.title, help: "打开这项行动") {
                        openTask(action.id)
                    }
                }
                if remainingActions > 0 {
                    Text("还有 \(remainingActions) 项在下方列表。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                if !discussions.isEmpty {
                    MaterialNoteRelatedRow(title: discussionRowTitle(count: discussions.count), help: "打开这段讨论") {
                        openDiscussion(discussions[0].id)
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private func discussionRowTitle(count: Int) -> String {
        count == 1 ? "继续这段讨论" : "继续最近一段讨论（还有 \(count) 段没有结束）"
    }

    private var staleRow: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .vosFont(WorkspaceText.meta.size, weight: .medium)
                .foregroundStyle(palette.warning)
                .accessibilityHidden(true)
            Text("原话已更正或处理许可变化，这篇笔记可能不再对应。")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if !isLegacyCombinedNote {
                Button("重新整理") { retry() }
                    .buttonStyle(.workspaceQuietCompact)
            }
        }
    }

    // MARK: - Status

    @ViewBuilder
    private var statusRows: some View {
        if let noteState {
            switch noteState {
            case .generating:
                HStack(spacing: 9) {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    Text(display == nil ? "正在整理笔记…" : "正在重新整理…")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                .accessibilityElement(children: .combine)
            case .unavailable(let reason):
                // 已有可读笔记时不再显示「不能整理」类横幅：内容与横幅会自相矛盾。
                if display == nil { unavailableRow(reason) }
            case .failed(let message):
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label("整理没有完成：\(message)", systemImage: "exclamationmark.triangle")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("重试", systemImage: "arrow.clockwise") { retry() }
                        .buttonStyle(.workspaceQuietCompact)
                }
            case .idle:
                idleRow
            }
        } else {
            idleRow
        }
    }

    @ViewBuilder
    private var idleRow: some View {
        if display == nil, loadedOnce, requested {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("还没有整理成笔记。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                Button("整理成笔记") {
                    Task { await model.requestMaterialNote(sourceID: source.id) }
                }
                .buttonStyle(.workspaceSecondaryCompact)
            }
        }
    }

    @ViewBuilder
    private func unavailableRow(_ reason: String) -> some View {
        switch reason {
        case "仅本机保存":
            if source.localOnly {
                actionRow("这段文字仅保存在本机，还没有交给模型整理。") {
                    Button("允许这份文字用于云端并整理") { allowCloudAndRequest() }
                        .buttonStyle(.workspaceSecondaryCompact)
                }
            } else {
                let blocked = memberRecords.filter(\.localOnly)
                actionRow("这份表达里还有 \(max(blocked.count, 1)) 段文字仅本机保存；到那一部分允许云端整理后，这里会自动继续。") {
                    if let first = blocked.first {
                        Button("打开那段") { openSource(first.id) }
                            .buttonStyle(.workspaceQuietCompact)
                    }
                }
            }
        case "文本模型未配置":
            actionRow("还没有配置文本模型，暂时不能整理成笔记。") {
                Button("配置文本模型…") { model.chooseTextModel() }
                    .buttonStyle(.workspaceSecondaryCompact)
            }
        case "尚无转写":
            noteText("转写完成后才能整理成笔记；录音和原文已经保存。")
        case "材料尚未保存完成":
            noteText("材料还在保存，稍后会自动尝试整理。")
        case "资料库尚未打开":
            noteText("资料库还没有打开，暂时无法读取这份笔记。")
        default:
            noteText(sentence(reason))
        }
    }

    private func noteProse(_ text: Text, style: WorkspaceTextStyle = WorkspaceText.noteBody, color: Color? = nil) -> some View {
        text
            .vosFont(style)
            .foregroundStyle(color ?? palette.text)
            .lineSpacing(style.size * textScale * 0.36)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func noteText(_ text: String) -> some View {
        Text(text)
            .vosFont(WorkspaceText.meta)
            .foregroundStyle(palette.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func actionRow<Actions: View>(_ text: String, @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            noteText(text)
            Spacer(minLength: 8)
            actions()
        }
    }

    // MARK: - Actions and reads

    private func retry() {
        if let base = display?.note, base.note.manuallyEdited == true { replacement = base; return }
        Task { await model.requestMaterialNote(sourceID: source.id, force: true) }
    }

    private struct HistoryReadKey: Equatable {
        let noteID: String?
        let records: Int
        let notes: Int
    }

    private var historyReadKey: HistoryReadKey {
        .init(noteID: display?.note.id, records: model.recordsRevision, notes: model.materialNotesRevision)
    }

    private var validHistory: NoteHistoryResult? {
        guard let historyResult, display?.isCurrent == true, historyResult.noteID == display?.note.id,
              historyResult.recordVersions.allSatisfy({ id, version in
                  catalog[id].map(NoteHistoryResult.version) == version
              }) else { return nil }
        return historyResult
    }

    private func historyInspector(_ history: [NoteHistoryAnnotation]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if historyRun { ProgressView().controlSize(.small) }
                Spacer()
                Button("回看相关历史", systemImage: "clock.arrow.circlepath") {
                    historyNotice = nil
                    historyRun = true
                }
                .disabled(historyRun || display?.isCurrent != true)
                .accessibilityIdentifier("note.history.request")
            }
            .padding(WorkspaceMetrics.containerPadding)
            if model.noteHistorySyncing {
                noteText("正在同步历史记忆…").padding(.horizontal, 12)
            }
            if let notice = historyNotice ?? model.noteHistorySyncIssue {
                noteText(notice).padding(.horizontal, 12)
            }
            if history.isEmpty {
                if !historyRun && historyNotice == nil {
                    ContentUnavailableView("暂无历史批注", systemImage: "text.bubble")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                Spacer(minLength: 0)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(history.enumerated()), id: \.element.id) { index, annotation in
                                historyCard(annotation, number: index + 1)
                                    .id(annotation.id)
                            }
                        }
                        .padding(WorkspaceMetrics.containerPadding)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .transformAnchorPreference(key: HistoryConnectorAnchors.self, value: .bounds) { value, anchor in
                        value[.listViewport] = anchor
                    }
                    .onChange(of: historySelection) { _, anchor in
                        if let anchor { proxy.scrollTo(anchor, anchor: .top) }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .background(palette.canvas)
    }

    private var orderedHistory: [NoteHistoryAnnotation] {
        guard let annotations = validHistory?.annotations, !annotations.isEmpty, let display else { return [] }
        let byParagraph = Dictionary(annotations.map { ($0.paragraphID, $0) }, uniquingKeysWith: { first, _ in first })
        return display.readingAnchors.compactMap { byParagraph[$0] }
    }

    private func historyIndex(_ number: Int, selected: Bool) -> some View {
        Text(number.formatted())
            .font(.system(.caption, design: .monospaced).weight(.semibold))
            .foregroundStyle(selected ? palette.surface : palette.accent)
            .padding(.horizontal, 5)
            .frame(minWidth: 20, minHeight: 20)
            .background(selected ? palette.accent : palette.selection, in: Capsule())
    }

    private func historyCard(_ annotation: NoteHistoryAnnotation, number: Int) -> some View {
        let selected = historySelection == annotation.id
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                historySelection = annotation.id
                if focusedPassage != nil, let index = display?.passages.firstIndex(where: { $0.anchor == annotation.paragraphID }) {
                    focus(index)
                } else {
                    articlePosition.scrollTo(id: annotation.paragraphID, anchor: .center)
                }
            } label: {
                HStack(spacing: 8) {
                    historyIndex(number, selected: selected)
                    Text("查看对应段落").vosFont(WorkspaceText.meta)
                    Spacer(minLength: 0)
                    Image(systemName: "arrow.left").accessibilityHidden(true)
                }
                .foregroundStyle(palette.accent)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .workspaceHoverHighlight()
            .accessibilityLabel("查看历史批注 \(number) 对应段落")
            .accessibilityIdentifier("note.history.jump")
            .anchorPreference(key: HistoryConnectorAnchors.self, value: .bounds) {
                [.card(annotation.id): $0]
            }
            noteProse(Text(annotation.text), style: WorkspaceText.noteAnnotation)
                .textSelection(.enabled)
                .accessibilityIdentifier("note.history.annotation")
            Divider().padding(.top, 4)
            Text("相关笔记").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                .accessibilityAddTraits(.isHeader)
            ForEach(Array(Set(annotation.sourceIDs)).sorted(), id: \.self) { id in
                if let title = validHistory?.sourceTitles[id] {
                    Button {
                        sidebar?.wrappedValue = nil
                        openHistoryNote?(id, validHistory?.sourceExpressionKeys?[id])
                    } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "doc.text")
                            VStack(alignment: .leading, spacing: 3) {
                                Text(title).fixedSize(horizontal: false, vertical: true)
                                    .multilineTextAlignment(.leading)
                                if let date = validHistory?.sourceDates?[id] {
                                    Text(date.formatted(.dateTime.year().month().day()))
                                        .vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
                                }
                            }
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.up.right")
                                .accessibilityHidden(true)
                        }
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.accent)
                        .padding(8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspaceHoverHighlight()
                    .accessibilityIdentifier("note.history.source")
                }
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? palette.selection : palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(selected ? palette.accent : palette.border)
        }
    }

    private func historyConnectors(_ endpoints: [HistoryConnectorAnchors.Endpoint: Anchor<CGRect>],
                                   history: [NoteHistoryAnnotation]) -> some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard let viewportAnchor = endpoints[.listViewport],
                      let articleAnchor = endpoints[.articleViewport] else { return }
                let viewport = geometry[viewportAnchor]
                let article = geometry[articleAnchor]
                for annotation in history {
                    let id = annotation.id
                    guard let paragraph = endpoints[.paragraph(id)], let card = endpoints[.card(id)] else { continue }
                    let left = geometry[paragraph], right = geometry[card]
                    let start = CGPoint(x: left.midX + 10, y: left.midY)
                    let end = CGPoint(x: right.minX - 12, y: right.midY)
                    guard end.x > start.x, start.y >= max(0, article.minY), start.y <= min(size.height, article.maxY),
                          end.y >= max(0, viewport.minY), end.y <= min(size.height, viewport.maxY) else { continue }

                    let bend = (end.x - start.x) * 0.55
                    let selected = historySelection == id
                    var line = Path()
                    line.move(to: start)
                    line.addCurve(to: end, control1: CGPoint(x: start.x + bend, y: start.y),
                                  control2: CGPoint(x: end.x - bend, y: end.y))
                    context.stroke(line, with: .color(palette.accent.opacity(selected ? 0.85 : 0.42)),
                                   style: StrokeStyle(lineWidth: selected ? 1.75 : 1, lineCap: .round))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func loadHistory() async {
        guard openHistoryNote != nil, let root = model.libraryRoot else { return }
        guard let displayed = display, displayed.isCurrent, let store = model.store else { return }
        let key = historyReadKey
        let cached = NoteHistoryResult.read(root: root, sourceID: displayed.note.id)
            ?? NoteHistoryResult.read(root: root, sourceID: source.id)
        if let cached, cached.noteID == displayed.note.id,
           await historyVersionsMatch(cached, store: store),
           key == historyReadKey, !Task.isCancelled {
            historyResult = cached
        } else if key == historyReadKey && !Task.isCancelled {
            historyResult = nil
            historySelection = nil
        }
    }

    private func historyVersionsMatch(_ result: NoteHistoryResult, store: VoiceOSStore) async -> Bool {
        guard let records = try? await store.sourceRecords(ids: Array(result.recordVersions.keys)) else { return false }
        let indexed = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        guard result.recordVersions.allSatisfy({ id, version in
            indexed[id].map(NoteHistoryResult.version) == version
        }) else { return false }
        for (expressionKey, revisionID) in result.sourceNoteIDs {
            let ids = expressionKey.split(separator: "|").map(String.init)
            guard let current = try? await store.latestMaterialNote(memberSourceIDs: ids),
                  current.id == revisionID else { return false }
        }
        return true
    }

    private func generateHistory() async {
        defer { historyRun = false }
        guard let displayed = display, displayed.isCurrent,
              let store = model.store, let root = model.libraryRoot, let port = model.textModels?.note else {
            historyNotice = "暂时无法回看历史，请检查资料库和文本模型。"
            return
        }
        do {
            guard let memory = try NoteHistoryMemory.load(root: root) else {
                throw VoiceOSError("此资料库尚未连接历史记忆")
            }
            let indexed = Dictionary(uniqueKeysWithValues: try await store.sources().map { ($0.id, $0) })
            let baseIDs = memberIDs
            if let reason = MaterialNoteGating.unavailableReason(memberIDs: baseIDs, catalog: indexed) {
                throw VoiceOSError(reason)
            }
            var revisions = [displayed.note.expressionKey: displayed.note.id]
            var usedRecords = Set(baseIDs)
            let current = await store.materialNoteIsCurrent(displayed.note,
                currentTranscriptVersions: MaterialNoteGating.transcriptVersions(memberIDs: baseIDs, catalog: indexed))
            guard current else { throw VoiceOSError("原话已更新，请先更新笔记。") }
            try Task.checkCancellation()
            let query = [articleTitle(displayed.note.note), displayed.note.note.lead,
                         String(NoteHistoryMemory.body(displayed.note.note).prefix(2000))]
                .compactMap { $0 }.joined(separator: "\n")
            let matches = try await memory.recall(query: query)
            var documentIDs: [String] = []
            var excerpts: [String: [String]] = [:]
            for match in matches {
                guard let id = match.document_id,
                      let text = match.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
                if excerpts[id] == nil { documentIDs.append(id) }
                if excerpts[id]?.contains(text) != true { excerpts[id, default: []].append(text) }
            }
            let candidates = try await store.recentMaterialNotes(limit: nil).filter {
                $0.id != displayed.note.id && NoteHistoryMemory.canIndex($0, catalog: indexed)
            }
            let byDocument = Dictionary(uniqueKeysWithValues: candidates.map { (NoteHistoryMemory.documentID($0), $0) })
            var evidence: [NoteHistoryEvidence] = []
            var sourceDates: [String: Date] = [:]
            var sourceExpressionKeys: [String: String] = [:]
            let currentStart = NoteHistoryMemory.recordingDates(displayed.note, catalog: indexed).min()
            let baseSet = Set(baseIDs)
            for document in documentIDs {
                guard let prior = byDocument[document], let facts = excerpts[document] else { continue }
                let ids = NoteHistoryMemory.members(prior)
                guard let sourceID = ids.first(where: { indexed[$0]?.origin == "user" }) ?? ids.first,
                      baseSet.isDisjoint(with: ids), sourceExpressionKeys[sourceID] == nil else { continue }
                let dates = NoteHistoryMemory.recordingDates(prior, catalog: indexed)
                if let currentStart, let latest = dates.max(), latest >= currentStart { continue }
                let date = dates.min()
                sourceDates[sourceID] = date
                sourceExpressionKeys[sourceID] = prior.expressionKey
                evidence.append(.init(sourceID: sourceID, title: prior.note.title,
                                      date: date?.formatted(date: .numeric, time: .omitted) ?? "",
                                      text: facts.joined(separator: "\n\n")))
                revisions[prior.expressionKey] = prior.id
                usedRecords.formUnion(ids)
            }
            let versions = Dictionary(uniqueKeysWithValues: usedRecords.compactMap { id in
                indexed[id].map { (id, NoteHistoryResult.version($0)) }
            })
            let titles = Dictionary(evidence.map { ($0.sourceID, $0.title) }, uniquingKeysWith: { first, _ in first })
            let snapshot = NoteHistoryResult(noteID: displayed.note.id, sourceNoteIDs: revisions, sourceTitles: titles,
                                             recordVersions: versions, annotations: [])
            guard await historyVersionsMatch(snapshot, store: store),
                  display?.note.id == displayed.note.id, model.libraryRoot == root else {
                throw VoiceOSError("笔记或材料已更新，请重新回看。")
            }
            try Task.checkCancellation()
            let paragraphs = NoteBoardAdapting.blocks(for: displayed.note.note)
                .filter { !["todo", "claim", "quote", "insight", "callout"].contains($0.kind) }
                .flatMap { block in
                    (block.paragraphs ?? []).enumerated().map { index, paragraph in
                        NoteHistoryParagraph(id: NoteReadingPassage.anchor(block, index), text: paragraph.text)
                    }
                }
            let annotations = try await port.historyAnnotations(paragraphs: paragraphs, evidence: evidence)
            guard await historyVersionsMatch(snapshot, store: store),
                  display?.note.id == displayed.note.id, model.libraryRoot == root else {
                throw VoiceOSError("笔记或材料已更新，请重新回看。")
            }
            try Task.checkCancellation()
            let result = NoteHistoryResult(noteID: snapshot.noteID, sourceNoteIDs: revisions, sourceTitles: titles,
                                           recordVersions: versions, annotations: annotations,
                                           sourceDates: sourceDates, sourceExpressionKeys: sourceExpressionKeys)
            try result.save(root: root, sourceID: displayed.note.id)
            historyResult = result
            if annotations.isEmpty {
                historyNotice = model.noteHistorySyncing ? "历史记忆正在同步，稍后可以再回看。" : "没有找到值得补充的前情。"
            }
            if !annotations.contains(where: { $0.id == historySelection }) { historySelection = nil }

        } catch is CancellationError {
            return
        } catch {
            historyNotice = error.localizedDescription
        }
    }

    private func allowCloudAndRequest() {
        Task {
            await model.changeTextPolicy(source)
            await model.requestMaterialNote(sourceID: source.id, force: true)
        }
    }

    @MainActor
    private func load() async {
        let key = readKey
        let result = await model.materialNoteForDisplay(sourceID: source.id, expressionKey: expressionKey)
        guard key == readKey, !Task.isCancelled else { return }
        loadedOnce = true
        if let result {
            let next = MaterialNoteDisplay(note: result.note, isCurrent: result.isCurrent)
            if next.note.id != display?.note.id { resetReadingProbes() }
            display = next
            hasNote = true
            model.materialNotePresence[source.id] = true
        } else {
            display = nil
            hasNote = false
            model.materialNotePresence[source.id] = false
        }
    }

    /// 重生成后段落集合可能变化，旧探针残值不能再参与位置挑选。
    private func resetReadingProbes() {
        probeBox.pendingSave?.cancel()
        probeBox.pendingSave = nil
        probeBox.snap?.cancel()
        probeBox.reached.removeAll()
        probeBox.lastAnchor = nil
    }

    @MainActor
    private var independentKey: String {
        VoiceOSStore.materialNoteExpressionKey(model.independentNoteMemberIDs(sourceID: source.id))
    }

    private func requestNote() async {
        guard expressionKey == nil || expressionKey == independentKey, !waitsForMaterialReview else { return }
        let existing = await model.materialNoteForDisplay(sourceID: source.id)
        if existing == nil || existing?.isCurrent == false && existing?.note.expressionKey == independentKey {
            await model.requestMaterialNote(sourceID: source.id)
        }
        guard !Task.isCancelled else { return }
        requested = true
    }

    // MARK: - Formatting

    private static func stateToken(_ state: MaterialNoteState?) -> String {
        guard let state else { return "idle" }
        switch state {
        case .idle: return "idle"
        case .generating: return "generating"
        case .unavailable(let reason): return "unavailable:" + reason
        case .failed(let message): return "failed:" + message
        }
    }

    private func normalized(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func sentence(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = trimmed.last else { return trimmed }
        return "。！？!?".contains(last) ? trimmed : trimmed + "。"
    }
}

/// One quiet end-of-note entry. No card, border or icon: the row reads as one
/// more line of text until hovered, when it takes the accent color.
private struct MaterialNoteRelatedRow: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    let help: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .vosFont(WorkspaceText.meta.size, weight: .medium)
                    .foregroundStyle(hovered ? palette.accent : palette.secondaryText)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
    }
}
