import Foundation

// Finds the parts of a line of code that get a colour, for the languages people paste into notes.
enum Syntax {
    enum Kind { case keyword, key, string, number, comment }

    struct Token: Equatable {
        var range: NSRange
        var kind: Kind
    }

    // A comment or string the line before left open.
    struct Open: Equatable {
        var close: String
        var comment: Bool
        var escapes: Bool
    }

    struct Quote {
        var open: String
        var close: String
        var many = false
        var escapes = true
    }

    struct Language {
        var words: Set<String> = []
        var line: [String] = []
        var block: (open: String, close: String)?
        var quotes: [Quote] = []
        var extra = ""
        var anyCase = false
        var keys = false
        var tags = false
        // Where a comment only starts after a space, and an apostrophe in a word is no quote.
        var spaced = false
    }

    private static func words(_ s: String) -> Set<String> { Set(s.split(separator: " ").map(String.init)) }
    private static let double = Quote(open: "\"", close: "\"")
    private static let single = Quote(open: "'", close: "'")
    private static let triple = Quote(open: "\"\"\"", close: "\"\"\"", many: true)
    private static let slashes = (open: "/*", close: "*/")

    private static let script = Language(
        words: words("abstract as async await break case catch class const continue debugger declare default delete do else enum export extends false finally for from function get if implements import in instanceof interface keyof let namespace new null of private protected public readonly return satisfies set static super switch this throw true try type typeof undefined var void while yield"),
        line: ["//"], block: slashes, quotes: [double, single, Quote(open: "`", close: "`", many: true)], extra: "$")

    private static let languages: [String: Language] = [
        "swift": Language(
            words: words("actor any as associatedtype async await break case catch class continue default defer deinit do else enum extension fallthrough false fileprivate final for func guard if import in init inout internal is isolated lazy let mutating nil nonisolated open operator override private protocol public repeat rethrows return self Self some static struct subscript super switch throw throws true try typealias unowned var weak where while"),
            line: ["//"], block: slashes, quotes: [triple, double]),
        "js": script,
        "python": Language(
            words: words("and as assert async await break case class continue def del elif else except False finally for from global if import in is lambda match None nonlocal not or pass raise return self True try while with yield"),
            line: ["#"], quotes: [triple, Quote(open: "'''", close: "'''", many: true), double, single]),
        "go": Language(
            words: words("break case chan const continue default defer else fallthrough false for func go goto if import interface iota map nil package range return select struct switch true type var"),
            line: ["//"], block: slashes, quotes: [double, single, Quote(open: "`", close: "`", many: true, escapes: false)]),
        "shell": Language(
            words: words("alias break case cd continue declare do done echo elif else esac eval exec exit export fi for function if in local read return set shift source then trap unset until while"),
            line: ["#"], quotes: [double, Quote(open: "'", close: "'", escapes: false)], extra: "-", spaced: true),
        "c": Language(
            words: words("auto bool break case catch char class const constexpr continue default delete do double else enum explicit extern false float for foreach friend get goto if in inline int internal interface is let long namespace new noexcept null nullptr operator out override private protected public readonly record ref return sealed set short signed sizeof static string struct switch template this throw true try typedef typename union unsigned using var virtual void volatile while async await #include #define #undef #if #ifdef #ifndef #else #elif #endif #pragma #region #endregion"),
            line: ["//"], block: slashes, quotes: [double, single], extra: "#"),
        "java": Language(
            words: words("abstract assert boolean break byte case catch char class const continue default do double else enum extends false final finally float for if implements import instanceof int interface long native new null package permits private protected public record return sealed short static super switch synchronized this throw throws transient true try var void volatile while yield"),
            line: ["//"], block: slashes, quotes: [triple, double, single]),
        "kotlin": Language(
            words: words("abstract as break by catch class companion const constructor continue data do else enum false final finally for fun get if import in init inline interface internal is it lateinit null object open operator out override package private protected public reified return sealed set super suspend this throw true try typealias val var vararg when where while"),
            line: ["//"], block: slashes, quotes: [triple, double, single]),
        "rust": Language(
            words: words("as async await break const continue crate dyn else enum extern false fn for if impl in let loop macro_rules match mod move mut pub ref return self Self static struct super trait true type union unsafe use where while"),
            line: ["//"], block: slashes, quotes: [Quote(open: "\"", close: "\"", many: true)]),
        "php": Language(
            words: words("abstract and array as break callable case catch class clone const continue declare default do echo else elseif empty enum extends false final finally fn for foreach function global if implements include include_once instanceof insteadof interface isset match namespace new null or print private protected public readonly require require_once return static switch throw trait true try unset use var while yield"),
            line: ["//", "#"], block: slashes, quotes: [double, single], extra: "$"),
        "ruby": Language(
            words: words("alias and begin break case class def defined do else elsif end ensure extend false for if in include module next nil not or private protected public raise redo require require_relative rescue retry return self super then true undef unless until when while yield attr_reader attr_writer attr_accessor"),
            line: ["#"], quotes: [double, single]),
        "json": Language(words: words("true false null"), line: ["//"], block: slashes, quotes: [double], keys: true),
        "yaml": Language(
            words: words("true false null yes no on off"),
            line: ["#"], quotes: [double, Quote(open: "'", close: "'", escapes: false)], extra: "-", keys: true, spaced: true),
        "html": Language(block: (open: "<!--", close: "-->"), quotes: [double, single], extra: "-", tags: true),
        "css": Language(block: slashes, quotes: [double, single], extra: "-@#", keys: true),
        "sql": Language(
            words: words("add all alter and as asc begin between by case check column commit constraint create cross default delete desc distinct drop else end exists foreign from full group having if in index inner insert into is join key left like limit not null offset on or order outer primary references returning right rollback select set table then union unique update using values view when where with"),
            line: ["--"], block: slashes, quotes: [Quote(open: "'", close: "'", escapes: false), Quote(open: "\"", close: "\"", escapes: false)], anyCase: true),
    ]

