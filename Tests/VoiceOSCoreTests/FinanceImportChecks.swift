import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceImportChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-import-" + UUID().uuidString)
        root = base.appendingPathComponent("library")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: base) }

    private func openStore(_ directory: URL? = nil) async throws -> VoiceOSStore {
        let store = try VoiceOSStore(root: directory ?? root, inspector: NativeMediaInspector())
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

    func testReimportKeepsEditedCategoryAndFillsDetail() async throws {
        let store = try await openStore()
        let first = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 15:00:00,餐饮,支出,70.00,交易成功,order-a
        """
        let firstResult = try await store.importFinanceCSV(first)
        XCTAssertEqual(firstResult.insertedCount, 1)

        let firstEdit = try await store.setFinanceTransactionCategory(transactionID: "alipay:order-a", category: "外卖")
        let categoryEdit = try XCTUnwrap(firstEdit)
        XCTAssertEqual(categoryEdit.oldValue, "餐饮")
        XCTAssertEqual(categoryEdit.newValue, "外卖")
        let secondEdit = try await store.setFinanceTransactionCategory(transactionID: "alipay:order-a", category: "咖啡")
        let coffeeEdit = try XCTUnwrap(secondEdit)
        XCTAssertEqual(coffeeEdit.oldValue, "外卖")
        XCTAssertEqual(coffeeEdit.newValue, "咖啡")

        let reimport = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号,商品说明
        2026-11-12 15:00:00,交通,支出,70.00,交易成功,order-a,午餐
        """
        let preview = try await store.preflightFinanceCSV(reimport)
        XCTAssertTrue(preview.canImport)
        XCTAssertEqual(preview.importableCount, 0)
        XCTAssertEqual(preview.duplicateCount, 1)
        let reimportResult = try await store.importFinanceCSV(reimport)
        XCTAssertEqual(reimportResult.insertedCount, 0)
        XCTAssertEqual(reimportResult.duplicateCount, 1)

        let transactions = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(transactions.count, 1)
        let stored = try XCTUnwrap(transactions.first)
        XCTAssertEqual(stored.category, "咖啡")
        XCTAssertEqual(stored.detail, "午餐")

        let noteEdit = try await store.setFinanceTransactionNote(transactionID: "alipay:order-a", note: "自定备注")
        let note = try XCTUnwrap(noteEdit)
        XCTAssertEqual(note.oldValue, "午餐")
        XCTAssertEqual(note.newValue, "自定备注")

        let third = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号,商品说明
        2026-11-12 15:00:00,交通,支出,70.00,交易成功,order-a,晚餐
        """
        _ = try await store.importFinanceCSV(third)
        let afterNote = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(afterNote.first?.detail, "自定备注")

        let edits = try await store.financeTransactionEdits(transactionID: "alipay:order-a")
        let categoryEdits = edits.filter { $0.field == .category }
        XCTAssertEqual(Set(categoryEdits.compactMap(\.oldValue)), ["餐饮", "外卖"])
        XCTAssertEqual(Set(categoryEdits.compactMap(\.newValue)), ["外卖", "咖啡"])
        let noteEdits = edits.filter { $0.field == .note }
        XCTAssertEqual(noteEdits.count, 1)
        XCTAssertEqual(noteEdits.first?.oldValue, "午餐")
        XCTAssertEqual(noteEdits.first?.newValue, "自定备注")
    }

    func testSameAmountDifferentOrdersBothCount() async throws {
        let store = try await openStore()
        let csv = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 09:00:00,餐饮,支出,70.00,交易成功,amount-1
        2026-11-12 20:00:00,餐饮,支出,70.00,交易成功,amount-2
        """
        let result = try await store.importFinanceCSV(csv)
        XCTAssertEqual(result.insertedCount, 2)
        let transactions = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(transactions.map(\.transactionID), ["alipay:amount-1", "alipay:amount-2"])
        let totals = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totals.expenseCents, -14_000)
        let pairs = try await store.financeTransactionPairs()
        XCTAssertTrue(pairs.isEmpty)

        let reimport = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 09:00:00,交通,支出,70.00,交易成功,amount-1
        """
        let reimportResult = try await store.importFinanceCSV(reimport)
        XCTAssertEqual(reimportResult.insertedCount, 0)
        XCTAssertEqual(reimportResult.duplicateCount, 1)
        let after = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(after.first { $0.transactionID == "alipay:amount-1" }?.category, "餐饮")
    }

    func testPairSuggestionsConfirmOwnTransferAndRejectKeepsRecords() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: cash.id, day: "2026-11-10", amountCents: 1_000_000,
                                                        recordedAt: timestamp("2026-11-10T12:00:00Z"))
        let beforeAccounts = try await store.financeAccounts()
        let beforeLatest = try await latestByAccount(store)
        let beforeNetWorth = FinanceNetWorth.breakdown(accounts: beforeAccounts, latest: beforeLatest)

        let withdrawal = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-10 10:00:00,提现,支出,500.00,交易成功,withdraw-1
        """
        _ = try await store.importFinanceCSV(withdrawal)
        let topup = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号
        2026-11-10 10:05:00,零钱充值,收入,500.00,支付成功,topup-1
        """
        let preview = try await store.preflightFinanceCSV(topup)
        XCTAssertTrue(preview.canImport)
        XCTAssertEqual(preview.pairSuggestions.count, 1)
        let suggestion = try XCTUnwrap(preview.pairSuggestions.first)
        XCTAssertEqual(suggestion.kind, .ownTransfer)
        XCTAssertTrue(suggestion.evidence.contains("转账"))
        _ = try await store.importFinanceCSV(topup)

        let pairs = try await store.financeTransactionPairs()
        let pair = try XCTUnwrap(pairs.first)
        XCTAssertEqual(pair.kind, .ownTransfer)
        XCTAssertEqual(pair.status, .suggested)
        let totalsBefore = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totalsBefore.incomeCents, 0)
        XCTAssertEqual(totalsBefore.expenseCents, 0)

        let confirmed = try await store.confirmFinancePair(id: pair.id)
        XCTAssertEqual(confirmed.status, .confirmed)
        XCTAssertNotNil(confirmed.decidedAt)
        let repeated = try await store.confirmFinancePair(id: pair.id)
        XCTAssertEqual(repeated, confirmed)
        let totalsAfter = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totalsAfter, totalsBefore)
        let transactions = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(transactions.map(\.kind), [.transfer, .transfer])
        let afterAccounts = try await store.financeAccounts()
        let afterLatest = try await latestByAccount(store)
        XCTAssertEqual(FinanceNetWorth.breakdown(accounts: afterAccounts, latest: afterLatest), beforeNetWorth)

        let alipayExpense = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 09:00:00,餐饮,支出,70.00,交易成功,reject-a
        """
        let wechatExpense = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号
        2026-11-13 09:00:00,商户消费,支出,70.00,支付成功,reject-b
        """
        _ = try await store.importFinanceCSV(alipayExpense)
        _ = try await store.importFinanceCSV(wechatExpense)
        let suggested = try await store.financeTransactionPairs(status: .suggested)
        let expensePair = try XCTUnwrap(suggested.first { $0.kind == .samePurchase })
        let rejected = try await store.rejectFinancePair(id: expensePair.id)
        XCTAssertEqual(rejected.status, .rejected)
        XCTAssertNotNil(rejected.decidedAt)
        let records = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertNotNil(records.first { $0.transactionID == "alipay:reject-a" })
        XCTAssertNotNil(records.first { $0.transactionID == "wechat:reject-b" })
        do {
            _ = try await store.confirmFinancePair(id: rejected.id)
            XCTFail("已拒绝的配对不能确认")
        } catch {}
    }

    func testReimportAfterConfirmingOwnTransferKeepsOriginalStatementRecognizable() async throws {
        let store = try await openStore()
        let withdrawal = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-10 10:00:00,提现,支出,500.00,交易成功,withdraw-reimport
        """
        let incoming = """
        transaction_id,date,kind,amount,category
        bank-incoming,2026-11-10,income,500.00,入账
        """
        _ = try await store.importFinanceCSV(withdrawal)
        _ = try await store.importFinanceCSV(incoming)
        let review = try await store.financePendingPairReviews().first
        let pair = try XCTUnwrap(review)
        XCTAssertEqual(pair.first.transaction.amountCents, -50_000)
        XCTAssertEqual(pair.second.transaction.kind, .income)
        XCTAssertEqual(pair.pair.kind, .ownTransfer)
        _ = try await store.confirmFinancePair(id: pair.id)

        let duplicate = try await store.importFinanceCSV(incoming)
        XCTAssertEqual(duplicate.insertedCount, 0)
        XCTAssertEqual(duplicate.duplicateCount, 1)
        let totals = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(totals.incomeCents, 0)
        let changedAmount = try await store.preflightFinanceCSV(incoming.replacingOccurrences(of: "500.00", with: "510.00"))
        XCTAssertFalse(changedAmount.canImport)
    }

    func testConfirmingSamePurchaseCountsExpenseOnce() async throws {
        let store = try await openStore()
        let alipay = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 15:00:00,餐饮,支出,70.00,交易成功,purchase-a
        """
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号
        2026-11-13 12:00:00,餐饮,支出,70.00,支付成功,purchase-b
        """
        _ = try await store.importFinanceCSV(alipay)
        let preview = try await store.preflightFinanceCSV(wechat)
        let suggestion = try XCTUnwrap(preview.pairSuggestions.first)
        XCTAssertEqual(suggestion.kind, .samePurchase)
        XCTAssertTrue(suggestion.evidence.contains("双平台"))
        _ = try await store.importFinanceCSV(wechat)
        let pairs = try await store.financeTransactionPairs()
        let pair = try XCTUnwrap(pairs.first)
        XCTAssertEqual(pair.firstTransactionID, "alipay:purchase-a")
        XCTAssertEqual(pair.secondTransactionID, "wechat:purchase-b")

        let before = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(before.expenseCents, -14_000)
        _ = try await store.confirmFinancePair(id: pair.id)
        let after = try await store.financeMonthlyTotals(inMonth: "2026-11")
        XCTAssertEqual(after.expenseCents, -7_000)
        let records = try await store.financeTransactions(inMonth: "2026-11")
        XCTAssertEqual(records.count, 2)
        let review = try await store.financeReviewSnapshot(month: "2026-11")
        let dining = review.categories.first { $0.name == "餐饮" }
        XCTAssertEqual(dining?.expenseCents, -7_000)
        let drilldown = try await store.financeTransactionRecords(inMonth: "2026-11")
        XCTAssertEqual(drilldown.filter { $0.pair?.status == .confirmed }.count, 2)
    }

    func testDrilldownByMonthAndCategoryReturnsOriginalRecords() async throws {
        let store = try await openStore()
        let generic = """
        transaction_id,date,kind,amount,category
        manual-1,2026-11-15,expense,-10.00,餐饮
        """
        let alipay = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-12 09:00:00,餐饮,支出,70.00,交易成功,drill-a
        2026-11-14 09:00:00,交通,支出,30.00,交易成功,drill-b
        """
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号
        2026-11-13 09:00:00,餐饮,支出,70.00,支付成功,drill-c
        """
        _ = try await store.importFinanceCSV(generic)
        _ = try await store.importFinanceCSV(alipay)
        _ = try await store.importFinanceCSV(wechat)

        let dining = try await store.financeTransactionRecords(inMonth: "2026-11", category: "餐饮")
        XCTAssertEqual(Set(dining.map(\.transaction.transactionID)),
                       Set(["manual-1", "alipay:drill-a", "wechat:drill-c"]))
        XCTAssertEqual(dining.first { $0.transaction.transactionID == "alipay:drill-a" }?.channel, .alipay)
        XCTAssertEqual(dining.first { $0.transaction.transactionID == "wechat:drill-c" }?.channel, .wechat)
        XCTAssertEqual(dining.first { $0.transaction.transactionID == "manual-1" }?.channel, .genericCSV)
        let alipayRecord = try XCTUnwrap(dining.first { $0.transaction.transactionID == "alipay:drill-a" })
        XCTAssertEqual(alipayRecord.pair?.status, .suggested)

        let transport = try await store.financeTransactionRecords(inMonth: "2026-11", category: "交通")
        XCTAssertEqual(transport.map(\.transaction.transactionID), ["alipay:drill-b"])
        let december = try await store.financeTransactionRecords(inMonth: "2026-12")
        XCTAssertTrue(december.isEmpty)
    }

    func testPairWindowIsAdjustable() async throws {
        let store = try await openStore()
        let alipay = """
        交易时间,交易分类,收/支,金额,交易状态,交易订单号
        2026-11-10 09:00:00,餐饮,支出,70.00,交易成功,window-a
        """
        _ = try await store.importFinanceCSV(alipay)
        let wechat = """
        交易时间,交易类型,收/支,金额(元),当前状态,交易单号
        2026-11-12 09:00:00,商户消费,支出,70.00,支付成功,window-b
        """
        let narrow = try await store.preflightFinanceCSV(wechat, pairWindowDays: 1)
        XCTAssertTrue(narrow.pairSuggestions.isEmpty)
        let wide = try await store.preflightFinanceCSV(wechat, pairWindowDays: 2)
        XCTAssertEqual(wide.pairSuggestions.count, 1)
        do {
            _ = try await store.preflightFinanceCSV(wechat, pairWindowDays: 31)
            XCTFail("配对时间窗超出范围必须拒绝")
        } catch {}
    }

    func testSchema86MigrationAddsCorrectionTablesAndChannel() async throws {
        let store = try await openStore()
        let csv = """
        transaction_id,date,kind,amount,category
        legacy-1,2026-11-02,expense,-12.00,餐饮
        """
        _ = try await store.importFinanceCSV(csv)
        let db = await store.db
        try db.execute("DROP TABLE finance_transaction_edits")
        try db.execute("DROP TABLE finance_transaction_pairs")
        try db.execute("ALTER TABLE finance_transactions RENAME TO finance_transactions_pre_f03")
        try db.execute("""
        CREATE TABLE finance_transactions (
          id INTEGER PRIMARY KEY,
          transaction_id TEXT NOT NULL UNIQUE,
          day TEXT NOT NULL,
          kind TEXT NOT NULL,
          amount_cents INTEGER NOT NULL,
          category TEXT NOT NULL,
          imported_at TEXT NOT NULL,
          detail TEXT,
          original_transaction_id TEXT,
          CHECK((kind IN ('income','refund') AND amount_cents>0)
             OR (kind='expense' AND amount_cents<0)
             OR (kind='transfer' AND amount_cents<>0))
        )
        """)
        try db.execute("""
        INSERT INTO finance_transactions(id,transaction_id,day,kind,amount_cents,category,imported_at,detail,original_transaction_id)
        SELECT id,transaction_id,day,kind,amount_cents,category,imported_at,detail,original_transaction_id
        FROM finance_transactions_pre_f03
        """)
        try db.execute("DROP TABLE finance_transactions_pre_f03")
        try db.execute("CREATE INDEX finance_transactions_day ON finance_transactions(day)")
        try db.execute("PRAGMA user_version=86")

        let databaseURL = root.appendingPathComponent("voiceos.sqlite")
        let migrated = try Database(databaseURL)
        XCTAssertEqual(try migrated.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        let columns = try migrated.query("PRAGMA table_info(finance_transactions)").compactMap { $0["name"] }
        XCTAssertEqual(columns.filter { $0 == "channel" }.count, 1)
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM finance_transactions WHERE channel=''").first?["n"], "1")
        XCTAssertEqual(try migrated.query("SELECT count(*) AS n FROM sqlite_master WHERE type='table' AND name IN ('finance_transaction_edits','finance_transaction_pairs')").first?["n"], "2")

        try migrated.execute("PRAGMA user_version=86")
        let replayed = try Database(databaseURL)
        XCTAssertEqual(try replayed.query("PRAGMA user_version").first?["user_version"], String(Database.schemaVersion))
        let replayedColumns = try replayed.query("PRAGMA table_info(finance_transactions)").compactMap { $0["name"] }
        XCTAssertEqual(replayedColumns.filter { $0 == "channel" }.count, 1)
        XCTAssertEqual(try replayed.query("SELECT count(*) AS n FROM finance_transactions").first?["n"], "1")
    }
}