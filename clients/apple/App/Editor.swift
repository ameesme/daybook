import SwiftUI

@MainActor
protocol EditorHost: AnyObject {
    var storage: NSTextStorage { get }
    var selection: NSRange { get set }
    var hasFocus: Bool { get }
    var composing: Bool { get }
    func setTyping(_ attributes: [NSAttributedString.Key: Any])
    func resized()
    func reveal()
    func focus()
    func stepped()
    func marked(_ on: Set<Format>)
    func coding(_ on: Bool)
    func opening(_ on: Bool)
}

enum Format: Hashable {
    case bold, italic, underline, heading, todo, list, code
}

// The editing rules shared by the Mac and iPhone text views: styling, undo, and the commands.
@MainActor
final class EditorCore {
    let doc: Doc
    weak var host: (any EditorHost)?
    var dragging = false

    private var styler = Styler()
    private var value = ""
    private var keys: [LineKey] = []
    private var seen = -1
    private var selBefore = NSRange(location: 0, length: 0)
    private var undoStack: [(String, NSRange)] = []
    private var redoStack: [(String, NSRange)] = []
    private var typing = false
    private var lastEdit = Date.distantPast
    private var stepStart = Date.distantPast
    private var walking: Task<Void, Never>?
    private var shown: Set<Format> = []
    private var coding = false
    private var opening = false

    init(doc: Doc) {
        self.doc = doc
    }

    private var ns: NSString { value as NSString }

    // A phone has been seen making the view twice for one editor, so every view handed over starts from nothing.
    func attach(_ host: any EditorHost) {
        self.host = host
        doc.editor = self
        seen = -1
        coding = false
        opening = false
        sync()
    }

    func sync() {
        guard let host else { return }
        let plain = doc.plain
        if seen == doc.version, plain == styler.plain { return }
        let first = seen < 0
        seen = doc.version
        styler.plain = plain
        let old = ns, sel = host.selection, keep = host.hasFocus && !first
        if doc.text != value || first {
            put(doc.text, in: NSRange(location: 0, length: host.storage.length), of: host)
            keys = []
            undoStack = []
            redoStack = []
        }
        restyle(force: true)
        if keep {
            let a = EditEngine.move(sel.location, from: old, to: ns), b = EditEngine.move(NSMaxRange(sel), from: old, to: ns)
            host.selection = NSRange(location: a, length: max(0, b - a))
        }
        host.resized()
    }

    private func lineIndex(_ pos: Int) -> Int {
        var n = 0
        let s = ns, end = min(pos, s.length)
        var i = 0
        while i < end {
            if s.character(at: i) == 10 { n += 1 }
            i += 1
        }
        return n
    }

    private func activeLines() -> ClosedRange<Int>? {
        guard let host, host.hasFocus else { return nil }
        let sel = host.selection
        return lineIndex(sel.location)...lineIndex(NSMaxRange(sel))
    }

    @discardableResult
    func restyle(force: Bool = false) -> Bool {
        guard let host, !host.composing else { return false }
        let lines = Markdown.lines(value, asIs: styler.plain), active = activeLines()
        let fences = Markdown.openFences(lines, selected: active)
        let next = lines.enumerated().map { LineKey(text: $1.text, inCode: $1.inCode, active: $1.fence ? fences.contains($0) : active?.contains($0) ?? false, first: $0 == 0, above: $1.above, below: $1.below, tokens: $1.tokens) }
        var p = 0, s = 0
        if !force {
            let n = min(keys.count, next.count)
            while p < n, keys[p] == next[p] { p += 1 }
            while s < n - p, keys[keys.count - 1 - s] == next[next.count - 1 - s] { s += 1 }
            if keys.count == next.count, p + s >= next.count { return false }
        }
        keys = next
        var loc = 0
        for i in 0..<p { loc += (next[i].text as NSString).length + 1 }
        let ts = host.storage
        ts.beginEditing()
        for i in p..<(next.count - s) {
            let text = next[i].text as NSString
            let length = text.length + (i < next.count - 1 ? 1 : 0)
            if length > 0, loc + length <= ts.length {
                styler.apply(to: ts, range: NSRange(location: loc, length: length), line: text, key: next[i])
            }
            loc += text.length + 1
        }
        ts.endEditing()
        host.setTyping(styler.typing)
        return true
    }

    // The formats that hold where the cursor is, for the bar over the keyboard to show.
    private func formats() -> Set<Format> {
        guard let host, host.hasFocus, !styler.plain else { return [] }
        let at = sel.location, line = EditEngine.lineAt(ns, at), index = lineIndex(at)
        let style = Markdown.line(line.text, inCode: keys.indices.contains(index) && keys[index].inCode, asIs: false)
        var on: Set<Format> = inCode() ? [.code] : []
        switch style.kind {
        case .heading: on.insert(.heading)
        case .todo: on.insert(.todo)
        case .bullet: on.insert(.list)
        default: break
        }
        let offset = at - line.start
        for span in style.spans where offset > span.range.location && offset < NSMaxRange(span.range) {
            switch span.style {
            case .bold: on.insert(.bold)
            case .italic: on.insert(.italic)
            case .underline: on.insert(.underline)
            default: break
            }
        }
        return on
    }

    private func inCode() -> Bool {
        guard let host, host.hasFocus, !styler.plain else { return false }
        let index = lineIndex(host.selection.location)
        return keys.indices.contains(index) && (keys[index].inCode || Markdown.isFence(keys[index].text as NSString))
    }

    private func report() {
        let code = inCode()
        if code != coding {
            coding = code
            host?.coding(code)
        }
        let first = !code && !styler.plain && EditEngine.opening(ns, sel: sel)
        if first != opening {
            opening = first
            host?.opening(first)
        }
        let on = formats()
        if on == shown { return }
        shown = on
        host?.marked(on)
    }

    private var changing = false

    private func remember(step: Bool, sel: NSRange) {
        let now = Date()
        if step || !typing || now.timeIntervalSince(lastEdit) > 0.7 || now.timeIntervalSince(stepStart) > 2.5 {
            undoStack.append((value, sel))
            if undoStack.count > 300 { undoStack.removeFirst() }
            stepStart = now
        }
        typing = !step
        lastEdit = now
        redoStack = []
    }

    private func after(reveal: Bool = true) {
        guard let host else { return }
        restyle()
        doc.edited(value)
        host.resized()
        report()
        if reveal { host.reveal() }
    }

    func willChange() {
        if let host { selBefore = host.selection }
    }

