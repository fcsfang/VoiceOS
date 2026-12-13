import SwiftUI
import VoiceOSCore

struct NotePassageFocus: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    @State private var hovered = false
    let active: Bool
    let dim: Bool
    let marked: Bool

    func body(content: Content) -> some View {
        content
            .background {
                if active {
                    RoundedRectangle(cornerRadius: 9)
                        .fill(palette.noteGreen.highlight.opacity(0.52))
                        .overlay(alignment: .leading) {
                            Capsule().fill(palette.noteGreen.ink).frame(width: 5)
                        }
                        .padding(.horizontal, -12)
                        .padding(.vertical, -7)
                        .allowsHitTesting(false)
                }
            }
            .opacity(dim ? (marked ? 0.82 : hovered ? 0.38 : 0.24) : 1)
            .onHover { if dim { hovered = $0 } }
    }
}

struct NoteReadingToolbar: View {
    @Environment(\.workspacePalette) private var palette
    @FocusState private var keyboard: Bool
    @State private var showIndex = false
    let passages: [NoteReadingPassage]
    let current: Int
    let guide: NoteReadingGuide?
    let busy: Bool
    let failure: String?
    let focusing: Bool
    @Binding var highlights: Bool
    @Binding var signs: Bool
    let toggleFocus: () -> Void
    let jump: (Int) -> Void
    let analyze: () -> Void
    let close: () -> Void

    private struct Link: Identifiable {
        let index: Int
        let title: String
        let quote: Bool
        var id: String { "\(index)-\(quote)-\(title)" }
    }

    private var links: [Link] {
        var links: [Link] = []
        for (index, passage) in passages.enumerated() {
            let entry = guide?.entries[passage.anchor]
            if signs, let title = entry?.sign ?? (guide == nil ? passage.heading : nil) {
                links.append(Link(index: index, title: title, quote: false))
            }
            if highlights {
                for quote in entry?.quotes ?? [] { links.append(Link(index: index, title: quote, quote: true)) }
            }
        }
        return links
    }

    var body: some View {
        VStack(spacing: 6) {
            ViewThatFits(in: .horizontal) {
                controls(compact: false).fixedSize()
                controls(compact: true).fixedSize()
            }
            if !links.isEmpty { indexButton }
            if let failure {
                Text(failure).foregroundStyle(palette.warning).lineLimit(2).help(failure)
            }
        }
        .vosFont(WorkspaceText.meta)
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(palette.border))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .focusable()
        .focusEffectDisabled()
        .focused($keyboard)
        .onAppear { keyboard = true }
        .onKeyPress(keys: [.upArrow, .downArrow, .space, "j", "k", .escape]) { key in
            guard key.modifiers.intersection([.command, .control, .option, .shift]).isEmpty else { return .ignored }
            if key.key == .escape { close() }
            else { move(key.key == .upArrow || key.key == "k" ? -1 : 1) }
            return .handled
        }
    }

    private func move(_ step: Int) {
        keyboard = true
        jump(min(passages.count - 1, max(0, current + step)))
    }

    private func controls(compact: Bool) -> some View {
        HStack(spacing: 5) {
            button("上一段", "arrow.up", compact: true) { move(-1) }.disabled(current == 0 && focusing)
            Text("\(current + 1) / \(passages.count)").monospacedDigit().foregroundStyle(palette.secondaryText)
            button("下一段", "arrow.down", compact: true) { move(1) }.disabled(current == passages.count - 1 && focusing)
            Divider().frame(height: 16)
            button("聚焦", "scope", compact: compact, on: focusing, color: palette.noteGreen.ink) {
                keyboard = true
                toggleFocus()
            }
            button("重点", "highlighter", compact: compact, on: highlights, color: palette.noteAmber.ink) { highlights.toggle() }
            button("路标", "signpost.right", compact: compact, on: signs, color: palette.noteBlue.ink) { signs.toggle() }
            if busy {
                ProgressView().controlSize(.small).frame(width: 28).help("正在分析重点与路标")
            } else {
                button(guide == nil ? "AI 分析" : "重新分析", "sparkles", compact: compact || guide != nil, action: analyze)
                    .help("使用当前笔记模型分析正文与小标题")
            }
            button("关闭阅读增强", "xmark", compact: true, action: close)
        }
    }

    private func button(_ title: String, _ icon: String, compact: Bool, on: Bool = false,
                        color: Color = .primary, action: @escaping () -> Void) -> some View {
        Button {
            keyboard = true
            action()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: icon)
                if !compact { Text(title) }
            }
            .foregroundStyle(on ? color : palette.secondaryText)
            .padding(.horizontal, 7)
            .frame(height: 28)
            .background(on ? color.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }
        .workspaceHoverHighlight()
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .help(title)
    }

    private var indexButton: some View {
        let items = links
        let label = items.last { !$0.quote && $0.index <= current }?.title ?? "阅读目录"
        let quotes = items.filter(\.quote).count
        return Button { keyboard = true; showIndex.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet")
                Text(label).lineLimit(1)
                Spacer(minLength: 4)
                if highlights && guide != nil { Text("\(quotes) 重点").foregroundStyle(palette.noteAmber.ink) }
                if signs { Text("\(items.count - quotes) " + (guide == nil ? "标题" : "路标")) }
                Image(systemName: "chevron.down")
            }
            .foregroundStyle(palette.secondaryText)
            .frame(maxWidth: 400)
            .contentShape(Rectangle())
        }
        .popover(isPresented: $showIndex, arrowEdge: .bottom) {
            ScrollView {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(items) { link in
                        Button {
                            showIndex = false
                            jump(link.index)
                        } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("\(link.index + 1)").monospacedDigit().frame(width: 28, alignment: .trailing)
                                Image(systemName: link.quote ? "highlighter" : "signpost.right")
                                    .foregroundStyle(link.quote ? palette.noteAmber.ink : palette.noteBlue.ink)
                                Text(link.title).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(8)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .workspaceHoverHighlight()
                    }
                }.padding(8)
            }
            .frame(width: 340, height: min(360, CGFloat(items.count) * 56 + 24))
        }
    }
}
