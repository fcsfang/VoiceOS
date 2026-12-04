import SwiftUI
import VoiceOSCore

struct FinancePairReviewView: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.financeAmountsHidden) private var amountsHidden

    let store: VoiceOSStore?
    let onChange: () async -> Void

    @State private var reviews: [FinancePairReview]?
    @State private var busyID: String?
    @State private var loadError: String?
    @State private var decisionError: String?

    var body: some View {
        WorkspaceSettingsCard(title: "账单配对", subtitle: nil) {
            if let loadError {
                WorkspaceSettingsRow(title: loadError, subtitle: nil) {
                    Button("重试") { Task { await load() } }
                        .buttonStyle(.workspaceSecondaryCompact)
                }
            } else if let reviews {
                if reviews.isEmpty {
                    WorkspaceSettingsRow(title: "没有待核对的配对", subtitle: nil) { EmptyView() }
                } else {
                    ForEach(reviews) { review in
                        pairRow(review)
                    }
                }
            } else {
                ProgressView("正在读取待核对配对…")
                    .controlSize(.small)
                    .padding(WorkspaceMetrics.rowInset)
            }
            if let decisionError {
                WorkspaceNoticeText(message: decisionError, severity: .danger)
                    .padding(WorkspaceMetrics.rowInset)
            }
        }
        .task { await load() }
    }

    @ViewBuilder private func pairRow(_ review: FinancePairReview) -> some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
            Text(review.pair.kind == .samePurchase ? "可能是同一笔消费" : "可能是自有账户间转账")
                .vosFont(WorkspaceText.rowTitle)
            transactionRow(review.first)
            transactionRow(review.second)
            HStack(spacing: 8) {
                Spacer()
                Button("分别保留") { decide(review, confirm: false) }
                    .buttonStyle(.workspaceSecondaryCompact)
                    .accessibilityIdentifier("finance.pair.reject")
                Button(review.pair.kind == .samePurchase ? "只计一次" : "记为转账") {
                    decide(review, confirm: true)
                }
                .buttonStyle(.workspacePrimary)
                .accessibilityIdentifier("finance.pair.confirm")
            }
            .disabled(busyID != nil)
        }
        .padding(WorkspaceMetrics.rowInset)
        WorkspaceListDivider()
    }

    private func transactionRow(_ record: FinanceTransactionRecord) -> some View {
        let transaction = record.transaction
        let detail = [transaction.day, channelName(record.channel), transaction.detail]
            .compactMap { $0 }.joined(separator: " · ")
        let amount = FinanceMoney.currencyText(
            cents: transaction.amountCents, currency: "CNY", hidden: amountsHidden)
        return HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.rowGap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(transaction.category)
                Text(detail)
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .textSelection(.enabled)
            }
            Spacer(minLength: 8)
            Text(amount).monospacedDigit()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(transaction.category)，\(detail)，\(amount)")
    }

    private func channelName(_ channel: FinanceTransactionChannel?) -> String {
        switch channel {
        case .alipay: "支付宝"
        case .wechat: "微信"
        case .genericCSV: "通用账单"
        case .manual, nil: "账本"
        }
    }

    private func load() async {
        do {
            guard let store else { throw VoiceOSError("资料库尚未打开") }
            reviews = try await store.financePendingPairReviews()
            loadError = nil
        } catch {
            loadError = error.localizedDescription
        }
    }

    private func decide(_ review: FinancePairReview, confirm: Bool) {
        guard let store, busyID == nil else { return }
        busyID = review.id
        decisionError = nil
        Task {
            defer { busyID = nil }
            do {
                if confirm {
                    _ = try await store.confirmFinancePair(id: review.id)
                } else {
                    _ = try await store.rejectFinancePair(id: review.id)
                }
                await onChange()
                await load()
            } catch {
                decisionError = error.localizedDescription
            }
        }
    }
}