    // Text still being composed (an input method, a prediction) is not the note yet.
    func didChange() {
        guard let host, !host.composing, !changing else { return }
        let next = host.storage.string
        if next == value { return }
        remember(step: false, sel: selBefore)
        value = next
        after()
    }

    func perform(_ edit: Edit?, reveal: Bool = true) {
        guard let host, !host.composing, let edit, edit.range.location >= 0, NSMaxRange(edit.range) <= ns.length else { return }
        remember(step: true, sel: host.selection)
        if edit.insert.contains("\n") || ns.substring(with: edit.range).contains("\n") { keys = [] }
        put(edit.insert, in: edit.range, of: host)
        if host.hasFocus { host.selection = clamp(edit.selection) }
        after(reveal: reveal)
    }

    private func clamp(_ r: NSRange) -> NSRange {
        let a = min(max(0, r.location), ns.length)
        return NSRange(location: a, length: min(r.length, ns.length - a))
    }

    // The text view reports a changed selection halfway through a replacement, before the new text is known here.
    private func put(_ text: String, in range: NSRange, of host: EditorHost) {
        changing = true
        host.storage.replaceCharacters(in: range, with: text)
        value = host.storage.string
        changing = false
    }

    private func swap(forward: Bool) -> Bool {
        guard let host, let step = forward ? redoStack.popLast() : undoStack.popLast() else { return false }
        let now = (value, host.selection)
        if forward { undoStack.append(now) } else { redoStack.append(now) }
        put(step.0, in: NSRange(location: 0, length: host.storage.length), of: host)
        keys = []
        host.selection = clamp(step.1)
        after()
        return true
    }

    // Undo first walks back through what was typed here, then on through every saved version.
    func undo(forward: Bool = false) {
        if swap(forward: forward) { return }
        let before = walking, doc = doc
        walking = Task { [weak self] in
            await before?.value
            if await doc.travel(forward ? 1 : -1) { self?.host?.stepped() }
        }
    }

    func selectionChanged() {
        guard let host, !host.composing, !dragging, !changing else { return }
        if host.storage.string != value { didChange() }
        if restyle() { host.resized() }
        report()
        guard doc.freshDir != nil, host.hasFocus else { return }
        let lines = ns.components(separatedBy: "\n")
        let first = lines.firstIndex { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? -1
        if lineIndex(host.selection.location) > first { doc.model?.settle(doc) }
    }

    func focusChanged(restyling: Bool = true) {
        if let host, !host.composing, host.storage.string != value { didChange() }
        guard let host else { return }
        if restyling, restyle() { host.resized() }
        report()
        if host.hasFocus {
            doc.editor = self
            doc.model?.focused = doc
            doc.model?.focusedID = doc.id
            doc.model?.typing = true
        } else {
            if doc.model?.focused === doc {
                doc.model?.focused = nil
                doc.model?.focusedID = nil
                doc.model?.typing = false
            }
            if doc.freshDir != nil { doc.model?.settle(doc) }
        }
    }

    func focus(at position: Int? = nil) {
        guard let host else { return }
        host.focus()
        host.selection = NSRange(location: min(position ?? ns.length, ns.length), length: 0)
        selectionChanged()
        host.reveal()
    }

    private var sel: NSRange { clamp(host?.selection ?? NSRange(location: 0, length: 0)) }

    func enter() { if !fence() { perform(EditEngine.enter(ns, sel: sel)) } }
    func tab(back: Bool) { if back || !fence() { perform(EditEngine.tab(ns, sel: sel, back: back)) } }

    func fence() -> Bool {
        guard !styler.plain, host?.composing == false, let edit = EditEngine.fence(ns, sel: sel) else { return false }
        perform(edit)
        return true
    }

    func bold() { perform(EditEngine.wrap(ns, sel: sel, open: "**")) }
    func italic() { perform(EditEngine.wrap(ns, sel: sel, open: "*")) }
    func underline() { perform(EditEngine.wrap(ns, sel: sel, open: "<u>", close: "</u>")) }
    func heading() { perform(EditEngine.prefix(ns, sel: sel, kind: .heading)) }
    func todo() { perform(EditEngine.prefix(ns, sel: sel, kind: .todo)) }
    func list() { perform(EditEngine.prefix(ns, sel: sel, kind: .list)) }
    func code() { if !styler.plain { perform(EditEngine.code(ns, sel: sel)) } }
    func toggle() { perform(EditEngine.toggleTodo(ns, line: EditEngine.lineAt(ns, sel.location), sel: sel)) }

    func insert(_ text: String, in range: NSRange) {
        let clean = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        perform(Edit(range: range, insert: clean, selection: NSRange(location: range.location + (clean as NSString).length, length: 0)))
    }

    // A press on a box ticks it and nothing else: the cursor stays where it was.
    // What a hold on a line would pick up, and where that could be put down again.
    func liftable(line: Int) -> (block: Range<Int>, landings: [Int])? {
        guard let host, !host.composing, !styler.plain, !doc.binary else { return nil }
        let lines = Markdown.lines(value, asIs: false)
        guard let block = EditEngine.block(lines, at: line) else { return nil }
        return (block, EditEngine.landings(lines, moving: block))
    }

    func move(lines block: Range<Int>, to: Int) {
        perform(EditEngine.moveLines(ns, lines: block, to: to), reveal: false)
    }

    func tick(at index: Int) {
        guard index <= ns.length else { return }
        perform(EditEngine.toggleTodo(ns, line: EditEngine.lineAt(ns, index), sel: sel), reveal: false)
    }

    func link(at index: Int) -> URL? {
        guard let host, index < host.storage.length, let href = host.storage.attribute(.dbLink, at: index, effectiveRange: nil) as? String,
              href.hasPrefix("http://") || href.hasPrefix("https://") else { return nil }
        return URL(string: href)
    }
}

private func makeStack() -> (NSTextStorage, MarkLayoutManager, NSTextContainer) {
    let storage = NSTextStorage(), layout = MarkLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 320, height: CGFloat.greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = true
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    return (storage, layout, container)
}

// Where the lines of a note lie, for picking one up and putting it down elsewhere.
extension MarkLayoutManager {
    private var text: NSString { (textStorage?.string ?? "") as NSString }

    var starts: [Int] {
        let s = text
        var out = [0]
        for i in 0..<s.length where s.character(at: i) == 10 { out.append(i + 1) }
        return out
    }

