import Foundation

/// 消费性质，与类别正交。只有 necessary 进入必要开支。
public enum FinanceNecessity: String, CaseIterable, Codable, Sendable {
    case necessary, optional, unclassified
}

/// 可叠加在任意交易上的独立标记。
/// 存储为按原始值排序、逗号分隔的规范串，空串表示无标记：取值都是不含逗号的 ASCII 标识，
/// 编码与比较稳定，也便于在 SQL 里按 LIKE 筛选，不需要 JSON 解析。
public enum FinanceTransactionMark: String, CaseIterable, Codable, Sendable {
    case oneTime, reflectionPending, selfDevelopment

    public static func encode(_ marks: Set<FinanceTransactionMark>) -> String {
        marks.map(\.rawValue).sorted().joined(separator: ",")
    }

    public static func decode(_ text: String) throws -> [FinanceTransactionMark] {
        let tokens = text.split(separator: ",").map(String.init)
        guard Set(tokens).count == tokens.count else { throw VoiceOSError("交易标记记录损坏") }
        return try tokens.sorted().map {
            guard let mark = FinanceTransactionMark(rawValue: $0) else { throw VoiceOSError("交易标记记录损坏") }
            return mark
        }
    }
}

public struct FinanceTransactionClassification: Equatable, Sendable {
    public let transactionID: String
    public let necessity: FinanceNecessity
    /// 规范顺序，按原始值排序。
    public let marks: [FinanceTransactionMark]

    public init(transactionID: String, necessity: FinanceNecessity, marks: [FinanceTransactionMark]) {
        self.transactionID = transactionID
        self.necessity = necessity
        self.marks = marks
    }
}

public struct FinanceAllocationBreakdown: Equatable, Sendable {
    /// 已核对现金合计；没有任何现金观测时为 nil，不按零处理。
    public let cashCents: Int64?
    public let billCents: Int64
    public let livingCostCents: Int64
    public let emergencyFundCents: Int64
    public let allocatableCents: Int64?
    public let gaps: [FinanceSnapshotGap]

    public init(cashCents: Int64?, billCents: Int64, livingCostCents: Int64,
                emergencyFundCents: Int64, allocatableCents: Int64?, gaps: [FinanceSnapshotGap]) {
        self.cashCents = cashCents
        self.billCents = billCents
        self.livingCostCents = livingCostCents
        self.emergencyFundCents = emergencyFundCents
        self.allocatableCents = allocatableCents
        self.gaps = gaps
    }
}

public enum FinanceAllocation {
    static func eligibleCashAccounts(in accounts: [FinanceAccount]) -> [FinanceAccount] {
        accounts.filter { $0.status == .active && $0.kind == .cash && $0.currency == FinanceLedger.currency }
    }

    /// 可分配资金 = 已核对现金 − 待付账单 − 近期必要生活费 − 尚未单独隔离的应急储备。
    /// 同一 boundBillID 的多来源预留只占一次，金额取最大的一条，宁可多留也不制造假缺口。
    /// emergencyFundExcludedFromBalance 为真表示起算余额已经排除应急储备，此时不再扣减。
    public static func breakdown(accounts: [FinanceAccount],
                                 latest: [String: FinanceBalanceObservation],
                                 reservations: [FinanceReservation],
                                 emergencyFundExcludedFromBalance: Bool = false) -> FinanceAllocationBreakdown {
        let cashAccounts = eligibleCashAccounts(in: accounts)
        let observed = cashAccounts.compactMap { latest[$0.id] }
        let cashCents = observed.isEmpty ? nil : observed.reduce(Int64(0)) { $0 + $1.amountCents }

        var obligations: [String: (kind: FinanceReservationKind, amountCents: Int64)] = [:]
        for reservation in reservations {
            let key = reservation.boundBillID.map { "bill:" + $0 } ?? ("reservation:" + reservation.id)
            if let existing = obligations[key], existing.amountCents >= reservation.amountCents { continue }
            obligations[key] = (reservation.kind, reservation.amountCents)
        }
        var billCents: Int64 = 0
        var livingCostCents: Int64 = 0
        var emergencyFundCents: Int64 = 0
        for obligation in obligations.values {
            switch obligation.kind {
            case .bill: billCents += obligation.amountCents
            case .livingCost: livingCostCents += obligation.amountCents
            case .emergencyFund:
                if !emergencyFundExcludedFromBalance { emergencyFundCents += obligation.amountCents }
            }
        }

        var gaps: [FinanceSnapshotGap] = []
        if cashCents == nil { gaps.append(.balanceUnchecked) }
        if cashAccounts.contains(where: { latest[$0.id] == nil }) { gaps.append(.incompleteAccounts) }
        return FinanceAllocationBreakdown(
            cashCents: cashCents, billCents: billCents, livingCostCents: livingCostCents,
            emergencyFundCents: emergencyFundCents,
            allocatableCents: cashCents.map { $0 - billCents - livingCostCents - emergencyFundCents },
            gaps: gaps)
    }
}

