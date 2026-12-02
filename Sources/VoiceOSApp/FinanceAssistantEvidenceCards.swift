import Foundation
import SwiftUI
import VoiceOSCore

// MARK: - 开支变化卡

struct FinanceAssistantSpendDeltaCard: View {
    @Environment(\.workspacePalette) private var palette
    @Binding var month: String
    let monthChoices: [String]
    @Binding var comparison: FinanceAssistantComparisonChoice
    @Binding var customStart: Date
    @Binding var customEnd: Date
    let state: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceSpendDeltaReport>>
    let amountHidden: Bool
    let retry: () -> Void
    var showsControls = true

    var body: some View {
        WorkspaceSettingsCard(
            title: "本月开支变化",
            subtitle: "本期与基线的开支净额；退款冲减，转账与收入不计入。") {
            if showsControls {
                controls
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            switch state {
            case .loading:
                FinanceAssistantCardLoading(text: "正在读取开支变化…")
            case .failed(let message):
                FinanceAssistantCardFailure(message: message, retry: retry)
            case .ready(let evidence):
                reportBody(evidence)
            }
        }
        .accessibilityIdentifier("finance.assistant.spendDelta")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                fieldColumn("本期月份") {
                    Picker("本期月份", selection: $month) {
                        ForEach(monthChoices, id: \.self) { key in
                            Text(financeAssistantMonthLabel(key)).tag(key)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("本期月份")
                    .accessibilityIdentifier("finance.assistant.month")
                }
                fieldColumn("比较口径") {
                    Picker("比较口径", selection: $comparison) {
                        ForEach(FinanceAssistantComparisonChoice.allCases) { choice in
                            Text(choice.label).tag(choice)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("比较口径")
                    .accessibilityIdentifier("finance.assistant.comparison")
                }
                Spacer(minLength: 0)
            }
            if comparison == .custom {
                HStack(alignment: .bottom, spacing: 12) {
                    fieldColumn("基线开始日") {
                        DatePicker("基线开始日", selection: $customStart,
                                   displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("自定义基线开始日")
                            .accessibilityIdentifier("finance.assistant.customStart")
                    }
                    fieldColumn("基线结束日") {
                        DatePicker("基线结束日", selection: $customEnd,
                                   displayedComponents: .date)
                            .labelsHidden()
                            .accessibilityLabel("自定义基线结束日")
                            .accessibilityIdentifier("finance.assistant.customEnd")
                    }
                    Spacer(minLength: 0)
                }
                Text("自定义基线为 [开始日, 结束日)，结束日不含。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.top, WorkspaceMetrics.rowPadding)
        .padding(.bottom, 6)
    }

    private func fieldColumn<Content: View>(_ label: String,
                                            @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            content()
        }
    }

    private func reportBody(_ evidence: FinanceAssistantEvidence<FinanceSpendDeltaReport>) -> some View {
        let report = evidence.report
        return VStack(alignment: .leading, spacing: 0) {
            hero(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            comparisonFacts(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            itemsSection(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantGapList(gaps: report.gaps)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantEvidenceDisclosure(tool: evidence.tool, json: evidence.json,
                                               amountHidden: amountHidden)
        }
    }

    private func hero(_ report: FinanceSpendDeltaReport) -> some View {
        LazyVGrid(
            columns: [GridItem(.adaptive(minimum: 120), spacing: WorkspaceMetrics.groupGap,
                               alignment: .topLeading)],
            alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            FinanceAssistantStatColumn(
                label: "本期",
                value: financeAssistantMoney(report.currentSpendCents, hidden: amountHidden),
                tint: palette.text)
            FinanceAssistantStatColumn(
                label: "基线",
                value: financeAssistantMoney(report.baselineSpendCents, hidden: amountHidden),
                tint: palette.text)
            FinanceAssistantStatColumn(
                label: "差额",
                value: financeAssistantSignedMoney(report.deltaCents, hidden: amountHidden),
                tint: deltaTint(report.deltaCents))
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func deltaTint(_ cents: Int64) -> Color {
        guard !amountHidden else { return palette.secondaryText }
        if cents > 0 { return palette.danger }
        if cents < 0 { return palette.success }
        return palette.secondaryText
    }

    private func comparisonFacts(_ report: FinanceSpendDeltaReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FinanceAssistantFactRow(label: "比较口径",
                                    value: financeAssistantComparisonBasisLabel(report.comparison))
            FinanceAssistantFactRow(label: "本期区间",
                                    value: financeAssistantRangeText(report.period))
            FinanceAssistantFactRow(label: "基线区间",
                                    value: financeAssistantRangeText(report.baseline))
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func itemsSection(_ report: FinanceSpendDeltaReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("差额构成")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("\(report.items.count) 项")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, WorkspaceMetrics.rowPadding)
            if report.items.isEmpty {
                Text("两期没有可比的类别开支，差额为零。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, 6)
            } else {
                ForEach(report.items, id: \.category) { item in
                    itemRow(item)
                }
            }
            Text("各项差额之和等于总差额；区间结束日不含。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.top, 2)
                .padding(.bottom, WorkspaceMetrics.rowPadding)
        }
    }

    private func itemRow(_ item: FinanceSpendDeltaItem) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 3) {
                Text("本期交易标识：" + transactionIDsText(item.currentTransactionIDs))
                Text("基线交易标识：" + transactionIDsText(item.baselineTransactionIDs))
            }
            .vosFont(WorkspaceText.caption)
            .foregroundStyle(palette.secondaryText)
            .textSelection(.enabled)
            .padding(.vertical, 4)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(item.category)
                        .vosFont(WorkspaceText.body)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(financeAssistantSignedMoney(item.deltaCents, hidden: amountHidden))
                        .vosFont(WorkspaceText.body, monospacedDigit: true)
                        .foregroundStyle(deltaTint(item.deltaCents))
                        .lineLimit(1)
                }
                HStack(spacing: 12) {
                    Text("本期 " + financeAssistantMoney(item.currentSpendCents,
                                                        hidden: amountHidden))
                    Text("基线 " + financeAssistantMoney(item.baselineSpendCents,
                                                        hidden: amountHidden))
                    Spacer(minLength: 0)
                }
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.secondaryText)
            }
            .contentShape(Rectangle())
        }
        .tint(palette.accent)
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, 6)
    }

    private func transactionIDsText(_ ids: [String]) -> String {
        ids.isEmpty ? "无" : ids.joined(separator: "、")
    }
}

// MARK: - 可分配额度卡

struct FinanceAssistantAllocatableCard: View {
    @Environment(\.workspacePalette) private var palette
    let state: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceAllocatableReport>>
    let amountHidden: Bool
    let retry: () -> Void

    var body: some View {
        WorkspaceSettingsCard(
            title: "可分配额度",
            subtitle: "已核对现金减待付账单、近期必要生活费与应急储备；各币种不折算汇率。") {
            switch state {
            case .loading:
                FinanceAssistantCardLoading(text: "正在读取可分配额度…")
            case .failed(let message):
                FinanceAssistantCardFailure(message: message, retry: retry)
            case .ready(let evidence):
                reportBody(evidence)
            }
        }
        .accessibilityIdentifier("finance.assistant.allocatable")
    }

    private func reportBody(_ evidence: FinanceAssistantEvidence<FinanceAllocatableReport>) -> some View {
        let report = evidence.report
        let currency = report.currency ?? "CNY"
        return VStack(alignment: .leading, spacing: 0) {
            hero(report, currency: currency)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            facts(report, currency: currency)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            cashBalances(report, currency: currency)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantGapList(gaps: report.gaps)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantEvidenceDisclosure(tool: evidence.tool, json: evidence.json,
                                               amountHidden: amountHidden)
        }
    }

    private func hero(_ report: FinanceAllocatableReport, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("可分配额")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(report.allocatableCents.map {
                financeAssistantMoney($0, currency: currency, hidden: amountHidden)
            } ?? "无法计算")
                .vosFont(WorkspaceText.pageTitle, monospacedDigit: true)
                .foregroundStyle(report.allocatableCents == nil ? palette.secondaryText : palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            Text(report.dataDay.map { "数据截至 " + $0 } ?? "数据日期未设置")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
            if report.allocatableCents == nil {
                Text("原因见缺失信息：现金待核对或没有可用的现金账户。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }

    private func facts(_ report: FinanceAllocatableReport, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FinanceAssistantFactRow(label: "主币种",
                                    value: report.currency.map(financeAssistantCurrencyLabel)
                                        ?? "未设置")
            FinanceAssistantFactRow(label: "已核对现金", value: report.cashCents.map {
                financeAssistantMoney($0, currency: currency, hidden: amountHidden)
            } ?? "无法计算")
            FinanceAssistantFactRow(label: "账单", value: financeAssistantMoney(report.billCents,
                                                                            currency: currency,
                                                                            hidden: amountHidden))
            FinanceAssistantFactRow(label: "近期必要生活费",
                                    value: financeAssistantMoney(report.livingCostCents,
                                                                 currency: currency,
                                                                 hidden: amountHidden))
            FinanceAssistantFactRow(label: "应急储备",
                                    value: financeAssistantMoney(report.emergencyFundCents,
                                                                 currency: currency,
                                                                 hidden: amountHidden))
            FinanceAssistantFactRow(label: "可分配额", value: report.allocatableCents.map {
                financeAssistantMoney($0, currency: currency, hidden: amountHidden)
            } ?? "无法计算")
            FinanceAssistantFactRow(label: "数据日期", value: report.dataDay ?? "未设置")
            FinanceAssistantFactRow(label: "预留", value: "\(report.reservationIDs.count) 项")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func cashBalances(_ report: FinanceAllocatableReport, currency: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("现金账户最新观测")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("\(report.cashBalances.count) 个")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
            }
            if report.cashBalances.isEmpty {
                Text("没有已核对的现金观测。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            } else {
                ForEach(report.cashBalances, id: \.observationID) { balance in
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Text(balance.accountName)
                                .vosFont(WorkspaceText.body)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(financeAssistantMoney(balance.amountCents, currency: currency,
                                                       hidden: amountHidden))
                                .vosFont(WorkspaceText.body, monospacedDigit: true)
                                .lineLimit(1)
                        }
                        Text("观测日 " + balance.day + " · 观测标识 " + balance.observationID)
                            .vosFont(WorkspaceText.caption, monospacedDigit: true)
                            .foregroundStyle(palette.tertiaryText)
                            .textSelection(.enabled)
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }
}

// MARK: - 支撑月数卡

struct FinanceAssistantRunwayCard: View {
    @Environment(\.workspacePalette) private var palette
    @Binding var referenceMonth: String
    let monthChoices: [String]
    @Binding var sampleMonths: Int
    let state: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceAssistantRunwayReport>>
    let amountHidden: Bool
    let retry: () -> Void
    var showsControls = true

    var body: some View {
        WorkspaceSettingsCard(
            title: "支撑月数",
            subtitle: "已核对现金除以有账本数据月份的月均必要开支；缺失月份不按零。") {
            if showsControls {
                controls
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            switch state {
            case .loading:
                FinanceAssistantCardLoading(text: "正在读取支撑月数…")
            case .failed(let message):
                FinanceAssistantCardFailure(message: message, retry: retry)
            case .ready(let evidence):
                reportBody(evidence)
            }
        }
        .accessibilityIdentifier("finance.assistant.runway")
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("参考月份")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    Picker("参考月份", selection: $referenceMonth) {
                        ForEach(monthChoices, id: \.self) { key in
                            Text(financeAssistantMonthLabel(key)).tag(key)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("参考月份")
                    .accessibilityIdentifier("finance.assistant.runway.month")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("样本月数")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    Stepper(value: $sampleMonths, in: 1...24) {
                        Text("\(sampleMonths) 个月")
                            .vosFont(WorkspaceText.body, monospacedDigit: true)
                    }
                    .accessibilityLabel("样本月数")
                    .accessibilityIdentifier("finance.assistant.runway.sampleMonths")
                }
                Spacer(minLength: 0)
            }
            Text("默认 3 个月，最多 24 个月；只平均有账本数据的月份。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.top, WorkspaceMetrics.rowPadding)
        .padding(.bottom, 6)
    }

    private func reportBody(_ evidence: FinanceAssistantEvidence<FinanceAssistantRunwayReport>) -> some View {
        let report = evidence.report
        return VStack(alignment: .leading, spacing: 0) {
            hero(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            facts(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            samples(report)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantGapList(gaps: report.gaps)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantEvidenceDisclosure(tool: evidence.tool, json: evidence.json,
                                               amountHidden: amountHidden)
        }
    }

    private func hero(_ report: FinanceAssistantRunwayReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("支撑月数")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(financeAssistantRunwayText(report.runwayMonths, hidden: amountHidden))
                .vosFont(WorkspaceText.pageTitle, monospacedDigit: true)
                .foregroundStyle(report.runwayMonths == nil ? palette.secondaryText : palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
            if report.runwayMonths == nil {
                Text(financeAssistantRunwayUnavailableReason(report))
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }

    private func facts(_ report: FinanceAssistantRunwayReport) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FinanceAssistantFactRow(label: "参考月",
                                    value: financeAssistantMonthLabel(report.referenceMonth))
            FinanceAssistantFactRow(label: "月均必要开支",
                                    value: report.averageNecessaryExpenseCents.map {
                                        financeAssistantMoney($0, hidden: amountHidden)
                                    } ?? "无法计算")
            FinanceAssistantFactRow(label: "已核对现金", value: report.cashCents.map {
                financeAssistantMoney($0, hidden: amountHidden)
            } ?? "无法计算")
            FinanceAssistantFactRow(label: "现金观测日", value: report.cashDay ?? "未设置")
            FinanceAssistantFactRow(label: "现金观测标识",
                                    value: report.cashObservationIDs.isEmpty
                                        ? "无"
                                        : "\(report.cashObservationIDs.count) 项")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func samples(_ report: FinanceAssistantRunwayReport) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("样本月")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("\(report.sampleMonths.count) 个月")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, WorkspaceMetrics.rowPadding)
            ForEach(report.sampleMonths, id: \.month) { sample in
                sampleRow(sample)
            }
            Text("有账本数据表示当月存在已计入的非转账交易；缺数据的月份不参与平均。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.top, 2)
                .padding(.bottom, WorkspaceMetrics.rowPadding)
        }
    }

    private func sampleRow(_ sample: FinanceAssistantRunwaySample) -> some View {
        DisclosureGroup {
            Text(sample.transactionIDs.isEmpty
                 ? "没有计入的必要开支交易。"
                 : sample.transactionIDs.joined(separator: "、"))
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .textSelection(.enabled)
                .padding(.vertical, 4)
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(financeAssistantMonthLabel(sample.month))
                        .vosFont(WorkspaceText.body)
                    Spacer(minLength: 8)
                    Text(financeAssistantMoney(sample.necessarySpendCents, hidden: amountHidden))
                        .vosFont(WorkspaceText.body, monospacedDigit: true)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    WorkspaceBadge(text: sample.hasLedgerData ? "有账本数据" : "无账本数据",
                                   tone: sample.hasLedgerData ? .neutral : .warning)
                    Text("交易标识 \(sample.transactionIDs.count) 项")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                    Spacer(minLength: 0)
                }
            }
            .contentShape(Rectangle())
        }
        .tint(palette.accent)
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, 6)
    }
}

// MARK: - 目标差距卡

struct FinanceAssistantGoalGapsCard: View {
    @Environment(\.workspacePalette) private var palette
    let state: FinanceAssistantCardState<FinanceAssistantEvidence<FinanceGoalGapReport>>
    let amountHidden: Bool
    let retry: () -> Void

    var body: some View {
        WorkspaceSettingsCard(
            title: "目标差距",
            subtitle: "目标资产减合格可投资资产；缺估值时缺口留空并列出缺失账户。") {
            switch state {
            case .loading:
                FinanceAssistantCardLoading(text: "正在读取目标差距…")
            case .failed(let message):
                FinanceAssistantCardFailure(message: message, retry: retry)
            case .ready(let evidence):
                reportBody(evidence)
            }
        }
        .accessibilityIdentifier("finance.assistant.goalGaps")
    }

    private func reportBody(_ evidence: FinanceAssistantEvidence<FinanceGoalGapReport>) -> some View {
        let report = evidence.report
        return VStack(alignment: .leading, spacing: 0) {
            if report.goals.isEmpty {
                emptyGoals(report)
            } else {
                ForEach(Array(report.goals.enumerated()), id: \.element.goalID) { index, item in
                    if index > 0 {
                        WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    }
                    goalBlock(item)
                }
            }
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantGapList(gaps: report.gaps)
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceAssistantEvidenceDisclosure(tool: evidence.tool, json: evidence.json,
                                               amountHidden: amountHidden)
        }
    }

    private func emptyGoals(_ report: FinanceGoalGapReport) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("没有进行中的财务目标")
                .vosFont(WorkspaceText.rowTitle)
            Text(report.gaps.contains(.noActiveGoals)
                 ? "创建目标后，这里显示目标资产、合格可投资资产与缺口。"
                 : "目标读取成功，但没有可展示的目标。")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func goalBlock(_ item: FinanceGoalGapItem) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(item.name)
                    .vosFont(WorkspaceText.rowTitle)
                    .lineLimit(1)
                Text("目标年份 \(item.targetYear)")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
            }
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 140), spacing: WorkspaceMetrics.groupGap,
                                   alignment: .topLeading)],
                alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
                FinanceAssistantFactRow(label: "目标资产", value: item.targetAssetsCents.map {
                    financeAssistantMoney($0, hidden: amountHidden)
                } ?? "未设置")
                FinanceAssistantFactRow(label: "合格可投资资产",
                                        value: item.investableCents.map {
                                            financeAssistantMoney($0, hidden: amountHidden)
                                        } ?? "无法计算")
                FinanceAssistantFactRow(label: "缺口", value: item.gapCents.map {
                    financeAssistantMoney($0, hidden: amountHidden)
                } ?? "无法计算")
                FinanceAssistantFactRow(label: "进度", value: item.progress.map {
                    financeAssistantPercent($0, hidden: amountHidden)
                } ?? "无法计算")
                FinanceAssistantFactRow(label: "月支出覆盖",
                                        value: item.monthlyCoverageCents.map {
                                            financeAssistantMoney($0, hidden: amountHidden)
                                        } ?? "无法计算")
                FinanceAssistantFactRow(label: "数据日期", value: item.dataDay ?? "未设置")
            }
            if !item.missingAccountIDs.isEmpty {
                Text("缺失账户：" + item.missingAccountIDs.joined(separator: "、"))
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !item.gaps.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(item.gaps.enumerated()), id: \.offset) { _, gap in
                        Text(financeAssistantGoalGapText(gap))
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }
}

// MARK: - 共用证据区

struct FinanceAssistantEvidenceDisclosure: View {
    @Environment(\.workspacePalette) private var palette
    @State private var expanded = false
    let tool: String
    let json: String
    let amountHidden: Bool

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 6) {
                if amountHidden {
                    Text("金额已隐藏，显示金额后才能查看证据 JSON。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("与助手工具返回一致 · " + tool)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                    ScrollView([.horizontal, .vertical]) {
                        Text(verbatim: json)
                            .vosFont(WorkspaceText.caption.size, design: .monospaced)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: true, vertical: true)
                            .padding(WorkspaceMetrics.containerPadding)
                    }
                    .frame(maxHeight: 260)
                    .background(palette.canvas,
                                in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                            .strokeBorder(palette.border, lineWidth: 1)
                    }
                    .accessibilityIdentifier("finance.assistant.evidenceJSON")
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowPadding)
        } label: {
            HStack(spacing: 8) {
                Text("证据 JSON")
                    .vosFont(WorkspaceText.body)
                Spacer(minLength: 12)
                Text(expanded ? "收起" : "展开")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
            .contentShape(Rectangle())
        }
        .tint(palette.accent)
        .accessibilityIdentifier("finance.assistant.evidence")
    }
}

struct FinanceAssistantGapList: View {
    @Environment(\.workspacePalette) private var palette
    let gaps: [FinanceAssistantGap]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text("缺失信息")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                WorkspaceBadge(text: gaps.isEmpty ? "无" : "\(gaps.count) 项",
                               tone: gaps.isEmpty ? .neutral : .warning)
                Spacer(minLength: 0)
            }
            if gaps.isEmpty {
                Text("没有缺失信息。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            } else {
                ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
                    Text(financeAssistantGapText(gap))
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("finance.assistant.gaps")
    }
}

struct FinanceAssistantCardLoading: View {
    @Environment(\.workspacePalette) private var palette
    let text: String

    var body: some View {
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

struct FinanceAssistantCardFailure: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: message, severity: .danger)
            Button("重试", action: retry)
                .buttonStyle(.workspaceSecondaryCompact)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }
}

struct FinanceAssistantStatColumn: View {
    @Environment(\.workspacePalette) private var palette
    let label: String
    let value: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct FinanceAssistantFactRow: View {
    @Environment(\.workspacePalette) private var palette
    let label: String
    let value: String
    var note: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label)
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Text(value)
                    .vosFont(WorkspaceText.meta, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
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
}

// MARK: - 文案与格式

func financeAssistantMoney(_ cents: Int64, currency: String = "CNY", hidden: Bool) -> String {
    FinanceMoney.currencyText(cents: cents, currency: currency, hidden: hidden)
}

func financeAssistantSignedMoney(_ cents: Int64, currency: String = "CNY", hidden: Bool) -> String {
    guard !hidden else { return FinanceMoney.hiddenText }
    let body = FinanceMoney.currencyText(cents: cents, currency: currency, hidden: false)
    return cents > 0 ? "+" + body : body
}

func financeAssistantPercent(_ value: Decimal, hidden: Bool) -> String {
    guard !hidden else { return FinanceMoney.hiddenText }
    var percent = value * 100
    var rounded = Decimal()
    NSDecimalRound(&rounded, &percent, 2, .plain)
    return NSDecimalNumber(decimal: rounded).stringValue + "%"
}

func financeAssistantRunwayText(_ months: Decimal?, hidden: Bool) -> String {
    guard !hidden else { return FinanceMoney.hiddenText }
    guard let months else { return "无法计算" }
    var value = months
    var rounded = Decimal()
    NSDecimalRound(&rounded, &value, 1, .plain)
    return NSDecimalNumber(decimal: rounded).stringValue + " 个月"
}

func financeAssistantRunwayUnavailableReason(_ report: FinanceAssistantRunwayReport) -> String {
    for gap in report.gaps {
        switch gap {
        case .insufficientRunwaySamples, .noNecessaryExpense, .noCashAccounts,
             .cashBalanceUnchecked, .cashAccountsMissingObservation:
            return financeAssistantGapText(gap)
        default:
            continue
        }
    }
    return "见下方缺失信息。"
}

func financeAssistantMonthLabel(_ month: String) -> String {
    guard let date = TimestampFormatting.monthDate(month) else { return month }
    return WorkspaceDateLabels.yearMonth(date)
}

func financeAssistantRangeText(_ range: FinanceAssistantRange) -> String {
    range.startDay + " 至 " + range.endDay
}

func financeAssistantComparisonBasisLabel(_ basis: FinanceSpendComparisonBasis) -> String {
    switch basis {
    case .previousMonth: return "环比上月"
    case .yearAgo: return "同比去年同月"
    case .custom: return "自定义基线"
    @unknown default: return basis.rawValue
    }
}

func financeAssistantGapText(_ gap: FinanceAssistantGap) -> String {
    switch gap {
    case .periodWithoutTransactions(let range):
        return "该期没有交易，未按零处理（" + financeAssistantRangeText(range) + "）"
    case .noCashAccounts:
        return "没有进行中的现金账户"
    case .cashBalanceUnchecked:
        return "现金余额待核对"
    case .cashAccountsMissingObservation(let accountIDs):
        return "现金账户尚无余额观测：" + accountIDs.joined(separator: "、")
    case .cashObservationDaysDiffer(let days):
        return "现金观测日期不一致：" + days.joined(separator: "、")
    case .otherCurrencyAccountsExcluded(let currencies, let usedCurrency):
        return "其他币种账户未计入：" + currencies.joined(separator: "、")
            + "（按 " + usedCurrency + " 计算，未折算汇率）"
    case .insufficientRunwaySamples(let presentMonths, let required):
        let months = presentMonths.isEmpty ? "无" : presentMonths.joined(separator: "、")
        return "样本月不足：有账本数据的月份为 " + months + "，需要 \(required) 个月"
    case .noNecessaryExpense:
        return "必要开支月均不为正，无法计算支撑月数"
    case .noActiveGoals:
        return "没有进行中的财务目标"
    @unknown default:
        return "未知缺失信息"
    }
}

func financeAssistantGoalGapText(_ gap: FinanceGoalGap) -> String {
    switch gap {
    case .noIncludedAccounts: return "尚未选择计入账户"
    case .missingAccountBalances: return "计入账户缺当前余额"
    @unknown default: return "未知目标缺口"
    }
}

func financeAssistantCurrencyLabel(_ code: String) -> String {
    switch code {
    case "CNY": return "人民币"
    case "USD": return "美元"
    case "EUR": return "欧元"
    case "JPY": return "日元"
    case "HKD": return "港币"
    case "GBP": return "英镑"
    default: return code
    }
}