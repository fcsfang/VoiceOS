import SwiftUI
import VoiceOSCore

/// F08 的规划页目标区。自包含视图：目标、投影与账户全部来自已合入的
/// FinanceGoals 引擎接口；由规划页嵌入，不修改既有财务页。
struct FinanceGoalsView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var state: LoadState = .loading
    @State private var editorTarget: FinanceGoalEditorTarget?
    @State private var pendingArchive: FinanceGoal?
    @State private var action: ActionState = .idle
    @State private var pageError = ""
    @State private var archivedExpanded = false

    private enum LoadState {
        case loading
        case ready(FinanceGoalsSnapshot)
        case failed(String)
    }

    private enum ActionState: Equatable {
        case idle
        case creatingDefaults
        case archiving
    }

    init(model: ControlCenter, amountHidden: Bool) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            switch state {
            case .loading:
                FinanceGoalLoadingRow(text: "正在读取财务目标…")
            case .failed(let message):
                failure(message)
            case .ready(let snapshot):
                content(snapshot)
            }
        }
        .task { await reload() }
        .sheet(item: $editorTarget) { target in
            FinanceGoalEditorSheet(
                model: model,
                target: target,
                accounts: readySnapshot?.eligibleAccounts ?? [],
                amountHidden: amountHidden,
                onSaved: {
                    editorTarget = nil
                    Task { await reload() }
                },
                onCancel: { editorTarget = nil })
        }
        .confirmationDialog("归档目标？", isPresented: Binding(
            get: { pendingArchive != nil },
            set: { if !$0 { pendingArchive = nil } }
        ), presenting: pendingArchive) { goal in
            Button("归档", role: .destructive) { Task { await archive(goal) } }
            Button("取消", role: .cancel) {}
        } message: { goal in
            Text("「\(goal.name)」将从总览进度中移除；目标与计入账户记录保留。")
        }
    }

    private var readySnapshot: FinanceGoalsSnapshot? {
        if case .ready(let snapshot) = state { return snapshot }
        return nil
    }

    @ViewBuilder private func content(_ snapshot: FinanceGoalsSnapshot) -> some View {
        WorkspaceSectionHeading(
            title: "财务目标",
            count: snapshot.active.isEmpty ? nil : "\(snapshot.active.count) 个") {
            Button("新建目标", systemImage: "plus") { openCreate() }
                .buttonStyle(.workspaceSecondaryCompact)
                .disabled(action != .idle)
                .accessibilityIdentifier("finance.goals.create")
        }
        if !pageError.isEmpty {
            WorkspaceNoticeText(message: pageError, severity: .danger)
        }
        if snapshot.active.isEmpty {
            emptyActive(snapshot)
        } else {
            ForEach(snapshot.active) { entry in
                FinanceGoalCard(
                    entry: entry,
                    snapshot: snapshot,
                    amountHidden: amountHidden,
                    edit: { openEdit(entry.goal) },
                    archive: { pendingArchive = entry.goal })
            }
        }
        if !snapshot.archived.isEmpty {
            archivedCard(snapshot)
        }
    }

    private func emptyActive(_ snapshot: FinanceGoalsSnapshot) -> some View {
        WorkspaceCard {
            if snapshot.archived.isEmpty {
                WorkspaceEmptyState(
                    title: "还没有财务目标",
                    systemImage: "target",
                    description: "目标资产 = 月预算 × 12 ÷ 年提取率；进度按计入账户的最新核对余额计算。") {
                    Button(action == .creatingDefaults ? "正在创建…" : "创建默认目标") {
                        Task { await createDefaults() }
                    }
                    .buttonStyle(.workspacePrimary)
                    .disabled(action != .idle)
                    .accessibilityIdentifier("finance.goals.createDefaults")
                    Button("新建自定义目标") { openCreate() }
                        .buttonStyle(.workspaceSecondary)
                        .disabled(action != .idle)
                }
            } else {
                WorkspaceEmptyState(
                    title: "没有进行中的目标",
                    systemImage: "target",
                    description: "已归档的目标保留在下方；新建一个目标继续跟踪进度。") {
                    Button("新建自定义目标") { openCreate() }
                        .buttonStyle(.workspacePrimary)
                        .disabled(action != .idle)
                }
            }
        }
    }

    private func archivedCard(_ snapshot: FinanceGoalsSnapshot) -> some View {
        WorkspaceSettingsCard(
            title: "已归档目标",
            subtitle: "归档目标不计入总览进度，目标参数保留。") {
            DisclosureGroup(isExpanded: $archivedExpanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(snapshot.archived.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        archivedRow(entry)
                    }
                }
                .padding(.top, WorkspaceMetrics.rowGap)
            } label: {
                Text("已归档目标 · \(snapshot.archived.count) 个")
                    .vosFont(WorkspaceText.rowTitle)
            }
            .tint(palette.accent)
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func archivedRow(_ entry: FinanceGoalEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.goal.name)
                    .vosFont(WorkspaceText.body)
                    .lineLimit(1)
                Text("目标年份 \(entry.goal.targetYear) · 月预算 "
                     + goalMoney(entry.goal.monthlySpendCents, hidden: amountHidden))
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.tertiaryText)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            WorkspaceBadge(text: "已归档", tone: .neutral)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func openCreate() {
        guard action == .idle else { return }
        pageError = ""
        editorTarget = FinanceGoalEditorTarget(goal: nil)
    }

    private func openEdit(_ goal: FinanceGoal) {
        guard action == .idle else { return }
        pageError = ""
        editorTarget = FinanceGoalEditorTarget(goal: goal)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "财务目标读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func reload() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法读取财务目标")
            return
        }
        do {
            let snapshot = try await FinanceGoalsLoader.load(store: store)
            guard !Task.isCancelled else { return }
            state = .ready(snapshot)
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func createDefaults() async {
        guard action == .idle else { return }
        guard let store = model.store else {
            pageError = "资料库尚未打开，无法创建目标"
            return
        }
        action = .creatingDefaults
        do {
            try await store.createDefaultFinanceGoals()
            await reload()
            pageError = ""
        } catch {
            pageError = "创建默认目标失败：" + error.localizedDescription
        }
        action = .idle
    }

    private func archive(_ goal: FinanceGoal) async {
        guard action == .idle else { return }
        guard let store = model.store else {
            pageError = "资料库尚未打开，无法归档目标"
            pendingArchive = nil
            return
        }
        action = .archiving
        do {
            try await store.archiveFinanceGoal(id: goal.id)
            pendingArchive = nil
            archivedExpanded = true
            await reload()
            pageError = ""
        } catch {
            pageError = "归档失败：" + error.localizedDescription
        }
        action = .idle
    }
}

