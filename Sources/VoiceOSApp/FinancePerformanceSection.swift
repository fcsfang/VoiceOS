import SwiftUI
import VoiceOSCore

/// 投资绩效区。XIRR 按账户计算，TWR 按币种组合的共同估值日串联；
/// 两者都由 FinancePerformance 纯函数给出，未计算时逐条披露原因与现金流证据。
struct FinancePerformanceSection: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var state: LoadState = .loading
    @State private var groups: [PerformanceGroup] = []

    private enum LoadState {
        case loading
        case ready
        case failed(String)
    }

    private struct PerformanceAccount: Identifiable {
        let account: FinanceAccount
        let xirr: FinanceXIRRResult
        let flows: [FinancePerformanceFlow]
        let terminal: FinancePerformanceValuation?

        var id: String { account.id }
    }

    private enum PerformanceTWR {
        case computed(FinanceTimeWeightedResult, openingDay: String)
        case uncomputed([String])
    }

    private struct PerformanceGroup: Identifiable {
        let currency: String
        let accounts: [PerformanceAccount]
        let twr: PerformanceTWR
        let dataDay: String?

        var id: String { currency }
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
                if groups.isEmpty {
                    emptyState
                } else {
                    WorkspaceSectionHeading("投资绩效", count: "\(accountCount) 个投资账户")
                    ForEach(groups) { group in
                        groupCard(group)
                    }
                }
            }
        }
        .task { await reload() }
    }

    private var accountCount: Int {
        groups.reduce(0) { $0 + $1.accounts.count }
    }

    // MARK: - 组合卡

    private func groupCard(_ group: PerformanceGroup) -> some View {
        WorkspaceSettingsCard(
            title: "投资绩效 · " + performanceCurrencyLabel(group.currency),
            subtitle: groupSubtitle(group)) {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                twrBlock(group)
                ForEach(group.accounts) { account in
                    WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    xirrBlock(account)
                }
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                gapsBlock(group)
                conventionBlock(group)
                flowsBlock(group)
            }
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func groupSubtitle(_ group: PerformanceGroup) -> String {
        var parts: [String] = []
        if let day = group.dataDay {
            parts.append("估值截至 " + day)
        } else {
            parts.append("尚无估值观测")
        }
        parts.append("\(group.accounts.count) 个账户")
        parts.append("各币种分别计算，不折算汇率")
        return parts.joined(separator: " · ")
    }

    private func twrAvailable(_ twr: PerformanceTWR) -> Bool {
        if case .computed(let result, _) = twr {
            return result.cumulativeReturn != nil
        }
        return false
    }

    // MARK: - TWR

    private func twrBlock(_ group: PerformanceGroup) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("时间加权收益 TWR")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Spacer(minLength: 8)
                WorkspaceBadge(text: twrAvailable(group.twr) ? "已计算" : "未计算",
                               tone: twrAvailable(group.twr) ? .success : .warning)
            }
            switch group.twr {
            case .computed(let result, let openingDay):
                computedTWR(result, openingDay: openingDay, currency: group.currency)
            case .uncomputed(let messages):
                Text("未计算")
                    .vosFont(WorkspaceText.sectionTitle)
                    .foregroundStyle(palette.secondaryText)
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    gapLine(message)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityIdentifier("finance.performance.twr")
    }

    @ViewBuilder
    private func computedTWR(_ result: FinanceTimeWeightedResult, openingDay: String,
                             currency: String) -> some View {
        if let cumulative = result.cumulativeReturn {
            HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                performanceStat(label: "累计收益",
                                value: performancePercentText(cumulative),
                                tint: rateTint(cumulative))
                performanceStat(label: "年化收益",
                                value: result.annualizedReturn.map {
                                    performancePercentText($0)
                                } ?? "不可计算",
                                tint: result.annualizedReturn.map {
                                    rateTint($0)
                                } ?? palette.secondaryText)
                performanceStat(label: "子期",
                                value: "\(result.subPeriods.count) 段",
                                tint: palette.text)
                performanceStat(label: "跨期",
                                value: result.spanDays.map { "\($0) 天" } ?? "—",
                                tint: palette.text)
            }
            Text("估值链起点 " + openingDay + "；子期收益按区间起点口径连乘。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !result.subPeriods.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(result.subPeriods.enumerated()), id: \.offset) { index, period in
                        if index > 0 { WorkspaceListDivider() }
                        subPeriodRow(period, currency: currency)
                    }
                }
            }
            ForEach(Array(result.gaps.enumerated()), id: \.offset) { _, gap in
                gapLine(timeWeightedGapMessage(gap))
            }
        } else {
            Text("未计算")
                .vosFont(WorkspaceText.sectionTitle)
                .foregroundStyle(palette.secondaryText)
            Text("估值链已读到，但引擎没有给出累计收益；原因如下。")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if result.gaps.isEmpty {
                gapLine("子期不足，暂不计算累计收益。")
            } else {
                ForEach(Array(result.gaps.enumerated()), id: \.offset) { _, gap in
                    gapLine(timeWeightedGapMessage(gap))
                }
            }
        }
    }

    private func subPeriodRow(_ period: FinanceTimeWeightedSubPeriod,
                              currency: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(period.startDay + " 至 " + period.endDay)
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                Text("期初 " + performanceMoney(period.startValueCents, currency: currency)
                     + " · 期末 " + performanceMoney(period.endValueCents, currency: currency)
                     + " · 净外部流 "
                     + performanceSignedMoney(period.netExternalFlowCents, currency: currency))
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            Text(performancePercentText(period.returnRate))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(rateTint(period.returnRate))
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    // MARK: - XIRR

    private func xirrBlock(_ account: PerformanceAccount) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(account.account.name)
                    .vosFont(WorkspaceText.rowTitle)
                WorkspaceBadge(text: "XIRR", tone: .neutral)
                Spacer(minLength: 8)
                if let bps = account.xirr.annualizedBps {
                    Text(performanceBpsPercentText(bps))
                        .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                        .foregroundStyle(bps > 0 ? palette.success
                                         : (bps < 0 ? palette.danger : palette.text))
                } else {
                    Text("未计算")
                        .vosFont(WorkspaceText.body, monospacedDigit: true)
                        .foregroundStyle(palette.secondaryText)
                }
            }
            if let bps = account.xirr.annualizedBps,
               let rate = account.xirr.annualizedRate {
                HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                    performanceStat(label: "年化收益率",
                                    value: performancePercentText(rate),
                                    tint: rateTint(rate))
                    performanceStat(label: "万分比",
                                    value: performanceBpsText(bps),
                                    tint: palette.text)
                    performanceStat(label: "跨期",
                                    value: account.xirr.spanDays.map { "\($0) 天" } ?? "—",
                                    tint: palette.text)
                    performanceStat(label: "方程笔数",
                                    value: "\(account.xirr.flowCount)",
                                    tint: palette.text)
                }
            }
            if let first = account.xirr.firstFlowDay,
               let valuation = account.xirr.valuationDay {
                Text("首笔流日 " + first + " · 估值日 " + valuation)
                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                    .foregroundStyle(palette.tertiaryText)
            }
            if account.xirr.multipleRootsFound {
                Text("检测到多个符号变化根，展示最接近 0 的解。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !account.xirr.gaps.isEmpty {
                ForEach(Array(account.xirr.gaps.enumerated()), id: \.offset) { _, gap in
                    gapLine(xirrGapMessage(gap))
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityIdentifier("finance.performance.xirr")
    }

    // MARK: - 缺口与口径

    private func gapsBlock(_ group: PerformanceGroup) -> some View {
        let messages = gapMessages(group)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("数据缺口")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text(messages.isEmpty ? "无" : "\(messages.count) 项")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(messages.isEmpty ? palette.tertiaryText : palette.warning)
                Spacer(minLength: 0)
            }
            if messages.isEmpty {
                Text("XIRR 与 TWR 均已计算，现金流与估值链完整。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                    gapLine(message)
                }
            }
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .accessibilityIdentifier("finance.performance.gaps")
    }

    private func gapMessages(_ group: PerformanceGroup) -> [String] {
        var messages: [String] = []
        for account in group.accounts {
            for gap in account.xirr.gaps {
                messages.append(account.account.name + "：" + xirrGapMessage(gap))
            }
        }
        switch group.twr {
        case .computed(let result, _):
            for gap in result.gaps {
                messages.append(timeWeightedGapMessage(gap))
            }
        case .uncomputed(let reasons):
            messages.append(contentsOf: reasons)
        }
        return messages
    }

    private func gapLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.circle")
                .vosFont(WorkspaceText.caption.size, weight: .semibold)
                .foregroundStyle(palette.warning)
                .accessibilityHidden(true)
            Text(message)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private func conventionBlock(_ group: PerformanceGroup) -> some View {
        let texts = [
            FinanceXIRRResult.conventionText,
            FinanceTimeWeightedResult.conventionText,
            "XIRR 按账户计算，只含越过账户边界的外部投入与收回；TWR 按币种组合的共同估值日串联，共同估值日不足时不计算。",
            "数据日期：" + (group.dataDay ?? "尚无估值观测")
        ]
        return DisclosureGroup {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                    Text(text)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowPadding)
            .padding(.top, WorkspaceMetrics.rowGap)
        } label: {
            HStack {
                Text("口径与数据日期")
                    .vosFont(WorkspaceText.body)
                Spacer(minLength: 12)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
            .contentShape(Rectangle())
        }
        .tint(palette.accent)
        .accessibilityIdentifier("finance.performance.convention")
    }

    private func flowsBlock(_ group: PerformanceGroup) -> some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(group.accounts) { account in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(account.account.name)
                            .vosFont(WorkspaceText.caption.size, weight: .semibold)
                        if account.flows.isEmpty, account.terminal == nil {
                            Text("没有外部现金流，也没有估值观测。")
                                .vosFont(WorkspaceText.caption)
                                .foregroundStyle(palette.tertiaryText)
                        } else {
                            ForEach(Array(account.flows.enumerated()), id: \.offset) { _, flow in
                                flowRow(day: flow.day,
                                        marker: flow.amountCents < 0 ? "外部投入" : "外部收回",
                                        cents: flowMagnitude(flow.amountCents),
                                        sign: flow.amountCents < 0 ? "-" : "+",
                                        currency: group.currency)
                            }
                            if let terminal = account.terminal {
                                flowRow(day: terminal.day,
                                        marker: "估值日终值",
                                        cents: terminal.valueCents,
                                        sign: "",
                                        currency: group.currency)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowPadding)
            .padding(.top, WorkspaceMetrics.rowGap)
        } label: {
            HStack {
                Text("现金流证据")
                    .vosFont(WorkspaceText.body)
                Spacer(minLength: 12)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
            .contentShape(Rectangle())
        }
        .tint(palette.accent)
        .accessibilityIdentifier("finance.performance.flows")
    }

    private func flowRow(day: String, marker: String, cents: Int64,
                         sign: String, currency: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(day)
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 84, alignment: .leading)
            Text(marker)
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 8)
            Text(performanceAmountText(cents: cents, sign: sign, currency: currency))
                .vosFont(WorkspaceText.caption, monospacedDigit: true)
                .foregroundStyle(palette.text)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - 估值链

    private func buildGroup(currency: String,
                            accounts: [FinanceAccount],
                            activitiesByAccount: [String: [FinanceInvestmentActivity]],
                            latestByAccount: [String: FinanceBalanceObservation],
                            historyByAccount: [String: [FinanceBalanceObservation]]) -> PerformanceGroup {
        let performanceAccounts = accounts.map { account in
            let activities = activitiesByAccount[account.id] ?? []
            let flows = FinancePerformance.externalFlows(activities: activities,
                                                         accountID: account.id)
            let terminal = latestByAccount[account.id].map {
                FinancePerformanceValuation(day: $0.day, valueCents: $0.amountCents)
            }
            let xirr = FinancePerformance.xirr(
                FinanceXIRRInput(flows: flows, terminal: terminal))
            return PerformanceAccount(account: account, xirr: xirr,
                                      flows: flows, terminal: terminal)
        }
        let twr = buildTWR(accounts: accounts,
                           activitiesByAccount: activitiesByAccount,
                           historyByAccount: historyByAccount)
        return PerformanceGroup(
            currency: currency,
            accounts: performanceAccounts,
            twr: twr,
            dataDay: accounts.compactMap { latestByAccount[$0.id]?.day }.max())
    }

    /// 单账户用自身的观测序列；多账户只取各账户都有观测的共同日期，
    /// 共同估值日不足两个或任一账户缺观测时保持未计算，不按部分账户凑数。
    private func buildTWR(accounts: [FinanceAccount],
                          activitiesByAccount: [String: [FinanceInvestmentActivity]],
                          historyByAccount: [String: [FinanceBalanceObservation]]) -> PerformanceTWR {
        let ids = accounts.map(\.id)
        let flows = FinancePerformance.externalFlows(
            activities: ids.flatMap { activitiesByAccount[$0] ?? [] })
        if ids.count == 1, let id = ids.first, let account = accounts.first {
            let history = historyByAccount[id] ?? []
            guard let opening = history.first else {
                return .uncomputed(["账户「\(account.name)」尚无估值观测，TWR 未计算。"])
            }
            let periods = history.dropFirst().map {
                FinanceTWRPeriod(endDay: $0.day, endValueCents: $0.amountCents)
            }
            let result = FinancePerformance.timeWeighted(FinanceTWRInput(
                openingDay: opening.day, openingValueCents: opening.amountCents,
                periods: periods, flows: flows))
            return .computed(result, openingDay: opening.day)
        }
        let missingNames = accounts
            .filter { (historyByAccount[$0.id] ?? []).isEmpty }
            .map(\.name)
        if !missingNames.isEmpty {
            return .uncomputed(missingNames.map {
                "账户「\($0)」尚无估值观测，组合 TWR 未计算。"
            })
        }
        var commonDays: Set<String>?
        var valueByDay: [String: Int64] = [:]
        for account in accounts {
            let history = historyByAccount[account.id] ?? []
            let days = Set(history.map(\.day))
            commonDays = commonDays.map { $0.intersection(days) } ?? days
            for observation in history {
                valueByDay[observation.day, default: 0] += observation.amountCents
            }
        }
        let days = (commonDays ?? []).sorted()
        guard days.count >= 2, let openingDay = days.first,
              let openingValue = valueByDay[openingDay] else {
            return .uncomputed(["各账户没有至少两个共同估值日；组合 TWR 不按部分账户估值凑数。"])
        }
        let periods = days.dropFirst().map { day in
            FinanceTWRPeriod(endDay: day, endValueCents: valueByDay[day])
        }
        let result = FinancePerformance.timeWeighted(FinanceTWRInput(
            openingDay: openingDay, openingValueCents: openingValue,
            periods: periods, flows: flows))
        return .computed(result, openingDay: openingDay)
    }

    // MARK: - 读取

    private func reload() async {
        guard let store = model.store else {
            state = .failed("资料库尚未打开，无法读取投资绩效")
            return
        }
        if groups.isEmpty { state = .loading }
        do {
            let accounts = try await store.financeAccounts()
            let investmentAccounts = accounts.filter {
                $0.kind == .investment && $0.status == .active
            }
            var activitiesByAccount: [String: [FinanceInvestmentActivity]] = [:]
            var latestByAccount: [String: FinanceBalanceObservation] = [:]
            var historyByAccount: [String: [FinanceBalanceObservation]] = [:]
            for account in investmentAccounts {
                activitiesByAccount[account.id] =
                    try await store.financeInvestmentActivities(accountID: account.id)
                if let observation = try await store.latestFinanceBalanceObservation(
                    accountID: account.id) {
                    latestByAccount[account.id] = observation
                }
                historyByAccount[account.id] =
                    try await store.financeBalanceObservations(accountID: account.id)
            }
            let allActivities = activitiesByAccount.values.flatMap { $0 }
            let currencyPositions = FinanceInvestment.byCurrency(
                accounts: accounts,
                activities: allActivities,
                latest: latestByAccount,
                referenceDay: TimestampFormatting.dayString(Date()))
            let loadedGroups = currencyPositions.map { group in
                let groupAccounts = group.positions.compactMap { position in
                    investmentAccounts.first { $0.id == position.accountID }
                }
                return buildGroup(currency: group.currency,
                                  accounts: groupAccounts,
                                  activitiesByAccount: activitiesByAccount,
                                  latestByAccount: latestByAccount,
                                  historyByAccount: historyByAccount)
            }
            guard !Task.isCancelled else { return }
            groups = loadedGroups
            state = .ready
        } catch {
            guard !Task.isCancelled else { return }
            state = .failed(error.localizedDescription)
        }
    }

    private var emptyState: some View {
        WorkspaceCard {
            WorkspaceEmptyState(
                title: "还没有投资账户",
                systemImage: "chart.line.uptrend.xyaxis",
                description: "在「资产」中创建投资账户，记录余额观测与外部投入后，这里给出 XIRR 与 TWR；未知值不按零处理。")
        }
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在读取投资绩效…")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "投资绩效读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    // MARK: - 格式化

    private func performanceStat(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 3) {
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

    private func rateTint(_ rate: Decimal) -> Color {
        if rate > 0 { return palette.success }
        if rate < 0 { return palette.danger }
        return palette.secondaryText
    }

    private func performancePercentText(_ rate: Decimal) -> String {
        var value = rate * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &value, 2, .plain)
        let text = NSDecimalNumber(decimal: rounded).stringValue
        let normalized = (text == "-0" || text == "-0.00") ? "0.00" : text
        return rounded > 0 ? "+" + normalized + "%" : normalized + "%"
    }

    private func performanceBpsPercentText(_ bps: Int) -> String {
        let sign = bps > 0 ? "+" : (bps < 0 ? "-" : "")
        let magnitude = bps.magnitude
        let whole = magnitude / 100
        let fraction = magnitude % 100
        let fractionText = fraction < 10 ? "0\(fraction)" : "\(fraction)"
        return sign + "\(whole)." + fractionText + "%"
    }

    private func performanceBpsText(_ bps: Int) -> String {
        let sign = bps > 0 ? "+" : ""
        return sign + "\(bps) bps"
    }

    private func performanceMoney(_ cents: Int64, currency: String) -> String {
        FinanceMoney.currencyText(cents: cents, currency: currency, hidden: amountHidden)
    }

    private func performanceSignedMoney(_ cents: Int64, currency: String) -> String {
        guard !amountHidden else { return FinanceMoney.hiddenText }
        let magnitude = flowMagnitude(cents)
        let body = FinanceMoney.currencyText(cents: magnitude, currency: currency, hidden: false)
        if cents > 0 { return "+" + body }
        if cents < 0 { return "-" + body }
        return body
    }

    private func performanceAmountText(cents: Int64, sign: String,
                                       currency: String) -> String {
        guard !amountHidden else { return FinanceMoney.hiddenText }
        let body = FinanceMoney.currencyText(cents: cents, currency: currency, hidden: false)
        return sign + body
    }

    private func flowMagnitude(_ cents: Int64) -> Int64 {
        cents == Int64.min ? Int64.max : abs(cents)
    }

    private func xirrGapMessage(_ gap: FinanceXIRRGap) -> String {
        switch gap {
        case .missingTerminalValuation:
            return "缺少估值日终值，XIRR 无法求解；先记录一次余额核对。"
        case .invalidFlowDay(let day):
            return "现金流日期不合法：" + day + "。"
        case .valuationBeforeFlows(let day):
            return "估值日早于 " + day + " 的外部现金流，终值口径不成立。"
        case .insufficientSpan:
            return "全部现金流落在同一天，跨期为 0，年化收益无定义。"
        case .noSignChange:
            return "现金流没有同时出现投入与收回，方程没有符号变化。"
        case .noRootInRange:
            return "数值区间内找不到年化率，暂不给出结果。"
        case .convergenceFailed:
            return "求根未收敛，暂不给出年化率。"
        }
    }

    private func timeWeightedGapMessage(_ gap: FinanceTimeWeightedGap) -> String {
        switch gap {
        case .missingOpeningValuation:
            return "缺少期初估值，TWR 未计算。"
        case .missingSubPeriodValuation(let startDay, let endDay):
            return "子期 " + startDay + " 至 " + endDay + " 缺期末估值，整体未计算。"
        case .invalidPeriod(let startDay, let endDay):
            return "子期 " + startDay + " 至 " + endDay + " 日期不合法，整体未计算。"
        case .nonPositiveBasis(let startDay, let endDay):
            return "子期 " + startDay + " 至 " + endDay
                + " 期初估值加净外部流不为正，收益率无定义。"
        case .invalidFlowDay(let day):
            return "现金流日期不合法：" + day + "。"
        case .flowsOutsidePeriods(let days):
            return "以下现金流不在任何子期内，未参与计算："
                + days.joined(separator: "、") + "。"
        case .insufficientSpan:
            return "子期不足或跨期为 0，收益无定义。"
        }
    }
}

private func performanceCurrencyLabel(_ code: String) -> String {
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