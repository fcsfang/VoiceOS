import SwiftUI
import VoiceOSCore

/// 图 4 的资产详情。自包含视图：账户、余额观测与净资产口径全部来自 F02 的
/// VoiceOSStore / FinanceNetWorth 接口，不修改既有财务页。
struct FinanceAssetsDetailView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model: ControlCenter
    private let amountHidden: Bool

    @State private var accounts: [FinanceAccount] = []
    @State private var projected = Set<String>()
    @State private var latest: [String: FinanceBalanceObservation] = [:]
    @State private var loadState: LoadState = .loading
    @State private var selectedAccountID: String?
    @State private var history: [FinanceBalanceObservation] = []
    @State private var historyState: LoadState = .loading
    @State private var checkDay = Date()
    @State private var checkAmount = ""
    @State private var action: ActionState = .idle
    @State private var formError = ""
    @State private var showingCreate = false
    @State private var newName = ""
    @State private var newKind: FinanceAccountKind = .cash
    @State private var newCurrency = "CNY"
    @State private var createError = ""
    @State private var pendingArchive: FinanceAccount?
    @State private var liabilitiesExpanded = true
    @State private var archivedExpanded = false

    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private enum ActionState: Equatable {
        case idle
        case checking
        case creating
        case archiving
    }

    private struct CurrencyAccounts: Identifiable {
        let currency: String
        let accounts: [FinanceAccount]

        var id: String { currency }
    }

    private struct KindAccounts: Identifiable {
        let kind: FinanceAccountKind
        let sections: [CurrencyAccounts]

        var id: FinanceAccountKind { kind }
    }

    private struct DistributionSegment: Identifiable {
        let accountID: String
        let name: String
        let currency: String
        let cents: Int64
        let color: Color

        var id: String { accountID }
    }

    private struct DistributionGroup: Identifiable {
        let currency: String
        let segments: [DistributionSegment]

        var id: String { currency }
        var totalCents: Int64 { segments.reduce(0) { $0 + $1.cents } }
    }

    init(model: ControlCenter, amountHidden: Bool) {
        _model = ObservedObject(wrappedValue: model)
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            content
        }
        .task(id: model.financeRevision) { await reload() }
        .task(id: selectedAccountID) { await loadHistory() }
        .onChange(of: selectedAccountID) { _, _ in
            checkDay = Date()
            checkAmount = ""
            formError = ""
        }
        .onChange(of: amountHidden) { _, hidden in
            if hidden {
                checkAmount = ""
                formError = ""
            }
        }
        .confirmationDialog("归档账户？", isPresented: Binding(
            get: { pendingArchive != nil },
            set: { if !$0 { pendingArchive = nil } }
        ), presenting: pendingArchive) { account in
            Button("归档", role: .destructive) { Task { await archive(account) } }
            Button("取消", role: .cancel) {}
        } message: { account in
            Text("「\(account.name)」将从当前净资产中移除，核对历史全部保留。")
        }
    }

    @ViewBuilder private var content: some View {
        switch loadState {
        case .failed(let message):
            failure(message)
        case .loading:
            if accounts.isEmpty {
                loadingRow("正在读取账户…")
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
            if showingCreate { createCard }
        } else {
            summaryCard
            distributionCard
            if !activeLiabilities.isEmpty { liabilityCard }
            accountsCard
            if showingCreate { createCard }
        }
    }

    private var activeAccounts: [FinanceAccount] {
        accounts.filter { $0.status == .active }
    }

    private var archivedAccounts: [FinanceAccount] {
        accounts.filter { $0.status == .archived }
    }

    private var activeLiabilities: [FinanceAccount] {
        activeAccounts.filter { $0.kind == .liability }
    }

    private var breakdown: [FinanceCurrencyNetWorth] {
        FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
    }

    private var missingAccountCount: Int {
        breakdown.reduce(0) { $0 + $1.missingAccountCount }
    }

    private var dataDay: String? {
        activeAccounts.compactMap { latest[$0.id]?.day }.max()
    }

    private var summarySubtitle: String? {
        var notes: [String] = []
        if let dataDay { notes.append("最近核对 " + dataDay) }
        if missingAccountCount > 0 {
            notes.append("\(missingAccountCount) 个账户未核对，未按零计入")
        }
        if breakdown.count > 1 {
            notes.append("多币种按币种分别计算，不引入汇率")
        }
        return notes.isEmpty ? nil : notes.joined(separator: " · ")
    }

    private var summaryCard: some View {
        WorkspaceSettingsCard(title: "净资产", subtitle: summarySubtitle) {
            if breakdown.isEmpty {
                WorkspaceSettingsValueRow(label: "净资产", detail: "没有正在使用的账户",
                                          value: "—", showsDivider: false)
            } else {
                ForEach(Array(breakdown.enumerated()), id: \.element.currency) { index, group in
                    VStack(alignment: .leading, spacing: 0) {
                        netWorthRow(group, showsDivider: index > 0)
                        totalsPair(group)
                    }
                }
            }
        }
    }

    private func netWorthRow(_ group: FinanceCurrencyNetWorth, showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider {
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("净资产 · " + FinanceMoney.currencyLabel(group.currency))
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                if hasAnyObservation(currency: group.currency) {
                    Text(money(group.netWorthCents, currency: group.currency))
                        .vosFont(WorkspaceText.pageTitle, monospacedDigit: true)
                        .foregroundStyle(group.netWorthCents < 0 ? palette.danger : palette.text)
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                } else {
                    Text("待核对")
                        .vosFont(WorkspaceText.pageTitle)
                        .foregroundStyle(palette.secondaryText)
                }
                if group.missingAccountCount > 0 {
                    Text("\(group.missingAccountCount) 个账户尚未核对，未计入合计")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.warning)
                }
                if hasAnyObservation(currency: group.currency), group.netWorthCents < 0 {
                    Text("负债高于资产")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.danger)
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
            .accessibilityElement(children: .combine)
        }
    }

    private func totalsPair(_ group: FinanceCurrencyNetWorth) -> some View {
        HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
            totalColumn(label: "总资产",
                        text: sideTotalText(currency: group.currency, cents: group.assetCents, liability: false),
                        tint: palette.success)
            totalColumn(label: "总负债",
                        text: sideTotalText(currency: group.currency, cents: group.liabilityCents, liability: true),
                        tint: palette.danger)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func totalColumn(label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(text)
                .vosFont(WorkspaceText.sectionTitle, monospacedDigit: true)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var distributionGroups: [DistributionGroup] {
        let colors = distributionColors
        return breakdown.map(\.currency).compactMap { currency in
            let positive = activeAccounts.filter {
                $0.currency == currency && $0.kind != .liability
                    && (latest[$0.id]?.amountCents ?? 0) > 0
            }.sorted { $0.id < $1.id }
            guard !positive.isEmpty else { return nil }
            var colorByID: [String: Color] = [:]
            for (index, account) in positive.enumerated() {
                colorByID[account.id] = colors[index % colors.count]
            }
            let display = positive.sorted {
                let left = latest[$0.id]?.amountCents ?? 0
                let right = latest[$1.id]?.amountCents ?? 0
                return left == right ? $0.name < $1.name : left > right
            }
            let segments = display.compactMap { account -> DistributionSegment? in
                guard let observation = latest[account.id], let color = colorByID[account.id] else {
                    return nil
                }
                return DistributionSegment(accountID: account.id, name: account.name,
                                           currency: currency, cents: observation.amountCents,
                                           color: color)
            }
            return segments.isEmpty ? nil : DistributionGroup(currency: currency, segments: segments)
        }
    }

    private var distributionColors: [Color] {
        [palette.accent, palette.action, palette.outcome, palette.materialAudio,
         palette.noteAmber.ink, palette.noteBlue.ink, palette.noteViolet.ink,
         palette.noteGreen.ink, palette.noteRose.ink, palette.success, palette.warning]
    }

    private var negativeAssetCount: Int {
        activeAccounts.filter {
            $0.kind != .liability && (latest[$0.id]?.amountCents ?? 0) < 0
        }.count
    }

    private var distributionCard: some View {
        let groups = distributionGroups
        return WorkspaceSettingsCard(
            title: "资产分布",
            subtitle: "按核对余额和后续流水推算，负债不进入分布条。") {
            if groups.isEmpty {
                WorkspaceSettingsRow(title: "还没有可展示的资产余额",
                                     subtitle: "选择账户记录核对后，这里会显示账户占比。",
                                     showsDivider: false) { EmptyView() }
            } else {
                ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                    VStack(alignment: .leading, spacing: 10) {
                        if index > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        Text(FinanceMoney.currencyLabel(group.currency) + " · " + group.currency)
                            .vosFont(WorkspaceText.meta)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.horizontal, WorkspaceMetrics.rowInset)
                        distributionBar(group)
                            .padding(.horizontal, WorkspaceMetrics.rowInset)
                        ForEach(group.segments) { segment in
                            legendRow(segment)
                        }
                    }
                    .padding(.vertical, WorkspaceMetrics.rowGap)
                }
            }
            if negativeAssetCount > 0 {
                WorkspaceNoticeText(message: "有 \(negativeAssetCount) 个资产账户余额为负，未计入分布条。",
                                    severity: .warning)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, WorkspaceMetrics.rowGap)
            }
        }
    }

    private func distributionBar(_ group: DistributionGroup) -> some View {
        GeometryReader { proxy in
            let total = max(Int64(1), group.totalCents)
            HStack(spacing: 2) {
                ForEach(group.segments) { segment in
                    RoundedRectangle(cornerRadius: 3)
                        .fill(segment.color)
                        .frame(width: max(2, proxy.size.width * CGFloat(segment.cents) / CGFloat(total)))
                }
            }
        }
        .frame(height: 12)
        .clipShape(Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("资产分布")
        .accessibilityValue(distributionAccessibilityValue(group))
    }

    private func distributionAccessibilityValue(_ group: DistributionGroup) -> String {
        if amountHidden { return "金额已隐藏" }
        return group.segments.map { segment in
            segment.name + "，" + money(segment.cents, currency: segment.currency)
        }.joined(separator: "；")
    }

    private func legendRow(_ segment: DistributionSegment) -> some View {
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
            Text(money(segment.cents, currency: segment.currency))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(palette.secondaryText)
                .lineLimit(1)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    private var assetKindSections: [KindAccounts] {
        [FinanceAccountKind.cash, .investment, .otherAsset].compactMap { kind in
            let sections = currencySections(kind: kind, accounts: activeAccounts)
            return sections.isEmpty ? nil : KindAccounts(kind: kind, sections: sections)
        }
    }

    private func currencySections(kind: FinanceAccountKind, accounts: [FinanceAccount]) -> [CurrencyAccounts] {
        let filtered = accounts.filter { $0.kind == kind }
        let grouped = Dictionary(grouping: filtered, by: \.currency)
        return grouped.keys.sorted().map { currency in
            CurrencyAccounts(currency: currency, accounts: grouped[currency]!.sorted {
                $0.name == $1.name ? $0.id < $1.id : $0.name < $1.name
            })
        }
    }

    private var accountsCard: some View {
        let sections = assetKindSections
        return WorkspaceSettingsCard(
            title: "账户",
            subtitle: "按类型与币种分组；选择账户查看核对历史、记录核对或归档。") {
            if sections.isEmpty {
                WorkspaceSettingsRow(
                    title: "还没有资产账户",
                    subtitle: "现金、投资与其他资产账户会在这里按类型和币种分组；负债在单独的卡片中。",
                    showsDivider: false) { EmptyView() }
            } else {
                ForEach(Array(sections.enumerated()), id: \.element.id) { kindIndex, kindSection in
                    VStack(alignment: .leading, spacing: 0) {
                        if kindIndex > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        kindHeader(kindSection.kind,
                                   count: kindSection.sections.reduce(0) { $0 + $1.accounts.count })
                        ForEach(Array(kindSection.sections.enumerated()), id: \.element.id) { sectionIndex, section in
                            if sectionIndex > 0 {
                                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                            }
                            currencyHeader(section.currency)
                            ForEach(Array(section.accounts.enumerated()), id: \.element.id) { rowIndex, account in
                                accountRowBlock(account, kind: kindSection.kind, showsDivider: rowIndex > 0)
                            }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(showingCreate ? "收起新建账户" : "新建账户",
                       systemImage: showingCreate ? "xmark" : "plus") {
                    showingCreate.toggle()
                    createError = ""
                }
                .buttonStyle(.workspaceSecondaryCompact)
                .accessibilityIdentifier("finance.assets.create")
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
            if !archivedAccounts.isEmpty { archivedSection }
        }
    }

    private func kindHeader(_ kind: FinanceAccountKind, count: Int) -> some View {
        HStack(spacing: 8) {
            Image(systemName: financeAccountKindIcon(kind))
                .vosFont(WorkspaceText.meta.size, weight: .medium)
                .foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            Text(financeAccountKindLabel(kind))
                .vosFont(WorkspaceText.rowTitle)
            Text("\(count) 个")
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.top, WorkspaceMetrics.rowGap)
        .padding(.bottom, 6)
    }

    private func currencyHeader(_ currency: String) -> some View {
        Text(FinanceMoney.currencyLabel(currency) + " · " + currency)
            .vosFont(WorkspaceText.caption.size, weight: .semibold)
            .foregroundStyle(palette.tertiaryText)
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.top, 8)
    }

    private var liabilityCard: some View {
        let sections = currencySections(kind: .liability, accounts: activeAccounts)
        let count = sections.reduce(0) { $0 + $1.accounts.count }
        return WorkspaceSettingsCard(
            title: "负债分布",
            subtitle: "负债按欠款绝对额计入净资产；不计入资产分布条。") {
            DisclosureGroup(isExpanded: $liabilitiesExpanded) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                        if sectionIndex > 0 {
                            WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                        }
                        currencyHeader(section.currency)
                        ForEach(Array(section.accounts.enumerated()), id: \.element.id) { rowIndex, account in
                            accountRowBlock(account, kind: .liability, showsDivider: rowIndex > 0)
                        }
                    }
                }
                .padding(.top, WorkspaceMetrics.rowGap)
            } label: {
                Text("负债账户 · \(count) 个")
                    .vosFont(WorkspaceText.rowTitle)
            }
            .tint(palette.accent)
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private var archivedSection: some View {
        DisclosureGroup(isExpanded: $archivedExpanded) {
            VStack(alignment: .leading, spacing: 0) {
                Text("归档账户不计入净资产，历史观测保留；不能记录新余额。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.vertical, 6)
                ForEach(Array(archivedAccounts.enumerated()), id: \.element.id) { index, account in
                    accountRowBlock(account, kind: account.kind, showsDivider: index > 0)
                }
            }
        } label: {
            Text("已归档账户 · \(archivedAccounts.count) 个")
                .vosFont(WorkspaceText.rowTitle)
        }
        .tint(palette.accent)
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowGap)
    }

    private func accountRowBlock(_ account: FinanceAccount, kind: FinanceAccountKind,
                                 showsDivider: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider {
                WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
            }
            accountRow(account, kind: kind)
            if selectedAccountID == account.id {
                accountDetail(account)
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                    .padding(.bottom, WorkspaceMetrics.rowPadding)
            }
        }
    }

    private func accountRow(_ account: FinanceAccount, kind: FinanceAccountKind) -> some View {
        let observation = latest[account.id]
        let selected = selectedAccountID == account.id
        let subtitle = accountSubtitle(account, observation: observation)
        return Button {
            withAnimation(reduceMotion ? nil : WorkspaceMotion.expand) {
                selectedAccountID = selected ? nil : account.id
            }
        } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: financeAccountKindIcon(kind))
                    .vosFont(WorkspaceText.meta.size, weight: .medium)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(account.name)
                            .vosFont(WorkspaceText.body)
                            .lineLimit(1)
                        if account.status == .archived {
                            WorkspaceBadge(text: "已归档", tone: .neutral)
                        }
                    }
                    Text(subtitle)
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.tertiaryText)
                        .lineLimit(1)
                        .help(subtitle)
                }
                Spacer(minLength: 12)
                Text(accountAmountText(account, observation: observation))
                    .vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(observation == nil ? palette.tertiaryText : palette.text)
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
        .accessibilityLabel(accountAccessibilityLabel(account, observation: observation))
        .accessibilityHint(selected ? "收起账户详情" : "展开账户详情")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func isStale(_ day: String) -> Bool {
        guard let date = TimestampFormatting.dayDate(day) else { return true }
        return Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0 > 7
    }

    private func accountSubtitle(_ account: FinanceAccount, observation: FinanceBalanceObservation?) -> String {
        let kind = financeAccountKindLabel(account.kind)
        let currency = FinanceMoney.currencyLabel(account.currency)
        if let observation {
            return "\(kind) · \(currency) · 最近核对 \(observation.day) · "
                + (projected.contains(account.id) ? "流水推算" : financeBalanceSourceLabel(observation.source))
                + (isStale(observation.day) ? " · 需核对" : "")
        }
        return "\(kind) · \(currency) · 尚未核对"
    }

    private func accountAmountText(_ account: FinanceAccount,
                                   observation: FinanceBalanceObservation?) -> String {
        guard let observation else { return "未核对" }
        let cents = account.kind == .liability
            ? financeMagnitude(observation.amountCents) : observation.amountCents
        return money(cents, currency: account.currency)
    }

    private func accountAccessibilityLabel(_ account: FinanceAccount,
                                           observation: FinanceBalanceObservation?) -> String {
        var parts = [account.name, financeAccountKindLabel(account.kind),
                     FinanceMoney.currencyLabel(account.currency)]
        if let observation {
            parts.append(accountAmountText(account, observation: observation))
            parts.append("最近核对 " + observation.day)
            parts.append("来源 " + financeBalanceSourceLabel(observation.source))
        } else {
            parts.append("尚未核对")
        }
        if account.status == .archived { parts.append("已归档") }
        return parts.joined(separator: "，")
    }

    private func accountDetail(_ account: FinanceAccount) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.groupGap) {
            detailHeader(account)
            detailFacts(account)
            observationSection(account)
            if account.status == .active {
                checkForm(account)
            } else {
                WorkspaceNoticeText(message: "账户已归档，不再计入净资产；历史核对记录保留。",
                                    severity: .info)
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.canvas, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.border, lineWidth: 1)
        }
    }

    private func detailHeader(_ account: FinanceAccount) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(account.name)
                .vosFont(WorkspaceText.rowTitle)
            WorkspaceBadge(text: financeAccountKindLabel(account.kind), tone: .neutral)
            if account.status == .archived {
                WorkspaceBadge(text: "已归档", tone: .neutral)
            }
            Spacer(minLength: 12)
            if account.status == .active {
                Button("归档", role: .destructive) { pendingArchive = account }
                    .buttonStyle(.workspaceDestructive)
                    .disabled(action != .idle)
                    .accessibilityLabel("归档账户 " + account.name)
            }
        }
    }

    private func detailFacts(_ account: FinanceAccount) -> some View {
        let observation = latest[account.id]
        return VStack(alignment: .leading, spacing: 6) {
            factRow("类型", financeAccountKindLabel(account.kind))
            factRow("币种", FinanceMoney.currencyLabel(account.currency) + " · " + account.currency)
            factRow("最近核对", observation?.day ?? "—")
            factRow(projected.contains(account.id) ? "推算余额" : "最近余额", observation.map {
                money(account.kind == .liability
                      ? financeMagnitude($0.amountCents) : $0.amountCents,
                      currency: account.currency)
            } ?? "未核对")
            factRow("来源", observation.map { financeBalanceSourceLabel($0.source) } ?? "—")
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
        }
        .accessibilityElement(children: .combine)
    }

    private func observationSection(_ account: FinanceAccount) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("观测历史")
                    .vosFont(WorkspaceText.meta.size, weight: .semibold)
                Text("\(history.count) 条")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
                Spacer(minLength: 0)
                if historyState == .loading {
                    ProgressView().controlSize(.small)
                }
            }
            switch historyState {
            case .loading:
                Text("正在读取核对历史…")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    WorkspaceNoticeText(message: "核对历史读取失败：" + message, severity: .danger)
                    Button("重试") { Task { await loadHistory() } }
                        .buttonStyle(.workspaceSecondaryCompact)
                }
            case .loaded:
                if history.isEmpty {
                    Text("还没有核对记录。保存第一次核对后，历史会保留在这里。")
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(history.reversed().enumerated()), id: \.element.id) { index, observation in
                            if index > 0 { WorkspaceListDivider() }
                            historyRow(observation, account: account)
                        }
                    }
                }
            }
        }
    }

    private func historyRow(_ observation: FinanceBalanceObservation,
                            account: FinanceAccount) -> some View {
        let cents = account.kind == .liability
            ? financeMagnitude(observation.amountCents) : observation.amountCents
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(observation.day)
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.secondaryText)
            Text(financeBalanceSourceLabel(observation.source))
                .vosFont(WorkspaceText.caption)
                .foregroundStyle(palette.tertiaryText)
            Spacer(minLength: 8)
            Text(money(cents, currency: account.currency))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(palette.text)
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private func checkForm(_ account: FinanceAccount) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("记录核对")
                .vosFont(WorkspaceText.meta.size, weight: .semibold)
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("核对日")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    DatePicker("核对日", selection: $checkDay, in: ...Date(), displayedComponents: .date)
                        .labelsHidden()
                        .accessibilityLabel("核对日")
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text("余额（元）")
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                    if amountHidden {
                        Text("金额已隐藏")
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.tertiaryText)
                            .frame(minWidth: 140, minHeight: WorkspaceMetrics.fieldHeight, alignment: .leading)
                            .accessibilityLabel("金额已隐藏")
                    } else {
                        TextField("如 28000.00", text: $checkAmount)
                            .workspaceFieldSurface()
                            .frame(width: 140)
                            .accessibilityLabel("核对余额，单位元")
                            .accessibilityIdentifier("finance.assets.check.amount")
                    }
                }
                Spacer(minLength: 8)
                Button(action == .checking ? "正在保存…" : "保存核对") {
                    Task { await recordCheck(account) }
                }
                .buttonStyle(.workspaceSecondary)
                .disabled(action != .idle || amountHidden)
                .accessibilityIdentifier("finance.assets.check.save")
            }
            if !amountHidden, Calendar.current.isDateInToday(checkDay),
               let current = latest[account.id], let entered = FinanceLedger.cents(from: checkAmount),
               entered != Int64.min {
                let actual = account.kind == .liability ? abs(entered) : entered
                let previous = account.kind == .liability ? abs(current.amountCents) : current.amountCents
                let delta = actual.subtractingReportingOverflow(previous)
                if !delta.overflow && delta.partialValue != 0 {
                    Text("与当前余额相差 " + FinanceMoney.signedCurrencyText(cents: delta.partialValue,
                        currency: account.currency, hidden: false) + "，保存后以本次核对为准，不生成收支。")
                        .foregroundStyle(palette.secondaryText)
                }
            }
            if account.kind == .liability {
                Text("负债按欠款金额填写，可填正数；计入净资产时取绝对值。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            if amountHidden {
                Text("显示金额后才能记录核对。")
                    .vosFont(WorkspaceText.caption)
                    .foregroundStyle(palette.tertiaryText)
            }
            if !formError.isEmpty {
                WorkspaceNoticeText(message: formError, severity: .danger)
            }
        }
    }

    private var createCard: some View {
        WorkspaceSettingsCard(
            title: "新建账户",
            subtitle: "同一账户同日再次核对会覆盖当日值；历史日期会保留为观测。") {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("名称")
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                        TextField("如 工资卡", text: $newName)
                            .workspaceFieldSurface()
                            .accessibilityLabel("账户名称")
                            .accessibilityIdentifier("finance.assets.account.name")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("类型")
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                        Picker("类型", selection: $newKind) {
                            ForEach(FinanceAccountKind.allCases, id: \.self) { kind in
                                Text(financeAccountKindLabel(kind)).tag(kind)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .accessibilityLabel("账户类型")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("币种")
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                        TextField("CNY", text: $newCurrency)
                            .workspaceFieldSurface()
                            .frame(width: 90)
                            .accessibilityLabel("币种代码")
                            .accessibilityIdentifier("finance.assets.account.currency")
                    }
                }
                if !createError.isEmpty {
                    WorkspaceNoticeText(message: createError, severity: .danger)
                }
                HStack {
                    Spacer()
                    Button("取消") {
                        showingCreate = false
                        createError = ""
                    }
                    .buttonStyle(.workspaceQuiet)
                    Button(action == .creating ? "正在新建…" : "新建账户") {
                        Task { await createAccount() }
                    }
                    .buttonStyle(.workspaceSecondary)
                    .disabled(action != .idle)
                    .accessibilityIdentifier("finance.assets.account.save")
                }
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.bottom, WorkspaceMetrics.rowPadding)
        }
    }

    private var emptyState: some View {
        WorkspaceCard {
            WorkspaceEmptyState(
                title: "还没有财务账户",
                systemImage: "banknote",
                description: "新建现金、投资、其他资产或负债账户，再按核对日记录余额。归档账户会保留历史，但不再计入净资产。") {
                Button("新建账户") {
                    showingCreate = true
                    formError = ""
                    createError = ""
                }
                .buttonStyle(.workspacePrimary)
                .accessibilityIdentifier("finance.assets.create")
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
            WorkspaceNoticeText(message: "账户读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func hasAnyObservation(currency: String) -> Bool {
        activeAccounts.contains { $0.currency == currency && latest[$0.id] != nil }
    }

    private func sideHasAccounts(currency: String, liability: Bool) -> Bool {
        activeAccounts.contains {
            $0.currency == currency && (($0.kind == .liability) == liability)
        }
    }

    private func sideHasObservation(currency: String, liability: Bool) -> Bool {
        activeAccounts.contains {
            $0.currency == currency && (($0.kind == .liability) == liability)
                && latest[$0.id] != nil
        }
    }

    private func sideTotalText(currency: String, cents: Int64, liability: Bool) -> String {
        guard sideHasAccounts(currency: currency, liability: liability) else {
            return money(0, currency: currency)
        }
        guard sideHasObservation(currency: currency, liability: liability) else {
            return "待核对"
        }
        return money(cents, currency: currency)
    }

    private func money(_ cents: Int64, currency: String) -> String {
        if amountHidden { return "金额已隐藏" }
        return (Decimal(cents) / 100).formatted(
            .currency(code: currency).locale(Locale(identifier: "zh_CN")))
    }

    private func reload(selecting id: String? = nil) async {
        guard let store = model.store else {
            loadState = .failed("资料库尚未打开，无法读取账户")
            return
        }
        if accounts.isEmpty { loadState = .loading }
        do {
            let loadedAccounts = try await store.financeAccounts()
            var changed = Set<String>()
            var loadedLatest: [String: FinanceBalanceObservation] = [:]
            for account in loadedAccounts {
                if let observation = try await store.latestFinanceBalanceObservation(accountID: account.id) {
                    let live = try await store.financeLiveBalance(observation, kind: account.kind)
                    loadedLatest[account.id] = live
                    if live != observation { changed.insert(account.id) }
                }
            }
            guard !Task.isCancelled else { return }
            accounts = loadedAccounts
            latest = loadedLatest
            projected = changed
            if let id {
                selectedAccountID = id
            } else if let selected = selectedAccountID,
                      !loadedAccounts.contains(where: { $0.id == selected }) {
                selectedAccountID = nil
            }
            loadState = .loaded
            if selectedAccountID != nil {
                await loadHistory()
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadState = .failed(error.localizedDescription)
        }
    }

    private func loadHistory() async {
        guard let id = selectedAccountID else {
            history = []
            historyState = .loaded
            return
        }
        guard let store = model.store else {
            historyState = .failed("资料库尚未打开，无法读取核对历史")
            return
        }
        historyState = .loading
        do {
            let loaded = try await store.financeBalanceObservations(accountID: id)
            guard !Task.isCancelled, id == selectedAccountID else { return }
            history = loaded
            historyState = .loaded
        } catch {
            guard !Task.isCancelled, id == selectedAccountID else { return }
            historyState = .failed(error.localizedDescription)
        }
    }

    private func recordCheck(_ account: FinanceAccount) async {
        guard action == .idle, !amountHidden else { return }
        let trimmed = checkAmount.trimmingCharacters(in: .whitespaces)
        guard let cents = FinanceLedger.cents(from: trimmed) else {
            formError = "请输入有效金额（最多两位小数）"
            return
        }
        guard let store = model.store else {
            formError = "资料库尚未打开，无法保存核对"
            return
        }
        formError = ""
        action = .checking
        do {
            try await store.recordFinanceBalanceObservation(
                accountID: account.id,
                day: TimestampFormatting.dayString(checkDay),
                amountCents: cents,
                source: .manual)
            checkAmount = ""
            model.expenseNotice = ""
            await reload(selecting: account.id)
        } catch {
            formError = "保存失败：" + error.localizedDescription
        }
        action = .idle
    }

    private func createAccount() async {
        guard action == .idle else { return }
        let name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        let currency = newCurrency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !name.isEmpty else {
            createError = "请输入账户名称"
            return
        }
        guard currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            createError = "币种应为三位字母代码，如 CNY"
            return
        }
        guard let store = model.store else {
            createError = "资料库尚未打开，无法新建账户"
            return
        }
        createError = ""
        action = .creating
        do {
            let account = try await store.createFinanceAccount(name: name, kind: newKind, currency: currency)
            newName = ""
            newKind = .cash
            newCurrency = "CNY"
            showingCreate = false
            await reload(selecting: account.id)
        } catch {
            createError = "新建失败：" + error.localizedDescription
        }
        action = .idle
    }

    private func archive(_ account: FinanceAccount) async {
        guard action == .idle else { return }
        guard let store = model.store else {
            formError = "资料库尚未打开，无法归档"
            pendingArchive = nil
            return
        }
        action = .archiving
        do {
            try await store.archiveFinanceAccount(id: account.id)
            pendingArchive = nil
            archivedExpanded = true
            await reload(selecting: account.id)
        } catch {
            formError = "归档失败：" + error.localizedDescription
        }
        action = .idle
    }
}

private func financeAccountKindLabel(_ kind: FinanceAccountKind) -> String {
    switch kind {
    case .cash: "现金"
    case .investment: "投资"
    case .otherAsset: "其他资产"
    case .liability: "负债"
    }
}

private func financeAccountKindIcon(_ kind: FinanceAccountKind) -> String {
    switch kind {
    case .cash: "banknote"
    case .investment: "chart.line.uptrend.xyaxis"
    case .otherAsset: "shippingbox"
    case .liability: "creditcard"
    }
}

private func financeBalanceSourceLabel(_ source: FinanceBalanceSource) -> String {
    switch source {
    case .manual: "手动核对"
    case .imported: "导入"
    case .migrated: "迁移"
    }
}

private func financeMagnitude(_ cents: Int64) -> Int64 {
    cents == Int64.min ? Int64.max : Swift.abs(cents)
}
