import SwiftUI

// Shared design vocabulary. Views pick from these tokens instead of restating
// sizes, widths and container shapes, so a page cannot drift from its siblings.
enum WorkspaceMetrics {
    static let pageWidth: CGFloat = 860
    static let readerWidth: CGFloat = 720
    static let pagePadding: CGFloat = 32
    // Spacing rhythm asks the eye to group before it reads: rows inside one
    // group stay tight, groups breathe, sections start a new plane.
    static let rowGap: CGFloat = 8
    static let groupGap: CGFloat = 18
    static let sectionGap: CGFloat = 28
    static let controlPadding: CGFloat = 12
    static let toolbarPadding: CGFloat = 16
    // Container insets come at three nesting levels: a sheet or page pads its
    // content 24, a card pads 20, and a surface nested inside one pads 12.
    static let contentPadding: CGFloat = 24
    static let cardPadding: CGFloat = 20
    static let containerPadding: CGFloat = 12
    // List rows sit on the card grid, so row, divider and heading insets all
    // take the same horizontal measure and lines stay aligned down a surface.
    static let rowInset: CGFloat = 20
    static let rowPadding: CGFloat = 12
    static let sectionRadius: CGFloat = 16
    static let panelRadius: CGFloat = 12
    static let chipRadius: CGFloat = 6
    static let controlRadius: CGFloat = 8
    static let tabRadius: CGFloat = 10
    static let iconButtonSize: CGFloat = 28
    static let rowActionMinHeight: CGFloat = 24
    static let fieldHeight: CGFloat = 28
    static let modalSmall: CGFloat = 620
    static let modalMedium: CGFloat = 720
    static let modalLarge: CGFloat = 1020
}

// Motion is defined once, here, and taken by interaction category instead of
// being restated per view. Call sites still gate it with
// `reduceMotion ? nil : ...` so the system setting wins.
enum WorkspaceMotion {
    /// Pointer hover and press: responds at once without flicker.
    static let hover = Animation.easeOut(duration: 0.12)
    /// Selection and active-state changes.
    static let selection = Animation.easeOut(duration: 0.12)
    /// Expand and collapse.
    static let expand = Animation.easeOut(duration: 0.16)
    /// Transient overlays entering and leaving: toasts, undo bars.
    static let transient = Animation.easeOut(duration: 0.2)
    /// Section jumps and viewport restoration.
    static let scroll = Animation.easeOut(duration: 0.18)
}

// MARK: - Keyboard selection

/// One stepping rule for every arrow-key list in the workspace: an empty list
/// ignores the key, an unknown current id lands on the last element going up
/// and the first going down, and the ends do not wrap.
struct WorkspaceKeyboardSelection: Equatable {
    var id: String?
    init(id: String? = nil) { self.id = id }
    /// Moves to the next/previous id; returns false when the list is empty.
    mutating func step(up: Bool, over ids: [String]) -> Bool {
        guard !ids.isEmpty else { return false }
        let current = id.flatMap { ids.firstIndex(of: $0) }
        let next: Int
        if up { next = current.map { max(0, $0 - 1) } ?? ids.count - 1 }
        else { next = current.map { min(ids.count - 1, $0 + 1) } ?? 0 }
        id = ids[next]
        return true
    }
}

// The editorial surfaces (capture, assistant, reflection) keep their serif
// motif; the rest of the app reads in the system face.
struct WorkspaceHero: View {
    let eyebrow: String
    let title: String
    var subtitle: String = ""
    var body: some View {
        WorkspacePageHeading(eyebrow: eyebrow, title: title, subtitle: subtitle)
            .textSelection(.enabled)
    }
}

