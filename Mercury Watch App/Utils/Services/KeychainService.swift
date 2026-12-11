//
//  KeychainService.swift
//  Mercury Watch App
//
//  Created by Security Hardening on 14/03/26.
//

import Foundation
import Security

enum KeychainService {

    private static let logger = LoggerService(KeychainService.self)

    static func save(key: String, data: Data, synchronizable: Bool = false) -> Bool {
        if synchronizable {
            let syncQuery: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: key,
                kSecAttrSynchronizable as String: kCFBooleanTrue as Any
            ]
            SecItemDelete(syncQuery as CFDictionary)

            var addQuery = syncQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(addQuery as CFDictionary, nil)
            if status == errSecSuccess {
                // Remove any stale local-only copy now that the synced item succeeded.
                delete(key: key, synchronizable: false)
                return true
            }
            logger.log("Synced Keychain save failed for key '\(key)' (\(status)); falling back to local Keychain", level: .error)
        }

        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: kCFBooleanFalse as Any
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        var addQuery = deleteQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(addQuery as CFDictionary, nil)

        if status != errSecSuccess {
            logger.log("Keychain save failed for key '\(key)': \(status)", level: .error)
        }

        return status == errSecSuccess
    }

    static func load(key: String, synchronizable: Bool = false) -> Data? {
        if synchronizable, let synced = loadExact(key: key, synchronizable: true) {
            return synced
        }
        return loadExact(key: key, synchronizable: false)
    }

    private static func loadExact(key: String, synchronizable: Bool) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: synchronizable ? (kCFBooleanTrue as Any) : (kCFBooleanFalse as Any),
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func delete(key: String, synchronizable: Bool = false) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: key,
            kSecAttrSynchronizable as String: synchronizable ? kSecAttrSynchronizableAny : (kCFBooleanFalse as Any)
        ]
        SecItemDelete(query as CFDictionary)
    }

    @discardableResult
    static func saveString(_ value: String, forKey key: String, synchronizable: Bool = false) -> Bool {
        if value.isEmpty {
            delete(key: key, synchronizable: synchronizable)
            return true
        }
        return save(key: key, data: Data(value.utf8), synchronizable: synchronizable)
    }

    static func loadString(forKey key: String, synchronizable: Bool = false) -> String? {
        guard let data = load(key: key, synchronizable: synchronizable) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Reads a secret from Keychain, transparently migrating any legacy
    /// plaintext value and scrubbing the legacy store on first access.
    static func migrateSecret(
        key: String,
        synchronizable: Bool = false,
        legacyRead: () -> String?,
        legacyScrub: () -> Void
    ) -> String {
        if let existing = loadString(forKey: key, synchronizable: synchronizable), !existing.isEmpty {
            legacyScrub()
            return existing
        }
        if let legacy = legacyRead(), !legacy.isEmpty {
            if saveString(legacy, forKey: key, synchronizable: synchronizable) {
                legacyScrub()
            }
            return legacy
        }
        return ""
    }

    // MARK: - Database Encryption Key

    private static let dbEncryptionKeyName = "mercury.tdlib.db.key"

    static func getOrCreateDatabaseEncryptionKey() -> Data {
        if let existing = load(key: dbEncryptionKeyName) {
            return existing
        }

        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)

        guard status == errSecSuccess else {
            logger.log("Failed to generate random key", level: .fatal)
            fatalError("Failed to generate database encryption key")
        }

        let key = Data(bytes)
        if !save(key: dbEncryptionKeyName, data: key) {
            // If the key is not persisted, next launch generates a different
            // one and the encrypted TDLib database becomes unreadable
            logger.log("Failed to persist database encryption key — TDLib data will be lost on next launch", level: .fatal)
        }
        return key
    }

    static func deleteAll() {
        delete(key: dbEncryptionKeyName)
    }
}
