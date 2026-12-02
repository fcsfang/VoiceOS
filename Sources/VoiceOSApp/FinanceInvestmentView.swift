import SwiftUI
import VoiceOSCore

/// 图 7 的投资详情。自包含视图：账户、估值观测与投资活动来自 VoiceOSStore，
/// 净投入、盈亏与缺口口径全部由 FinanceInvestment 纯函数给出；本视图只做呈现与
/// 活动增删改，不修改引擎，也不负责标签接线。金额隐藏由外部传入并贯穿所有读数。
struct FinanceInvestmentView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool
    private let openAssets: (() -> Void)?

    @State private var accounts: [FinanceAccount] = []
    @State private var groups: [FinanceInvestmentCurrencyPosition] = []
    @State private var activities: [FinanceInvestmentActivity] = []
    @State private var chartModels: [String: InvestmentChartModel] = [:]
    @State private var loadState: LoadState = .loading
    @State private var selectedAccountID: String?

    @State private var formAccountID: String?
    @State private var editingActivityID: String?
    @State private var formKind: FinanceInvestmentActivityKind = .externalIn
    @State private var formAmount = ""
    @State private var formDay = Date()
    @State private var formCost = ""
    @State private var formNote = ""
    @State private var formError = ""
    @State private var formSaving = false
    @State private var pendingDelete: FinanceInvestmentActivity?

    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    init(model: ControlCenter, amountHidden: Bool, openAssets: (() -> Void)? = nil) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
        self.openAssets = openAssets
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            content
        }
        .task { await reload() }
        .onChange(of: selectedAccountID) { _, _ in resetActivityForm() }
        .onChange(of: amountHidden) { _, hidden in
            if hidden {
                formAmount = ""
                formCost = ""
                formError = ""
            }
        }
        .confirmationDialog("删除投资活动？", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { activity in
            Button("删除", role: .destructive) { Task { await deleteActivity(activity) } }
            Button("取消", role: .cancel) {}
        } message: { activity in
            Text(deleteMessage(activity))
        }
    }

    @ViewBuilder private var content: some View {
        switch loadState {
        case .failed(let message):
            failure(message)
        case .loading:
            if accounts.isEmpty {
                loadingRow("正在读取投资账户…")
            } else {
                loadedContent
            }
        case .loaded:
            loadedContent
        }
    }

    @ViewBuilder private var loadedContent: some View {
        if accounts.isEmpty {
            emptyState
        } else {
            ForEach(groups, id: \.currency) { group in
                InvestmentCurrencySummary(group: group,
                                          accountNames: accountNames,
                                          hidden: amountHidden,
                                          multiCurrency: groups.count > 1)
                InvestmentChartCard(model: chartModels[group.currency] ?? .empty,
                                    group: group,
                                    hidden: amountHidden,
                                    multiCurrency: groups.count > 1)
            }
            accountsCard
        }
        FinancePerformanceSection(model: model, amountHidden: amountHidden)
    }

    private var accountNames: [String: String] {
        Dictionary(uniqueKeysWithValues: groups.flatMap(\.positions).map {
            ($0.accountID, $0.accountName)
        })
    }

    // MARK: - 账户区

    private var accountsCard: some View {
        WorkspaceSettingsCard(
            title: "投资账户",
            subtitle: groups.count > 1
                ? "按币种分组；选择账户查看口径、缺口与活动明细。各币种分别列示，不折算汇率。"
                : "选择账户查看口径、缺口与活动明细，可记录或订正外部投入、买卖、分红与费用。") {
            ForEach(Array(groups.enumerated()), id: \.element.currency) { groupIndex, group in
                VStack(alignment: .leading, spacing: 0) {
                    if groupIndex > 0 {
                        WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    }
                    currencyHeader(group.currency)
                    ForEach(Array(group.positions.enumerated()), id: \.element.accountID) { index, position in
                        accountRowBlock(position, showsDivider: index > 0)
                    }
                }
            }
        }
    }

    private func currencyHeader(_ currency: String) -> some View {
        Text(investmentCurrencyLabel(currency) + " · " + currency)
            .vosFont(WorkspaceText.caption.size, weight: .semibold)
            .foregroundStyle(palette.tertiaryText)
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, 8)
    }

    private func accountRowBlock(_ position: FinanceInvestmentPosition,
                                 showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider {
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            accountRow(position)
            if selectedAccountID == position.accountID {
                accountDetail(position)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.bottom, WorkspaceMetrics.rowPadding)
            }
        }
    }

    private func accountRow(_ position: FinanceInvestmentPosition) -> some View {
        let selected = selectedAccountID == position.accountID
        let subtitle = accountSubtitle(position)
        return Button {
            withAnimation(reduceMotion ? nil : WorkspaceMotion.expand) {
                selectedAccountID = selected ? nil : position.accountID
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .vosFont(WorkspaceText.meta.size, weight: .medium)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(position.accountName)
                            .vosFont(WorkspaceText.body)
                            .lineLimit(1)
                        ForEach(gapBadges(position)) { badge in
                            WorkspaceBadge(text: badge.text, tone: badge.tone)
                        }
                    }
                    Text(subtitle)
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                        .help(subtitle)
                }
                Spacer(minLength: 12)
                Text(accountValueText(position))
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(position.portfolioValueCents == nil ? palette.tertiaryText : palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Image(systemName: selected ? "chevron.down" : "chevron.right")
                    .vosFont(WorkspaceText.caption.size, weight: .semibold)
                    .foregroundStyle(palette.disabledText)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
            .frame(minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.controlRadius, isSelected: selected)
        .accessibilityLabel(accountAccessibilityLabel(position))
        .accessibilityHint(selected ? "收起账户详情" : "展开账户详情")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func accountSubtitle(_ position: FinanceInvestmentPosition) -> String {
        var parts: [String] = []
        if let day = position.valuationDay {
            parts.append("最近估值 " + day)
        } else {
            parts.append("尚无估值")
        }
        parts.append("净投入 " + investmentMoney(cents: position.netInvestedCents,
                                             currency: position.currency, hidden: amountHidden))
        if !position.gaps.isEmpty {
            parts.append("\(position.gaps.count) 项缺口")
        }
        return parts.joined(separator: " · ")
    }

    private func accountValueText(_ position: FinanceInvestmentPosition) -> String {
        guard let cents = position.portfolioValueCents else { return "待核对" }
        return investmentMoney(cents: cents, currency: position.currency, hidden: amountHidden)
    }

    private func accountAccessibilityLabel(_ position: FinanceInvestmentPosition) -> String {
        var parts = [position.accountName, "投资账户", investmentCurrencyLabel(position.currency)]
        if let cents = position.portfolioValueCents {
            parts.append("组合价值 " + investmentMoney(cents: cents, currency: position.currency,
                                                    hidden: amountHidden))
        } else {
            parts.append("尚无估值")
        }
        parts.append("净外部投入 " + investmentMoney(cents: position.netInvestedCents,
                                                currency: position.currency, hidden: amountHidden))
        for gap in position.gaps {
            parts.append(investmentGapLabel(gap.kind))
        }
        return parts.joined(separator: "，")
    }

    private func gapBadges(_ position: FinanceInvestmentPosition) -> [InvestmentGapBadge] {
        var ordered: [FinanceInvestmentGapKind] = []
        for gap in position.gaps where !ordered.contains(gap.kind) {
            ordered.append(gap.kind)
        }
        return ordered.map { kind in
            if kind == .incompleteCostBasis, position.pendingCostBasisSellCount > 1 {
                return InvestmentGapBadge(id: kind.rawValue + "-count",
                                          text: "成本待补 ×\(position.pendingCostBasisSellCount)",
                                          tone: .warning)
            }
            return InvestmentGapBadge(id: kind.rawValue,
                                      text: investmentGapLabel(kind), tone: .warning)
        }
    }

    private func accountDetail(_ position: FinanceInvestmentPosition) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            detailHeader(position)
            detailFacts(position)
            gapSection(position)
            activitiesSection(position)
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private func detailHeader(_ position: FinanceInvestmentPosition) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(position.accountName)
                .vosFont(WorkspaceText.rowTitle)
            WorkspaceBadge(text: investmentCurrencyLabel(position.currency), tone: .neutral)
            Spacer(minLength: 12)
            if let day = position.valuationDay {
                Text("估值日 " + day)
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
            }
        }
    }

    private func detailFacts(_ position: FinanceInvestmentPosition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            factRow("组合价值", position.portfolioValueCents.map {
                investmentMoney(cents: $0, currency: position.currency, hidden: amountHidden)
            } ?? "待核对")
            factRow("净外部投入", investmentMoney(cents: position.netInvestedCents,
                                             currency: position.currency, hidden: amountHidden))
            factRow("外部转入", investmentMoney(cents: position.externalInCents,
                                           currency: position.currency, hidden: amountHidden))
            factRow("外部转出", investmentMoney(cents: position.externalOutCents,
                                           currency: position.currency, hidden: amountHidden))
            factRow("分红", investmentMoney(cents: position.dividendCents,
                                         currency: position.currency, hidden: amountHidden))
            factRow("费用", investmentMoney(cents: position.feeCents,
                                         currency: position.currency, hidden: amountHidden))
            factRow("累计盈亏", position.cumulativePnlCents.map {
                investmentSignedMoney(cents: $0, currency: position.currency, hidden: amountHidden)
            } ?? "暂不计算")
            factRow("已实现盈亏", position.realizedPnlCents.map {
                investmentSignedMoney(cents: $0, currency: position.currency, hidden: amountHidden)
            } ?? "待补")
            factRow("未实现盈亏", position.unrealizedPnlCents.map {
                investmentSignedMoney(cents: $0, currency: position.currency, hidden: amountHidden)
            } ?? "待补")
            factRow("累计比例", position.cumulativeBps.map {
                amountHidden ? FinanceMoney.hiddenText : investmentPercentText($0)
            } ?? "不可计算")
        }
    }

    private func factRow(_ label: String, _ value: String) -> some View {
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

    private func gapSection(_ position: FinanceInvestmentPosition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("数据缺口")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text(position.gaps.isEmpty ? "无" : "\(position.gaps.count) 项")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(position.gaps.isEmpty ? palette.tertiaryText : palette.warning)
                Spacer(minLength: 0)
            }
            if position.gaps.isEmpty {
                Text("估值与投入历史完整，累计盈亏按组合价值减净外部投入计算。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(position.gaps.indices, id: \.self) { index in
                    let gap = position.gaps[index]
                    VStack(alignment: .leading, spacing: 2) {
                        Text(investmentGapLabel(gap.kind) + (gap.day.map { " · " + $0 } ?? ""))
                            .vosFont(WorkspaceText.caption.size, weight: .semibold)
                            .foregroundStyle(palette.warning)
                        Text(investmentGapExplanation(gap.kind))
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - 活动明细与表单

    private func accountActivities(_ accountID: String) -> [FinanceInvestmentActivity] {
        activities.filter { $0.accountID == accountID }.sorted {
            $0.day == $1.day ? $0.id > $1.id : $0.day > $1.day
        }
    }

    private func activitiesSection(_ position: FinanceInvestmentPosition) -> some View {
        let list = accountActivities(position.accountID)
        let formOpen = formAccountID == position.accountID
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("活动明细")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("\(list.count) 笔")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 8)
                Button(formOpen && editingActivityID == nil ? "收起表单" : "新增活动",
                       systemImage: formOpen && editingActivityID == nil ? "xmark" : "plus") {
                    if formOpen && editingActivityID == nil {
                        resetActivityForm()
                    } else {
                        beginCreate(position)
                    }
                }
                .buttonStyle(.workspaceSecondaryCompact)
                .disabled(formSaving || amountHidden)
                .help(amountHidden ? "显示金额后才能记录活动" : "记录投资活动")
                .accessibilityIdentifier("finance.investment.activity.add")
            }
            if list.isEmpty {
                Text("还没有投资活动。先记录一笔外部转入，净投入与盈亏才有依据。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(list.enumerated()), id: \.element.id) { index, activity in
                        if index > 0 { WorkspaceListDivider() }
                        activityRow(activity, accountID: position.accountID)
                    }
                }
            }
            if formOpen {
                activityForm(position)
            }
        }
    }

    private func activityRow(_ activity: FinanceInvestmentActivity,
                             accountID: String) -> some View {
        let title = investmentKindLabel(activity.kind)
        return HStack(alignment: .top, spacing: 10) {
            Text(investmentDayLabel(activity.day))
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 52, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .vosFont(WorkspaceText.body)
                    WorkspaceBadge(text: investmentSourceLabel(activity.source), tone: .neutral)
                }
                if activity.kind == .sell {
                    Text(activity.costBasisCents.map {
                        "成本 " + investmentMoney(cents: $0, currency: activity.currency, hidden: amountHidden)
                    } ?? "成本待补")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(activity.costBasisCents == nil ? palette.warning : palette.secondaryText)
                }
                if !activity.note.isEmpty {
                    Text(activity.note)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(2)
                        .help(activity.note)
                }
            }
            Spacer(minLength: 12)
            Text(activityAmountText(activity))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(activityAmountTint(activity))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            HStack(spacing: 2) {
                WorkspaceIconButton(systemImage: "pencil", label: "编辑活动") {
                    beginEdit(activity)
                }
                .disabled(formSaving)
                WorkspaceIconButton(systemImage: "trash", label: "删除活动") {
                    pendingDelete = activity
                }
                .disabled(formSaving)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(activityAccessibilityLabel(activity))
    }

    private func activityAmountText(_ activity: FinanceInvestmentActivity) -> String {
        guard !amountHidden else { return FinanceMoney.hiddenText }
        let magnitude = activity.amountCents.magnitude
        let body = FinanceMoney.currencyText(cents: Int64(clamping: magnitude),
                                             currency: activity.currency, hidden: false)
        switch activity.kind {
        case .externalIn, .dividend: return "+" + body
        case .externalOut, .fee: return "-" + body
        case .buy, .sell: return body
        }
    }

    private func activityAmountTint(_ activity: FinanceInvestmentActivity) -> Color {
        switch activity.kind {
        case .externalIn, .dividend: return palette.success
        case .externalOut: return palette.danger
        case .fee: return palette.warning
        case .buy, .sell: return palette.secondaryText
        }
    }

    private func activityAccessibilityLabel(_ activity: FinanceInvestmentActivity) -> String {
        var parts = [investmentDayLabel(activity.day), investmentKindLabel(activity.kind),
                     activityAmountText(activity)]
        if activity.kind == .sell {
            parts.append(activity.costBasisCents.map {
                "成本 " + investmentMoney(cents: $0, currency: activity.currency, hidden: amountHidden)
            } ?? "成本待补")
        }
        parts.append("来源 " + investmentSourceLabel(activity.source))
        if !activity.note.isEmpty { parts.append(activity.note) }
        return parts.joined(separator: "，")
    }

    private func activityForm(_ position: FinanceInvestmentPosition) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            WorkspaceListDivider()
            HStack(spacing: 8) {
                Text(editingActivityID == nil ? "记录活动" : "编辑活动")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                if editingActivityID != nil {
                    Text("来源保持不变")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .bottom, spacing: 12) {
                formField("类型") {
                    Picker("类型", selection: $formKind) {
                        ForEach(FinanceInvestmentActivityKind.allCases, id: \.self) { kind in
                            Text(investmentKindLabel(kind)).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .accessibilityLabel("活动类型")
                }
                formField("金额（元）") {
                    if amountHidden {
                        Text(FinanceMoney.hiddenText)
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.tertiaryText)
                            .frame(minWidth: 130, minHeight: WorkspaceMetrics.fieldHeight, alignment: .leading)
                            .accessibilityLabel("金额已隐藏")
                    } else {
                        TextField("如 12000.00", text: $formAmount)
                            .workspaceFieldSurface()
                            .frame(width: 130)
                            .accessibilityLabel("活动金额，单位元")
                            .accessibilityIdentifier("finance.investment.activity.amount")
                    }
                }
                formField("发生日期") {
                    DatePicker("发生日期", selection: $formDay, in: ...Date(),
                               displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("发生日期")
                }
                Spacer(minLength: 0)
            }
            HStack(alignment: .bottom, spacing: 12) {
                if formKind == .sell {
                    formField("成本（元，留空表示待补）") {
                        if amountHidden {
                            Text(FinanceMoney.hiddenText)
                                .vosFont(WorkspaceText.body)
                                .foregroundStyle(palette.tertiaryText)
                                .frame(minWidth: 130, minHeight: WorkspaceMetrics.fieldHeight,
                                       alignment: .leading)
                        } else {
                            TextField("可留空", text: $formCost)
                                .workspaceFieldSurface()
                                .frame(width: 130)
                                .accessibilityLabel("卖出成本，单位元")
                                .accessibilityIdentifier("finance.investment.activity.cost")
                        }
                    }
                }
                formField("备注") {
                    TextField("可选", text: $formNote)
                        .workspaceFieldSurface()
                        .frame(minWidth: 180, maxWidth: .infinity)
                        .accessibilityLabel("活动备注")
                        .accessibilityIdentifier("finance.investment.activity.note")
                }
            }
            Text("外部转入与转出改变净投入；账户内买卖、分红与费用不改净投入，只通过估值计入盈亏。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            if amountHidden {
                Text("显示金额后才能记录活动。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            if !formError.isEmpty {
                WorkspaceNoticeText(message: formError, severity: .danger)
            }
            HStack {
                Spacer(minLength: 8)
                Button("取消") { resetActivityForm() }
                    .buttonStyle(.workspaceQuiet)
                    .disabled(formSaving)
                Button(formSaving ? "正在保存…" : (editingActivityID == nil ? "记录活动" : "保存修改")) {
                    Task { await saveActivity() }
                }
                .buttonStyle(.workspaceSecondary)
                .disabled(formSaving || amountHidden)
                .accessibilityIdentifier("finance.investment.activity.save")
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.selection, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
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

    // MARK: - 表单动作

    private func beginCreate(_ position: FinanceInvestmentPosition) {
        formAccountID = position.accountID
        editingActivityID = nil
        formKind = .externalIn
        formAmount = ""
        formDay = Date()
        formCost = ""
        formNote = ""
        formError = ""
    }

    private func beginEdit(_ activity: FinanceInvestmentActivity) {
        formAccountID = activity.accountID
        editingActivityID = activity.id
        formKind = activity.kind
        formAmount = amountHidden ? "" : investmentYuanText(activity.amountCents)
        formDay = TimestampFormatting.dayDate(activity.day) ?? Date()
        if activity.kind == .sell, let cost = activity.costBasisCents {
            formCost = amountHidden ? "" : investmentYuanText(cost)
        } else {
            formCost = ""
        }
        formNote = activity.note
        formError = ""
    }

    private func resetActivityForm() {
        formAccountID = nil
        editingActivityID = nil
        formKind = .externalIn
        formAmount = ""
        formDay = Date()
        formCost = ""
        formNote = ""
        formError = ""
    }

    private func saveActivity() async {
        guard !formSaving, !amountHidden, let accountID = formAccountID else { return }
        let trimmedAmount = formAmount.trimmingCharacters(in: .whitespaces)
        guard let cents = FinanceLedger.cents(from: trimmedAmount), cents > 0 else {
            formError = "请输入有效金额（最多两位小数，且大于零）"
            return
        }
        var costBasis: Int64?
        if formKind == .sell {
            let trimmedCost = formCost.trimmingCharacters(in: .whitespaces)
            if !trimmedCost.isEmpty {
                guard let parsed = FinanceLedger.cents(from: trimmedCost), parsed >= 0 else {
                    formError = "请输入有效的成本金额（最多两位小数）"
                    return
                }
                costBasis = parsed
            }
        }
        guard let store = model.store else {
            formError = "资料库尚未打开，无法保存活动"
            return
        }
        formError = ""
        formSaving = true
        do {
            let day = TimestampFormatting.dayString(formDay)
            if let editingActivityID {
                _ = try await store.updateFinanceInvestmentActivity(
                    id: editingActivityID, kind: formKind, amountCents: cents,
                    day: day, costBasisCents: costBasis, note: formNote)
            } else {
                _ = try await store.createFinanceInvestmentActivity(
                    accountID: accountID, kind: formKind, amountCents: cents,
                    day: day, costBasisCents: costBasis, note: formNote)
            }
            resetActivityForm()
            await reload()
        } catch {
            formError = error.localizedDescription
        }
        formSaving = false
    }

    private func deleteActivity(_ activity: FinanceInvestmentActivity) async {
        guard !formSaving, let store = model.store else { return }
        formSaving = true
        do {
            try await store.deleteFinanceInvestmentActivity(id: activity.id)
            if editingActivityID == activity.id { resetActivityForm() }
            pendingDelete = nil
            await reload()
        } catch {
            formError = "删除失败：" + error.localizedDescription
        }
        formSaving = false
    }

    private func deleteMessage(_ activity: FinanceInvestmentActivity) -> String {
        let detail: String
        if amountHidden {
            detail = investmentDayLabel(activity.day) + " · " + investmentKindLabel(activity.kind)
        } else {
            detail = investmentDayLabel(activity.day) + " · " + investmentKindLabel(activity.kind)
                + " · " + activityAmountText(activity)
        }
        return "「" + detail + "」将从净投入与盈亏口径中移除，此操作不能撤销。"
    }

    // MARK: - 读取

    private var emptyState: some View {
        WorkspaceCard {
            WorkspaceEmptyState(
                title: "还没有投资账户",
                systemImage: "chart.line.uptrend.xyaxis",
                description: "投资账户在「资产」中创建，并记录一次余额核对作为估值。没有估值时不按零计算盈亏。") {
                if let openAssets {
                    Button("去「资产」创建投资账户") { openAssets() }
                        .buttonStyle(.workspacePrimary)
                        .accessibilityIdentifier("finance.investment.openAssets")
                }
            }
        }
    }

    private func loadingRow(_ text: String) -> some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "投资账户读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func reload() async {
        guard let store = model.store else {
            loadState = .failed("资料库尚未打开，无法读取投资账户")
            return
        }
        if accounts.isEmpty { loadState = .loading }
        do {
            let loadedAccounts = try await store.financeAccounts()
            let investmentAccounts = loadedAccounts.filter {
                $0.kind == .investment && $0.status == .active
            }
            var histories: [String: [FinanceBalanceObservation]] = [:]
            var latest: [String: FinanceBalanceObservation] = [:]
            for account in investmentAccounts {
                let history = try await store.financeBalanceObservations(accountID: account.id)
                histories[account.id] = history
                if let last = history.last { latest[account.id] = last }
            }
            let loadedActivities = try await store.financeInvestmentActivities()
            let loadedGroups = FinanceInvestment.byCurrency(
                accounts: loadedAccounts,
                activities: loadedActivities,
                latest: latest,
                referenceDay: TimestampFormatting.dayString(Date()))
            var loadedCharts: [String: InvestmentChartModel] = [:]
            for group in loadedGroups {
                let ids = Set(group.positions.map(\.accountID))
                loadedCharts[group.currency] = InvestmentChartModel.build(
                    accountIDs: ids, histories: histories, activities: loadedActivities)
            }
            guard !Task.isCancelled else { return }
            accounts = investmentAccounts
            groups = loadedGroups
            activities = loadedActivities
            chartModels = loadedCharts
            if let selected = selectedAccountID,
               !investmentAccounts.contains(where: { $0.id == selected }) {
                selectedAccountID = nil
            }
            loadState = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            loadState = .failed(error.localizedDescription)
        }
    }
}

// MARK: - 币种汇总

private struct InvestmentAllocationSegment: Identifiable {
    let id: String
    let name: String
    let cents: Int64
    let color: Color
}

private struct InvestmentGapBadge: Identifiable {
    let id: String
    let text: String
    let tone: WorkspaceBadge.Tone
}

private struct InvestmentCurrencySummary: View {
    @Environment(\.workspacePalette) private var palette
    let group: FinanceInvestmentCurrencyPosition
    let accountNames: [String: String]
    let hidden: Bool
    let multiCurrency: Bool

    @State private var detailsExpanded = false

    var body: some View {
        WorkspaceSettingsCard(title: "投资组合 · " + investmentCurrencyLabel(group.currency),
                              subtitle: subtitle) {
            hero
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            statsPair
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            ratioRow
            allocationSection
            disclosureSection
        }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let day = group.dataDay {
            parts.append("数据截至 " + day)
        } else {
            parts.append("尚无估值观测")
        }
        parts.append("\(group.accountCount) 个账户")
        if group.missingValuationAccountCount > 0 {
            parts.append("\(group.missingValuationAccountCount) 个缺估值")
        }
        if group.staleValuationAccountCount > 0 {
            parts.append("\(group.staleValuationAccountCount) 个估值过旧")
        }
        if multiCurrency {
            parts.append("各币种分别列示，未折算汇率")
        }
        return parts.joined(separator: " · ")
    }

    private var hero: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("组合价值")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            if let cents = group.portfolioValueCents {
                Text(investmentMoney(cents: cents, currency: group.currency, hidden: hidden))
                    .vosFont(hidden ? WorkspaceText.meta.size + 1 : 34,
                             weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)
            } else {
                Text("待核对")
                    .vosFont(WorkspaceText.pageTitle)
                    .foregroundStyle(palette.secondaryText)
            }
            if group.missingValuationAccountCount > 0 {
                Text("\(group.missingValuationAccountCount) 个账户缺估值，组总额不按已知部分凑数")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if group.staleValuationAccountCount > 0 {
                Text("\(group.staleValuationAccountCount) 个账户估值过旧，累计盈亏暂不计算")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }

    private var statsPair: some View {
        HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
            statColumn(label: "净外部投入",
                       text: investmentMoney(cents: group.netInvestedCents,
                                             currency: group.currency, hidden: hidden),
                       tint: palette.text)
            statColumn(label: "累计盈亏",
                       text: group.cumulativePnlCents.map {
                           investmentSignedMoney(cents: $0, currency: group.currency, hidden: hidden)
                       } ?? "暂不计算",
                       tint: pnlTint(group.cumulativePnlCents))
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func statColumn(label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(text)
                .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func pnlTint(_ cents: Int64?) -> Color {
        guard let cents else { return palette.secondaryText }
        if cents > 0 { return palette.success }
        if cents < 0 { return palette.danger }
        return palette.secondaryText
    }

    private var ratioRow: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text("累计盈亏 / 净外部投入")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                Spacer(minLength: 12)
                Text(ratioText)
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(ratioTint)
                    .multilineTextAlignment(.trailing)
            }
            if !hidden, group.cumulativeBps != nil, group.cumulativePnlCents != nil {
                Text("该比例不是年化收益率；实际投资绩效需考虑资金投入和取出的时间。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .accessibilityElement(children: .combine)
    }

    private var ratioText: String {
        if hidden { return FinanceMoney.hiddenText }
        if group.netInvestedCents <= 0 { return "净投入不大于零，比例不可计算" }
        if group.cumulativePnlCents == nil { return "数据缺口未补齐，暂不计算比例" }
        guard let bps = group.cumulativeBps else { return "比例不可计算" }
        return investmentPercentText(bps)
    }

    private var ratioTint: Color {
        guard let bps = group.cumulativeBps, !hidden else { return palette.secondaryText }
        if bps > 0 { return palette.success }
        if bps < 0 { return palette.danger }
        return palette.secondaryText
    }

    @ViewBuilder private var allocationSection: some View {
        let segments = allocationSegments
        if segments.count >= 2 {
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            VStack(alignment: .leading, spacing: 8) {
                Text("资产配置")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                allocationBar(segments)
                ForEach(segments) { segment in
                    HStack(alignment: .center, spacing: 8) {
                        Circle()
                            .fill(segment.color)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(segment.name)
                            .vosFont(WorkspaceText.body)
                            .lineLimit(1)
                            .help(segment.name)
                        Spacer(minLength: 12)
                        Text(investmentMoney(cents: segment.cents, currency: group.currency, hidden: hidden))
                            .vosFont(WorkspaceText.body, monospacedDigit: true)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                        if !hidden {
                            Text(allocationPercentText(segment.cents, segments: segments))
                                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                                .foregroundStyle(palette.tertiaryText)
                                .frame(width: 44, alignment: .trailing)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if group.missingValuationAccountCount > 0 {
                    Text("\(group.missingValuationAccountCount) 个账户缺估值，未计入配置条。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private var allocationSegments: [InvestmentAllocationSegment] {
        let colors: [Color] = [palette.accent, palette.action, palette.outcome, palette.materialAudio,
                               palette.noteAmber.ink, palette.noteBlue.ink, palette.noteViolet.ink,
                               palette.noteGreen.ink, palette.noteRose.ink, palette.success, palette.warning]
        var colorByID: [String: Color] = [:]
        for (index, position) in group.positions.enumerated() {
            colorByID[position.accountID] = colors[index % colors.count]
        }
        return group.positions.compactMap { position in
            guard let cents = position.portfolioValueCents, cents > 0,
                  let color = colorByID[position.accountID] else { return nil }
            return InvestmentAllocationSegment(id: position.accountID, name: position.accountName,
                                               cents: cents, color: color)
        }.sorted {
            $0.cents == $1.cents ? $0.name < $1.name : $0.cents > $1.cents
        }
    }

    private func allocationBar(_ segments: [InvestmentAllocationSegment]) -> some View {
        GeometryReader { proxy in
            let total = max(Int64(1), segments.reduce(Int64(0)) { $0 + $1.cents })
            HStack(spacing: 2) {
                ForEach(segments) { segment in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(segment.color)
                        .frame(width: max(2, proxy.size.width
                                          * CGFloat(segment.cents) / CGFloat(total)))
                }
            }
        }
        .frame(height: 12)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("投资资产配置")
        .accessibilityValue(hidden ? FinanceMoney.hiddenText : allocationAccessibilityValue(segments))
    }

    private func allocationAccessibilityValue(_ segments: [InvestmentAllocationSegment]) -> String {
        segments.map {
            $0.name + "，" + investmentMoney(cents: $0.cents, currency: group.currency, hidden: false)
        }.joined(separator: "；")
    }

    private func allocationPercentText(_ cents: Int64,
                                       segments: [InvestmentAllocationSegment]) -> String {
        let total = segments.reduce(Int64(0)) { $0 + $1.cents }
        guard total > 0 else { return "0%" }
        return "\(Int((Double(cents) / Double(total) * 100).rounded()))%"
    }

    private var disclosureSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            DisclosureGroup(isExpanded: $detailsExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    detailLine("数据日期", group.dataDay ?? "尚无估值观测")
                    Text("净外部投入口径：外部转入 − 外部转出。账户内买卖、分红与费用不改变净投入。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("累计盈亏 = 组合价值 − 净外部投入；缺少估值、投入历史或持仓成本时留空，不按零计算。")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                    if group.gaps.isEmpty {
                        Text("没有记录到数据缺口。")
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.tertiaryText)
                    } else {
                        ForEach(group.gaps.indices, id: \.self) { index in
                            let gap = group.gaps[index]
                            VStack(alignment: .leading, spacing: 2) {
                                Text((accountNames[gap.accountID] ?? gap.accountID)
                                     + " · " + investmentGapLabel(gap.kind)
                                     + (gap.day.map { " · " + $0 } ?? ""))
                                    .vosFont(WorkspaceText.caption.size, weight: .semibold)
                                    .foregroundStyle(palette.warning)
                                Text(investmentGapExplanation(gap.kind))
                                    .vosFont(WorkspaceText.caption)
                                    .foregroundStyle(palette.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.bottom, WorkspaceMetrics.rowPadding)
            } label: {
                HStack {
                    Text("口径与数据日期")
                        .vosFont(WorkspaceText.body)
                    Spacer(minLength: 12)
                    Text(detailsExpanded ? "收起" : "展开")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowPadding)
                .contentShape(Rectangle())
            }
            .tint(palette.accent)
        }
    }

    private func detailLine(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 8)
            Text(value)
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.text)
        }
    }
}

// MARK: - 双线图

private struct InvestmentChartPoint {
    let day: String
    let cents: Int64
}

private struct InvestmentChartModel {
    let days: [String]
    let portfolio: [InvestmentChartPoint]
    let invested: [InvestmentChartPoint]
    let accountCount: Int
    let partialPortfolioDayCount: Int

    static let empty = InvestmentChartModel(days: [], portfolio: [], invested: [],
                                            accountCount: 0, partialPortfolioDayCount: 0)

    var isEmpty: Bool { portfolio.isEmpty && invested.isEmpty }

    static func build(accountIDs: Set<String>,
                      histories: [String: [FinanceBalanceObservation]],
                      activities: [FinanceInvestmentActivity]) -> InvestmentChartModel {
        let accountHistories = accountIDs.map { histories[$0] ?? [] }
        let observationDays = Set(accountHistories.flatMap { $0.map(\.day) })
        let flows = activities.filter {
            accountIDs.contains($0.accountID)
                && ($0.kind == .externalIn || $0.kind == .externalOut)
        }
        let days = observationDays.union(Set(flows.map(\.day))).sorted()

        var portfolio: [InvestmentChartPoint] = []
        var partialDays = 0
        for day in observationDays.sorted() {
            var total: Int64 = 0
            var known = 0
            for history in accountHistories {
                if let observation = history.last(where: { $0.day <= day }) {
                    total += observation.amountCents
                    known += 1
                }
            }
            portfolio.append(InvestmentChartPoint(day: day, cents: total))
            if known < accountHistories.count { partialDays += 1 }
        }

        var invested: [InvestmentChartPoint] = []
        let flowsByDay = Dictionary(grouping: flows, by: \.day)
        var cumulative: Int64 = 0
        for day in days {
            if let dayFlows = flowsByDay[day], !dayFlows.isEmpty {
                invested.append(InvestmentChartPoint(day: day, cents: cumulative))
                for flow in dayFlows {
                    cumulative += flow.kind == .externalIn ? flow.amountCents : -flow.amountCents
                }
                invested.append(InvestmentChartPoint(day: day, cents: cumulative))
            } else {
                invested.append(InvestmentChartPoint(day: day, cents: cumulative))
            }
        }

        return InvestmentChartModel(days: days, portfolio: portfolio, invested: invested,
                                    accountCount: accountHistories.count,
                                    partialPortfolioDayCount: partialDays)
    }
}

private struct InvestmentChartCard: View {
    @Environment(\.workspacePalette) private var palette
    let model: InvestmentChartModel
    let group: FinanceInvestmentCurrencyPosition
    let hidden: Bool
    let multiCurrency: Bool

    var body: some View {
        WorkspaceSettingsCard(title: multiCurrency
                              ? "组合价值与累计净投入 · " + group.currency
                              : "组合价值与累计净投入") {
            if model.isEmpty {
                WorkspaceSettingsRow(
                    title: "还没有可画的走势",
                    subtitle: "记录余额观测或外部转入后，组合价值与累计净投入会画在同一时间轴上。",
                    showsDivider: false) { EmptyView() }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    FinanceInvestmentChart(model: model, currency: group.currency, hidden: hidden)
                        .frame(height: 220)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                    HStack(spacing: 18) {
                        legendDot(color: palette.accent, label: "组合价值")
                        legendDot(color: palette.success, label: "累计净投入")
                    }
                    .frame(maxWidth: .infinity)
                    Text(footnotes)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
                .padding(.vertical, WorkspaceMetrics.rowGap)
            }
        }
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

    private var footnotes: String {
        var lines: [String] = []
        if let first = model.portfolio.first?.day, let last = model.portfolio.last?.day {
            lines.append("组合价值：" + first + " 至 " + last + "，按余额观测逐日聚合。")
        } else {
            lines.append("尚无估值观测，组合价值曲线暂缺。")
        }
        lines.append("累计净投入：按外部转入与转出逐日累计，买卖与分红费用不计入。")
        if model.partialPortfolioDayCount > 0 {
            lines.append("有 \(model.partialPortfolioDayCount) 个日期仅有部分账户估值，曲线按已知账户累计。")
        }
        if group.missingValuationAccountCount > 0 {
            lines.append("\(group.missingValuationAccountCount) 个账户尚无估值，未进入组合价值曲线。")
        }
        return lines.joined(separator: "\n")
    }
}

private struct FinanceInvestmentChart: View {
    @Environment(\.workspacePalette) private var palette
    let model: InvestmentChartModel
    let currency: String
    let hidden: Bool
    @State private var hoverDay: String?

    var body: some View {
        GeometryReader { proxy in
            chart(size: proxy.size)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("组合价值与累计净投入趋势")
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
            gridLayer(gutter: gutter, plotWidth: plotWidth, plotHeight: plotHeight, bounds: bounds)
            seriesLayer(gutter: gutter, plotWidth: plotWidth, plotHeight: plotHeight, bounds: bounds)
            labelLayer(gutter: gutter, plotWidth: plotWidth, plotHeight: plotHeight)
            Rectangle()
                .fill(Color.clear)
                .contentShape(Rectangle())
                .frame(width: plotWidth, height: plotHeight)
                .offset(x: gutter)
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point):
                        hoverDay = nearestDay(to: point.x, width: plotWidth)
                    case .ended:
                        hoverDay = nil
                    }
                }
            if let hoverDay {
                hoverLayer(hoverDay, gutter: gutter, plotWidth: plotWidth,
                           plotHeight: plotHeight, width: width, bounds: bounds)
                    .allowsHitTesting(false)
            }
        }
    }

    private func valueBounds() -> (lower: Double, upper: Double) {
        var values = model.portfolio.map { Double($0.cents) }
        values.append(contentsOf: model.invested.map { Double($0.cents) })
        guard let minimum = values.min(), let maximum = values.max() else { return (0, 1) }
        let padding = max((maximum - minimum) * 0.12, 1)
        return (minimum - padding, maximum + padding)
    }

    private func xPosition(_ day: String, width: CGFloat) -> CGFloat {
        guard let first = model.days.first, let last = model.days.last,
              let firstDate = TimestampFormatting.dayDate(first),
              let lastDate = TimestampFormatting.dayDate(last) else { return 0 }
        guard first != last else { return width / 2 }
        guard let date = TimestampFormatting.dayDate(day) else { return 0 }
        let span = max(1, lastDate.timeIntervalSince(firstDate))
        return CGFloat(date.timeIntervalSince(firstDate) / span) * width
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
                        .frame(width: max(10, gutter - 10), alignment: .trailing)
                        .position(x: max(10, gutter - 10) / 2, y: y)
                }
            }
        }
    }

    private func seriesLayer(gutter: CGFloat, plotWidth: CGFloat,
                             plotHeight: CGFloat, bounds: (lower: Double, upper: Double)) -> some View {
        ZStack(alignment: .topLeading) {
            seriesPath(model.portfolio, gutter: gutter, plotWidth: plotWidth,
                       plotHeight: plotHeight, bounds: bounds)
                .stroke(palette.accent,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            seriesPath(model.invested, gutter: gutter, plotWidth: plotWidth,
                       plotHeight: plotHeight, bounds: bounds)
                .stroke(palette.success,
                        style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            ForEach(model.portfolio.indices, id: \.self) { index in
                let point = model.portfolio[index]
                Circle()
                    .fill(palette.accent)
                    .frame(width: 5, height: 5)
                    .position(x: gutter + xPosition(point.day, width: plotWidth),
                              y: yPosition(point.cents, height: plotHeight, bounds: bounds))
            }
            ForEach(model.invested.indices, id: \.self) { index in
                let point = model.invested[index]
                Circle()
                    .fill(palette.success)
                    .frame(width: 5, height: 5)
                    .position(x: gutter + xPosition(point.day, width: plotWidth),
                              y: yPosition(point.cents, height: plotHeight, bounds: bounds))
            }
        }
    }

    private func seriesPath(_ points: [InvestmentChartPoint], gutter: CGFloat,
                            plotWidth: CGFloat, plotHeight: CGFloat,
                            bounds: (lower: Double, upper: Double)) -> Path {
        Path { path in
            var started = false
            for point in points {
                let x = gutter + xPosition(point.day, width: plotWidth)
                let y = yPosition(point.cents, height: plotHeight, bounds: bounds)
                if started {
                    path.addLine(to: CGPoint(x: x, y: y))
                } else {
                    path.move(to: CGPoint(x: x, y: y))
                    started = true
                }
            }
        }
    }

    private func labelLayer(gutter: CGFloat, plotWidth: CGFloat, plotHeight: CGFloat) -> some View {
        let days = axisDays()
        return ZStack(alignment: .topLeading) {
            ForEach(days, id: \.self) { day in
                let raw = xPosition(day, width: plotWidth)
                let x = min(max(raw, 32), max(32, plotWidth - 32)) + gutter
                Text(investmentDayLabel(day))
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
                    .frame(width: 64)
                    .position(x: x, y: plotHeight + 14)
            }
        }
    }

    private func axisDays() -> [String] {
        guard let first = model.days.first, let last = model.days.last else { return [] }
        if first == last { return [first] }
        let middle = model.days[model.days.count / 2]
        var days = [first]
        if middle != first && middle != last { days.append(middle) }
        days.append(last)
        return days
    }

    private func nearestDay(to x: CGFloat, width: CGFloat) -> String? {
        guard !model.days.isEmpty else { return nil }
        var best: (day: String, distance: CGFloat)?
        for day in model.days {
            let distance = abs(xPosition(day, width: width) - x)
            if best == nil || distance < best!.distance {
                best = (day, distance)
            }
        }
        return best?.day
    }

    private func hoverLayer(_ day: String, gutter: CGFloat, plotWidth: CGFloat,
                            plotHeight: CGFloat, width: CGFloat,
                            bounds: (lower: Double, upper: Double)) -> some View {
        let plotX = xPosition(day, width: plotWidth)
        let portfolio = model.portfolio.last { $0.day <= day }
        let invested = model.invested.last { $0.day <= day }
        let tooltipWidth: CGFloat = 200
        let origin = gutter + plotX
        let tooltipX = origin + 14 + tooltipWidth > width
            ? max(8, min(origin - tooltipWidth - 14, width - tooltipWidth - 8))
            : min(origin + 14, width - tooltipWidth - 8)
        return ZStack(alignment: .topLeading) {
            Path { path in
                path.move(to: CGPoint(x: origin, y: 0))
                path.addLine(to: CGPoint(x: origin, y: plotHeight))
            }
            .stroke(palette.tertiaryText.opacity(0.5),
                    style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
            if let portfolio {
                Circle()
                    .fill(palette.accent)
                    .frame(width: 7, height: 7)
                    .position(x: origin,
                              y: yPosition(portfolio.cents, height: plotHeight, bounds: bounds))
            }
            if let invested {
                Circle()
                    .fill(palette.success)
                    .frame(width: 7, height: 7)
                    .position(x: origin,
                              y: yPosition(invested.cents, height: plotHeight, bounds: bounds))
            }
            tooltip(day: day, portfolio: portfolio, invested: invested)
                .offset(x: tooltipX, y: 8)
        }
    }

    private func tooltip(day: String, portfolio: InvestmentChartPoint?,
                         invested: InvestmentChartPoint?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(day)
                .vosFont(WorkspaceText.caption.size, weight: .semibold, monospacedDigit: true)
                .foregroundStyle(palette.text)
            tooltipRow(color: palette.accent, label: "组合价值",
                       value: portfolio.map {
                           investmentMoney(cents: $0.cents, currency: currency, hidden: hidden)
                       } ?? "暂无估值")
            if let valuationDay = portfolio?.day, valuationDay != day {
                Text("估值日 " + valuationDay)
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            tooltipRow(color: palette.success, label: "累计净投入",
                       value: invested.map {
                           investmentMoney(cents: $0.cents, currency: currency, hidden: hidden)
                       } ?? "—")
        }
        .padding(10)
        .frame(width: 200, alignment: .leading)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
    }

    private func tooltipRow(color: Color, label: String, value: String) -> some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text(label)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 8)
            Text(value)
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.text)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private func axisText(_ value: Double) -> String {
        let cents = Int64(value.rounded())
        let symbol = currency == "CNY" ? "¥" : currency + " "
        let negative = cents < 0
        let magnitude = cents.magnitude
        let yuan = magnitude / 100
        let body: String
        if yuan >= 10_000 {
            let tenths = (yuan + 500) / 1_000
            let whole = tenths / 10
            let fraction = tenths % 10
            body = fraction == 0 ? "\(whole)万" : "\(whole).\(fraction)万"
        } else {
            body = "\(yuan)"
        }
        return (negative ? "-" : "") + symbol + body
    }

    private var accessibilityValue: String {
        if hidden { return FinanceMoney.hiddenText }
        var parts: [String] = []
        if let first = model.portfolio.first, let last = model.portfolio.last {
            parts.append("组合价值从 " + first.day + " 的 "
                         + investmentMoney(cents: first.cents, currency: currency, hidden: false)
                         + " 到 " + last.day + " 的 "
                         + investmentMoney(cents: last.cents, currency: currency, hidden: false))
        } else {
            parts.append("尚无估值观测")
        }
        if let last = model.invested.last {
            parts.append("累计净投入 " + investmentMoney(cents: last.cents,
                                                       currency: currency, hidden: false))
        }
        return parts.joined(separator: "；")
    }
}

// MARK: - 文案与格式

private func investmentCurrencyLabel(_ code: String) -> String {
    switch code {
    case "CNY": "人民币"
    case "USD": "美元"
    case "EUR": "欧元"
    case "JPY": "日元"
    case "HKD": "港币"
    case "GBP": "英镑"
    case "CHF": "瑞士法郎"
    case "AUD": "澳元"
    case "CAD": "加元"
    case "SGD": "新加坡元"
    default: code
    }
}

private func investmentKindLabel(_ kind: FinanceInvestmentActivityKind) -> String {
    switch kind {
    case .externalIn: "外部转入"
    case .externalOut: "外部转出"
    case .buy: "买入"
    case .sell: "卖出"
    case .dividend: "分红"
    case .fee: "费用"
    }
}

private func investmentSourceLabel(_ source: FinanceInvestmentActivitySource) -> String {
    switch source {
    case .manual: "手动记录"
    case .`import`: "导入"
    }
}

private func investmentGapLabel(_ kind: FinanceInvestmentGapKind) -> String {
    switch kind {
    case .missingValuation: "缺估值"
    case .staleValuation: "估值过旧"
    case .missingContributionHistory: "投入历史缺口"
    case .incompleteCostBasis: "成本待补"
    }
}

private func investmentGapExplanation(_ kind: FinanceInvestmentGapKind) -> String {
    switch kind {
    case .missingValuation:
        "还没有余额观测，组合价值未知，累计盈亏不计算。"
    case .staleValuation:
        "估值超过 30 天或早于后续现金流，累计盈亏暂不计算；最新已知组合价值仍展示。"
    case .missingContributionHistory:
        "首条活动不是外部转入，或估值早于记账起点；净投入可能不完整，累计盈亏不硬算。"
    case .incompleteCostBasis:
        "有卖出缺少成本，已实现与未实现盈亏待补；累计盈亏仍按估值口径计算。"
    }
}

private func investmentDayLabel(_ day: String) -> String {
    guard let date = TimestampFormatting.dayDate(day) else { return day }
    return WorkspaceDateLabels.monthDay(date)
}

private func investmentMoney(cents: Int64, currency: String, hidden: Bool) -> String {
    FinanceMoney.currencyText(cents: cents, currency: currency, hidden: hidden)
}

private func investmentSignedMoney(cents: Int64, currency: String, hidden: Bool) -> String {
    guard !hidden else { return FinanceMoney.hiddenText }
    let body = FinanceMoney.currencyText(cents: cents, currency: currency, hidden: false)
    return cents > 0 ? "+" + body : body
}

private func investmentPercentText(_ bps: Int) -> String {
    let sign = bps > 0 ? "+" : (bps < 0 ? "-" : "")
    let magnitude = bps.magnitude
    let whole = magnitude / 100
    let fraction = magnitude % 100
    let fractionText = fraction < 10 ? "0\(fraction)" : "\(fraction)"
    return sign + "\(whole)." + fractionText + "%"
}

private func investmentYuanText(_ cents: Int64) -> String {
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