import Foundation

// Plays the daybook server on top of iCloud: a local index stands in for the server's log, and merging happens here.
actor CloudRemote: Remote {
    struct Entry: Codable, Equatable {
        var hash: String
        var seq: Int64
    }

    struct Index: Codable {
        var vault = ""
        var opened = false
        var token: Data?
        // Counting from the time makes a lost index start past everything the sync has seen of the old one.
        var seq: Int64
        var floor: Int64
        var notes: [String: Entry] = [:]
        var unreadable: Set<String>?

        init() {
            seq = Int64(Date().timeIntervalSince1970 * 1000)
            floor = seq
        }
    }

    private struct Tag: Codable {
        var path: String
        var hash: String
        var data: Data
    }

    // What a save was made of, kept until iCloud confirms it.
    private struct Sent: Codable, Equatable {
        var hash: String
        var mine: String
        var base: String
    }

    static let prefix = "icloud:"

    private let store: any CloudStore
    private let root: URL
    private let dir: URL
    private let power = Switch()
    private var index = Index()
    private var loaded = false
    private var verified = false
    private var listening = false
    private var names: [String: String]?
    private var folders: [String: String]?
    private var retried = Date.distantPast
    private var fetched = Date.distantPast
    private var paused = Date.distantPast
    private var poked = false
    private var napping: Task<Void, Never>?
    private var littered = true
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(store: any CloudStore, dir: URL) {
        self.store = store
        root = dir
        self.dir = dir.appendingPathComponent(".daybook/cloud")
    }

    static func key(_ path: String) -> String { sha256hex(Data(path.lowercased().utf8)) }

    // Checks the account and forgets what an earlier sync left in the folder, unless it was this very one.
    static func join(store: any CloudStore, dir: URL) async throws {
        let vault = prefix + (try await store.account())
        do {
            if try await store.exists(), Syncer.vault(of: dir) == vault { return }
        } catch CloudError.keysReset {
            try await store.rebuild()
        }
        try await store.open()
        try Syncer.forget(dir)
    }

    nonisolated func close() { power.off() }

    // MARK: on disk

    private var indexFile: URL { dir.appendingPathComponent("index.json") }
    private func objectFile(_ hash: String) -> URL { dir.appendingPathComponent("objects/" + hash) }
    private func tagFile(_ path: String) -> URL { dir.appendingPathComponent("tags/" + CloudRemote.key(path)) }

    private func load() throws {
        if loaded { return }
        if let data = try? Data(contentsOf: indexFile), let found = try? JSONDecoder().decode(Index.self, from: data) { index = found }
        loaded = true
    }

    private func present() throws {
        if power.isOff { throw CancellationError() }
        guard FileManager.default.fileExists(atPath: root.path) else { throw SyncError.missing }
    }

    private func persist() throws {
        try present()
        try Disk.writeAtomic(indexFile, try JSONEncoder().encode(index))
    }

    private func stash(_ data: Data, _ hash: String) throws {
        if stashed(hash) != nil { return }
        try present()
        try Disk.writeAtomic(objectFile(hash), data)
        littered = true
    }

    private func stashed(_ hash: String) -> Data? {
        guard let data = try? Data(contentsOf: objectFile(hash)), sha256hex(data) == hash else { return nil }
        return data
    }

    // The tag is only good for the content it came with, so a crash between two writes ends in a conflict and never in an overwrite.
    private func tag(_ path: String) -> Data? {
        guard let data = try? Data(contentsOf: tagFile(path)), let tag = try? JSONDecoder().decode(Tag.self, from: data),
              tag.hash == index.notes[tag.path]?.hash else { return nil }
        return tag.data
    }

    private func setTag(_ path: String, _ hash: String, _ data: Data?) throws {
        guard let data else { return }
        try present()
        try Disk.writeAtomic(tagFile(path), try JSONEncoder().encode(Tag(path: path, hash: hash, data: data)))
    }

    private func sentFile(_ path: String) -> URL { dir.appendingPathComponent("sent/" + CloudRemote.key(path)) }

    private func sent(_ path: String) -> [Sent] {
        (try? Data(contentsOf: sentFile(path))).flatMap { try? JSONDecoder().decode([Sent].self, from: $0) } ?? []
    }

    private func sending(_ path: String, _ hash: String, of mine: String, on base: String) throws {
        let next = Sent(hash: hash, mine: mine, base: base)
        try present()
        try Disk.writeAtomic(sentFile(path), try JSONEncoder().encode((sent(path).filter { $0 != next } + [next]).suffix(20)))
    }

    private func confirmed(_ path: String) { try? FileManager.default.removeItem(at: sentFile(path)) }

    // MARK: one at a time

    private func exclusive<T: Sendable>(_ work: () async throws -> T) async throws -> T {
        if locked {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            locked = true
        }
        defer {
            if waiters.isEmpty {
                locked = false
            } else {
                waiters.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        try present()
        try load()
        let left = paused.timeIntervalSinceNow
        if left > 0 { throw CloudError.busy(left) }
        do {
            try await ready()
            return try await work()
        } catch CloudError.busy(let wait) {
            paused = Date().addingTimeInterval(min(max(wait, 1), 300))
            throw CloudError.busy(wait)
        } catch CloudError.keysReset {
            restart()
            index.opened = false
            try persist()
            try await store.rebuild()
            throw CloudError.keysReset
        }
    }

    private func ready() async throws {
        if !verified {
            let vault = CloudRemote.prefix + (try await store.account())
            if !index.vault.isEmpty, index.vault != vault { throw CloudError.otherAccount }
            if index.vault.isEmpty {
                index.vault = vault
                try persist()
            }
            verified = true
        }
        if !index.opened {
            try await store.open()
            index.opened = true
            try persist()
        }
        if !listening {
            listening = true
            do { try await store.listen() } catch { listening = false }
        }
    }

    // Everything counts as new again: the sync compares all its files afresh.
    private func restart() {
        index.token = nil
        index.notes = [:]
        index.seq += 1
        index.floor = index.seq
        index.unreadable = nil
        names = nil
        folders = nil
    }

    // MARK: index

    @discardableResult
    private func enter(_ path: String, _ hash: String) -> Entry {
        if let known = index.notes[path], known.hash == hash { return known }
        let was = index.notes[path]?.hash ?? ""
        index.seq += 1
        let entry = Entry(hash: hash, seq: index.seq)
        index.notes[path] = entry
        if was.isEmpty != hash.isEmpty {
            names?[path.lowercased()] = hash.isEmpty ? nil : path
            folders = nil
        }
        return entry
    }

    private func valid(_ note: CloudNote) -> Bool {
        VaultPath.clean(note.path) == note.path && CloudRemote.key(note.path) == note.key
    }

    // A note can come back under another spelling of its name, then the old spelling is gone.
    private func take(_ note: CloudNote) throws {
        guard valid(note) else { return }
        let hash = note.hash
        if let data = note.data { try stash(data, hash) }
        if let other = known(note.path), other != note.path { enter(other, "") }
        // Somebody else's version came after ours, so ours has nothing left to explain.
        if index.notes[note.path]?.hash != hash, !sent(note.path).contains(where: { $0.hash == hash }) { confirmed(note.path) }
        enter(note.path, hash)
    }

    private func known(_ path: String) -> String? {
        if names == nil {
            names = [:]
            for (path, entry) in index.notes where !entry.hash.isEmpty { names?[path.lowercased()] = path }
        }
        return names?[path.lowercased()]
    }

    private static func parents(_ path: String) -> [String] {
        var out: [String] = [], dir = VaultPath.folder(path)
        while !dir.isEmpty {
            out.append(dir + "/")
            dir = VaultPath.folder(dir)
        }
        return out
    }

    private func clash(_ path: String) -> String? {
        if let other = known(path) { return other == path ? nil : other }
        if folders == nil {
            var all: [String: String] = [:]
            for (path, entry) in index.notes where !entry.hash.isEmpty {
                for dir in CloudRemote.parents(path) { all[dir.lowercased()] = dir }
            }
            folders = all
        }
        for dir in CloudRemote.parents(path) {
            if let other = folders?[dir.lowercased()], other != dir { return other }
        }
        return nil
    }

    // MARK: what the sync asks

    func poke() {
        poked = true
        napping?.cancel()
    }

    // Another account may have signed in.
    func recheck() {
        verified = false
        listening = false
        poke()
    }

    private func nap(_ seconds: Int) async {
        if poked { return }
        let task = Task<Void, Never> { try? await Task.sleep(nanoseconds: UInt64(seconds) * 1_000_000_000) }
        napping = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        napping = nil
    }

    func changes(since: Int64, mark: String, wait: Int) async throws -> ChangeSet {
        try present()
        try load()
        if wait > 0, !index.vault.isEmpty, verified {
            if index.seq <= since {
                await nap(wait)
            } else if !poked, Date().timeIntervalSince(fetched) < Double(wait) {
                return answer(since)
            }
        }
        return try await exclusive {
            poked = false
            try await fetch()
            fetched = Date()
            return answer(since)
        }
    }

    private func answer(_ since: Int64) -> ChangeSet {
        let reset = since > 0 && (since < index.floor || since > index.seq)
        let list = index.notes.filter { $0.value.seq > since }.sorted { $0.value.seq < $1.value.seq }
            .map { Change(path: $0.key, hash: $0.value.hash, size: 0, seq: $0.value.seq, time: "", by: "") }
        return ChangeSet(vault: index.vault, seq: index.seq, reset: reset, changes: reset ? [] : list)
    }

    private func fetch() async throws {
        do {
            var more = true
            while more {
                let page = try await store.changes(since: index.token)
                for note in page.notes { try take(note) }
                index.token = page.token
                miss(page.unreadable)
                try persist()
                for note in page.notes where valid(note) { try setTag(note.path, note.hash, note.tag) }
                more = page.more
            }
            try await retry()
        } catch CloudError.expired {
            try await relist()
        }
    }

    private func miss(_ keys: [String]) {
        if !keys.isEmpty { index.unreadable = (index.unreadable ?? []).union(keys) }
    }

    // Notes that could not be read are asked for again now and then, one by one, and hold nobody up.
    private func retry() async throws {
        guard let keys = index.unreadable, !keys.isEmpty, Date().timeIntervalSince(retried) > 60 else { return }
        retried = Date()
        for key in keys.prefix(20) {
            do {
                let note = try await store.load(key)
                index.unreadable?.remove(key)
                if let note, valid(note) {
                    if index.notes[note.path]?.hash == note.hash { index.notes[note.path] = nil }
                    try take(note)
                    try persist()
                    try setTag(note.path, note.hash, note.tag)
                }
            } catch CloudError.unreadable {} catch { break }
        }
        try persist()
    }

    func trouble(refused: Int) async -> String? {
        if refused > 0 { return refused == 1 ? String(localized: "1 note is not synced") : String(localized: "\(refused) notes are not synced") }
        let count = index.unreadable?.count ?? 0
        return count == 0 ? nil : count == 1 ? String(localized: "1 note in iCloud cannot be read") : String(localized: "\(count) notes in iCloud cannot be read")
    }

    // The bookmark is too old: read everything. Notes that vanished without a trace mean the store was made anew.
    private func relist() async throws {
        var token: Data?, more = true, seen = Set<String>(), lost: [String] = [], tags: [(String, String, Data?)] = []
        while more {
            let page = try await store.changes(since: token)
            for note in page.notes where valid(note) {
                seen.insert(note.key)
                try take(note)
                tags.append((note.path, note.hash, note.tag))
            }
            seen.formUnion(page.unreadable)
            lost += page.unreadable
            token = page.token
            more = page.more
        }
        if index.notes.contains(where: { !$0.value.hash.isEmpty && !seen.contains(CloudRemote.key($0.key)) }) {
            let kept = index.notes.filter { seen.contains(CloudRemote.key($0.key)) }.sorted { $0.value.seq < $1.value.seq }
            restart()
            for (path, entry) in kept { enter(path, entry.hash) }
        }
        index.token = token
        index.unreadable = Set(lost)
        try persist()
        for (path, hash, tag) in tags { try setTag(path, hash, tag) }
    }

    func object(_ hash: String) async throws -> Data {
        if let data = stashed(hash) { return data }
        return try await exclusive {
            guard let path = index.notes.first(where: { $0.value.hash == hash })?.key else { throw APIError.notFound }
            do { try await refresh(path) } catch CloudError.unreadable {
                miss([CloudRemote.key(path)])
                try persist()
                throw CloudError.unreadable
            }
            guard let data = stashed(hash) else { throw APIError.notFound }
            return data
        }
    }

    private func refresh(_ path: String) async throws {
        if let note = try await store.load(CloudRemote.key(path)) {
            try take(note)
            try persist()
            if valid(note) { try setTag(note.path, note.hash, note.tag) }
        } else {
            index.notes[path] = nil
            names = nil
            folders = nil
            try persist()
            try? FileManager.default.removeItem(at: tagFile(path))
        }
    }

    // Nil means someone else was first and the index now knows what they wrote.
    private func write(_ path: String, _ data: Data?, _ hash: String, of mine: String = "", on base: String = "") async throws -> Entry? {
        let key = CloudRemote.key(path)
        if !mine.isEmpty { try sending(path, hash, of: mine, on: base) }
        let result = try await store.save([CloudNote(key: key, path: path, data: data, tag: tag(path))])[key]
        switch result {
        case .saved(let tag):
            let entry = enter(path, hash)
            try persist()
            try setTag(path, hash, tag)
            confirmed(path)
            return entry
        case .refused(let why):
            throw APIError.server(why, 400)
        case .conflict, .none:
            do { try await refresh(path) } catch CloudError.unreadable { throw APIError.server(String(localized: "the one in iCloud cannot be read"), 409) }
            return nil
        }
    }

    func put(_ path: String, base: String, _ data: Data) async throws -> PutResult {
        guard VaultPath.clean(path) == path else { throw APIError.server(String(localized: "that name cannot be synced"), 400) }
        let sent = sha256hex(data)
        return try await exclusive {
            try stash(data, sent)
            for _ in 0..<6 {
                if let other = clash(path) { throw APIError.server(String(localized: "\(other) differs only by case"), 409) }
                let head = index.notes[path], current = head?.hash ?? ""
                if let head, current == sent {
                    confirmed(path)
                    return PutResult(hash: sent, seq: head.seq, sent: sent)
                }
                var body = data, hash = sent, overlap = false
                if !current.isEmpty, current != base {
                    guard let theirs = stashed(current) else {
                        do { try await refresh(path) } catch CloudError.unreadable { throw APIError.server(String(localized: "the one in iCloud cannot be read"), 409) }
                        continue
                    }
                    // A save whose answer got lost: what is there was made here, so merge from what it was made of.
                    let from = self.sent(path).last { $0.hash == current && $0.base == base }?.mine ?? base
                    if Merge.mergeable(theirs), Merge.mergeable(data) {
                        let old = from.isEmpty ? nil : stashed(from)
                        (body, overlap) = Merge.three(old ?? Data(), theirs, data)
                        hash = sha256hex(body)
                        try stash(body, hash)
                    } else if from == current {
                        body = data
                    } else {
                        guard try await aside(path, data, sent) else { continue }
                        return PutResult(hash: current, seq: index.notes[path]?.seq ?? index.seq, sent: sent, merged: true, flag: "overlap")
                    }
                }
                if hash == current, let head {
                    confirmed(path)
                    return PutResult(hash: hash, seq: head.seq, sent: sent, merged: true)
                }
                if let entry = try await write(path, body, hash, of: sent, on: base) {
                    return PutResult(hash: hash, seq: entry.seq, sent: sent, merged: hash != sent, flag: overlap ? "overlap" : nil)
                }
            }
            throw CloudError.busy(5)
        }
    }

    // Two versions of something that is not text: iCloud keeps no history, so the second one gets a name of its own.
    private func aside(_ path: String, _ data: Data, _ hash: String) async throws -> Bool {
        let name = path.split(separator: "/").last.map(String.init) ?? path
        let ext = (name as NSString).pathExtension
        let stem = ext.isEmpty ? path : String(path.dropLast(ext.count + 1))
        for n in 2..<100 {
            let copy = "\(stem) \(n)" + (ext.isEmpty ? "" : "." + ext)
            if let entry = index.notes[copy], entry.hash == hash { return true }
            if known(copy) != nil { continue }
            guard VaultPath.clean(copy) == copy else { throw APIError.server(String(localized: "changed in two places"), 409) }
            return try await write(copy, data, hash) != nil
        }
        throw APIError.server(String(localized: "changed in two places"), 409)
    }

    // A delete leaves an empty record behind: iCloud deletes without looking, and an edit has to win from a delete.
    func delete(_ path: String, base: String) async throws -> PutResult {
        try await exclusive {
            for _ in 0..<6 {
                guard let head = index.notes[path], !head.hash.isEmpty else { return PutResult(hash: "", seq: index.seq) }
                if head.hash != base { return PutResult(hash: head.hash, seq: head.seq) }
                if let entry = try await write(path, nil, "") { return PutResult(hash: "", seq: entry.seq) }
            }
            throw CloudError.busy(5)
        }
    }

    // Many new notes in one request, for the first sync. Whatever does not go through takes the ordinary way after this.
    func ahead(_ files: [(path: String, data: Data)]) async throws -> [String: PutResult] {
        try await exclusive {
            var batch: [String: (path: String, data: Data, hash: String)] = [:]
            var spelled: [String: String] = [:]
            for file in files where index.notes[file.path] == nil && VaultPath.clean(file.path) == file.path && clash(file.path) == nil {
                let names = [file.path] + CloudRemote.parents(file.path)
                if names.contains(where: { spelled[$0.lowercased(), default: $0] != $0 }) { continue }
                for name in names { spelled[name.lowercased()] = name }
                batch[CloudRemote.key(file.path)] = (file.path, file.data, sha256hex(file.data))
            }
            if batch.isEmpty { return [:] }
            for file in batch.values {
                try stash(file.data, file.hash)
                try sending(file.path, file.hash, of: file.hash, on: "")
            }
            let results = try await store.save(batch.map { CloudNote(key: $0.key, path: $0.value.path, data: $0.value.data) })
            var out: [String: PutResult] = [:], tags: [(String, String, Data)] = []
            for (key, file) in batch {
                guard case .saved(let tag) = results[key] else { continue }
                let entry = enter(file.path, file.hash)
                tags.append((file.path, file.hash, tag))
                out[file.path] = PutResult(hash: file.hash, seq: entry.seq, sent: file.hash)
            }
            try persist()
            for (path, hash, tag) in tags {
                try setTag(path, hash, tag)
                confirmed(path)
            }
            let refusals = results.values.compactMap { result -> String? in if case .refused(let why) = result { why } else { nil } }
            if out.isEmpty, refusals.count == batch.count, batch.count > 1 { throw CloudError.refused(refusals[0]) }
            return out
        }
    }

    // Old versions go once neither side needs them to merge against.
    func tidy(keeping: Set<String>) async {
        _ = try? await exclusive {
            guard littered else { return }
            var keeping = keeping
            for file in (try? FileManager.default.contentsOfDirectory(at: dir.appendingPathComponent("sent"), includingPropertiesForKeys: nil)) ?? [] {
                if let data = try? Data(contentsOf: file), let made = try? JSONDecoder().decode([Sent].self, from: data) { keeping.formUnion(made.map(\.mine)) }
            }
            let live = Set(index.notes.values.map(\.hash))
            let folder = dir.appendingPathComponent("objects")
            for file in try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.fileSizeKey]) {
                let hash = file.lastPathComponent
                let big = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0 > Merge.limit
                if big ? live.contains(hash) && !keeping.contains(hash) : live.contains(hash) || keeping.contains(hash) { continue }
                try? FileManager.default.removeItem(at: file)
            }
            littered = false
        }
    }
}
