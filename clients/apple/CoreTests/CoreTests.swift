import XCTest
@testable import DaybookCore

final class PathTests: XCTestCase {
    func testClean() {
        XCTAssertEqual(VaultPath.clean("book/a.md"), "book/a.md")
        XCTAssertNil(VaultPath.clean("book//a.md"))
        XCTAssertNil(VaultPath.clean("book/.hidden"))
        XCTAssertNil(VaultPath.clean("book/a?.md"))
        XCTAssertNil(VaultPath.clean("book/a.md "))
        XCTAssertNil(VaultPath.clean("../a.md"))
        XCTAssertEqual(VaultPath.clean("book/cafe\u{301}.md"), "book/caf\u{e9}.md")
    }

    func testDays() {
        let d = Day("2026-12-26")!
        XCTAssertEqual(d.notePath, "daily/2026/2026-12-26/note.md")
        XCTAssertEqual(d.week, 52)
        XCTAssertEqual(d.adding(days: 6).string, "2027-01-01")
        XCTAssertEqual(VaultPath.dayOf("daily/2026/2026-12-26/hermes.md")?.file, "hermes.md")
        XCTAssertNil(VaultPath.dayOf("book/a.md"))
    }

    func testNames() {
        XCTAssertEqual(VaultPath.nameOf("# little camera/kickstarter\nbody"), "little camera/kickstarter")
        XCTAssertEqual(VaultPath.nameOf("\n- [ ] **call** mum."), "call mum")
        XCTAssertEqual(VaultPath.nameOf("#"), "")
        XCTAssertEqual(VaultPath.nameOf("#tag 100%"), "tag 100")
        XCTAssertEqual(VaultPath.nameOf("# "), "")
    }
}

final class MarkdownTests: XCTestCase {
    func testFreePaths() {
        XCTAssertEqual(VaultPath.free("a.md", in: "book/x/", taken: []), "book/x/a.md")
        XCTAssertEqual(VaultPath.free("A.b.md", in: "book/", taken: ["book/a.b.md", "book/a.b 2.md"]), "book/A.b 3.md")
        XCTAssertEqual(VaultPath.free("plain", in: "", taken: ["plain"]), "plain 2")
        XCTAssertEqual(VaultPath.free("v1.2", in: "book/", taken: ["book/v1.2"], folder: true), "book/v1.2 2")
    }

