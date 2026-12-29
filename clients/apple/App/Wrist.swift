#if os(iOS)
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

    func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        Task { @MainActor in
            let model = AppModel.shared
            if model.cloud { return replyHandler(["cloud": true]) }
            guard let identity = model.identity, let api = model.api else { return replyHandler([:]) }
            do {
                replyHandler(["url": identity.url, "code": try await api.newCode().code])
            } catch {
                replyHandler(["error": error.localizedDescription])
            }
        }
    }

    func session(_ session: WCSession, activationDidCompleteWith state: WCSessionActivationState, error: Error?) {}
    func sessionDidBecomeInactive(_ session: WCSession) {}
    func sessionDidDeactivate(_ session: WCSession) { session.activate() }
}

extension AppModel {
    func glance() {
        guard let folder else { return }
        if Glance.of(folder, files: files.keys).save() { WidgetCenter.shared.reloadAllTimelines() }
    }

    // A task ticked in a widget, which may be showing an older note than the one that is here now.
    func tick(_ item: TodoItem, done: Bool) async {
        let doc = doc(for: item.path)
        doc.reloadIfChanged()
        if !doc.binary, !doc.composing, let next = Todos.set(doc.text, item, done: done) {
            doc.replace(next)
            doc.save()
        }
        glance()
        // The system gives a widget's tap half a minute at most.
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.syncNow() }
            group.addTask { try? await Task.sleep(for: .seconds(15)) }
            await group.next()
            group.cancelAll()
        }
    }
}
#endif
