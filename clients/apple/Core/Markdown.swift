import Foundation

enum LineKind: Equatable {
    case asIs
    case fence
    case code
    case heading(Int)
    case todo(done: Bool)
    case bullet
    case quote
    case text
}

enum SpanStyle: Equatable {
    case mark
    case code
    case bold
    case italic
    case strike
    case underline
    case link(String)
}

struct Span: Equatable {
    var range: NSRange
    var style: SpanStyle
}

struct LineStyle: Equatable {
    var kind: LineKind
    var indent = 0
    var marker = NSRange(location: 0, length: 0)
    var spans: [Span] = []
}

enum Markdown {
    static let todo = Rx(#"^(\s*)([-*+]) \[([ xX])\]( .*|)$"#)
    static let fence = Rx(#"^\s*(```|~~~)"#)
    static let heading = Rx(#"^(#{1,6}\s+)(.*)$"#)
    static let bullet = Rx(#"^(\s*)([-*+] )(.*)$"#)
    static let quote = Rx(#"^(\s*>+ ?)(.*)$"#)
    static let inlineRx = Rx(#"(`[^`\n]+`)|(\*\*[^*\n]+?\*\*)|(~~[^~\n]+?~~)|(<u>[^<\n]+</u>)|(\[[^\]\n]+\]\([^)\s]+\))|(https?://[^\s<>)\]]+)|(\*[^*\s](?:[^*\n]*[^*\s])?\*|(?<!\w)_[^_\s](?:[^_\n]*[^_\s])?_(?!\w))"#)

    static func isFence(_ line: NSString) -> Bool { fence.first(line) != nil }

    static func inline(_ line: NSString, from start: Int) -> [Span] {
        var out: [Span] = []
        let range = NSRange(location: start, length: line.length - start)
        func wrap(_ r: NSRange, _ open: Int, _ close: Int, _ style: SpanStyle) {
            out.append(Span(range: r, style: style))
            out.append(Span(range: NSRange(location: r.location, length: open), style: .mark))
            out.append(Span(range: NSRange(location: NSMaxRange(r) - close, length: close), style: .mark))
        }
        for m in inlineRx.all(line, in: range) {
            let r = m.range
            if m.range(at: 1).location != NSNotFound {
                wrap(r, 1, 1, .code)
            } else if m.range(at: 2).location != NSNotFound {
                wrap(r, 2, 2, .bold)
            } else if m.range(at: 3).location != NSNotFound {
                wrap(r, 2, 2, .strike)
            } else if m.range(at: 4).location != NSNotFound {
                wrap(r, 3, 4, .underline)
            } else if m.range(at: 5).location != NSNotFound {
                let t = line.substring(with: r) as NSString
                let i = t.range(of: "](", options: .literal).location
                let href = t.substring(with: NSRange(location: i + 2, length: t.length - i - 3))
                out.append(Span(range: NSRange(location: r.location + 1, length: i - 1), style: .link(href)))
                out.append(Span(range: NSRange(location: r.location, length: 1), style: .mark))
                out.append(Span(range: NSRange(location: r.location + i, length: r.length - i), style: .mark))
            } else if m.range(at: 6).location != NSNotFound {
                out.append(Span(range: r, style: .link(line.substring(with: r))))
            } else {
                wrap(r, 1, 1, .italic)
            }
        }
        return out
    }

    static func line(_ l: NSString, inCode: Bool, asIs: Bool) -> LineStyle {
        if asIs { return LineStyle(kind: .asIs) }
        if isFence(l) { return LineStyle(kind: .fence) }
        if inCode { return LineStyle(kind: .code) }
        if let m = heading.first(l) {
            let mark = m.range(at: 1)
            let level = min(6, l.substring(with: mark).prefix { $0 == "#" }.count)
            return LineStyle(kind: .heading(level), marker: mark, spans: inline(l, from: mark.length))
        }
        if let m = todo.first(l) {
            let indent = m.range(at: 1).length, rest = m.range(at: 4)
            let done = l.substring(with: m.range(at: 3)) != " "
            let marker = NSRange(location: indent, length: 5 + (rest.length > 0 ? 1 : 0))
            return LineStyle(kind: .todo(done: done), indent: indent, marker: marker, spans: inline(l, from: NSMaxRange(marker)))
        }
        if let m = bullet.first(l) {
            let indent = m.range(at: 1).length
            let marker = NSRange(location: indent, length: 2)
            return LineStyle(kind: .bullet, indent: indent, marker: marker, spans: inline(l, from: NSMaxRange(marker)))
        }
        if let m = quote.first(l) {
            let mark = m.range(at: 1)
            return LineStyle(kind: .quote, marker: mark, spans: inline(l, from: mark.length))
        }
        return LineStyle(kind: .text, spans: inline(l, from: 0))
    }

    struct Line: Equatable {
        var text: String
        var inCode: Bool
        var fence = false
        var above = false
        var below = false
        var tokens: [Syntax.Token] = []
    }

    static func lines(_ text: String, asIs: Bool) -> [Line] {
        var code = false, language: Syntax.Language?, open: Syntax.Open?
        var out = text.components(separatedBy: "\n").map { l in
            let fence = !asIs && isFence(l as NSString)
            var line = Line(text: l, inCode: code, fence: fence)
            if fence {
                code.toggle()
                language = code ? Syntax.language(fence: l) : nil
                open = nil
            } else if let language {
                (line.tokens, open) = Syntax.scan(l, language, open: open)
            }
            return line
        }
        if asIs { return out }
        let quotes = out.map { !$0.fence && !$0.inCode && quote.first($0.text as NSString) != nil }
        for i in out.indices.dropFirst() {
            let closed = out[i - 1].fence && out[i - 1].inCode || quotes[i - 1] && !quotes[i]
            let opens = out[i].fence && !out[i].inCode || quotes[i] && !quotes[i - 1]
            out[i - 1].below = closed
            out[i].above = opens && !closed
        }
        if quotes.last == true { out[out.count - 1].below = true }
        return out
    }

    // The fences of every code block the selected lines touch.
    static func openFences(_ lines: [Line], selected: ClosedRange<Int>?) -> Set<Int> {
        guard let selected else { return [] }
        var out: Set<Int> = [], start: Int?
        for (i, line) in lines.enumerated() where line.fence {
            guard let from = start else { start = i; continue }
            if selected.overlaps(from...i) { out.formUnion([from, i]) }
            start = nil
        }
        if let from = start, selected.upperBound >= from { out.insert(from) }
        return out
    }
}