struct WorkspaceSearchField: View {
    @Environment(\.workspacePalette) private var palette
    @Binding var text: String
    var placeholder: String
    var focus: FocusState<Bool>.Binding? = nil
    var submit: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "magnifyingglass").vosFont(WorkspaceText.meta.size, weight: .medium).foregroundStyle(palette.secondaryText)
                .accessibilityHidden(true)
            field
            if !text.isEmpty {
                Button {
                    text = ""
                    focus?.wrappedValue = true
                } label: {
                    Image(systemName: "xmark.circle.fill").vosFont(WorkspaceText.meta.size).foregroundStyle(palette.tertiaryText)
                        .frame(width: WorkspaceMetrics.rowActionMinHeight, height: WorkspaceMetrics.rowActionMinHeight)
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清空搜索")
            }
        }
        .padding(.horizontal, WorkspaceMetrics.controlPadding).frame(minHeight: 36)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1) }
    }

    @ViewBuilder private var field: some View {
        if let focus {
            TextField(placeholder, text: $text).textFieldStyle(.plain).vosFont(WorkspaceText.body).focused(focus)
                .onSubmit { submit?() }
        } else {
            TextField(placeholder, text: $text).textFieldStyle(.plain).vosFont(WorkspaceText.body)
                .onSubmit { submit?() }
        }
    }
}

struct WorkspaceEmptyState<Actions: View>: View {
    @Environment(\.workspacePalette) private var palette
    let title: String
    var systemImage: String = "leaf"
    var description: String = ""
    /// A failed read keeps the danger tone and lets the reader copy the detail.
    var severity: WorkspaceNoticeText.Severity? = nil
    var selectableMessage: Bool = false
    @ViewBuilder let actions: () -> Actions

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: systemImage)
        } description: {
            if !description.isEmpty {
                if selectableMessage {
                    descriptionText.textSelection(.enabled)
                } else {
                    descriptionText
                }
            }
        } actions: {
            actions()
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private var descriptionText: some View {
        if let severity {
            Text(description).foregroundStyle(tint(severity))
        } else {
            Text(description)
        }
    }

    private func tint(_ severity: WorkspaceNoticeText.Severity) -> Color {
        switch severity {
        case .danger: palette.danger
        case .warning: palette.warning
        case .info: palette.accent
        case .success: palette.success
        }
    }
}

extension WorkspaceEmptyState where Actions == EmptyView {
    init(title: String, systemImage: String = "leaf", description: String = "",
         severity: WorkspaceNoticeText.Severity? = nil, selectableMessage: Bool = false) {
        self.init(title: title, systemImage: systemImage, description: description,
                  severity: severity, selectableMessage: selectableMessage) { EmptyView() }
    }
}

struct WorkspaceIconButton: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let systemImage: String
    let label: String
    var action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage).vosFont(WorkspaceText.rowTitle.size, weight: .medium)
                .frame(width: WorkspaceMetrics.iconButtonSize, height: WorkspaceMetrics.iconButtonSize)
                .background(hovered && isEnabled ? palette.hover : .clear, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.chipRadius))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).onHover { hovered = $0 && isEnabled }
            .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
            .help(label).accessibilityLabel(label)
            .opacity(isEnabled ? 1 : 0.4)
    }
}

struct WorkspaceNoticeText: View {
    enum Severity { case danger, warning, info, success }
    @Environment(\.workspacePalette) private var palette
    let message: String
    var severity: Severity = .warning

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).vosFont(WorkspaceText.meta.size, weight: .semibold).foregroundStyle(tint)
                .accessibilityHidden(true)
            Text(message).vosFont(WorkspaceText.meta).foregroundStyle(palette.text)
                .lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
        .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(tint.opacity(0.3), lineWidth: 1) }
    }

    private var tint: Color {
        switch severity {
        case .danger: palette.danger
        case .warning: palette.warning
        case .info: palette.accent
        case .success: palette.success
        }
    }

    private var icon: String {
        switch severity {
        case .danger: "exclamationmark.triangle"
        case .warning: "exclamationmark.circle"
        case .info: "info.circle"
        case .success: "checkmark.circle"
        }
    }
}