    func testMovingFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try Disk.writeAtomic(root.appendingPathComponent("book/x/y/a.md"), Data("a".utf8))
        try Disk.writeAtomic(root.appendingPathComponent("book/x/b.md"), Data("b".utf8))
        try Disk.move(root.appendingPathComponent("book/x/y/a.md"), to: root.appendingPathComponent("book/z/a.md"), upTo: root)
        XCTAssertEqual(Set(Disk.walk(root).keys), ["book/z/a.md", "book/x/b.md"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("book/x/y").path), "an emptied folder goes")
        try Disk.writeAtomic(root.appendingPathComponent("book/p/q/r/d.md"), Data("d".utf8))
        try Disk.move(root.appendingPathComponent("book/p/q/"), to: root.appendingPathComponent("book/x/q/"), upTo: root)
        XCTAssertEqual(Set(Disk.walk(root).keys), ["book/z/a.md", "book/x/b.md", "book/x/q/r/d.md"], "a folder takes along what is in it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("book/p").path))
        try Disk.writeAtomic(root.appendingPathComponent("book/a.md"), Data("other".utf8))
        XCTAssertThrowsError(try Disk.move(root.appendingPathComponent("book/z/a.md"), to: root.appendingPathComponent("book/a.md"), upTo: root), "never over another note")
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent("book/z/a.md"), encoding: .utf8), "a")
    }

    func testTitles() {
        XCTAssertEqual(VaultPath.titleOf("\n# Lieve **mams**\nx"), "Lieve mams")
        XCTAssertEqual(VaultPath.titleOf("- [ ] buy [film](https://a.b) for _her_ snake_case"), "buy film for her snake_case")
        XCTAssertEqual(VaultPath.titleOf("---\ntitle: x\n---\n\nreal"), "real")
        XCTAssertEqual(VaultPath.titleOf("```js\nlet a = 1\n```"), "let a = 1")
        XCTAssertEqual(VaultPath.titleOf("---\nafter a rule"), "after a rule")
        XCTAssertEqual(VaultPath.titleOf("#\n\n"), "")
    }

    func testLines() {
        XCTAssertEqual(Markdown.line("## plans", inCode: false, asIs: false).kind, .heading(2))
        let todo = Markdown.line("\t- [x] buy **film**", inCode: false, asIs: false)
        XCTAssertEqual(todo.kind, .todo(done: true))
        XCTAssertEqual(todo.marker, NSRange(location: 1, length: 6))
        XCTAssertTrue(todo.spans.contains(Span(range: NSRange(location: 11, length: 8), style: .bold)))
        XCTAssertEqual(Markdown.line("- [ ]", inCode: false, asIs: false).marker, NSRange(location: 0, length: 5))
        XCTAssertEqual(Markdown.line("- a", inCode: false, asIs: false).kind, .bullet)
        XCTAssertEqual(Markdown.line("> a", inCode: false, asIs: false).kind, .quote)
        XCTAssertEqual(Markdown.line("x", inCode: true, asIs: false).kind, .code)
        let link = Markdown.line("see [docs](https://a.b/c) now", inCode: false, asIs: false)
        XCTAssertTrue(link.spans.contains(Span(range: NSRange(location: 5, length: 4), style: .link("https://a.b/c"))))
        XCTAssertEqual(Markdown.lines("a\n```\nb\n```\nc", asIs: false).map(\.inCode), [false, false, true, true, false])
        let blocks = Markdown.lines("a\n```\nb\n```\nc\n```\nd", asIs: false)
        let gaps = Markdown.lines("a\n```\nb\n```\n> c\n> d\ne\n> f", asIs: false)
        XCTAssertEqual(gaps.map(\.above), [false, true, false, false, false, false, false, true])
        XCTAssertEqual(gaps.map(\.below), [false, false, false, true, false, true, false, true])
        XCTAssertEqual(Markdown.openFences(blocks, selected: nil), [])
        XCTAssertEqual(Markdown.openFences(blocks, selected: 4...4), [])
        XCTAssertEqual(Markdown.openFences(blocks, selected: 2...2), [1, 3])
        XCTAssertEqual(Markdown.openFences(blocks, selected: 6...6), [5], "a block not closed yet")
        XCTAssertEqual(Markdown.openFences(blocks, selected: 0...6), [1, 3, 5])
    }
}

final class EditTests: XCTestCase {
    private func run(_ text: String, _ sel: NSRange, _ f: (NSString, NSRange) -> Edit?) -> (String, NSRange) {
        guard let e = f(text as NSString, sel) else { return (text, sel) }
        return (EditEngine.apply(e, to: text as NSString), e.selection)
    }

    private func at(_ n: Int) -> NSRange { NSRange(location: n, length: 0) }

