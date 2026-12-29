import SwiftUI
import VoiceOSCore

struct ForecastPreview: View {
    let data: FinanceDashboardData
    let open: () -> Void
    @Environment(\.financeAmountsHidden) var hidden

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BoardHeading(title: "发薪前预计最低余额", link: "管理账户", action: open)
            if let low = data.payday {
                Text(FinanceMoney.currencyText(cents: low.balance, currency: "CNY", hidden: hidden))
                    .figure(28).foregroundStyle(low.balance < 0 && !hidden ? BoardInk.clay : .primary)
                Text("\(boardDate(low.day)) 最低   ·   \(boardDate(low.salary)) 预计发薪")
                    .font(.callout).foregroundStyle(.secondary)
                BalanceCurve(points: data.curve.filter { $0.day <= low.salary }, highlight: low.day)
                    .padding(.top, 6)
            } else {
                ContentUnavailableView(data.balanceIssue ?? "暂无发薪计划", systemImage: "calendar.badge.clock")
            }
            Text("仅含已记流水与计划，未计额外消费").font(.caption).foregroundStyle(.secondary)
        }.frame(height: 224, alignment: .top).boardCard()
    }
}

struct RepaymentPreview: View {
    let data: FinanceDashboardData
    let open: () -> Void
    @Environment(\.financeAmountsHidden) var hidden

    var body: some View {
        let rows = data.upcoming.filter(data.isRepayment).prefix(3)
        VStack(alignment: .leading, spacing: 0) {
            BoardHeading(title: "近期还款", link: "全部", action: open)
            if rows.isEmpty {
                ContentUnavailableView(data.balanceIssue ?? "预测期内暂无还款计划", systemImage: "calendar")
            } else {
                ForEach(rows) { row in
                    Spacer(minLength: 6)
                    ScheduledRow(row: row, repayment: true)
                }
                Spacer(minLength: 6)
                Divider().padding(.bottom, 10)
                HStack {
                    Text("以上 \(rows.count) 笔合计").font(.callout).foregroundStyle(.secondary)
                    Spacer()
                    Text(FinanceMoney.currencyText(cents: rows.reduce(0) { $0 + $1.amountCents },
                                                   currency: "CNY", hidden: hidden)).figure(16)
                }
            }
        }.frame(height: 224, alignment: .top).boardCard()
    }
}

private struct ScheduledRow: View {
    let row: FinanceCashFlowEntry
    var repayment = false
    @Environment(\.financeAmountsHidden) var hidden
    private var title: String {
        if hidden { return repayment ? "还款" : "计划款项" }
        return row.name.replacingOccurrences(of: #"[\s·]+(\d{4}-)?\d{1,2}-\d{1,2}$"#, with: "", options: .regularExpression)
    }
    private var color: Color {
        if title.contains("京东") { return .red }
        if title.contains("美团") { return Color(red: 1, green: 0.76, blue: 0.09) }
        if title.contains("抖音") { return Color(white: 0.14) }
        return row.direction == .income ? BoardInk.jade : BoardInk.blue
    }
    var body: some View {
        HStack(spacing: 11) {
            Text(String(title.prefix(1))).vosFont(WorkspaceText.rowTitle.size, weight: .bold)
                .frame(width: 34, height: 34).foregroundStyle(title.contains("美团") ? Color.black : .white)
                .background(color, in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).vosFont(13, weight: .medium).lineLimit(1).help(title)
                Text(boardDate(row.day) + (row.status == .estimated ? " · 预估" : ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            let cents = row.direction == .income ? row.amountCents : -row.amountCents
            Text(repayment ? FinanceMoney.currencyText(cents: row.amountCents, currency: "CNY", hidden: hidden)
                 : FinanceMoney.signedCurrencyText(cents: cents, hidden: hidden)).figure()
                .foregroundStyle(row.direction == .income ? BoardInk.jade : .primary)
        }
    }
}

struct FinanceScheduleBoard: View {
    let data: FinanceDashboardData
    let manage: () -> Void
    @State private var limit = 30
    @Environment(\.financeAmountsHidden) var hidden

    var body: some View {
        let days = Array(data.days.filter { $0.day > data.today }.prefix(limit))
        let end = days.last?.day ?? data.today
        let points = data.curve.filter { $0.day <= end }
        let rows = data.upcoming.filter { $0.day <= end }
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("预计日终现金").font(.headline)
                Spacer()
                Picker("范围", selection: $limit) {
                    Text("30 天").tag(30)
                    Text("60 天").tag(60)
                    Text("完整预测").tag(92)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if let issue = data.balanceIssue {
                Text(issue)
                Button("核对现金账户", action: manage)
            } else if let low = points.min(by: { $0.cents < $1.cents }) {
                HStack(alignment: .firstTextBaseline) {
                    Text(FinanceMoney.currencyText(cents: low.cents, currency: "CNY", hidden: hidden)).figure(28)
                    Text("\(boardDate(low.day)) 最低").foregroundStyle(.secondary)
                }
                BalanceCurve(points: points, highlight: low.day).frame(height: 155)
            }
            Text("人民币 · 仅含已录流水与计划，未排期的欠款和额外消费未计入。")
                .font(.callout).foregroundStyle(.secondary)
        }.boardCard()
        if rows.isEmpty {
            Text(data.balanceIssue ?? "这段时间暂无待收付计划").foregroundStyle(.secondary).boardCard()
        }
        let months = Dictionary(grouping: rows) { String($0.day.prefix(7)) }
        ForEach(months.keys.sorted(), id: \.self) { month in
            let entries = months[month] ?? []
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text(month).figure(17)
                    Spacer()
                    let due = entries.filter(data.isRepayment).reduce(Int64(0)) { $0 + $1.amountCents }
                    Text("期内待还  " + FinanceMoney.currencyText(cents: due, currency: "CNY", hidden: hidden))
                        .foregroundStyle(.secondary)
                }
                Divider()
                ForEach(entries) { row in
                    DisclosureGroup {
                        HStack {
                            Text(row.direction == .income ? "计划收入" : data.isRepayment(row) ? "还款" : "计划支出")
                            Spacer()
                            if let point = points.first(where: { $0.day == row.day }) {
                                Text("当日预计结余  " + FinanceMoney.currencyText(cents: point.cents, currency: "CNY", hidden: hidden))
                            }
                        }.foregroundStyle(.secondary).padding(.vertical, 5)
                    } label: { ScheduledRow(row: row) }
                }
            }.boardCard()
        }
    }
}

struct BalanceCurve: View {
    let points: [BalancePoint]
    let highlight: String
    var currency = "CNY"
    var historical = false
    @Environment(\.financeAmountsHidden) var hidden
    @State private var hover: CGFloat?

