import Foundation
import CryptoKit
import SignalEngine

public enum BackupImportMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case merge = "Merge (Keep Existing)"
    case replace = "Replace All Local Data"

    public var id: String { rawValue }
}

public struct ConfluenceBackupArchive: Codable, Sendable {
    public static let currentSchemaVersion = 3

    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appBundleId: String
    public let appVersion: String
    public let settings: PersistedSettingsPayload
    public let signals: [TradeSignal]
    public let outcomes: [SignalOutcomeRecord]
    public let tradeLedger: [TradeLedgerSnapshot]
    public let journalEntries: [JournalEntrySnapshot]
    public let trackedJournalEntries: [TrackedJournalTrade]
    /// Last opened TradingView chart URL (never includes raw auth cookies).
    public let tvLastChartURL: String?
    /// v3: Forward & historical behavioral trap lifecycle logs.
    public let trapLogs: [TrapLogSnapshot]
    /// v3: Optional SHA-256 hex digest over canonical redacted JSON payload (excluding `integritySHA256`).
    public let integritySHA256: String?

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAtISO8601: String = Date.ISO8601FormatStyle().format(Date()),
        appBundleId: String = "com.bilal.confluence",
        appVersion: String,
        settings: PersistedSettingsPayload,
        signals: [TradeSignal],
        outcomes: [SignalOutcomeRecord],
        tradeLedger: [TradeLedgerSnapshot],
        journalEntries: [JournalEntrySnapshot],
        trackedJournalEntries: [TrackedJournalTrade] = [],
        tvLastChartURL: String? = nil,
        trapLogs: [TrapLogSnapshot] = [],
        integritySHA256: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAtISO8601 = exportedAtISO8601
        self.appBundleId = appBundleId
        self.appVersion = appVersion
        self.settings = settings
        self.signals = signals
        self.outcomes = outcomes
        self.tradeLedger = tradeLedger
        self.journalEntries = journalEntries
        self.trackedJournalEntries = trackedJournalEntries
        self.tvLastChartURL = tvLastChartURL
        self.trapLogs = trapLogs
        self.integritySHA256 = integritySHA256
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAtISO8601, appBundleId, appVersion
        case settings, signals, outcomes, tradeLedger, journalEntries, trackedJournalEntries, tvLastChartURL
        case trapLogs, integritySHA256
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        exportedAtISO8601 = try c.decode(String.self, forKey: .exportedAtISO8601)
        appBundleId = try c.decode(String.self, forKey: .appBundleId)
        appVersion = try c.decode(String.self, forKey: .appVersion)
        settings = try c.decode(PersistedSettingsPayload.self, forKey: .settings)
        signals = (try? c.decodeIfPresent([TradeSignal].self, forKey: .signals)) ?? []
        outcomes = (try? c.decodeIfPresent([SignalOutcomeRecord].self, forKey: .outcomes)) ?? []
        tradeLedger = (try? c.decodeIfPresent([TradeLedgerSnapshot].self, forKey: .tradeLedger)) ?? []
        journalEntries = (try? c.decodeIfPresent([JournalEntrySnapshot].self, forKey: .journalEntries)) ?? []
        trackedJournalEntries = (try? c.decodeIfPresent([TrackedJournalTrade].self, forKey: .trackedJournalEntries)) ?? []
        tvLastChartURL = try? c.decodeIfPresent(String.self, forKey: .tvLastChartURL)
        trapLogs = (try? c.decodeIfPresent([TrapLogSnapshot].self, forKey: .trapLogs)) ?? []
        integritySHA256 = try c.decodeIfPresent(String.self, forKey: .integritySHA256)
        // Legacy v1/v2 backups omitting v3 fields (or containing obsolete "demoWallet") decode cleanly.
    }
}

public struct BackupImportSummary: Sendable, Equatable {
    public let signalsImported: Int
    public let outcomesImported: Int
    public let journalImported: Int
    public let settingsRestored: Bool
    public let schemaVersion: Int
    public let trapLogsImported: Int

    public init(
        signalsImported: Int,
        outcomesImported: Int,
        journalImported: Int,
        settingsRestored: Bool,
        schemaVersion: Int,
        trapLogsImported: Int = 0
    ) {
        self.signalsImported = signalsImported
        self.outcomesImported = outcomesImported
        self.journalImported = journalImported
        self.settingsRestored = settingsRestored
        self.schemaVersion = schemaVersion
        self.trapLogsImported = trapLogsImported
    }
}

/// Strictly read-only pre-restore diff summary computed before any SwiftData or `UserDefaults` write.
public struct BackupRestorePreview: Sendable, Equatable {
    public let archiveSchemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let mode: BackupImportMode
    public let integrityVerified: Bool
    public let isLegacyUnverifiedSchema: Bool

    public let archiveSignalCount: Int
    public let archiveOutcomeCount: Int
    public let archiveTrackedJournalCount: Int
    public let archiveLegacyJournalCount: Int
    public let archiveTrapLogCount: Int

    public let localSignalCount: Int
    public let localOutcomeCount: Int
    public let localTrackedJournalCount: Int
    public let localLegacyJournalCount: Int
    public let localTrapLogCount: Int

    public let archiveHasValidTVChartURL: Bool

    public let signalsToAdd: Int
    public let signalsToUpdate: Int
    public let outcomesToImport: Int
    public let outcomesSkippedByMonotonicGuard: Int
    public let journalEntriesToImport: Int
    public let journalEntriesSkipped: Int
    public let trapLogsToImport: Int
    public let trapLogsSkipped: Int

    public let willOverwriteLocalData: Bool
    public let willRestoreSettings: Bool
    public let settingsDiffSummary: [String]

