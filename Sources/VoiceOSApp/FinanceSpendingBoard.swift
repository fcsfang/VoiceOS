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

    private enum Period: String, CaseIterable {
        case week = "近7天", thirty = "近30天", current = "本月", previous = "上月", custom = "自定义"
    }
    @State private var period = Period.week
    @State private var start = Calendar.current.date(byAdding: .day, value: -6, to: Date()) ?? Date()
    @State private var end = Date()
    @State private var prior: [FinanceSpendingEntry] = []
    @State private var day: String?

    private var dates: [String] {
        let calendar = Calendar(identifier: .gregorian)
        let today = TimestampFormatting.dayDate(data.today) ?? Date()
        let first = calendar.dateInterval(of: .month, for: today)?.start ?? today
        func shift(_ date: Date, _ n: Int) -> Date {
            calendar.date(byAdding: .day, value: n, to: date) ?? date
        }
        let bounds: (Date, Date)
        switch period {
        case .week: bounds = (shift(today, -6), today)
        case .thirty: bounds = (shift(today, -29), today)
        case .current: bounds = (first, today)
        case .previous: bounds = (calendar.date(byAdding: .month, value: -1, to: first) ?? first, shift(first, -1))
        case .custom: bounds = (start, end)
        }
        let from = calendar.startOfDay(for: bounds.0)
        let count = calendar.dateComponents([.day], from: from, to: calendar.startOfDay(for: bounds.1)).day ?? 0
        return (0...max(0,count)).map { TimestampFormatting.dayString(shift(from, $0)) }
    }

    var body: some View {
        let days = dates
        VStack(alignment: .leading, spacing: 14) {
            Picker("统计区间", selection: $period) {
                ForEach(Period.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if period == .custom {
                HStack {
                    DatePicker("从", selection: $start, in: ...end, displayedComponents: .date)
                    DatePicker("至", selection: $end, in: start...Date(), displayedComponents: .date)
                }.fixedSize()
            }
            if failed {
                Text("账本读取失败，请在管理中刷新")
            } else if let entries {
                let checked = entries.filter { !$0.pending }
                let filtered = checked.filter { channel == nil || $0.channel == channel }
                totals(filtered, pending: entries.count - checked.count)
                if !hidden && !filtered.isEmpty {
                    SpendingTrend(days: days, entries: filtered, prior: prior.filter { channel == nil || $0.channel == channel }, day: $day)
                }
                if !checked.isEmpty { detail(checked, filtered: filtered) }
                DisclosureGroup("渠道月报 · 未去重，单独按月查看") {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                        Text(month)
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }
                    }
                    ChannelTable(names: channels, reports: data.statements.filter { $0.month == month }, hidden: hidden)
                    history
                }.padding(10)
            } else { ProgressView() }
        }
        .task(id: days[0] + (days.last ?? "") + refresh.uuidString) {
            entries = nil
            failed = false
            category = nil
            channel = nil
            day = nil
            guard let store, let first = TimestampFormatting.dayDate(days[0]),
                  let before = Calendar.current.date(byAdding: .day, value: -days.count, to: first),
                  let last = days.last else { failed = true; return }
            let lower = TimestampFormatting.dayString(before)
            var cursor = Calendar(identifier: .gregorian).dateInterval(of: .month, for: before)?.start ?? before
            var result: [FinanceSpendingEntry] = []
            do {
                while TimestampFormatting.dayString(cursor) <= last {
                    try Task.checkCancellation()
                    result += try await store.financeSpendingEntries(month: TimestampFormatting.monthString(cursor))
                    guard let next = Calendar(identifier: .gregorian).date(byAdding: .month, value: 1, to: cursor) else { break }
                    cursor = next
                }
                try Task.checkCancellation()
                prior = result.filter { !$0.pending && $0.transaction.day >= lower && $0.transaction.day < days[0] }
                entries = result.filter { $0.transaction.day >= days[0] && $0.transaction.day <= last }
            } catch { if !Task.isCancelled { failed = true } }
        }
        .onChange(of: hidden) { _, _ in category = nil; channel = nil; day = nil }
        .onChange(of: channel) { _, _ in day = nil }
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
        let coverage = Set(rows.map(\.day)).count
        let income = rows.filter { $0.kind == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
        let expense = rows.filter { $0.kind == .expense || $0.kind == .refund }.reduce(Int64(0)) { $0 + $1.amountCents }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label(dates[0] + " — " + (dates.last ?? "") + " · 已记录", systemImage: "checkmark.seal").font(.headline).foregroundStyle(BoardInk.jade)
                Spacer()
                if !hidden && coverage < dates.count {
                    Text("仅有 \(coverage) 天记录").font(.caption).foregroundStyle(BoardInk.clay)
                }
                if pending > 0 {
                    Button("\(pending) 笔待核对，暂未计入", action: review).buttonStyle(.link)
                }
                if !hidden, let channel { Button(channel + " ×") { self.channel = nil; category = nil } }
            }
            if rows.contains(where: { $0.kind != .transfer }) {
                HStack {
                    metric("净消费", -expense, .primary)
                    if coverage == dates.count {
                        metric("日均消费", Int64((-Double(expense) / Double(dates.count)).rounded()), BoardInk.blue)
                    } else {
                        metric("结余 · 已记录", income + expense, BoardInk.blue)
                    }
                    metric("收入", income, BoardInk.jade)
                    Text(hidden ? "—" : "\(rows.filter { $0.kind == .expense }.count) 笔消费").figure(16)
                }
                Text("净消费已扣退款，转账和还款不计入。仅统计已核对记录，未导入日期可能缺失。").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(rows.isEmpty ? "区间内逐笔账单待补，暂不能计算实际收支。" : "目前只有转账，未计入实际收支。")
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
                Text("消费构成").font(.headline)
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
            let maximum = amounts.values.reduce(0.0) { $0 + max(0, -Double($1)) }
            VStack(spacing: 16) {
                HStack {
                    Text("分类占比 · 按正净支出").font(.headline)
                    Spacer()
                    Button("全部明细") { category = nil }.buttonStyle(.link).disabled(category == nil)
                }
                ForEach(amounts.keys.sorted { amounts[$0, default: 0] < amounts[$1, default: 0] }, id: \.self) { key in
                    let value = amounts[key] ?? 0
                    Button { category = category == key ? nil : key } label: {
                        HStack(spacing: 14) {
                            Text(key).frame(width: 100, alignment: .leading).lineLimit(1)
                            Text(value < 0 ? String(format: "%.1f%%", -Double(value) * 100 / max(1, maximum)) : "净退").font(.caption).frame(width: 52)
                            BoardBar(ratio: max(0, -Double(value)) / max(1, maximum), tint: value > 0 ? BoardInk.jade : BoardInk.clay)
                            Text(FinanceMoney.signedCurrencyText(cents: value, hidden: hidden)).figure()
                                .frame(width: 120, alignment: .trailing)
                        }.opacity(category == nil || category == key ? 1 : 0.5).contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
            }.boardCard()
        }
        let visible = rows.filter { row in
            (day == nil || day == row.day) && (category == nil || (row.category == category && (row.kind == .expense || row.kind == .refund)))
        }
        let sections = Dictionary(grouping: visible, by: \.day)
        LazyVStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(category ?? "全部流水").font(.headline)
                if let day { Button(boardDate(day) + " ×") { self.day = nil } }
                Spacer()
                Text("\(visible.count) 笔").foregroundStyle(.secondary)
            }
            ForEach(sections.keys.sorted(by: >), id: \.self) { date in
                let items = sections[date] ?? []
                let net = items.filter { $0.kind == .expense || $0.kind == .refund }.reduce(Int64(0)) { $0 - $1.amountCents }
                HStack {
                    Text(date)
                    Spacer()
                    Text("净支出 " + FinanceMoney.currencyText(cents: net, currency: "CNY", hidden: hidden))
                }.font(.callout.weight(.medium)).foregroundStyle(.secondary).padding(.top, 8)
                Divider()
                ForEach(items.reversed(), id: \.transactionID) { row in
                    HStack {
                        if !hidden {
                            Text(row.detail ?? row.category).lineLimit(1).help(row.detail ?? row.category)
                            Spacer()
                            Text(row.category + " · " + (sources[row.transactionID] ?? "")).font(.caption).foregroundStyle(.secondary)
                        }
                        if row.kind == .transfer { Text("不计收支") }
                        if row.kind == .refund { Text("退款") }
                        Text(FinanceMoney.signedCurrencyText(cents: row.amountCents, hidden: hidden)).figure()
                            .foregroundStyle(!hidden && row.amountCents > 0 ? BoardInk.jade : Color.primary)
                    }
                }
            }
        }.boardCard()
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
