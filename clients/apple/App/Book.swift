import SwiftUI

struct BookRow: Identifiable {
    static let height = Theme.ctl

    var id: String
    var name: String
    var depth: Int
    var path: String?
    var fresh = false

    var folder: String {
        guard let path = path ?? (fresh ? id : nil) else { return id }
        return path.lastIndex(of: "/").map { String(path[...$0]) } ?? ""
    }

    // The folder it lies in, where a folder's own is itself.
    var home: String {
        if path != nil || fresh { return folder }
        return id.split(separator: "/").dropLast().map { $0 + "/" }.joined()
    }

    @MainActor
    static func all(_ model: AppModel, carrying: Bool) -> [BookRow] {
        let paths = model.files.keys.filter { !$0.hasPrefix("daily/") }
        var out: [BookRow] = []
        func level(_ prefix: String, _ depth: Int) {
            let here = paths.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(prefix.count)) }
            let folders = Set(here.compactMap { $0.contains("/") ? String($0.split(separator: "/")[0]) : nil }).subtracting(prefix.isEmpty ? ["book"] : []).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            for folder in folders {
                let id = prefix + folder + "/"
                out.append(BookRow(id: id, name: folder, depth: depth))
                if model.openFolders.contains(id) { level(id, depth + 1) }
            }
            // No note is called this: a name cannot hold a colon.
            if carrying, prefix.hasPrefix("book/") { out.append(BookRow(id: prefix + ":new", name: String(localized: "new folder"), depth: depth, fresh: true)) }
            let notes = here.filter { !$0.contains("/") }.map { file in
                let title = model.titles[prefix + file] ?? ""
                return BookRow(id: prefix + file, name: title.isEmpty ? VaultPath.stem(file) : title, depth: depth, path: prefix + file)
            }
            out += notes.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        }
        level("book/", 0)
        level("", 0)
        return out
    }
}

// A note or folder being carried to another folder. Folders it rests on open up, and close again once it is taken elsewhere.
@MainActor
@Observable
final class BookDrag {
    enum Feel { case lift, select, drop }

    private(set) var held: BookRow?
    private(set) var up = false
    private(set) var y: CGFloat = 0
    private(set) var indent = 0
    private(set) var target = ""
    private(set) var making = false
    var asked: (path: String, dir: String)?
    @ObservationIgnored var feel: (Feel) -> Void = { _ in }
    @ObservationIgnored private var grab: CGFloat = 0
    @ObservationIgnored private var shut = false
    @ObservationIgnored private var start: CGFloat?
    @ObservationIgnored private var opened: [String] = []
    @ObservationIgnored private var resting: (folder: String, task: Task<Void, Never>)?
    @ObservationIgnored private var leaving: Task<Void, Never>?
    @ObservationIgnored private let model = AppModel.shared

    private static func middle(_ i: Int) -> CGFloat { (CGFloat(i) + 0.5) * BookRow.height }

    private func row(at y: CGFloat) -> (Int, BookRow)? {
        let rows = BookRow.all(model, carrying: up), i = Int(floor(y / BookRow.height))
        return rows.indices.contains(i) ? (i, rows[i]) : nil
    }

    // What to call the place it would land in, once that is somewhere else.
    var place: String? {
        guard up, let held, making || target != held.home else { return nil }
        return making ? String(localized: "new folder") : target.split(separator: "/").last.map(String.init)
    }

    func canLift(at y: CGFloat) -> Bool { held == nil && row(at: y)?.1.fresh == false }

    func lift(at y: CGFloat) {
        guard held == nil, let (i, row) = row(at: y), !row.fresh else { return }
        held = row
        self.y = BookDrag.middle(i)
        grab = y - self.y
        start = y
        making = false
        indent = row.depth
        target = row.home
        // A folder travels closed, so it cannot be put inside itself.
        shut = row.path == nil && model.openFolders.contains(row.id)
        feel(.lift)
        withAnimation(.spring(response: 0.3, dampingFraction: 0.55)) {
            if shut { model.toggle(folder: row.id) }
            up = true
        }
    }