/// 图 1 的目标进度区。供总览首页嵌入：显示第一个进行中目标的进度、
/// 资产口径与缺口；没有目标时给出可执行的创建入口。
struct FinanceGoalOverviewCard: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var state: LoadState = .loading
    @State private var creatingDefaults = false
    @State private var createError = ""

    private enum LoadState {
        case loading
        case ready(FinanceGoalsSnapshot)
        case failed(String)
    }

    init(model: ControlCenter, amountHidden: Bool) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        WorkspaceCard(padding: 16, radius: WorkspaceMetrics.panelRadius) {
            VStack(alignment: .leading, spacing: 8) {
                switch state {
                case .loading:
                    FinanceGoalLoadingRow(text: "正在读取财务目标…")
                case .failed(let message):
                    HStack(alignment: .top, spacing: 10) {
                        WorkspaceNoticeText(message: message, severity: .danger)
                        Button("重试") { Task { await reload() } }
                            .buttonStyle(.workspaceSecondaryCompact)
                    }
                case .ready(let snapshot):
                    ready(snapshot)
                }
            }
        }
        .task { await reload() }
    }

    @ViewBuilder private func ready(_ snapshot: FinanceGoalsSnapshot) -> some View {
        if let entry = snapshot.active.first {
            goalContent(entry, snapshot: snapshot)
        } else if snapshot.archived.isEmpty {
            emptyContent
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("还没有进行中的财务目标")
                    .vosFont(WorkspaceText.rowTitle)
                Text("已归档的目标保留在「规划」中；新建目标后这里显示进度。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func goalContent(_ entry: FinanceGoalEntry, snapshot: FinanceGoalsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(entry.goal.name)
                    .vosFont(WorkspaceText.rowTitle)
                    .lineLimit(1)
                Spacer(minLength: 12)
                Text(goalProgressText(entry.projection))
                    .vosFont(WorkspaceText.meta, monospacedDigit: true)
                    .foregroundStyle(palette.secondaryText)
            }
            ProgressView(value: goalProgressFraction(entry.projection))
                .progressViewStyle(.linear)
                .tint(palette.accent)
                .accessibilityLabel(entry.goal.name + " 进度")
                .accessibilityValue(goalProgressText(entry.projection))
            Text(goalAssetsLine(entry.projection, hidden: amountHidden))
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(footnote(entry, snapshot: snapshot))
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(entry.projection.gaps.isEmpty ? palette.tertiaryText : palette.warning)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func footnote(_ entry: FinanceGoalEntry, snapshot: FinanceGoalsSnapshot) -> String {
        var parts: [String] = []
        if entry.projection.gaps.contains(.noIncludedAccounts) {
            parts.append("尚未选择计入账户")
        }
        if entry.projection.gaps.contains(.missingAccountBalances) {
            let names = entry.projection.missingAccountIDs.map { snapshot.accountName($0) }
            parts.append("待核对：" + names.joined(separator: "、"))
        }
        if let day = entry.projection.dataDay, let date = TimestampFormatting.dayDate(day) {
            parts.append("数据截至 " + WorkspaceDateLabels.monthDay(date))
        }
        if snapshot.active.count > 1 {
            parts.append("另有 \(snapshot.active.count - 1) 个目标")
        }
        if parts.isEmpty {
            return "计入账户最近核对余额合计；进度按当前购买力。"
        }
        return parts.joined(separator: " · ")
    }

    private var emptyContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "target")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("还没有财务目标")
                    .vosFont(WorkspaceText.rowTitle)
            }
            Text("创建 2036 基础生活与 2046 完整生活两个默认目标，总览会显示进度。")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !createError.isEmpty {
                WorkspaceNoticeText(message: createError, severity: .danger)
            }
            Button(creatingDefaults ? "正在创建…" : "创建默认目标") {
                Task { await createDefaults() }
            }
            .buttonStyle(.workspaceSecondaryCompact)
            .disabled(creatingDefaults)
            .accessibilityIdentifier("finance.goals.overview.createDefaults")
        }
    }

    private func reload() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法读取财务目标")
            return
        }
        do {
            let snapshot = try await FinanceGoalsLoader.load(store: store)
            guard !Task.isCancelled else { return }
            state = .ready(snapshot)
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed("财务目标读取失败：" + error.localizedDescription)
        }
    }

    private func createDefaults() async {
        guard !creatingDefaults else { return }
        guard let store = model.store else {
            createError = "资料库尚未打开，无法创建目标"
            return
        }
        creatingDefaults = true
        do {
            try await store.createDefaultFinanceGoals()
            await reload()
            createError = ""
        } catch {
            createError = "创建失败：" + error.localizedDescription
        }
        creatingDefaults = false
    }
}