public extension FinanceNetWorth {
    /// 在净资产快照上填充可分配资金；缺口与预留口径与 FinanceAllocation.breakdown 一致。
    static func snapshot(month: String, dataDay: String, totals: FinanceMonthlyTotals,
                         accounts: [FinanceAccount],
                         latest: [String: FinanceBalanceObservation],
                         reservations: [FinanceReservation],
                         emergencyFundExcludedFromBalance: Bool = false) -> FinanceSnapshot {
        let base = snapshot(month: month, dataDay: dataDay, totals: totals, accounts: accounts, latest: latest)
        let allocation = FinanceAllocation.breakdown(
            accounts: accounts, latest: latest, reservations: reservations,
            emergencyFundExcludedFromBalance: emergencyFundExcludedFromBalance)
        var gaps = base.gaps
        for gap in allocation.gaps where !gaps.contains(gap) { gaps.append(gap) }
        return FinanceSnapshot(month: base.month, dataDay: base.dataDay, totals: base.totals,
                               netWorthCents: base.netWorthCents, allocatableCents: allocation.allocatableCents,
                               savingsRate: base.savingsRate, missingAccountCount: base.missingAccountCount,
                               gaps: gaps)
    }
}

extension VoiceOSStore {
    @discardableResult
    public func setFinanceTransactionNecessity(transactionID: String,
                                               necessity: FinanceNecessity) throws -> FinanceTransactionClassification {
        let existing = try db.query("SELECT 1 FROM finance_transactions WHERE transaction_id=?", [transactionID])
        guard !existing.isEmpty else { throw VoiceOSError("交易不存在") }
        try db.execute("UPDATE finance_transactions SET necessity=? WHERE transaction_id=?",
                       [necessity.rawValue, transactionID])
        guard let classification = try financeTransactionClassification(transactionID: transactionID) else {
            throw VoiceOSError("交易不存在")
        }
        return classification
    }

    @discardableResult
    public func setFinanceTransactionMarks(transactionID: String,
                                           marks: Set<FinanceTransactionMark>) throws -> FinanceTransactionClassification {
        let existing = try db.query("SELECT 1 FROM finance_transactions WHERE transaction_id=?", [transactionID])
        guard !existing.isEmpty else { throw VoiceOSError("交易不存在") }
        try db.execute("UPDATE finance_transactions SET marks=? WHERE transaction_id=?",
                       [FinanceTransactionMark.encode(marks), transactionID])
        guard let classification = try financeTransactionClassification(transactionID: transactionID) else {
            throw VoiceOSError("交易不存在")
        }
        return classification
    }

    public func financeTransactionClassification(transactionID: String) throws -> FinanceTransactionClassification? {
        try db.query("SELECT transaction_id,necessity,marks FROM finance_transactions WHERE transaction_id=?",
                     [transactionID]).first.map { try Self.financeTransactionClassification($0) }
    }

    public func financeTransactionClassifications(inMonth month: String) throws -> [FinanceTransactionClassification] {
        let bounds = try financeClassificationBounds(month)
        return try db.query("""
        SELECT transaction_id,necessity,marks FROM finance_transactions
        WHERE day>=? AND day<? ORDER BY day,transaction_id
        """, [bounds.start, bounds.end]).map { try Self.financeTransactionClassification($0) }
    }

    /// 与 financeMonthlyTotals 同号：支出为负、退款为正。退款按实际入账月冲减，
    /// 只统计原消费被标为 necessary 的退款。
    public func financeNecessaryExpenseCents(inMonth month: String) throws -> Int64 {
        let bounds = try financeClassificationBounds(month)
        let row = try db.query("""
        SELECT COALESCE(SUM(CASE
          WHEN entry.kind='expense' AND entry.necessity='necessary' THEN entry.amount_cents
          WHEN entry.kind='refund' AND original.necessity='necessary' THEN entry.amount_cents
          ELSE 0 END),0) AS net
        FROM finance_transactions entry
        LEFT JOIN finance_transactions original
          ON original.transaction_id=entry.original_transaction_id AND original.kind='expense'
        WHERE entry.day>=? AND entry.day<?
          AND NOT EXISTS (SELECT 1 FROM finance_transaction_pairs paired
                          WHERE paired.status='confirmed' AND paired.kind='samePurchase'
                            AND paired.second_transaction_id=entry.transaction_id)
        """, [bounds.start, bounds.end]).first
        return Int64(row?["net"] ?? "0") ?? 0
    }

