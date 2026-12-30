import SwiftUI
import WatchConnectivity
import WidgetKit

// The watch syncs the notes itself when it can reach them, and works through the phone when it cannot.
@MainActor
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    private(set) var ready = false
    private(set) var joining = false
    private(set) var items: [TodoItem] = []
    private(set) var lines: [String] = []
    private(set) var trouble: String?
    private(set) var day = Day.today
    @ObservationIgnored private var files: [String] = []
    @ObservationIgnored private var syncer: Syncer?
    @ObservationIgnored private var icloud: CloudRemote?
    @ObservationIgnored private var polling: Task<Void, Never>?
    @ObservationIgnored private let folder = URL.applicationSupportDirectory.appendingPathComponent("notes")

    private var cloud: Bool {
        get { UserDefaults.standard.bool(forKey: "cloud") }
        set { UserDefaults.standard.set(newValue, forKey: "cloud") }
    }

    // The server only answers the phone, so today's tasks come and go through that.
    private var viaPhone: Bool {
        get { UserDefaults.standard.bool(forKey: "phone") }
        set { UserDefaults.standard.set(newValue, forKey: "phone") }
    }

    override init() {
        super.init()
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
        start()
        #if DEBUG
        let spec = (ProcessInfo.processInfo.environment["DAYBOOK_PAIR"] ?? "").split(separator: " ").map(String.init)
        if !ready, spec.count == 3 { Task { await pair(url: spec[0], code: spec[1], name: spec[2]) } }
        if !ready, ProcessInfo.processInfo.environment["DAYBOOK_JOIN"] != nil { Task { await join() } }
        #endif
    }

    // MARK: sync

    private func start() {
        polling?.cancel()
        syncer?.close()
        icloud?.close()
        let remote: any Remote
        if cloud {
            let made = CloudRemote(store: CloudKitStore(), dir: folder)
            icloud = made
            remote = made
        } else if let identity = Keychain.load(), let key = identity.key {
            remote = API(base: identity.url, name: identity.name, key: key)
        } else {
            if viaPhone {
                ready = true
                look()
                wake()
            }
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        ready = true
        var hooks = SyncHooks()
        hooks.changed = { [weak self] _ in self?.look() }
        hooks.listing = { [weak self] files in
            self?.files = Array(files.keys)
            self?.look()
        }
        hooks.status = { [weak self] in self?.trouble = $0 }
        syncer = Syncer(api: remote, dir: folder, hooks: hooks)
        files = Array(Disk.walk(folder).keys)
        look()
        wake()
    }

    func wake() {
        look()
        if viaPhone { Task { await tell(["look": true]) } }
        guard let syncer else { return }
        polling?.cancel()
        polling = Task { await syncer.run(checkFirst: true) }
    }

    func rest() { polling?.cancel() }

    private func look() {
        day = .today
        if viaPhone {
            let glance = Glance.load()
            show(glance.items(on: day), glance.lines(on: day))
            return
        }
        show(Todos.read(day, in: folder, files: files), Todos.lines(day, in: folder, files: files))
        if Glance.of(folder, files: files).save() { WidgetCenter.shared.reloadAllTimelines() }
    }

    private func show(_ now: [TodoItem], _ text: [String]) {
        if now != items { items = now }
        if text != lines { lines = text }
    }

    // MARK: through the phone

    private nonisolated func show(_ data: Data?) {
        guard let data, let glance = try? JSONDecoder().decode(Glance.self, from: data) else { return }
        Task { @MainActor in
            guard viaPhone else { return }
            if glance.save() { WidgetCenter.shared.reloadAllTimelines() }
            look()
        }
    }

    // A change that cannot be handed over now is queued by the system and arrives later.
    private func tell(_ message: [String: Any]) async {
        let session = WCSession.default, change = message["id"] != nil
        do {
            guard await reach(session) else { throw CocoaError(.userCancelled) }
            let reply = try await ask(session, message)
            guard let glance = reply.glance else { throw CocoaError(.userCancelled) }
            trouble = nil
            show(glance)
        } catch {
            if change { session.transferUserInfo(message) }
            trouble = change ? String(localized: "your phone gets this as soon as it is near") : nil
        }
    }

    // The link with the phone takes a moment to come up after the watch wakes.
    private func reach(_ session: WCSession) async -> Bool {
        for _ in 0..<16 where !session.isReachable {
            if session.activationState != .activated { session.activate() }
            try? await Task.sleep(for: .milliseconds(500))
        }
        return session.isReachable
    }

    private func expect(_ change: (inout [TodoItem]) -> Void) {
        var glance = Glance.load()
        var now = glance.items(on: .today)
        change(&now)
        glance.days[Day.today.string] = now
        if glance.save() { WidgetCenter.shared.reloadAllTimelines() }
        look()
    }

    // MARK: changes

    private func write(_ path: String, _ change: (String) -> String?) {
        let url = folder.appendingPathComponent(path)
        let text: String
        if Disk.exists(url) {
            guard let now = try? String(contentsOf: url, encoding: .utf8) else { return }
            text = now
        } else {
            text = ""
        }
        guard let next = change(text), next != text else { return look() }
        do {
            try Disk.writeAtomic(url, Data(next.utf8))
        } catch {
            trouble = error.localizedDescription
            return
        }
        if !files.contains(path) { files.append(path) }
        look()
        Task { await syncer?.kick() }
    }

    func tick(_ item: TodoItem) {
        WKInterfaceDevice.current().play(.click)
        if viaPhone {
            expect { if let i = $0.firstIndex(of: item) { $0[i].done.toggle() } }
            Task { await tell(["id": UUID().uuidString, "path": item.path, "nth": item.nth, "text": item.text, "done": !item.done]) }
            return
        }
        write(item.path) { Todos.set($0, item, done: !item.done) }
    }

    func add(_ said: String, task: Bool) {
        if viaPhone {
            let path = Day.today.notePath
            if task { expect { $0.append(TodoItem(path: path, nth: $0.count, text: said, done: false)) } }
            Task { await tell(["id": UUID().uuidString, "path": path, "text": said, "task": task]) }
            return
        }
        write(Day.today.notePath) { Todos.add(said, to: $0, task: task) }
    }

    // MARK: joining

    func join() async {
        joining = true
        trouble = nil
        defer { joining = false }
        let session = WCSession.default
        guard await reach(session) else {
            trouble = String(localized: "open daybook on your phone and try again")
            return
        }
        do {
            let reply = try await ask(session, ["join": true])
            guard let glance = reply.glance else {
                trouble = reply.error ?? String(localized: "set up daybook on your phone first")
                return
            }
            if reply.cloud { await joinCloud() }
            if let url = reply.url, let code = reply.code { await pair(url: url, code: code, name: "watch-" + UUID().uuidString.prefix(4).lowercased()) }
            if ready { return }
            trouble = nil
            viaPhone = true
            show(glance)
            start()
        } catch {
            trouble = error.localizedDescription
        }
    }

    private struct Reply: Sendable {
        var cloud: Bool
        var url: String?
        var code: String?
        var error: String?
        var glance: Data?
    }

    private nonisolated func ask(_ session: WCSession, _ message: [String: Any]) async throws -> Reply {
        try await withCheckedThrowingContinuation { answer in
            let once = Switch()
            func end(_ result: Result<Reply, Error>) {
                if once.flip() { answer.resume(with: result) }
            }
            session.sendMessage(message) { reply in
                end(.success(Reply(cloud: reply["cloud"] as? Bool ?? false, url: reply["url"] as? String, code: reply["code"] as? String, glance: reply["glance"] as? Data)))
            } errorHandler: { end(.failure($0)) }
            // A phone that is reachable may still never answer.
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                end(.success(Reply(cloud: false, error: String(localized: "your phone did not answer. open daybook there and try again"))))
            }
        }
    }

    private func joinCloud() async {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try await CloudRemote.join(store: CloudKitStore(), dir: folder)
            cloud = true
            start()
        } catch {
            trouble = error.localizedDescription
        }
    }

    private func pair(url: String, code: String, name: String) async {
        do {
            guard Keychain.save(try await API.pair(url: url, code: code, name: name, timeout: 6)) else { throw CocoaError(.fileWriteUnknown) }
            start()
        } catch {
            trouble = error.localizedDescription
        }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) {
        show(context["glance"] as? Data)
    }
}
