#if os(iOS)
import UIKit
import WatchConnectivity
import WidgetKit

// Lets the watch in: it gets a pairing code for the same server, or hears that the notes are in iCloud.
final class Wrist: NSObject, WCSessionDelegate {
    static let shared = Wrist()

    func start() {
        guard WCSession.isSupported() else { return }
        WCSession.default.delegate = self
        WCSession.default.activate()
    }

    // The latest tasks wait for the watch, also when it is not there right now.
    func show(_ glance: Glance) {
        guard WCSession.isSupported(), WCSession.default.activationState == .activated, WCSession.default.isWatchAppInstalled,
              let data = try? JSONEncoder().encode(glance) else { return }
        try? WCSession.default.updateApplicationContext(["glance": data])
    }

    @MainActor
    private func sync() {
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask { end() }
        Task {
            await AppModel.shared.syncSoon()
            AppModel.shared.glance()
            end()
        }
    }

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            let model = AppModel.shared
            var reply = model.relay(message)
            guard message["join"] != nil, !reply.isEmpty else {
                replyHandler(reply)
                return sync()
            }
            if model.cloud {
                reply["cloud"] = true
            } else if let identity = model.identity, let code = try? await model.api?.newCode().code {
                reply["url"] = identity.url
                reply["code"] = code
            }
            replyHandler(reply)
        }
    }

    func session(_ session: WCSession, didReceiveUserInfo message: [String: Any]) {
        Task { @MainActor in
            _ = AppModel.shared.relay(message)
            sync()
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {
        Task { @MainActor in
            if AppModel.shared.ready { show(AppModel.shared.glanced) }
        }
    }

    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

extension AppModel {
    func glance() {
        guard folder != nil else { return }
        let now = glanced
        if now.save() {
            WidgetCenter.shared.reloadAllTimelines()
            Wrist.shared.show(now)
        }
    }

    // A task ticked in a widget, which may be showing an older note than the one that is here now.
    func tick(_ item: TodoItem, done: Bool) async {
        edit(item.path) { Todos.set($0, item, done: done) }
        glance()
        await syncSoon()
    }

    // The system gives work in the background half a minute at most.
    func syncSoon() async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.syncNow() }
            group.addTask { try? await Task.sleep(for: .seconds(15)) }
            await group.next()
            group.cancelAll()
        }
    }
}
#endif
