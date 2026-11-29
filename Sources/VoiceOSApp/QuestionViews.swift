import SwiftUI
import VoiceOSCore

extension QuestionStatus {
    var displayLabel: String {
        switch self {
        case .open: return "尚未登记解决依据"
        case .exploring: return "明确继续研究"
        case .resolved: return "已登记答案 · 未代表客观验证"
        case .closed: return "已明确停止追踪"
        }
    }
}
struct QuestionStateView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    let question: QuestionRecord
    @ObservedObject var model: ControlCenter
    @State private var changing = false
    @State private var answerHistory: QuestionRevision?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("问题第 \(question.version) 版 · \(question.status.displayLabel)").vosFont(WorkspaceText.meta)
            if question.seed.ownership == "ai_candidate" { Text("AI 提出的问题 · 不代表我的疑问").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
            if question.validity == "frozen" { Text("历史状态 · 原话、归属或答案依据已变化，暂停当前使用").vosFont(WorkspaceText.meta).foregroundStyle(palette.warning) }
            if question.canReopen { Text("答案依据已变化；可重开，旧答案仍保留在历史中。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText) }
            Button(question.canReopen ? "重新打开并保留历史…" : "登记问题状态…") { changing = true }.disabled((question.validity != "current" && !question.canReopen) || model.savingQuestion)
            if let revisions = model.questionRevisions[question.id], !revisions.isEmpty {
                DisclosureGroup("问题状态历史（\(revisions.count)）") {
                    ForEach(revisions) { revision in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("第 \(revision.input.expectedVersion + 1) 版 · \(revision.input.to.displayLabel)").vosFont(WorkspaceText.meta.size, weight: .semibold)
                            Text("用户登记：" + revision.input.reason).vosFont(WorkspaceText.meta).textSelection(.enabled)
                            if let evidence = revision.input.resolution {
                                Text("答案原话：" + evidence.quote).vosFont(WorkspaceText.body).textSelection(.enabled)
                                HStack {
                                    Button("核对当时答案版本") { answerHistory = revision }.buttonStyle(.workspaceSecondaryCompact)
                                    Button("查看答案来源当前页") { model.requestWorkspaceSource(evidence.reference.sourceID); dismiss() }.buttonStyle(.workspaceQuietCompact)
                                }
                            }
                            Text(ConversationReflectionFocus.date(revision.createdAt)?.formatted(date: .abbreviated, time: .shortened) ?? revision.createdAt).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                        }.padding(.vertical, 4)
                    }
                }
            }
        }.sheet(item: $answerHistory) { revision in
            VStack(alignment: .leading, spacing: 12) {
                Text("当时登记的答案依据").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
                Text("历史版本。原话更正后仍保留原依据；当前状态可能已冻结。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                if let evidence = revision.input.resolution,
                   let source = revision.input.resolutionContext?.sources.first(where: { $0.sourceID == evidence.reference.sourceID }) {
                    Text("逐字稿版本：" + source.transcriptVersionID).vosFont(WorkspaceText.meta)
                    Text("引用：" + evidence.quote).textSelection(.enabled)
                    ScrollView { Text(source.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 260)
                }
                HStack { Spacer(); Button("完成") { answerHistory = nil }.keyboardShortcut(.cancelAction).buttonStyle(.workspaceSecondary) }
            }.padding(WorkspaceMetrics.contentPadding).frame(width: WorkspaceMetrics.modalSmall)
                .workspaceModalSurface()
        }.sheet(isPresented: $changing) {
            QuestionTransitionView(question: question, model: model) { changing = false }
        }
    }
}
struct QuestionTransitionView: View {
    @Environment(\.workspacePalette) private var palette
    let question: QuestionRecord
    @ObservedObject var model: ControlCenter
    let dismiss: () -> Void
    @State private var target = QuestionStatus.exploring
    @State private var reason = ""
    @State private var answerSource = ""
    @State private var answerQuote = ""
    @State private var commandID = UUID().uuidString
    @FocusState private var reasonFocused: Bool
    private var allowed: [QuestionStatus] {
        if question.status == .closed || question.status == .resolved { return [.open] }
        return [QuestionStatus.open, .exploring, .resolved, .closed].filter { $0 != question.status }
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("登记问题状态").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
            Text(question.seed.statement).textSelection(.enabled)
            Text("当前：" + question.status.displayLabel).foregroundStyle(palette.secondaryText)
            Picker("新状态", selection: $target) {
                ForEach(allowed, id: \.rawValue) { status in Text(status.displayLabel).tag(status) }
            }
            TextField("原因或研究进展（必填）", text: $reason).focused($reasonFocused)
            if target == .resolved {
                Text("选择一份明确回答这个问题的个人表达，引用连续原话；记录解决不改变未验证状态。").vosFont(WorkspaceText.meta)
                Picker("答案出处", selection: $answerSource) {
                    Text("请选择我的表达").tag("")
                    ForEach(model.records.filter { $0.origin == "user" && $0.speaker == "user" && $0.transcriptVersionID != nil && !$0.isTrashed }) { source in Text(MaterialNaming.displayName(source.name)).tag(source.id) }
                }
                if let text = model.records.first(where: { $0.id == answerSource })?.transcript {
                    ScrollView { Text(text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 130)
                }
                TextField("连续答案原话（必填）", text: $answerQuote)
            }
            Text(model.status).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
            HStack {
                Button("取消", action: dismiss).keyboardShortcut(.cancelAction).buttonStyle(.workspaceSecondary)
                Spacer()
                Button("保存状态") {
                    Task {
                        if await model.changeQuestion(question, to: target, reason: reason, answerSourceID: target == .resolved ? answerSource : nil, answerQuote: target == .resolved ? answerQuote : nil, commandID: commandID) { dismiss() }
                        else { commandID = UUID().uuidString }
                    }
                }.buttonStyle(.workspacePrimary).keyboardShortcut(.defaultAction).disabled(model.savingQuestion || reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (target == .resolved && (answerSource.isEmpty || answerQuote.isEmpty)))
            }
        }.padding(WorkspaceMetrics.contentPadding).frame(width: WorkspaceMetrics.modalSmall)
        .workspaceModalSurface()
        .onAppear { target = allowed[0] }
        .task { try? await Task.sleep(for: .milliseconds(100)); reasonFocused = true }
    }
}

/// Citation context only. AI relation proposals never become question lifecycle commands.
struct AssociationQuestionsView: View {
    @Environment(\.workspacePalette) private var palette
    let item: ExpressionAssociationFeedback
    @ObservedObject var model: ControlCenter
    var body: some View {
        if !item.historicalQuestions.isEmpty {
            DisclosureGroup("此历史出处登记的问题（\(item.historicalQuestions.count)）") {
                Text("出处中的问题记录；AI 关联提案不确认两次表达是同一问题，也不改变解决状态。").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                ForEach(item.historicalQuestions) { saved in
                    // Prefer the current local projection after an explicit state operation.
                    let question = model.questionRecords.first(where: { $0.id == saved.id }) ?? saved
                    VStack(alignment: .leading, spacing: 5) {
                        Text(question.seed.statement).textSelection(.enabled)
                        Text(question.seed.ownership == "user_tentative" ? "我的暂定问题 · 未验证" : question.seed.ownership == "ai_candidate" ? "AI 候选问题 · 未验证" : "来源问题 · 归属保持").vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                        QuestionStateView(question: question, model: model)
                    }.padding(.vertical, 5)
                }
            }
        }
    }
}
