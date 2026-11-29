import Foundation

public enum WorkspaceActionPauseReason: String, Sendable, Equatable, Hashable {
    case recordingActionReview
    case extractionPaused
}

public enum WorkspaceActionPause {
    public static func reason(for action: ActionRecord,
                              sources: [SourceRecord],
                              claims: [CandidateClaim],
                              currentClaimsBySource: [String: [CandidateClaim]],
                              actions: [ActionRecord],
                              ledgers: [String: ActionReviewLedger] = [:]) -> WorkspaceActionPauseReason? {
        Gate(sources: sources, claims: claims, currentClaimsBySource: currentClaimsBySource,
             actions: actions, ledgers: ledgers).reason(for: action)
    }

    public static func recordingReviewRequired(action: ActionRecord,
                                               sources: [SourceRecord],
                                               claims: [CandidateClaim],
                                               ledgers: [String: ActionReviewLedger] = [:]) -> Bool {
        Gate(sources: sources, claims: claims, currentClaimsBySource: [:],
             actions: [], ledgers: ledgers).recordingReviewRequired(action)
    }

    public static func evaluate(actionIDs: [String],
                                sources: [SourceRecord],
                                claims: [CandidateClaim],
                                currentClaimsBySource: [String: [CandidateClaim]],
                                actions: [ActionRecord],
                                ledgers: [String: ActionReviewLedger] = [:]) -> (resolved: [String], remaining: [String], reasons: [String: WorkspaceActionPauseReason]) {
        let actionsByID = Dictionary(uniqueKeysWithValues: actions.map { ($0.id, $0) })
        let gate = Gate(sources: sources, claims: claims, currentClaimsBySource: currentClaimsBySource,
                        actions: actions, ledgers: ledgers)
        var resolved: [String] = []
        var remaining: [String] = []
        var reasons: [String: WorkspaceActionPauseReason] = [:]
        for id in actionIDs {
            guard let action = actionsByID[id],
                  let reason = gate.reason(for: action) else {
                resolved.append(id)
                continue
            }
            remaining.append(id)
            reasons[id] = reason
        }
        return (resolved, remaining, reasons)
    }

    /// Indexes pause inputs for both single-action and snapshot evaluation.
    struct Gate {
        private let claimsByID: [String: CandidateClaim]
        private let expressionsBySourceID: [String: [RecordingExpression]]
        private let expressionsByPreviousActionID: [String: [RecordingExpression]]
        private let latestCurrentReviewVersionByClaimID: [String: Int]
        private let replacedClaimIDs: Set<String>
        private let ledgers: [String: ActionReviewLedger]

        init(sources: [SourceRecord], claims: [CandidateClaim],
             currentClaimsBySource: [String: [CandidateClaim]],
             actions: [ActionRecord], ledgers: [String: ActionReviewLedger]) {
            var claimsByID: [String: CandidateClaim] = [:]
            for claim in claims where claimsByID[claim.id] == nil { claimsByID[claim.id] = claim }
            self.claimsByID = claimsByID
            var bySource: [String: [RecordingExpression]] = [:]
            var byPreviousAction: [String: [RecordingExpression]] = [:]
            for source in sources {
                guard let expression = source.presentation?.expression else { continue }
                bySource[source.id, default: []].append(expression)
                for actionID in expression.previousActionIDs {
                    byPreviousAction[actionID, default: []].append(expression)
                }
            }
            expressionsBySourceID = bySource
            expressionsByPreviousActionID = byPreviousAction
            var latest: [String: Int] = [:]
            for action in actions where action.validity == "current" {
                latest[action.claimID] = max(latest[action.claimID] ?? Int.min, action.claimReviewVersion)
            }
            latestCurrentReviewVersionByClaimID = latest
            var replaced: Set<String> = []
            for claim in claimsByID.values where !claim.references.isEmpty {
                let gone = claim.references.allSatisfy { reference in
                    let latestClaims = currentClaimsBySource[reference.sourceID] ?? []
                    return !latestClaims.isEmpty && !latestClaims.contains { $0.id == claim.id }
                }
                if gone { replaced.insert(claim.id) }
            }
            replacedClaimIDs = replaced
            self.ledgers = ledgers
        }

        func reason(for action: ActionRecord) -> WorkspaceActionPauseReason? {
            reason(for: action, recordingReviewRequired: recordingReviewRequired(action))
        }

        func reason(for action: ActionRecord, recordingReviewRequired: Bool) -> WorkspaceActionPauseReason? {
            if recordingReviewRequired {
                return action.state == "open" ? .recordingActionReview : nil
            }
            guard action.validity != "current", action.state == "open" else { return nil }
            if let latest = latestCurrentReviewVersionByClaimID[action.claimID],
               latest > action.claimReviewVersion { return nil }
            return replacedClaimIDs.contains(action.claimID) ? nil : .extractionPaused
        }

        func recordingReviewRequired(_ action: ActionRecord) -> Bool {
            if let claim = claimsByID[action.claimID] {
                for reference in claim.references {
                    if expressionsBySourceID[reference.sourceID]?.contains(where: { requiresReview($0, action.id) }) == true {
                        return true
                    }
                }
            }
            return expressionsByPreviousActionID[action.id]?.contains(where: { requiresReview($0, action.id) }) == true
        }

        private func requiresReview(_ expression: RecordingExpression, _ actionID: String) -> Bool {
            ledgers[expression.id]?.requiresReview(actionID: actionID) ?? true
        }
    }
}
