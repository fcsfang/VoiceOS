import SwiftUI
import Charts
import VoiceOSCore

struct SpendingTrend: View {
    let days: [String]
    let entries: [FinanceSpendingEntry]
    let prior: [FinanceSpendingEntry]
    @Binding var day: String?

    private func net(_ rows: [FinanceSpendingEntry]) -> Int64 {
        rows.reduce(0) { sum, entry in
            let t = entry.transaction
            return t.kind == .expense || t.kind == .refund ? sum - t.amountCents : sum
        }
    }

    private var repeatSummary: String? {
        let purchases = entries.map(\.transaction).filter { $0.kind == .expense }
        let names = purchases.compactMap { row -> String? in
            guard let detail = row.detail else { return nil }
            let name = detail.replacingOccurrences(of: #"\s+\d{1,2}:\d{2}$"#, with: "", options: .regularExpression)
            return name.isEmpty ? nil : name
        }
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        guard let top = counts.sorted(by: { $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value }).first,
              top.value > 1 else { return nil }
        return "重复消费  " + top.key + " · " + String(top.value) + " 笔"
    }

    var body: some View {
        let groups = Dictionary(grouping: entries, by: { $0.transaction.day })
        let series = days.map { BalancePoint(day: $0, cents: net(groups[$0] ?? [])) }
        let peak = series.filter { groups[$0.day] != nil }.max { $0.cents < $1.cents }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("每日净消费").font(.headline)
                Spacer()
                Text("有记录 \(groups.count) / \(days.count) 天").font(.caption).foregroundStyle(.secondary)
            }
            Chart(series.filter { groups[$0.day] != nil }) { point in
                BarMark(x: .value("日期", point.day), y: .value("元", Double(point.cents) / 100))
                    .foregroundStyle(point.cents < 0 ? BoardInk.blue : point.day == peak?.day ? BoardInk.clay : BoardInk.jade)
                    .opacity(day == nil || day == point.day ? 1 : 0.25)
                    .cornerRadius(4)
            }
            .chartXScale(domain: days)
            .chartXAxis {
                AxisMarks(values: stride(from: 0, to: days.count, by: max(1, (days.count + 6) / 7)).map { days[$0] }) { value in
                    AxisValueLabel { if let d = value.as(String.self) { Text(String(d.suffix(5))) } }
                }
            }
            .chartXSelection(value: $day)
            .frame(height: 138)
            if let selected = series.first(where: { $0.day == day }) ?? peak {
                let amount = FinanceMoney.currencyText(cents: selected.cents, currency: "CNY", hidden: false)
                Text(boardDate(selected.day) + (groups[selected.day] == nil ? " 暂无记录" : (day == nil && selected.cents > 0 ? " 消费最高  " : " 净消费  ") + amount))
                    .font(.callout.weight(.medium))
            }
            if let largest = entries.map(\.transaction).filter({ $0.kind == .expense }).max(by: { $0.amountCents > $1.amountCents }) {
                Text("最大单笔  " + (largest.detail ?? largest.category) + "  " + FinanceMoney.currencyText(cents: -largest.amountCents, currency: "CNY", hidden: false))
            }
            if let repeatSummary { Text(repeatSummary).lineLimit(2) }
            let previous = Set(prior.map { $0.transaction.day }).count
            if previous > 0 {
                Text("前 \(days.count) 天已记录 " + FinanceMoney.currencyText(cents: net(prior), currency: "CNY", hidden: false) + "（有记录 \(previous) 天） · 仅比较已录入数据")
            } else { Text("前一周期没有可对比的逐笔记录") }
        }.font(.callout).boardCard()
    }
}
