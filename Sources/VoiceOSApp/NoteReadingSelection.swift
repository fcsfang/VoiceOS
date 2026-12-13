import AppKit
import SwiftUI

/// One selection across the note's text views. SwiftUI still lays out the
/// article, including the controls and diagrams between selectable passages.
@MainActor
final class NoteReadingSelection {
    private struct Point {
        let view: NoteReadingTextView
        let offset: Int
    }

    private let views = NSHashTable<NoteReadingTextView>.weakObjects()
    private var anchor: Point?
    private var selected: [NoteReadingTextView] = []

    func attach(_ view: NoteReadingTextView) { views.add(view) }

    func detach(_ view: NoteReadingTextView) {
        if anchor?.view === view || selected.contains(where: { $0 === view }) { clear() }
        views.remove(view)
    }

    func clear(excluding focused: NoteReadingTextView? = nil) {
        for view in selected where view !== focused {
            view.setSelectedRange(NSRange(location: 0, length: 0))
        }
        selected.removeAll()
        anchor = nil
    }

    func begin(at point: NSPoint, in view: NoteReadingTextView, extending: Bool) {
        if !extending || anchor == nil {
            clear()
            anchor = Point(view: view, offset: view.offset(at: point))
        }
        extend(to: point, in: view)
    }

    func extend(to point: NSPoint, in view: NoteReadingTextView) {
        guard let window = view.window, let anchor, anchor.view.window === window else { return }
        let inOrder = ordered(in: window)
        guard let head = inOrder.first, let tail = inOrder.last else { return }
        let endpoint: Point
        if point.y > head.convert(head.bounds, to: nil).maxY {
            endpoint = Point(view: head, offset: 0)
        } else if let target = inOrder.first(where: { $0.convert($0.bounds, to: nil).minY <= point.y }) {
            endpoint = Point(view: target, offset: target.offset(at: point))
        } else {
            endpoint = Point(view: tail, offset: tail.string.utf16.count)
        }
        apply(from: anchor, to: endpoint, in: inOrder)
    }

    func selectAll(in view: NoteReadingTextView) {
        guard let window = view.window else { return }
        let inOrder = ordered(in: window)
        guard let head = inOrder.first, let tail = inOrder.last else { return }
        let start = Point(view: head, offset: 0)
        anchor = start
        apply(from: start, to: Point(view: tail, offset: tail.string.utf16.count), in: inOrder)
    }

    func copy(from source: NoteReadingTextView) -> Bool {
        let pieces = selected.compactMap { view -> String? in
            guard view.window === source.window else { return nil }
            let range = view.selectedRange()
            let text = view.string as NSString
            guard range.location != NSNotFound, range.length > 0, NSMaxRange(range) <= text.length else { return nil }
            return text.substring(with: range)
        }
        guard !pieces.isEmpty else { return false }
        NSPasteboard.general.clearContents()
        return NSPasteboard.general.setString(pieces.joined(separator: "\n\n"), forType: .string)
    }

    var hasSelection: Bool { !selected.isEmpty }

    private func ordered(in window: NSWindow) -> [NoteReadingTextView] {
        views.allObjects.filter { $0.window === window && !$0.isHiddenOrHasHiddenAncestor && !$0.string.isEmpty }
            .map { ($0, $0.convert($0.bounds, to: nil).midY) }
            .sorted { $0.1 > $1.1 }
            .map(\.0)
    }

    func adoptSelection(in view: NoteReadingTextView) {
        let range = view.selectedRange()
        guard range.location != NSNotFound, range.length > 0 else { return }
        anchor = Point(view: view, offset: range.location)
        selected = [view]
    }

    private func apply(from anchor: Point, to endpoint: Point, in views: [NoteReadingTextView]) {
        guard let first = views.firstIndex(where: { $0 === anchor.view }),
              let last = views.firstIndex(where: { $0 === endpoint.view }) else { return }
        let forward = first < last || (first == last && anchor.offset <= endpoint.offset)
        let start = forward ? anchor : endpoint
        let end = forward ? endpoint : anchor
        var next: [NoteReadingTextView] = []
        for view in views[min(first, last)...max(first, last)] {
            let length = view.string.utf16.count
            let lower = view === start.view ? min(start.offset, length) : 0
            let upper = view === end.view ? min(end.offset, length) : length
            let range = NSRange(location: lower, length: upper - lower)
            if view.selectedRange() != range { view.setSelectedRange(range) }
            if range.length > 0 { next.append(view) }
        }
        let stillSelected = Set(next.map(ObjectIdentifier.init))
        for view in selected where !stillSelected.contains(ObjectIdentifier(view)) && view.selectedRange().length > 0 {
            view.setSelectedRange(NSRange(location: 0, length: 0))
        }
        selected = next
    }
}

struct NoteSelectableText: NSViewRepresentable {
    let text: NSAttributedString
    let selection: NoteReadingSelection
    var sourceLabel: String?
    var openSource: (() -> Void)?
    var discuss: (() -> Void)?
    var focusPassage: (() -> Void)?

