import SwiftUI

#if os(macOS)
import AppKit
typealias PColor = NSColor
typealias PFont = NSFont
#else
import UIKit
typealias PColor = UIColor
typealias PFont = UIFont
#endif

enum Theme {
    static let box: CGFloat = 12
    static let mark: CGFloat = 5
    static let s: CGFloat = 8
    static let p: CGFloat = 16
    static let ctl: CGFloat = 32
    static let col: CGFloat = 720
    static let edge: CGFloat = 1.5

    static func dynamic(_ light: PColor, _ dark: PColor) -> PColor {
        #if os(macOS)
        return NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
        #else
        return UIColor { $0.userInterfaceStyle == .dark ? dark : light }
        #endif
    }

    private static func gray(_ v: CGFloat, _ a: CGFloat = 1) -> PColor { PColor(white: v / 255, alpha: a) }

    static let bg = dynamic(gray(0xdd), gray(0x1a))
    static let fg = dynamic(gray(0), gray(0xdd))
    static let dim = dynamic(gray(0, 0.53), gray(0xdd, 0.6))
    static let faint = dynamic(gray(0, 0.13), gray(0xdd, 0.2))
    static let tint = dynamic(gray(0, 0.07), gray(0xdd, 0.08))
    static let selection = dynamic(gray(0, 0.17), gray(0xdd, 0.2))

    private static func rgb(_ v: Int) -> PColor { PColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1) }

    static func code(_ kind: Syntax.Kind) -> PColor {
        switch kind {
        case .keyword: return keyword
        case .key: return key
        case .string: return string
        case .number: return number
        case .comment: return dim
        }
    }

    private static let keyword = dynamic(rgb(0x7a1fa2), rgb(0xc9a0f0))
    private static let key = dynamic(rgb(0x0f4a94), rgb(0x8ab8f5))
    private static let string = dynamic(rgb(0x1f5a1a), rgb(0x9fce8a))
    private static let number = dynamic(rgb(0x8a3a00), rgb(0xf0b070))

    private static let montreal = PFont(name: "PPNeueMontreal-Book", size: 12) != nil

    static func font(_ size: CGFloat, bold: Bool = false, italic: Bool = false) -> PFont {
        let name: String
        if montreal {
            name = bold && italic ? "PPNeueMontreal-SemiBoldItalic" : bold ? "PPNeueMontreal-Bold" : italic ? "PPNeueMontreal-Italic" : "PPNeueMontreal-Book"
        } else {
            name = bold && italic ? "HelveticaNeue-BoldItalic" : bold ? "HelveticaNeue-Bold" : italic ? "HelveticaNeue-Italic" : "HelveticaNeue"
        }
        return PFont(name: name, size: size) ?? .systemFont(ofSize: size, weight: bold ? .bold : .regular)
    }

    static func mono(_ size: CGFloat, bold: Bool = false) -> PFont {
        .monospacedSystemFont(ofSize: size, weight: bold ? .bold : .regular)
    }
}

extension Color {
    static let bg = Color(Theme.bg)
    static let fg = Color(Theme.fg)
    static let dim = Color(Theme.dim)
    static let faint = Color(Theme.faint)
    static let tint = Color(Theme.tint)
}

extension Font {
    static func ui(_ size: CGFloat, bold: Bool = false) -> Font { Font(Theme.font(size, bold: bold) as CTFont) }
    static func mono(_ size: CGFloat, bold: Bool = false) -> Font { Font(Theme.mono(size, bold: bold) as CTFont) }
}

extension View {
    func boxed(edge: Bool = true) -> some View {
        background(Color.bg)
            .clipShape(RoundedRectangle(cornerRadius: Theme.box))
            .overlay(RoundedRectangle(cornerRadius: Theme.box).strokeBorder(Color.fg, lineWidth: Theme.edge).opacity(edge ? 1 : 0))
    }
}

