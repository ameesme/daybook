import Foundation

// Counts the days daybook was opened, to ask for a review once on the second.
enum Usage {
    static func opened(on day: String, in store: UserDefaults) -> Bool {
        var days = store.stringArray(forKey: "usedDays") ?? []
        if !days.contains(day), days.count < 2 {
            days.append(day)
            store.set(days, forKey: "usedDays")
        }
        return days.count >= 2 && !store.bool(forKey: "askedReview")
    }

    static func asked(in store: UserDefaults) { store.set(true, forKey: "askedReview") }
}
