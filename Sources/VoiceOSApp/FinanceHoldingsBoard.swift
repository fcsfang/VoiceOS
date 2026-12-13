import SwiftUI
import VoiceOSCore

struct FinanceHoldingsBoard: View {
    typealias Holding = FinanceDashboardData.Holding
    let data: FinanceDashboardData
    let compact: Bool
    let manage: () -> Void
    @Environment(\.financeAmountsHidden) private var hidden
    @State private var showZeros = false

    var body: some View {
        if data.groups.isEmpty {
            ContentUnavailableView("还没有账户", systemImage: "wallet.bifold")
        }
        ForEach(data.groups, id: \.currency) { group in
            let rows = data.holdings.filter { $0.account.currency == group.currency }
            WealthBanner(data: data, currency: group.currency)
            let trend = data.history(currency: group.currency)
            if !hidden, trend.count > 1, let last = trend.last, let first = trend.first {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("净资产变化").font(.headline)
                        Spacer()
                        Text(FinanceMoney.signedCurrencyText(cents: last.cents - first.cents, currency: group.currency, hidden: hidden)).figure()
                    }
                    BalanceCurve(points: trend, highlight: last.day, currency: group.currency, historical: true)
                        .frame(height: 110)
                    Text("按核对次序排列，各账户沿用当时最近一次核对值。").font(.caption).foregroundStyle(.secondary)
                }.boardCard()
            }
            let assets = rows.filter { $0.account.kind != .liability }
            let debts = rows.filter { $0.account.kind == .liability }
            let layout = compact ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            layout {
                column("资产", rows: assets, total: group.assetCents, currency: group.currency)
                column("负债", rows: debts, total: group.liabilityCents, currency: group.currency)
            }
        }
        HStack {
            if data.holdings.contains(where: { $0.cents == 0 }) {
                Toggle("显示零余额账户", isOn: $showZeros)
            }
            Spacer()
            Button("管理账户", action: manage)
        }
        let allocation = data.reservations
        if allocation.cashCents != nil {
            DisclosureGroup("人民币现金预留") {
                VStack(spacing: 10) {
                    amount("现金", allocation.cashCents)
                    amount("待付账单", allocation.billCents)
                    amount("必要生活费", allocation.livingCostCents)
                    amount("应急储备", allocation.emergencyFundCents)
                    Divider()
                    amount("扣除预留后", allocation.allocatableCents)
                }.padding(.top, 12)
            }.boardCard()
        }
    }

    private func amount(_ label: String, _ value: Int64?) -> some View {
        HStack {
            Text(label)
            Spacer()
            Text(value.map { FinanceMoney.currencyText(cents: $0, currency: "CNY", hidden: hidden) } ?? "待核对").figure()
        }
    }

    private func kind(_ kind: FinanceAccountKind) -> String {
        switch kind {
        case .cash: return "现金"
        case .investment: return "投资"
        case .otherAsset: return "其他资产"
        case .liability: return "负债"
        }
    }

    private func column(_ title: String, rows: [Holding], total: Int64, currency: String) -> some View {
        let visible = rows.filter { showZeros || $0.cents != 0 }.sorted { ($0.cents ?? 0) > ($1.cents ?? 0) }
        let sum = rows.compactMap(\.cents).reduce(0.0) { $0 + abs(Double($1)) }
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Text(rows.contains { $0.cents == nil } ? "待核对" :
                        FinanceMoney.currencyText(cents: total, currency: currency, hidden: hidden)).figure(19)
            }
            Divider()
            if visible.isEmpty { Text(rows.isEmpty ? "暂无账户" : "仅有零余额账户").foregroundStyle(.secondary) }
            ForEach(visible) { row in
                DisclosureGroup {
                    ForEach(row.history.reversed()) { observation in
                        HStack {
                            Text(observation.day)
                            Spacer()
                            Text(FinanceMoney.currencyText(cents: observation.amountCents, currency: currency, hidden: hidden))
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    if row.history.isEmpty { Text("尚未核对").foregroundStyle(.secondary) }
                } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(hidden ? "账户" : row.account.name).lineLimit(1).help(hidden ? "账户" : row.account.name)
                            Spacer(minLength: 2)
                            Text(row.cents.map { FinanceMoney.currencyText(cents: $0, currency: currency, hidden: hidden) } ?? "待核对").figure()
                        }
                        if let cents = row.cents, !hidden && sum > 0 {
                            let tint = row.account.kind == .liability ? BoardInk.clay : row.account.kind == .cash ? BoardInk.jade : BoardInk.blue
                            BoardBar(ratio: abs(Double(cents)) / sum, tint: tint)
                        }
                        if let last = row.history.last {
                            Text(kind(row.account.kind) + "  ·  " + last.day + (row.derived ? " 核对后有流水" : " 核对")).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }.boardCard()
    }
}

struct BoardBar: View {
    let ratio: Double
    let tint: Color
    var body: some View {
        GeometryReader { proxy in
            Capsule().fill(tint.opacity(0.1))
                .overlay(alignment: .leading) {
                    Capsule().fill(tint).frame(width: proxy.size.width * min(1, max(0, ratio)))
                }
        }.frame(height: 6)
    }
}