extension EnvironmentValues {
    // The room a page keeps free beside it; on a phone the page itself runs to the edges, so that it can pass under the bars.
    @Entry var margin: CGFloat = 0
}

// What the bars are made of: the page shows through, blurred, and with nothing under it a bar is exactly the page's own colour.
struct Surface: View {
    var body: some View {
        #if os(iOS)
        Blur().overlay(Color.bg.opacity(0.6))
        #else
        // The edges fade within the room beside the words, so the blur does not stop dead at the tabs.
        Blur().overlay(Color.bg.opacity(0.85))
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: Theme.p)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: Theme.p)
                }
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Theme.p)
                }
            }
            .padding(.bottom, -Theme.s)
        #endif
    }
}

#if os(iOS)
private struct Blur: UIViewRepresentable {
    func makeUIView(context: Context) -> Glass { Glass(effect: UIBlurEffect(style: .regular)) }
    func updateUIView(_ view: Glass, context: Context) {}

    // The first layer blurs; the ones over it only tint, which would set the bars apart from the page.
    final class Glass: UIVisualEffectView {
        override func layoutSubviews() {
            super.layoutSubviews()
            guard subviews.first.map({ String(describing: type(of: $0)).contains("Backdrop") }) == true else { return }
            for view in subviews.dropFirst() where view !== contentView { view.isHidden = true }
        }
    }
}
#else
private struct Blur: NSViewRepresentable {
    func makeNSView(context: Context) -> Glass {
        let view = Glass()
        view.material = .underWindowBackground
        view.blendingMode = .withinWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: Glass, context: Context) {}

    // One layer blurs; the others only tint, which would set the bars apart from the page.
    final class Glass: NSVisualEffectView {
        override func updateLayer() {
            super.updateLayer()
            plain()
        }

        override func layout() {
            super.layout()
            plain()
        }

        private func plain() {
            let all = layer?.sublayers?.flatMap { $0.sublayers ?? [] } ?? []
            func blurs(_ each: CALayer) -> Bool { String(describing: type(of: each)).contains("Backdrop") }
            // Without the layer that blurs, hiding the rest would leave the header see-through.
            guard all.contains(where: blurs) else { return }
            for each in all where !blurs(each) { each.isHidden = true }
        }
    }
}
#endif

private extension View {
    // macOS 14 cannot tell, so there the bar always shows.
    @ViewBuilder func scrolledUnder(_ tell: @escaping (Bool) -> Void) -> some View {
        if #available(macOS 15, *) {
            onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 1 } action: { tell($1) }
        } else {
            onAppear { tell(true) }
        }
    }
}

private extension View {
    // The bars bring their own blur; the system would draw a line under them.
    @ViewBuilder func plainEdges() -> some View {
        #if os(macOS)
        background(Unpocket())
        #else
        if #available(iOS 26, *) { scrollEdgeEffectHidden(true, for: .all) } else { self }
        #endif
    }
}

#if os(macOS)
extension NSView {
    // The scrolling page that lies where this view does; SwiftUI keeps the two apart.
    func pageHere() -> NSScrollView? {
        let here = convert(bounds, to: nil)
        func find(in view: NSView) -> NSScrollView? {
            if let page = view as? NSScrollView {
                let there = page.convert(page.bounds, to: nil)
                if abs(there.midX - here.midX) < 2, abs(there.width - here.width) < 2, there.intersects(here) { return page }
            }
            for sub in view.subviews { if let page = find(in: sub) { return page } }
            return nil
        }
        return window?.contentView.flatMap(find)
    }
}

// Lies behind a scrolling page, which it finds by its place.
private struct Unpocket: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Finder() }
    func updateNSView(_ view: NSView, context: Context) {}

    private final class Finder: NSView {
        private weak var page: NSScrollView?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self)
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(tidy), name: NSWindow.didUpdateNotification, object: window)
            // The window only reports an update on an event, and a page can also come up without one.
            for wait in [0, 0.05, 0.2, 0.5] { DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in self?.tidy() } }
        }

        @objc private func tidy() {
            if page?.window == nil { page = pageHere() }
            Pocket.hide(in: page)
        }
    }
}
#endif

