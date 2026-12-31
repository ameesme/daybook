import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let ready = model.ready, welcoming = model.welcoming
        GeometryReader { geo in
            let narrow = geo.size.width <= 820
            Group {
                if !ready || welcoming {
                    Onboarding()
                } else if narrow {
                    NarrowLayout()
                } else {
                    WideLayout(height: geo.size.height)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .barSpace(geo)
        }
        .background(Color.bg.ignoresSafeArea())
        .foregroundStyle(Color.fg)
        .font(.ui(15))
        .tint(Color.fg)
        .feedback(trigger: Whereabouts(route: model.route, pane: model.pane, side: model.sideShown, narrowSide: model.narrowSide, finding: model.finding, month: model.month, fresh: model.freshDoc?.id)) { was, now in
            !model.ready || model.welcoming || (was.route != now.route && model.felt) ? nil : .selection
        }
    }
}

// The strip at the side of an iPhone Duo where the system wants the buttons, below the clock.
private struct BarSpace: Equatable {
    var edge: HorizontalEdge
    var width: CGFloat
    // How much of the page lies before the fold.
    var half: CGFloat
}

private extension EnvironmentValues {
    @Entry var bar: BarSpace?
}

@available(iOS 27.1, macOS 27.1, *)
private struct BarFinder: ViewModifier {
    @Environment(\.toolbarVerticalEdge) private var edge
    let size: CGSize
    let insets: EdgeInsets

    private var bar: BarSpace? {
        guard let edge else { return nil }
        let width = edge == .leading ? insets.leading : insets.trailing
        return width >= 48 ? BarSpace(edge: edge, width: width, half: (size.width + insets.leading + insets.trailing) / 2 - insets.leading) : nil
    }

    func body(content: Content) -> some View { content.environment(\.bar, bar) }
}

private extension View {
    @ViewBuilder func barSpace(_ geo: GeometryProxy) -> some View {
        if #available(iOS 27.1, macOS 27.1, *) { modifier(BarFinder(size: geo.size, insets: geo.safeAreaInsets)) } else { self }
    }

    func sideRail(_ bar: BarSpace?, wide: Bool, hidden: Bool = false) -> some View {
        overlay {
            if let bar {
                Rail(vertical: wide, strip: true)
                    .opacity(hidden ? 0 : 1)
                    .allowsHitTesting(!hidden)
                    .accessibilityHidden(hidden)
                    // The system centres its clock and buttons this far off the middle of the strip.
                    .padding(bar.edge == .leading ? .leading : .trailing, 12)
                    .frame(width: bar.width)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .background(Color.bg.ignoresSafeArea(edges: .vertical))
                    .frame(maxWidth: .infinity, alignment: bar.edge == .leading ? .leading : .trailing)
                    .ignoresSafeArea(.container, edges: .horizontal)
            }
        }
    }
}

private struct WideLayout: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bar) private var bar
    @Environment(\.accessibilityReduceMotion) private var still
    let height: CGFloat

    var body: some View {
        let side = model.sideShown && model.route != .settings
        let motion = Motion(still: still)
        HStack(spacing: Theme.s) {
            if bar == nil { Rail(vertical: true).padding(.bottom, Rail.foot).background(Color.bg.padding(-Theme.s).ignoresSafeArea()).zIndex(2) }
            // With a fold in the middle the note starts right after it.
            if side { SidePane().frame(width: bar.map { $0.half - 1.5 * Theme.s } ?? 372).background(Color.bg.ignoresSafeArea()).zIndex(1).transition(motion.edge(.leading)) }
            MainPane(centered: !side, narrow: false)
        }
        #if os(macOS)
        .padding([.horizontal, .bottom], Theme.s)
        #else
        .padding([.horizontal, .top], Theme.s)
        #endif
        .animation(Motion.quick, value: side)
        .sideRail(bar, wide: true)
        .overlay(alignment: .bottom) { ToastHost() }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                if model.finding {
                    Color.bg.opacity(0.8).ignoresSafeArea().onTapGesture { model.finding = false }.transition(.opacity)
                    FindView(card: false).frame(width: 560).boxed().padding(.top, height * 0.12).transition(motion.slide(y: -10))
                }
            }
            .animation(.easeOut(duration: 0.15), value: model.finding)
        }
    }
}

// On a phone the note stays alive under whatever covers it, so its place and its undo survive a look at the calendar.
// The book stays alive under an open note in turn, so going back finds the list where it was.
private struct NarrowLayout: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bar) private var bar
    @State private var pulled: CGFloat = 0
    @State private var width: CGFloat = 1

    private var single: Bool {
        switch model.route {
        case .note, .fresh: return true
        case .day, .settings: return false
        }
    }

    var body: some View {
        let covered = model.finding || model.narrowSide, side = model.narrowSide && !model.finding
        ZStack {
            if model.narrowSide || single {
                SidePane().background(Color.bg.ignoresSafeArea())
                    .offset(x: pulled > 0 ? (pulled - width) * 0.25 : 0)
                    .opacity(side || pulled > 0 ? 1 : 0)
                    .allowsHitTesting(side)
                    .accessibilityHidden(!side)
                    .transition(.opacity)
            }
            MainPane(centered: false, narrow: true)
                .background(Color.bg.ignoresSafeArea())
                .overlay(alignment: .leading) {
                    Rectangle().fill(Color.fg).frame(width: Theme.edge).offset(x: -Theme.edge).ignoresSafeArea().opacity(pulled > 0 ? 1 : 0)
                }
                .offset(x: pulled)
                .opacity(covered ? 0 : 1)
                .allowsHitTesting(!covered)
                .accessibilityHidden(covered)
                #if os(iOS)
                .gesture(BackSwipe(on: single && !covered, typing: model.keyboard, pulled: { pulled = $0 }, released: release))
                #endif
            if model.finding {
                FindView(card: true).background(Color.bg.ignoresSafeArea()).transition(.opacity)
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.easeOut(duration: 0.16), value: model.finding)
        .animation(.easeOut(duration: 0.16), value: model.narrowSide)
        .overlay(alignment: .bottom) { ToastHost() }
        .environment(\.margin, Theme.s)
        .safeAreaInset(edge: .bottom, spacing: 0) { if bar == nil { tabs } }
        .sideRail(bar, wide: false, hidden: model.keyboard)
        .animation(model.keyboard ? Motion.keys : nil, value: model.keyboard)
    }

    #if os(iOS)
    private func release(_ close: Bool) {
        if close { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(Motion.quick) {
            pulled = close ? width + Theme.edge : 0
        } completion: {
            guard close else { return }
            var still = Transaction()
            still.disablesAnimations = true
            withTransaction(still) {
                model.narrowSide = true
                pulled = 0
            }
            if single { withAnimation(.easeOut(duration: 0.25)) { model.closeNote() } }
        }
    }
    #endif

    private var tabs: some View {
        Rail(vertical: false)
            .opacity(model.keyboard ? 0 : 1)
            .animation(model.keyboard ? .easeOut(duration: 0.06) : .easeOut(duration: 0.18).delay(0.42), value: model.keyboard)
            .padding(.top, Theme.s)
            .frame(height: model.keyboard ? 0 : 48 + Theme.s, alignment: .top)
            .accessibilityHidden(model.keyboard)
            .allowsHitTesting(!model.keyboard)
            .padding([.horizontal, .bottom], Theme.s)
            .background { Color.bg.ignoresSafeArea(edges: [.bottom, .horizontal]).opacity(model.keyboard ? 0 : 1) }
    }
}

#if os(iOS)
// Pulls an open note off the book from anywhere on it; while typing only from the edge, where it cannot be meant for the text.
private struct BackSwipe: UIGestureRecognizerRepresentable {
    let on: Bool
    let typing: Bool
    let pulled: (CGFloat) -> Void
    let released: (Bool) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Judge { Judge() }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_ pan: UIPanGestureRecognizer, context: Context) {
        context.coordinator.on = on
        context.coordinator.typing = typing
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let x = max(0, pan.translation(in: pan.view?.window).x), speed = pan.velocity(in: pan.view?.window).x
        switch pan.state {
        case .began, .changed: pulled(max(x, 0.1))
        case .ended: released(x + speed * 0.2 > (pan.view?.window?.bounds.width ?? 400) / 2)
        default: released(false)
        }
    }

    final class Judge: NSObject, UIGestureRecognizerDelegate {
        var on = false
        var typing = false
        private var since: TimeInterval = 0
        private var from: CGFloat = 0

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            since = touch.timestamp
            from = touch.location(in: nil).x
            return on && (!typing || from < 32)
        }

        // A finger that rested first is lifting a block or selecting text.
        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard on, let pan = g as? UIPanGestureRecognizer, ProcessInfo.processInfo.systemUptime - since < 0.3 || from < 32 else { return false }
            let speed = pan.velocity(in: nil)
            return speed.x > 0 && speed.x > 1.5 * abs(speed.y)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
#endif

private struct TodayIcon: View {
    var body: some View {
        Text(verbatim: "\(Day.today.d)")
            .font(.ui(12, bold: true))
            .frame(width: 24, height: 24)
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(lineWidth: 1.8))
    }
}