    func carry(to y: CGFloat) {
        guard up else { return }
        self.y = y - grab
        // The rows make room for the new folders on lifting, so a finger that rests has not chosen what came under it.
        if let start, abs(y - start) < 10 { return }
        start = nil
        aim()
    }

    // Another finger opens or closes a folder, except the one the held row sits in.
    func tap(at y: CGFloat) {
        guard up, let held, let row = row(at: y)?.1, row.path == nil, !row.fresh, !held.id.hasPrefix(row.id) else { return }
        opened.removeAll { $0 == row.id }
        rest(on: nil)
        withAnimation(Motion.quick) { model.toggle(folder: row.id) }
        feel(.select)
    }

    private func aim() {
        guard up, start == nil, let held else { return }
        let under = row(at: y)?.1, itself = under?.id == held.id
        var next = itself ? held.home : under?.folder ?? "book/"
        if next.isEmpty, !held.home.isEmpty { next = "book/" }
        let fresh = under?.fresh ?? false
        if next != target || fresh != making {
            target = next
            making = fresh
            feel(.select)
        }
        rest(on: under.flatMap { !itself && $0.path == nil && !$0.fresh && !model.openFolders.contains($0.id) ? $0.id : nil })
        let stray = opened.contains { !target.hasPrefix($0) }
        if !stray {
            leaving?.cancel()
            leaving = nil
        } else if leaving == nil {
            leaving = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                if Task.isCancelled { return }
                self?.leaving = nil
                self?.tidy()
                self?.aim()
            }
        }
    }

    private func rest(on folder: String?) {
        if resting?.folder == folder { return }
        resting?.task.cancel()
        resting = nil
        guard let folder else { return }
        resting = (folder, Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled, let self, up else { return }
            resting = nil
            opened.append(folder)
            withAnimation(Motion.quick) { model.toggle(folder: folder) }
            feel(.select)
        })
    }

    private func tidy() {
        withAnimation(Motion.quick) {
            for folder in opened where !target.hasPrefix(folder) && model.openFolders.contains(folder) { model.toggle(folder: folder) }
        }
        opened.removeAll { !target.hasPrefix($0) }
    }

    func drop(keeping: Bool = true) {
        guard up, var row = held else { return }
        rest(on: nil)
        leaving?.cancel()
        leaving = nil
        let home = row.home
        if keeping, making { asked = (row.id, target) }
        if !keeping || making { target = home }
        making = false
        withAnimation(Motion.quick) {
            up = false
            if target != home, let next = model.move(row.id, to: target) {
                if row.path != nil { row.path = next }
                row.id = next
                held = row
                feel(.drop)
            } else {
                target = home
            }
            tidy()
            if shut { model.toggle(folder: row.id) }
            let rows = BookRow.all(model, carrying: false)
            if let i = rows.firstIndex(where: { $0.id == row.id }) ?? rows.lastIndex(where: { $0.path == nil && target.hasPrefix($0.id) }) {
                y = BookDrag.middle(i)
                indent = rows[i].depth
            }
        } completion: {
            withAnimation(.easeOut(duration: 0.12)) { self.held = nil }
        }
        opened = []
    }

    func canMake(_ name: String) -> Bool {
        guard let asked, let folder = model.folder(named: name, in: asked.dir) else { return false }
        return !(asked.path.hasSuffix("/") && folder.lowercased().hasPrefix(asked.path.lowercased()))
    }

    func make(_ name: String) {
        guard canMake(name), let asked, let folder = model.folder(named: name, in: asked.dir) else { return }
        withAnimation(Motion.quick) {
            if model.move(asked.path, to: folder) != nil { model.reveal(folder: folder) }
        }
        feel(.drop)
    }
}

