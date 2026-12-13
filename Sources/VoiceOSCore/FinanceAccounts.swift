import Foundation

extension VoiceOSStore {
    /// 全部账户（含已归档）；调用方按状态筛选。
    public func financeAccounts() throws -> [FinanceAccount] {
        try db.query("""
        SELECT id,name,kind,status,currency FROM finance_accounts
        ORDER BY CASE status WHEN 'active' THEN 0 ELSE 1 END,name,id
        """).map { try Self.financeAccount($0) }
    }

    public func createFinanceAccount(name: String, kind: FinanceAccountKind,
                                     currency: String = "CNY") throws -> FinanceAccount {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw VoiceOSError("请输入账户名称") }
        let currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil else {
            throw VoiceOSError("币种不合法（应为三位字母代码）")
        }
        let now = TimestampFormatting.iso.string(from: Date())
        let account = FinanceAccount(id: UUID().uuidString.lowercased(), name: name, kind: kind,
                                     status: .active, currency: currency)
        try db.execute("""
        INSERT INTO finance_accounts(id,name,kind,status,currency,created_at,updated_at)
        VALUES(?,?,?,?,?,?,?)
        """, [account.id, name, kind.rawValue, FinanceAccountStatus.active.rawValue, currency, now, now])
        return account
    }

    /// 归档只把账户移出当前净资产口径，历史观测全部保留。
    public func archiveFinanceAccount(id: String) throws {
        try db.execute("UPDATE finance_accounts SET status=?,updated_at=? WHERE id=?",
                       [FinanceAccountStatus.archived.rawValue, TimestampFormatting.iso.string(from: Date()), id])
        guard db.lastChangeCount() > 0 else { throw VoiceOSError("账户不存在") }
    }

    /// 同一账户同日再核对覆盖当日值并刷新 recorded_at；其他日期的观测保留为历史。
    @discardableResult
    public func recordFinanceBalanceObservation(accountID: String, day: String, amountCents: Int64,
                                                source: FinanceBalanceSource = .manual,
                                                recordedAt: Date = Date()) throws -> FinanceBalanceObservation {
        guard amountCents != Int64.min else { throw VoiceOSError("金额超出可记录范围") }
        guard let status = try db.query("SELECT status FROM finance_accounts WHERE id=?", [accountID]).first?["status"] else {
            throw VoiceOSError("账户不存在")
        }
        guard status == FinanceAccountStatus.active.rawValue else { throw VoiceOSError("账户已归档，不能记录新余额") }
        guard let date = TimestampFormatting.dayDate(day), TimestampFormatting.dayString(date) == day else {
            throw VoiceOSError("核对日期不合法（应为 YYYY-MM-DD）")
        }
        try db.execute("""
        INSERT INTO finance_balance_observations(id,account_id,day,amount_cents,source,recorded_at)
        VALUES(?,?,?,?,?,?)
        ON CONFLICT(account_id,day) DO UPDATE SET amount_cents=excluded.amount_cents,
          source=excluded.source,recorded_at=excluded.recorded_at
        """, [UUID().uuidString.lowercased(), accountID, day, String(amountCents), source.rawValue,
              TimestampFormatting.isoFractional.string(from: recordedAt).replacingOccurrences(of: ".000Z", with: "Z")])
        guard let row = try db.query("""
        SELECT id,account_id,day,amount_cents,source,recorded_at
        FROM finance_balance_observations WHERE account_id=? AND day=?
        """, [accountID, day]).first else { throw VoiceOSError("余额观测写入失败") }
        return try Self.financeBalanceObservation(row)
    }

    public func latestFinanceBalanceObservation(accountID: String) throws -> FinanceBalanceObservation? {
        try db.query("""
        SELECT id,account_id,day,amount_cents,source,recorded_at
        FROM finance_balance_observations WHERE account_id=? ORDER BY day DESC LIMIT 1
        """, [accountID]).first.map { try Self.financeBalanceObservation($0) }
    }

    public func financeBalanceObservations(accountID: String) throws -> [FinanceBalanceObservation] {
        try db.query("""
        SELECT id,account_id,day,amount_cents,source,recorded_at
        FROM finance_balance_observations WHERE account_id=? ORDER BY day,recorded_at
        """, [accountID]).map { try Self.financeBalanceObservation($0) }
    }

    private static func financeAccount(_ row: [String: String]) throws -> FinanceAccount {
        guard let id = row["id"], let name = row["name"], let currency = row["currency"],
              let kind = FinanceAccountKind(rawValue: row["kind"] ?? ""),
              let status = FinanceAccountStatus(rawValue: row["status"] ?? "") else {
            throw VoiceOSError("账户记录损坏")
        }
        return FinanceAccount(id: id, name: name, kind: kind, status: status, currency: currency)
    }

    private static func financeBalanceObservation(_ row: [String: String]) throws -> FinanceBalanceObservation {
        guard let id = row["id"], let accountID = row["account_id"], let day = row["day"],
              let amount = row["amount_cents"].flatMap(Int64.init),
              let source = FinanceBalanceSource(rawValue: row["source"] ?? ""),
              let recordedAt = row["recorded_at"] else {
            throw VoiceOSError("余额观测记录损坏")
        }
        return FinanceBalanceObservation(id: id, accountID: accountID, day: day, amountCents: amount,
                                         source: source, recordedAt: recordedAt)
    }
}