private struct Rail: View {
    @Environment(AppModel.self) private var model
    let vertical: Bool
    var strip = false
    #if os(macOS)
    static let foot: CGFloat = 0
    #else
    static let foot = Theme.s
    #endif

    // On the Mac today is a button of the calendar.
    #if os(macOS)
    private static let today = false
    #else
    private static let today = true
    #endif

    private func on(_ pane: Pane) -> Bool {
        if vertical { return model.pane == pane && model.sideShown && model.route != .settings && !(pane == .calendar && onToday && Rail.today) }
        if model.finding { return false }
        if model.narrowSide { return model.pane == pane }
        switch model.route {
        case .day(let day): return pane == .calendar && !(Rail.today && (model.leaning ?? day) == .today)
        case .note, .fresh: return pane == .book
        case .settings: return false
        }
    }

    private var onToday: Bool {
        guard case .day(let day) = model.route else { return false }
        return (model.leaning ?? day) == .today && (vertical || !model.narrowSide && !model.finding)
    }

    private func show(_ pane: Pane) {
        if vertical {
            let closing = model.pane == pane && model.sideShown && model.route != .settings
            model.leaveSettings()
            model.pane = pane
            model.showSide(!closing)
        } else {
            let closing = model.narrowSide && model.pane == pane && pane != .calendar && !model.finding
            model.finding = false
            model.pane = pane
            model.narrowSide = !closing
        }
    }

    private func item<Label: View>(_ title: LocalizedStringKey, on: Bool, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action, label: label)
            .buttonStyle(PillStyle(ghost: true, icon: true, on: on, size: 48))
            .help(title)
            .accessibilityLabel(title)
    }

    @ViewBuilder private var items: some View {
        if Rail.today { item("today", on: onToday, action: { model.go(.day(.today)) }) { TodayIcon() } }
        item("calendar", on: on(.calendar), action: { show(.calendar) }) { Icon(name: "calendar", size: 20) }
        item("book", on: on(.book), action: { show(.book) }) { Icon(name: "book.closed", size: 20) }
        item("find", on: !vertical && model.finding, action: { model.finding.toggle() }) { Icon(name: "magnifyingglass", size: 20) }
    }

    private var settings: some View {
        item("settings", on: model.route == .settings, action: {
            if model.route == .settings {
                model.leaveSettings()
            } else {
                model.go(.settings)
            }
        }) { Icon(name: "gearshape", size: 20) }
    }

    var body: some View {
        if strip {
            VStack(spacing: Theme.s) {
                if vertical { settings }
                items
            }
        } else if vertical {
            VStack(spacing: Theme.s) {
                items
                Spacer(minLength: 0)
                settings
            }
            .frame(width: 48)
        } else {
            HStack(spacing: 0) {
                Group { items }.frame(maxWidth: .infinity)
            }
            .frame(height: 48)
        }
    }
}

private struct SidePane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.margin) private var margin

    var body: some View {
        ZStack {
            if model.pane == .calendar {
                CalendarPane().transition(.opacity)
            } else {
                BookPane().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .paned(margin == 0)
        .animation(.easeOut(duration: 0.16), value: model.pane)
    }
}

private extension View {
    // On the Mac a pane runs on under the title bar. Next to other panes on a tablet it has round corners; one that fills the screen must not be cut off where the bars begin.
    @ViewBuilder func paned(_ box: Bool) -> some View {
        #if os(macOS)
        self
        #else
        if box { background(Color.bg).clipShape(OpenBox()) } else { self }
        #endif
    }
}

// Round at the top and open at the bottom, so that a page runs on behind the home bar.
private struct OpenBox: Shape {
    func path(in rect: CGRect) -> Path {
        let long = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height + 200)
        return UnevenRoundedRectangle(topLeadingRadius: Theme.box, topTrailingRadius: Theme.box).path(in: long)
    }
}

private struct DayMark: Equatable {
    var note = false
    var cards = false
}