    func line(at point: CGPoint, _ starts: [Int], in container: NSTextContainer) -> Int? {
        guard text.length > 0 else { return nil }
        let g = glyphIndex(for: point, in: container)
        let frag = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        guard frag.minY <= point.y, point.y <= frag.maxY else { return nil }
        let at = characterIndexForGlyph(at: g)
        return starts.lastIndex { $0 <= at }
    }

    // The top of a line, or the foot of the text for the line after the last.
    func edge(_ line: Int, _ starts: [Int], in container: NSTextContainer) -> CGFloat {
        let at = line < starts.count ? starts[line] : text.length
        if at < text.length { return lineFragmentRect(forGlyphAt: glyphIndexForCharacter(at: at), effectiveRange: nil).minY }
        return line < starts.count && extraLineFragmentRect.height > 0 ? extraLineFragmentRect.minY : usedRect(for: container).maxY
    }

    func frame(of lines: Range<Int>, _ starts: [Int], in container: NSTextContainer, width: CGFloat) -> CGRect {
        let s = text, last = (lines.upperBound < starts.count ? starts[lines.upperBound] : s.length) - 1
        func style(_ at: Int) -> NSParagraphStyle? {
            at >= 0 && at < s.length ? textStorage?.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle : nil
        }
        let above = style(starts[lines.lowerBound])?.paragraphSpacingBefore ?? 0
        // The last line of a text has no spacing under it.
        let ended = last >= 0 && last < s.length && s.character(at: last) == 10
        let below = ended ? style(last).map { $0.paragraphSpacing + $0.lineSpacing } ?? 0 : 0
        let top = edge(lines.lowerBound, starts, in: container) + above, bottom = edge(lines.upperBound, starts, in: container) - below
        return CGRect(x: 0, y: top, width: width, height: max(bottom - top, 1)).insetBy(dx: -Theme.s, dy: -2)
    }
}

#if os(macOS)

final class MarkdownTextView: NSTextView, EditorHost, NSTextViewDelegate {
    let core: EditorCore
    private let marks: MarkLayoutManager
    private let keep: NSTextStorage

    init(core: EditorCore) {
        self.core = core
        let (storage, layout, container) = makeStack()
        marks = layout
        keep = storage
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 26), textContainer: container)
        delegate = self
        isRichText = false
        allowsUndo = false
        drawsBackground = false
        textContainerInset = .zero
        isVerticallyResizable = false
        isHorizontallyResizable = false
        isAutomaticQuoteSubstitutionEnabled = false
        isAutomaticDashSubstitutionEnabled = false
        isAutomaticTextReplacementEnabled = false
        isContinuousSpellCheckingEnabled = true
        insertionPointColor = Theme.fg
        selectedTextAttributes = [.backgroundColor: Theme.selection]
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var storage: NSTextStorage { keep }

    var selection: NSRange {
        get { selectedRange() }
        set { setSelectedRange(newValue) }
    }

    var hasFocus: Bool { window?.firstResponder === self }
    var composing: Bool { hasMarkedText() }

    func setTyping(_ attributes: [NSAttributedString.Key: Any]) { typingAttributes = attributes }

    func resized() {
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    var corner = false {
        didSet { if corner != oldValue { needsLayout = true } }
    }

    private var cut = CGRect.null

    override func layout() {
        super.layout()
        let want = corner ? CGRect(x: bounds.width - 28, y: 0, width: 28, height: 26) : CGRect.null
        if want == cut { return }
        cut = want
        textContainer?.exclusionPaths = corner ? [NSBezierPath(rect: want)] : []
        invalidateIntrinsicContentSize()
    }

    func reveal() {
        guard hasFocus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hasFocus else { return }
            self.scrollRangeToVisible(self.selectedRange())
        }
    }

    func focus() {
        wanted = true
        window?.makeFirstResponder(self)
        wanted = false
    }

    private var wanted = false

    // A window that looks for something to focus picks the first text it finds, so only a click, a tab or the app itself may.
    override var acceptsFirstResponder: Bool {
        if wanted || hasFocus { return true }
        guard let event = NSApp.currentEvent else { return false }
        return event.type == .leftMouseDown || event.type == .rightMouseDown || event.type == .keyDown && event.keyCode == 48
    }

    override func setAccessibilityFocused(_ focused: Bool) {
        if focused { focus() } else { super.setAccessibilityFocused(focused) }
    }

    func stepped() {}
    func marked(_ on: Set<Format>) { core.doc.model?.formats = on }

    func coding(_ on: Bool) {
        isAutomaticSpellingCorrectionEnabled = !on && NSSpellChecker.isAutomaticSpellingCorrectionEnabled
    }

    func opening(_ on: Bool) {}

    override func setSpellingState(_ value: Int, range: NSRange) {
        if value != 0, core.doc.plain { return }
        if value != 0, range.location < storage.length, storage.attribute(.dbBlock, at: range.location, effectiveRange: nil) as? String == "code" { return }
        super.setSpellingState(value, range: range)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { core.doc.editor = core }
        if window == nil { DispatchQueue.main.async { [core] in core.focusChanged(restyling: false) } }
        guard window != nil, core.doc.autofocus else { return }
        core.doc.autofocus = false
        DispatchQueue.main.async { [core] in core.focus() }
    }

