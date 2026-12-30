import SwiftUI

private func ramp(_ t: Double, _ from: Double, _ over: Double = 0.4) -> Double {
    let x = min(max((t - from) / over, 0), 1)
    return 1 - pow(1 - x, 3)
}

// The first thing anyone sees: the icon putting itself together, then what daybook does in three slides.
struct Intro: View {
    var splash = true
    let start: () -> Void

    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.accessibilityVoiceOverEnabled) private var spoken
    @State private var shown = false
    @State private var lit = 0
    @State private var landed = false
    @State private var page: Int? = 0
    @State private var led = 0
    @State private var steered = false

    private var current: Int { page ?? 0 }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if landed {
                    VStack(spacing: 0) {
                        slides.padding(.top, Theme.p)
                        dots
                        Button("get started") {
                            steered = true
                            start()
                        }
                        .buttonStyle(BigButton())
                        .padding(.horizontal, Theme.p)
                        .frame(maxWidth: 520)
                        .padding(.top, Theme.s)
                        .padding(.bottom, Theme.p)
                    }
                    .transition(Motion(still: still).slide(y: 16))
                }
                if !landed {
                    Mark(lit: lit)
                        .scaleEffect(shown || still ? 1 : 0.8)
                        .opacity(shown ? 1 : 0)
                        .transition(still ? .opacity : .opacity.combined(with: .scale(scale: 0.8)))
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .task { await open() }
        .task(id: [landed ? 1 : 0, current, steered ? 1 : 0]) { await lead() }
        .onChange(of: page) { _, now in
            if now != led { steered = true }
        }
    }

    private var slides: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 0) {
                ForEach(Slide.all.indices, id: \.self) { i in
                    SlideView(slide: Slide.all[i], playing: current == i)
                        .containerRelativeFrame(.horizontal)
                        .id(i)
                }
            }
            .scrollTargetLayout()
        }
        .scrollTargetBehavior(.paging)
        .scrollPosition(id: $page)
        .scrollIndicators(.hidden)
    }

    private var dots: some View {
        HStack(spacing: 0) {
            ForEach(Slide.all.indices, id: \.self) { i in
                Button {
                    withAnimation(still ? nil : .easeInOut(duration: 0.4)) { page = i }
                } label: {
                    Hovering { hover in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(i == current ? Color.fg : hover ? Color.dim : Color.clear)
                            .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.fg, lineWidth: Theme.edge))
                            .frame(width: i == current ? 22 : 8, height: 8)
                            .padding(.horizontal, 4)
                            .frame(height: 44)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("slide \(i + 1) of \(Slide.all.count)")
                .accessibilityAddTraits(i == current ? .isSelected : [])
            }
        }
        .animation(Motion.quick, value: current)
    }

    private func open() async {
        guard splash, !landed else {
            landed = true
            return
        }
        do {
            try await Task.sleep(for: .seconds(0.15))
            withAnimation(.easeOut(duration: 0.3)) { shown = true }
            for i in 1...6 {
                try await Task.sleep(for: .seconds(0.1))
                lit = i
            }
            try await Task.sleep(for: .seconds(0.9))
            withAnimation(.easeInOut(duration: 0.45)) { landed = true }
        } catch {}
    }

    // Goes to the next slide by itself, until someone takes over.
    private func lead() async {
        guard landed, !steered, !still, !spoken, current < Slide.all.count - 1 else { return }
        do { try await Task.sleep(for: .seconds(Slide.all[current].length + 1.2)) } catch { return }
        led = current + 1
        withAnimation(.easeInOut(duration: 0.6)) { page = led }
    }
}

private struct Slide {
    enum Art { case note, sync, home }

    let art: Art
    let title: String
    let line: String
    let length: Double

    static let all = [
        Slide(art: .note, title: String(localized: "make daily notes"), line: String(localized: "a fresh page every day, in plain markdown"), length: 5),
        Slide(art: .sync, title: String(localized: "reliably in sync"), line: String(localized: "across your iPhone, iPad and Mac"), length: 1.8),
        Slide(art: .home, title: String(localized: "self hosted or iCloud"), line: String(localized: "a safe place for your notes"), length: 1.5),
    ]
}

private struct SlideView: View {
    let slide: Slide
    let playing: Bool

