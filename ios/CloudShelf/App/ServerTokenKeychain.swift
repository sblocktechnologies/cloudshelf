import Foundation
import Security

/// The server's access token in the Keychain. The address stays in `server.json`. The item can be
/// read after the first unlock, so background audio and downloads still reach the server while the
/// device is locked, and it stays on this device.
nonisolated enum ServerTokenKeychain {
    static let service = "com.sblock.cloudshelf.server"
    static let account = "access_token"

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func read() -> String? {
        var query = query
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ token: String) throws {
        SecItemDelete(query as CFDictionary)
        var item = query
        item[kSecValueData as String] = Data(token.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status),
                          userInfo: [NSLocalizedDescriptionKey: "The access token could not be saved in the Keychain (\(status))."])
        }
    }

    static func remove() { SecItemDelete(query as CFDictionary) }
}