    public init(
        archiveSchemaVersion: Int,
        exportedAtISO8601: String,
        appVersion: String,
        mode: BackupImportMode,
        integrityVerified: Bool,
        isLegacyUnverifiedSchema: Bool,
        archiveSignalCount: Int,
        archiveOutcomeCount: Int,
        archiveTrackedJournalCount: Int,
        archiveLegacyJournalCount: Int,
        archiveTrapLogCount: Int,
        localSignalCount: Int,
        localOutcomeCount: Int,
        localTrackedJournalCount: Int,
        localLegacyJournalCount: Int,
        localTrapLogCount: Int,
        archiveHasValidTVChartURL: Bool,
        signalsToAdd: Int,
        signalsToUpdate: Int,
        outcomesToImport: Int,
        outcomesSkippedByMonotonicGuard: Int,
        journalEntriesToImport: Int,
        journalEntriesSkipped: Int,
        trapLogsToImport: Int,
        trapLogsSkipped: Int,
        willOverwriteLocalData: Bool,
        willRestoreSettings: Bool,
        settingsDiffSummary: [String]
    ) {
        self.archiveSchemaVersion = archiveSchemaVersion
        self.exportedAtISO8601 = exportedAtISO8601
        self.appVersion = appVersion
        self.mode = mode
        self.integrityVerified = integrityVerified
        self.isLegacyUnverifiedSchema = isLegacyUnverifiedSchema
        self.archiveSignalCount = archiveSignalCount
        self.archiveOutcomeCount = archiveOutcomeCount
        self.archiveTrackedJournalCount = archiveTrackedJournalCount
        self.archiveLegacyJournalCount = archiveLegacyJournalCount
        self.archiveTrapLogCount = archiveTrapLogCount
        self.localSignalCount = localSignalCount
        self.localOutcomeCount = localOutcomeCount
        self.localTrackedJournalCount = localTrackedJournalCount
        self.localLegacyJournalCount = localLegacyJournalCount
        self.localTrapLogCount = localTrapLogCount
        self.archiveHasValidTVChartURL = archiveHasValidTVChartURL
        self.signalsToAdd = signalsToAdd
        self.signalsToUpdate = signalsToUpdate
        self.outcomesToImport = outcomesToImport
        self.outcomesSkippedByMonotonicGuard = outcomesSkippedByMonotonicGuard
        self.journalEntriesToImport = journalEntriesToImport
        self.journalEntriesSkipped = journalEntriesSkipped
        self.trapLogsToImport = trapLogsToImport
        self.trapLogsSkipped = trapLogsSkipped
        self.willOverwriteLocalData = willOverwriteLocalData
        self.willRestoreSettings = willRestoreSettings
        self.settingsDiffSummary = settingsDiffSummary
    }
}

public enum BackupArchiveError: Error, LocalizedError, Sendable {
    case unsupportedSchemaVersion(Int)
    case invalidBundleIdentifier(String)
    case invalidJSON(String)
    case integrityCheckFailed

    public var errorDescription: String? {
        switch self {
        case .unsupportedSchemaVersion(let v):
            return "Backup schema version \(v) is newer than supported version \(ConfluenceBackupArchive.currentSchemaVersion)."
        case .invalidBundleIdentifier(let id):
            return "Backup file belongs to an unrecognized bundle (\(id))."
        case .invalidJSON(let detail):
            return "Could not decode backup JSON: \(detail)"
        case .integrityCheckFailed:
            return "Backup integrity check failed: the file appears corrupted or modified."
        }
    }
}

/// Versioned JSON Backup & Restore + RFC-4180 CSV exporter.
/// Strictly excludes all Keychain API keys and TradingView auth cookies, and passes every exported payload through `SecretRedactor`.
public enum BackupArchiveService {
    public static let tvLastChartURLDefaultsKey = "tv_last_chart_url"

