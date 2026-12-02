import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceAccountsChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-accounts-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    private func timestamp(_ text: String) throws -> Date {
        try XCTUnwrap(TimestampFormatting.parse(text))
    }

    private func latestByAccount(_ store: VoiceOSStore) async throws -> [String: FinanceBalanceObservation] {
        var latest: [String: FinanceBalanceObservation] = [:]
        for account in try await store.financeAccounts() {
            if let observation = try await store.latestFinanceBalanceObservation(accountID: account.id) {
                latest[account.id] = observation
            }
        }
        return latest
    }

    private func observation(accountID: String, amountCents: Int64) -> FinanceBalanceObservation {
        FinanceBalanceObservation(id: accountID + "-observation", accountID: accountID, day: "2026-11-30",
                                  amountCents: amountCents, source: .manual, recordedAt: "2026-11-30T12:00:00Z")
    }

    func testBalanceObservationsKeepHistoryAndOverwriteSameDay() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "  工资卡 ", kind: .cash, currency: "cny")
        XCTAssertEqual(account.name, "工资卡")
        XCTAssertEqual(account.currency, "CNY")
        XCTAssertEqual(account.status, .active)
        XCTAssertFalse(account.id.isEmpty)

        let first = try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-11-30",
                                                                    amountCents: 1_000_000,
                                                                    recordedAt: timestamp("2026-11-30T12:00:00Z"))
        let second = try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-01",
                                                                     amountCents: 1_200_000,
                                                                     recordedAt: timestamp("2026-12-01T12:00:00Z"))
        let overwrite = try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-01",
                                                                        amountCents: 1_300_000,
                                                                        recordedAt: timestamp("2026-12-02T09:00:00Z"))
        XCTAssertEqual(overwrite.id, second.id, "同日覆盖沿用原观测行")
        XCTAssertEqual(overwrite.amountCents, 1_300_000)
        XCTAssertEqual(overwrite.recordedAt, "2026-12-02T09:00:00Z")

        let history = try await store.financeBalanceObservations(accountID: account.id)
        XCTAssertEqual(history.map(\.day), ["2026-11-30", "2026-12-01"])
        XCTAssertEqual(history.map(\.amountCents), [1_000_000, 1_300_000])
        XCTAssertEqual(history.first?.id, first.id)

        let latestValue = try await store.latestFinanceBalanceObservation(accountID: account.id)
        let latest = try XCTUnwrap(latestValue)
        XCTAssertEqual(latest.day, "2026-12-01")
        XCTAssertEqual(latest.amountCents, 1_300_000)

        do {
            try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-13-01", amountCents: 1)
            XCTFail("非法核对日期必须拒绝")
        } catch {}
        do {
            try await store.recordFinanceBalanceObservation(accountID: "missing", day: "2026-12-01", amountCents: 1)
            XCTFail("未知账户必须拒绝")
        } catch {}
    }

    func testSchema85PositionsMigrateToStableAccountsAndFirstObservations() async throws {
        let store = try await openStore()
        let db = await store.db
        try db.execute("DROP TABLE finance_balance_observations")
        try db.execute("DROP TABLE finance_accounts")
        try db.execute("""
        INSERT INTO finance_positions(id,name,kind,amount_cents,day) VALUES
         ('p-cash','现金钱包','cash',300000,'2026-11-01'),
         ('p-asset','指数基金','asset',1200000,'2026-11-20'),
         ('p-debt','信用账单','debt',480000,'2026-11-28')
        """)
        try db.execute("PRAGMA user_version=85")
        XCTAssertGreaterThanOrEqual(Database.schemaVersion, 85)

        let databaseURL = root.appendingPathComponent("voiceos.sqlite")
        let migrated = try Database(databaseURL)
        XCTAssertEqual(try migrated.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        let accounts = try migrated.query("SELECT id,name,kind,status,currency FROM finance_accounts ORDER BY id")
        XCTAssertEqual(accounts.map { $0["id"] }, ["acct-p-asset", "acct-p-cash", "acct-p-debt"])
        XCTAssertEqual(accounts.map { $0["name"] }, ["指数基金", "现金钱包", "信用账单"])
        XCTAssertEqual(accounts.map { $0["kind"] }, ["otherAsset", "cash", "liability"])
        XCTAssertTrue(accounts.allSatisfy { $0["status"] == "active" && $0["currency"] == "CNY" })

        let observations = try migrated.query("SELECT account_id,day,amount_cents,source FROM finance_balance_observations ORDER BY account_id")
        XCTAssertEqual(observations.map { $0["account_id"] }, ["acct-p-asset", "acct-p-cash", "acct-p-debt"])
        XCTAssertEqual(observations.map { $0["day"] }, ["2026-11-20", "2026-11-01", "2026-11-28"])
        XCTAssertEqual(observations.map { $0["amount_cents"] }, ["1200000", "300000", "480000"])
        XCTAssertTrue(observations.allSatisfy { $0["source"] == "migrated" })
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM finance_positions").first?["n"], "3")

        let reopened = try Database(databaseURL)
        XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_accounts").first?["n"], "3")
        XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_balance_observations").first?["n"], "3")
        XCTAssertEqual(try reopened.query("SELECT id FROM finance_accounts ORDER BY id").map { $0["id"] },
                       ["acct-p-asset", "acct-p-cash", "acct-p-debt"])
    }

    func testPreMergeBranchSchemaWithoutReadingStatesRepairsOnOpen() async throws {
        let store = try await openStore()
        let db = await store.db
        try db.execute("DROP TABLE note_reading_states")
        try db.execute("PRAGMA user_version=87")

        let databaseURL = root.appendingPathComponent("voiceos.sqlite")
        let migrated = try Database(databaseURL)
        XCTAssertEqual(try migrated.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name='note_reading_states'").first?["n"], "1",
                       "旧财务分支的 87 库必须补建阅读状态表")
    }

    func testArchivedAccountKeepsHistoryAndLeavesCurrentNetWorth() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "活期", kind: .cash)
        let card = try await store.createFinanceAccount(name: "信用卡", kind: .liability)
        let oldWallet = try await store.createFinanceAccount(name: "旧钱包", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-30", amountCents: 100_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))
        try await store.recordFinanceBalanceObservation(accountID: card.id, day: "2026-11-30", amountCents: 20_000,
                                                        recordedAt: timestamp("2026-11-30T12:00:00Z"))
        try await store.recordFinanceBalanceObservation(accountID: oldWallet.id, day: "2026-11-15", amountCents: 50_000,
                                                        recordedAt: timestamp("2026-11-15T12:00:00Z"))

        let before = FinanceNetWorth.breakdown(accounts: try await store.financeAccounts(),
                                               latest: try await latestByAccount(store))
        XCTAssertEqual(before.map(\.netWorthCents), [130_000])

        try await store.archiveFinanceAccount(id: oldWallet.id)
        let accounts = try await store.financeAccounts()
        let archived = try XCTUnwrap(accounts.first { $0.id == oldWallet.id })
        XCTAssertEqual(archived.status, .archived)
        let history = try await store.financeBalanceObservations(accountID: oldWallet.id)
        XCTAssertEqual(history.map(\.amountCents), [50_000], "归档保留历史观测")

        let after = FinanceNetWorth.breakdown(accounts: accounts, latest: try await latestByAccount(store))
        XCTAssertEqual(after.map(\.netWorthCents), [80_000], "归档账户不计入当前净资产")
        XCTAssertEqual(after.first?.missingAccountCount, 0)

        do {
            try await store.recordFinanceBalanceObservation(accountID: oldWallet.id, day: "2026-12-01", amountCents: 60_000)
            XCTFail("归档账户不能记录新余额")
        } catch {}
    }

    func testNetWorthMatchesFigure4Fixture() throws {
        let accounts = [
            FinanceAccount(id: "acc-cash", name: "现金", kind: .cash, status: .active, currency: "CNY"),
            FinanceAccount(id: "acc-investment", name: "基金", kind: .investment, status: .active, currency: "CNY"),
            FinanceAccount(id: "acc-other", name: "其他资产", kind: .otherAsset, status: .active, currency: "CNY"),
            FinanceAccount(id: "acc-liability", name: "信用卡", kind: .liability, status: .active, currency: "CNY")
        ]
        let latest = [
            "acc-cash": observation(accountID: "acc-cash", amountCents: 800_000),
            "acc-investment": observation(accountID: "acc-investment", amountCents: 1_200_000),
            "acc-other": observation(accountID: "acc-other", amountCents: 800_000),
            "acc-liability": observation(accountID: "acc-liability", amountCents: 480_000)
        ]
        let groups = FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
        XCTAssertEqual(groups.count, 1)
        let group = try XCTUnwrap(groups.first)
        XCTAssertEqual(group.assetCents, 2_800_000)
        XCTAssertEqual(group.liabilityCents, 480_000)
        XCTAssertEqual(group.netWorthCents, 2_320_000)

        let snapshot = FinanceNetWorth.snapshot(month: "2026-11", dataDay: "2026-11-30",
                                                totals: FinanceMonthlyTotals(incomeCents: 500_000, expenseCents: -320_000),
                                                accounts: accounts, latest: latest)
        XCTAssertEqual(snapshot.netWorthCents, 2_320_000)
        XCTAssertEqual(snapshot.missingAccountCount, 0)
        XCTAssertEqual(snapshot.savingsRate, Decimal(string: "0.36"))
        XCTAssertNil(snapshot.allocatableCents)
        XCTAssertEqual(snapshot.gaps, [])

        let negative = ["acc-liability": observation(accountID: "acc-liability", amountCents: -480_000)]
        XCTAssertEqual(FinanceNetWorth.breakdown(accounts: [accounts[3]], latest: negative).first?.liabilityCents,
                       480_000, "负债以负数记录时按绝对值计入")
    }

    func testCurrencyGroupsStaySeparateWithoutExchangeRate() throws {
        let accounts = [
            FinanceAccount(id: "cny", name: "人民币", kind: .cash, status: .active, currency: "CNY"),
            FinanceAccount(id: "usd", name: "美元", kind: .cash, status: .active, currency: "USD")
        ]
        let latest = [
            "cny": observation(accountID: "cny", amountCents: 100_000),
            "usd": observation(accountID: "usd", amountCents: 50_000)
        ]
        let groups = FinanceNetWorth.breakdown(accounts: accounts, latest: latest)
        XCTAssertEqual(groups.map(\.currency), ["CNY", "USD"])
        XCTAssertEqual(groups.map(\.netWorthCents), [100_000, 50_000])

        let snapshot = FinanceNetWorth.snapshot(month: "2026-11", dataDay: "2026-11-30",
                                                totals: FinanceMonthlyTotals(incomeCents: 1, expenseCents: 0),
                                                accounts: accounts, latest: latest)
        XCTAssertNil(snapshot.netWorthCents, "多币种不引入汇率，不合并为单一净资产")
        XCTAssertEqual(snapshot.missingAccountCount, 0)
    }

    func testAccountWithoutObservationStaysMissingInSnapshot() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "待核对现金", kind: .cash)
        let missingLatest = try await store.latestFinanceBalanceObservation(accountID: account.id)
        XCTAssertNil(missingLatest)
        let emptyHistory = try await store.financeBalanceObservations(accountID: account.id)
        XCTAssertTrue(emptyHistory.isEmpty)

        let missingSnapshot = FinanceNetWorth.snapshot(month: "2026-12", dataDay: "2026-12-02",
                                                       totals: FinanceMonthlyTotals(incomeCents: 0, expenseCents: 0),
                                                       accounts: try await store.financeAccounts(), latest: [:])
        XCTAssertNil(missingSnapshot.netWorthCents)
        XCTAssertNil(missingSnapshot.allocatableCents)
        XCTAssertNil(missingSnapshot.savingsRate)
        XCTAssertEqual(missingSnapshot.missingAccountCount, 1)
        XCTAssertEqual(missingSnapshot.gaps, [.balanceUnchecked, .incompleteAccounts, .incomeUnavailable])

        try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-02", amountCents: 0,
                                                        recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let zeroSnapshot = FinanceNetWorth.snapshot(month: "2026-12", dataDay: "2026-12-02",
                                                    totals: FinanceMonthlyTotals(incomeCents: 0, expenseCents: 0),
                                                    accounts: try await store.financeAccounts(),
                                                    latest: try await latestByAccount(store))
        XCTAssertEqual(zeroSnapshot.netWorthCents, 0, "已核对为零与未知可区分")
        XCTAssertEqual(zeroSnapshot.missingAccountCount, 0)
        XCTAssertEqual(zeroSnapshot.gaps, [.incomeUnavailable])
    }
}