struct WorkspaceToast: View {
    @Environment(\.workspacePalette) private var palette
    let message: String
    let close: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").vosFont(WorkspaceText.meta.size, weight: .semibold)
                .foregroundStyle(palette.success).accessibilityHidden(true)
            Text(message).vosFont(WorkspaceText.meta).foregroundStyle(palette.text).lineLimit(2)
                .accessibilityHidden(true)
            Button(action: close) {
                Image(systemName: "xmark").vosFont(WorkspaceText.caption.size, weight: .semibold)
                    .foregroundStyle(palette.secondaryText)
                    .frame(width: WorkspaceMetrics.rowActionMinHeight, height: WorkspaceMetrics.rowActionMinHeight)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).help("关闭提示").accessibilityLabel("关闭提示")
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
        .background(palette.surface, in: Capsule())
        .overlay { Capsule().strokeBorder(palette.border, lineWidth: 1) }
        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
    }
}

private struct WorkspaceToastModifier: ViewModifier {
    private static let visibleFor: TimeInterval = 3.5
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var message: String?
    @State private var hovered = false
    @State private var remaining = WorkspaceToastModifier.visibleFor
    @State private var deadline: Date?

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .bottom) {
                if let text = message {
                    WorkspaceToast(message: text) {
                        withAnimation(reduceMotion ? nil : WorkspaceMotion.transient) { message = nil }
                    }
                    .padding(.bottom, 18)
                    .transition(reduceMotion ? .identity : .move(edge: .bottom).combined(with: .opacity))
                    .onHover { setHovered($0) }
                }
            }
            .animation(reduceMotion ? nil : WorkspaceMotion.transient, value: message)
            .onChange(of: message) { _, text in
                guard let text else { deadline = nil; return }
                remaining = Self.visibleFor
                deadline = hovered ? nil : Date().addingTimeInterval(remaining)
                // The toast is transient, so VoiceOver hears it once instead of
                // chasing an element that disappears.
                AccessibilityNotification.Announcement(text).post()
            }
            .task(id: dismissKey) { await dismissWhenDue() }
    }

    private var dismissKey: String {
        (message ?? "") + "|" + (deadline.map { String($0.timeIntervalSinceReferenceDate) } ?? "paused")
    }

    private func setHovered(_ value: Bool) {
        guard value != hovered else { return }
        if value, let deadline {
            remaining = max(0, deadline.timeIntervalSinceNow)
            self.deadline = nil
            hovered = true
        } else if !value, message != nil {
            deadline = Date().addingTimeInterval(remaining)
            hovered = false
        } else {
            hovered = value
        }
    }

    private func dismissWhenDue() async {
        guard message != nil, !hovered, let deadline else { return }
        let wait = deadline.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
        guard message != nil, !hovered, self.deadline == deadline else { return }
        withAnimation(reduceMotion ? nil : WorkspaceMotion.transient) { message = nil }
        self.deadline = nil
    }
}

struct WorkspaceRowChevron: View {
    @Environment(\.workspacePalette) private var palette

    var body: some View {
        Image(systemName: "chevron.right").vosFont(WorkspaceText.caption.size, weight: .semibold)
            .foregroundStyle(palette.disabledText).accessibilityHidden(true)
    }
}

private struct WorkspaceHoverHighlight: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cornerRadius: CGFloat
    let isSelected: Bool
    @State private var hovered = false

    func body(content: Content) -> some View {
        content.background(background, in: RoundedRectangle(cornerRadius: cornerRadius))
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
    }

    private var background: Color {
        if isSelected { return palette.selection }
        return hovered ? palette.hover : .clear
    }
}

/// Sheet roots are separate windows; without a palette fill they fall back to the system near-white.
private struct WorkspaceModalSurface: ViewModifier {
    @Environment(\.workspacePalette) private var palette

    func body(content: Content) -> some View {
        content.background(palette.canvas)
    }
}

struct WorkspaceFieldSurface: ViewModifier {
    @Environment(\.workspacePalette) private var palette

    func body(content: Content) -> some View {
        content.textFieldStyle(.plain)
            .padding(.horizontal, 12)
            .frame(minHeight: WorkspaceMetrics.fieldHeight)
            .background(palette.selection, in: RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius))
            .overlay { RoundedRectangle(cornerRadius: WorkspaceMetrics.controlRadius).strokeBorder(palette.border, lineWidth: 1) }
    }
}

