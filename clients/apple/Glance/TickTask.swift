#if os(iOS)
import AppIntents

// A live activity intent runs in the app itself, which is the only one that can save and sync the note.
struct TickTask: LiveActivityIntent {
    static let title: LocalizedStringResource = "tick a task"
    static let isDiscoverable = false

    @Parameter(title: "note") var path: String
    @Parameter(title: "place") var nth: Int
    @Parameter(title: "task") var text: String
    @Parameter(title: "done") var done: Bool

    init() {}

    init(_ item: TodoItem) {
        path = item.path
        nth = item.nth
        text = item.text
        done = !item.done
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !WIDGET
        await AppModel.shared.tick(TodoItem(path: path, nth: nth, text: text, done: !done), done: done)
        #endif
        return .result()
    }
}
#endif
