#if DEBUG
import Foundation

// iCloud without iCloud, for tests: saves only go through on the newest tag, bookmarks can expire, the store can go.
actor MemoryStore: CloudStore {
    private struct Row {
        var note: CloudNote
        var seq: Int
    }

    private var rows: [String: Row] = [:]
    private var seq = 0
    private var born = 0
    private var made = false
    private var user = "someone"
    private var failure: Error?
    private var inBetween: (@Sendable (MemoryStore) async -> Void)?
    private(set) var saves = 0
    private var loses = false
    private var fullFor: String?
    private var halfway = false
    private var reset = false
    private var dark = Set<String>()

    // The next save lands, but nobody hears about it.
    func loseNextReply(_ on: Bool = true) { loses = on }
    func full(for path: String?) { fullFor = path }
    func resetKeys(halfway: Bool) {
        reset = true
        self.halfway = halfway
    }
    func darken(_ path: String, _ on: Bool) {
        if on { dark.insert(CloudRemote.key(path)) } else { dark.remove(CloudRemote.key(path)) }
    }

    func fail(_ error: Error?) { failure = error }
    func become(_ name: String) { user = name }
    func beforeNextSave(_ work: @escaping @Sendable (MemoryStore) async -> Void) { inBetween = work }
    func live() -> [String: Data] { Dictionary(uniqueKeysWithValues: rows.values.compactMap { row in row.note.data.map { (row.note.path, $0) } }) }

    func wipe() {
        rows = [:]
        made = false
        seq += 1
        born = seq
    }

    private func check() throws {
        if let failure { throw failure }
        if reset { throw CloudError.keysReset }
        if !made { throw CloudError.gone }
    }

    func account() async throws -> String {
        if let failure { throw failure }
        return user
    }

    func exists() async throws -> Bool {
        if reset { throw CloudError.keysReset }
        return made
    }

    func open() async throws { made = true }
    func listen() async throws {}

    func rebuild() async throws {
        wipe()
        reset = false
        if halfway {
            halfway = false
            throw URLError(.notConnectedToInternet)
        }
        made = true
    }

    func changes(since token: Data?) async throws -> CloudPage {
        try check()
        let since = token.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 0
        if token != nil, since < born { throw CloudError.expired }
        let next = rows.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }
        let page = next.prefix(3), last = page.last?.seq ?? max(seq, since)
        let seen = page.filter { !dark.contains($0.note.key) }.map { row -> CloudNote in
            guard let data = row.note.data, data.count > 1000 else { return row.note }
            return CloudNote(key: row.note.key, path: row.note.path, tag: row.note.tag, elsewhere: sha256hex(data))
        }
        return CloudPage(notes: seen, token: Data(String(last).utf8), more: next.count > page.count, unreadable: page.map(\.note.key).filter(dark.contains))
    }

    func load(_ key: String) async throws -> CloudNote? {
        try check()
        if dark.contains(key) { throw CloudError.unreadable }
        return rows[key]?.note
    }

    func save(_ notes: [CloudNote]) async throws -> [String: CloudSaved] {
        if let work = inBetween {
            inBetween = nil
            await work(self)
        }
        try check()
        if let fullFor, notes.contains(where: { $0.path == fullFor && $0.data != nil }) { throw CloudError.full }
        saves += 1
        var out: [String: CloudSaved] = [:]
        for note in notes {
            guard rows[note.key]?.note.tag == note.tag else {
                out[note.key] = .conflict
                continue
            }
            seq += 1
            var kept = note
            kept.tag = Data("tag \(seq)".utf8)
            rows[note.key] = Row(note: kept, seq: seq)
            out[note.key] = .saved(kept.tag!)
        }
        if loses {
            loses = false
            throw URLError(.networkConnectionLost)
        }
        return out
    }
}
#endif
