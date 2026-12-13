import SwiftUI
import VoiceOSCore

/// 图 6 的未来现金流。自包含视图：起算余额、周期款项与实际入账全部来自
/// financeCashFlowInput / FinanceCashFlow.forecast；情景只在本页重算，不写账本。
struct FinanceCashFlowPlanView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool
    private let currency: String
    private let openAssets: (() -> Void)?

    @State private var horizon: PlanHorizon = .month
    @State private var state: PlanState = .loading
    @State private var input: FinanceCashFlowInput?
    @State private var scenarioItems: [FinanceCashFlowScenarioItem] = []
    @State private var selectedDay: String?
    @State private var showingScenarioForm = false
    @State private var scenarioName = ""
    @State private var scenarioDirection: FinanceEventDirection = .expense
    @State private var scenarioAmount = ""
    @State private var scenarioDay = Date()
    @State private var scenarioError = ""

    private enum PlanState {
        case loading
        case failed(String)
        case ready(FinanceCashFlowForecast)
    }

    private enum PlanHorizon: String, CaseIterable, Identifiable, Hashable {
        case month = "30 天"
        case quarter = "三个月"

        var id: String { rawValue }

        var cashFlow: FinanceCashFlowHorizon {
            switch self {
            case .month: .month
            case .quarter: .quarter
            }
        }
    }

    init(model: ControlCenter, amountHidden: Bool,
         currency: String = FinanceLedger.currency,
         openAssets: (() -> Void)? = nil) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
        self.currency = currency
        self.openAssets = openAssets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            horizonControl
            switch state {
            case .loading:
                loadingRow
            case .failed(let message):
                failure(message)
            case .ready(let forecast):
                readyContent(forecast, scenario: scenarioForecast())
            }
        }
        .task(id: horizon) { await reload() }
        .onChange(of: horizon) { _, _ in
            selectedDay = nil
            showingScenarioForm = false
            scenarioError = ""
        }
        .onChange(of: amountHidden) { _, hidden in
            if hidden {
                scenarioAmount = ""
                scenarioError = ""
            }
        }
    }

    private var horizonControl: some View {
        HStack(alignment: .center, spacing: WorkspaceMetrics.groupGap) {
            Picker("推演窗口", selection: $horizon) {
                ForEach(PlanHorizon.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 240)
            .accessibilityLabel("推演窗口")
            .accessibilityIdentifier("finance.cashflow.horizon")
            Text("以最近核对的现金余额按天推演；切换窗口会重新读取最新核对与周期款项。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private func readyContent(_ forecast: FinanceCashFlowForecast,
                              scenario: FinanceCashFlowForecast?) -> some View {
        if forecast.openingBalanceCents == nil {
            openingGuide
        } else {
            forecastCard(forecast, scenario: scenario)
            readingsCard(forecast)
            scenarioCard(forecast, scenario: scenario)
            gapsCard(forecast, scenario: scenario)
        }
    }

    private func scenarioForecast() -> FinanceCashFlowForecast? {
        guard let input, !scenarioItems.isEmpty else { return nil }
        return FinanceCashFlow.forecast(input, scenario: FinanceCashFlowScenario(items: scenarioItems))
    }

    // MARK: - 曲线

    private func forecastCard(_ forecast: FinanceCashFlowForecast,
                              scenario: FinanceCashFlowForecast?) -> some View {
        WorkspaceSettingsCard(title: "未来现金流", subtitle: windowSubtitle(forecast)) {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                FinanceCashFlowChartView(forecast: forecast,
                                         scenarioDays: scenario?.days,
                                         currency: forecast.currency,
                                         hidden: amountHidden,
                                         selectedDay: $selectedDay)
                    .frame(height: 250)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                legendRow(hasScenario: scenario != nil,
                          hasShortfall: forecast.earliestShortfall != nil)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                Text("根据起算余额、周期款项与已入账交易推演，实际余额可能不同。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .fixedSize(horizontal: false, vertical: true)
                summaryStats(forecast)
                shortfallBanner(forecast)
                if let day = selectedDay, let detail = dayDetail(forecast, day: day) {
                    WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    dayDetailCard(detail, currency: forecast.currency)
                }
            }
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func windowSubtitle(_ forecast: FinanceCashFlowForecast) -> String {
        let opening = forecast.openingBalanceCents.map { money($0, currency: forecast.currency) } ?? "待核对"
        var text = "起算 " + cashFlowDayLabel(forecast.openingDay) + " · 余额 " + opening
        if let last = forecast.days.last {
            text += " · 推演至 " + cashFlowDayLabel(last.day)
        }
        return text
    }

    private func legendRow(hasScenario: Bool, hasShortfall: Bool) -> some View {
        WorkspaceFlowLayout(horizontalSpacing: 14, verticalSpacing: 4) {
            legendLine(color: palette.accent, dashed: false, text: "已到账")
            legendLine(color: palette.accent, dashed: true, text: "计划与估算")
            if hasScenario {
                legendLine(color: palette.action, dashed: true, text: "情景试算")
            }
            legendDot(color: palette.success, hollow: false, text: "入账条目")
            legendDot(color: palette.outcome, hollow: false, text: "支出条目")
            legendDot(color: palette.warning, hollow: true, text: "窗口低点")
            if hasShortfall {
                legendDot(color: palette.danger, hollow: false, text: "最早缺口")
            }
        }
    }

    private func legendLine(color: Color, dashed: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                if dashed {
                    ForEach(0..<3, id: \.self) { _ in
                        Capsule().fill(color).frame(width: 4, height: 2)
                    }
                } else {
                    Capsule().fill(color).frame(width: 16, height: 2)
                }
            }
            .frame(width: 16)
            Text(text)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func legendDot(color: Color, hollow: Bool, text: String) -> some View {
        HStack(spacing: 5) {
            ZStack {
                Circle().fill(color).frame(width: 7, height: 7)
                if hollow {
                    Circle().fill(palette.surface).frame(width: 3.5, height: 3.5)
                }
            }
            Text(text)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize()
        }
        .accessibilityElement(children: .combine)
    }

    private func summaryStats(_ forecast: FinanceCashFlowForecast) -> some View {
        HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
            statCell(label: "起算余额",
                     value: forecast.openingBalanceCents.map {
                         money($0, currency: forecast.currency)
                     } ?? "待核对",
                     detail: cashFlowDayLabel(forecast.openingDay))
            statCell(label: "窗口最低",
                     value: forecast.lowestPoint.map {
                         money($0.balanceCents, currency: forecast.currency)
                     } ?? "不可计算",
                     detail: forecast.lowestPoint.map {
                         cashFlowDayLabel($0.day) + " · 含起算点"
                     } ?? "缺少起算余额")
            statCell(label: "最早缺口",
                     value: forecast.earliestShortfall.map {
                         cashFlowDayLabel($0.day)
                     } ?? "无",
                     detail: forecast.earliestShortfall.map {
                         money($0.balanceCents, currency: forecast.currency)
                     } ?? "窗口内余额保持非负")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
    }

    private func statCell(label: String, value: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(value)
                .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(detail)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func shortfallBanner(_ forecast: FinanceCashFlowForecast) -> some View {
        Group {
            if let shortfall = forecast.earliestShortfall {
                WorkspaceNoticeText(message: shortfallMessage(shortfall, forecast: forecast),
                                    severity: .danger)
            } else {
                WorkspaceNoticeText(message: healthMessage(forecast), severity: .success)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
    }

    private func shortfallMessage(_ shortfall: FinanceCashFlowShortfall,
                                  forecast: FinanceCashFlowForecast) -> String {
        let day = cashFlowDayLabel(shortfall.day)
        let balance = money(shortfall.balanceCents, currency: forecast.currency)
        if shortfall.causes.isEmpty {
            return "最早缺口 " + day + "：余额 " + balance + "；" + shortfall.note + "。"
        }
        let causes = shortfall.causes.map { entry in
            cashFlowDirectionLabel(entry.direction) + " "
                + money(entry.amountCents, currency: forecast.currency)
                + "（" + entry.name + "）"
        }.joined(separator: "、")
        return "最早缺口 " + day + "：收盘余额 " + balance + "。成因：" + causes + "；" + shortfall.note + "。"
    }

    private func healthMessage(_ forecast: FinanceCashFlowForecast) -> String {
        guard let low = forecast.lowestPoint else {
            return "窗口内没有可推演的天数，暂时无法给出低点。"
        }
        return "窗口内余额保持非负；最低点 " + cashFlowDayLabel(low.day) + " "
            + money(low.balanceCents, currency: forecast.currency) + "（含起算点比较）。"
    }

    private func dayDetail(_ forecast: FinanceCashFlowForecast, day: String) -> CashFlowDayDetail? {
        if day == forecast.openingDay, let opening = forecast.openingBalanceCents {
            return CashFlowDayDetail(day: day, openingCents: opening, closingCents: opening,
                                     entries: [], isOpeningDay: true)
        }
        guard let entry = forecast.days.first(where: { $0.day == day }) else { return nil }
        return CashFlowDayDetail(day: entry.day, openingCents: entry.openingBalanceCents,
                                 closingCents: entry.closingBalanceCents,
                                 entries: entry.entries, isOpeningDay: false)
    }

    private func dayDetailCard(_ detail: CashFlowDayDetail, currency: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("当日明细").vosFont(WorkspaceText.rowTitle)
                Text(cashFlowDayLabel(detail.day))
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 8)
                WorkspaceIconButton(systemImage: "xmark", label: "关闭当日明细") {
                    selectedDay = nil
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                statCell(label: "开盘余额",
                         value: money(detail.openingCents, currency: currency),
                         detail: detail.isOpeningDay ? "起算日" : "此前一日收盘")
                statCell(label: "收盘余额",
                         value: money(detail.closingCents, currency: currency),
                         detail: "含当日全部条目")
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            if detail.entries.isEmpty {
                Text(detail.isOpeningDay
                     ? "起算日没有当日条目；余额来自最近一次核对。"
                     : "当日没有已到账或计划的收支。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(detail.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        entryRow(entry, currency: currency)
                    }
                }
            }
        }
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    private func entryRow(_ entry: FinanceCashFlowEntry, currency: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .vosFont(WorkspaceText.body)
                        .lineLimit(1)
                    WorkspaceBadge(text: cashFlowStatusLabel(entry.status),
                                   tone: cashFlowStatusTone(entry.status))
                }
                Text("依据：" + cashFlowStatusBasis(entry.status))
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if let note = entry.note, !note.isEmpty {
                    Text(note)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            Text(entryAmountText(entry, currency: currency))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(entry.direction == .income ? palette.success : palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }

    private func entryAmountText(_ entry: FinanceCashFlowEntry, currency: String) -> String {
        if amountHidden { return FinanceMoney.hiddenText }
        let body = money(entry.amountCents, currency: currency)
        return (entry.direction == .income ? "+" : "-") + body
    }

    // MARK: - 月读数

    private func readingsCard(_ forecast: FinanceCashFlowForecast) -> some View {
        WorkspaceSettingsCard(
            title: "月读数",
            subtitle: "窗口口径：只统计推演窗口内的已到账、计划与估算；试算情景不进入预算与储蓄读数。") {
            if forecast.monthSummaries.isEmpty {
                WorkspaceSettingsRow(title: "暂无可读月份",
                                     subtitle: "推演窗口尚未覆盖可汇总的月份。",
                                     showsDivider: false) { EmptyView() }
            } else {
                ForEach(Array(forecast.monthSummaries.enumerated()), id: \.element.month) { index, summary in
                    monthBlock(summary, currency: forecast.currency, showsDivider: index > 0)
                }
            }
        }
    }

    private func monthBlock(_ summary: FinanceCashFlowMonthSummary, currency: String,
                            showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider {
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            HStack(spacing: 8) {
                Text(cashFlowMonthLabel(summary.month))
                    .vosFont(WorkspaceText.rowTitle)
                Spacer(minLength: 8)
                Text("窗口口径")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, WorkspaceMetrics.rowGap)
            WorkspaceSettingsValueRow(
                label: "窗口收入",
                value: money(summary.windowIncomeCents, currency: currency),
                showsDivider: false)
            WorkspaceSettingsValueRow(
                label: "窗口支出",
                value: money(cashFlowMagnitude(summary.windowExpenseCents), currency: currency),
                showsDivider: false)
            WorkspaceSettingsValueRow(
                label: "窗口结余",
                value: money(summary.windowNetCents, currency: currency),
                emphasized: true,
                showsDivider: false)
            WorkspaceSettingsValueRow(
                label: "预算余额",
                detail: summary.budgetCents.map { "月预算 " + money($0, currency: currency) },
                value: summary.budgetRemainderCents.map {
                    money($0, currency: currency)
                } ?? "未设置",
                showsDivider: false)
            WorkspaceSettingsValueRow(
                label: "储蓄缺口",
                detail: summary.savingsGoalCents.map { "目标 " + money($0, currency: currency) },
                value: savingsGapText(summary.savingsGapCents, currency: currency),
                showsDivider: false)
        }
        .padding(.bottom, WorkspaceMetrics.rowGap)
    }

    private func savingsGapText(_ cents: Int64?, currency: String) -> String {
        guard let cents else { return "未设置" }
        if amountHidden { return FinanceMoney.hiddenText }
        if cents < 0 {
            return "还差 " + money(cashFlowMagnitude(cents), currency: currency)
        }
        if cents > 0 {
            return "超出目标 " + money(cents, currency: currency)
        }
        return "正好达标"
    }

    // MARK: - 情景试算

    private func scenarioCard(_ forecast: FinanceCashFlowForecast,
                              scenario: FinanceCashFlowForecast?) -> some View {
        WorkspaceSettingsCard(
            title: "情景试算",
            subtitle: "试算不写账本。情景只改变本页的曲线与低点对照，不进入预算与储蓄读数。") {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                lowPointComparison(forecast, scenario: scenario)
                if scenarioItems.isEmpty {
                    Text("还没有情景项。添加一笔计划外支出或收入，对照试算前后的资金低点。")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    ForEach(Array(scenarioItems.enumerated()), id: \.element.id) { index, item in
                        if index > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        scenarioRow(item, currency: forecast.currency)
                    }
                }
                if showingScenarioForm {
                    scenarioForm(forecast)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                if !scenarioError.isEmpty {
                    WorkspaceNoticeText(message: scenarioError, severity: .danger)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                HStack {
                    Spacer()
                    Button(showingScenarioForm ? "收起情景表单" : "添加情景",
                           systemImage: showingScenarioForm ? "xmark" : "plus") {
                        if !showingScenarioForm {
                            let range = scenarioDateRange(forecast)
                            if !range.contains(scenarioDay) { scenarioDay = range.lowerBound }
                        }
                        showingScenarioForm.toggle()
                        scenarioError = ""
                    }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .accessibilityIdentifier("finance.cashflow.scenario.add")
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowGap)
            }
        }
    }

    private func lowPointComparison(_ forecast: FinanceCashFlowForecast,
                                    scenario: FinanceCashFlowForecast?) -> some View {
        let base = forecast.lowestPoint
        let trial = scenario?.lowestPoint
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                statCell(label: "基础低点",
                         value: base.map {
                             money($0.balanceCents, currency: forecast.currency)
                         } ?? "不可计算",
                         detail: base.map {
                             cashFlowDayLabel($0.day) + " · 含起算点"
                         } ?? "缺少起算余额")
                statCell(label: "情景低点",
                         value: trial.map {
                             money($0.balanceCents, currency: forecast.currency)
                         } ?? "暂无情景",
                         detail: trial.map {
                             cashFlowDayLabel($0.day) + " · 含起算点"
                         } ?? "添加情景项后试算")
            }
            if let base, let trial {
                Text(lowPointDeltaText(base: base, trial: trial, currency: forecast.currency))
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(trial.balanceCents < base.balanceCents
                                     ? palette.warning : palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    private func lowPointDeltaText(base: FinanceCashFlowLowPoint,
                                   trial: FinanceCashFlowLowPoint,
                                   currency: String) -> String {
        if amountHidden {
            return "试算只在本页生效，不写账本。"
        }
        let delta = trial.balanceCents - base.balanceCents
        if delta == 0 {
            return "情景低点与基础低点相同；试算不写账本。"
        }
        let direction = delta > 0 ? "抬高 " : "降低 "
        return "情景使资金低点" + direction
            + money(cashFlowMagnitude(delta), currency: currency) + "；试算不写账本。"
    }

    private func scenarioRow(_ item: FinanceCashFlowScenarioItem, currency: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: item.direction == .income ? "arrow.down.circle" : "arrow.up.circle")
                .vosFont(WorkspaceText.meta.size, weight: .medium)
                .foregroundStyle(item.direction == .income ? palette.success : palette.outcome)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .vosFont(WorkspaceText.body)
                        .lineLimit(1)
                    WorkspaceBadge(text: cashFlowDirectionLabel(item.direction),
                                   tone: item.direction == .income ? .success : .neutral)
                    WorkspaceBadge(text: "情景", tone: .accent)
                }
                Text(cashFlowDayLabel(item.day) + " · 试算不写账本")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            Spacer(minLength: 12)
            Text(scenarioAmountText(item, currency: currency))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(item.direction == .income ? palette.success : palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            WorkspaceIconButton(systemImage: "trash", label: "删除情景「" + item.name + "」") {
                removeScenario(item.id)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func scenarioAmountText(_ item: FinanceCashFlowScenarioItem, currency: String) -> String {
        if amountHidden { return FinanceMoney.hiddenText }
        let body = money(item.amountCents, currency: currency)
        return (item.direction == .income ? "+" : "-") + body
    }

    private func scenarioForm(_ forecast: FinanceCashFlowForecast) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("名称")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    TextField("如 聚餐", text: $scenarioName)
                        .workspaceFieldSurface()
                        .accessibilityLabel("情景名称")
                        .accessibilityIdentifier("finance.cashflow.scenario.name")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("方向")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    Picker("方向", selection: $scenarioDirection) {
                        ForEach(FinanceEventDirection.allCases, id: \.self) { direction in
                            Text(cashFlowDirectionLabel(direction)).tag(direction)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("情景方向")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("金额（元）")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    if amountHidden {
                        Text(FinanceMoney.hiddenText)
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.tertiaryText)
                            .frame(width: 120, alignment: .leading)
                            .accessibilityLabel("金额已隐藏")
                    } else {
                        TextField("如 600.00", text: $scenarioAmount)
                            .workspaceFieldSurface()
                            .frame(width: 120)
                            .accessibilityLabel("情景金额，单位元")
                            .accessibilityIdentifier("finance.cashflow.scenario.amount")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("日期")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    DatePicker("日期", selection: $scenarioDay,
                               in: scenarioDateRange(forecast), displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("情景日期")
                }
                Spacer(minLength: 8)
            }
            if amountHidden {
                Text("金额已隐藏，显示金额后才能添加情景。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            if !scenarioError.isEmpty {
                WorkspaceNoticeText(message: scenarioError, severity: .danger)
            }
            HStack {
                Spacer()
                Button("取消") {
                    showingScenarioForm = false
                    scenarioError = ""
                }
                .buttonStyle(.workspaceQuiet)
                Button("加入试算") { addScenario() }
                    .buttonStyle(.workspaceSecondary)
                    .disabled(amountHidden)
                    .accessibilityIdentifier("finance.cashflow.scenario.save")
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private func scenarioDateRange(_ forecast: FinanceCashFlowForecast) -> ClosedRange<Date> {
        let start = forecast.days.first.flatMap { TimestampFormatting.dayDate($0.day) } ?? Date()
        let end = forecast.days.last.flatMap { TimestampFormatting.dayDate($0.day) } ?? start
        return start <= end ? start...end : start...start
    }

    private func addScenario() {
        guard !amountHidden else {
            scenarioError = "金额已隐藏，显示金额后才能添加情景。"
            return
        }
        let trimmedName = scenarioName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            scenarioError = "请输入情景名称。"
            return
        }
        guard let cents = FinanceLedger.cents(from: scenarioAmount), cents > 0 else {
            scenarioError = "请输入有效金额（元，最多两位小数）。"
            return
        }
        do {
            let item = try FinanceCashFlowScenarioItem(
                id: UUID().uuidString.lowercased(),
                name: trimmedName,
                direction: scenarioDirection,
                amountCents: cents,
                day: TimestampFormatting.dayString(scenarioDay))
            scenarioItems.append(item)
            scenarioName = ""
            scenarioAmount = ""
            scenarioError = ""
            showingScenarioForm = false
        } catch {
            scenarioError = "添加失败：" + error.localizedDescription
        }
    }

    private func removeScenario(_ id: String) {
        scenarioItems.removeAll { $0.id == id }
    }

    // MARK: - 数据缺口与空态

    private func gapsCard(_ forecast: FinanceCashFlowForecast,
                          scenario: FinanceCashFlowForecast?) -> some View {
        let gaps = (scenario ?? forecast).gaps.filter { $0 != .openingBalanceUnchecked }
        return WorkspaceSettingsCard(
            title: "数据缺口",
            subtitle: "推演缺失字段逐条披露；缺失不按零填充。") {
            if gaps.isEmpty {
                WorkspaceSettingsRow(title: "没有发现数据缺口",
                                     subtitle: "起算余额、账户核对日与周期款项都已核对。",
                                     showsDivider: false) { EmptyView() }
            } else {
                ForEach(Array(gaps.enumerated()), id: \.offset) { index, gap in
                    if index > 0 {
                        WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: "exclamationmark.circle")
                            .vosFont(WorkspaceText.meta.size, weight: .semibold)
                            .foregroundStyle(palette.warning)
                            .accessibilityHidden(true)
                        Text(gapText(gap, currency: forecast.currency))
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(palette.text)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowGap)
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func gapText(_ gap: FinanceCashFlowGap, currency: String) -> String {
        switch gap {
        case .openingBalanceUnchecked:
            return "起算余额尚未核对，无法推演现金流。"
        case .cashAccountMissingObservation(_, let accountName):
            return "现金账户「" + accountName + "」没有余额观测，未计入起算余额。"
        case .observationDaysDiffer(let days):
            let labels = days.map(cashFlowDayLabel).joined(separator: "、")
            return "现金账户核对日不一致（" + labels + "）。起算日取最近一天，账户间差额可能失真。"
        case .balanceStale(let openingDay, let ageDays):
            return "起算余额来自 \(ageDays) 天前的核对（"
                + cashFlowDayLabel(openingDay) + "），之后的入账可能没有反映。"
        case .salaryUnconfirmed(_, let eventName):
            return "工资「" + eventName + "」来自计划导入且尚未确认到账，推演按计划金额估算。"
        case .dueDayClamped(_, let month, let dayOfMonth, let placedDay):
            return cashFlowMonthLabel(month) + "没有 \(dayOfMonth) 日，周期款项已按 "
                + cashFlowDayLabel(placedDay) + " 推演。"
        case .foreignCurrencyEvents(let count):
            return "另有 \(count) 条非 " + currency + " 周期款项，未计入本次推演。"
        case .ledgerCurrencyMismatch(let ledgerCurrency):
            return "实收实付与预算以 " + ledgerCurrency + " 记账，本次只按 " + currency + " 余额和款项推演。"
        case .scenarioItemOutsideWindow(let itemID, let day):
            let name = scenarioItems.first { $0.id == itemID }?.name
            let label = name.map { "「" + $0 + "」" } ?? "情景项"
            return label + "在 " + cashFlowDayLabel(day) + "，不在当前窗口内，未参与试算。"
        }
    }

    private var openingGuide: some View {
        WorkspaceCard {
            WorkspaceEmptyState(
                title: "先核对现金余额",
                systemImage: "banknote",
                description: "现金流推演以最近一次核对的现金账户余额为起点。先到「资产」为现金账户记录余额；未知金额不会按零处理。") {
                if let openAssets {
                    Button("去「资产」") { openAssets() }
                        .buttonStyle(.workspacePrimary)
                        .accessibilityIdentifier("finance.cashflow.openAssets")
                }
            }
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在推演未来现金流…")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "现金流读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func reload() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法推演现金流")
            return
        }
        state = .loading
        selectedDay = nil
        do {
            let loaded = try await store.financeCashFlowInput(currency: currency,
                                                              horizon: horizon.cashFlow,
                                                              asOf: Date(),
                                                              timeZone: .current)
            guard !Task.isCancelled else { return }
            input = loaded
            state = .ready(FinanceCashFlow.forecast(loaded))
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func money(_ cents: Int64, currency: String) -> String {
        FinanceMoney.currencyText(cents: cents, currency: currency, hidden: amountHidden)
    }
}

// MARK: - 曲线

private struct CashFlowDayDetail {
    let day: String
    let openingCents: Int64
    let closingCents: Int64
    let entries: [FinanceCashFlowEntry]
    let isOpeningDay: Bool
}

private struct CashFlowChartGeometry {
    let size: CGSize
    let axisWidth: CGFloat
    let top: CGFloat
    let plotWidth: CGFloat
    let plotHeight: CGFloat
    let lower: Double
    let upper: Double
    let xs: [CGFloat]
    let ys: [CGFloat]

    func y(_ cents: Int64) -> CGFloat { yValue(Double(cents)) }

    func yValue(_ value: Double) -> CGFloat {
        let span = max(upper - lower, 0.0001)
        let fraction = (value - lower) / span
        return top + CGFloat(1 - fraction) * plotHeight
    }

    var plotBottom: CGFloat { top + plotHeight }
}

private struct FinanceCashFlowChartView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let forecast: FinanceCashFlowForecast
    let scenarioDays: [FinanceCashFlowDay]?
    let currency: String
    let hidden: Bool
    @Binding var selectedDay: String?

    private struct PlotPoint {
        let day: String
        let cents: Int64
    }

    private struct EventMark {
        let day: String
        let pointIndex: Int
        let cents: Int64
        let label: String?
        let income: Bool
    }

    var body: some View {
        GeometryReader { proxy in
            let geometry = chartGeometry(size: proxy.size)
            ZStack(alignment: .topLeading) {
                canvas(geometry)
                Color.clear
                    .frame(width: proxy.size.width, height: proxy.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture(coordinateSpace: .local) { location in
                        selectNearest(to: location, geometry: geometry)
                    }
                    .accessibilityHidden(true)
                marks(geometry)
                hitTargets(geometry)
                accessibilitySummary
            }
        }
    }

    private var basePoints: [PlotPoint] {
        var points: [PlotPoint] = []
        if let opening = forecast.openingBalanceCents {
            points.append(PlotPoint(day: forecast.openingDay, cents: opening))
        }
        points.append(contentsOf: forecast.days.map {
            PlotPoint(day: $0.day, cents: $0.closingBalanceCents)
        })
        return points
    }

    private var scenarioPoints: [PlotPoint]? {
        guard let scenarioDays else { return nil }
        var points: [PlotPoint] = []
        if let opening = forecast.openingBalanceCents {
            points.append(PlotPoint(day: forecast.openingDay, cents: opening))
        }
        points.append(contentsOf: scenarioDays.map {
            PlotPoint(day: $0.day, cents: $0.closingBalanceCents)
        })
        return points
    }

    /// 第一条计划或估算条目出现的那天开盘处换成虚线；之前只有已到账交易。
    private var projectedStartIndex: Int {
        guard let index = forecast.days.firstIndex(where: { day in
            day.entries.contains { $0.status != .realized }
        }) else {
            return basePoints.count - 1
        }
        return index
    }

    private func valueRange() -> (lower: Double, upper: Double) {
        var values = basePoints.map { Double($0.cents) }
        if let scenarioPoints {
            values.append(contentsOf: scenarioPoints.map { Double($0.cents) })
        }
        guard let minimum = values.min(), let maximum = values.max() else {
            return (-1, 1)
        }
        var lower = minimum
        var upper = maximum
        var span = upper - lower
        if span < 100 { span = 100 }
        let pad = span * 0.12
        lower -= pad
        upper += pad
        if minimum >= 0 { lower = max(0, lower) }
        if maximum <= 0 { upper = min(0, upper) }
        if upper - lower < 1 { upper = lower + 1 }
        return (lower, upper)
    }

    private func chartGeometry(size: CGSize) -> CashFlowChartGeometry {
        let axisWidth: CGFloat = 56
        let top: CGFloat = 22
        let bottom: CGFloat = 22
        let plotWidth = max(1, size.width - axisWidth)
        let plotHeight = max(1, size.height - top - bottom)
        let range = valueRange()
        let points = basePoints
        let xs: [CGFloat] = points.indices.map { index in
            guard points.count > 1 else { return axisWidth + plotWidth / 2 }
            return axisWidth + CGFloat(index) / CGFloat(points.count - 1) * plotWidth
        }
        let ys = points.map { point -> CGFloat in
            let span = max(range.upper - range.lower, 0.0001)
            let fraction = (Double(point.cents) - range.lower) / span
            return top + CGFloat(1 - fraction) * plotHeight
        }
        return CashFlowChartGeometry(size: size, axisWidth: axisWidth, top: top,
                                     plotWidth: plotWidth, plotHeight: plotHeight,
                                     lower: range.lower, upper: range.upper, xs: xs, ys: ys)
    }

    private func canvas(_ geometry: CashFlowChartGeometry) -> some View {
        ZStack(alignment: .topLeading) {
            grid(geometry)
            areaFill(geometry)
            baseLine(geometry)
            scenarioLine(geometry)
            dateLabels(geometry)
        }
        .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private func grid(_ geometry: CashFlowChartGeometry) -> some View {
        ForEach(0..<4, id: \.self) { step in
            let fraction = Double(step) / 3
            let value = geometry.lower + (geometry.upper - geometry.lower) * fraction
            let y = geometry.yValue(value)
            Path { path in
                path.move(to: CGPoint(x: geometry.axisWidth, y: y))
                path.addLine(to: CGPoint(x: geometry.axisWidth + geometry.plotWidth, y: y))
            }
            .stroke(palette.border, style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
            if !hidden {
                Text(axisText(value))
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
                    .lineLimit(1)
                    .frame(width: geometry.axisWidth - 8, alignment: .trailing)
                    .position(x: (geometry.axisWidth - 8) / 2, y: y)
            }
        }
        if geometry.lower < 0 && geometry.upper > 0 {
            Path { path in
                path.move(to: CGPoint(x: geometry.axisWidth, y: geometry.y(0)))
                path.addLine(to: CGPoint(x: geometry.axisWidth + geometry.plotWidth,
                                         y: geometry.y(0)))
            }
            .stroke(palette.disabledText.opacity(0.6), lineWidth: 1)
        }
    }

    private func areaFill(_ geometry: CashFlowChartGeometry) -> some View {
        Path { path in
            guard let firstY = geometry.ys.first, let lastX = geometry.xs.last else { return }
            path.move(to: CGPoint(x: geometry.xs[0], y: geometry.plotBottom))
            path.addLine(to: CGPoint(x: geometry.xs[0], y: firstY))
            for index in 1..<geometry.xs.count {
                path.addLine(to: CGPoint(x: geometry.xs[index], y: geometry.ys[index]))
            }
            path.addLine(to: CGPoint(x: lastX, y: geometry.plotBottom))
            path.closeSubpath()
        }
        .fill(LinearGradient(colors: [palette.accent.opacity(0.14), palette.accent.opacity(0.01)],
                             startPoint: .top, endPoint: .bottom))
    }

    private func baseLine(_ geometry: CashFlowChartGeometry) -> some View {
        ZStack {
            if projectedStartIndex > 0 {
                linePath(xs: geometry.xs, ys: geometry.ys, from: 0, through: projectedStartIndex)
                    .stroke(palette.accent,
                            style: StrokeStyle(lineWidth: 2.4, lineCap: .round, lineJoin: .round))
            }
            if projectedStartIndex < geometry.xs.count - 1 {
                linePath(xs: geometry.xs, ys: geometry.ys,
                         from: projectedStartIndex, through: geometry.xs.count - 1)
                    .stroke(palette.accent.opacity(0.9),
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round,
                                               dash: [6, 4]))
            }
        }
    }

    @ViewBuilder
    private func scenarioLine(_ geometry: CashFlowChartGeometry) -> some View {
        if let points = scenarioPoints, points.count == geometry.xs.count {
            let ys = points.map { geometry.y($0.cents) }
            linePath(xs: geometry.xs, ys: ys, from: 0, through: ys.count - 1)
                .stroke(palette.action.opacity(0.85),
                        style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round,
                                           dash: [3, 4]))
        }
    }

    private func linePath(xs: [CGFloat], ys: [CGFloat], from: Int, through: Int) -> Path {
        Path { path in
            guard from >= 0, through < xs.count, from <= through else { return }
            path.move(to: CGPoint(x: xs[from], y: ys[from]))
            if from < through {
                for index in (from + 1)...through {
                    path.addLine(to: CGPoint(x: xs[index], y: ys[index]))
                }
            }
        }
    }

    @ViewBuilder
    private func dateLabels(_ geometry: CashFlowChartGeometry) -> some View {
        Text(cashFlowDayLabel(forecast.openingDay))
            .vosFont(WorkspaceText.caption, monospacedDigit: true)
            .foregroundStyle(palette.tertiaryText)
            .lineLimit(1)
            .frame(width: 110, alignment: .leading)
            .position(x: geometry.axisWidth + 55, y: geometry.plotBottom + 12)
        if let last = forecast.days.last {
            Text(cashFlowDayLabel(last.day))
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .lineLimit(1)
                .frame(width: 110, alignment: .trailing)
                .position(x: geometry.axisWidth + geometry.plotWidth - 55,
                          y: geometry.plotBottom + 12)
        }
        if hidden {
            Text(FinanceMoney.hiddenText)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .position(x: geometry.axisWidth + geometry.plotWidth / 2, y: 10)
        }
    }

    private var eventMarks: [EventMark] {
        let ranked = forecast.days.filter { day in
            !day.entries.isEmpty && day.closingBalanceCents != day.openingBalanceCents
        }.sorted { left, right in
            abs(left.closingBalanceCents - left.openingBalanceCents)
                > abs(right.closingBalanceCents - right.openingBalanceCents)
        }
        let labelled = Set(ranked.prefix(4).map(\.day))
        return forecast.days.enumerated().compactMap { index, day in
            guard !day.entries.isEmpty else { return nil }
            let largest = day.entries.max { $0.amountCents < $1.amountCents }
            let label: String?
            if labelled.contains(day.day) {
                label = day.entries.count == 1
                    ? day.entries[0].name
                    : day.entries[0].name + " 等 " + String(day.entries.count) + " 项"
            } else {
                label = nil
            }
            return EventMark(day: day.day, pointIndex: index + 1,
                             cents: day.closingBalanceCents, label: label,
                             income: largest?.direction == .income)
        }
    }

    @ViewBuilder
    private func marks(_ geometry: CashFlowChartGeometry) -> some View {
        ForEach(eventMarks, id: \.day) { mark in
            Circle()
                .fill(mark.income ? palette.success : palette.outcome)
                .frame(width: 6.5, height: 6.5)
                .overlay { Circle().strokeBorder(palette.surface, lineWidth: 1) }
                .position(x: geometry.xs[mark.pointIndex], y: geometry.y(mark.cents))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            if let label = mark.label {
                Text(label)
                    .vosFont(WorkspaceText.caption.size, weight: .semibold)
                    .foregroundStyle(mark.income ? palette.success : palette.text)
                    .lineLimit(1)
                    .fixedSize()
                    .contentShape(Rectangle())
                    .onTapGesture { select(mark.day) }
                    .position(x: eventLabelX(geometry, index: mark.pointIndex),
                              y: eventLabelY(geometry, y: geometry.y(mark.cents)))
                    .help("查看 " + cashFlowDayLabel(mark.day) + " 的现金流明细")
                    .accessibilityHidden(true)
            }
        }
        if let low = forecast.lowestPoint, let index = pointIndex(for: low.day) {
            lowPointMarker
                .position(x: geometry.xs[index], y: geometry.y(low.balanceCents))
                .allowsHitTesting(false)
        }
        if let shortfall = forecast.earliestShortfall, let index = pointIndex(for: shortfall.day) {
            shortfallMarker
                .position(x: geometry.xs[index], y: geometry.y(shortfall.balanceCents))
                .allowsHitTesting(false)
        }
    }

    private var lowPointMarker: some View {
        ZStack {
            Circle().fill(palette.surface).frame(width: 12, height: 12)
            Circle().strokeBorder(palette.warning, lineWidth: 2).frame(width: 12, height: 12)
            Circle().fill(palette.warning).frame(width: 4, height: 4)
        }
        .accessibilityHidden(true)
    }

    private var shortfallMarker: some View {
        ZStack {
            Circle().fill(palette.surface).frame(width: 11, height: 11)
            Circle().fill(palette.danger).frame(width: 9, height: 9)
        }
        .accessibilityHidden(true)
    }

    private func eventLabelX(_ geometry: CashFlowChartGeometry, index: Int) -> CGFloat {
        let x = geometry.xs[index]
        let margin: CGFloat = 34
        return min(max(x, geometry.axisWidth + margin),
                   geometry.axisWidth + geometry.plotWidth - margin)
    }

    private func eventLabelY(_ geometry: CashFlowChartGeometry, y: CGFloat) -> CGFloat {
        y - 16 < geometry.top + 6 ? y + 18 : y - 16
    }

    private var hitDays: [String] {
        var seen = Set<String>()
        var days: [String] = []
        func add(_ day: String) {
            if seen.insert(day).inserted { days.append(day) }
        }
        for day in forecast.days where !day.entries.isEmpty {
            add(day.day)
        }
        if let low = forecast.lowestPoint { add(low.day) }
        if let shortfall = forecast.earliestShortfall { add(shortfall.day) }
        return days
    }

    @ViewBuilder
    private func hitTargets(_ geometry: CashFlowChartGeometry) -> some View {
        ForEach(hitDays, id: \.self) { day in
            Button {
                select(day)
            } label: {
                Color.clear
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: hitX(day, geometry: geometry), y: hitY(day, geometry: geometry))
            .help("查看 " + cashFlowDayLabel(day) + " 的现金流明细")
            .accessibilityLabel(dayAccessibilityLabel(day))
            .accessibilityHint("显示当日明细")
        }
    }

    private var accessibilitySummary: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .accessibilityElement()
            .accessibilityLabel("现金流曲线")
            .accessibilityValue(chartAccessibilityValue)
            .allowsHitTesting(false)
    }

    private func select(_ day: String) {
        withAnimation(reduceMotion ? nil : WorkspaceMotion.expand) {
            selectedDay = day
        }
    }

    private func selectNearest(to location: CGPoint, geometry: CashFlowChartGeometry) {
        guard basePoints.count > 1, geometry.plotWidth > 0 else { return }
        let fraction = (location.x - geometry.axisWidth) / geometry.plotWidth
        let clamped = min(max(fraction, 0), 1)
        let index = Int((clamped * CGFloat(basePoints.count - 1)).rounded())
        select(basePoints[index].day)
    }

    private func pointIndex(for day: String) -> Int? {
        if day == forecast.openingDay { return 0 }
        guard let index = forecast.days.firstIndex(where: { $0.day == day }) else { return nil }
        return index + 1
    }

    private func hitX(_ day: String, geometry: CashFlowChartGeometry) -> CGFloat {
        guard let index = pointIndex(for: day), geometry.xs.indices.contains(index) else {
            return geometry.axisWidth
        }
        return geometry.xs[index]
    }

    private func hitY(_ day: String, geometry: CashFlowChartGeometry) -> CGFloat {
        if day == forecast.openingDay, let opening = forecast.openingBalanceCents {
            return geometry.y(opening)
        }
        guard let entry = forecast.days.first(where: { $0.day == day }) else {
            return geometry.top
        }
        return geometry.y(entry.closingBalanceCents)
    }

    private func axisText(_ value: Double) -> String {
        let cents = Int64(value.rounded())
        let sign = cents < 0 ? "-" : ""
        let yuan = Double(cents == Int64.min ? Int64.max : abs(cents)) / 100
        if yuan >= 10_000 {
            let wan = String(format: "%.1f", yuan / 10_000)
            return sign + (wan.hasSuffix(".0") ? String(wan.dropLast(2)) : wan) + "万"
        }
        return sign + String(Int(yuan.rounded()))
    }

    private func chartMoney(_ cents: Int64) -> String {
        FinanceMoney.currencyText(cents: cents, currency: currency, hidden: false)
    }

    private var chartAccessibilityValue: String {
        if hidden { return FinanceMoney.hiddenText }
        guard let opening = forecast.openingBalanceCents else { return "起算余额尚未核对" }
        var parts = ["起算 " + cashFlowDayLabel(forecast.openingDay) + " " + chartMoney(opening)]
        if let last = forecast.days.last {
            parts.append("期末 " + cashFlowDayLabel(last.day) + " " + chartMoney(last.closingBalanceCents))
        }
        if let low = forecast.lowestPoint {
            parts.append("最低 " + cashFlowDayLabel(low.day) + " " + chartMoney(low.balanceCents))
        }
        if let shortfall = forecast.earliestShortfall {
            parts.append("最早缺口 " + cashFlowDayLabel(shortfall.day))
        }
        return parts.joined(separator: "；")
    }

    private func dayAccessibilityLabel(_ day: String) -> String {
        if hidden { return cashFlowDayLabel(day) + "，金额已隐藏" }
        if day == forecast.openingDay, let opening = forecast.openingBalanceCents {
            return cashFlowDayLabel(day) + "，起算日，余额 " + chartMoney(opening)
        }
        guard let entry = forecast.days.first(where: { $0.day == day }) else {
            return cashFlowDayLabel(day)
        }
        var parts = [cashFlowDayLabel(day), "收盘 " + chartMoney(entry.closingBalanceCents)]
        let names = entry.entries.map(\.name).joined(separator: "、")
        if !names.isEmpty { parts.append(names) }
        return parts.joined(separator: "，")
    }
}

// MARK: - 标签与金额

private func cashFlowDayLabel(_ day: String) -> String {
    guard let date = TimestampFormatting.dayDate(day) else { return day }
    return WorkspaceDateLabels.relativeDay(date)
}

private func cashFlowMonthLabel(_ month: String) -> String {
    guard let date = TimestampFormatting.monthDate(month) else { return month }
    return WorkspaceDateLabels.yearMonth(date)
}

private func cashFlowMagnitude(_ cents: Int64) -> Int64 {
    cents == Int64.min ? Int64.max : Swift.abs(cents)
}

private func cashFlowDirectionLabel(_ direction: FinanceEventDirection) -> String {
    switch direction {
    case .income: "收入"
    case .expense: "支出"
    }
}

private func cashFlowStatusLabel(_ status: FinanceCashFlowEntryStatus) -> String {
    switch status {
    case .realized: "已到账"
    case .planned: "已计划"
    case .estimated: "估算"
    case .scenario: "情景"
    }
}

private func cashFlowStatusTone(_ status: FinanceCashFlowEntryStatus) -> WorkspaceBadge.Tone {
    switch status {
    case .realized: .success
    case .planned: .accent
    case .estimated: .warning
    case .scenario: .warning
    }
}

private func cashFlowStatusBasis(_ status: FinanceCashFlowEntryStatus) -> String {
    switch status {
    case .realized: "账本已入账交易"
    case .planned: "手工周期款项"
    case .estimated: "计划导入的周期款项，尚未确认"
    case .scenario: "用户追加情景，试算不写账本"
    }
}