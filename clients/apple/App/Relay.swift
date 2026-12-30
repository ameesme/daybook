import Foundation

// For a watch that cannot reach the server itself: it reads and changes today's tasks through the phone.
extension AppModel {
    var glanced: Glance { folder.map { Glance.of($0, files: files.keys) } ?? Glance() }

    // Answers with the tasks as they are after the change that was asked for, if any.
    func relay(_ message: [String: Any]) -> [String: Any] {
        guard ready, folder != nil else { return [:] }
        if let path = message["path"] as? String, path.hasPrefix("daily/"), VaultPath.isMarkdown(path), let text = message["text"] as? String, isNew(message["id"] as? String) {
            if let done = message["done"] as? Bool {
                edit(path) { Todos.set($0, TodoItem(path: path, nth: message["nth"] as? Int ?? 0, text: text, done: !done), done: done) }
            } else {
                edit(path) { Todos.add(text, to: $0, task: message["task"] as? Bool ?? false) }
            }
        }
        guard let data = try? JSONEncoder().encode(glanced) else { return [:] }
        return ["glance": data]
    }

    func edit(_ path: String, _ change: (String) -> String?) {
        let doc = doc(for: path)
        doc.reloadIfChanged()
        guard !doc.binary, !doc.composing, let next = change(doc.text) else { return }
        doc.replace(next)
        doc.save()
    }

    // A message that got no answer is sent again, and may have arrived the first time.
    private func isNew(_ id: String?) -> Bool {
        guard let id else { return true }
        var seen = UserDefaults.standard.stringArray(forKey: "relayed") ?? []
        if seen.contains(id) { return false }
        seen.append(id)
        UserDefaults.standard.set(Array(seen.suffix(50)), forKey: "relayed")
        return true
    }
}