// The calendar goes back without end: more months load as the last ones come into view.
private struct CalendarPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.margin) private var margin
    @State private var count = 12
    @State private var top: Int?
    @State private var base = Day.today
    @State private var marks: [Day: [Int: DayMark]] = [:]
    @State private var live = false
    #if os(macOS)
    @State private var weight = Weight()
    #endif

    #if os(macOS)
    @State private var seen = 0
    private var reading: Int { seen }
    #else
    private var reading: Int { top ?? 0 }
    #endif

    private func open(in month: Day) -> Int? {
        if let day = model.leaning ?? model.day, day.y == month.y, day.m == month.m { return day.d }
        return nil
    }

    #if os(macOS)
    // The months are heavy: they move much less than the fingers do, and once let go turn to the next one or fall back.
    private func hear(_ event: NSEvent, _ view: NSView) -> NSEvent? {
        guard event.hasPreciseScrollingDeltas, !event.phase.isEmpty || !event.momentumPhase.isEmpty, let page = weight.page ?? view.pageHere() else { return event }
        weight.page = page
        let clip = page.contentView
        switch event.phase {
        case .began:
            weight.rest?.cancel()
            weight.moved = 0
        case .changed:
            let foot = max(-page.contentInsets.top, (page.documentView?.frame.height ?? 0) - clip.bounds.height)
            let step = -event.scrollingDeltaY * 0.3
            weight.moved = step * weight.moved < 0 ? step : weight.moved + step
            clip.setBoundsOrigin(NSPoint(x: 0, y: min(max(clip.bounds.minY + step, -page.contentInsets.top), foot)))
            page.reflectScrolledClipView(clip)
        case .ended, .cancelled:
            weight.rest = Task {
                try? await Task.sleep(for: .milliseconds(17))
                if !Task.isCancelled { settle(page) }
            }
        default: break
        }
        return nil
    }

    private func settle(_ page: NSScrollView) {
        let clip = page.contentView, ways = weight.tops.values.map { $0 - weight.line }.sorted()
        let onward = weight.moved > 12 ? ways.first { $0 > 0 } : weight.moved < -12 ? ways.last { $0 < 0 } : nil
        guard let way = onward ?? ways.min(by: { abs($0) < abs($1) }) else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.16, 1, 0.3, 1)
            clip.animator().setBoundsOrigin(NSPoint(x: 0, y: max(clip.bounds.minY + way, -page.contentInsets.top)))
        } completionHandler: {
            page.reflectScrolledClipView(clip)
            // From here on the list may be sent elsewhere again, which it only does from where it thinks it is.
            if top != seen { top = seen }
        }
    }

    private final class Weight {
        weak var page: NSScrollView?
        var rest: Task<Void, Never>?
        var tops: [Int: CGFloat] = [:]
        var line: CGFloat = 0
        var moved: CGFloat = 0
    }
    #endif

    private func marked() -> [Day: [Int: DayMark]] {
        var out: [Day: [Int: DayMark]] = [:]
        for (path, size) in model.files {
            guard let (day, file) = VaultPath.dayOf(path) else { continue }
            if file != "note.md" {
                out[Day(y: day.y, m: day.m, d: 1), default: [:]][day.d, default: DayMark()].cards = true
            } else if size > 0 {
                out[Day(y: day.y, m: day.m, d: 1), default: [:]][day.d, default: DayMark()].note = true
            }
        }
        return out
    }

    private func month(_ back: Int) -> Day {
        let first = Day.calendar.date(from: DateComponents(year: base.y, month: base.m - back, day: 1, hour: 12)) ?? Date()
        return Day(first)
    }

    private func show(_ day: Day) {
        let back = (base.y - day.y) * 12 + base.m - day.m
        if back >= 0, back < count + 12 {
            count = max(count, back + 2)
            withAnimation(Motion.quick) { top = back }
        } else if back < 0, back >= -12 {
            base = day
            count -= back
            top = reading - back
            DispatchQueue.main.async {
                withAnimation(Motion.quick) { top = 0 }
            }
        } else {
            base = day
            top = 0
            count = 12
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(0..<count, id: \.self) { back in
                    VStack(alignment: .leading, spacing: 0) {
                        MonthGrid(first: month(back), marks: marks[month(back)] ?? [:], open: open(in: month(back)))
                            .equatable()
                        Text(AppModel.format(month(back + 1), "MMMM yyyy")).font(.ui(15, bold: true)).frame(height: Theme.ctl).padding(.top, Theme.p)
                    }
                    .id(back)
                    #if os(macOS)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: {
                        weight.tops[back] = $0
                        let now = weight.tops.filter { $0.value < weight.line + 24 }.keys.max() ?? 0
                        if now != seen { seen = now }
                    }
                    .onDisappear { weight.tops[back] = nil }
                    #endif
                    .onAppear {
                        if back >= count - 2 { count += 12 }
                    }
                }
            }
            .scrollTargetLayout()
            .padding(.horizontal, Theme.p + margin)
            .padding(.bottom, Theme.p)
        }
        .scrollTargetBehavior(.viewAligned(limitBehavior: .always))
        .scrollPosition(id: $top, anchor: .top)
        #if os(macOS)
        .background(Wheel(heard: hear))
        #endif
        .topped {
            HStack(spacing: 0) {
                Text(AppModel.format(month(reading), "MMMM yyyy")).font(.ui(26, bold: true)).kerning(-0.8).lineLimit(1).minimumScaleFactor(0.7)
                    .contentTransition(.opacity)
                    .animation(.easeOut(duration: 0.12), value: reading)
                Spacer(minLength: 0)
                #if os(macOS)
                Button {
                    model.go(.day(.today))
                    show(.today)
                } label: { TodayIcon() }
                    .buttonStyle(PillStyle(ghost: true, icon: true, on: (model.leaning ?? model.day) == .today, size: 40))
                    .padding(-4)
                    .help("today (\u{2318}T)")
                    .accessibilityLabel("today")
                #endif
            }
            .frame(minHeight: Theme.ctl)
            .padding([.top, .horizontal], Theme.p)
            .padding(.bottom, Theme.s)
            #if os(macOS)
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY } action: { weight.line = $0 }
            #endif
        }
        .feedback(trigger: top) { _, _ in live ? .selection : nil }
        .task {
            try? await Task.sleep(nanoseconds: 600_000_000)
            live = true
        }
        .onChange(of: model.files, initial: true) {
            marks = marked()
        }
        .onChange(of: model.month) {
            show(model.month)
        }
        .onChange(of: model.leaning) {
            let day = model.leaning ?? model.month, now = month(reading)
            if day.y != now.y || day.m != now.m { show(day) }
        }
        .onAppear {
            base = model.month
        }
    }
}

private struct MonthGrid: View, Equatable {
    @Environment(AppModel.self) private var model
    let first: Day
    let marks: [Int: DayMark]
    let open: Int?

    static func == (a: MonthGrid, b: MonthGrid) -> Bool {
        a.first == b.first && a.marks == b.marks && a.open == b.open
    }

    private var weeks: [[Day]] {
        let weekday = (Day.calendar.component(.weekday, from: first.date) + 5) % 7
        var day = first.adding(days: -weekday)
        var out: [[Day]] = []
        repeat {
            out.append((0..<7).map { day.adding(days: $0) })
            day = day.adding(days: 7)
        } while day.m == first.m && out.count < 6
        return out
    }

    private func small(_ s: String) -> some View {
        Text(s).font(.ui(11)).foregroundStyle(Color.dim)
    }

