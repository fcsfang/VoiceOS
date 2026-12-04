import SwiftUI
import VoiceOSCore

struct TopicRelationshipsView: View {
    @Environment(\.workspacePalette) private var palette
    @Binding var showingRelationships: Bool
    @Binding var selectedID: String?
    @State private var selectedClaim: CandidateClaim?
    let sections: [TopicReadingSection]
    let reading: TopicReadingData
    let records: [String: SourceRecord]
    let openSource: (String) -> Void
    let openTask: (String) -> Void

    var body: some View {
        let available = sections.filter {
            !(reading.sectionClaims[$0.id] ?? []).isEmpty
                || !(reading.sectionActions[$0.id] ?? []).isEmpty
                || !$0.evidence.isEmpty
        }
        if let section = available.first(where: { $0.id == selectedID }) ?? available.first {
            DisclosureGroup(isExpanded: $showingRelationships) {
                VStack(alignment: .leading, spacing: 12) {
                    if available.count > 1 {
                        Picker("小主题", selection: Binding(get: { section.id }, set: { selectedID = $0 })) {
                            ForEach(available) { item in Text(item.title).tag(item.id) }
                        }
                        .accessibilityIdentifier("topic.relationships.section")
                    } else {
                        Text(section.title).vosFont(WorkspaceText.rowTitle)
                    }
                    branches(in: section).id(section.id)
                }.padding(.top, 12)
            } label: {
                Label("观点、依据与行动", systemImage: "arrow.triangle.branch")
                    .vosFont(WorkspaceText.meta.size, weight: .medium)
            }
            .accessibilityIdentifier("topic.relationships")
            .popover(item: $selectedClaim) { claim in
                ScrollView {
                    Text(claim.statement).vosFont(WorkspaceText.body)
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                }.frame(width: 380).frame(idealHeight: 170, maxHeight: 340)
            }
        }
    }

    private func branches(in section: TopicReadingSection) -> some View {
        let claims = reading.sectionClaims[section.id] ?? []
        let actions = reading.sectionActions[section.id] ?? []
        let claimIDs = Set(claims.map(\.id))
        let linkedActions = Dictionary(grouping: actions.filter { claimIDs.contains($0.claimID) }, by: \.claimID)
        let sectionActions = actions.filter { !claimIDs.contains($0.claimID) }
        let evidence = section.evidence.filter { records[$0.sourceID]?.isTrashed == false }
        return LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(claims) { claim in
                WorkspaceCard {
                    VStack(alignment: .leading, spacing: 6) {
                        node(claim.statement, icon: "quote.opening", identifier: "topic.relationships.claim.\(claim.id)") {
                            selectedClaim = claim
                        }
                        let references = sources(for: claim)
                        let followups = linkedActions[claim.id] ?? []
                        if !references.isEmpty || !followups.isEmpty {
                            branch {
                                ForEach(references) { source in
                                    sourceNode(source, label: source.displayTitle)
                                }
                                ForEach(followups) { action in actionNode(action) }
                            }
                        }
                    }
                }
            }
            if !evidence.isEmpty || !sectionActions.isEmpty {
                WorkspaceCard {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("小主题的依据与行动").vosFont(WorkspaceText.rowTitle)
                        branch {
                            ForEach(Array(evidence.enumerated()), id: \.offset) { _, evidence in
                                if let source = records[evidence.sourceID], !source.isTrashed {
                                    sourceNode(source, label: evidence.quote)
                                }
                            }
                            ForEach(sectionActions) { action in actionNode(action) }
                        }
                    }
                }
            }
        }
    }

    private func sources(for claim: CandidateClaim) -> [SourceRecord] {
        var seen: Set<String> = []
        return claim.references.compactMap { reference in
            guard let source = records[reference.sourceID], !source.isTrashed,
                  source.transcriptVersionID == reference.transcriptVersionID,
                  source.spans.contains(where: { $0.id == reference.spanID }),
                  seen.insert(reference.sourceID).inserted else { return nil }
            return source
        }
    }

    private func branch<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3, content: content)
            .padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(palette.border).frame(width: 1) }
            .padding(.leading, 8)
    }

    private func sourceNode(_ source: SourceRecord, label: String) -> some View {
        node(label, icon: "doc.text", identifier: "topic.relationships.source.\(source.id)") { openSource(source.id) }
            .accessibilityHint("打开依据 · \(source.displayTitle)")
    }

    private func actionNode(_ action: ActionRecord) -> some View {
        node(action.title, icon: action.state == "completed" ? "checkmark.circle.fill" : "checkmark.circle",
             identifier: "topic.relationships.action.\(action.id)") { openTask(action.id) }
            .accessibilityHint(action.state == "completed" ? "打开已完成行动" : "打开行动")
    }

    private func node(_ label: String, icon: String, identifier: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: icon).foregroundStyle(palette.action).accessibilityHidden(true)
                Text(label).lineLimit(2).multilineTextAlignment(.leading)
                Spacer(minLength: 6)
                Image(systemName: "chevron.right").foregroundStyle(palette.secondaryText).accessibilityHidden(true)
            }
            .vosFont(WorkspaceText.meta)
            .padding(5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.chipRadius)
        .accessibilityIdentifier(identifier)
    }
}
