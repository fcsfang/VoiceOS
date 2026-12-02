import XCTest
import Foundation
@testable import VoiceOSCore
import VoiceOSPlatform

final class FinanceBillReminderChecks: XCTestCase {
    private var base: URL!
    private var root: URL!

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("voiceos-finance-bill-reminder-" + UUID().uuidString)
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

    private func createTask(_ store: VoiceOSStore, title: String) async throws -> ActionRecord {
        let source = try await store.recordUserExpression("需要核对的内容。")
        let context = try await store.prepareLocalTranscriptContext(sourceIDs: [source])
        let references = context.sources.map {
            ClaimReference(sourceID: $0.sourceID, transcriptVersionID: $0.transcriptVersionID,
                           spanID: $0.spans[0].id)
        }
        let quote = try XCTUnwrap(context.sources.first?.text)
        let claimIDs = try await store.importOrganizedClaims(context: context, proposals: [
            .init(statement: title, ownership: .userTentative, references: references,
                  action: .init(title: title, kind: .task, quote: quote))
        ], commandID: "finance-bill-claims-" + UUID().uuidString)
        let claimID = try XCTUnwrap(claimIDs.first)
        let actions = try await store.actions()
        return try XCTUnwrap(actions.first { $0.claimID == claimID })
    }

    private func rentDraft(dayOfMonth: Int = 22,
                           source: FinanceEventSource = .manual) -> FinanceRecurringEventDraft {
        FinanceRecurringEventDraft(name: "房租", kind: .rent, direction: .expense,
                                   amountCents: 320_000, dayOfMonth: dayOfMonth,
                                   startDay: "2026-01-01", boundBillID: "bill-rent-dec",
                                   source: source)
    }

    func testBillReminderUsesSchedulePipelineAndWithdrawsWithNone() async throws {
        let store = try await openStore()
        let asOf = try timestamp("2026-12-02T12:00:00Z")
        let rent = try await store.createFinanceRecurringEvent(rentDraft())
        let task = try await createTask(store, title: "记得交房租")

        let first = try await store.updateFinanceBillReminder(
            boundBillID: "bill-rent-dec", actionID: task.id,
            expectedActionVersion: task.version, expectedScheduleVersion: 0,
            anchorTimeZone: "Asia/Shanghai", asOf: asOf)
        XCTAssertEqual(first.boundBillID, "bill-rent-dec")
        XCTAssertEqual(first.actionID, task.id)
        XCTAssertEqual(first.eventID, rent.id)
        XCTAssertEqual(first.nextOccurrenceDay, "2026-12-22")
        XCTAssertEqual(first.desiredDue,
                       .dateOnly(localDate: "2026-12-22", timeZone: "Asia/Shanghai"))
        XCTAssertEqual(first.scheduleVersionAfter, 1)
        XCTAssertFalse(first.withdrawn)

        let intentsAfterFirst = try await store.actionScheduleIntents()
        XCTAssertEqual(intentsAfterFirst.count, 1)
        XCTAssertEqual(intentsAfterFirst.first?.version, 1)
        XCTAssertEqual(intentsAfterFirst.first?.due,
                       .dateOnly(localDate: "2026-12-22", timeZone: "Asia/Shanghai"))
        XCTAssertEqual(intentsAfterFirst.first?.authority, .userCommitment)
        XCTAssertEqual(intentsAfterFirst.first?.actor, .user)
        let linksAfterFirst = try await store.reminderLinks()
        XCTAssertTrue(linksAfterFirst.isEmpty)
        let operationsAfterFirst = try await store.reminderScheduleOperations()
        XCTAssertTrue(operationsAfterFirst.isEmpty)

        let db = await store.db
        try VoiceOSStore.validateStoredActions(db)

        _ = try await store.updateFinanceRecurringEvent(id: rent.id, rentDraft(dayOfMonth: 23))
        let second = try await store.updateFinanceBillReminder(
            boundBillID: "bill-rent-dec", actionID: task.id,
            expectedActionVersion: task.version, expectedScheduleVersion: 1,
            anchorTimeZone: "Asia/Shanghai", asOf: asOf)
        XCTAssertEqual(second.scheduleVersionAfter, 2)
        XCTAssertEqual(second.desiredDue,
                       .dateOnly(localDate: "2026-12-23", timeZone: "Asia/Shanghai"))
        let intentsAfterSecond = try await store.actionScheduleIntents()
        XCTAssertEqual(intentsAfterSecond.first?.version, 2)

        _ = try await store.setFinanceRecurringEventStatus(id: rent.id, status: .paused)
        let third = try await store.updateFinanceBillReminder(
            boundBillID: "bill-rent-dec", actionID: task.id,
            expectedActionVersion: task.version, expectedScheduleVersion: 2,
            anchorTimeZone: "Asia/Shanghai", asOf: asOf)
        XCTAssertEqual(third.scheduleVersionAfter, 3)
        XCTAssertEqual(third.desiredDue, .none)
        XCTAssertTrue(third.withdrawn)
        XCTAssertEqual(third.eventID, rent.id)

        _ = try await store.deleteFinanceRecurringEvent(id: rent.id)
        let fourth = try await store.updateFinanceBillReminder(
            boundBillID: "bill-rent-dec", actionID: task.id,
            expectedActionVersion: task.version, expectedScheduleVersion: 3,
            anchorTimeZone: "Asia/Shanghai", asOf: asOf)
        XCTAssertEqual(fourth.scheduleVersionAfter, 4)
        XCTAssertEqual(fourth.desiredDue, .none)
        XCTAssertTrue(fourth.withdrawn)
        XCTAssertNil(fourth.eventID, "0 个绑定款项时撤回是删除后的预期结果")

        let history = try await store.actionScheduleIntents(includeHistory: true)
        XCTAssertEqual(history.count, 4)
        XCTAssertEqual(history.map(\.version), [1, 2, 3, 4])
        let finalLinks = try await store.reminderLinks()
        XCTAssertTrue(finalLinks.isEmpty, "F06 从不写 reminder_links")
        let finalOperations = try await store.reminderScheduleOperations()
        XCTAssertTrue(finalOperations.isEmpty)
    }

