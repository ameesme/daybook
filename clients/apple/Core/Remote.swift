import Foundation

// What the sync needs from the other side, a daybook server or iCloud.
protocol Remote: Sendable {
    func changes(since: Int64, mark: String, wait: Int) async throws -> ChangeSet
    func object(_ hash: String) async throws -> Data
    func put(_ path: String, base: String, _ data: Data) async throws -> PutResult
    func delete(_ path: String, base: String) async throws -> PutResult
    func ahead(_ files: [(path: String, data: Data)]) async throws -> [String: PutResult]
    func tidy(keeping: Set<String>) async
    func trouble(refused: Int) async -> String?
}

extension Remote {
    func ahead(_ files: [(path: String, data: Data)]) async throws -> [String: PutResult] { [:] }
    func tidy(keeping: Set<String>) async {}
    func trouble(refused: Int) async -> String? {
        refused == 0 ? nil : refused == 1 ? String(localized: "1 note is not synced") : String(localized: "\(refused) notes are not synced")
    }
}

// Turned off from any thread, for good.
final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var flipped = false

    var isOff: Bool { lock.withLock { flipped } }
    func off() { lock.withLock { flipped = true } }
    // Only the first one to flip it hears yes.
    func flip() -> Bool {
        lock.withLock {
            defer { flipped = true }
            return !flipped
        }
    }
}

extension API: Remote {}