    func testSyntax() {
        func marks(_ language: String, _ code: String) -> [String] {
            let signs: [Syntax.Kind: String] = [.keyword: "", .key: "k ", .string: "s ", .number: "n ", .comment: "c "]
            return Markdown.lines("```\(language)\n\(code)\n```", asIs: false).flatMap { line in
                line.tokens.map { signs[$0.kind]! + (line.text as NSString).substring(with: $0.range) }
            }
        }
        XCTAssertEqual(marks("swift", "let a = \"if // no\" // yes"), ["let", "s \"if // no\"", "c // yes"])
        XCTAssertEqual(marks("swift", "a /* one\nlet two\nend */ let b2 = 1.5 + 0xff"), ["c /* one", "c let two", "c end */", "let", "n 1.5", "n 0xff"])
        XCTAssertEqual(marks("swift", "let a = \"\"\"\nif this\n\"\"\"\nreturn"), ["let", "s \"\"\"", "s if this", "s \"\"\"", "return"])
        XCTAssertEqual(marks("swift", "x = .default + \"é👍\" + nil"), ["s \"é👍\"", "nil"])
        XCTAssertEqual(marks("swift", "0...9"), ["n 0", "n 9"])
        XCTAssertEqual(marks("TS", "const a = `\nif ${b}\n` // c"), ["const", "s `", "s if ${b}", "s `", "c // c"])
        XCTAssertEqual(marks("py", "def f(x): # it's\n  return 'a\\'if'"), ["def", "c # it's", "return", "s 'a\\'if'"])
        XCTAssertEqual(marks("go", "s := `a\\` // b"), ["s `a\\`", "c // b"])
        XCTAssertEqual(marks("bash", "if [ $# -gt 1 ]; then # hi"), ["if", "n 1", "then", "c # hi"])
        XCTAssertEqual(marks("json", "{\"a\": \"b\", \"c\":true, \"d\": -2}"), ["k \"a\"", "s \"b\"", "k \"c\"", "true", "k \"d\"", "n 2"])
        XCTAssertEqual(marks("yml", "- my-key: don't # note\n  url: http://a.b/#c"), ["k my-key", "c # note", "k url"])
        XCTAssertEqual(marks("html", "<p class=\"a\">for \"5\"</p><!-- x\ny -->"), ["k p", "s \"a\"", "k p", "c <!-- x", "c y -->"])
        XCTAssertEqual(marks("css", "@media x { a:hover { color: #fff; top: -2px } }"), ["@media", "k color", "n #fff", "k top", "n -2px"])
        XCTAssertEqual(marks("sql", "SELECT a from b -- c"), ["SELECT", "from", "c -- c"])
        XCTAssertEqual(marks("", "let a // b"), [])
        XCTAssertEqual(marks("klingon", "let a // b"), [])
    }

    func testEnter() {
        XCTAssertEqual(run("- [x] a", at(7)) { EditEngine.enter($0, sel: $1) }.0, "- [x] a\n- [ ] ")
        XCTAssertEqual(run("- a\n- ", at(6)) { EditEngine.enter($0, sel: $1) }.0, "- a\n")
        XCTAssertEqual(run("1. a", at(4)) { EditEngine.enter($0, sel: $1) }.0, "1. a\n2. ")
        XCTAssertEqual(run("\tx", at(2)) { EditEngine.enter($0, sel: $1) }.0, "\tx\n\t")
    }

    func testFence() {
        func typed(_ text: String, _ n: Int) -> (String, NSRange) { run(text, at(n)) { EditEngine.fence($0, sel: $1) } }
        XCTAssertEqual(typed("```", 3).0, "```\n\n```")
        XCTAssertEqual(typed("```", 3).1, at(4))
        XCTAssertEqual(typed("a\n```swift\nb", 10).0, "a\n```swift\n\n```\nb")
        XCTAssertEqual(typed("  ```", 5).0, "  ```\n  \n  ```")
        XCTAssertEqual(typed("  ```", 5).1, at(8))
        XCTAssertEqual(typed("```\n\n```\nx\n```", 3).0, "```\n\n```\n\n```\nx\n```", "a block further down is not the end of this one")
        for (same, n) in [("```\na\n```", 9), ("```\na\n```", 3), ("``", 2), ("```", 2), ("a ```", 5), ("```a b", 6)] {
            XCTAssertEqual(typed(same, n).0, same)
        }
    }

    func testCode() {
        func code(_ text: String, _ a: Int, _ n: Int = 0) -> (String, NSRange) { run(text, NSRange(location: a, length: n)) { EditEngine.code($0, sel: $1) } }
        XCTAssertEqual(code("", 0).0, "```\n\n```")
        XCTAssertEqual(code("", 0).1, at(4))
        XCTAssertEqual(code("a\nlet b\nc", 4).0, "a\n```\nlet b\n```\nc")
        XCTAssertEqual(code("a\nlet b\nc", 4).1, at(8))
        XCTAssertEqual(code("a\nb\nc", 0, 4).0, "```\na\nb\n```\nc", "a selection up to the next line leaves that line out")
        XCTAssertEqual(code("a word b", 2, 4).0, "a `word` b")
        XCTAssertEqual(code("a `word` b", 3, 4).0, "a word b")
        XCTAssertEqual(code("x\n```js\na\nb\n```\ny", 10).0, "x\na\nb\ny")
        XCTAssertEqual(code("x\n```js\na\nb\n```\ny", 10).1, at(4))
        XCTAssertEqual(code("```\n\n```", 0).0, "")
        XCTAssertEqual(code("```\na", 5).0, "a", "a block not closed yet")
        XCTAssertEqual(code("a\n```\nb\n```", 0, 8).0, "a\n```\nb\n```", "no block around a block")
    }

