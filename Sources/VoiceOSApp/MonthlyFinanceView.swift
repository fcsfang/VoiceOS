import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceOSCore

struct MonthlyFinanceView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var model: ControlCenter

    @State private var tab: FinanceTab = .overview
    @State private var amountsHidden = false
    @State private var showingImport = false
    @State private var financeRefresh = UUID()
    @State private var cashPlan = FinanceCashPlanDraft()
    @State private var month = TimestampFormatting.monthString(Date())
    @State private var totals: FinanceMonthlyTotals?
    @State private var transactions: [FinanceTransaction] = []
    @State private var settings: FinanceMonthSettings?
    @State private var loaded = false
    @State private var loading = false
    @State private var loadError = ""

    @State private var budgetDraft = ""
    @State private var savingsDraft = ""
    @State private var settingsError = ""
    @State private var savingSettings = false

    @State private var importPhase: ImportPhase = .idle
    @State private var importCSV = ""
    @State private var importFileName = ""
    @State private var importing = false
    @State private var sampleCopied = false

    @State private var reviewSnapshot: FinanceReviewSnapshot?
    @State private var reviewPhase: ReviewPhase = .idle

    @State private var savingsOptions: [SavingsKeyResultOption] = []
    @State private var savingsOptionsLoaded = false
    @State private var selectedKeyResultID = ""
    @State private var savingsSuggestion: FinanceSavingsSuggestion?
    @State private var savingsAction: SavingsAction?
    @State private var savingsError = ""
    @State private var savingsNotice = ""

    private static let sampleCSV = """
    transaction_id,date,kind,amount,category
    demo-001,2026-11-03,expense,-42.50,餐饮
    """

    private enum ImportPhase: Equatable {
        case idle
        case checking
        case ready(FinanceImportPreflight)
        case imported(FinanceImportResult)
        case failed(String)
    }

    private enum AmountInput: Equatable {
        case empty
        case invalid
        case cents(Int64)

        var centsValue: Int64? {
            if case .cents(let cents) = self { return cents }
            return nil
        }
    }

    private struct CategorySubtotal: Identifiable {
        let category: String
        let cents: Int64
        var id: String { category }
    }

    private enum ReviewPhase: Equatable {
        case idle
        case preparing
        case preview
        case generating
        case loaded(FinanceReview)
        case failed(String)
    }

    private enum SavingsAction: Equatable {
        case generating, adopting
    }

    private struct SavingsKeyResultOption: Identifiable {
        let id: String
        let title: String
        let unit: String?
        let goalTitle: String
        var current: KeyResultCurrent?

        var unitText: String { unit.map { " " + $0 } ?? "" }
        var isCurrency: Bool { ["元", "¥", "CNY"].contains(unit ?? "") }
        func currentText(hidden: Bool) -> String {
            if hidden && isCurrency { return FinanceMoney.hiddenText }
            return (current?.numericValue ?? "—") + unitText
        }
        func menuLabel(hidden: Bool) -> String { title + " · 当前 " + currentText(hidden: hidden) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            WorkspacePageHeading(title: "财务", subtitle: currentMonthLabel) {
                HStack(spacing: 6) {
                    WorkspaceIconButton(systemImage: amountsHidden ? "eye.slash" : "eye",
                                        label: amountsHidden ? "显示金额" : "隐藏金额") {
                        amountsHidden.toggle()
                    }
                    .accessibilityIdentifier("finance.amounts.toggle")
                    .accessibilityValue(amountsHidden ? "金额已隐藏" : "金额可见")
                    WorkspaceIconButton(systemImage: "plus.circle", label: "添加账单") {
                        showingImport = true
                    }
                    .accessibilityIdentifier("finance.add")
                }
            }
            Picker("财务视图", selection: $tab) {
                ForEach(FinanceTab.allCases) { section in
                    Text(section.rawValue).tag(section)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 420)
            .accessibilityIdentifier("finance.tabs")
            .accessibilityLabel("财务视图")
            switch tab {
            case .overview:
                FinanceHomeView(model: model, tab: $tab,
                                openImport: { showingImport = true },
                                openLedger: { month = currentMonth; tab = .ledger },
                                refreshToken: financeRefresh)
            case .ledger:
                ledgerContent
            case .assets:
                FinanceAssetsView(model: model, plan: $cashPlan)
                    .financeAmountsShield(amountsHidden) { amountsHidden = false }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.financeAmountsHidden, amountsHidden)
        .task(id: month) { await loadLedger() }
        .task(id: savingsTaskKey) { await loadSavingsState() }
        .sheet(isPresented: $showingImport) { importSheet }
    }

    private var currentMonthLabel: String {
        guard let date = TimestampFormatting.monthDate(currentMonth) else { return currentMonth }
        return WorkspaceDateLabels.yearMonth(date)
    }

    @ViewBuilder private var ledgerContent: some View {
        monthSwitcher
        if loading && totals == nil {
            ProgressView("正在读取账目…").controlSize(.small)
        }
        if !loadError.isEmpty {
            HStack(alignment: .top, spacing: 10) {
                WorkspaceNoticeText(message: loadError, severity: .danger)
                Button("重试") { Task { await loadLedger() } }.controlSize(.small)
            }
        }
        statsSection
        importSection
        detailSection
        settingsSection
        financeReviewSection
        savingsKeyResultSection
    }

    private var currentMonth: String {
        TimestampFormatting.monthString(Date())
    }

    private var monthLabel: String {
        guard let date = TimestampFormatting.monthDate(month) else { return month }
        return WorkspaceDateLabels.yearMonth(date)
    }

    private var monthSwitcher: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            HStack(spacing: 10) {
                Button { shiftMonth(by: -1) } label: { Image(systemName: "chevron.left") }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .help("上一个月")
                    .accessibilityLabel("上一个月")
                Text(monthLabel)
                    .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                Button { shiftMonth(by: 1) } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .help("下一个月")
                    .accessibilityLabel("下一个月")
                if month != currentMonth {
                    Button("回到本月") {
                        settingsError = ""
                        month = currentMonth
                    }
                    .buttonStyle(.workspaceQuietCompact)
                }
                Spacer(minLength: 0)
            }
            WorkspaceStatLine(caption: "当月账目", stats: [
                .init(label: "笔交易", value: "\(transactions.count)"),
                .init(label: "笔转账（不计入收支）", value: "\(transferCount)")
            ])
        }
    }

    private var transferCount: Int {
        transactions.filter { $0.kind == .transfer }.count
    }

    private var statsSection: some View {
        WorkspaceSettingsCard(title: "当月实绩", subtitle: monthLabel) {
            WorkspaceSettingsValueRow(label: "收入", value: amountText(totals?.incomeCents), showsDivider: false)
            WorkspaceSettingsValueRow(label: "净支出", value: amountText(totals.map { -$0.expenseCents }))
            WorkspaceSettingsValueRow(label: "结余", detail: "收入 − 净支出",
                                      value: amountText(totals.map { $0.incomeCents + $0.expenseCents }),
                                      emphasized: true)
            budgetRow
            savingsRow
        }
    }

    private func amountText(_ cents: Int64?) -> String {
        cents.map { FinanceMoney.text(cents: $0, hidden: amountsHidden) } ?? "—"
    }

    @ViewBuilder private var budgetRow: some View {
        if let budget = settings?.budgetCents, let totals = totals {
            WorkspaceSettingsValueRow(label: "预算余额",
                                      detail: "月预算 " + FinanceMoney.text(cents: budget, hidden: amountsHidden),
                                      value: FinanceMoney.text(cents: budget + totals.expenseCents, hidden: amountsHidden))
        } else if loaded {
            WorkspaceSettingsValueRow(label: "预算余额", detail: "未设置月预算，可在下方填写", value: "未设置")
        } else {
            WorkspaceSettingsValueRow(label: "预算余额", value: "—")
        }
    }

    @ViewBuilder private var savingsRow: some View {
        if let goal = settings?.savingsGoalCents, goal > 0, let totals = totals {
            let balance = totals.incomeCents + totals.expenseCents
            let progress = Double(max(0, balance)) / Double(goal)
            WorkspaceSettingsValueRow(
                label: "储蓄进度",
                detail: "按当月结余计算 · " + FinanceMoney.text(cents: balance, hidden: amountsHidden)
                    + " / " + FinanceMoney.text(cents: goal, hidden: amountsHidden),
                value: "\(Int((progress * 100).rounded()))%")
        } else if loaded {
            WorkspaceSettingsValueRow(label: "储蓄进度", detail: "按当月结余计算；未设置储蓄目标", value: "未设置")
        } else {
            WorkspaceSettingsValueRow(label: "储蓄进度", value: "—")
        }
    }

    private var detailSection: some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
                transactionDisclosure
                WorkspaceListDivider()
                categoryDisclosure
            }
        }
    }

    private var transactionDisclosure: some View {
        DisclosureGroup {
            if transactions.isEmpty {
                Text(loaded ? "本月还没有交易。导入 CSV 后会出现在这里。" : "正在读取交易…")
                    .vosFont(WorkspaceText.body)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.top, WorkspaceMetrics.rowGap)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(transactions.indices, id: \.self) { index in
                        if index > 0 { WorkspaceListDivider() }
                        transactionRow(transactions[index])
                    }
                }
                .padding(.top, WorkspaceMetrics.rowGap)
            }
        } label: {
            Text("交易明细 · \(transactions.count) 笔").vosFont(WorkspaceText.rowTitle)
        }
        .tint(palette.accent)
    }

    private func transactionRow(_ transaction: FinanceTransaction) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(dayLabel(transaction.day))
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 64, alignment: .leading)
            Text(kindLabel(transaction.kind))
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .frame(width: 32, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.category).vosFont(WorkspaceText.body)
                if let detail = transaction.detail {
                    Text(detail).vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .help(detail)
                }
            }
            if transaction.kind == .transfer {
                Text("不计入收支")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.selection, in: Capsule())
            }
            Spacer(minLength: 12)
            Text(FinanceMoney.text(cents: transaction.amountCents, hidden: amountsHidden))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(transaction.kind == .transfer ? palette.tertiaryText : palette.text)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var categoryDisclosure: some View {
        let subtotals = categorySubtotals
        return DisclosureGroup {
            if subtotals.isEmpty {
                Text("没有可合计的收支类别；转账不计入。")
                    .vosFont(WorkspaceText.body)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.top, WorkspaceMetrics.rowGap)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(subtotals.indices, id: \.self) { index in
                        if index > 0 { WorkspaceListDivider() }
                        categoryRow(subtotals[index])
                    }
                }
                .padding(.top, WorkspaceMetrics.rowGap)
            }
        } label: {
            Text("类别小计 · \(subtotals.count) 类").vosFont(WorkspaceText.rowTitle)
        }
        .tint(palette.accent)
    }

    private var categorySubtotals: [CategorySubtotal] {
        var sums: [String: Int64] = [:]
        for transaction in transactions where transaction.kind != .transfer {
            sums[transaction.category, default: 0] += transaction.amountCents
        }
        return sums.map { CategorySubtotal(category: $0.key, cents: $0.value) }
            .sorted { left, right in
                abs(left.cents) == abs(right.cents) ? left.category < right.category : abs(left.cents) > abs(right.cents)
            }
    }

    private func categoryRow(_ subtotal: CategorySubtotal) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(subtotal.category).vosFont(WorkspaceText.body)
            Spacer(minLength: 12)
            Text(FinanceMoney.text(cents: subtotal.cents, hidden: amountsHidden))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var settingsSection: some View {
        WorkspaceSettingsCard(title: "预算与储蓄目标", subtitle: "按元填写，最多两位小数；留空表示清除该项设置。") {
            WorkspaceSettingsRow(title: "月预算", subtitle: currentBudgetText, showsDivider: false) {
                if amountsHidden {
                    maskedField
                } else {
                    TextField("如 3000.00", text: $budgetDraft)
                        .workspaceFieldSurface()
                        .frame(width: 150)
                        .accessibilityLabel("月预算，单位元")
                }
            }
            WorkspaceSettingsRow(title: "储蓄目标", subtitle: currentSavingsText) {
                if amountsHidden {
                    maskedField
                } else {
                    TextField("如 3000.00", text: $savingsDraft)
                        .workspaceFieldSurface()
                        .frame(width: 150)
                        .accessibilityLabel("储蓄目标，单位元")
                }
            }
            if amountsHidden {
                WorkspaceNoticeText(message: "金额已隐藏，显示金额后可编辑预算与目标。", severity: .info)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowGap)
            }
            if !settingsError.isEmpty {
                WorkspaceNoticeText(message: settingsError, severity: .danger)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowGap)
            }
            HStack {
                Spacer()
                Button(savingSettings ? "正在保存…" : "保存预算与目标") { saveSettings() }
                    .buttonStyle(.workspaceSecondary)
                    .disabled(savingSettings || amountsHidden)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private var maskedField: some View {
        Text(FinanceMoney.hiddenText)
            .vosFont(WorkspaceText.body)
            .foregroundStyle(palette.tertiaryText)
            .frame(width: 150, alignment: .trailing)
            .accessibilityLabel("金额已隐藏")
    }

    private var currentBudgetText: String {
        guard loaded else { return "读取中…" }
        guard let cents = settings?.budgetCents else { return "当前未设置" }
        return "当前 " + FinanceMoney.text(cents: cents, hidden: amountsHidden)
    }

    private var currentSavingsText: String {
        guard loaded else { return "读取中…" }
        guard let cents = settings?.savingsGoalCents else { return "当前未设置" }
        return "当前 " + FinanceMoney.text(cents: cents, hidden: amountsHidden)
    }

    private var importSection: some View {
        WorkspaceSettingsCard(title: "账单导入", subtitle: nil) {
            WorkspaceSettingsRow(title: "支付宝、微信或通用 CSV",
                                 subtitle: importFileName.isEmpty ? nil : importFileName) {
                Button("选择账单…") { chooseCSVFile() }
                    .accessibilityIdentifier("finance.import.pick")
                    .buttonStyle(.workspaceSecondary)
                    .disabled(importing || importPhase == .checking)
            }
            importStatus
            DisclosureGroup("账单格式") {
                Text("从平台导出用于个人对账的明细。如果收到压缩包，先解压再选择 CSV。")
                    .vosFont(WorkspaceText.meta)
                    .padding(.vertical, 6)
                Button(sampleCopied ? "已复制" : "复制通用 CSV 示例") { copySample() }
                    .buttonStyle(.workspaceSecondaryCompact)
                sampleBlock
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowGap)
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.pathExtension.lowercased() == "csv",
                  !importing, importPhase != .checking else { return false }
            loadCSV(at: url)
            return true
        }
    }

    private var importSheet: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("添加账单").vosFont(WorkspaceText.sectionTitle)
                    Text("支付宝、微信或通用 CSV；导入前会先预检。")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                Spacer(minLength: 12)
                WorkspaceIconButton(systemImage: "xmark", label: "关闭") { showingImport = false }
            }
            .padding(.horizontal, WorkspaceMetrics.contentPadding)
            .padding(.vertical, WorkspaceMetrics.toolbarPadding)
            WorkspaceListDivider()
            ScrollView {
                importSection
                    .padding(WorkspaceMetrics.contentPadding)
            }
        }
        .frame(minWidth: 620, minHeight: 480)
        .background(palette.canvas)
        .workspaceModalSurface()
        .workspaceResizableSheet(minimumSize: CGSize(width: 620, height: 480))
        .environment(\.financeAmountsHidden, amountsHidden)
    }

    private var sampleBlock: some View {
        Text(Self.sampleCSV)
            .vosFont(WorkspaceText.meta.size, design: .monospaced)
            .foregroundStyle(palette.secondaryText)
            .textSelection(.enabled)
            .padding(WorkspaceMetrics.controlPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.canvas, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius))
            .overlay {
                RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius).strokeBorder(palette.border, lineWidth: 1)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowGap)
    }

    @ViewBuilder private var importStatus: some View {
        switch importPhase {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("正在预检账单…")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        case .ready(let preflight):
            preflightResult(preflight)
        case .imported(let result):
            WorkspaceNoticeText(message: "导入完成：新增 \(result.insertedCount) 条，跳过重复 \(result.duplicateCount) 条。",
                                severity: .success)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowGap)
        case .failed(let message):
            WorkspaceNoticeText(message: message, severity: .danger)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func preflightResult(_ preflight: FinanceImportPreflight) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceStatLine(caption: "预检", stats: [
                .init(label: "条可导入", value: "\(preflight.importableCount)"),
                .init(label: "条重复（将跳过）", value: "\(preflight.duplicateCount)")
            ])
            if let blocking = preflight.blockingError {
                WorkspaceNoticeText(message: blocking, severity: .danger)
            }
            ForEach(Array(preflight.issues.prefix(8)), id: \.line) { issue in
                WorkspaceNoticeText(message: "第 \(issue.line) 行：" + issue.reason, severity: .warning)
            }
            if preflight.issues.count > 8 {
                Text("另有 \(preflight.issues.count - 8) 条问题未列出；修正后重新选择文件。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            }
            HStack(spacing: 12) {
                Text(preflight.canImport ? "预检通过，可以导入。" : "存在冲突或问题，修正后才能导入。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(preflight.canImport ? palette.secondaryText : palette.danger)
                Spacer(minLength: 12)
                Button(importing ? "正在导入…" : "确认导入") { confirmImport() }
                    .accessibilityIdentifier("finance.import.confirm")
                    .buttonStyle(.workspacePrimary)
                    .disabled(!preflight.canImport || importing)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    private func shiftMonth(by value: Int) {
        guard let date = TimestampFormatting.monthDate(month),
              let shifted = Calendar.current.date(byAdding: .month, value: value, to: date) else { return }
        settingsError = ""
        month = TimestampFormatting.monthString(shifted)
    }

    private func dayLabel(_ day: String) -> String {
        guard let date = TimestampFormatting.dayDate(day) else { return day }
        return WorkspaceDateLabels.monthDay(date)
    }

    private func kindLabel(_ kind: FinanceTransactionKind) -> String {
        switch kind {
        case .income: "收入"
        case .expense: "支出"
        case .refund: "退款"
        case .transfer: "转账"
        }
    }

    private func copySample() {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(Self.sampleCSV, forType: .string)
        sampleCopied = true
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            sampleCopied = false
        }
    }

    private func chooseCSVFile() {
        let panel = NSOpenPanel()
        panel.title = "选择账单 CSV"
        panel.prompt = "读取"
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText]
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            loadCSV(at: url)
        }
    }

    private func loadCSV(at url: URL) {
        importFileName = url.lastPathComponent
        let text: String
        do {
            text = try FinancePaymentStatement.decode(Data(contentsOf: url))
        } catch {
            importCSV = ""
            importPhase = .failed("无法读取账单：" + error.localizedDescription)
            return
        }
        importCSV = text
        importPhase = .checking
        Task {
            guard let store = model.store else {
                importPhase = .failed("资料库尚未打开，无法预检账单")
                return
            }
            do {
                importPhase = .ready(try await store.preflightFinanceCSV(text))
            } catch {
                importPhase = .failed("预检失败：" + error.localizedDescription)
            }
        }
    }

    private func confirmImport() {
        guard case .ready(let preflight) = importPhase, preflight.canImport, !importing else { return }
        let csv = importCSV
        importing = true
        Task {
            guard let store = model.store else {
                importPhase = .failed("资料库尚未打开，无法导入账单")
                importing = false
                return
            }
            do {
                let result = try await store.importFinanceCSV(csv)
                importPhase = .imported(result)
                importCSV = ""
                await loadLedger()
                financeRefresh = UUID()
            } catch {
                importPhase = .failed("导入失败：" + error.localizedDescription + "；现有交易保持不变。")
            }
            importing = false
        }
    }

    private func saveSettings() {
        let budget = Self.parseAmountInput(budgetDraft)
        let savings = Self.parseAmountInput(savingsDraft)
        guard budget != .invalid else {
            settingsError = "月预算需为非负金额，最多两位小数"
            return
        }
        guard savings != .invalid else {
            settingsError = "储蓄目标需为非负金额，最多两位小数"
            return
        }
        settingsError = ""
        savingSettings = true
        let requestedMonth = month
        Task {
            guard let store = model.store else {
                settingsError = "资料库尚未打开，无法保存"
                savingSettings = false
                return
            }
            do {
                try await store.setFinanceMonthSettings(month: requestedMonth, budgetCents: budget.centsValue,
                                                        savingsGoalCents: savings.centsValue)
                await loadLedger()
            } catch {
                settingsError = "保存失败：" + error.localizedDescription
            }
            savingSettings = false
        }
    }

    private static func parseAmountInput(_ text: String) -> AmountInput {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return .empty }
        guard let cents = FinanceLedger.cents(from: trimmed), cents >= 0 else { return .invalid }
        return .cents(cents)
    }

    private func editableAmount(_ cents: Int64) -> String {
        FinanceLedger.formatAmount(cents: cents).replacingOccurrences(of: ",", with: "")
    }

    private func loadLedger() async {
        let requestedMonth = month
        guard let store = model.store else {
            loadError = "资料库尚未打开，无法读取账目"
            loaded = false
            return
        }
        loading = true
        loadError = ""
        do {
            let loadedTotals = try await store.financeMonthlyTotals(inMonth: requestedMonth)
            let loadedTransactions = try await store.financeTransactions(inMonth: requestedMonth)
            let loadedSettings = try await store.financeMonthSettings(month: requestedMonth)
            let loadedSnapshot = try await store.financeReviewSnapshot(month: requestedMonth)
            guard requestedMonth == month else { return }
            totals = loadedTotals
            transactions = loadedTransactions
            settings = loadedSettings
            reviewSnapshot = loadedSnapshot
            reviewPhase = .idle
            budgetDraft = loadedSettings?.budgetCents.map { editableAmount($0) } ?? ""
            savingsDraft = loadedSettings?.savingsGoalCents.map { editableAmount($0) } ?? ""
            loaded = true
            loading = false
        } catch {
            guard requestedMonth == month else { return }
            loadError = "账目读取失败：" + error.localizedDescription
            loaded = false
            loading = false
        }
    }

    // MARK: - AI 月度回顾

    private var reviewPort: (any FinanceReviewPort)? { model.textModels?.financeReview }

    private var financeReviewSection: some View {
        WorkspaceSettingsCard(title: "AI 月度回顾",
                              subtitle: "先查看本月汇总，确认发送后才交给已配置的文本模型。") {
            if let snapshot = reviewSnapshot {
                if reviewPhase == .preview {
                    Text("将发送以下 9 项汇总：")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                        .padding(.top, WorkspaceMetrics.rowGap)
                }
                reviewSnapshotRows(snapshot)
                reviewCategoryDisclosure(snapshot)
                reviewStateArea
            } else if loadError.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取本月汇总…")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowPadding)
            } else {
                Text("本月汇总读取失败，请先用页面上方的重试恢复账目。")
                    .vosFont(WorkspaceText.body)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowPadding)
            }
        }
    }

    private func reviewSnapshotRows(_ snapshot: FinanceReviewSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceSettingsValueRow(label: "月份", value: monthLabel, showsDivider: false)
            WorkspaceSettingsValueRow(label: "收入", value: amountText(snapshot.incomeCents))
            WorkspaceSettingsValueRow(label: "净支出", value: amountText(-snapshot.expenseCents))
            WorkspaceSettingsValueRow(label: "结余", detail: "收入 − 净支出",
                                      value: amountText(snapshot.balanceCents),
                                      emphasized: true)
            WorkspaceSettingsValueRow(label: "月预算",
                                      value: snapshot.budgetCents.map { amountText($0) } ?? "未设置")
            WorkspaceSettingsValueRow(label: "预算余额", detail: "月预算 − 净支出",
                                      value: snapshot.budgetRemainderCents.map { amountText($0) } ?? "未设置")
            WorkspaceSettingsValueRow(label: "储蓄目标",
                                      value: snapshot.savingsGoalCents.map { amountText($0) } ?? "未设置")
            WorkspaceSettingsValueRow(label: "储蓄进度", detail: "结余 − 储蓄目标",
                                      value: amountText(snapshot.savingsProgressCents))
        }
    }

    private func reviewCategoryDisclosure(_ snapshot: FinanceReviewSnapshot) -> some View {
        DisclosureGroup {
            if snapshot.categories.isEmpty {
                Text("本月没有可合计的收支类别。")
                    .vosFont(WorkspaceText.body)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.top, WorkspaceMetrics.rowGap)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(snapshot.categories, id: \.name) { category in
                        let incomeText = "收 " + amountText(category.incomeCents)
                        let expenseText = "净支出 " + amountText(-category.expenseCents)
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(category.name).vosFont(WorkspaceText.body)
                            Spacer(minLength: 12)
                            Text(incomeText + " · " + expenseText)
                                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                                .foregroundStyle(palette.secondaryText)
                        }
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                        .padding(.vertical, 6)
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, WorkspaceMetrics.rowGap)
            }
        } label: {
            Text("按类别合计 · \(snapshot.categories.count) 类").vosFont(WorkspaceText.rowTitle)
        }
        .tint(palette.accent)
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    @ViewBuilder private var reviewStateArea: some View {
        switch reviewPhase {
        case .idle:
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                if reviewPort == nil {
                    WorkspaceNoticeText(message: "尚未配置文本模型；请先在设置中连接模型", severity: .warning)
                }
                HStack(spacing: 12) {
                    Text("生成前会先展示并确认将发送的汇总。")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 12)
                    Button("生成 AI 回顾") { prepareReviewPreview() }
                        .buttonStyle(.workspacePrimary)
                        .disabled(reviewPort == nil)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        case .preparing:
            reviewingRow("正在准备发送预览…")
        case .preview:
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                if amountsHidden {
                    WorkspaceNoticeText(message: "金额已隐藏；发送的仍是本机实际汇总。", severity: .info)
                }
                WorkspaceNoticeText(message: "仅发送以上汇总，逐笔账单留在本机。", severity: .info)
                HStack(spacing: 12) {
                    Spacer(minLength: 12)
                    Button("取消") { reviewPhase = .idle }
                        .buttonStyle(.workspaceQuiet)
                    Button("确认发送") { startReviewGeneration() }
                        .buttonStyle(.workspacePrimary)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        case .generating:
            reviewingRow("正在生成回顾…")
        case .loaded(let review):
            reviewResult(review)
        case .failed(let message):
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                WorkspaceNoticeText(message: message, severity: .danger)
                HStack(spacing: 12) {
                    Spacer(minLength: 12)
                    Button("重试") { prepareReviewPreview() }
                        .buttonStyle(.workspacePrimary)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func reviewingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    @ViewBuilder private func reviewResult(_ review: FinanceReview) -> some View {
        if amountsHidden {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                Text("金额已隐藏时暂不显示 AI 回顾。显示金额后可查看本次生成内容。")
                    .vosFont(WorkspaceText.body)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 12) {
                    Spacer(minLength: 12)
                    Button("重新生成") { prepareReviewPreview() }
                        .buttonStyle(.workspaceQuietCompact)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(review.summary)
                    .vosFont(WorkspaceText.body)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                if !review.highlights.isEmpty {
                    reviewItemList(title: "值得关注", items: review.highlights)
                }
                if !review.nextSteps.isEmpty {
                    reviewItemList(title: "下一步", items: review.nextSteps)
                }
                HStack(spacing: 12) {
                    Text("AI 生成，仅供回顾参考。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                    Spacer(minLength: 12)
                    Button("重新生成") { prepareReviewPreview() }
                        .buttonStyle(.workspaceQuietCompact)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func reviewItemList(title: String, items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
                .foregroundStyle(palette.secondaryText)
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("\(index + 1).")
                        .vosFont(WorkspaceText.meta, monospacedDigit: true)
                        .foregroundStyle(palette.tertiaryText)
                    Text(item)
                        .vosFont(WorkspaceText.body)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func prepareReviewPreview() {
        guard let store = model.store else {
            reviewPhase = .failed("资料库尚未打开，无法生成回顾")
            return
        }
        let requestedMonth = month
        reviewPhase = .preparing
        Task {
            do {
                let snapshot = try await store.financeReviewSnapshot(month: requestedMonth)
                guard requestedMonth == month else { return }
                reviewSnapshot = snapshot
                reviewPhase = .preview
            } catch {
                guard requestedMonth == month else { return }
                reviewPhase = .failed("读取本月汇总失败：" + error.localizedDescription)
            }
        }
    }

    private func startReviewGeneration() {
        guard let store = model.store else {
            reviewPhase = .failed("资料库尚未打开，无法生成回顾")
            return
        }
        guard let port = reviewPort else {
            reviewPhase = .failed("尚未配置文本模型；请先在设置中连接模型")
            return
        }
        let requestedMonth = month
        reviewPhase = .generating
        Task {
            do {
                let review = try await store.generateFinanceReview(month: requestedMonth, using: port)
                guard requestedMonth == month else { return }
                reviewPhase = .loaded(review)
            } catch {
                guard requestedMonth == month else { return }
                reviewPhase = .failed("生成失败：" + error.localizedDescription)
            }
        }
    }

    // MARK: - 储蓄关键结果

    private var savingsTaskKey: String { month + "|" + selectedKeyResultID }

    private var selectedSavingsOption: SavingsKeyResultOption? {
        savingsOptions.first { $0.id == selectedKeyResultID }
    }

    private var savingsKeyResultSection: some View {
        WorkspaceSettingsCard(title: "储蓄关键结果",
                              subtitle: "按当月结余计算；采纳后写入所选关键结果的进展历史，再次生成可刷新或更正。") {
            if model.store == nil {
                WorkspaceNoticeText(message: "资料库尚未打开，无法读取关键结果", severity: .warning)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowGap)
            } else if !savingsOptionsLoaded {
                VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("正在读取数值关键结果…")
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(palette.secondaryText)
                    }
                    savingsFeedback
                    if !savingsError.isEmpty {
                        Button("重试读取") { Task { await loadSavingsState() } }
                            .buttonStyle(.workspaceSecondaryCompact)
                            .accessibilityLabel("重试读取储蓄建议")
                    }
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowPadding)
            } else if savingsOptions.isEmpty {
                VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                    Text("还没有可选的数值关键结果。请先在目标详情中创建一个以人民币计量的数值关键结果，再回到这里按当月结余生成储蓄建议。")
                        .vosFont(WorkspaceText.body)
                        .foregroundStyle(palette.secondaryText)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                    savingsFeedback
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowPadding)
            } else {
                savingsKeyResultPicker
                savingsSuggestionArea
            }
        }
    }

    private var savingsKeyResultPicker: some View {
        WorkspaceSettingsRow(title: "关键结果",
                             subtitle: selectedSavingsOption.map { "目标「\($0.goalTitle)」 · 当前 \($0.currentText(hidden: amountsHidden))" },
                             showsDivider: false) {
            Picker("关键结果", selection: $selectedKeyResultID) {
                ForEach(savingsOptions) { option in
                    Text(option.menuLabel(hidden: amountsHidden)).tag(option.id)
                }
            }
            .labelsHidden()
            .pickerStyle(.menu)
            .accessibilityLabel("储蓄关键结果")
        }
    }

    private var savingsSuggestionArea: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceListDivider()
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                if let suggestion = savingsSuggestion {
                    savingsSuggestionRow(suggestion)
                } else {
                    Text("还没有为这个关键结果生成建议。")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                savingsFeedback
                HStack(spacing: 12) {
                    Text("按当月结余计算")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.tertiaryText)
                    Spacer(minLength: 12)
                    if let suggestion = savingsSuggestion, suggestion.state == .pending {
                        Button(savingsAction == .adopting ? "正在采纳…" : "采纳") {
                            adoptSavingsSuggestion(suggestion)
                        }
                        .buttonStyle(.workspacePrimary)
                        .disabled(savingsAction != nil)
                        .accessibilityLabel("采纳储蓄建议")
                    }
                    Button(savingsAction == .generating ? "正在生成…" : "生成储蓄建议") {
                        generateSavingsSuggestion()
                    }
                    .buttonStyle(.workspaceSecondary)
                    .disabled(savingsAction != nil || selectedKeyResultID.isEmpty)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private func savingsSuggestionRow(_ suggestion: FinanceSavingsSuggestion) -> some View {
        let text = savingsStateText(suggestion)
        return Text(text)
            .vosFont(WorkspaceText.body, monospacedDigit: true)
            .foregroundStyle(suggestion.state == .dismissed ? palette.secondaryText : palette.text)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityLabel(text)
    }

    private func savingsStateText(_ suggestion: FinanceSavingsSuggestion) -> String {
        let amount = FinanceMoney.yuanPhrase(cents: suggestion.amountCents, hidden: amountsHidden)
        switch suggestion.state {
        case .pending:
            return suggestion.correctsProgressID == nil ? "按当月结余计算：" + amount : "账本更新，更正为 " + amount
        case .adopted:
            return "已采纳到关键结果历史（" + amount + "）"
        case .dismissed:
            return "这次建议已忽略；再次生成不会恢复"
        }
    }

    @ViewBuilder private var savingsFeedback: some View {
        if !savingsError.isEmpty {
            WorkspaceNoticeText(message: savingsError, severity: .danger)
        }
        if !savingsNotice.isEmpty {
            WorkspaceNoticeText(message: savingsNotice, severity: .success)
        }
    }

    private func generateSavingsSuggestion() {
        guard let store = model.store else {
            savingsError = "资料库尚未打开，无法生成建议"
            return
        }
        let keyResultID = selectedKeyResultID
        guard !keyResultID.isEmpty else { return }
        let requestedMonth = month
        savingsAction = .generating
        savingsError = ""
        savingsNotice = ""
        Task {
            do {
                let suggestion = try await store.suggestFinanceSavings(month: requestedMonth, keyResultID: keyResultID)
                if requestedMonth == month, keyResultID == selectedKeyResultID {
                    savingsSuggestion = suggestion
                }
            } catch {
                if requestedMonth == month, keyResultID == selectedKeyResultID {
                    savingsError = "生成储蓄建议失败：" + error.localizedDescription
                }
            }
            savingsAction = nil
        }
    }

    private func adoptSavingsSuggestion(_ suggestion: FinanceSavingsSuggestion) {
        guard let store = model.store else {
            savingsError = "资料库尚未打开，无法采纳"
            return
        }
        let requestedMonth = month
        savingsAction = .adopting
        savingsError = ""
        savingsNotice = ""
        Task {
            do {
                try await store.adoptFinanceSavingsSuggestion(id: suggestion.id)
            } catch {
                if requestedMonth == month {
                    savingsError = "采纳失败：" + error.localizedDescription
                }
                savingsAction = nil
                return
            }
            do {
                let refreshed = try await store.financeSavingsSuggestion(month: requestedMonth,
                                                                         keyResultID: suggestion.keyResultID)
                let current = try await store.currentValue(keyResultID: suggestion.keyResultID)
                guard requestedMonth == month else { savingsAction = nil; return }
                savingsSuggestion = refreshed
                if let index = savingsOptions.firstIndex(where: { $0.id == suggestion.keyResultID }) {
                    savingsOptions[index].current = current
                }
                let title = savingsOptions.first { $0.id == suggestion.keyResultID }?.title ?? "关键结果"
                savingsNotice = "已采纳：" + FinanceMoney.yuanPhrase(cents: suggestion.amountCents,
                                                                    hidden: amountsHidden)
                    + "计入「" + title + "」的进展历史。"
            } catch {
                if requestedMonth == month {
                    savingsError = "建议已采纳，但刷新状态失败：" + error.localizedDescription
                }
            }
            savingsAction = nil
        }
    }

    private func loadSavingsState() async {
        guard let store = model.store else {
            savingsError = "资料库尚未打开，无法读取关键结果"
            return
        }
        let requestedMonth = month
        savingsError = ""
        savingsNotice = ""
        if !savingsOptionsLoaded {
            do {
                var options: [SavingsKeyResultOption] = []
                for goal in try await store.openGoals() {
                    for result in try await store.keyResults(goalID: goal.id)
                    where result.kind == .numeric && result.archivedAt == nil {
                        options.append(SavingsKeyResultOption(
                            id: result.id, title: result.title, unit: result.unit, goalTitle: goal.title,
                            current: try await store.currentValue(keyResultID: result.id)))
                    }
                }
                guard requestedMonth == month else { return }
                savingsOptions = options
                savingsOptionsLoaded = true
                if !options.contains(where: { $0.id == selectedKeyResultID }) {
                    selectedKeyResultID = options.first?.id ?? ""
                }
            } catch {
                guard requestedMonth == month else { return }
                savingsError = "读取关键结果失败：" + error.localizedDescription
                return
            }
        }
        let keyResultID = selectedKeyResultID
        guard !keyResultID.isEmpty else {
            savingsSuggestion = nil
            return
        }
        do {
            let suggestion = try await store.financeSavingsSuggestion(month: requestedMonth, keyResultID: keyResultID)
            guard requestedMonth == month, keyResultID == selectedKeyResultID else { return }
            savingsSuggestion = suggestion
        } catch {
            guard requestedMonth == month, keyResultID == selectedKeyResultID else { return }
            savingsError = "读取储蓄建议失败：" + error.localizedDescription
        }
    }
}