import CryptoKit
import Foundation

struct Identity: Codable, Equatable {
    var url: String
    var name: String
    var seed: Data

    var key: Curve25519.Signing.PrivateKey? { try? Curve25519.Signing.PrivateKey(rawRepresentation: seed) }
}

enum Signer {
    static func b64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private struct Claims: Encodable {
        let iss: String
        let iat, exp: Int64
        let jti, htm, htp, bh: String
    }

    static func sign(name: String, key: Curve25519.Signing.PrivateKey, method: String, htp: String, body: Data) -> String {
        let now = Int64(Date().timeIntervalSince1970)
        let jti = Data((0..<12).map { _ in UInt8.random(in: 0...255) })
        let claims = Claims(iss: name, iat: now, exp: now + 60, jti: b64(jti), htm: method, htp: htp, bh: sha256hex(body))
        let msg = b64(Data(#"{"alg":"EdDSA","typ":"JWT"}"#.utf8)) + "." + b64(try! JSONEncoder().encode(claims))
        let sig = (try? key.signature(for: Data(msg.utf8))) ?? Data()
        return msg + "." + b64(sig)
    }
}

enum Keychain {
    // A copy of the app under another id must not find the login of the real one.
    private static let service = Bundle.main.bundleIdentifier ?? "me.amees.daybook"
    private static let account = "identity"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func load() -> Identity? {
        var q = query
        q[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return try? JSONDecoder().decode(Identity.self, from: data)
    }

    @discardableResult
    static func save(_ id: Identity?) -> Bool {
        guard let id, let data = try? JSONEncoder().encode(id) else {
            SecItemDelete(query as CFDictionary)
            return true
        }
        if SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary) == errSecSuccess { return true }
        SecItemDelete(query as CFDictionary)
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(q as CFDictionary, nil) == errSecSuccess
    }
}
