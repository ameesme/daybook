import CryptoKit
import Foundation

struct Change: Codable {
    var path: String
    var hash: String
    var size: Int64
    var seq: Int64
    var time: String
    var by: String
}

struct ChangeSet: Codable {
    var vault: String
    var seq: Int64
    var reset: Bool
    var mark: String?
    var changes: [Change]
}

struct PutResult: Codable {
    var hash: String
    var seq: Int64
    var sent: String?
    var merged: Bool?
    var flag: String?
    var content: String?
}

struct HistoryEntry: Codable {
    var seq: Int64
    var time: String
    var hash: String
    var by: String
    var side: Bool?
}

struct Device: Codable, Identifiable {
    var name: String
    var kind: String
    var created: String
    var revoked: Bool?
    var id: String { name }
}

struct ServerInfo: Codable {
    var version: String
    var vault: String
    var today: String
    var you: String
    var kind: String
}

struct PairingCode: Codable {
    var code: String
    var minutes: Int
}

enum APIError: LocalizedError {
    case badURL
    case notFound
    case unauthorized(String)
    case server(String, Int)

    var errorDescription: String? {
        switch self {
        case .badURL: return String(localized: "that is not a server address")
        case .notFound: return String(localized: "not found")
        case .unauthorized(let msg): return msg.isEmpty ? String(localized: "this device is not paired") : msg
        case .server(let msg, let code): return msg.isEmpty ? String(localized: "server error \(code)") : msg
        }
    }
}

final class API: @unchecked Sendable {
    let base: String
    let name: String
    let key: Curve25519.Signing.PrivateKey?
    let session: URLSession

    init(base: String, name: String = "", key: Curve25519.Signing.PrivateKey? = nil) {
        var b = base.trimmingCharacters(in: .whitespacesAndNewlines)
        while b.hasSuffix("/") { b.removeLast() }
        if !b.isEmpty, !b.contains("://") { b = "http://" + b }
        self.base = b
        self.name = name
        self.key = key
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config)
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func escape(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? s
    }

    @discardableResult
    func send(_ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil, timeout: TimeInterval = 30) async throws -> (Data, HTTPURLResponse) {
        let enc = path.split(separator: "/", omittingEmptySubsequences: false).map { API.escape(String($0)) }.joined(separator: "/")
        let q = query.map { "\($0.0)=\(API.escape($0.1))" }.joined(separator: "&")
        var u = base + "/api/v1/" + enc, htp = "/api/v1/" + path
        if !q.isEmpty {
            u += "?" + q
            htp += "?" + q
        }
        guard let url = URL(string: u), url.host != nil else { throw APIError.badURL }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.httpBody = body
        if let key {
            req.setValue("Bearer " + Signer.sign(name: name, key: key, method: method, htp: htp, body: body ?? Data()), forHTTPHeaderField: "Authorization")
        }
        let (data, res) = try await session.data(for: req)
        guard let http = res as? HTTPURLResponse else { throw APIError.server("", 0) }
        if http.statusCode < 300 { return (data, http) }
        struct Failure: Decodable { var error: String }
        let msg = (try? JSONDecoder().decode(Failure.self, from: data))?.error ?? ""
        switch http.statusCode {
        case 404: throw APIError.notFound
        case 401: throw APIError.unauthorized(msg)
        default: throw APIError.server(msg, http.statusCode)
        }
    }

    private func json<T: Decodable>(_ method: String, _ path: String, query: [(String, String)] = [], body: Data? = nil, timeout: TimeInterval = 30) async throws -> T {
        try JSONDecoder().decode(T.self, from: try await send(method, path, query: query, body: body, timeout: timeout).0)
    }

    func changes(since: Int64, mark: String = "", wait: Int) async throws -> ChangeSet {
        try await json("GET", "changes", query: [("since", String(since)), ("wait", String(wait))] + (mark.isEmpty ? [] : [("mark", mark)]), timeout: TimeInterval(wait + 20))
    }

    func object(_ hash: String) async throws -> Data {
        try await send("GET", "object/" + hash).0
    }

    func put(_ path: String, base: String, _ data: Data) async throws -> PutResult {
        try await json("PUT", "file/" + path, query: [("base", base)], body: data, timeout: 60)
    }

    func delete(_ path: String, base: String) async throws -> PutResult {
        try await json("DELETE", "file/" + path, query: [("base", base)])
    }

    func history(_ path: String) async throws -> [HistoryEntry] {
        try await json("GET", "history/" + path)
    }

    func info() async throws -> ServerInfo {
        try await json("GET", "info")
    }

    func devices() async throws -> [Device] {
        try await json("GET", "devices")
    }

    func newCode() async throws -> PairingCode {
        try await json("POST", "devices")
    }

    func revoke(_ name: String) async throws {
        try await send("DELETE", "devices/" + name)
    }

    // Answers with the server's address if a daybook server lives there. Unpaired, it says so with a 401.
    static func probe(_ address: String) async -> String? {
        let typed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if typed.isEmpty { return nil }
        struct Reply: Decodable {
            var name: String?
            var error: String?
        }
        for candidate in typed.contains("://") ? [typed] : ["http://" + typed, "https://" + typed] {
            let api = API(base: candidate)
            guard let url = URL(string: api.base + "/api/v1/info"), url.host != nil else { continue }
            guard let (data, res) = try? await api.session.data(for: URLRequest(url: url, timeoutInterval: 4)),
                  let http = res as? HTTPURLResponse, let reply = try? JSONDecoder().decode(Reply.self, from: data) else { continue }
            if (http.statusCode == 200 && reply.name == "daybook") || (http.statusCode == 401 && reply.error != nil) { return api.base }
        }
        return nil
    }

    static func pair(url: String, code: String, name: String, timeout: TimeInterval = 30) async throws -> Identity {
        let key = Curve25519.Signing.PrivateKey()
        let api = API(base: url)
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "name": name, "kind": "device", "key": Signer.b64(key.publicKey.rawRepresentation)])
        try await api.send("POST", "pair", body: body, timeout: timeout)
        return Identity(url: api.base, name: name, seed: key.rawRepresentation)
    }
}
