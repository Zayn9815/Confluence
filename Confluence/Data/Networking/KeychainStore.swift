import Foundation
import Security
import CryptoKit

public enum SecretKey: String, Sendable, CaseIterable {
    case geminiAPIKey = "com.bilal.confluence.secret.gemini"
    case deepseekAPIKey = "com.bilal.confluence.secret.deepseek"
    case openrouterAPIKey = "com.bilal.confluence.secret.openrouter"
    case finnhubAPIKey = "com.bilal.confluence.secret.finnhub"
}

/// Zero-dependency Swift 6 `Sendable` actor wrapping Apple's native `Security.framework` Keychain.
/// Replaces unmaintained KeychainAccess (which carries SPM `.unsafeFlags` blockers).
/// Uses `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` so optional API keys and local symmetric keys
/// remain encrypted on device and accessible during `BGAppRefreshTask` without ever leaving the device or hitting logs.
public actor KeychainStore {
    public static let shared = KeychainStore()
    public static let tvCookieVaultAESKeyAccount = "tv_cookie_vault_aes_key"

    private let service: String

    public init(service: String = "com.bilal.confluence.keychain") {
        self.service = service
    }

    public func save(_ value: String, for key: SecretKey) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            try delete(key)
            return
        }
        guard let data = trimmed.data(using: .utf8) else { return }
        try saveData(data, account: key.rawValue)
    }

    public func read(_ key: SecretKey) -> String? {
        guard let data = try? readData(account: key.rawValue) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func delete(_ key: SecretKey) throws {
        try deleteData(account: key.rawValue)
    }

    public func hasValue(for key: SecretKey) -> Bool {
        if let v = read(key), !v.isEmpty {
            return true
        }
        return false
    }

    // MARK: - Raw Binary / Symmetric Key Material Storage (Non-Synchronizable, Device-Only)

    public func saveData(_ data: Data, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!
        ]

        let attributesToUpdate: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw KeychainError.osStatus(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.osStatus(updateStatus)
        }
    }

    public func readData(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError.osStatus(status)
        }
        return data
    }

    public func deleteData(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: kCFBooleanFalse!
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError.osStatus(status)
        }
    }

    /// Reads an existing 256-bit (32-byte) symmetric key from Keychain, or generates and persists
    /// a new CSPRNG key only when `errSecItemNotFound` is returned (never overwriting an existing key on transient lock errors).
    public func readOrCreateSymmetricKeyData(
        account: String = KeychainStore.tvCookieVaultAESKeyAccount
    ) throws -> Data {
        if let existing = try readData(account: account), existing.count == 32 {
            return existing
        }
        let generated = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        try saveData(generated, account: account)
        return generated
    }
}

public enum KeychainError: Error, LocalizedError, Sendable {
    case osStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .osStatus(let code):
            return "Keychain error (OSStatus \(code))"
        }
    }
}