    var body: some View {
        if hidden || points.count < 2 {
            Text(hidden ? FinanceMoney.hiddenText : "缺少余额记录").foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            GeometryReader { proxy in
                let width = max(1, proxy.size.width - 14)
                let index = hover.map { Int((($0 - 7) / width * CGFloat(points.count - 1)).rounded()) }
                let selected = min(points.count - 1, max(0, index ?? points.firstIndex { $0.day == highlight } ?? 0))
                let point = points[selected]
                VStack(spacing: 4) {
                    graph(selected: selected)
                    HStack {
                        Text(historical ? points[0].day : boardDate(points[0].day))
                        Spacer()
                        Text(historical ? points[points.count - 1].day : boardDate(points[points.count - 1].day))
                    }.font(.caption).foregroundStyle(.secondary)
                }
                .overlay(alignment: .top) {
                    if hover != nil {
                        Text((historical ? point.day : boardDate(point.day)) + "  " + FinanceMoney.currencyText(cents: point.cents, currency: currency, hidden: hidden))
                            .font(.caption.bold()).padding(6).background(.regularMaterial, in: Capsule())
                    }
                }
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    if case .active(let location) = phase { hover = location.x } else { hover = nil }
                }
            }
        }
    }

    private func graph(selected: Int) -> some View {
        Canvas { context, size in
            let amounts = points.map { Double($0.cents) }
            let low = amounts.min() ?? 0
            let high = amounts.max() ?? 0
            let height = max(1, size.height - 22)
            let step = (size.width - 14) / CGFloat(amounts.count - 1)
            let positions = amounts.enumerated().map { i, value in
                CGPoint(x: 7 + CGFloat(i) * step, y: 10 + height * (high == low ? 0.5 : (high - value) / (high - low)))
            }
            for level in [0.0, 0.5, 1.0] {
                let y = 10 + height * level
                var guide = Path()
                guide.move(to: CGPoint(x: 0, y: y))
                guide.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(guide, with: .color(.secondary.opacity(0.25)), style: StrokeStyle(lineWidth: 0.8, dash: [3, 4]))
            }
            var line = Path()
            line.move(to: positions[0])
            for i in 1..<positions.count {
                if !historical { line.addLine(to: CGPoint(x: positions[i].x, y: positions[i-1].y)) }
                line.addLine(to: positions[i])
            }
            var fill = line
            fill.addLine(to: CGPoint(x: size.width - 7, y: size.height))
            fill.addLine(to: CGPoint(x: 7, y: size.height))
            fill.closeSubpath()
            let tint = BoardInk.jade
            context.fill(fill, with: .linearGradient(Gradient(colors: [tint.opacity(0.32), tint.opacity(0.02)]),
                                                     startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            context.stroke(line, with: .color(tint), style: StrokeStyle(lineWidth: 2.3, lineJoin: .round))
            for (i, p) in positions.enumerated() where i == 0 || i == selected || amounts[i] != amounts[i-1] {
                let radius: CGFloat = i == selected ? 5 : 3
                let dot = Path(ellipseIn: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
                context.fill(dot, with: .color(i == selected ? BoardInk.clay : tint))
                context.stroke(dot, with: .color(BoardInk.paper), lineWidth: 1.5)
            }
        }
    }
}
