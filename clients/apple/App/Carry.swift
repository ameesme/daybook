#if os(iOS)
import UIKit

@MainActor
protocol Holding: AnyObject {
    var second: SecondFinger { get }
    func follow()
    func release(dropping: Bool)
}

// The scroll views' own gestures fail once something is held and come back at any moment, so they are off until it is put down.
@MainActor
final class SecondFinger {
    enum Axis { case across, along }

    private struct Drag {
        let page: UIScrollView
        let days: UIScrollView?
        let home: CGFloat
        let base: CGPoint
        var start: CGPoint
        var axis: Axis?
        var last: (point: CGPoint, at: TimeInterval)
        var speed = CGPoint.zero
        var goal: CGFloat?
        var coasting = false
        var strayed = false
    }

    private var drag: Drag?
    private var hushed: [UIScrollView] = []
    var found: () -> (page: UIScrollView?, days: UIScrollView?) = { (nil, nil) }
    var began: () -> Void = {}
    var turned: (Int) -> Void = { _ in }
    var tapped: (CGPoint) -> Void = { _ in }

    var turning: Bool { drag?.axis == .across }

    // What was held near an edge while the page was scrolled must not pull it straight back.
    private var rested: CGFloat?

    func mayNudge(at y: CGFloat) -> Bool {
        if drag?.axis == .along {
            rested = y
        } else if let was = rested, abs(y - was) > 10 {
            rested = nil
        }
        return rested == nil
    }

    private func hush(_ view: UIScrollView?) {
        guard let view else { return }
        if !hushed.contains(view) { hushed.append(view) }
        if view.panGestureRecognizer.isEnabled { view.panGestureRecognizer.isEnabled = false }
    }

    func down(at point: CGPoint, _ time: TimeInterval) {
        arrive()
        let (page, days) = found()
        guard let page else { return }
        let width = days?.bounds.width ?? 0
        let home = width > 0 ? ((days?.contentOffset.x ?? 0) / width).rounded() * width : 0
        drag = Drag(page: page, days: width > 0 ? days : nil, home: home, base: CGPoint(x: home, y: page.contentOffset.y), start: point, last: (point, time))
    }

    func move(to point: CGPoint, _ time: TimeInterval) {
        guard var d = drag, d.goal == nil, !d.coasting else { return }
        if d.axis == nil {
            let x = point.x - d.start.x, y = point.y - d.start.y
            guard hypot(x, y) > 10 else { return }
            drag?.strayed = true
            d.strayed = true
            let across = abs(x) > abs(y)
            if across, d.days == nil { return }
            d.axis = across ? .across : .along
            if across { d.start.x += x > 0 ? 10 : -10 } else { d.start.y += y > 0 ? 10 : -10 }
            began()
        }
        if time > d.last.at {
            let gap = time - d.last.at
            d.speed.x = 0.6 * (point.x - d.last.point.x) / gap + 0.4 * d.speed.x
            d.speed.y = 0.6 * (point.y - d.last.point.y) / gap + 0.4 * d.speed.y
            d.last = (point, time)
        }
        if d.axis == .across, let days = d.days {
            let width = days.bounds.width
            days.contentOffset.x = min(max(d.base.x - (point.x - d.start.x), d.home - width, 0), d.home + width, days.contentSize.width - width)
        } else {
            _ = d.page.slide(to: d.base.y - (point.y - d.start.y))
        }
        drag = d
    }

    func up(at time: TimeInterval) {
        guard var d = drag, d.goal == nil, !d.coasting else { return }
        let fresh = time - d.last.at < 0.1
        switch d.axis {
        case .across:
            guard let days = d.days else { return }
            let gone = days.contentOffset.x - d.home, speed = fresh ? -d.speed.x : 0, way: CGFloat = gone > 0 ? 1 : -1
            let turns = abs(speed) > 250 ? speed * gone > 0 : abs(gone) > days.bounds.width / 2
            d.goal = d.home + (turns ? way * days.bounds.width : 0)
            drag = d
        case .along where fresh:
            d.coasting = true
            drag = d
        default:
            drag = nil
            if !d.strayed { tapped(d.start) }
        }
    }

