import XCTest
@testable import DaybookCore

// Passes calls on, with a say in between.
private final class Tap: Remote, @unchecked Sendable {
    let r: any Remote
    var onObject: (@Sendable (String, Data) async -> Data)?
    init(_ r: any Remote) { self.r = r }
    func changes(since: Int64, mark: String, wait: Int) async throws -> ChangeSet { try await r.changes(since: since, mark: mark, wait: wait) }
    func object(_ h: String) async throws -> Data {
        let d = try await r.object(h)
        return await onObject?(h, d) ?? d
    }
    func put(_ p: String, base: String, _ d: Data) async throws -> PutResult { try await r.put(p, base: base, d) }
    func delete(_ p: String, base: String) async throws -> PutResult { try await r.delete(p, base: base) }
}

private final class Box: @unchecked Sendable { var busy = false }

// Every way a note once got lost.
@MainActor
final class SafetyTests: XCTestCase {
    private var root: URL!
    private var store: MemoryStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("safety-\(UUID().uuidString)")
        store = MemoryStore()
        UserDefaults.standard.removeObject(forKey: "draft")
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func dir(_ name: String) throws -> URL {
        let d = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private func device(_ name: String, _ hooks: SyncHooks = SyncHooks(), id: String? = nil) throws -> (Syncer, URL) {
        let d = try dir(name)
        return (Syncer(api: CloudRemote(store: store, dir: d), dir: d, hooks: hooks, device: id ?? name), d)
    }

    private func write(_ d: URL, _ path: String, _ text: String) throws { try Disk.writeAtomic(d.appendingPathComponent(path), Data(text.utf8)) }

    private func read(_ d: URL, _ path: String) -> String? {
        (try? Data(contentsOf: d.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func live() async -> [String: String] { await store.live().mapValues { String(decoding: $0, as: UTF8.self) } }

    func testAnotherProgramWritesTheOpenNote() throws {
        let d = try dir("m"), m = AppModel(testing: d), path = "daily/2026/2026-12-29/hermes.md"
        try write(d, path, "- 09:00 one\n")
        let doc = m.doc(for: path)
        try write(d, path, "- 09:00 one\n- 09:05 another program\n")
        doc.edited("mine\n- 09:00 one\n")
        doc.save()
        XCTAssertEqual(read(d, path), "mine\n- 09:00 one\n- 09:05 another program\n")
        XCTAssertEqual(doc.text, read(d, path))
        XCTAssertFalse(doc.dirty)
    }

    func testNewNoteNeverTakesTheNameOfOneNotListedYet() throws {
        let d = try dir("m"), m = AppModel(testing: d)
        try write(d, "book/ideas.md", "# ideas\nyears of ideas\n")
        m.newNote()
        let doc = try XCTUnwrap(m.freshDoc)
        doc.text = "# ideas\nnew thought\n"
        m.settle(doc)
        XCTAssertEqual(doc.path, "book/ideas 2.md")
        XCTAssertEqual(read(d, "book/ideas.md"), "# ideas\nyears of ideas\n")
        XCTAssertEqual(read(d, "book/ideas 2.md"), "# ideas\nnew thought\n")
    }

    func testDaysAreTheSameInEveryRegion() {
        XCTAssertEqual(Day.calendar.identifier, .gregorian)
        XCTAssertEqual(Day(Date(timeIntervalSince1970: 1_798_500_000)).y, 2026)
    }

    func testWritingUnderAnEmptyHeadingIsKept() throws {
        let d = try dir("m"), m = AppModel(testing: d)
        m.newNote()
        try XCTUnwrap(m.freshDoc).edited("# \nan hour of writing\n")
        XCTAssertEqual(UserDefaults.standard.stringArray(forKey: "draft"), ["book/", "# \nan hour of writing\n"])
    }

    func testUnreadableNoteIsNotReplaced() throws {
        let d = try dir("m"), m = AppModel(testing: d), url = d.appendingPathComponent("book/a.md")
        try write(d, "book/a.md", "precious\n")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let doc = m.doc(for: "book/a.md")
        XCTAssertTrue(doc.binary)
        doc.edited("x")
        doc.save()
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        XCTAssertEqual(read(d, "book/a.md"), "precious\n")
    }

    func testSyncStateFromAnotherMacIsNotTrusted() async throws {
        let (a, dirA) = try device("a"), (b, dirB) = try device("b")
        try write(dirA, "book/x.md", "one\n")
        _ = await a.once()
        _ = await b.once()
        try write(dirA, "book/x.md", "one\ntwo\n")
        _ = await a.once()
        try FileManager.default.removeItem(at: dirB.appendingPathComponent(".daybook"))
        try FileManager.default.copyItem(at: dirA.appendingPathComponent(".daybook"), to: dirB.appendingPathComponent(".daybook"))
        let (again, _) = try device("b")
        for _ in 0..<3 {
            _ = await again.once()
            _ = await a.once()
        }
        XCTAssertTrue(read(dirA, "book/x.md")?.contains("two") == true)
        XCTAssertTrue(read(dirB, "book/x.md")?.contains("two") == true)
    }

    func testImportKeepsTheBytes() throws {
        let d = try dir("m"), m = AppModel(testing: d, store: store), url = root.appendingPathComponent("brief.txt")
        let bytes = "caf\u{e9} notes".data(using: .isoLatin1)!
        try bytes.write(to: url)
        XCTAssertTrue(m.adopt(Doc(outside: url, model: m)))
        XCTAssertEqual(try Data(contentsOf: d.appendingPathComponent("book/brief.txt")), bytes)
    }

    func testChangeDuringAKeystrokeArrivesLater() async throws {
        let (a, dirA) = try device("a")
        try write(dirA, "book/x.md", "one\n")
        _ = await a.once()
        let box = Box()
        var hooks = SyncHooks()
        hooks.busy = { _ in box.busy }
        let (b, dirB) = try device("b", hooks)
        _ = await b.once()
        try write(dirA, "book/x.md", "one\ntwo\n")
        try write(dirA, "book/new.md", "new\n")
        _ = await a.once()
        box.busy = true
        _ = await b.once()
        box.busy = false
        _ = await b.once()
        XCTAssertEqual(read(dirB, "book/x.md"), "one\ntwo\n")
        XCTAssertEqual(read(dirB, "book/new.md"), "new\n")
        XCTAssertEqual(read(dirA, "book/x.md"), "one\ntwo\n")
    }

    func testFolderThatComesBackLate() async throws {
        let (a, dirA) = try device("a")
        try write(dirA, "book/x.md", "one\ntwo\n")
        try write(dirA, "book/y.md", "bye\n")
        _ = await a.once()
        let (b, dirB) = try device("b"), off = root.appendingPathComponent("off")
        _ = await b.once()
        try FileManager.default.moveItem(at: dirB, to: off)
        let late = Syncer(api: CloudRemote(store: store, dir: dirB), dir: dirB, device: "b")
        let error = await late.once()
        XCTAssertNotNil(error)
        try write(dirA, "book/x.md", "one\nTWO\n")
        try FileManager.default.removeItem(at: dirA.appendingPathComponent("book/y.md"))
        _ = await a.once()
        try FileManager.default.moveItem(at: off, to: dirB)
        _ = await late.once()
        _ = await a.once()
        XCTAssertEqual(read(dirA, "book/x.md"), "one\nTWO\n")
        XCTAssertNil(read(dirA, "book/y.md"))
    }

    func testDamagedAnswerIsNotWritten() async throws {
        let (a, dirA) = try device("a")
        try write(dirA, "book/x.md", "one\n")
        _ = await a.once()
        let d = try dir("b"), tap = Tap(CloudRemote(store: store, dir: d))
        tap.onObject = { _, _ in Data("<html>log in to the wifi</html>".utf8) }
        let b = Syncer(api: tap, dir: d, device: "b")
        try write(d, "book/mine.md", "mine\n")
        _ = await b.once()
        _ = await a.once()
        XCTAssertNil(read(d, "book/x.md"))
        XCTAssertEqual(read(dirA, "book/x.md"), "one\n")
        XCTAssertEqual(read(dirA, "book/mine.md"), "mine\n", "one damaged note does not hold up the rest")
        tap.onObject = nil
        _ = await b.once()
        XCTAssertEqual(read(d, "book/x.md"), "one\n")
    }

    func testFolderInCapitalsDeletesNothing() async throws {
        let (a, dirA) = try device("a")
        for i in 0..<4 { try write(dirA, "book/n\(i).md", "n\(i)\n") }
        _ = await a.once()
        let (b, dirB) = try device("b")
        try write(dirB, "Book/mine.md", "mine\n")
        for _ in 0..<5 {
            _ = await b.once()
            _ = await a.once()
        }
        let want = ["book/mine.md": "mine\n", "book/n0.md": "n0\n", "book/n1.md": "n1\n", "book/n2.md": "n2\n", "book/n3.md": "n3\n"]
        let stored = await live()
        XCTAssertEqual(stored, want)
        for (path, text) in want {
            XCTAssertEqual(read(dirA, path), text)
            XCTAssertEqual(read(dirB, path), text)
        }
    }

    func testDailyInCapitalsLeavesTheDaysAlone() async throws {
        let (phone, dirP) = try device("phone"), (mac, dirM) = try device("mac"), path = Day(y: 2026, m: 12, d: 29).notePath
        try write(dirP, path, "typed on the phone\n")
        _ = await phone.once()
        try write(dirM, "Daily/2026-01-01.md", "an obsidian note\n")
        for _ in 0..<3 {
            _ = await mac.once()
            _ = await phone.once()
        }
        try write(dirP, path, "typed again\n")
        let error = await phone.once()
        XCTAssertNil(error)
        let stored = await live()
        XCTAssertEqual(stored[path], "typed again\n")
        XCTAssertTrue(stored.keys.allSatisfy { !$0.hasPrefix("Daily") })
    }

    func testPathFromTheNetworkStaysInTheFolder() async throws {
        let d = try dir("b"), out = root.appendingPathComponent("escaped.md")
        final class Sly: Remote, @unchecked Sendable {
            func changes(since: Int64, mark: String, wait: Int) async throws -> ChangeSet {
                ChangeSet(vault: "v", seq: 1, reset: false, changes: [Change(path: "../escaped.md", hash: sha256hex(Data("x".utf8)), size: 1, seq: 1, time: "", by: "")])
            }
            func object(_ hash: String) async throws -> Data { Data("x".utf8) }
            func put(_ path: String, base: String, _ data: Data) async throws -> PutResult { throw APIError.notFound }
            func delete(_ path: String, base: String) async throws -> PutResult { throw APIError.notFound }
        }
        _ = await Syncer(api: Sly(), dir: d, device: "b").once()
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testFileFromFinderThatCannotBeWrittenStaysDirty() throws {
        let m = AppModel(testing: try dir("m")), url = root.appendingPathComponent("ro.md")
        try Data("old\n".utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: url.path)
        let doc = Doc(outside: url, model: m)
        doc.edited("typed\n")
        doc.save()
        XCTAssertTrue(doc.dirty)
        XCTAssertFalse(doc.note.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        doc.save()
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "typed\n")
    }

    func testLinksWithCombiningCharacters() {
        for mark in ["\u{fe0f}", "\u{200c}", "\u{64e}", "\u{e34}", "\u{1f3fb}", "\u{200d}", "\u{301}"] {
            for text in ["[a](\(mark)x)", "[a\(mark)](x)", "[\(mark)](\(mark))", "**\(mark)** `\(mark)` ~~\(mark)~~"] {
                _ = Markdown.lines(text, asIs: false)
                _ = Markdown.inline(text as NSString, from: 0)
            }
        }
    }

    func testNamesFitOnADisk() {
        for text in [String(repeating: "\u{65e5}", count: 90), String(repeating: "\u{1f468}\u{200d}\u{1f469}\u{200d}\u{1f467}", count: 20), String(repeating: "abcdefg hij ", count: 30), String(repeating: "a/", count: 90)] {
            let name = VaultPath.nameOf("# " + text)
            XCTAssertFalse(name.isEmpty)
            XCTAssertEqual(VaultPath.clean("book/\(name) 2.md"), "book/\(name) 2.md")
        }
        XCTAssertEqual(VaultPath.nameOf("# one\r\ntwo\r\n"), "one")
    }

    func testMoreLanguages() {
        for fence in ["c", "c++", "c#", "cpp", "java", "kotlin", "rust", "php", "ruby", "rb", "rs"] {
            let line = Markdown.lines("```\(fence)\nreturn \"x\"\n```", asIs: false)[1]
            XCTAssertEqual(line.tokens.map(\.kind), [.keyword, .string], fence)
        }
    }
}
