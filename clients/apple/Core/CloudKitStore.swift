import CloudKit
import Foundation

// One record per note in a zone of its own in the private database. Everything in it is an encrypted field.
final class CloudKitStore: CloudStore, @unchecked Sendable {
    static let containerID = "iCloud.me.amees.daybook"

    private static let type = "Note"
    private static let inline = 256 << 10
    private static let light = ["path", "deleted", "size", "hash", "text"]

    // A debug build talks to another iCloud than a released one, and what it remembers means nothing there.
    #if DEBUG
    private static let suffix = "+debug"
    #else
    private static let suffix = ""
    #endif

    private let container: CKContainer
    private let db: CKDatabase
    private let zone: CKRecordZone.ID

    init(zone: String = "notes") {
        container = CKContainer(identifier: CloudKitStore.containerID)
        db = container.privateCloudDatabase
        self.zone = CKRecordZone.ID(zoneName: zone, ownerName: CKCurrentUserDefaultName)
    }

    private static func translate(_ error: Error) -> Error {
        guard let error = error as? CKError else { return error }
        switch error.code {
        case .networkUnavailable, .networkFailure, .serverResponseLost: return URLError(.notConnectedToInternet)
        case .notAuthenticated: return CloudError.signedOut
        case .accountTemporarilyUnavailable: return CloudError.unavailable
        case .quotaExceeded: return CloudError.full
        case .requestRateLimited, .zoneBusy, .serviceUnavailable: return CloudError.busy(error.retryAfterSeconds ?? 15)
        case .changeTokenExpired: return CloudError.expired
        case .zoneNotFound, .userDeletedZone:
            return wasReset(error) ? CloudError.keysReset : CloudError.gone
        case .partialFailure:
            let inner = (error.partialErrorsByItemID ?? [:]).values.compactMap { $0 as? CKError }
            return (inner.first { $0.code != .batchRequestFailed } ?? inner.first).map(translate) ?? error
        case .operationCancelled: return CancellationError()
        case .limitExceeded: return error
        default: return CloudError.refused(error.localizedDescription)
        }
    }

    private static func wasReset(_ error: CKError) -> Bool { error.userInfo[CKErrorUserDidResetEncryptedDataKey] != nil }