    func step(_ seconds: CFTimeInterval) {
        let (page, days) = found()
        hush(page)
        hush(days)
        guard var d = drag else { return }
        if let goal = d.goal, let days = d.days {
            let left = goal - days.contentOffset.x
            if abs(left) < 0.5 || days.window == nil { return arrive() }
            // The offset rounds to whole pixels, so the end of the way needs steps of its own.
            let step = left * (1 - exp(-16 * min(seconds, 0.05)))
            days.contentOffset.x += left > 0 ? min(left, max(step, 3)) : max(left, min(step, -3))
        } else if d.coasting {
            let moved = d.page.slide(to: d.page.contentOffset.y - d.speed.y * min(seconds, 0.05))
            d.speed.y *= exp(-2 * seconds)
            drag = moved && abs(d.speed.y) > 20 ? d : nil
        }
    }

    private func arrive() {
        guard let d = drag else { return }
        drag = nil
        guard let goal = d.goal, let days = d.days else { return }
        days.contentOffset.x = goal
        let count = Int(((goal - d.home) / days.bounds.width).rounded())
        if count != 0 { turned(days.effectiveUserInterfaceLayoutDirection == .rightToLeft ? -count : count) }
    }

    func stop() {
        if let d = drag, d.axis == .across { d.days?.contentOffset.x = d.home }
        drag = nil
        for view in hushed { view.panGestureRecognizer.isEnabled = view.isScrollEnabled }
        hushed = []
        rested = nil
    }
}

// Sits on the window, because the note an item came from can be gone before the finger lifts.
final class HeldTouch: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private var down: [UITouch] = []
    private var held: UITouch?
    private var other: UITouch?
    private weak var holder: (any Holding)?

    static func on(_ window: UIWindow) -> HeldTouch {
        if let known = window.gestureRecognizers?.lazy.compactMap({ $0 as? HeldTouch }).first { return known }
        let new = HeldTouch(target: nil, action: nil)
        new.cancelsTouchesInView = false
        new.delaysTouchesEnded = false
        new.delegate = new
        window.addGestureRecognizer(new)
        return new
    }

    var point: CGPoint? { held?.location(in: view) }

    func grip(at point: CGPoint, for holder: any Holding) -> Bool {
        func far(_ t: UITouch) -> CGFloat {
            let p = t.location(in: view)
            return hypot(p.x - point.x, p.y - point.y)
        }
        held = down.min { far($0) < far($1) }
        self.holder = held == nil ? nil : holder
        return held != nil
    }

    private func lose(_ touches: Set<UITouch>, dropping: Bool) {
        if let held, touches.contains(held) {
            holder?.release(dropping: dropping)
            self.held = nil
            holder = nil
        }
        if let other, touches.contains(other) {
            holder?.second.move(to: other.location(in: view), other.timestamp)
            holder?.second.up(at: other.timestamp)
            self.other = nil
        }
        down.removeAll { touches.contains($0) }
        if down.isEmpty { state = .failed }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        down += touches
        guard let holder, other == nil, let touch = touches.first(where: { $0 !== held }) else { return }
        other = touch
        holder.second.down(at: touch.location(in: view), touch.timestamp)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let held, touches.contains(held) { holder?.follow() }
        if let other, touches.contains(other) { holder?.second.move(to: other.location(in: view), other.timestamp) }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lose(touches, dropping: true) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lose(touches, dropping: false) }
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    override func reset() {
        super.reset()
        holder?.release(dropping: false)
        holder = nil
        held = nil
        other = nil
        down = []
    }
}

// An item held loose. It hangs from the window, so the days can turn under it.
@MainActor
final class Carry: Holding {
    private(set) static var current: Carry?
    static let views = NSHashTable<MarkdownTextView>.weakObjects()

    private struct Spots {
        weak var view: MarkdownTextView?
        var text: String
        var starts: [Int]
        var landings: [Int]
    }

    private static let margin: CGFloat = 4
    private let source: Doc
    private let text: String
    private let lines: Range<Int>
    private let block: String
    private let window: UIWindow
    private let touch: HeldTouch
    private let grab: CGFloat
    private let snap = UIView(), veil = UIView(), bar = UIView()
    let second = SecondFinger()
    private var start: CGFloat = 0
    private var spots: Spots?
    private var to: Int?
    private var dropping: Bool?
    private var link: CADisplayLink?

