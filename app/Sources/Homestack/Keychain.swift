import Foundation
import Security

/// Secrets live in the login Keychain, never in UserDefaults or plain files.
enum Keychain {
    static let service = "dev.homestack.app"
    static let tokenAccount = "agent-token"
    static let wireGuardAccount = "wireguard-private-key"

    /// On the host Mac, install.sh stores the host token under this service.
    static let hostService = "dev.homestack.host"

    static func read(_ account: String, service: String = Keychain.service) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func save(_ value: String, account: String) -> Bool {
        delete(account)
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: Data(value.utf8),
        ]
        return SecItemAdd(attrs as CFDictionary, nil) == errSecSuccess
    }

    static func delete(_ account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    // Convenience for the agent token.
    static func readToken() -> String? { read(tokenAccount) }
    static func readHostToken() -> String? { read(tokenAccount, service: hostService) }
    @discardableResult static func saveToken(_ t: String) -> Bool { save(t, account: tokenAccount) }
}
