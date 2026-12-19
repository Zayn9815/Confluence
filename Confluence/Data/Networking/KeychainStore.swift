import Foundation
import Security
import CryptoKit
import os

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
    private static let logger = Logger(subsystem: "com.bilal.confluence", category: "keychain")

    internal typealias KeychainRawReader = @Sendable (_ service: String, _ account: String) -> (status: OSStatus, data: Data?)

    private let service: String
    private let rawReader: KeychainRawReader?
    /// Records the most recent unexpected Keychain `OSStatus` error (excluding `errSecItemNotFound`)
    /// encountered by non-throwing `read(...)` helpers so callers and diagnostics can surface lock/access failures.
    public private(set) var lastUnexpectedReadStatus: OSStatus?

    public init(service: String = "com.bilal.confluence.keychain") {
        self.service = service
        self.rawReader = nil
    }

    internal init(
        service: String = "com.bilal.confluence.keychain",
        rawReader: @escaping KeychainRawReader
    ) {
        self.service = service
        self.rawReader = rawReader
    }

    public func clearLastUnexpectedReadStatus() {
        lastUnexpectedReadStatus = nil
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

    /// Non-throwing convenience reader preserving existing call sites while logging and recording
    /// any unexpected Keychain `OSStatus` error (other than `errSecItemNotFound`).
    public func read(_ key: SecretKey) -> String? {
        read(account: key.rawValue)
    }

    /// Non-throwing account reader preserving `read(account:) -> String?` ergonomics while
    /// surfacing unexpected non-`errSecItemNotFound` `OSStatus` failures to `lastUnexpectedReadStatus` and `os.Logger`.
    public func read(account: String) -> String? {
        do {
            return try readStrict(account: account)
        } catch KeychainError.osStatus(let status) {
            lastUnexpectedReadStatus = status
            Self.logger.warning("Keychain read failed for service \(self.service, privacy: .public) with OSStatus \(status, privacy: .public)")
            return nil
        } catch {
            Self.logger.warning("Keychain read failed for service \(self.service, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// Strict throwing reader that returns `nil` ONLY on `errSecItemNotFound` and propagates
    /// all other `OSStatus` failures (e.g. `errSecInteractionNotAllowed`) or invalid UTF-8 errors.
    public func readStrict(_ key: SecretKey) throws -> String? {
        try readStrict(account: key.rawValue)
    }

    /// Strict throwing account reader returning `nil` ONLY on `errSecItemNotFound`.
    public func readStrict(account: String) throws -> String? {
        guard let data = try readData(account: account) else {
            return nil
        }
        guard let decoded = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidUTF8
        }
        return decoded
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

    /// Prunes stale `confluence.ai.calls.YYYY-MM-DD` daily quota counters older than `retentionDays`
    /// from the specified `UserDefaults` suite (or `.standard`). Returns the count of removed keys.
    @discardableResult
    public static func pruneStaleDailyAIQuotaKeys(
        retentionDays: Int = 7,
        referenceDate: Date = Date(),
        suiteName: String? = nil
    ) -> Int {
        AIDailyUsageTracker.pruneStaleKeys(
            retentionDays: retentionDays,
            referenceDate: referenceDate,
            suiteName: suiteName
        )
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
        if let rawReader {
            let response = rawReader(service, account)
            if response.status == errSecItemNotFound {
                return nil
            }
            guard response.status == errSecSuccess, let data = response.data else {
                throw KeychainError.osStatus(response.status)
            }
            return data
        }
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

public enum KeychainError: Error, LocalizedError, Sendable, Equatable {
    case osStatus(OSStatus)
    case invalidUTF8

    public var errorDescription: String? {
        switch self {
        case .osStatus(let code):
            return "Keychain error (OSStatus \(code))"
        case .invalidUTF8:
            return "Keychain item could not be decoded as UTF-8"
        }
    }
}
