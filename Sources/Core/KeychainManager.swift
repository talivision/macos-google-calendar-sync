import Foundation
import Security

/// Manages secure storage of sensitive data in macOS Keychain
public enum KeychainManager {
    /// Default service name for CalendarSync
    public static let defaultService = "com.tali.CalendarSync"

    /// Saves data to the Keychain
    /// - Parameters:
    ///   - data: Data to save
    ///   - service: Service identifier
    ///   - account: Account identifier (e.g., "google_tokens")
    /// - Returns: true if save succeeded
    @discardableResult
    public static func save(data: Data, service: String = defaultService, account: String) -> Bool {
        // Delete any existing item first
        delete(service: service, account: account)

        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlocked
        ]

        var status = SecItemAdd(query as CFDictionary, nil)

        // If the item already exists (delete may have failed due to ACL from a previous binary),
        // fall back to updating the existing item.
        if status == errSecDuplicateItem {
            let searchQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account
            ]
            status = SecItemUpdate(searchQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }

        if status != errSecSuccess {
            logWarning("Keychain save failed for account '\(account)': OSStatus \(status)")
        }

        return status == errSecSuccess
    }

    /// Loads data from the Keychain
    /// - Parameters:
    ///   - service: Service identifier
    ///   - account: Account identifier
    /// - Returns: Data if found, nil otherwise
    public static func load(service: String = defaultService, account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else {
            return nil
        }

        return result as? Data
    }

    /// Deletes data from the Keychain
    /// - Parameters:
    ///   - service: Service identifier
    ///   - account: Account identifier
    @discardableResult
    public static func delete(service: String = defaultService, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    /// Checks if an item exists in the Keychain
    /// - Parameters:
    ///   - service: Service identifier
    ///   - account: Account identifier
    /// - Returns: true if item exists
    public static func exists(service: String = defaultService, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: false
        ]

        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }
}