// MARK: - 数据形状

private struct FinanceGoalEntry: Identifiable {
    let goal: FinanceGoal
    let projection: FinanceGoalProjection

    var id: String { goal.id }
}

private struct FinanceGoalsSnapshot {
    let active: [FinanceGoalEntry]
    let archived: [FinanceGoalEntry]
    let accounts: [FinanceAccount]

    var eligibleAccounts: [FinanceAccount] {
        accounts.filter { $0.status == .active && $0.kind != .liability }
    }

    func accountName(_ id: String) -> String {
        accounts.first { $0.id == id }?.name ?? "未知账户"
    }

    func includedCurrencies(_ goal: FinanceGoal) -> Set<String> {
        Set(goal.includedAccountIDs.compactMap { id in
            accounts.first { $0.id == id }?.currency
        })
    }
}

private enum FinanceGoalsLoader {
    static func load(store: VoiceOSStore) async throws -> FinanceGoalsSnapshot {
        let goals = try await store.financeGoals()
        let accounts = try await store.financeAccounts()
        var entries: [FinanceGoalEntry] = []
        for goal in goals {
            let projection = try await store.financeGoalProjection(goalID: goal.id)
            entries.append(FinanceGoalEntry(goal: goal, projection: projection))
        }
        return FinanceGoalsSnapshot(
            active: entries.filter { $0.goal.status == .active },
            archived: entries.filter { $0.goal.status == .archived },
            accounts: accounts)
    }
}

// MARK: - 目标卡

private struct FinanceGoalCard: View {
    @Environment(\.workspacePalette) private var palette
    let entry: FinanceGoalEntry
    let snapshot: FinanceGoalsSnapshot
    let amountHidden: Bool
    let edit: () -> Void
    let archive: () -> Void