    var body: some View {
        GeometryReader { geo in
            let flat = geo.size.height < 320
            let room = flat ? CGSize(width: geo.size.width / 2, height: geo.size.height) : CGSize(width: geo.size.width - 48, height: geo.size.height - 130)
            let scale = max(0.3, min(room.width / Canvas.size.width, room.height / Canvas.size.height, 1.8))
            let layout = flat ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 32))
            layout {
                Played(length: slide.length, playing: playing) { t in
                    Group {
                        switch slide.art {
                        case .note: NoteArt(t: t)
                        case .sync: SyncArt(t: t)
                        case .home: HomeArt(t: t)
                        }
                    }
                    .frame(width: Canvas.size.width, height: Canvas.size.height)
                }
                .scaleEffect(scale)
                .frame(width: Canvas.size.width * scale, height: Canvas.size.height * scale)
                .accessibilityHidden(true)
                VStack(alignment: flat ? .leading : .center, spacing: 10) {
                    Text(slide.title).font(.ui(30, bold: true)).kerning(-1)
                    Text(slide.line).font(.ui(17)).foregroundStyle(Color.dim)
                }
                .multilineTextAlignment(flat ? .leading : .center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .combine)
            }
            .padding(.horizontal, Theme.p)
            .frame(width: geo.size.width, height: geo.size.height)
        }
    }

    private enum Canvas { static let size = CGSize(width: 300, height: 250) }
}

// Hands a drawing the seconds since its slide came up. With Reduce Motion it only ever gets the last frame.
private struct Played<Art: View>: View {
    let length: Double
    let playing: Bool
    @ViewBuilder let art: (Double) -> Art

    @Environment(\.accessibilityReduceMotion) private var still
    @State private var began: Date?
    @State private var ended = false

    var body: some View {
        Group {
            if let began, !ended, !still {
                TimelineView(.animation) { now in
                    art(min(max(now.date.timeIntervalSince(began), 0), length))
                }
            } else {
                art(still || ended ? length : 0)
            }
        }
        .task(id: playing) {
            do {
                if playing {
                    began = .now
                    ended = false
                    try await Task.sleep(for: .seconds(length))
                    ended = true
                } else {
                    try await Task.sleep(for: .seconds(0.7))
                    began = nil
                    ended = false
                }
            } catch {}
        }
    }
}

private struct Tick: View {
    var age: Double
    var size: CGFloat
    var ink = Color.fg
    var paper = Color.bg
    var edge = Theme.edge

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.28)
            .fill(paper)
            .overlay(RoundedRectangle(cornerRadius: size * 0.28).fill(ink).opacity(fade))
            .overlay(RoundedRectangle(cornerRadius: size * 0.28).strokeBorder(ink, lineWidth: edge))
            .overlay {
                Path { p in
                    p.move(to: CGPoint(x: size * 0.27, y: size * 0.52))
                    p.addLine(to: CGPoint(x: size * 0.44, y: size * 0.69))
                    p.addLine(to: CGPoint(x: size * 0.74, y: size * 0.33))
                }
                .stroke(paper, style: StrokeStyle(lineWidth: size * 0.12, lineCap: .round, lineJoin: .round))
                .opacity(fade)
            }
            .frame(width: size, height: size)
            .scaleEffect(1 - 0.14 * dip)
    }

    private var fade: Double { min(max(age / 0.16, 0), 1) }
    private var dip: Double { sin(min(max(age / 0.24, 0), 1) * .pi) }
}

// Types a note the way the editor shows it: marks are there on the line being written and gone after it.
private struct NoteArt: View {
    let t: Double

    private struct Piece {
        let text: String
        var mark = false
        var bold = false
    }

    private struct Line {
        let pieces: [Piece]
        var size: CGFloat = 18
        var todo = false
        var count: Int { pieces.reduce(0) { $0 + $1.text.count } }
    }

    private static let weekday: String = {
        let format = DateFormatter()
        format.dateFormat = "cccc"
        return AppModel.styled(format.string(from: Date()))
    }()

