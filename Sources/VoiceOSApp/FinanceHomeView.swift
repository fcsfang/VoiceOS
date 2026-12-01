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

/// 财务页金额的唯一格式化入口。隐藏时统一返回「金额已隐藏」，
/// 数字、图表读数与辅助功能标签因此不会各自漏出。
enum FinanceMoney {
    static let hiddenText = "金额已隐藏"

    static func text(cents: Int64, hidden: Bool) -> String {
        hidden ? hiddenText : FinanceLedger.formatAmount(cents: cents)
    }

    static func currencyText(cents: Int64, currency: String, hidden: Bool) -> String {
        guard !hidden else { return hiddenText }
        let symbol = currency == "CNY" ? "¥" : currency + " "
        return (cents < 0 ? "-" : "") + symbol
            + FinanceLedger.formatAmount(cents: Int64(cents.magnitude))
    }

    static func deltaText(cents: Int64, hidden: Bool) -> String {
        guard !hidden else { return hiddenText }
        if cents == 0 { return "与上月持平" }
        return "较上月 " + (cents > 0 ? "+" : "-") + "¥"
            + FinanceLedger.formatAmount(cents: Int64(cents.magnitude))
    }

    static func yuanPhrase(cents: Int64, hidden: Bool) -> String {
        hidden ? hiddenText : FinanceSavings.yuanText(cents: cents) + " 元"
    }
}

