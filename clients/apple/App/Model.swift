import CloudKit
import Observation
import SwiftUI

@MainActor
@Observable
final class Doc: Identifiable {
    nonisolated let id = UUID()
    var path: String?
    var url: URL?
    var freshDir: String?
    var text = ""
    var version = 0
    var dirty = false
    var binary = false
    var note = ""
    var outside = false
    @ObservationIgnored var autofocus = false
    @ObservationIgnored var diskHash = ""
    @ObservationIgnored private var base = Data()
    @ObservationIgnored private var unread = false
    @ObservationIgnored weak var editor: EditorCore?
    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored private var mtime: Date?
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var turns = 0
    @ObservationIgnored private var trail: (list: [String], at: Int)?

    init(path: String, url: URL, model: AppModel) {
        self.path = path
        self.url = url
        self.model = model
        load()
    }

    init(fresh dir: String, model: AppModel) {
        freshDir = dir
        text = "# "
        autofocus = true
        self.model = model
    }

    init(outside url: URL, model: AppModel) {
        self.url = url
        self.model = model
        outside = true
        load()
    }

    var name: String { path ?? url?.lastPathComponent ?? "" }

    // A word is halfway through being typed, in Japanese or on dictation, and a new text would throw it away.
    var composing: Bool { editor?.host?.composing ?? false }

    var plain: Bool {
        if freshDir != nil { return false }
        return !VaultPath.isMarkdown(name) || text.utf16.count > 300_000
    }

    private func stamp() -> Date? {
        guard let url else { return nil }
        return (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date
    }

    func load() {
        guard let url else { return }
        unread = false
        base = Data()
        if let data = try? Data(contentsOf: url) {
            diskHash = sha256hex(data)
            base = data
            if data.count <= 2 << 20, !data.contains(0), let s = String(data: data, encoding: .utf8) {
                text = s
                binary = false
            } else {
                text = ""
                binary = true
            }
        } else {
            unread = Disk.exists(url)
            diskHash = ""
            text = ""
            binary = unread
            if unread { note = String(localized: "this file cannot be read right now") }
        }
        mtime = stamp()
        version += 1
        editor?.sync()
    }

    // Another program, or the sync, may have written the file.
    func reloadIfChanged() {
        guard !dirty, !composing, let url else { return }
        let now = stamp()
        if unread {
            guard Disk.hash(url) != nil else { return }
            note = ""
            load()
            return
        }
        if now == mtime, (now != nil) == !diskHash.isEmpty { return }
        mtime = now
        if Disk.hash(url) == diskHash { return }
        note = ""
        load()
    }

    private func later() {
        saving?.cancel()
        guard freshDir == nil else {
            model?.draft(self)
            return
        }
        saving = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            if !Task.isCancelled { self?.save() }
        }
    }

    func edited(_ next: String) {
        if next == text { return }
        text = next
        dirty = true
        trail = nil
        turns += 1
        note = ""
        model?.typed = Date()
        later()
    }

    // A change that was not typed: the editor takes it over.
    func replace(_ next: String) {
        if next == text { return }
        edited(next)
        version += 1
        editor?.sync()
    }

    // An open note keeps its own undo; one that is out of view only gets the new text.
    func cut(lines: Range<Int>) {
        guard let edit = EditEngine.cut(text as NSString, lines: lines) else { return }
        if let editor, editor.host != nil {
            editor.perform(edit, reveal: false)
        } else {
            replace(EditEngine.apply(edit, to: text as NSString))
        }
        save()
    }

    func save() {
        saving?.cancel()
        guard dirty, !binary, let url else { return }
        do {
            var data = Data(text.utf8), note = ""
            guard let now = Disk.hash(url) else { throw CocoaError(.fileReadNoPermission) }
            // Another program wrote the file since it was read here: keep both.
            if !now.isEmpty, now != diskHash, let theirs = try? Data(contentsOf: url), theirs != data {
                if composing { return later() }
                guard Merge.mergeable(theirs) else { throw CocoaError(.fileWriteUnknown) }
                let both = Merge.three(base, theirs, data)
                data = both.merged
                text = String(decoding: data, as: UTF8.self)
                if both.overlap { note = String(localized: "changed by another program too, both versions kept") }
                version += 1
                editor?.sync()
            } else if diskHash.isEmpty, text.isEmpty {
                dirty = false
                return
            }
            if outside {
                try Disk.replace(url, data)
            } else {
                try Disk.writeAtomic(url, data)
            }
            if !note.isEmpty { self.note = note }
            base = data
            diskHash = sha256hex(data)
            mtime = stamp()
            dirty = false
            model?.saved(self)
        } catch {
            note = error.localizedDescription
        }
    }

    // Steps through the saved versions of the note. Every step is an ordinary edit, so going back throws nothing away.
    @discardableResult
    func travel(_ step: Int) async -> Bool {
        guard let path, !outside, let model, let api = model.api else { return false }
        let was = turns
        do {
            if trail == nil {
                if step > 0 { return false }
                save()
                await model.syncNow()
                var list: [String] = []
                for e in try await api.history(path) where !e.hash.isEmpty && e.hash != list.last { list.append(e.hash) }
                guard turns == was, let at = list.lastIndex(of: diskHash) else { return false }
                trail = (list, at)
            }
            guard var t = trail else { return false }
            let at = t.at + step
            guard at >= 0, at < t.list.count else { return false }
            let data = try await api.object(t.list[at])
            guard trail != nil, turns == was, !composing, sha256hex(data) == t.list[at], let body = String(data: data, encoding: .utf8) else { return false }
            t.at = at
            text = body
            version += 1
            dirty = true
            trail = t
            later()
            return true
        } catch {
            return false
        }
    }
}

