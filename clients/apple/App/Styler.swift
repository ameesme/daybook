import SwiftUI

extension NSAttributedString.Key {
    static let dbMark = NSAttributedString.Key("daybook.mark")
    static let dbBlock = NSAttributedString.Key("daybook.block")
    static let dbAbove = NSAttributedString.Key("daybook.above")
    static let dbBelow = NSAttributedString.Key("daybook.below")
    static let dbCode = NSAttributedString.Key("daybook.code")
    static let dbLink = NSAttributedString.Key("daybook.link")
}

struct LineKey: Equatable {
    var text: String
    var inCode: Bool
    var active: Bool
    var first: Bool
    var above: Bool
    var below: Bool
    var tokens: [Syntax.Token]
}

// Turns one line of Markdown into text attributes. Marks stay in the text; off the cursor's line they shrink to nothing.
struct Styler {
    var plain = false

    static let body: CGFloat = 16
    static let gutter: CGFloat = 26
    static let tab: CGFloat = 28
    static let gap = Theme.s
    private static let headings: [(size: CGFloat, ratio: CGFloat, before: CGFloat)] = [(30, 1.3, 0.5), (23, 1.35, 0.5), (18, 1.4, 0.5), (16, 1.4, 0.5), (16, 1.4, 0.5), (16, 1.4, 0.5)]

    #if os(macOS)
    private static let measure = NSLayoutManager()
    static func lineHeight(_ font: PFont) -> CGFloat { measure.defaultLineHeight(for: font) }
    #else
    static func lineHeight(_ font: PFont) -> CGFloat { font.lineHeight }
    #endif

    private static let hidden: [NSAttributedString.Key: Any] = [.font: Theme.font(0.1), .foregroundColor: PColor.clear, .kern: 0]

