import SwiftUI
import AppKit
import CoreGraphics
import AVKit
import VoiceOSCore
import VoiceOSPlatform

// One navigation state owns the workspace. Discussion is a sibling, so expanding
// it never replaces the reading view or its disclosure/scroll state.
enum WorkspacePage: Hashable {
    case themes, materials, notes, note(String), monitor, actions, goals, finance, initiate, source(String), delivery(String), task(String), settings, capture, search, tool(String)
    var isTopLevel: Bool {
        switch self {
        case .themes, .materials, .notes, .monitor, .actions, .goals, .finance, .initiate, .settings: true
        default: false
        }
    }
}
private struct WorkspaceNavigationEntry: Hashable {
    let page: WorkspacePage
    let topicID: String?
    let topicTab: String
    let topicReadingMode: String
    var listFilter: String = ""
}
private struct TopicLoadKey: Hashable {
    let topicID: String?
    let updatedAt: String?
    let recentOutcomeCount: Int
    let actionKeys: [String]
    var token: Int = 0
}
private struct WorkspaceReminderSettingsTarget: Identifiable {
    let action: ActionRecord
    let snapshot: ReminderSnapshot
    var id: String { action.id }
}
private struct TodayReadingItem: Identifiable {
    let plan: IncrementalPlan
    let source: SourceRecord
    let chunks: Int
    var id: String { plan.sourceID }
}
private struct MaterialDayGroup: Identifiable {
    let id: Date
    let label: String
    let sources: [SourceRecord]
}
private struct TopicListing: Identifiable {
    let topic: ReflectionQuestion
    let materialCount: Int
    let distinctDays: Int
    let latestMaterialDate: Date?
    var id: String { topic.id }
    var level: TopicLevel {
        TopicLevel.classify(materialCount: materialCount, distinctDays: distinctDays, manual: topic.isAIOrganized == false)
    }
    var latestActivity: Date {
        latestMaterialDate ?? ConversationReflectionFocus.date(topic.updatedAt) ?? .distantPast
    }
}
private struct TopicMergeOption: Identifiable {
    let topic: ReflectionQuestion
    let materialCount: Int
    var id: String { topic.id }
}
private enum TopicCardPreview {
    case question(String)
    case excerpt(String, sourceLabel: String)
    case summary(String)
}
private enum WorkspaceRowChrome {
    /// Kept free at the trailing edge so the hover capsule never covers the status slot.
    static let actionGutter: CGFloat = 46
    static let materialGutter: CGFloat = 44
    static let materialWideGutter: CGFloat = 152
}
// Mirrors the guard in ActionStore.promoteAction so the row menu and detail page share one rule.
extension ActionRecord {
    var canPromoteToTask: Bool { kind == "opportunity" && state == "open" && validity == "current" }
}
extension ControlCenter {
    // Nature-scoped projections behind the 问题 and 目标 entrances. The
    // coordinator may replace these with published arrays from the store.
    var openQuestions: [ActionRecord] { openOutcomes(nature: .question) }
    var openGoals: [ActionRecord] { openOutcomes(nature: .goal) }
    var untriagedSuggestions: [ActionRecord] { openOutcomes(nature: .unknown) }
    private func openOutcomes(nature: ActionNature) -> [ActionRecord] {
        actionRecords.filter { $0.nature == nature.rawValue && $0.kind == "opportunity" && $0.state == "open" && $0.validity == "current" }
    }
}

extension ControlCenter {
    /// Splitting and re-judging share the detach step. Re-judging then reuses
    /// the existing grouping channel, so receipts and validation stay the same.
    func splitRecordingExpression(sourceIDs: Set<String>) async throws -> Int {
        guard let store else { throw VoiceOSError("资料库尚未打开") }
        let count = try await store.detachRecordingsFromExpressions(sourceIDs: sourceIDs)
        await refresh()
        return count
    }
    func rejudgeRecordingExpressions(sourceIDs: Set<String>) async throws -> Int {
        guard let store else { throw VoiceOSError("资料库尚未打开") }
        guard let port = textModels?.recordingExpressions else { throw VoiceOSError("需要先配置文本模型，才能重新判断连续表达") }
        guard !fullRecordingBusy, understandingSource == nil else { throw VoiceOSError("当前录音仍在处理，完成后再重新判断") }
        _ = try await store.detachRecordingsFromExpressions(sourceIDs: sourceIDs)
        let groups = try await store.connectRecordingExpressions(using: port)
        await refresh()
        queueRecordingTitles()
        queueTopicOrganization()
        return groups.count
    }
}
struct WorkspaceHeading: View {
    let eyebrow: String
    let title: String
    var subtitle: String = ""
    var body: some View {
        WorkspacePageHeading(eyebrow: eyebrow, title: title, subtitle: subtitle)
            .textSelection(.enabled)
    }
}
func workspaceStateLabel(_ value:String) -> String {
    switch value {
    case "queued": return "排队中"
    case "running": return "处理中"
    case "reserved": return "等待结果"
    case "completed": return "已完成"
    case "failed": return "处理失败"
    case "blocked": return "等待条件"
    case "cancelled": return "已取消"
    case "frozen": return "已冻结"
    case "unknown": return "结果未知"
    case "rejected": return "未接纳"
    case "saved": return "已保存"
    case "reference_only": return "仅作参考"
    case "interrupted": return "处理中断"
    case "quarantined": return "已隔离"
    case "trashed": return "已移入回收站"
    default: return "状态待确认"
    }
}
fileprivate func displayTitle(_ raw:String) -> String { MaterialNaming.displayName(MarkdownDocument.plainTitle(raw)) }
fileprivate func fittedDisplayTitle(_ raw:String) -> String { WorkspaceTitleFit.present(displayTitle(raw)).title }
fileprivate let recentSearchDefaultsKey = "voiceos.recentSearches.v1"
/// Fixed widths and icon boxes follow the reading size up to 1.3, so 特大 still fits a desktop window.
func vosLayoutScale(_ scale: CGFloat) -> CGFloat { min(max(scale, 1), 1.3) }
struct WorkspaceRow: View {
    enum TrailingStyle {
        case secondary
        case status(Color)
        case link
        case dot(Color)
        case badge(WorkspaceBadge.Tone)
        /// Navigation only: a chevron, with the verb kept for hover and VoiceOver.
        /// For lists where every row would otherwise repeat the same 查看… label.
        case chevron
    }
    struct CompletionControl {
        let enabled: Bool
        let complete: () -> Void
    }
    @Environment(\.workspacePalette) private var palette
    @Environment(\.vosTextScale) private var textScale
    let title: String
    let subtitle: String
    /// Colors the second line without changing its type; reminder exceptions read in warning.
    var subtitleTone: Color? = nil
    var icon: String = "doc.text"
    var materialIcon: MaterialRowIconKind? = nil
    var iconTint: Color? = nil
    var trailing: String = ""
    var trailingStyle: TrailingStyle = .secondary
    /// Spoken status for the dot style, which carries no text of its own.
    var statusAccessibility: String = ""
    var trailingGutter: CGFloat = 0
    var titleLineLimit: Int? = nil
    var completion: CompletionControl? = nil
    let open: () -> Void
    var body: some View {
        if let completion {
            // The open button fills the row so hover and click share one area.
            // The completion switch stacks above it in the leading slot.
            ZStack(alignment:.topLeading) {
                Button(action:completion.complete) {
                    Image(systemName:"circle").vosFont(21)
                        .foregroundStyle(completion.enabled ? palette.accent : palette.disabledText)
                        .frame(width:30 * vosLayoutScale(textScale),height:30 * vosLayoutScale(textScale),alignment:.top)
                        .padding(.leading,10).padding(.top,10).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(!completion.enabled)
                    .help("标为完成").accessibilityLabel("标为完成：" + title)
                    .zIndex(1)
                Button(action:open) {
                    HStack(alignment:.top,spacing:14) {
                        Color.clear.frame(width:30 * vosLayoutScale(textScale),height:30 * vosLayoutScale(textScale))
                        titleAndTrailing
                    }
                    .padding(.vertical,10).padding(.horizontal,10).padding(.trailing,trailingGutter)
                    .contentShape(RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                    .accessibilityElement(children:.combine)
                }.buttonStyle(.plain).accessibilityLabel(accessibilityText)
                    .zIndex(0)
            }
            .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.panelRadius)
        } else {
            Button(action:open) {
                HStack(alignment:.top,spacing:14) {
                    let iconSize = 30 * vosLayoutScale(textScale)
                    if let materialIcon {
                        MaterialRowIcon(kind: materialIcon, size: iconSize)
                    } else {
                        Image(systemName:icon).vosFont(WorkspaceText.rowTitle.size).foregroundStyle(iconTint ?? palette.accent)
                            .frame(width:iconSize,height:iconSize).background(palette.selection.opacity(0.6),in:RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
                            .accessibilityHidden(true)
                    }
                    titleAndTrailing
                }.padding(.vertical,10).padding(.horizontal,10).padding(.trailing,trailingGutter)
                    .contentShape(RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                    .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.panelRadius)
                    .accessibilityElement(children:.combine)
            }.buttonStyle(.plain)
                .accessibilityLabel(accessibilityText)
        }
    }
    private var accessibilityText: String {
        var parts=[title]
        if !subtitle.isEmpty { parts.append(subtitle) }
        if !statusAccessibility.isEmpty { parts.append(statusAccessibility) }
        else if case .chevron = trailingStyle, !trailing.isEmpty { parts.append(trailing) }
        return parts.joined(separator:" · ")
    }
    private var titleAndTrailing: some View {
        HStack(alignment:.top,spacing:14) {
            VStack(alignment:.leading,spacing:3) {
                Text(title).vosFont(WorkspaceText.rowTitle.size, weight: .medium).lineSpacing(3).lineLimit(titleLineLimit ?? (textScale >= 1.3 ? 3 : 2)).fixedSize(horizontal:false,vertical:true).help(title)
                if !subtitle.isEmpty { Text(subtitle).vosFont(WorkspaceText.meta).foregroundStyle(subtitleTone ?? palette.secondaryText).lineSpacing(3).lineLimit(textScale >= 1.3 ? 3 : 2).fixedSize(horizontal:false,vertical:true).help(subtitle) }
            }
            Spacer(minLength:8)
            if showsTrailing { trailingLabel }
        }
    }
    private var showsTrailing: Bool {
        if case .dot = trailingStyle { return true }
        return !trailing.isEmpty
    }
    @ViewBuilder private var trailingLabel: some View {
        switch trailingStyle {
        case .secondary:
            Text(trailing).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1).help(trailing).padding(.top,3)
        case .status(let color):
            Text(trailing).vosFont(WorkspaceText.meta).foregroundStyle(color).lineLimit(1).help(trailing).padding(.top,3)
        case .link:
            HStack(spacing:3) {
                Text(trailing).vosFont(WorkspaceText.meta).lineLimit(1)
                Image(systemName:"chevron.right").vosFont(WorkspaceText.caption.size, weight: .semibold)
            }.foregroundStyle(palette.accent).padding(.top,3)
        case .dot(let color):
            HStack(spacing:5) {
                Circle().fill(color).frame(width:6,height:6).accessibilityHidden(true)
                if !trailing.isEmpty { Text(trailing).vosFont(WorkspaceText.meta).foregroundStyle(color).lineLimit(1) }
            }.padding(.top,3).help(trailing)
        case .badge(let tone):
            WorkspaceBadge(text:trailing, tone:tone).padding(.top,1).help(trailing)
        case .chevron:
            WorkspaceRowChevron().padding(.top,3).help(trailing)
        }
    }
}
private struct SourceRailRow: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.vosTextScale) private var textScale
    let title: String
    let subtitle: String
    let icon: MaterialRowIconKind
    let isSelected: Bool
    let open: () -> Void

    var body: some View {
        Button(action: open) {
            HStack(spacing: 9) {
                MaterialRowIcon(kind: icon, size: 27)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).vosFont(WorkspaceText.rowTitle)
                        .foregroundStyle(palette.text)
                        .lineLimit(textScale >= 1.3 ? 2 : 1)
                    if !subtitle.isEmpty {
                        Text(subtitle).vosFont(WorkspaceText.meta)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(textScale >= 1.3 ? 2 : 1)
                    }
                }
                Spacer(minLength: 8)
                WorkspaceRowChevron()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
            .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.panelRadius, isSelected: isSelected)
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct WorkspaceAttentionDot: View {
    @ObservedObject var model: ControlCenter
    @ObservedObject var inbox: RecordingInbox
    let open: () -> Void
    @Environment(\.workspacePalette) private var palette
    var body: some View {
        let attention = model.workspaceAttentionSnapshot
        let count = attention.count
        let inboxAttentionCount = inbox.pendingItems.filter { $0.state == .needsAttention }.count
        let inboxNeedsAttention = inboxAttentionCount > 0 || !inbox.folderErrors.isEmpty
        if count > 0 || inboxNeedsAttention {
            let parts = [count > 0 ? "处理事项 \(count)" : nil,
                         inboxAttentionCount > 0 ? "录音 \(inboxAttentionCount)" : nil,
                         !inbox.folderErrors.isEmpty ? "入口读取失败" : nil].compactMap { $0 }
            let title = "需要查看" + (parts.isEmpty ? "" : " · " + parts.joined(separator:" · "))
            let total = count + inboxAttentionCount
            // A label plus a count capsule fits the 160pt sidebar on one line;
            // the full breakdown lives in the tooltip and accessibility label.
            Button(action:open) {
                HStack(spacing:8) {
                    Circle().fill(palette.warning)
                        .frame(width:6,height:6).accessibilityHidden(true)
                    Text("需要查看").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
                    Spacer(minLength:4)
                    // The dot carries the warning hue; the count stays neutral so
                    // 11pt digits keep AA contrast (warning-on-tint is ~4.1:1).
                    if total > 0 { WorkspaceBadge(text:"\(total)") }
                    else if !inbox.folderErrors.isEmpty { WorkspaceBadge(text:"!") }
                }.padding(.horizontal,8).padding(.vertical,6)
                    .contentShape(Rectangle()).workspaceHoverHighlight()
            }.buttonStyle(.plain).help(title).accessibilityLabel(title + "，打开处理情况")
        }
    }
}

// Rebuilt only when records or reading states change; survives body re-evaluation.
private final class MaterialPageCache {
    struct Key: Equatable { let records: Int; let states: Int }
    var key: Key?
    var page: MaterialReadingPage?
}

// Rebuilt only when records, secondary data, the minute or the filter change;
// survives body re-evaluation.
private final class ActionPageCache {
    struct Key: Equatable { let records: Int; let secondary: Int; let minute: Int; let filter: ActionFilter }
    var key: Key?
    var todoActions: [ActionRecord] = []
    var timeSurface: ActionTimeSurface?
    var rowReads: ActionRowReads?
    var nextStepCounts: [String: Int] = [:]
}

// Rebuilt only when the records or topics generations change; survives body
// re-evaluation, so search keystrokes and topic-page renders reuse it.
private final class TopicListingCache {
    struct Key: Equatable { let records: Int; let topics: Int }
    var key: Key?
    var listings: [TopicListing] = []
    var byID: [String: TopicListing] = [:]
}

// Rebuilt only when the records/secondary generations or the cited action set
// change; keeps `currentActionKeys` from rescanning every action per body pass.
private final class TopicActionKeysCache {
    struct Key: Equatable { let records: Int; let secondary: Int; let actionIDs: Set<String> }
    var key: Key?
    var actionKeys: [String] = []
}

// Rebuilt only when records or secondary data change; survives body re-evaluation.
private final class SearchSuggestionCache {
    struct Key: Equatable { let records: Int; let claims: Int }
    struct Entry {
        let id: String
        let title: String
        var materialIcon: MaterialRowIconKind? = nil
        let open: () -> Void
    }
    var key: Key?
    var materials: [Entry] = []
    var topics: [Entry] = []
    var tasks: [Entry] = []
    var claims: [Entry] = []
    var eligibleClaimIDs: Set<String> = []
}