    @MainActor
    public static func buildArchive(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) -> ConfluenceBackupArchive {
        let savedTVURL = defaults.string(forKey: tvLastChartURLDefaultsKey)
        return ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            exportedAtISO8601: Date.ISO8601FormatStyle().format(Date()),
            appBundleId: Bundle.main.bundleIdentifier ?? "com.bilal.confluence",
            appVersion: appVersion,
            settings: settings,
            signals: store.fetchAllSignals(includeDismissed: true),
            outcomes: store.fetchOutcomeRecords(),
            tradeLedger: store.fetchTradeLedger(limit: 0),
            journalEntries: store.fetchJournalEntries(limit: 0),
            trackedJournalEntries: store.loadTrackedJournalEntries(),
            tvLastChartURL: savedTVURL,
            trapLogs: store.fetchTrapLogs(limit: 0),
            integritySHA256: nil
        )
    }

    @MainActor
    public static func buildArchiveAsync(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) async -> ConfluenceBackupArchive {
        let savedTVURL = defaults.string(forKey: tvLastChartURLDefaultsKey)
        let bundleId = Bundle.main.bundleIdentifier ?? "com.bilal.confluence"
        let snapshot = await store.loadBackupExportSnapshotAsync()
        return ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            exportedAtISO8601: Date.ISO8601FormatStyle().format(Date()),
            appBundleId: bundleId,
            appVersion: appVersion,
            settings: settings,
            signals: snapshot.signals,
            outcomes: snapshot.outcomes,
            tradeLedger: snapshot.tradeLedger,
            journalEntries: snapshot.journalEntries,
            trackedJournalEntries: snapshot.trackedJournalEntries,
            tvLastChartURL: savedTVURL,
            trapLogs: snapshot.trapLogs,
            integritySHA256: nil
        )
    }

    private static func sha256Hex(of data: Data) -> String {
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    /// Computes a canonical SHA-256 hex digest over a JSON object dictionary with `integritySHA256` stripped
    /// and all dictionary keys deterministically sorted (independent of Swift `Set` re-encoding order).
    private static func canonicalPayloadDigest(fromJSONObject object: [String: Any]) throws -> String {
        var stripped = object
        stripped.removeValue(forKey: "integritySHA256")
        let canonicalBytes = try JSONSerialization.data(
            withJSONObject: stripped,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )
        return sha256Hex(of: canonicalBytes)
    }

    public static func encodeRedactedArchiveData(_ archive: ConfluenceBackupArchive) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let rawData = try encoder.encode(archive)
        let rawString = String(data: rawData, encoding: .utf8) ?? "{}"
        let redacted = SecretRedactor.redact(rawString)
        let redactedData = Data(redacted.utf8)

        guard var jsonObject = try JSONSerialization.jsonObject(with: redactedData) as? [String: Any] else {
            return redactedData
        }
        let digest = try canonicalPayloadDigest(fromJSONObject: jsonObject)
        jsonObject["integritySHA256"] = digest
        return try JSONSerialization.data(
            withJSONObject: jsonObject,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
    }

    /// Exports redacted JSON string for 1-tap Clipboard backup fallback (LiveContainer safe).
    @MainActor
    public static func exportBackupJSONString(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) -> String? {
        let archive = buildArchive(settings: settings, store: store, appVersion: appVersion, defaults: defaults)
        guard let data = try? encodeRedactedArchiveData(archive) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @MainActor
    public static func exportBackupJSONStringAsync(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) async -> String? {
        let archive = await buildArchiveAsync(settings: settings, store: store, appVersion: appVersion, defaults: defaults)
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Self.encodeRedactedArchiveData(archive) else { return nil }
            return String(data: data, encoding: .utf8)
        }.value
    }

    @MainActor
    public static func exportBackupFile(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) -> URL? {
        let archive = buildArchive(settings: settings, store: store, appVersion: appVersion, defaults: defaults)
        guard let data = try? encodeRedactedArchiveData(archive) else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Confluence_Backup_v\(archive.schemaVersion).json")
        do {
            try data.write(to: tmp, options: .atomic)
            return tmp
        } catch {
            return nil
        }
    }

    @MainActor
    public static func exportBackupFileAsync(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String,
        defaults: UserDefaults = .standard
    ) async -> URL? {
        let archive = await buildArchiveAsync(settings: settings, store: store, appVersion: appVersion, defaults: defaults)
        return await Task.detached(priority: .userInitiated) {
            guard let data = try? Self.encodeRedactedArchiveData(archive) else { return nil }
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Confluence_Backup_v\(archive.schemaVersion).json")
            do {
                try data.write(to: tmp, options: .atomic)
                return tmp
            } catch {
                return nil
            }
        }.value
    }

    public static func decodeAndValidateArchive(from data: Data) throws -> ConfluenceBackupArchive {
        let rawJSONObject: [String: Any]
        do {
            guard let dict = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw BackupArchiveError.invalidJSON("Backup root must be a JSON object.")
            }
            rawJSONObject = dict
        } catch let err as BackupArchiveError {
            throw err
        } catch {
            throw BackupArchiveError.invalidJSON(error.localizedDescription)
        }

        // Inspect raw JSON before decoding so `"integritySHA256": null` or non-string tampering (e.g. `12345`)
        // fails deterministically with `.integrityCheckFailed` instead of bypassing validation.
        let hasExplicitIntegrityKey = rawJSONObject.keys.contains("integritySHA256")
        if hasExplicitIntegrityKey {
            guard let rawDigest = rawJSONObject["integritySHA256"] as? String,
                  !rawDigest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                throw BackupArchiveError.integrityCheckFailed
            }
        }

        let archive: ConfluenceBackupArchive
        do {
            archive = try JSONDecoder().decode(ConfluenceBackupArchive.self, from: data)
        } catch {
            throw BackupArchiveError.invalidJSON(error.localizedDescription)
        }
        guard archive.schemaVersion >= 1 && archive.schemaVersion <= ConfluenceBackupArchive.currentSchemaVersion else {
            throw BackupArchiveError.unsupportedSchemaVersion(archive.schemaVersion)
        }
        let currentBundle = Bundle.main.bundleIdentifier
        let isRecognizedBundle = archive.appBundleId == "com.bilal.confluence"
            || archive.appBundleId.hasPrefix("com.bilal.confluence.")
            || (currentBundle != nil && archive.appBundleId == currentBundle)
        guard isRecognizedBundle else {
            throw BackupArchiveError.invalidBundleIdentifier(archive.appBundleId)
        }

        // v3+ archives MUST carry a valid SHA-256 digest; legacy v1/v2 without the key remain importable
        // unless an explicit `integritySHA256` key was supplied.
        if archive.schemaVersion >= 3 || hasExplicitIntegrityKey {
            guard let expectedDigest = archive.integritySHA256 else {
                throw BackupArchiveError.integrityCheckFailed
            }
            let trimmedExpected = expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmedExpected.isEmpty,
                  let actualDigest = try? canonicalPayloadDigest(fromJSONObject: rawJSONObject),
                  actualDigest == trimmedExpected
            else {
                throw BackupArchiveError.integrityCheckFailed
            }
        }
        return archive
    }

    // MARK: - Monotonic Terminal Precedence (Merge Safety)

    internal static func outcomePrecedence(_ status: SignalOutcomeStatus) -> Int {
        switch status {
        case .pending: return 0
        case .open: return 1
        case .expired, .notFilled, .invalidated, .hitSL: return 2
        case .hitTP1: return 3
        case .hitTP2: return 4
        }
    }

    internal static func ledgerPrecedence(_ status: TradeLedgerStatus) -> Int {
        switch status {
        case .pending: return 0
        case .open: return 1
        case .expired, .notFilled, .invalidated, .slLoss: return 2
        case .tp1Win: return 3
        case .tp2Win: return 4
        }
    }

    internal static func trackedPrecedence(_ status: JournalTradeStatus) -> Int {
        switch status {
        case .pending: return 0
        case .live: return 1
        case .expired, .loss: return 2
        case .winTrackingTP2: return 3
        case .winTP1: return 4
        case .winTP2: return 5
        }
    }

    internal static func isStrictTradingViewChartURL(_ urlString: String) -> Bool {
        guard let parsed = URL(string: urlString),
              let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "https",
              components.port == nil || components.port == 443,
              components.user == nil,
              components.password == nil,
              parsed.user == nil,
              parsed.password == nil,
              let host = components.host,
              TradingViewWebSessionManager.isStrictTradingViewHost(host)
        else { return false }

        let rawPath = components.percentEncodedPath
        let decodedPath = components.path
        for forbidden in ["%", "\\", ";", ".."] {
            if rawPath.contains(forbidden) || decodedPath.contains(forbidden) {
                return false
            }
        }

        let segments = decodedPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard segments.first == "chart" else {
            return false
        }
        for segment in segments.dropFirst() {
            guard !segment.isEmpty,
                  segment.unicodeScalars.allSatisfy({ s in
                      (s.value >= 65 && s.value <= 90)      // A-Z
                          || (s.value >= 97 && s.value <= 122) // a-z
                          || (s.value >= 48 && s.value <= 57)  // 0-9
                          || s.value == 95                     // _
                          || s.value == 45                     // -
                  })
            else {
                return false
            }
        }

        let standardizedPath = parsed.standardized.path
        guard standardizedPath == "/chart" || standardizedPath.hasPrefix("/chart/") else {
            return false
        }
        return true
    }

    @MainActor
    private static func applyRestoredSettingsAndTVURL(
        archive: ConfluenceBackupArchive,
        mode: BackupImportMode,
        settingsStore: AppSettingsStore,
        restoreSettingsInMerge: Bool,
        defaults: UserDefaults
    ) -> Bool {
        let shouldRestoreSettings = (mode == .replace) || restoreSettingsInMerge
        if shouldRestoreSettings {
            settingsStore.payload = archive.settings
            if let tvURLString = archive.tvLastChartURL, isStrictTradingViewChartURL(tvURLString) {
                defaults.set(tvURLString, forKey: tvLastChartURLDefaultsKey)
            } else if mode == .replace {
                defaults.removeObject(forKey: tvLastChartURLDefaultsKey)
            }
        } else if let tvURLString = archive.tvLastChartURL,
                  isStrictTradingViewChartURL(tvURLString),
                  (defaults.string(forKey: tvLastChartURLDefaultsKey) ?? "").isEmpty {
            defaults.set(tvURLString, forKey: tvLastChartURLDefaultsKey)
        }
        return shouldRestoreSettings
    }

    @MainActor
    internal static func finalizeRestore(
        archive: ConfluenceBackupArchive,
        mode: BackupImportMode,
        persisted: BackupRestorePersistenceResult,
        settingsStore: AppSettingsStore,
        restoreSettingsInMerge: Bool,
        defaults: UserDefaults
    ) -> BackupImportSummary {
        let settingsRestored = persisted.didSave
            ? applyRestoredSettingsAndTVURL(
                archive: archive,
                mode: mode,
                settingsStore: settingsStore,
                restoreSettingsInMerge: restoreSettingsInMerge,
                defaults: defaults
            )
            : false
        return BackupImportSummary(
            signalsImported: persisted.signalsImported,
            outcomesImported: persisted.outcomesImported,
            journalImported: persisted.journalImported,
            settingsRestored: settingsRestored,
            schemaVersion: archive.schemaVersion,
            trapLogsImported: persisted.trapLogsImported
        )
    }

    // MARK: - Strictly Read-Only Pre-Restore Diff Preview

    internal static func computeSettingsDiffSummary(
        local: PersistedSettingsPayload,
        archive: PersistedSettingsPayload
    ) -> [String] {
        guard local != archive else { return [] }
        var diffs: [String] = []
        if local.entryTimeframe != archive.entryTimeframe || local.htfTimeframe != archive.htfTimeframe {
            diffs.append("Timeframes: \(local.entryTimeframe.displayLabel)/\(local.htfTimeframe.displayLabel) -> \(archive.entryTimeframe.displayLabel)/\(archive.htfTimeframe.displayLabel)")
        }
        if local.enabledMarkets != archive.enabledMarkets || local.watchlistSymbols != archive.watchlistSymbols {
            diffs.append("Watchlist: \(local.watchlistSymbols.count) -> \(archive.watchlistSymbols.count) symbols (\(archive.enabledMarkets.count) markets)")
        }
        if local.minimumConfidencePercent != archive.minimumConfidencePercent
            || local.minimumRiskReward != archive.minimumRiskReward
            || local.minimumAlignedStrategies != archive.minimumAlignedStrategies {
            diffs.append(
                "Signal rules: min score \(Int(archive.minimumConfidencePercent.rounded())), R:R \(String(format: "%.1f", archive.minimumRiskReward)), \(archive.minimumAlignedStrategies)+ strategies"
            )
        }
        if local.enabledStrategies != archive.enabledStrategies {
            diffs.append("Enabled strategies: \(local.enabledStrategies.count) -> \(archive.enabledStrategies.count)")
        }
        if local.isOrderFlowEnabled != archive.isOrderFlowEnabled {
            diffs.append("Crypto Order Flow: \(local.isOrderFlowEnabled ? "On" : "Off") -> \(archive.isOrderFlowEnabled ? "On" : "Off")")
        }
        if local.terminalThemePreset != archive.terminalThemePreset
            || local.appearanceMode != archive.appearanceMode
            || local.usePureBlackAMOLED != archive.usePureBlackAMOLED
            || local.liquidGlassIntensity != archive.liquidGlassIntensity {
            diffs.append("Appearance: \(archive.terminalThemePreset.displayName) · \(archive.appearanceMode.rawValue)")
        }
        if local.cryptoPrimaryExchange != archive.cryptoPrimaryExchange
            || local.tradFiProviderPreference != archive.tradFiProviderPreference
            || local.cryptoLiveFeedMode != archive.cryptoLiveFeedMode
            || local.tradFiLiveFeedMode != archive.tradFiLiveFeedMode {
            diffs.append("Data feeds: \(archive.cryptoPrimaryExchange.shortLabel) / \(archive.tradFiProviderPreference.rawValue)")
        }
        if local.chartEngine != archive.chartEngine || local.showTradingViewOption != archive.showTradingViewOption {
            diffs.append("Chart engine: \(archive.chartEngine.rawValue)")
        }
        if local.geminiEnabled != archive.geminiEnabled
            || local.aiProvider != archive.aiProvider
            || local.aiModelID != archive.aiModelID {
            diffs.append("AI second-opinion: \(archive.geminiEnabled ? archive.aiProvider.shortLabel : "Off")")
        }
        if local.brokerPriceOffsets != archive.brokerPriceOffsets
            || local.showBrokerAdjustedLevels != archive.showBrokerAdjustedLevels {
            diffs.append("Broker price offsets: \(local.brokerPriceOffsets.count) -> \(archive.brokerPriceOffsets.count)")
        }
        if local.alertRules != archive.alertRules {
            diffs.append("Alert rules & Quiet Hours updated")
        }
        if local.autoScanIntervalMinutes != archive.autoScanIntervalMinutes
            || local.backgroundRefreshEnabled != archive.backgroundRefreshEnabled {
            let intervalLabel = archive.autoScanIntervalMinutes == 0 ? "Manual" : "\(archive.autoScanIntervalMinutes)m"
            diffs.append("Auto-scan cadence: \(intervalLabel)")
        }
        if diffs.isEmpty {
            diffs.append("Other display or risk-sizing preferences updated")
        }
        return diffs
    }

    /// Pure deterministic dry-run mirror of `ConfluencePersistenceOperations.restoreBackupArchive`.
    /// Mutates ZERO database rows, ZERO `AppSettingsStore` properties, and ZERO `UserDefaults` keys.
    internal static func computeRestorePreview(
        archive: ConfluenceBackupArchive,
        mode: BackupImportMode,
        localSnapshot: BackupExportDataSnapshot,
        localSettings: PersistedSettingsPayload,
        restoreSettingsInMerge: Bool = false
    ) -> BackupRestorePreview {
        let integrityVerified = (archive.schemaVersion >= 3) || (archive.integritySHA256 != nil)
        let isLegacyUnverifiedSchema = !integrityVerified
        let hasValidTVURL = archive.tvLastChartURL.map(isStrictTradingViewChartURL) ?? false

        // 1. Signals + default ledger seeding simulation
        var knownSignalFPs: Set<String> = (mode == .merge) ? Set(localSnapshot.signals.map(\.fingerprint)) : []
        var signalsToAdd = 0
        var signalsToUpdate = 0

        var preExistingLocalLedgerRankById: [String: Int] = [:]
        var existingLedgerById: [String: TradeLedgerStatus] = [:]
        if mode == .merge {
            for snap in localSnapshot.tradeLedger {
                let rank = ledgerPrecedence(snap.status)
                preExistingLocalLedgerRankById[snap.fingerprint] = max(preExistingLocalLedgerRankById[snap.fingerprint] ?? -1, rank)
                if existingLedgerById[snap.fingerprint] == nil {
                    existingLedgerById[snap.fingerprint] = snap.status
                }
            }
        }

        var existingOutcomesById: [String: SignalOutcomeRecord] = [:]
        if mode == .merge {
            for rec in localSnapshot.outcomes {
                existingOutcomesById[rec.signalId] = rec
            }
        }

        for sig in archive.signals {
            if knownSignalFPs.contains(sig.fingerprint) {
                signalsToUpdate += 1
            } else {
                signalsToAdd += 1
                knownSignalFPs.insert(sig.fingerprint)
            }
            if mode == .merge,
               sig.levels != nil,
               sig.regime != .crisis,
               (sig.category == .strongSignal || sig.category == .trapAlert),
               existingLedgerById[sig.fingerprint] == nil {
                existingLedgerById[sig.fingerprint] = .pending
            }
        }

        // 2. Trade Ledger monotonic merge simulation (affects outcome guard)
        if mode == .merge {
            for ledger in archive.tradeLedger {
                let candRank = ledgerPrecedence(ledger.status)
                if let localStatus = existingLedgerById[ledger.fingerprint] {
                    let localRank = ledgerPrecedence(localStatus)
                    if candRank < localRank { continue }
                    if candRank <= localRank && localRank >= 2 { continue }
                }
                if let localOutcome = existingOutcomesById[ledger.fingerprint] {
                    let localOutcomeRank = outcomePrecedence(localOutcome.status)
                    if candRank < localOutcomeRank { continue }
                    if candRank <= localOutcomeRank && localOutcomeRank >= 2 { continue }
                }
                existingLedgerById[ledger.fingerprint] = ledger.status
            }
        }

        // 3. Outcomes monotonic merge simulation
        var outcomesToImport = 0
        var outcomesSkipped = 0
        for outcome in archive.outcomes {
            if mode == .merge {
                let candRank = outcomePrecedence(outcome.status)
                let mirroredStatus = ConfluencePersistenceOperations.mirroredLedgerStatus(for: outcome.status)
                var shouldSkip = false
                if let localOutcome = existingOutcomesById[outcome.signalId] {
                    let localRank = outcomePrecedence(localOutcome.status)
                    if candRank < localRank { shouldSkip = true }
                    if candRank <= localRank && localRank >= 2 { shouldSkip = true }
                    if candRank == localRank && localOutcome.filledAtEpochSeconds != nil && outcome.filledAtEpochSeconds == nil {
                        shouldSkip = true
                    }
                }
                if !shouldSkip, let localLedgerStatus = existingLedgerById[outcome.signalId] {
                    let localLedgerRank = ledgerPrecedence(localLedgerStatus)
                    if candRank < localLedgerRank {
                        shouldSkip = true
                    } else if candRank <= localLedgerRank && localLedgerRank >= 2 {
                        let preExistingRank = preExistingLocalLedgerRankById[outcome.signalId] ?? -1
                        let isSameArchiveMatchingStatus = (candRank > preExistingRank)
                            && (localLedgerStatus == mirroredStatus)
                        if !isSameArchiveMatchingStatus {
                            shouldSkip = true
                        }
                    }
                }
                if shouldSkip {
                    outcomesSkipped += 1
                    continue
                }
                existingOutcomesById[outcome.signalId] = outcome
                if existingLedgerById[outcome.signalId] != nil {
                    existingLedgerById[outcome.signalId] = mirroredStatus
                }
            }
            outcomesToImport += 1
        }

        // 4. Legacy Journal Entries simulation
        var existingJournalById: [String: JournalEntrySnapshot] = (mode == .merge)
            ? Dictionary(localSnapshot.journalEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        var journalEntriesToImport = 0
        var journalEntriesSkipped = 0
        for entry in archive.journalEntries {
            if mode == .merge, let local = existingJournalById[entry.id] {
                let canAdvanceOpenToResolved = (local.outcome == .open && entry.outcome != .open)
                if !canAdvanceOpenToResolved {
                    journalEntriesSkipped += 1
                    continue
                }
            }
            journalEntriesToImport += 1
            if mode == .merge {
                existingJournalById[entry.id] = entry
            }
        }

        // 5. Tracked Signal Journal Entries simulation
        var existingTrackedById: [String: TrackedJournalTrade] = (mode == .merge)
            ? Dictionary(localSnapshot.trackedJournalEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        for candidate in archive.trackedJournalEntries {
            if mode == .merge, let local = existingTrackedById[candidate.id] {
                if !local.status.isOpen && candidate.status.isOpen { journalEntriesSkipped += 1; continue }
                if local.isWinLocked && !candidate.isWinLocked { journalEntriesSkipped += 1; continue }
                if local.isWinLocked && candidate.status == .loss { journalEntriesSkipped += 1; continue }
                if local.filledAt != nil && candidate.filledAt == nil { journalEntriesSkipped += 1; continue }
                let localRank = trackedPrecedence(local.status)
                let candRank = trackedPrecedence(candidate.status)
                if candRank < localRank { journalEntriesSkipped += 1; continue }
                if candRank <= localRank && !local.status.isOpen { journalEntriesSkipped += 1; continue }
            }
            if !candidate.isLookaheadQuarantined,
               SignalJournalEngine.validateTimestampInvariants(candidate) != nil {
                journalEntriesSkipped += 1
                continue
            }
            journalEntriesToImport += 1
            if mode == .merge {
                existingTrackedById[candidate.id] = candidate
            }
        }

        // 6. Trap Logs monotonic merge simulation
        var existingTrapsByKey: [String: (stateRaw: String, outcomeRaw: String)] = (mode == .merge)
            ? Dictionary(
                localSnapshot.trapLogs.map { ($0.trapKey, ($0.currentState.rawValue, $0.postTrapOutcome.rawValue)) },
                uniquingKeysWith: { first, _ in first }
            )
            : [:]
        var trapLogsToImport = 0
        var trapLogsSkipped = 0
        for snapshot in archive.trapLogs {
            if mode == .merge, let existing = existingTrapsByKey[snapshot.trapKey] {
                let localOutRank = ConfluencePersistenceOperations.trapOutcomeRank(existing.outcomeRaw)
                let candOutRank = ConfluencePersistenceOperations.trapOutcomeRank(snapshot.postTrapOutcome.rawValue)
                let localStateRank = ConfluencePersistenceOperations.trapStateRank(existing.stateRaw)
                let candStateRank = ConfluencePersistenceOperations.trapStateRank(snapshot.currentState.rawValue)
                if candOutRank < localOutRank || candStateRank < localStateRank {
                    trapLogsSkipped += 1
                    continue
                }
                let nextState = candStateRank > localStateRank ? snapshot.currentState.rawValue : existing.stateRaw
                let nextOut = candOutRank > localOutRank ? snapshot.postTrapOutcome.rawValue : existing.outcomeRaw
                existingTrapsByKey[snapshot.trapKey] = (nextState, nextOut)
            } else if mode == .merge {
                existingTrapsByKey[snapshot.trapKey] = (snapshot.currentState.rawValue, snapshot.postTrapOutcome.rawValue)
            }
            trapLogsToImport += 1
        }

        let willRestoreSettings = (mode == .replace) || restoreSettingsInMerge
        let settingsDiff = computeSettingsDiffSummary(local: localSettings, archive: archive.settings)

        return BackupRestorePreview(
            archiveSchemaVersion: archive.schemaVersion,
            exportedAtISO8601: archive.exportedAtISO8601,
            appVersion: archive.appVersion,
            mode: mode,
            integrityVerified: integrityVerified,
            isLegacyUnverifiedSchema: isLegacyUnverifiedSchema,
            archiveSignalCount: archive.signals.count,
            archiveOutcomeCount: archive.outcomes.count,
            archiveTrackedJournalCount: archive.trackedJournalEntries.count,
            archiveLegacyJournalCount: archive.journalEntries.count,
            archiveTrapLogCount: archive.trapLogs.count,
            localSignalCount: localSnapshot.signals.count,
            localOutcomeCount: localSnapshot.outcomes.count,
            localTrackedJournalCount: localSnapshot.trackedJournalEntries.count,
            localLegacyJournalCount: localSnapshot.journalEntries.count,
            localTrapLogCount: localSnapshot.trapLogs.count,
            archiveHasValidTVChartURL: hasValidTVURL,
            signalsToAdd: signalsToAdd,
            signalsToUpdate: signalsToUpdate,
            outcomesToImport: outcomesToImport,
            outcomesSkippedByMonotonicGuard: outcomesSkipped,
            journalEntriesToImport: journalEntriesToImport,
            journalEntriesSkipped: journalEntriesSkipped,
            trapLogsToImport: trapLogsToImport,
            trapLogsSkipped: trapLogsSkipped,
            willOverwriteLocalData: (mode == .replace),
            willRestoreSettings: willRestoreSettings,
            settingsDiffSummary: settingsDiff
        )
    }

    @MainActor
    public static func previewRestore(
        from data: Data,
        mode: BackupImportMode,
        localSettings: PersistedSettingsPayload,
        dataStore: ConfluenceDataStore,
        restoreSettingsInMerge: Bool = false
    ) throws -> BackupRestorePreview {
        let archive = try decodeAndValidateArchive(from: data)
        let localSnapshot = BackupExportDataSnapshot(
            signals: dataStore.fetchAllSignals(includeDismissed: true),
            outcomes: dataStore.fetchOutcomeRecords(),
            tradeLedger: dataStore.fetchTradeLedger(limit: 0),
            journalEntries: dataStore.fetchJournalEntries(limit: 0),
            trackedJournalEntries: dataStore.loadTrackedJournalEntries(),
            trapLogs: dataStore.fetchTrapLogs(limit: 0)
        )
        return computeRestorePreview(
            archive: archive,
            mode: mode,
            localSnapshot: localSnapshot,
            localSettings: localSettings,
            restoreSettingsInMerge: restoreSettingsInMerge
        )
    }

    @MainActor
    public static func previewRestoreAsync(
        from data: Data,
        mode: BackupImportMode,
        localSettings: PersistedSettingsPayload,
        dataStore: ConfluenceDataStore,
        restoreSettingsInMerge: Bool = false
    ) async throws -> BackupRestorePreview {
        let archive = try await Task.detached(priority: .userInitiated) {
            try Self.decodeAndValidateArchive(from: data)
        }.value
        let localSnapshot = await dataStore.loadBackupExportSnapshotAsync()
        return await Task.detached(priority: .userInitiated) {
            Self.computeRestorePreview(
                archive: archive,
                mode: mode,
                localSnapshot: localSnapshot,
                localSettings: localSettings,
                restoreSettingsInMerge: restoreSettingsInMerge
            )
        }.value
    }

    @MainActor
    public static func restoreArchive(
        from data: Data,
        mode: BackupImportMode,
        settingsStore: AppSettingsStore,
        dataStore: ConfluenceDataStore,
        restoreSettingsInMerge: Bool = false,
        defaults: UserDefaults = .standard
    ) throws -> BackupImportSummary {
        let archive = try decodeAndValidateArchive(from: data)
        let persisted = dataStore.restoreBackupArchive(archive, mode: mode)
        return finalizeRestore(
            archive: archive,
            mode: mode,
            persisted: persisted,
            settingsStore: settingsStore,
            restoreSettingsInMerge: restoreSettingsInMerge,
            defaults: defaults
        )
    }

    @MainActor
    public static func restoreArchiveAsync(
        from data: Data,
        mode: BackupImportMode,
        settingsStore: AppSettingsStore,
        dataStore: ConfluenceDataStore,
        restoreSettingsInMerge: Bool = false,
        defaults: UserDefaults = .standard
    ) async throws -> BackupImportSummary {
        let archive = try await Task.detached(priority: .userInitiated) {
            try Self.decodeAndValidateArchive(from: data)
        }.value
        let persisted = await dataStore.restoreBackupArchiveAsync(archive, mode: mode)
        return finalizeRestore(
            archive: archive,
            mode: mode,
            persisted: persisted,
            settingsStore: settingsStore,
            restoreSettingsInMerge: restoreSettingsInMerge,
            defaults: defaults
        )
    }

    // MARK: - RFC-4180 CSV Exports (SecretRedacted + Formula-Injection Neutralized)

    public static func csvEscape(_ field: String) -> String {
        let cleaned = SecretRedactor.redact(field)
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        let startsWithRawTabOrCR = cleaned.first == "\t" || cleaned.first == "\r"
        let startsWithFormulaTrigger: Bool = {
            guard let first = trimmed.first else { return false }
            if first == "=" || first == "+" || first == "@" || first == "\t" || first == "\r" {
                return true
            }
            if first == "-" {
                // Preserve genuine finite negative numbers (e.g. "-1.50", "-42.00"), neutralize formulas (e.g. "-1+1", "-cmd").
                guard let parsed = Double(trimmed), parsed.isFinite else {
                    return true
                }
                return false
            }
            return false
        }()
        let safeField = (startsWithRawTabOrCR || startsWithFormulaTrigger) ? ("'" + cleaned) : cleaned
        if safeField.contains(",") || safeField.contains("\"") || safeField.contains("\n") || safeField.contains("\r") {
            let doubled = safeField.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(doubled)\""
        }
        return safeField
    }

    public static func buildTradeLedgerCSV(entries: [TradeLedgerSnapshot]) -> String {
        let iso = Date.ISO8601FormatStyle()
        var lines: [String] = [
            "fingerprint,symbol,market,timeframe,direction,entry_low,entry_high,entry_mid,stop_loss,tp1,tp2,score,regime,killzone,provider,status,net_r,created_at,exited_at,strategies"
        ]
        for t in entries {
            let row: [String] = [
                t.fingerprint,
                t.symbol,
                t.marketClass.rawValue,
                t.timeframe.rawValue,
                t.direction.rawValue,
                String(format: "%.6f", t.entryLow),
                String(format: "%.6f", t.entryHigh),
                String(format: "%.6f", t.entryMid),
                String(format: "%.6f", t.stopLoss),
                String(format: "%.6f", t.tp1),
                String(format: "%.6f", t.tp2),
                String(format: "%.1f", t.confidencePercent),
                t.regime.rawValue,
                t.killzone.rawValue,
                t.dataProvider,
                t.status.rawValue,
                String(format: "%.3f", t.netRMultiple),
                iso.format(t.createdAt),
                t.exitedAt.map { iso.format($0) } ?? "",
                t.alignedStrategyIDs.joined(separator: ";")
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n")
    }

    public static func buildJournalCSV(entries: [JournalEntrySnapshot]) -> String {
        let iso = Date.ISO8601FormatStyle()
        var lines: [String] = [
            "id,signal_fingerprint,symbol,market,timeframe,direction,planned_entry,actual_fill,stop_loss,tp1,tp2,exit_price,position_size,outcome,my_r,system_r,tags,notes,taken_at,closed_at"
        ]
        for j in entries {
            let row: [String] = [
                j.id,
                j.signalFingerprint ?? "",
                j.symbol,
                j.marketClass.rawValue,
                j.timeframe.rawValue,
                j.direction.rawValue,
                String(format: "%.6f", j.plannedEntry),
                j.actualFillPrice.map { String(format: "%.6f", $0) } ?? "",
                String(format: "%.6f", j.stopLoss),
                String(format: "%.6f", j.tp1),
                j.tp2.map { String(format: "%.6f", $0) } ?? "",
                j.exitPrice.map { String(format: "%.6f", $0) } ?? "",
                j.positionSizeText ?? "",
                j.outcome.rawValue,
                j.effectiveRMultiple.map { String(format: "%.3f", $0) } ?? "",
                j.systemRMultiple.map { String(format: "%.3f", $0) } ?? "",
                j.tags.joined(separator: ";"),
                j.notes,
                iso.format(j.takenAt),
                j.closedAt.map { iso.format($0) } ?? ""
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n")
    }

    public static func buildTrackedJournalCSV(entries: [TrackedJournalTrade]) -> String {
        let iso = Date.ISO8601FormatStyle()
        let baseHeaders = [
            "id", "section", "symbol", "market", "timeframe", "direction", "status", "score",
            "entry_low", "entry_high", "entry_price", "fill_price", "stop_loss", "tp1", "tp2",
            "current_price", "live_pnl_pct", "live_r", "realized_r", "order_flow_status",
            "filter_reason", "created_at", "filled_at", "closed_at"
        ]
        let forensicHeaders = [
            "data_provider",
            "signal_bar_timestamp",
            "regime",
            "killzone",
            "htf_bias",
            "signal_rationale",
            "confirming_strategies",
            "opposing_strategies",
            "strategy_votes",
            "rejection_details",
            "trap_veto_key",
            "fill_trigger_type",
            "fill_candle_timestamp",
            "fill_slippage_r",
            "friction_cost_r",
            "mfe_r",
            "mae_r",
            "bars_held",
            "exit_trigger_type",
            "exit_candle_ohlc",
            "exit_reason"
        ]
        var lines: [String] = [(baseHeaders + forensicHeaders).joined(separator: ",")]
        for j in entries {
            let f = j.resolvedForensicsPayload()
            let strategyVotesText = f.strategyVotes.map { vote in
                "\(vote.strategyID):\(vote.pillar):\(vote.vote):\(String(format: "%.2f", vote.weight))"
            }.joined(separator: ";")

            var mergedRejections = f.rejectionDetails
            for sup in f.suppressedReasons where !sup.isEmpty && !mergedRejections.contains(sup) {
                mergedRejections.append(sup)
            }

            let exitCandleText: String = {
                let tsPart = f.exitCandleTimestamp.map { iso.format(Date(timeIntervalSince1970: $0)) }
                switch (tsPart, f.exitCandleOHLC) {
                case (let ts?, let ohlc?): return "\(ts) | \(ohlc)"
                case (nil, let ohlc?): return ohlc
                case (let ts?, nil): return ts
                case (nil, nil): return ""
                }
            }()

            let row: [String] = [
                // Columns 1–24 (strictly unchanged)
                j.id,
                j.section.rawValue,
                j.symbol,
                j.assetClass.rawValue,
                j.timeframe.rawValue,
                j.direction.rawValue,
                j.status.rawValue,
                String(format: "%.1f", j.score),
                String(format: "%.6f", j.entryZoneLow),
                String(format: "%.6f", j.entryZoneHigh),
                String(format: "%.6f", j.entryPrice),
                j.fillPrice.map { String(format: "%.6f", $0) } ?? "",
                String(format: "%.6f", j.stopLoss),
                String(format: "%.6f", j.target1),
                String(format: "%.6f", j.target2),
                String(format: "%.6f", j.currentPrice),
                String(format: "%.3f", j.livePnLPercent),
                String(format: "%.3f", j.liveRMultiple),
                j.realizedR.map { String(format: "%.3f", $0) } ?? "",
                j.orderFlowStatus,
                j.filterReason ?? "",
                iso.format(Date(timeIntervalSince1970: j.createdAt)),
                j.filledAt.map { iso.format(Date(timeIntervalSince1970: $0)) } ?? "",
                j.closedAt.map { iso.format(Date(timeIntervalSince1970: $0)) } ?? "",
                // Columns 25–45 (v2.1 forensic telemetry)
                f.dataProvider ?? "",
                iso.format(Date(timeIntervalSince1970: j.signalBarTimestamp)),
                f.regime?.rawValue ?? "",
                f.killzone?.rawValue ?? "",
                f.htfBias?.rawValue ?? "",
                f.signalRationale ?? "",
                f.confirmingStrategies.joined(separator: ";"),
                f.opposingStrategies.joined(separator: ";"),
                strategyVotesText,
                mergedRejections.joined(separator: ";"),
                f.trapVetoKey ?? "",
                f.fillTriggerType ?? "",
                f.fillCandleTimestamp.map { iso.format(Date(timeIntervalSince1970: $0)) } ?? "",
                f.fillSlippageR.map { String(format: "%.4f", $0) } ?? "",
                f.frictionCostR.map { String(format: "%.4f", $0) } ?? "",
                f.mfeR.map { String(format: "%.3f", $0) } ?? "",
                f.maeR.map { String(format: "%.3f", $0) } ?? "",
                String(f.barsHeld),
                f.exitTriggerType ?? "",
                exitCandleText,
                f.exitReason ?? ""
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n")
    }

    public static func writeCSVToTemporaryFile(content: String, filename: String) -> URL? {
        let safe = SecretRedactor.redact(content)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try Data(safe.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
