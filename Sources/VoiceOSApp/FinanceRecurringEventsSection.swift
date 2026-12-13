import SwiftUI
import VoiceOSCore

/// 规划页的周期款项管理。列表顺序沿用 store 的 active 在前；所有写入只在
/// 用户明确操作后发生。账单提醒同步只记录本地排期提案，不执行外部提醒，
/// 也不把行动标记完成。
struct FinanceRecurringEventsSection: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool
    private let onChange: () -> Void

    @State private var suggestions: [FinanceRecurringSuggestion] = []
    @State private var reviewingSuggestion = false
    @State private var events: [FinanceRecurringEvent] = []
    @State private var loadState: LoadState = .loading
    @State private var editorTarget: EditorTarget?
    @State private var form = RecurringEventForm()
    @State private var formError = ""
    @State private var formBusy = false
    @State private var pendingDelete: FinanceRecurringEvent?
    @State private var statusBusyID: String?
    @State private var actionError = ""

    @State private var syncBillID: String?
    @State private var syncActions: [ActionRecord] = []
    @State private var syncActionsState: SyncActionsState = .idle
    @State private var syncActionID = ""
    @State private var syncBusy = false
    @State private var syncError = ""
    @State private var syncOutcome = ""
    @State private var orphanedBillID: String?

    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private enum SyncActionsState: Equatable {
        case idle
        case loading
        case loaded
        case failed(String)
    }

    private struct EditorTarget: Identifiable {
        let event: FinanceRecurringEvent?
        var id: String { event?.id ?? "new" }
    }

    private struct RecurringEventForm {
        var name = ""
        var kind: FinanceRecurringEventKind = .salary
        var direction: FinanceEventDirection = .expense
        var amount = ""
        var currency = "CNY"
        var dayOfMonth = 1
        var startDay = Date()
        var hasEndDay = false
        var endDay = Date()
        var boundBillID = ""
        var source: FinanceEventSource = .manual
    }

    init(model: ControlCenter, amountHidden: Bool, onChange: @escaping () -> Void = {}) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
        self.onChange = onChange
    }

    var body: some View {
        WorkspaceSettingsCard(
            title: "周期款项",
            subtitle: "工资、房租、订阅与还款按每月日期参与现金流推演；暂停的款项保留记录，不参与推演。") {
            content
        }
        .task { await reload() }
        .onChange(of: amountHidden) { _, hidden in
            if hidden {
                form.amount = ""
                formError = ""
                syncError = ""
            }
        }
        .confirmationDialog("删除周期款项？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { event in
            Button("删除", role: .destructive) { Task { await delete(event) } }
            Button("取消", role: .cancel) {}
        } message: { event in
            Text(deleteMessage(event))
        }
    }

    // MARK: - 列表

    @ViewBuilder private var content: some View {
        switch loadState {
        case .loading:
            loadingRow("正在读取周期款项…")
        case .failed(let message):
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                WorkspaceNoticeText(message: "周期款项读取失败：" + message, severity: .danger)
                Button("重试") { Task { await reload() } }
                    .buttonStyle(.workspaceSecondaryCompact)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        case .loaded:
            loadedContent
        }
    }

    @ViewBuilder private var loadedContent: some View {
        if reviewingSuggestion, editorTarget != nil {
            editorForm
        } else if !amountHidden && !suggestions.isEmpty {
            Text("可能的固定支出 · 连续三个月同额，保存后才参与推演")
                .vosFont(WorkspaceText.meta)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
            ForEach(suggestions) { item in
                WorkspaceSettingsRow(title: item.name + " · ¥" + recurringYuanText(item.amountCents),
                                     subtitle: item.days.joined(separator: " / ")) {
                    Button("核对并添加") {
                        beginCreate()
                        reviewingSuggestion = true
                        form.name = item.name
                        form.kind = .other
                        form.direction = .expense
                        form.amount = recurringYuanText(item.amountCents)
                        form.dayOfMonth = item.dayOfMonth
                        form.startDay = TimestampFormatting.dayDate(item.startDay) ?? Date()
                    }
                    .disabled(editorTarget != nil)
                    .buttonStyle(.workspaceSecondaryCompact)
                }
            }
        }
        if events.isEmpty {
            WorkspaceSettingsRow(title: "还没有周期款项",
                                 subtitle: "记录工资、房租、订阅与还款，现金流推演与账单提醒才有事件依据。",
                                 showsDivider: false) { EmptyView() }
        } else {
            ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                if index > 0 {
                    WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                eventRow(event)
            }
        }
        if !actionError.isEmpty {
            WorkspaceNoticeText(message: actionError, severity: .danger)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowGap)
        }
        if let billID = orphanedBillID {
            orphanNotice(billID)
        }
        if editorTarget != nil && !reviewingSuggestion {
            editorForm
        }
        if syncBillID != nil {
            syncPanel
        }
        footer
    }

    private func eventRow(_ event: FinanceRecurringEvent) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: recurringKindIcon(event.kind))
                    .vosFont(WorkspaceText.meta.size, weight: .medium)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(event.name)
                            .vosFont(WorkspaceText.body)
                            .lineLimit(1)
                        WorkspaceBadge(text: recurringKindLabel(event.kind), tone: .neutral)
                        WorkspaceBadge(text: event.status == .active ? "进行中" : "已暂停",
                                       tone: event.status == .active ? .success : .warning)
                    }
                    Text(eventFactLine(event))
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                    Text(eventScheduleLine(event))
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(2)
                }
                Spacer(minLength: 12)
                Text(eventAmountText(event))
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(event.status == .active ? palette.text : palette.tertiaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, WorkspaceMetrics.rowPadding)
            .accessibilityElement(children: .combine)
            HStack(spacing: 8) {
                if let billID = event.boundBillID {
                    Button("同步提醒") { openSync(billID: billID) }
                        .buttonStyle(.workspaceSecondaryCompact)
                        .disabled(statusBusyID != nil)
                        .accessibilityIdentifier("finance.recurring.sync." + event.id)
                }
                Spacer(minLength: 8)
                Button(event.status == .active ? "暂停" : "恢复") {
                    Task {
                        await setStatus(event, status: event.status == .active ? .paused : .active)
                    }
                }
                .buttonStyle(.workspaceQuietCompact)
                .disabled(statusBusyID != nil)
                .accessibilityLabel((event.status == .active ? "暂停" : "恢复") + "款项 " + event.name)
                Button("编辑") { beginEdit(event) }
                    .buttonStyle(.workspaceQuietCompact)
                    .disabled(statusBusyID != nil)
                    .accessibilityLabel("编辑款项 " + event.name)
                WorkspaceIconButton(systemImage: "trash", label: "删除款项 " + event.name) {
                    pendingDelete = event
                }
                .disabled(statusBusyID != nil)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowPadding)
        }
    }

    private func eventFactLine(_ event: FinanceRecurringEvent) -> String {
        [recurringDirectionLabel(event.direction),
         "每月 " + String(event.dayOfMonth) + " 日",
         "来源" + recurringSourceLabel(event.source),
         event.currency].joined(separator: " · ")
    }

    private func eventScheduleLine(_ event: FinanceRecurringEvent) -> String {
        var parts = ["自 " + event.startDay]
        if let endDay = event.endDay {
            parts.append("至 " + endDay)
        }
        parts.append(event.boundBillID.map { "账单 " + $0 } ?? "未绑定账单")
        return parts.joined(separator: " · ")
    }

    private func eventAmountText(_ event: FinanceRecurringEvent) -> String {
        let money = FinanceMoney.currencyText(cents: event.amountCents, currency: event.currency,
                                              hidden: amountHidden)
        guard !amountHidden else { return money }
        return (event.direction == .income ? "+" : "-") + money
    }

    private func orphanNotice(_ billID: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(
                message: "账单 " + billID + " 的周期款项已删除。已创建的提醒期限不会自动撤回；"
                    + "需要时仍可从同一入口同步撤回。",
                severity: .info)
            HStack(spacing: 8) {
                Button("同步撤回提醒") { openSync(billID: billID) }
                    .buttonStyle(.workspaceSecondaryCompact)
                Button("忽略") { orphanedBillID = nil }
                    .buttonStyle(.workspaceQuietCompact)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 8)
            Button(editorTarget == nil ? "新建款项" : "收起表单",
                   systemImage: editorTarget == nil ? "plus" : "xmark") {
                if editorTarget == nil {
                    beginCreate()
                } else {
                    closeEditor()
                }
            }
            .buttonStyle(.workspaceSecondaryCompact)
            .disabled(formBusy || statusBusyID != nil)
            .accessibilityIdentifier("finance.recurring.create")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    // MARK: - 表单

    private var editorForm: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(editorTarget?.event == nil ? "新建周期款项" : "编辑周期款项")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
            HStack(alignment: .bottom, spacing: 12) {
                formField("名称") {
                    TextField("如 房租", text: $form.name)
                        .workspaceFieldSurface()
                        .accessibilityLabel("款项名称")
                        .accessibilityIdentifier("finance.recurring.name")
                }
                formField("类别") {
                    Picker("类别", selection: $form.kind) {
                        ForEach(FinanceRecurringEventKind.allCases, id: \.self) { kind in
                            Text(recurringKindLabel(kind)).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("款项类别")
                }
                formField("方向") {
                    Picker("方向", selection: $form.direction) {
                        ForEach(FinanceEventDirection.allCases, id: \.self) { direction in
                            Text(recurringDirectionLabel(direction)).tag(direction)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("收支方向")
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                formField("金额（元）") {
                    if amountHidden {
                        Text(FinanceMoney.hiddenText)
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.tertiaryText)
                            .frame(minWidth: 130, minHeight: WorkspaceMetrics.fieldHeight,
                                   alignment: .leading)
                            .accessibilityLabel("金额已隐藏")
                    } else {
                        TextField("如 4000.00", text: $form.amount)
                            .workspaceFieldSurface()
                            .frame(width: 130)
                            .accessibilityLabel("款项金额，单位元")
                            .accessibilityIdentifier("finance.recurring.amount")
                    }
                }
                formField("币种") {
                    TextField("CNY", text: $form.currency)
                        .workspaceFieldSurface()
                        .frame(width: 90)
                        .accessibilityLabel("币种代码")
                        .accessibilityIdentifier("finance.recurring.currency")
                }
                formField("每月日期") {
                    Picker("每月日期", selection: $form.dayOfMonth) {
                        ForEach(1...31, id: \.self) { day in
                            Text("\(day) 日").tag(day)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .frame(width: 90)
                    .accessibilityLabel("每月发生日")
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                formField("开始日期") {
                    DatePicker("开始日期", selection: $form.startDay, displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("开始日期")
                }
                Toggle("设置结束日", isOn: $form.hasEndDay)
                    .toggleStyle(.checkbox)
                    .vosFont(WorkspaceText.caption)
                if form.hasEndDay {
                    formField("结束日期") {
                        DatePicker("结束日期", selection: $form.endDay, displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("结束日期")
                    }
                }
                formField("账单标识") {
                    TextField("可选，如 bill-001", text: $form.boundBillID)
                        .workspaceFieldSurface()
                        .frame(minWidth: 160, maxWidth: .infinity)
                        .accessibilityLabel("账单标识")
                        .accessibilityIdentifier("finance.recurring.bill")
                }
            }
            HStack(alignment: .bottom, spacing: 12) {
                formField("来源") {
                    Picker("来源", selection: $form.source) {
                        Text("手动").tag(FinanceEventSource.manual)
                        Text("计划").tag(FinanceEventSource.plan)
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("款项来源")
                }
                Spacer(minLength: 0)
            }
            Text("周期款项只参与现金流推演与提醒同步，不直接写入账本；"
                 + "账单标识对应导入交易键时，到账会替代当月计划。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            if amountHidden {
                Text("金额已隐藏，显示金额后才能保存周期款项。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            if !formError.isEmpty {
                WorkspaceNoticeText(message: formError, severity: .danger)
            }
            HStack {
                Spacer(minLength: 8)
                Button("取消") { closeEditor() }
                    .buttonStyle(.workspaceQuiet)
                    .disabled(formBusy)
                Button(formBusy ? "正在保存…" : "保存") { Task { await save() } }
                    .buttonStyle(.workspaceSecondary)
                    .disabled(formBusy || amountHidden)
                    .accessibilityIdentifier("finance.recurring.save")
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.selection, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.bottom, WorkspaceMetrics.rowPadding)
    }

    private func formField<Content: View>(_ label: String,
                                          @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            content()
        }
    }

    private func beginCreate() {
        reviewingSuggestion = false
        editorTarget = EditorTarget(event: nil)
        form = RecurringEventForm()
        formError = ""
    }

    private func beginEdit(_ event: FinanceRecurringEvent) {
        reviewingSuggestion = false
        var next = RecurringEventForm()
        next.name = event.name
        next.kind = event.kind
        next.direction = event.direction
        next.amount = amountHidden ? "" : recurringYuanText(event.amountCents)
        next.currency = event.currency
        next.dayOfMonth = event.dayOfMonth
        next.startDay = TimestampFormatting.dayDate(event.startDay) ?? Date()
        next.hasEndDay = event.endDay != nil
        next.endDay = event.endDay.flatMap { TimestampFormatting.dayDate($0) } ?? next.startDay
        next.boundBillID = event.boundBillID ?? ""
        next.source = event.source
        editorTarget = EditorTarget(event: event)
        form = next
        formError = ""
    }

    private func closeEditor() {
        editorTarget = nil
        formError = ""
    }

    private func save() async {
        guard !formBusy, let target = editorTarget else { return }
        let name = form.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            formError = "请输入款项名称"
            return
        }
        guard !amountHidden else {
            formError = "金额已隐藏，显示金额后才能保存周期款项"
            return
        }
        guard let cents = FinanceLedger.cents(from: form.amount.trimmingCharacters(in: .whitespaces)),
              cents > 0 else {
            formError = "请输入有效金额（元，最多两位小数，且大于零）"
            return
        }
        let currency = form.currency.trimmingCharacters(in: .whitespaces).uppercased()
        guard currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            formError = "币种应为三位字母代码，如 CNY"
            return
        }
        let startDay = TimestampFormatting.dayString(form.startDay)
        var endDay: String?
        if form.hasEndDay {
            let end = TimestampFormatting.dayString(form.endDay)
            guard end >= startDay else {
                formError = "结束日期不能早于开始日期"
                return
            }
            endDay = end
        }
        let billID = form.boundBillID.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = FinanceRecurringEventDraft(
            name: name, kind: form.kind, direction: form.direction,
            amountCents: cents, currency: currency, dayOfMonth: form.dayOfMonth,
            startDay: startDay, endDay: endDay,
            boundBillID: billID.isEmpty ? nil : billID,
            source: form.source)
        guard let store = model.store else {
            formError = "资料库尚未打开，无法保存周期款项"
            return
        }
        formError = ""
        formBusy = true
        do {
            if let event = target.event {
                try await store.updateFinanceRecurringEvent(id: event.id, draft)
            } else {
                try await store.createFinanceRecurringEvent(draft)
            }
            editorTarget = nil
            await reload()
            onChange()
        } catch {
            formError = "保存失败：" + error.localizedDescription
        }
        formBusy = false
    }

    // MARK: - 生命周期

    private func reload() async {
        guard let store = model.store else {
            loadState = .failed("资料库尚未打开，无法读取周期款项")
            return
        }
        if events.isEmpty { loadState = .loading }
        do {
            let loaded = try await store.financeRecurringEvents()
            let candidates = try await store.financeRecurringSuggestions()
            guard !Task.isCancelled else { return }
            suggestions = candidates
            events = loaded
            loadState = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            loadState = .failed(error.localizedDescription)
        }
    }

    private func setStatus(_ event: FinanceRecurringEvent,
                           status: FinanceRecurringEventStatus) async {
        guard statusBusyID == nil, let store = model.store else { return }
        statusBusyID = event.id
        actionError = ""
        if let billID = event.boundBillID, syncBillID == billID {
            syncError = ""
            syncOutcome = ""
        }
        do {
            try await store.setFinanceRecurringEventStatus(id: event.id, status: status)
            await reload()
            onChange()
        } catch {
            actionError = "状态更新失败：" + error.localizedDescription
        }
        statusBusyID = nil
    }

    private func delete(_ event: FinanceRecurringEvent) async {
        guard statusBusyID == nil, let store = model.store else {
            pendingDelete = nil
            return
        }
        statusBusyID = event.id
        actionError = ""
        if let billID = event.boundBillID, syncBillID == billID {
            syncError = ""
            syncOutcome = ""
        }
        do {
            try await store.deleteFinanceRecurringEvent(id: event.id)
            pendingDelete = nil
            if let billID = event.boundBillID {
                orphanedBillID = billID
            }
            if editorTarget?.event?.id == event.id {
                editorTarget = nil
            }
            await reload()
            onChange()
        } catch {
            actionError = "删除失败：" + error.localizedDescription
        }
        statusBusyID = nil
    }

    private func deleteMessage(_ event: FinanceRecurringEvent) -> String {
        var text = "「" + event.name + "」将从现金流推演中移除，此操作不能撤销。"
        if let billID = event.boundBillID {
            text += "账单 " + billID + " 的提醒期限不会自动撤回，删除后仍可立即同步撤回。"
        }
        return text
    }

    // MARK: - 账单提醒同步

    private var syncPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceListDivider()
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("同步账单提醒")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                if let billID = syncBillID {
                    Text("账单 " + billID)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                WorkspaceIconButton(systemImage: "xmark", label: "关闭提醒同步") { closeSync() }
            }
            Text(syncEffectText)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            syncActionArea
            if !syncError.isEmpty {
                WorkspaceNoticeText(message: syncError, severity: .danger)
            }
            if !syncOutcome.isEmpty {
                WorkspaceNoticeText(message: syncOutcome, severity: .success)
            }
            Text("只在本地记录排期提案；不会直接改写提醒事项，也不会把行动标记完成。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.bottom, WorkspaceMetrics.rowPadding)
        .accessibilityIdentifier("finance.recurring.sync.panel")
    }

    @ViewBuilder private var syncActionArea: some View {
        switch syncActionsState {
        case .idle, .loading:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在读取未完成行动…")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                WorkspaceNoticeText(message: "行动读取失败：" + message, severity: .danger)
                Button("重试") { Task { await loadSyncActions() } }
                    .buttonStyle(.workspaceSecondaryCompact)
            }
        case .loaded:
            if syncActions.isEmpty {
                WorkspaceNoticeText(
                    message: "还没有可关联的未完成行动。请先在「行动」中创建一个任务，再回到这里同步提醒。",
                    severity: .info)
            } else {
                HStack(alignment: .bottom, spacing: 12) {
                    formField("关联行动") {
                        Picker("关联行动", selection: $syncActionID) {
                            ForEach(syncActions) { action in
                                Text(action.title).tag(action.id)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .accessibilityLabel("关联行动")
                        .accessibilityIdentifier("finance.recurring.sync.action")
                    }
                    Spacer(minLength: 8)
                    Button(syncBusy ? "正在同步…" : "同步提醒") { Task { await syncReminder() } }
                        .buttonStyle(.workspaceSecondary)
                        .disabled(syncBusy || syncActionID.isEmpty)
                        .accessibilityIdentifier("finance.recurring.sync.apply")
                }
            }
        }
    }

    private var syncEffectText: String {
        guard let billID = syncBillID else { return "" }
        if let event = events.first(where: { $0.boundBillID == billID }) {
            if event.status == .paused {
                return "款项「" + event.name + "」已暂停；同步会撤回该账单的提醒期限。"
            }
            return "款项「" + event.name + "」进行中；同步会按下次发生日更新该账单的提醒期限。"
        }
        return "当前没有周期款项绑定该账单；同步会撤回该账单的提醒期限。"
    }

    private func openSync(billID: String) {
        syncBillID = billID
        syncError = ""
        syncOutcome = ""
        syncActionID = ""
        syncActions = []
        syncActionsState = .loading
        Task { await loadSyncActions() }
    }

    private func closeSync() {
        syncBillID = nil
        syncError = ""
        syncOutcome = ""
        syncActionID = ""
        syncActions = []
        syncActionsState = .idle
    }

    private func loadSyncActions() async {
        syncActionsState = .loading
        guard let store = model.store else {
            syncActionsState = .failed("资料库尚未打开，无法读取行动")
            return
        }
        do {
            let loaded = try await store.actions().filter { $0.isCurrentOpenTask }
            guard !Task.isCancelled else { return }
            syncActions = loaded
            if !loaded.contains(where: { $0.id == syncActionID }) {
                syncActionID = loaded.first?.id ?? ""
            }
            syncActionsState = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            syncActionsState = .failed(error.localizedDescription)
        }
    }

    private func syncReminder() async {
        guard !syncBusy, let billID = syncBillID, let store = model.store else { return }
        guard let action = syncActions.first(where: { $0.id == syncActionID }) else {
            syncError = "请选择一个未完成的行动"
            return
        }
        syncBusy = true
        syncError = ""
        syncOutcome = ""
        do {
            let intents = try await store.actionScheduleIntents()
            let scheduleVersion = intents.filter { $0.actionID == action.id }.map(\.version).max() ?? 0
            let update = try await store.updateFinanceBillReminder(
                boundBillID: billID,
                actionID: action.id,
                expectedActionVersion: action.version,
                expectedScheduleVersion: scheduleVersion,
                anchorTimeZone: TimeZone.current.identifier)
            syncOutcome = reminderOutcome(update)
        } catch {
            syncError = "同步失败：" + error.localizedDescription
        }
        syncBusy = false
    }

    private func reminderOutcome(_ update: FinanceBillReminderUpdate) -> String {
        if update.withdrawn {
            return "已同步：该账单的提醒期限已撤回。"
        }
        return "已同步：下次提醒 " + update.desiredDue.summary
            + "；排期版本 \(update.scheduleVersionAfter)。"
    }

    // MARK: - 文本与格式

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }
}

private func recurringYuanText(_ cents: Int64) -> String {
    let negative = cents < 0
    let magnitude = cents.magnitude
    let whole = magnitude / 100
    let fraction = magnitude % 100
    let text: String
    if fraction == 0 {
        text = "\(whole)"
    } else if fraction < 10 {
        text = "\(whole).0\(fraction)"
    } else {
        text = "\(whole).\(fraction)"
    }
    return negative ? "-" + text : text
}

private func recurringKindLabel(_ kind: FinanceRecurringEventKind) -> String {
    switch kind {
    case .salary: "工资"
    case .rent: "房租"
    case .subscription: "订阅"
    case .repayment: "还款"
    case .other: "其他"
    }
}

private func recurringKindIcon(_ kind: FinanceRecurringEventKind) -> String {
    switch kind {
    case .salary: "banknote"
    case .rent: "house"
    case .subscription: "repeat"
    case .repayment: "creditcard"
    case .other: "calendar"
    }
}

private func recurringDirectionLabel(_ direction: FinanceEventDirection) -> String {
    switch direction {
    case .income: "收入"
    case .expense: "支出"
    }
}

private func recurringSourceLabel(_ source: FinanceEventSource) -> String {
    switch source {
    case .manual: "手动"
    case .plan: "计划"
    }
}