    private static let lines = [
        Line(pieces: [Piece(text: "# ", mark: true, bold: true), Piece(text: weekday, bold: true)], size: 30),
        Line(pieces: [Piece(text: "- [ ] ", mark: true), Piece(text: String(localized: "call mum"))], todo: true),
        Line(pieces: [Piece(text: "- [ ] ", mark: true), Piece(text: String(localized: "buy film"))], todo: true),
        Line(pieces: [Piece(text: String(localized: "off to a ")), Piece(text: "**", mark: true), Piece(text: String(localized: "good"), bold: true), Piece(text: "**", mark: true), Piece(text: String(localized: " start"))]),
    ]

    private static let key = 0.048
    private static let starts: [Double] = lines.reduce(into: [0.4]) { $0.append($0.last! + Double($1.count) * key + 0.22) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(NoteArt.lines.indices, id: \.self) { i in
                row(i).frame(height: i == 0 ? 38 : 24, alignment: .leading)
            }
        }
        .padding(22)
        .frame(width: 252, height: 212, alignment: .topLeading)
        .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(Color.fg, lineWidth: 2))
    }

    private func row(_ i: Int) -> some View {
        let line = NoteArt.lines[i]
        let from = NoteArt.starts[i], until = NoteArt.starts[i + 1]
        let typed = min(max(Int((t - from) / NoteArt.key), 0), line.count)
        let active = t < until && (t >= from || i == 0)
        let age = i == 1 ? t - NoteArt.starts[4] - 0.4 : -1
        let done = age > 0
        return HStack(spacing: 0) {
            if line.todo, t >= until {
                Tick(age: age, size: 18).padding(.trailing, 9)
            }
            words(line, typed, marks: active, done: done)
            if active {
                Color.fg.frame(width: 2, height: line.size * 1.1)
            }
        }
        .fixedSize()
    }

    private func words(_ line: Line, _ typed: Int, marks: Bool, done: Bool) -> Text {
        var left = typed
        return line.pieces.reduce(Text(verbatim: "")) { sum, piece in
            let part = String(piece.text.prefix(max(left, 0)))
            left -= piece.text.count
            if piece.mark, !marks { return sum }
            return sum + Text(verbatim: part).font(.ui(line.size, bold: piece.bold)).foregroundColor(piece.mark || done ? .dim : .fg).strikethrough(done)
        }
    }
}

// A box ticked on the phone, and right after it on the other two.
private struct SyncArt: View {
    let t: Double

    var body: some View {
        HStack(alignment: .bottom, spacing: 12) {
            device(0, width: 42, height: 78, box: 21)
            device(1, width: 69, height: 99, box: 30)
            VStack(spacing: 4) {
                device(2, width: 81, height: 62, box: 30)
                Capsule().fill(Color.fg).frame(width: 96, height: 7)
            }
        }
    }

    private func device(_ i: Int, width: CGFloat, height: CGFloat, box: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: 11)
            .fill(Color.fg)
            .overlay {
                Tick(age: t - [0.5, 0.8, 0.95][i], size: box, ink: .bg, paper: .fg, edge: 2.5)
            }
            .frame(width: width, height: height)
            .opacity(ramp(t, Double(i) * 0.06, 0.2))
    }
}

// The icon gets a roof, which makes it a house.
private struct HomeArt: View {
    let t: Double

    var body: some View {
        ZStack {
            Color.clear
            Mark(lit: min(max(Int((t - 0.65) / 0.07), 0), 6), size: 116)
                .opacity(ramp(t, 0, 0.2))
                .position(x: 150, y: 160)
            ZStack {
                roof.fill(Color.fg)
                roof.stroke(Color.fg, style: StrokeStyle(lineWidth: 16, lineJoin: .round))
            }
            .compositingGroup()
            .offset(y: -80 * (1 - fall * fall) + spring)
            .opacity(min(fall * 3, 1))
        }
    }

    private var fall: Double { min(max((t - 0.3) / 0.25, 0), 1) }
    private var spring: Double {
        let since = max(t - 0.55, 0)
        return 9 * exp(-9 * since) * sin(since * 2 * .pi / 0.22)
    }

    private var roof: Path {
        Path { p in
            p.move(to: CGPoint(x: 150, y: 42))
            p.addLine(to: CGPoint(x: 200, y: 85))
            p.addLine(to: CGPoint(x: 100, y: 85))
            p.closeSubpath()
        }
    }
}
