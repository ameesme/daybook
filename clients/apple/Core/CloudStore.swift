import Foundation

struct CloudNote: Sendable {
    var key: String
    var path: String
    var data: Data?
    var tag: Data?
    // Only the name of the content, when it is too big to come along in a page.
    var elsewhere: String?

    var hash: String { elsewhere ?? data.map(sha256hex) ?? "" }
}

struct CloudPage: Sendable {
    var notes: [CloudNote]
    var token: Data?
    var more: Bool
    var unreadable: [String] = []
}

enum CloudSaved: Sendable {
    case saved(Data)
    case conflict
    case refused(String)
}

enum CloudError: LocalizedError, Equatable {
    case signedOut
    case unavailable
    case otherAccount
    case gone
    case expired
    case keysReset
    case full
    case unreadable
    case refused(String)
    case busy(TimeInterval)

    // About one note, so the others can go on.
    var single: Bool {
        switch self {
        case .unreadable, .refused: return true
        default: return false
        }
    }

    var errorDescription: String? {
        switch self {
        case .signedOut: return String(localized: "sign in to iCloud in Settings to sync")
        case .unavailable: return String(localized: "iCloud needs a look in Settings on this device")
        case .otherAccount: return String(localized: "these notes belong to another iCloud account")
        case .gone: return String(localized: "gone from iCloud, still on this device")
        case .full: return String(localized: "iCloud is full, kept on this device")
        case .unreadable: return String(localized: "a note in iCloud cannot be read")
        case .refused(let why): return String(localized: "iCloud says no: \(why)")
        case .expired, .keysReset, .busy: return String(localized: "iCloud is busy, kept on this device")
        }
    }
}

// The few things asked of CloudKit. A note without data is a deleted one, a save only goes through on the tag it carries.
protocol CloudStore: Sendable {
    func account() async throws -> String
    func exists() async throws -> Bool
    func open() async throws
    func rebuild() async throws
    func listen() async throws
    func changes(since token: Data?) async throws -> CloudPage
    func load(_ key: String) async throws -> CloudNote?
    func save(_ notes: [CloudNote]) async throws -> [String: CloudSaved]
}
