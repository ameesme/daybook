#if DEBUG
import CloudKit
import Foundation

// With DAYBOOK_PROBE set, two pretend devices sync through the real iCloud in a zone of their own. The report lands in Caches/probe.txt.
enum CloudProbe {
    private static let zone = "probe"
    private static let report = URL.cachesDirectory.appendingPathComponent("probe.txt")
    private static let root = URL.temporaryDirectory.appendingPathComponent("probe")

    static func start() {
        guard ProcessInfo.processInfo.environment["DAYBOOK_PROBE"] != nil else { return }
        try? FileManager.default.removeItem(at: report)
        Task.detached {
            await run()
            await clean()
            log("END")
        }
    }

    private static func log(_ line: String) {
        let old = (try? String(contentsOf: report, encoding: .utf8)) ?? ""
        try? (old + line + "\n").write(to: report, atomically: true, encoding: .utf8)
    }

    private static func check(_ name: String, _ good: Bool) { log((good ? "ok   " : "FAIL ") + name) }

    private static func clean() async {
        let db = CKContainer(identifier: CloudKitStore.containerID).privateCloudDatabase
        let id = CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
        do {
            _ = try await db.modifySubscriptions(saving: [], deleting: ["changes-" + zone])
            _ = try await db.modifyRecordZones(saving: [], deleting: [id])
            let gone = try await CloudKitStore(zone: zone).exists() == false
            check("probe zone removed", gone)
        } catch { log("FAIL cleaning: \(error)") }
        try? FileManager.default.removeItem(at: root)
    }

    private static func device(_ name: String) throws -> (Syncer, URL) {
        let dir = root.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return (Syncer(api: CloudRemote(store: CloudKitStore(zone: zone), dir: dir), dir: dir), dir)
    }

    private static func write(_ dir: URL, _ path: String, _ data: Data) throws { try Disk.writeAtomic(dir.appendingPathComponent(path), data) }
    private static func write(_ dir: URL, _ path: String, _ text: String) throws { try write(dir, path, Data(text.utf8)) }
    private static func read(_ dir: URL, _ path: String) -> String? { (try? Data(contentsOf: dir.appendingPathComponent(path))).map { String(decoding: $0, as: UTF8.self) } }
    private static func all(_ dir: URL) -> [String: String] {
        Disk.walk(dir).reduce(into: [:]) { out, file in out[file.key] = (try? Data(contentsOf: dir.appendingPathComponent(file.key))).map(sha256hex) }
    }

    private static func sync(_ name: String, _ devices: Syncer...) async {
        let started = Date()
        for (i, device) in devices.enumerated() {
            if let error = await device.once() { log("FAIL \(name), sync \(i): \(error)") }
        }
        log(String(format: "     %@: %.1f s", name, Date().timeIntervalSince(started)))
    }

    private static func run() async {
        do {
            try? FileManager.default.removeItem(at: root)
            let store = CloudKitStore(zone: zone)
            _ = try await store.account()
            check("account", true)
            check("no zone yet", try await store.exists() == false)
            try await store.open()
            try await store.listen()
            check("zone and subscription", try await store.exists())

            let (a, dirA) = try device("a"), (b, dirB) = try device("b")
            let big = String(repeating: "a line of a very long note\n", count: 12_000)
            for i in 0..<60 { try write(dirA, "book/\(i).md", "note \(i)\n") }
            try write(dirA, "book/empty.md", "")
            try write(dirA, "book/long.md", big)
            try write(dirA, "book/photo.jpg", Data((0..<3_000_000).map { _ in UInt8.random(in: 0...255) }))
            await sync("63 notes up", a)
            await sync("63 notes down", b)
            check("first sync equal, \(all(dirB).count) files", all(dirA) == all(dirB) && all(dirB).count == 63)

            try write(dirA, "book/0.md", "from a\nnote 0\n")
            try write(dirB, "book/0.md", "note 0\nfrom b\n")
            try write(dirA, "book/long.md", "top\n" + big)
            try write(dirB, "book/long.md", big + "bottom\n")
            await sync("edits on both", a, b, a)
            check("small merge", read(dirA, "book/0.md") == "from a\nnote 0\nfrom b\n")
            check("long merge", read(dirA, "book/long.md") == "top\n" + big + "bottom\n")
            check("equal", all(dirA) == all(dirB))

            try FileManager.default.removeItem(at: dirA.appendingPathComponent("book/1.md"))
            try FileManager.default.removeItem(at: dirA.appendingPathComponent("book/2.md"))
            try write(dirB, "book/2.md", "note 2\nedited\n")
            try FileManager.default.moveItem(at: dirA.appendingPathComponent("book/3.md"), to: dirA.appendingPathComponent("book/renamed.md"))
            await sync("deletes and a rename", b, a, b)
            check("delete arrives", read(dirB, "book/1.md") == nil)
            check("edit beats delete", read(dirA, "book/2.md") == "note 2\nedited\n")
            check("rename arrives", read(dirB, "book/3.md") == nil && read(dirB, "book/renamed.md") == "note 3\n")

            try write(dirA, "book/1.md", "back again\n")
            try write(dirA, "book/same.md", "same\nfrom a\n")
            try write(dirB, "book/same.md", "same\nfrom b\n")
            await sync("same name on both", a, b, a)
            check("made again after a delete", read(dirB, "book/1.md") == "back again\n")
            check("both texts kept", read(dirA, "book/same.md")?.contains("from a") == true && read(dirA, "book/same.md")?.contains("from b") == true)
            check("equal", all(dirA) == all(dirB))

            let (c, dirC) = try device("c")
            await sync("a third device", c)
            check("third device equal", all(dirC) == all(dirA))

            let db = CKContainer(identifier: CloudKitStore.containerID).privateCloudDatabase
            _ = try await db.modifyRecordZones(saving: [], deleting: [CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)])
            let error = await a.once()
            check("deleted from iCloud is noticed: \(String(describing: error))", error as? CloudError == .gone)
            check("and nothing is lost here", all(dirA) == all(dirC))
            a.close()
            try await CloudRemote.join(store: CloudKitStore(zone: zone), dir: dirA)
            let (again, _) = try device("a")
            await sync("put back", again)
            let (d, dirD) = try device("d")
            await sync("a new device after that", d)
            check("everything is back", all(dirD) == all(dirA) && all(dirD).count == Disk.walk(dirC).count)
        } catch { log("FAIL stopped: \(error)") }
    }
}
#endif
