import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceEntryCandidateChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("voiceos-finance-entry-" + UUID().uuidString)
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

    private func transactionCandidate(_ outcome: FinanceEntryParseOutcome,
                                      file: StaticString = #filePath,
                                      line: UInt = #line) throws -> FinanceTransactionCandidate {
        guard case .candidate(.transaction(let candidate)) = outcome else {
            XCTFail("应生成交易候选，实际 \(outcome)", file: file, line: line)
            throw VoiceOSError("候选类型不符")
        }
        return candidate
    }

    private func balanceCandidate(_ outcome: FinanceEntryParseOutcome,
                                  file: StaticString = #filePath,
                                  line: UInt = #line) throws -> FinanceBalanceCandidate {
        guard case .candidate(.balance(let candidate)) = outcome else {
            XCTFail("应生成余额候选，实际 \(outcome)", file: file, line: line)
            throw VoiceOSError("候选类型不符")
        }
        return candidate
    }

    func testQuickExpenseFromCheckThroughReconciliation() async throws {
        let store = try await openStore()
        let cash = try await store.createFinanceAccount(name: "微信零钱", kind: .cash)
        let fund = try await store.createFinanceAccount(name: "微信零钱通", kind: .cash)
        let bank = try await store.createFinanceAccount(name: "招商银行", kind: .cash)
        let credit = try await store.createFinanceAccount(name: "花呗", kind: .liability)
        let now = try timestamp("2026-12-03T05:30:00Z")
        let day = TimestampFormatting.dayString(now)
        for account in [cash, bank, credit] {
            _ = try await store.recordFinanceBalanceObservation(accountID: account.id, day: day,
                amountCents: 10000, recordedAt: now.addingTimeInterval(-60))
        }
        _ = try await store.recordFinanceBalanceObservation(accountID: fund.id, day: day, amountCents: 0, recordedAt: now)
        let first = try await store.quickExpense("微信买了瓶可乐，三块五。", at: now)
        XCTAssertEqual(first.amountCents, 350)
        XCTAssertEqual(first.purpose, "可乐")
        let viaBank = try await store.quickExpense("微信用招行卡买午饭28元", at: now)
        XCTAssertEqual(viaBank.accountID, bank.id)
        let second = try await store.quickExpense("微信可乐3块5", at: now)
        let third = try await store.quickExpense("花呗买咖啡12元", at: now)
        for item in [first, first, second, third] {
            _ = try await store.confirmFinanceEntryCandidate(.transaction(item))
        }
        let flow = try await store.financeCashFlowInput(asOf: now)
        XCTAssertEqual(flow.openingBalanceCents, 19300)
        let raw = try await store.latestFinanceBalanceObservation(accountID: credit.id)
        let live = try await store.financeLiveBalance(XCTUnwrap(raw), kind: .liability, through: day)
        XCTAssertEqual(live.amountCents, 11200)
        try await store.undoFinanceEntry("voice:" + second.id)
        let csv = "transaction_id,date,kind,amount,category\nbill-1,\(day),expense,-3.50,饮料"
        _ = try await store.importFinanceCSV(csv)
        let pairs = try await store.financeTransactionPairs(status: .suggested)
        _ = try await store.confirmFinancePair(id: XCTUnwrap(pairs.first).id)
        let counted = try await store.financeCountedTransactions(inMonth: String(day.prefix(7)))
        XCTAssertEqual(counted.count, 2)
        _ = try await store.recordFinanceBalanceObservation(accountID: cash.id, day: day,
            amountCents: 9650, recordedAt: now.addingTimeInterval(60))
        let after = try await store.financeCashFlowInput(asOf: now.addingTimeInterval(90))
        XCTAssertEqual(after.openingBalanceCents, 19650)
    }

    func testVoiceLunchMergesIntoExistingSameDaySameAmountExpense() async throws {
        let store = try await openStore()
        let csv = """
        transaction_id,date,kind,amount,category
        bill-lunch,2026-12-02,expense,-28.00,餐饮
        """
        let imported = try await store.importFinanceCSV(csv)
        XCTAssertEqual(imported.insertedCount, 1)

        let outcome = FinanceEntryCandidates.parseVoice(
            "今天午饭花了 28 元",
            referenceDay: "2026-12-02",
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "voice-lunch")
        let candidate = try transactionCandidate(outcome)
        XCTAssertEqual(candidate.source, .voice)
        XCTAssertEqual(candidate.amountCents, 2_800)
        XCTAssertEqual(candidate.kind, .expense)
        XCTAssertEqual(candidate.day, "2026-12-02")
        XCTAssertEqual(candidate.purpose, "午饭")
        XCTAssertTrue(candidate.missingFields.contains(.account))
        XCTAssertEqual(candidate.confidence.amount, .high)
        XCTAssertEqual(candidate.confidence.day, .high)

        let confirmation = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .mergedTransaction(let transactionID, let noteEditID) = confirmation else {
            XCTFail("应汇合到既有账单，实际 \(confirmation)")
            return
        }
        XCTAssertEqual(transactionID, "bill-lunch")
        XCTAssertNotNil(noteEditID)

        let transactions = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertEqual(transactions.count, 1, "汇合不能生成第二条交易")
        XCTAssertEqual(transactions.first?.detail, "午饭")
        let edits = try await store.financeTransactionEdits(transactionID: "bill-lunch")
        let noteEdit = try XCTUnwrap(edits.first { $0.field == .note })
        XCTAssertNil(noteEdit.oldValue)
        XCTAssertEqual(noteEdit.newValue, "午饭")

        let repeated = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .mergedTransaction(let repeatedID, let repeatedEditID) = repeated else {
            XCTFail("重复确认应保持汇合，实际 \(repeated)")
            return
        }
        XCTAssertEqual(repeatedID, "bill-lunch")
        XCTAssertNil(repeatedEditID, "同一补充备注不重复写纠错记录")
        let after = try await store.financeTransactionEdits(transactionID: "bill-lunch")
        XCTAssertEqual(after.filter { $0.field == .note }.count, 1)
    }

    func testBalanceScreenshotCarriesAccountAndDayBeforeWriting() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "招商银行储蓄卡", kind: .cash)
        let text = """
        招商银行储蓄卡
        可用余额 ¥12,345.67
        2026-12-02 09:00
        """
        let accounts = try await store.financeAccounts()
        let outcome = FinanceEntryCandidates.parseScreenshot(
            text,
            kind: .balance,
            referenceDay: "2026-12-02",
            accounts: accounts,
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "shot-balance")
        let candidate = try balanceCandidate(outcome)
        XCTAssertEqual(candidate.accountID, account.id)
        XCTAssertEqual(candidate.accountHint, "招商银行储蓄卡")
        XCTAssertEqual(candidate.amountCents, 1_234_567)
        XCTAssertEqual(candidate.day, "2026-12-02")
        XCTAssertTrue(candidate.missingFields.isEmpty)

        let auto = FinanceEntryCandidates.parseScreenshot(
            text,
            referenceDay: "2026-12-02",
            accounts: accounts,
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "shot-auto")
        XCTAssertEqual(try balanceCandidate(auto).accountID, account.id)

        let confirmation = try await store.confirmFinanceEntryCandidate(.balance(candidate))
        guard case .balanceRecorded(let accountID, let observationID) = confirmation else {
            XCTFail("应写入余额观测，实际 \(confirmation)")
            return
        }
        XCTAssertEqual(accountID, account.id)
        let latestValue = try await store.latestFinanceBalanceObservation(accountID: account.id)
        let latest = try XCTUnwrap(latestValue)
        XCTAssertEqual(latest.id, observationID)
        XCTAssertEqual(latest.amountCents, 1_234_567)
        XCTAssertEqual(latest.day, "2026-12-02")
        XCTAssertEqual(latest.source, .imported)
    }

    func testBalanceScreenshotMissingAccountAndDayStaysExplicitAndCorrectable() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "现金钱包", kind: .cash)
        let outcome = FinanceEntryCandidates.parseScreenshot(
            "可用余额 100.00",
            kind: .balance,
            referenceDay: "2026-12-02",
            accounts: try await store.financeAccounts(),
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "shot-missing")
        let candidate = try balanceCandidate(outcome)
        XCTAssertNil(candidate.accountID)
        XCTAssertNil(candidate.day)
        XCTAssertEqual(candidate.missingFields, [.account, .day])

        do {
            try await store.confirmFinanceEntryCandidate(.balance(candidate))
            XCTFail("缺少账户与日期不能写余额")
        } catch {
            let message = (error as? VoiceOSError)?.message ?? ""
            XCTAssertTrue(message.contains("账户"))
            XCTAssertTrue(message.contains("日期"))
        }
        let none = try await store.latestFinanceBalanceObservation(accountID: account.id)
        XCTAssertNil(none)

        var corrected = candidate
        corrected.accountID = account.id
        corrected.day = "2026-12-02"
        let confirmation = try await store.confirmFinanceEntryCandidate(.balance(corrected))
        guard case .balanceRecorded(let accountID, _) = confirmation else {
            XCTFail("修正后应写入余额观测，实际 \(confirmation)")
            return
        }
        XCTAssertEqual(accountID, account.id)
        let latestValue = try await store.latestFinanceBalanceObservation(accountID: account.id)
        let latest = try XCTUnwrap(latestValue)
        XCTAssertEqual(latest.amountCents, 10_000)
        XCTAssertEqual(latest.source, .imported)
    }

    func testCorrectedVoiceCandidateWritesNewLedgerTransaction() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "零钱", kind: .cash)
        let outcome = FinanceEntryCandidates.parseVoice(
            "昨天晚饭花了 45 元",
            referenceDay: "2026-12-02",
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "voice-dinner")
        var candidate = try transactionCandidate(outcome)
        XCTAssertEqual(candidate.day, "2026-12-01")
        candidate.accountID = account.id
        candidate.purpose = "晚饭（和朋友）"
        candidate.note = "AA"
        candidate.amountCents = 4_500

        let confirmation = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .createdTransaction(let transactionID) = confirmation else {
            XCTFail("应写入新交易，实际 \(confirmation)")
            return
        }
        XCTAssertEqual(transactionID, "voice:voice-dinner")

        let transactions = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertEqual(transactions.count, 1)
        let stored = try XCTUnwrap(transactions.first)
        XCTAssertEqual(stored.transactionID, transactionID)
        XCTAssertEqual(stored.day, "2026-12-01")
        XCTAssertEqual(stored.kind, .expense)
        XCTAssertEqual(stored.amountCents, -4_500)
        XCTAssertEqual(stored.category, "晚饭（和朋友）")
        XCTAssertEqual(stored.detail, "AA")

        let repeated = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .createdTransaction(let repeatedID) = repeated else {
            XCTFail("重复确认应幂等返回同一交易，实际 \(repeated)")
            return
        }
        XCTAssertEqual(repeatedID, transactionID)
        let afterRepeat = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertEqual(afterRepeat.count, 1)
    }

    func testConsumptionScreenshotParsesMerchantAmountAndDay() async throws {
        let store = try await openStore()
        let text = """
        支付成功
        商户：星巴克咖啡
        金额：28.00 元
        2026-12-02 10:30
        """
        let outcome = FinanceEntryCandidates.parseScreenshot(
            text,
            referenceDay: "2026-12-02",
            accounts: try await store.financeAccounts(),
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "shot-receipt")
        let candidate = try transactionCandidate(outcome)
        XCTAssertEqual(candidate.source, .screenshot)
        XCTAssertEqual(candidate.kind, .expense)
        XCTAssertEqual(candidate.amountCents, 2_800)
        XCTAssertEqual(candidate.day, "2026-12-02")
        XCTAssertEqual(candidate.purpose, "星巴克咖啡")
        XCTAssertEqual(candidate.confidence.purpose, .high)
        XCTAssertNil(candidate.accountID)

        let confirmation = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .createdTransaction(let transactionID) = confirmation else {
            XCTFail("应写入新交易，实际 \(confirmation)")
            return
        }
        XCTAssertEqual(transactionID, "screenshot:shot-receipt")
        let storedRows = try await store.financeTransactions(inMonth: "2026-12")
        let stored = try XCTUnwrap(storedRows.first)
        XCTAssertEqual(stored.transactionID, transactionID)
        XCTAssertEqual(stored.kind, .expense)
        XCTAssertEqual(stored.amountCents, -2_800)
        XCTAssertEqual(stored.category, "星巴克咖啡")
    }

    func testRecurringCandidatesRouteToF06DraftsWithoutLedgerWrites() async throws {
        let store = try await openStore()
        let salaryOutcome = FinanceEntryCandidates.parseVoice(
            "今天工资到账 8000 元",
            referenceDay: "2026-12-02",
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "voice-salary")
        let salary = try transactionCandidate(salaryOutcome)
        XCTAssertEqual(salary.kind, .income)
        XCTAssertEqual(salary.purpose, "工资")
        XCTAssertEqual(salary.recurringKindHint, .salary)

        let salaryConfirmation = try await store.confirmFinanceEntryCandidate(.transaction(salary))
        guard case .recurring(let salaryDraft) = salaryConfirmation else {
            XCTFail("工资候选应生成周期款项草稿，实际 \(salaryConfirmation)")
            return
        }
        XCTAssertEqual(salaryDraft.name, "工资")
        XCTAssertEqual(salaryDraft.kind, .salary)
        XCTAssertEqual(salaryDraft.direction, .income)
        XCTAssertEqual(salaryDraft.amountCents, 800_000)
        XCTAssertEqual(salaryDraft.dayOfMonth, 2)
        XCTAssertEqual(salaryDraft.startDay, "2026-12-02")

        let rentOutcome = FinanceEntryCandidates.parseVoice(
            "今天房租 3200 元",
            referenceDay: "2026-12-02",
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "voice-rent")
        let rent = try transactionCandidate(rentOutcome)
        XCTAssertEqual(rent.kind, .expense, "没有收支动词时按周期款项方向推导")
        XCTAssertEqual(rent.purpose, "房租")
        XCTAssertEqual(rent.recurringKindHint, .rent)
        let rentConfirmation = try await store.confirmFinanceEntryCandidate(.transaction(rent))
        guard case .recurring(let rentDraft) = rentConfirmation else {
            XCTFail("房租候选应生成周期款项草稿，实际 \(rentConfirmation)")
            return
        }
        XCTAssertEqual(rentDraft.kind, .rent)
        XCTAssertEqual(rentDraft.direction, .expense)
        XCTAssertEqual(rentDraft.amountCents, 320_000)

        let ledger = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertTrue(ledger.isEmpty, "周期款项候选不能写普通交易")
        let events = try await store.financeRecurringEvents()
        XCTAssertTrue(events.isEmpty, "确认只生成草稿，由 F06 创建周期款项")

        let created = try await store.createFinanceRecurringEvent(salaryDraft)
        let readBack = try await store.financeRecurringEvent(id: created.id)
        XCTAssertEqual(readBack?.kind, .salary)
    }

    func testTransferCandidateNeedsDirectionBeforeWriting() async throws {
        let store = try await openStore()
        let outcome = FinanceEntryCandidates.parseVoice(
            "转账 500 元",
            referenceDay: "2026-12-02",
            now: try timestamp("2026-12-02T12:00:00Z"),
            id: "voice-transfer")
        var candidate = try transactionCandidate(outcome)
        XCTAssertEqual(candidate.kind, .transfer)
        XCTAssertNil(candidate.transferDirection)
        XCTAssertTrue(candidate.missingFields.contains(.day))
        candidate.day = "2026-12-02"

        do {
            try await store.confirmFinanceEntryCandidate(.transaction(candidate))
            XCTFail("缺少转账方向不能写入")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "请先确认转账方向")
        }
        let ledger = try await store.financeTransactions(inMonth: "2026-12")
        XCTAssertTrue(ledger.isEmpty)

        candidate.transferDirection = .outgoing
        let confirmation = try await store.confirmFinanceEntryCandidate(.transaction(candidate))
        guard case .createdTransaction(let transactionID) = confirmation else {
            XCTFail("补全方向后应写入交易，实际 \(confirmation)")
            return
        }
        let storedRows = try await store.financeTransactions(inMonth: "2026-12")
        let stored = try XCTUnwrap(storedRows.first)
        XCTAssertEqual(stored.transactionID, transactionID)
        XCTAssertEqual(stored.kind, .transfer)
        XCTAssertEqual(stored.amountCents, -50_000)
    }

    func testParseFailuresReturnStructuredReasons() throws {
        let empty = FinanceEntryCandidates.parseVoice("   ", referenceDay: "2026-12-02")
        guard case .failure(let emptyFailure) = empty else {
            XCTFail("空文字应返回结构化失败，实际 \(empty)")
            return
        }
        XCTAssertEqual(emptyFailure.source, .voice)
        XCTAssertEqual(emptyFailure.issues, [.emptyText])

        let missing = FinanceEntryCandidates.parseVoice("今天天气不错", referenceDay: "2026-12-02")
        guard case .failure(let missingFailure) = missing else {
            XCTFail("没有金额应返回结构化失败，实际 \(missing)")
            return
        }
        XCTAssertEqual(missingFailure.issues, [.amountMissing])

        let undirected = FinanceEntryCandidates.parseVoice("28 元", referenceDay: "2026-12-02")
        guard case .failure(let undirectedFailure) = undirected else {
            XCTFail("没有收支方向应返回结构化失败，实际 \(undirected)")
            return
        }
        XCTAssertEqual(undirectedFailure.issues, [.kindUndetermined])

        let badReference = FinanceEntryCandidates.parseVoice(
            "今天午饭花了 28 元", referenceDay: "2026-13-01")
        guard case .failure(let referenceFailure) = badReference else {
            XCTFail("非法参考日应返回结构化失败，实际 \(badReference)")
            return
        }
        XCTAssertEqual(referenceFailure.issues, [.referenceDayInvalid("2026-13-01")])

        let unknownShot = FinanceEntryCandidates.parseScreenshot(
            "一段没有数字的文字", referenceDay: "2026-12-02")
        guard case .failure(let shotFailure) = unknownShot else {
            XCTFail("无法识别的截图应返回结构化失败，实际 \(unknownShot)")
            return
        }
        XCTAssertEqual(shotFailure.issues, [.unrecognizedScreenshot])
        XCTAssertEqual(shotFailure.source, .screenshot)
    }
}