    func height(for width: CGFloat) -> CGFloat {
        guard let container = textContainer else { return 26 }
        if abs(container.size.width - width) > 0.5 { container.size = CGSize(width: width, height: .greatestFiniteMagnitude) }
        marks.ensureLayout(for: container)
        return max(ceil(marks.usedRect(for: container).height), ceil(Styler.body * 1.6))
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: height(for: max(bounds.width, 50)))
    }

    func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
        core.willChange()
        if replacementString == " ", range == selectedRange(), core.fence() { return false }
        if let s = replacementString, s.contains("\r") {
            core.insert(s, in: range)
            return false
        }
        return true
    }

    func textDidChange(_ notification: Notification) { core.didChange() }
    func textViewDidChangeSelection(_ notification: Notification) { core.selectionChanged() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(insertNewline(_:)), #selector(insertLineBreak(_:)): core.enter()
        case #selector(insertTab(_:)): core.tab(back: false)
        case #selector(insertBacktab(_:)): core.tab(back: true)
        case #selector(cancelOperation(_:)): window?.makeFirstResponder(nil)
        case #selector(complete(_:)) where NSApp.currentEvent?.keyCode == 53: window?.makeFirstResponder(nil)
        default: return false
        }
        return true
    }

    override func becomeFirstResponder() -> Bool {
        guard acceptsFirstResponder else { return false }
        let ok = super.becomeFirstResponder()
        DispatchQueue.main.async { [core] in core.focusChanged() }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        DispatchQueue.main.async { [core] in core.focusChanged() }
        return ok
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard hasFocus else { return super.performKeyEquivalent(with: event) }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if flags == .command {
            switch key {
            case "b": core.bold()
            case "i": core.italic()
            case "u": core.underline()
            case "z": core.undo()
            case "\r": core.toggle()
            default: return super.performKeyEquivalent(with: event)
            }
            return true
        }
        if flags == [.command, .shift], key == "z" {
            core.undo(forward: true)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        if let container = textContainer {
            if event.modifierFlags.contains(.command), storage.length > 0 {
                let index = marks.characterIndex(for: p, in: container, fractionOfDistanceBetweenInsertionPoints: nil)
                if let url = core.link(at: index) {
                    NSWorkspace.shared.open(url)
                    return
                }
            }
            let box = marks.markIndex(at: p, in: container)
            if pickUp(event, at: p, box: box != nil) { return }
            if let box {
                core.tick(at: box)
                return
            }
        }
        core.dragging = true
        super.mouseDown(with: event)
        core.dragging = false
        core.selectionChanged()
    }

    // MARK: moving a line

    private func leads(_ p: CGPoint, _ line: Int, _ starts: [Int]) -> Bool {
        var found = false
        let s = storage.string as NSString
        storage.enumerateAttribute(.dbMark, in: s.lineRange(for: NSRange(location: starts[line], length: 0))) { value, range, stop in
            guard value != nil else { return }
            let g = marks.glyphIndexForCharacter(at: range.location)
            let x = marks.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + marks.location(forGlyphAt: g).x
            found = p.x >= x - Theme.s && p.x < x + Styler.gutter
            stop.pointee = true
        }
        return found
    }

    // A line comes loose by dragging the mark in front of it, or by holding it still; anything quicker is a click or a selection.
    private func pickUp(_ event: NSEvent, at p: CGPoint, box: Bool) -> Bool {
        let starts = marks.starts
        guard event.clickCount == 1, event.modifierFlags.isDisjoint(with: [.shift, .command, .option, .control]), let window, let container = textContainer,
              let line = marks.line(at: p, starts, in: container), let found = core.liftable(line: line) else { return false }
        let mark = box || leads(p, line, starts), limit = mark ? Date.distantFuture : Date(timeIntervalSinceNow: 0.35)
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged], until: limit, inMode: .eventTracking, dequeue: true) {
            let at = next.locationInWindow, far = hypot(at.x - event.locationInWindow.x, at.y - event.locationInWindow.y) > 4
            if next.type == .leftMouseDragged, !far { continue }
            if next.type == .leftMouseDragged, mark { break }
            if !box { NSApp.postEvent(next, atStart: true) }
            return false
        }
        carry(found.block, landings: found.landings, starts: starts, from: p.y, in: window, container)
        return true
    }

    private func carry(_ block: Range<Int>, landings: [Int], starts: [Int], from y: CGFloat, in window: NSWindow, _ container: NSTextContainer) {
        func edge(_ i: Int) -> CGFloat { marks.edge(i, starts, in: container) }
        let home = marks.frame(of: block, starts, in: container, width: bounds.width), seen = home.intersection(bounds), text = storage.string
        guard let picture = bitmapImageRepForCachingDisplay(in: seen) else { return }
        cacheDisplay(in: seen, to: picture)
        clipsToBounds = false
        let veil = Slab(frame: home), bar = Slab(frame: .zero), card = Slab(frame: home.insetBy(dx: 0, dy: -4))
        veil.fill = Theme.bg.withAlphaComponent(0.8)
        bar.fill = Theme.fg
        bar.radius = 1.5
        bar.isHidden = true
        card.fill = Theme.bg
        card.radius = Theme.s
        card.edge = Theme.edge
        let image = NSImage(size: seen.size)
        image.addRepresentation(picture)
        let shown = NSImageView(frame: NSRect(x: seen.minX - home.minX, y: seen.minY - home.minY + 4, width: seen.width, height: seen.height))
        shown.image = image
        shown.imageScaling = .scaleNone
        card.addSubview(shown)
        for view in [veil, bar, card] { addSubview(view) }
        NSCursor.closedHand.push()
        NSEvent.startPeriodicEvents(afterDelay: 0, withPeriod: 1 / 60)
        var to = block.lowerBound, keeping = false, hand = window.mouseLocationOutsideOfEventStream
        while let event = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged, .periodic, .keyDown], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if event.type == .keyDown {
                if event.keyCode == 53 { break }
                continue
            }
            if event.type != .periodic { hand = event.locationInWindow }
            _ = enclosingScrollView?.nudge(under: hand)
            let at = convert(hand, from: nil).y
            card.frame.origin.y = home.minY - 4 + at - y
            func far(_ i: Int) -> CGFloat { abs(edge(i) - (i <= block.lowerBound ? card.frame.minY : card.frame.maxY)) }
            to = landings.min { far($0) < far($1) } ?? to
            bar.isHidden = to == block.lowerBound || to == block.upperBound
            bar.frame = CGRect(x: 0, y: min(max(0, edge(to) - 1.5), bounds.height - 3), width: bounds.width, height: 3)
            if event.type == .leftMouseUp {
                keeping = true
                break
            }
        }
        NSEvent.stopPeriodicEvents()
        NSCursor.pop()
        bar.removeFromSuperview()
        var lines = block
        if keeping, text == storage.string, to < block.lowerBound || to > block.upperBound {
            core.move(lines: block, to: to)
            let first = to < block.lowerBound ? to : to - block.count
            lines = first..<(first + block.count)
        }
        marks.ensureLayout(for: container)
        // The note was replaced from elsewhere while the line was held, and the line may be gone.
        guard lines != block || text == storage.string else {
            veil.removeFromSuperview()
            card.removeFromSuperview()
            return
        }
        let rest = marks.frame(of: lines, marks.starts, in: container, width: bounds.width).insetBy(dx: 0, dy: -4)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            card.animator().frame = rest
            veil.animator().alphaValue = 0
        } completionHandler: {
            veil.removeFromSuperview()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                card.animator().alphaValue = 0
            } completionHandler: { card.removeFromSuperview() }
        }
    }

}

