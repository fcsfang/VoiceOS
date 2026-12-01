import Foundation

/// 本地月度财务快照：与模型端口输入同构，金额为整数分，支出为负、退款为正、转账已排除。
public struct FinanceReviewSnapshot: Sendable, Equatable {
    public let month: String
    public let incomeCents: Int64
    public let expenseCents: Int64
    public let balanceCents: Int64
    public let budgetCents: Int64?
    public let budgetRemainderCents: Int64?
    public let savingsGoalCents: Int64?
    public let savingsProgressCents: Int64
    public let categories: [FinanceReviewCategory]
    public init(month: String, incomeCents: Int64, expenseCents: Int64, balanceCents: Int64,
                budgetCents: Int64?, budgetRemainderCents: Int64?, savingsGoalCents: Int64?,
                savingsProgressCents: Int64, categories: [FinanceReviewCategory]) {
        self.month = month
        self.incomeCents = incomeCents
        self.expenseCents = expenseCents
        self.balanceCents = balanceCents
        self.budgetCents = budgetCents
        self.budgetRemainderCents = budgetRemainderCents
        self.savingsGoalCents = savingsGoalCents
        self.savingsProgressCents = savingsProgressCents
        self.categories = categories
    }
}

extension VoiceOSStore {
    /// 本地月度汇总；不触网，AI 不可用时界面仍可展示。
    public func financeReviewSnapshot(month: String) throws -> FinanceReviewSnapshot {
        let totals = try financeMonthlyTotals(inMonth: month)
        let settings = try financeMonthSettings(month: month)
        var categoryTotals: [String: (income: Int64, expense: Int64)] = [:]
        for transaction in try financeCountedTransactions(inMonth: month) {
            switch transaction.kind {
            case .income:
                categoryTotals[transaction.category, default: (0, 0)].income += transaction.amountCents
            case .expense, .refund:
                categoryTotals[transaction.category, default: (0, 0)].expense += transaction.amountCents
            case .transfer:
                continue
            }
        }
        let balanceCents = totals.incomeCents + totals.expenseCents
        let budgetCents = settings?.budgetCents
        let savingsGoalCents = settings?.savingsGoalCents
        return FinanceReviewSnapshot(
            month: month,
            incomeCents: totals.incomeCents,
            expenseCents: totals.expenseCents,
            balanceCents: balanceCents,
            budgetCents: budgetCents,
            budgetRemainderCents: budgetCents.map { $0 + totals.expenseCents },
            savingsGoalCents: savingsGoalCents,
            savingsProgressCents: balanceCents - (savingsGoalCents ?? 0),
            categories: categoryTotals.map {
                FinanceReviewCategory(name: $0.key, incomeCents: $0.value.income, expenseCents: $0.value.expense)
            }.sorted { $0.name < $1.name }
        )
    }

    /// 只把月度汇总交给模型生成回顾；不落库。
    public func generateFinanceReview(month: String, using port: any FinanceReviewPort) async throws -> FinanceReview {
        let snapshot = try financeReviewSnapshot(month: month)
        return try await port.review(FinanceReviewInput(snapshot: snapshot))
    }
}

extension FinanceReviewInput {
    init(snapshot: FinanceReviewSnapshot) {
        self.init(month: snapshot.month, incomeCents: snapshot.incomeCents, expenseCents: snapshot.expenseCents,
                  balanceCents: snapshot.balanceCents, budgetCents: snapshot.budgetCents,
                  budgetRemainderCents: snapshot.budgetRemainderCents, savingsGoalCents: snapshot.savingsGoalCents,
                  savingsProgressCents: snapshot.savingsProgressCents, categories: snapshot.categories)
    }
}