private struct WorkspaceEditorSurface: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.padding(10)
            .scrollContentBackground(.hidden)
            .background(palette.selection, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(palette.border, lineWidth: 1) }
    }
}

private struct WorkspaceFocusRing: ViewModifier {
    @Environment(\.workspacePalette) private var palette
    let isFocused: Bool
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.overlay {
            if isFocused {
                RoundedRectangle(cornerRadius: radius).strokeBorder(palette.focusRing, lineWidth: 1)
            }
        }
    }
}

extension View {
    func workspaceHoverHighlight(cornerRadius: CGFloat = WorkspaceMetrics.controlRadius, isSelected: Bool = false) -> some View {
        modifier(WorkspaceHoverHighlight(cornerRadius: cornerRadius, isSelected: isSelected))
    }

    func workspaceModalSurface() -> some View {
        modifier(WorkspaceModalSurface())
    }

    func workspaceFieldSurface() -> some View {
        modifier(WorkspaceFieldSurface())
    }

    func workspaceEditorSurface(radius: CGFloat = WorkspaceMetrics.controlRadius) -> some View {
        modifier(WorkspaceEditorSurface(radius: radius))
    }

    func workspaceFocusRing(_ isFocused: Bool, radius: CGFloat) -> some View {
        modifier(WorkspaceFocusRing(isFocused: isFocused, radius: radius))
    }

    /// Shows the caller's slow-load placeholder only after 150ms, so fast loads never flash one.
    func workspaceSlowLoading(_ isLoading: Bool, into visible: Binding<Bool>) -> some View {
        self.task(id: isLoading) {
            guard isLoading else { visible.wrappedValue = false; return }
            do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
            if isLoading { visible.wrappedValue = true }
        }
    }

    func workspaceToast(_ message: Binding<String?>) -> some View {
        modifier(WorkspaceToastModifier(message: message))
    }
}

/// SwiftUI presents `.sheet` as a fixed-size window on macOS. The HIG asks
/// sheets with long content to support resizing, which only a resizable
/// NSWindow offers, so the sheet's hosting window flips its style mask once
/// it is on screen.
private struct WorkspaceResizableSheet: NSViewRepresentable {
    let minimumSize: CGSize

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window, !window.styleMask.contains(.resizable) else { return }
        window.styleMask.insert(.resizable)
        window.contentMinSize = minimumSize
    }
}

extension View {
    func workspaceResizableSheet(minimumSize: CGSize = CGSize(width: 680, height: 540)) -> some View {
        background(WorkspaceResizableSheet(minimumSize: minimumSize))
    }
}

/// The content paints itself with the palette canvas, so the NSWindow must
/// do the same; otherwise the titlebar keeps the system near-white and reads
/// as a separate strip above the warm canvas. The same adapter keeps the
/// titlebar veil: the window runs full-size under a transparent titlebar, so
/// content scrolls up into the bar and a material strip, solid across the bar
/// and dissolving just below it, softens the page before it reaches the title
/// and toolbar controls.
private struct WindowCanvasTint: NSViewRepresentable {
    let color: Color
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: nsView.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        let canvas = NSColor(color)
        if window.backgroundColor != canvas {
            window.backgroundColor = canvas
            window.titlebarAppearsTransparent = true
        }
        WindowTitlebarVeil.install(in: window, canvas: canvas,
                                   reduceTransparency: reduceTransparency,
                                   increasedContrast: contrast == .increased)
    }
}

extension View {
    func windowCanvasTint(_ color: Color) -> some View {
        background(WindowCanvasTint(color: color))
    }
}

/// Lives in window coordinates because the split view lays out below the
/// titlebar while page content still scrolls up into the bar. Solid over the
/// bar, then a short linear fade, so the strip has no hard bottom edge.
private final class WindowTitlebarVeil: NSView {
    private static let fade: CGFloat = 34