extension NSScrollView {
    // Moves along while something is held near the top or the foot of what is in view.
    func nudge(under point: NSPoint) -> Bool {
        guard let page = documentView, page.isFlipped else { return false }
        let at = contentView.convert(point, from: nil).y, seen = contentView.bounds, inset = contentInsets, reach: CGFloat = 56
        let first = seen.minY + inset.top + reach, last = seen.maxY - inset.bottom - reach
        var step: CGFloat = 0
        if at < first { step = -min(1, (first - at) / reach) * 10 }
        if at > last { step = min(1, (at - last) / reach) * 10 }
        let least = -inset.top, most = max(least, page.frame.height - seen.height + inset.bottom)
        let next = min(max(seen.minY + step, least), most)
        if abs(next - seen.minY) < 0.5 { return false }
        contentView.scroll(to: NSPoint(x: seen.minX, y: next))
        reflectScrolledClipView(contentView)
        return true
    }
}

// A plain surface that keeps to the colours of light and dark.
private final class Slab: NSView {
    var fill = NSColor.clear
    var radius: CGFloat = 0
    var edge: CGFloat = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: edge / 2, dy: edge / 2), xRadius: radius, yRadius: radius)
        fill.setFill()
        path.fill()
        guard edge > 0 else { return }
        Theme.fg.setStroke()
        path.lineWidth = edge
        path.stroke()
    }
}

struct EditorView: NSViewRepresentable {
    let doc: Doc
    var corner = false

    func makeCoordinator() -> EditorCore { EditorCore(doc: doc) }

    func makeNSView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView(core: context.coordinator)
        context.coordinator.attach(view)
        return view
    }

    func updateNSView(_ view: MarkdownTextView, context: Context) {
        view.corner = corner
        _ = doc.version
        _ = doc.plain
        context.coordinator.sync()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: MarkdownTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: nsView.height(for: width))
    }
}

#else

extension UIScrollView {
    // Moves along while something is held near the top or the foot of what is in view.
    func nudge(under point: CGFloat) -> Bool {
        let reach: CGFloat = 72, y = point - contentOffset.y, first = adjustedContentInset.top + reach, last = bounds.height - adjustedContentInset.bottom - reach
        var step: CGFloat = 0
        if y < first { step = -min(1, (first - y) / reach) * 12 }
        if y > last { step = min(1, (y - last) / reach) * 12 }
        let least = -adjustedContentInset.top, most = max(least, contentSize.height - bounds.height + adjustedContentInset.bottom)
        let next = min(max(contentOffset.y + step, least), most)
        if abs(next - contentOffset.y) < 0.5 { return false }
        contentOffset.y = next
        return true
    }
}

// Keeps its own time: the text view's gestures can make a long press wait until the finger moves or lifts.
final class HoldGesture: UILongPressGestureRecognizer {
    var ripe: () -> Void = {}
    var moved: () -> Void = {}
    var over: () -> Void = {}
    private var timer: Timer?
    private var start = CGPoint.zero

    private func stop() {
        timer?.invalidate()
        timer = nil
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        stop()
        guard numberOfTouches == 1 else { return }
        start = location(in: nil)
        let timer = Timer(timeInterval: minimumPressDuration, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.ripe() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        let at = location(in: nil)
        if hypot(at.x - start.x, at.y - start.y) > allowableMovement { stop() }
        moved()
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        stop()
        super.touchesEnded(touches, with: event)
    }

    override func reset() {
        super.reset()
        stop()
        over()
    }
}

final class MarkdownTextView: UITextView, EditorHost, UITextViewDelegate, UIGestureRecognizerDelegate {
    let core: EditorCore
    private let marks: MarkLayoutManager
    private let keep: NSTextStorage
    private var boxTap: UITapGestureRecognizer!

    init(core: EditorCore) {
        self.core = core
        let (storage, layout, container) = makeStack()
        marks = layout
        keep = storage
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: 26), textContainer: container)
        delegate = self
        isScrollEnabled = false
        backgroundColor = .clear
        textContainerInset = .zero
        tintColor = Theme.fg
        smartDashesType = .no
        smartQuotesType = .no
        smartInsertDeleteType = .no
        inlinePredictionType = .no
        inputAssistantItem.leadingBarButtonGroups = []
        inputAssistantItem.trailingBarButtonGroups = []
        NotificationCenter.default.addObserver(self, selector: #selector(keyboardShown), name: UIResponder.keyboardDidShowNotification, object: nil)
        autocapitalizationType = .sentences
        keyboardDismissMode = .interactive
        inputAccessoryView = FormatBar(core: core, view: self)
        boxTap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        boxTap.delegate = self
        addGestureRecognizer(boxTap)
        // The system's own drag of selected text makes every other hold wait until the finger lifts.
        textDragInteraction?.isEnabled = false
        hold = HoldGesture(target: self, action: #selector(held(_:)))
        hold.ripe = { [weak self] in self?.ripen() }
        hold.moved = { [weak self] in self?.follow() }
        hold.over = { [weak self] in DispatchQueue.main.async { self?.put(down: false) } }
        hold.minimumPressDuration = 0.3
        hold.delegate = self
        addGestureRecognizer(hold)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var storage: NSTextStorage { keep }

    var selection: NSRange {
        get { selectedRange }
        set { selectedRange = newValue }
    }

    var hasFocus: Bool { isFirstResponder }
    var composing: Bool { markedTextRange != nil }

    func setTyping(_ attributes: [NSAttributedString.Key: Any]) { typingAttributes = attributes }

    func resized() {
        invalidateIntrinsicContentSize()
        setNeedsLayout()
    }

    // Keeps the first lines clear of a button that sits over the note's top right corner.
    var corner = false {
        didSet { if corner != oldValue { setNeedsLayout() } }
    }

    private var cut = CGRect.null

    override func layoutSubviews() {
        super.layoutSubviews()
        let want = corner ? CGRect(x: bounds.width - 28, y: 0, width: 28, height: 26) : CGRect.null
        if want == cut { return }
        cut = want
        textContainer.exclusionPaths = corner ? [UIBezierPath(rect: want)] : []
        invalidateIntrinsicContentSize()
    }

    func reveal() {
        guard hasFocus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.hasFocus, let end = self.selectedTextRange?.end else { return }
            var scroll: UIView? = self.superview
            while let s = scroll, !(s is UIScrollView) { scroll = s.superview }
            guard let outer = scroll as? UIScrollView else { return }
            let caret = self.convert(self.caretRect(for: end), to: outer).insetBy(dx: 0, dy: -24)
            outer.scrollRectToVisible(caret, animated: false)
        }
    }

    func focus() { becomeFirstResponder() }

    func stepped() { Haptics.step(in: self) }

    func marked(_ on: Set<Format>) { (inputAccessoryView as? FormatBar)?.show(on) }

    func coding(_ on: Bool) {
        autocorrectionType = on ? .no : .default
        spellCheckingType = on ? .no : .default
        autocapitalizationType = on ? .none : .sentences
        if isFirstResponder { reloadInputViews() }
    }

    // The system sees no start of a sentence behind a list marker, and then capitalizes one item and not the next.
    func opening(_ on: Bool) {
        let want: UITextAutocapitalizationType = on ? .words : autocapitalizationType == .none ? .none : .sentences
        if want == autocapitalizationType { return }
        autocapitalizationType = want
        if isFirstResponder { reloadInputViews() }
    }

    // The system draws the caret as tall as the line and its spacing, which reaches into the line below.
    override func caretRect(for position: UITextPosition) -> CGRect {
        var rect = super.caretRect(for: position)
        let at = offset(from: beginningOfDocument, to: position), s = storage.string as NSString
        let body = typingAttributes[.font] as? UIFont ?? Theme.font(Styler.body)
        if at >= s.length, s.length == 0 || s.character(at: s.length - 1) == 10 {
            rect.size.height = min(rect.height, body.lineHeight)
            return rect
        }
        let i = max(0, min(at, s.length - 1))
        var font = storage.attribute(.font, at: i, effectiveRange: nil) as? UIFont ?? body
        if font.pointSize < 1 { font = body }
        let g = marks.glyphIndexForCharacter(at: i)
        let base = marks.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minY + marks.location(forGlyphAt: g).y + textContainerInset.top
        let top = base - font.ascender, tall = font.ascender - font.descender
        guard top >= rect.minY - 1, top + tall <= rect.maxY + 1 else { return rect }
        rect.origin.y = top
        rect.size.height = tall
        return rect
    }

    @objc private func keyboardShown() { reveal() }

    // The editor keeps its own undo; the system's would replay ranges that no longer exist.
    override var undoManager: UndoManager? { nil }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { put(down: false) }
        guard window != nil, core.doc.autofocus else { return }
        core.doc.autofocus = false
        DispatchQueue.main.async { [core] in core.focus() }
    }

