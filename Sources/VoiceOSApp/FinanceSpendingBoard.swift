import SwiftUI
import VoiceOSCore

struct FinanceSpendingBoard: View {
    let store: VoiceOSStore?
    @Binding var month: String
    let refresh: UUID
    let data: FinanceDashboardData
    let review: () -> Void
    @Environment(\.financeAmountsHidden) private var hidden
    @State private var entries: [FinanceSpendingEntry]?
    @State private var failed = false
    @State private var category: String?
    @State private var channel: String?

    private var channels: [String] {
        var names = ["支付宝", "微信"]
        for row in data.holdings where row.account.kind == .cash && row.account.currency == "CNY" {
            let name = row.account.name
            if let end = name.range(of: "银行")?.upperBound { names.append(String(name[..<end])) }
        }
        names += data.statements.map(\.channel)
        var seen = Set<String>()
        return names.filter { seen.insert($0).inserted }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("上一个月")
                Text(month).figure(18)
                Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("下一个月")
                let current = TimestampFormatting.monthString(Date())
                if month != current { Button("本月") { month = current } }
                Spacer()
                Text("人民币").font(.callout).foregroundStyle(.secondary)
            }
            if failed {
                Text("账本读取失败，请在管理中刷新")
            } else if let entries {
                let checked = entries.filter { !$0.pending }
                let pending = entries.count - checked.count
                let filtered = checked.filter { channel == nil || $0.channel == channel }
                totals(filtered, pending: pending)
                if checked.isEmpty { history }
                ChannelTable(names: channels, reports: data.statements.filter { $0.month == month }, hidden: hidden)
                if !checked.isEmpty {
                    detail(checked, filtered: filtered)
                    history
                }
            } else { ProgressView() }
        }
        .task(id: month + refresh.uuidString) {
            entries = nil
            failed = false
            category = nil
            channel = nil
            do {
                let result = try await store?.financeSpendingEntries(month: month)
                guard !Task.isCancelled else { return }
                entries = result
                failed = result == nil
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: hidden) { _, _ in category = nil; channel = nil }
    }

    @ViewBuilder private var history: some View {
        if !data.statements.isEmpty {
            ChannelHistory(reports: data.statements, month: $month, hidden: hidden)
        }
    }

    private func shift(_ offset: Int) {
        if let start = TimestampFormatting.monthDate(month),
           let date = Calendar.current.date(byAdding: .month, value: offset, to: start) {
            month = TimestampFormatting.monthString(date)
        }
    }

    private func totals(_ entries: [FinanceSpendingEntry], pending: Int) -> some View {
        let rows = entries.map(\.transaction)
        let income = rows.filter { $0.kind == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
        let expense = rows.filter { $0.kind == .expense || $0.kind == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("已核对收支", systemImage: "checkmark.seal").font(.headline).foregroundStyle(BoardInk.jade)
                Spacer()
                if pending > 0 {
                    Button("\(pending) 笔待核对，暂未计入", action: review).buttonStyle(.link)
                }
                if !hidden, let channel { Button(channel + " ×") { self.channel = nil; category = nil } }
            }
            if rows.contains(where: { $0.kind != .transfer }) {
                HStack {
                    metric("结余", income + expense, .primary)
                    metric("收入", income, BoardInk.jade)
                    metric("净支出 · 已扣退款", -expense, BoardInk.clay)
                }
                Text("仅汇总已入账且无待核对配对的流水，转账不计收支。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(rows.isEmpty ? "本月逐笔账单待补，暂不能计算实际收支。" : "目前只有转账，未计入实际收支。")
                    .foregroundStyle(.secondary)
            }
        }.boardCard()
    }

    @ViewBuilder private func detail(_ all: [FinanceSpendingEntry], filtered: [FinanceSpendingEntry]) -> some View {
        let rows = filtered.map(\.transaction)
        let sources = Dictionary(uniqueKeysWithValues: all.map { ($0.transaction.transactionID, $0.channel) })
        let spending = rows.filter { $0.kind == .expense || $0.kind == .refund }
        if !hidden {
            HStack {
                Text("逐笔明细").font(.headline)
                Spacer()
                Picker("来源", selection: $channel) {
                    Text("全部来源").tag(String?.none)
                    ForEach(Set(all.map(\.channel)).sorted(), id: \.self) { source in
                        Text(source).tag(Optional(source))
                    }
                }.fixedSize().onChange(of: channel) { _, _ in category = nil }
            }
        }
        if !spending.isEmpty && !hidden {
            let amounts = Dictionary(grouping: spending, by: \.category).mapValues { $0.reduce(Int64(0)) { $0 + $1.amountCents } }
            let maximum = amounts.values.map { abs(Double($0)) }.max() ?? 0
            VStack(spacing: 16) {
                HStack {
                    Text("支出分类").font(.headline)
                    Spacer()
                    Button("全部明细") { category = nil }.buttonStyle(.link).disabled(category == nil)
                }
                ForEach(amounts.keys.sorted { amounts[$0, default: 0] < amounts[$1, default: 0] }, id: \.self) { key in
                    let value = amounts[key] ?? 0
                    Button { category = category == key ? nil : key } label: {
                        HStack(spacing: 14) {
                            Text(key).frame(width: 100, alignment: .leading).lineLimit(1)
                            BoardBar(ratio: abs(Double(value)) / max(1, maximum), tint: value > 0 ? BoardInk.jade : BoardInk.clay)
                            Text(FinanceMoney.signedCurrencyText(cents: value, hidden: hidden)).figure()
                                .frame(width: 120, alignment: .trailing)
                        }.opacity(category == nil || category == key ? 1 : 0.5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.boardCard()
        }
        let visible = category.map { selected in spending.filter { $0.category == selected } } ?? rows
        if !visible.isEmpty {
            LazyVStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(hidden ? "流水" : category ?? "全部流水").font(.headline)
                    Spacer()
                    Text("\(visible.count) 笔  ·  转账不计收支").foregroundStyle(.secondary)
                }
                Divider()
                ForEach(visible.reversed(), id: \.transactionID) { row in
                    HStack {
                        Text(boardDate(row.day)).foregroundStyle(.secondary).frame(width: 68, alignment: .leading)
                        if !hidden { Text(row.detail ?? row.category).lineLimit(1) }
                        Spacer()
                        if !hidden, let source = sources[row.transactionID] {
                            Text(source).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        if row.kind == .transfer { Text("转账") }
                        if row.kind == .refund { Text("退款") }
                        Text(FinanceMoney.signedCurrencyText(cents: row.amountCents, hidden: hidden)).figure()
                    }
                }
            }.boardCard().onChange(of: hidden) { _, _ in category = nil }
        }
    }

    private func metric(_ name: String, _ cents: Int64, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).foregroundStyle(.secondary)
            Text(FinanceMoney.currencyText(cents: cents, currency: "CNY", hidden: hidden)).figure(23).foregroundStyle(tint)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func channelTint(_ name: String) -> Color {
    switch name {
    case "支付宝": return BoardInk.blue
    case "微信": return BoardInk.jade
    case "招商银行": return BoardInk.clay
    default: return .purple
    }
}

private struct ChannelTable: View {
    let names: [String]
    let reports: [FinanceChannelStatement]
    let hidden: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("本月渠道月报").font(.headline)
                Spacer()
                Text("已收录 \(reports.count) / \(names.count)").font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                Text("来源").frame(maxWidth: .infinity, alignment: .leading)
                ForEach(["收入", "支出", "其中转账"], id: \.self) { name in
                    Text(name).frame(maxWidth: .infinity, alignment: .trailing)
                }
            }.font(.caption).foregroundStyle(.secondary)
            Divider()
            ForEach(names, id: \.self) { name in
                let report = reports.first { $0.channel == name }
                HStack {
                    HStack(spacing: 6) {
                        Circle().fill(channelTint(name)).frame(width: 8, height: 8)
                        Text(hidden ? "渠道" : name).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    if let report {
                        cell(report.incomeCents)
                        cell(report.expenseCents)
                        cell(report.transferOutCents)
                    } else {
                        Text("月报待补").font(.callout).foregroundStyle(.secondary)
                    }
                }.help(hidden ? "" : report?.source ?? "尚未收到本月月报")
                if !hidden, let note = report?.note {
                    Text(note).font(.caption).foregroundStyle(.secondary)
                }
            }
            Text("原始月报未跨渠道去重，不相加。转账已含在支出中，横线表示缺少该项。")
                .font(.caption).foregroundStyle(.secondary)
        }.boardCard()
    }

    private func cell(_ value: Int64?) -> some View {
        Text(value.map { FinanceMoney.currencyText(cents: $0, currency: "CNY", hidden: hidden) } ?? "—")
            .figure(14).frame(maxWidth: .infinity, alignment: .trailing)
    }
}

private struct ChannelHistory: View {
    let reports: [FinanceChannelStatement]
    @Binding var month: String
    let hidden: Bool
    @State private var expanded = false
    @State private var income = false

    var body: some View {
        let grouped = Dictionary(grouping: reports, by: \.month)
        let months = grouped.keys.sorted(by: >)
        let maximum = reports.compactMap { income ? $0.incomeCents : $0.expenseCents }.max() ?? 0
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("渠道月报对比").font(.headline)
                Text("未去重").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Picker("月报指标", selection: $income) {
                    Text("支出").tag(false)
                    Text("收入").tag(true)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            ForEach(months.prefix(expanded ? months.count : 3), id: \.self) { key in
                Button { month = key } label: {
                    HStack(spacing: 14) {
                        Text(key).figure(14).foregroundStyle(month == key ? BoardInk.jade : .primary)
                        VStack(spacing: 7) {
                            ForEach(grouped[key] ?? [], id: \.channel) { item in
                                let cents = income ? item.incomeCents : item.expenseCents
                                HStack(spacing: 10) {
                                    Text(hidden ? "渠道" : item.channel).font(.callout)
                                        .frame(width: 72, alignment: .leading).lineLimit(1)
                                    if !hidden, let cents {
                                        BoardBar(ratio: Double(cents) / max(1, Double(maximum)), tint: channelTint(item.channel))
                                    } else { Spacer() }
                                    Text(cents.map { FinanceMoney.currencyText(cents: $0, currency: "CNY", hidden: hidden) } ?? "待补")
                                        .figure(14).frame(width: 106, alignment: .trailing)
                                }
                            }
                        }
                        Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            if months.count > 3 {
                Button(expanded ? "收起" : "查看全部 \(months.count) 个月") { expanded.toggle() }.buttonStyle(.link)
            }
            Text("点击月份查看各渠道数据。月报仅供对照，实际收支以核对后的明细为准。")
                .font(.caption).foregroundStyle(.secondary)
        }.boardCard()
    }
}