    private func cell(_ day: Day) -> some View {
        let today = day == Day.today, open = open == day.d, mark = marks[day.d] ?? DayMark()
        return Button {
            model.go(.day(day))
        } label: {
            Hovering { hover in
                VStack(spacing: 3) {
                    Circle()
                        .fill(today ? Color.fg.opacity(hover ? 0.85 : 1) : hover ? Color.tint : Color.clear)
                        .aspectRatio(1, contentMode: .fit)
                        .overlay(Circle().strokeBorder(open ? Color.fg : Color.clear, lineWidth: Theme.edge))
                        .overlay(Text(verbatim: "\(day.d)").font(.ui(18, bold: true)).kerning(-0.5).foregroundStyle(today ? Color.bg : Color.fg))
                    HStack(spacing: 3) {
                        if mark.note { Circle().fill(Color.fg).frame(width: 5, height: 5) }
                        if mark.cards { Circle().strokeBorder(Color.fg, lineWidth: 1.5).frame(width: 5, height: 5) }
                    }
                    .frame(height: 5)
            }
            .padding(.bottom, 3)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(AppModel.format(day, "EEEE d MMMM"))
    }

    var body: some View {
        let columns = [GridItem(.fixed(24), spacing: 2)] + Array(repeating: GridItem(.flexible(), spacing: 2), count: 7)
        LazyVGrid(columns: columns, spacing: 2) {
            small("")
            ForEach(String(localized: "mo tu we th fr sa su").components(separatedBy: " "), id: \.self) { small($0).frame(height: 24) }
            ForEach(weeks, id: \.first) { week in
                small("\(week[0].week)").padding(.bottom, 11)
                ForEach(week, id: \.self) { day in
                    if day.m == first.m {
                        cell(day)
                    } else {
                        Color.clear.frame(height: 1)
                    }
                }
            }
        }
        .padding(.top, Theme.s)
    }
}

#if os(macOS)
// Hears what two fingers do on the trackpad while the pointer is over a view.
private struct Wheel: NSViewRepresentable {
    let heard: (NSEvent, NSView) -> NSEvent?

    func makeNSView(context: Context) -> Watch { Watch() }
    func updateNSView(_ view: Watch, context: Context) { view.heard = heard }

    final class Watch: NSView {
        var heard: (NSEvent, NSView) -> NSEvent? = { event, _ in event }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, event.window === window, bounds.contains(convert(event.locationInWindow, from: nil)) else { return event }
                return heard(event, self)
            }
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }
}

// The days follow two fingers on a trackpad: the one before or after slides in beside the one that is open.
private struct DayPager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    let day: Day
    let room: CGFloat
    let centered: Bool
    let narrow: Bool
    @State private var pulled: CGFloat = 0
    @State private var width: CGFloat = 1
    @State private var swipe = Swipe()

    private final class Swipe {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var speed: CGFloat = 0
        var sideways: Bool?
        var busy = false
    }

    private var days: [Day] { pulled == 0 ? [day] : [day, day.adding(days: pulled < 0 ? 1 : -1)].sorted() }

    private func offset(_ each: Day) -> CGFloat { each == day ? pulled : pulled + (each > day ? width : -width) }

    private func hear(_ event: NSEvent) -> NSEvent? {
        if swipe.busy { return event.phase.isEmpty ? nil : event }
        switch event.phase {
        case .began:
            swipe.x = 0
            swipe.y = 0
            swipe.speed = 0
            swipe.sideways = nil
        case .changed:
            swipe.x += event.scrollingDeltaX
            swipe.y += event.scrollingDeltaY
            if swipe.sideways == nil, max(abs(swipe.x), abs(swipe.y)) > 8 { swipe.sideways = abs(swipe.x) > 2 * abs(swipe.y) }
            guard swipe.sideways == true else { break }
            swipe.speed = event.scrollingDeltaX
            pulled = min(max(swipe.x, -width), width)
            model.leaning = abs(pulled) > width / 3 ? day.adding(days: pulled < 0 ? 1 : -1) : nil
        case .ended, .cancelled:
            guard swipe.sideways == true else { break }
            swipe.sideways = nil
            let same = swipe.speed * pulled >= 0
            settle(event.phase == .ended && same && (abs(pulled) > width / 3 || abs(swipe.speed) > 8 && abs(pulled) > 24))
        default: break
        }
        return event
    }

    private func settle(_ turning: Bool) {
        let step = pulled < 0 ? 1 : -1
        swipe.busy = true
        model.leaning = turning ? day.adding(days: step) : nil
        withAnimation(still ? nil : Motion.quick) {
            pulled = turning ? CGFloat(-step) * width : 0
        } completion: {
            var plain = Transaction()
            plain.disablesAnimations = true
            withTransaction(plain) {
                if turning { model.step(step) }
                model.leaning = nil
                pulled = 0
            }
            swipe.busy = false
        }
    }

    var body: some View {
        ZStack {
            ForEach(days, id: \.self) { each in
                Page(route: .day(each), room: room, centered: centered, narrow: narrow)
                    .offset(x: offset(each))
                    .accessibilityHidden(each != day)
                    .transition(.asymmetric(insertion: Motion(still: still).slide(x: model.forward ? 12 : -12), removal: .opacity.animation(.linear(duration: 0.05))))
            }
        }
        .animation(Motion.quick, value: day)
        .background(Wheel { event, _ in hear(event) })
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onDisappear { model.leaning = nil }
    }
}

// The formatting buttons of the phone's keyboard, at the foot of the note that is being written in.
struct FormatStrip: View {
    @Environment(AppModel.self) private var model
    @Environment(\.margin) private var margin
    private static let side: CGFloat = 36
    static let height = side + 24
    let doc: Doc
    var centered = true

