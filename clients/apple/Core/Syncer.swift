import Foundation

struct SyncState: Codable {
    var vault = ""
    var seq: Int64 = 0
    var files: [String: String] = [:]
    // Changes that could not be written yet, because the note was being typed in.
    var late: [Change]?
    var mark: String?
    var device: String?
}

enum SyncError: LocalizedError {
    case otherVault
    case emptied
    case unread
    case vanished
    case missing
    case garbled

    var errorDescription: String? {
        switch self {
        case .otherVault: return String(localized: "this folder is already in sync with other notes")
        case .emptied: return String(localized: "the notes folder was replaced, so nothing is synced. put it back or restart daybook")
        case .unread: return String(localized: "part of the notes folder cannot be read")
        case .vanished: return String(localized: "many notes are gone at once, looking again")
        case .missing: return String(localized: "the notes folder is gone")
        case .garbled: return String(localized: "a note arrived damaged, trying again")
        }
    }
}

struct SyncHooks: Sendable {
    var flush: @MainActor @Sendable () -> Void = {}
    var busy: @MainActor @Sendable (String) -> Bool = { _ in false }
    var changed: @MainActor @Sendable ([String]) -> Void = { _ in }
    var listing: @MainActor @Sendable ([String: Int64]) -> Void = { _ in }
    var overlap: @MainActor @Sendable (String) -> Void = { _ in }
    var refused: @MainActor @Sendable (String, String) -> Void = { _, _ in }
    var status: @MainActor @Sendable (String?) -> Void = { _ in }
}

