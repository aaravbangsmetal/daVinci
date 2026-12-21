import Foundation
import Security

/// API keys for Ask brains. A key lives only in the login Keychain as a
/// generic password with service `daVinci Ask` and the provider as its
/// account. It is never logged or written to a file.
public enum AskKeychain {
    public static let defaultService = "daVinci Ask"

    public enum KeychainError: Error, Equatable, Sendable {
        case invalidAccount
        case invalidSecret
        case encoding
        case status(OSStatus)
    }

    /// Saves a key for `provider`, replacing any earlier value.
    public static func save(
        _ secret: String,
        provider: String,
        service: String = defaultService
    ) throws {
        guard !provider.isEmpty else { throw KeychainError.invalidAccount }
        guard !secret.isEmpty else { throw KeychainError.invalidSecret }
        guard let data = secret.data(using: .utf8) else { throw KeychainError.encoding }

        let query = baseQuery(provider: provider, service: service)
        let existing = SecItemCopyMatching(query as CFDictionary, nil)
        if existing == errSecSuccess {
            let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
            guard update == errSecSuccess else { throw KeychainError.status(update) }
            return
        }
        guard existing == errSecItemNotFound else { throw KeychainError.status(existing) }

        var add = query
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainError.status(status) }
    }

    /// Returns the stored key, or nil when there is none.
    public static func read(
        provider: String,
        service: String = defaultService
    ) throws -> String? {
        guard !provider.isEmpty else { throw KeychainError.invalidAccount }
        var query = baseQuery(provider: provider, service: service)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainError.status(status) }
        guard let data = item as? Data else { throw KeychainError.encoding }
        guard let text = String(data: data, encoding: .utf8) else { throw KeychainError.encoding }
        return text
    }

    /// Removes a stored key. Removing a missing key is not an error.
    public static func delete(
        provider: String,
        service: String = defaultService
    ) throws {
        guard !provider.isEmpty else { throw KeychainError.invalidAccount }
        let status = SecItemDelete(baseQuery(provider: provider, service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.status(status)
        }
    }

    private static func baseQuery(provider: String, service: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider,
        ]
    }
}
