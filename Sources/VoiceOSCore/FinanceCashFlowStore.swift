import Foundation

extension VoiceOSStore {
    /// 只读组装：现金账户余额、周期款项、已入账交易与月设置 → 纯函数输入。
    public func financeCashFlowInput(currency: String = FinanceLedger.currency,
                                     horizon: FinanceCashFlowHorizon = .month,
                                     asOf: Date = Date(),
                                     timeZone: TimeZone = .current) throws -> FinanceCashFlowInput {
        let normalizedCurrency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard normalizedCurrency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            throw VoiceOSError("币种不合法（应为三位字母代码）")
        }
        guard (1...366).contains(horizon.dayCount) else {
            throw VoiceOSError("推演天数不合法（应为 1 到 366 天）")
        }
        let asOfDay = TimestampFormatting.dayString(asOf, timeZone: timeZone)
        let accounts = try financeAccounts().filter {
            $0.status == .active && $0.kind == .cash && $0.currency == normalizedCurrency
        }
        var observed: [FinanceBalanceObservation] = []
        var missingAccounts: [FinanceAccount] = []
        for account in accounts {
            if let observation = try latestFinanceBalanceObservation(accountID: account.id) {
                observed.append(try financeLiveBalance(observation, kind: .cash, through: observation.day))
            } else {
                missingAccounts.append(account)
            }
        }
        let observedDays = Array(Set(observed.map(\.day))).sorted()
        var gaps: [FinanceCashFlowGap] = []
        let openingBalanceCents: Int64?
        let openingDay: String
        if observed.isEmpty {
            openingBalanceCents = nil
            openingDay = asOfDay
            gaps.append(.openingBalanceUnchecked)
        } else {
            openingBalanceCents = observed.reduce(Int64(0)) { $0 + $1.amountCents }
            openingDay = observedDays.last ?? asOfDay
            for account in missingAccounts {
                gaps.append(.cashAccountMissingObservation(accountID: account.id, accountName: account.name))
            }
            if observedDays.count > 1 {
                gaps.append(.observationDaysDiffer(days: observedDays))
            }
            if let ageDays = FinanceCashFlow.daysBetween(from: openingDay, to: asOfDay, timeZone: timeZone),
               ageDays > 7 {
                gaps.append(.balanceStale(openingDay: openingDay, ageDays: ageDays))
            }
        }
        guard openingBalanceCents != nil else {
            return FinanceCashFlowInput(currency: normalizedCurrency, openingDay: openingDay,
                                        openingBalanceCents: nil, horizon: horizon,
                                        timeZoneIdentifier: timeZone.identifier, events: [],
                                        actuals: [], monthSettings: [], gaps: gaps)
        }
        guard let endDay = FinanceCashFlow.day(byAdding: horizon.dayCount, to: openingDay,
                                               timeZone: timeZone),
              let windowStartDay = FinanceCashFlow.day(byAdding: 1, to: openingDay,
                                                       timeZone: timeZone) else {
            throw VoiceOSError("推演日期不合法（应为 YYYY-MM-DD）")
        }
        let events = try financeRecurringEvents().filter { $0.status == .active }
        var actuals: [FinanceCashFlowActual] = []
        var monthSettings: [FinanceCashFlowMonthSetting] = []
        if normalizedCurrency == FinanceLedger.currency {
            let nonCash = Set(try db.query("""
                SELECT t.transaction_id FROM finance_transactions t JOIN finance_accounts a ON a.id=t.payment_account
                WHERE t.day BETWEEN ? AND ? AND a.kind!='cash'
                """, [openingDay,endDay]).compactMap { $0["transaction_id"] })
            for month in FinanceCashFlow.months(spanning: openingDay, through: endDay) {
                for transaction in try financeCountedTransactions(inMonth: month)
                where transaction.kind != .transfer && transaction.day <= endDay && !nonCash.contains(transaction.transactionID) {
                    let name = (transaction.detail?.isEmpty == false ? transaction.detail! : transaction.category)
                    actuals.append(FinanceCashFlowActual(
                        transactionID: transaction.transactionID, day: transaction.day, name: name,
                        kind: transaction.kind,
                        amountCents: Int64(clamping: transaction.amountCents.magnitude)))
                }
            }
            for month in FinanceCashFlow.months(spanning: windowStartDay, through: endDay) {
                let settings = try financeMonthSettings(month: month)
                monthSettings.append(FinanceCashFlowMonthSetting(month: month,
                                                                 budgetCents: settings?.budgetCents,
                                                                 savingsGoalCents: settings?.savingsGoalCents))
            }
        } else {
            gaps.append(.ledgerCurrencyMismatch(ledgerCurrency: FinanceLedger.currency))
        }
        return FinanceCashFlowInput(currency: normalizedCurrency, openingDay: openingDay,
                                    openingBalanceCents: openingBalanceCents, horizon: horizon,
                                    timeZoneIdentifier: timeZone.identifier, events: events,
                                    actuals: actuals, monthSettings: monthSettings, gaps: gaps)
    }
}