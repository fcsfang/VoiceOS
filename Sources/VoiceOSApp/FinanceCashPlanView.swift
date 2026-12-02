import SwiftUI
import VoiceOSCore

struct FinanceCashPlanDraft {
    struct CashDraft: Identifiable {
        let id = UUID()
        var name = ""
        var date = Date()
        var amount = ""
    }

    var income = ""
    var spending = ""
    var lessIncome = ""
    var moreSpending = ""
    var scheduled: [CashDraft] = []
}

struct FinanceCashPlanView: View {
    @Environment(\.workspacePalette) private var palette
    let balances: [FinanceBalanceObservation]
    @Binding var plan: FinanceCashPlanDraft

    var body: some View {
        WorkspaceSettingsCard(title: "未来三个月现金", subtitle: nil) {
            if !balances.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    if balances.contains(where: { $0.day != TimestampFormatting.dayString(Date()) }) {
                        WorkspaceNoticeText(message: "推演以各账户最近登记的现金余额为起点。需要贴合今天时，先更新旧余额。", severity: .warning)
                    }
                    HStack {
                        cashField("每月收入", id: "income", text: $plan.income)
                        cashField("每月开支", id: "spending", text: $plan.spending)
                    }
                    HStack {
                        cashField("压力情景 · 每月少收入", id: "less-income", text: $plan.lessIncome)
                        cashField("压力情景 · 每月多开支", id: "more-spending", text: $plan.moreSpending)
                    }
                    ForEach($plan.scheduled) { $item in
                        HStack {
                            TextField("款项", text: $item.name)
                            DatePicker("日期", selection: $item.date, displayedComponents: .date)
                                .labelsHidden()
                                .accessibilityLabel("款项日期")
                            TextField("金额（支出填负数）", text: $item.amount)
                            Button("移除款项", systemImage: "minus.circle") {
                                plan.scheduled.removeAll { $0.id == item.id }
                            }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.workspaceQuiet)
                        }
                    }
                    Button("添加计划款项", systemImage: "plus") { plan.scheduled.append(.init()) }
                        .buttonStyle(.workspaceSecondaryCompact)
                    projection
                }
                .padding(.horizontal, WorkspaceMetrics.rowInset)
                .padding(.bottom, WorkspaceMetrics.rowGap)
            } else {
                WorkspaceSettingsRow(title: "添加一项现金账户后可开始推演", subtitle: nil) { EmptyView() }
            }
        }
    }

    private func cashField(_ title: String, id: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).vosFont(WorkspaceText.meta)
            TextField(title, text: text, prompt: Text("元"))
                .accessibilityIdentifier("finance.plan." + id)
        }
    }

    @ViewBuilder private var projection: some View {
        if !plan.income.isEmpty || !plan.spending.isEmpty || !plan.scheduled.isEmpty {
            if let results = projections() {
                Grid(alignment: .trailing, horizontalSpacing: 20, verticalSpacing: 9) {
                    GridRow {
                        Text("现金余额").gridColumnAlignment(.leading)
                        Text("基础情景").gridColumnAlignment(.trailing)
                        Text("压力情景").gridColumnAlignment(.trailing)
                    }
                    .fontWeight(.semibold)
                    ForEach(Array(zip(results.base.months, results.stress.months)), id: \.0.id) { base, stress in
                        GridRow {
                            Text(base.end, format: .dateTime.month().day())
                            Text(money(base.closingCents))
                            Text(money(stress.closingCents))
                        }
                    }
                    if let baseLow = results.base.lowestCents, let stressLow = results.stress.lowestCents {
                        GridRow {
                            Text("期间最低")
                            Text(money(baseLow)).foregroundStyle(baseLow < 0 ? palette.danger : palette.text)
                            Text(money(stressLow)).foregroundStyle(stressLow < 0 ? palette.danger : palette.text)
                        }
                        if baseLow < 0 || stressLow < 0 {
                            GridRow {
                                Text("资金缺口")
                                Text(money(max(0, -baseLow)))
                                Text(money(max(0, -stressLow)))
                            }
                            .foregroundStyle(palette.danger)
                        }
                    }
                }
                .monospacedDigit()
                Text("计划款项按日期计入。月收入和开支按每个推演月末结算，避免重复填入。")
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
            } else {
                WorkspaceNoticeText(message: "请检查金额（最多两位小数）、收入降幅，以及计划款项是否在未来三个月内。", severity: .warning)
            }
        }
    }

    private func projections() -> (base: FinanceCashScenario, stress: FinanceCashScenario)? {
        guard let income = nonnegative(plan.income), let spending = nonnegative(plan.spending),
              let lessIncome = nonnegative(plan.lessIncome), let moreSpending = nonnegative(plan.moreSpending),
              let end = Calendar.current.date(byAdding: .month, value: 3, to: Calendar.current.startOfDay(for: Date())),
              lessIncome <= income else { return nil }
        let stressSpending = spending.addingReportingOverflow(moreSpending)
        guard !stressSpending.overflow else { return nil }
        var movements: [FinanceScheduledCash] = []
        let start = Calendar.current.startOfDay(for: Date())
        for item in plan.scheduled {
            let day = Calendar.current.startOfDay(for: item.date)
            guard let amount = FinanceLedger.cents(from: item.amount), day >= start, day <= end else { return nil }
            movements.append(.init(date: day, amountCents: amount))
        }
        let beginning = balances.reduce(Decimal.zero) { $0 + Decimal($1.amountCents) }
        return (
            FinanceCashScenario(openingCents: beginning, from: start, monthlyIncome: income,
                                monthlyExpenses: spending, scheduled: movements),
            FinanceCashScenario(openingCents: beginning, from: start, monthlyIncome: income - lessIncome,
                                monthlyExpenses: stressSpending.partialValue, scheduled: movements)
        )
    }

    private func money(_ cents: Decimal) -> String {
        (cents / 100).formatted(.currency(code: "CNY").locale(Locale(identifier: "zh_CN")))
    }

    private func nonnegative(_ text: String) -> Int64? {
        if text.isEmpty { return 0 }
        guard let cents = FinanceLedger.cents(from: text), cents >= 0 else { return nil }
        return cents
    }
}
