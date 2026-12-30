#if os(iOS)
import AppIntents

// Runs in the app itself, which is the only one that can save and sync the note.
struct TickTask: AppIntent {
    static let title: LocalizedStringResource = "tick a task"
    static let isDiscoverable = false

    @available(iOS 27.0, *)
    static var allowedExecutionTargets: IntentExecutionTargets { .main }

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
        AppModel.shared.tick(TodoItem(path: path, nth: nth, text: text, done: !done), done: done)
        #endif
        return .result()
    }
}

#if !WIDGET
// Before iOS 27 this is what keeps an intent of a widget in the app. A live activity intent does too, but waits three seconds for its activity.
@available(iOS, deprecated: 26.0)
extension TickTask: ForegroundContinuableIntent {}
#endif
#endif
