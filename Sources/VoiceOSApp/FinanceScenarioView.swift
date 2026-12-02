import SwiftUI
import VoiceOSCore

/// 长期情景视图。目标与当前可投资资产来自 F08 接口，轨迹由
/// FinanceScenario.project 纯计算给出；本视图只收集假设与呈现结果，不写账本。
struct FinanceScenarioView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var state: LoadState = .loading
    @State private var goals: [FinanceGoal] = []
    @State private var selectedGoalID = ""
    @State private var projection: FinanceGoalProjection?
    @State private var incomeText = ""
    @State private var budgetText = ""
    @State private var inflationText = ""
    @State private var rateText = ""
    @State private var formError = ""
    @State private var outcome: ScenarioOutcome?
    @State private var dirty = false

    private enum LoadState {
        case loading
        case ready
        case failed(String)
    }

    private struct ScenarioOutcome {
        let result: FinanceLongTermScenarioResult
        let overrides: FinanceScenarioOverrides
    }

    init(model: ControlCenter, amountHidden: Bool = false) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            switch state {
            case .loading:
                loadingRow
            case .failed(let message):
                failure(message)
            case .ready:
                if goals.isEmpty {
                    emptyState
                } else {
                    readyContent
                }
            }
        }
        .task { await reload() }
        .onChange(of: amountHidden) { _, hidden in
            if hidden {
                incomeText = ""
                budgetText = ""
                recompute()
            }
        }
    }

    private var currentGoal: FinanceGoal? {
        goals.first { $0.id == selectedGoalID }
    }

    private var readyContent: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            WorkspaceSectionHeading("长期情景", count: "\(goals.count) 个进行中目标")
            goalCard
            assumptionsCard
            if let outcome {
                resultCard(outcome)
            }
        }
    }

    // MARK: - 目标

    private var goalCard: some View {
        WorkspaceSettingsCard(
            title: "情景目标",
            subtitle: "目标资产口径与财务目标页一致：月预算 × 12 ÷ 年提取率。") {
            WorkspaceSettingsRow(
                title: "财务目标",
                subtitle: currentGoal.map { "目标年份 \($0.targetYear)" }) {
                Picker("财务目标", selection: goalSelection) {
                    ForEach(goals) { goal in
                        Text(goal.name).tag(goal.id)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .frame(maxWidth: 220, alignment: .trailing)
                .accessibilityLabel("财务目标")
                .accessibilityIdentifier("finance.scenario.goal")
            }
            WorkspaceSettingsValueRow(
                label: "当前购买力目标资产",
                detail: "F08 目标口径",
                value: projection?.targetAssetsCents.map {
                    scenarioMoney($0)
                } ?? "待确定")
            WorkspaceSettingsValueRow(
                label: "当前可投资资产",
                detail: projection?.dataDay.map { "数据日期 " + $0 },
                value: projection?.investableCents.map {
                    scenarioMoney($0)
                } ?? "待核对")
            WorkspaceSettingsValueRow(
                label: "目标年份",
                value: currentGoal.map { "\($0.targetYear)" } ?? "未设置",
                showsDivider: false)
        }
    }

    private var goalSelection: Binding<String> {
        Binding(
            get: { selectedGoalID },
            set: { newID in
                guard newID != selectedGoalID else { return }
                selectedGoalID = newID
                outcome = nil
                dirty = false
                formError = ""
                Task { await loadProjection(for: newID) }
            })
    }

    // MARK: - 假设表单

    private var assumptionsCard: some View {
        WorkspaceSettingsCard(
            title: "情景假设",
            subtitle: "收入与预算都是当前购买力。留空时月收入按未知处理，月预算与提取率沿用目标，通胀缺省为 0。") {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                HStack(alignment: .bottom, spacing: 12) {
                    scenarioField("月收入（元，留空为未知）", width: 170) {
                        if amountHidden {
                            hiddenFieldValue("finance.scenario.income")
                        } else {
                            TextField("未知", text: $incomeText)
                                .workspaceFieldSurface()
                                .accessibilityLabel("月收入，单位元，留空表示未知")
                                .accessibilityIdentifier("finance.scenario.income")
                                .onChange(of: incomeText) { _, _ in markDirty() }
                        }
                    }
                    scenarioField("月预算（元，留空沿用目标）", width: 170) {
                        if amountHidden {
                            hiddenFieldValue("finance.scenario.budget")
                        } else {
                            TextField("沿用目标", text: $budgetText)
                                .workspaceFieldSurface()
                                .accessibilityLabel("月预算，单位元，留空沿用目标")
                                .accessibilityIdentifier("finance.scenario.budget")
                                .onChange(of: budgetText) { _, _ in markDirty() }
                        }
                    }
                    Spacer(minLength: 0)
                }
                HStack(alignment: .bottom, spacing: 12) {
                    scenarioField("年化通胀（%）", width: 150) {
                        TextField("0", text: $inflationText)
                            .workspaceFieldSurface()
                            .accessibilityLabel("年化通胀，百分比")
                            .accessibilityIdentifier("finance.scenario.inflation")
                            .onChange(of: inflationText) { _, _ in markDirty() }
                    }
                    scenarioField("年提取率（%）", width: 150) {
                        TextField("沿用目标", text: $rateText)
                            .workspaceFieldSurface()
                            .accessibilityLabel("年提取率，百分比，留空沿用目标")
                            .accessibilityIdentifier("finance.scenario.rate")
                            .onChange(of: rateText) { _, _ in markDirty() }
                    }
                    Spacer(minLength: 0)
                }
                if amountHidden {
                    Text("金额已隐藏，月收入与月预算不能编辑；显示金额后可输入。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !formError.isEmpty {
                    WorkspaceNoticeText(message: formError, severity: .danger)
                } else if dirty {
                    Text("假设已修改，重新计算后更新结果。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                HStack {
                    Spacer(minLength: 8)
                    Button("计算情景", systemImage: "function") {
                        recompute()
                    }
                    .buttonStyle(.workspaceSecondary)
                    .accessibilityIdentifier("finance.scenario.run")
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func scenarioField<Content: View>(_ label: String, width: CGFloat,
                                              @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            content()
                .frame(width: width, alignment: .leading)
        }
    }

    private func hiddenFieldValue(_ identifier: String) -> some View {
        Text(FinanceMoney.hiddenText)
            .vosFont(WorkspaceText.body)
            .foregroundStyle(palette.tertiaryText)
            .frame(minWidth: 130, minHeight: WorkspaceMetrics.fieldHeight, alignment: .leading)
            .accessibilityLabel("金额已隐藏")
            .accessibilityIdentifier(identifier)
    }

    private func markDirty() {
        dirty = true
        formError = ""
    }

    // MARK: - 计算

    private func recompute() {
        guard let goal = currentGoal else {
            outcome = nil
            return
        }
        var overrides = FinanceScenarioOverrides()
        let trimmedIncome = amountHidden ? "" : incomeText.trimmingCharacters(in: .whitespaces)
        if !trimmedIncome.isEmpty {
            guard let cents = FinanceLedger.cents(from: trimmedIncome), cents >= 0 else {
                formError = "月收入请输入不小于零的金额（最多两位小数）。"
                outcome = nil
                return
            }
            overrides.monthlyIncomeCents = cents
        }
        let trimmedBudget = amountHidden ? "" : budgetText.trimmingCharacters(in: .whitespaces)
        if !trimmedBudget.isEmpty {
            guard let cents = FinanceLedger.cents(from: trimmedBudget), cents > 0 else {
                formError = "月预算请输入大于零的金额（最多两位小数）。"
                outcome = nil
                return
            }
            overrides.monthlyBudgetCents = cents
        }
        let trimmedInflation = inflationText.trimmingCharacters(in: .whitespaces)
        if !trimmedInflation.isEmpty {
            guard let bps = scenarioBps(fromPercentText: trimmedInflation) else {
                formError = "通胀请输入百分比数值，例如 3 或 3.5。"
                outcome = nil
                return
            }
            overrides.inflationBps = bps
        }
        let trimmedRate = rateText.trimmingCharacters(in: .whitespaces)
        if !trimmedRate.isEmpty {
            guard let bps = scenarioBps(fromPercentText: trimmedRate) else {
                formError = "提取率请输入百分比数值，例如 3 或 3.5。"
                outcome = nil
                return
            }
            overrides.withdrawalRateBps = bps
        }
        do {
            let result = try FinanceScenario.project(
                goal: goal,
                referenceDay: TimestampFormatting.dayString(Date()),
                investableCents: projection?.investableCents,
                overrides: overrides)
            outcome = ScenarioOutcome(result: result, overrides: overrides)
            formError = ""
            dirty = false
        } catch let error as FinanceScenarioValidationError {
            formError = error.message
            outcome = nil
        } catch {
            formError = "情景计算失败：" + error.localizedDescription
            outcome = nil
        }
    }

    private func scenarioBps(fromPercentText text: String) -> Int? {
        guard let percent = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        var value = percent * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 0, .plain)
        return NSDecimalNumber(decimal: rounded).intValue
    }

    // MARK: - 结果

    private func resultCard(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        return WorkspaceSettingsCard(
            title: "情景结果",
            subtitle: "数据日期 " + result.dataDay + " · 轨迹仅含储蓄累积，不含投资收益。") {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                assumptionRows(outcome)
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                targetRows(outcome)
                reachedRow(outcome)
                if !result.years.isEmpty {
                    trajectorySection(outcome)
                }
                gapsSection(outcome)
                conventionSection(outcome)
            }
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
        .accessibilityIdentifier("finance.scenario.result")
    }

    private func assumptionRows(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        let overrides = outcome.overrides
        return VStack(alignment: .leading, spacing: 6) {
            Text("假设清单")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
            assumptionRow(
                "月收入",
                value: result.assumptions.monthlyIncomeCents.map {
                    scenarioMoney($0)
                } ?? "未知",
                source: overrides.monthlyIncomeCents == nil ? "未知" : "用户覆盖",
                tone: overrides.monthlyIncomeCents == nil ? .neutral : .accent)
            assumptionRow(
                "月预算",
                value: scenarioMoney(result.assumptions.monthlyBudgetCents),
                source: overrides.monthlyBudgetCents == nil ? "沿用目标" : "用户覆盖",
                tone: overrides.monthlyBudgetCents == nil ? .neutral : .accent)
            assumptionRow(
                "年化通胀",
                value: scenarioBpsPercentText(result.assumptions.inflationBps),
                source: overrides.inflationBps == nil ? "缺省 0" : "用户覆盖",
                tone: overrides.inflationBps == nil ? .neutral : .accent)
            assumptionRow(
                "年提取率",
                value: scenarioBpsPercentText(result.assumptions.withdrawalRateBps),
                source: overrides.withdrawalRateBps == nil ? "沿用目标" : "用户覆盖",
                tone: overrides.withdrawalRateBps == nil ? .neutral : .accent)
        }
    }

    private func assumptionRow(_ label: String, value: String,
                               source: String, tone: WorkspaceBadge.Tone) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
                .frame(width: 64, alignment: .leading)
            Text(value)
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.text)
            Spacer(minLength: 8)
            WorkspaceBadge(text: source, tone: tone)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityElement(children: .combine)
    }

    private func targetRows(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        return VStack(alignment: .leading, spacing: 6) {
            Text("目标资产")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
            factRow("当前购买力目标", scenarioMoney(result.realTargetAssetsCents))
            factRow("目标年名义目标",
                    scenarioMoney(result.targetYearNominalTargetCents),
                    detail: "按 \(result.targetYear) 年名义预算折算")
            factRow("当前可投资资产",
                    result.startInvestableCents.map(scenarioMoney) ?? "待核对",
                    detail: result.startInvestableCents == nil ? "不以零顶替" : nil)
        }
    }

    private func factRow(_ label: String, _ value: String, detail: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            if let detail {
                Text(detail)
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            Spacer(minLength: 12)
            Text(value)
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityElement(children: .combine)
    }

    private func reachedRow(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("达成判断")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 12)
            Text(scenarioReachedText(result))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(scenarioReachedTint(result))
                .accessibilityIdentifier("finance.scenario.reachedYear")
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityElement(children: .combine)
    }

    private func scenarioReachedText(_ result: FinanceLongTermScenarioResult) -> String {
        if result.years.isEmpty { return "未生成轨迹" }
        if let year = result.reachedYear { return "达成年份 \(year)" }
        return "目标年内未达成"
    }

    private func scenarioReachedTint(_ result: FinanceLongTermScenarioResult) -> Color {
        if result.years.isEmpty { return palette.tertiaryText }
        return result.reachedYear == nil ? palette.warning : palette.success
    }

    private func trajectorySection(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        return VStack(alignment: .leading, spacing: 10) {
            Text("逐年轨迹")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
            FinanceScenarioChart(years: result.years, hidden: amountHidden)
                .frame(height: 200)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
            HStack(spacing: 18) {
                legendDot(color: palette.accent, label: "年末资产")
                legendDot(color: palette.success.opacity(0.75), label: "当年名义目标")
            }
            .frame(maxWidth: .infinity)
            trajectoryTable(result)
            Text("第 0 年只含当前资产，不计储蓄；名义收入与预算按同一通胀率放大。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func trajectoryTable(_ result: FinanceLongTermScenarioResult) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                GridRow {
                    tableHeader("年份")
                    tableHeader("名义月收入")
                    tableHeader("名义月预算")
                    tableHeader("年储蓄")
                    tableHeader("年末资产")
                    tableHeader("当年名义目标")
                    tableHeader("达成")
                }
                ForEach(Array(result.years.enumerated()), id: \.offset) { _, row in
                    GridRow {
                        tableValue("\(row.year)")
                        tableValue(scenarioMoney(row.monthlyIncomeCents))
                        tableValue(scenarioMoney(row.monthlyBudgetCents))
                        tableValue(scenarioMoney(row.annualSavingsCents))
                        tableValue(scenarioMoney(row.projectedAssetsCents))
                        tableValue(scenarioMoney(row.nominalTargetAssetsCents))
                        Text(row.reached ? "达成" : "未达")
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(row.reached ? palette.success : palette.tertiaryText)
                    }
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
        }
    }

    private func tableHeader(_ text: String) -> some View {
        Text(text)
            .vosFont(WorkspaceText.caption.size, weight: .semibold)
            .foregroundStyle(palette.tertiaryText)
            .lineLimit(1)
    }

    private func tableValue(_ text: String) -> some View {
        Text(text)
            .vosFont(WorkspaceText.meta, monospacedDigit: true)
            .foregroundStyle(palette.text)
            .lineLimit(1)
    }

    private func legendDot(color: Color, label: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func gapsSection(_ outcome: ScenarioOutcome) -> some View {
        let gaps = outcome.result.gaps
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("数据缺口")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text(gaps.isEmpty ? "无" : "\(gaps.count) 项")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(gaps.isEmpty ? palette.tertiaryText : palette.warning)
                Spacer(minLength: 0)
            }
            if gaps.isEmpty {
                Text("收入、资产与目标参数均已齐全，轨迹可以计算。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(gaps.enumerated()), id: \.offset) { _, gap in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.circle")
                            .vosFont(WorkspaceText.caption.size, weight: .semibold)
                            .foregroundStyle(palette.warning)
                            .accessibilityHidden(true)
                        Text(scenarioGapMessage(gap, result: outcome.result))
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityIdentifier("finance.scenario.gaps")
    }

    private func scenarioGapMessage(_ gap: FinanceScenarioGap,
                                    result: FinanceLongTermScenarioResult) -> String {
        switch gap {
        case .incomeUnknown:
            return "收入未知，未生成轨迹。填写月收入后可计算。"
        case .investableUnknown:
            return "当前可投资资产待核对，未生成轨迹。先补齐目标计入账户的余额。"
        case .budgetExceedsIncome:
            return "月预算高于月收入，净储蓄为负，资产轨迹持续下降。"
        case .notReachedByTargetYear:
            return "目标年内未达成（\(result.targetYear)）。可调整假设后重算。"
        }
    }

    private func conventionSection(_ outcome: ScenarioOutcome) -> some View {
        let result = outcome.result
        return VStack(alignment: .leading, spacing: 4) {
            Text("口径")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
            Text("轨迹只含储蓄累积，不含投资收益；收入与预算按同一通胀率放大，因此实际达成节奏对通胀不敏感。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Text("目标资产 = 年预算 ÷ 年提取率；目标年名义目标按年化通胀逐年的名义预算折算。数据日期 \(result.dataDay)。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
    }

    // MARK: - 加载与空态

    private var emptyState: some View {
        WorkspaceCard {
            WorkspaceEmptyState(
                title: "还没有进行中的财务目标",
                systemImage: "target",
                description: "长期情景以财务目标为基线。先在「规划」中创建或恢复一个目标。")
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在读取长期情景…")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "长期情景读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func reload() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法读取长期情景")
            return
        }
        if goals.isEmpty { state = .loading }
        do {
            let loaded = try await store.financeGoals(status: .active)
            guard !Task.isCancelled else { return }
            goals = loaded
            if !loaded.contains(where: { $0.id == selectedGoalID }) {
                selectedGoalID = loaded.first?.id ?? ""
            }
            if let goalID = loaded.first(where: { $0.id == selectedGoalID })?.id {
                projection = try await store.financeGoalProjection(goalID: goalID)
            } else {
                projection = nil
            }
            guard !Task.isCancelled else { return }
            state = .ready
            recompute()
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private func loadProjection(for goalID: String) async {
        guard let store = model.store else {
            formError = "资料库尚未打开，无法读取目标进度"
            return
        }
        do {
            let loaded = try await store.financeGoalProjection(goalID: goalID)
            guard !Task.isCancelled, selectedGoalID == goalID else { return }
            projection = loaded
            recompute()
        } catch {
            guard !Task.isCancelled, selectedGoalID == goalID else { return }
            projection = nil
            formError = "目标进度读取失败：" + error.localizedDescription
        }
    }

    // MARK: - 格式化

    private func scenarioMoney(_ cents: Int64) -> String {
        FinanceMoney.currencyText(cents: cents, currency: "CNY", hidden: amountHidden)
    }

    private func scenarioBpsPercentText(_ bps: Int) -> String {
        let sign = bps < 0 ? "-" : ""
        let magnitude = bps.magnitude
        let whole = magnitude / 100
        let fraction = magnitude % 100
        let fractionText = fraction < 10 ? "0\(fraction)" : "\(fraction)"
        return sign + "\(whole)." + fractionText + "%"
    }
}

// MARK: - 资产与目标柱状对照

private struct FinanceScenarioChart: View {
    @Environment(\.workspacePalette) private var palette
    let years: [FinanceScenarioYear]
    let hidden: Bool

    var body: some View {
        GeometryReader { proxy in
            chart(size: proxy.size)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("年末资产与当年名义目标")
        .accessibilityValue(accessibilityValue)
    }

    private func chart(size: CGSize) -> some View {
        let width = max(1, size.width)
        let height = max(1, size.height)
        let gutter: CGFloat = hidden ? 0 : 56
        let plotWidth = max(1, width - gutter)
        let plotHeight = max(1, height - 26)
        let bounds = valueBounds()
        return ZStack(alignment: .topLeading) {
            gridLayer(gutter: gutter, plotWidth: plotWidth,
                      plotHeight: plotHeight, bounds: bounds)
            barsLayer(gutter: gutter, plotWidth: plotWidth,
                      plotHeight: plotHeight, bounds: bounds)
            labelLayer(gutter: gutter, plotWidth: plotWidth, plotHeight: plotHeight)
        }
    }

    private func valueBounds() -> (lower: Double, upper: Double) {
        var values: [Double] = [0]
        for row in years {
            values.append(Double(row.projectedAssetsCents))
            values.append(Double(row.nominalTargetAssetsCents))
        }
        guard let minimum = values.min(), let maximum = values.max() else { return (0, 1) }
        let span = max(maximum - minimum, 1)
        let padding = span * 0.12
        return (minimum - padding, maximum + padding)
    }

    private func yPosition(_ cents: Int64, height: CGFloat,
                           bounds: (lower: Double, upper: Double)) -> CGFloat {
        let fraction = (Double(cents) - bounds.lower) / (bounds.upper - bounds.lower)
        return height - CGFloat(min(1, max(0, fraction))) * height
    }

    private func gridLayer(gutter: CGFloat, plotWidth: CGFloat,
                           plotHeight: CGFloat, bounds: (lower: Double, upper: Double)) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach([0.0, 0.5, 1.0], id: \.self) { fraction in
                let y = plotHeight * CGFloat(1 - fraction)
                Path { path in
                    path.move(to: CGPoint(x: gutter, y: y))
                    path.addLine(to: CGPoint(x: gutter + plotWidth, y: y))
                }
                .stroke(palette.border.opacity(0.6),
                        style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                if !hidden {
                    Text(axisText(bounds.lower + (bounds.upper - bounds.lower) * fraction))
                        .vosFont(WorkspaceText.caption, monospacedDigit: true)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                        .frame(width: max(10, gutter - 10), alignment: .trailing)
                        .position(x: max(10, gutter - 10) / 2, y: y)
                }
            }
        }
    }

    private func barsLayer(gutter: CGFloat, plotWidth: CGFloat,
                           plotHeight: CGFloat, bounds: (lower: Double, upper: Double)) -> some View {
        let count = max(1, years.count)
        let groupWidth = plotWidth / CGFloat(count)
        let barWidth = max(2, min(14, groupWidth * 0.28))
        let zeroY = yPosition(0, height: plotHeight, bounds: bounds)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(years.enumerated()), id: \.offset) { index, row in
                let center = gutter + groupWidth * (CGFloat(index) + 0.5)
                bar(cents: row.projectedAssetsCents,
                    centerX: center - barWidth * 0.6,
                    width: barWidth, zeroY: zeroY,
                    plotHeight: plotHeight, bounds: bounds,
                    color: row.reached ? palette.accent : palette.accent.opacity(0.55))
                bar(cents: row.nominalTargetAssetsCents,
                    centerX: center + barWidth * 0.6,
                    width: barWidth, zeroY: zeroY,
                    plotHeight: plotHeight, bounds: bounds,
                    color: palette.success.opacity(0.75))
            }
        }
    }

    private func bar(cents: Int64, centerX: CGFloat, width: CGFloat, zeroY: CGFloat,
                     plotHeight: CGFloat, bounds: (lower: Double, upper: Double),
                     color: Color) -> some View {
        let valueY = yPosition(cents, height: plotHeight, bounds: bounds)
        let barHeight = max(1, abs(valueY - zeroY))
        return RoundedRectangle(cornerRadius: 2)
            .fill(color)
            .frame(width: width, height: barHeight)
            .position(x: centerX, y: min(valueY, zeroY) + barHeight / 2)
            .accessibilityHidden(true)
    }

    private func labelLayer(gutter: CGFloat, plotWidth: CGFloat, plotHeight: CGFloat) -> some View {
        let count = years.count
        let groupWidth = plotWidth / CGFloat(max(1, count))
        var indexes: [Int] = []
        if count > 0 {
            indexes = [0, count / 2, count - 1]
        }
        var seen = Set<Int>()
        let labels = indexes.filter { seen.insert($0).inserted }
        return ZStack(alignment: .topLeading) {
            ForEach(labels, id: \.self) { index in
                let raw = groupWidth * (CGFloat(index) + 0.5)
                let x = gutter + min(max(raw, 34), max(34, plotWidth - 34))
                Text("\(years[index].year)")
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
                    .frame(width: 64)
                    .position(x: x, y: plotHeight + 14)
            }
        }
    }

    private func axisText(_ value: Double) -> String {
        let cents = Int64(value.rounded())
        let sign = cents < 0 ? "-" : ""
        let yuan = Double(cents.magnitude) / 100
        if yuan >= 10_000 {
            let wan = yuan / 10_000
            let text = String(format: "%.1f", wan)
            return sign + "¥" + (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + "万"
        }
        return sign + "¥" + String(Int(yuan.rounded()))
    }

    private var accessibilityValue: String {
        if hidden { return FinanceMoney.hiddenText }
        guard let first = years.first, let last = years.last else { return "尚无轨迹" }
        let target = FinanceMoney.currencyText(cents: last.nominalTargetAssetsCents,
                                               currency: "CNY", hidden: false)
        let assets = FinanceMoney.currencyText(cents: last.projectedAssetsCents,
                                               currency: "CNY", hidden: false)
        return "\(first.year) 年至 \(last.year) 年；\(last.year) 年末资产 \(assets)，当年名义目标 \(target)"
    }
}