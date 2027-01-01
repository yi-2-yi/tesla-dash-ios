import Foundation
import CryptoKit
import Security

/// Persists the app's local NIST P-256 Read-Only keypair in the iOS Keychain
/// (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` — never synced to iCloud).
public final class KeychainKeyStore {
    private let service = "com.voltdash.tesla.readonly.key"
    private let account = "p256.vehicle_monitor.private_key"

    public init() {}

    public func loadOrCreatePrivateKey() throws -> P256.KeyAgreement.PrivateKey {
        if let existing = try loadRawRepresentation() {
            return try P256.KeyAgreement.PrivateKey(rawRepresentation: existing)
        }
        let fresh = P256.KeyAgreement.PrivateKey()
        try saveRawRepresentation(fresh.rawRepresentation)
        return fresh
    }

    public func resetKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private func loadRawRepresentation() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        return data
    }

    private func saveRawRepresentation(_ raw: Data) throws {
        resetKey()
        let attrs: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: raw
        ]
        let status = SecItemAdd(attrs as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
    }
}
