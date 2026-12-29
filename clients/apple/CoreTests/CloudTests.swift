import XCTest
@testable import DaybookCore

final class MergeTests: XCTestCase {
    private func merge(_ base: String, _ a: String, _ b: String) -> String {
        String(decoding: Merge.three(Data(base.utf8), Data(a.utf8), Data(b.utf8)).merged, as: UTF8.self)
    }

    func testTheServersOwnCases() {
        for (name, base, a, b, want) in [
            ("edits in different places", "one\ntwo\nthree\n", "ONE\ntwo\nthree\n", "one\ntwo\nTHREE\n", "ONE\ntwo\nTHREE\n"),
            ("same edit twice", "a\nb\n", "a\nc\n", "a\nc\n", "a\nc\n"),
            ("only a changed", "a\n", "a\nb\n", "a\n", "a\nb\n"),
            ("only b changed", "a\n", "a\n", "", ""),
            ("neighbouring lines edited", "- [ ] a\n- [ ] b\n", "- [x] a\n- [ ] b\n", "- [ ] a\n- [ ] b!\n", "- [x] a\n- [ ] b!\n"),
            ("both append", "a\n", "a\nfrom a\n", "a\nfrom b\n", "a\nfrom a\nfrom b\n"),
            ("both start an empty note", "", "- [ ] milk\n", "- [ ] bread\n", "- [ ] milk\n- [ ] bread\n"),
            ("same line edited both ways keeps both", "- [ ] call\n", "- [x] call\n", "- [ ] call mum\n", "- [x] call\n- [ ] call mum\n"),
            ("edit beats delete", "a\nb\nc\n", "a\nc\n", "a\nB\nc\n", "a\nB\nc\n"),
            ("delete and unrelated edit", "a\nb\nc\n", "a\nc\n", "a\nb\nC\n", "a\nC\n"),
            ("no final newline survives", "a", "a\nb", "a", "a\nb"),
            ("final newline added by one side", "a", "a\n", "a", "a\n"),
            ("insert vs append", "a\nb\n", "a\nx\nb\n", "a\nb\ny\n", "a\nx\nb\ny\n"),
            ("windows line ends", "a\r\nb\r\n", "A\r\nb\r\n", "a\r\nB\r\n", "A\r\nB\r\n"),
        ] {
            XCTAssertEqual(Data(merge(base, a, b).utf8), Data(want.utf8), name)
        }
    }

    func testSpellingsOfTheSameLetterAreDifferentBytes() {
        let out = Merge.three(Data("e\u{301}\nx\n".utf8), Data("\u{e9}\nx\n".utf8), Data("e\u{301}\ny\n".utf8)).merged
        XCTAssertEqual(out, Data("\u{e9}\ny\n".utf8))
    }

    func testHugeDifferencesKeepBoth() {
        let a = (0..<3000).map { "a\($0)\n" }.joined(), b = (0..<3000).map { "b\($0)\n" }.joined()
        XCTAssertEqual(merge("", a, b), a + b)
    }
}

// Two devices on one pretend iCloud.
final class CloudTests: XCTestCase {
    private var root: URL!
    private var store: MemoryStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-cloud-\(UUID().uuidString)")
        store = MemoryStore()
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    private func device(_ name: String, _ hooks: SyncHooks = SyncHooks()) async throws -> (Syncer, URL, CloudRemote) {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let remote = CloudRemote(store: store, dir: dir)
        return (Syncer(api: remote, dir: dir, hooks: hooks), dir, remote)
    }

    private func read(_ dir: URL, _ path: String) -> String? {
        (try? Data(contentsOf: dir.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) }
    }

    private func write(_ dir: URL, _ path: String, _ text: String) throws {
        try Disk.writeAtomic(dir.appendingPathComponent(path), Data(text.utf8))
    }

    private func gone(_ dir: URL, _ path: String) throws { try FileManager.default.removeItem(at: dir.appendingPathComponent(path)) }

    private func round(_ syncers: Syncer..., file: StaticString = #filePath, line: UInt = #line) async {
        for s in syncers {
            let error = await s.once()
            XCTAssertNil(error, file: file, line: line)
        }
    }

