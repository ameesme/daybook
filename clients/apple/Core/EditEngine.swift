import Foundation

struct Edit: Equatable {
    var range: NSRange
    var insert: String
    var selection: NSRange
}

// Port of the editing rules in clients/web/app.js. Offsets are UTF-16, as in NSRange.
enum EditEngine {
    struct Line {
        var start: Int
        var end: Int
        var text: NSString
    }

    private static let listRx = Rx(#"^(\s*)([-*+] \[[ xX]\] |[-*+] |(\d+)([.)]) |> )(.*)$"#)
    private static let bulletStart = Rx(#"^(\s*)([-*+] )?"#)
    private static let openingRx = Rx(#"^\s*(#{1,6}|[-*+]( \[[ xX]\])?|\d+[.)]|>) \S*$"#)
    private static let prefixRx = Rx(#"^(\s*)(#{1,6} |[-*+] \[[ xX]\] |[-*+] )?"#)
    private static let indentRx = Rx(#"^[ \t]*"#)
    private static let openRx = Rx(#"^([ \t]*)(`{3,})[\p{L}\p{N}+#-]*$"#)
    private static let outdentRx = Rx(#"^(\t| {1,4})"#)

    static func lineAt(_ v: NSString, _ pos: Int) -> Line {
        let r = v.lineRange(for: NSRange(location: min(pos, v.length), length: 0))
        var end = NSMaxRange(r)
        if end > r.location, v.character(at: end - 1) == 10 { end -= 1 }
        return Line(start: r.location, end: end, text: v.substring(with: NSRange(location: r.location, length: end - r.location)) as NSString)
    }

    static func toggleTodo(_ v: NSString, line l: Line, sel: NSRange) -> Edit {
        if let m = Markdown.todo.first(l.text) {
            let at = l.start + m.range(at: 1).length + 3
            let done = l.text.substring(with: m.range(at: 3)) != " "
            return Edit(range: NSRange(location: at, length: 1), insert: done ? " " : "x", selection: sel)
        }
        let m = bulletStart.first(l.text)!
        let at = l.start + m.range.length
        let marker = m.range(at: 2).location != NSNotFound ? "[ ] " : "- [ ] "
        let n = (marker as NSString).length
        return Edit(range: NSRange(location: at, length: 0), insert: marker, selection: NSRange(location: sel.location + n, length: sel.length))
    }

    // Opening a code block closes it too, unless a fence further down already does.
    static func fence(_ v: NSString, sel: NSRange) -> Edit? {
        let l = lineAt(v, sel.location)
        guard sel.length == 0, sel.location == l.end, let m = openRx.first(l.text) else { return nil }
        let lines = Markdown.lines(v as String, asIs: false)
        let at = v.substring(to: l.start).components(separatedBy: "\n").count - 1
        guard !lines[at].inCode, lines.filter(\.fence).count % 2 == 1 else { return nil }
        let indent = l.text.substring(with: m.range(at: 1)), ticks = l.text.substring(with: m.range(at: 2))
        let inside = "\n" + indent
        return Edit(range: sel, insert: inside + "\n" + indent + ticks, selection: NSRange(location: sel.location + (inside as NSString).length, length: 0))
    }

    // Whether the first word behind a marker is being written.
    static func opening(_ v: NSString, sel: NSRange) -> Bool {
        let l = lineAt(v, sel.location)
        return sel.length == 0 && openingRx.first(v.substring(with: NSRange(location: l.start, length: sel.location - l.start)) as NSString) != nil
    }

    static func enter(_ v: NSString, sel: NSRange) -> Edit {
        let a = sel.location, l = lineAt(v, a)
        func put(_ range: NSRange, _ s: String) -> Edit {
            Edit(range: range, insert: s, selection: NSRange(location: range.location + (s as NSString).length, length: 0))
        }
        if sel.length == 0, let m = listRx.first(l.text), a >= l.start + m.range(at: 1).length + m.range(at: 2).length {
            if l.text.substring(with: m.range(at: 5)).trimmingCharacters(in: .whitespaces).isEmpty {
                return put(NSRange(location: l.start, length: l.end - l.start), "")
            }
            var marker = l.text.substring(with: m.range(at: 2))
            if m.range(at: 3).location != NSNotFound {
                marker = "\((Int(l.text.substring(with: m.range(at: 3))) ?? 0) + 1)\(l.text.substring(with: m.range(at: 4))) "
            } else if marker.contains("[") {
                marker = String(marker.prefix(2)) + "[ ] "
            }
            return put(sel, "\n" + l.text.substring(with: m.range(at: 1)) + marker)
        }
        let indent = l.text.substring(with: indentRx.first(l.text)!.range)
        return put(sel, "\n" + (a >= l.start + (indent as NSString).length ? indent : ""))
    }

    static func wrap(_ v: NSString, sel: NSRange, open: String, close: String? = nil) -> Edit {
        let close = close ?? open
        let o = (open as NSString).length, c = (close as NSString).length
        let a = sel.location, b = NSMaxRange(sel)
        let inner = v.substring(with: sel)
        if a >= o, b + c <= v.length, v.substring(with: NSRange(location: a - o, length: o)) == open, v.substring(with: NSRange(location: b, length: c)) == close {
            return Edit(range: NSRange(location: a - o, length: sel.length + o + c), insert: inner, selection: NSRange(location: a - o, length: sel.length))
        }
        return Edit(range: sel, insert: open + inner + close, selection: NSRange(location: a + o, length: sel.length))
    }

    // Part of a line becomes inline code, whole lines a block. Inside a block its fences go again.
    static func code(_ v: NSString, sel: NSRange) -> Edit? {
        let lines = Markdown.lines(v as String, asIs: false)
        let newline = sel.length > 1 && v.character(at: NSMaxRange(sel) - 1) == 10
        let a = sel.location, b = NSMaxRange(sel) - (newline ? 1 : 0)
        func index(_ p: Int) -> Int { v.substring(to: p).components(separatedBy: "\n").count - 1 }
        func start(_ i: Int) -> Int { lines[..<i].reduce(0) { $0 + ($1.text as NSString).length + 1 } }
        func text(_ r: Range<Int>) -> String { lines[r].map(\.text).joined(separator: "\n") }
        let first = index(a), last = index(b)
        if lines[first].inCode || lines[first].fence {
            let open = lines[...first].lastIndex { $0.fence && !$0.inCode }!
            let close = lines[(open + 1)...].firstIndex { $0.fence }
            let inner = text(open + 1..<(close ?? lines.count)), from = start(open)
            let range = NSRange(location: from, length: (text(open..<(close.map { $0 + 1 } ?? lines.count)) as NSString).length)
            let gone = (lines[open].text as NSString).length + 1, end = from + (inner as NSString).length
            let na = min(max(from, a - gone), end), nb = min(max(na, b - gone), end)
            return Edit(range: range, insert: inner, selection: NSRange(location: na, length: nb - na))
        }
        if lines[first...last].contains(where: \.fence) { return nil }
        let whole = NSRange(location: start(first), length: (text(first..<last + 1) as NSString).length)
        if first == last, b > a, b - a < whole.length { return wrap(v, sel: NSRange(location: a, length: b - a), open: "`") }
        return Edit(range: whole, insert: "```\n" + v.substring(with: whole) + "\n```", selection: NSRange(location: a + 4, length: b - a))
    }

    enum Prefix {
        case heading, todo, list
    }

    static func prefix(_ v: NSString, sel: NSRange, kind: Prefix) -> Edit {
        let l = lineAt(v, sel.location), m = prefixRx.first(l.text)!
        let old = m.range(at: 2).location == NSNotFound ? "" : l.text.substring(with: m.range(at: 2))
        let next: String
        switch kind {
        case .heading: next = !old.hasPrefix("#") ? "# " : old.count < 4 ? "#" + old : ""
        case .todo: next = old.contains("[") ? "" : "- [ ] "
        case .list: next = old == "- " ? "" : "- "
        }
        let at = l.start + m.range(at: 1).length
        let d = (next as NSString).length - (old as NSString).length
        let a = max(at, sel.location + d), b = max(at, NSMaxRange(sel) + d)
        return Edit(range: NSRange(location: at, length: (old as NSString).length), insert: next, selection: NSRange(location: a, length: b - a))
    }

    static func tab(_ v: NSString, sel: NSRange, back: Bool) -> Edit? {
        let a = sel.location, b = NSMaxRange(sel)
        let first = lineAt(v, a), last = lineAt(v, b)
        let range = NSRange(location: first.start, length: last.end - first.start)
        let lines = v.substring(with: range).components(separatedBy: "\n")
        let next = lines.map { back ? outdentRx.replace($0, with: "") : "\t" + $0 }
        let d0 = (next[0] as NSString).length - (lines[0] as NSString).length
        let joined = next.joined(separator: "\n")
        let d = (joined as NSString).length - range.length
        if d == 0 { return nil }
        let na = max(first.start, a + d0), nb = max(na, b + (b == a ? d0 : d))
        return Edit(range: range, insert: joined, selection: NSRange(location: na, length: nb - na))
    }

    // How far in a line starts, a tab counting as a step of four.
    private static func depth(_ text: String) -> Int {
        var n = 0
        for c in text.unicodeScalars {
            if c == " " {
                n += 1
            } else if c == "\t" {
                n = (n / 4 + 1) * 4
            } else {
                break
            }
        }
        return n
    }

    private static func level(_ line: Markdown.Line) -> Int? {
        if line.inCode { return nil }
        if case .heading(let n) = Markdown.line(line.text as NSString, inCode: false, asIs: false).kind { return n }
        return nil
    }

    private static func blank(_ line: Markdown.Line) -> Bool {
        line.text.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // A text that ends in a newline has an empty last line, which stays where it is.
    private static func ending(_ lines: [Markdown.Line]) -> Int {
        lines.count > 1 && lines[lines.count - 1].text.isEmpty ? lines.count - 1 : lines.count
    }

    // The lines that travel together when one is dragged: a heading takes its section, code its whole block, anything else the lines indented under it.
    static func block(_ lines: [Markdown.Line], at i: Int) -> Range<Int>? {
        guard lines.indices.contains(i) else { return nil }
        if lines[i].inCode || lines[i].fence {
            guard let open = lines[...i].lastIndex(where: { $0.fence && !$0.inCode }), let close = lines[i...].firstIndex(where: { $0.fence && $0.inCode }) else { return nil }
            return open..<(close + 1)
        }
        guard !blank(lines[i]) else { return nil }
        let end = ending(lines)
        var j = i + 1
        if let own = level(lines[i]) {
            while j < end, level(lines[j]).map({ $0 > own }) ?? true { j += 1 }
        } else {
            let own = depth(lines[i].text)
            while j < end, lines[j].inCode || (!blank(lines[j]) && depth(lines[j].text) > own) { j += 1 }
        }
        return i..<j
    }

    // Where a dragged block may be put down, as lines to go in front of. Its own place counts too.
    static func landings(_ lines: [Markdown.Line], moving block: Range<Int>) -> [Int] {
        guard lines.indices.contains(block.lowerBound), block.upperBound <= lines.count else { return [] }
        let end = ending(lines), heading = level(lines[block.lowerBound]) != nil, own = depth(lines[block.lowerBound].text)
        var out: [Int] = []
        for i in 0...end where i <= block.lowerBound || i >= block.upperBound {
            if i == end || i == block.lowerBound || i == block.upperBound {
                out.append(i)
            } else if !lines[i].inCode, heading ? level(lines[i]) != nil : depth(lines[i].text) <= own {
                out.append(i)
            }
        }
        return out
    }

    // Moves whole lines to go in front of line `to`, counted as the lines are before the move.
    static func moveLines(_ v: NSString, lines block: Range<Int>, to: Int) -> Edit? {
        let all = (v as String).components(separatedBy: "\n")
        guard !block.isEmpty, block.lowerBound >= 0, block.upperBound <= all.count, to >= 0, to <= all.count else { return nil }
        guard to < block.lowerBound || to > block.upperBound else { return nil }
        let up = to < block.lowerBound, lo = min(block.lowerBound, to), hi = max(block.upperBound, to)
        let moved = Array(all[block]), rest = Array(up ? all[to..<block.lowerBound] : all[block.upperBound..<to])
        func size(_ part: ArraySlice<String>) -> Int { part.reduce(0) { $0 + ($1 as NSString).length + 1 } }
        let start = size(all[0..<lo])
        let at = start + (up ? 0 : size(rest[...])) + (moved[0] as NSString).length
        return Edit(range: NSRange(location: start, length: size(all[lo..<hi]) - 1), insert: ((up ? moved + rest : rest + moved)).joined(separator: "\n"), selection: NSRange(location: at, length: 0))
    }

    // The lines as they stand on their own: an item that was indented under another starts at the edge.
    static func lifted(_ v: String, lines block: Range<Int>) -> String {
        let taken = v.components(separatedBy: "\n")[block]
        let lead = taken.first.map { String($0.prefix { $0 == " " || $0 == "\t" }) } ?? ""
        return taken.map { $0.hasPrefix(lead) ? String($0.dropFirst(lead.count)) : $0 }.joined(separator: "\n")
    }

    static func landings(_ lines: [Markdown.Line], placing block: String) -> [Int] {
        if lines.count == 1, lines[0].text.isEmpty { return [0] }
        let end = ending(lines), heading = Markdown.lines(block, asIs: false).first.flatMap(level) != nil
        return (0...end).filter { $0 == end || (!lines[$0].inCode && (heading ? level(lines[$0]) != nil : depth(lines[$0].text) == 0)) }
    }

    static func place(_ v: NSString, block: String, at line: Int) -> Edit? {
        let all = (v as String).components(separatedBy: "\n")
        guard line >= 0, line <= all.count else { return nil }
        let start = min(all[..<line].reduce(0) { $0 + ($1 as NSString).length + 1 }, v.length)
        let insert = v.length == 0 ? block : line == all.count ? "\n" + block : block + "\n"
        return Edit(range: NSRange(location: start, length: 0), insert: insert, selection: NSRange(location: start, length: 0))
    }

    static func cut(_ v: NSString, lines block: Range<Int>) -> Edit? {
        let all = (v as String).components(separatedBy: "\n")
        guard !block.isEmpty, block.lowerBound >= 0, block.upperBound <= all.count else { return nil }
        var start = all[..<block.lowerBound].reduce(0) { $0 + ($1 as NSString).length + 1 }
        let end = min(all[..<block.upperBound].reduce(0) { $0 + ($1 as NSString).length + 1 }, v.length)
        if block.upperBound == all.count, start > 0 { start -= 1 }
        return Edit(range: NSRange(location: start, length: end - start), insert: "", selection: NSRange(location: start, length: 0))
    }

    static func apply(_ e: Edit, to v: NSString) -> String {
        v.replacingCharacters(in: e.range, with: e.insert)
    }

    // Keeps a cursor on the text it was on when the text around it is replaced.
    static func move(_ pos: Int, from old: NSString, to new: NSString) -> Int {
        var pre = 0, suf = 0
        let n = min(old.length, new.length)
        while pre < n, old.character(at: pre) == new.character(at: pre) { pre += 1 }
        while suf < n - pre, old.character(at: old.length - 1 - suf) == new.character(at: new.length - 1 - suf) { suf += 1 }
        if pos <= pre { return pos }
        if pos >= old.length - suf { return pos + new.length - old.length }
        return pre
    }
}