    private let effectView = NSVisualEffectView()
    private let tintView = NSView()
    private let maskLayer = CAGradientLayer()
    private var canvas: NSColor = .windowBackgroundColor
    private var reduceTransparency = false
    private var increasedContrast = false

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.mask = maskLayer
        effectView.material = .headerView
        effectView.blendingMode = .withinWindow
        effectView.state = .active
        addSubview(effectView)
        tintView.wantsLayer = true
        addSubview(tintView)
        applyTint()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    static func install(in window: NSWindow, canvas: NSColor,
                        reduceTransparency: Bool, increasedContrast: Bool) {
        guard let content = window.contentView, let container = content.superview else { return }
        let veil = container.subviews.compactMap { $0 as? WindowTitlebarVeil }.first ?? {
            let veil = WindowTitlebarVeil()
            veil.autoresizingMask = [.width]
            container.addSubview(veil, positioned: .above, relativeTo: content)
            return veil
        }()
        veil.canvas = canvas
        veil.reduceTransparency = reduceTransparency
        veil.increasedContrast = increasedContrast
        veil.applyTint()
        veil.sync(tracking: window)
        DispatchQueue.main.async { [weak veil] in veil?.sync(tracking: veil?.window) }
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        sync(tracking: window)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        let center = NotificationCenter.default
        center.removeObserver(self)
        for name in [NSWindow.didResizeNotification, NSWindow.didEnterFullScreenNotification,
                     NSWindow.didExitFullScreenNotification] {
            center.addObserver(self, selector: #selector(windowGeometryChanged),
                               name: name, object: window)
        }
        sync(tracking: window)
    }

    @objc private func windowGeometryChanged() {
        sync(tracking: window)
    }

    private func sync(tracking window: NSWindow?) {
        guard let window, let container = superview else { return }
        let bar = window.styleMask.contains(.fullScreen) ? 0 : Self.titlebarHeight(of: window)
        let height = bar > 0 ? bar + Self.fade : 0
        isHidden = height == 0
        let originY = container.isFlipped ? 0 : container.bounds.height - height
        let target = NSRect(x: 0, y: originY,
                            width: container.bounds.width, height: height)
        if frame != target { frame = target }
        if !isHidden, bounds.height > 0 {
            if layer?.mask !== maskLayer { layer?.mask = maskLayer }
            effectView.frame = bounds
            tintView.frame = bounds
            maskLayer.frame = bounds
            let band = bar / bounds.height
            maskLayer.colors = [NSColor.clear.cgColor, NSColor.black.cgColor, NSColor.black.cgColor]
            maskLayer.locations = [0, NSNumber(value: Double(band)), 1]
            maskLayer.startPoint = CGPoint(x: 0.5, y: 0)
            maskLayer.endPoint = CGPoint(x: 0.5, y: 1)
        }
    }

    private func applyTint() {
        if reduceTransparency {
            tintView.layer?.backgroundColor = canvas.cgColor
        } else {
            tintView.layer?.backgroundColor = canvas.withAlphaComponent(increasedContrast ? 0.85 : 0.5).cgColor
        }
    }

    /// The titlebar view that holds the window buttons spans exactly the
    /// chrome the veil must cover; contentLayoutRect does not report it once
    /// the window runs full-size under a transparent titlebar.
    private static func titlebarHeight(of window: NSWindow) -> CGFloat {
        if let close = window.standardWindowButton(.closeButton),
           let themeFrame = window.contentView?.superview {
            var view: NSView? = close
            while let candidate = view, candidate.superview !== themeFrame {
                view = candidate.superview
            }
            if let titlebar = view, !titlebar.isHidden, titlebar.frame.height > 0 {
                return titlebar.frame.height
            }
        }
        return max(0, window.frame.height - window.contentLayoutRect.height)
    }
}

// MARK: - Action buttons

/// One button vocabulary for the whole app. Primary fills with the ink color
/// and appears at most once per view; secondary carries a hairline border for
/// every other action; quiet is accent text with no chrome.
struct WorkspaceButtonStyle: ButtonStyle {
    enum Emphasis { case primary, secondary, quiet, destructive }
    var emphasis: Emphasis = .secondary
    var compact = false
    var monospacedDigit = false

    func makeBody(configuration: Configuration) -> some View {
        WorkspaceButtonBody(configuration: configuration, emphasis: emphasis, compact: compact, monospacedDigit: monospacedDigit)
    }
}

