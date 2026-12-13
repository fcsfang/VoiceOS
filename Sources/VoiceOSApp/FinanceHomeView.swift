import SwiftUI
import VoiceOSCore

enum BoardInk {
    static func tone(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat(hex >> 8 & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
    static let canvas = tone(0xF4F6F5, 0x131918)
    static let paper = tone(0xFFFFFF, 0x1E2726)
    static let jade = tone(0x007F69, 0x65DABF)
    static let blue = tone(0x486DB5, 0xA0BBFF)
    static let clay = tone(0xBC612F, 0xFFB488)
    static let mint = Color(red: 0.57, green: 0.94, blue: 0.79)
}

extension View {
    func boardCard() -> some View {
        padding(WorkspaceMetrics.cardPadding).frame(maxWidth: .infinity, alignment: .topLeading)
            .background(BoardInk.paper, in: RoundedRectangle(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.055)))
    }
    func figure(_ size: CGFloat = 15) -> some View {
        vosFont(size / AppTextSize.standard.scale, weight: .semibold, design: .rounded, monospacedDigit: true)
            .lineLimit(1).minimumScaleFactor(0.6)
    }
}

func boardDate(_ day: String) -> String {
    TimestampFormatting.dayDate(day).map(WorkspaceDateLabels.monthDay) ?? day
}

struct FinanceHomeView: View {
    @ObservedObject var model: ControlCenter
    @Binding var tab: FinanceTab
    @Binding var month: String
    let refreshToken: UUID
    let compact: Bool
    let manage: (FinanceManagement) -> Void
    @State private var data: FinanceDashboardData?
    @State private var error = ""
    @Environment(\.financeAmountsHidden) var hidden

    var body: some View {
        Group {
            if !error.isEmpty {
                Text(error)
                Button("重试") { Task { await load() } }
            } else if let data {
                switch tab {
                case .overview: overview(data)
                case .ledger: FinanceSpendingBoard(store: model.store, month: $month, refresh: refreshToken, data: data) { manage(.ledger) }
                case .assets: FinanceHoldingsBoard(data: data, compact: compact) { manage(.assets) }
                case .planning: FinanceScheduleBoard(data: data) { manage(.assets) }
                }
            } else { ProgressView().frame(maxWidth: .infinity, minHeight: 200) }
        }.task(id: refreshToken) { await load() }
    }

    private func load() async {
        guard let store = model.store else { error = "资料库尚未打开"; return }
        do {
            let result = try await store.financeDashboard()
            guard !Task.isCancelled else { return }
            data = result
            error = ""
        } catch {
            if !Task.isCancelled { self.error = "账本读取失败，请重试" }
        }
    }

    private func overview(_ data: FinanceDashboardData) -> some View {
        FinanceOverview(data: data, compact: compact, tab: $tab, month: $month) { id in
            Task { await model.undoExpense(id) }
        }
    }
}

struct FinanceOverview: View {
    let data: FinanceDashboardData
    let compact: Bool
    @Binding var tab: FinanceTab
    @Binding var month: String
    let undo: (String) -> Void
    @Environment(\.financeAmountsHidden) private var hidden

    var body: some View {
        VStack(spacing: 14) {
            Button { tab = .assets } label: {
                WealthBanner(data: data, currency: data.primary, linked: true)
            }.buttonStyle(.plain)
            let layout = compact ? AnyLayout(VStackLayout(spacing: 14)) : AnyLayout(HStackLayout(alignment: .top, spacing: 14))
            layout {
                ForecastPreview(data: data) { tab = .planning }
                RepaymentPreview(data: data) { tab = .planning }
                    .frame(maxWidth: compact ? .infinity : 376)
            }
            VStack(alignment: .leading, spacing: 14) {
                BoardHeading(title: data.recent.isEmpty ? "收支记录" : "最近流水", link: "查看收支") {
                    month = TimestampFormatting.monthString(Date())
                    tab = .ledger
                }
                if data.recent.isEmpty {
                    let months = Set(data.statements.map(\.month)).count
                    Label(months > 0 ? "已收录 \(months) 个月的渠道月报，逐笔账单待补" : "逐笔账单待补，余额与计划单独展示",
                          systemImage: "chart.bar.xaxis").foregroundStyle(.secondary)
                }
                ForEach(data.recent) { row in
                    HStack {
                        Text(boardDate(row.day)).foregroundStyle(.secondary).frame(width: 70, alignment: .leading)
                        Text(hidden ? "交易" : row.title).lineLimit(1)
                        Spacer()
                        if !hidden, let account = row.account { Text(account).foregroundStyle(.secondary) }
                        Text(FinanceMoney.signedCurrencyText(cents: row.cents, hidden: hidden)).figure()
                        if row.canUndo && !hidden {
                            Button("撤销") { undo(row.id) }.buttonStyle(.link)
                        }
                    }
                }
            }.boardCard()
        }
    }
}

struct BoardHeading: View {
    let title: String
    var link = ""
    var action: () -> Void
    var body: some View {
        HStack {
            Text(title).vosFont(WorkspaceText.rowTitle)
            Spacer()
            Button(action: action) {
                HStack(spacing: 4) {
                    if !link.isEmpty { Text(link).font(.callout) }
                    Image(systemName: "chevron.right").vosFont(WorkspaceText.caption.size, weight: .semibold)
                }.foregroundStyle(.secondary)
            }.buttonStyle(.plain).accessibilityLabel(link.isEmpty ? "查看\(title)" : link)
        }
    }
}

struct WealthBanner: View {
    let data: FinanceDashboardData
    let currency: String
    var linked = false
    @Environment(\.financeAmountsHidden) private var hidden

