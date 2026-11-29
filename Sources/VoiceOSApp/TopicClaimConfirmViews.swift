import SwiftUI
import VoiceOSCore

struct TopicUnlinkedReferencesSection: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var model: ControlCenter
    let topic: ReflectionQuestion
    @State private var confirmedIDs: [String] = []
    @State private var busyClaimID: String?
    @State private var error = ""

    private var candidates: [CandidateClaim] {
        let confirmed = Set(confirmedIDs)
        return model.unlinkedTopicClaimCandidates(topic).filter { !confirmed.contains($0.id) }
    }

    private var confirmed: [CandidateClaim] {
        confirmedIDs.compactMap { id in model.claims.first { $0.id == id } }
    }

    @ViewBuilder var body: some View {
        if !candidates.isEmpty || !confirmed.isEmpty {
            WorkspaceSection(title:"提到这个主题但还没关联",count:candidates.isEmpty ? nil : candidates.count) {
                ForEach(candidates) { claim in
                    row(claim,actionTitle:"确认关联") { confirm(claim) }
                }
                if !confirmed.isEmpty {
                    Text("已确认").vosFont(WorkspaceText.meta.size, weight: .medium).foregroundStyle(palette.secondaryText).padding(.top, 14)
                    ForEach(confirmed) { claim in
                        row(claim,actionTitle:"取消关联",style:.workspaceQuietCompact) { unconfirm(claim) }
                    }
                }
                if !error.isEmpty { WorkspaceNoticeText(message:error,severity:.danger).padding(.top, 10) }
            }.task { reload() }
        }
    }

    private func row(_ claim: CandidateClaim, actionTitle: String, style: WorkspaceButtonStyle = .workspaceSecondaryCompact, action: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text(claim.statement).vosFont(WorkspaceText.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Text(sourceTitle(claim)).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText).textSelection(.enabled)
            }
            Spacer(minLength: 12)
            Button(actionTitle,action:action).buttonStyle(style).disabled(busyClaimID != nil)
        }.padding(.vertical, WorkspaceMetrics.rowPadding)
    }

    private func sourceTitle(_ claim: CandidateClaim) -> String {
        let topicSourceIDs = Set(model.workspaceTopicSources[topic.id] ?? [])
        guard let sourceID = claim.references.map(\.sourceID).first(where: topicSourceIDs.contains) ?? claim.references.first?.sourceID else { return "来源材料" }
        return model.records.first { $0.id == sourceID }?.displayTitle ?? "来源材料"
    }

    private func reload() {
        Task { await loadConfirmed() }
    }

    private func loadConfirmed() async {
        do { confirmedIDs = try await model.confirmedTopicClaimIDs(topicID:topic.id); error = "" }
        catch { self.error = error.localizedDescription }
    }

    private func confirm(_ claim: CandidateClaim) {
        busyClaimID = claim.id
        Task {
            defer { busyClaimID = nil }
            do { _ = try await model.confirmTopicClaim(topicID:topic.id, claimID:claim.id); await loadConfirmed() }
            catch { self.error = error.localizedDescription }
        }
    }

    private func unconfirm(_ claim: CandidateClaim) {
        busyClaimID = claim.id
        Task {
            defer { busyClaimID = nil }
            do { try await model.unconfirmTopicClaim(topicID:topic.id, claimID:claim.id); await loadConfirmed() }
            catch { self.error = error.localizedDescription }
        }
    }
}

extension ControlCenter {
    func unlinkedTopicClaimCandidates(_ topic: ReflectionQuestion) -> [CandidateClaim] {
        let sections = topic.organization?.sections ?? []
        return UnlinkedReferences.candidates(
            topicTitle: topic.title,
            sectionTitles: sections.map(\.title),
            linkedClaimIDs: Set(sections.flatMap(\.claimIDs)),
            topicSourceIDs: Set(workspaceTopicSources[topic.id] ?? []),
            claims: claims
        )
    }

    func confirmedTopicClaimIDs(topicID: String) async throws -> [String] {
        guard let store else { return [] }
        return try await store.confirmedTopicClaimIDs(topicID: topicID)
    }

    @discardableResult
    func confirmTopicClaim(topicID: String, claimID: String) async throws -> Bool {
        guard let store else { throw VoiceOSError("资料库尚未打开") }
        return try await store.confirmTopicClaim(topicID: topicID, claimID: claimID)
    }

    func unconfirmTopicClaim(topicID: String, claimID: String) async throws {
        guard let store else { throw VoiceOSError("资料库尚未打开") }
        try await store.unconfirmTopicClaim(topicID: topicID, claimID: claimID)
    }
}