    // Where the typesetter puts the baseline of a line of body text, measured rather than assumed.
    static let baseline: CGFloat = {
        let storage = NSTextStorage(string: "x", attributes: Styler().typing), layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 1000, height: 1000))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        return layout.location(forGlyphAt: 0).y
    }()

    private func paragraph(_ font: PFont, size: CGFloat, ratio: CGFloat = 1.6, before: CGFloat = 0, head: CGFloat = 0, first: CGFloat = 0) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        let natural = Styler.lineHeight(font)
        p.minimumLineHeight = natural
        p.lineSpacing = max(0, size * ratio - natural)
        p.paragraphSpacingBefore = before
        p.headIndent = head
        p.firstLineHeadIndent = first
        p.defaultTabInterval = Styler.tab
        p.tabStops = []
        return p
    }

    var typing: [NSAttributedString.Key: Any] {
        if plain {
            let font = Theme.mono(14)
            return [.font: font, .foregroundColor: Theme.fg, .paragraphStyle: paragraph(font, size: 14)]
        }
        let font = Theme.font(Styler.body)
        return [.font: font, .foregroundColor: Theme.fg, .kern: -0.008 * Styler.body, .paragraphStyle: paragraph(font, size: Styler.body)]
    }

    private func indentWidth(_ line: NSString, _ count: Int) -> CGFloat {
        var w: CGFloat = 0
        let space = (" " as NSString).size(withAttributes: [.font: Theme.font(Styler.body)]).width
        for i in 0..<count {
            w = line.character(at: i) == 9 ? (floor(w / Styler.tab) + 1) * Styler.tab : w + space
        }
        return w
    }

    func apply(to ts: NSTextStorage, range: NSRange, line: NSString, key: LineKey) {
        dress(ts, range: range, line: line, key: key)
        guard key.above || key.below, let p = (ts.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
        if key.above {
            p.paragraphSpacingBefore += Styler.gap
            ts.addAttribute(.dbAbove, value: true, range: NSRange(location: range.location, length: 1))
        }
        if key.below {
            let quote = !key.inCode, ended = range.length > line.length
            if ended { p.paragraphSpacing = quote ? Styler.gap : 2 * Styler.gap }
            ts.addAttribute(.dbBelow, value: p.paragraphSpacing + (quote && ended ? p.lineSpacing : 0), range: NSRange(location: NSMaxRange(range) - 1, length: 1))
        }
        ts.addAttribute(.paragraphStyle, value: p, range: range)
    }

    private func dress(_ ts: NSTextStorage, range: NSRange, line: NSString, key: LineKey) {
        let style = Markdown.line(line, inCode: key.inCode, asIs: plain)
        let at = range.location
        func sub(_ r: NSRange) -> NSRange { NSRange(location: at + r.location, length: r.length) }
        func mark(_ r: NSRange) {
            guard r.length > 0 else { return }
            if key.active {
                ts.addAttributes([.foregroundColor: Theme.dim, .strikethroughStyle: 0, .underlineStyle: 0], range: sub(r))
            } else {
                ts.addAttributes(Styler.hidden, range: sub(r))
            }
        }

        var size = Styler.body
        var bold = false
        switch style.kind {
        case .asIs:
            ts.setAttributes(typing, range: range)
            return
        case .fence, .code:
            let font = Theme.mono(Styler.body * 0.86)
            if style.kind == .fence, !key.active {
                let p = NSMutableParagraphStyle()
                p.minimumLineHeight = key.inCode ? 0.1 : Theme.s
                p.maximumLineHeight = p.minimumLineHeight
                ts.setAttributes(Styler.hidden, range: range)
                ts.addAttributes([.paragraphStyle: p, .dbBlock: "code"], range: range)
                return
            }
            ts.setAttributes([.font: font, .foregroundColor: style.kind == .fence ? Theme.dim : Theme.fg, .paragraphStyle: paragraph(font, size: Styler.body, before: style.kind == .fence && !key.inCode && !key.first ? Theme.s : 0, head: Theme.s, first: Theme.s), .dbBlock: "code"], range: range)
            for token in key.tokens { ts.addAttribute(.foregroundColor, value: Theme.code(token.kind), range: sub(token.range)) }
            return
        case .heading(let level):
            let h = Styler.headings[level - 1]
            size = h.size
            bold = true
            let font = Theme.font(size, bold: true)
            ts.setAttributes([.font: font, .foregroundColor: Theme.fg, .kern: -0.025 * size, .paragraphStyle: paragraph(font, size: size, ratio: h.ratio, before: key.first ? 0 : h.before * size)], range: range)
            mark(style.marker)
        case .todo, .bullet:
            let font = Theme.font(size)
            let hang = indentWidth(line, style.indent) + Styler.gutter
            ts.setAttributes([.font: font, .foregroundColor: Theme.fg, .kern: -0.008 * size, .paragraphStyle: paragraph(font, size: size, head: hang)], range: range)
            if key.active {
                mark(style.marker)
                // The words stay where they are when the marks come out.
                let width = (line.substring(with: style.marker) as NSString).size(withAttributes: [.font: font, .kern: -0.008 * size]).width
                if width < Styler.gutter {
                    ts.addAttribute(.kern, value: Styler.gutter - width - 0.008 * size, range: sub(NSRange(location: NSMaxRange(style.marker) - 1, length: 1)))
                }
            } else {
                let m = sub(style.marker)
                var kind = "dot"
                if case .todo(let done) = style.kind {
                    kind = done ? "done" : "box"
                    if done, NSMaxRange(style.marker) < line.length {
                        let rest = NSRange(location: NSMaxRange(style.marker), length: line.length - NSMaxRange(style.marker))
                        ts.addAttributes([.foregroundColor: Theme.dim, .strikethroughStyle: NSUnderlineStyle.single.rawValue, .strikethroughColor: Theme.dim], range: sub(rest))
                    }
                }
                ts.addAttributes(Styler.hidden, range: m)
                ts.addAttribute(.dbMark, value: kind, range: m)
                ts.addAttribute(.kern, value: Styler.gutter, range: NSRange(location: NSMaxRange(m) - 1, length: 1))
            }
        case .quote:
            let font = Theme.font(size)
            ts.setAttributes([.font: font, .foregroundColor: Theme.dim, .kern: -0.008 * size, .paragraphStyle: paragraph(font, size: size, head: Theme.p, first: Theme.p), .dbBlock: "quote"], range: range)
            mark(style.marker)
        case .text:
            ts.setAttributes(typing, range: range)
        }

        for span in style.spans {
            let r = sub(span.range)
            switch span.style {
            case .mark: mark(span.range)
            case .code: ts.addAttributes([.font: Theme.mono(size * 0.86, bold: bold), .kern: 0, .dbCode: true], range: r)
            case .bold: ts.addAttribute(.font, value: Theme.font(size, bold: true), range: r)
            case .italic: ts.addAttribute(.font, value: Theme.font(size, bold: bold, italic: true), range: r)
            case .strike: ts.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .underline: ts.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: r)
            case .link(let href): ts.addAttributes([.underlineStyle: NSUnderlineStyle.single.rawValue, .dbLink: href], range: r)
            }
        }
    }
}

// Draws what the hidden marks stand for: a box for a to-do, a dot for a bullet, a bar for a quote, a band for code.
final class MarkLayoutManager: NSLayoutManager {
    private var context: CGContext? {
        #if os(macOS)
        return NSGraphicsContext.current?.cgContext
        #else
        return UIGraphicsGetCurrentContext()
        #endif
    }

    // An item with nothing written yet has only hidden marks, which put its baseline at the foot of the line.
    private func slot(_ mark: NSRange) -> CGRect {
        let g = glyphIndexForCharacter(at: mark.location)
        let frag = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        let loc = location(forGlyphAt: g)
        var ends = 0
        ((textStorage?.string ?? "") as NSString).getLineStart(nil, end: nil, contentsEnd: &ends, for: mark)
        let base = NSMaxRange(mark) >= ends ? min(loc.y, Styler.baseline) : loc.y
        return CGRect(x: frag.minX + loc.x, y: frag.minY + base - Theme.font(Styler.body).capHeight / 2 - 9, width: 18, height: 18)
    }