    private func button(_ icon: String, _ title: LocalizedStringKey, on: Bool = false, _ action: @escaping (EditorCore) -> Void) -> some View {
        Button { if let editor = doc.editor { action(editor) } } label: {
            Icon(name: icon, size: 17)
                .frame(width: FormatStrip.side, height: FormatStrip.side)
                .foregroundStyle(on ? Color.bg : Color.fg)
                .hoverable(on: on)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Color.fg, lineWidth: Theme.edge))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    var body: some View {
        let on = model.formats
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                button("bold", "bold (\u{2318}B)", on: on.contains(.bold)) { $0.bold() }
                button("italic", "italic (\u{2318}I)", on: on.contains(.italic)) { $0.italic() }
                button("underline", "underline (\u{2318}U)", on: on.contains(.underline)) { $0.underline() }
                button("number", "heading", on: on.contains(.heading)) { $0.heading() }
                button("checkmark.square", "to-do", on: on.contains(.todo)) { $0.todo() }
                button("list.bullet", "list", on: on.contains(.list)) { $0.list() }
                button("chevron.left.forwardslash.chevron.right", "code", on: on.contains(.code)) { $0.code() }
                if on.contains(.todo) || on.contains(.list) {
                    button("decrease.indent", "indent less (shift tab)") { $0.tab(back: true) }
                    button("increase.indent", "indent more (tab)") { $0.tab(back: false) }
                }
                button("arrow.uturn.backward", "undo (\u{2318}Z)") { $0.undo() }
                button("arrow.uturn.forward", "redo (\u{21e7}\u{2318}Z)") { $0.undo(forward: true) }
            }
            .padding(.vertical, 12)
        }
        .overlay(alignment: .top) { Rectangle().fill(Color.fg).frame(height: 0.5) }
        .padding(.horizontal, Theme.p + margin)
        .frame(maxWidth: centered ? Theme.col : .infinity)
        .frame(maxWidth: .infinity)
        .frame(height: FormatStrip.height)
        .background(Color.bg)
    }
}
#else
// Only the days beside the one in view are drawn, and the day turns once the pages have come to rest.
private struct DayPager: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    let day: Day
    let room: CGFloat
    let centered: Bool
    let narrow: Bool
    @State private var anchor: Day
    @State private var place: Int? = 0
    @State private var swiping = false
    @State private var crossed: Int?
    @State private var edges = EdgeInsets()
    @State private var swiped = false
    @State private var seen = 0
    @State private var width: CGFloat = 0

    private static let reach = 400

    init(day: Day, room: CGFloat, centered: Bool, narrow: Bool) {
        self.day = day
        self.room = room
        self.centered = centered
        self.narrow = narrow
        _anchor = State(initialValue: day)
    }

    // The day after or before slides in; any other is a jump, with the pages laid out anew around it.
    private func follow(_ next: Day) {
        let at = place ?? 0
        if anchor.adding(days: at) == next { return }
        if let step = [-1, 1].first(where: { anchor.adding(days: at + $0) == next }), abs(at + step) < DayPager.reach {
            withAnimation(still || seen == at + step ? nil : Motion.quick) { place = at + step }
        } else {
            anchor = next
            place = 0
        }
    }

    // A turned or folded screen can leave the pages between days, or on another day than the one that is open.
    private func align() async {
        guard !swiping, let at = (-DayPager.reach...DayPager.reach).first(where: { anchor.adding(days: $0) == day }), place != at || seen != at else { return }
        var still = Transaction()
        still.disablesAnimations = true
        withTransaction(still) { place = nil }
        await Task.yield()
        withTransaction(still) { place = at }
    }

    private func settle() {
        guard let at = place else { return }
        let next = anchor.adding(days: at)
        model.turn(to: next, felt: crossed == at)
        crossed = nil
        model.leaning = nil
        if abs(at) >= DayPager.reach - 1 {
            anchor = next
            place = 0
        }
    }

    private var pages: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                ForEach(-DayPager.reach...DayPager.reach, id: \.self) { n in
                    ZStack {
                        if abs(n - (place ?? 0)) <= 1 {
                            let date = anchor.adding(days: n)
                            Page(route: .day(date), room: room, centered: centered, narrow: narrow)
                                .padding(.leading, edges.leading)
                                .padding(.trailing, edges.trailing)
                                .accessibilityHidden(date != day)
                        }
                    }
                    .frame(maxHeight: .infinity)
                    .containerRelativeFrame(.horizontal)
                }
            }
            .scrollTargetLayout()
            // Holding the pages still while typing must not hold the note itself.
            .environment(\.isScrollEnabled, true)
        }
        .scrollDisabled(model.keyboard)
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $place)
        .defaultScrollAnchor(.center, for: .initialOffset)
        .scrollIndicators(.hidden, axes: .horizontal)
        .onScrollPhaseChange { _, now in
            swiping = now == .interacting || now == .decelerating
            if now == .interacting { swiped = true }
            // Only a swipe turns the day; the pages also come to rest after the screen changed size.
            if now == .idle, swiped {
                swiped = false
                settle()
            }
        }
        .onScrollGeometryChange(for: Int.self) { scroll in
            let page = scroll.contentSize.width / CGFloat(2 * DayPager.reach + 1)
            return page > 0 ? Int(scroll.visibleRect.midX / page) - DayPager.reach : 0
        } action: { _, now in
            seen = now
            if swiping {
                crossed = now
                model.leaning = anchor.adding(days: now)
            }
        }
    }

    var body: some View {
        ZStack {
            // Paging steps by the whole width, so the pages must be that wide too: past the notch of a phone on its side.
            pages
                .ignoresSafeArea(.container, edges: .horizontal)
                .id(anchor)
                .transition(.asymmetric(insertion: Motion(still: still).slide(x: model.forward ? 12 : -12), removal: .opacity.animation(.linear(duration: 0.05))))
        }
        .animation(Motion.quick, value: anchor)
        .feedback(trigger: crossed) { _, now in now == nil ? nil : .selection }
        .onChange(of: day) { _, next in
            model.leaning = nil
            follow(next)
        }
        .onDisappear { model.leaning = nil }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .task(id: width) {
            try? await Task.sleep(for: .milliseconds(50))
            if !Task.isCancelled { await align() }
        }
        .onGeometryChange(for: EdgeInsets.self) { $0.safeAreaInsets } action: { edges = $0 }
    }
}
#endif

// Says that a note is being saved, and shortly that it was; anything wrong stays in sight.
struct SaveState: View {
    static let saved = String(localized: "saved")
    static let saving = String(localized: "saving")

    let text: String
    @State private var quiet = true

    var body: some View {
        Text(text).font(.ui(12)).foregroundStyle(Color.dim).lineLimit(1)
            .contentTransition(.opacity)
            .animation(.easeOut(duration: 0.15), value: text)
            .opacity(quiet && text == SaveState.saved ? 0 : 1)
            .onChange(of: text) { quiet = false }
            .task(id: text) {
                guard text == SaveState.saved, !quiet else { return }
                try? await Task.sleep(for: .seconds(1))
                if !Task.isCancelled { withAnimation(.easeOut(duration: 0.4)) { quiet = true } }
            }
    }
}