    private static let names = [
        "javascript": "js", "jsx": "js", "mjs": "js", "ts": "js", "tsx": "js", "typescript": "js",
        "py": "python", "python3": "python", "golang": "go",
        "sh": "shell", "bash": "shell", "zsh": "shell",
        "jsonc": "json", "yml": "yaml", "xml": "html", "svg": "html", "scss": "css", "postgres": "sql", "mysql": "sql", "sqlite": "sql",
        "cpp": "c", "cc": "c", "h": "c", "hpp": "c", "cs": "c", "csharp": "c", "objc": "c", "kt": "kotlin", "kts": "kotlin", "rs": "rust", "rb": "ruby",
    ]

    static func language(fence: String) -> Language? {
        let info = fence.trimmingCharacters(in: .whitespaces).drop { $0 == "`" || $0 == "~" }
        let name = info.drop { $0 == " " }.prefix { $0.isLetter || $0.isNumber }.lowercased()
        return languages[names[name] ?? name]
    }

    static func scan(_ line: String, _ language: Language, open: Open?) -> (tokens: [Token], open: Open?) {
        let s = line as NSString, end = s.length
        var out: [Token] = [], open = open, i = 0

        func at(_ mark: String, _ i: Int) -> Bool {
            let n = (mark as NSString).length
            return i + n <= end && s.compare(mark, options: .literal, range: NSRange(location: i, length: n)) == .orderedSame
        }
        func space(_ i: Int) -> Bool { s.character(at: i) == 32 || s.character(at: i) == 9 }
        func letter(_ i: Int) -> Bool {
            guard i >= 0, i < end, let u = UnicodeScalar(s.character(at: i)) else { return false }
            return u == "_" || CharacterSet.alphanumerics.contains(u) || language.extra.unicodeScalars.contains(u)
        }
        func digit(_ i: Int) -> Bool { i < end && (48...57).contains(s.character(at: i)) }
        func hex(_ word: String) -> Bool { word.hasPrefix("#") && [4, 5, 7, 9].contains(word.count) && word.dropFirst().allSatisfy(\.isHexDigit) }
        func add(_ from: Int, _ kind: Kind) {
            if i > from { out.append(Token(range: NSRange(location: from, length: i - from), kind: kind)) }
        }
        func finish(_ o: Open) -> Bool {
            while i < end {
                if o.escapes, s.character(at: i) == 92 { i = min(end, i + 2); continue }
                if at(o.close, i) { i += (o.close as NSString).length; return true }
                i += 1
            }
            return false
        }
        func key() -> Bool {
            var j = i
            while j < end, space(j) { j += 1 }
            return j < end && s.character(at: j) == 58
        }

        if let o = open {
            if finish(o) { open = nil }
            add(0, o.comment ? .comment : .string)
        }
        while i < end {
            let from = i
            if language.line.contains(where: { at($0, i) }), !language.spaced || i == 0 || space(i - 1) {
                i = end
                add(from, .comment)
            } else if let block = language.block, at(block.open, i) {
                i += (block.open as NSString).length
                let o = Open(close: block.close, comment: true, escapes: false)
                if !finish(o) { open = o }
                add(from, .comment)
            } else if let q = language.quotes.first(where: { at($0.open, i) }), !language.spaced || !letter(i - 1), !language.tags || i > 0 && s.character(at: i - 1) == 61 {
                i += (q.open as NSString).length
                let o = Open(close: q.close, comment: false, escapes: q.escapes)
                if !finish(o), q.many { open = o }
                add(from, language.keys && key() ? .key : .string)
            } else if letter(i) {
                while letter(i) || digit(from) && i + 1 < end && s.character(at: i) == 46 && digit(i + 1) { i += 1 }
                let word = s.substring(with: NSRange(location: from, length: i - from))
                let before = from > 0 ? s.character(at: from - 1) : 0
                let tag = language.tags && (before == 60 || before == 47 && from > 1 && s.character(at: from - 2) == 60)
                let named = language.keys && i < end && s.character(at: i) == 58 && (i + 1 == end || space(i + 1))
                let known = before != 46 && before != 36 && language.words.contains(language.anyCase ? word.lowercased() : word)
                if tag || named {
                    add(from, .key)
                } else if known || word.hasPrefix("@") {
                    add(from, .keyword)
                } else if !language.tags, digit(from) || word.hasPrefix("-") && digit(from + 1) || hex(word) {
                    add(from, .number)
                }
            } else {
                i += s.character(at: i) == 92 ? min(2, end - i) : 1
            }
        }
        return (out, open)
    }
}
