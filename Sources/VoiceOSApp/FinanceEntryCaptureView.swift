import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceOSCore
import VoiceOSPlatform

struct FinanceEntryCaptureView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var accounts: [FinanceAccount] = []
    @State private var accountsNotice: CaptureNotice?
    @State private var voiceText = ""
    @State private var screenshotMode: ScreenshotMode = .auto
    @State private var recognizedText = ""
    @State private var imageName = ""
    @State private var imageBusy = false
    @State private var inputNotice: CaptureNotice?
    @State private var parseIssues: [FinanceEntryParseIssue] = []
    @State private var form: EntryForm?
    @State private var draft: FinanceRecurringEventDraft?
    @State private var result: CaptureNotice?
    @State private var confirming = false
    @State private var creatingDraft = false

    private let phoneItem: FinancePhoneItem?
    private let finished: () -> Void

    init(model: ControlCenter, amountHidden: Bool = false, phoneItem: FinancePhoneItem? = nil,
         finished: @escaping () -> Void = {}) {
        self.phoneItem = phoneItem
        self.finished = finished
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            if let accountsNotice {
                WorkspaceNoticeText(message: accountsNotice.message, severity: accountsNotice.severity)
            }
            captureCard
            if let formBinding {
                candidateCard(formBinding)
            }
            if let draft {
                recurringDraftCard(draft)
            }
            if let result {
                WorkspaceNoticeText(message: result.message, severity: result.severity)
                    .accessibilityIdentifier("finance.entry.result")
            }
        }
        .task {
            await reloadAccounts()
            if let phoneItem { await recognize(phoneItem.url) }
        }
        .onChange(of: model.store != nil) { _, ready in
            if ready {
                Task { await reloadAccounts() }
            }
        }
    }

    private var formBinding: Binding<EntryForm>? {
        guard form != nil else { return nil }
        return Binding(get: { self.form! }, set: { self.form = $0 })
    }

    private var captureCard: some View {
        WorkspaceSettingsCard(
            title: "补录",
            subtitle: "把语音转写或截图变成待核对的账单。工资、房租与订阅只生成周期款项，不写普通交易。") {
            VStack(alignment: .leading, spacing: 10) {
                if phoneItem == nil {
                    voiceSection
                    WorkspaceListDivider()
                }
                screenshotSection
                if let inputNotice {
                    WorkspaceNoticeText(message: inputNotice.message, severity: inputNotice.severity)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                if !parseIssues.isEmpty {
                    WorkspaceNoticeText(
                        message: "解析失败：" + parseIssues.map(\.message).joined(separator: "；"),
                        severity: .warning)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
            }
        }
    }

    private var voiceSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("语音转写")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
            TextEditor(text: $voiceText)
                .vosFont(WorkspaceText.body)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 64, maxHeight: 96)
                .workspaceEditorSurface()
                .accessibilityLabel("语音转写文本")
                .accessibilityIdentifier("finance.entry.text")
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button("生成候选") { parseVoice() }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .disabled(entryText(voiceText) == nil)
                    .accessibilityIdentifier("finance.entry.parseVoice")
                Text("如「今天午饭花了 28 元」。日期以今天为参考，「昨天」与「6月1日」也能识别。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private var screenshotSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Text("截图识别")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Spacer(minLength: 12)
                Picker("截图类型", selection: $screenshotMode) {
                    ForEach(ScreenshotMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .accessibilityLabel("截图类型")
                .accessibilityIdentifier("finance.entry.mode")
            }
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Button(imageBusy ? "正在识别…" : "选择截图…", systemImage: "photo") {
                    chooseImage()
                }
                .buttonStyle(.workspaceSecondaryCompact)
                .disabled(imageBusy || phoneItem != nil)
                .accessibilityIdentifier("finance.entry.pickImage")
                if !imageName.isEmpty {
                    Text(imageName)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                        .help(imageName)
                }
                if !recognizedText.isEmpty {
                    Button("重新解析") { parseScreenshotText() }
                        .buttonStyle(.workspaceQuietCompact)
                        .disabled(imageBusy)
                }
            }
            if recognizedText.isEmpty {
                Text("选择余额或消费截图后在本机识别；自动判断失败时切换到「余额」或「消费」再解析。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    Text("识别文字")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    Text(recognizedText)
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.text)
                        .lineLimit(6)
                        .textSelection(.enabled)
                        .help(recognizedText)
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.canvas,
                            in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
                .overlay {
                    RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                        .strokeBorder(palette.border, lineWidth: 1)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func candidateCard(_ form: Binding<EntryForm>) -> some View {
        let reasons = form.wrappedValue.validationReasons
        let badges = confidenceBadges(form.wrappedValue)
        return WorkspaceSettingsCard(
            title: "候选审查",
            subtitle: "核对逐字段置信，修正后确认写入；解析仍未填的字段会标出。") {
            VStack(alignment: .leading, spacing: 10) {
                rawTextBlock(form.wrappedValue)
                WorkspaceFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                    ForEach(badges) { badge in
                        WorkspaceBadge(text: badge.text, tone: badge.tone)
                    }
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                if !reasons.isEmpty {
                    WorkspaceNoticeText(
                        message: "确认前必须补全：" + reasons.joined(separator: "、"),
                        severity: .warning)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                if form.wrappedValue.mode == .transaction,
                   let hint = form.wrappedValue.recurringHint {
                    WorkspaceNoticeText(
                        message: "按用途会生成「" + entryRecurringKindLabel(hint)
                            + "」周期款项草稿，不写普通交易。",
                        severity: .info)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                candidateFields(form)
                WorkspaceListDivider()
                candidateFooter(form)
            }
        }
    }

    private func rawTextBlock(_ form: EntryForm) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("原始文本")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.secondaryText)
                WorkspaceBadge(text: entrySourceLabel(form.source), tone: .neutral)
            }
            Text(form.rawText)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.text)
                .lineLimit(4)
                .textSelection(.enabled)
                .help(form.rawText)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.top, WorkspaceMetrics.rowPadding)
    }

    private func candidateFields(_ form: Binding<EntryForm>) -> some View {
        let value = form.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 170), spacing: WorkspaceMetrics.groupGap,
                                   alignment: .topLeading)],
                alignment: .leading, spacing: 10) {
                fieldColumn("账户", state: fieldState(value, .account)) {
                    accountPicker(form)
                }
                fieldColumn("金额（元）", state: value.amountInvalid ? .invalid : .normal) {
                    TextField("如 28.00", text: form.amountText)
                        .workspaceFieldSurface()
                        .accessibilityLabel("候选金额，单位元")
                        .accessibilityIdentifier("finance.entry.candidate.amount")
                }
                if value.mode == .transaction {
                    fieldColumn("类型", state: .normal) {
                        kindPicker(form)
                    }
                    if value.kind == .transfer {
                        fieldColumn("转账方向", state: value.direction == nil ? .missing : .normal) {
                            directionPicker(form)
                        }
                    }
                }
                fieldColumn("日期", state: dayFieldState(value)) {
                    TextField("YYYY-MM-DD", text: form.dayText)
                        .workspaceFieldSurface()
                        .accessibilityLabel("候选日期")
                        .accessibilityIdentifier("finance.entry.candidate.day")
                }
                if value.mode == .transaction {
                    fieldColumn("用途", state: entryText(value.purpose) == nil ? .missing : .normal) {
                        TextField("如 午饭", text: form.purpose)
                            .workspaceFieldSurface()
                            .accessibilityLabel("候选用途")
                            .accessibilityIdentifier("finance.entry.candidate.purpose")
                    }
                    fieldColumn("备注", state: .normal) {
                        TextField("可选", text: form.note)
                            .workspaceFieldSurface()
                            .accessibilityLabel("候选备注")
                    }
                }
            }
            if value.mode == .balance, let hint = value.accountHint, value.accountID == nil {
                Text("识别到账户「" + hint + "」，请选择对应账户。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func candidateFooter(_ form: Binding<EntryForm>) -> some View {
        HStack(spacing: 8) {
            Button("放弃候选") { discardCandidate() }
                .buttonStyle(.workspaceQuiet)
                .accessibilityIdentifier("finance.entry.discard")
            Spacer(minLength: 12)
            Button(confirming ? "正在确认…" : "确认写入") {
                Task { await confirm(form.wrappedValue) }
            }
            .buttonStyle(.workspacePrimary)
            .disabled(confirming || !form.wrappedValue.isConfirmable)
            .accessibilityIdentifier("finance.entry.confirm")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func accountPicker(_ form: Binding<EntryForm>) -> some View {
        Picker("账户", selection: form.accountID) {
            Text("请选择").tag(Optional<String>.none)
            ForEach(accounts) { account in
                Text(account.name + " · " + account.currency).tag(Optional(account.id))
            }
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityLabel("候选账户")
        .accessibilityIdentifier("finance.entry.candidate.account")
    }

    private func kindPicker(_ form: Binding<EntryForm>) -> some View {
        Picker("类型", selection: Binding(
            get: { form.wrappedValue.kind },
            set: { kind in
                form.wrappedValue.kind = kind
                if kind != .transfer {
                    form.wrappedValue.direction = nil
                }
            })) {
            Text("支出").tag(FinanceEntryCandidateKind.expense)
            Text("收入").tag(FinanceEntryCandidateKind.income)
            Text("转账").tag(FinanceEntryCandidateKind.transfer)
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityLabel("候选类型")
    }

    private func directionPicker(_ form: Binding<EntryForm>) -> some View {
        Picker("转账方向", selection: form.direction) {
            Text("请选择").tag(Optional<FinanceEntryTransferDirection>.none)
            Text("转出").tag(Optional(FinanceEntryTransferDirection.outgoing))
            Text("转入").tag(Optional(FinanceEntryTransferDirection.incoming))
        }
        .labelsHidden()
        .pickerStyle(.menu)
        .accessibilityLabel("转账方向")
    }

    private func fieldColumn<Content: View>(_ title: String, state: FieldState,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                Text(title)
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(state == .normal ? palette.secondaryText : palette.warning)
                if let badge = state.badge {
                    WorkspaceBadge(text: badge, tone: .warning)
                }
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fieldState(_ form: EntryForm, _ field: FinanceEntryCandidateField) -> FieldState {
        form.missingFields.contains(field) ? .missing : .normal
    }

    private func dayFieldState(_ form: EntryForm) -> FieldState {
        if entryText(form.dayText) == nil { return .missing }
        return form.day == nil ? .invalid : .normal
    }

    private func confidenceBadges(_ form: EntryForm) -> [ConfidenceBadge] {
        let missing = form.missingFields
        var badges = [
            confidenceBadge(id: "account", label: "账户",
                            confidence: form.confidence.account,
                            missing: missing.contains(.account)),
            confidenceBadge(id: "amount", label: "金额",
                            confidence: form.confidence.amount,
                            missing: form.amountInvalid),
        ]
        if form.mode == .transaction {
            badges.append(confidenceBadge(id: "kind", label: "类型",
                                          confidence: form.confidence.kind,
                                          missing: false))
            if form.kind == .transfer && form.direction == nil {
                badges.append(ConfidenceBadge(id: "direction", text: "转账方向缺失", tone: .warning))
            }
        }
        badges.append(confidenceBadge(id: "day", label: "日期",
                                      confidence: form.confidence.day,
                                      missing: form.day == nil))
        if form.mode == .transaction {
            badges.append(confidenceBadge(id: "purpose", label: "用途",
                                          confidence: form.confidence.purpose,
                                          missing: entryText(form.purpose) == nil))
        }
        return badges
    }

    private func confidenceBadge(id: String, label: String,
                                 confidence: FinanceEntryConfidence?,
                                 missing: Bool) -> ConfidenceBadge {
        if missing {
            return ConfidenceBadge(id: id, text: label + "缺失", tone: .warning)
        }
        guard let confidence else {
            return ConfidenceBadge(id: id, text: label, tone: .neutral)
        }
        let tone: WorkspaceBadge.Tone
        switch confidence {
        case .high: tone = .success
        case .medium: tone = .neutral
        case .low: tone = .warning
        }
        return ConfidenceBadge(id: id,
                               text: label + " " + entryConfidenceLabel(confidence),
                               tone: tone)
    }

    private func recurringDraftCard(_ draft: FinanceRecurringEventDraft) -> some View {
        WorkspaceSettingsCard(
            title: "周期款项草稿",
            subtitle: "工资、房租与订阅只生成周期款项，不写普通交易；创建后可到「规划」页同步提醒。") {
            VStack(alignment: .leading, spacing: 8) {
                draftRow("名称", draft.name)
                draftRow("种类", entryRecurringKindLabel(draft.kind))
                draftRow("方向", entryRecurringDirectionLabel(draft.direction))
                draftRow("金额", FinanceMoney.currencyText(cents: draft.amountCents,
                                                         currency: draft.currency,
                                                         hidden: amountHidden))
                draftRow("每月日期", "每月 " + String(draft.dayOfMonth) + " 日")
                draftRow("开始日", draft.startDay)
                if let accountID = draft.accountID {
                    draftRow("账户", accounts.first { $0.id == accountID }?.name ?? accountID)
                }
                HStack {
                    Spacer(minLength: 12)
                    Button(creatingDraft ? "正在创建…" : "创建周期款项") {
                        Task { await createRecurring(draft) }
                    }
                    .buttonStyle(.workspacePrimary)
                    .disabled(creatingDraft)
                    .accessibilityIdentifier("finance.entry.recurring.create")
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private func draftRow(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 12)
            Text(value)
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .accessibilityElement(children: .combine)
    }

    private func reloadAccounts() async {
        guard let store = model.store else {
            accounts = []
            accountsNotice = CaptureNotice(
                message: "资料库尚未打开，无法读取账户；打开资料库后再确认写入。",
                severity: .warning)
            return
        }
        do {
            let loaded = try await store.financeAccounts()
            accounts = loaded.filter { $0.status == .active }
            accountsNotice = accounts.isEmpty
                ? CaptureNotice(message: "还没有进行中的账户。先在「资产」中新建账户，再确认补录。",
                                severity: .warning)
                : nil
        } catch {
            accounts = []
            accountsNotice = CaptureNotice(message: "账户读取失败：" + error.localizedDescription,
                                           severity: .danger)
        }
    }

    private func parseVoice() {
        clearCandidate()
        let outcome = FinanceEntryCandidates.parseVoice(
            voiceText, referenceDay: TimestampFormatting.dayString(Date()))
        apply(outcome)
    }

    private func parseScreenshotText() {
        guard !recognizedText.isEmpty else {
            inputNotice = CaptureNotice(message: "先用「选择截图」识别一张图片。", severity: .warning)
            return
        }
        clearCandidate()
        let outcome = FinanceEntryCandidates.parseScreenshot(
            recognizedText,
            kind: screenshotMode.kind,
            referenceDay: TimestampFormatting.dayString(phoneItem?.date ?? Date()),
            accounts: accounts, now: phoneItem?.date ?? Date(),
            id: phoneItem?.id ?? UUID().uuidString)
        apply(outcome, isScreenshot: true)
    }

    private func apply(_ outcome: FinanceEntryParseOutcome, isScreenshot: Bool = false) {
        inputNotice = nil
        parseIssues = []
        result = nil
        switch outcome {
        case .candidate(let candidate):
            form = EntryForm(candidate: candidate)
            draft = nil
        case .failure(let failure):
            form = nil
            parseIssues = failure.issues
            if isScreenshot, failure.issues.contains(.unrecognizedScreenshot) {
                inputNotice = CaptureNotice(
                    message: "无法自动判断截图类型。请选择「余额」或「消费」后点「重新解析」。",
                    severity: .warning)
            }
        }
    }

    private func clearCandidate() {
        form = nil
        draft = nil
        result = nil
        parseIssues = []
        inputNotice = nil
    }

    private func discardCandidate() {
        form = nil
        draft = nil
        result = nil
        parseIssues = []
        inputNotice = nil
    }

    private func chooseImage() {
        inputNotice = nil
        let panel = NSOpenPanel()
        panel.title = "选择余额或消费截图"
        panel.prompt = "识别"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in await recognize(url) }
        }
    }

    private func recognize(_ url: URL) async {
        guard !imageBusy else { return }
        imageBusy = true
        imageName = url.lastPathComponent
        inputNotice = nil
        do {
            let text = try await ImageOCR.recognize(fileURL: url)
            recognizedText = text
            parseScreenshotText()
        } catch {
            recognizedText = ""
            inputNotice = CaptureNotice(message: "图片识别失败：" + error.localizedDescription,
                                        severity: .danger)
        }
        imageBusy = false
    }

    private func confirm(_ form: EntryForm) async {
        guard !confirming else { return }
        guard let candidate = form.makeCandidate() else {
            inputNotice = CaptureNotice(message: "候选字段还不完整，请先补全。", severity: .warning)
            return
        }
        guard let store = model.store else {
            result = CaptureNotice(message: "资料库尚未打开，无法确认写入。", severity: .danger)
            return
        }
        confirming = true
        do {
            let confirmation = try await store.confirmFinanceEntryCandidate(candidate)
            switch confirmation {
            case .createdTransaction(let transactionID):
                finished()
                self.form = nil
                draft = nil
                result = CaptureNotice(message: "已记录交易。交易标识：" + transactionID,
                                       severity: .success)
            case .mergedTransaction(let transactionID, let noteEditID):
                finished()
                self.form = nil
                draft = nil
                var message = "已与同日同额账单汇合，备注已补充。交易标识：" + transactionID
                if noteEditID != nil {
                    message += "；已留下纠错记录。"
                }
                result = CaptureNotice(message: message, severity: .success)
            case .balanceRecorded(let accountID, let observationID):
                finished()
                self.form = nil
                draft = nil
                let name = accounts.first { $0.id == accountID }?.name ?? accountID
                result = CaptureNotice(
                    message: "余额观测已记录。账户：" + name + "；观测标识：" + observationID,
                    severity: .success)
            case .recurring(let recurringDraft):
                self.form = nil
                self.draft = recurringDraft
                result = nil
            }
        } catch {
            result = CaptureNotice(message: "确认失败：" + error.localizedDescription,
                                   severity: .danger)
        }
        confirming = false
    }

    private func createRecurring(_ draft: FinanceRecurringEventDraft) async {
        guard !creatingDraft else { return }
        guard let store = model.store else {
            result = CaptureNotice(message: "资料库尚未打开，无法创建周期款项。", severity: .danger)
            return
        }
        creatingDraft = true
        do {
            let event = try await store.createFinanceRecurringEvent(draft)
            self.draft = nil
            finished()
            result = CaptureNotice(
                message: "周期款项「" + event.name + "」已创建。可到「规划」页同步提醒。",
                severity: .success)
        } catch {
            result = CaptureNotice(message: "创建周期款项失败：" + error.localizedDescription,
                                   severity: .danger)
        }
        creatingDraft = false
    }
}

private struct CaptureNotice {
    let message: String
    let severity: WorkspaceNoticeText.Severity
}

private struct ConfidenceBadge: Identifiable {
    let id: String
    let text: String
    let tone: WorkspaceBadge.Tone
}

private enum FieldState {
    case normal, missing, invalid

    var badge: String? {
        switch self {
        case .normal: nil
        case .missing: "缺失"
        case .invalid: "待修正"
        }
    }
}

private enum ScreenshotMode: String, CaseIterable {
    case auto, balance, transaction

    var label: String {
        switch self {
        case .auto: "自动"
        case .balance: "余额"
        case .transaction: "消费"
        }
    }

    var kind: FinanceEntryScreenshotKind? {
        switch self {
        case .auto: nil
        case .balance: .balance
        case .transaction: .transaction
        }
    }
}

private struct EntryForm {
    enum Mode {
        case transaction, balance
    }

    var mode: Mode
    var id: String
    var source: FinanceEntryCandidateSource
    var rawText: String
    var createdAt: String
    var confidence: FinanceEntryFieldConfidence
    var accountID: String?
    var accountHint: String?
    var amountText: String
    var kind: FinanceEntryCandidateKind
    var direction: FinanceEntryTransferDirection?
    var dayText: String
    var purpose: String
    var note: String

    init(candidate: FinanceEntryCandidate) {
        switch candidate {
        case .transaction(let transaction):
            mode = .transaction
            id = transaction.id
            source = transaction.source
            rawText = transaction.rawText
            createdAt = transaction.createdAt
            confidence = transaction.confidence
            accountID = transaction.accountID
            accountHint = nil
            amountText = entryYuanText(transaction.amountCents)
            kind = transaction.kind
            direction = transaction.transferDirection
            dayText = transaction.day ?? ""
            purpose = transaction.purpose ?? ""
            note = transaction.note ?? ""
        case .balance(let balance):
            mode = .balance
            id = balance.id
            source = balance.source
            rawText = balance.rawText
            createdAt = balance.createdAt
            confidence = balance.confidence
            accountID = balance.accountID
            accountHint = balance.accountHint
            amountText = entryYuanText(balance.amountCents)
            // 余额候选没有收支类型与转账方向，占位值不参与余额写入。
            kind = .expense
            direction = nil
            dayText = balance.day ?? ""
            purpose = ""
            note = ""
        }
    }

    var day: String? {
        guard let text = entryText(dayText),
              let date = TimestampFormatting.dayDate(text),
              TimestampFormatting.dayString(date) == text else { return nil }
        return text
    }

    var amountCents: Int64? {
        FinanceLedger.cents(from: amountText)
    }

    var amountInvalid: Bool {
        guard let cents = amountCents else { return true }
        return mode == .transaction && cents <= 0
    }

    var missingFields: [FinanceEntryCandidateField] {
        var fields: [FinanceEntryCandidateField] = []
        if accountID == nil { fields.append(.account) }
        if day == nil { fields.append(.day) }
        if mode == .transaction && entryText(purpose) == nil { fields.append(.purpose) }
        return fields
    }

    var validationReasons: [String] {
        var reasons: [String] = []
        if accountID == nil { reasons.append("账户") }
        if entryText(dayText) == nil {
            reasons.append("日期")
        } else if day == nil {
            reasons.append("日期格式")
        }
        switch mode {
        case .balance:
            if amountCents == nil { reasons.append("金额") }
        case .transaction:
            if let cents = amountCents {
                if cents <= 0 { reasons.append("金额（应大于零）") }
            } else {
                reasons.append("金额")
            }
            if kind == .transfer && direction == nil { reasons.append("转账方向") }
            if entryText(purpose) == nil { reasons.append("用途") }
        }
        return reasons
    }

    var isConfirmable: Bool {
        validationReasons.isEmpty
    }

    var recurringHint: FinanceRecurringEventKind? {
        guard mode == .transaction else { return nil }
        return FinanceTransactionCandidate(
            id: id, source: source, rawText: rawText, createdAt: createdAt,
            accountID: accountID, amountCents: amountCents ?? 0, kind: kind,
            transferDirection: direction, day: day, purpose: entryText(purpose),
            note: entryText(note), confidence: confidence).recurringKindHint
    }

    func makeCandidate() -> FinanceEntryCandidate? {
        guard isConfirmable, let amountCents, let day else { return nil }
        switch mode {
        case .transaction:
            return .transaction(FinanceTransactionCandidate(
                id: id, source: source, rawText: rawText, createdAt: createdAt,
                accountID: accountID, amountCents: amountCents, kind: kind,
                transferDirection: kind == .transfer ? direction : nil,
                day: day, purpose: entryText(purpose), note: entryText(note),
                confidence: confidence))
        case .balance:
            return .balance(FinanceBalanceCandidate(
                id: id, source: source, rawText: rawText, createdAt: createdAt,
                accountID: accountID, accountHint: accountHint,
                amountCents: amountCents, day: day, confidence: confidence))
        }
    }
}

private func entryText(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func entryYuanText(_ cents: Int64) -> String {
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

private func entrySourceLabel(_ source: FinanceEntryCandidateSource) -> String {
    switch source {
    case .voice: "语音"
    case .screenshot: "截图"
    }
}

private func entryConfidenceLabel(_ confidence: FinanceEntryConfidence) -> String {
    switch confidence {
    case .high: "高"
    case .medium: "中"
    case .low: "低"
    }
}

private func entryRecurringKindLabel(_ kind: FinanceRecurringEventKind) -> String {
    switch kind {
    case .salary: "工资"
    case .rent: "房租"
    case .subscription: "订阅"
    case .repayment: "还款"
    case .other: "其他"
    }
}

private func entryRecurringDirectionLabel(_ direction: FinanceEventDirection) -> String {
    switch direction {
    case .income: "收入"
    case .expense: "支出"
    }
}