    public func financeReservations(kind: FinanceReservationKind? = nil) throws -> [FinanceReservation] {
        let rows: [[String: String]]
        if let kind {
            rows = try db.query("""
            SELECT id,kind,amount_cents,coverage_start_day,coverage_end_day,source,bound_bill_id
            FROM finance_reservations WHERE kind=? ORDER BY coverage_start_day,id
            """, [kind.rawValue])
        } else {
            rows = try db.query("""
            SELECT id,kind,amount_cents,coverage_start_day,coverage_end_day,source,bound_bill_id
            FROM finance_reservations ORDER BY coverage_start_day,id
            """)
        }
        return try rows.map { try Self.financeReservation($0) }
    }

    @discardableResult
    public func createFinanceReservation(kind: FinanceReservationKind, amountCents: Int64,
                                         coverage: FinanceCoveragePeriod,
                                         source: FinanceReservationSource,
                                         boundBillID: String? = nil) throws -> FinanceReservation {
        guard amountCents >= 0 else { throw VoiceOSError("预留金额不能为负") }
        guard let startDate = TimestampFormatting.dayDate(coverage.startDay),
              TimestampFormatting.dayString(startDate) == coverage.startDay else {
            throw VoiceOSError("覆盖开始日期不合法（应为 YYYY-MM-DD）")
        }
        if let endDay = coverage.endDay {
            guard let endDate = TimestampFormatting.dayDate(endDay),
                  TimestampFormatting.dayString(endDate) == endDay else {
                throw VoiceOSError("覆盖结束日期不合法（应为 YYYY-MM-DD）")
            }
            guard endDay >= coverage.startDay else { throw VoiceOSError("覆盖结束日期不能早于开始日期") }
        }
        let trimmedBillID = boundBillID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let billID = trimmedBillID?.isEmpty == false ? trimmedBillID : nil
        if let billID, try !db.query("SELECT id FROM finance_reservations WHERE bound_bill_id=?", [billID]).isEmpty {
            throw VoiceOSError("该账单已绑定预留")
        }
        let reservation = FinanceReservation(id: UUID().uuidString.lowercased(), kind: kind,
                                             amountCents: amountCents, coverage: coverage,
                                             source: source, boundBillID: billID)
        try db.execute("""
        INSERT INTO finance_reservations(id,kind,amount_cents,coverage_start_day,coverage_end_day,source,bound_bill_id)
        VALUES(?,?,?,?,?,?,?)
        """, [reservation.id, kind.rawValue, String(amountCents), coverage.startDay, coverage.endDay,
              source.rawValue, billID])
        return reservation
    }

    public func deleteFinanceReservation(id: String) throws {
        try db.execute("DELETE FROM finance_reservations WHERE id=?", [id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("预留不存在") }
    }

    private static func financeTransactionClassification(_ row: [String: String]) throws -> FinanceTransactionClassification {
        guard let transactionID = row["transaction_id"],
              let necessity = FinanceNecessity(rawValue: row["necessity"] ?? "") else {
            throw VoiceOSError("交易分类记录损坏")
        }
        return FinanceTransactionClassification(transactionID: transactionID, necessity: necessity,
                                                marks: try FinanceTransactionMark.decode(row["marks"] ?? ""))
    }

    private static func financeReservation(_ row: [String: String]) throws -> FinanceReservation {
        guard let id = row["id"], let kind = FinanceReservationKind(rawValue: row["kind"] ?? ""),
              let amount = row["amount_cents"].flatMap(Int64.init),
              let startDay = row["coverage_start_day"],
              let source = FinanceReservationSource(rawValue: row["source"] ?? "") else {
            throw VoiceOSError("资金预留记录损坏")
        }
        return FinanceReservation(id: id, kind: kind, amountCents: amount,
                                  coverage: FinanceCoveragePeriod(startDay: startDay, endDay: row["coverage_end_day"]),
                                  source: source, boundBillID: row["bound_bill_id"])
    }
}

private func financeClassificationBounds(_ month: String) throws -> (start: String, end: String) {
    guard FinanceLedger.validMonthKey(month), let next = FinanceLedger.nextMonthKey(month) else {
        throw VoiceOSError("月份键不合法（应为 YYYY-MM）")
    }
    return (month + "-01", next + "-01")
}