// Port of clients/cli/sync.go: per file the hash last agreed with the server decides who sends what.
actor Syncer {
    let api: any Remote
    let dir: URL
    let hooks: SyncHooks
    private let device: String

    private var st = SyncState()
    private var loaded = false
    private var known = false
    private var fullUntil = Date.distantPast
    private var vanishing: (paths: Set<String>, since: Date) = ([], .distantPast)
    private let power = Switch()
    private var dirty = false
    private var seen: [String: Seen] = [:]
    private var rejected: [String: String] = [:]
    private var pushed: [String: Int64] = [:]
    private var pushes = 0
    private var lastListing: [String: Int64]?
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private struct Seen: Equatable {
        var mtime: Date
        var size: Int64
        var agreed: String
    }

    init(api: any Remote, dir: URL, hooks: SyncHooks = SyncHooks(), device: String = Syncer.thisDevice) {
        self.api = api
        self.device = device
        self.dir = dir
        self.hooks = hooks
    }

    static let thisDevice: String = {
        if let id = UserDefaults.standard.string(forKey: "device") { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: "device")
        return id
    }()

    // The notes stay, only what an earlier sync remembered about them goes.
    static func forget(_ dir: URL) throws {
        for name in ["sync.json", "cloud"] {
            let url = dir.appendingPathComponent(".daybook/" + name)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }

    static func vault(of dir: URL) -> String? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(".daybook/sync.json")) else { return nil }
        return (try? JSONDecoder().decode(SyncState.self, from: data))?.vault
    }

    private var stateFile: URL { dir.appendingPathComponent(".daybook/sync.json") }

    private func abs(_ path: String) -> URL { dir.appendingPathComponent(path) }

    private func load() throws {
        if loaded { return }
        guard FileManager.default.fileExists(atPath: dir.path) else { throw SyncError.missing }
        if let data = try? Data(contentsOf: stateFile) {
            st = try JSONDecoder().decode(SyncState.self, from: data)
            // Dropbox and friends can bring the state of another device along, and that says nothing about this folder.
            if let owner = st.device, owner != device { st = SyncState() }
            known = true
        }
        if st.device != device {
            st.device = device
            dirty = true
        }
        loaded = true
    }

    private func save() throws {
        if !dirty || power.isOff { return }
        try present()
        try Disk.writeAtomic(stateFile, try JSONEncoder().encode(st))
        dirty = false
        known = true
    }

    // Lets go of the folder: whatever is still under way writes nothing anymore.
    nonisolated func close() { power.off() }

    // What was agreed on lives in the folder itself. When that is gone it is another folder, and its missing notes are not deleted ones.
    private func present() throws {
        if power.isOff { throw CancellationError() }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dir.path, isDirectory: &isDir), isDir.boolValue else { throw SyncError.missing }
        if known, !FileManager.default.fileExists(atPath: stateFile.path) { throw SyncError.emptied }
    }

    private func set(_ path: String, _ hash: String) {
        st.files[path] = hash.isEmpty ? nil : hash
        st.late?.removeAll { $0.path == path }
        dirty = true
    }

    private func local(_ path: String) -> (Data, String)? {
        guard let data = try? Data(contentsOf: abs(path)) else { return nil }
        return (data, sha256hex(data))
    }

    private func lock() async {
        if !locked {
            locked = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    private func unlock() {
        if waiters.isEmpty {
            locked = false
        } else {
            waiters.removeFirst().resume()
        }
    }

    // Check, write and tell the editor in one hop on the main actor, so no keystroke fits in between.
    private func write(_ path: String, _ data: Data, over expected: String) async throws -> Bool {
        let url = abs(path), power = power, busy = hooks.busy, changed = hooks.changed
        return try await MainActor.run { () -> Bool in
            if power.isOff || busy(path) { return false }
            if Disk.hash(url) != expected { return false }
            try Disk.writeAtomic(url, data)
            changed([path])
            return true
        }
    }

    private func drop(_ path: String, over expected: String) async -> Bool {
        let url = abs(path), root = dir, power = power, busy = hooks.busy, changed = hooks.changed
        return await MainActor.run { () -> Bool in
            if power.isOff || busy(path) { return false }
            if Disk.hash(url) != expected { return false }
            Disk.remove(url, upTo: root)
            changed([path])
            return true
        }
    }

    private func round(_ work: () async throws -> Void) async throws {
        await lock()
        defer { unlock() }
        try load()
        try present()
        await hooks.flush()
        var failure: Error?
        do { try await work() } catch { failure = error }
        try? save()
        if let failure { throw failure }
    }

    private func describe(_ error: Error) -> String {
        if error is URLError { return String(localized: "offline, kept on this device") }
        if case APIError.unauthorized = error { return String(localized: "this device is no longer paired with the server") }
        return error.localizedDescription
    }

    // Follows the server until cancelled: one request that stays open until something changes.
    func run(checkFirst: Bool = false) async {
        var quick = checkFirst, strikes = 0
        while !Task.isCancelled {
            do {
                try load()
                let since = st.seq
                let cs = try await api.changes(since: since, mark: st.mark ?? "", wait: since == 0 || quick ? 0 : st.late == nil ? 25 : 3)
                try await deliver(cs)
                quick = false
                strikes = 0
                await hooks.status(await api.trouble(refused: rejected.count))
            } catch {
                if Task.isCancelled { return }
                // One dropped request is not offline: say so only when the quick second try fails too.
                strikes += 1
                quick = true
                if strikes >= 2 { await hooks.status(describe(error)) }
                try? await Task.sleep(nanoseconds: strikes == 1 ? 1_000_000_000 : 4_000_000_000)
            }
        }
    }

    // One round without waiting: take what the server has, send what the folder has.
    @discardableResult
    func once() async -> Error? {
        do {
            try load()
            let cs = try await api.changes(since: st.seq, mark: st.mark ?? "", wait: 0)
            try await deliver(cs)
            if cs.reset { return await once() }
            return nil
        } catch {
            return error
        }
    }

    func deliver(_ cs: ChangeSet) async throws {
        try await round {
            try await self.apply(cs)
            try await self.push()
        }
    }

    // Sends what changed in the folder. Costs no request when nothing did.
    func kick() async {
        do {
            try await round { try await self.push() }
        } catch {
            if case APIError.unauthorized = error { await hooks.status(describe(error)) }
        }
    }

    func agreed(_ path: String) -> String { st.files[path] ?? "" }

    var sequence: Int64 { st.seq }

    private func apply(_ cs: ChangeSet) async throws {
        if !st.vault.isEmpty, st.vault != cs.vault { throw SyncError.otherVault }
        if cs.reset {
            st.seq = 0
            st.files = [:]
            st.late = nil
            st.mark = nil
            dirty = true
            return
        }
        let newer = Set(cs.changes.map(\.path))
        var late: [Change] = []
        for c in (st.late ?? []).filter({ !newer.contains($0.path) }) + cs.changes {
            let agreed = st.files[c.path] ?? ""
            if c.hash == agreed { continue }
            // An answer that was on its way while this device sent something newer is old news.
            if let sent = pushed[c.path], c.seq <= sent { continue }
            // The path comes off the network, and must not lead out of the folder.
            guard VaultPath.clean(c.path) == c.path else { continue }
            guard let have = Disk.hash(abs(c.path)) else {
                late.append(c)
                continue
            }
            if have == c.hash {
                set(c.path, c.hash)
            } else if have != agreed, !have.isEmpty {
                late.append(c)
            } else if c.hash.isEmpty {
                if await drop(c.path, over: have) { set(c.path, "") } else { late.append(c) }
            } else {
                let data: Data
                do {
                    data = try await fetch(c.hash)
                } catch CloudError.unreadable {
                    continue
                } catch let error where Syncer.single(error) {
                    // One damaged note does not hold up the rest.
                    rejected[c.path] = "damaged"
                    late.append(c)
                    continue
                }
                if try await write(c.path, data, over: have) { set(c.path, c.hash) } else { late.append(c) }
            }
        }
        if !late.isEmpty || st.late != nil {
            st.late = late.isEmpty ? nil : late
            dirty = true
        }
        if st.vault != cs.vault || st.seq != cs.seq || st.mark != cs.mark {
            st.vault = cs.vault
            st.seq = cs.seq
            st.mark = cs.mark
            dirty = true
        }
    }

    private func content(_ res: PutResult) async throws -> Data {
        if let text = res.content { return Data(text.utf8) }
        return try await fetch(res.hash)
    }

    // A proxy or the login page of a wifi network can answer in the server's place.
    private func fetch(_ hash: String) async throws -> Data {
        let data = try await api.object(hash)
        guard sha256hex(data) == hash else { throw SyncError.garbled }
        return data
    }

    private static func single(_ error: Error) -> Bool {
        switch error {
        case SyncError.garbled, APIError.notFound: return true
        case APIError.server(_, let code): return ![401, 403, 429, 502, 503, 504].contains(code)
        default: return false
        }
    }

    private func ahead(_ here: [String: Int64]) async throws {
        let fresh = here.filter { st.files[$0.key] == nil && rejected[$0.key] == nil && $0.value < 256 << 10 }
        guard fresh.count >= 5 else { return }
        var batch: [(path: String, data: Data)] = [], size: Int64 = 0
        func send() async throws {
            for (path, res) in try await api.ahead(batch) {
                pushed[path] = res.seq
                set(path, res.hash)
            }
            batch = []
            size = 0
        }
        for (path, bytes) in fresh.sorted(by: { $0.key < $1.key }) {
            guard let (data, _) = local(path) else { continue }
            if batch.count == 50 || size + bytes > 1 << 20 { try await send() }
            batch.append((path, data))
            size += bytes
        }
        if !batch.isEmpty { try await send() }
    }

    private func push() async throws {
        let fm = FileManager.default
        try present()
        let (found, whole) = Disk.scan(dir)
        let all = Disk.spelled(found, like: Disk.folders(of: st.files.keys), in: dir)
        // A second "Daily" next to "daily" would lock every other device out of its own days.
        let here = all.filter { !VaultPath.misspelled($0.key) || st.files[$0.key] != nil }
        var full = fullUntil > Date(), failure: Error?, failures = 0
        pushes += 1
        if pushes % 20 == 0 {
            rejected = [:]
            await api.tidy(keeping: Set(st.files.values))
        }
        if all != lastListing {
            lastListing = all
            await hooks.listing(all)
        }
        for path in all.keys where here[path] == nil && rejected[path] == nil {
            rejected[path] = "folder"
            await hooks.refused(path, String(localized: "its folder has to be called \"\(path.split(separator: "/")[0].lowercased())\""))
        }
        if !full {
            do { try await ahead(here) } catch CloudError.full { full = true } catch CloudError.refused(let why) { failure = CloudError.refused(why) }
        }
        for path in here.keys.sorted() {
            if full || failures >= 20 { break }
            if power.isOff { throw CancellationError() }
            let agreed = st.files[path] ?? ""
            let attrs = try? fm.attributesOfItem(atPath: abs(path).path)
            guard let mtime = attrs?[.modificationDate] as? Date, let size = (attrs?[.size] as? NSNumber)?.int64Value else { continue }
            let was = Seen(mtime: mtime, size: size, agreed: agreed)
            if seen[path] == was, Date().timeIntervalSince(mtime) > 2 { continue }
            if size > Int64(VaultPath.maxSize) {
                if rejected[path] == nil { await hooks.refused(path, String(localized: "too large, 16 MB is the most")) }
                rejected[path] = "large"
                continue
            }
            guard let (data, hash) = local(path), hash != agreed else {
                seen[path] = was
                continue
            }
            if rejected[path] == hash { continue }
            let res: PutResult
            do {
                res = try await api.put(path, base: agreed, data)
            } catch CloudError.full {
                full = true
                continue
            } catch APIError.server(let message, let code) where (400..<500).contains(code) {
                rejected[path] = hash
                await hooks.refused(path, message)
                continue
            } catch let error as CloudError where error.single {
                rejected[path] = hash
                failure = error
                failures += 1
                await hooks.refused(path, error.localizedDescription)
                continue
            }
            pushed[path] = res.seq
            if res.merged != true {
                set(path, res.hash)
                continue
            }
            let merged = try await content(res)
            let kept = try await write(path, merged, over: hash)
            if !kept {
                set(path, res.sent ?? hash)
                continue
            }
            set(path, res.hash)
            if res.flag == "overlap" { await hooks.overlap(path) }
        }
        if full, fullUntil < Date() { fullUntil = Date().addingTimeInterval(60) }
        try present()
        if !whole { throw SyncError.unread }
        let gone = Set(st.files.keys.filter { here[$0] == nil })
        // Most of the notes at once may be a folder that is still being moved: that has to look the same twice.
        if gone != vanishing.paths { vanishing = (gone, Date()) }
        let many = gone.count > 10 && gone.count * 2 > st.files.count
        if many, Date().timeIntervalSince(vanishing.since) < 2 { throw full ? CloudError.full : failure ?? SyncError.vanished }
        let unsent = gone.isEmpty ? [] : here.keys.filter { st.files[$0] == nil }.map { (path: $0, hash: local($0)?.1 ?? "") }
        for (path, agreed) in st.files where gone.contains(path) {
            try present()
            // A renamed note keeps its old name until the new one has arrived.
            if unsent.contains(where: { moved(path, agreed, to: $0) }) { continue }
            do {
                let res = try await api.delete(path, base: agreed)
                pushed[path] = res.seq
                rejected = [:]
                fullUntil = .distantPast
                if res.hash.isEmpty {
                    set(path, "")
                } else if try await write(path, try await content(res), over: "") {
                    set(path, res.hash)
                }
            } catch let error as CloudError where error.single || error == .full {
                failure = error
            } catch APIError.server(let message, let code) where (400..<500).contains(code) {
                failure = APIError.server(message, code)
            }
        }
        if full { throw CloudError.full }
        if let failure { throw failure }
    }

    private func moved(_ path: String, _ hash: String, to new: (path: String, hash: String)) -> Bool {
        if path.lowercased() == new.path.lowercased() { return false }
        return hash == new.hash || path.split(separator: "/").last == new.path.split(separator: "/").last
    }
}