    var body: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
                header
                progress
                facts
                gapSection
                WorkspaceListDivider()
                footer
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.goal.name)
                    .vosFont(WorkspaceText.sectionTitle)
                    .lineLimit(1)
                Text("目标年份 \(entry.goal.targetYear)")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            }
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                Text(goalProgressText(entry.projection))
                    .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                    .foregroundStyle(entry.projection.progress == nil ? palette.secondaryText : palette.text)
                Text("进度")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            goalMenu
        }
    }

    private var goalMenu: some View {
        Menu {
            Button("编辑", systemImage: "pencil", action: edit)
            Button("归档", systemImage: "archivebox", role: .destructive, action: archive)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("目标操作")
        .accessibilityLabel("目标操作 " + entry.goal.name)
        .accessibilityIdentifier("finance.goals.actions." + entry.goal.id)
    }

    private var progress: some View {
        VStack(alignment: .leading, spacing: 6) {
            ProgressView(value: goalProgressFraction(entry.projection))
                .progressViewStyle(.linear)
                .tint(palette.accent)
                .accessibilityLabel(entry.goal.name + " 进度")
                .accessibilityValue(goalProgressText(entry.projection))
            Text(goalAssetsLine(entry.projection, hidden: amountHidden))
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private var facts: some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 170), spacing: WorkspaceMetrics.groupGap,
                               alignment: .topLeading)],
            alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            fact(label: "月预算",
                 value: goalMoney(entry.goal.monthlySpendCents, hidden: amountHidden),
                 note: nil)
            fact(label: "参考提取率",
                 value: goalRateText(entry.goal.withdrawalRateBps),
                 note: nil)
            fact(label: "月支出覆盖",
                 value: entry.projection.monthlyCoverageCents.map {
                     goalMoney($0, hidden: amountHidden)
                 } ?? "待核对",
                 note: "按当前资产与提取率估算")
            fact(label: "数据日期",
                 value: dataDayText,
                 note: "计入账户最近核对日中最早的一天")
        }
    }

    private var dataDayText: String {
        guard let day = entry.projection.dataDay,
              let date = TimestampFormatting.dayDate(day) else { return "—" }
        return WorkspaceDateLabels.monthDay(date)
    }

    private func fact(label: String, value: String, note: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if let note {
                Text(note)
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var gapSection: some View {
        let projection = entry.projection
        if !projection.gaps.isEmpty || !projection.missingAccountIDs.isEmpty
            || snapshot.includedCurrencies(entry.goal).count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                if !projection.gaps.isEmpty {
                    WorkspaceFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                        ForEach(Array(projection.gaps.enumerated()), id: \.offset) { _, gap in
                            WorkspaceBadge(text: goalGapLabel(gap), tone: .warning)
                        }
                    }
                }
                if !projection.missingAccountIDs.isEmpty {
                    Text("待核对账户：" + projection.missingAccountIDs.map {
                        snapshot.accountName($0)
                    }.joined(separator: "、"))
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.includedCurrencies(entry.goal).count > 1 {
                    Text("计入账户含多币种；按原数值合计，未折算汇率。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var footer: some View {
        Text(footerText)
            .vosFont(WorkspaceText.caption)
            .foregroundStyle(palette.tertiaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var footerText: String {
        let count = entry.goal.includedAccountIDs.count
        if count == 0 { return "尚未选择计入账户；进度不可计算。" }
        return "计入 \(count) 个账户 · 当前资产为计入账户最新核对余额合计"
    }
}

// MARK: - 编辑表单

private struct FinanceGoalEditorTarget: Identifiable {
    let goal: FinanceGoal?

    var id: String { goal?.id ?? "new-goal" }
}

private struct FinanceGoalEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    let target: FinanceGoalEditorTarget
    let accounts: [FinanceAccount]
    let amountHidden: Bool
    let onSaved: () -> Void
    let onCancel: () -> Void

    @State private var name: String
    @State private var yearText: String
    @State private var spendText: String
    @State private var rateText: String
    @State private var accountIDs: Set<String>
    @State private var failure = ""
    @State private var saving = false

    init(model: ControlCenter, target: FinanceGoalEditorTarget, accounts: [FinanceAccount],
         amountHidden: Bool, onSaved: @escaping () -> Void, onCancel: @escaping () -> Void) {
        _model = ObservedObject(wrappedValue: model)
        self.target = target
        self.accounts = accounts
        self.amountHidden = amountHidden
        self.onSaved = onSaved
        self.onCancel = onCancel
        let goal = target.goal
        _name = State(initialValue: goal?.name ?? "")
        _yearText = State(initialValue: String(goal?.targetYear
                                               ?? Calendar.current.component(.year, from: Date()) + 10))
        _spendText = State(initialValue: goal.map { goalYuanText($0.monthlySpendCents) } ?? "")
        _rateText = State(initialValue: goal.map {
            goalPercentText(Decimal($0.withdrawalRateBps) / 100)
        } ?? "3")
        _accountIDs = State(initialValue: Set(goal?.includedAccountIDs ?? []))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            Text(target.goal == nil ? "新建财务目标" : "编辑财务目标")
                .vosFont(WorkspaceText.sectionTitle)
            if amountHidden {
                WorkspaceNoticeText(message: "金额已隐藏。显示金额后才能编辑目标预算并保存。",
                                    severity: .info)
            }
            fields
            accountSection
            if !failure.isEmpty {
                WorkspaceNoticeText(message: failure, severity: .danger)
            }
            HStack {
                Spacer()
                Button("取消") {
                    onCancel()
                    dismiss()
                }
                .buttonStyle(.workspaceSecondary)
                .keyboardShortcut(.cancelAction)
                Button(saving ? "正在保存…" : "保存") {
                    Task { await save() }
                }
                .buttonStyle(.workspacePrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(saving || amountHidden)
                .accessibilityIdentifier("finance.goals.save")
            }
        }
        .padding(WorkspaceMetrics.contentPadding)
        .frame(minWidth: 560, minHeight: 480)
        .workspaceModalSurface()
        .disabled(saving)
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            HStack(alignment: .bottom, spacing: 12) {
                fieldColumn("名称") {
                    TextField("如 2036 基础生活", text: $name)
                        .workspaceFieldSurface()
                        .accessibilityLabel("目标名称")
                        .accessibilityIdentifier("finance.goals.name")
                }
                fieldColumn("目标年份", width: 110) {
                    TextField("2036", text: $yearText)
                        .workspaceFieldSurface()
                        .accessibilityLabel("目标年份")
                        .accessibilityIdentifier("finance.goals.year")
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                fieldColumn("月预算（元）", width: 170) {
                    if amountHidden {
                        Text(FinanceMoney.hiddenText)
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.tertiaryText)
                            .frame(minHeight: WorkspaceMetrics.fieldHeight, alignment: .leading)
                    } else {
                        TextField("如 4000", text: $spendText)
                            .workspaceFieldSurface()
                            .accessibilityLabel("月预算，单位元")
                            .accessibilityIdentifier("finance.goals.spend")
                    }
                }
                fieldColumn("参考提取率（%）", width: 150) {
                    TextField("如 3", text: $rateText)
                        .workspaceFieldSurface()
                        .accessibilityLabel("参考提取率，百分比")
                        .accessibilityIdentifier("finance.goals.rate")
                }
                Spacer(minLength: 0)
            }
            Text("目标资产 = 月预算 × 12 ÷ 年提取率；3% 为示意输入。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
        }
    }

    private func fieldColumn<Content: View>(_ title: String, width: CGFloat? = nil,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            content()
        }
        .frame(width: width, alignment: .leading)
    }

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("计入账户")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("只列进行中的现金、投资与其他资产账户")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
            }
            if accounts.isEmpty {
                Text("还没有可计入的账户。先在「资产」中新建现金、投资或其他资产账户。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(accounts.enumerated()), id: \.element.id) { index, account in
                            if index > 0 { WorkspaceListDivider() }
                            accountToggle(account)
                        }
                    }
                }
                .frame(maxHeight: 180)
            }
            Text("任一计入账户缺当前余额时，当前资产与进度显示待核对，不以部分合计代替。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func accountToggle(_ account: FinanceAccount) -> some View {
        Toggle(isOn: Binding(
            get: { accountIDs.contains(account.id) },
            set: { included in
                if included { accountIDs.insert(account.id) } else { accountIDs.remove(account.id) }
            })) {
            HStack(spacing: 8) {
                Text(account.name)
                    .vosFont(WorkspaceText.body)
                    .lineLimit(1)
                Text(goalAccountKindLabel(account.kind))
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 8)
                Text(account.currency)
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
            }
        }
        .toggleStyle(.checkbox)
        .padding(.vertical, 6)
        .accessibilityLabel(account.name + "，" + goalAccountKindLabel(account.kind)
                            + "，" + account.currency)
        .accessibilityIdentifier("finance.goals.account." + account.id)
    }

    private func save() async {
        guard !saving else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            failure = "请输入目标名称"
            return
        }
        guard let year = Int(yearText.trimmingCharacters(in: .whitespaces)), (2000...2200).contains(year) else {
            failure = "目标年份应在 2000 到 2200 之间"
            return
        }
        guard !amountHidden else {
            failure = "金额已隐藏，无法保存目标"
            return
        }
        guard let spendCents = FinanceLedger.cents(from: spendText), spendCents > 0 else {
            failure = "请输入有效月预算（最多两位小数）"
            return
        }
        guard let rateBps = goalWithdrawalBps(fromPercentText: rateText), (1...10_000).contains(rateBps) else {
            failure = "提取率应在 0.01% 到 100% 之间"
            return
        }
        guard let store = model.store else {
            failure = "资料库尚未打开，无法保存目标"
            return
        }
        failure = ""
        saving = true
        do {
            if let goal = target.goal {
                try await store.updateFinanceGoal(
                    id: goal.id, name: trimmedName, targetYear: year,
                    monthlySpendCents: spendCents, withdrawalRateBps: rateBps,
                    includedAccountIDs: Array(accountIDs).sorted())
            } else {
                try await store.createFinanceGoal(
                    name: trimmedName, targetYear: year,
                    monthlySpendCents: spendCents, withdrawalRateBps: rateBps,
                    includedAccountIDs: Array(accountIDs).sorted())
            }
            onSaved()
            dismiss()
        } catch {
            failure = "保存失败：" + error.localizedDescription
        }
        saving = false
    }
}

