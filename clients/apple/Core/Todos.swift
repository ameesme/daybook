import Foundation

struct TodoItem: Codable, Hashable, Identifiable {
    var path: String
    // Which of the note's tasks it is, counted from the top.
    var nth: Int
    var text: String
    var done: Bool
    var id: String { "\(path)#\(nth)" }

    // The words without their Markdown marks, for places that cannot draw them.
    var plain: String { Todos.plain(text) }
}

enum Todos {
    static func plain(_ text: String) -> String {
        let l = text as NSString
        return Markdown.inline(l, from: 0).filter { $0.style == .mark }.sorted { $0.range.location > $1.range.location }
            .reduce(l) { $0.replacingCharacters(in: $1.range, with: "") as NSString } as String
    }

    // The other text in a note, line by line, without its Markdown marks.
    static func rest(_ text: String) -> [String] {
        Markdown.lines(text, asIs: false).compactMap { line in
            let l = line.text as NSString
            if line.fence || !line.inCode && Markdown.todo.first(l) != nil { return nil }
            var words = line.text
            if !line.inCode {
                if let m = Markdown.heading.first(l) ?? Markdown.quote.first(l) {
                    words = l.substring(with: m.range(at: 2))
                } else if let m = Markdown.bullet.first(l) {
                    words = "\u{2022} " + l.substring(with: m.range(at: 3))
                }
                words = plain(words)
            }
            words = words.trimmingCharacters(in: .whitespaces)
            return words.contains { $0.isLetter || $0.isNumber } ? words : nil
        }
    }

    private static func found(_ text: String) -> [(line: Int, text: String, done: Bool)] {
        Markdown.lines(text, asIs: false).enumerated().compactMap { i, line in
            let l = line.text as NSString
            guard !line.inCode, !line.fence, let m = Markdown.todo.first(l) else { return nil }
            return (i, l.substring(with: m.range(at: 4)).trimmingCharacters(in: .whitespaces), l.substring(with: m.range(at: 3)) != " ")
        }
    }

    static func list(_ text: String, path: String) -> [TodoItem] {
        found(text).enumerated().map { TodoItem(path: path, nth: $0.offset, text: $0.element.text, done: $0.element.done) }
    }

    // The note may have changed since the task was shown: it is found by its words, and by its place when the words are there twice.
    static func set(_ text: String, _ item: TodoItem, done: Bool) -> String? {
        let all = found(text), same = all.indices.filter { all[$0].text == item.text }
        guard let at = same.min(by: { abs($0 - item.nth) < abs($1 - item.nth) }) else { return nil }
        if all[at].done == done { return text }
        var lines = text.components(separatedBy: "\n")
        let l = lines[all[at].line] as NSString
        guard let m = Markdown.todo.first(l) else { return nil }
        lines[all[at].line] = l.replacingCharacters(in: m.range(at: 3), with: done ? "x" : " ")
        return lines.joined(separator: "\n")
    }

    static func add(_ said: String, to text: String, task: Bool) -> String {
        let line = said.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
        if line.isEmpty { return text }
        var body = text
        while let last = body.last, last.isWhitespace { body.removeLast() }
        let lines = Markdown.lines(body, asIs: false)
        // A code block that was never closed would swallow the new line.
        if lines.filter(\.fence).count % 2 == 1 { body += "\n```" }
        let after = lines.last.map { Markdown.todo.first($0.text as NSString) != nil } ?? false
        let gap = body.isEmpty ? "" : task && after ? "\n" : "\n\n"
        return body + gap + (task ? "- [ ] " : "") + line + "\n"
    }

    // The notes of one day in the order the app shows them.
    static func paths(of day: Day, in files: some Sequence<String>) -> [String] {
        let dir = day.dir
        let own = files.filter { $0.hasPrefix(dir) && !$0.dropFirst(dir.count).contains("/") && VaultPath.isMarkdown($0) }
        return own.sorted { a, b in
            if (a == day.notePath) != (b == day.notePath) { return a == day.notePath }
            return a.localizedStandardCompare(b) == .orderedAscending
        }
    }

    static func lines(_ day: Day, in folder: URL, files: some Sequence<String>) -> [String] {
        paths(of: day, in: files).flatMap { path in
            (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)).map(rest) ?? []
        }
    }

    static func read(_ day: Day, in folder: URL, files: some Sequence<String>) -> [TodoItem] {
        paths(of: day, in: files).flatMap { path in
            (try? String(contentsOf: folder.appendingPathComponent(path), encoding: .utf8)).map { list($0, path: path) } ?? []
        }
    }
}
