import SwiftUI
import VoiceOSCore

/// 图 5 的月度收支详情。自包含视图：月度总额、逐笔记录、渠道与配对状态、
/// 必要性与类别全部来自现有 FinanceLedger / FinanceClassification /
/// FinanceImportCorrections 接口，不修改既有财务页。
struct FinanceCashflowDetailView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var model: ControlCenter
    private let month: String
    private let amountHidden: Bool

    @State private var totals: FinanceMonthlyTotals?
    @State private var entries: [CashflowEntry] = []
    @State private var loadState: LoadState = .loading
    @State private var dimension: CashflowDimension = .category
    @State private var selectedBucketKey: String?

    private enum LoadState: Equatable {
        case loading
        case loaded
        case failed(String)
    }

    private enum CashflowDimension: String, CaseIterable, Identifiable {
        case category, necessity

        var id: String { rawValue }

        var title: String {
            switch self {
            case .category: "类别"
            case .necessity: "消费性质"
            }
        }
    }

    private struct CashflowEntry: Identifiable {
        let record: FinanceTransactionRecord
        let necessity: FinanceNecessity
        let excludedFromTotals: Bool

        var id: String { record.transaction.transactionID }
        var transaction: FinanceTransaction { record.transaction }
        var isSpending: Bool {
            record.transaction.kind == .expense || record.transaction.kind == .refund
        }

        func bucketKey(for dimension: CashflowDimension) -> String? {
            guard isSpending else { return nil }
            switch dimension {
            case .category:
                return record.transaction.category
            case .necessity:
                return necessity.rawValue
            }
        }
    }

    private struct CashflowBucket: Identifiable {
        let key: String
        let label: String
        /// 正数，表示该桶的净支出。
        let cents: Int64

        var id: String { key }
    }

    private struct BucketResult {
        let buckets: [CashflowBucket]
        /// 净退款为正的桶，不进环图，单独提示。
        let refundCreditCents: Int64
    }

    init(model: ControlCenter, month: String, amountHidden: Bool) {
        _model = ObservedObject(wrappedValue: model)
        self.month = month
        self.amountHidden = amountHidden
    }

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            switch loadState {
            case .loading:
                loadingRow
            case .failed(let message):
                failure(message)
            case .loaded where entries.isEmpty:
                WorkspaceSettingsRow(title: "本月暂无流水", subtitle: "导入账单或补录后再统计收支。周期计划不会计入实际收支。",
                                     showsDivider: false) { EmptyView() }
            case .loaded:
                topCard
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                        chartCard
                            .frame(minWidth: 330, maxWidth: .infinity, alignment: .topLeading)
                        listCard
                            .frame(minWidth: 340, maxWidth: .infinity, alignment: .topLeading)
                    }
                    .frame(minWidth: 700)
                    VStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
                        chartCard
                        listCard
                    }
                }
                savingsCard
            }
        }
        .task(id: month) { await reload() }
        .onChange(of: dimension) { _, _ in
            selectedBucketKey = nil
        }
    }

    private var monthLabel: String {
        guard let date = TimestampFormatting.monthDate(month) else { return month }
        return WorkspaceDateLabels.yearMonth(date)
    }

    private var balanceCents: Int64? {
        totals.map { $0.incomeCents + $0.expenseCents }
    }

    private var topCard: some View {
        WorkspaceSettingsCard(
            title: monthLabel + "收支",
            subtitle: "支出为净支出（已扣退款）；转账与已配对重复记录不计入收支。") {
            HStack(alignment: .top, spacing: WorkspaceMetrics.groupGap) {
                statColumn(label: "收入",
                           text: totals.map { money($0.incomeCents) } ?? "—",
                           tint: palette.success)
                statColumn(label: "支出",
                           text: totals.map { money(cashflowMagnitude($0.expenseCents)) } ?? "—",
                           tint: palette.text)
                statColumn(label: "结余",
                           text: balanceCents.map { money($0) } ?? "—",
                           tint: (balanceCents ?? 0) < 0 ? palette.danger : palette.text)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset)
            .padding(.vertical, WorkspaceMetrics.rowPadding)
        }
    }

    private func statColumn(label: String, text: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
            Text(text)
                .vosFont(amountHidden ? WorkspaceText.sectionTitle : WorkspaceText.pageTitle,
                         monospacedDigit: true)
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private var bucketResult: BucketResult {
        var sums: [String: Int64] = [:]
        for entry in entries where entry.isSpending && !entry.excludedFromTotals {
            guard let key = entry.bucketKey(for: dimension) else { continue }
            sums[key, default: 0] += entry.transaction.amountCents
        }
        var buckets: [CashflowBucket] = []
        var refundCredit: Int64 = 0
        for (key, net) in sums {
            if net < 0 {
                buckets.append(CashflowBucket(key: key, label: bucketLabel(key),
                                              cents: cashflowMagnitude(net)))
            } else if net > 0 {
                refundCredit += net
            }
        }
        if dimension == .necessity {
            let order = Dictionary(uniqueKeysWithValues: FinanceNecessity.allCases.enumerated().map {
                ($0.element.rawValue, $0.offset)
            })
            buckets.sort {
                let left = order[$0.key] ?? Int.max
                let right = order[$1.key] ?? Int.max
                return left == right ? $0.cents > $1.cents : left < right
            }
        } else {
            buckets.sort {
                $0.cents == $1.cents ? $0.label < $1.label : $0.cents > $1.cents
            }
        }
        return BucketResult(buckets: buckets, refundCreditCents: refundCredit)
    }

    private var ringTotalCents: Int64 {
        guard let totals, totals.expenseCents < 0 else { return 0 }
        return cashflowMagnitude(totals.expenseCents)
    }

    private var chartCard: some View {
        let result = bucketResult
        let total = ringTotalCents
        let sliceTotal = result.buckets.reduce(Int64(0)) { $0 + $1.cents }
        return WorkspaceSettingsCard(
            title: "支出构成",
            subtitle: "点图例筛选交易明细；可切换类别与消费性质。") {
            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                Picker("统计维度", selection: $dimension) {
                    ForEach(CashflowDimension.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(maxWidth: 240)
                .padding(.horizontal, WorkspaceMetrics.rowInset)

                if result.buckets.isEmpty {
                    WorkspaceSettingsRow(title: "本月没有可统计的支出",
                                         subtitle: "导入账单并完成分类后，这里会显示支出构成。",
                                         showsDivider: false) { EmptyView() }
                } else {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .center, spacing: 20) {
                            ringView(result.buckets, total: total)
                                .frame(width: 200, height: 200)
                            legendView(result.buckets, sliceTotal: sliceTotal)
                                .frame(minWidth: 170)
                        }
                        .frame(minWidth: 420)
                        VStack(alignment: .leading, spacing: 16) {
                            ringView(result.buckets, total: total)
                                .frame(width: 200, height: 200)
                                .frame(maxWidth: .infinity)
                            legendView(result.buckets, sliceTotal: sliceTotal)
                        }
                    }
                    .padding(.horizontal, WorkspaceMetrics.rowInset)
                }

                if result.refundCreditCents > 0 {
                    WorkspaceNoticeText(
                        message: "另有退款净额 " + money(result.refundCreditCents)
                            + "，已冲减对应类别支出，不进入环图。",
                        severity: .info)
                        .padding(.horizontal, WorkspaceMetrics.rowInset)
                }
            }
            .padding(.vertical, WorkspaceMetrics.rowGap)
        }
    }

    private func ringView(_ buckets: [CashflowBucket], total: Int64) -> some View {
        let divisor = max(Int64(1), buckets.reduce(Int64(0)) { $0 + $1.cents })
        var spans: [(bucket: CashflowBucket, start: Double, end: Double)] = []
        var cursor: Double = 0
        for bucket in buckets {
            let fraction = Double(bucket.cents) / Double(divisor)
            spans.append((bucket: bucket, start: cursor, end: cursor + fraction))
            cursor += fraction
        }
        let gap = buckets.count > 1 ? 0.004 : 0
        return ZStack {
            Circle()
                .stroke(palette.selection, lineWidth: 24)
            ForEach(Array(spans.indices), id: \.self) { index in
                let span = spans[index]
                let from = min(span.end, span.start + (index > 0 ? gap : 0))
                Circle()
                    .trim(from: from, to: max(from, span.end))
                    .stroke(bucketColor(index: index),
                            style: StrokeStyle(lineWidth: selectedBucketKey == span.bucket.key ? 27 : 23,
                                               lineCap: .butt))
                    .rotationEffect(.degrees(-90))
                    .opacity(selectedBucketKey == nil || selectedBucketKey == span.bucket.key ? 1 : 0.32)
            }
            VStack(spacing: 2) {
                Text("总支出")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                Text(amountHidden ? "金额已隐藏" : money(total))
                    .vosFont(amountHidden ? WorkspaceText.meta.size + 1 : WorkspaceText.sectionTitle.size + 3,
                             weight: .semibold, monospacedDigit: true)
                    .foregroundStyle(palette.text)
                    .lineLimit(1)
                    .minimumScaleFactor(0.65)
            }
            .frame(maxWidth: 148)
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("支出构成环图")
        .accessibilityValue(ringAccessibilityValue(buckets, total: total))
    }

    private func ringAccessibilityValue(_ buckets: [CashflowBucket], total: Int64) -> String {
        if amountHidden { return "金额已隐藏" }
        let parts = buckets.map { $0.label + " " + money($0.cents) }
        return "总支出 " + money(total) + "；" + parts.joined(separator: "，")
    }

    private func legendView(_ buckets: [CashflowBucket], sliceTotal: Int64) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(buckets.enumerated()), id: \.element.id) { index, bucket in
                let selected = selectedBucketKey == bucket.key
                Button {
                    withAnimation(reduceMotion ? nil : WorkspaceMotion.selection) {
                        selectedBucketKey = selected ? nil : bucket.key
                    }
                } label: {
                    HStack(alignment: .center, spacing: 8) {
                        Circle()
                            .fill(bucketColor(index: index))
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(bucket.label)
                            .vosFont(WorkspaceText.body)
                            .foregroundStyle(palette.text)
                            .lineLimit(1)
                        if selected {
                            Image(systemName: "checkmark")
                                .vosFont(WorkspaceText.caption.size, weight: .semibold)
                                .foregroundStyle(palette.accent)
                                .accessibilityHidden(true)
                        }
                        Spacer(minLength: 8)
                        VStack(alignment: .trailing, spacing: 1) {
                            Text(money(bucket.cents))
                                .vosFont(WorkspaceText.body, monospacedDigit: true)
                                .foregroundStyle(palette.secondaryText)
                            if !amountHidden {
                                Text(percentText(bucket.cents, sliceTotal: sliceTotal))
                                    .vosFont(WorkspaceText.caption, monospacedDigit: true)
                                    .foregroundStyle(palette.tertiaryText)
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 7)
                    .frame(minHeight: 38)
                    .background(selected ? palette.selection : .clear,
                                in: RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(legendAccessibilityLabel(bucket, sliceTotal: sliceTotal))
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityHint(selected ? "取消筛选交易明细" : "筛选交易明细")
                .help("筛选「" + bucket.label + "」的交易明细")
            }
        }
    }

    private func legendAccessibilityLabel(_ bucket: CashflowBucket, sliceTotal: Int64) -> String {
        if amountHidden { return bucket.label + "，金额已隐藏" }
        return bucket.label + "，" + money(bucket.cents)
            + "，占比 " + percentText(bucket.cents, sliceTotal: sliceTotal)
    }

    private var visibleEntries: [CashflowEntry] {
        guard let selectedBucketKey else { return entries }
        return entries.filter { $0.bucketKey(for: dimension) == selectedBucketKey }
    }

    private var listSubtitle: String {
        let count = visibleEntries.count
        if selectedBucketKey != nil {
            return "已筛选 · \(count) 笔；点图例可取消"
        }
        return "逐笔记录 · \(count) 笔；退款沿原消费类别"
    }

    private var listCard: some View {
        WorkspaceSettingsCard(title: "交易明细", subtitle: listSubtitle) {
            if let selected = selectedBucketKey {
                HStack(spacing: 10) {
                    Text("筛选：" + bucketLabel(selected))
                        .vosFont(WorkspaceText.meta)
                        .foregroundStyle(palette.secondaryText)
                    Spacer(minLength: 8)
                    Button("清除筛选") { selectedBucketKey = nil }
                        .buttonStyle(.workspaceQuietCompact)
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.vertical, WorkspaceMetrics.rowGap)
            }
            if visibleEntries.isEmpty {
                WorkspaceSettingsRow(
                    title: entries.isEmpty ? "本月还没有交易" : "该筛选下没有交易",
                    subtitle: entries.isEmpty ? "导入账单后，逐笔记录会出现在这里。"
                        : "点图例取消筛选，或切换统计维度。",
                    showsDivider: false) { EmptyView() }
            } else {
                ForEach(Array(visibleEntries.enumerated()), id: \.element.id) { index, entry in
                    if index > 0 {
                        WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset)
                    }
                    transactionRow(entry)
                }
            }
        }
    }

    private func transactionRow(_ entry: CashflowEntry) -> some View {
        let transaction = entry.transaction
        return HStack(alignment: .top, spacing: 10) {
            Text(cashflowDayLabel(transaction.day))
                .vosFont(WorkspaceText.meta, monospacedDigit: true)
                .foregroundStyle(palette.tertiaryText)
                .frame(width: 56, alignment: .leading)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(transaction.category)
                        .vosFont(WorkspaceText.body)
                        .lineLimit(1)
                    transactionKindBadge(transaction.kind)
                }
                WorkspaceFlowLayout(horizontalSpacing: 6, verticalSpacing: 4) {
                    WorkspaceBadge(text: entry.record.channel.map(cashflowChannelLabel) ?? "未记渠道",
                                   tone: .neutral)
                    if let pair = entry.record.pair {
                        pairBadge(pair)
                    }
                    if entry.excludedFromTotals {
                        WorkspaceBadge(text: "不重复计入", tone: .neutral)
                    }
                }
                if let detail = transaction.detail, !detail.isEmpty {
                    Text(detail)
                        .vosFont(WorkspaceText.caption)
                        .foregroundStyle(palette.secondaryText)
                        .lineLimit(1)
                        .help(detail)
                }
            }
            Spacer(minLength: 12)
            Text(entryAmountText(entry))
                .vosFont(WorkspaceText.body, monospacedDigit: true)
                .foregroundStyle(amountTint(entry))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, WorkspaceMetrics.rowInset)
        .padding(.vertical, WorkspaceMetrics.rowPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(rowAccessibilityLabel(entry))
    }

    @ViewBuilder private func transactionKindBadge(_ kind: FinanceTransactionKind) -> some View {
        switch kind {
        case .refund:
            WorkspaceBadge(text: "退款", tone: .accent)
        case .income:
            WorkspaceBadge(text: "收入", tone: .success)
        case .transfer:
            WorkspaceBadge(text: "转账 · 不计收支", tone: .neutral)
        case .expense:
            EmptyView()
        }
    }

    private func pairBadge(_ pair: FinancePairSummary) -> some View {
        let text: String
        let tone: WorkspaceBadge.Tone
        switch pair.status {
        case .suggested:
            text = "配对待确认"
            tone = .warning
        case .confirmed:
            text = "已配对"
            tone = .accent
        case .rejected:
            text = "配对已拒绝"
            tone = .neutral
        }
        return WorkspaceBadge(text: text, tone: tone)
            .help(cashflowPairKindLabel(pair.kind) + " · " + cashflowPairStatusLabel(pair.status))
    }

    private func entryAmountText(_ entry: CashflowEntry) -> String {
        if amountHidden { return "金额已隐藏" }
        let cents = entry.transaction.amountCents
        let body = money(cashflowMagnitude(cents))
        switch entry.transaction.kind {
        case .expense:
            return "-" + body
        case .income, .refund:
            return "+" + body
        case .transfer:
            return (cents < 0 ? "-" : "+") + body
        }
    }

    private func amountTint(_ entry: CashflowEntry) -> Color {
        switch entry.transaction.kind {
        case .income, .refund: return palette.success
        case .transfer: return palette.tertiaryText
        case .expense: return palette.text
        }
    }

    private func rowAccessibilityLabel(_ entry: CashflowEntry) -> String {
        let transaction = entry.transaction
        var parts = [cashflowDayLabel(transaction.day), transaction.category,
                     cashflowKindLabel(transaction.kind), entryAmountText(entry),
                     "渠道 " + (entry.record.channel.map(cashflowChannelLabel) ?? "未记渠道")]
        if let pair = entry.record.pair {
            parts.append("配对 " + cashflowPairStatusLabel(pair.status))
            parts.append(cashflowPairKindLabel(pair.kind))
        }
        if entry.excludedFromTotals { parts.append("不重复计入收支") }
        return parts.joined(separator: "，")
    }

    private var savingsCard: some View {
        WorkspaceSettingsCard(title: "本月储蓄率") {
            WorkspaceSettingsValueRow(label: "储蓄率",
                                      detail: savingsDetail,
                                      value: savingsRateText,
                                      emphasized: true,
                                      showsDivider: false)
        }
    }

    private var savingsDetail: String {
        guard let totals, totals.incomeCents > 0 else { return "本月没有收入记录" }
        return "结余 ÷ 收入"
    }

    private var savingsRateText: String {
        if amountHidden { return "金额已隐藏" }
        guard let totals, totals.incomeCents > 0 else { return "不可计算" }
        let rate = Double(totals.incomeCents + totals.expenseCents) / Double(totals.incomeCents)
        return "\(Int((rate * 100).rounded()))%"
    }

    private func bucketLabel(_ key: String) -> String {
        switch dimension {
        case .category:
            return key
        case .necessity:
            return cashflowNecessityLabel(FinanceNecessity(rawValue: key) ?? .unclassified)
        }
    }

    private func bucketColor(index: Int) -> Color {
        let colors: [Color] = [palette.accent, palette.action, palette.outcome, palette.materialAudio,
                               palette.noteAmber.ink, palette.noteBlue.ink, palette.noteViolet.ink,
                               palette.noteGreen.ink, palette.noteRose.ink, palette.success, palette.warning]
        return colors[index % colors.count]
    }

    private func percentText(_ cents: Int64, sliceTotal: Int64) -> String {
        guard sliceTotal > 0 else { return "0%" }
        return "\(Int((Double(cents) / Double(sliceTotal) * 100).rounded()))%"
    }

    private func money(_ cents: Int64) -> String {
        if amountHidden { return "金额已隐藏" }
        return (Decimal(cents) / 100).formatted(
            .currency(code: "CNY").locale(Locale(identifier: "zh_CN")))
    }

    private var loadingRow: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("正在读取本月收支…")
                .vosFont(WorkspaceText.meta)
                .foregroundStyle(palette.secondaryText)
        }
        .accessibilityElement(children: .combine)
    }

    private func failure(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            WorkspaceNoticeText(message: "账目读取失败：" + message, severity: .danger)
            Button("重试") { Task { await reload() } }
                .buttonStyle(.workspaceSecondaryCompact)
        }
    }

    private func reload() async {
        guard let store = model.store else {
            loadState = .failed("资料库尚未打开，无法读取账目")
            totals = nil
            entries = []
            return
        }
        loadState = .loading
        totals = nil
        entries = []
        selectedBucketKey = nil
        do {
            let loadedTotals = try await store.financeMonthlyTotals(inMonth: month)
            let records = try await store.financeTransactionRecords(inMonth: month)
            let classifications = try await store.financeTransactionClassifications(inMonth: month)
            var classificationByID = Dictionary(
                uniqueKeysWithValues: classifications.map { ($0.transactionID, $0.necessity) })
            for record in records where record.transaction.kind == .refund {
                guard let originalID = record.transaction.originalTransactionID,
                      classificationByID[originalID] == nil else { continue }
                if let original = try? await store.financeTransactionClassification(transactionID: originalID) {
                    classificationByID[originalID] = original.necessity
                }
            }
            let confirmedPairs = try await store.financeTransactionPairs(status: .confirmed)
            let excludedIDs = Set(confirmedPairs.filter { $0.kind == .samePurchase }
                .map(\.secondTransactionID))
            let loadedEntries = records.map { record -> CashflowEntry in
                let necessity: FinanceNecessity
                if record.transaction.kind == .refund,
                   let originalID = record.transaction.originalTransactionID,
                   let originalNecessity = classificationByID[originalID] {
                    necessity = originalNecessity
                } else {
                    necessity = classificationByID[record.transaction.transactionID] ?? .unclassified
                }
                return CashflowEntry(record: record, necessity: necessity,
                                     excludedFromTotals: excludedIDs.contains(
                                        record.transaction.transactionID))
            }
            guard !Task.isCancelled else { return }
            totals = loadedTotals
            entries = loadedEntries
            loadState = .loaded
        } catch {
            guard !Task.isCancelled else { return }
            loadState = .failed(error.localizedDescription)
        }
    }
}