    func height(for width: CGFloat) -> CGFloat {
        max(ceil(sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height), ceil(Styler.body * 1.6))
    }

    private func mark(at point: CGPoint) -> Int? {
        marks.markIndex(at: CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top), in: textContainer)
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        let point = g.location(in: self)
        guard let index = mark(at: point) else { return }
        let wasDone = storage.attribute(.dbMark, at: index, effectiveRange: nil) as? String == "done"
        core.tick(at: index)
        Haptics.tick(done: !wasDone, in: self, at: point)
    }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        if g === boxTap { return mark(at: g.location(in: self)) != nil }
        return super.gestureRecognizerShouldBegin(g)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        if g === hold { return other.view === self }
        return g === boxTap && other.view === self && other !== hold
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard g === hold else { return true }
        guard liftable(at: touch.location(in: self)) else { return false }
        Haptics.readyLift(in: self)
        return true
    }

    // MARK: holding a line to move it

    private struct Lift {
        static let margin: CGFloat = 4
        var block: Range<Int>
        var landings: [Int]
        var to: Int
        var text: String
        var starts: [Int]
        var grab: CGFloat
        var snap: UIView
        var veil: UIView
        var bar: UIView
        weak var outer: UIScrollView?
    }

    private var lift: Lift?
    private var hold: HoldGesture!
    private var link: CADisplayLink?

    private func starts() -> [Int] { marks.starts }
    private func line(at point: CGPoint, _ starts: [Int]) -> Int? { marks.line(at: point, starts, in: textContainer) }
    private func edge(_ line: Int, _ starts: [Int]) -> CGFloat { marks.edge(line, starts, in: textContainer) }
    private func frame(of lines: Range<Int>, _ starts: [Int]) -> CGRect { marks.frame(of: lines, starts, in: textContainer, width: bounds.width) }

    // While the keyboard is up a long press belongs to the cursor, except on the mark in front of an item.
    private func liftable(at point: CGPoint) -> Bool {
        let starts = starts()
        guard lift == nil, let i = line(at: point, starts), core.liftable(line: i) != nil else { return false }
        if !isFirstResponder { return true }
        let s = storage.string as NSString
        var ends = 0
        s.getLineStart(nil, end: nil, contentsEnd: &ends, for: NSRange(location: starts[i], length: 0))
        let style = Markdown.line(s.substring(with: NSRange(location: starts[i], length: ends - starts[i])) as NSString, inCode: false, asIs: false)
        guard style.kind == .bullet || style.kind == .todo(done: true) || style.kind == .todo(done: false) else { return false }
        let first = starts[i] + NSMaxRange(style.marker)
        guard first < storage.length else { return true }
        let g = marks.glyphIndexForCharacter(at: first)
        return point.x < marks.lineFragmentRect(forGlyphAt: g, effectiveRange: nil).minX + marks.location(forGlyphAt: g).x + textContainerInset.left
    }

    @objc private func held(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .began: pick(g)
        case .changed: follow()
        case .ended: put(down: true)
        default: put(down: false)
        }
    }

    // Once a line is loose, every other gesture on this touch gives up.
    private func ripen() {
        pick(hold)
        guard lift != nil else { return }
        var view: UIView? = self
        while let v = view {
            for g in v.gestureRecognizers ?? [] where g !== hold && g.isEnabled && g.numberOfTouches > 0 && (v === self || v is UIScrollView) {
                g.isEnabled = false
                g.isEnabled = true
            }
            view = v.superview
        }
    }

    private func pick(_ g: UILongPressGestureRecognizer) {
        let starts = starts()
        guard lift == nil, let window, let i = line(at: g.location(in: self), starts), let found = core.liftable(line: i) else { return }
        let rect = frame(of: found.block, starts)
        guard let picture = resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return }
        let snap = UIView(frame: convert(rect.insetBy(dx: 0, dy: -Lift.margin), to: window))
        snap.backgroundColor = Theme.bg
        snap.layer.cornerRadius = Theme.s
        snap.layer.borderWidth = Theme.edge
        snap.layer.borderColor = Theme.fg.resolvedColor(with: traitCollection).cgColor
        snap.clipsToBounds = true
        picture.frame = snap.bounds.insetBy(dx: 0, dy: Lift.margin)
        snap.addSubview(picture)
        window.addSubview(snap)
        let veil = UIView(frame: rect)
        veil.backgroundColor = Theme.bg.withAlphaComponent(0.8)
        veil.isUserInteractionEnabled = false
        addSubview(veil)
        let bar = UIView()
        bar.backgroundColor = Theme.fg
        bar.layer.cornerRadius = 1.5
        bar.isHidden = true
        bar.isUserInteractionEnabled = false
        addSubview(bar)
        var outer: UIView? = superview
        while let o = outer, !(o is UIScrollView) { outer = o.superview }
        lift = Lift(block: found.block, landings: found.landings, to: found.block.lowerBound, text: storage.string, starts: starts,
                    grab: g.location(in: window).y - snap.center.y, snap: snap, veil: veil, bar: bar, outer: outer as? UIScrollView)
        Haptics.lift(in: self, at: g.location(in: self))
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [.allowUserInteraction]) {
            snap.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
        }
        link = CADisplayLink(target: self, selector: #selector(drift))
        link?.add(to: .main, forMode: .common)
    }

    private func follow() {
        guard var l = lift, let window else { return }
        l.snap.center.y = hold.location(in: window).y - l.grab
        let size = l.snap.bounds.size, center = l.snap.center
        let held = window.convert(CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height), to: self)
        func far(_ i: Int) -> CGFloat { abs(edge(i, l.starts) - (i <= l.block.lowerBound ? held.minY : held.maxY)) }
        let to = l.landings.min { far($0) < far($1) } ?? l.to
        if to != l.to {
            l.to = to
            Haptics.select(in: self)
        }
        l.bar.isHidden = to == l.block.lowerBound || to == l.block.upperBound
        l.bar.frame = CGRect(x: 0, y: min(max(0, edge(to, l.starts) - 1.5), bounds.height - 3), width: bounds.width, height: 3)
        lift = l
    }

    @objc private func drift() {
        guard let l = lift, let outer = l.outer else { return }
        if outer.nudge(under: hold.location(in: outer).y) { follow() }
    }

    private func put(down: Bool) {
        link?.invalidate()
        link = nil
        guard let l = lift else { return }
        lift = nil
        l.bar.removeFromSuperview()
        guard let window else {
            l.snap.removeFromSuperview()
            l.veil.removeFromSuperview()
            return
        }
        var lines = l.block
        if down, l.text == storage.string, l.to < l.block.lowerBound || l.to > l.block.upperBound {
            core.move(lines: l.block, to: l.to)
            let first = l.to < l.block.lowerBound ? l.to : l.to - l.block.count
            lines = first..<(first + l.block.count)
            Haptics.tick(done: true, in: self, at: hold.location(in: self))
        }
        layoutIfNeeded()
        let home = l.text == storage.string || lines != l.block ? convert(frame(of: lines, starts()).insetBy(dx: 0, dy: -Lift.margin), to: window) : l.snap.frame
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) {
            l.snap.transform = .identity
            l.snap.frame = home
            l.veil.alpha = 0
        } completion: { _ in
            l.veil.removeFromSuperview()
            UIView.animate(withDuration: 0.12) { l.snap.alpha = 0 } completion: { _ in l.snap.removeFromSuperview() }
        }
    }


    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        core.willChange()
        if text == "\n" {
            core.enter()
            return false
        }
        if text == "\t" {
            core.tab(back: false)
            return false
        }
        if text == " ", range == selectedRange, core.fence() { return false }
        if text.contains("\r") {
            core.insert(text, in: range)
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) { core.didChange() }
    func textViewDidChangeSelection(_ textView: UITextView) { core.selectionChanged() }
    func textViewDidBeginEditing(_ textView: UITextView) {
        core.focusChanged(restyling: false)
        // The tap that gave focus places the cursor after this, by the lines as they were drawn.
        DispatchQueue.main.async { [core] in core.selectionChanged() }
        var outer: UIView? = superview
        while let o = outer, !(o is UIScrollView) { outer = o.superview }
        guard pan == nil, let pan = (outer as? UIScrollView)?.panGestureRecognizer else { return }
        pan.addTarget(self, action: #selector(pulled(_:)))
        self.pan = pan
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        core.focusChanged()
        pan?.removeTarget(self, action: #selector(pulled(_:)))
        pan = nil
    }

    private weak var pan: UIPanGestureRecognizer?

    // A good pull down on the page while typing puts the keyboard away.
    @objc private func pulled(_ g: UIPanGestureRecognizer) {
        guard isFirstResponder, g.state == .changed, lift == nil else { return }
        let moved = g.translation(in: g.view)
        if moved.y > 80, moved.y > 2 * abs(moved.x) { resignFirstResponder() }
    }

    override var keyCommands: [UIKeyCommand]? {
        let list: [(String, UIKeyModifierFlags, Selector)] = [
            ("b", .command, #selector(cmdBold)), ("i", .command, #selector(cmdItalic)), ("u", .command, #selector(cmdUnderline)),
            ("z", .command, #selector(cmdUndo)), ("z", [.command, .shift], #selector(cmdRedo)),
            ("\r", .command, #selector(cmdToggle)), ("\t", .shift, #selector(cmdOutdent)),
        ]
        return list.map { input, flags, action in
            let c = UIKeyCommand(input: input, modifierFlags: flags, action: action)
            c.wantsPriorityOverSystemBehavior = true
            return c
        }
    }

    @objc func cmdBold() { core.bold() }
    @objc func cmdItalic() { core.italic() }
    @objc func cmdUnderline() { core.underline() }
    @objc func cmdUndo() { core.undo() }
    @objc func cmdRedo() { core.undo(forward: true) }
    @objc func cmdToggle() { core.toggle() }
    @objc func cmdOutdent() { core.tab(back: true) }
}

// The strip of formatting buttons on top of the keyboard. The buttons scroll and fade out before the one that puts the keyboard away, which stays put.
final class FormatBar: UIView, UIScrollViewDelegate {
    private weak var view: UITextView?
    private var actions: [() -> Void] = []
    private let stack = UIStackView()
    private let scroll = UIScrollView()
    private let clip = UIView()
    private let fade = CAGradientLayer()
    private let hide = UIButton(type: .system)
    private let line = UIView()

    private static let height: CGFloat = 56
    private static let side: CGFloat = 36
    private static let gap: CGFloat = 12

    init(core: EditorCore, view: UITextView) {
        self.view = view
        super.init(frame: CGRect(x: 0, y: 0, width: 320, height: FormatBar.height))
        autoresizingMask = .flexibleWidth
        backgroundColor = Theme.bg
        clipsToBounds = false
        let skirt = UIView(frame: CGRect(x: 0, y: FormatBar.height - 1, width: 320, height: 400))
        skirt.backgroundColor = Theme.bg
        skirt.autoresizingMask = .flexibleWidth
        skirt.isUserInteractionEnabled = false
        addSubview(skirt)
        line.backgroundColor = Theme.fg
        line.frame = CGRect(x: 0, y: 0, width: 320, height: Theme.edge)
        line.autoresizingMask = .flexibleWidth
        stack.axis = .horizontal
        stack.spacing = FormatBar.gap
        stack.alignment = .center
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsHorizontalScrollIndicator = false
        scroll.delegate = self
        scroll.translatesAutoresizingMaskIntoConstraints = false
        clip.translatesAutoresizingMaskIntoConstraints = false
        clip.clipsToBounds = true
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        clip.layer.mask = fade
        hide.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        clip.addSubview(scroll)
        addSubview(clip)
        addSubview(hide)
        addSubview(line)
        NSLayoutConstraint.activate([
            hide.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -FormatBar.gap),
            hide.centerYAnchor.constraint(equalTo: topAnchor, constant: FormatBar.height / 2),
            clip.leadingAnchor.constraint(equalTo: leadingAnchor),
            clip.trailingAnchor.constraint(equalTo: hide.leadingAnchor, constant: -FormatBar.gap / 2),
            clip.topAnchor.constraint(equalTo: topAnchor),
            clip.heightAnchor.constraint(equalToConstant: FormatBar.height),
            scroll.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: clip.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: clip.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: FormatBar.gap),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -FormatBar.gap),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            stack.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        let items: [(String, String, () -> Void)] = [
            ("bold", String(localized: "bold"), { core.bold() }), ("italic", String(localized: "italic"), { core.italic() }), ("underline", String(localized: "underline"), { core.underline() }),
            ("number", String(localized: "heading"), { core.heading() }), ("checkmark.square", String(localized: "to-do"), { core.todo() }), ("list.bullet", String(localized: "list"), { core.list() }),
            ("chevron.left.forwardslash.chevron.right", String(localized: "code"), { core.code() }),
            ("decrease.indent", String(localized: "indent less"), { core.tab(back: true) }), ("increase.indent", String(localized: "indent more"), { core.tab(back: false) }),
            ("arrow.uturn.backward", String(localized: "undo"), { core.undo() }), ("arrow.uturn.forward", String(localized: "redo"), { core.undo(forward: true) }),
            ("keyboard.chevron.compact.down", String(localized: "hide keyboard"), { [weak view] in view?.resignFirstResponder() }),
        ]
        for (i, item) in items.enumerated() {
            actions.append(item.2)
            let b = i == items.count - 1 ? hide : UIButton(type: .system)
            b.setImage(UIImage(systemName: item.0, withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
            b.accessibilityLabel = item.1
            b.tintColor = Theme.fg
            b.layer.cornerRadius = FormatBar.side / 2
            b.layer.borderWidth = Theme.edge
            b.tag = i
            b.addTarget(self, action: #selector(pressed(_:)), for: .touchUpInside)
            b.addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(hovered(_:))))
            b.widthAnchor.constraint(equalToConstant: FormatBar.side).isActive = true
            b.heightAnchor.constraint(equalToConstant: FormatBar.side).isActive = true
            if b !== hide { stack.addArrangedSubview(b) }
        }
        show([])
        tint()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func tint() {
        let color = Theme.fg.resolvedColor(with: traitCollection).cgColor
        for b in stack.arrangedSubviews + [hide] { b.layer.borderColor = color }
    }

    // Each side fades only while there are buttons further that way.
    private func shade() {
        fade.frame = clip.bounds
        let edge = Double(min(0.5, 36 / max(clip.bounds.width, 1)))
        let before = scroll.contentOffset.x > 1, more = scroll.contentOffset.x + scroll.bounds.width < scroll.contentSize.width - 1
        let solid = UIColor.black.cgColor, gone = UIColor.clear.cgColor
        fade.colors = [before ? gone : solid, solid, solid, more ? gone : solid]
        fade.locations = [0, NSNumber(value: edge), NSNumber(value: 1 - edge), 1]
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        clip.layoutIfNeeded()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade()
        CATransaction.commit()
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade()
        CATransaction.commit()
    }

    override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        tint()
    }

    @objc private func pressed(_ b: UIButton) {
        Haptics.select(in: b)
        actions[b.tag]()
    }

    @objc private func hovered(_ g: UIHoverGestureRecognizer) {
        guard let b = g.view as? UIButton, !b.accessibilityTraits.contains(.selected) else { return }
        let over = g.state == .began || g.state == .changed
        UIView.animate(withDuration: 0.12) { b.backgroundColor = over ? Theme.tint : .clear }
    }

    func show(_ on: Set<Format>) {
        let order: [Format] = [.bold, .italic, .underline, .heading, .todo, .list, .code]
        let listed = on.contains(.todo) || on.contains(.list)
        for b in stack.arrangedSubviews[order.count..<order.count + 2] where b.isHidden == listed { b.isHidden = !listed }
        for (i, b) in stack.arrangedSubviews.enumerated() where i < order.count {
            let active = on.contains(order[i])
            b.backgroundColor = active ? Theme.fg : .clear
            b.tintColor = active ? Theme.bg : Theme.fg
            if active {
                b.accessibilityTraits.insert(.selected)
            } else {
                b.accessibilityTraits.remove(.selected)
            }
        }
    }
}

struct EditorView: UIViewRepresentable {
    let doc: Doc
    var corner = false

    func makeCoordinator() -> EditorCore { EditorCore(doc: doc) }

    func makeUIView(context: Context) -> MarkdownTextView {
        let view = MarkdownTextView(core: context.coordinator)
        context.coordinator.attach(view)
        return view
    }

    func updateUIView(_ view: MarkdownTextView, context: Context) {
        view.corner = corner
        _ = doc.version
        _ = doc.plain
        context.coordinator.sync()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: MarkdownTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: uiView.height(for: width))
    }
}

#endif
