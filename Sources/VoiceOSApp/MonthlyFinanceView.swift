import AppKit
import SwiftUI
import UniformTypeIdentifiers
import VoiceOSCore

struct MonthlyFinanceView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var model: ControlCenter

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

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                WorkspacePageHeading(eyebrow: "财务 · 月度回顾", title: "每月的钱，花到了哪里",
                                     subtitle: "导入账单 CSV，核对当月实绩、预算余额与储蓄进度。") {
                    Button("关闭") { dismiss() }
                        .buttonStyle(.workspaceQuiet)
                        .keyboardShortcut(.cancelAction)
                }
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
                detailSection
                settingsSection
                importSection
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(WorkspaceMetrics.contentPadding)
        }
        .frame(minWidth: WorkspaceMetrics.modalMedium, minHeight: 600)
        .task(id: month) { await loadLedger() }
        .workspaceModalSurface()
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
        WorkspaceSettingsCard(title: "当月实绩", subtitle: monthLabel + " · 支出以负数记账，转账不计入收支。") {
            WorkspaceSettingsValueRow(label: "收入", value: amountText(totals?.incomeCents), showsDivider: false)
            WorkspaceSettingsValueRow(label: "支出", value: amountText(totals.map { -$0.expenseCents }))
            WorkspaceSettingsValueRow(label: "结余", detail: "收入 − 支出",
                                      value: amountText(totals.map { $0.incomeCents + $0.expenseCents }),
                                      emphasized: true)
            budgetRow
            savingsRow
        }
    }

    private func amountText(_ cents: Int64?) -> String {
        cents.map { FinanceLedger.formatAmount(cents: $0) } ?? "—"
    }

    @ViewBuilder private var budgetRow: some View {
        if let budget = settings?.budgetCents, let totals = totals {
            WorkspaceSettingsValueRow(label: "预算余额",
                                      detail: "月预算 " + FinanceLedger.formatAmount(cents: budget),
                                      value: FinanceLedger.formatAmount(cents: budget + totals.expenseCents))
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
                detail: "按当月结余计算 · " + FinanceLedger.formatAmount(cents: balance) + " / " + FinanceLedger.formatAmount(cents: goal),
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
            Text(transaction.category).vosFont(WorkspaceText.body)
            if transaction.kind == .transfer {
                Text("不计入收支")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.selection, in: Capsule())
            }
            Spacer(minLength: 12)
            Text(FinanceLedger.formatAmount(cents: transaction.amountCents))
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
            Text(FinanceLedger.formatAmount(cents: subtotal.cents))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    private var settingsSection: some View {
        WorkspaceSettingsCard(title: "预算与储蓄目标", subtitle: "按元填写，最多两位小数；留空表示清除该项设置。") {
            WorkspaceSettingsRow(title: "月预算", subtitle: currentBudgetText, showsDivider: false) {
                TextField("如 3000.00", text: $budgetDraft)
                    .workspaceFieldSurface()
                    .frame(width: 150)
                    .accessibilityLabel("月预算，单位元")
            }
            WorkspaceSettingsRow(title: "储蓄目标", subtitle: currentSavingsText) {
                TextField("如 3000.00", text: $savingsDraft)
                    .workspaceFieldSurface()
                    .frame(width: 150)
                    .accessibilityLabel("储蓄目标，单位元")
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
                    .disabled(savingSettings)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private var currentBudgetText: String {
        guard loaded else { return "读取中…" }
        guard let cents = settings?.budgetCents else { return "当前未设置" }
        return "当前 " + FinanceLedger.formatAmount(cents: cents)
    }

    private var currentSavingsText: String {
        guard loaded else { return "读取中…" }
        guard let cents = settings?.savingsGoalCents else { return "当前未设置" }
        return "当前 " + FinanceLedger.formatAmount(cents: cents)
    }

    private var importSection: some View {
        WorkspaceSettingsCard(title: "CSV 账单导入",
                              subtitle: "表头固定五列；同 ID 同内容视为重复，内容冲突需人工处理。") {
            WorkspaceSettingsRow(title: "示例格式", subtitle: "五列表头加一行示例，复制后可粘贴到表格软件。") {
                Button(sampleCopied ? "已复制" : "复制示例") { copySample() }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .help("把表头与示例行复制到剪贴板")
            }
            sampleBlock
            WorkspaceSettingsRow(title: "账单文件",
                                 subtitle: importFileName.isEmpty ? "读取本机 UTF-8 文本，不移动原文件。" : "已选择 " + importFileName) {
                Button("选择 CSV 文件…") { chooseCSVFile() }
                    .buttonStyle(.workspaceSecondary)
            }
            importStatus
        }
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
            text = try String(contentsOf: url, encoding: .utf8)
        } catch {
            importCSV = ""
            importPhase = .failed("无法以 UTF-8 读取文件：" + error.localizedDescription)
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
            guard requestedMonth == month else { return }
            totals = loadedTotals
            transactions = loadedTransactions
            settings = loadedSettings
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
}