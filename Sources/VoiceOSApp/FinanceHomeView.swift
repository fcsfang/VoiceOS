import SwiftUI
import VoiceOSCore

// MARK: - 金额隐藏

private struct FinanceAmountsHiddenKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var financeAmountsHidden: Bool {
        get { self[FinanceAmountsHiddenKey.self] }
        set { self[FinanceAmountsHiddenKey.self] = newValue }
    }
}

enum FinanceTab: String, CaseIterable, Identifiable {
    case overview = "总览"
    case ledger = "月度收支"
    case assets = "资产"
    case investment = "投资"
    case planning = "规划"

    var id: String { rawValue }
}

// MARK: - 总览

struct FinanceHomeView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.financeAmountsHidden) private var amountsHidden
    @ObservedObject var model: ControlCenter
    @Binding var tab: FinanceTab
    var openImport: () -> Void
    var openLedger: () -> Void
    var refreshToken: UUID

    @State private var recent: [FinanceRecentEntry] = []
    @State private var upcoming: [FinanceCashFlowEntry] = []
    @State private var freshness = ""
    @State private var state: HomeState = .loading
    @State private var showingAllocation = false

    private enum HomeState {
        case loading
        case failed(String)
        case ready(FinanceHomeContent)
    }

    var body: some View {
        Group {
            switch state {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取财务总览…")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                }
                .padding(.vertical, WorkspaceMetrics.rowPadding)
                .frame(maxWidth: .infinity, alignment: .leading)
            case .failed(let message):
                HStack(alignment: .top, spacing: 10) {
                    WorkspaceNoticeText(message: message, severity: .danger)
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.workspaceSecondaryCompact)
                }
            case .ready(let content):
                overview(content)
            }
        }
        .task(id: refreshToken) { await load() }
    }

    private func overview(_ content: FinanceHomeContent) -> some View {
        WorkspaceCard {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                if content.hasBalanceData {
                    paydayTile(content)
                    Button(freshness) { tab = .assets }
                        .buttonStyle(.plain).foregroundStyle(palette.secondaryText)
                        .vosFont(WorkspaceText.caption)
                    keyGrid(content)
                } else {
                    setupEntry(content)
                }
                WorkspaceListDivider()
                recentSection
                if !upcoming.isEmpty {
                    WorkspaceListDivider()
                    HStack {
                        WorkspaceSectionHeading("近期安排")
                        Spacer()
                        Button("查看规划") { tab = .planning }.buttonStyle(.workspaceSecondaryCompact)
                    }
                    ForEach(upcoming) { entry in
                        HStack {
                            Text(dayLabel(entry.day)).foregroundStyle(palette.secondaryText)
                            Text(amountsHidden ? "计划款项" : entry.name).lineLimit(1)
                            Spacer()
                            Text(FinanceMoney.signedCurrencyText(
                                cents: entry.direction == .income ? entry.amountCents : -entry.amountCents,
                                hidden: amountsHidden)).monospacedDigit()
                        }
                    }
                }
                DisclosureGroup("趋势、预算与目标") {
                    VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                        hero(content)
                        if content.trend.count >= 2 { trendSection(content) }
                        spendingTile(content)
                        goalSection
                        insightSection(content)
                    }
                }
            }
        }
    }

    private var recentSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                WorkspaceSectionHeading("最近流水")
                Spacer()
                Button("月度收支", action: openLedger).buttonStyle(.workspaceSecondaryCompact)
            }
            if recent.isEmpty {
                Text("暂无流水，记一笔或导入账单后在这里查看。").foregroundStyle(palette.secondaryText)
            }
            ForEach(recent) { entry in
                HStack {
                    Text(dayLabel(entry.day)).foregroundStyle(palette.secondaryText)
                    Text(amountsHidden ? "流水" : entry.title).lineLimit(1)
                    Text(entry.account ?? "未关联账户").foregroundStyle(palette.secondaryText)
                    Spacer()
                    Text(FinanceMoney.signedCurrencyText(cents: entry.cents, hidden: amountsHidden)).monospacedDigit()
                    if entry.canUndo && !amountsHidden {
                        Button("撤销") { Task { await model.undoExpense(entry.id) } }
                            .buttonStyle(.workspaceSecondaryCompact)
                    }
                }
            }
        }
    }

    private func paydayTile(_ content: FinanceHomeContent) -> some View {
        let low = content.payday
        let amount = low.map { FinanceMoney.currencyText(cents: $0.balance, currency: "CNY", hidden: amountsHidden) }
        let detail = low.map {
            "预计 " + dayLabel($0.day) + " 最低 · 下次发薪 " + dayLabel($0.salary)
            + "（不含当天） · 仅按已登记的流水与计划推演，未扣额外预留和未登记开销"
        } ?? "请在资产页同日核对人民币现金，再到规划页检查工资日期。推演从余额核对日起算 92 天。"
        let deficit = (low?.balance ?? 0) < 0
        return FinanceKeyTile(caption: "发薪前预计最低余额", value: amount ?? "待核对",
                              footnote: detail, tone: deficit ? palette.danger : nil,
                              showsGapMark: deficit, action: { tab = .planning },
                              accessibilityLabel: "发薪前预计最低余额，" + (amount ?? "待核对") + "，" + detail,
                              accessibilityHint: "查看现金流规划")
    }

    private func hero(_ content: FinanceHomeContent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("我的净资产")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            if content.netWorthGroups.isEmpty {
                Text("待核对")
                    .vosFont(40, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .accessibilityLabel("我的净资产，待核对")
            } else if content.netWorthGroups.count == 1, let group = content.netWorthGroups.first,
                      group.missingAccountCount > 0 {
                Text("待核对")
                    .vosFont(40, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .accessibilityLabel("我的净资产，待核对")
            } else if content.netWorthGroups.count == 1, let group = content.netWorthGroups.first {
                Text(FinanceMoney.currencyText(cents: group.netWorthCents, currency: group.currency,
                                               hidden: amountsHidden))
                    .vosFont(40, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .accessibilityLabel(amountsHidden
                                        ? "我的净资产，金额已隐藏"
                                        : "我的净资产，" + FinanceMoney.currencyText(cents: group.netWorthCents,
                                                                                      currency: group.currency,
                                                                                      hidden: false))
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(content.netWorthGroups, id: \.currency) { group in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(group.currency)
                                .vosFont(WorkspaceText.meta)
                                .foregroundStyle(palette.secondaryText)
                            if group.missingAccountCount > 0 {
                                Text("待核对")
                                    .vosFont(26, weight: .semibold, monospacedDigit: true)
                                    .foregroundStyle(palette.text)
                            } else {
                                Text(FinanceMoney.currencyText(cents: group.netWorthCents, currency: group.currency,
                                                               hidden: amountsHidden))
                                    .vosFont(26, weight: .semibold, monospacedDigit: true)
                                    .foregroundStyle(palette.text)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let delta = content.monthDeltaCents {
                Text(FinanceMoney.deltaText(cents: delta, currency: content.primaryCurrency ?? "CNY",
                                            hidden: amountsHidden))
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(delta < 0 ? palette.danger : (delta > 0 ? palette.success : palette.secondaryText))
            }
            dataLine(content)
        }
    }

    private func dataLine(_ content: FinanceHomeContent) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            if let day = content.dataDay, let date = TimestampFormatting.dayDate(day) {
                Text(TimestampFormatting.dayString(Date()) == day
                     ? "数据日期：今天"
                     : "数据截至 " + WorkspaceDateLabels.monthDay(date))
            } else if content.accountCount == 0 {
                Text("尚无账户；未知金额不按零处理")
            } else {
                Text("尚无余额观测；未知金额不按零处理")
            }
            if content.missingAccountCount > 0 {
                Text("还有 \(content.missingAccountCount) 个账户未核对")
            }
            if content.multiCurrency {
                Text("各币种分别列示，未折算汇率")
            }
        }
        .vosFont(WorkspaceText.meta)
        .foregroundStyle(palette.tertiaryText)
    }

    private func setupEntry(_ content: FinanceHomeContent) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(content.accountCount == 0 ? "先添加账户" : "先核对账户余额")
                .vosFont(WorkspaceText.rowTitle)
            Text(content.accountCount == 0
                 ? "净资产、扣除预留后余额和待还款要等账户有余额后才能计算。"
                 : "已有账户缺少余额观测；待确定的金额不会按零填入。")
                .vosFont(WorkspaceText.body)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("导入账单") { openImport() }
                    .buttonStyle(.workspaceSecondaryCompact)
                Button("去「资产」") { tab = .assets }
                    .buttonStyle(.workspaceSecondaryCompact)
            }
        }
        .padding(WorkspaceMetrics.rowPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.selection, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private func trendSection(_ content: FinanceHomeContent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            FinanceNetWorthChart(points: content.trend,
                                 currency: content.primaryCurrency ?? "CNY",
                                 hidden: amountsHidden)
                .frame(height: 120)
            Text("近 \(content.trend.count) 次余额核对 · " + dayLabel(content.trend[0].day)
                 + " 至 " + dayLabel(content.trend[content.trend.count - 1].day))
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
        }
    }

    private func keyGrid(_ content: FinanceHomeContent) -> some View {
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                  alignment: .leading, spacing: 8) {
            allocationTile(content)
            liabilityTile(content)
            if content.investmentAccountCount > 0 {
                investmentTile(content)
            }
            let group = content.netWorthGroups.first { $0.currency == content.primaryCurrency }
            let value = group.flatMap { $0.missingAccountCount == 0
                ? FinanceMoney.currencyText(cents: $0.netWorthCents, currency: $0.currency, hidden: amountsHidden) : nil } ?? "待核对"
            FinanceKeyTile(caption: "净资产", value: value, footnote: content.multiCurrency ? "仅计 " + (content.primaryCurrency ?? "") : "资产合计减去待还",
                tone: nil, showsGapMark: false, action: { tab = .assets },
                accessibilityLabel: "净资产，" + value, accessibilityHint: "查看账户")
        }
    }

    private func allocationTile(_ content: FinanceHomeContent) -> some View {
        let allocation = content.allocation
        let cash = allocation?.cashCents
        let hasGap = (cash ?? 0) < 0
        let currency = FinanceLedger.currency
        let value = cash.map {
            FinanceMoney.currencyText(cents: $0, currency: currency, hidden: amountsHidden)
        } ?? "待核对"
        var footnote = "人民币现金尚未核对"
        if let allocation, allocation.cashCents != nil {
            footnote = "未扣待还款和预留"
            if hasGap { footnote = "资金缺口 · " + footnote }
            if allocation.gaps.contains(.incompleteAccounts) {
                footnote += " · 部分现金账户未核对"
            }
            if content.multiCurrency { footnote += " · 仅按 " + currency + " 计算" }
        }
        let canOpen = allocation?.cashCents != nil
        let openAllocation: (() -> Void)? = canOpen ? { showingAllocation = true } : nil
        return FinanceKeyTile(
            caption: "账面现金",
            value: value,
            footnote: footnote,
            tone: hasGap ? palette.danger : nil,
            showsGapMark: hasGap,
            action: openAllocation,
            accessibilityLabel: "账面现金，" + value + "，" + footnote,
            accessibilityHint: canOpen ? "查看预留来源" : nil)
            .popover(isPresented: $showingAllocation, arrowEdge: .bottom) {
                allocationPopover(content)
            }
    }

    private func hasReservedFunds(_ allocation: FinanceAllocationBreakdown) -> Bool {
        allocation.billCents > 0 || allocation.livingCostCents > 0 || allocation.emergencyFundCents > 0
    }

    private func allocationPopover(_ content: FinanceHomeContent) -> some View {
        let currency = FinanceLedger.currency
        return VStack(alignment: .leading, spacing: 10) {
            Text("扣除预留后余额").vosFont(WorkspaceText.rowTitle)
            if let allocation = content.allocation {
                amountRow("账面现金", cents: allocation.cashCents, currency: currency, emphasized: true)
                WorkspaceListDivider()
                amountRow("待付账单", cents: -allocation.billCents, currency: currency)
                amountRow("近期必要生活费", cents: -allocation.livingCostCents, currency: currency)
                amountRow("应急储备", cents: allocation.emergencyFundCents == 0 ? 0 : -allocation.emergencyFundCents,
                          currency: currency)
                WorkspaceListDivider()
                amountRow("扣除预留后余额", cents: allocation.allocatableCents, currency: currency, emphasized: true)
                Text("同一账单的多来源预留只扣一次。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(WorkspaceMetrics.contentPadding)
        .frame(width: 320, alignment: .leading)
    }

    private func amountRow(_ label: String, cents: Int64?, currency: String,
                           emphasized: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label)
                .vosFont(emphasized ? WorkspaceText.body.size + 0.5 : WorkspaceText.body.size,
                         weight: emphasized ? .semibold : .regular)
            Spacer(minLength: 12)
            Text(cents.map {
                FinanceMoney.currencyText(cents: $0, currency: currency, hidden: amountsHidden)
            } ?? "待核对")
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(emphasized ? palette.text : palette.secondaryText)
        }
    }

    private func spendingTile(_ content: FinanceHomeContent) -> some View {
        let currency = "CNY"
        if !content.hasLedger {
            return FinanceKeyTile(caption: "本月已支出", value: "暂无流水", footnote: "导入账单或补录后统计",
                                  tone: nil, showsGapMark: false, action: openLedger,
                                  accessibilityLabel: "本月暂无流水", accessibilityHint: "打开月度收支")
        }
        let spent = -content.spendingCents
        let value = FinanceMoney.currencyText(cents: spent, currency: currency, hidden: amountsHidden)
        var footnote: String
        if content.hasLedger, let budget = content.budgetCents {
            footnote = "月度预算 " + FinanceMoney.currencyText(cents: budget, currency: currency, hidden: amountsHidden)
        } else {
            footnote = "未设置月度预算"
        }
        if spent < 0 { footnote += " · 本月净退款" }
        return FinanceKeyTile(
            caption: "本月已支出",
            value: value,
            footnote: footnote,
            tone: nil,
            showsGapMark: false,
            action: openLedger,
            accessibilityLabel: "本月已支出，" + value + "，" + footnote,
            accessibilityHint: "打开月度收支")
    }

    private func investmentTile(_ content: FinanceHomeContent) -> some View {
        let currency = content.primaryCurrency ?? "CNY"
        let figure = content.investment
        let value = figure.cents.map {
            FinanceMoney.currencyText(cents: $0, currency: currency, hidden: amountsHidden)
        } ?? "待核对"
        var footnote: String
        if let day = figure.day, let date = TimestampFormatting.dayDate(day) {
            footnote = "数据截至 " + WorkspaceDateLabels.monthDay(date)
        } else {
            footnote = "尚无估值"
        }
        if figure.missingCount > 0 { footnote += " · \(figure.missingCount) 个账户未核对" }
        if content.multiCurrency { footnote += " · 仅按 " + currency + " 计算" }
        return FinanceKeyTile(
            caption: "投资资产",
            value: value,
            footnote: footnote,
            tone: nil,
            showsGapMark: false,
            action: nil,
            accessibilityLabel: "投资资产，" + value + "，" + footnote,
            accessibilityHint: nil)
    }

    private func liabilityTile(_ content: FinanceHomeContent) -> some View {
        let currency = content.primaryCurrency ?? "CNY"
        let figure = content.liability
        let value: String
        var footnote: String
        if content.accountCount == 0 {
            value = "待核对"
            footnote = "尚未登记账户"
        } else if content.liabilityAccountCount == 0 {
            value = "未登记"
            footnote = "没有负债账户"
        } else {
            value = figure.cents.map {
                FinanceMoney.currencyText(cents: $0, currency: currency, hidden: amountsHidden)
            } ?? "待核对"
            if content.reservedBillCents > 0 {
                footnote = "已预留账单资金 " + FinanceMoney.currencyText(cents: content.reservedBillCents,
                                                                     currency: currency, hidden: amountsHidden)
            } else {
                footnote = "尚未预留还款资金"
            }
        }
        if figure.missingCount > 0 { footnote += " · \(figure.missingCount) 个负债账户未核对" }
        if content.multiCurrency { footnote += " · 仅按 " + currency + " 计算" }
        return FinanceKeyTile(
            caption: "全部待还",
            value: value,
            footnote: footnote,
            tone: nil,
            showsGapMark: false,
            action: { tab = .assets },
            accessibilityLabel: "全部待还，" + value + "，" + footnote,
            accessibilityHint: "查看负债账户")
    }

    private var goalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceSectionHeading("财务目标")
            FinanceGoalOverviewCard(model: model, amountHidden: amountsHidden)
        }
    }

    private func insightSection(_ content: FinanceHomeContent) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                    .foregroundStyle(palette.accent)
                    .accessibilityHidden(true)
                Text("财务洞察").vosFont(WorkspaceText.rowTitle)
            }
            Text(insightText(content))
                .vosFont(WorkspaceText.body)
                .foregroundStyle(palette.text)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func insightText(_ content: FinanceHomeContent) -> String {
        if !content.hasBalanceData {
            return content.accountCount == 0
                ? "还没有账户。先添加账户或导入账单，净资产与扣除预留后余额才有依据。"
                : "还有账户没有余额观测，暂时无法计算扣除预留后余额。先核对余额，未知金额不会按零处理。"
        }
        let currency = "CNY"
        if let allocation = content.allocation, let allocatable = allocation.allocatableCents {
            if allocatable < 0 {
                return "扣除预留后余额为 " + FinanceMoney.currencyText(cents: allocatable, currency: currency,
                                                                hidden: amountsHidden)
                    + "，预留总额超出账面现金 "
                    + FinanceMoney.currencyText(cents: -allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            if content.hasLedger, let budget = content.budgetCents {
                let remainder = budget + content.spendingCents
                if remainder < 0 {
                    return "本月已支出 " + FinanceMoney.currencyText(cents: -content.spendingCents,
                                                                currency: currency, hidden: amountsHidden)
                        + "，超出月预算 "
                        + FinanceMoney.currencyText(cents: -remainder, currency: currency, hidden: amountsHidden) + "。"
                }
                return "本月预算还剩 " + FinanceMoney.currencyText(cents: remainder, currency: currency,
                                                              hidden: amountsHidden)
                    + "；当前扣除预留后余额为 "
                    + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            if hasReservedFunds(allocation) {
                return "扣除已登记的预留后余额为 "
                    + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            return "当前没有登记的预留。账面现金为 "
                + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
        }
        return "人民币现金尚未核对，暂时无法计算扣除预留后余额。"
    }

    private func dayLabel(_ day: String) -> String {
        guard let date = TimestampFormatting.dayDate(day) else { return day }
        return WorkspaceDateLabels.relativeDay(date)
    }

    private func load() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法读取财务总览")
            return
        }
        let month = TimestampFormatting.monthString(Date())
        if case .failed = state { state = .loading }
        do {
            let accounts = try await store.financeAccounts().filter { $0.status == .active }
            var observations: [String: [FinanceBalanceObservation]] = [:]
            var changed = 0
            var dates: [String] = []
            for account in accounts {
                var history = try await store.financeBalanceObservations(accountID: account.id)
                if let checked = history.last {
                    let live = try await store.financeLiveBalance(checked, kind: account.kind)
                    dates.append(checked.day)
                    if live != checked {
                        changed += 1
                        history[history.count - 1] = live
                    }
                }
                observations[account.id] = history
            }
            let oldest = dates.min() ?? ""
            let missing = accounts.count - dates.count
            freshness = (changed > 0 ? "\(changed) 个账户按流水推算" : "余额来自核对记录")
                + " · 最早核对 " + oldest + (missing > 0 ? " · \(missing) 个未核对" : "") + "  ›"
            recent = try await store.financeRecentEntries()
            let reservations = try await store.financeReservations()
            let totals = try await store.financeMonthlyTotals(inMonth: month)
            let settings = try await store.financeMonthSettings(month: month)
            let hasLedger = try await !store.financeTransactions(inMonth: month).isEmpty
            let input = try await store.financeCashFlowInput(horizon: .quarter)
            let today = TimestampFormatting.dayString(Date())
            let schedule = FinanceCashFlow.forecast(input).days.filter { $0.day >= today && !$0.entries.isEmpty }
            upcoming = schedule.prefix(4).flatMap(\.entries).filter { $0.status != .realized }
            let content = FinanceHomeBuilder.content(month: month, accounts: accounts,
                                                     payday: PaydayLow(input), hasLedger: hasLedger,
                                                     observations: observations,
                                                     reservations: reservations, totals: totals,
                                                     settings: settings)
            if !Task.isCancelled { state = .ready(content) }
        } catch {
            state = .failed("财务总览读取失败：" + error.localizedDescription)
        }
    }
}

// MARK: - 关键数字

private struct FinanceKeyTile: View {
    @Environment(\.workspacePalette) private var palette
    let caption: String
    let value: String
    let footnote: String
    let tone: Color?
    let showsGapMark: Bool
    let action: (() -> Void)?
    let accessibilityLabel: String
    let accessibilityHint: String?

    var body: some View {
        if let action {
            Button(action: action) { tile }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.panelRadius)
                .accessibilityLabel(accessibilityLabel)
                .accessibilityHint(accessibilityHint ?? "")
        } else {
            tile
                .accessibilityElement(children: .combine)
        }
    }

    private var tile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(caption)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value)
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .vosFont(caption == "发薪前预计最低余额" ? 34 : 21, weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(tone ?? palette.text)
                if showsGapMark {
                    Image(systemName: "exclamationmark.triangle")
                        .vosFont(WorkspaceText.caption.size, weight: .semibold)
                        .foregroundStyle(palette.danger)
                        .accessibilityHidden(true)
                }
            }
            Text(footnote)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(WorkspaceMetrics.rowPadding)
    }
}

