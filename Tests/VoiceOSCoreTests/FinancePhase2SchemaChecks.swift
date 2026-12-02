import XCTest
import Foundation
@testable import VoiceOSCore

final class FinancePhase2SchemaChecks: XCTestCase {
    private var base: URL!
    private var databaseURL: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-phase2-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        databaseURL = LibraryLayout.database(in: base)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func userVersion(_ database: Database) throws -> String? {
        try database.query("PRAGMA user_version").first?["user_version"]
    }

    private func tableNames(_ database: Database) throws -> Set<String> {
        Set(try database.query("SELECT name FROM sqlite_master WHERE type='table'").compactMap { $0["name"] })
    }

    func testFreshDatabaseOpensAtCurrentSchemaWithPhase2Tables() throws {
        let database = try Database(databaseURL)
        XCTAssertEqual(try userVersion(database), String(Database.schemaVersion))
        let tables = try tableNames(database)
        for table in ["finance_recurring_events", "finance_investment_activities", "finance_goals", "finance_goal_accounts"] {
            XCTAssertTrue(tables.contains(table), table)
        }
    }

    func testPreMergeBranchSchemaWithoutReadingStatesRepairsOnOpen() throws {
        let database = try Database(databaseURL)
        try database.execute("DROP TABLE note_reading_states")
        try database.execute("PRAGMA user_version=90")

        let migrated = try Database(databaseURL)
        XCTAssertEqual(try userVersion(migrated), String(Database.schemaVersion))
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name='note_reading_states'").first?["n"], "1",
                       "旧财务分支的 90 库必须补建阅读状态表")
    }

    func testSchema88DatabaseGainsPhase2TablesAndKeepsFinanceData() throws {
        let database = try Database(databaseURL)
        let accountID = UUID().uuidString
        try database.execute("""
        INSERT INTO finance_accounts(id,name,kind,status,currency,created_at,updated_at)
        VALUES(?,'旧工资卡','cash','active','CNY','2026-11-01T00:00:00Z','2026-11-01T00:00:00Z')
        """, [accountID])
        try database.execute("INSERT INTO finance_balance_observations(id,account_id,day,amount_cents,source,recorded_at) VALUES(?,?,'2026-11-30',1000000,'manual','2026-11-30T00:00:00Z')", [UUID().uuidString, accountID])
        try database.execute("""
        INSERT INTO finance_transactions(transaction_id,day,kind,amount_cents,category,imported_at)
        VALUES('legacy-87','2026-11-20','expense',-9900,'旧账','2026-11-20T00:00:00Z')
        """)
        try database.execute("""
        INSERT INTO finance_reservations(id,kind,amount_cents,coverage_start_day,source)
        VALUES(?,'bill',250000,'2026-12-05','manual')
        """, [UUID().uuidString])
        try database.execute("INSERT INTO finance_month_settings(month,budget_cents,updated_at) VALUES('2026-11',500000,'2026-11-01T00:00:00Z')")

        for table in ["finance_goal_accounts", "finance_goals", "finance_investment_activities", "finance_recurring_events"] {
            try database.execute("DROP TABLE \(table)")
        }
        try database.execute("PRAGMA user_version=88")

        let migrated = try Database(databaseURL)
        XCTAssertEqual(try userVersion(migrated), String(Database.schemaVersion))
        let tables = try tableNames(migrated)
        for table in ["finance_recurring_events", "finance_investment_activities", "finance_goals", "finance_goal_accounts"] {
            XCTAssertTrue(tables.contains(table), table)
        }
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM finance_transactions WHERE transaction_id='legacy-87' AND amount_cents=-9900").first?["n"], "1")
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM finance_accounts WHERE id=?", [accountID]).first?["n"], "1")
        XCTAssertEqual(try migrated.query("SELECT amount_cents FROM finance_balance_observations WHERE account_id=?", [accountID]).first?["amount_cents"], "1000000")
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM finance_reservations").first?["n"], "1")
        XCTAssertEqual(try migrated.query("SELECT budget_cents FROM finance_month_settings WHERE month='2026-11'").first?["budget_cents"], "500000")
        for table in ["finance_recurring_events", "finance_investment_activities", "finance_goals", "finance_goal_accounts"] {
            XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM \(table)").first?["n"], "0", table)
        }
        XCTAssertTrue(try migrated.query("PRAGMA foreign_key_check").isEmpty)
    }

    func testEachPhase2MigrationReplaysSafely() throws {
        let database = try Database(databaseURL)
        let accountID = UUID().uuidString
        try database.execute("INSERT INTO finance_accounts(id,name,kind,status,currency,created_at,updated_at) VALUES(?,'回放账户','cash','active','CNY','2026-11-01T00:00:00Z','2026-11-01T00:00:00Z')", [accountID])
        let eventID = UUID().uuidString
        let activityID = UUID().uuidString
        let goalID = UUID().uuidString
        try database.execute("""
        INSERT INTO finance_recurring_events(id,name,kind,direction,amount_cents,currency,day_of_month,start_day,status,source)
        VALUES(?,'回放工资','salary','income',800000,'CNY',10,'2026-01-01','active','manual')
        """, [eventID])
        try database.execute("""
        INSERT INTO finance_investment_activities(id,account_id,kind,amount_cents,currency,day,source)
        VALUES(?,?,'externalIn',1200000,'CNY','2026-11-01','manual')
        """, [activityID, accountID])
        try database.execute("""
        INSERT INTO finance_goals(id,name,target_year,monthly_spend_cents,withdrawal_rate_bps,status)
        VALUES(?,'回放目标',2036,400000,300,'active')
        """, [goalID])
        try database.execute("INSERT INTO finance_goal_accounts(id,goal_id,account_id) VALUES(?,?,?)", [UUID().uuidString, goalID, accountID])

        for start in [88, 89, 90] {
            try database.execute("PRAGMA user_version=\(start)")
            let reopened = try Database(databaseURL)
            XCTAssertEqual(try userVersion(reopened), String(Database.schemaVersion), "从 \(start) 重放")
            XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_recurring_events WHERE id=?", [eventID]).first?["n"], "1")
            XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_investment_activities WHERE id=?", [activityID]).first?["n"], "1")
            XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_goals WHERE id=?", [goalID]).first?["n"], "1")
            XCTAssertEqual(try reopened.query("SELECT count(*) AS n FROM finance_goal_accounts WHERE goal_id=?", [goalID]).first?["n"], "1")
        }
    }
}