    func markIndex(at p: CGPoint, in container: NSTextContainer) -> Int? {
        guard let ts = textStorage, ts.length > 0 else { return nil }
        let g = glyphIndex(for: p, in: container)
        let frag = lineFragmentRect(forGlyphAt: g, effectiveRange: nil)
        guard frag.minY <= p.y, p.y <= frag.maxY else { return nil }
        let line = (ts.string as NSString).lineRange(for: NSRange(location: characterIndexForGlyph(at: g), length: 0))
        var found: Int?
        ts.enumerateAttribute(.dbMark, in: line) { value, range, stop in
            guard let kind = value as? String else { return }
            let box = slot(range).insetBy(dx: -8, dy: -8)
            if kind != "dot", box.contains(p) { found = range.location }
            stop.pointee = true
        }
        return found
    }

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: CGPoint) {
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
        guard let ts = textStorage, let ctx = context, glyphsToShow.length > 0 else { return }
        let chars = characterRange(forGlyphRange: glyphsToShow, actualGlyphRange: nil)
        ts.enumerateAttribute(.dbBlock, in: chars) { value, range, _ in
            guard let kind = value as? String else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { whole, _, container, held, _ in
                var rect = whole
                let part = self.characterRange(forGlyphRange: held, actualGlyphRange: nil)
                if ts.attribute(.dbAbove, at: part.location, effectiveRange: nil) != nil {
                    rect.origin.y += Styler.gap
                    rect.size.height -= Styler.gap
                }
                if let below = ts.attribute(.dbBelow, at: NSMaxRange(part) - 1, effectiveRange: nil) as? CGFloat { rect.size.height -= below }
                if kind == "quote" {
                    ctx.setFillColor(Theme.fg.cgColor)
                    ctx.fill(CGRect(x: origin.x, y: origin.y + rect.minY, width: 3, height: rect.height))
                } else {
                    ctx.setFillColor(Theme.tint.cgColor)
                    ctx.fill(CGRect(x: origin.x, y: origin.y + rect.minY, width: container.size.width, height: rect.height))
                }
            }
        }
        ts.enumerateAttribute(.dbCode, in: chars) { value, range, _ in
            guard value != nil, let font = ts.attribute(.font, at: min(range.location + 1, NSMaxRange(range) - 1), effectiveRange: nil) as? PFont else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            enumerateLineFragments(forGlyphRange: glyphs) { frag, _, container, held, _ in
                let part = NSIntersectionRange(glyphs, held)
                guard part.length > 0 else { return }
                let across = self.boundingRect(forGlyphRange: part, in: container)
                let base = frag.minY + self.location(forGlyphAt: part.location).y
                let rect = CGRect(x: origin.x + across.minX, y: origin.y + base - font.ascender, width: across.width, height: font.ascender - font.descender).insetBy(dx: -2, dy: -1)
                ctx.setFillColor(Theme.tint.cgColor)
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: Theme.mark, cornerHeight: Theme.mark, transform: nil))
                ctx.fillPath()
            }
        }
        ts.enumerateAttribute(.dbMark, in: chars) { value, range, _ in
            guard let kind = value as? String else { return }
            let box = slot(range).offsetBy(dx: origin.x, dy: origin.y)
            ctx.setFillColor(Theme.fg.cgColor)
            ctx.setStrokeColor(Theme.fg.cgColor)
            ctx.setLineWidth(Theme.edge)
            switch kind {
            case "dot":
                ctx.fillEllipse(in: CGRect(x: box.midX - 2.5, y: box.midY - 2.5, width: 5, height: 5))
            case "done":
                ctx.addPath(CGPath(roundedRect: box, cornerWidth: Theme.mark, cornerHeight: Theme.mark, transform: nil))
                ctx.fillPath()
                ctx.setStrokeColor(Theme.bg.cgColor)
                ctx.setLineWidth(2)
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)
                ctx.move(to: CGPoint(x: box.minX + 4.5, y: box.minY + 9.5))
                ctx.addLine(to: CGPoint(x: box.minX + 7.5, y: box.minY + 12.5))
                ctx.addLine(to: CGPoint(x: box.minX + 13.5, y: box.minY + 5.5))
                ctx.strokePath()
            default:
                let inner = box.insetBy(dx: Theme.edge / 2, dy: Theme.edge / 2)
                ctx.addPath(CGPath(roundedRect: inner, cornerWidth: Theme.mark - 0.75, cornerHeight: Theme.mark - 0.75, transform: nil))
                ctx.strokePath()
            }
        }
    }
}
