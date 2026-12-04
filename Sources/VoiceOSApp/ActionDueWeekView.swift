import SwiftUI
import VoiceOSCore

enum ActionDueSelection: Equatable {
    case overdue
    case day(Date)

    var title: String {
        switch self {
        case .overdue: "逾期"
        case .day(let date): date.formatted(.dateTime.month().day())
        }
    }

    func entries(in surface: ActionTimeSurface) -> [ActionTimeEntry]? {
        switch self {
        case .overdue: surface.today.filter(\.isOverdue)
        case .day(let date): surface.dueWeek.first { $0.date == date }?.entries
        }
    }
}

struct ActionDueWeekView: View {
    @Environment(\.workspacePalette) private var palette
    let surface: ActionTimeSurface
    @Binding var selection: ActionDueSelection?

    var body: some View {
        let overdue = surface.today.filter(\.isOverdue).count
        let peak = max(1, surface.dueWeek.map { $0.entries.count }.max() ?? 0)
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("未来七天到期").vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
                Spacer()
                if selection != nil {
                    Button("清除日期筛选") { selection = nil }.buttonStyle(.workspaceQuietCompact)
                }
                if overdue > 0 || selection == .overdue {
                    Button { toggle(.overdue) } label: {
                        Label("逾期 \(overdue)", systemImage: "exclamationmark.circle")
                    }
                    .buttonStyle(.workspaceSecondary)
                    .accessibilityAddTraits(selection == .overdue ? .isSelected : [])
                    .accessibilityIdentifier("actions.due.overdue")
                }
            }
            HStack(spacing: 6) {
                ForEach(Array(surface.dueWeek.enumerated()), id: \.element.id) { index, day in
                    let target = ActionDueSelection.day(day.date)
                    let selected = selection == target
                    let count = day.entries.count
                    Button { toggle(target) } label: {
                        VStack(spacing: 3) {
                            Text(index == 0 ? "今天" : day.date.formatted(.dateTime.weekday(.abbreviated)))
                                .vosFont(WorkspaceText.meta)
                            ZStack(alignment: .bottom) {
                                Capsule().fill(palette.text.opacity(0.08))
                                if count > 0 {
                                    Capsule().fill(palette.text.opacity(0.65))
                                        .frame(height: 22 * CGFloat(count) / CGFloat(peak))
                                }
                            }.frame(width: 6, height: 22).accessibilityHidden(true)
                            Text(String(count)).vosFont(WorkspaceText.meta, monospacedDigit: true)
                        }
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity)
                        .background(palette.text.opacity(selected ? 0.13 : 0.04), in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .workspaceHoverHighlight(cornerRadius: WorkspaceMetrics.controlRadius)
                    .accessibilityLabel("\(target.title)，\(count) 项到期")
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("actions.due.day.\(index)")
                }
            }
        }
    }

    private func toggle(_ target: ActionDueSelection) {
        selection = selection == target ? nil : target
    }
}