    static func start(_ found: Range<Int>, of view: MarkdownTextView, at point: CGPoint) {
        guard current == nil, let window = view.window, let carry = Carry(found, of: view, in: window, at: view.convert(point, to: window)) else { return }
        current = carry
        Haptics.lift(in: view, at: point)
    }

    private init?(_ found: Range<Int>, of view: MarkdownTextView, in window: UIWindow, at point: CGPoint) {
        let rect = view.frame(of: found, view.starts())
        guard let picture = view.resizableSnapshotView(from: rect, afterScreenUpdates: false, withCapInsets: .zero) else { return nil }
        source = view.core.doc
        text = view.storage.string
        lines = found
        block = EditEngine.lifted(text, lines: found)
        self.window = window
        touch = HeldTouch.on(window)
        snap.frame = view.convert(rect.insetBy(dx: 0, dy: -Carry.margin), to: window)
        grab = point.y - snap.center.y
        guard touch.grip(at: point, for: self) else { return nil }
        snap.backgroundColor = Theme.bg
        snap.layer.cornerRadius = Theme.s
        snap.layer.borderWidth = Theme.edge
        snap.layer.borderColor = Theme.fg.resolvedColor(with: view.traitCollection).cgColor
        snap.clipsToBounds = true
        snap.isUserInteractionEnabled = false
        picture.frame = snap.bounds.insetBy(dx: 0, dy: Carry.margin)
        snap.addSubview(picture)
        window.addSubview(snap)
        veil.frame = rect
        veil.backgroundColor = Theme.bg.withAlphaComponent(0.8)
        veil.isUserInteractionEnabled = false
        view.addSubview(veil)
        bar.backgroundColor = Theme.fg
        bar.layer.cornerRadius = 1.5
        bar.isHidden = true
        bar.isUserInteractionEnabled = false
        UIView.animate(withDuration: 0.3, delay: 0, usingSpringWithDamping: 0.55, initialSpringVelocity: 0, options: [.allowUserInteraction]) { [snap] in
            snap.transform = CGAffineTransform(scaleX: 1.04, y: 1.04)
        }
        start = point.y
        second.began = { [weak self] in self?.quiet() }
        second.found = { [weak self] in
            let page = Carry.scroll(around: self?.shown.first)
            return (page, self?.source.model?.day == nil ? nil : Carry.scroll(around: page))
        }
        second.turned = { [weak self] days in
            guard let model = self?.source.model, let day = model.day else { return }
            model.turn(to: day.adding(days: days), felt: false)
        }
        link = CADisplayLink(target: self, selector: #selector(tick))
        link?.add(to: .main, forMode: .common)
    }

    private func isSource(_ doc: Doc) -> Bool { doc === source || (doc.path != nil && doc.path == source.path) }

    private static func scroll(around view: UIView?) -> UIScrollView? {
        var outer = view?.superview
        while let o = outer, !(o is UIScrollView) { outer = o.superview }
        return outer as? UIScrollView
    }

    private var held: CGRect {
        let size = snap.bounds.size, center = snap.center
        return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    private var shown: [MarkdownTextView] {
        guard let model = source.model, !model.finding, !(model.narrowSide && window.bounds.width <= 820) else { return [] }
        return Carry.views.allObjects.filter { view in
            guard view.window === window, let page = Carry.scroll(around: view) else { return false }
            let rect = page.convert(page.bounds, to: window)
            return rect.minX <= held.midX && held.midX <= rect.maxX
        }
    }

    // A note that has no file yet cannot take an item: it might never get one.
    private func target(_ views: [MarkdownTextView]) -> MarkdownTextView? {
        let y = held.midY
        func far(_ view: MarkdownTextView) -> CGFloat {
            let rect = view.convert(view.bounds, to: window)
            return max(rect.minY - y, y - rect.maxY, 0)
        }
        return views.filter { isSource($0.core.doc) || ($0.core.doc.url != nil && $0.core.takes) }.min { far($0) < far($1) }
    }

    private func quiet() {
        if source.model?.keyboard == true { window.endEditing(true) }
    }

    func follow() {
        if let y = touch.point?.y {
            snap.center.y = y - grab
            if abs(y - start) > 10 { quiet() }
        }
        let views = shown
        for view in views where isSource(view.core.doc) && view.storage.string == text {
            veil.frame = view.frame(of: lines, view.starts())
            if veil.superview !== view { view.addSubview(veil) }
        }
        guard !second.turning, let view = target(views) else {
            bar.isHidden = true
            to = nil
            return
        }
        aim(at: view)
    }

    private func aim(at view: MarkdownTextView) {
        let own = isSource(view.core.doc), now = view.storage.string
        if spots?.view !== view || spots?.text != now {
            if own, now != text { return finish(false) }
            guard let landings = own ? view.core.liftable(line: lines.lowerBound)?.landings : view.core.landings(for: block) else {
                bar.isHidden = true
                to = nil
                return
            }
            spots = Spots(view: view, text: now, starts: view.starts(), landings: landings)
            to = nil
        }
        guard let spots else { return }
        let rect = window.convert(held, to: view)
        func far(_ i: Int) -> CGFloat {
            abs(view.edge(i, spots.starts) - (!own ? rect.midY : i <= lines.lowerBound ? rect.minY : rect.maxY))
        }
        guard let next = spots.landings.min(by: { far($0) < far($1) }) else { return }
        if let to, to != next { Haptics.select(in: view) }
        to = next
        if bar.superview !== view { view.addSubview(bar) }
        bar.isHidden = own && (next == lines.lowerBound || next == lines.upperBound)
        bar.frame = CGRect(x: 0, y: now.isEmpty ? -5 : min(max(0, view.edge(next, spots.starts) - 1.5), view.bounds.height - 3), width: view.bounds.width, height: 3)
    }

    @objc private func tick() {
        second.step((link?.targetTimestamp ?? 0) - (link?.timestamp ?? 0))
        if let dropping {
            if !dropping || !second.turning { finish(dropping) }
            return
        }
        if let y = touch.point?.y, second.mayNudge(at: y), to != nil, let page = Carry.scroll(around: spots?.view) {
            _ = page.nudge(under: page.convert(CGPoint(x: 0, y: y), from: window).y)
        }
        follow()
    }

    // Both fingers can lift at once: the item then waits for the day to come to rest.
    func release(dropping: Bool) {
        second.up(at: ProcessInfo.processInfo.systemUptime)
        if self.dropping == nil { self.dropping = dropping }
    }

    private func finish(_ drop: Bool) {
        guard Carry.current === self else { return }
        if drop { follow() }
        guard Carry.current === self else { return }
        Carry.current = nil
        second.stop()
        link?.invalidate()
        link = nil
        bar.removeFromSuperview()
        var home: (MarkdownTextView, Range<Int>)?
        if drop, let to, let view = spots?.view, let first = put(in: view, at: to) {
            home = (view, first..<(first + lines.count))
            Haptics.tick(done: true, in: view, at: CGPoint(x: view.bounds.midX, y: window.convert(snap.center, to: view).y))
        } else if let view = shown.first(where: { isSource($0.core.doc) && $0.storage.string == text }) {
            home = (view, lines)
        }
        let rect = home.map { view, lines in
            view.layoutIfNeeded()
            return view.convert(view.frame(of: lines, view.starts()).insetBy(dx: 0, dy: -Carry.margin), to: window)
        }
        UIView.animate(withDuration: 0.18, delay: 0, options: [.curveEaseOut, .beginFromCurrentState]) { [snap, veil] in
            snap.transform = .identity
            if let rect { snap.frame = rect } else { snap.alpha = 0 }
            veil.alpha = 0
        } completion: { [snap, veil] _ in
            veil.removeFromSuperview()
            UIView.animate(withDuration: 0.12) { snap.alpha = 0 } completion: { _ in snap.removeFromSuperview() }
        }
    }

    // The new day is written before the old one lets go, so a crash in between leaves the item twice instead of nowhere.
    private func put(in view: MarkdownTextView, at line: Int) -> Int? {
        let core = view.core
        if isSource(core.doc) {
            guard line < lines.lowerBound || line > lines.upperBound else { return nil }
            core.move(lines: lines, to: line)
            return line < lines.lowerBound ? line : line - lines.count
        }
        guard let model = source.model else { return nil }
        let from = source.path.map { model.doc(for: $0) } ?? source
        guard from.text == text, !from.composing, core.place(block, at: line) else { return nil }
        core.doc.save()
        guard !core.doc.dirty else { return line }
        from.cut(lines: lines)
        return line
    }
}
#endif