private struct WorkspaceButtonBody: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let configuration: ButtonStyle.Configuration
    let emphasis: WorkspaceButtonStyle.Emphasis
    let compact: Bool
    let monospacedDigit: Bool
    @State private var hovered = false

    private var radius: CGFloat { 7 }

    var body: some View {
        configuration.label
            .vosFont(WorkspaceText.meta.size + 0.5, weight: .medium, monospacedDigit: monospacedDigit)
            .lineLimit(1)
            .minimumScaleFactor(0.85)
            .padding(.horizontal, compact ? 9 : 12)
            .frame(minHeight: compact ? 25 : 29)
            .foregroundStyle(foreground)
            .background(background, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                if emphasis == .secondary {
                    RoundedRectangle(cornerRadius: radius).strokeBorder(palette.border, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: radius))
            .opacity(opacity)
            .onHover { hovered = $0 }
            .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { hovered = false }
            }
    }

    private var foreground: Color {
        switch emphasis {
        case .primary: palette.canvas
        case .secondary: palette.text
        case .quiet: palette.accent
        case .destructive: palette.danger
        }
    }

    private var background: Color {
        switch emphasis {
        case .primary: hovered && isEnabled ? palette.accent.opacity(0.88) : palette.accent
        case .secondary: hovered && isEnabled ? palette.hover : palette.surface
        case .quiet, .destructive: hovered && isEnabled ? palette.hover : .clear
        }
    }

    private var opacity: Double {
        if !isEnabled { return 0.4 }
        return configuration.isPressed ? 0.72 : 1
    }
}

extension ButtonStyle where Self == WorkspaceButtonStyle {
    /// The single committed action on a surface.
    static var workspacePrimary: WorkspaceButtonStyle { .init(emphasis: .primary) }
    /// Every other action: visible, bordered, never reading as disabled.
    static var workspaceSecondary: WorkspaceButtonStyle { .init(emphasis: .secondary) }
    /// Accent text actions embedded in copy or headers.
    static var workspaceQuiet: WorkspaceButtonStyle { .init(emphasis: .quiet) }
    static var workspaceDestructive: WorkspaceButtonStyle { .init(emphasis: .destructive) }
    /// Smaller secondary for dense rows.
    static var workspaceSecondaryCompact: WorkspaceButtonStyle { .init(emphasis: .secondary, compact: true) }
    static var workspaceQuietCompact: WorkspaceButtonStyle { .init(emphasis: .quiet, compact: true) }
}

// MARK: - Badges

/// Counts and states share one capsule. Neutral carries counts, accent an
/// active outcome, warning an unresolved conflict.
struct WorkspaceBadge: View {
    enum Tone { case neutral, accent, warning, danger, success }
    @Environment(\.workspacePalette) private var palette
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        Text(text)
            .vosFont(WorkspaceText.caption.size, weight: .semibold, monospacedDigit: true)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7).padding(.vertical, 2.5)
            .background(tint.opacity(0.13), in: Capsule())
            .accessibilityLabel(text)
    }

    private var foreground: Color {
        switch tone {
        case .neutral: palette.secondaryText
        case .accent: palette.accent
        case .warning: palette.warning
        case .danger: palette.danger
        case .success: palette.success
        }
    }

    private var tint: Color {
        switch tone {
        case .neutral: palette.text
        default: foreground
        }
    }
}

// MARK: - Stat lines

/// Left-aligned flow: each child keeps its ideal width and wraps to the next
/// line when the row is full. Auxiliary stat lines use it so a scoped
/// sentence stays on one line at standard sizes and wraps instead of
/// truncating when the reader enlarges text.
struct WorkspaceFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var lineWidth: CGFloat = 0
        var width: CGFloat = 0
        var height: CGFloat = 0
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let advance = lineWidth == 0 ? size.width : horizontalSpacing + size.width
            if lineWidth > 0, lineWidth + advance > maxWidth {
                width = max(width, lineWidth)
                height += lineHeight + verticalSpacing
                lineWidth = size.width
                lineHeight = size.height
            } else {
                lineWidth += advance
                lineHeight = max(lineHeight, size.height)
            }
        }
        return CGSize(width: proposal.width ?? max(width, lineWidth), height: height + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var lineHeight: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX, x + horizontalSpacing + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + verticalSpacing
                lineHeight = 0
            }
            if x > bounds.minX { x += horizontalSpacing }
            subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width
            lineHeight = max(lineHeight, size.height)
        }
    }
}

