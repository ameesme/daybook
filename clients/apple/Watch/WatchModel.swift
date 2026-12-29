import SwiftUI
import WatchConnectivity
import WidgetKit

// The watch keeps the notes itself and syncs them like any other device, so it works with the phone at home.
@MainActor
@Observable
final class WatchModel: NSObject {
    static let shared = WatchModel()

    private(set) var ready = false
    private(set) var joining = false
    private(set) var items: [TodoItem] = []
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
        guard let syncer else { return }
        polling?.cancel()
        polling = Task { await syncer.run(checkFirst: true) }
    }

    func rest() { polling?.cancel() }

    private func look() {
        day = .today
        let now = Todos.read(day, in: folder, files: files)
        if now != items { items = now }
        if Glance.of(folder, files: files).save() { WidgetCenter.shared.reloadAllTimelines() }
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
        write(item.path) { Todos.set($0, item, done: !item.done) }
    }

    func add(_ said: String, task: Bool) {
        write(Day.today.notePath) { Todos.add(said, to: $0, task: task) }
    }

    // MARK: joining

    func join() async {
        joining = true
        trouble = nil
        defer { joining = false }
        let session = WCSession.default
        // The link with the phone takes a moment to come up after the watch wakes.
        for _ in 0..<16 where !session.isReachable {
            if session.activationState != .activated { session.activate() }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard session.isReachable else {
            trouble = "open daybook on your phone and try again"
            return
        }
        do {
            let reply = try await ask(session)
            if reply.cloud {
                await joinCloud()
            } else if let url = reply.url, let code = reply.code {
                await pair(url: url, code: code, name: "watch-" + UUID().uuidString.prefix(4).lowercased())
            } else {
                trouble = reply.error ?? "set up daybook on your phone first"
            }
        } catch {
            trouble = error.localizedDescription
        }
    }

    private struct Reply: Sendable {
        var cloud: Bool
        var url: String?
        var code: String?
        var error: String?
    }

    private nonisolated func ask(_ session: WCSession) async throws -> Reply {
        try await withCheckedThrowingContinuation { answer in
            let once = Switch()
            func end(_ result: Result<Reply, Error>) {
                if once.flip() { answer.resume(with: result) }
            }
            session.sendMessage(["join": true]) { reply in
                end(.success(Reply(cloud: reply["cloud"] as? Bool ?? false, url: reply["url"] as? String, code: reply["code"] as? String, error: reply["error"] as? String)))
            } errorHandler: { end(.failure($0)) }
            // A phone that is reachable may still never answer.
            DispatchQueue.global().asyncAfter(deadline: .now() + 20) {
                end(.success(Reply(cloud: false, error: "your phone did not answer. open daybook there and try again")))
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
            guard Keychain.save(try await API.pair(url: url, code: code, name: name)) else { throw CocoaError(.fileWriteUnknown) }
            start()
        } catch {
            trouble = error.localizedDescription
        }
    }
}

extension WatchModel: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
}