enum FinanceTab: String, CaseIterable, Identifiable {
    case overview = "总览"
    case ledger = "月度收支"
    case assets = "资产与计划"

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
                hero(content)
                if !content.hasBalanceData {
                    setupEntry(content)
                }
                if content.trend.count >= 2 {
                    trendSection(content)
                }
                keyGrid(content)
                if let milestone = content.milestone {
                    milestoneSection(milestone)
                }
                WorkspaceListDivider()
                insightSection(content)
            }
        }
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
                            Text(FinanceMoney.currencyText(cents: group.netWorthCents, currency: group.currency,
                                                           hidden: amountsHidden))
                                .vosFont(26, weight: .semibold, monospacedDigit: true)
                                .foregroundStyle(palette.text)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let delta = content.monthDeltaCents {
                Text(FinanceMoney.deltaText(cents: delta, hidden: amountsHidden))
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
                 ? "净资产、可分配资金和待还款要等账户有余额后才能计算。"
                 : "已有账户缺少余额观测；待确定的金额不会按零填入。")
                .vosFont(WorkspaceText.body)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("导入账单") { openImport() }
                    .buttonStyle(.workspaceSecondaryCompact)
                Button("去「资产与计划」") { tab = .assets }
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
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 260), spacing: 24, alignment: .topLeading)],
                  alignment: .leading, spacing: 24) {
            allocationTile(content)
            spendingTile(content)
            if content.investmentAccountCount > 0 {
                investmentTile(content)
            }
            liabilityTile(content)
        }
    }

    private func allocationTile(_ content: FinanceHomeContent) -> some View {
        let allocation = content.allocation
        let allocatable = allocation?.allocatableCents
        let hasGap = (allocatable ?? 0) < 0
        let currency = content.primaryCurrency ?? "CNY"
        let value = allocatable.map {
            FinanceMoney.currencyText(cents: $0, currency: currency, hidden: amountsHidden)
        } ?? "待核对"
        var footnote = "现金余额尚未核对"
        if allocation?.cashCents != nil {
            footnote = "已预留生活费及账单"
            if hasGap { footnote = "资金缺口 · " + footnote }
            if allocation?.gaps.contains(.incompleteAccounts) == true {
                footnote += " · 部分现金账户未核对"
            }
            if content.multiCurrency { footnote += " · 仅按 " + currency + " 计算" }
        }
        let canOpen = allocation?.cashCents != nil
        let openAllocation: (() -> Void)? = canOpen ? { showingAllocation = true } : nil
        return FinanceKeyTile(
            caption: "可分配资金",
            value: value,
            footnote: footnote,
            tone: hasGap ? palette.danger : nil,
            showsGapMark: hasGap,
            action: openAllocation,
            accessibilityLabel: "可分配资金，" + value + "，" + footnote,
            accessibilityHint: canOpen ? "查看预留来源" : nil)
            .popover(isPresented: $showingAllocation, arrowEdge: .bottom) {
                allocationPopover(content)
            }
    }

    private func allocationPopover(_ content: FinanceHomeContent) -> some View {
        let currency = content.primaryCurrency ?? "CNY"
        return VStack(alignment: .leading, spacing: 10) {
            Text("可分配资金").vosFont(WorkspaceText.rowTitle)
            if let allocation = content.allocation {
                amountRow("已核对现金", cents: allocation.cashCents, currency: currency, emphasized: true)
                WorkspaceListDivider()
                amountRow("待付账单", cents: -allocation.billCents, currency: currency)
                amountRow("近期必要生活费", cents: -allocation.livingCostCents, currency: currency)
                amountRow("应急储备", cents: allocation.emergencyFundCents == 0 ? 0 : -allocation.emergencyFundCents,
                          currency: currency)
                WorkspaceListDivider()
                amountRow("可分配资金", cents: allocation.allocatableCents, currency: currency, emphasized: true)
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
        let currency = content.primaryCurrency ?? "CNY"
        let spent = -content.spendingCents
        let value = FinanceMoney.currencyText(cents: spent, currency: currency, hidden: amountsHidden)
        var footnote: String
        if let budget = content.budgetCents {
            footnote = "月度预算 " + FinanceMoney.currencyText(cents: budget, currency: currency, hidden: amountsHidden)
        } else {
            footnote = "未设置月度预算"
        }
        if spent < 0 { footnote += " · 本月净退款" }
        if content.multiCurrency { footnote += " · 账本未分币种" }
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
            value = FinanceMoney.currencyText(cents: 0, currency: currency, hidden: amountsHidden)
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
            caption: "本月待还款",
            value: value,
            footnote: footnote,
            tone: nil,
            showsGapMark: false,
            action: { tab = .assets },
            accessibilityLabel: "本月待还款，" + value + "，" + footnote,
            accessibilityHint: "查看负债账户")
    }

    private func milestoneSection(_ milestone: FinanceMilestone) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            WorkspaceSectionHeading("最近里程碑")
            WorkspaceCard(padding: 16, radius: WorkspaceMetrics.panelRadius) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(milestone.title)
                            .vosFont(WorkspaceText.rowTitle)
                            .lineLimit(1)
                        Spacer(minLength: 12)
                        Text(milestone.percentText)
                            .vosFont(WorkspaceText.meta, monospacedDigit: true)
                            .foregroundStyle(palette.secondaryText)
                    }
                    ProgressView(value: milestone.fraction)
                        .progressViewStyle(.linear)
                        .tint(palette.accent)
                        .accessibilityLabel(milestone.title)
                        .accessibilityValue("已完成 \(milestone.completedSteps) / \(milestone.totalSteps) 步，\(milestone.percentText)")
                    Text(milestone.totalSteps > 0
                         ? "已完成 \(milestone.completedSteps) / \(milestone.totalSteps) 步"
                         : "还没有可推进的下一步")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.tertiaryText)
                }
            }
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
                ? "还没有账户。先添加账户或导入账单，净资产与可分配资金才有依据。"
                : "还有账户没有余额观测，暂时无法计算可分配资金。先核对余额，未知金额不会按零处理。"
        }
        let currency = content.primaryCurrency ?? "CNY"
        if let allocation = content.allocation, let allocatable = allocation.allocatableCents {
            if allocatable < 0 {
                return "可分配资金为 " + FinanceMoney.currencyText(cents: allocatable, currency: currency,
                                                                hidden: amountsHidden)
                    + "，预留总额超出已核对现金 "
                    + FinanceMoney.currencyText(cents: -allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            if let budget = content.budgetCents {
                let remainder = budget + content.spendingCents
                if remainder < 0 {
                    return "本月已支出 " + FinanceMoney.currencyText(cents: -content.spendingCents,
                                                                currency: currency, hidden: amountsHidden)
                        + "，超出月预算 "
                        + FinanceMoney.currencyText(cents: -remainder, currency: currency, hidden: amountsHidden) + "。"
                }
                return "本月预算还剩 " + FinanceMoney.currencyText(cents: remainder, currency: currency,
                                                              hidden: amountsHidden)
                    + "；当前可分配资金为 "
                    + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            let reserved = allocation.billCents + allocation.livingCostCents + allocation.emergencyFundCents
            if reserved > 0 {
                return "账单、生活费与应急储备已计入预留；当前可分配资金为 "
                    + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
            }
            return "当前可分配资金为 "
                + FinanceMoney.currencyText(cents: allocatable, currency: currency, hidden: amountsHidden) + "。"
        }
        return "现金余额尚未核对，暂时无法计算可分配资金。"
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
        state = .loading
        do {
            let accounts = try await store.financeAccounts().filter { $0.status == .active }
            var observations: [String: [FinanceBalanceObservation]] = [:]
            for account in accounts {
                observations[account.id] = try await store.financeBalanceObservations(accountID: account.id)
            }
            let reservations = try await store.financeReservations()
            let totals = try await store.financeMonthlyTotals(inMonth: month)
            let settings = try await store.financeMonthSettings(month: month)
            let goals = try await store.openGoals()
            var milestones: [FinanceMilestone] = []
            for goal in goals {
                let progress = try await store.goalProgress(actionID: goal.id)
                milestones.append(FinanceMilestone(title: goal.title,
                                                   completedSteps: progress.completedSteps,
                                                   totalSteps: progress.completedSteps + progress.nextSteps))
            }
            let content = FinanceHomeBuilder.content(month: month, accounts: accounts,
                                                     observations: observations,
                                                     reservations: reservations, totals: totals,
                                                     settings: settings, milestones: milestones)
            state = .ready(content)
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
                    .vosFont(24, weight: .semibold, monospacedDigit: true)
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

// MARK: - 资产页遮罩

/// 资产页仍由并行单元维护，金额入口尚未接统一格式化。
/// 隐藏时整页盖住并禁用交互，保证悬停、辅助功能与截图都不透出数字。
private struct FinanceAmountsShield: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    let active: Bool
    let reveal: () -> Void

    func body(content: Content) -> some View {
        content
            .accessibilityHidden(active)
            .disabled(active)
            .overlay {
                if active {
                    VStack(spacing: 10) {
                        Image(systemName: "eye.slash")
                            .vosFont(22, weight: .medium)
                            .foregroundStyle(palette.secondaryText)
                            .accessibilityHidden(true)
                        Text("金额已隐藏").vosFont(WorkspaceText.rowTitle)
                        Text("显示金额后可继续查看本页。")
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(palette.secondaryText)
                        Button("显示金额", action: reveal)
                            .buttonStyle(.workspaceSecondaryCompact)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .frame(minHeight: 200)
                    .padding(WorkspaceMetrics.contentPadding)
                    .background(palette.surface)
                    .overlay {
                        RoundedRectangle(cornerRadius: WorkspaceMetrics.sectionRadius)
                            .strokeBorder(palette.border, lineWidth: 1)
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("金额已隐藏")
                }
            }
    }
}

extension View {
    func financeAmountsShield(_ active: Bool, reveal: @escaping () -> Void) -> some View {
        modifier(FinanceAmountsShield(active: active, reveal: reveal))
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

private struct FinanceMilestone {
    let title: String
    let completedSteps: Int
    let totalSteps: Int

    var fraction: Double {
        guard totalSteps > 0 else { return 0 }
        return min(1, max(0, Double(completedSteps) / Double(totalSteps)))
    }

    var percentText: String {
        let percent = fraction * 100
        if fraction > 0 && fraction < 0.01 { return String(format: "%.2f%%", percent) }
        if fraction > 0 && fraction < 0.1 { return String(format: "%.1f%%", percent) }
        return "\(Int(percent.rounded()))%"
    }
}

private struct FinanceHomeContent {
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
    let milestone: FinanceMilestone?

    var hasBalanceData: Bool { dataDay != nil }
    var multiCurrency: Bool { netWorthGroups.count > 1 }
}

private enum FinanceHomeBuilder {
    static func content(month: String, accounts: [FinanceAccount],
                        observations: [String: [FinanceBalanceObservation]],
                        reservations: [FinanceReservation],
                        totals: FinanceMonthlyTotals,
                        settings: FinanceMonthSettings?,
                        milestones: [FinanceMilestone]) -> FinanceHomeContent {
        var latest: [String: FinanceBalanceObservation] = [:]
        for account in accounts {
            if let observation = observations[account.id]?.last { latest[account.id] = observation }
        }
        let groups = FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
        let primary = groups.first(where: { $0.currency == "CNY" })?.currency ?? groups.first?.currency
        let missingAccountCount = accounts.filter { latest[$0.id] == nil }.count
        let dataDay = latest.values.map(\.day).max()

        let allocationAccounts = primary.map { currency in
            accounts.filter { $0.currency == currency }
        } ?? []
        let allocation = primary == nil ? nil : FinanceAllocation.breakdown(
            accounts: allocationAccounts, latest: latest, reservations: reservations)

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
        let milestone = milestones.sorted {
            if $0.fraction != $1.fraction { return $0.fraction > $1.fraction }
            return $0.title < $1.title
        }.first

        return FinanceHomeContent(
            netWorthGroups: groups,
            primaryCurrency: primary,
            allocation: allocation,
            spendingCents: totals.expenseCents,
            budgetCents: settings?.budgetCents,
            investment: investment,
            investmentAccountCount: investmentCount,
            liability: liability,
            liabilityAccountCount: liabilityCount,
            reservedBillCents: allocation?.billCents ?? 0,
            accountCount: accounts.count,
            missingAccountCount: missingAccountCount,
            dataDay: dataDay,
            trend: netWorthTrend(accounts: accounts, observations: observations),
            monthDeltaCents: delta,
            milestone: milestone)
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