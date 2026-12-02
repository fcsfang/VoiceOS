import SwiftUI
import VoiceOSCore

struct WorkspaceGoalsView: View {
    @Environment(\.workspacePalette) private var palette
    @ObservedObject var model: ControlCenter
    let goals: [ActionRecord]
    let openGoal: (String) -> Void

    @State private var snapshots: [String: GoalOverview] = [:]
    @State private var error: String?
    @State private var query = ""
    @State private var otherGoalsExpanded = false
    @State private var loaded = false

    private struct GoalOverview: Sendable {
        struct Result: Identifiable, Sendable {
            var id: String { key.id }
            let key: KeyResult
            let current: KeyResultCurrent
        }
        let period: GoalPeriod?
        let results: [Result]

        var isCurrent: Bool {
            guard let period else { return false }
            let today = TimestampFormatting.dayString(Date())
            return period.startDay <= today && today <= period.endDay
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = term.isEmpty ? goals : goals.filter { $0.title.localizedStandardContains(term) }
        let current = visible.filter { snapshots[$0.id]?.isCurrent == true }
        let other = visible.filter { snapshots[$0.id]?.isCurrent != true }
        return LazyVStack(alignment: .leading, spacing: WorkspaceMetrics.sectionGap) {
            WorkspacePageHeading(title: "目标") {
                if !goals.isEmpty {
                    WorkspaceSearchField(text: $query, placeholder: "搜索目标")
                        .frame(maxWidth: 200)
                        .accessibilityIdentifier("goals.search")
                }
            }
            if let error {
                WorkspaceNoticeText(message: error, severity: .danger)
            }
            if goals.isEmpty {
                Text("暂无进行中的目标").foregroundStyle(palette.secondaryText)
            } else if visible.isEmpty {
                Text("没有匹配的目标").foregroundStyle(palette.secondaryText)
            } else if !loaded {
                ProgressView().controlSize(.small)
            } else {
                if current.isEmpty && term.isEmpty {
                    Text("本周期还没有目标").foregroundStyle(palette.secondaryText)
                }
                ForEach(current, id: \.id) { goal in
                    goalRow(goal)
                }
                if !other.isEmpty {
                    if term.isEmpty {
                        DisclosureGroup(isExpanded: $otherGoalsExpanded) {
                            VStack(alignment: .leading, spacing: WorkspaceMetrics.rowGap) {
                                ForEach(other, id: \.id) { goal in
                                    goalRow(goal)
                                }
                            }.padding(.top, WorkspaceMetrics.rowGap)
                        } label: {
                            Text("其他目标 · \(other.count)").vosFont(WorkspaceText.rowTitle)
                        }
                        .accessibilityIdentifier("goals.other")
                    } else {
                        ForEach(other, id: \.id) { goal in
                            goalRow(goal)
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("goals.overview")
        .task(id: goals.map(\.id)) { await load() }
    }

    private func goalRow(_ goal: ActionRecord) -> some View {
        let overview = snapshots[goal.id]
        return Button { openGoal(goal.id) } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(goal.title).vosFont(WorkspaceText.rowTitle)
                        .foregroundStyle(palette.text)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let period = overview?.period {
                        Text(period.startDay + " – " + period.endDay)
                            .vosFont(WorkspaceText.meta, monospacedDigit: true)
                            .foregroundStyle(palette.secondaryText)
                    }
                    Image(systemName: "chevron.right")
                        .foregroundStyle(palette.secondaryText)
                }
                if let results = overview?.results, !results.isEmpty {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(results) { result in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(result.key.title).vosFont(WorkspaceText.meta)
                                Spacer(minLength: 10)
                                Text(progress(result)).vosFont(WorkspaceText.meta, monospacedDigit: true)
                                    .foregroundStyle(palette.secondaryText)
                            }
                        }
                        if let latest = results.compactMap(\.current.observedDay).max() {
                            Text("最近更新 · " + latest)
                                .vosFont(WorkspaceText.caption)
                                .foregroundStyle(palette.secondaryText)
                        }
                    }
                }
            }
            .padding(WorkspaceMetrics.containerPadding)
            .contentShape(Rectangle())
            .workspaceHoverHighlight()
        }
        .buttonStyle(.plain)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(palette.border).allowsHitTesting(false))
        .accessibilityIdentifier("goals.row." + goal.id)
    }

    private func progress(_ result: GoalOverview.Result) -> String {
        if result.key.kind == .numeric {
            let value = result.current.numericValue ?? "—"
            let unit = result.key.unit.map { " " + $0 } ?? ""
            return value + " / " + (result.key.targetValue ?? "—") + unit
        }
        return result.current.statusValue == .done ? "已完成" : "未完成"
    }

    private func load() async {
        guard let store = model.store else { return }
        do {
            var result: [String: GoalOverview] = [:]
            for goal in goals {
                guard !Task.isCancelled else { return }
                let period = try await store.goalPeriod(goalID: goal.id)
                guard let period else { continue }
                let keys = try await store.keyResults(goalID: goal.id)
                var entries: [GoalOverview.Result] = []
                for key in keys where key.archivedAt == nil {
                    entries.append(.init(key: key, current: try await store.currentValue(keyResultID: key.id)))
                }
                result[goal.id] = .init(period: period, results: entries)
            }
            guard !Task.isCancelled else { return }
            snapshots = result
            loaded = true
            error = nil
        } catch {
            guard !Task.isCancelled else { return }
            loaded = true
            self.error = "无法读取目标进展：" + error.localizedDescription
        }
    }
}
