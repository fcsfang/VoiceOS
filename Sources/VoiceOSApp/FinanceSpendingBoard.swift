import SwiftUI
import VoiceOSCore

struct FinanceSpendingBoard: View {
    let store: VoiceOSStore?
    @Binding var month: String
    let refresh: UUID
    @Environment(\.financeAmountsHidden) private var hidden
    @State private var rows: [FinanceTransaction]?
    @State private var failed = false
    @State private var category: String?

    var body: some View {
        HStack {
            Button { shift(-1) } label: { Image(systemName: "chevron.left") }.accessibilityLabel("上一个月")
            Text(month).figure(18)
            Button { shift(1) } label: { Image(systemName: "chevron.right") }.accessibilityLabel("下一个月")
            Spacer()
            let current = TimestampFormatting.monthString(Date())
            if month != current { Button("本月") { month = current } }
        }
        .task(id: month + refresh.uuidString) {
            rows = nil
            failed = false
            category = nil
            do {
                let newRows = try await store?.financeCountedTransactions(inMonth: month)
                guard !Task.isCancelled else { return }
                rows = newRows
                failed = newRows == nil
            } catch { if !Task.isCancelled { failed = true } }
        }
        if failed {
            Text("账本读取失败，请在管理中刷新")
        } else if let rows {
            if rows.isEmpty {
                ContentUnavailableView("这个月还没有流水", systemImage: "chart.bar.xaxis",
                                       description: Text("整理账单后，这里会显示收支、分类和每笔明细。"))
                    .frame(minHeight: 300).boardCard()
            } else {
                summary(rows)
            }
        } else { ProgressView() }
    }

    private func shift(_ offset: Int) {
        if let start = TimestampFormatting.monthDate(month),
           let date = Calendar.current.date(byAdding: .month, value: offset, to: start) {
            month = TimestampFormatting.monthString(date)
        }
    }

    @ViewBuilder private func summary(_ rows: [FinanceTransaction]) -> some View {
        let income = rows.filter { $0.kind == .income }.reduce(Int64(0)) { $0 + $1.amountCents }
        let spending = rows.filter { $0.kind == .expense || $0.kind == .refund }
        let expense = spending.reduce(Int64(0)) { $0 + $1.amountCents }
        HStack {
            metric("本月结余", income + expense, .primary)
            metric("收入", income, BoardInk.jade)
            metric("支出 · 含退款", expense, BoardInk.clay)
        }.boardCard()
        if !spending.isEmpty && !hidden {
            let amounts = Dictionary(grouping: spending, by: \.category).mapValues { $0.reduce(Int64(0)) { $0 + $1.amountCents } }
            let maximum = amounts.values.map { abs(Double($0)) }.max() ?? 0
            VStack(spacing: 16) {
                HStack {
                    Text("支出分类").font(.headline)
                    Spacer()
                    Button("全部明细") { category = nil }.buttonStyle(.link).disabled(category == nil)
                }
                ForEach(amounts.keys.sorted { amounts[$0]! < amounts[$1]! }, id: \.self) { key in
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
                    if row.kind == .transfer { Text("转账") }
                    if row.kind == .refund { Text("退款") }
                    Text(FinanceMoney.signedCurrencyText(cents: row.amountCents, hidden: hidden)).figure()
                }
            }
        }.boardCard().onChange(of: hidden) { _, _ in category = nil }
    }

    private func metric(_ name: String, _ cents: Int64, _ tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name).foregroundStyle(.secondary)
            Text(FinanceMoney.currencyText(cents: cents, currency: "CNY", hidden: hidden)).figure(23).foregroundStyle(tint)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