// What the main pane shows of one route: a day, a note, or settings, scrolling on its own.
private struct Page: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.margin) private var margin
    @State private var top: CGFloat = 0
    let route: Route
    let room: CGFloat
    let centered: Bool
    let narrow: Bool

    private var title: (String, String) {
        switch route {
        case .day(let day):
            let near = day == .today ? String(localized: "today") : day == Day.today.adding(days: -1) ? String(localized: "yesterday") : day == Day.today.adding(days: 1) ? String(localized: "tomorrow") : nil
            let week = String(localized: "week \(day.week)")
            if let near { return (near, "\(AppModel.long(day)) \u{b7} \(week)") }
            return (AppModel.long(day), "\(day.y) \u{b7} \(week)")
        case .settings: return (String(localized: "settings"), "")
        case .note, .fresh: return ("", "")
        }
    }

    private var isDay: Bool {
        if case .day = route { return true }
        return false
    }

    // Beside the calendar or the book a page takes all the room the window has; on its own it is a column in the middle.
    private var column: CGFloat {
        #if os(macOS)
        return centered || route == .settings ? Theme.col : .infinity
        #else
        return Theme.col
        #endif
    }

    // A note in the book is the whole page: nothing over it, and no box around it but its own.
    private var single: Bool {
        switch route {
        case .note, .fresh: return true
        case .day, .settings: return false
        }
    }

    private func name(_ text: String) -> some View {
        ZStack(alignment: .topLeading) {
            Text(text).font(.ui(narrow ? 26 : 40, bold: true)).kerning(narrow ? -0.8 : -1.4).fixedSize(horizontal: false, vertical: true)
                .id(text)
                .transition(.asymmetric(insertion: .opacity, removal: .opacity.animation(.linear(duration: 0.05))))
        }
        .animation(Motion.quick, value: text)
    }

    private func wide(_ docs: [Doc], _ title: (String, String)) -> some View {
        HStack(alignment: .top, spacing: Theme.s) {
            VStack(alignment: .leading, spacing: Theme.s) {
                name(title.0).lineLimit(1)
                Text(title.1).foregroundStyle(Color.dim).lineLimit(1)
            }
            Spacer(minLength: Theme.p)
            SaveState(text: model.status(of: docs, on: route)).frame(height: Theme.ctl)
        }
    }

    private func tall(_ docs: [Doc], _ title: (String, String)) -> some View {
        VStack(alignment: .leading, spacing: Theme.s) {
            HStack(alignment: .top, spacing: Theme.s) {
                name(title.0).frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(alignment: .firstTextBaseline, spacing: Theme.s) {
                Text(title.1).foregroundStyle(Color.dim).lineLimit(1)
                Spacer(minLength: 0)
                SaveState(text: model.status(of: docs, on: route))
            }
        }
    }

    // On iOS 27 a ViewThatFits inside the scrolling page stops the scroll view from making room for the keyboard, so only the Mac picks by fit.
    @ViewBuilder private func header(_ docs: [Doc]) -> some View {
        let title = title
        #if os(macOS)
        ViewThatFits(in: .horizontal) {
            wide(docs, title)
            tall(docs, title)
        }
        #else
        tall(docs, title)
        #endif
    }

    var body: some View {
        let docs = model.docs(for: route), motion = Motion(still: still)
        let drafting = docs.contains { $0.freshDir != nil }
        let pad: CGFloat = narrow ? 0 : Theme.p
        let alone = isDay && docs.count == 1 && !drafting
        let rest = top + Theme.s + Theme.ctl + Theme.p + pad
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.s) {
                if route == .settings {
                    SettingsPage()
                }
                ForEach(docs) { doc in
                    let own = doc.path.flatMap { VaultPath.dayOf($0) }?.file == "note.md" && isDay
                    if doc.id != docs.first?.id {
                        Rectangle().fill(Color.fg).frame(height: Theme.edge).padding(.horizontal, Theme.p)
                    }
                    CardView(doc: doc, main: own || !isDay, deletable: !own, fill: single ? room - 2 * pad - margin : alone ? room - rest : nil, foot: single ? 160 : own || !isDay ? 76 : Theme.s)
                        .id(doc.id)
                        .transition(motion.slide(y: 8))
                }
                if case .day(let day) = route, !drafting {
                    Button { model.add(to: day) } label: { Icon(name: "plus") }
                        .buttonStyle(PillStyle(ghost: true, icon: true))
                        .accessibilityLabel("add a note to this day")
                        .padding(.leading, Theme.s)
                }
            }
            .animation(Motion.quick, value: docs.map(\.id))
            .frame(maxWidth: column, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
            .padding(.bottom, pad)
            .padding(.top, single ? pad : 0)
            .padding(.horizontal, margin)
            .padding(.bottom, single || route == .settings ? 0 : Theme.p)
        }
        .topped {
            VStack(spacing: 0) {
                if !single {
                    header(docs)
                        .padding([.top, .horizontal], Theme.p)
                        .padding(.bottom, Theme.s)
                        .frame(maxWidth: column, alignment: .leading)
                        .frame(maxWidth: .infinity, alignment: centered ? .center : .leading)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { top = $0 + margin }
        }
        .scrollDismissesKeyboard(.never)
    }
}

#if os(macOS)
// The bar is always there and only gets its height when a note has the caret, so it slides both ways.
struct StripSlot: View {
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var last: Doc?
    let doc: Doc?
    let spare: Doc?
    var centered = true

    var body: some View {
        let up = doc != nil
        ZStack(alignment: .top) {
            if let shown = doc ?? last ?? spare { FormatStrip(doc: shown, centered: centered) }
        }
        .frame(height: up ? FormatStrip.height : 0, alignment: .top)
        .clipped()
        .opacity(up ? 1 : 0)
        .allowsHitTesting(up)
        .accessibilityHidden(!up)
        .animation(still ? nil : Motion.quick, value: up)
        .onChange(of: doc?.id) { if let doc { last = doc } }
    }
}
#endif

private struct MainPane: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.margin) private var margin
    @State private var room: CGFloat = 0
    let centered: Bool
    let narrow: Bool

    // What the pane shows as one page: a day, settings, or one note, which stays the same page when it gets its name.
    private func name(_ docs: [Doc]) -> String {
        switch model.route {
        case .day: return "days"
        case .settings: return "settings"
        case .note, .fresh: return docs.first?.id.uuidString ?? "empty"
        }
    }

    @ViewBuilder private var page: some View {
        if case .day(let day) = model.route {
            DayPager(day: day, room: room, centered: centered, narrow: narrow)
        } else {
            Page(route: model.route, room: room, centered: centered, narrow: narrow)
        }
    }

    private var single: Bool {
        switch model.route {
        case .note, .fresh: return true
        case .day, .settings: return false
        }
    }

    var body: some View {
        let docs = model.docs(for: model.route), name = name(docs), motion = Motion(still: still)
        let status = model.status(of: docs, on: model.route)
        ZStack {
            page
                .id(name)
                .transition(.asymmetric(insertion: motion.slide(x: model.forward ? 12 : -12), removal: .opacity.animation(.linear(duration: 0.05))))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if !model.keyboard { room = $0 } }
        .animation(Motion.quick, value: name)
        .paned(!narrow)
        .overlay(alignment: .bottomLeading) {
            if single, !model.keyboard, !["", SaveState.saved, SaveState.saving].contains(status) {
                Text(status)
                    .font(.ui(12))
                    .foregroundStyle(Color.dim)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .background(Color.bg)
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(Color.faint, lineWidth: 1))
                    .padding(Theme.s + margin)
                    .transition(.opacity)
            }
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            let doc = docs.first { $0.id == model.focusedID && !$0.plain }
            StripSlot(doc: doc, spare: docs.first, centered: centered)
        }
        #endif
    }
}