enum Route: Equatable {
    case day(Day)
    case note(String)
    case fresh
    case settings
}

enum Pane {
    case calendar, book
}

struct Binned {
    let id = UUID()
    let doc: Doc
    let name: String
    let size: Int64
    let hash: String
    let route: Route
    let fresh: Bool
}

struct Hit: Identifiable {
    let id = UUID()
    var route: Route
    var label: String
    var sub: String
    var path: String?
    var past = false
}

@MainActor
@Observable
final class AppModel {
    static let shared = AppModel()

    var identity: Identity?
    private(set) var cloud = UserDefaults.standard.bool(forKey: "cloud")
    var folder: URL?
    var files: [String: Int64] = [:] {
        didSet { readTitles() }
    }
    private(set) var titles: [String: String] = [:]
    var route: Route = .day(.today)
    var pane: Pane = .calendar
    var sideShown = UserDefaults.standard.object(forKey: "side") as? Bool ?? true
    var narrowSide = false
    // The day a swipe has reached past the middle, before the pages come to rest.
    var leaning: Day?
    var month = Day.today
    var finding = false
    var offline: String?
    var synced: Date?
    var pending = false
    var freshDoc: Doc? {
        didSet { if freshDoc == nil { UserDefaults.standard.removeObject(forKey: "draft") } }
    }
    // The chosen notes folder that is not there right now, like one on a drive that is not connected.
    var missing: String?
    var pinned: String?
    var welcoming = false
    var replaying = false
    var typing = false
    var formats: Set<Format> = []
    var focusedID: UUID?
    var binned: Binned?
    var forward = true
    var recent: [String] = UserDefaults.standard.stringArray(forKey: "recent") ?? []
    var openFolders = Set(UserDefaults.standard.stringArray(forKey: "open") ?? [])
    @ObservationIgnored weak var focused: Doc?
    @ObservationIgnored var typed = Date.distantPast
    @ObservationIgnored private(set) var api: API?
    @ObservationIgnored private var docs: [String: Doc] = [:]
    @ObservationIgnored private(set) var syncer: Syncer?
    @ObservationIgnored private var icloud: CloudRemote?
    @ObservationIgnored private var store: (any CloudStore)?
    @ObservationIgnored private var tasks: [Task<Void, Never>] = []
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private var binTimer: Task<Void, Never>?
    @ObservationIgnored private var away = false
    @ObservationIgnored private var stamps: [String: Date] = [:]
    @ObservationIgnored private var reading: Task<Void, Never>?
    // This turn of the day was already felt halfway, so arriving stays silent.
    @ObservationIgnored private(set) var felt = false
    @ObservationIgnored private var before: Route?
    @ObservationIgnored private var lastDay = Day.today
    @ObservationIgnored private var scoped: URL?