    func testTwoDevicesConverge() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        let path = "book/caf\u{e9} notes/plan.md"
        try write(dirA, path, "one\ntwo\nthree\n")
        await round(a, b)
        XCTAssertEqual(read(dirB, path), "one\ntwo\nthree\n")
        try write(dirA, path, "ONE\ntwo\nthree\n")
        try write(dirB, path, "one\ntwo\nTHREE\n")
        await round(a, b, a)
        XCTAssertEqual(read(dirA, path), "ONE\ntwo\nTHREE\n")
        XCTAssertEqual(read(dirB, path), "ONE\ntwo\nTHREE\n")
        try gone(dirA, path)
        await round(a, b)
        XCTAssertNil(read(dirB, path))
        try write(dirB, path, "back\n")
        await round(b, a)
        XCTAssertEqual(read(dirA, path), "back\n")
    }

    func testEditBeatsDeleteBothWaysRound() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        for path in ["book/x.md", "book/y.md"] { try write(dirA, path, "v1\n") }
        await round(a, b)
        try gone(dirA, "book/x.md")
        try write(dirB, "book/x.md", "v2\n")
        try gone(dirA, "book/y.md")
        try write(dirB, "book/y.md", "v2\n")
        await round(b, a, b)
        XCTAssertEqual(read(dirA, "book/x.md"), "v2\n")
        XCTAssertEqual(read(dirB, "book/y.md"), "v2\n")
        try gone(dirA, "book/x.md")
        try write(dirB, "book/x.md", "v3\n")
        await round(a, b, a)
        XCTAssertEqual(read(dirA, "book/x.md"), "v3\n")
    }

    func testSomeoneElseIsFirstBetweenLookingAndSaving() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        try write(dirA, "book/x.md", "one\ntwo\n")
        await round(a, b)
        try write(dirA, "book/x.md", "one\ntwo\nfrom a\n")
        try write(dirB, "book/x.md", "from b\none\ntwo\n")
        await store.beforeNextSave { _ in _ = await b.once() }
        await round(a, b)
        XCTAssertEqual(read(dirA, "book/x.md"), "from b\none\ntwo\nfrom a\n")
        XCTAssertEqual(read(dirB, "book/x.md"), read(dirA, "book/x.md"))
        try gone(dirA, "book/x.md")
        try write(dirB, "book/x.md", "late edit\n")
        await store.beforeNextSave { _ in _ = await b.once() }
        await round(a, b)
        XCTAssertEqual(read(dirA, "book/x.md"), "late edit\n", "a delete never takes an edit with it")
    }

    func testFirstSyncGoesInBatches() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        for i in 0..<120 { try write(dirA, "book/n\(i).md", "note \(i)\n") }
        try write(dirA, "book/empty.md", "")
        await round(a)
        let saves = await store.saves
        XCTAssertLessThan(saves, 6)
        await round(b)
        XCTAssertEqual(Disk.walk(dirB), Disk.walk(dirA))
        let error = await a.once()
        XCTAssertNil(error)
        let after = await store.saves
        XCTAssertEqual(after, saves, "nothing changed, so nothing is sent")
    }

    func testPicturesChangedTwiceKeepBoth() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        try write(dirA, "book/p.png", "\0one")
        await round(a, b)
        try write(dirA, "book/p.png", "\0from a")
        try write(dirB, "book/p.png", "\0from b")
        await round(a, b, b, a)
        for dir in [dirA, dirB] {
            XCTAssertEqual(read(dir, "book/p.png"), "\0from a")
            XCTAssertEqual(read(dir, "book/p 2.png"), "\0from b")
        }
    }

    func testNamesThatOnlyDifferByCase() async throws {
        let refused = expectation(description: "refused")
        refused.assertForOverFulfill = false
        var hooks = SyncHooks()
        hooks.refused = { _, _ in refused.fulfill() }
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b", hooks)
        try write(dirA, "book/Plan.md", "a\n")
        await round(a)
        try write(dirB, "book/plan.md", "b\n")
        await round(b)
        await fulfillment(of: [refused], timeout: 2)
        try gone(dirA, "book/Plan.md")
        await round(a)
        try write(dirA, "book/plan.md", "renamed\n")
        await round(a)
        let live = await store.live()
        XCTAssertEqual(live.keys.sorted(), ["book/plan.md"], "a rename that only changes capitals goes through")
    }

    func testAnExpiredBookmarkReadsEverythingAgain() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        for i in 0..<7 { try write(dirA, "book/\(i).md", "\(i)\n") }
        await round(a, b)
        await store.wipe()
        let error = await a.once()
        XCTAssertEqual(error as? CloudError, .gone)
        XCTAssertEqual(Disk.walk(dirA).count, 7, "notes stay when iCloud loses them")
        try await store.open()
        try write(dirB, "book/late.md", "late\n")
        await round(a, b, a)
        XCTAssertEqual(Disk.walk(dirA).count, 8)
        XCTAssertEqual(Disk.walk(dirB).count, 8)
        let live = await store.live()
        XCTAssertEqual(live.count, 8, "the devices fill the store again")
    }

    func testLostKeysStartTheStoreAnew() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, "book/x.md", "x\n")
        await round(a)
        await store.resetKeys(halfway: false)
        _ = await a.once()
        await round(a)
        let live = await store.live()
        XCTAssertEqual(live.count, 1)
        XCTAssertEqual(read(dirA, "book/x.md"), "x\n")
    }

    func testAnotherAccountTouchesNothing() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, "book/x.md", "x\n")
        await round(a)
        await store.become("someone else")
        let (again, _, _) = try await device("a")
        try write(dirA, "book/x.md", "y\n")
        let error = await again.once()
        XCTAssertEqual(error as? CloudError, .otherAccount)
        let live = await store.live()
        XCTAssertEqual(live["book/x.md"], Data("x\n".utf8))
    }

    func testARestartAndALostIndexLoseNothing() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, "book/x.md", "one\ntwo\n")
        try write(dirA, "book/y.md", "y\n")
        await round(a)
        let (second, _, _) = try await device("a")
        try write(dirA, "book/x.md", "one\ntwo\nthree\n")
        await round(second)
        try FileManager.default.removeItem(at: dirA.appendingPathComponent(".daybook/cloud"))
        let (third, _, _) = try await device("a")
        await round(third, third)
        XCTAssertEqual(read(dirA, "book/x.md"), "one\ntwo\nthree\n")
        XCTAssertEqual(read(dirA, "book/y.md"), "y\n")
    }

    func testJoining() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, ".daybook/sync.json", #"{"vault":"a server","seq":9,"files":{"book/x.md":"abc"}}"#)
        try write(dirA, "book/x.md", "x\n")
        try await CloudRemote.join(store: store, dir: dirA)
        XCTAssertNil(Syncer.vault(of: dirA))
        await round(a)
        XCTAssertEqual(Syncer.vault(of: dirA), "icloud:someone")
        try await CloudRemote.join(store: store, dir: dirA)
        XCTAssertEqual(Syncer.vault(of: dirA), "icloud:someone", "coming back to the same iCloud picks up where it was")
        await store.fail(CloudError.signedOut)
        do {
            try await CloudRemote.join(store: store, dir: dirA)
            XCTFail("joined without an account")
        } catch { XCTAssertEqual(error as? CloudError, .signedOut) }
    }

    func testAPokeWakesTheWait() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, remote) = try await device("b")
        await round(a, b)
        let running = Task { await b.run() }
        try await Task.sleep(nanoseconds: 300_000_000)
        try write(dirA, "book/x.md", "x\n")
        await round(a)
        await remote.poke()
        for _ in 0..<30 where read(dirB, "book/x.md") == nil { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(read(dirB, "book/x.md"), "x\n")
        running.cancel()
        await running.value
    }

    private func filled(_ count: Int = 10) async throws -> (Syncer, URL, Syncer, URL) {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        for i in 0..<count { try write(dirA, "book/\(i).md", "\(i)\n") }
        await round(a, b)
        return (a, dirA, b, dirB)
    }

    func testATrashedFolderDeletesNothing() async throws {
        let (a, dirA, b, dirB) = try await filled()
        let trash = root.appendingPathComponent("trash")
        try FileManager.default.moveItem(at: dirA, to: trash)
        for _ in 0..<3 { _ = await a.once() }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirA.path), "nothing makes the folder again")
        try write(dirA, "daily/today.md", "typed\n")
        try write(dirB, "book/3.md", "edited\n")
        await round(b)
        for _ in 0..<3 { _ = await a.once() }
        await a.kick()
        await round(b)
        XCTAssertEqual(Disk.walk(dirB).count, 10)
        try FileManager.default.removeItem(at: dirA)
        try FileManager.default.moveItem(at: trash, to: dirA)
        await round(a)
        XCTAssertEqual(read(dirA, "book/3.md"), "edited\n", "back in place it goes on")
    }

    func testAFreshFolderAfterARestartGetsEverythingBack() async throws {
        let (_, dirA, b, dirB) = try await filled()
        try FileManager.default.removeItem(at: dirA)
        let (again, _, _) = try await device("a")
        await round(again, again, b)
        XCTAssertEqual(Disk.walk(dirA).count, 10)
        XCTAssertEqual(Disk.walk(dirB).count, 10)
    }

    func testDeletingMostNotesHasToLookTheSameTwice() async throws {
        let (a, dirA, b, dirB) = try await filled(20)
        for i in 0..<15 { try gone(dirA, "book/\(i).md") }
        let first = await a.once()
        XCTAssertEqual(first as? SyncError, .vanished)
        await round(b)
        XCTAssertEqual(Disk.walk(dirB).count, 20)
        try await Task.sleep(nanoseconds: 2_100_000_000)
        await round(a, b)
        XCTAssertEqual(Disk.walk(dirB).count, 5)
    }

    func testAnUnreadableSubfolderDeletesNothing() async throws {
        let (a, dirA, b, dirB) = try await filled()
        let book = dirA.appendingPathComponent("book").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: book)
        let error = await a.once()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: book)
        XCTAssertNotNil(error)
        await round(b, a)
        XCTAssertEqual(Disk.walk(dirB).count, 10)
    }

    func testAKeyResetThatStopsHalfway() async throws {
        let (a, dirA, b, _) = try await filled(3)
        await store.resetKeys(halfway: true)
        _ = await a.once()
        await round(a, b, a)
        let live = await store.live()
        XCTAssertEqual(live.count, 3)
        XCTAssertEqual(Disk.walk(dirA).count, 3)
    }

    func testALostIndexMissesNothing() async throws {
        let (a, dirA, b, dirB) = try await filled(3)
        await round(a)
        try write(dirB, "book/0.md", "new\n")
        for i in 10..<30 { try write(dirB, "book/\(i).md", "\(i)\n") }
        await round(b)
        try FileManager.default.removeItem(at: dirA.appendingPathComponent(".daybook/cloud"))
        let (again, _, _) = try await device("a")
        await round(again, again, b)
        XCTAssertEqual(Disk.walk(dirA), Disk.walk(dirB))
        XCTAssertTrue(read(dirA, "book/0.md")?.contains("new") == true)
    }

    func testASaveWhoseAnswerGotLost() async throws {
        let (a, dirA, _) = try await device("a")
        try write(dirA, "book/x.md", "one\n")
        await round(a)
        for text in ["one\nbuy m", "one\nbuy mi"] {
            try write(dirA, "book/x.md", text)
            await store.loseNextReply()
            _ = await a.once()
        }
        let (again, _, _) = try await device("a")
        try write(dirA, "book/x.md", "one\nbuy milk")
        await round(again)
        XCTAssertEqual(read(dirA, "book/x.md"), "one\nbuy milk")
    }

    func testALostAnswerKeepsWhatTheOthersWrote() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        try write(dirA, "book/x.md", "one\ntwo\n")
        await round(a, b)
        try write(dirB, "book/x.md", "from b\none\ntwo\n")
        await round(b)
        try write(dirA, "book/x.md", "one\ntwo\nthr")
        await store.loseNextReply()
        await a.kick()
        await a.kick()
        try write(dirA, "book/x.md", (read(dirA, "book/x.md") ?? "") + "ee")
        await round(a, b)
        XCTAssertEqual(read(dirA, "book/x.md"), "from b\none\ntwo\nthree")
        XCTAssertEqual(read(dirB, "book/x.md"), "from b\none\ntwo\nthree")
    }

    func testAFullICloudStillTakesDeletes() async throws {
        let (a, dirA, _, _) = try await filled(3)
        await store.full(for: "book/0.md")
        try write(dirA, "book/0.md", "bigger\n")
        try gone(dirA, "book/2.md")
        let error = await a.once()
        XCTAssertEqual(error as? CloudError, .full)
        var live = await store.live()
        XCTAssertNil(live["book/2.md"])
        await store.full(for: nil)
        await round(a)
        live = await store.live()
        XCTAssertEqual(live["book/0.md"], Data("bigger\n".utf8), "room again, so it goes on")
    }

    func testARenameWhileFullKeepsTheOldName() async throws {
        let (a, dirA, b, dirB) = try await filled(3)
        await store.full(for: "book/new.md")
        try FileManager.default.moveItem(at: dirA.appendingPathComponent("book/0.md"), to: dirA.appendingPathComponent("book/new.md"))
        try gone(dirA, "book/1.md")
        _ = await a.once()
        await round(b)
        XCTAssertEqual(Disk.walk(dirB).keys.sorted(), ["book/0.md", "book/2.md"])
        await store.full(for: nil)
        await round(a, a, b)
        XCTAssertEqual(Disk.walk(dirB).keys.sorted(), ["book/2.md", "book/new.md"])
    }

    func testAnOldLostAnswerIsNotRememberedForever() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        let path = "book/x.md"
        try write(dirA, path, "one\n")
        await round(a, b)
        try write(dirA, path, "one\nfoo\n")
        await store.loseNextReply()
        _ = await a.once()
        await round(a, b)
        try write(dirB, path, "one\n")
        await round(b, a)
        try write(dirB, path, "one\nfoo\n")
        await round(b)
        try write(dirA, path, "one\n\nbar\n")
        await round(a, b)
        for word in ["one", "foo", "bar"] { XCTAssertTrue(read(dirB, path)?.contains(word) == true, word) }
    }

    func testDeletesGoPastANoteThatCannotBeRead() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        try write(dirA, "book/big.md", String(repeating: "a\n", count: 900))
        for i in 0..<8 { try write(dirA, "book/\(i).md", "\(i)\n") }
        await round(a, b)
        try write(dirA, "book/big.md", String(repeating: "b\n", count: 900))
        await round(a)
        await round(b)
        try write(dirA, "book/big.md", String(repeating: "c\n", count: 900))
        await round(a)
        await store.darken("book/big.md", true)
        try gone(dirB, "book/big.md")
        for i in 0..<4 { try gone(dirB, "book/\(i).md") }
        for _ in 0..<3 { _ = await b.once() }
        let live = await store.live()
        XCTAssertEqual(live.count, 5)
        XCTAssertNotNil(live["book/big.md"], "the edit nobody here has seen stays")
    }

    func testOneUnreadableNoteHoldsNobodyUp() async throws {
        let (a, dirA, _) = try await device("a")
        for i in 0..<4 { try write(dirA, "book/\(i).md", "\(i)\n") }
        await round(a)
        await store.darken("book/1.md", true)
        let (b, dirB, remote) = try await device("b")
        await round(b)
        XCTAssertEqual(Disk.walk(dirB).count, 3)
        let trouble = await remote.trouble(refused: 0)
        XCTAssertEqual(trouble, "1 note in iCloud cannot be read")
        await store.darken("book/1.md", false)
        let (again, _, _) = try await device("b")
        await round(again)
        XCTAssertEqual(read(dirB, "book/1.md"), "1\n")
    }

    func testBigFilesComeOneByOne() async throws {
        let (a, dirA, _) = try await device("a"), (b, dirB, _) = try await device("b")
        let big = String(repeating: "a long line\n", count: 500)
        try write(dirA, "book/big.md", big)
        await round(a, b)
        XCTAssertEqual(read(dirB, "book/big.md"), big)
        try write(dirA, "book/big.md", "top\n" + big)
        try write(dirB, "book/big.md", big + "bottom\n")
        await round(a, b, a)
        XCTAssertEqual(read(dirA, "book/big.md"), "top\n" + big + "bottom\n")
    }

    func testADamagedCopyHeals() async throws {
        let (a, dirA, b, dirB) = try await filled(1)
        try write(dirA, "book/0.md", "new\n")
        try write(dirB, ".daybook/cloud/objects/" + sha256hex(Data("new\n".utf8)), "")
        await round(a, b)
        XCTAssertEqual(read(dirB, "book/0.md"), "new\n")
    }

    func testABatchHoldsOneSpellingOfAFolder() async throws {
        let (_, _, remote) = try await device("a")
        let out = try await remote.ahead([("Book/a.md", Data("a\n".utf8)), ("book/b.md", Data("b\n".utf8))])
        XCTAssertEqual(out.count, 1)
    }

    func testAClosedSyncWritesNothing() async throws {
        let (a, dirA, _, _) = try await filled(1)
        try write(dirA, "book/0.md", "y\n")
        await store.beforeNextSave { _ in
            a.close()
            try? Syncer.forget(dirA)
        }
        await a.kick()
        XCTAssertNil(Syncer.vault(of: dirA))
        let error = await a.once()
        XCTAssertNotNil(error)
    }

    func testJoiningThatFailsForgetsNothing() async throws {
        let (_, dirA, _) = try await device("a")
        try write(dirA, ".daybook/sync.json", #"{"vault":"a server","seq":9,"files":{}}"#)
        await store.resetKeys(halfway: true)
        do {
            try await CloudRemote.join(store: store, dir: dirA)
            XCTFail("joined while offline")
        } catch {}
        XCTAssertEqual(Syncer.vault(of: dirA), "a server")
    }

    func testThousandsOfNotesGoInQuickly() async throws {
        let dir = root.appendingPathComponent("many")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let started = Date()
        _ = try await CloudRemote(store: ManyNotes(), dir: dir).changes(since: 0, mark: "", wait: 0)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testAnyOrderOfEditsConvergesAndKeepsEveryLine() async throws {
        var random = SystemRandomNumberGenerator()
        for run in 0..<25 {
            store = MemoryStore()
            var devices: [(Syncer, URL)] = []
            for name in ["a", "b", "c"] {
                let (s, d, _) = try await device("\(run)\(name)")
                devices.append((s, d))
            }
            var added: [String] = []
            for step in 0..<30 {
                let (syncer, dir) = devices.randomElement(using: &random)!
                let path = "book/\(Int.random(in: 0..<3)).md"
                if Int.random(in: 0..<3) > 0 {
                    var lines = (read(dir, path) ?? "").split(separator: "\n").map(String.init)
                    let line = "line \(run).\(step)"
                    lines.insert(line, at: Int.random(in: 0...lines.count))
                    added.append(line)
                    try write(dir, path, lines.joined(separator: "\n") + "\n")
                }
                if Bool.random() {
                    let other = devices.randomElement(using: &random)!.0
                    if Bool.random(), other !== syncer { await store.beforeNextSave { _ in _ = await other.once() } }
                    if Int.random(in: 0..<4) == 0 { await store.loseNextReply() }
                    _ = await syncer.once()
                    await store.beforeNextSave { _ in }
                    await store.loseNextReply(false)
                }
            }
            await store.beforeNextSave { _ in }
            for _ in 0..<4 { for (s, _) in devices { await round(s) } }
            let all = (0..<3).compactMap { read(devices[0].1, "book/\($0).md") }.joined()
            for line in added { XCTAssertEqual(all.components(separatedBy: line + "\n").count, 2, "\(line) in run \(run)") }
            for (_, dir) in devices.dropFirst() {
                for i in 0..<3 { XCTAssertEqual(read(dir, "book/\(i).md"), read(devices[0].1, "book/\(i).md")) }
            }
        }
    }
}

private actor ManyNotes: CloudStore {
    func account() async throws -> String { "someone" }
    func exists() async throws -> Bool { true }
    func open() async throws {}
    func rebuild() async throws {}
    func listen() async throws {}
    func load(_ key: String) async throws -> CloudNote? { nil }
    func save(_ notes: [CloudNote]) async throws -> [String: CloudSaved] { [:] }

    func changes(since token: Data?) async throws -> CloudPage {
        let from = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0, to = from + 100
        let notes = (from..<to).map { i -> CloudNote in
            let path = "daily/2020/2020-01-01/n\(i).md"
            return CloudNote(key: CloudRemote.key(path), path: path, data: Data("note \(i)".utf8), tag: Data("t".utf8))
        }
        return CloudPage(notes: notes, token: Data(String(to).utf8), more: to < 4000)
    }
}