struct CardView: View {
    @Environment(AppModel.self) private var model
    let doc: Doc
    var main = true
    var deletable = true
    var fill: CGFloat?
    var foot: CGFloat = 76

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.clear.frame(height: max(0, fill ?? 0))
            VStack(alignment: .leading, spacing: 0) {
                if doc.binary {
                    Text("this file is not text, so it cannot be edited here.").foregroundStyle(Color.dim)
                } else {
                    EditorView(doc: doc, corner: deletable)
                        .id(doc.id)
                        .fixedSize(horizontal: false, vertical: true)
                        .overlay(alignment: .topLeading) {
                            if doc.text.isEmpty {
                                Text(main ? "start writing" : "empty").font(.ui(16)).foregroundStyle(Color.dim).allowsHitTesting(false)
                            }
                        }
                    Color.clear.frame(height: foot)
                }
            }
            .padding([.top, .horizontal], Theme.p)
            .padding(.bottom, Theme.s)
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .background(Color.bg.contentShape(Rectangle()).onTapGesture { doc.editor?.focus() })
        .overlay(alignment: .topTrailing) {
            if deletable {
                Button { model.delete(doc) } label: { Image(systemName: "trash").font(.system(size: 14, weight: .regular)).foregroundStyle(Color.dim) }
                    .buttonStyle(PillStyle(ghost: true, icon: true))
                    .accessibilityLabel("delete")
                    .padding(Theme.s)
                    .transition(.opacity)
            }
        }
        .boxed(edge: false)
    }
}

// A deleted note waits here for a few seconds; the delete only goes through when this is gone.
private struct ToastHost: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ZStack {
            if let binned = model.binned {
                HStack(spacing: Theme.p) {
                    Text("deleted \(binned.name)").lineLimit(1).truncationMode(.middle)
                    Button("undo") { model.restore() }
                        .buttonStyle(PillStyle())
                        .fixedSize()
                        .accessibilityLabel("undo delete")
                }
                .padding(.leading, Theme.p)
                .padding([.vertical, .trailing], Theme.s)
                .background(Color.bg)
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(Color.fg, lineWidth: Theme.edge))
                .padding(Theme.p)
                .id(binned.id)
                .transition(Motion(still: still).slide(y: 12))
            }
        }
        .animation(Motion.quick, value: model.binned?.id)
        .feedback(trigger: model.binned?.id) { _, now in now == nil ? nil : .impact(weight: .medium) }
    }
}

private struct FindView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.margin) private var margin
    let card: Bool
    @State private var query = ""
    @State private var hits: [Hit] = []
    @State private var index = 0
    @State private var asked: Task<Void, Never>?
    @FocusState private var typing: Bool

    private func refresh() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        asked?.cancel()
        index = 0
        let top = model.quickHits(q), last = [model.settingsHit]
        hits = top + last
        asked = Task {
            let lines = await model.lineHits(q)
            if !Task.isCancelled, !lines.isEmpty { hits = top + lines + last }
        }
    }

    private func pick(_ i: Int) {
        guard hits.indices.contains(i) else { return }
        if hits[i].past || !query.trimmingCharacters(in: .whitespaces).isEmpty, let path = hits[i].path { model.found(path) }
        model.go(hits[i].route)
    }

    private func move(_ d: Int) {
        index = max(0, min(hits.count - 1, index + d))
    }

    private var field: some View {
        TextField("find a note or a line", text: $query)
            .textFieldStyle(FieldStyle())
            .focused($typing)
            .autocorrectionDisabled()
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .submitLabel(.go)
            #endif
            .onSubmit {
                let q = query.trimmingCharacters(in: .whitespaces).lowercased()
                let stray = hits.indices.contains(index) && hits[index].route == .settings && !q.isEmpty && !model.settingsHit.label.lowercased().hasPrefix(q)
                if !stray { pick(index) }
            }
            .onKeyPress(.downArrow) {
                move(1)
                return .handled
            }
            .onKeyPress(.upArrow) {
                move(-1)
                return .handled
            }
            .onKeyPress(.escape) {
                model.finding = false
                return .handled
            }
    }

    private var list: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(hits.enumerated()), id: \.element.id) { i, hit in
                        HStack(spacing: 0) {
                            Button { pick(i) } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(hit.label).lineLimit(1)
                                    Text(hit.sub).font(.ui(12)).opacity(i == index ? 0.7 : 0.6).lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, Theme.s)
                                .padding(.horizontal, Theme.p)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            if hit.past, let path = hit.path {
                                Button {
                                    model.forget(path)
                                    refresh()
                                } label: {
                                    Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).opacity(0.6).frame(width: 32, height: 32)
                                        .hoverable().clipShape(Circle()).frame(width: 40, height: 40).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("remove from history")
                            }
                        }
                        .foregroundStyle(i == index ? Color.bg : Color.fg)
                        .hoverable(on: i == index)
                        .clipShape(RoundedRectangle(cornerRadius: Theme.box))
                    }
                }
                .padding(.horizontal, card ? Theme.p + margin : 0)
            }
            .frame(maxHeight: card ? .infinity : 400)
            .scrollDismissesKeyboard(.immediately)
            .onChange(of: index) { _, i in
                if hits.indices.contains(i) { proxy.scrollTo(hits[i].id) }
            }
        }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: Theme.s) {
            field
            list
            #if os(macOS)
            if !card {
                Text("\u{2318}K find \u{b7} \u{2318}\\ side pane \u{b7} \u{2318}< \u{2318}> day before, day after \u{b7} \u{2318}\u{21b5} tick a box \u{b7} \u{2318}Z undo, without end")
                    .font(.ui(12)).foregroundStyle(Color.dim).padding(.horizontal, Theme.p)
            }
            #endif
        }
        .padding(Theme.p)
    }

    var body: some View {
        Group {
            if card {
                list.topped { field.padding([.top, .horizontal], Theme.p).padding(.bottom, Theme.s) }
            } else {
                popover
            }
        }
        .onAppear {
            typing = true
            refresh()
        }
        .onChange(of: query) { refresh() }
    }
}

// Settings: the devices that are paired, and a few numbers.
private struct SettingsPage: View {
    @Environment(AppModel.self) private var model
    @State private var devices: [Device] = []
    @State private var failed = ""
    @State private var code: PairingCode?
    @State private var asking = false
    @State private var versions: Int64 = 0
    @State private var moving = false
    @State private var server = ""
    @State private var address = ""
    @State private var checking = false
    @State private var unreachable = ""
    @FocusState private var typing: Bool

    private func move() {
        let wanted = address
        checking = true
        unreachable = ""
        Task {
            let found = await API.probe(wanted)
            checking = false
            guard let found else {
                unreachable = String(localized: "no daybook server answers there")
                return
            }
            model.move(to: found)
            moving = false
            await load()
        }
    }

    private func load() async {
        versions = await model.versions()
        guard let api = model.api else { return }
        server = (try? await api.info())?.version ?? ""
        do {
            devices = try await api.devices()
            failed = ""
        } catch {
            failed = error is URLError ? String(localized: "the other devices show once the server answers again.") : error.localizedDescription
        }
    }

    private var listed: [Device] {
        let mine = model.identity?.name ?? ""
        let own = devices.first { $0.name == mine } ?? Device(name: mine, kind: "device", created: "", revoked: nil)
        return [own] + devices.filter { $0.name != mine }
    }

    private func detail(_ device: Device) -> String {
        if device.name == model.identity?.name {
            return [String(localized: "this one"), model.identity?.url ?? "", model.offline ?? String(localized: "in sync")].joined(separator: " \u{b7} ")
        }
        if device.revoked == true { return String(localized: "unpaired, no longer syncs") }
        return String(localized: "paired \(String(device.created.prefix(10)))")
    }

