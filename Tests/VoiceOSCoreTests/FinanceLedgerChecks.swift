import XCTest
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceLedgerChecks: XCTestCase {
    private var base: URL!
    private var root: URL!
    private let sample = """
    transaction_id,date,kind,amount,category
    t001,2026-11-02,income,8000.00,工资
    t002,2026-11-03,expense,-1200.00,房租
    t003,2026-11-05,expense,-300.00,餐饮
    t004,2026-11-06,transfer,-500.00,账户转账
    t005,2026-12-01,expense,-200.00,餐饮
    """

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore() async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: root, inspector: NativeMediaInspector())
        try await store.recover()
        return store
    }

    func testImportsSampleAndSkipsRowsAlreadyImported() async throws {
        let store = try await openStore()
        let first = try await store.importFinanceCSV(sample)
        XCTAssertEqual(first.insertedCount, 5)
        XCTAssertEqual(first.duplicateCount, 0)

        let november = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(november.map(\.transactionID), ["t001", "t002", "t003", "t004"])
        XCTAssertEqual(november.first { $0.transactionID == "t004" }?.kind, .transfer)
        let december = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertEqual(december.map(\.transactionID), ["t005"])

        let totals = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totals.incomeCents, 800_000)
        XCTAssertEqual(totals.expenseCents, -150_000)

        let preview = try await store.preflightFinanceCSV(sample)
        XCTAssertTrue(preview.canImport)
        XCTAssertEqual(preview.importableCount, 0)
        XCTAssertEqual(preview.duplicateCount, 5)

        let reimport = try await store.importFinanceCSV(sample)
        XCTAssertEqual(reimport.insertedCount, 0)
        XCTAssertEqual(reimport.duplicateCount, 5)
        let afterReimport = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(afterReimport.count, 4)

        let overlap = """
        transaction_id,date,kind,amount,category
        t001,2026-11-02,income,8000.00,工资
        t002,2026-11-03,expense,-1200.00,房租
        """
        let overlapResult = try await store.importFinanceCSV(overlap)
        XCTAssertEqual(overlapResult.insertedCount, 0)
        XCTAssertEqual(overlapResult.duplicateCount, 2)
        let afterOverlap = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(afterOverlap, totals)
    }

    func testRejectsConflictingAndInvalidBillsWithoutChangingImportedRows() async throws {
        let store = try await openStore()
        _ = try await store.importFinanceCSV(sample)

        let conflicting = """
        transaction_id,date,kind,amount,category
        t001,2026-11-02,income,9000.00,工资
        """
        let conflictingPreview = try await store.preflightFinanceCSV(conflicting)
        XCTAssertFalse(conflictingPreview.canImport)
        XCTAssertNotNil(conflictingPreview.blockingError)
        do {
            _ = try await store.importFinanceCSV(conflicting)
            XCTFail("与已导入交易冲突的账单必须整批拒绝")
        } catch {}
        let original = try await store.financeTransactions(inMonth: "2026-11")
        let t001 = original.first { $0.transactionID == "t001" }
        XCTAssertEqual(t001?.amountCents, 800_000)

        let batchConflict = """
        transaction_id,date,kind,amount,category
        t010,2026-11-08,expense,-10.00,餐饮
        t010,2026-11-09,expense,-20.00,餐饮
        """
        let batchPreview = try await store.preflightFinanceCSV(batchConflict)
        XCTAssertFalse(batchPreview.canImport)
        XCTAssertNotNil(batchPreview.blockingError)
        do {
            _ = try await store.importFinanceCSV(batchConflict)
            XCTFail("同一账单内同 ID 不同内容必须整批拒绝")
        } catch {}
        let afterBatchConflict = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(afterBatchConflict.count, 4)

        let invalid = """
        transaction_id,date,kind,amount,category
        t101,2026-11-02,income,12.345,工资
        t102,2026-11-02,expense,,餐饮
        t103,2026-11-02,refund,-1.00,餐饮
        t104,2026-13-01,expense,-1.00,餐饮
        """
        let invalidPreview = try await store.preflightFinanceCSV(invalid)
        XCTAssertFalse(invalidPreview.canImport)
        XCTAssertEqual(invalidPreview.issues.map(\.line), [2, 3, 4, 5])
        XCTAssertTrue(invalidPreview.issues.allSatisfy { !$0.reason.isEmpty })
        XCTAssertNotEqual(invalidPreview.issues[0].reason, invalidPreview.issues[2].reason)
        do {
            _ = try await store.importFinanceCSV(invalid)
            XCTFail("含非法行的账单必须整批拒绝")
        } catch {}
        let afterInvalid = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(afterInvalid.count, 4)
        XCTAssertNil(afterInvalid.first { $0.transactionID == "t101" })
        XCTAssertNil(FinanceLedger.cents(from: "1,234.56"))
        XCTAssertNil(FinanceLedger.cents(from: "12.345"))
    }

    func testMonthKeyAndSettingsRoundTripMoneyAmounts() async throws {
        let store = try await openStore()

        let november = try XCTUnwrap(TimestampFormatting.monthDate("2026-11"))
        XCTAssertEqual(TimestampFormatting.monthString(november), "2026-11")

        let missing = try await store.financeMonthSettings(month: "2026-11")
        XCTAssertNil(missing)
        try await store.setFinanceMonthSettings(month: "2026-11", budgetCents: 500_000, savingsGoalCents: 1_000_000)
        let savedRow = try await store.financeMonthSettings(month: "2026-11")
        let saved = try XCTUnwrap(savedRow)
        XCTAssertEqual(saved.budgetCents, 500_000)
        XCTAssertEqual(saved.savingsGoalCents, 1_000_000)

        try await store.setFinanceMonthSettings(month: "2026-11", budgetCents: 450_000, savingsGoalCents: nil)
        let updatedRow = try await store.financeMonthSettings(month: "2026-11")
        let updated = try XCTUnwrap(updatedRow)
        XCTAssertEqual(updated.budgetCents, 450_000)
        XCTAssertNil(updated.savingsGoalCents)

        XCTAssertEqual(FinanceLedger.formatAmount(cents: 800_000), "8,000.00")
        XCTAssertEqual(FinanceLedger.formatAmount(cents: -150_000), "-1,500.00")
        XCTAssertEqual(FinanceLedger.formatAmount(cents: 5), "0.05")
        XCTAssertEqual(FinanceLedger.formatAmount(cents: 123_456_789), "1,234,567.89")
        XCTAssertEqual(FinanceLedger.cents(from: "-1200.00"), -120_000)
        XCTAssertEqual(FinanceLedger.cents(from: "0.07"), 7)

        do {
            try await store.setFinanceMonthSettings(month: "2026-13", budgetCents: 1, savingsGoalCents: nil)
            XCTFail("非法月份键必须拒绝")
        } catch {}
    }
}