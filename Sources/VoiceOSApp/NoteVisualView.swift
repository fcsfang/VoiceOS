import SwiftUI
import VoiceOSCore

struct NoteVisualView: View {
    @Environment(\.workspacePalette) private var palette

    let visual: NoteVisual
    let locateParagraph: () -> Void

    var body: some View {
        if visual.kind == .svg {
            if let svg = visual.svg {
                NoteSVGFigure(svg: svg, caption: visual.title, locateParagraph: locateParagraph)
            }
        } else {
            legacyDiagram
        }
    }

    private var legacyDiagram: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowPadding) {
            HStack(alignment: .firstTextBaseline, spacing: WorkspaceMetrics.rowGap) {
                Text(visual.title)
                    .vosFont(WorkspaceText.rowTitle)
                    .foregroundStyle(palette.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Button("定位正文", systemImage: "arrow.up.left", action: locateParagraph)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.workspaceQuiet)
                    .accessibilityIdentifier("note.visual.locate")
                    .help("定位正文")
            }
            switch visual.kind {
            case .comparison:
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: 8) {
                        ForEach(visual.items.indices, id: \.self) { index in
                            itemCard(visual.items[index]).frame(minWidth: 155)
                        }
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(visual.items.indices, id: \.self) { index in
                            itemCard(visual.items[index])
                        }
                    }
                }
            case .timeline:
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(visual.items.indices, id: \.self) { index in
                        HStack(alignment: .top, spacing: 12) {
                            itemText(visual.items[index])
                                .padding(.leading, 24)
                                .padding(.bottom, index == visual.items.count - 1 ? 0 : 14)
                        }
                        .background(alignment: .topLeading) {
                            if index < visual.items.count - 1 {
                                Rectangle().fill(palette.accent.opacity(0.3))
                                    .frame(width: 1).padding(.leading, 3).padding(.top, 10)
                            }
                        }
                        .overlay(alignment: .topLeading) {
                            Circle().fill(palette.accent)
                                .frame(width: 7, height: 7).padding(.top, 7)
                                .accessibilityHidden(true)
                        }
                    }
                }
            case .svg:
                EmptyView()
            case .relationship:
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visual.items.indices, id: \.self) { index in
                        let item = visual.items[index]
                        itemCard(item)
                        let hasNext = index < visual.items.count - 1
                        if hasNext || item.connection?.isEmpty == false {
                            HStack(spacing: 6) {
                                if hasNext {
                                    Image(systemName: "arrow.down")
                                        .accessibilityLabel("指向下一项")
                                }
                                if let connection = item.connection, !connection.isEmpty {
                                    Text(connection).fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .vosFont(WorkspaceText.caption)
                            .foregroundStyle(palette.secondaryText)
                            .padding(.leading, WorkspaceMetrics.containerPadding)
                        }
                    }
                }
            }
        }
        .padding(WorkspaceMetrics.containerPadding)
        .background(palette.accent.opacity(0.055), in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay {
            RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                .strokeBorder(palette.accent.opacity(0.14))
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note.visual." + visual.kind.rawValue)
    }

    private func itemCard(_ item: NoteVisual.Item) -> some View {
        itemText(item)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(WorkspaceMetrics.containerPadding)
            .background(palette.accent.opacity(0.07), in: RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius))
    }

    private func itemText(_ item: NoteVisual.Item) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(item.label)
                .vosFont(WorkspaceText.rowTitle)
                .foregroundStyle(palette.text)
            Text(item.detail)
                .vosFont(WorkspaceText.body)
                .foregroundStyle(palette.secondaryText)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