struct BookPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.margin) private var margin
    @State private var drag = BookDrag()
    @State private var name = ""

    private func label(_ row: BookRow) -> some View {
        HStack(spacing: Theme.s) {
            if row.fresh {
                Icon(name: "plus", size: 11)
            } else if row.path == nil {
                let open = model.openFolders.contains(row.id)
                Icon(name: "chevron.right", size: 11).rotationEffect(.degrees(open ? 90 : 0))
                    .animation(.easeOut(duration: 0.1), value: open)
            }
            Text(row.name).font(.ui(15, bold: row.path == nil)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(height: BookRow.height)
    }

    private func item(_ row: BookRow) -> some View {
        let open = row.path != nil && model.route == .note(row.path ?? "")
        let aimed = drag.up && row.path == nil && drag.target == row.folder && drag.making == row.fresh && (row.fresh || drag.held?.home != row.id)
        return Button {
            if drag.held != nil { return }
            if let path = row.path {
                model.go(.note(path))
            } else {
                model.toggle(folder: row.id)
            }
        } label: {
            label(row)
                .foregroundStyle(open ? Color.bg : Color.fg)
                .hoverable(on: open, off: drag.up)
                .clipShape(Capsule())
                .overlay(RoundedRectangle(cornerRadius: Theme.s).strokeBorder(aimed ? Color.fg : Color.clear, lineWidth: Theme.edge))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(drag.up && drag.held?.id == row.id ? 0.2 : 1)
        .padding(.leading, CGFloat(row.depth) * Theme.p)
        // The words line up with the heading, so an open note's pill reaches past it.
        .padding(.horizontal, -12)
    }

    @ViewBuilder private var card: some View {
        if let held = drag.held {
            let shape = RoundedRectangle(cornerRadius: Theme.s)
            label(held)
                .overlay(alignment: .trailing) {
                    // The card covers the row it is over, so it says itself where it would land.
                    if let place = drag.place {
                        HStack(spacing: 4) {
                            Icon(name: "arrow.right", size: 10)
                            Text(place).font(.ui(12)).lineLimit(1)
                        }
                        .padding(.leading, Theme.s)
                        .background(Color.bg)
                        .foregroundStyle(Color.dim)
                        .padding(.trailing, 12)
                    }
                }
                .padding(.leading, CGFloat(drag.indent) * Theme.p)
                .background(Color.bg, in: shape)
                .overlay(shape.strokeBorder(Color.fg, lineWidth: Theme.edge))
                .padding(.horizontal, -12)
                .scaleEffect(drag.up ? 1.01 : 1)
                .offset(y: drag.y - BookRow.height / 2)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                .transition(.asymmetric(insertion: .identity, removal: .opacity))
        }
    }

    private var heading: some View {
        HStack {
            Text("book").font(.ui(26, bold: true)).kerning(-0.8)
            Spacer()
            Button { model.newNote() } label: { Icon(name: "plus") }.buttonStyle(PillStyle(icon: true)).accessibilityLabel("new note")
        }
        .frame(minHeight: Theme.ctl)
        .padding([.top, .horizontal], Theme.p)
        .padding(.bottom, Theme.s)
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(BookRow.all(model, carrying: drag.up)) { item($0) }
        }
        .overlay(alignment: .topLeading) { card }
        #if os(iOS)
        .background(BookHold(drag: drag))
        #else
        .background(BookDrift(drag: drag))
        .simultaneousGesture(
            DragGesture(minimumDistance: 5)
                .onChanged {
                    if drag.held == nil { drag.lift(at: $0.startLocation.y) }
                    drag.carry(to: $0.location.y)
                }
                .onEnded { _ in drag.drop() }
        )
        #endif
    }

    var body: some View {
        let empty = !model.files.keys.contains { !$0.hasPrefix("daily/") }
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if empty {
                    Text("no notes yet. notes that do not belong to a day live here, in folders.").foregroundStyle(Color.dim).padding(.vertical, Theme.s)
                }
                list
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Theme.p + margin)
            .padding(.bottom, Theme.p)
        }
        .topped { heading }
        .alert("new folder", isPresented: Binding(get: { drag.asked != nil }, set: { if !$0 { drag.asked = nil } })) {
            TextField("name", text: $name)
            Button("cancel", role: .cancel) {}
            Button("create") { drag.make(name) }
                .disabled(!drag.canMake(name))
        }
        .onChange(of: drag.asked != nil) { _, asking in if asking { name = "" } }
    }
}

#if os(macOS)
// Lies behind the rows and scrolls them while something is carried to the top or foot of the pane.
private struct BookDrift: NSViewRepresentable {
    let drag: BookDrag

    func makeNSView(context: Context) -> Pad { Pad() }