private func cashflowMagnitude(_ cents: Int64) -> Int64 {
    cents == Int64.min ? Int64.max : Swift.abs(cents)
}

private func cashflowDayLabel(_ day: String) -> String {
    guard let date = TimestampFormatting.dayDate(day) else { return day }
    return WorkspaceDateLabels.monthDay(date)
}

private func cashflowChannelLabel(_ channel: FinanceTransactionChannel) -> String {
    switch channel {
    case .alipay: "支付宝"
    case .wechat: "微信"
    case .genericCSV: "通用 CSV"
    case .manual: "手动录入"
    }
}

private func cashflowNecessityLabel(_ necessity: FinanceNecessity) -> String {
    switch necessity {
    case .necessary: "必要"
    case .optional: "非必要"
    case .unclassified: "待分类"
    }
}

private func cashflowKindLabel(_ kind: FinanceTransactionKind) -> String {
    switch kind {
    case .income: "收入"
    case .expense: "支出"
    case .transfer: "转账"
    case .refund: "退款"
    }
}

private func cashflowPairStatusLabel(_ status: FinancePairStatus) -> String {
    switch status {
    case .suggested: "待确认"
    case .confirmed: "已确认"
    case .rejected: "已拒绝"
    }
}

private func cashflowPairKindLabel(_ kind: FinancePairKind) -> String {
    switch kind {
    case .samePurchase: "同笔消费"
    case .ownTransfer: "账户转账"
    }
}