import AppKit
import SwiftUI
import VoiceOSCore

struct NoteSVGFigure: View {
    @Environment(\.workspacePalette) private var palette
    @State private var image: NSImage?
    @State private var previewPresented = false
    @State private var locateFromPreview = false

    let svg: String
    let caption: String
    let locateParagraph: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: WorkspaceMetrics.rowPadding) {
            if let image {
                Button {
                    previewPresented = true
                } label: {
                    figure(image)
                }
                .buttonStyle(.plain)
                .workspaceHoverHighlight()
                .accessibilityLabel("放大图解，\(caption)")
                .accessibilityIdentifier("note.visual.svg.open")
                .help("放大图解")
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(caption)
                    .vosFont(WorkspaceText.meta)
                    .foregroundStyle(palette.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if image != nil { locateButton(locateParagraph) }
            }
        }
        .task(id: svg) {
            guard let markup = NoteSVG.validated(svg), let decoded = NSImage(data: Data(markup.utf8)),
                  (1...20_000).contains(decoded.size.width), (1...20_000).contains(decoded.size.height) else {
                image = nil
                return
            }
            image = decoded
        }
        .sheet(isPresented: $previewPresented, onDismiss: returnToParagraph) {
            if let image {
                VStack(alignment: .leading, spacing: WorkspaceMetrics.rowPadding) {
                    HStack {
                        locateButton {
                            locateFromPreview = true
                            previewPresented = false
                        }
                        Spacer()
                        Button("关闭") { previewPresented = false }
                            .buttonStyle(.workspaceQuiet)
                            .keyboardShortcut(.cancelAction)
                    }
                    figure(image)
                        .frame(maxHeight: .infinity)
                    Text(caption).vosFont(WorkspaceText.body)
                }
                .padding(WorkspaceMetrics.contentPadding)
                .frame(minWidth: 820, idealWidth: 960, minHeight: 550, idealHeight: 680)
                .workspaceModalSurface()
            }
        }
    }

    private func returnToParagraph() {
        guard locateFromPreview else { return }
        locateFromPreview = false
        locateParagraph()
    }

    private func figure(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity)
            .background(.white, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
            .clipShape(RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
            .overlay {
                RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius)
                    .strokeBorder(palette.border, lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
            .accessibilityLabel(caption)
    }

    private func locateButton(_ action: @escaping () -> Void) -> some View {
        Button("定位正文", systemImage: "arrow.up.left", action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.workspaceQuietCompact)
            .accessibilityIdentifier("note.visual.locate")
            .help("定位正文")
    }
}