    func testWrapAndPrefix() {
        let bold = run("a word b", NSRange(location: 2, length: 4)) { EditEngine.wrap($0, sel: $1, open: "**") }
        XCTAssertEqual(bold.0, "a **word** b")
        XCTAssertEqual(bold.1, NSRange(location: 4, length: 4))
        XCTAssertEqual(run(bold.0, bold.1) { EditEngine.wrap($0, sel: $1, open: "**") }.0, "a word b")
        XCTAssertEqual(run("a", at(1)) { EditEngine.prefix($0, sel: $1, kind: .heading) }.0, "# a")
        XCTAssertEqual(run("### a", at(5)) { EditEngine.prefix($0, sel: $1, kind: .heading) }.0, "a")
        XCTAssertEqual(run("- a", at(3)) { EditEngine.prefix($0, sel: $1, kind: .todo) }.0, "- [ ] a")
    }

    func testTodoAndTab() {
        let v = "x\n- [ ] a" as NSString
        let e = EditEngine.toggleTodo(v, line: EditEngine.lineAt(v, 4), sel: at(4))
        XCTAssertEqual(EditEngine.apply(e, to: v), "x\n- [x] a")
        let plain = "hello" as NSString
        XCTAssertEqual(EditEngine.apply(EditEngine.toggleTodo(plain, line: EditEngine.lineAt(plain, 0), sel: at(0)), to: plain), "- [ ] hello")
        XCTAssertEqual(run("a\nb", NSRange(location: 0, length: 3)) { EditEngine.tab($0, sel: $1, back: false) }.0, "\ta\n\tb")
        XCTAssertEqual(run("\ta", at(2)) { EditEngine.tab($0, sel: $1, back: true) }.0, "a")
        XCTAssertEqual(EditEngine.move(5, from: "abc def", to: "abc X def"), 7)
    }
}

final class SyncTests: XCTestCase {
    private var server: Process?
    private var root: URL!
    private let port = 8791