    init() {
        identity = cloud ? nil : Keychain.load()
        restoreFolder()
        start()
        recover()
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.icloud?.recheck() }
        }
        #if DEBUG
        let spec = (ProcessInfo.processInfo.environment["DAYBOOK_PAIR"] ?? "").split(separator: " ").map(String.init)
        if !ready, spec.count == 3 {
            Task {
                try? await pair(url: spec[0], code: spec[1], name: spec[2])
                welcoming = false
            }
        }
        #endif
    }

    #if DEBUG
    // For tests: a model that knows one folder and touches nothing of the person's own.
    init(testing folder: URL, store: (any CloudStore)? = nil) {
        cloud = store != nil
        self.store = store
        self.folder = folder
    }
    #endif

    // There is somewhere to sync with: a server this device is paired with, or iCloud.
    var ready: Bool { identity != nil || cloud }

    // The keyboard is up, which only a phone or a tablet makes room for.
    var keyboard: Bool {
        #if os(iOS)
        return typing
        #else
        return false
        #endif
    }

    // MARK: folder

    static var defaultFolder: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        #if os(macOS)
        return docs.appendingPathComponent("daybook")
        #else
        return docs
        #endif
    }

    private func restoreFolder() {
        folder = AppModel.defaultFolder
        #if os(macOS)
        guard let data = UserDefaults.standard.data(forKey: "folder") else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, options: .withSecurityScope, bookmarkDataIsStale: &stale) else {
            folder = nil
            missing = UserDefaults.standard.string(forKey: "folderPath") ?? ""
            return
        }
        if url.startAccessingSecurityScopedResource() { scoped = url }
        guard FileManager.default.fileExists(atPath: url.path) else {
            scoped?.stopAccessingSecurityScopedResource()
            scoped = nil
            folder = nil
            missing = url.path
            return
        }
        UserDefaults.standard.set(url.path, forKey: "folderPath")
        if stale, let fresh = try? url.bookmarkData(options: .withSecurityScope) { UserDefaults.standard.set(fresh, forKey: "folder") }
        folder = url
        #endif
    }

    #if os(macOS)
    // Looks again for the folder that was missing.
    func findFolder() {
        missing = nil
        restoreFolder()
        docs = [:]
        if folder != nil {
            start()
            recover()
        }
    }

    func choose(folder url: URL) {
        missing = nil
        scoped?.stopAccessingSecurityScopedResource()
        scoped = nil
        if let data = try? url.bookmarkData(options: .withSecurityScope) {
            UserDefaults.standard.set(data, forKey: "folder")
            UserDefaults.standard.set(url.path, forKey: "folderPath")
        }
        if url.startAccessingSecurityScopedResource() { scoped = url }
        empty()
        flush()
        folder = url
        docs = [:]
        start()
    }
    #endif

    // MARK: sync

    func start() {
        stop()
        guard let folder else { return }
        let remote: any Remote
        if cloud {
            let icloud = CloudRemote(store: cloudStore(), dir: folder)
            self.icloud = icloud
            remote = icloud
        } else {
            guard let identity, let key = identity.key else { return }
            let api = API(base: identity.url, name: identity.name, key: key)
            self.api = api
            remote = api
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var hooks = SyncHooks()
        hooks.flush = { [weak self] in self?.flush() }
        hooks.busy = { [weak self] path in self?.docs[path].map { $0.dirty || $0.composing } ?? false }
        hooks.changed = { [weak self] paths in self?.changed(paths) }
        hooks.listing = { [weak self] listing in self?.list(listing) }
        hooks.overlap = { [weak self] path in self?.docs[path]?.note = String(localized: "merged with another device, both versions kept") }
        hooks.refused = { [weak self] path, message in self?.docs[path]?.note = String(localized: "not synced: \(message)") }
        hooks.status = { [weak self] message in
            self?.offline = message
            if message == nil { self?.synced = Date() }
        }
        let syncer = Syncer(api: remote, dir: folder, hooks: hooks)
        self.syncer = syncer
        relist()
        polling = Task { await syncer.run(checkFirst: true) }
        tasks = [
            Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    self?.poll()
                    await syncer.kick()
                }
            },
        ]
    }

    func stop() {
        polling?.cancel()
        polling = nil
        tasks.forEach { $0.cancel() }
        tasks = []
        syncer?.close()
        icloud?.close()
        syncer = nil
        api = nil
        icloud = nil
    }

    func flush() {
        for doc in docs.values where doc.dirty { doc.save() }
    }

    private func changed(_ paths: [String]) {
        for path in paths { docs[path]?.reloadIfChanged() }
        #if os(iOS)
        if paths.contains(where: { $0.hasPrefix("daily/") }) { glance() }
        #endif
    }

    private func poll() {
        for doc in docs.values { doc.reloadIfChanged() }
        wake()
    }

    // A window left open overnight moves to the new day.
    func wake() {
        let now = Day.today
        // Not under the hands of someone who is still typing past midnight.
        if now == lastDay || Date().timeIntervalSince(typed) > 300 {
            if now != lastDay, route == .day(lastDay) { go(.day(now)) }
            lastDay = now
        }
        if !ready, let found = Keychain.load() {
            identity = found
            start()
        }
        guard away, let syncer else { return }
        away = false
        polling?.cancel()
        polling = Task { await syncer.run(checkFirst: true) }
    }

    // What the book calls each note: its first line, read again only for files that changed.
    private func readTitles() {
        guard let folder else { return }
        let paths = files.keys.filter { !$0.hasPrefix("daily/") && VaultPath.isMarkdown($0) }, known = stamps
        reading?.cancel()
        reading = Task {
            let found = await Task.detached { () -> [(String, Date, String)] in
                paths.compactMap { path in
                    let url = folder.appendingPathComponent(path)
                    guard let stamp = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date, known[path] != stamp,
                          let file = try? FileHandle(forReadingFrom: url) else { return nil }
                    defer { try? file.close() }
                    return (path, stamp, VaultPath.titleOf(String(decoding: (try? file.read(upToCount: 4096)) ?? Data(), as: UTF8.self)))
                }
            }.value
            if Task.isCancelled || found.isEmpty { return }
            var next = titles
            for (path, stamp, title) in found {
                stamps[path] = stamp
                next[path] = title
            }
            if next != titles { titles = next }
        }
    }

    func saved(_ doc: Doc) {
        if let path = doc.path, !doc.outside, !path.hasPrefix("daily/"), VaultPath.isMarkdown(path) {
            let title = VaultPath.titleOf(String(doc.text.prefix(4096)))
            if titles[path] != title { titles[path] = title }
        }
        if let path = doc.path, files[path] == nil, binned?.doc !== doc { files[path] = Int64(doc.text.utf8.count) }
        #if os(iOS)
        if doc.path?.hasPrefix("daily/") == true { glance() }
        #endif
        guard let syncer, !doc.outside else { return }
        pending = true
        Task {
            await syncer.kick()
            pending = false
        }
    }

    func syncNow() async {
        await syncer?.kick()
    }

    func background() {
        away = true
        empty()
        if let freshDoc { settle(freshDoc, force: true) }
        flush()
        #if os(iOS)
        glance()
        finish()
        #endif
    }

    #if os(iOS)
    // Leaving the app right after typing still gets the last words out.
    private func finish() {
        guard cloud, let syncer else { return }
        var ticket = UIBackgroundTaskIdentifier.invalid
        let end = {
            UIApplication.shared.endBackgroundTask(ticket)
            ticket = .invalid
        }
        ticket = UIApplication.shared.beginBackgroundTask { end() }
        Task {
            await syncer.kick()
            end()
        }
    }
    #endif

    // iCloud says another device changed something.
    func nudged() async -> Bool {
        guard cloud, let syncer, let icloud else { return false }
        await icloud.poke()
        // iOS wants an answer within half a minute, a long sync goes on by itself.
        return await withCheckedContinuation { answer in
            var waiting = true
            func reply(_ good: Bool) {
                if waiting { answer.resume(returning: good) }
                waiting = false
            }
            Task { @MainActor in reply(await syncer.once() == nil) }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                reply(true)
            }
        }
    }

    // The notes were deleted from iCloud, by hand or in Settings. Only someone's own tap puts them back.
    var lost: Bool { cloud && offline == CloudError.gone.localizedDescription }

    func putBack() async {
        guard let folder else { return }
        flush()
        stop()
        do {
            try await CloudRemote.join(store: cloudStore(), dir: folder)
            offline = nil
        } catch {
            offline = error.localizedDescription
        }
        start()
    }

    // MARK: notes

    func doc(for path: String) -> Doc {
        if let doc = docs[path] { return doc }
        let doc = Doc(path: path, url: (folder ?? AppModel.defaultFolder).appendingPathComponent(path), model: self)
        docs[path] = doc
        return doc
    }

    func cards(for day: Day) -> [Doc] {
        let dir = day.dir
        var paths = files.keys.filter { $0.hasPrefix(dir) && !$0.dropFirst(dir.count).contains("/") && $0 != day.notePath }
        paths.sort { $0.localizedStandardCompare($1) == .orderedAscending }
        if let pinned, let i = paths.firstIndex(of: pinned) { paths.append(paths.remove(at: i)) }
        var out = [doc(for: day.notePath)] + paths.map { doc(for: $0) }
        if let freshDoc, freshDoc.freshDir == dir { out.append(freshDoc) }
        return out
    }

    var day: Day? {
        if case .day(let day) = route { return day }
        return nil
    }

    func status(of docs: [Doc], on route: Route) -> String {
        if route == .fresh || route == .settings { return "" }
        if let offline { return offline }
        if let note = docs.first(where: { !$0.note.isEmpty })?.note { return note }
        return pending || docs.contains(where: { $0.dirty }) ? SaveState.saving : SaveState.saved
    }

    func docs(for route: Route) -> [Doc] {
        switch route {
        case .day(let day): return cards(for: day)
        case .note(let path): return [doc(for: path)]
        case .fresh: return freshDoc.map { [$0] } ?? []
        case .settings: return []
        }
    }

    // Gives a new note its file, named after its first line. In the book a slash in that line makes folders.
    func settle(_ doc: Doc, force: Bool = false) {
        guard doc === freshDoc, let dir = doc.freshDir, let folder else { return }
        var name = VaultPath.nameOf(doc.text)
        if dir != "book/" { name = name.replacingOccurrences(of: "/", with: " ") }
        if name.isEmpty || VaultPath.clean(dir + name + ".md") == nil {
            let written = doc.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !force || written.isEmpty || written == "#" { return }
            name = "untitled"
        }
        // The sync, or another program, may have put notes there that are not listed yet.
        relist()
        name = spelled(dir, name)
        var taken = Set(files.keys.map { $0.lowercased() })
        if let item = binned, !item.fresh, let held = item.doc.path { taken.insert(held.lowercased()) }
        var path = dir + name + ".md", n = 2
        while taken.contains(path.lowercased()) {
            path = "\(dir)\(name) \(n).md"
            n += 1
        }
        guard VaultPath.clean(path) == path else { return }
        doc.path = path
        doc.url = folder.appendingPathComponent(path)
        doc.freshDir = nil
        docs[path] = doc
        doc.dirty = true
        doc.save()
        if !doc.dirty { UserDefaults.standard.removeObject(forKey: "draft") }
        files[path] = Int64(doc.text.utf8.count)
        guard freshDoc === doc else { return }
        freshDoc = nil
        if route == .fresh {
            route = .note(path)
        } else {
            pinned = path
        }
    }

    // Folders that exist keep their spelling: the server refuses a second one that differs only in capitals.
    private func spelled(_ dir: String, _ name: String) -> String {
        var parts = name.split(separator: "/").map(String.init)
        var prefix = dir
        for i in parts.indices.dropLast() {
            let want = (prefix + parts[i] + "/").lowercased()
            if let known = files.keys.first(where: { $0.lowercased().hasPrefix(want) }), let segment = known.dropFirst(prefix.count).split(separator: "/").first {
                parts[i] = String(segment)
            }
            prefix += parts[i] + "/"
        }
        return parts.joined(separator: "/")
    }

    // The days next to the one gone to are already on screen, or about to be, so their notes stay the same ones.
    private func leave(for next: Route) {
        if let freshDoc { settle(freshDoc, force: true) }
        freshDoc = nil
        pinned = nil
        flush()
        var near: Set<Day> = []
        if case .day(let day) = next { near = [day.adding(days: -1), day, day.adding(days: 1)] }
        docs = docs.filter { path, doc in doc.dirty || VaultPath.dayOf(path).map { near.contains($0.day) } ?? false }
    }

    func showSide(_ on: Bool) {
        sideShown = on
        UserDefaults.standard.set(on, forKey: "side")
    }

    // Settings is a page of its own; leaving it goes back to the note that was open.
    func leaveSettings() {
        if route == .settings { go(before ?? .day(.today)) }
    }

    func go(_ next: Route) {
        felt = false
        if case .day(let from) = route, case .day(let to) = next {
            forward = to > from
        } else {
            forward = true
        }
        if next == .settings, route != .settings { before = route }
        if next != route || freshDoc != nil { leave(for: next) }
        route = next
        narrowSide = false
        finding = false
        switch next {
        case .day(let day):
            pane = .calendar
            month = day
        case .note:
            pane = .book
        case .fresh:
            pane = .book
        case .settings:
            break
        }
    }

    // The pages came to rest on another day. Whatever was opened over them in the meantime stays open.
    func turn(to next: Day, felt: Bool) {
        guard let day, next != day else { return }
        self.felt = felt
        forward = next > day
        leave(for: .day(next))
        route = .day(next)
        month = next
        if !narrowSide { pane = .calendar }
    }

    func open(path: String) {
        if let (day, _) = VaultPath.dayOf(path) {
            go(.day(day))
        } else {
            go(.note(path))
        }
    }

    // The history find shows: notes that were opened from a search.
    func found(_ path: String) {
        recent = [path] + recent.filter { $0 != path }
        UserDefaults.standard.set(recent, forKey: "recent")
    }

    func forget(_ path: String) {
        recent.removeAll { $0 == path }
        UserDefaults.standard.set(recent, forKey: "recent")
    }

    func toggle(folder: String) {
        openFolders.formSymmetricDifference([folder])
        UserDefaults.standard.set(Array(openFolders), forKey: "open")
    }

    // The folder a typed name stands for: one that is already there under that name, or a new one.
    func folder(named raw: String, in dir: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.contains("/"), let clean = VaultPath.clean(dir + name) else { return nil }
        let wanted = clean + "/"
        guard let there = files.keys.first(where: { $0.lowercased().hasPrefix(wanted.lowercased()) }) else { return wanted }
        return there.split(separator: "/").prefix(wanted.split(separator: "/").count).joined(separator: "/") + "/"
    }

    func reveal(folder: String) {
        var path = ""
        for part in folder.split(separator: "/") {
            path += part + "/"
            openFolders.insert(path)
        }
        UserDefaults.standard.set(Array(openFolders), forKey: "open")
    }

    // Puts a note, or a folder with all that is in it, in another folder and answers with its new path, or nothing if it has to stay.
    func move(_ path: String, to dir: String) -> String? {
        let whole = path.hasSuffix("/"), inside = files.keys.filter { whole ? $0.hasPrefix(path) : $0 == path }
        guard let folder, !inside.isEmpty, let name = path.split(separator: "/").last.map(String.init), !(whole && dir.hasPrefix(path)) else { return nil }
        let end = whole ? "/" : ""
        if dir + name + end == path { return nil }
        for each in inside { docs[each]?.save() }
        if inside.contains(where: { docs[$0]?.dirty == true }) { return nil }
        if whole, binned?.doc.path?.hasPrefix(path) == true { empty() }
        var taken = Set(files.keys.map { $0.lowercased() })
        if let item = binned, !item.fresh, let held = item.doc.path { taken.insert(held.lowercased()) }
        if whole {
            let depth = dir.split(separator: "/").count + 1
            for each in taken { taken.insert(each.split(separator: "/").prefix(depth).joined(separator: "/")) }
        }
        let next = VaultPath.free(name, in: dir, taken: taken, folder: whole) + end
        let moves = Dictionary(uniqueKeysWithValues: inside.map { ($0, next + $0.dropFirst(path.count)) })
        guard moves.values.allSatisfy({ VaultPath.clean($0) == $0 }),
              (try? Disk.move(folder.appendingPathComponent(path), to: folder.appendingPathComponent(next), upTo: folder)) != nil else { return nil }
        var all = files
        for (old, new) in moves {
            if let doc = docs.removeValue(forKey: old) {
                doc.path = new
                doc.url = folder.appendingPathComponent(new)
                docs[new] = doc
            }
            stamps[new] = stamps.removeValue(forKey: old)
            titles[new] = titles.removeValue(forKey: old)
            all[new] = all.removeValue(forKey: old)
        }
        files = all
        if recent.contains(where: { moves[$0] != nil }) {
            recent = recent.map { moves[$0] ?? $0 }
            UserDefaults.standard.set(recent, forKey: "recent")
        }
        if whole {
            openFolders = Set(openFolders.map { $0.hasPrefix(path) ? next + $0.dropFirst(path.count) : $0 })
            UserDefaults.standard.set(Array(openFolders), forKey: "open")
        }
        if case .note(let old) = before, let new = moves[old] { before = .note(new) }
        if case .note(let old) = route, let new = moves[old] { route = .note(new) }
        if let syncer { Task { await syncer.kick() } }
        return next
    }

    func versions() async -> Int64 {
        await syncer?.sequence ?? 0
    }

    func newNote() {
        go(.fresh)
        freshDoc = Doc(fresh: "book/", model: self)
    }

    func add(to day: Day) {
        if let freshDoc { settle(freshDoc, force: true) }
        freshDoc = Doc(fresh: day.dir, model: self)
    }

    func step(_ days: Int) {
        if case .day(let day) = route {
            go(.day(day.adding(days: days)))
        } else {
            go(.day(Day.today.adding(days: days)))
        }
    }

    // Any note can go except a day's own. It is only put aside at first: the file and the server keep it until the toast is gone.
    func delete(_ doc: Doc) {
        empty()
        let was = route
        if doc === freshDoc {
            freshDoc = nil
            if route == .fresh { closeNote() }
            let written = doc.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !written.isEmpty, written != "#" { bin(Binned(doc: doc, name: String(localized: "the new note"), size: 0, hash: "", route: was, fresh: true)) }
            return
        }
        guard let path = doc.path, doc.url != nil else { return }
        doc.save()
        let size = files[path] ?? Int64(doc.text.utf8.count)
        docs[path] = nil
        files[path] = nil
        if pinned == path { pinned = nil }
        let title = titles[path] ?? ""
        bin(Binned(doc: doc, name: title.isEmpty ? VaultPath.stem(path) : title, size: size, hash: doc.diskHash, route: was, fresh: false))
        if route == .note(path) { closeNote() }
    }

    // On a phone the book covers the page, elsewhere it sits beside today.
    func closeNote() {
        go(.day(.today))
        pane = .book
        narrowSide = true
    }

    private func bin(_ item: Binned) {
        binned = item
        binTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if !Task.isCancelled { self?.empty() }
        }
    }

    // The delete goes through, unless another device changed the note in the meantime.
    func empty() {
        binTimer?.cancel()
        guard let item = binned else { return }
        binned = nil
        guard !item.fresh, let path = item.doc.path, let url = item.doc.url, let folder else { return }
        let data = try? Data(contentsOf: url)
        if let data, sha256hex(data) != item.hash {
            files[path] = Int64(data.count)
            return
        }
        item.doc.dirty = false
        Disk.remove(url, upTo: folder)
        if let syncer { Task { await syncer.kick() } }
    }

    func restore() {
        binTimer?.cancel()
        guard let item = binned else { return }
        binned = nil
        if item.fresh {
            if route != item.route {
                go(item.route)
            } else if let freshDoc {
                settle(freshDoc, force: true)
            }
            item.doc.autofocus = true
            freshDoc = item.doc
            return
        }
        guard let path = item.doc.path else { return }
        files[path] = item.size
        if item.route == .note(path), route != item.route { go(item.route) }
        docs[path] = item.doc
        if let url = item.doc.url, !FileManager.default.fileExists(atPath: url.path) {
            item.doc.dirty = true
            item.doc.save()
        } else {
            item.doc.reloadIfChanged()
        }
    }

    private func relist() {
        guard let folder else { return }
        list(Disk.spelled(Disk.walk(folder), like: Disk.folders(of: files.keys), in: folder))
    }

    // A new note has no file until it has a name, so what is typed until then is kept apart.
    func draft(_ doc: Doc) {
        guard doc === freshDoc, let dir = doc.freshDir else { return }
        UserDefaults.standard.set([dir, doc.text], forKey: "draft")
    }

    // A new note that was cut off by a crash still gets its file.
    private func recover() {
        guard folder != nil, let kept = UserDefaults.standard.stringArray(forKey: "draft"), kept.count == 2 else { return }
        let doc = Doc(fresh: kept[0], model: self)
        doc.text = kept[1]
        freshDoc = doc
        settle(doc, force: true)
        freshDoc = nil
        pinned = nil
    }

    private func list(_ all: [String: Int64]) {
        var all = all
        if let item = binned, !item.fresh, let path = item.doc.path { all[path] = nil }
        files = all
        #if os(iOS)
        glance()
        #endif
    }

    // MARK: pairing

    // Shows the way in again on a device that is already set up, without touching what it is set up with.
    func replay() {
        flush()
        replaying = true
        welcoming = true
    }

    func welcomed() {
        if replaying { go(.day(.today)) }
        replaying = false
        welcoming = false
    }

    func pair(url: String, code: String, name: String) async throws {
        let id = try await API.pair(url: url, code: code, name: name)
        // Notes that were in sync with another server, or with iCloud, are offered to this one as new.
        if let folder, let was = Syncer.vault(of: folder), !was.isEmpty {
            let now = try? await API(base: id.url, name: id.name, key: id.key).info().vault
            if was != now {
                stop()
                try Syncer.forget(folder)
            }
        }
        guard Keychain.save(id) else { throw CocoaError(.fileWriteUnknown) }
        welcoming = true
        identity = id
        route = .day(.today)
        start()
    }

    private func cloudStore() -> any CloudStore {
        if let store { return store }
        #if DEBUG
        let made: any CloudStore = ProcessInfo.processInfo.environment["DAYBOOK_CLOUD"] == "memory" ? MemoryStore() : CloudKitStore()
        #else
        let made: any CloudStore = CloudKitStore()
        #endif
        store = made
        return made
    }

    func join() async throws {
        guard let folder else { return }
        stop()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try await CloudRemote.join(store: cloudStore(), dir: folder)
        UserDefaults.standard.set(true, forKey: "cloud")
        welcoming = true
        cloud = true
        route = .day(.today)
        start()
        listen()
    }

    // Asks Apple to pass on that something changed in iCloud. It needs no permission from anyone.
    func listen() {
        guard cloud else { return }
        #if os(iOS)
        UIApplication.shared.registerForRemoteNotifications()
        #else
        NSApplication.shared.registerForRemoteNotifications()
        #endif
    }

    func leaveCloud() {
        empty()
        flush()
        stop()
        UserDefaults.standard.set(false, forKey: "cloud")
        cloud = false
        offline = nil
        route = .day(.today)
    }

    // The same server reached at another address: the key and the notes stay as they are.
    func move(to url: String) {
        guard var moved = identity else { return }
        moved.url = url
        Keychain.save(moved)
        identity = moved
        offline = nil
        start()
    }

    func unpair() async {
        empty()
        flush()
        if let api, let identity { try? await api.revoke(identity.name) }
        stop()
        Keychain.save(nil)
        identity = nil
        offline = nil
        route = .day(.today)
    }

    // MARK: find

    // The day as this device's region writes it, with the weekday set off by a comma.
    static func long(_ day: Day) -> String {
        if !english { return format(day, "EEEEdMMMM") }
        let week = DateFormatter(), rest = DateFormatter()
        week.calendar = Day.calendar
        rest.calendar = Day.calendar
        week.dateFormat = "EEEE"
        rest.setLocalizedDateFormatFromTemplate("dMMMM")
        return (week.string(from: day.date) + ", " + rest.string(from: day.date)).lowercased()
    }

    private static let yearRx = Rx(#"\s[\x{433}\x{440}]\.$"#)
    nonisolated private static func straight(_ text: String) -> String { text.replacingOccurrences(of: "\u{2019}", with: "'").replacingOccurrences(of: "\u{2bc}", with: "'") }

    // The language the app is shown in, which is not always the one of the device.
    static let english = Locale.current.language.languageCode == .english

    // Lowercase like everything else here, except in German, where nouns keep their capital.
    static func styled(_ text: String) -> String {
        Locale.current.language.languageCode == .german ? text : text.lowercased(with: .current)
    }

    static func format(_ day: Day, _ pattern: String) -> String {
        let f = DateFormatter()
        f.calendar = Day.calendar
        if english {
            f.locale = Locale(identifier: "en_GB")
            f.dateFormat = pattern
        } else {
            f.setLocalizedDateFormatFromTemplate(pattern)
            // A weekday keeps the form it has on its own.
            f.dateFormat = f.dateFormat.replacingOccurrences(of: "EEEE", with: "cccc")
        }
        // A year needs no word behind it, as Russian and Ukrainian would have it.
        return styled(yearRx.replace(f.string(from: day.date), with: ""))
    }

    func label(_ path: String) -> String {
        guard let (day, file) = VaultPath.dayOf(path) else { return VaultPath.isMarkdown(path) ? String(path.dropLast(3)) : path }
        return AppModel.format(day, "EEE d MMM yyyy") + (file == "note.md" ? "" : " \u{b7} " + VaultPath.stem(file))
    }

    private func hit(_ path: String, label: String? = nil, sub: String? = nil) -> Hit {
        let route: Route = VaultPath.dayOf(path).map { .day($0.day) } ?? .note(path)
        return Hit(route: route, label: label ?? self.label(path), sub: sub ?? path, path: path)
    }

    private static let isoRx = Rx(#"^(\d{4})-(\d\d?)-(\d\d?)$"#)
    private static let spokenRx = Rx(#"^(\d\d?)\.? (?:de )?(\p{L}{3,})\.?(?: (?:de )?(\d{4}))?$"#)
    private static let signedRx = Rx(#"^(?:(\d{4})[\x{5e74}\x{b144}] ?)?(\d\d?)[\x{6708}\x{c6d4}] ?(\d\d?)[\x{65e5}\x{c77c}]?$"#)

    private static let near: [(String, Int)] = [(String(localized: "today"), 0), (String(localized: "tomorrow"), 1), (String(localized: "yesterday"), -1)]

    // The names of days and months in the language of the app, and in English.
    private static let names: (weekdays: [[String]], months: [[String]]) = {
        let own = DateFormatter(), plain = DateFormatter()
        plain.locale = Locale(identifier: "en_GB")
        let all = english ? [plain] : [own, plain]
        func low(_ lists: [[String]?]) -> [[String]] { lists.compactMap { $0?.map { straight($0.lowercased()) } } }
        return (low(all.map(\.standaloneWeekdaySymbols) + all.map(\.shortStandaloneWeekdaySymbols)), low(all.flatMap { [$0.monthSymbols, $0.standaloneMonthSymbols, $0.shortMonthSymbols] }))
    }()

    // Reads a query as a day, if it is one: today, fri, 24 dec, 2026-12-24.
    func days(for q: String) -> [Hit] {
        var out: [(String, Day)] = []
        let today = Day.today
        let q = AppModel.straight(q)
        for (name, d) in AppModel.near where AppModel.straight(name).hasPrefix(q) { out.append((name, today.adding(days: d))) }
        let weekday = Day.calendar.component(.weekday, from: today.date) - 1
        if q.count > 1 || q.first?.isASCII == false {
            for week in AppModel.names.weekdays {
                let found = week.enumerated().filter { $0.element.hasPrefix(q) }
                for (i, name) in found { out.append((name, today.adding(days: -((weekday - i + 7) % 7)))) }
                if !found.isEmpty { break }
            }
        }
        let s = q as NSString
        if let m = AppModel.isoRx.first(s), let y = Int(s.substring(with: m.range(at: 1))), let mo = Int(s.substring(with: m.range(at: 2))), let d = Int(s.substring(with: m.range(at: 3))) {
            out.append((q, Day(y: y, m: mo, d: d)))
        }
        if let m = AppModel.signedRx.first(s), let mo = Int(s.substring(with: m.range(at: 2))), let d = Int(s.substring(with: m.range(at: 3))) {
            let y = m.range(at: 1).location == NSNotFound ? today.y : Int(s.substring(with: m.range(at: 1))) ?? today.y
            out.append((q, Day(y: y, m: mo, d: d)))
        }
        if let m = AppModel.spokenRx.first(s), let mo = month(s.substring(with: m.range(at: 2))), let d = Int(s.substring(with: m.range(at: 1))) {
            let y = m.range(at: 3).location == NSNotFound ? today.y : Int(s.substring(with: m.range(at: 3))) ?? today.y
            out.append((q, Day(y: y, m: mo + 1, d: d)))
        }
        return out.filter { (1...12).contains($0.1.m) && (1...31).contains($0.1.d) }.map { name, day in
            Hit(route: .day(day), label: name, sub: label(day.notePath), path: day.notePath)
        }
    }

    private func month(_ word: String) -> Int? {
        for names in AppModel.names.months {
            if let i = names.firstIndex(where: { $0.hasPrefix(word) }) { return i }
        }
        return nil
    }

    var settingsHit: Hit { Hit(route: .settings, label: String(localized: "settings"), sub: String(localized: "devices, statistics")) }

    func quickHits(_ q: String) -> [Hit] {
        if q.isEmpty {
            return AppModel.near.flatMap { days(for: $0.0) } + recent.filter { files[$0] != nil }.map {
                var seen = hit($0)
                seen.past = true
                return seen
            }
        }
        let words = q.split(separator: " ").map(String.init)
        let names = files.keys.filter { VaultPath.dayOf($0)?.file != "note.md" }
            .filter { p in words.allSatisfy { p.lowercased().contains($0) } }
            .sorted(by: >).prefix(8)
        return days(for: q) + names.map { hit($0) }
    }

    private static let leadRx = Rx(#"^\s*([-*+] (\[[ xX]\] )?|#+ |> )"#)

    // Lines inside notes that contain every word.
    func lineHits(_ q: String) async -> [Hit] {
        guard q.count >= 2, let folder else { return [] }
        let words = q.split(separator: " ").map(String.init)
        let paths = files.filter { $0.value < 2 << 20 }.keys.sorted(by: >)
        let found = await Task.detached { () -> [(String, String)] in
            var out: [(String, String)] = []
            for path in paths {
                guard let data = try? Data(contentsOf: folder.appendingPathComponent(path)), !data.contains(0), let text = String(data: data, encoding: .utf8) else { continue }
                for line in text.split(whereSeparator: \.isNewline) {
                    let low = line.lowercased()
                    if words.allSatisfy({ low.contains($0) }) {
                        out.append((path, String(line)))
                        if out.count >= 50 { return out }
                    }
                }
            }
            return out
        }.value
        return found.map { path, line in
            hit(path, label: VaultPath.bare(AppModel.leadRx.replace(line, with: "")), sub: label(path))
        }
    }

    // MARK: files from outside the notes folder

    func relative(_ url: URL) -> String? {
        guard let folder else { return nil }
        let root = folder.resolvingSymlinksInPath().path + "/", path = url.resolvingSymlinksInPath().path
        guard path.hasPrefix(root) else { return nil }
        return VaultPath.clean(String(path.dropFirst(root.count)))
    }

    // Copies a file from elsewhere into the book and opens it there.
    func adopt(_ doc: Doc) -> Bool {
        guard let folder, let url = doc.url, ready else { return false }
        doc.save()
        guard !doc.dirty, let data = try? Data(contentsOf: url) else { return false }
        relist()
        let ext = url.pathExtension.isEmpty ? "md" : url.pathExtension
        let stem = VaultPath.nameOf(url.deletingPathExtension().lastPathComponent)
        guard !stem.isEmpty else { return false }
        var taken = Set(files.keys.map { $0.lowercased() })
        if let item = binned, !item.fresh, let held = item.doc.path { taken.insert(held.lowercased()) }
        var path = "book/\(stem).\(ext)", n = 2
        while taken.contains(path.lowercased()) {
            path = "book/\(stem) \(n).\(ext)"
            n += 1
        }
        guard VaultPath.clean(path) == path else { return false }
        do {
            try Disk.writeAtomic(folder.appendingPathComponent(path), data)
        } catch {
            return false
        }
        files[path] = Int64(data.count)
        if let syncer { Task { await syncer.kick() } }
        go(.note(path))
        return true
    }
}
