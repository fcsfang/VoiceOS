import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceRecurringEventChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-recurring-" + UUID().uuidString)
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

    private func draft(name: String = "款项", kind: FinanceRecurringEventKind = .other,
                       direction: FinanceEventDirection = .expense, amountCents: Int64 = 10_000,
                       currency: String = "CNY", dayOfMonth: Int = 1,
                       startDay: String = "2026-01-01", endDay: String? = nil,
                       accountID: String? = nil, boundBillID: String? = nil,
                       source: FinanceEventSource = .manual) -> FinanceRecurringEventDraft {
        FinanceRecurringEventDraft(name: name, kind: kind, direction: direction,
                                   amountCents: amountCents, currency: currency,
                                   dayOfMonth: dayOfMonth, startDay: startDay, endDay: endDay,
                                   accountID: accountID, boundBillID: boundBillID, source: source)
    }

    private func assertEventError(_ message: String,
                                  file: StaticString = #filePath, line: UInt = #line,
                                  _ operation: () async throws -> Void) async {
        do {
            try await operation()
            XCTFail("应拒绝：\(message)", file: file, line: line)
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, message, file: file, line: line)
        }
    }

    func testRecurringEventCRUDValidatesAndPersists() async throws {
        var rentID = ""
        var pausedID = ""
        var otherID = ""
        do {
            let store = try await openStore()
            let salary = try await store.createFinanceRecurringEvent(draft(
                name: "工资", kind: .salary, direction: .income, amountCents: 800_000, dayOfMonth: 10))
            let rent = try await store.createFinanceRecurringEvent(draft(
                name: "房租", kind: .rent, amountCents: 320_000, dayOfMonth: 22))
            let subscription = try await store.createFinanceRecurringEvent(draft(
                name: "订阅", kind: .subscription, amountCents: 3_000, dayOfMonth: 5))
            let repayment = try await store.createFinanceRecurringEvent(draft(
                name: "房贷还款", kind: .repayment, amountCents: 900_000, dayOfMonth: 16))
            let other = try await store.createFinanceRecurringEvent(draft(
                name: "其他", kind: .other, amountCents: 1_000, dayOfMonth: 1))
            rentID = rent.id
            pausedID = subscription.id
            otherID = other.id
            for event in [salary, rent, subscription, repayment, other] {
                let readBack = try await store.financeRecurringEvent(id: event.id)
                XCTAssertEqual(readBack, event)
            }

            let updated = try await store.updateFinanceRecurringEvent(id: rent.id, draft(
                name: "房租（含物业）", kind: .rent, amountCents: 330_000, dayOfMonth: 23,
                endDay: "2027-12-31", boundBillID: "bill-rent", source: .plan))
            XCTAssertEqual(updated.id, rent.id)
            XCTAssertEqual(updated.name, "房租（含物业）")
            XCTAssertEqual(updated.amountCents, 330_000)
            XCTAssertEqual(updated.dayOfMonth, 23)
            XCTAssertEqual(updated.endDay, "2027-12-31")
            XCTAssertEqual(updated.source, .plan)
            XCTAssertEqual(updated.status, .active)

            let paused = try await store.setFinanceRecurringEventStatus(id: subscription.id, status: .paused)
            XCTAssertEqual(paused.status, .paused)
            let pausedAgain = try await store.setFinanceRecurringEventStatus(id: subscription.id, status: .paused)
            XCTAssertEqual(pausedAgain, paused, "相同状态幂等返回当前行")

            let listed = try await store.financeRecurringEvents()
            XCTAssertEqual(listed.map(\.id), [other.id, salary.id, repayment.id, rent.id, subscription.id],
                           "active 在前，再按每月日期、名称、标识排序")

            let deleted = try await store.deleteFinanceRecurringEvent(id: other.id)
            XCTAssertEqual(deleted, other)
            await assertEventError("周期款项不存在") {
                _ = try await store.deleteFinanceRecurringEvent(id: other.id)
            }

            await assertEventError("款项金额必须为正整数分") {
                _ = try await store.createFinanceRecurringEvent(self.draft(amountCents: 0))
            }
            await assertEventError("款项金额必须为正整数分") {
                _ = try await store.createFinanceRecurringEvent(self.draft(amountCents: -1))
            }
            await assertEventError("每月日期须在 1 到 31 之间") {
                _ = try await store.createFinanceRecurringEvent(self.draft(dayOfMonth: 0))
            }
            await assertEventError("每月日期须在 1 到 31 之间") {
                _ = try await store.createFinanceRecurringEvent(self.draft(dayOfMonth: 32))
            }
            await assertEventError("开始日期不合法（应为 YYYY-MM-DD）") {
                _ = try await store.createFinanceRecurringEvent(self.draft(startDay: "2026-02-30"))
            }
            await assertEventError("结束日期不合法（应为 YYYY-MM-DD）") {
                _ = try await store.createFinanceRecurringEvent(self.draft(endDay: "2026-13-01"))
            }
            await assertEventError("结束日期不能早于开始日期") {
                _ = try await store.createFinanceRecurringEvent(
                    self.draft(startDay: "2026-02-01", endDay: "2026-01-31"))
            }
            await assertEventError("请输入款项名称") {
                _ = try await store.createFinanceRecurringEvent(self.draft(name: "   "))
            }
            await assertEventError("币种不合法（应为三位字母代码）") {
                _ = try await store.createFinanceRecurringEvent(self.draft(currency: "RMB1"))
            }
            await assertEventError("账户不存在") {
                _ = try await store.createFinanceRecurringEvent(self.draft(accountID: "missing-account"))
            }
            let archived = try await store.createFinanceAccount(name: "旧卡", kind: .cash)
            try await store.archiveFinanceAccount(id: archived.id)
            await assertEventError("账户已归档，不能绑定周期款项") {
                _ = try await store.createFinanceRecurringEvent(self.draft(accountID: archived.id))
            }
            let usd = try await store.createFinanceAccount(name: "美元卡", kind: .cash, currency: "USD")
            await assertEventError("账户币种与款项币种不一致") {
                _ = try await store.createFinanceRecurringEvent(self.draft(accountID: usd.id))
            }
            let cnyAccount = try await store.createFinanceAccount(name: "绑定卡", kind: .cash, currency: "CNY")
            let boundEvent = try await store.createFinanceRecurringEvent(
                self.draft(name: "绑定款项", accountID: cnyAccount.id))
            XCTAssertEqual(boundEvent.accountID, cnyAccount.id)
        }

        let reopened = try await openStore()
        let reopenedRent = try await reopened.financeRecurringEvent(id: rentID)
        XCTAssertEqual(reopenedRent?.name, "房租（含物业）")
        XCTAssertEqual(reopenedRent?.dayOfMonth, 23)
        let reopenedPaused = try await reopened.financeRecurringEvent(id: pausedID)
        XCTAssertEqual(reopenedPaused?.status, .paused)
        let deletedLookup = try await reopened.financeRecurringEvent(id: otherID)
        XCTAssertNil(deletedLookup, "硬删除后重开仍不存在")
    }

    func testBoundBillIDIsUniqueAcrossEvents() async throws {
        let store = try await openStore()
        let original = try await store.createFinanceRecurringEvent(draft(
            name: "房租", kind: .rent, dayOfMonth: 22, boundBillID: "bill-x"))
        await assertEventError("该账单已绑定周期款项") {
            _ = try await store.createFinanceRecurringEvent(self.draft(name: "重复", boundBillID: "bill-x"))
        }
        let other = try await store.createFinanceRecurringEvent(draft(name: "水费", dayOfMonth: 5))
        await assertEventError("该账单已绑定周期款项") {
            _ = try await store.updateFinanceRecurringEvent(
                id: other.id, self.draft(name: "水费", dayOfMonth: 5, boundBillID: "bill-x"))
        }
        let rebound = try await store.updateFinanceRecurringEvent(id: original.id, draft(
            name: "房租", kind: .rent, dayOfMonth: 22, boundBillID: "bill-x"))
        XCTAssertEqual(rebound.boundBillID, "bill-x", "编辑自身不触发唯一性冲突")
    }

    func testPausedEventLeavesForecastAndRemainsListed() async throws {
        let store = try await openStore()
        let account = try await store.createFinanceAccount(name: "工资卡", kind: .cash)
        try await store.recordFinanceBalanceObservation(accountID: account.id, day: "2026-12-02",
                                                        amountCents: 1_000_000,
                                                        recordedAt: timestamp("2026-12-02T09:00:00Z"))
        let event = try await store.createFinanceRecurringEvent(draft(
            name: "订阅", kind: .subscription, amountCents: 3_000, dayOfMonth: 5))
        _ = try await store.setFinanceRecurringEventStatus(id: event.id, status: .paused)
        let zone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let input = try await store.financeCashFlowInput(currency: "CNY", horizon: .month,
                                                         asOf: timestamp("2026-12-02T12:00:00Z"),
                                                         timeZone: zone)
        XCTAssertFalse(input.events.contains { $0.id == event.id })
        let listed = try await store.financeRecurringEvents()
        XCTAssertEqual(listed.first { $0.id == event.id }?.status, .paused)
    }
}