    func makeNSView(context: Context) -> NoteReadingTextView {
        let view = NoteReadingTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.isHorizontallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.selection = selection
        selection.attach(view)
        return view
    }

    func updateNSView(_ view: NoteReadingTextView, context: Context) {
        if view.selection !== selection {
            view.selection?.detach(view)
            view.selection = selection
            selection.attach(view)
        }
        if view.readingText != text {
            if view.string != text.string { selection.clear() }
            view.setReadingText(text)
        }
        view.sourceLabel = sourceLabel
        view.openSource = openSource
        view.discuss = discuss
        view.focusPassage = focusPassage
    }

    static func dismantleNSView(_ view: NoteReadingTextView, coordinator: ()) {
        view.selection?.detach(view)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: NoteReadingTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0, width.isFinite else { return nil }
        return CGSize(width: width, height: view.measuredHeight(for: width))
    }
}

final class NoteReadingTextView: NSTextView {
    weak var selection: NoteReadingSelection?
    var sourceLabel: String?
    var openSource: (() -> Void)?
    var discuss: (() -> Void)?
    var focusPassage: (() -> Void)?
    private(set) var readingText: NSAttributedString?
    private var trackingSelection = false
    private var measuredHeights: [CGFloat: CGFloat] = [:]
    private lazy var sizingText: NSTextStorage = {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        let container = NSTextContainer()
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return storage
    }()

    func setReadingText(_ text: NSAttributedString) {
        // TextKit may normalize attributes in its own storage after layout.
        let input = NSAttributedString(attributedString: text)
        readingText = input
        textStorage?.setAttributedString(input)
        sizingText.setAttributedString(input)
        measuredHeights.removeAll(keepingCapacity: true)
    }

    func measuredHeight(for width: CGFloat) -> CGFloat {
        if let height = measuredHeights[width] { return height }
        let layout = sizingText.layoutManagers[0]
        let container = layout.textContainers[0]
        // SwiftUI may ask about several different widths before choosing a
        // frame. Measuring must never change the container drawing the text.
        container.containerSize = NSSize(width: width, height: .greatestFiniteMagnitude)
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).maxY)
        // Bound storage while a live resize proposes continuously changing widths.
        if measuredHeights.count == 8 { measuredHeights.removeAll(keepingCapacity: true) }
        measuredHeights[width] = height
        return height
    }

    func offset(at windowPoint: NSPoint) -> Int {
        let point = convert(windowPoint, from: nil)
        if point.y < bounds.minY { return 0 }
        if point.y >= bounds.maxY { return string.utf16.count }
        return min(max(0, characterIndexForInsertion(at: point)), string.utf16.count)
    }

    override func mouseDown(with event: NSEvent) {
        guard let selection, event.clickCount == 1 else {
            selection?.clear()
            super.mouseDown(with: event)
            selection?.adoptSelection(in: self)
            return
        }
        window?.makeFirstResponder(self)
        trackingSelection = true
        selection.begin(at: event.locationInWindow, in: self, extending: event.modifierFlags.contains(.shift))
    }

    override func mouseDragged(with event: NSEvent) {
        guard trackingSelection else { super.mouseDragged(with: event); return }
        autoscroll(with: event)
        selection?.extend(to: event.locationInWindow, in: self)
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingSelection else { super.mouseUp(with: event); return }
        trackingSelection = false
        selection?.extend(to: event.locationInWindow, in: self)
        if selection?.hasSelection == false, !event.modifierFlags.contains(.shift) { focusPassage?() }
    }

    override func copy(_ sender: Any?) {
        if selection?.copy(from: self) != true { super.copy(sender) }
    }

    override func selectAll(_ sender: Any?) {
        if let selection { selection.selectAll(in: self) }
        else { super.selectAll(sender) }
    }

    override func keyDown(with event: NSEvent) {
        guard !event.modifierFlags.contains(.command) else { super.keyDown(with: event); return }
        selection?.clear(excluding: self)
        super.keyDown(with: event)
        selection?.adoptSelection(in: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        for (title, action) in [("复制", #selector(copy(_:))), ("全选正文", #selector(selectAll(_:)))] {
            menu.addItem(withTitle: title, action: action, keyEquivalent: "").target = self
        }
        if openSource != nil || discuss != nil { menu.addItem(.separator()) }
        if let sourceLabel, openSource != nil {
            menu.addItem(withTitle: sourceLabel, action: #selector(openParagraphSource), keyEquivalent: "").target = self
        }
        if discuss != nil {
            menu.addItem(withTitle: "讨论这一段", action: #selector(discussParagraph), keyEquivalent: "").target = self
        }
        return menu
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)), selection?.hasSelection == true { return true }
        return super.validateUserInterfaceItem(item)
    }

    @objc private func openParagraphSource() { openSource?() }
    @objc private func discussParagraph() { discuss?() }
}