    private var binary: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("daybook")
    }

    override func setUp() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: binary.path), "no daybook binary; run make daybook")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("server"), withIntermediateDirectories: true)
        let p = Process()
        p.executableURL = binary
        p.arguments = ["serve", "--dir", root.appendingPathComponent("server").path, "--listen", "127.0.0.1:\(port)"]
        p.standardError = FileHandle.nullDevice
        p.standardOutput = FileHandle.nullDevice
        try p.run()
        server = p
        for _ in 0..<50 {
            if (try? await URLSession.shared.data(from: URL(string: url + "/")!)) != nil { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("server did not start")
    }

    override func tearDown() {
        server?.terminate()
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private var url: String { "http://127.0.0.1:\(port)" }

    private func code() throws -> String {
        let p = Process(), pipe = Pipe()
        p.executableURL = binary
        p.arguments = ["code", "--dir", root.appendingPathComponent("server").path]
        p.standardOutput = pipe
        try p.run()
        p.waitUntilExit()
        return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func device(_ name: String) async throws -> (Syncer, URL, API) {
        let id = try await API.pair(url: url, code: try code(), name: name)
        let api = API(base: id.url, name: id.name, key: id.key)
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (Syncer(api: api, dir: dir), dir, api)
    }

    private func read(_ dir: URL, _ path: String) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func write(_ dir: URL, _ path: String, _ text: String) throws {
        try Disk.writeAtomic(dir.appendingPathComponent(path), Data(text.utf8))
    }

    func testMovingAnItemToAnotherNote() {
        let from = "# plans\n- a\n  - b\n    - c\n- d\n"
        XCTAssertEqual(EditEngine.lifted(from, lines: 2..<4), "- b\n  - c", "an item that was under another starts at the edge")
        XCTAssertEqual(EditEngine.cut(from as NSString, lines: 2..<4).map { EditEngine.apply($0, to: from as NSString) }, "# plans\n- a\n- d\n")
        for (text, block, left) in [("a\nb", 1..<2, "a"), ("a\nb", 0..<1, "b"), ("a", 0..<1, ""), ("a\n", 0..<1, "")] {
            XCTAssertEqual(EditEngine.cut(text as NSString, lines: block).map { EditEngine.apply($0, to: text as NSString) }, left, text)
        }
        func placed(_ text: String, _ at: Int) -> String? { EditEngine.place(text as NSString, block: "- x\n  - y", at: at).map { EditEngine.apply($0, to: text as NSString) } }
        XCTAssertEqual(placed("", 0), "- x\n  - y")
        XCTAssertEqual(placed("a\nb", 1), "a\n- x\n  - y\nb")
        XCTAssertEqual(placed("a\nb", 2), "a\nb\n- x\n  - y")
        XCTAssertEqual(placed("a\nb\n", 2), "a\nb\n- x\n  - y\n")
        func spots(_ text: String, _ block: String) -> [Int] { EditEngine.landings(Markdown.lines(text, asIs: false), placing: block) }
        XCTAssertEqual(spots("", "- x"), [0])
        XCTAssertEqual(spots("- a\n  - b\n- c\n", "- x"), [0, 2, 3])
        XCTAssertEqual(spots("- a\n# h\nb", "## x"), [1, 3])
    }

    func testMovingBlocks() {
        let text = "# plans\n\n- [ ] one\n\t- under one\n- [ ] two\n- three\n\n## later\nsome day\n\n# other\nx\n"
        let lines = Markdown.lines(text, asIs: false)
        XCTAssertEqual(EditEngine.block(lines, at: 2), 2..<4, "an item takes what is indented under it")
        XCTAssertEqual(EditEngine.block(lines, at: 3), 3..<4)
        XCTAssertNil(EditEngine.block(lines, at: 1), "an empty line is nothing to hold")
        XCTAssertEqual(EditEngine.block(lines, at: 0), 0..<10, "a heading takes its section, smaller headings included")
        XCTAssertEqual(EditEngine.block(lines, at: 7), 7..<10)
        XCTAssertEqual(EditEngine.block(lines, at: 10), 10..<12, "the empty last line of a text stays")
        XCTAssertEqual(EditEngine.landings(lines, moving: 2..<4), [0, 1, 2, 4, 5, 6, 7, 8, 9, 10, 11, 12], "an item does not land between another and its children")
        XCTAssertEqual(EditEngine.landings(lines, moving: 3..<4), [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12])
        XCTAssertEqual(EditEngine.landings(lines, moving: 7..<10), [0, 7, 10, 12], "a section lands in front of a heading or at the end")

        func moved(_ block: Range<Int>, _ to: Int) -> String? {
            EditEngine.moveLines(text as NSString, lines: block, to: to).map { EditEngine.apply($0, to: text as NSString) }
        }
        XCTAssertEqual(moved(2..<4, 6), "# plans\n\n- [ ] two\n- three\n- [ ] one\n\t- under one\n\n## later\nsome day\n\n# other\nx\n")
        XCTAssertEqual(moved(5..<6, 2), "# plans\n\n- three\n- [ ] one\n\t- under one\n- [ ] two\n\n## later\nsome day\n\n# other\nx\n")
        XCTAssertEqual(moved(10..<12, 0), "# other\nx\n# plans\n\n- [ ] one\n\t- under one\n- [ ] two\n- three\n\n## later\nsome day\n\n")
        XCTAssertNil(moved(2..<4, 2))
        XCTAssertNil(moved(2..<4, 4), "putting a block back where it was changes nothing")
        let bare = "a\nb\nc" as NSString
        XCTAssertEqual(EditEngine.moveLines(bare, lines: 0..<1, to: 3).map { EditEngine.apply($0, to: bare) }, "b\nc\na", "a text without a last newline keeps its shape")
        let edit = EditEngine.moveLines(bare, lines: 2..<3, to: 0)
        XCTAssertEqual(edit?.selection, NSRange(location: 1, length: 0), "the cursor ends up on the line that moved")

        let fenced = Markdown.lines("- a\n```\n- in code\n```\n- b", asIs: false)
        for i in 1...3 { XCTAssertEqual(EditEngine.block(fenced, at: i), 1..<4, "code goes whole, from any of its lines") }
        XCTAssertEqual(EditEngine.landings(fenced, moving: 1..<4), [0, 1, 4, 5])
        XCTAssertNil(EditEngine.block(Markdown.lines("a\n```\nb", asIs: false), at: 2), "a block not closed yet stays")
        XCTAssertEqual(EditEngine.landings(fenced, moving: 4..<5), [0, 1, 4, 5])
        let under = Markdown.lines("- item\n  ```\n  a\n\n  b\n  ```\n- next", asIs: false)
        XCTAssertEqual(EditEngine.block(under, at: 0), 0..<6, "code under an item goes along whole")
    }

    @MainActor
    func testPairingWithANewServer() async throws {
        let dir = root.appendingPathComponent("phone"), m = AppModel(testing: dir)
        try write(dir, "book/kept.md", "kept\n")
        try write(dir, ".daybook/sync.json", #"{"vault":"another server","seq":40,"files":{"book/kept.md":"\#(sha256hex(Data("kept\n".utf8)))","book/gone.md":"abc"}}"#)
        try await m.pair(url: url, code: try code(), name: "phone")
        let error = await m.syncer?.once()
        m.stop()
        await m.unpair()
        XCTAssertNil(error)
        let (_, _, api) = try await device("mac")
        let there = try await api.changes(since: 0, wait: 0).changes.map(\.path)
        XCTAssertTrue(there.contains("book/kept.md"))
    }

    func testSigningAndInfo() async throws {
        let (_, _, api) = try await device("mac")
        let info = try await api.info()
        XCTAssertEqual(info.you, "mac")
        XCTAssertEqual(info.kind, "device")
        let devices = try await api.devices()
        XCTAssertEqual(devices.map(\.name), ["mac"])
        do {
            _ = try await API(base: url, name: "mac", key: .init()).info()
            XCTFail("a wrong key was accepted")
        } catch APIError.unauthorized {}
    }

    func testTwoDevicesConverge() async throws {
        let (a, dirA, apiA) = try await device("a")
        let (b, dirB, _) = try await device("b")
        try write(dirA, "book/caf\u{e9} notes/plan.md", "one\ntwo\nthree\n")
        await a.once()
        await b.once()
        XCTAssertEqual(read(dirB, "book/caf\u{e9} notes/plan.md"), "one\ntwo\nthree\n")

        try write(dirA, "book/caf\u{e9} notes/plan.md", "ONE\ntwo\nthree\n")
        try write(dirB, "book/caf\u{e9} notes/plan.md", "one\ntwo\nTHREE\n")
        await a.once()
        await b.once()
        await a.once()
        XCTAssertEqual(read(dirA, "book/caf\u{e9} notes/plan.md"), "ONE\ntwo\nTHREE\n")
        XCTAssertEqual(read(dirB, "book/caf\u{e9} notes/plan.md"), "ONE\ntwo\nTHREE\n")

        try FileManager.default.removeItem(at: dirA.appendingPathComponent("book/caf\u{e9} notes/plan.md"))
        await a.once()
        await b.once()
        XCTAssertNil(read(dirB, "book/caf\u{e9} notes/plan.md"))

        let history = try await apiA.history("book/caf\u{e9} notes/plan.md")
        XCTAssertGreaterThanOrEqual(history.count, 4)
        XCTAssertEqual(history.last?.hash, "")
    }

    func testEditBeatsDelete() async throws {
        let (a, dirA, _) = try await device("a")
        let (b, dirB, _) = try await device("b")
        try write(dirA, "book/x.md", "v1\n")
        await a.once()
        await b.once()
        try FileManager.default.removeItem(at: dirA.appendingPathComponent("book/x.md"))
        try write(dirB, "book/x.md", "v2\n")
        await b.once()
        await a.once()
        XCTAssertEqual(read(dirA, "book/x.md"), "v2\n")
    }

    func testStaleAnswerDoesNotUndoANewerEdit() async throws {
        let (a, dirA, apiA) = try await device("a")
        try write(dirA, "book/x.md", "v1\n")
        await a.once()
        let stale = try await apiA.changes(since: 0, wait: 0)
        try write(dirA, "book/x.md", "v1\nv2\n")
        await a.kick()
        try await a.deliver(stale)
        XCTAssertEqual(read(dirA, "book/x.md"), "v1\nv2\n")
        let agreed = await a.agreed("book/x.md")
        XCTAssertEqual(agreed, sha256hex(Data("v1\nv2\n".utf8)))
    }

    func testBusyFileIsLeftAlone() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, "book/x.md", "v1\n")
        await a.once()
        let id = try await API.pair(url: url, code: try code(), name: "b")
        let dirB = root.appendingPathComponent("b")
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        var hooks = SyncHooks()
        hooks.busy = { $0 == "book/x.md" }
        let b = Syncer(api: API(base: id.url, name: id.name, key: id.key), dir: dirB, hooks: hooks)
        await b.once()
        XCTAssertNil(read(dirB, "book/x.md"))
        let agreed = await b.agreed("book/x.md")
        XCTAssertEqual(agreed, "")
    }

    func testTheSwiftMergeEqualsTheServers() async throws {
        let (_, _, api) = try await device("a")
        for run in 0..<150 {
            func text(_ from: [String]) -> [String] {
                var out = from
                for k in 0..<Int.random(in: 0..<5) {
                    let i = Int.random(in: 0...out.count)
                    if Bool.random(), i < out.count { out.remove(at: i) } else { out.insert(["x", "y", "new \(k)", ""].randomElement()!, at: i) }
                }
                return out
            }
            let start = (0..<Int.random(in: 1..<14)).map { _ in "line \(Int.random(in: 0..<6))" }
            let end = Bool.random() ? "\n" : ""
            let base = Data((start.joined(separator: "\n") + end).utf8), one = Data((text(start).joined(separator: "\n") + end).utf8), two = Data((text(start).joined(separator: "\n") + end).utf8)
            let path = "book/\(run).md"
            _ = try await api.put(path, base: "", base)
            _ = try await api.put(path, base: sha256hex(base), one)
            let res = try await api.put(path, base: sha256hex(base), two)
            if one == base { continue }
            let mine = Merge.three(base, one, two)
            XCTAssertEqual(sha256hex(mine.merged), res.hash, "run \(run): \(String(decoding: base, as: UTF8.self).debugDescription) \(String(decoding: one, as: UTF8.self).debugDescription) \(String(decoding: two, as: UTF8.self).debugDescription)")
        }
    }
}

final class TodosTests: XCTestCase {
    private let note = "# day\n- [ ] milk\n- [x] bread\n```\n- [ ] code\n```\n  - [ ] milk\n"

    func testList() {
        XCTAssertEqual(Todos.list(note, path: "a").map(\.text), ["milk", "bread", "milk"])
        XCTAssertEqual(Todos.list(note, path: "a").map(\.done), [false, true, false])
    }

    func testSet() {
        let items = Todos.list(note, path: "a")
        XCTAssertEqual(Todos.set(note, items[2], done: true), note.replacingOccurrences(of: "  - [ ] milk", with: "  - [x] milk"))
        XCTAssertEqual(Todos.set(note, items[1], done: true), note)
        let moved = "- [ ] eggs\n" + note
        XCTAssertEqual(Todos.set(moved, items[1], done: false), moved.replacingOccurrences(of: "[x] bread", with: "[ ] bread"))
        XCTAssertNil(Todos.set("- [ ] eggs", items[0], done: true))
    }

    func testAdd() {
        XCTAssertEqual(Todos.add("milk", to: "", task: true), "- [ ] milk\n")
        XCTAssertEqual(Todos.add("eggs", to: "- [ ] milk\n\n", task: true), "- [ ] milk\n- [ ] eggs\n")
        XCTAssertEqual(Todos.add("eggs", to: "# day", task: true), "# day\n\n- [ ] eggs\n")
        XCTAssertEqual(Todos.add("rain\nall day", to: "- [ ] milk", task: false), "- [ ] milk\n\nrain all day\n")
        XCTAssertEqual(Todos.add("eggs", to: "```\nlet a", task: true), "```\nlet a\n```\n\n- [ ] eggs\n")
        XCTAssertEqual(Todos.add(" \n", to: "a", task: true), "a")
    }

    func testPlain() {
        func plain(_ s: String) -> String { TodoItem(path: "", nth: 0, text: s, done: false).plain }
        XCTAssertEqual(plain("book the *ferry* for **saturday**"), "book the ferry for saturday")
        XCTAssertEqual(plain("read `a*b*c` and [this](https://a.b)"), "read a*b*c and this")
        XCTAssertEqual(plain("2 * 3 eggs"), "2 * 3 eggs")
    }

    func testRest() {
        let text = "# plans\n\n- [ ] call mum\n- a **bullet**\n> quoted\nplain text\n```\nlet a = 1\n```\n---\n"
        XCTAssertEqual(Todos.rest(text), ["plans", "\u{2022} a bullet", "quoted", "plain text", "let a = 1"])
    }

    @MainActor
    func testWatchThroughThePhone() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let m = AppModel(testing: dir, store: MemoryStore()), path = Day.today.notePath
        func ask(_ message: [String: Any]) throws -> Glance {
            try JSONDecoder().decode(Glance.self, from: XCTUnwrap(m.relay(message)["glance"] as? Data))
        }
        XCTAssertEqual(try ask(["join": true]), Glance())
        XCTAssertEqual(try ask(["id": "1" + dir.path, "path": path, "text": "buy bread", "task": true]).items(on: .today).map(\.text), ["buy bread"])
        let again = try ask(["id": "1" + dir.path, "path": path, "text": "buy bread", "task": true])
        XCTAssertEqual(again.items(on: .today).count, 1, "the same message twice adds once")
        XCTAssertEqual(try ask(["id": "2" + dir.path, "path": path, "text": "a thought", "task": false]).lines(on: .today), ["a thought"])
        let done = try ask(["id": "3" + dir.path, "path": path, "nth": 0, "text": "buy bread", "done": true])
        XCTAssertEqual(done.items(on: .today).map(\.done), [true])
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent(path), encoding: .utf8), "- [x] buy bread\n\na thought\n")
        _ = try ask(["id": "4" + dir.path, "path": "book/other.md", "text": "no", "task": true])
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("book/other.md").path))
    }

    func testDayOrder() {
        let day = Day(y: 2026, m: 12, d: 29), dir = day.dir
        XCTAssertEqual(Todos.paths(of: day, in: [dir + "a.md", dir + "note.md", dir + "x/b.md", dir + "p.png", "book/a.md"]), [dir + "note.md", dir + "a.md"])
    }

    func testTheFirstWordOfAnItemIsItsOpening() {
        func opening(_ s: String) -> Bool { EditEngine.opening(s as NSString, sel: NSRange(location: (s as NSString).length, length: 0)) }
        for s in ["- ", "- [ ] ", "- [x] go", "\t- go", "1. ", "# go", "> ", "text\n- "] { XCTAssertTrue(opening(s), s) }
        for s in ["", "go", "-", "- go ", "- [ ] go us", "- go\n", "a - b"] { XCTAssertFalse(opening(s), s) }
    }

    func testAReviewIsAskedOnceOnTheSecondDay() throws {
        let name = UUID().uuidString, store = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        XCTAssertFalse(Usage.opened(on: "2026-12-29", in: store))
        XCTAssertFalse(Usage.opened(on: "2026-12-29", in: store), "the same day twice is one day")
        XCTAssertTrue(Usage.opened(on: "2027-01-03", in: store))
        XCTAssertTrue(Usage.opened(on: "2027-01-04", in: store), "still to be asked")
        Usage.asked(in: store)
        XCTAssertFalse(Usage.opened(on: "2027-01-05", in: store))
    }
}
