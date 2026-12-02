import Foundation

public struct FinanceBillReminderUpdate: Equatable, Sendable {
    public let boundBillID: String
    public let actionID: String
    public let intentID: String
    public let desiredDue: ReminderDueDate
    public let eventID: String?
    public let nextOccurrenceDay: String?
    public let scheduleVersionAfter: Int

    public var withdrawn: Bool { desiredDue == .none }
}

extension VoiceOSStore {
    /// 账单标识 → 唯一周期款项 → 现有排期意图。只调用 recordActionSchedule，
    /// 不写 reminder_links，也不调用 executeReminderSchedule。
    @discardableResult
    public func updateFinanceBillReminder(boundBillID: String, actionID: String,
                                          expectedActionVersion: Int, expectedScheduleVersion: Int,
                                          anchorTimeZone: String, asOf: Date = Date(),
                                          commandID: String = UUID().uuidString) throws -> FinanceBillReminderUpdate {
        let billID = boundBillID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !billID.isEmpty else { throw VoiceOSError("账单标识为空") }
        guard let zone = TimeZone(identifier: anchorTimeZone) else { throw VoiceOSError("锚点时区须有效") }
        let events = try financeRecurringEvents(boundBillID: billID)
        guard events.count <= 1 else { throw VoiceOSError("该账单绑定了多个周期款项，请先核对") }
        let event = events.first
        let asOfDay = TimestampFormatting.dayString(asOf, timeZone: zone)
        let next = event.flatMap { event in
            event.status == .active
                ? FinanceEventSchedule.nextOccurrence(event: event, onOrAfter: asOfDay, timeZone: zone)
                : nil
        }
        let desiredDue: ReminderDueDate = next.map {
            .dateOnly(localDate: $0.day, timeZone: anchorTimeZone)
        } ?? .none
        let authority: ScheduleAuthority
        let actor: ActionScheduleActor
        switch event?.source {
        case .plan:
            authority = .aiFlexible
            actor = .ai
        case .manual, .none:
            authority = .userCommitment
            actor = .user
        }
        let rawExpression: String
        if let event {
            if event.status == .paused {
                rawExpression = "固定款项「\(event.name)」已暂停，撤回期限（账单 \(billID)）"
            } else if let next {
                let clampNote = next.clampedToMonthEnd
                    ? "（当月无 \(event.dayOfMonth) 日，按月末）" : ""
                rawExpression = "固定款项「\(event.name)」每 \(event.dayOfMonth) 日；下次 \(next.day)（账单 \(billID)）\(clampNote)"
            } else {
                rawExpression = "固定款项「\(event.name)」已无下次发生，撤回期限（账单 \(billID)）"
            }
        } else {
            rawExpression = "固定款项（账单 \(billID)）已删除，撤回期限"
        }
        var baseObservationID: String?
        var expectedAccessVersion: Int?
        if let link = try reminderLink(actionID: actionID), let access = try reminderAccess(),
           access.enabled, link.calendarID == access.calendarID, link.state == "linked",
           link.remoteMarkerValid == true, link.remoteCompleted == false,
           let observationID = link.lastObservationID, link.remoteDueDate != nil {
            baseObservationID = observationID
            expectedAccessVersion = access.version
        }
        let proposal = try ReminderScheduleProposal(due: desiredDue, authority: authority,
                                                    rawExpression: rawExpression, anchorEventTime: asOf)
        let intentID = try recordActionSchedule(actionID: actionID,
                                                expectedActionVersion: expectedActionVersion,
                                                expectedScheduleVersion: expectedScheduleVersion,
                                                proposal: proposal, actor: actor,
                                                anchorTimeZone: anchorTimeZone,
                                                baseObservationID: baseObservationID,
                                                expectedAccessVersion: expectedAccessVersion,
                                                commandID: commandID)
        let scheduleVersionAfter = try db.query(
            "SELECT schedule_version FROM action_schedule_intents WHERE id=?", [intentID]
        ).first?["schedule_version"].flatMap(Int.init) ?? (expectedScheduleVersion + 1)
        return FinanceBillReminderUpdate(boundBillID: billID, actionID: actionID, intentID: intentID,
                                         desiredDue: desiredDue, eventID: event?.id,
                                         nextOccurrenceDay: next?.day,
                                         scheduleVersionAfter: scheduleVersionAfter)
    }
}