    func testPlanEventMapsToAIFlexible() async throws {
        let store = try await openStore()
        let event = try await store.createFinanceRecurringEvent(FinanceRecurringEventDraft(
            name: "计划工资", kind: .salary, direction: .income, amountCents: 800_000,
            dayOfMonth: 22, startDay: "2026-01-01", boundBillID: "bill-plan", source: .plan))
        let task = try await createTask(store, title: "核对计划工资")
        let update = try await store.updateFinanceBillReminder(
            boundBillID: "bill-plan", actionID: task.id,
            expectedActionVersion: task.version, expectedScheduleVersion: 0,
            anchorTimeZone: "Asia/Shanghai", asOf: timestamp("2026-12-02T12:00:00Z"))
        XCTAssertEqual(update.desiredDue,
                       .dateOnly(localDate: "2026-12-22", timeZone: "Asia/Shanghai"))
        XCTAssertEqual(update.eventID, event.id)
        let intents = try await store.actionScheduleIntents()
        XCTAssertEqual(intents.first?.authority, .aiFlexible)
        XCTAssertEqual(intents.first?.actor, .ai)
    }

    func testBillReminderRejectsMultipleBindingsAndBadZone() async throws {
        let store = try await openStore()
        _ = try await store.createFinanceRecurringEvent(rentDraft())
        let task = try await createTask(store, title: "房租提醒")
        let db = await store.db
        try db.execute("""
        INSERT INTO finance_recurring_events(id,name,kind,direction,amount_cents,currency,day_of_month,start_day,status,source,bound_bill_id)
        VALUES('dup-event','重复房租','rent','expense',320000,'CNY',22,'2026-01-01','active','manual','bill-rent-dec')
        """)
        do {
            _ = try await store.updateFinanceBillReminder(
                boundBillID: "bill-rent-dec", actionID: task.id,
                expectedActionVersion: task.version, expectedScheduleVersion: 0,
                anchorTimeZone: "Asia/Shanghai", asOf: timestamp("2026-12-02T12:00:00Z"))
            XCTFail("同一账单多个周期款项必须拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "该账单绑定了多个周期款项，请先核对")
        }
        do {
            _ = try await store.updateFinanceBillReminder(
                boundBillID: "bill-rent-dec", actionID: task.id,
                expectedActionVersion: task.version, expectedScheduleVersion: 0,
                anchorTimeZone: "Not/AZone", asOf: timestamp("2026-12-02T12:00:00Z"))
            XCTFail("无效锚点时区必须拒绝")
        } catch {
            XCTAssertEqual((error as? VoiceOSError)?.message, "锚点时区须有效")
        }
        let intents = try await store.actionScheduleIntents()
        XCTAssertTrue(intents.isEmpty)
    }

    func testPauseAndDeleteDoNotTouchScheduleRows() async throws {
        let store = try await openStore()
        let event = try await store.createFinanceRecurringEvent(rentDraft())
        _ = try await createTask(store, title: "房租提醒")
        let db = await store.db
        func counts() throws -> [String] {
            [try db.query("SELECT COUNT(*) AS n FROM action_schedule_intents").first?["n"] ?? "",
             try db.query("SELECT COUNT(*) AS n FROM reminder_links").first?["n"] ?? ""]
        }
        let before = try counts()
        _ = try await store.setFinanceRecurringEventStatus(id: event.id, status: .paused)
        _ = try await store.deleteFinanceRecurringEvent(id: event.id)
        let after = try counts()
        XCTAssertEqual(after, before)
        XCTAssertEqual(after, ["0", "0"])
    }
}