/// Aggregate numbers read as a sentence, never as a dashboard: the line names
/// the range it counted over, each figure carries its unit and, where it
/// matters, its window, and a linked figure jumps to the section that holds
/// it. Everything stays at auxiliary size so the page's real work keeps the
/// first screen.
struct WorkspaceStatLine: View {
    struct Stat: Identifiable {
        let label: String
        let value: String
        var note: String? = nil
        var help: String? = nil
        var action: (() -> Void)? = nil
        var id: String { label }
        /// "84 项待补结果（累计）" — the one string read by VoiceOver and help.
        var text: String { value + label + (note.map { "（" + $0 + "）" } ?? "") }
    }

    @Environment(\.workspacePalette) private var palette
    let caption: String
    let stats: [Stat]

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 16) {
                captionLabel
                statsFlow
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: 6) {
                captionLabel
                statsFlow
            }
        }
    }

    private var captionLabel: some View {
        Text(caption).vosFont(WorkspaceText.caption.size, weight: .semibold)
            .foregroundStyle(palette.tertiaryText)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var statsFlow: some View {
        WorkspaceFlowLayout(horizontalSpacing: 8, verticalSpacing: 6) {
            ForEach(Array(stats.enumerated()), id: \.element.id) { index, stat in
                statView(stat, leadingDot: index > 0)
            }
        }
    }

    @ViewBuilder private func statView(_ stat: Stat, leadingDot: Bool) -> some View {
        // Help 文案先成形再传入：内联字符串拼接会拖垮整条 Button 修饰链的类型检查。
        let jumpHelp = stat.help ?? "跳到「" + stat.label + "」所在区块"
        if let action = stat.action {
            Button(action: action) { statText(stat, leadingDot: leadingDot) }
                .buttonStyle(.workspaceQuietCompact)
                .help(jumpHelp)
                .accessibilityLabel(stat.text)
                .accessibilityHint(jumpHelp)
        } else {
            statText(stat, leadingDot: leadingDot).foregroundStyle(palette.secondaryText)
                .accessibilityElement(children: .combine)
        }
    }

    private func statText(_ stat: Stat, leadingDot: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if leadingDot {
                Text("·").vosFont(WorkspaceText.meta).foregroundStyle(palette.disabledText)
                    .accessibilityHidden(true)
            }
            Text(stat.value).vosFont(WorkspaceText.meta.size, weight: .semibold, monospacedDigit: true)
            Text(stat.label).vosFont(WorkspaceText.meta)
            if let note = stat.note {
                Text(note).vosFont(WorkspaceText.caption).foregroundStyle(palette.tertiaryText)
            }
        }
        .lineLimit(1)
    }
}

// MARK: - Page and section headers

/// Every page opens with the same block: optional eyebrow, a page title, an
/// optional one-line explanation, and actions pinned to the right.
struct WorkspacePageHeading<Trailing: View>: View {
    @Environment(\.workspacePalette) private var palette
    var eyebrow: String = ""
    let title: String
    var subtitle: String = ""
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 16) {
                titleBlock
                Spacer(minLength: 12)
                trailing()
            }
            VStack(alignment: .leading, spacing: 12) {
                titleBlock
                trailing()
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !eyebrow.isEmpty {
                Text(eyebrow)
                    .vosFont(WorkspaceText.caption.size, weight: .semibold, design: .monospaced)
                    .tracking(1.4).textCase(.uppercase).foregroundStyle(palette.accent)
            }
            Text(title).vosFont(WorkspaceText.pageTitle).accessibilityAddTraits(.isHeader)
            if !subtitle.isEmpty {
                Text(subtitle).vosFont(WorkspaceText.body).foregroundStyle(palette.secondaryText)
                    .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

extension WorkspacePageHeading where Trailing == EmptyView {
    init(eyebrow: String = "", title: String, subtitle: String = "") {
        self.init(eyebrow: eyebrow, title: title, subtitle: subtitle) { EmptyView() }
    }
}

/// A section inside a page: title, optional count, trailing actions.
struct WorkspaceSectionHeading<Trailing: View>: View {
    @Environment(\.workspacePalette) private var palette
    let title: String
    var count: String? = nil
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).vosFont(WorkspaceText.sectionTitle).accessibilityAddTraits(.isHeader)
            if let count {
                Text(count).vosFont(WorkspaceText.meta, monospacedDigit: true).foregroundStyle(palette.tertiaryText)
            }
            Spacer(minLength: 8)
            trailing()
        }
    }
}