    func updateNSView(_ view: Pad, context: Context) {
        view.drag = drag
        view.follow(drag.up)
    }

    final class Pad: NSView {
        var drag: BookDrag?
        private var timer: Timer?
        private var ear: Any?
        private var hand: NSPoint?

        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func follow(_ on: Bool) {
            if on == (timer != nil) { return }
            timer?.invalidate()
            timer = nil
            if let ear { NSEvent.removeMonitor(ear) }
            ear = nil
            hand = nil
            guard on else { return }
            ear = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDragged) { [weak self] event in
                self?.hand = event.locationInWindow
                return event
            }
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.drift() }
            }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        private func drift() {
            guard let drag, drag.up else { return follow(false) }
            guard let point = hand else { return }
            if enclosingScrollView?.nudge(under: point) == true { drag.carry(to: convert(point, from: nil).y) }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil { follow(false) }
        }
    }
}
#endif

#if os(iOS)
// Lies behind the rows and listens for a hold on the page they scroll in.
private struct BookHold: UIViewRepresentable {
    let drag: BookDrag

    func makeUIView(context: Context) -> Pad { Pad(drag: drag) }
    func updateUIView(_ view: Pad, context: Context) {}

    final class Pad: UIView, UIGestureRecognizerDelegate, Holding {
        private let drag: BookDrag
        let second = SecondFinger()
        private var hold: HoldGesture!
        private weak var page: UIScrollView?
        private var link: CADisplayLink?

        init(drag: BookDrag) {
            self.drag = drag
            super.init(frame: .zero)
            hold = HoldGesture(target: self, action: #selector(held(_:)))
            hold.minimumPressDuration = 0.3
            hold.delegate = self
            hold.ripe = { [weak self] in self?.ripen() }
            hold.moved = { [weak self] in self?.follow() }
            hold.over = { [weak self] in DispatchQueue.main.async { self?.end(keeping: false) } }
            second.found = { [weak self] in (self?.page, nil) }
            second.tapped = { [weak self] point in
                guard let self else { return }
                drag.tap(at: convert(point, from: nil).y)
            }
            drag.feel = { [weak self] feel in
                guard let self else { return }
                let point = hold.location(in: self)
                switch feel {
                case .lift: Haptics.lift(in: self, at: point)
                case .select: Haptics.select(in: self)
                case .drop: Haptics.tick(done: true, in: self, at: point)
                }
            }
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError() }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            page?.removeGestureRecognizer(hold)
            page = nil
            guard let window else { return end(keeping: false) }
            _ = HeldTouch.on(window)
            var view = superview
            while let v = view, !(v is UIScrollView) { view = v.superview }
            page = view as? UIScrollView
            page?.addGestureRecognizer(hold)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let point = touch.location(in: self)
            guard link == nil, bounds.contains(point), drag.canLift(at: point.y) else { return false }
            Haptics.readyLift(in: self)
            return true
        }

        // SwiftUI claims every touch at once, which would end the hold before it starts.
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        private func ripen() {
            drag.lift(at: hold.location(in: self).y)
            guard drag.up, link == nil else { return }
            if let window { _ = HeldTouch.on(window).grip(at: hold.location(in: window), for: self) }
            link = CADisplayLink(target: self, selector: #selector(drift))
            link?.add(to: .main, forMode: .common)
        }

        // The hold itself says when it ends.
        func release(dropping: Bool) {}

        func follow() { drag.carry(to: hold.location(in: self).y) }

        @objc private func drift() {
            second.step((link?.targetTimestamp ?? 0) - (link?.timestamp ?? 0))
            if let page, second.mayNudge(at: hold.location(in: nil).y) { _ = page.nudge(under: hold.location(in: page).y) }
            follow()
        }

        @objc private func held(_ g: UILongPressGestureRecognizer) {
            switch g.state {
            case .began: ripen()
            case .changed: follow()
            case .ended: end(keeping: true)
            default: end(keeping: false)
            }
        }

        private func end(keeping: Bool) {
            link?.invalidate()
            link = nil
            second.stop()
            drag.drop(keeping: keeping)
        }
    }
}
#endif