// MARK: - 共用行与格式化

private struct FinanceGoalLoadingRow: View {
    @Environment(\.workspacePalette) private var palette
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }
}

private func goalMoney(_ cents: Int64, hidden: Bool) -> String {
    FinanceMoney.currencyText(cents: cents, currency: "CNY", hidden: hidden)
}

private func goalPercentText(_ value: Decimal) -> String {
    NSDecimalNumber(decimal: value).stringValue
}

private func goalRateText(_ bps: Int) -> String {
    goalPercentText(Decimal(bps) / 100) + "%"
}

private func goalProgressText(_ projection: FinanceGoalProjection) -> String {
    guard let progress = projection.progress else { return "待核对" }
    return goalPercentText(FinanceGoals.progressPercent(progress)) + "%"
}

private func goalProgressFraction(_ projection: FinanceGoalProjection) -> Double {
    guard let progress = projection.progress else { return 0 }
    return min(1, max(0, NSDecimalNumber(decimal: progress).doubleValue))
}

private func goalAssetsLine(_ projection: FinanceGoalProjection, hidden: Bool) -> String {
    if hidden { return FinanceMoney.hiddenText }
    let current = projection.investableCents.map { goalMoney($0, hidden: false) } ?? "待核对"
    let target = projection.targetAssetsCents.map { goalMoney($0, hidden: false) } ?? "待确定"
    return current + " / " + target
}

private func goalYuanText(_ cents: Int64) -> String {
    NSDecimalNumber(decimal: Decimal(cents) / 100).stringValue
}

private func goalWithdrawalBps(fromPercentText text: String) -> Int? {
    let trimmed = text.trimmingCharacters(in: .whitespaces)
    guard let percent = Decimal(string: trimmed, locale: Locale(identifier: "en_US_POSIX")) else {
        return nil
    }
    var value = percent * 100
    var rounded = Decimal()
    NSDecimalRound(&rounded, &value, 0, .plain)
    return NSDecimalNumber(decimal: rounded).intValue
}

private func goalGapLabel(_ gap: FinanceGoalGap) -> String {
    switch gap {
    case .noIncludedAccounts: "无计入账户"
    case .missingAccountBalances: "账户缺余额"
    }
}

private func goalAccountKindLabel(_ kind: FinanceAccountKind) -> String {
    switch kind {
    case .cash: "现金"
    case .investment: "投资"
    case .otherAsset: "其他资产"
    case .liability: "负债"
    }
}