extension WorkspaceSectionHeading where Trailing == EmptyView {
    init(_ title: String, count: String? = nil) {
        self.init(title: title, count: count) { EmptyView() }
    }
}

// MARK: - Cards

/// Raised content surface. All cards share the same radius, padding rhythm and
/// hairline, so a page never drifts into a different container style.
struct WorkspaceCard<Content: View>: View {
    @Environment(\.workspacePalette) private var palette
    var padding: CGFloat = WorkspaceMetrics.cardPadding
    var radius: CGFloat = WorkspaceMetrics.sectionRadius
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(padding)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: radius))
            .overlay {
                RoundedRectangle(cornerRadius: radius).strokeBorder(palette.border, lineWidth: 1)
            }
    }
}

/// One card per class of settings. The header sits closer to its first row
/// than to the previous card, so proximity binds it to what it labels.
struct WorkspaceSettingsCard<Content: View>: View {
    @Environment(\.workspacePalette) private var palette
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).vosFont(WorkspaceText.rowTitle).foregroundStyle(palette.text)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 10)
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface)
            .overlay(alignment: .top) { WorkspaceListDivider() }
            .overlay(alignment: .bottom) { WorkspaceListDivider() }
        }
    }
}

/// Label column plus one right-aligned control; every settings row shares it.
struct WorkspaceSettingsRow<Trailing: View>: View {
    @Environment(\.workspacePalette) private var palette
    let title: String
    var subtitle: String? = nil
    var showsDivider = true
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider { WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset) }
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).vosFont(WorkspaceText.body).foregroundStyle(palette.text)
                    if let subtitle {
                        Text(subtitle).vosFont(WorkspaceText.meta).foregroundStyle(palette.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 12)
                trailing()
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, WorkspaceMetrics.rowPadding)
            .frame(minHeight: 46)
        }
    }
}

struct WorkspaceSettingsNavRow: View {
    @Environment(\.workspacePalette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let title: String
    var subtitle: String? = nil
    var showsDivider = true
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            WorkspaceSettingsRow(title: title, subtitle: subtitle, showsDivider: showsDivider) {
                WorkspaceRowChevron()
            }
            .background(hovered ? palette.hover : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(reduceMotion ? nil : WorkspaceMotion.hover, value: hovered)
    }
}

struct WorkspaceSettingsValueRow: View {
    @Environment(\.workspacePalette) private var palette
    let label: String
    var detail: String? = nil
    let value: String
    var emphasized = false
    var showsDivider = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if showsDivider { WorkspaceListDivider().padding(.horizontal, WorkspaceMetrics.rowInset) }
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(label).vosFont(emphasized ? WorkspaceText.body.size + 0.5 : WorkspaceText.body.size,
                                     weight: emphasized ? .semibold : .regular)
                    .foregroundStyle(palette.text)
                if let detail {
                    Text(detail).vosFont(WorkspaceText.meta).foregroundStyle(palette.tertiaryText)
                }
                Spacer(minLength: 12)
                Text(value).vosFont(WorkspaceText.body, monospacedDigit: true)
                    .foregroundStyle(emphasized ? palette.text : palette.secondaryText)
            }
            .padding(.horizontal, WorkspaceMetrics.rowInset).padding(.vertical, 10)
            .frame(minHeight: 38)
        }
    }
}