    private func section<Trailing: View, Content: View>(_ title: LocalizedStringKey, @ViewBuilder trailing: () -> Trailing = { EmptyView() }, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: Theme.s) {
            HStack {
                Text(title).font(.ui(18, bold: true))
                Spacer(minLength: 0)
                trailing()
            }
            .frame(minHeight: Theme.ctl)
            content()
        }
        .padding([.horizontal, .bottom], Theme.p)
        .padding(.top, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .boxed()
    }

    private func number(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Theme.s) {
            Text(label).foregroundStyle(Color.dim)
            Spacer(minLength: Theme.s)
            Text(value).font(.ui(15, bold: true)).monospacedDigit().lineLimit(1).truncationMode(.middle)
        }
    }

    private var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }

    var body: some View {
        let bytes = model.files.values.reduce(0, +)
        VStack(alignment: .leading, spacing: Theme.p) {
            if model.cloud { icloud } else { paired }
            section("statistics") {
                number("notes", model.files.count.formatted())
                number("storage", ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                if !model.cloud { number("versions", versions.formatted()) }
            }
            VStack(spacing: Theme.s) {
                Emblem().frame(width: 28, height: 28)
                Text(verbatim: "daybook \(version)").font(.ui(12))
            }
            .foregroundStyle(Color.dim)
            .contentShape(Rectangle())
            .onLongPressGesture { model.replay() }
            .accessibilityElement(children: .combine)
            .accessibilityAction(named: "show the introduction") { model.replay() }
            .frame(maxWidth: .infinity)
            .padding(.top, 40)
            HStack(spacing: 0) {
                Text("a project by ")
                Link(destination: URL(string: "https://amaranthstudio.com/")!) { Text(verbatim: "amaranth studio").underline() }
            }
            .font(.ui(12))
            .foregroundStyle(Color.dim)
            .tint(Color.dim)
            .frame(maxWidth: .infinity)
            .padding(.top, -Theme.s)
            .padding(.bottom, 40)
        }
        .task { await load() }
        .confirmationDialog(model.cloud ? "stop syncing with iCloud? the notes stay on this device and in iCloud." : "unpair this device? the notes stay on it.", isPresented: $asking, titleVisibility: .visible) {
            if model.cloud {
                Button("stop syncing", role: .destructive) { model.leaveCloud() }
            } else {
                Button("unpair", role: .destructive) { Task { await model.unpair() } }
            }
        }
    }

    private var lastSync: String { model.synced.map { $0.formatted(date: .omitted, time: .shortened) } ?? String(localized: "not yet") }

    private var icloud: some View {
        section("iCloud", trailing: {
            Button("stop") { asking = true }.buttonStyle(PillStyle(ghost: true)).padding(.trailing, -12)
        }) {
            number("status", model.offline ?? (model.synced == nil ? String(localized: "connecting") : String(localized: "online")))
            number("last sync", lastSync)
            if model.lost {
                Button("put them back in iCloud") { Task { await model.putBack() } }.buttonStyle(PillStyle())
            }
            Text("every device signed in to the same iCloud account can join: pick iCloud when daybook starts there.").font(.ui(12)).foregroundStyle(Color.dim)
        }
    }

    @ViewBuilder private var paired: some View {
        section("devices", trailing: {
            Button {
                Task {
                    let fresh = try? await model.api?.newCode()
                    withAnimation(Motion.quick) { code = fresh }
                }
            } label: { Icon(name: "plus") }
                .buttonStyle(PillStyle(ghost: true, icon: true))
                .padding(.trailing, -9)
                .accessibilityLabel("pair a device")
        }) {
            if let code {
                Text(code.code).font(.mono(30, bold: true)).textSelection(.enabled)
                Text("valid for \(code.minutes) minutes, for one device. enter it in daybook on that device, together with this address:")
                Text(model.identity?.url ?? "").font(.mono(13)).textSelection(.enabled).padding(.bottom, Theme.s)
            }
            ForEach(listed) { device in
                Rectangle().fill(Color.faint).frame(height: 1)
                HStack(spacing: Theme.s) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(device.name).foregroundStyle(device.revoked == true ? Color.dim : Color.fg)
                        Text(detail(device)).font(.ui(12)).foregroundStyle(Color.dim).lineLimit(2)
                    }
                    Spacer(minLength: 0)
                    if device.name == model.identity?.name {
                        Button("unpair") { asking = true }.buttonStyle(PillStyle(ghost: true)).padding(.trailing, -12)
                    } else {
                        Button(device.revoked == true ? "remove" : "unpair") {
                            Task {
                                try? await model.api?.revoke(device.name)
                                await load()
                            }
                        }
                        .buttonStyle(PillStyle(ghost: true)).padding(.trailing, -12)
                    }
                }
            }
            if !failed.isEmpty { Text(failed).foregroundStyle(Color.dim) }
        }
        section("server", trailing: {
            Button(moving ? "cancel" : "change") {
                moving.toggle()
                address = model.identity?.url ?? ""
                unreachable = ""
                typing = moving
            }
            .buttonStyle(PillStyle(ghost: true)).padding(.trailing, -12)
        }) {
            if moving {
                HStack(spacing: Theme.s) {
                    TextField("address", text: $address)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        .submitLabel(.done)
                        #endif
                        .focused($typing)
                        .onSubmit(move)
                    Button(checking ? "checking" : "save", action: move)
                        .buttonStyle(PillStyle())
                        .disabled(checking || address.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                Color.fg.frame(height: Theme.edge)
                Text(unreachable.isEmpty ? String(localized: "the same server at another address. notes and pairing stay.") : unreachable).font(.ui(12)).foregroundStyle(Color.dim)
            } else {
                number("address", model.identity?.url ?? "")
            }
            number("status", model.offline ?? String(localized: "online"))
            number("last sync", lastSync)
            number("version", server.isEmpty ? String(localized: "unknown") : server)
        }
    }
}

// The logo's blocks without their tile, in whatever colour the text around it has.
private struct Emblem: View {
    private static let blocks: [CGRect] = [
        CGRect(x: 14, y: 16, width: 8, height: 8), CGRect(x: 28, y: 16, width: 8, height: 8), CGRect(x: 42, y: 16, width: 8, height: 8),
        CGRect(x: 14, y: 30, width: 8, height: 8), CGRect(x: 28, y: 30, width: 22, height: 8), CGRect(x: 14, y: 44, width: 22, height: 5),
    ]

    var body: some View {
        Canvas { context, size in
            let scale = size.width / 36
            for block in Emblem.blocks {
                let rect = CGRect(x: (block.minX - 14) * scale, y: (block.minY - 14.5) * scale, width: block.width * scale, height: block.height * scale)
                context.fill(Path(roundedRect: rect, cornerRadius: 2 * scale), with: .foreground)
            }
        }
        .accessibilityHidden(true)
    }
}

#if os(macOS)
@MainActor
func pickFolder() -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = String(localized: "use this folder")
    return panel.runModal() == .OK ? panel.url : nil
}
#endif
