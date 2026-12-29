import Foundation

// The tasks of today and tomorrow, left where the widgets can read them.
struct Glance: Codable, Equatable {
    static let group = "group.me.amees.daybook"
    private static let key = "glance"

    var days: [String: [TodoItem]] = [:]

    func items(on day: Day) -> [TodoItem] { days[day.string] ?? [] }

    static func load() -> Glance {
        guard let data = UserDefaults(suiteName: group)?.data(forKey: key) else { return Glance() }
        return (try? JSONDecoder().decode(Glance.self, from: data)) ?? Glance()
    }

    // Says whether there was anything new to show.
    @discardableResult
    func save() -> Bool {
        if self == Glance.load() { return false }
        guard let data = try? JSONEncoder().encode(self) else { return false }
        UserDefaults(suiteName: Glance.group)?.set(data, forKey: Glance.key)
        return true
    }

    static func of(_ folder: URL, files: some Sequence<String>) -> Glance {
        let all = Array(files)
        var out = Glance()
        for day in [Day.today, Day.today.adding(days: 1)] {
            let items = Todos.read(day, in: folder, files: all)
            if !items.isEmpty { out.days[day.string] = items }
        }
        return out
    }
}