private struct Topped<Bar: View>: ViewModifier {
    @Environment(\.margin) private var margin
    @State private var over = false
    @ViewBuilder let bar: Bar

    func body(content: Content) -> some View {
        content
            .scrolledUnder { over = $0 }
            .safeAreaInset(edge: .top, spacing: 0) {
                bar
                    .padding([.top, .horizontal], margin)
                    #if os(macOS)
                    .padding(.top, -Theme.s)
                    #endif
                    .frame(maxWidth: .infinity)
                    .background { Surface().ignoresSafeArea(edges: .top).opacity(over ? 1 : 0).animation(.easeOut(duration: 0.15), value: over) }
            }
            .plainEdges()
    }
}

extension View {
    // A heading that stays put while the page scrolls away under it.
    func topped<Bar: View>(@ViewBuilder _ bar: () -> Bar) -> some View { modifier(Topped(bar: bar)) }
}

// Tells its content whether a pointer is over it. Touches never count.
struct Hovering<Content: View>: View {
    @ViewBuilder let content: (Bool) -> Content
    @State private var hover = false

    var body: some View {
        content(hover)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: hover)
            .onHover { hover = $0 }
    }
}

extension View {
    // The background of a button or row: solid when it is on, a light tint under the pointer.
    func hoverable(on: Bool = false, off: Bool = false) -> some View {
        Hovering { hover in background(on ? Color.fg : hover && !off ? Color.tint : Color.clear) }
    }
}

struct PillStyle: ButtonStyle {
    var ghost = false
    var icon = false
    var on = false
    var size: CGFloat = Theme.ctl

    func makeBody(configuration: Configuration) -> some View {
        PillBody(style: self, configuration: configuration)
    }

    private struct PillBody: View {
        let style: PillStyle
        let configuration: Configuration
        @State private var hover = false

        var body: some View {
            let filled = !style.ghost || style.on
            configuration.label
                .font(.ui(15, bold: true))
                .lineLimit(1)
                .padding(.horizontal, style.icon ? 0 : style.ghost ? 12 : Theme.p)
                .frame(width: style.icon ? style.size : nil, height: style.size)
                .foregroundStyle(filled ? Color.bg : Color.fg)
                .background(filled ? Color.fg : hover || configuration.isPressed ? Color.tint : Color.clear)
                .clipShape(Capsule())
                .contentShape(Capsule())
                .opacity(!filled ? 1 : configuration.isPressed ? 0.7 : hover && !style.on ? 0.85 : 1)
                .animation(.easeOut(duration: 0.12), value: hover)
                .animation(.easeOut(duration: 0.15), value: style.on)
                .onHover { hover = $0 }
        }
    }
}

struct FieldStyle: TextFieldStyle {
    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(.ui(17))
            .padding(.horizontal, Theme.p)
            .frame(height: 40)
            .overlay(RoundedRectangle(cornerRadius: Theme.box).strokeBorder(Color.fg, lineWidth: Theme.edge))
    }
}

// Movement for views that come and go. With Reduce Motion switched on they only fade.
struct Motion {
    var still: Bool

    static let quick = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.26)
    // The spring the system keyboard rides in on, so what makes room for it moves with it.
    static let keys = Animation.interpolatingSpring(mass: 3, stiffness: 1000, damping: 500, initialVelocity: 0)

    func slide(x: CGFloat = 0, y: CGFloat = 0) -> AnyTransition {
        still ? .opacity : .opacity.combined(with: .offset(x: x, y: y))
    }

    func edge(_ edge: Edge) -> AnyTransition {
        still ? .opacity : .opacity.combined(with: .move(edge: edge))
    }
}

struct Icon: View {
    let name: String
    var size: CGFloat = 17

    var body: some View {
        Image(systemName: name).font(.system(size: size, weight: .medium))
    }
}
