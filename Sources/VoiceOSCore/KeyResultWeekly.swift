import Foundation

/// One key result as the weekly review sees it: the confirmed value at the
/// window's start and end, the valid progress observed inside it, and whether
/// anything confirmed moved. Derived read-only; nothing here writes.
public struct KeyResultWeeklyRow: Identifiable, Sendable {
    public let id: String
    public let goalID: String
    public let goalTitle: String
    public let title: String
    public let kind: KeyResultKind
    public let unit: String?
    public let startValue: String?
    public let targetValue: String?
    public let weekStart: KeyResultCurrent
    public let weekEnd: KeyResultCurrent
    public let latest: KeyResultCurrent
    /// Valid (not superseded) records observed inside the window, oldest first.
    public let weekRecords: [KeyResultProgress]
    public let changed: Bool
}

/// Week-window aggregation over the key-result store. The caller owns the
/// window (the weekly review keeps its existing rolling seven days); this type
/// owns the goal scope and the change rule.
public enum KeyResultWeekly {
    /// Open, current `opportunity`/`goal` actions whose goal period overlaps
    /// `[startDay, endDay]`, each non-archived key result expanded to one row.
    /// `actions` may carry any mix of actions; the store's default read
    /// already excludes removed rows.
    public static func rows(actions: [ActionRecord], startDay: String, endDay: String,
                            store: VoiceOSStore) async throws -> [KeyResultWeeklyRow] {
        guard startDay <= endDay,
              let startDate = TimestampFormatting.dayDate(startDay),
              let dayBeforeStart = Calendar.current.date(byAdding: .day, value: -1, to: startDate) else {
            return []
        }
        let beforeStartDay = TimestampFormatting.dayString(dayBeforeStart)
        var rows: [KeyResultWeeklyRow] = []
        for goal in actions where isGoal(goal) {
            guard let period = try await store.goalPeriod(goalID: goal.id),
                  period.startDay <= endDay, period.endDay >= startDay else { continue }
            let results = try await store.keyResults(goalID: goal.id)
            for result in results where result.archivedAt == nil {
                let history = try await store.progressHistory(keyResultID: result.id)
                let superseded = Set(history.compactMap(\.supersedesID))
                let weekRecords = history.filter {
                    !superseded.contains($0.id) && $0.observedDay >= startDay && $0.observedDay <= endDay
                }
                let weekStart = try await store.valueAsOf(keyResultID: result.id, day: beforeStartDay)
                let weekEnd = try await store.valueAsOf(keyResultID: result.id, day: endDay)
                let latest = try await store.currentValue(keyResultID: result.id)
                rows.append(KeyResultWeeklyRow(
                    id: result.id, goalID: goal.id, goalTitle: goal.title, title: result.title,
                    kind: result.kind, unit: result.unit, startValue: result.startValue, targetValue: result.targetValue,
                    weekStart: weekStart, weekEnd: weekEnd, latest: latest, weekRecords: weekRecords,
                    changed: !weekRecords.isEmpty || valueChanged(kind: result.kind, from: weekStart, to: weekEnd)))
            }
        }
        return rows
    }

    private static func isGoal(_ action: ActionRecord) -> Bool {
        action.kind == ActionKind.opportunity.rawValue
            && action.nature == ActionNature.goal.rawValue
            && action.state == LocalActionState.open.rawValue
            && action.validity == "current"
    }

    private static func valueChanged(kind: KeyResultKind, from start: KeyResultCurrent, to end: KeyResultCurrent) -> Bool {
        switch kind {
        case .numeric:
            return start.numericValue != end.numericValue
        case .status:
            return (start.statusValue ?? .open) != (end.statusValue ?? .open)
        }
    }
}