    private func calling<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch { throw CloudKitStore.translate(error) }
    }

    func account() async throws -> String {
        try await calling {
            switch try await container.accountStatus() {
            case .available: return try await container.userRecordID().recordName + CloudKitStore.suffix
            case .noAccount: throw CloudError.signedOut
            case .couldNotDetermine: throw URLError(.notConnectedToInternet)
            default: throw CloudError.unavailable
            }
        }
    }

    func exists() async throws -> Bool {
        try await calling {
            switch try await db.recordZones(for: [zone])[zone] {
            case .success: return true
            case .failure(let error as CKError) where (error.code == .zoneNotFound || error.code == .userDeletedZone) && !CloudKitStore.wasReset(error): return false
            case .failure(let error): throw error
            case nil: return false
            }
        }
    }

    func open() async throws {
        try await calling {
            let result = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
            _ = try result.saveResults[zone]?.get()
        }
    }

    func rebuild() async throws {
        try await calling {
            _ = try await db.modifyRecordZones(saving: [], deleting: [zone])
            let result = try await db.modifyRecordZones(saving: [CKRecordZone(zoneID: zone)], deleting: [])
            _ = try result.saveResults[zone]?.get()
        }
    }

    func listen() async throws {
        try await calling {
            let subscription = CKRecordZoneSubscription(zoneID: zone, subscriptionID: "changes-" + zone.zoneName)
            let info = CKSubscription.NotificationInfo()
            info.shouldSendContentAvailable = true
            subscription.notificationInfo = info
            let result = try await db.modifySubscriptions(saving: [subscription], deleting: [])
            _ = try result.saveResults[subscription.subscriptionID]?.get()
        }
    }

    func changes(since token: Data?) async throws -> CloudPage {
        try await calling {
            let since = try token.map { try NSKeyedUnarchiver.unarchivedObject(ofClass: CKServerChangeToken.self, from: $0) } ?? nil
            let result = try await db.recordZoneChanges(inZoneWith: zone, since: since, desiredKeys: CloudKitStore.light, resultsLimit: 100)
            var notes: [CloudNote] = [], unreadable: [String] = []
            for (id, change) in result.modificationResultsByID {
                guard let record = try? change.get().record else {
                    unreadable.append(id.recordName)
                    continue
                }
                do { if let note = try CloudKitStore.note(record, light: true) { notes.append(note) } } catch { unreadable.append(id.recordName) }
            }
            let next = try NSKeyedArchiver.archivedData(withRootObject: result.changeToken, requiringSecureCoding: true)
            return CloudPage(notes: notes, token: next, more: result.moreComing, unreadable: unreadable)
        }
    }

    func load(_ key: String) async throws -> CloudNote? {
        try await calling {
            let id = CKRecord.ID(recordName: key, zoneID: zone)
            switch try await db.records(for: [id])[id] {
            case .success(let record): return try CloudKitStore.note(record, light: false)
            case .failure(let error as CKError) where error.code == .unknownItem: return nil
            case .failure(let error): throw error
            case nil: return nil
            }
        }
    }

    // Too much for one request goes in halves.
    func save(_ notes: [CloudNote]) async throws -> [String: CloudSaved] {
        do { return try await send(notes) } catch let error as CKError where error.code == .limitExceeded && notes.count > 1 {
            let half = notes.count / 2
            let first = try await save(Array(notes[..<half]))
            return first.merging(try await save(Array(notes[half...]))) { a, _ in a }
        }
    }

    private func send(_ notes: [CloudNote]) async throws -> [String: CloudSaved] {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: scratch) }
        return try await calling {
            let records = try notes.map { try record($0, scratch) }
            let result = try await db.modifyRecords(saving: records, deleting: [], savePolicy: .ifServerRecordUnchanged, atomically: false)
            var out: [String: CloudSaved] = [:]
            for (id, saved) in result.saveResults {
                switch saved {
                case .success(let record): out[id.recordName] = .saved(CloudKitStore.tag(record))
                case .failure(let error as CKError):
                    switch error.code {
                    case .serverRecordChanged, .unknownItem: out[id.recordName] = .conflict
                    case .invalidArguments, .limitExceeded, .serverRejectedRequest, .assetFileNotFound, .assetFileModified:
                        out[id.recordName] = .refused(error.localizedDescription)
                    default: throw error
                    }
                case .failure(let error): throw error
                }
            }
            return out
        }
    }

    // MARK: records

    private static func tag(_ record: CKRecord) -> Data {
        let coder = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: coder)
        coder.finishEncoding()
        return coder.encodedData
    }

    private func record(_ note: CloudNote, _ scratch: URL) throws -> CKRecord {
        var record: CKRecord?
        if let tag = note.tag, let coder = try? NSKeyedUnarchiver(forReadingFrom: tag) {
            coder.requiresSecureCoding = true
            record = CKRecord(coder: coder)
            coder.finishDecoding()
        }
        let out = record ?? CKRecord(recordType: CloudKitStore.type, recordID: CKRecord.ID(recordName: note.key, zoneID: zone))
        out.encryptedValues["path"] = note.path
        out.encryptedValues["deleted"] = note.data == nil ? 1 : 0
        out.encryptedValues["size"] = note.data?.count ?? 0
        out.encryptedValues["hash"] = note.data.map(sha256hex)
        if let data = note.data, data.count > CloudKitStore.inline {
            let file = scratch.appendingPathComponent(note.key)
            try Disk.writeAtomic(file, data)
            out["file"] = CKAsset(fileURL: file)
            out.encryptedValues["text"] = nil as Data?
        } else {
            out["file"] = nil
            out.encryptedValues["text"] = note.data
        }
        return out
    }

    private static func note(_ record: CKRecord, light: Bool) throws -> CloudNote? {
        guard record.recordType == type else { return nil }
        guard let path = record.encryptedValues["path"] as? String else { throw CloudError.unreadable }
        var note = CloudNote(key: record.recordID.recordName, path: path, data: nil, tag: tag(record))
        if (record.encryptedValues["deleted"] as? Int64 ?? 0) != 0 { return note }
        if let asset = record["file"] as? CKAsset {
            guard let url = asset.fileURL, let data = try? Data(contentsOf: url) else { throw CloudError.unreadable }
            note.data = data
        } else if let text = record.encryptedValues["text"] as? Data {
            note.data = text
        } else if (record.encryptedValues["size"] as? Int64 ?? -1) == 0 {
            note.data = Data()
        } else if light, let hash = record.encryptedValues["hash"] as? String {
            note.elsewhere = hash
        } else {
            throw CloudError.unreadable
        }
        return note
    }
}