// MARK: - 趋势

private struct FinanceNetWorthChart: View {
    @Environment(\.workspacePalette) private var palette
    let points: [FinanceTrendPoint]
    let currency: String
    let hidden: Bool

    var body: some View {
        GeometryReader { proxy in
            chart(size: proxy.size)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("净资产趋势")
        .accessibilityValue(hidden ? FinanceMoney.hiddenText : summary)
    }

    private func chart(size: CGSize) -> some View {
        let width = max(1, size.width)
        let height = max(1, size.height)
        let values = points.map { Double($0.cents) }
        let minimum = values.min() ?? 0
        let maximum = values.max() ?? 0
        let padding = max((maximum - minimum) * 0.12, 1)
        let lower = minimum - padding
        let upper = maximum + padding
        let xs = xPositions(width: width)
        let ys = values.map { value in height - CGFloat((value - lower) / (upper - lower)) * height }
        return ZStack(alignment: .bottomLeading) {
            areaPath(xs: xs, ys: ys, height: height)
                .fill(LinearGradient(colors: [palette.accent.opacity(0.16), palette.accent.opacity(0.02)],
                                     startPoint: .top, endPoint: .bottom))
            linePath(xs: xs, ys: ys)
                .stroke(palette.accent, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
        }
        .clipped()
    }

    private func linePath(xs: [CGFloat], ys: [CGFloat]) -> Path {
        Path { path in
            guard let firstX = xs.first, let firstY = ys.first else { return }
            path.move(to: CGPoint(x: firstX, y: firstY))
            for index in 1..<xs.count {
                path.addLine(to: CGPoint(x: xs[index], y: ys[index]))
            }
        }
    }

    private func areaPath(xs: [CGFloat], ys: [CGFloat], height: CGFloat) -> Path {
        Path { path in
            guard let firstX = xs.first, let firstY = ys.first, let lastX = xs.last else { return }
            path.move(to: CGPoint(x: firstX, y: height))
            path.addLine(to: CGPoint(x: firstX, y: firstY))
            for index in 1..<xs.count {
                path.addLine(to: CGPoint(x: xs[index], y: ys[index]))
            }
            path.addLine(to: CGPoint(x: lastX, y: height))
            path.closeSubpath()
        }
    }

    private func xPositions(width: CGFloat) -> [CGFloat] {
        guard points.count > 1 else { return points.map { _ in width / 2 } }
        guard let first = TimestampFormatting.dayDate(points[0].day),
              let last = TimestampFormatting.dayDate(points[points.count - 1].day) else {
            return points.enumerated().map { index, _ in
                CGFloat(index) / CGFloat(points.count - 1) * width
            }
        }
        let span = max(1, last.timeIntervalSince(first))
        return points.map { point in
            guard let date = TimestampFormatting.dayDate(point.day) else { return 0 }
            return CGFloat(date.timeIntervalSince(first) / span) * width
        }
    }

    private var summary: String {
        guard let first = points.first, let last = points.last else { return "暂无趋势" }
        let startDay = TimestampFormatting.dayDate(first.day).map { WorkspaceDateLabels.relativeDay($0) } ?? first.day
        let endDay = TimestampFormatting.dayDate(last.day).map { WorkspaceDateLabels.relativeDay($0) } ?? last.day
        return "从 " + startDay + " 的 " + FinanceMoney.currencyText(cents: first.cents, currency: currency, hidden: false)
            + " 到 " + endDay + " 的 " + FinanceMoney.currencyText(cents: last.cents, currency: currency, hidden: false)
    }
}

// MARK: - 数据形状

private struct FinanceTrendPoint {
    let day: String
    let cents: Int64
}

private struct FinanceFigure {
    let cents: Int64?
    let day: String?
    let missingCount: Int
}

private struct PaydayLow {
    let salary: String
    let day: String
    let balance: Int64

    init?(_ input: FinanceCashFlowInput) {
        let today = TimestampFormatting.dayString(Date())
        guard let opening = input.openingBalanceCents, input.openingDay <= today else { return nil }
        for gap in input.gaps {
            switch gap {
            case .cashAccountMissingObservation, .observationDaysDiffer, .balanceStale: return nil
            default: continue
            }
        }
        let salaries = Set(input.events.filter {
            $0.kind == .salary && $0.direction == .income && $0.currency == input.currency
        }.map(\.id))
        let days = FinanceCashFlow.forecast(input).days
        var minimum = (today, opening)
        for point in days {
            if point.day < today { continue }
            if point.day > today, point.entries.contains(where: { salaries.contains($0.eventID ?? "") }) {
                salary = point.day
                (day, balance) = minimum
                return
            }
            if point.day == today || point.closingBalanceCents < minimum.1 {
                minimum = (point.day, point.closingBalanceCents)
            }
        }
        return nil
    }
}

private struct FinanceHomeContent {
    let payday: PaydayLow?
    let hasLedger: Bool
    let netWorthGroups: [FinanceCurrencyNetWorth]
    let primaryCurrency: String?
    let allocation: FinanceAllocationBreakdown?
    let spendingCents: Int64
    let budgetCents: Int64?
    let investment: FinanceFigure
    let investmentAccountCount: Int
    let liability: FinanceFigure
    let liabilityAccountCount: Int
    let reservedBillCents: Int64
    let accountCount: Int
    let missingAccountCount: Int
    let dataDay: String?
    let trend: [FinanceTrendPoint]
    let monthDeltaCents: Int64?

    var hasBalanceData: Bool { dataDay != nil }
    var multiCurrency: Bool { netWorthGroups.count > 1 }
}

private enum FinanceHomeBuilder {
    static func content(month: String, accounts: [FinanceAccount],
                        payday: PaydayLow?, hasLedger: Bool,
                        observations: [String: [FinanceBalanceObservation]],
                        reservations: [FinanceReservation],
                        totals: FinanceMonthlyTotals,
                        settings: FinanceMonthSettings?) -> FinanceHomeContent {
        var latest: [String: FinanceBalanceObservation] = [:]
        for account in accounts {
            if let observation = observations[account.id]?.last { latest[account.id] = observation }
        }
        let groups = FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
        let primary = groups.first(where: { $0.currency == "CNY" })?.currency ?? groups.first?.currency
        let missingAccountCount = accounts.filter { latest[$0.id] == nil }.count
        let dataDay = latest.values.map(\.day).max()

        let allocation = FinanceAllocation.breakdown(
            accounts: accounts, latest: latest, reservations: reservations)

        var investmentCents: Int64 = 0
        var investmentMissing = 0
        var investmentCount = 0
        var investmentDay: String?
        var liabilityCents: Int64 = 0
        var liabilityMissing = 0
        var liabilityCount = 0
        var liabilityDay: String?
        if let primary {
            for account in accounts where account.currency == primary {
                guard let observation = latest[account.id] else {
                    switch account.kind {
                    case .investment:
                        investmentCount += 1
                        investmentMissing += 1
                    case .liability:
                        liabilityCount += 1
                        liabilityMissing += 1
                    case .cash, .otherAsset:
                        break
                    }
                    continue
                }
                switch account.kind {
                case .investment:
                    investmentCount += 1
                    investmentCents += observation.amountCents
                    investmentDay = laterDay(investmentDay, observation.day)
                case .liability:
                    liabilityCount += 1
                    liabilityCents += Int64(clamping: observation.amountCents.magnitude)
                    liabilityDay = laterDay(liabilityDay, observation.day)
                case .cash, .otherAsset:
                    break
                }
            }
        }

        let investment = FinanceFigure(
            cents: investmentCount == 0 ? 0 : (investmentMissing < investmentCount ? investmentCents : nil),
            day: investmentDay, missingCount: investmentMissing)
        let liability = FinanceFigure(
            cents: liabilityCount == 0 ? 0 : (liabilityMissing < liabilityCount ? liabilityCents : nil),
            day: liabilityDay, missingCount: liabilityMissing)

        let currentNetWorth = groups.count == 1 && missingAccountCount == 0 ? groups[0].netWorthCents : nil
        let previousValue = previousMonthEnd(month).flatMap { day in
            netWorthValue(on: day, accounts: accounts, observations: observations)
        }
        let delta = currentNetWorth.flatMap { current in previousValue.map { current - $0 } }

        return FinanceHomeContent(
            payday: payday, hasLedger: hasLedger,
            netWorthGroups: groups,
            primaryCurrency: primary,
            allocation: allocation,
            spendingCents: totals.expenseCents,
            budgetCents: settings?.budgetCents,
            investment: investment,
            investmentAccountCount: investmentCount,
            liability: liability,
            liabilityAccountCount: liabilityCount,
            reservedBillCents: allocation.billCents,
            accountCount: accounts.count,
            missingAccountCount: missingAccountCount,
            dataDay: dataDay,
            trend: netWorthTrend(accounts: accounts, observations: observations),
            monthDeltaCents: delta)
    }

    private static func netWorthValue(on day: String, accounts: [FinanceAccount],
                                      observations: [String: [FinanceBalanceObservation]]) -> Int64? {
        guard !accounts.isEmpty else { return nil }
        var assets: Int64 = 0
        var liabilities: Int64 = 0
        for account in accounts {
            guard let observation = observations[account.id]?.last(where: { $0.day <= day }) else { return nil }
            if account.kind == .liability {
                liabilities += Int64(clamping: observation.amountCents.magnitude)
            } else {
                assets += observation.amountCents
            }
        }
        return assets - liabilities
    }

    private static func netWorthTrend(accounts: [FinanceAccount],
                                      observations: [String: [FinanceBalanceObservation]]) -> [FinanceTrendPoint] {
        guard !accounts.isEmpty, Set(accounts.map(\.currency)).count <= 1 else { return [] }
        let days = Set(observations.values.flatMap { $0.map(\.day) }).sorted()
        return days.compactMap { day in
            netWorthValue(on: day, accounts: accounts, observations: observations)
                .map { FinanceTrendPoint(day: day, cents: $0) }
        }
    }

    private static func previousMonthEnd(_ month: String) -> String? {
        guard let start = TimestampFormatting.monthDate(month),
              let end = Calendar.current.date(byAdding: .day, value: -1, to: start) else { return nil }
        return TimestampFormatting.dayString(end)
    }

    private static func laterDay(_ current: String?, _ candidate: String) -> String {
        guard let current else { return candidate }
        return current >= candidate ? current : candidate
    }
}