    var body: some View {
        let rows = data.holdings.filter { $0.account.currency == currency }
        let group = data.groups.first { $0.currency == currency }
        let complete = group?.missingAccountCount == 0
        let cash = rows.filter { $0.account.kind == .cash }
        let rest = rows.filter { [.investment, .otherAsset].contains($0.account.kind) }
        let debt = rows.filter { $0.account.kind == .liability }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("净资产").vosFont(WorkspaceText.rowTitle)
                Text(currency).font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.white.opacity(0.13), in: Capsule())
                Spacer()
                if linked && data.groups.count > 1 { Text("另有其他币种").font(.callout) }
                if linked { Image(systemName: "arrow.up.right").vosFont(13, weight: .medium) }
            }
            Text(complete ? FinanceMoney.currencyText(cents: group?.netWorthCents ?? 0, currency: currency, hidden: hidden) : "待核对")
                .figure(hidden || !complete ? 30 : 44).frame(height: 56)
            Text(status(rows)).vosFont(WorkspaceText.caption).foregroundStyle(.white.opacity(0.77))
            Rectangle().fill(.white.opacity(0.18)).frame(height: 1).padding(.vertical, 15)
            HStack(spacing: 12) {
                metric("现金", cash, BoardInk.mint)
                metric(rest.contains { $0.account.kind == .otherAsset } ? "投资及其他" : "投资", rest, Color(red: 0.62, green: 0.8, blue: 1))
                metric("待还总额", debt, Color(red: 1, green: 0.75, blue: 0.5))
            }
        }
        .foregroundStyle(.white).padding(.horizontal, WorkspaceMetrics.contentPadding).padding(.vertical, WorkspaceMetrics.cardPadding)
        .background { BanknoteLines() }.clipShape(RoundedRectangle(cornerRadius: 20))
        .contentShape(Rectangle())
    }

    private func status(_ rows: [FinanceDashboardData.Holding]) -> String {
        let dates = rows.compactMap { $0.history.last?.day }
        guard let oldest = dates.min() else { return "还没有核对记录" }
        let prefix = dates.count < rows.count ? "\(rows.count - dates.count) 个账户待核对" :
            (rows.contains(where: \.derived) ? "含流水推算" : "\(rows.count) 个账户")
        return prefix + (oldest == dates.max() ? "  ·  核对日期  " : "  ·  最早核对  ") + oldest
    }

    private func metric(_ label: String, _ rows: [FinanceDashboardData.Holding], _ tint: Color) -> some View {
        let values = rows.compactMap(\.cents)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle().fill(tint).frame(width: 7, height: 7)
                Text(label).vosFont(WorkspaceText.meta).foregroundStyle(.white.opacity(0.84))
            }
            Text(values.count == rows.count && !data.holdings.isEmpty
                 ? FinanceMoney.currencyText(cents: values.reduce(0,+), currency: currency, hidden: hidden) : "—")
                .figure(21)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

// Decorative fine-line engraving. No axes or balance values.
private struct BanknoteLines: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.035, green: 0.16, blue: 0.17),
                                    Color(red: 0.04, green: 0.32, blue: 0.30),
                                    Color(red: 0.075, green: 0.48, blue: 0.39)],
                           startPoint: .bottomLeading, endPoint: .topTrailing)
            Canvas { context, size in
                let w = size.width, h = size.height
                for index in 0..<58 {
                    let t = CGFloat(index) / 57
                    var line = Path()
                    line.move(to: CGPoint(x: w * 0.18, y: h * (0.95 - t * 0.32)))
                    line.addCurve(to: CGPoint(x: w * (0.70 + 0.13 * t), y: h * (0.34 - 0.23 * t)),
                                  control1: CGPoint(x: w * 0.56, y: h * (-0.54 + t * 1.8)),
                                  control2: CGPoint(x: w * 0.48, y: h * (0.74 - t * 0.51)))
                    line.addCurve(to: CGPoint(x: w * 1.1, y: h * (0.87 - 1.4 * t)),
                                  control1: CGPoint(x: w * (0.85 + 0.09 * t), y: h * (0.08 - 0.1 * t)),
                                  control2: CGPoint(x: w * 0.93, y: h * (0.8 - t * 0.9)))
                    context.stroke(line, with: .color(BoardInk.mint.opacity(0.16 + t * 0.33)), lineWidth: 0.7)
                }
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0.28), .init(color: .black, location: 0.67)],
                                 startPoint: .leading, endPoint: .trailing))
            .mask(LinearGradient(stops: [.init(color: .black, location: 0.31), .init(color: .clear, location: 0.72)],
                                 startPoint: .top, endPoint: .bottom))
        }.accessibilityHidden(true)
    }
}