struct WorkspaceView: View {
    @ObservedObject var model: ControlCenter
    @AppStorage("voiceos.workspaceTheme") private var theme = WorkspaceTheme.graphite
    @AppStorage("voiceos.backupRetention") private var backupRetention = 7
    @AppStorage("voiceos.sourceRail.visible") private var sourceRailVisible = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.vosTextScale) private var textScale
    private var palette: WorkspacePalette { WorkspacePalette(theme: theme) }
    // 笔记即首页：打开应用先落在文章列表；旧首页作为收件箱一键可达。
    @State private var page: WorkspacePage = .notes
    @State private var path: [WorkspaceNavigationEntry] = []
    @State private var scrollPositions: [WorkspaceNavigationEntry: ScrollPosition] = [:]
    @State private var sourceScrollPositions: [String: ScrollPosition] = [:]
    @State private var sourceFoldStates: [String: SourceFoldState] = [:]
    @State private var notePageHasNote = false
    @State private var noteSidebar: NoteSidebarTab? = nil
    @State private var noteDiscussionLoading = false
    @State private var topicID: String?
    @State private var topicTab = "概览"
    @State private var topicReadingMode = "卡片"
    @State private var showingDiscussion = false
    @State private var discussionContext: String?
    @State private var discussionDraft = ""
    @State private var discussionDraftSessionID: String?
    @State private var discussionDrafts: [String: String] = [:]
    @State private var pendingURL: URL?
    @State private var showingOutcome = false
    @State private var materialFilter: MaterialReadingFilter = .daily
    @State private var actionFilter: ActionFilter = .todo
    @State private var actionDueSelection: ActionDueSelection?
    @State private var savedViews: [SavedWorkspaceView] = []
    @State private var showingSaveView = false
    @State private var savingView = false
    @State private var newViewName = ""
    @State private var saveViewPage: SavedViewPage = .materials
    @State private var saveViewFilter = ""
    @State private var pendingDeleteView: SavedWorkspaceView?
    @State private var focusedActionIDs: Set<String> = []
    @State private var showingPlanToday = false
    @State private var planningToday = false
    @State private var planSelection: [String] = []
    @State private var planLimitHint = ""
    @State private var reminderSettingsTarget: WorkspaceReminderSettingsTarget?
    @State private var actionKeyboardHighlightID: String?
    @FocusState private var actionListFocused: Bool
    @State private var materialKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var materialListFocused: Bool
    @State private var themeKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var themeListFocused: Bool
    @State private var clueKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var clueListFocused: Bool
    @State private var unlinkedKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var unlinkedListFocused: Bool
    @State private var topicMaterialKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var topicMaterialListFocused: Bool
    @State private var topicReviewKeyboardFocus = WorkspaceKeySelection()
    @State private var topicReadingStates: [String: TopicReadingUIState] = [:]
    @FocusState private var topicReviewListFocused: Bool
    @State private var noteReadingFilter: SourceReadingState?
    @State private var readingStates: [String: SourceReadingState] = [:]
    @State private var readingStatesRevision = 0
    @State private var modelBaseURL = ""
    @State private var modelName = LocalTextModel.defaultModel
    @State private var modelNoteEffort = "high"
    @State private var modelTopicEffort = "high"
    @State private var modelReviewEffort = "high"
    @State private var modelAPIKey = ""
    @State private var modelSaving = false
    @State private var modelTestResult: String?
    @State private var settingsQuery = ""
    @State private var settingsCategory = SettingsCategory.common
    @AppStorage("voiceos.note.annotations.visible") private var showNoteAnnotations = true
    @State private var materialPageCache = MaterialPageCache()
    @State private var actionPageCache = ActionPageCache()
    @State private var topicListingCache = TopicListingCache()
    @State private var topicActionKeysCache = TopicActionKeysCache()
    @State private var searchSuggestionCache = SearchSuggestionCache()
    @State private var readingPlans: [IncrementalPlan] = []
    @State private var selectingActions = false
    @State private var selectedActionIDs: Set<String> = []
    @State private var pendingBatchState: LocalActionState?
    @State private var batchRunning = false
    @State private var query = ""
    @FocusState private var searchFocused: Bool
    @State private var searchKeyboardFocus = WorkspaceKeySelection()
    @FocusState private var searchListFocused: Bool
    @FocusState private var summaryPendingFocus: Bool
    @FocusState private var summaryTodayFocus: Bool
    @State private var searchHits: [SearchHit] = []
    @State private var searchTotals: [SearchHit.Kind: Int] = [:]
    @State private var searchExpandedKinds: Set<SearchHit.Kind> = []
    @State private var searchFailed = false
    @State private var searchBusy = false
    @State private var showSlowSearch = false
    @State private var searchGeneration = 0
    @State private var lastSearchAnnouncement = ""
    @State private var recentSearches: [String] = UserDefaults.standard.stringArray(forKey: recentSearchDefaultsKey) ?? []
    @State private var searchArrowMonitor: Any?
    @State private var taskFeedbackDrafts: [String: TaskFeedbackDraft] = [:]
    @State private var creatingTopic = false
    @State private var savingTopic = false
    @State private var newTopicTitle = ""
    @State private var editingTopicID: String? = nil
    @State private var mergingTopicID: String?
    @State private var mergeTargetID = ""
    @State private var mergingTopic = false
    @State private var topicFocus: ConversationReflectionFocus?
    @State private var topicQuery = ""
    @State private var showingClues = false
    @State private var reviewPeriod = ReflectionPeriod.week
    @State private var reviewAnchor = Date()
    @State private var error = ""
    @State private var errorRetry: (message: String, action: () -> Void)?
    @State private var topicLoadToken = 0
    @State private var topicFocusTopicID: String?
    @State private var topicLoadError = ""
    @State private var showStartupProgress = false
    @State private var actionUndo: ActionUndoState?
    @State private var resultFeedbackTarget: ActionRecord?
    @State private var localCompletionOffer: ActionRecord?
    @State private var showingPendingReminderSyncs = false
    @State private var showingBackupRestore = false
    @State private var confirmingLocalSpeechDelete = false
    @State private var nextActionOutcome: ActionRecord?
    @State private var completingOutcome: ActionRecord?
    @State private var toastMessage: String?
    @State private var showingWeeklyReview = false
    @Environment(\.openWindow) private var openWindow
    private var discussionIsPresented: Bool {
        showingDiscussion && discussionDraftSessionID != nil && discussionDraftSessionID == model.discussionSession?.id
    }
    private var topic: ReflectionQuestion? { model.workspaceTopics.first { $0.id == topicID } }
    private var sourceIDs: Set<String> { Set(topicID.flatMap { model.workspaceTopicSources[$0] } ?? []) }
    private var deliveries: [AssistantExecutionRecord] { model.sortedAssistantDeliveries(model.assistantExecutions.filter { $0.validity == "current" && $0.state == "completed" }) }
    private var activeMaterials: [SourceRecord] { model.records.filter { !$0.isArchived && !$0.isTrashed } }
    private var section: String {
        switch page {
        case .themes: "主题"
        case .materials: "材料"
        case .notes: "笔记"
        case .note: "笔记"
        case .monitor: "消息监测"
        case .source: sourceOpenedFromTheme ? "主题" : "材料"
        case .goals: "目标"
        case .finance: "财务"
        case .task(let id): model.sourcePageIndex.allAction(for: id)?.nature == ActionNature.goal.rawValue ? "目标" : "行动"
        case .actions,.delivery: "行动"
        case .settings: "设置"
        case .capture: "记录想法"
        case .initiate: "启动"
        case .search: "搜索"
        case .tool(let name): name
        }
    }
    private var sourceOpenedFromTheme: Bool {
        // Keep the material page in the navigation path it was opened from.
        for previous in path.reversed() {
            switch previous.page {
            case .themes: return true
            case .materials, .actions, .search, .capture, .settings, .initiate: return false
            default: continue
            }
        }
        return false
    }
    var body: some View {
        alertContent
    }
    private var chrome: some View {
        NavigationSplitView {
            sidebar.navigationSplitViewColumnWidth(min: 160, ideal: 190 * vosLayoutScale(textScale), max: 300)
        } detail: {
            HStack(spacing:0) {
                mainColumn
                if discussionIsPresented && !isNotePage {
                    Divider()
                    WorkspaceDiscussionView(model:model,draft:$discussionDraft,close:{ showingDiscussion=false },openSource:{ go(.source($0)) })
                        .frame(minWidth:290,idealWidth:320,maxWidth:380)
                }
            }
            .navigationTitle(page == .notes ? model.libraryTitle : (showsBreadcrumb ? breadcrumb : section))
            .toolbar { workspaceToolbar }
            .toolbarBackgroundVisibility(isMaterialDetail ? .visible : .automatic, for: .windowToolbar)
        }
        .navigationSplitViewStyle(.balanced)
    }
    private var styledContent: some View {
        chrome
            .vosFont(WorkspaceText.body).foregroundStyle(palette.text).background(palette.canvas).tint(palette.accent)
            .windowCanvasTint(palette.canvas)
            .environment(\.workspacePalette, palette)
            .environment(\.vosTextScale, model.textSize.scale)
            .dynamicTypeSize(model.textSize.dynamicType)
            .frame(minWidth:980,minHeight:700)
            .onExitCommand {
                if isNotePage && noteSidebar != nil { noteSidebar = nil }
                else if discussionIsPresented { showingDiscussion = false }
                else if selectingActions { exitActionSelection() }
                else if page == .search {
                    if !query.isEmpty { query="";searchFocused=true;searchKeyboardFocus.id=nil }
                    else { back() }
                }
                else if !path.isEmpty { back() }
            }
            .onChange(of:model.pendingWorkspacePageRequest) { _, request in
                guard let request else { return }
                model.pendingWorkspacePageRequest = nil
                switch request {
                case .home, .notes: openSidebarPage(.notes)
                case .themes: openSidebarPage(.themes)
                case .materials: openSidebarPage(.materials)
                case .actions: openSidebarPage(.actions)
                case .monitor: openSidebarPage(.monitor)
                case .initiate: openSidebarPage(.initiate)
                case .processing: openSidebarPage(.tool("处理情况"))
                case .back: back()
                }
            }
            .workspaceToast($toastMessage)
            .navigationTitle(model.libraryTitle)
            .focusedSceneValue(\.voiceOSController,model)
    }
    private var lifecycleContent: some View {
        styledContent
            .task { await model.start() }
            .task(id:model.initialized) { if model.initialized { readingStates = await model.readingStates(); readingStatesRevision &+= 1 } }
            .task(id:model.initialized) { if model.initialized { savedViews = await model.savedWorkspaceViews() } }
            .task(id:topicLoadKey) {
                guard page == .themes, let id=topicID else {
                    topicFocus=nil;topicFocusTopicID=nil
                    if !topicLoadError.isEmpty {
                        if error == topicLoadError { error="" }
                        if errorRetry?.message == topicLoadError { errorRetry=nil }
                    }
                    topicLoadError=""
                    return
                }
                do {
                    let focus=try await model.loadTopicReflection(id)
                    guard topicID == id, !Task.isCancelled else { return }
                    topicFocus=focus;topicFocusTopicID=id
                    if !topicLoadError.isEmpty, error == topicLoadError { error="";errorRetry=nil }
                    topicLoadError=""
                } catch {
                    guard topicID == id, !Task.isCancelled else { return }
                    if topicFocusTopicID != id { topicFocus=nil;topicFocusTopicID=nil }
                    topicLoadError=error.localizedDescription
                    fail(topicLoadError, retry:{ topicLoadToken += 1 })
                }
            }
            .onChange(of:page) { _, next in
                model.stopPlayback()
                noteSidebar = nil
                showingDiscussion = false
                if next != .search { searchFocused = false }
                if case .source(let id) = next { model.selected = id }
            }
            .onChange(of:model.selected) { _, id in
                model.stopPlayback()
                Task { await model.refreshSourceDiscussions(); await model.refreshAssociationSelection() }
            }
            .onChange(of:model.pendingWorkspaceSourceID) { _, id in
                guard let id else { return }
                model.pendingWorkspaceSourceID = nil
                go(.source(id))
            }
            .onChange(of:model.pendingWorkspaceRoute) { _, _ in consumePendingNavigation() }
            .onChange(of:model.pendingWorkspaceTaskID) { _, _ in consumePendingNavigation() }
            .onChange(of:model.taskPresentation) { _, _ in
                if let id=model.focusedTaskID { go(.task(id)) } else { go(.actions) }
            }
            .onChange(of:model.fullRecordingInput?.id) { _, id in
                if id != nil { go(.tool("导入录音")); showingDiscussion=false }
                else if page == .tool("导入录音") { back() }
            }
            .onChange(of:page) { _, next in if next != .actions { exitActionSelection() } }
            .onChange(of:actionFilter) { _, filter in actionKeyboardHighlightID=nil;if !filter.usesTodoList { exitActionSelection() } }
            .onChange(of: actionDueSelection) { actionKeyboardHighlightID = nil }
            .onChange(of:materialFilter) { _, _ in materialKeyboardFocus.id=nil }
            .onOpenURL { url in if model.initialized { routeExternalURL(url) } else { pendingURL=url } }
            .onChange(of:model.initialized) { _, ready in if ready,let url=pendingURL { pendingURL=nil;routeExternalURL(url) } }
            .onAppear { consumePendingNavigation() }
    }
    private var sheetContent: some View {
        lifecycleContent
            .sheet(isPresented:$model.choosingReminderCalendar) {
                VStack(alignment:.leading,spacing:16) {
                    Text("选择提醒事项清单").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
                    ForEach(model.reminderCalendars) { calendar in Button(calendar.title) { Task { model.proposedReminderCalendarID=calendar.id; await model.saveReminderConnection() } }.disabled(model.remindersBusy) }
                    if !model.status.isEmpty { Text(model.status).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
                    HStack {
                        Button("取消") { model.choosingReminderCalendar=false }.buttonStyle(.workspaceSecondary).keyboardShortcut(.cancelAction)
                        Spacer()
                    }
                }.padding(WorkspaceMetrics.contentPadding)
                    .frame(minWidth:440,idealWidth:440,maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
                    .workspaceModalSurface()
            }
            .sheet(item:$model.pendingScheduleEffect) { effect in ReminderScheduleConfirmationView(effect:effect,model:model) { model.pendingScheduleEffect=nil } }
            .sheet(isPresented:$showingOutcome) {
                OutcomeFollowupView(actions:model.visibleOutcomeFollowups,
                    onRecord:{ action in showingOutcome=false;go(.task(action.id)) },
                    onOpen:{ action in showingOutcome=false;go(.task(action.id)) },
                    onSkip:{ model.skipOutcome($0) },
                    onOpenActions:{ go(.actions) },
                    onDone:{ showingOutcome=false })
            }
            .sheet(isPresented:$showingWeeklyReview) {
                WeeklyReviewView(model:model,openTask:{ id in showingWeeklyReview=false;go(.task(id)) },openActions:{ showingWeeklyReview=false;go(.actions) },openFinance:{ showingWeeklyReview=false;openSidebarPage(.finance) },openFilter:{ filter in actionFilter=filter; showingWeeklyReview=false; go(.actions) })
            }
            .onChange(of:showingWeeklyReview) { _, shown in if !shown { Task { focusedActionIDs = await model.focusedActionIDs() } } }
            .sheet(isPresented:$showingSaveView) { saveViewSheet }
            .sheet(isPresented:$showingPlanToday) { planTodaySheet }
            .sheet(item:$reminderSettingsTarget) { target in
                ReminderSettingsView(action:target.action,snapshot:target.snapshot,model:model) { reminderSettingsTarget=nil }
            }
            .sheet(item:$resultFeedbackTarget) { action in ActionFeedbackView(action:action,model:model) { resultFeedbackTarget=nil } }
            .sheet(isPresented:$showingPendingReminderSyncs) { pendingReminderSyncSheet }
            .sheet(isPresented:$showingBackupRestore) { BackupLibraryRestoreView(currentRoot:model.libraryRoot) { showingBackupRestore=false } }
            .sheet(isPresented: mergeTopicSheetPresented) { mergeTopicSheet }
            .environment(\.workspacePalette, palette)
    }
    private var alertContent: some View {
        sheetContent
            .alert("无法导入录音或视频", isPresented: importIssueAlertPresented) {
                Button("好") { model.fullRecordingImportIssue = nil }
            } message: {
                Text(model.fullRecordingImportIssue ?? "")
            }
            .alert(batchConfirmTitle, isPresented: batchAlertPresented) {
                Button("取消", role: .cancel) { pendingBatchState = nil }
                Button(pendingBatchState == .dismissed ? "不再跟进" : "标为完成") {
                    guard let state = pendingBatchState else { return }
                    pendingBatchState = nil
                    Task { await applyActionBatch(state) }
                }
            } message: {
                Text(batchConfirmMessage)
            }
            .alert("删除视图？", isPresented: deleteViewAlertPresented) {
                Button("取消", role: .cancel) { pendingDeleteView = nil }
                Button("删除", role: .destructive) {
                    guard let view = pendingDeleteView else { return }
                    pendingDeleteView = nil
                    deleteSavedView(view)
                }
            } message: {
                Text(pendingDeleteView.map { "会从侧栏移除「\($0.name)」，材料与行动不受影响。" } ?? "")
            }
    }
    private var saveViewSheet: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("保存当前视图").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
            Text(saveViewPage == .materials ? "材料 · " + saveViewFilter : "行动 · " + saveViewFilter).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            TextField("视图名称",text:$newViewName).workspaceFieldSurface()
                .onChange(of:newViewName) { _, value in if value.count > ControlCenter.savedViewNameLimit { newViewName = String(value.prefix(ControlCenter.savedViewNameLimit)) } }
            if savedViews.count >= ControlCenter.savedViewsLimit {
                Text("最多保存 \(ControlCenter.savedViewsLimit) 个视图，可先删除一个。").vosFont(WorkspaceText.meta).foregroundStyle(palette.danger)
            } else if savedViews.contains(where: { $0.name == trimmedNewViewName }) {
                Text("已有同名视图，请换一个名称。").vosFont(WorkspaceText.meta).foregroundStyle(palette.danger)
            }
            HStack {
                Button("取消") { showingSaveView=false }.buttonStyle(.workspaceSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("保存") { Task { await saveView() } }.buttonStyle(.workspacePrimary).keyboardShortcut(.defaultAction).disabled(!canSaveView || savingView)
            }
        }.padding(WorkspaceMetrics.contentPadding).frame(width:400)
            .workspaceModalSurface()
    }
    private var importIssueAlertPresented: Binding<Bool> {
        Binding(get: { model.fullRecordingImportIssue != nil }, set: { if !$0 { model.fullRecordingImportIssue = nil } })
    }
    private var batchAlertPresented: Binding<Bool> {
        Binding(get: { pendingBatchState != nil }, set: { if !$0 { pendingBatchState = nil } })
    }
    private var deleteViewAlertPresented: Binding<Bool> {
        Binding(get: { pendingDeleteView != nil }, set: { if !$0 { pendingDeleteView = nil } })
    }
    private var completingOutcomeAlertPresented: Binding<Bool> {
        Binding(get: { completingOutcome != nil }, set: { if !$0 { completingOutcome = nil } })
    }
    private var mainColumn: some View {
        VStack(spacing:0) {
            workspaceErrorBanner
            Group {
                if !model.startupIssue.isEmpty {
                    ContentUnavailableView {
                        Label("资料库尚未打开",systemImage:"exclamationmark.triangle")
                    } description: {
                        Text(model.startupIssue).textSelection(.enabled)
                    } actions: {
                        Button("重试打开资料库") { Task { await model.start() } }.buttonStyle(.workspacePrimary)
                        Button("打开其他资料库",action:chooseLibrary).buttonStyle(.workspaceSecondary)
                    }
                } else if workspaceStarting && (page != .notes || model.startupNoteRows == nil) {
                    if showStartupProgress {
                        ProgressView("正在打开资料库…").controlSize(.small).frame(maxWidth:.infinity,maxHeight:.infinity)
                    } else { Color.clear }
                } else { pageContent }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            if !error.isEmpty, error != model.workspaceLastError {
                HStack(alignment:.firstTextBaseline,spacing:10) {
                    WorkspaceNoticeText(message:error,severity:.danger)
                    if let retry = errorRetry, retry.message == error { Button("重试") { retry.action() } }
                    Button { error="";errorRetry=nil } label: { Image(systemName:"xmark").vosFont(WorkspaceText.caption) }
                        .buttonStyle(.plain).accessibilityLabel("关闭错误提示")
                }.padding(.horizontal,20).padding(.vertical,10)
            }
            if model.dictationActive || model.dictationSealing {
                DictationRecordingBar(model: model)
            } else if model.workspaceProcessingBarVisible, page != .tool("处理情况"), !showsProcessingInMaterial {
                WorkspaceProcessingBar(model: model) { go(.tool("处理情况")) }
            }
        }.frame(minWidth:440)
            .workspaceSlowLoading(workspaceStarting, into: $showStartupProgress)
    }
    private var isMaterialDetail: Bool {
        if case .source = page { return true }
        return false
    }

    private var showsProcessingInMaterial: Bool {
        guard case .source(let id) = page,
              let source = model.sourcePageIndex.recordsByID[id], !source.isTrashed,
              !model.dictationBusy, model.pausedActionBatch?.isRunning != true,
              model.workspaceProcessingTitle != nil,
              let processingID = model.workspaceProcessingSourceID else { return false }
        return processingID == id || model.sourcePageIndex.expression(for: id)?.sourceIDs.contains(processingID) == true
    }

    private var workspaceStarting: Bool { !model.initialized || !model.workspaceLoaded }
    @ViewBuilder private var workspaceErrorBanner: some View {
        if let message = model.workspaceLastError {
            HStack(alignment:.firstTextBaseline,spacing:12) {
                Label(message,systemImage:"exclamationmark.triangle.fill").vosFont(WorkspaceText.meta).foregroundStyle(palette.danger).textSelection(.enabled)
                Spacer(minLength:8)
                if model.workspaceLastErrorRetry != nil { Button("重试") { model.retryWorkspaceError() } }
                Button { model.clearWorkspaceError() } label: { Image(systemName:"xmark").vosFont(WorkspaceText.caption) }
                    .buttonStyle(.plain).accessibilityLabel("关闭错误提示")
            }.padding(.horizontal,20).padding(.vertical,10).background(palette.surface)
        }
    }
    private var topicLoadKey: TopicLoadKey {
        guard page == .themes, let id = topicID else {
            return TopicLoadKey(topicID: nil, updatedAt: nil, recentOutcomeCount: 0, actionKeys: [], token: topicLoadToken)
        }
        let actionIDs = Set(topic?.organization?.sections?.flatMap(\.actionIDs) ?? [])
        return TopicLoadKey(topicID: id, updatedAt: topic?.updatedAt,
                            recentOutcomeCount: model.recentOutcomes.count,
                            actionKeys: topicActionKeys(for: actionIDs),
                            token: topicLoadToken)
    }
    /// 纯笔记阅读页：只有文章本体与「查看材料与原文」入口，材料工具不出现。
    @ViewBuilder private func noteReadingPage(_ id: String) -> some View {
        if let source = model.sourcePageIndex.recordsByID[id] {
            MaterialNoteReadingView(model: model, source: source,
                openSource: { id in openSourceOriginal(id) }, openSourceAnchor: openNoteSourceAnchor,
                openTask: { go(.task($0)) },
                openDiscussion: { conv in Task { await openSavedDiscussion(conv) } },
                openHistoryNote: { go(.note($0)) }, backToNotes: { back() },
                hasNote: $notePageHasNote,
                sidebar: $noteSidebar, discussionPanel: AnyView(noteDiscussionPanel),
                discussParagraph: { paragraph in
                    Task { await toggleDiscussion(force: true, prompt: "关于这段内容：\n“" + paragraph + "”\n\n") }
                })
                .id(id)
                .onChange(of: displayedNoteRevisionID) { _, _ in
                    if noteSidebar == .discussion {
                        noteSidebar = .history
                        showingDiscussion = false
                    }
                }
                .onChange(of: noteSidebar) { _, tab in
                    if tab == .discussion && (!discussionIsPresented || discussionContext != discussionKey) {
                        Task { await toggleDiscussion(force: true) }
                    }
                }
        } else { unavailable("这篇笔记暂时不可用",description:"可以回到笔记列表，或打开材料页。",actionTitle:"回到笔记") { go(.notes) } }
    }
    /// 保存视图区与行都单独成函数：侧栏表达式整体过大会触发类型检查超时。
    private var sidebarSelection: Binding<String?> {
        Binding(get: {
            if let saved = savedViews.first(where: {
                ($0.page == .materials && page == .materials && materialFilter.rawValue == $0.filter) ||
                ($0.page == .actions && page == .actions && actionFilter.rawValue == $0.filter)
            }) { return saved.id }
            return section
        }, set: { selection in
            guard let selection else { return }
            if let saved = savedViews.first(where: { $0.id == selection }) {
                openSavedView(saved)
            } else if let target = sidebarItems.first(where: { $0.title == selection }) {
                openSidebarPage(target.page)
            }
        })
    }

    private var sidebarItems: [(page: WorkspacePage, title: String, icon: String, id: String, count: Int)] {
        [(.notes, "笔记", "doc.text", "notes", 0),
         (.themes, "主题", "circle.hexagongrid", "themes", 0),
         (.materials, "材料", "books.vertical", "materials", 0),
         (.monitor, "消息监测", "bell.badge", "monitor", model.monitorOpenItemCount),
         (.actions, "行动", "checkmark.circle", "actions", 0),
         (.goals, "目标", "target", "goals", 0),
         (.finance, "财务", "chart.bar.xaxis", "finance", 0),
         (.initiate, "启动", "arrow.up.forward", "initiate", 0)]
    }

    private func openSidebarPage(_ target: WorkspacePage) {
        path = []
        page = target
        if target == .themes { topicID=nil; topicFocus=nil }
        error = ""
    }

    private var sidebar: some View {
        VStack(alignment:.leading, spacing:8) {
            List(selection: sidebarSelection) {
                ForEach(sidebarItems, id: \.id) { item in
                    let selected = sidebarSelection.wrappedValue == item.title
                    Button { openSidebarPage(item.page) } label: {
                        Label {
                            Text(item.title)
                        } icon: {
                            Image(systemName:item.icon)
                                .symbolRenderingMode(.monochrome)
                                .foregroundStyle(palette.text)
                        }
                            .foregroundStyle(palette.text)
                            .fontWeight(selected ? .semibold : .regular)
                            .frame(maxWidth:.infinity, alignment:.leading)
                            .padding(.horizontal, 4).padding(.vertical, 3)
                            .contentShape(Rectangle())
                            .workspaceHoverHighlight()
                            .background(selected ? palette.selection : .clear, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius))
                    }
                    .buttonStyle(.plain).tag(item.title).badge(item.count)
                    .accessibilityIdentifier("nav." + item.id)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
                if !savedViews.isEmpty {
                    Section("视图") {
                        ForEach(savedViews) { view in
                            Label(view.name, systemImage:view.page == .materials ? "books.vertical" : "checkmark.circle")
                                .frame(maxWidth:.infinity, alignment:.leading)
                                .padding(.horizontal, 4).padding(.vertical, 3)
                                .contentShape(Rectangle())
                                .workspaceHoverHighlight()
                                .tag(view.id)
                                .help(view.filter)
                                .accessibilityIdentifier("workspace.savedView." + view.name)
                                .contextMenu { Button("删除视图",role:.destructive) { pendingDeleteView=view } }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .tint(.primary)
            VStack(alignment:.leading,spacing:8) {
                if model.organizingTopics || model.assistantBusy || model.followupBusy {
                    HStack {
                        ProgressView().controlSize(.mini).accessibilityLabel("正在处理")
                        if model.organizingTopics { Text("AI 正在连接主题").font(.caption) }
                    }
                }
                if page != .tool("处理情况") {
                    WorkspaceAttentionDot(model: model, inbox: model.recordingInbox) { go(.tool("处理情况")) }
                }
                Button { go(.settings);showingDiscussion=false } label: {
                    Label("设置", systemImage:"gearshape")
                        .frame(maxWidth:.infinity, alignment:.leading)
                        .padding(5).contentShape(Rectangle()).workspaceHoverHighlight()
                }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("nav.settings")
                    .accessibilityAddTraits(page == .settings ? .isSelected : [])
            }.padding([.horizontal,.bottom], 14)
        }
            .onAppear { AppBrand.applyApplicationIcon() }
            .onChange(of: colorScheme) { _, _ in AppBrand.applyApplicationIcon() }
    }
    @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
        if !path.isEmpty {
            ToolbarItem(placement:.navigation) {
                Button("返回", systemImage:"chevron.left", action:back).help("返回上一页")
            }
        }
        ToolbarItemGroup(placement:.primaryAction) {
            Button("搜索全部内容", systemImage:"magnifyingglass") {
                if page == .search { searchFocused = true } else { go(.search) }
            }.help("搜索全部内容（⌘F）")
            if isNotePage {
                Button(noteSidebar == nil ? "展开侧栏" : "收起侧栏", systemImage: "sidebar.right") {
                    noteSidebar = noteSidebar == nil ? .history : nil
                }
                .help(noteSidebar == nil ? "展开侧栏" : "收起侧栏")
                .accessibilityIdentifier("workspace.note.sidebar")
            } else if discussionEntryAvailable {
                Button("讨论", systemImage:"sidebar.right") { Task { await toggleDiscussion() } }
                    .disabled(model.discussionSaving || model.discussionSending)
                    .help(discussionEntryHint)
                    .accessibilityIdentifier("workspace.discussion")
            }
            Button("记录想法", systemImage:"mic") { go(.capture) }.help("记录想法")
                .accessibilityIdentifier("workspace.capture")
        }
    }
    private var showsBreadcrumb: Bool {
        guard !path.isEmpty else { return false }
        switch page {
        case .source, .task, .delivery: return true
        default: return false
        }
    }
    private var breadcrumb: String {
        switch page {
        case .source(let id):
            let parent = sourceOpenedFromTheme ? "主题 / " + (sourceIDs.contains(id) ? topic?.title ?? "全部材料" : "全部材料") : "材料"
            if let expression = model.sourcePageIndex.expression(for: id), expression.sourceIDs.count > 1,
               let index = expression.sourceIDs.firstIndex(of: id) {
                return parent + " / 第 \(index + 1) 段原文"
            }
            return parent
        case .delivery: return "行动 / AI 交付"
        case .task: return "行动 / 任务与结果"
        case .themes: return topic.map { "主题 / " + $0.title } ?? "主题"
        default: return section
        }
    }
    @ViewBuilder private var pageContent: some View {
        switch page {
        case .themes:
            ScrollViewReader { proxy in
                scrolled { themes(proxy: proxy) }.id(navigationEntry)
            }
        case .notes:
            ScrollViewReader { proxy in
                scrolled { NotesLibraryView(model: model, readingFilter: $noteReadingFilter, openNote: { go(.note($0)) }, openMaterials: { go(.materials) }) }.id(navigationEntry)
            }
        case .note(let id):
            noteReadingPage(id)
        case .materials:
            ScrollViewReader { proxy in
                scrolled { materials }
                    .focusable()
                    .focused($materialListFocused)
                    .focusEffectDisabled()
                    .onKeyPress { handleMaterialListKey($0) }
                    .onChange(of:materialKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                    .onAppear {
                        requestMaterialListFocus()
                        restoreKeyboardScroll(proxy: proxy, id: materialKeyboardFocus.id)
                    }
            }
        case .actions:
            ScrollViewReader { proxy in
                scrolled { actions }
                    .focusable()
                    .focused($actionListFocused)
                    .focusEffectDisabled()
                    .onKeyPress { handleActionListKey($0) }
                    .onChange(of:actionKeyboardHighlightID) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                    .onChange(of:showingPlanToday) { _, shown in if !shown { requestActionListFocus() } }
                    .onChange(of:showingSaveView) { _, shown in if !shown { requestActionListFocus() } }
                    .onChange(of:reminderSettingsTarget?.id) { _, id in if id == nil { requestActionListFocus() } }
                    .onChange(of:resultFeedbackTarget?.id) { _, id in if id == nil { requestActionListFocus() } }
                    .onAppear {
                        requestActionListFocus()
                        restoreKeyboardScroll(proxy: proxy, id: actionKeyboardHighlightID)
                    }
                    .task(id:actionUndo?.token) {
                        guard actionUndo != nil else { return }
                        do { try await Task.sleep(for:.seconds(8)) } catch { return }
                        actionUndo=nil
                    }
                    .overlay(alignment:.bottom) {
                        VStack(spacing:8) {
                            if actionUndo != nil { actionUndoBar }
                            if selectingActions { actionSelectionBar }
                        }
                    }
            }
        case .goals:
            scrolled { WorkspaceGoalsView(model: model, goals: currentGoals, openGoal: { go(.task($0)) }) }
        case .finance:
            scrolled { MonthlyFinanceView(model: model) }
        case .initiate: TaskInitiationView(model:model,openSource:{ go(.source($0)) })
        case .source(let id):
            HStack(spacing:0) {
                if sourceRailVisible {
                    sourceRail(selectedID:id)
                    Divider()
                } else {
                    collapsedSourceRail
                }
                Group {
                    if let source=model.sourcePageIndex.recordsByID[id] {
                        if source.isTrashed { TrashedMaterialView(model:model,source:source) }
                        else {
                            WorkspaceSourceView(model:model,source:source,openTask:{ go(.task($0)) },openDelivery:{ go(.delivery($0)) },openDiscussion:{ id in Task { await openSavedDiscussion(id) } },openSource:{ go(.source($0)) },openSourceAnchor:openNoteSourceAnchor,openInitiation:{ id in
                                model.initiationSourceID = id
                                model.initiationText = model.sourcePageIndex.recordsByID[id]?.transcript ?? ""
                                go(.initiate)
                            },openFollowups:{ go(.tool("思想与下一步")) },openProcessing:{ go(.tool("处理情况")) },scroll:sourceScrollBinding(id),folds:sourceFoldBinding(id))
                                .id(id)
                        }
                    } else { unavailable("这份材料暂时不可用",description:"可以搜索其他材料，或回到主题。",actionTitle:"回到主题") { go(.themes) } }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            }
        case .delivery(let id):
            if let execution=model.assistantExecutions.first(where: { $0.id == id }) {
                WorkspaceDeliveryView(model:model,execution:execution,openTask:{ go(.task($0)) },openTopic:{ selectTopic($0) },discuss:{ Task { await toggleDiscussion(force:true) } })
            } else { unavailable("交付暂时不可用",description:"可以回到行动查看当前结果。") }
        case .task(let id):
            if let action=model.sourcePageIndex.allAction(for: id) {
                WorkspaceTaskView(model:model,action:action,draft:Binding(
                    get: { taskFeedbackDrafts[id] ?? TaskFeedbackDraft() },
                    set: { taskFeedbackDrafts[id] = $0 }
                ),openSource:{ go(.source($0)) },openDelivery:{ go(.delivery($0)) },discuss:{ Task { await toggleDiscussion(force:true) } })
                    .id(id)
            } else { unavailable("任务暂时不可用",description:"可以回到行动查看当前事项。") }
        case .monitor: scrolled { WorkspaceMonitorView(model:model) }
        case .settings: scrolled { settings }
        case .capture:
            VStack(alignment:.leading,spacing:0) {
                VStack(alignment:.leading,spacing:10) {
                    HStack {
                        if !model.dictationActive {
                            Button(model.dictationStarting ? "正在打开麦克风…" : "开始录音",
                                   systemImage: "mic", action: model.toggleCaptureDictation)
                                .buttonStyle(.workspacePrimary)
                                .disabled(!model.canToggleCaptureDictation || model.fullRecordingBusy)
                                .accessibilityIdentifier("capture.record")
                        }
                        Button("导入音频 / 视频") { model.chooseFullRecording() }.buttonStyle(.workspaceSecondary)
                    }
                    if let saved = model.lastSavedDictation,
                       model.sourcePageIndex.recordsByID[saved.id]?.isTrashed != true {
                        VStack(spacing: 8) {
                            HStack(spacing: 10) {
                                Label("录音已保存", systemImage: "checkmark.circle")
                                    .vosFont(WorkspaceText.meta)
                                if let status = model.dictationReceiptStatus(for: model.sourcePageIndex.recordsByID[saved.id] ?? saved) {
                                    Text(status).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                                        .accessibilityIdentifier("capture.record.processing")
                                }
                                Spacer()
                                Button(model.player == nil ? "回听" : "关闭回听",
                                       systemImage: model.player == nil ? "play" : "xmark") {
                                    if model.player != nil { model.stopPlayback() }
                                    else { Task { _ = await model.playSpan(saved, milliseconds: 0) } }
                                }
                                .buttonStyle(.workspaceQuietCompact)
                                .accessibilityIdentifier("capture.record.play")
                                Button("打开材料") { go(.source(saved.id)) }
                                    .buttonStyle(.workspaceQuietCompact)
                                    .disabled(model.sourcePageIndex.recordsByID[saved.id] == nil)
                                    .accessibilityIdentifier("capture.record.open")
                            }
                            if let player = model.player, let duration = saved.duration, duration.isFinite, duration > 0 {
                                RecordingPlaybackTimeline(player: player, duration: duration)
                            } else if let player = model.player {
                                NativePlayerView(player: player).frame(height: 56)
                            }
                        }
                        .padding(WorkspaceMetrics.containerPadding)
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                        .overlay {
                            RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius)
                                .strokeBorder(palette.border)
                                .allowsHitTesting(false)
                        }
                        .accessibilityElement(children: .contain)
                        .accessibilityIdentifier("capture.record.saved")
                    }
                    if let interrupted = model.lastInterruptedDictation,
                       (model.sourcePageIndex.recordsByID[interrupted.id] ?? interrupted).dictationRecoveryPending {
                        Label("录音已中断", systemImage: "exclamationmark.circle")
                            .vosFont(WorkspaceText.meta)
                        DictationRecoveryControls(model: model, source: interrupted)
                    }
                    if let issue = model.recordingModelIssue {
                        HStack(spacing:10) {
                            Text(issue).vosFont(WorkspaceText.meta).foregroundStyle(palette.warning)
                            if !model.speechConfigured { Button("配置本地 Qwen 转写…") { model.chooseLocalSpeech() }.controlSize(.small) }
                            if !model.modelConfigured { Button("配置文本模型…") { model.chooseTextModel() }.controlSize(.small) }
                        }
                    }
                }.padding(WorkspaceMetrics.contentPadding)
                TextCaptureView(model:model,draft:$model.textCaptureDraft,onSaved:{ if page == .capture { go(.source($0)) } },dismiss:back)
            }.frame(maxWidth: WorkspaceMetrics.pageWidth).frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.top)
        case .search:
            ScrollViewReader { proxy in
                scrolled { search }
                    .focusable()
                    .focused($searchListFocused)
                    .focusEffectDisabled()
                    .onKeyPress { handleSearchListKey($0) }
                    .onChange(of:searchKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                    .onAppear {
                        installSearchArrowMonitor()
                        restoreKeyboardScroll(proxy: proxy, id: searchKeyboardFocus.id)
                    }
                    .onDisappear { removeSearchArrowMonitor() }
            }
        case .tool(let name): tool(name)
        }
    }
    private func scrolled<Content:View>(scroll: Binding<ScrollPosition>? = nil, @ViewBuilder content: () -> Content) -> some View {
        ScrollView { content().frame(maxWidth: WorkspaceMetrics.pageWidth,alignment:.leading).padding(WorkspaceMetrics.pagePadding).frame(maxWidth:.infinity,alignment:.topLeading) }
            .scrollPosition(scroll ?? scrollBinding(for: scrollKey))
    }
    private func scrollBinding(for key: WorkspaceNavigationEntry) -> Binding<ScrollPosition> {
        Binding(get: { scrollPositions[key] ?? ScrollPosition(edge: .top) }, set: { scrollPositions[key] = $0 })
    }
    private var scrollKey: WorkspaceNavigationEntry {
        // A filter switches the visible list, so it must not inherit another list's offset.
        // With no topic open the themes list must not inherit a topic's tab or mode.
        let browsingTopics = page == .themes && topicID == nil
        var entry = WorkspaceNavigationEntry(
            page: page, topicID: topicID,
            topicTab: browsingTopics ? "" : topicTab,
            topicReadingMode: browsingTopics ? "" : topicReadingMode)
        switch page {
        case .materials: entry.listFilter = materialFilter.rawValue
        case .actions: entry.listFilter = actionFilter.rawValue
        default: break
        }
        return entry
    }
    private func sourceScrollBinding(_ id:String) -> Binding<ScrollPosition> {
        Binding(get: { sourceScrollPositions[id] ?? ScrollPosition(edge: .top) }, set: { sourceScrollPositions[id] = $0 })
    }
    private func sourceFoldBinding(_ id: String) -> Binding<SourceFoldState> {
        Binding(get: { sourceFoldStates[id] ?? SourceFoldState() }, set: { sourceFoldStates[id] = $0 })
    }
    private func unavailable(_ title:String,description:String,actionTitle:String = "回到行动",action: (() -> Void)? = nil) -> some View {
        WorkspaceEmptyState(title:title,systemImage:"leaf",description:description) {
            Button(actionTitle) { if let action { action() } else { go(.actions) } }.buttonStyle(.workspacePrimary)
        }.frame(maxWidth:.infinity)
    }
    private var readingMaterials: [SourceRecord] { materialPage.rows }
    private var materialPage: MaterialReadingPage {
        let key = MaterialPageCache.Key(records: model.recordsRevision, states: readingStatesRevision)
        if materialPageCache.key == key, let page = materialPageCache.page?.selecting(materialFilter) { return page }
        let page = MaterialReadingPage(records: model.records, filter: materialFilter,
                                       readingStates: readingStates, catalog: recordCatalog,
                                       expressions: model.sourcePageIndex.expressionsBySourceID)
        materialPageCache.key = key
        materialPageCache.page = page
        return page
    }
    private func materialDayGroups(_ sources: [SourceRecord]) -> [MaterialDayGroup] {
        let calendar = Calendar.current
        var order: [Date] = []
        var buckets: [Date: [SourceRecord]] = [:]
        for source in sources {
            let day = calendar.startOfDay(for: ConversationReflectionFocus.date(source.createdAt) ?? .distantPast)
            if buckets[day] == nil { order.append(day) }
            buckets[day, default: []].append(source)
        }
        return order.map { MaterialDayGroup(id: $0, label: WorkspaceDateLabels.relativeDay($0), sources: buckets[$0] ?? []) }
    }
    private var materials: some View {
        let catalog = recordCatalog
        let page = materialPage
        let rows = page.rows
        return LazyVStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
            WorkspacePageHeading(title:"材料") {
                WorkspaceHeaderMenu {
                    Button("保存当前视图",systemImage:"bookmark") { beginSavingView(.materials,filter:materialFilter.rawValue) }
                }
            }
            if materialFilter == .daily, !todayReading.isEmpty {
                WorkspaceListSection(title:"今日阅读",count:todayReading.count) {
                    VStack(alignment:.leading,spacing: WorkspaceMetrics.rowGap) {
                        ForEach(todayReading) { item in
                            WorkspaceRow(title:displayTitle(item.source.displayTitle),subtitle:chunkLabel(item),materialIcon: MaterialRowIconKind(item.source)) { go(.source(item.id)) }
                                .materialCard(highlighted:false)
                        }
                    }
                }
            }
            HStack {
                Picker("阅读状态", selection: $materialFilter) {
                    ForEach([MaterialReadingFilter.daily, .unread, .reading], id: \.self) { filter in
                        Text("\(filter.rawValue)  \(page.count(for: filter))").tag(filter)
                    }
                    if materialFilter == .archived || materialFilter == .trash {
                        Text("\(materialFilter.rawValue)  \(rows.count)").tag(materialFilter)
                    }
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                Menu {
                    ForEach([MaterialReadingFilter.archived, .trash], id: \.self) { filter in
                        Button("\(filter.rawValue)（\(page.count(for: filter))）", systemImage: filter == .trash ? "trash" : "archivebox") {
                            materialFilter = filter
                        }
                    }
                } label: {
                    Label("归档与回收站", systemImage:"archivebox")
                }.fixedSize()
            }
            if !rows.isEmpty, [.archived, .trash].contains(materialFilter) {
                Text(materialFilter == .archived ? "归档材料仍可作为历史依据；打开材料可取消归档。" : "原件与历史保留；恢复后仅本机保存。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            }
            if rows.isEmpty {
                if materialFilter == .daily {
                    WorkspaceEmptyState(title: model.records.isEmpty ? "还没有材料" : "日常材料是空的", systemImage:"tray", description: model.records.isEmpty ? "可以先记录想法，或导入一段录音、视频。" : "其他材料在已归档或回收站里，可以切换查看。") {
                        Button("添加材料") { go(.capture) }.buttonStyle(.workspacePrimary)
                    }
                } else if materialFilter == .unread {
                    WorkspaceEmptyState(title:"没有未读材料",systemImage:"eye") {
                        Button("查看日常材料") { materialFilter = .daily }.buttonStyle(.workspaceSecondary)
                    }
                } else if materialFilter == .reading {
                    WorkspaceEmptyState(title:"没有在读的材料",systemImage:"book") {
                        Button("查看日常材料") { materialFilter = .daily }.buttonStyle(.workspaceSecondary)
                    }
                } else {
                    WorkspaceEmptyState(title:"这里暂时没有材料",systemImage:materialFilter == .trash ? "trash" : "archivebox",description:materialFilter == .archived ? "归档材料仍可作为历史依据；打开材料可取消归档。" : "原件与历史保留；恢复后仅本机保存。") {
                        Button("查看日常材料") { materialFilter = .daily }.buttonStyle(.workspaceSecondary)
                    }
                }
            } else {
                LazyVStack(alignment:.leading,spacing: WorkspaceMetrics.groupGap) {
                    ForEach(materialDayGroups(rows)) { group in
                        VStack(alignment:.leading,spacing:0) {
                            WorkspaceListGroupHeader(title:group.label)
                            VStack(alignment:.leading,spacing:0) {
                                ForEach(Array(group.sources.enumerated()),id:\.element.id) { index,source in
                                    if index > 0 { WorkspaceListDivider().padding(.horizontal,WorkspaceMetrics.controlPadding) }
                                    MaterialMenuRow(revealed: materialKeyboardFocus.id == source.id) {
                                        MaterialManagementControls(model:model,source:source,style:.compact,
                                            onSetReadingState:{ setMaterialReading(source.id,$0) },
                                            onSplitExpression:{ splitMaterialExpression(model.sourcePageIndex.expression(for: source.id)?.sourceIDs ?? [source.id]) },
                                            onRejudgeExpressions:{ rejudgeMaterialExpressions(source.presentation?.expression?.sourceIDs ?? [source.id]) })
                                    } row: {
                                        sourceRow(source,catalog:catalog,trailingGutter: source.isArchived || source.isTrashed ? WorkspaceRowChrome.materialWideGutter : WorkspaceRowChrome.materialGutter).frame(maxWidth:.infinity,alignment:.leading)
                                    }
                                    .workspaceSelectionHighlight(materialKeyboardFocus.id == source.id)
                                    .id(source.id)
                                }
                            }
                            .padding(.vertical,4)
                        }
                    }
                }
            }
        }.task { await loadReadingPlans() }
    }
    private var currentTopicReading: TopicReadingData? {
        guard let topic else { return nil }
        return TopicReadingData(topic: topic, sourceIDs: sourceIDs,
                                records: model.records, claims: model.claims,
                                actions: model.actionRecords)
    }
    private var visibleTopicListings: [TopicListing] {
        let filter = topicQuery.trimmingCharacters(in:.whitespacesAndNewlines)
        let listings = topicListingsSnapshot().listings
        guard !filter.isEmpty else { return listings }
        return listings.filter {
            $0.topic.title.localizedCaseInsensitiveContains(filter) || ($0.topic.organization?.summary ?? "").localizedCaseInsensitiveContains(filter)
        }
    }
    /// 主题卡的展示分组：固定八个人生维度在前，未归类殿后，空分组不出现。
    /// 方向键顺序也走同一函数，保证视觉顺序与键盘顺序一致。
    private func domainSections(_ listings: [TopicListing]) -> [(title: String, listings: [TopicListing])] {
        var grouped: [String: [TopicListing]] = [:]
        var ungrouped: [TopicListing] = []
        for listing in listings {
            if let domain = listing.topic.organization?.domain, let known = TopicDomain.normalized(domain) {
                grouped[known, default: []].append(listing)
            } else { ungrouped.append(listing) }
        }
        var sections = TopicDomain.allCases.compactMap { domain in
            grouped[domain.rawValue].map { (title: domain.rawValue, listings: $0) }
        }
        if !ungrouped.isEmpty { sections.append((title: "未归类", listings: ungrouped)) }
        return sections
    }

    @ViewBuilder private func themeCard(_ listing: TopicListing) -> some View {
        TopicPreviewCard(topic:listing.topic,preview:topicCardPreview(listing.topic,catalog:recordCatalog),
                         materialCount:listing.materialCount,
                         sectionCount:listing.topic.organization?.sections?.count,
                         latestLabel:listing.latestMaterialDate == nil ? nil : clueDateLabel(listing.latestMaterialDate),
                         highlighted:themeKeyboardFocus.id == listing.id) { selectTopic(listing.topic.id) }
            .id(listing.id)
    }

    private var unlinkedTopicMaterials: [SourceRecord] {
        let linked = Set(model.workspaceTopicSources.values.flatMap { $0 })
        return model.sourcePageIndex.groupedMaterialRows(in: activeMaterials.filter { !linked.contains($0.id) })
    }
    private var reviewInterval: DateInterval { reviewPeriod.interval(containing: reviewAnchor) }
    private func reviewSources(for reading: TopicReadingData) -> [SourceRecord] {
        let interval = reviewInterval
        return reading.sources.filter { interval.contains($0.expressedDate ?? ConversationReflectionFocus.date($0.createdAt) ?? .distantPast) }
    }
    private func themes(proxy: ScrollViewProxy) -> some View {
        let catalog = recordCatalog
        let reading = currentTopicReading
        return LazyVStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
            if let topic, let reading {
                HStack { Button("所有主题",systemImage:"arrow.left") { if path.last?.page == .themes && path.last?.topicID == nil { back() } else { topicID=nil;topicFocus=nil };creatingTopic=false;newTopicTitle="";editingTopicID=nil };Spacer(); Menu("调整主题") {
                    if cachedTopicLevel(for: topic, catalog: catalog) == .clue { Button("升为主题") { Task { await promoteTopic(topic) } } }
                    Button("修改主题名称") { newTopicTitle=topic.title;editingTopicID=topic.id;creatingTopic=true }
                    Button("合并到其他主题…") { beginMergingTopic(topic) }
                    Button("重新连接当前材料") { model.queueTopicOrganization(retry:true) }
                } }
                WorkspaceHeading(eyebrow:topic.organization?.domain ?? "",title:topic.title,subtitle:"\(reading.sources.count) 份材料")
                if let titleSource=model.sourcePageIndex.recordsByID[topic.sourceID] {
                    Button { go(.source(titleSource.id)) } label: {
                        HStack(spacing:5) {
                            Text("标题取自《" + displayTitle(titleSource.displayTitle) + "》").vosFont(WorkspaceText.meta)
                            Image(systemName:"arrow.up.forward.square").vosFont(WorkspaceText.caption.size, weight:.semibold)
                        }.foregroundStyle(palette.secondaryText).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .help("打开主题标题的来源材料")
                        .accessibilityLabel("标题取自《" + displayTitle(titleSource.displayTitle) + "》，打开来源材料")
                }
                WorkspaceTabs(selection:$topicTab,titles:["概览","认识与问题","行动与结果","材料"])
                topicContent(topic, reading: reading, proxy: proxy)
            } else {
                let filter = topicQuery.trimmingCharacters(in:.whitespacesAndNewlines)
                let visibleListings = visibleTopicListings
                let themeListings = visibleListings.filter { $0.level == .theme }
                let clueListings = visibleListings.filter { $0.level == .clue }
                HStack { WorkspaceHeading(eyebrow:"",title:"主题")
                    Spacer();Button("新建主题",systemImage:"plus") { newTopicTitle="";editingTopicID=nil;creatingTopic=true }.buttonStyle(.workspaceSecondary)
                }
                WorkspaceSearchField(text:$topicQuery,placeholder:"搜索主题标题或摘要")
                    .accessibilityIdentifier("topics.search")
                if !themeListings.isEmpty {
                    VStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
                        ForEach(Array(domainSections(themeListings).enumerated()), id: \.offset) { _, section in
                            VStack(alignment:.leading,spacing:12) {
                                WorkspaceSectionHeading(section.title, count:"\(section.listings.count)")
                                LazyVStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                                    ForEach(section.listings) { listing in themeCard(listing) }
                                }
                            }
                        }
                    }
                    .focusable()
                    .focused($themeListFocused)
                    .focusEffectDisabled()
                    .onKeyPress { handleThemeListKey($0) }
                    .onChange(of:themeKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                    .onAppear {
                        requestThemeListFocus()
                        restoreKeyboardScroll(proxy: proxy, id: themeKeyboardFocus.id)
                    }
                }
                if filter.isEmpty && model.workspaceTopics.isEmpty {
                    HStack(spacing:8) {
                        if model.organizingTopics { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        Text(model.organizingTopics ? "AI 正在按内容连接主题…" : "授权材料会自动归组。也可以先建立一个你关心的问题。")
                    }.foregroundStyle(palette.secondaryText)
                } else if filter.isEmpty && themeListings.isEmpty {
                    Text("暂时没有主题。").foregroundStyle(palette.secondaryText)
                }
                if !clueListings.isEmpty {
                    VStack(alignment:.leading,spacing:8) {
                        DisclosureGroup(isExpanded: Binding(get: { showingClues || !filter.isEmpty }, set: { showingClues = $0 })) {
                            VStack(alignment:.leading,spacing:0) {
                                ForEach(clueListings) { listing in
                                    WorkspaceRow(title:listing.topic.title,subtitle:"\(listing.materialCount) 份材料 · 最近 " + clueDateLabel(listing.latestMaterialDate),icon:"circle.dotted") { selectTopic(listing.topic.id) }
                                        .workspaceSelectionHighlight(clueKeyboardFocus.id == listing.id)
                                        .id(listing.id)
                                    if listing.id != clueListings.last?.id { WorkspaceListDivider() }
                                }
                            }
                            .padding(.top,8)
                            .focusable()
                            .focused($clueListFocused)
                            .focusEffectDisabled()
                            .onKeyPress { handleClueListKey($0) }
                            .onChange(of:clueKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                            .onAppear { restoreKeyboardScroll(proxy: proxy, id: clueKeyboardFocus.id) }
                        } label: {
                            VStack(alignment:.leading,spacing:0) {
                                WorkspaceSectionHeading("线索", count:"\(clueListings.count)").padding(.bottom,16)
                                WorkspaceListDivider()
                            }.contentShape(Rectangle())
                        }
                    }
                }
                if !filter.isEmpty && visibleListings.isEmpty { Text("没有匹配的主题").foregroundStyle(palette.secondaryText) }
                let linked=Set(model.workspaceTopicSources.values.flatMap { $0 })
                let unlinked=activeMaterials.filter { !linked.contains($0.id) }
                if !unlinked.isEmpty {
                    let expressions=unlinkedTopicMaterials
                    VStack(alignment:.leading,spacing:8) {
                        DisclosureGroup {
                            VStack(alignment:.leading,spacing:0) {
                                ForEach(expressions) { source in
                                    sourceRow(source,catalog:catalog,reason:source.topicAssignmentReason(in:catalog))
                                        .workspaceSelectionHighlight(unlinkedKeyboardFocus.id == source.id)
                                        .id(source.id)
                                    if source.id != expressions.last?.id { WorkspaceListDivider() }
                                }
                            }
                            .padding(.top,8)
                            .focusable()
                            .focused($unlinkedListFocused)
                            .focusEffectDisabled()
                            .onKeyPress { handleUnlinkedListKey($0) }
                            .onChange(of:unlinkedKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                            .onAppear { restoreKeyboardScroll(proxy: proxy, id: unlinkedKeyboardFocus.id) }
                        } label: {
                            VStack(alignment:.leading,spacing:0) {
                                WorkspaceSectionHeading(title:"尚未归入主题的材料", count:"\(expressions.count)") {
                                    Button(model.organizingTopics ? "AI 正在归组…" : "交给 AI 归组") { model.queueTopicOrganization() }
                                        .vosFont(WorkspaceText.meta)
                                        .disabled(model.organizingTopics || !model.modelConfigured)
                                        .help(model.modelConfigured ? "让 AI 把这些材料连接到已有或新的主题" : "先配置文本模型，才能交给 AI 归组")
                                }.padding(.bottom,16)
                                WorkspaceListDivider()
                            }.contentShape(Rectangle())
                        }
                        Text(unassignedTopicReasonSummary(unlinked,catalog:catalog)).vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
                        if !model.topicOrganizationStatus.isEmpty { Text(model.topicOrganizationStatus).vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText) }
                    }
                }
            }
            if creatingTopic {
                VStack(alignment:.leading,spacing:14) {
                    TextField("你持续关心的主题或问题",text:$newTopicTitle).workspaceFieldSurface()
                    HStack {
                        Button("取消") { creatingTopic=false;editingTopicID=nil }.buttonStyle(.workspaceSecondary)
                        Button("保存主题") { Task { await saveTopic() } }.buttonStyle(.workspacePrimary).disabled(newTopicTitle.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || savingTopic)
                    }
                }.padding(18).background(palette.selection,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
            }
        }
    }
    private func topicCardPreview(_ topic:ReflectionQuestion,catalog:[String:SourceRecord]) -> TopicCardPreview? {
        if let question=topic.organization?.questions.first(where:{ !$0.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }) {
            return .question(question)
        }
        for section in topic.organization?.sections ?? [] {
            for evidence in section.evidence {
                guard let sentence=firstSentence(evidence.quote), sentence.count >= 8 else { continue }
                return .excerpt(sentence, sourceLabel:catalog[evidence.sourceID]?.recordingDateLabel ?? "来源材料")
            }
        }
        if let summary=topic.organization?.summary, !summary.isEmpty { return .summary(summary) }
        return nil
    }
    private func firstSentence(_ text:String) -> String? {
        let cleaned=text.split(whereSeparator:\.isWhitespace).joined(separator:" ")
            .trimmingCharacters(in:.whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        guard let end=cleaned.firstIndex(where:{ "。！？!?".contains($0) }) else { return cleaned }
        return String(cleaned[...end])
    }
    private func topicListing(_ topic: ReflectionQuestion, catalog: [String: SourceRecord]) -> TopicListing {
        let ids = model.workspaceTopicSources[topic.id] ?? []
        var days = Set<Date>()
        var latest: Date?
        for id in ids {
            guard let createdAt = catalog[id]?.createdAt, let date = ConversationReflectionFocus.date(createdAt) else { continue }
            days.insert(Calendar.current.startOfDay(for: date))
            if latest == nil || date > latest! { latest = date }
        }
        return TopicListing(topic: topic, materialCount: ids.count, distinctDays: days.count, latestMaterialDate: latest)
    }
    /// One build per records/topics generation. The sort is exactly the one
    /// `visibleTopicListings` used before caching: latest activity descending,
    /// then title.
    private func topicListingsSnapshot() -> TopicListingCache {
        let key = TopicListingCache.Key(records: model.recordsRevision, topics: model.topicsRevision)
        if topicListingCache.key != key {
            let catalog = recordCatalog
            let listings = model.workspaceTopics.map { topicListing($0, catalog: catalog) }
                .sorted { left, right in
                    if left.latestActivity != right.latestActivity { return left.latestActivity > right.latestActivity }
                    return left.topic.title.localizedStandardCompare(right.topic.title) == .orderedAscending
                }
            topicListingCache.key = key
            topicListingCache.listings = listings
            topicListingCache.byID = Dictionary(listings.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        }
        return topicListingCache
    }
    private func cachedTopicLevel(for topic: ReflectionQuestion, catalog: [String: SourceRecord]) -> TopicLevel {
        if let listing = topicListingsSnapshot().byID[topic.id] { return listing.level }
        return topicListing(topic, catalog: catalog).level
    }
    private func topicActionKeys(for actionIDs: Set<String>) -> [String] {
        let key = TopicActionKeysCache.Key(records: model.recordsRevision, secondary: model.secondaryRevision, actionIDs: actionIDs)
        if topicActionKeysCache.key != key {
            topicActionKeysCache.key = key
            topicActionKeysCache.actionKeys = model.sourcePageIndex.currentActionKeys(for: actionIDs)
        }
        return topicActionKeysCache.actionKeys
    }
    private func clueDateLabel(_ date: Date?) -> String {
        guard let date else { return "暂无日期" }
        return date.formatted(date: .abbreviated, time: .omitted)
    }
    @ViewBuilder private func topicContent(_ topic:ReflectionQuestion, reading:TopicReadingData, proxy:ScrollViewProxy) -> some View {
        switch topicTab {
        case "材料":
            let catalog = recordCatalog
            let expressions = model.sourcePageIndex.groupedMaterialRows(in: reading.sources)
            WorkspaceSection(title:"主题材料",count:reading.sources.count) {
                VStack(spacing:0) {
                    ForEach(expressions) { source in
                        sourceRow(source,catalog:catalog)
                            .workspaceSelectionHighlight(topicMaterialKeyboardFocus.id == source.id)
                            .id(source.id)
                        if source.id != expressions.last?.id { WorkspaceListDivider() }
                    }
                }
                .focusable()
                .focused($topicMaterialListFocused)
                .focusEffectDisabled()
                .onKeyPress { handleTopicMaterialListKey($0) }
                .onChange(of:topicMaterialKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
                .onAppear {
                    requestTopicMaterialListFocus()
                    restoreKeyboardScroll(proxy: proxy, id: topicMaterialKeyboardFocus.id)
                }
            }
            DisclosureGroup("关联其他材料") {
                ForEach(reading.unlinkedSources) { source in
                    Button(displayTitle(source.displayTitle)) { Task { do { try await model.linkReflectionQuestionSource(questionID:topic.id,sourceID:source.id,linked:true);await model.refresh() } catch { self.error=error.localizedDescription } } }
                }
            }
        case "认识与问题":
            Picker("阅读方式",selection:$topicReadingMode) { Text("小主题卡片").tag("卡片");Text("材料图谱").tag("图谱");Text("周期回顾").tag("回顾") }.pickerStyle(.segmented)
            if topicReadingMode == "图谱" {
                ReflectionTimelineView(model:model,embeddedTopicID:topic.id,openSource:{ go(.source($0)) },dismiss:{},discuss:{ claim in discussClaim(claim) },reflect:{ focus,prompt in await openReflection(focus,prompt:prompt) }).frame(minHeight:620)
            } else if topicReadingMode == "回顾" { review(topic, reading: reading, proxy: proxy) }
            else {
                topicReading(topic,mode:"认识与问题",reading:reading)
                WorkspaceTopicEntry(model:model,topic:topic,sourceIDs:Array(reading.sourceIDs))
            }
        default: topicReading(topic,mode:topicTab,reading:reading)
        }
    }
    private func topicReading(_ topic:ReflectionQuestion,mode:String,reading:TopicReadingData) -> some View {
        let level = cachedTopicLevel(for: topic, catalog: recordCatalog)
        return WorkspaceTopicReadingView(model:model,topic:topic,mode:mode,focus:topicFocus,reading:reading,level:level,
            openSource:{ go(.source($0)) },openTopic:{ selectTopic($0) },openTask:{ go(.task($0)) },openDelivery:{ go(.delivery($0)) },
            discuss:{ prompt in Task { await toggleDiscussion(force:true,prompt:prompt) } },showActions:{ topicTab="行动与结果" },
            showUnderstanding:{ topicTab="认识与问题";topicReadingMode="卡片" },
            uiState: Binding(
                get: { topicReadingStates[topic.id + mode] ?? TopicReadingUIState() },
                set: { topicReadingStates[topic.id + mode] = $0 }))
            .id(topic.id + mode)
    }
    private func review(_ topic:ReflectionQuestion, reading:TopicReadingData, proxy:ScrollViewProxy) -> some View {
        VStack(alignment:.leading,spacing: WorkspaceMetrics.groupGap) {
            HStack {
                Picker("回顾周期",selection:$reviewPeriod) { ForEach(ReflectionPeriod.allCases,id:\.self) { Text($0.label).tag($0) } }.pickerStyle(.segmented).frame(maxWidth:210)
                DatePicker("日期",selection:$reviewAnchor,displayedComponents:.date).labelsHidden()
            }
            let interval=reviewInterval
            let sources=reviewSources(for: reading)
            let catalog=recordCatalog
            let expressions=model.sourcePageIndex.groupedMaterialRows(in: sources)
            VStack(spacing:0) {
                ForEach(expressions) { source in
                    sourceRow(source,catalog:catalog)
                        .workspaceSelectionHighlight(topicReviewKeyboardFocus.id == source.id)
                        .id(source.id)
                    if source.id != expressions.last?.id { WorkspaceListDivider() }
                }
            }
            .focusable()
            .focused($topicReviewListFocused)
            .focusEffectDisabled()
            .onKeyPress { handleTopicReviewListKey($0) }
            .onChange(of:topicReviewKeyboardFocus.id) { _, id in guard let id else { return };proxy.scrollTo(id,anchor:.center) }
            .onAppear {
                requestTopicReviewListFocus()
                restoreKeyboardScroll(proxy: proxy, id: topicReviewKeyboardFocus.id)
            }
            let actionIDs=reading.actionIDs
            let outcomes=(topicFocus?.outcomes ?? []).filter { actionIDs.contains($0.actionID) && ConversationReflectionFocus.date($0.createdAt).map { interval.contains($0) } == true }
            ForEach(outcomes) { outcome in WorkspaceRow(title:outcome.text,subtitle:"实际结果 · " + dateLabel(outcome.createdAt),icon:"leaf") { go(.task(outcome.actionID)) } }
            if sources.isEmpty && outcomes.isEmpty { Text("这段时间还没有新增材料或结果。这个主题的历史脉络仍保留在概览中。").foregroundStyle(palette.secondaryText) }
            Button("让 AI 一起回顾这个周期",systemImage:"sparkles") { Task { do { let focus=try await model.loadQuestionReflection(topic.id,interval:interval,period:reviewPeriod);_ = await openReflection(focus,prompt:reviewPeriod.reviewPrompt(dateLabel:interval.start.formatted(date:.abbreviated,time:.omitted),questionTitle:topic.title)) } catch { self.error=error.localizedDescription } } }.buttonStyle(.workspacePrimary)
        }
    }
    @State private var showingClarifyQueue = false
    @State private var clarifyScope: ClarifyQueueScope = .questions
    @State private var actionSurfaceRevision = 0
    private var actionPageKey: ActionPageCache.Key {
        ActionPageCache.Key(records: model.recordsRevision, secondary: model.secondaryRevision,
                            minute: Int(Date().timeIntervalSince1970/60) &+ actionSurfaceRevision,
                            filter: actionFilter)
    }
    private func actionPageRowReads() -> ActionRowReads {
        if let reads = actionPageCache.rowReads { return reads }
        let reads=ActionRowReads(reminderLinks:model.reminderLinks,executions:model.assistantExecutions)
        actionPageCache.rowReads = reads
        return reads
    }
    private func actionPageTimeSurface(_ todoActions: [ActionRecord]) -> ActionTimeSurface? {
        guard actionFilter.usesTodoList else { return nil }
        if let surface = actionPageCache.timeSurface { return surface }
        let surface = ActionTimeSurface.build(actions: todoActions, schedules: model.scheduleIntents,
                                              links: model.reminderLinks, now: Date(), calendar: .current)
        actionPageCache.timeSurface = surface
        scheduleActionSurfaceTick(for: surface)
        return surface
    }
    /// The cached surface keeps its overdue flags for the rest of the minute;
    /// wake once when the nearest upcoming due instant inside this minute passes.
    private func scheduleActionSurfaceTick(for surface: ActionTimeSurface) {
        let now = Date()
        let upcoming: [Date] = (surface.today + surface.soon).compactMap { entry in
            guard case let .instant(utc, _)? = entry.due else { return nil }
            let parsed = TimestampFormatting.parse(utc)
            guard let parsed, parsed > now, parsed.timeIntervalSince(now) < 61 else { return nil }
            return parsed
        }
        guard let next = upcoming.min() else { return }
        let revision = actionSurfaceRevision
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(max(0.1, next.timeIntervalSinceNow + 0.05)))
            guard !Task.isCancelled, revision == actionSurfaceRevision else { return }
            actionSurfaceRevision &+= 1
        }
    }
    /// The body already built this surface from `myTodoActions` in this minute.
    /// Both keyboard call sites use `visibleActions`, which is that same list
    /// under the filters that build a surface; every other filter caches nil.
    private func cachedActionTimeSurface() -> ActionTimeSurface? {
        guard actionFilter.usesTodoList, actionPageCache.key == actionPageKey else { return nil }
        return actionPageCache.timeSurface
    }
    private var actions: some View {
        let key = actionPageKey
        if actionPageCache.key != key {
            actionPageCache.key = key
            actionPageCache.todoActions = []
            actionPageCache.timeSurface = nil
            actionPageCache.rowReads = nil
            actionPageCache.nextStepCounts = [:]
        }
        if actionPageCache.todoActions.isEmpty { actionPageCache.todoActions = myTodoActions }
        let todoActions = actionPageCache.todoActions
        let rowReads = actionPageRowReads()
        if actionPageCache.nextStepCounts.isEmpty { actionPageCache.nextStepCounts = model.sourcePageIndex.nextStepCounts }
        let nextStepCounts = actionPageCache.nextStepCounts
        let listGroup:ActionRowGroup=actionFilter == .completed ? .completed : actionFilter == .history ? .history : actionFilter == .needsReview ? .needsReview : .active
        let timeSurface = actionPageTimeSurface(todoActions)
        let dueSelection = timeSurface.flatMap { surface in
            actionDueSelection.flatMap { selection in
                selection.entries(in: surface).map { (selection, $0) }
            }
        }
        return LazyVStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
            WorkspacePageHeading(title:"行动") {
                HStack(spacing:8) {
                    Group {
                        Button { actionFilter = .assistant; error = "" } label: {
                            WorkspaceBadge(text:model.unreadDeliveryCount > 0 ? "AI 交付 \(model.unreadDeliveryCount) 份待读" : "AI 交付", tone:.neutral)
                                .frame(minHeight: WorkspaceMetrics.rowActionMinHeight)
                                .padding(.horizontal, 6)
                                .contentShape(Capsule())
                        }.buttonStyle(.plain)
                            .accessibilityLabel("AI 交付 \(model.unreadDeliveryCount) 份待读，打开列表")
                    }
                    if actionFilter == .todo {
                        Button { beginPlanningToday() } label: {
                            Label("安排今天", systemImage:"sun.max")
                        }.buttonStyle(.workspacePrimary)
                            .accessibilityLabel("安排今天").help("从即将与随时里挑最多 3 条加入专注")
                    }
                    WorkspaceHeaderMenu {
                        if listNature != nil {
                            Button("逐个澄清", systemImage:"checklist") {
                                clarifyScope = actionFilter == .goals ? .goals : .questions
                                showingClarifyQueue=true
                            }
                        }
                        if actionFilter.usesTodoList {
                            Button(selectingActions ? "取消选择" : "选择") { if selectingActions { exitActionSelection() } else { selectingActions=true } }.disabled(batchRunning)
                        }
                        Button("保存当前视图",systemImage:"bookmark") { beginSavingView(.actions,filter:actionFilter.rawValue) }
                        Button("每周回顾",systemImage:"calendar.badge.clock") { showingWeeklyReview=true }
                    }
                }
            }.sheet(isPresented:$showingClarifyQueue) { ActionClarifyQueueView(model:model, scope:clarifyScope) }
            Picker("行动视图", selection: $actionFilter) {
                ForEach(ActionFilter.allCases, id: \.self) { filter in
                    Text(filter.menuTitle).tag(filter)
                }
            }.pickerStyle(.menu).fixedSize().accessibilityIdentifier("actions.view")
                .onChange(of: actionFilter) { actionDueSelection = nil }
            if let offer = localCompletionOffer {
                HStack(spacing:12) {
                    WorkspaceNoticeText(message: model.status.isEmpty ? "提醒事项不可用；可以先本地完成，稍后核对。" : model.status, severity:.warning)
                    Spacer(minLength:8)
                    Button("仅本地完成（稍后核对）") { completeLocally(offer) }.buttonStyle(.workspaceSecondary)
                    Button("稍后再说") { localCompletionOffer = nil }.buttonStyle(.workspaceQuietCompact)
                }
            }
            if !model.pendingReminderSyncs.isEmpty {
                Button { showingPendingReminderSyncs = true } label: {
                    HStack(spacing:6) {
                        Image(systemName:"arrow.triangle.2.circlepath").vosFont(WorkspaceText.meta.size, weight:.medium).foregroundStyle(palette.warning)
                        Text("\(model.pendingReminderSyncs.count) 项本地完成待同步 · 稍后核对").vosFont(WorkspaceText.meta, monospacedDigit: true).foregroundStyle(palette.secondaryText)
                        Spacer(minLength:0)
                    }.frame(minHeight: WorkspaceMetrics.rowActionMinHeight).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .focused($summaryPendingFocus).focusEffectDisabled()
                    .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.controlRadius)
                    .workspaceFocusRing(summaryPendingFocus, radius: WorkspaceMetrics.controlRadius)
                    .accessibilityLabel("本地完成待同步 \(model.pendingReminderSyncs.count) 项，打开核对")
            }
            if let surface = timeSurface, !todoActions.isEmpty {
                ActionDueWeekView(surface: surface, selection: $actionDueSelection)
            }
            if let (selection, entries) = dueSelection {
                WorkspaceListSection(title: selection.title, count: entries.count) {
                    if entries.isEmpty {
                        Text("没有到期事项").foregroundStyle(palette.secondaryText)
                    } else {
                        ActionCardList {
                            ForEach(entries) { entry in
                                actionRow(entry.action, timeEntry:entry, nextStepCounts:nextStepCounts, reads:rowReads)
                            }
                        }
                    }
                }
            }
            if dueSelection == nil, actionFilter == .all, let surface = timeSurface {
                let focusedTodayIDs = Set(focusedActions.map(\.id))
                let overdue = surface.today.filter { $0.isOverdue && !focusedTodayIDs.contains($0.action.id) }
                let dueToday = surface.today.filter { !$0.isOverdue && !focusedTodayIDs.contains($0.action.id) }
                actionTodayFirstScreen(overdue: overdue, dueToday: dueToday, nextStepCounts: nextStepCounts, reads: rowReads)
            }
            let executions = model.sortedAssistantDeliveries(model.assistantExecutions.filter { $0.state != "cancelled" })
            if actionFilter == .goals, !model.stalledOutcomes.isEmpty { stalledBanner }
            let visible = actionFilter.usesTodoList ? todoActions : visibleActions
            let focusedIDs = Set(focusedActions.map(\.id))
            let todayIDs = Set((timeSurface?.today ?? []).map(\.action.id))
            let listed = actionFilter == .all
                ? todoOrder(visible, surface: timeSurface).filter { !focusedIDs.contains($0.id) && !todayIDs.contains($0.id) }
                : visible
            let timeEntries: [String: ActionTimeEntry] = timeSurface.map { surface in
                Dictionary(uniqueKeysWithValues: (surface.today + surface.soon + surface.anytime).map { ($0.id, $0) })
            } ?? [:]
            if dueSelection == nil, actionFilter.usesTodoList, !focusedActions.isEmpty {
                WorkspaceListSection(title:"专注",count:focusedActions.count) {
                    ActionCardList {
                        ForEach(focusedActions) { action in actionRow(action,nextStepCounts:nextStepCounts,reads:rowReads) }
                    }
                }
            }
            if dueSelection == nil, actionFilter == .todo, !visible.isEmpty, let surface = timeSurface {
                let overdue = surface.today.filter(\.isOverdue)
                let dueToday = surface.today.filter { !$0.isOverdue }
                if !overdue.isEmpty {
                    WorkspaceListSection(title:"逾期",subtitle:"已过期限。改期需要提醒事项链接。",count:overdue.count) {
                        ActionCardList {
                            ForEach(overdue) { entry in actionRow(entry.action,timeEntry:entry,nextStepCounts:nextStepCounts,reads:rowReads) }
                        }
                    }
                }
                if !dueToday.isEmpty {
                    WorkspaceListSection(title:"今天",count:dueToday.count) {
                        ActionCardList {
                            ForEach(dueToday) { entry in actionRow(entry.action,timeEntry:entry,nextStepCounts:nextStepCounts,reads:rowReads) }
                        }
                    }
                }
                if !surface.soon.isEmpty {
                    WorkspaceListSection(title:"即将",subtitle:"7 天内",count:surface.soon.count) {
                        ActionCardList {
                            ForEach(surface.soon) { entry in actionRow(entry.action,timeEntry:entry,nextStepCounts:nextStepCounts,reads:rowReads) }
                        }
                    }
                }
                if !surface.anytime.isEmpty {
                    WorkspaceListSection(title:"以后或未定日期",count:surface.anytime.count) {
                        ActionCardList {
                            ForEach(surface.anytime) { entry in actionRow(entry.action,timeEntry:entry,nextStepCounts:nextStepCounts,reads:rowReads) }
                        }
                    }
                }
            } else if actionFilter == .assistant {
                if !executions.isEmpty {
                    WorkspaceListSection(title:"AI 助理的工作",count:executions.count) { executionRows(executions) }
                }
            } else if dueSelection == nil, !listed.isEmpty {
                WorkspaceListSection(title:actionFilter == .all ? ActionFilter.todo.rawValue : actionFilter.rawValue,count:listed.count) {
                    ActionCardList {
                        ForEach(listed) { action in actionRow(action,timeEntry:timeEntries[action.id],group:listGroup,nature:listNature,nextStepCounts:nextStepCounts,reads:rowReads) }
                    }
                }
            }
            let paused = model.workspacePausedTasks
            // Stalled goals are a standing backlog, not today's work; on the
            // overview they sit below the backlog as one quiet line.
            if actionFilter == .all, !model.stalledOutcomes.isEmpty { stalledBanner }
            if actionFilter == .all, !paused.isEmpty {
                WorkspaceListSection(title:"需要核对的待办",count:paused.count) {
                    ActionCardList {
                        ForEach(paused) { action in actionRow(action,group:.needsReview,nextStepCounts:nextStepCounts,reads:rowReads) }
                    }
                    if model.pausedActionBatch == nil { PausedActionBatchControl(model:model) }
                }
            }
            let overviewQuestions = actionFilter == .all ? model.openQuestions : []
            if !overviewQuestions.isEmpty {
                WorkspaceListSection(title:"问题",count:overviewQuestions.count,collapsible:true) {
                    ActionCardList {
                        ForEach(overviewQuestions.prefix(3)) { action in
                            actionRow(action,nature:.question,nextStepCounts:nextStepCounts,reads:rowReads)
                        }
                    }
                    if overviewQuestions.count > 3 {
                        Button("查看全部 \(overviewQuestions.count)") { actionFilter = .questions }
                            .buttonStyle(.workspaceQuietCompact).padding(.vertical,6)
                    }
                }
            }
            let overviewGoals = actionFilter == .all ? model.openGoals : []
            if !overviewGoals.isEmpty {
                WorkspaceListSection(title:"目标",count:overviewGoals.count,collapsible:true) {
                    ActionCardList {
                        ForEach(overviewGoals.prefix(3)) { action in
                            actionRow(action,nature:.goal,nextStepCounts:nextStepCounts,reads:rowReads)
                        }
                    }
                    if overviewGoals.count > 3 {
                        Button("查看全部 \(overviewGoals.count)") { actionFilter = .goals }
                            .buttonStyle(.workspaceQuietCompact).padding(.vertical,6)
                    }
                }
            }
            if actionFilter == .goals {
                let suggestions = model.untriagedSuggestions
                if !suggestions.isEmpty {
                    WorkspaceListSection(title:"系统整理的建议",subtitle:"VoiceOS 还拿不准类别；可以逐条归类。",count:suggestions.count,collapsible:true) {
                        ForEach(suggestions) { action in
                            suggestionRow(action)
                            if action.id != suggestions.last?.id { WorkspaceListDivider() }
                        }
                    }
                }
            }
            let pendingOutcomes = model.visibleOutcomeFollowups.count
            if pendingOutcomes > 0 {
                WorkspaceListSection(title:"完成后的结果",count:pendingOutcomes,badge:"\(pendingOutcomes) 项待填结果",collapsible:true) {
                    HStack(spacing:12) {
                        Button("记录结果…") { showingOutcome=true }.buttonStyle(.workspaceSecondary)
                        Button("显示已跳过") { model.showSkippedOutcomes() }.buttonStyle(.workspaceQuietCompact)
                        Spacer(minLength:0)
                    }.padding(.vertical,10)
                }
            }
            if actionFilter == .all, !executions.isEmpty {
                WorkspaceListSection(title:"AI 助理的工作",count:executions.count,collapsible:true) { executionRows(executions) }
            }
            if model.pausedActionBatch != nil {
                WorkspaceListSection(title:"批量重新识别") { PausedActionBatchControl(model:model) }
            }
            if visible.isEmpty && (actionFilter == .assistant || actionFilter == .all ? executions.isEmpty : true)
                && !(actionFilter == .all && (!paused.isEmpty || !overviewQuestions.isEmpty || !overviewGoals.isEmpty))
                && !(actionFilter == .goals && !model.untriagedSuggestions.isEmpty) {
                WorkspaceEmptyState(title:actionEmptyTitle,systemImage:"checkmark.circle",description:actionEmptyDescription) {
                    HStack {
                        Button("记录想法") { go(.capture) }.buttonStyle(.workspacePrimary)
                        if actionFilter != .questions { Button("查看问题") { actionFilter = .questions }.buttonStyle(.workspaceSecondary) }
                        if actionFilter != .goals { Button("查看目标") { actionFilter = .goals }.buttonStyle(.workspaceSecondary) }
                    }
                }
            }
            if actionFilter == .needsReview { processingIssues }
            HStack { Button("同步提醒事项") { Task { await model.refreshTaskReminders() } }.buttonStyle(.workspaceSecondary).disabled(model.reminderAccess?.enabled != true || model.remindersBusy);Spacer();Text(model.reminderSyncStatus).vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText).lineLimit(2) }
        }
        .help("↑↓ 选择 · ↵ 打开 · x 完成 · z 不再跟进 · ⌥⌘Z 撤销上一次变更")
        .task(id: focusRefreshKey) { focusedActionIDs = await model.focusedActionIDs() }
            .sheet(item:$nextActionOutcome) { outcome in
                NextActionFormSheet(model:model,outcome:outcome,onAdded:{ _ in toastMessage="已添加下一步" })
            }
            .alert("标记这个目标已达成？", isPresented: completingOutcomeAlertPresented) {
                Button("标记达成") {
                    guard let outcome=completingOutcome else { return }
                    completingOutcome=nil
                    Task {
                        if await model.completeOutcome(outcome) { error="";toastMessage="已标记达成" }
                        else { error=model.status }
                    }
                }
                Button("取消", role: .cancel) { completingOutcome=nil }
            } message: {
                Text("目标会移到已完成，已经添加的下一步不受影响。")
            }
    }
    private var actionEmptyTitle: String {
        switch actionFilter {
        case .history: "还没有历史任务记录"
        case .completed: "还没有已完成的事项"
        case .assistant: "还没有 AI 代办"
        case .needsReview: "没有待核对的行动"
        case .questions: "还没有问题"
        case .goals: "还没有目标"
        default: "目前没有可执行的待办"
        }
    }
    private var actionEmptyDescription: String {
        switch actionFilter {
        case .assistant: "在一项待办中选择“交给 AI”，编辑要求后开始执行。"
        case .needsReview: "下方处理问题里的事项仍需要查看。"
        case .questions: "记录一个问题，VoiceOS 会先试着回答；想清楚了可以加下一步。"
        case .goals: "这里是你长期要达到的结果；转成待办后可提醒。"
        default: "已暂停的历史、问题与目标分别保留，可通过上方分类查看。"
        }
    }
    /// 「全部」opens on what today actually asks for: overdue work first, then
    /// today's due list. When both are empty, one quiet line says the day is
    /// clear and the backlog stays a single step away, so the reader can leave.
    /// Undated backlog lives in its own section below this block.
    @ViewBuilder private func actionTodayFirstScreen(overdue: [ActionTimeEntry], dueToday: [ActionTimeEntry],
                                                     nextStepCounts: [String: Int], reads: ActionRowReads) -> some View {
        if overdue.isEmpty && dueToday.isEmpty {
            HStack(spacing: 8) {
                Image(systemName: "sun.max").vosFont(WorkspaceText.meta.size, weight: .medium).foregroundStyle(palette.secondaryText)
                    .accessibilityHidden(true)
                Text("今天没有要处理的待办").vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                todaySummaryJump
            }.frame(minHeight: WorkspaceMetrics.rowActionMinHeight)
        } else {
            WorkspaceListSection(title: "今天", subtitle: todayScopeText(overdue: overdue.count, due: dueToday.count), count: overdue.count + dueToday.count) {
                ActionCardList {
                    ForEach(Array(overdue.enumerated()), id: \.element.id) { _, entry in
                        actionRow(entry.action, timeEntry: entry, nextStepCounts: nextStepCounts, reads: reads)
                    }
                    ForEach(Array(dueToday.enumerated()), id: \.element.id) { _, entry in
                        actionRow(entry.action, timeEntry: entry, nextStepCounts: nextStepCounts, reads: reads)
                    }
                }
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                todaySummaryJump
            }
        }
    }
    private var todaySummaryJump: some View {
        Button("查看我的待办") { actionFilter = .todo }
            .buttonStyle(.workspaceQuietCompact)
            .focused($summaryTodayFocus).focusEffectDisabled()
            .workspaceFocusRing(summaryTodayFocus, radius: WorkspaceMetrics.controlRadius)
            .accessibilityLabel("查看我的待办")
            .accessibilityHint("切到我的待办")
            .help("切到我的待办")
    }
    private func todayScopeText(overdue: Int, due: Int) -> String {
        var parts: [String] = []
        if overdue > 0 { parts.append("逾期 \(overdue) 项") }
        if due > 0 { parts.append("今天到期 \(due) 项") }
        return parts.joined(separator: " · ")
    }
    private var listNature: ActionNature? {
        switch actionFilter {
        case .questions: .question
        case .goals: .goal
        default: nil
        }
    }
    private func suggestionRow(_ action:ActionRecord) -> some View {
        let tagged=StatementTagParser.split(action.title)
        return HStack(alignment:.center,spacing:8) {
            WorkspaceRow(title:tagged.text,subtitle:"VoiceOS 还拿不准；可以归为问题、目标，或标记为旁白。",icon:"sparkles") { go(.task(action.id)) }
            Menu {
                Button("归为问题") { classifySuggestion(action,.question) }
                Button("归为目标") { classifySuggestion(action,.goal) }
                Button("是旁白") { classifySuggestion(action,.narration) }
            } label: {
                Image(systemName:"ellipsis.circle").vosFont(WorkspaceText.meta.size,weight:.semibold)
                    .foregroundStyle(palette.secondaryText).frame(width:30,height:30).contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("归类这条建议").accessibilityLabel("归类：" + tagged.text)
        }
    }
    private func classifySuggestion(_ action:ActionRecord,_ nature:ActionNature) {
        Task {
            guard let store=model.store, !model.savingAction else { error="正在保存其他更改，请稍后重试"; return }
            model.savingAction=true
            defer { model.savingAction=false }
            do {
                _ = try await store.setActionNature(id:action.id,expectedVersion:action.version,nature:nature,
                                                    commandID:"workspace-nature:" + action.id + ":" + nature.rawValue + ":" + String(action.version))
                await model.refresh()
                guard model.actionRecords.first(where: { $0.id == action.id })?.nature == nature.rawValue else { throw VoiceOSError("归类未能保存，请重试") }
                error=""
                toastMessage=nature == .narration ? "已移出问题与目标" : nature == .question ? "已归为问题" : "已归为目标"
            } catch {
                self.error=error.localizedDescription
                await model.refresh()
            }
        }
    }
    @ViewBuilder private func executionRows(_ executions: [AssistantExecutionRecord]) -> some View {
        ForEach(executions) { execution in
            let unread = model.isDeliveryUnread(execution)
            WorkspaceRow(title:execution.title,
                         subtitle:(unread ? "未读 · " : "") + assistantExecutionLabel(execution),
                         icon:"sparkles",materialIcon:execution.state == "completed" ? .delivery : nil,
                         iconTint:unread ? palette.accent : nil,
                         trailing:unread ? "未读 · 阅读结果" : (execution.state == "completed" ? "阅读结果" : "查看进度"),
                         trailingStyle:unread ? .status(palette.accent) : .link) { go(.delivery(execution.id)) }
            if execution.id != executions.last?.id { WorkspaceListDivider() }
        }
    }
    private var focusedActions: [ActionRecord] {
        Array(model.actionRecords.filter { focusedActionIDs.contains($0.id) && $0.state == "open" && $0.validity == "current" }.prefix(3))
    }
    private var focusRefreshKey: String { model.sourcePageIndex.actionRevisionKey }
    private var myTodoActions: [ActionRecord] {
        model.actionRecords.filter { $0.isCurrentOpenTask && !model.sourcePageIndex.requiresReview($0.id) }
    }
    private var currentGoals: [ActionRecord] {
        model.actionRecords.filter {
            $0.kind == "opportunity" && $0.nature == ActionNature.goal.rawValue && $0.state == "open" && $0.validity == "current"
        }
    }

    private var visibleActions: [ActionRecord] {
        switch actionFilter {
        case .completed:
            return model.actionRecords.filter { $0.state == "completed" }.sorted { left, right in
                let leftDate = left.completedAt ?? left.createdAt, rightDate = right.completedAt ?? right.createdAt
                return leftDate == rightDate ? left.id > right.id : leftDate > rightDate
            }
        case .history:
            return model.actionRecords.filter { $0.state == "dismissed" || ($0.validity != "current" && !model.sourcePageIndex.requiresReview($0.id)) }
        case .needsReview:
            return model.actionRecords.filter { model.sourcePageIndex.requiresReview($0.id) || $0.validity == "current" && ($0.intent?.uncertain == true || $0.intent?.followupState == "needs_review") }
        case .questions:
            return model.actionRecords.filter { $0.kind == "opportunity" && $0.nature == ActionNature.question.rawValue && $0.state == "open" && $0.validity == "current" }
        case .goals:
            return currentGoals
        default:
            return myTodoActions
        }
    }
    /// 「全部」reads like an agenda: overdue first, then today, the coming week,
    /// and the undated tail newest first. The time surface already orders the
    /// dated groups; only the undated tail needs its own order.
    private func todoOrder(_ actions: [ActionRecord], surface: ActionTimeSurface?) -> [ActionRecord] {
        guard let surface else { return actions }
        let anytime: [ActionRecord] = surface.anytime.map(\.action).sorted { (left: ActionRecord, right: ActionRecord) -> Bool in
            if left.createdAt != right.createdAt { return left.createdAt > right.createdAt }
            return left.id > right.id
        }
        let due: [ActionRecord] = surface.today.map(\.action)
        let soon: [ActionRecord] = surface.soon.map(\.action)
        var ordered: [ActionRecord] = []
        ordered.reserveCapacity(due.count + soon.count + anytime.count)
        ordered.append(contentsOf: due)
        ordered.append(contentsOf: soon)
        ordered.append(contentsOf: anytime)
        return ordered
    }
    private var search: some View {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        return LazyVStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
            WorkspaceHeading(eyebrow:"",title:"搜索")
            WorkspaceSearchField(text:$query,placeholder:"搜索标题、原话、理解、主题或行动",focus:$searchFocused,submit:{ openSearchSelection() })
                .task {
                    // Wait until the lazy field is attached to its native window.
                    do { try await Task.sleep(for:.milliseconds(100)); searchFocused = true } catch {}
                }
            if term.count >= 2, !searchSuggestions.isEmpty {
                searchSuggestionList(term)
            }
            if term.isEmpty {
                if !recentSearches.isEmpty {
                    VStack(alignment:.leading,spacing:8) {
                        sectionTitle("最近搜索")
                        recentSearchChips
                    }
                }
                let sources=model.sourcePageIndex.groupedMaterialRows(in: model.records.filter { !$0.isTrashed })
                if !sources.isEmpty { sectionTitle("材料与原话 · \(sources.count)") }
                let catalog=recordCatalog
                ForEach(sources) { source in
                    let rowID="material:" + source.id
                    MaterialMenuRow(revealed: searchKeyboardFocus.id == rowID) {
                        MaterialManagementControls(model:model,source:source,style:.compact,
                            onSetReadingState:{ setMaterialReading(source.id,$0) },
                            onSplitExpression:{ splitMaterialExpression(model.sourcePageIndex.expression(for: source.id)?.sourceIDs ?? [source.id]) },
                            onRejudgeExpressions:{ rejudgeMaterialExpressions(source.presentation?.expression?.sourceIDs ?? [source.id]) })
                    } row: {
                        sourceRow(source,catalog:catalog,trailingGutter: WorkspaceRowChrome.materialGutter)
                    }
                        .background(searchKeyboardFocus.id == rowID ? palette.selection : .clear,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                        .workspaceFocusRing(searchKeyboardFocus.id == rowID, radius: WorkspaceMetrics.panelRadius)
                        .id(rowID)
                    if source.id != sources.last?.id { WorkspaceListDivider() }
                }
            } else {
                searchResults
            }
        }
        .task(id: term) { await loadSearchHits(term) }
        .onChange(of:term) { _, _ in
            searchKeyboardFocus.id=nil;searchExpandedKinds=[]
            // A new query lists new rows; the old viewport would point into them.
            scrollPositions[scrollKey] = ScrollPosition(edge: .top)
        }
        .workspaceSlowLoading(searchBusy && searchHits.isEmpty, into: $showSlowSearch)
    }
    @ViewBuilder private var searchResults: some View {
        if showSlowSearch { ProgressView("正在检索…").controlSize(.small) }
        if searchFailed {
            let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
            HStack(alignment:.top,spacing:10) {
                WorkspaceNoticeText(message:model.status,severity:.danger)
                Button("重试检索") { Task { await loadSearchHits(term) } }.controlSize(.small)
            }
        }
        let sections = searchSections
        if !sections.isEmpty {
            VStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
                ForEach(sections) { section in
                    let expand: (() -> Void)? = section.hasMore ? { expandSearchKind(section.kind) } : nil
                    WorkspaceSection(title:section.title,count:section.count,actionTitle:section.hasMore ? "显示全部" : "",action:expand) {
                        ForEach(section.rows) { row in
                            SearchResultRow(title:row.title,subtitle:row.subtitle,icon:row.icon,materialIcon:row.materialIcon) { row.open() }
                                .background(searchKeyboardFocus.id == row.id ? palette.selection : .clear,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                                .workspaceFocusRing(searchKeyboardFocus.id == row.id, radius: WorkspaceMetrics.panelRadius)
                                .id(row.id)
                            if row.id != section.rows.last?.id { WorkspaceListDivider() }
                        }
                    }
                }
            }
        }
        if !searchBusy && !searchFailed && sections.isEmpty {
            WorkspaceEmptyState(title:"没有找到相关内容",systemImage:"magnifyingglass",description:"换个关键词，或清空搜索查看全部材料。") {
                if !recentSearches.isEmpty { recentSearchChips }
                Button("清空搜索") { query="";searchFocused=true }
            }
        }
    }
    private var searchSections: [WorkspaceSearchSection] {
        let catalog = recordCatalog
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        let tokens = term.split(whereSeparator: \.isWhitespace).map(String.init)
        func row(_ id:String,_ title:String,_ subtitle:String,_ icon:String, materialIcon: MaterialRowIconKind? = nil, action:@escaping () -> Void) -> WorkspaceSearchRow {
            WorkspaceSearchRow(id:id,title:highlighted(title,tokens:tokens),subtitle:highlighted(subtitle,tokens:tokens),icon:icon,materialIcon:materialIcon) {
                rememberSearch(term)
                action()
            }
        }
        let materials = searchHits.compactMap { hit -> WorkspaceSearchRow? in
            guard hit.kind == .material, let source = catalog[hit.refID], !source.isTrashed else { return nil }
            return row("material:" + hit.refID,hit.title,hit.snippet,"doc.text",materialIcon:MaterialRowIconKind(source)) { go(.source(hit.refID)) }
        }
        let claimIDs = searchClaimIndex
        let claims = searchHits.filter { hit in
            hit.kind == .claim && claimIDs.contains(hit.refID)
        }.map { hit in
            row("claim:" + hit.refID,hit.title,hit.snippet,"lightbulb") {
                guard let claim=model.sourcePageIndex.claim(for: hit.refID) else { return }
                openClaimSource(claim)
            }
        }
        let topics = searchHits.filter { hit in
            hit.kind == .topic && model.workspaceTopics.contains { $0.id == hit.refID }
        }.map { hit in
            row("topic:" + hit.refID,hit.title,hit.snippet,"circle.hexagongrid") { selectTopic(hit.refID) }
        }
        let actions = searchHits.filter { $0.kind == .action }.map { hit in
            row("action:" + hit.refID,hit.title,hit.snippet,"checkmark.circle") { go(.task(hit.refID)) }
        }
        let materialTotal=searchTotals[.material] ?? materials.count
        let topicTotal=searchTotals[.topic] ?? topics.count
        let claimTotal=searchTotals[.claim] ?? claims.count
        let actionTotal=searchTotals[.action] ?? actions.count
        var sections:[WorkspaceSearchSection]=[]
        if !materials.isEmpty { sections.append(WorkspaceSearchSection(id:"materials",title:"材料",icon:"books.vertical",count:materialTotal,rows:materials,kind:.material,hasMore:materialTotal>materials.count && !searchExpandedKinds.contains(.material))) }
        if !topics.isEmpty { sections.append(WorkspaceSearchSection(id:"topics",title:"主题",icon:"circle.hexagongrid",count:topicTotal,rows:topics,kind:.topic,hasMore:topicTotal>topics.count && !searchExpandedKinds.contains(.topic))) }
        if !claims.isEmpty { sections.append(WorkspaceSearchSection(id:"claims",title:"观点",icon:"lightbulb",count:claimTotal,rows:claims,kind:.claim,hasMore:claimTotal>claims.count && !searchExpandedKinds.contains(.claim))) }
        if !actions.isEmpty { sections.append(WorkspaceSearchSection(id:"actions",title:"行动",icon:"checkmark.circle",count:actionTotal,rows:actions,kind:.action,hasMore:actionTotal>actions.count && !searchExpandedKinds.contains(.action))) }
        return sections
    }
    private func loadSearchHits(_ term:String) async {
        searchGeneration += 1
        let generation = searchGeneration
        guard !term.isEmpty else {
            searchHits=[];searchTotals=[:];searchFailed=false;searchBusy=false;searchKeyboardFocus.id=nil;searchExpandedKinds=[]
            lastSearchAnnouncement=""
            return
        }
        searchBusy=true
        defer { if generation == searchGeneration { searchBusy=false } }
        do { try await Task.sleep(for:.milliseconds(180)) } catch { return }
        guard generation == searchGeneration, !Task.isCancelled else { return }
        let results=await model.searchAll(term, perKindLimit: searchExpandedKinds.isEmpty ? 20 : 200)
        guard generation == searchGeneration, term == query.trimmingCharacters(in:.whitespacesAndNewlines) else { return }
        if let results {
            searchHits=cappedSearchHits(results.hits);searchTotals=results.totals;searchFailed=false
            let total = results.totals.values.reduce(0, +)
            let signature = term + "|" + String(total)
            if signature != lastSearchAnnouncement {
                lastSearchAnnouncement = signature
                AccessibilityNotification.Announcement("检索完成，\(total) 条").post()
            }
        } else {
            searchHits=[];searchTotals=[:];searchFailed=true
            if lastSearchAnnouncement != "failed|" + term {
                lastSearchAnnouncement = "failed|" + term
                AccessibilityNotification.Announcement("检索失败").post()
            }
        }
    }
    private func expandSearchKind(_ kind: SearchHit.Kind) {
        searchExpandedKinds.insert(kind)
        Task { await loadSearchHits(query.trimmingCharacters(in:.whitespacesAndNewlines)) }
    }
    private func cappedSearchHits(_ hits: [SearchHit]) -> [SearchHit] {
        guard !searchExpandedKinds.isEmpty else { return hits }
        var counts: [SearchHit.Kind: Int] = [:]
        return hits.filter { hit in
            if searchExpandedKinds.contains(hit.kind) { return true }
            counts[hit.kind, default: 0] += 1
            return counts[hit.kind, default: 0] <= 20
        }
    }
    private var searchSuggestionCacheKey: SearchSuggestionCache.Key {
        SearchSuggestionCache.Key(records: model.recordsRevision, claims: model.secondaryRevision)
    }
    private func rebuildSearchSuggestionCacheIfNeeded() {
        let key = searchSuggestionCacheKey
        guard searchSuggestionCache.key != key else { return }
        searchSuggestionCache.key = key
        searchSuggestionCache.materials = model.records.filter { !$0.isTrashed }.map { source in
            SearchSuggestionCache.Entry(id:"suggestion:material:" + source.id,title:displayTitle(source.displayTitle),materialIcon:MaterialRowIconKind(source)) { go(.source(source.id)) }
        }
        searchSuggestionCache.topics = model.workspaceTopics.map { topic in
            SearchSuggestionCache.Entry(id:"suggestion:topic:" + topic.id,title:topic.title) { selectTopic(topic.id) }
        }
        searchSuggestionCache.tasks = model.actionRecords.filter(\.isCurrentOpenTask).map { action in
            SearchSuggestionCache.Entry(id:"suggestion:task:" + action.id,title:action.title) { go(.task(action.id)) }
        }
        let claims = model.claims.filter { $0.validity == "current" && $0.reviewState != "rejected" }
        searchSuggestionCache.claims = claims.map { claim in
            SearchSuggestionCache.Entry(id:"suggestion:claim:" + claim.id,title:claim.statement) { openClaimSource(claim) }
        }
        searchSuggestionCache.eligibleClaimIDs = Set(claims.map(\.id))
    }
    private var searchClaimIndex: Set<String> {
        rebuildSearchSuggestionCacheIfNeeded()
        return searchSuggestionCache.eligibleClaimIDs
    }
    private var searchSuggestions: [WorkspaceSearchSuggestion] {
        let term = query.trimmingCharacters(in:.whitespacesAndNewlines)
        guard term.count >= 2 else { return [] }
        rebuildSearchSuggestionCacheIfNeeded()
        let key = term.lowercased()
        func prefixed(_ text: String) -> Bool { !text.isEmpty && text.lowercased().hasPrefix(key) }
        let materials = searchSuggestionCache.materials.filter { prefixed($0.title) }.map { entry in
            WorkspaceSearchSuggestion(id:entry.id,title:entry.title,subtitle:"材料",icon:"doc.text",materialIcon:entry.materialIcon,open:entry.open)
        }
        let topics = searchSuggestionCache.topics.filter { prefixed($0.title) }.map { entry in
            WorkspaceSearchSuggestion(id:entry.id,title:entry.title,subtitle:"主题",icon:"circle.hexagongrid",open:entry.open)
        }
        let tasks = searchSuggestionCache.tasks.filter { prefixed($0.title) }.map { entry in
            WorkspaceSearchSuggestion(id:entry.id,title:entry.title,subtitle:"开放任务",icon:"checkmark.circle",open:entry.open)
        }
        let claims = searchSuggestionCache.claims.filter { prefixed($0.title) }.map { entry in
            WorkspaceSearchSuggestion(id:entry.id,title:entry.title,subtitle:"观点",icon:"lightbulb",open:entry.open)
        }
        var picked:[WorkspaceSearchSuggestion] = []
        var depth = 0
        while picked.count < 5 {
            let before = picked.count
            for bucket in [materials,topics,tasks,claims] where depth < bucket.count {
                picked.append(bucket[depth])
                if picked.count == 5 { break }
            }
            guard picked.count > before else { break }
            depth += 1
        }
        return picked
    }
    private func searchSuggestionList(_ term: String) -> some View {
        let suggestions = searchSuggestions
        return VStack(alignment:.leading,spacing:0) {
            ForEach(Array(suggestions.enumerated()),id:\.element.id) { index,suggestion in
                SearchResultRow(title:AttributedString(suggestion.title),subtitle:AttributedString(suggestion.subtitle),icon:suggestion.icon,materialIcon:suggestion.materialIcon) {
                    rememberSearch(term)
                    suggestion.open()
                }
                .background(searchKeyboardFocus.id == suggestion.id ? palette.selection : .clear,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                .workspaceFocusRing(searchKeyboardFocus.id == suggestion.id, radius: WorkspaceMetrics.panelRadius)
                .id(suggestion.id)
                if index < suggestions.count - 1 { WorkspaceListDivider() }
            }
        }
        .background(palette.surface,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
        .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius).strokeBorder(palette.border,lineWidth:1) }
    }
    private func openClaimSource(_ claim: CandidateClaim) {
        guard let reference = claim.references.first else { return }
        openSourceOriginal(reference.sourceID, spanID: reference.spanID)
    }

    private func openNoteSourceAnchor(_ anchor: MaterialNote.Anchor) {
        guard let source = model.sourcePageIndex.recordsByID[anchor.sourceID],
              source.state == "saved" else { return }
        let currentSpan = anchor.transcriptVersionID == source.transcriptVersionID ? anchor.spanID : nil
        openSourceOriginal(anchor.sourceID, spanID: currentSpan)
    }

    private func openSourceOriginal(_ sourceID: String, spanID: String? = nil) {
        if let source = model.sourcePageIndex.recordsByID[sourceID] {
            var state = sourceFoldStates[sourceID] ?? SourceFoldState()
            state.originalTarget = "source-original"
            if let spanID, ["audio", "video"].contains(source.kind), source.state == "saved",
               !source.hasProvisionalRecordingTranscript,
               source.spans.contains(where: { $0.id == spanID && $0.startMS != nil && $0.endMS != nil }) {
                if source.spans.allSatisfy({ $0.startMS != nil && $0.endMS != nil }) {
                    state.originalTarget = "source-span-" + spanID
                } else {
                    state.tools = true
                    state.timedSpans = true
                    state.originalTarget = "source-time-" + spanID
                }
            }
            sourceScrollPositions[sourceID] = ScrollPosition(edge: .top)
            sourceFoldStates[sourceID] = state
        }
        go(.source(sourceID))
    }

    private var recentSearchChips: some View {
        ScrollView(.horizontal,showsIndicators:false) {
            HStack(spacing:8) {
                ForEach(Array(recentSearches.prefix(8)),id:\.self) { term in
                    RecentSearchChip(term:term) {
                        query=term;searchFocused=true
                    } remove: {
                        removeRecentSearch(term)
                    }
                }
            }
        }
    }
    private func removeRecentSearch(_ term:String) {
        recentSearches.removeAll { $0 == term }
        UserDefaults.standard.set(recentSearches,forKey:recentSearchDefaultsKey)
    }
    private func rememberSearch(_ term: String) {
        let trimmed = term.trimmingCharacters(in:.whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = recentSearches.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        list.insert(trimmed, at: 0)
        recentSearches = Array(list.prefix(8))
        UserDefaults.standard.set(recentSearches, forKey: recentSearchDefaultsKey)
    }
    private func highlighted(_ text: String, tokens: [String]) -> AttributedString {
        var attributed = AttributedString(text)
        guard !text.isEmpty, !tokens.isEmpty else { return attributed }
        for token in tokens where !token.isEmpty {
            var searchRange = text.startIndex..<text.endIndex
            while let found = text.range(of: token, options: .caseInsensitive, range: searchRange) {
                if let lower = AttributedString.Index(found.lowerBound, within: attributed),
                   let upper = AttributedString.Index(found.upperBound, within: attributed) {
                    attributed[lower..<upper].backgroundColor = palette.accent.opacity(0.22)
                }
                searchRange = found.upperBound..<text.endIndex
                if searchRange.isEmpty { break }
            }
        }
        return attributed
    }
    private var reminderConnectionStatus: String {
        switch model.reminderPermission {
        case .notDetermined: "需要授权"
        case .denied: "系统已拒绝"
        case .granted: model.reminderAccess?.enabled == true ? model.reminderCalendarTitle : "未连接"
        }
    }
    private var reminderReviewCount: Int? {
        let anomalies = model.reminderSyncAnomalies
        let total = anomalies.total + anomalies.failureTotal
        return total > 0 ? total : nil
    }
    private var microphoneStatus: String {
        switch model.microphoneAuthorization {
        case .notDetermined: "尚未授权 · 口述与录音需要麦克风"
        case .denied: "已拒绝 · 录音前需要到系统设置允许"
        case .granted: "已允许 · 口述与录音可用"
        }
    }
    private var settings: some View {
        VStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
            WorkspacePageHeading(title:"设置") {
                WorkspaceSearchField(text:$settingsQuery, placeholder:"搜索设置")
                    .frame(maxWidth:240)
                    .accessibilityIdentifier("settings.search")
            }
            VStack(alignment:.leading,spacing: WorkspaceMetrics.sectionGap) {
                let searching = !settingsQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                if !searching {
                    Picker("设置分类", selection: $settingsCategory) {
                        ForEach(SettingsCategory.allCases, id: \.self) { category in
                            Text(category.rawValue).tag(category)
                        }
                    }.pickerStyle(.segmented).labelsHidden()
                }
                let matches = searching ? SettingsSection.allCases.filter { $0.matches(settingsQuery) } : settingsCategory.sections
                if matches.isEmpty {
                    Text("没有找到相关设置").foregroundStyle(palette.secondaryText)
                }
                ForEach(matches, id: \.self) { section in
                    switch section {
                    case .health: settingsHealthCard
                    case .models: settingsModelsCard
                    case .privacy: settingsPrivacyCard
                    case .connections: settingsConnectionsCard
                    case .permissions: settingsPermissionsCard
                    case .appearance: settingsAppearanceCard
                    case .reading: settingsReadingCard
                    case .exportBackup: settingsExportBackupCard
                    case .library: settingsLibraryCard
                    case .storage: settingsStorageCard
                    case .review: settingsReviewCard
                    case .keyboard: settingsKeyboardCard
                    case .maintenance: settingsMaintenanceCard
                    }
                }
            }
        }
        .onAppear {
            model.refreshStorageUsage()
            model.refreshLaunchAtLogin()
        }
        .alert("删除本地语音模型？", isPresented:$confirmingLocalSpeechDelete) {
            Button("取消", role:.cancel) {}
            Button("删除", role:.destructive) { model.deleteLocalSpeechModel() }
        } message: {
            Text("将删除 LocalSpeech 目录中的本地 Qwen 模型文件（当前 " + (model.storageUsage.map { $0.localSpeechBytes.map(sizeText) ?? "无法读取" } ?? "统计中") + "）。删除后本地 Qwen 语音停用，需要重新下载模型才能继续转写；已有录音、原件与逐字稿不受影响。")
        }
    }
    private var settingsModelsCard: some View {
        WorkspaceSettingsCard(title:"模型与服务") {
            WorkspaceSettingsRow(title:"语音转文字", subtitle:model.speechSummary, showsDivider:false) {
                Button("更改") { model.chooseLocalSpeech() }.buttonStyle(.workspaceSecondaryCompact).accessibilityLabel("更改语音转文字")
            }
            WorkspaceSettingsRow(title:"理解、核对与 AI 助理",
                                 subtitle:model.modelConfigured ? model.modelSummary : (model.modelConfigIssue ?? "尚未配置文本模型")) {
                HStack(spacing:8) {
                    if model.modelConfigured {
                        Button("清除") { model.clearTextModel() }.buttonStyle(.workspaceQuietCompact).accessibilityLabel("清除文本模型配置")
                            .help("只停止后续调用；已有理解与标题保留")
                    }
                    Button("从文件导入") { model.chooseTextModel() }.buttonStyle(.workspaceSecondaryCompact).accessibilityLabel("从配置文件导入文本模型")
                }
            }
            .help(model.modelConfigurationPath ?? "导入本地的 .env 或模型 JSON 配置文件；导入后由应用内部维护")
            internalModelSettings
        }
    }
    @ViewBuilder private var internalModelSettings: some View {
            WorkspaceListDivider().padding(.horizontal,20)
            VStack(alignment:.leading, spacing:12) {
                Text("应用内模型配置").vosFont(WorkspaceText.meta.size, weight:.semibold)
                Text("模型密钥保存在本机，设置保存后自动使用。").vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
                WorkspaceSettingsRow(title:"服务地址", subtitle:"Responses API 的 base URL") {
                    TextField("https://…/v1", text:$modelBaseURL).textFieldStyle(.roundedBorder).frame(width:280)
                        .accessibilityIdentifier("settings.model.baseURL")
                }
                WorkspaceSettingsRow(title:"模型", subtitle:"例如 gpt-6.1-sol、gpt-6.2-sol") {
                    TextField("模型型号", text:$modelName).textFieldStyle(.roundedBorder).frame(width:280)
                        .accessibilityIdentifier("settings.model.name")
                }
                WorkspaceSettingsRow(title:"密钥", subtitle: TextModelConfiguration.load().flatMap { model.savedTextModelKey(for: $0) } == nil ? "尚未保存" : "已保存；输入新值可更换") {
                    SecureField("API Key", text:$modelAPIKey).textFieldStyle(.roundedBorder).frame(width:280)
                        .accessibilityIdentifier("settings.model.key")
                }
                WorkspaceSettingsRow(title:"笔记思考强度", subtitle:"生成笔记与启发层时使用") {
                    effortPicker($modelNoteEffort, id:"settings.model.noteEffort")
                }
                WorkspaceSettingsRow(title:"主题整理思考强度", subtitle:"主题骨架、合流与正文") {
                    effortPicker($modelTopicEffort, id:"settings.model.topicEffort")
                }
                WorkspaceSettingsRow(title:"核对与整理思考强度", subtitle:"完整转写核对、观点与任务提取") {
                    effortPicker($modelReviewEffort, id:"settings.model.reviewEffort")
                }
                HStack(spacing:10) {
                    Button(modelSaving ? "保存中…" : "保存并启用", action: saveInternalModel)
                        .buttonStyle(.workspacePrimary)
                        .disabled(modelSaving)
                        .accessibilityIdentifier("settings.model.save")
                    Button("测试连接", action: testInternalModel)
                        .buttonStyle(.workspaceSecondaryCompact)
                        .disabled(modelSaving)
                        .accessibilityIdentifier("settings.model.test")
                    Spacer()
                }
                if let result = modelTestResult {
                    Text(result).vosFont(WorkspaceText.caption)
                        .foregroundStyle(result.hasPrefix("连接正常") ? palette.success : palette.warning)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal,20).padding(.vertical,12)
        .onAppear(perform: loadInternalModelDrafts)
    }
    private func effortPicker(_ selection: Binding<String>, id: String) -> some View {
        Picker("思考强度", selection: selection) {
            ForEach(["minimal", "low", "medium", "high", "xhigh"], id: \.self) { Text($0).tag($0) }
        }
        .labelsHidden().pickerStyle(.menu).frame(width:120)
        .accessibilityIdentifier(id)
    }
    private func loadInternalModelDrafts() {
        guard let config = TextModelConfiguration.load() else { return }
        modelBaseURL = config.baseURL
        modelName = config.model
        modelNoteEffort = config.noteEffort
        modelTopicEffort = config.topicEffort
        modelReviewEffort = config.reviewEffort
    }
    private func saveInternalModel() {
        guard !modelSaving else { return }
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = TextModelConfiguration(baseURL: modelBaseURL,
                                            model: name.isEmpty ? LocalTextModel.defaultModel : name,
                                            noteEffort: modelNoteEffort, topicEffort: modelTopicEffort,
                                            reviewEffort: modelReviewEffort).validated()
        guard let config else { error = "服务地址无效"; return }
        let typedKey = modelAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = typedKey.isEmpty ? (model.savedTextModelKey(for: config) ?? "") : typedKey
        guard !effectiveKey.isEmpty else { error = "请填写模型密钥"; return }
        modelSaving = true
        Task {
            let ok = await model.applyTextModelConfiguration(config, apiKey: effectiveKey)
            modelSaving = false
            if ok { modelAPIKey = "" } else { error = model.status }
        }
    }
    private func testInternalModel() {
        let name = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        let config = TextModelConfiguration(baseURL: modelBaseURL,
                                            model: name.isEmpty ? LocalTextModel.defaultModel : name,
                                            noteEffort: modelNoteEffort, topicEffort: modelTopicEffort,
                                            reviewEffort: modelReviewEffort).validated()
        guard let config else { modelTestResult = "服务地址无效"; return }
        let typedKey = modelAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveKey = typedKey.isEmpty ? (model.savedTextModelKey(for: config) ?? "") : typedKey
        guard !effectiveKey.isEmpty else { modelTestResult = "请填写模型密钥"; return }
        modelTestResult = "测试中…"
        Task { modelTestResult = await model.testTextModelConfiguration(config, apiKey: effectiveKey) }
    }
    /// 概览与健康：进设置十秒内回答「模型可用吗、资料多大、后台忙什么」。
    private var settingsHealthCard: some View {
        WorkspaceSettingsCard(title:"运行状态") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.speechConfigured ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("本地转写").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.speechConfigured ? model.speechSummary : "尚未配置").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.modelConfigured ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("文本模型").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.modelConfigured ? model.modelSummary : (model.modelConfigIssue ?? "尚未配置")).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(queueBusy ? palette.accent : palette.success).frame(width:7,height:7).accessibilityHidden(true)
                Text("后台队列").vosFont(WorkspaceText.body)
                Spacer()
                Text(queueStatusText).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.initialized ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("资料库").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.initialized ? "已打开 · \(model.records.count) 份材料" : "尚未打开").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.reminderAccess?.enabled == true ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("Apple 提醒事项").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.reminderAccess?.enabled == true ? "提醒事项已连接" : "提醒事项未连接").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(latestAttemptHealthy ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("最近模型调用").vosFont(WorkspaceText.body)
                Spacer()
                Text(latestAttemptText).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.topicOrganizationAttentionText == nil ? palette.success : palette.warning).frame(width:7,height:7).accessibilityHidden(true)
                Text("主题整理").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.topicOrganizationAttentionText ?? "空闲").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
            }.padding(.horizontal,20).padding(.vertical,10)
            WorkspaceListDivider().padding(.horizontal,20)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(model.backupRunning ? palette.accent : palette.success).frame(width:7,height:7).accessibilityHidden(true)
                Text("备份").vosFont(WorkspaceText.body)
                Spacer()
                Text(model.backupStatusText.isEmpty ? "尚未生成备份" : model.backupStatusText)
                    .vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
                Button(model.backupRunning ? "备份中…" : "立即备份") { model.retryBackup() }
                    .buttonStyle(.workspaceQuietCompact)
                    .disabled(model.backupRunning || model.libraryRoot == nil)
            }.padding(.horizontal,20).padding(.vertical,10)
        }
    }
    private var latestAttempt: ModelAttemptRecord? {
        model.attempts.values.flatMap { $0 }.max { $0.producerSequence < $1.producerSequence }
    }
    private var latestAttemptHealthy: Bool {
        guard let state = latestAttempt?.state else { return true }
        return ["completed", "reserved"].contains(state)
    }
    private var latestAttemptText: String {
        guard let attempt = latestAttempt else { return "还没有调用" }
        let state: String
        switch attempt.state {
        case "completed": state = "成功"
        case "reserved": state = "进行中"
        case "rejected": state = "被拒绝"
        case "unknown": state = "结果未知"
        default: state = attempt.state
        }
        return state + " · " + (attempt.executionKind.isEmpty ? attempt.model : attempt.executionKind)
    }
    private enum SettingsCategory: String, CaseIterable {
        case common = "常用", model = "模型与权限", library = "资料管理", tools = "工具"

        var sections: [SettingsSection] {
            switch self {
            case .common: [.appearance, .reading, .connections, .health]
            case .model: [.models, .permissions, .privacy]
            case .library: [.exportBackup, .library, .storage]
            case .tools: [.review, .keyboard, .maintenance]
            }
        }
    }

    private enum SettingsSection: CaseIterable {
        case health, models, privacy, connections, permissions, appearance, reading
        case exportBackup, library, storage, review, keyboard, maintenance

        private var searchText: String {
            switch self {
            case .health: "概览 健康 运行状态 队列 监控 概览与健康 后台队列 最近模型调用"
            case .models: "模型与服务 语音转文字 转写 理解、核对与AI助理 应用内模型配置 服务地址 型号 密钥 API Key 笔记思考强度 主题整理思考强度 核对与整理思考强度 连接测试 测试连接 保存并启用 从文件导入"
            case .privacy: "隐私 数据 上传 云端 权限 数据与隐私"
            case .connections: "连接 收件箱 文件夹 提醒 监测 自动 连接与自动入口 自动接收录音 语音备忘录 消息监测 微信推送 QQ群 Apple提醒事项 登录时启动 开机启动"
            case .permissions: "系统权限 麦克风 系统通知 完全磁盘访问 屏幕录制"
            case .appearance: "外观 主题 字号 文字大小"
            case .reading: "阅读与生成 最近笔记 显示AI批注 启发层"
            case .exportBackup: "导出与备份 迁移包 导出结构化资料 导出资料与原件 自动备份 立即备份 保留份数 立即清理旧备份"
            case .library: "资料库 恢复 检查 打开 检查资料库 从最近备份新建资料库 打开已有资料库 从迁移包恢复"
            case .storage: "存储 占用 磁盘 清理 原件 镜像 删除本地语音模型 在访达中显示资料库"
            case .review: "回顾与查找 读法 静默回顾 查找历史文字 英文表达反馈"
            case .keyboard: "键盘快捷键 引导 首次使用 撤销"
            case .maintenance: "其他工作与维护 工具与运行状态 版本 思想关联 目标下一步 英语反馈 纠错后的行动影响 表达处理与重试 重新整理主题与简报"
            }
        }

        func matches(_ query: String) -> Bool {
            query.split(whereSeparator: \.isWhitespace).allSatisfy { searchText.localizedCaseInsensitiveContains(String($0)) }
        }
    }
    private var queueBusy: Bool {
        model.organizingTopics || model.knowledgeReviewBusy || model.understandingSource != nil || model.dictationBusy || model.fullRecordingBusy || model.importing
    }
    private var queueStatusText: String {
        var parts: [String] = []
        let queued = model.records.filter { ["queued","running"].contains($0.jobState ?? "") }.count
        if queued > 0 { parts.append("转写 \(queued)") }
        if model.organizingTopics { parts.append("主题整理中") }
        if model.knowledgeReviewBusy { parts.append("知识核查中") }
        if model.understandingSource != nil { parts.append("理解中") }
        if model.dictationBusy { parts.append("录音处理中") }
        if model.fullRecordingBusy { parts.append("完整整理中") }
        if model.importing { parts.append("导入中") }
        return parts.isEmpty ? "空闲" : parts.joined(separator: " · ")
    }
    private var settingsPrivacyCard: some View {
        WorkspaceSettingsCard(title:"数据与隐私") {
            VStack(alignment:.leading, spacing:6) {
                Text("只在本机：录音与原件、资料库、模型密钥、QQ 密钥文件").vosFont(WorkspaceText.body)
                Text("会发送给模型：转写与材料文本；监测原文仅在授权后；英文反馈仅所选文字；任务发起仅那段文字")
                    .vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal,20).padding(.vertical,12)
            WorkspaceListDivider().padding(.horizontal,20)
            DisclosureGroup {
                VStack(alignment:.leading, spacing:8) {
                    Text("录音、原件与资料库保存在本机，不上传。")
                    Text("模型密钥只在本机读取，不随材料发送；整个资料库不会发送。")
                    Text("QQ 密钥文件只保存路径；内容不复制、不进日志或模型。")
                    Text("转写与材料文本会发送给已配置的文本模型做理解、核对与整理。")
                    Text("监测原文默认不发送；开启「允许云端分析监测内容」后才发送所选来源的新增原文。")
                    Text("英文反馈只发送你选中的那段文字；任务发起只发送任务描述那段文字。")
                }
                .vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
                .padding(.top,8)
            } label: {
                Text("详细说明").vosFont(WorkspaceText.body).foregroundStyle(palette.text)
            }
            .padding(.horizontal,20).padding(.vertical,12)
        }
    }
    private var settingsConnectionsCard: some View {
        WorkspaceSettingsCard(title:"连接与自动入口") {
            WorkspaceSettingsNavRow(title:"自动接收录音", subtitle:"VoiceOS 收件箱与语音备忘录", showsDivider:false) { go(.tool("自动入口")) }
            WorkspaceSettingsNavRow(title:"消息监测", subtitle:"QQ 群与学院官网 · 检查时间、推送与依赖") { model.monitorSettingsRequested = true; go(.monitor) }
            WorkspaceSettingsRow(title:"Apple 提醒事项", subtitle:reminderConnectionStatus) {
                HStack(spacing:8) {
                    if model.remindersPermissionDenied {
                        Button("系统设置") { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")!) }
                            .buttonStyle(.workspaceQuietCompact)
                    }
                    if model.reminderAccess?.enabled == true {
                        Button("暂停连接") { Task { await model.disconnectReminders() } }.buttonStyle(.workspaceQuietCompact)
                    } else {
                        Button("连接") { Task { await model.connectReminders() } }.buttonStyle(.workspaceSecondaryCompact)
                    }
                }
            }
            if !model.reminderLastError.isEmpty {
                WorkspaceNoticeText(message:"最近一次提醒事项操作失败：" + model.reminderLastError, severity:.warning)
                    .padding(.horizontal,20).padding(.bottom,10)
            }
            if let reminderReviewCount {
                WorkspaceSettingsNavRow(title:"待核对提醒", subtitle:"\(reminderReviewCount) 条提醒需要核对") { go(.tool("处理情况")) }
            }
            WorkspaceSettingsRow(title:"登录时启动", subtitle:model.launchAtLoginStatus.isEmpty ? nil : model.launchAtLoginStatus) {
                Toggle("登录时启动", isOn: Binding(get: { model.launchAtLoginEnabled }, set: { model.setLaunchAtLogin($0) }))
                    .toggleStyle(.switch).labelsHidden()
            }
        }
    }
    private var settingsPermissionsCard: some View {
        WorkspaceSettingsCard(title:"系统权限") {
            WorkspaceSettingsRow(title:"麦克风", subtitle:microphoneStatus, showsDivider:false) {
                if model.microphoneAuthorization == .notDetermined {
                    Button("授权") { Task { _ = await model.requestMicrophoneAccess() } }.buttonStyle(.workspacePrimary)
                } else if model.microphoneAuthorization == .denied {
                    Button("系统设置") { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!) }
                        .buttonStyle(.workspaceQuietCompact)
                }
            }
            .task { model.refreshMicrophoneAuthorization() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.refreshMicrophoneAuthorization()
            }
            WorkspaceSettingsRow(title:"系统通知", subtitle:model.noticeAuthorizationDetail) {
                Button("打开设置") { model.openNoticeSettings() }.buttonStyle(.workspaceQuietCompact)
            }
            .task { await model.refreshNoticeAuthorization() }
            WorkspaceSettingsRow(title:"屏幕录制", subtitle: CGPreflightScreenCaptureAccess() ? "已授权" : "未授权；截图相关功能需要它") {
                Button("系统设置") { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!) }
                    .buttonStyle(.workspaceQuietCompact)
            }
            WorkspaceSettingsRow(title:"完全磁盘访问", subtitle:"受系统保护，无法在应用内检测；QQ 消息监测需要它") {
                Button("系统设置") { NSWorkspace.shared.open(URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!) }
                    .buttonStyle(.workspaceQuietCompact)
            }
        }
    }
    private var settingsReadingCard: some View {
        WorkspaceSettingsCard(title:"阅读与生成") {
            WorkspaceSettingsRow(title:"显示 AI 批注", showsDivider:false) {
                Toggle("显示 AI 批注", isOn: $showNoteAnnotations)
                    .toggleStyle(.switch).labelsHidden()
                    .accessibilityIdentifier("settings.showAnnotations")
            }
        }
    }
    private var settingsAppearanceCard: some View {
        WorkspaceSettingsCard(title:"外观") {
            HStack(spacing:12) {
                ForEach(WorkspaceTheme.allCases) { option in
                    WorkspaceThemeOption(theme:option,selected:theme == option) { theme=option }
                }
            }
            .frame(maxWidth:560,alignment:.leading)
            .padding(.horizontal,20).padding(.vertical,12)
            .frame(maxWidth:.infinity,alignment:.leading)
            WorkspaceSettingsRow(title:"文字大小") {
                Picker("文字大小",selection:Binding(get:{ model.textSize },set:{ model.setTextSize($0) })) {
                    ForEach(AppTextSize.allCases) { option in Text(option.label).tag(option) }
                }.pickerStyle(.segmented).labelsHidden().frame(width:300)
            }
        }
    }
    private var settingsExportBackupCard: some View {
        WorkspaceSettingsCard(title:"导出与备份") {
            WorkspaceSettingsRow(title:"导出结构化资料", subtitle:"不含录音与视频原件", showsDivider:false) {
                Button("导出") { model.export(includeMedia:false) }.buttonStyle(.workspaceSecondaryCompact).disabled(model.exporting).accessibilityLabel("导出结构化资料")
            }
            WorkspaceSettingsRow(title:"导出资料与原件", subtitle:"包含录音、视频与附件") {
                HStack(spacing:8) {
                    if model.exporting { ProgressView().controlSize(.mini).accessibilityLabel("正在导出") }
                    Button("导出") { model.export(includeMedia:true) }.buttonStyle(.workspaceSecondaryCompact).disabled(model.exporting).accessibilityLabel("导出资料与原件")
                }
            }
            WorkspaceSettingsRow(title:"自动备份", subtitle:model.backupStatusText.isEmpty ? "尚未生成备份" : model.backupStatusText) {
                HStack(spacing:8) {
                    if model.backupRunning { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                    Button(model.backupRunning ? "正在备份…" : "立即备份") { model.retryBackup() }
                        .buttonStyle(.workspaceSecondaryCompact)
                        .disabled(model.backupRunning || model.libraryRoot == nil)
                    Button("在访达中显示") { model.revealBackups() }.buttonStyle(.workspaceQuietCompact).accessibilityLabel("在访达中显示备份")
                }
            }
            WorkspaceSettingsRow(title:"保留份数",
                                 subtitle:([ "下次备份或立即清理时生效" ] + (model.backupCleanupStatus.isEmpty ? [] : [model.backupCleanupStatus])).joined(separator:" · ")) {
                HStack(spacing:8) {
                    Picker("保留份数", selection: $backupRetention) {
                        Text("3 份").tag(3); Text("7 份").tag(7); Text("14 份").tag(14)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:220)
                    Button(model.backupPruning ? "正在清理…" : "立即清理旧备份") { model.cleanupOldBackups(retain: backupRetention) }
                        .buttonStyle(.workspaceSecondaryCompact).disabled(model.backupPruning || model.libraryRoot == nil)
                }
            }
        }
    }
    private var settingsLibraryCard: some View {
        WorkspaceSettingsCard(title:"资料库") {
            WorkspaceSettingsRow(title:"检查资料库", showsDivider:false) {
                Button(model.checkingLibraryHealth ? "正在检查…" : "检查") { model.checkLibraryHealth() }
                    .buttonStyle(.workspaceSecondaryCompact).disabled(model.checkingLibraryHealth || model.libraryRoot == nil)
            }
            if !model.libraryHealthText.isEmpty {
                Text(model.libraryHealthText).vosFont(WorkspaceText.meta)
                    .foregroundStyle(model.libraryHealthProblem ? palette.warning : palette.secondaryText)
                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    .padding(.horizontal,20).padding(.bottom,10)
            }
            WorkspaceSettingsRow(title:"从最近备份新建资料库", subtitle:model.lastBackupAt == nil ? "还没有可用备份" : nil) {
                Button("新建") { showingBackupRestore = true }
                    .buttonStyle(.workspaceSecondaryCompact).disabled(model.lastBackupAt == nil || model.libraryRoot == nil)
            }
            WorkspaceSettingsRow(title:"打开已有资料库", subtitle:"指向另一个 VoiceOS 资料库目录") {
                Button("打开") { chooseLibrary() }.buttonStyle(.workspaceQuietCompact)
            }
            WorkspaceSettingsRow(title:"从迁移包恢复", subtitle:"恢复由本机导出的迁移包") {
                Button("恢复") { go(.tool("恢复资料")) }.buttonStyle(.workspaceQuietCompact)
            }
        }
    }
    private var settingsStorageCard: some View {
        WorkspaceSettingsCard(title:"存储") {
            WorkspaceSettingsValueRow(label:"资料库（含 WAL）", value:storageReadoutText(storageReadout { $0.databaseBytes }), showsDivider:false)
            WorkspaceSettingsValueRow(label:"原件", value:storageReadoutText(storageReadout { $0.assetsBytes }))
            WorkspaceSettingsValueRow(label:"备份", detail:model.storageUsage.flatMap { $0.backupBytes == nil ? nil : "\($0.backupCount) 份" }, value:storageReadoutText(storageReadout { $0.backupBytes }))
            WorkspaceSettingsValueRow(label:"本地语音模型", value:storageReadoutText(storageReadout { $0.localSpeechBytes }))
            WorkspaceSettingsValueRow(label:"镜像", value:storageReadoutText(storageReadout { $0.mirrorBytes }))
            WorkspaceSettingsValueRow(label:"合计", value:storageReadoutText(storageReadout { $0.totalBytes }), emphasized:true)
            if model.storageScanBusy {
                HStack(spacing:8) { ProgressView().controlSize(.mini).accessibilityHidden(true); Text("正在统计存储…").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
                    .padding(.horizontal,20).padding(.vertical,8)
            }
            if !model.localSpeechDeleteStatus.isEmpty {
                Text(model.localSpeechDeleteStatus).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                    .padding(.horizontal,20).padding(.bottom,8)
            }
            WorkspaceSettingsRow(title:"管理", subtitle:"在访达中查看资料库，或删除本地语音模型") {
                HStack(spacing:8) {
                    Button("在访达中显示") { model.revealLibraryRoot() }.buttonStyle(.workspaceQuietCompact).accessibilityLabel("在访达中显示资料库")
                    Button(model.localSpeechDeleting ? "正在删除…" : "删除本地语音模型") { confirmingLocalSpeechDelete = true }
                        .buttonStyle(.workspaceDestructive)
                        .disabled(model.localSpeechDeleting || model.speechModelBusy || (model.storageUsage?.localSpeechBytes ?? 0) == 0)
                        .help(model.speechModelBusy ? "转录或录音进行中，结束后再删除" : "删除 LocalSpeech 中的本地 Qwen 模型文件")
                }
            }
        }
    }
    private var settingsReviewCard: some View {
        WorkspaceSettingsCard(title:"回顾与查找") {
            WorkspaceSettingsNavRow(title:"静默回顾", subtitle:"看到相关原文", showsDivider:false) { go(.tool("静默回顾")) }
            WorkspaceSettingsNavRow(title:"查找历史文字", subtitle:"按关键词查找") { go(.tool("查找历史文字")) }
            WorkspaceSettingsNavRow(title:"英文表达反馈", subtitle:"英文原话反馈") { go(.tool("英文表达反馈")) }
        }
    }
    private var settingsKeyboardCard: some View {
        WorkspaceSettingsCard(title:"键盘快捷键") {
            VStack(alignment:.leading, spacing:6) {
                Text("列表聚焦时：↑↓ 选择 · ↵ 打开 · x 完成 · z 不再跟进")
                Text("任务详情：x 或空格 完成 · s 改期 · f 记结果")
                Text("⌥⌘Z 撤销 · 仅本次运行")
                Text("口述、剪贴板、速记、导入与页面切换在菜单栏的「记录」与「显示」菜单。")
            }
            .vosFont(WorkspaceText.caption).foregroundStyle(palette.secondaryText)
            .padding(.horizontal,20).padding(.vertical,12)
            if model.dictationHotKeyConflict {
                WorkspaceNoticeText(message:"快捷键 ⌥⌘D 被其它应用占用；口述仍可从菜单栏开始。请在系统设置 › 键盘 › 键盘快捷键中查看冲突，或退出占用它的应用后重启 VoiceOS。", severity:.warning)
                    .padding(.horizontal,20).padding(.bottom,10)
            }
            WorkspaceSettingsRow(title:"引导", subtitle:"重新看一遍首次使用的说明") {
                Button("再看一次") { model.onboardingRequested = true }.buttonStyle(.workspaceSecondaryCompact)
            }
        }
    }
    private var settingsMaintenanceCard: some View {
        WorkspaceSettingsCard(title:"其他工作与维护") {
            DisclosureGroup {
                VStack(alignment:.leading, spacing: WorkspaceMetrics.rowGap) {
                    Button("思想关联、目标下一步与英语反馈") { go(.tool("思想与下一步")) }.buttonStyle(.workspaceQuietCompact)
                    Button("纠错后的行动影响") { go(.tool("纠错影响")) }.buttonStyle(.workspaceQuietCompact)
                    Button("表达处理与重试") { go(.tool("处理情况")) }.buttonStyle(.workspaceQuietCompact)
                    HStack(spacing:8) {
                        Button(model.organizingTopics ? "正在重新整理…" : "重新整理主题与简报") { model.queueTopicOrganization(retry:true) }
                            .buttonStyle(.workspaceQuietCompact)
                            .disabled(model.organizingTopics)
                        if model.organizingTopics { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                    }
                    Text(model.status).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).textSelection(.enabled)
                }
                .padding(.top,10)
            } label: {
                Text("展开工具与运行状态").vosFont(WorkspaceText.body).foregroundStyle(palette.text)
            }
            .padding(.horizontal,20).padding(.vertical,12)
            WorkspaceListDivider().padding(.horizontal,20)
            WorkspaceSettingsValueRow(label:"版本", value: Self.appVersionText, showsDivider:false)
        }
    }
    private static var appVersionText: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "开发版"
        let build = info?["CFBundleVersion"] as? String
        return build.map { "\(version) (\($0))" } ?? version
    }

    @ViewBuilder private var processingIssues: some View {
        let catalog=recordCatalog
        ForEach(model.assistantAssessmentIssues) { issue in
            VStack(alignment:.leading,spacing:8) {
                Text(issue.title);Text(issue.error).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                HStack(spacing:8) {
                    Button(model.assistantBusy ? "正在重新识别…" : "重新识别 AI 委托") { Task { await model.retryAssistantAssessment(issue) } }
                        .buttonStyle(.workspaceSecondaryCompact)
                        .disabled(model.assistantBusy)
                        .accessibilityLabel("重新识别 AI 委托：" + issue.title)
                    if model.assistantBusy { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                }
            }
        }
        ForEach(model.recordingFollowups.filter { $0.state == "failed" }) { receipt in
            let title=displayTitle(model.sourcePageIndex.recordsByID[receipt.sourceID]?.displayTitle ?? "资料跟进")
            VStack(alignment:.leading,spacing:8) {
                Text(title)
                HStack(spacing:8) {
                    Button(model.followupBusy ? "正在重试…" : "重试思想与下一步") { model.refreshFollowup(receipt.sourceID) }
                        .buttonStyle(.workspaceSecondaryCompact)
                        .disabled(model.followupBusy)
                        .accessibilityLabel("重试思想与下一步：" + title)
                    if model.followupBusy { ProgressView().controlSize(.mini).accessibilityHidden(true) }
                }
            }
        }
        ForEach(activeMaterials.filter { ["failed","blocked"].contains($0.jobState ?? "") }) { source in sourceRow(source,catalog:catalog) }
        ForEach(model.processingIntents.filter { [.blocked,.unknown].contains($0.state) }) { intent in
            Text("表达处理：" + workspaceStateLabel(intent.state.rawValue)).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
        }
        ReverifyControls(model:model)
    }
    @ViewBuilder private func tool(_ name:String) -> some View {
        switch name {
        case "导入录音": if let input=model.fullRecordingInput { FullRecordingView(model:model,input:input,embedded:true) { model.fullRecordingInput=nil;go(.actions) }.frame(maxWidth:.infinity,maxHeight:.infinity) }
        case "自动入口": RecordingInboxView(inbox:model.recordingInbox,model:model,embedded:true,dismiss:back)
        case "思想与下一步": RecordingFollowupView(model:model,embedded:true,dismiss:openSelectedSource)
        case "纠错影响": CorrectionImpactView(model:model,embedded:true,dismiss:openSelectedSource)
        case "静默回顾": CognitiveFeedbackView(model:model,embedded:true,dismiss:openSelectedSource).task { model.quietAssociationSourceID=nil; await model.refreshQuietFeedback() }
        case "查找历史文字": HistorySearchView(model:model,embedded:true,dismiss:openSelectedSource)
        case "英文表达反馈": EnglishPracticeView(model:model,embedded:true,dismiss:back,openCapture:{ go(.capture) })
        case "恢复资料": PackageRestoreView(dismiss:back).frame(maxWidth:.infinity,maxHeight:.infinity)
        default: WorkspaceProcessingView(model:model,inbox:model.recordingInbox,openSource:{ go(.source($0)) },openSettings:{ go(.settings) },openInbox:{ go(.tool("自动入口")) },openMonitor:{ go(.monitor) })
        }
    }
    private func sectionTitle(_ title:String) -> some View { WorkspaceSectionHeading(title) }
    private func sizeText(_ bytes:Int64) -> String { ByteCountFormatter.string(fromByteCount:bytes,countStyle:.file) }
    private enum StorageReadout {
        case scanning, unreadable, bytes(Int64)
    }
    private func storageReadout(_ field: (LibraryStorageUsage) -> Int64?) -> StorageReadout {
        guard let usage = model.storageUsage else { return .scanning }
        guard let bytes = field(usage) else { return .unreadable }
        return .bytes(bytes)
    }
    private func storageReadoutText(_ readout: StorageReadout) -> String {
        switch readout {
        case .scanning: return "" // The storage spinner row carries the scanning message.
        case .unreadable: return "无法读取"
        case .bytes(let bytes): return sizeText(bytes)
        }
    }
    private var todayReading: [TodayReadingItem] {
        let catalog=recordCatalog
        let items=readingPlans.compactMap { plan -> TodayReadingItem? in
            guard let source=catalog[plan.sourceID],!source.isArchived,!source.isTrashed else { return nil }
            if let updated=ConversationReflectionFocus.date(plan.updatedAt),Calendar.current.isDateInToday(updated) { return nil }
            return TodayReadingItem(plan:plan,source:source,chunks:ReadingChunks.split(text:source.transcript ?? "",spans:source.spans,targetSize:plan.chunkSize).count)
        }
        return Array(items.sorted { (ConversationReflectionFocus.date($0.plan.updatedAt) ?? .distantPast) > (ConversationReflectionFocus.date($1.plan.updatedAt) ?? .distantPast) }.prefix(3))
    }
    private func chunkLabel(_ item:TodayReadingItem) -> String {
        guard item.chunks > 0 else { return "第 \(item.plan.currentChunk + 1) 块" }
        return "第 \(min(item.plan.currentChunk + 1, item.chunks))/\(item.chunks) 块"
    }
    private func loadReadingPlans() async {
        guard let store=model.store else { return }
        readingPlans=(try? await store.incrementalPlans()) ?? []
    }
    private var recordCatalog: [String:SourceRecord] { model.sourcePageIndex.recordsByID }
    /// 资料库存的转写回退题目和自动题目已被截成 20/24 字加「…」；列表改用原文首句辨认，不再显示半句话。
    private func materialRowTitle(_ source:SourceRecord, expression:RecordingExpression?, leading:SourceRecord, catalog:[String:SourceRecord]) -> String {
        let combined=(expression?.sourceIDs.count ?? 0) > 1
        let stored=combined ? expression!.displayTitle(in:catalog) : source.displayTitle
        let manual=(combined ? expression?.manualTitle : source.presentation?.manualTitle)?
            .trimmingCharacters(in:.whitespacesAndNewlines) ?? ""
        if stored.hasSuffix("…"), manual.isEmpty, let opening=materialOpeningText(leading.transcript) {
            // 原文首句可能很长：作为行题最多取 48 个字，避免单行被撑成多屏。
            let capped = opening.count > 48 ? String(opening.prefix(48)) : opening
            return fittedDisplayTitle(capped)
        }
        return fittedDisplayTitle(stored)
    }
    /// 这篇材料所属表达若已有笔记，行的标题用笔记标题。
    private func materialNoteTitle(for source: SourceRecord, expression: RecordingExpression?) -> String? {
        let memberIDs = expression.map { expression in
            expression.sourceIDs + (expression.externalVersions ?? [:]).keys.sorted()
                .filter { !expression.sourceIDs.contains($0) }
        } ?? [source.id]
        guard let stored = model.materialNoteRows[VoiceOSStore.materialNoteExpressionKey(memberIDs)] else { return nil }
        return MaterialNoteHomeText.title(stored.note).map(fittedDisplayTitle)
    }
    private func materialOpeningText(_ transcript:String?) -> String? {
        guard let transcript else { return nil }
        let line=transcript.split(whereSeparator:\.isNewline)
            .first { !$0.trimmingCharacters(in:.whitespaces).isEmpty }?
            .trimmingCharacters(in:.whitespaces)
        guard let line, !line.isEmpty else { return nil }
        guard let end=line.firstIndex(where:{ "。！？!?；;".contains($0) }) else { return line }
        return String(line[...end])
    }
    private func sourceRow(_ source:SourceRecord,catalog:[String:SourceRecord],trailingGutter:CGFloat = 0,reason:String? = nil) -> some View {
        let expression=model.sourcePageIndex.expression(for:source.id)
        let combined=(expression?.sourceIDs.count ?? 0) > 1
        let first=combined ? expression!.sourceIDs.first.flatMap { catalog[$0] } ?? source : source
        let origin=source.origin == "ai" ? "AI 交付" : source.origin == "user" ? "我的表达" : "外部资料"
        let reading = materialReadingStatus(source.id)
        let groupNote=reason ?? (model.sourcePageIndex.expressionIssue(for: source.id) != nil ? "分组待重新判断" : nil)
        let localOnlyNote=source.localOnly ? " · 仅本地" : ""
        let metadata=origin + localOnlyNote + (groupNote.map { " · " + $0 } ?? "")
        let sourceNote=(source.origin == "user" ? "" : " · " + origin) + localOnlyNote
        let dateAndOrigin = first.recordingDateLabel + sourceNote
        let preview = (combined ? expression?.summary : source.contentSummary)?.trimmingCharacters(in:.whitespacesAndNewlines)
        let subtitle = page == .materials && preview?.isEmpty == false ? [preview ?? "", dateAndOrigin].joined(separator:"\n") : dateAndOrigin
        let openCount=model.sourcePageIndex.openActionCount(for:Set(expression?.sourceIDs ?? [source.id]))
        // 成品优先：有笔记的行用笔记标题（与首页、笔记页同源）；没有笔记时才
        // 退回原题或原文首句辨认——材料列表是「去查」的视角，行需要可辨识。
        let rawTitle = materialNoteTitle(for: source, expression: expression) ?? materialRowTitle(source,expression:expression,leading:first,catalog:catalog)
        let title: String
        if rawTitle.contains("**"), let inline = try? AttributedString(markdown:rawTitle, options:.init(interpretedSyntax:.inlineOnlyPreservingWhitespace)) {
            title = String(inline.characters)
        } else {
            title = rawTitle
        }
        let trailingText=openCount > 0 ? "\(openCount) 条待办" : reading?.text ?? ""
        let trailingDisplay=trailingText
        let trailingStyle:WorkspaceRow.TrailingStyle = openCount > 0 ? .badge(.accent) : reading.map { WorkspaceRow.TrailingStyle.dot($0.color) } ?? .secondary
        return WorkspaceRow(title:title,subtitle:subtitle,materialIcon: MaterialRowIconKind(source),trailing:trailingDisplay,trailingStyle:trailingStyle,statusAccessibility:trailingText,trailingGutter:trailingGutter,titleLineLimit:Int.max) { go(.source(source.id)) }
            .help(metadata)
            .contextMenu {
                Button("标为未读") { setMaterialReading(source.id,.unread) }
                Button("标为在读") { setMaterialReading(source.id,.reading) }
                Button("标为已读") { setMaterialReading(source.id,.read) }
                if let saved=source.presentation?.expression, saved.sourceIDs.count > 1 {
                    Divider()
                    Button("拆为独立录音") { splitMaterialExpression(saved.sourceIDs) }
                    Button("重新判断连续表达") { rejudgeMaterialExpressions(saved.sourceIDs) }
                        .disabled(model.fullRecordingBusy || model.understandingSource != nil)
                }
            }
    }
    private func unassignedTopicReasonSummary(_ sources:[SourceRecord],catalog:[String:SourceRecord]) -> String {
        var counts:[String:Int]=[:]
        for source in model.sourcePageIndex.groupedMaterialRows(in: sources) { counts[source.topicAssignmentReason(in:catalog),default:0] += 1 }
        return counts.sorted { $0.value > $1.value }.prefix(3).map { "\($0.value) 份 · \($0.key)" }.joined(separator:"；")
    }
    private func splitMaterialExpression(_ ids:[String]) {
        Task {
            do {
                let count=try await model.splitRecordingExpression(sourceIDs:Set(ids))
                toastMessage="已拆成 \(count) 段独立录音"
            } catch { self.error=error.localizedDescription }
        }
    }
    private func rejudgeMaterialExpressions(_ ids:[String]) {
        Task {
            do {
                let groups=try await model.rejudgeRecordingExpressions(sourceIDs:Set(ids))
                toastMessage="已重新判断连续表达 · \(groups) 组"
            } catch { self.error=error.localizedDescription }
        }
    }
    private func materialReadingStatus(_ id:String) -> (text:String,color:Color)? {
        switch readingStates[id] ?? .unread {
        case .unread: return nil
        case .reading: return ("在读",palette.accent)
        // Finished reading is the resting state; only work in progress earns a
        // mark, so the 在读 dot is not lost among dozens of 已读 dots.
        case .read: return nil
        }
    }
    private func setMaterialReading(_ id:String,_ state:SourceReadingState) {
        Task {
            if await model.setReadingState(sourceID:id,state:state) { readingStates[id]=state; readingStatesRevision &+= 1 }
            else { error=model.status }
        }
    }
    private func actionRowStatus(_ action:ActionRecord,timeEntry:ActionTimeEntry? = nil,group:ActionRowGroup,nature:ActionNature? = nil,nextStepCount:Int,reads:ActionRowReads) -> ActionRowStatus {
        var facts=ActionRowFacts()
        facts.isGoal=nature.map { $0 == .goal } ?? (action.kind != "task")
        facts.isQuestion=nature == .question
        facts.answerState=nature == .question ? (reads.latestAnalysisStateByActionID[action.id] ?? "") : ""
        facts.group=group
        facts.state=action.state
        facts.validity=action.validity
        if let entry=timeEntry,entry.source == .localSchedule,let date=entry.due {
            facts.due=ActionRowLayout.dueSummary(date,isOverdue:entry.isOverdue)
        }
        facts.sourceTitle=actionSourceTitle(action)
        facts.nextStepCount=nextStepCount
        facts.completedAt=group == .completed ? action.completedAt.map { "完成于 " + dateLabel($0) } ?? "" : ""
        facts.requiresReview=model.sourcePageIndex.requiresReview(action.id)
        facts.externalCompletion=model.workspaceExternalCompletionNote(action) != nil
        facts.withdrawn=action.intent?.followupState == "withdrawn"
        facts.localUnsynced=timeEntry?.needsLocalSyncLabel ?? false
        if action.state == "open", action.validity == "current" {
            facts.reminderLinkState=reads.reminderLinkStateByActionID[action.id]
            facts.reminderDue=reads.reminderDueByActionID[action.id]
        }
        return ActionRowLayout.status(facts)
    }
    private func actionRowToneColor(_ tone:ActionRowTone) -> Color {
        switch tone {
        case .secondary: return palette.secondaryText
        case .warning: return palette.warning
        case .success: return palette.success
        case .tertiary: return palette.tertiaryText
        }
    }
    private func typeIcon(_ tag:StatementTag?) -> String {
        switch tag {
        case .question?: return "questionmark.circle"
        case .goal?: return "target"
        case .idea?, .insight?: return "lightbulb"
        case .recordingActivity?: return "waveform"
        case .review?: return "checkmark.seal"
        case nil: return "circle"
        }
    }
    private func actionSourceTitle(_ action:ActionRecord) -> String? {
        guard let claim=model.sourcePageIndex.claim(for: action.claimID) else { return nil }
        for reference in claim.references {
            guard let source=model.sourcePageIndex.recordsByID[reference.sourceID] else { continue }
            let title=displayTitle(source.displayTitle).trimmingCharacters(in:.whitespacesAndNewlines)
            if !title.isEmpty { return title }
        }
        return nil
    }
    /// Stalled goals are a backlog, not a deadline: one quiet line carries the
    /// count with its unit and where it goes, and the first goal opens only on
    /// request. 「全部」keeps it below the backlog; 「目标」keeps it on top.
    private var stalledBanner: some View {
        let goals = model.stalledOutcomes
        return HStack(alignment: .center, spacing: 10) {
            Image(systemName: "circle.dashed").vosFont(WorkspaceText.meta.size, weight: .medium)
                .foregroundStyle(palette.secondaryText).accessibilityHidden(true)
            Text("\(goals.count) 个目标还没有下一步 · 补一条下一步就回到待办")
                .vosFont(WorkspaceText.meta, monospacedDigit: true).foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let first = goals.first {
                Button("打开第一条") { go(.task(first.id)) }
                    .buttonStyle(.workspaceQuietCompact)
                    .accessibilityLabel("打开第一个没有下一步的目标：" + first.title)
            }
        }
        .frame(minHeight: WorkspaceMetrics.rowActionMinHeight)
    }
    @ViewBuilder private func actionMenuItems(_ action:ActionRecord,focused:Bool,canChangeDay:Bool,canTransition:Bool) -> some View {
        if model.workspaceExternalCompletion(action) != nil {
            Button("确认外部已完成") { confirmExternalCompletionFromRow(action) }
                .accessibilityLabel("确认外部已完成：" + action.title)
        }
        if action.canPromoteToTask {
            Button("添加下一步") { nextActionOutcome=action }
                .accessibilityLabel("添加下一步：" + action.title)
            Button("标记达成") { completingOutcome=action }
                .accessibilityLabel("标记达成：" + action.title)
        }
        Button("改天") { openReminderSettings(action) }.disabled(!canChangeDay)
        Button("不再跟进") { dismissAction(action) }.disabled(!canTransition)
        Button(focused ? "移出专注" : "加入专注") { toggleFocus(action.id) }.disabled(!canTransition)
    }
    private func actionRow(_ action:ActionRecord,timeEntry:ActionTimeEntry? = nil,group:ActionRowGroup = .active,nature:ActionNature? = nil,nextStepCounts:[String:Int],reads:ActionRowReads) -> some View {
        let selectable=action.state == "open" && action.validity == "current"
        let actionable=selectable && !selectingActions
        let selected=selectedActionIDs.contains(action.id)
        let keyboardHighlighted=page == .actions && !selectingActions && actionKeyboardHighlightID == action.id
        let focused=focusedActionIDs.contains(action.id)
        let canChangeDay=actionable && reads.linkedReminderByActionID[action.id] != nil && !model.savingAction && !model.remindersBusy
        let canComplete = !selectingActions && action.isCurrentOpenTask
        let externalCompletion=model.workspaceExternalCompletion(action) != nil
        let layout=actionRowStatus(action,timeEntry:timeEntry,group:group,nature:nature,nextStepCount:nextStepCounts[action.id] ?? 0,reads:reads)
        let tagged=StatementTagParser.split(action.title)
        let marksSelected=selectingActions && selected
        let reminderException=layout.meta.contains("提醒待核对") || layout.meta.contains("提醒缺失") || layout.meta.contains("已逾期")
        let trailingStyle:WorkspaceRow.TrailingStyle=marksSelected ? .status(palette.accent) : (layout.status.isEmpty ? .secondary : .status(actionRowToneColor(layout.tone)))
        let icon:String=selectingActions ? (selectable ? (selected ? "checkmark.circle.fill" : "circle") : "circle") : action.state == "completed" ? "checkmark.circle" : action.state == "dismissed" ? "minus.circle" : nature == .question ? "questionmark.circle" : nature == .goal ? "target" : typeIcon(tagged.tag)
        return WorkspaceActionRowChrome(action:action,
            canTransition:actionable || externalCompletion,
            revealed:keyboardHighlighted,
            menuItems:{ actionMenuItems(action,focused:focused,canChangeDay:canChangeDay,canTransition:actionable) },
            row:{
                WorkspaceRow(title:tagged.text,subtitle:layout.meta,subtitleTone:reminderException ? palette.warning : nil,icon:icon,
                    iconTint:selectingActions && selected ? palette.accent : palette.secondaryText,
                    trailing:marksSelected ? "已选" : layout.status,
                    trailingStyle:trailingStyle,
                    statusAccessibility:layout.status,
                    trailingGutter:WorkspaceRowChrome.actionGutter,
                    completion:canComplete ? WorkspaceRow.CompletionControl(enabled:!model.savingAction,complete:{ applyActionState(action,to:.completed) }) : nil) {
                    if selectingActions {
                        guard selectable else { return }
                        if selected { selectedActionIDs.remove(action.id) } else { selectedActionIDs.insert(action.id) }
                    } else { go(.task(action.id)) }
                }
            })
            .background(keyboardHighlighted ? palette.selection : .clear)
            .contextMenu {
                actionMenuItems(action,focused:focused,canChangeDay:canChangeDay,canTransition:actionable)
            }
    }
    private func toggleFocus(_ id:String) {
        Task {
            guard let next = await model.toggleActionFocus(actionID: id) else { error = model.status; return }
            focusedActionIDs = next
            error = ""
        }
    }
    private func openReminderSettings(_ action:ActionRecord) {
        Task {
            if let snapshot = await model.loadReminderSettings(action) {
                reminderSettingsTarget=WorkspaceReminderSettingsTarget(action:action,snapshot:snapshot)
            } else { error=model.status }
        }
    }
    private func dismissAction(_ action:ActionRecord) {
        applyActionState(action,to:.dismissed)
    }
    private func confirmExternalCompletionFromRow(_ action:ActionRecord) {
        guard let candidate=model.workspaceExternalCompletion(action) else {
            error="提醒事项关联或最新回读已变化，请查看最新状态"; return
        }
        Task {
            if await model.confirmExternalCompletion(candidate) {
                error=""
                actionUndo=ActionUndoState(actionID:action.id,message:"已确认外部完成",token:UUID(),kind:.externalCompletion(expectedVersion:candidate.expectedVersion + 1))
            } else { error=model.status }
        }
    }
    private func fail(_ message:String, retry:(()->Void)? = nil) {
        error = message
        errorRetry = retry.map { (message: message, action: $0) }
    }
    private func applyActionState(_ action:ActionRecord,to state:LocalActionState,nextHighlight:String? = nil) {
        Task {
            await model.changeAction(action,state:state)
            guard model.actionRecords.first(where: { $0.id == action.id })?.state == state.rawValue else {
                if state == .completed, model.canCompleteLocally(action) {
                    localCompletionOffer = action
                    error = ""
                } else {
                    fail(model.status.isEmpty ? "状态未能更新，请稍后重试。" : model.status,
                         retry: { applyActionState(action, to: state, nextHighlight: nextHighlight) })
                }
                return
            }
            localCompletionOffer = nil
            error=""
            switch state {
            case .completed:
                let message = model.pendingReminderSync(for: action.id) != nil ? "已本地完成，连接恢复前不会同步到提醒事项" : "已完成"
                showActionUndo(action.id,message:message,resultActionID:action.id)
            case .dismissed: showActionUndo(action.id,message:"已放下")
            case .someday: showActionUndo(action.id,message:"已留到以后")
            case .open: actionUndo=nil
            }
            if let nextHighlight { actionKeyboardHighlightID=nextHighlight }
        }
    }
    private func showActionUndo(_ id:String,message:String,resultActionID:String? = nil) {
        actionUndo=ActionUndoState(actionID:id,message:message,token:UUID(),resultActionID:resultActionID)
    }
    private func completeLocally(_ action:ActionRecord) {
        Task {
            if await model.completeActionLocally(action) {
                localCompletionOffer=nil;error=""
                showActionUndo(action.id,message:"已本地完成，连接恢复前不会同步到提醒事项",resultActionID:action.id)
            } else { error=model.status }
        }
    }
    private func undoActionChange() {
        guard let undo=actionUndo else { return }
        Task {
            switch undo.kind {
            case .stateChange:
                if await model.undoActionState(actionID:undo.actionID) { actionUndo=nil;error="" }
                else { fail(model.status.isEmpty ? "未能撤销，请稍后重试。" : model.status, retry: { undoActionChange() }) }
            case .externalCompletion(let expectedVersion):
                guard let store=model.store else { error="资料库尚未打开"; return }
                do {
                    _ = try await store.revertExternalCompletion(actionID:undo.actionID,expectedVersion:expectedVersion,
                                                                 commandID:"workspace-undo-external:" + undo.actionID + ":" + String(expectedVersion))
                    await model.refresh()
                    actionUndo=nil;error=""
                } catch {
                    self.error=error.localizedDescription
                    await model.refresh()
                }
            }
        }
    }
    private var planRemainingSlots: Int { max(0,3 - focusedActions.count) }
    private var planCandidates: [ActionTimeEntry] {
        let surface=cachedActionTimeSurface() ?? ActionTimeSurface.build(actions:visibleActions,schedules:model.scheduleIntents,links:model.reminderLinks,now:Date(),calendar:.current)
        let focused=Set(focusedActions.map(\.id))
        return (surface.soon + surface.anytime).filter { !focused.contains($0.action.id) }
    }
    private func beginPlanningToday() {
        planSelection=[];planLimitHint="";showingPlanToday=true
    }
    private func togglePlanSelection(_ id:String) {
        if let index=planSelection.firstIndex(of:id) { planSelection.remove(at:index);planLimitHint="";return }
        guard planSelection.count < planRemainingSlots else {
            planLimitHint="专注最多 3 条，先移出一条再选。"
            return
        }
        planSelection.append(id);planLimitHint=""
    }
    private func confirmPlanToday() async {
        guard !planningToday, !planSelection.isEmpty else { return }
        planningToday=true
        defer { planningToday=false }
        let current=await model.focusedActionIDs()
        var failure=""
        for id in planSelection where !current.contains(id) {
            guard let next=await model.toggleActionFocus(actionID:id) else { failure=model.status;break }
            focusedActionIDs=next
        }
        focusedActionIDs=await model.focusedActionIDs()
        if failure.isEmpty { showingPlanToday=false;planSelection=[];planLimitHint="";error="" }
        else { planLimitHint=failure }
    }
    private var planTodaySheet: some View {
        let candidates=planCandidates
        return VStack(alignment:.leading,spacing:16) {
            HStack(alignment:.top,spacing:12) {
                VStack(alignment:.leading,spacing:6) {
                    Text("安排今天").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
                    Text("从即将与随时里挑选，最多 3 条进入专注。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                }
                Spacer(minLength:8)
                Button("取消") { showingPlanToday=false }.buttonStyle(.workspaceSecondary)
            }
            if !focusedActions.isEmpty {
                Text("已在专注").vosFont(WorkspaceText.meta.size, weight: .medium).foregroundStyle(palette.secondaryText).accessibilityAddTraits(.isHeader)
                ForEach(focusedActions) { action in
                    HStack(spacing:10) {
                        Image(systemName:"pin").foregroundStyle(palette.accent).frame(width:22,alignment:.leading)
                        Text(action.title).vosFont(WorkspaceText.rowTitle).lineLimit(2)
                        Spacer(minLength:8)
                        Text("已专注").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                    }.padding(.vertical,5)
                }
            }
            Text("即将与随时").vosFont(WorkspaceText.meta.size, weight: .medium).foregroundStyle(palette.secondaryText).accessibilityAddTraits(.isHeader)
            if candidates.isEmpty {
                Text("没有可安排的任务。").vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
            } else {
                ScrollView {
                    VStack(spacing:0) {
                        ForEach(candidates) { entry in
                            planCandidateRow(entry)
                            if entry.id != candidates.last?.id { WorkspaceListDivider() }
                        }
                    }
                }.frame(minHeight:160,maxHeight:.infinity)
            }
            if planRemainingSlots == 0 { WorkspaceNoticeText(message:"专注已有 3 条，先移出一条再安排。",severity:.warning) }
            else if !planLimitHint.isEmpty { WorkspaceNoticeText(message:planLimitHint,severity:.warning) }
            HStack {
                Text("已选 \(planSelection.count) 条").vosFont(WorkspaceText.caption, monospacedDigit: true).foregroundStyle(palette.secondaryText)
                Spacer()
                Button(planningToday ? "正在安排…" : "加入专注") { Task { await confirmPlanToday() } }
                    .buttonStyle(.workspacePrimary)
                    .disabled(planSelection.isEmpty || planningToday)
            }
        }.padding(WorkspaceMetrics.contentPadding).frame(minWidth:560,idealWidth:560,maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .workspaceModalSurface()
    }
    private func planCandidateRow(_ entry:ActionTimeEntry) -> some View {
        let selected=planSelection.contains(entry.action.id)
        return Button { togglePlanSelection(entry.action.id) } label: {
            HStack(alignment:.top,spacing:12) {
                Image(systemName:selected ? "checkmark.circle.fill" : "circle")
                    .vosFont(WorkspaceText.rowTitle.size).foregroundStyle(selected ? palette.accent : palette.secondaryText).padding(.top,2).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:4) {
                    Text(entry.action.title).vosFont(WorkspaceText.rowTitle).lineLimit(2).multilineTextAlignment(.leading)
                    if let due=entry.due { Text(due.summary).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
                }
                Spacer(minLength:8)
            }.padding(.vertical,9).contentShape(Rectangle())
                .accessibilityElement(children:.combine)
        }.buttonStyle(.plain).accessibilityValue(selected ? "已选" : "未选")
    }
    private var actionKeyboardOrder: [ActionRecord] {
        var rows:[ActionRecord]=[]
        var seen=Set<String>()
        func add<S:Sequence>(_ actions:S) where S.Element == ActionRecord {
            for action in actions where seen.insert(action.id).inserted { rows.append(action) }
        }
        let timeFilters = actionFilter.usesTodoList
        let surface: ActionTimeSurface? = timeFilters
            ? (cachedActionTimeSurface() ?? ActionTimeSurface.build(actions:visibleActions,schedules:model.scheduleIntents,links:model.reminderLinks,now:Date(),calendar:.current))
            : nil
        if let surface, let selected = actionDueSelection?.entries(in: surface) {
            add(selected.map(\.action))
        } else {
            // 键盘顺序与可见顺序一致：「全部」首屏先是今天，再是专注。
            if actionFilter == .all, let surface {
                add(surface.today.map(\.action))
                add(focusedActions)
            } else if timeFilters {
                add(focusedActions)
            }
            if actionFilter == .todo, let surface {
                add(surface.today.map(\.action))
                add(surface.soon.map(\.action))
                add(surface.anytime.map(\.action))
            } else if actionFilter != .assistant {
                add(visibleActions)
            }
        }
        if actionFilter == .all {
            add(model.workspacePausedTasks)
            add(model.openQuestions.prefix(3))
            add(model.openGoals.prefix(3))
        }
        return rows
    }
    private func cycledFilter<Filter: Equatable>(_ current: Filter, over filters: [Filter], forward: Bool) -> Filter {
        guard !filters.isEmpty, let index=filters.firstIndex(of: current) else { return filters.first ?? current }
        return filters[(index + (forward ? 1 : -1) + filters.count) % filters.count]
    }
    private func handleActionListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .actions, actionListFocused, !selectingActions,
              press.modifiers.isDisjoint(with: [.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow,
           press.key != .leftArrow, press.key != .rightArrow { return .ignored }
        let order=actionKeyboardOrder
        switch press.key {
        case .downArrow, .upArrow:
            guard !order.isEmpty else { return .ignored }
            let current=actionKeyboardHighlightID.flatMap { id in order.firstIndex { $0.id == id } }
            let next: Int
            if press.key == .upArrow { next=current.map { max(0,$0 - 1) } ?? order.count - 1 }
            else { next=current.map { min(order.count - 1,$0 + 1) } ?? 0 }
            actionKeyboardHighlightID=order[next].id
            return .handled
        case .leftArrow, .rightArrow:
            let next=cycledFilter(actionFilter, over: ActionFilter.allCases, forward: press.key == .rightArrow)
            guard next != actionFilter else { return .ignored }
            actionFilter=next
            return .handled
        case .return:
            guard let id=actionKeyboardHighlightID,order.contains(where: { $0.id == id }) else { return .ignored }
            go(.task(id))
            return .handled
        default:
            break
        }
        guard let id=actionKeyboardHighlightID,
              let index=order.firstIndex(where: { $0.id == id }),
              order[index].state == "open", order[index].validity == "current" else { return .ignored }
        let action=order[index]
        let nextHighlight:String?=order.indices.contains(index + 1) ? order[index + 1].id : (index > 0 ? order[index - 1].id : nil)
        switch press.characters.lowercased() {
        case "x" where action.kind == "task":
            applyActionState(action,to:.completed,nextHighlight:nextHighlight)
            return .handled
        case "z":
            applyActionState(action,to:.dismissed,nextHighlight:nextHighlight)
            return .handled
        default:
            return .ignored
        }
    }
    /// Keyboard-driven scrollTo never writes back through the ScrollPosition
/// binding, so a list re-entered after navigation restores its viewport from
/// the kept keyboard selection instead of jumping to the top.
    private func restoreKeyboardScroll(proxy: ScrollViewProxy, id: String?) {
        guard let id else { return }
        Task { @MainActor in
            await Task.yield()
            proxy.scrollTo(id, anchor: .center)
        }
    }
    private func requestActionListFocus() {
        Task {
            try? await Task.sleep(for:.milliseconds(100))
            guard page == .actions, !selectingActions, !showingPlanToday else { return }
            actionListFocused=true
        }
    }
    private func requestMaterialListFocus() {
        Task {
            try? await Task.sleep(for:.milliseconds(100))
            guard page == .materials else { return }
            materialListFocused=true
        }
    }
    private func handleMaterialListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .materials, materialListFocused,
              press.modifiers.isDisjoint(with: [.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow,
           press.key != .leftArrow, press.key != .rightArrow { return .ignored }
        let ids=readingMaterials.map(\.id)
        switch press.key {
        case .downArrow, .upArrow:
            guard materialKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .leftArrow, .rightArrow:
            let next=cycledFilter(materialFilter, over: MaterialReadingFilter.allCases, forward: press.key == .rightArrow)
            guard next != materialFilter else { return .ignored }
            materialFilter=next
            return .handled
        case .return:
            guard let id=materialKeyboardFocus.id, ids.contains(id) else { return .ignored }
            go(.source(id))
            return .handled
        default:
            return .ignored
        }
    }
    private func requestThemeListFocus() {
        Task {
            try? await Task.sleep(for:.milliseconds(100))
            guard page == .themes, topic == nil else { return }
            themeListFocused=true
        }
    }
    private func requestTopicMaterialListFocus() {
        Task {
            try? await Task.sleep(for:.milliseconds(100))
            guard page == .themes, topic != nil, topicTab == "材料" else { return }
            topicMaterialListFocused=true
        }
    }
    private func requestTopicReviewListFocus() {
        Task {
            try? await Task.sleep(for:.milliseconds(100))
            guard page == .themes, topic != nil, topicTab == "认识与问题", topicReadingMode == "回顾" else { return }
            topicReviewListFocused=true
        }
    }
    private func handleThemeListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .themes, topic == nil, themeListFocused,
              press.modifiers.isDisjoint(with:[.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let ids = domainSections(visibleTopicListings.filter { $0.level == .theme }).flatMap { $0.listings }.map(\.id)
        switch press.key {
        case .downArrow, .upArrow:
            guard themeKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .return:
            guard let id=themeKeyboardFocus.id, ids.contains(id) else { return .ignored }
            selectTopic(id)
            return .handled
        default:
            return .ignored
        }
    }
    private func handleClueListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .themes, topic == nil, clueListFocused,
              press.modifiers.isDisjoint(with:[.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let ids=visibleTopicListings.filter { $0.level == .clue }.map(\.id)
        switch press.key {
        case .downArrow, .upArrow:
            guard clueKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .return:
            guard let id=clueKeyboardFocus.id, ids.contains(id) else { return .ignored }
            selectTopic(id)
            return .handled
        default:
            return .ignored
        }
    }
    private func handleUnlinkedListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .themes, topic == nil, unlinkedListFocused,
              press.modifiers.isDisjoint(with:[.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let ids=unlinkedTopicMaterials.map(\.id)
        switch press.key {
        case .downArrow, .upArrow:
            guard unlinkedKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .return:
            guard let id=unlinkedKeyboardFocus.id, ids.contains(id) else { return .ignored }
            go(.source(id))
            return .handled
        default:
            return .ignored
        }
    }
    private func handleTopicMaterialListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .themes, topic != nil, topicTab == "材料", topicMaterialListFocused,
              press.modifiers.isDisjoint(with:[.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let ids=currentTopicReading.map { model.sourcePageIndex.groupedMaterialRows(in: $0.sources).map(\.id) } ?? []
        switch press.key {
        case .downArrow, .upArrow:
            guard topicMaterialKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .return:
            guard let id=topicMaterialKeyboardFocus.id, ids.contains(id) else { return .ignored }
            go(.source(id))
            return .handled
        default:
            return .ignored
        }
    }
    private func handleTopicReviewListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .themes, topic != nil, topicTab == "认识与问题", topicReadingMode == "回顾", topicReviewListFocused,
              press.modifiers.isDisjoint(with:[.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let ids=currentTopicReading.map { model.sourcePageIndex.groupedMaterialRows(in: reviewSources(for: $0)).map(\.id) } ?? []
        switch press.key {
        case .downArrow, .upArrow:
            guard topicReviewKeyboardFocus.step(up: press.key == .upArrow, over: ids) else { return .ignored }
            return .handled
        case .return:
            guard let id=topicReviewKeyboardFocus.id, ids.contains(id) else { return .ignored }
            go(.source(id))
            return .handled
        default:
            return .ignored
        }
    }
    /// The rows arrow keys walk: suggestions above the results, and the
    /// material list while the query is empty.
    private var searchKeyboardRows: [(id:String, open:()->Void)] {
        let term=query.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty {
            return model.sourcePageIndex.groupedMaterialRows(in: model.records.filter { !$0.isTrashed }).map { source in
                (id: "material:" + source.id, open: { go(.source(source.id)) })
            }
        }
        var rows:[(id:String, open:()->Void)] = []
        if term.count >= 2 {
            rows = searchSuggestions.map { suggestion in
                (id: suggestion.id, open: { rememberSearch(term); suggestion.open() })
            }
        }
        rows.append(contentsOf: searchSections.flatMap(\.rows).map { row in (id: row.id, open: { row.open() }) })
        return rows
    }
    private func handleSearchListKey(_ press:KeyPress) -> KeyPress.Result {
        guard page == .search, searchListFocused,
              press.modifiers.isDisjoint(with: [.command,.option,.control]) else { return .ignored }
        if press.phase == .repeat, press.key != .upArrow, press.key != .downArrow { return .ignored }
        let rows=searchKeyboardRows
        switch press.key {
        case .downArrow, .upArrow:
            guard searchKeyboardFocus.step(up: press.key == .upArrow, over: rows.map { $0.id }) else { return .ignored }
            return .handled
        case .return:
            guard !rows.isEmpty else { return .ignored }
            openSearchSelection()
            return .handled
        default:
            return .ignored
        }
    }
    private func openSearchSelection() {
        let rows=searchKeyboardRows
        if let row=rows.first(where: { $0.id == searchKeyboardFocus.id }) { row.open(); return }
        guard !query.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        rows.first?.open()
    }
    private func installSearchArrowMonitor() {
        guard searchArrowMonitor == nil else { return }
        searchArrowMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let handled = MainActor.assumeIsolated { moveSearchSelection(with: event) }
            return handled ? nil : event
        }
    }
    private func removeSearchArrowMonitor() {
        guard let monitor = searchArrowMonitor else { return }
        NSEvent.removeMonitor(monitor)
        searchArrowMonitor = nil
    }
    private func moveSearchSelection(with event: NSEvent) -> Bool {
        guard page == .search, searchFocused, !searchListFocused,
              event.window?.isKeyWindow == true, event.window?.sheetParent == nil,
              event.specialKey == NSEvent.SpecialKey.upArrow || event.specialKey == NSEvent.SpecialKey.downArrow,
              event.modifierFlags.intersection([.command,.option,.control,.shift]).isEmpty else { return false }
        if let editor = event.window?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let ids=searchKeyboardRows.map { $0.id }
        return searchKeyboardFocus.step(up: event.specialKey == NSEvent.SpecialKey.upArrow, over: ids)
    }
    private func batchActions(for state:LocalActionState) -> [ActionRecord] {
        let ids=selectedActionIDs
        return model.actionRecords.filter { ids.contains($0.id) && $0.state == "open" && $0.validity == "current" && (state != .completed || $0.kind == "task") }
    }
    private var batchConfirmTitle: String {
        let count = pendingBatchState.map { batchActions(for: $0).count } ?? 0
        return (pendingBatchState == .dismissed ? "不再跟进 " : "标为完成 ") + "\(count) 条行动？"
    }
    private var batchConfirmMessage: String {
        "只更新仍为待办且有效的行动。问题与目标只支持不再跟进，失败的会合并成一条提示。"
    }
    private func exitActionSelection() {
        selectingActions=false;selectedActionIDs=[]
    }
    private func applyActionBatch(_ state:LocalActionState, records:[ActionRecord]? = nil) async {
        guard !batchRunning else { return }
        batchRunning=true
        defer { batchRunning=false }
        let targets = records ?? batchActions(for: state)
        var failures=0
        for record in targets {
            await model.changeAction(record,state:state)
            if model.actionRecords.first(where: { $0.id == record.id })?.state != state.rawValue { failures += 1 }
        }
        if records == nil { exitActionSelection() }
        if failures == 0 { error="";errorRetry=nil;return }
        let failed = targets.filter { record in
            model.actionRecords.first(where: { $0.id == record.id })?.state != state.rawValue
        }
        fail("有 \(failures) 条行动未能更新，请稍后重试。", retry: { Task { await applyActionBatch(state, records: failed) } })
    }
    private var actionSelectionBar: some View {
        HStack(spacing:12) {
            Text(batchRunning ? "正在更新…" : "已选 \(selectedActionIDs.count) 条").vosFont(WorkspaceText.meta.size, weight: .medium, monospacedDigit: true)
            Button("标为完成") { pendingBatchState = .completed }.buttonStyle(.workspacePrimary).disabled(batchRunning || batchActions(for: .completed).isEmpty)
            Button("不再跟进") { pendingBatchState = .dismissed }.buttonStyle(.workspaceSecondary).disabled(batchRunning || batchActions(for: .dismissed).isEmpty)
            Button("取消") { exitActionSelection() }.buttonStyle(.workspaceQuiet).disabled(batchRunning)
        }.padding(.horizontal,18).padding(.vertical,11)
            .background(palette.surface,in:Capsule())
            .overlay(Capsule().strokeBorder(palette.selection,lineWidth:1))
            .shadow(color:.black.opacity(0.18),radius:14,y:6)
            .padding(.bottom,16)
    }
    private var actionUndoBar: some View {
        HStack(spacing:12) {
            Text(actionUndo?.message ?? "").vosFont(WorkspaceText.meta.size, weight: .medium)
            if let id = actionUndo?.resultActionID,
               let action = model.actionRecords.first(where: { $0.id == id && $0.state == LocalActionState.completed.rawValue }) {
                Button("记一句结果") { resultFeedbackTarget = action }
            }
            Button("撤销") { undoActionChange() }
        }.padding(.horizontal,16).padding(.vertical,10)
            .background(palette.surface,in:Capsule())
            .overlay { Capsule().strokeBorder(palette.border,lineWidth:1) }
            .shadow(color:.black.opacity(0.18),radius:14,y:6)
            .padding(.bottom,16)
    }
    private var pendingReminderSyncSheet: some View {
        VStack(alignment:.leading,spacing:16) {
            Text("本地完成待同步").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
            Text("这些变更只保存在 VoiceOS；恢复提醒事项连接并授权后自动写入并回读。").vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
            if model.pendingReminderSyncList.isEmpty {
                Text("没有待同步的本地变更。").vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
            } else {
                ForEach(model.pendingReminderSyncList) { entry in
                    HStack(alignment:.top,spacing:10) {
                        Image(systemName:"clock.arrow.circlepath").foregroundStyle(palette.warning).accessibilityHidden(true)
                        VStack(alignment:.leading,spacing:4) {
                            Text(entry.title).vosFont(WorkspaceText.rowTitle).lineLimit(2)
                            Text(entry.desiredState == LocalActionState.completed.rawValue ? "已在 VoiceOS 完成" : "已在 VoiceOS 撤销完成").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                        }
                        Spacer(minLength:8)
                    }.padding(.vertical,8)
                    if entry.id != model.pendingReminderSyncList.last?.id { WorkspaceListDivider() }
                }
            }
            if !model.status.isEmpty { Text(model.status).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
            HStack {
                Button("关闭") { showingPendingReminderSyncs=false }.buttonStyle(.workspaceSecondary).keyboardShortcut(.cancelAction)
                Spacer()
                Button("现在核对") { Task { await model.retryPendingReminderSyncs() } }
                    .buttonStyle(.workspacePrimary)
                    .disabled(model.remindersBusy || model.pendingReminderSyncs.isEmpty)
            }
        }.padding(WorkspaceMetrics.contentPadding).frame(minWidth:520)
            .workspaceModalSurface()
    }
    private func dateLabel(_ text:String) -> String { ConversationReflectionFocus.date(text)?.formatted(date:.abbreviated,time:.omitted) ?? text }
    private var navigationEntry: WorkspaceNavigationEntry { .init(page:page,topicID:topicID,topicTab:topicTab,topicReadingMode:topicReadingMode) }
    private func go(_ next:WorkspacePage) {
        if page != next { path.append(navigationEntry);page=next }
        error=""
        if case .source(let id)=next { markSourceOpened(id) }
    }
    private func markSourceOpened(_ id:String) {
        Task {
            let states=await model.readingStates()
            let current=states[id] ?? .unread
            readingStates[id]=current
            readingStatesRevision &+= 1
            guard current == .unread else { return }
            if await model.setReadingState(sourceID:id,state:.reading) { readingStates[id] = .reading; readingStatesRevision &+= 1 }
            else { error=model.status }
        }
    }
    private func back() {
        if let entry=path.popLast() {
            topicID=entry.topicID;topicTab=entry.topicTab;topicReadingMode=entry.topicReadingMode;page=entry.page
        } else { page = .notes }
        topicFocus=nil;error=""
    }
    private func sourceRail(selectedID:String) -> some View {
        let rows = model.sourcePageIndex.materialRailRows(in: activeMaterials)
        return VStack(alignment:.leading,spacing:0) {
            HStack(spacing:8) {
                Text("材料").vosFont(WorkspaceText.meta.size, weight:.semibold).foregroundStyle(palette.secondaryText)
                Text(String(rows.count)).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
                Spacer(minLength:0)
                WorkspaceIconButton(systemImage:"chevron.left",label:"收起材料列表") { sourceRailVisible=false }
                    .accessibilityIdentifier("sourceRail.toggle")
            }.padding(.horizontal,10).padding(.top,12).padding(.bottom,6)
            ScrollView {
                LazyVStack(alignment:.leading,spacing:2) {
                    ForEach(rows) { source in
                        SourceRailRow(title: fittedDisplayTitle(source.displayTitle), subtitle: source.recordingDateLabel,
                                      icon: MaterialRowIconKind(source), isSelected: source.id == selectedID) {
                            selectSource(source.id)
                        }
                        .accessibilityIdentifier("sourceRail.item." + source.id)
                    }
                }.padding(.horizontal,8).padding(.bottom,12)
            }
        }.frame(width: 248 * vosLayoutScale(textScale)).background(palette.sidebar)
    }
    private var collapsedSourceRail: some View {
        VStack(spacing:0) {
            WorkspaceIconButton(systemImage:"chevron.right",label:"展开材料列表") { sourceRailVisible=true }
                .accessibilityIdentifier("sourceRail.toggle")
                .padding(.top,12)
            Spacer(minLength:0)
        }.frame(width:28).background(palette.sidebar)
    }
    // A material switch replaces the page under the same back stack, so 返回 still lands where the first material was opened from.
    private func selectSource(_ id:String) {
        guard case .source(let current)=page else { go(.source(id)); return }
        guard current != id else { return }
        page = .source(id)
        error=""
        markSourceOpened(id)
    }
    private func selectTopic(_ id:String) {
        if page == .themes { path.append(navigationEntry) }
        go(.themes);topicID=id;topicTab="概览";topicReadingMode="卡片";topicFocus=nil;creatingTopic=false;newTopicTitle="";editingTopicID=nil
    }
    private func saveTopic() async {
        guard !savingTopic else { return }
        savingTopic = true
        defer { savingTopic = false }
        do {
            if let editingTopicID, creatingTopic, !newTopicTitle.isEmpty { try await model.renameReflectionQuestion(editingTopicID,title:newTopicTitle,allowCloud:true) }
            else { let created=try await model.createReflectionQuestion(newTopicTitle,allowCloud:true);topicID=created.id }
            creatingTopic=false;newTopicTitle="";self.editingTopicID=nil;model.queueTopicOrganization()
        } catch { self.error=error.localizedDescription }
    }
    private var mergeTopicSheetPresented: Binding<Bool> {
        Binding(get: { mergingTopicID != nil }, set: { if !$0 { mergingTopicID=nil;mergeTargetID="" } })
    }
    private func beginMergingTopic(_ topic: ReflectionQuestion) {
        mergeTargetID = ""
        mergingTopicID = topic.id
    }
    private func promoteTopic(_ topic: ReflectionQuestion) async {
        do {
            try await model.promoteTopic(topic.id)
            error = ""
            toastMessage = "已升为主题「\(topic.title)」"
        } catch { fail(error.localizedDescription) }
    }
    private func mergeTopic(_ source: ReflectionQuestion, into target: ReflectionQuestion) async {
        guard !mergingTopic else { return }
        mergingTopic = true
        defer { mergingTopic = false }
        do {
            try await model.mergeTopic(source.id, into: target.id)
            mergingTopicID = nil; mergeTargetID = ""
            topicID = nil; topicFocus = nil
            error = ""
            toastMessage = "已把「\(source.title)」并入「\(target.title)」"
        } catch {
            mergingTopicID = nil; mergeTargetID = ""
            fail(error.localizedDescription)
        }
    }
    private var mergeTopicSheet: some View {
        let source = mergingTopicID.flatMap { id in model.workspaceTopics.first { $0.id == id } }
        let catalog = recordCatalog
        var options: [TopicMergeOption] = []
        for candidate in model.workspaceTopics where candidate.id != source?.id {
            options.append(TopicMergeOption(topic: candidate, materialCount: topicListing(candidate, catalog: catalog).materialCount))
        }
        options.sort { left, right in
            if left.materialCount == right.materialCount {
                return left.topic.title.localizedStandardCompare(right.topic.title) == .orderedAscending
            }
            return left.materialCount > right.materialCount
        }
        let selected = options.first { $0.topic.id == mergeTargetID }?.topic
        return VStack(alignment:.leading,spacing:16) {
            if let source {
                Text("合并主题").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
                if options.isEmpty { Text("还没有其他主题可合并。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
                ForEach(options) { option in
                    Button { mergeTargetID = option.topic.id } label: {
                        HStack(spacing:10) {
                            VStack(alignment:.leading,spacing:2) {
                                Text(option.topic.title).vosFont(WorkspaceText.body).foregroundStyle(palette.text)
                                Text("\(option.materialCount) 份材料").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                            }
                            Spacer(minLength:8)
                            if mergeTargetID == option.topic.id { Image(systemName:"checkmark.circle.fill").foregroundStyle(palette.accent) }
                        }.contentShape(Rectangle()).padding(10)
                            .background(mergeTargetID == option.topic.id ? palette.selection : Color.clear, in: RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain)
                }
                if let selected {
                    Text("会把「\(source.title)」的材料并入「\(selected.title)」并删除「\(source.title)」。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                }
                HStack {
                    Button("取消") { mergingTopicID=nil;mergeTargetID="" }.buttonStyle(.workspaceSecondary).keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("确认合并") { if let selected { Task { await mergeTopic(source, into: selected) } } }
                        .buttonStyle(.workspacePrimary).disabled(selected == nil || mergingTopic)
                }
            }
        }.padding(WorkspaceMetrics.contentPadding).frame(width:460)
            .workspaceModalSurface()
    }
    private var trimmedNewViewName: String { newViewName.trimmingCharacters(in:.whitespacesAndNewlines) }
    private var canSaveView: Bool {
        !trimmedNewViewName.isEmpty && trimmedNewViewName.count <= ControlCenter.savedViewNameLimit
            && savedViews.count < ControlCenter.savedViewsLimit
            && !savedViews.contains { $0.name == trimmedNewViewName }
    }
    private func beginSavingView(_ page:SavedViewPage,filter:String) {
        saveViewPage=page;saveViewFilter=filter;newViewName="";showingSaveView=true
    }
    private func saveView() async {
        guard canSaveView, !savingView else { return }
        savingView=true
        defer { savingView=false }
        if let views=await model.saveWorkspaceView(name:trimmedNewViewName,page:saveViewPage,filter:saveViewFilter) {
            savedViews=views;showingSaveView=false;error="";toastMessage="已保存视图「\(trimmedNewViewName)」"
        } else { fail("视图未能保存，请稍后重试。", retry: { Task { await saveView() } }) }
    }
    private func deleteSavedView(_ view:SavedWorkspaceView) {
        Task {
            if let views=await model.deleteWorkspaceView(id:view.id) { savedViews=views;error="";toastMessage="已删除视图「\(view.name)」" }
            else { fail("视图未能删除，请稍后重试。", retry: { deleteSavedView(view) }) }
        }
    }
    private func openSavedView(_ view:SavedWorkspaceView) {
        path=[]
        switch view.page {
        case .materials:
            guard let filter = MaterialReadingFilter(rawValue: view.filter) else { return }
            materialFilter = filter
            page = .materials
        case .actions:
            guard let filter = ActionFilter(rawValue: view.filter) else { return }
            actionFilter = filter
            page = .actions
        }
        error=""
    }
    private func consumePendingNavigation() {
        if let route = model.pendingWorkspaceRoute {
            model.pendingWorkspaceRoute = nil
            switch route {
            case .actions: go(.actions)
            case .search: if page == .search { searchFocused = true } else { go(.search) }
            case .settings: go(.settings)
            case .discussion: Task { await toggleDiscussion() }
            case .weeklyReview: showingWeeklyReview = true
            }
        }
        if let id = model.pendingWorkspaceTaskID {
            model.pendingWorkspaceTaskID = nil
            go(.task(id))
        }
        // 通知在窗口关闭时写入的请求早于本视图挂载，onChange 收不到，这里补消费。
        if let id = model.pendingWorkspaceSourceID {
            model.pendingWorkspaceSourceID = nil
            go(.source(id))
        }
    }
    private func routeExternalURL(_ url:URL) {
        if CaptureLink.isCapture(url) { Task { await model.acceptCaptureURL(url) } }
        else if url.scheme?.lowercased() == "voiceos", let host=url.host?.lowercased(), ["action","source","topic"].contains(host) {
            if host == "action" {
                do {
                    if let command = try ExternalActionCommand.parse(url) {
                        switch command {
                        case let .feedback(actionID, text, kind, commandID):
                            submitExternalFeedback(actionID: actionID, text: text, kind: kind, commandID: commandID)
                        case let .complete(actionID):
                            completeExternalAction(actionID)
                        }
                        return
                    }
                } catch let failure { error = failure.localizedDescription; return }
            }
            let id=url.lastPathComponent
            guard !id.isEmpty else { error="链接缺少条目身份"; return }
            if host == "topic" {
                guard model.workspaceTopics.contains(where: { $0.id == id }) else { error="这个主题已不在当前资料库"; return }
                selectTopic(id)
            } else if host == "action" {
                guard model.actionRecords.contains(where: { $0.id == id }) else { error="这条行动已不在当前资料库"; return }
                go(.task(id))
            } else {
                guard model.records.contains(where: { $0.id == id }) else { error="这份材料已不在当前资料库"; return }
                go(.source(id))
            }
        }
        else { openReminder(url) }
    }
    private func openReminder(_ url:URL) { Task { if await model.focusReminder(url) { if let id=model.focusedTaskID { go(.task(id)) } else { go(.actions) } } else { error = model.status.isEmpty ? "这条提醒无法定位到当前资料库" : model.status } } }
    private func submitExternalFeedback(actionID:String,text:String,kind:ActionFeedbackKind,commandID:String) {
        guard let action=model.actionRecords.first(where: { $0.id == actionID }) else {
            error="这条行动已不在当前资料库，反馈未写入"; return
        }
        Task {
            if await model.saveFeedback(action,kind:kind,text:text,commandID:commandID) {
                error="";toastMessage="结果已关联到「\(action.title)」"
            } else {
                error=model.status.isEmpty ? "反馈未能写入，请稍后重试。" : model.status
            }
        }
    }
    private func completeExternalAction(_ actionID:String) {
        guard let action=model.actionRecords.first(where: { $0.id == actionID }) else {
            error="这条行动已不在当前资料库，完成未写入"; return
        }
        guard action.isCurrentOpenTask else {
            error="这条行动当前不能标记完成"; return
        }
        applyActionState(action,to:.completed)
    }
    private func chooseLibrary() {
        let panel=NSOpenPanel();panel.title="打开已有 VoiceOS 资料库";panel.canChooseDirectories=true;panel.canChooseFiles=false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            guard FileManager.default.fileExists(atPath: LibraryLayout.database(in: url).path) else {
                error = "所选目录不是 VoiceOS 资料库"
                return
            }
            openWindow(id: "restored-library", value: url.path)
        }
    }
    private var isNotePage: Bool {
        if case .note = page { return true }
        return false
    }
    @ViewBuilder private var noteDiscussionPanel: some View {
        if discussionIsPresented && discussionContext == discussionKey {
            WorkspaceDiscussionView(model: model, draft: $discussionDraft,
                close: { noteSidebar = nil }, openSource: { go(.source($0)) }, embedded: true,
                noteExpressionKey: currentNoteExpressionKey,
                openSavedDiscussion: { id in Task { await openSavedDiscussion(id) } })
        } else if noteDiscussionLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label("开始讨论", systemImage: "bubble.left.and.bubble.right")
            } actions: {
                Button("开始讨论") { Task { await toggleDiscussion(force: true) } }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    private var currentNoteExpressionKey: String? {
        guard case .note(let id) = page else { return nil }
        return VoiceOSStore.materialNoteExpressionKey(model.materialNoteMemberIDs(sourceID: id))
    }
    private var displayedNoteRevisionID: String? {
        currentNoteExpressionKey.flatMap { model.materialNoteRows[$0]?.id }
    }
    private var discussionKey: String {
        if page == .themes { return "topic:" + (topicID ?? "all") }
        if isNotePage { return "\(page):\(displayedNoteRevisionID ?? "")" }
        return String(describing: page)
    }
    private func openSelectedSource() { if let id=model.selected { go(.source(id)) } else { back() } }
    private func presentDiscussion(for key: String, prompt: String = "") {
        guard key == discussionKey, let id = model.discussionSession?.id else { return }
        if let previous = discussionDraftSessionID { discussionDrafts[previous] = discussionDraft }
        discussionDraftSessionID = id
        discussionContext = key
        let savedDraft = discussionDrafts[id] ?? ""
        discussionDraft = prompt.isEmpty || savedDraft == prompt ? savedDraft : savedDraft.isEmpty ? prompt : savedDraft + "\n\n" + prompt
        showingDiscussion = true
        if isNotePage { noteSidebar = .discussion }
    }
    private func openSavedDiscussion(_ id: String) async {
        let key = discussionKey
        guard await model.openDiscussion(id) else { if key == discussionKey { error = model.discussionStatus }; return }
        presentDiscussion(for: key)
    }
    private func discussClaim(_ claim:CandidateClaim) {
        let key = discussionKey
        Task { if await model.beginThoughtDiscussion(claim) { presentDiscussion(for: key) } }
    }
    private func openReflection(_ focus:ConversationReflectionFocus,prompt:String) async -> Bool {
        let key = discussionKey
        guard await model.beginReflectionDiscussion(focus) else { if key == discussionKey { error=model.status };return false }
        guard key == discussionKey else { return false }
        presentDiscussion(for:key,prompt:prompt);return true
    }
    private var discussionEntry: DiscussionEntryToken? {
        switch page {
        case .materials: materialKeyboardFocus.id.map { DiscussionEntryToken(kind: .material, id: $0) }
        case .actions: actionKeyboardHighlightID.map { DiscussionEntryToken(kind: .action, id: $0) }
        case .search: searchKeyboardFocus.id.flatMap { DiscussionEntryToken(raw: $0) }
        default: nil
        }
    }
    private var discussionEntryAvailable: Bool {
        switch page {
        case .note, .source, .task, .delivery: true
        case .themes: topic != nil
        case .materials: discussionEntry != nil
        case .actions: !selectingActions && discussionEntry != nil
        case .search: discussionEntry != nil
        default: false
        }
    }
    private var discussionEntryHint: String {
        switch page {
        case .themes: topic == nil ? "先在主题列表中选择一个主题，再开始讨论" : "讨论"
        case .materials: discussionEntry == nil ? "先选中一条材料，再开始讨论" : "讨论"
        case .actions: selectingActions ? "批量选择中不能开始讨论；先结束选择" : (discussionEntry == nil ? "先选中一条行动，再开始讨论" : "讨论")
        case .search: discussionEntry == nil ? "先选中一条搜索结果，再开始讨论" : "讨论"
        case .note, .source, .task, .delivery: "讨论"
        default: "这个页面没有可讨论的选中项；请从材料、行动或搜索结果进入"
        }
    }
    private func toggleDiscussion(force:Bool=false,prompt:String="") async {
        let key = discussionKey
        if !force && (isNotePage ? noteSidebar != nil : discussionIsPresented) {
            if isNotePage { noteSidebar = nil } else { showingDiscussion = false }
            return
        }
        guard discussionEntryAvailable else { error=discussionEntryHint;return }
        if discussionContext == discussionKey, discussionDraftSessionID == model.discussionSession?.id, model.discussionSession?.validity == "current", model.discussionSession?.state == "active" {
            if !prompt.isEmpty && prompt != discussionDraft { discussionDraft = discussionDraft.isEmpty ? prompt : discussionDraft + "\n\n" + prompt }
            showingDiscussion=true
            if isNotePage { noteSidebar = .discussion }
            return
        }
        let opened:Bool
        switch page {
        case .note(let id):
            guard !noteDiscussionLoading else { return }
            noteDiscussionLoading = true
            defer { noteDiscussionLoading = false }
            if let source = model.sourcePageIndex.recordsByID[id],
               let result = await model.materialNoteForDisplay(sourceID: id), result.isCurrent,
               key == discussionKey {
                opened = await model.beginDiscussion(source, note: result.note)
            } else {
                opened = false
                if key == discussionKey { error = "笔记尚未生成或需要更新" }
            }
        case .source(let id): opened = if let source=model.sourcePageIndex.recordsByID[id] { await model.beginDiscussion(source) } else { false }
        case .task(let id): opened = if let action=model.sourcePageIndex.allAction(for: id) { await model.beginActionDiscussion(action) } else { false }
        case .delivery(let id): opened = if let execution=model.assistantExecutions.first(where: { $0.id == id }) { await model.beginAssistantDiscussion(execution) } else { false }
        case .themes:
            guard let topic else { error="请先选择一个主题，再开始讨论。"; return }
            do {
                let focus=try await model.loadTopicReflection(topic.id)
                guard key == discussionKey else { return }
                topicFocus=focus;opened=await model.beginReflectionDiscussion(focus)
            } catch { if key == discussionKey { self.error=error.localizedDescription };return }
        case .materials:
            guard let entry=discussionEntry, let record=model.sourcePageIndex.recordsByID[entry.id] else { error="先选中一条材料，再开始讨论。"; return }
            opened = await model.beginDiscussion(record)
        case .actions:
            guard let entry=discussionEntry, let action=model.sourcePageIndex.allAction(for: entry.id) else { error="先选中一条行动，再开始讨论。"; return }
            opened = await model.beginActionDiscussion(action)
        case .search:
            guard let entry=discussionEntry else { error="先选中一条搜索结果，再开始讨论。"; return }
            switch entry.kind {
            case .material:
                guard let record=model.sourcePageIndex.recordsByID[entry.id] else { error="这份材料已不在当前资料库。"; return }
                opened = await model.beginDiscussion(record)
            case .action:
                guard let action=model.sourcePageIndex.allAction(for: entry.id) else { error="这条行动已不在当前资料库。"; return }
                opened = await model.beginActionDiscussion(action)
            case .claim:
                guard let claim=model.sourcePageIndex.claim(for: entry.id) else { error="这条观点已不在当前资料库。"; return }
                discussClaim(claim)
                return
            case .topic:
                guard model.workspaceTopics.contains(where: { $0.id == entry.id }) else { error="这个主题已不在当前资料库。"; return }
                selectTopic(entry.id)
                await toggleDiscussion(force:true,prompt:prompt)
                return
            }
        default:
            error="这个页面没有可讨论的选中项；全时段回顾请从主题的回顾页进入。"
            return
        }
        if opened {
            let previousTab = noteSidebar
            presentDiscussion(for:key,prompt:prompt)
            if key == discussionKey && isNotePage && force && prompt.isEmpty && previousTab != .discussion { noteSidebar = previousTab }
        }
        else if key == discussionKey { error=model.status }
    }
}

private struct TopicPreviewCard: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let topic: ReflectionQuestion
    let preview: TopicCardPreview?
    let materialCount: Int
    let sectionCount: Int?
    let latestLabel: String?
    var highlighted = false
    let open: () -> Void

    var body: some View {
        Button(action:open) {
            VStack(alignment:.leading,spacing:10) {
                HStack(alignment:.firstTextBaseline,spacing:8) {
                    Text(topic.title).vosFont(WorkspaceText.rowTitle)
                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:4)
                    // States ride the title line as small marks; a banner inside a
                    // list card outweighed the topic it annotated.
                    if topic.organizationStale == true { WorkspaceBadge(text:"待重新整理",tone:.accent).help("材料已更新，待重新整理") }
                    if topic.organization?.bodyPending == true { WorkspaceBadge(text:"正文整理中") }
                }
                if let preview { previewBody(preview) }
                Text(metaLine).vosFont(WorkspaceText.meta,monospacedDigit:true)
                    .foregroundStyle(palette.tertiaryText)
            }.frame(maxWidth:.infinity,alignment:.topLeading)
                .padding(.horizontal, 16).padding(.vertical, WorkspaceMetrics.rowPadding)
                .background(highlighted ? palette.selection : hovered ? palette.hover : palette.surface,in:RoundedRectangle(cornerRadius:WorkspaceMetrics.sectionRadius))
                .overlay { RoundedRectangle(cornerRadius:WorkspaceMetrics.sectionRadius).strokeBorder(highlighted ? palette.focusRing : palette.border,lineWidth:1) }
                .contentShape(RoundedRectangle(cornerRadius:WorkspaceMetrics.sectionRadius))
        }.buttonStyle(.plain).onHover { hovered=$0 }
            .accessibilityElement(children:.combine)
            .accessibilityAddTraits(highlighted ? .isSelected : [])
            .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
            .animation(reduceMotion ? nil : WorkspaceMotion.selection, value: highlighted)
    }

    @ViewBuilder private func previewBody(_ preview:TopicCardPreview) -> some View {
        switch preview {
        case .question(let text):
            HStack(alignment:.top,spacing:8) {
                Image(systemName:"questionmark.bubble").vosFont(WorkspaceText.meta.size,weight:.medium)
                    .foregroundStyle(palette.action).accessibilityHidden(true).padding(.top,2)
                Text(text).vosFont(WorkspaceText.body).lineSpacing(4).foregroundStyle(palette.text)
                    .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
            }
        case .excerpt(let text,let sourceLabel):
            VStack(alignment:.leading,spacing:6) {
                Text("“" + text + "”").vosFont(WorkspaceText.body).lineSpacing(4)
                    .foregroundStyle(palette.secondaryText).multilineTextAlignment(.leading)
                    .fixedSize(horizontal:false,vertical:true)
                Text("原话 · " + sourceLabel).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
            }
        case .summary(let text):
            Text(text).vosFont(WorkspaceText.body).lineSpacing(4)
                .foregroundStyle(palette.secondaryText).multilineTextAlignment(.leading)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    private var metaLine: String {
        var parts=["\(materialCount) 份材料"]
        if let sectionCount { parts.append("\(sectionCount) 个小主题") }
        if let latestLabel { parts.append("最近 " + latestLabel) }
        return parts.joined(separator:" · ")
    }
}

private struct WorkspaceTopicEntry: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var model:ControlCenter
    let topic:ReflectionQuestion
    let sourceIDs:[String]
    @State private var kind=ReflectionQuestionEntryKind.observation
    @State private var text=""
    @State private var saving=false
    @State private var error=""
    var body:some View {
        DisclosureGroup("留下认识、实践或结果") {
            VStack(alignment:.leading,spacing:13) {
                Picker("记录类型",selection:$kind) { ForEach(ReflectionQuestionEntryKind.allCases,id:\.self) { Text($0.label).tag($0) } }.pickerStyle(.menu)
                TextEditor(text:$text).frame(minHeight:100).workspaceEditorSurface()
                Button("保存并接回主题") { saving=true;Task { do { try await model.saveReflectionQuestionEntry(questionID:topic.id,kind:kind,text:text,sourceIDs:sourceIDs,allowCloud:true);text="";error="" } catch { self.error=error.localizedDescription };saving=false } }.disabled(saving || text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                if !error.isEmpty { Text(error).vosFont(WorkspaceText.meta).foregroundStyle(palette.danger) }
            }.padding(.top,12)
        }
    }
}

private typealias WorkspaceKeySelection = WorkspaceKeyboardSelection

private struct ActionUndoState: Equatable {
    enum Kind: Equatable {
        case stateChange
        case externalCompletion(expectedVersion: Int)
    }
    let actionID: String
    let message: String
    let token: UUID
    var kind: Kind = .stateChange
    var resultActionID: String? = nil
}

private struct WorkspaceSearchSuggestion: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let icon: String
    var materialIcon: MaterialRowIconKind? = nil
    let open: () -> Void
}

private struct RecentSearchChip: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let term: String
    let open: () -> Void
    let remove: () -> Void
    @State private var hovered = false
    @FocusState private var removeFocused: Bool
    var body: some View {
        HStack(spacing:4) {
            Button(action:open) {
                Text(term).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineLimit(1)
                    .frame(maxHeight:.infinity)
            }.buttonStyle(.plain)
                .help("搜索「" + term + "」").accessibilityLabel("搜索「" + term + "」")
            Button(action:remove) {
                Image(systemName:"xmark").vosFont(WorkspaceText.caption.size, weight: .semibold)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width:WorkspaceMetrics.rowActionMinHeight,height:WorkspaceMetrics.rowActionMinHeight).contentShape(Rectangle())
            }.buttonStyle(.plain)
                .focused($removeFocused)
                .help("删除这条最近搜索").accessibilityLabel("删除最近搜索：" + term)
                .opacity(hovered || removeFocused ? 1 : 0).allowsHitTesting(hovered || removeFocused)
        }
        .padding(.horizontal,10).frame(height:WorkspaceMetrics.fieldHeight)
        .background(palette.surface,in:Capsule())
        .overlay { Capsule().strokeBorder(palette.border,lineWidth:1) }
        .onHover { hovered=$0 }
        .contextMenu { Button("删除这条最近搜索",role:.destructive,action:remove) }
        .animation(reduceMotion ? nil : WorkspaceMotion.hover,value:hovered || removeFocused)
    }
}

private struct WorkspaceSearchRow: Identifiable {
    let id: String
    let title: AttributedString
    let subtitle: AttributedString
    let icon: String
    var materialIcon: MaterialRowIconKind? = nil
    let open: () -> Void
}

private struct WorkspaceSearchSection: Identifiable {
    let id: String
    let title: String
    let icon: String
    let count: Int
    let rows: [WorkspaceSearchRow]
    let kind: SearchHit.Kind
    let hasMore: Bool
}

private struct SearchResultRow: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovered = false
    let title: AttributedString
    let subtitle: AttributedString
    let icon: String
    var materialIcon: MaterialRowIconKind? = nil
    let open: () -> Void
    private var titleText: String { String(title.characters) }
    private var subtitleText: String { String(subtitle.characters) }
    var body: some View {
        Button(action: open) {
            HStack(alignment:.top,spacing:14) {
                if let materialIcon {
                    MaterialRowIcon(kind: materialIcon)
                } else {
                    Image(systemName:icon).vosFont(WorkspaceText.rowTitle.size).foregroundStyle(palette.accent)
                        .frame(width:30,height:30).background(palette.selection.opacity(0.6),in:RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
                        .accessibilityHidden(true)
                }
                VStack(alignment:.leading,spacing:3) {
                    Text(title).vosFont(WorkspaceText.rowTitle).lineSpacing(3).lineLimit(3).fixedSize(horizontal:false,vertical:true).textSelection(.enabled).help(titleText)
                    if !subtitle.characters.isEmpty {
                        Text(subtitle).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).lineSpacing(3).lineLimit(2).fixedSize(horizontal:false,vertical:true).textSelection(.enabled).help(subtitleText)
                    }
                }
                Spacer(minLength:8)
            }.padding(.vertical,10).padding(.horizontal,10)
                .contentShape(RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                .background(hovered ? palette.selection.opacity(0.5) : .clear,in:RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius))
                .accessibilityElement(children:.combine)
        }.buttonStyle(.plain).onHover { hovered=$0 }
            .accessibilityLabel(subtitleText.isEmpty ? titleText : titleText + " · " + subtitleText)
            .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
    }
}

private struct MaterialCard: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    let highlighted: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius)
        content
            .background(highlighted ? palette.selection : palette.surface,in:shape)
            .overlay { shape.strokeBorder(highlighted ? palette.focusRing : palette.border,lineWidth:1) }
    }
}

private extension View {
    func materialCard(highlighted: Bool) -> some View { modifier(MaterialCard(highlighted: highlighted)) }
}

private struct WorkspaceSelectionHighlight: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let highlighted: Bool
    let radius: CGFloat
    func body(content: Content) -> some View {
        content
            .background(highlighted ? palette.selection : .clear,in:RoundedRectangle(cornerRadius: radius))
            .workspaceFocusRing(highlighted, radius: radius)
            .animation(reduceMotion ? nil : WorkspaceMotion.selection, value: highlighted)
    }
}

private extension View {
    func workspaceSelectionHighlight(_ highlighted: Bool, radius: CGFloat = WorkspaceMetrics.panelRadius) -> some View {
        modifier(WorkspaceSelectionHighlight(highlighted: highlighted, radius: radius))
    }
}

/// A material row's compact menu stays hidden until hover or keyboard reveal.
/// A failed operation keeps it visible so the failure note and retry never
/// disappear with the pointer.
private struct MaterialMenuRow<Row: View, MenuContent: View>: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var revealed: Bool = false
    @ViewBuilder let menu: () -> MenuContent
    @ViewBuilder let row: () -> Row
    @State private var hovered = false
    @State private var menuContentNeedsAttention = false

    private var menuVisible: Bool { hovered || revealed || menuContentNeedsAttention }

    var body: some View {
        row()
            .overlay(alignment:.trailing) {
                menu()
                    .vosFont(WorkspaceText.meta)
                    .padding(.horizontal,8).padding(.vertical,4)
                    .background(palette.surface,in:Capsule())
                    .overlay { Capsule().strokeBorder(palette.border,lineWidth:1) }
                    .padding(.trailing,12)
                    .opacity(menuVisible ? 1 : 0)
                    .allowsHitTesting(menuVisible)
            }
            .onPreferenceChange(MaterialRowFailurePreferenceKey.self) { menuContentNeedsAttention = $0 }
            .onHover { hovered=$0 }
            .animation(reduceMotion ? nil : WorkspaceMotion.hover,value:menuVisible)
    }
}
struct MaterialRowFailurePreferenceKey: PreferenceKey {
    static var defaultValue: Bool { false }
    static func reduce(value: inout Bool, nextValue: () -> Bool) { value = value || nextValue() }
}

private struct ActionCardList<Content: View>: View {
    @ViewBuilder let content: () -> Content

    @Environment(\.workspacePalette) private var palette

    // One surface per group, rows separated by hairlines: a run of eighteen
    // todos reads as one list instead of eighteen boxes.
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: WorkspaceMetrics.panelRadius)
        LazyVStack(alignment:.leading,spacing:0) {
            Group(subviews: content()) { rows in
                ForEach(rows) { row in
                    row
                    if row.id != rows.last?.id { WorkspaceListDivider().padding(.leading,54) }
                }
            }
        }
            .background(palette.surface, in: shape)
            .overlay { shape.strokeBorder(palette.border, lineWidth: 1) }
            .clipShape(shape)
            .padding(.top,8)
    }
}

private struct WorkspaceActionRowChrome<Row: View, MenuItems: View>: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let action: ActionRecord
    let canTransition: Bool
    var revealed: Bool = false
    @ViewBuilder let menuItems: () -> MenuItems
    @ViewBuilder let row: () -> Row
    @State private var hovered = false
    @FocusState private var menuFocused: Bool

    private var menuVisible: Bool { hovered || revealed || menuFocused }

    var body: some View {
        row()
            .overlay(alignment:.trailing) {
                if canTransition {
                    Menu {
                        menuItems()
                    } label: {
                        Image(systemName:"ellipsis").vosFont(WorkspaceText.meta.size, weight: .semibold)
                            .foregroundStyle(palette.secondaryText)
                            .frame(width: WorkspaceMetrics.rowActionMinHeight, height: WorkspaceMetrics.rowActionMinHeight)
                            .contentShape(Rectangle())
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        .focused($menuFocused)
                        .help("更多操作")
                        .accessibilityLabel("更多操作：" + action.title)
                        .padding(.horizontal,6).padding(.vertical,3)
                        .background(palette.surface,in:Capsule())
                        .overlay { Capsule().strokeBorder(palette.border,lineWidth:1) }
                        .padding(.trailing,12)
                        .opacity(menuVisible ? 1 : 0)
                        .allowsHitTesting(menuVisible)
                }
            }
            .onHover { hovered=$0 }
            .animation(reduceMotion ? nil : WorkspaceMotion.hover,value:menuVisible)
    }
}
