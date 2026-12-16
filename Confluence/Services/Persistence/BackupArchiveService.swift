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
        exportedAtISO8601: String = ISO8601DateFormatter().string(from: Date()),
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
        integritySHA256 = try? c.decodeIfPresent(String.self, forKey: .integritySHA256)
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
        appVersion: String
    ) -> ConfluenceBackupArchive {
        let savedTVURL = UserDefaults.standard.string(forKey: tvLastChartURLDefaultsKey)
        return ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            exportedAtISO8601: ISO8601DateFormatter().string(from: Date()),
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

    @MainActor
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
        appVersion: String
    ) -> String? {
        let archive = buildArchive(settings: settings, store: store, appVersion: appVersion)
        guard let data = try? encodeRedactedArchiveData(archive) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @MainActor
    public static func exportBackupFile(
        settings: PersistedSettingsPayload,
        store: ConfluenceDataStore,
        appVersion: String
    ) -> URL? {
        let archive = buildArchive(settings: settings, store: store, appVersion: appVersion)
        guard let data = try? encodeRedactedArchiveData(archive) else { return nil }
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Confluence_Backup_v\(archive.schemaVersion).json")
        do {
            try data.write(to: tmp, options: .atomic)
            return tmp
        } catch {
            return nil
        }
    }

    public static func decodeAndValidateArchive(from data: Data) throws -> ConfluenceBackupArchive {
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

        // Verify SHA-256 integrity digest when present (v3 archives always embed it; v1/v2 without it remain importable).
        if let expectedDigest = archive.integritySHA256 {
            let trimmedExpected = expectedDigest.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmedExpected.isEmpty,
                  let jsonObject = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let actualDigest = try? canonicalPayloadDigest(fromJSONObject: jsonObject),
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

    private static func isStrictTradingViewChartURL(_ urlString: String) -> Bool {
        guard let parsed = URL(string: urlString),
              parsed.scheme?.lowercased() == "https",
              let host = parsed.host?.lowercased(),
              (host == "tradingview.com" || host.hasSuffix(".tradingview.com")),
              parsed.path.hasPrefix("/chart")
        else { return false }
        return true
    }

    @MainActor
    public static func restoreArchive(
        from data: Data,
        mode: BackupImportMode,
        settingsStore: AppSettingsStore,
        dataStore: ConfluenceDataStore,
        restoreSettingsInMerge: Bool = false
    ) throws -> BackupImportSummary {
        let archive = try decodeAndValidateArchive(from: data)

        if mode == .replace {
            dataStore.resetCalibrationAndHistory()
            dataStore.clearJournalEntries()
            dataStore.clearTrackedJournalEntries()
        }

        let shouldRestoreSettings = (mode == .replace) || restoreSettingsInMerge
        if shouldRestoreSettings {
            settingsStore.payload = archive.settings
            if let tvURLString = archive.tvLastChartURL, isStrictTradingViewChartURL(tvURLString) {
                UserDefaults.standard.set(tvURLString, forKey: tvLastChartURLDefaultsKey)
            }
        } else if let tvURLString = archive.tvLastChartURL,
                  isStrictTradingViewChartURL(tvURLString),
                  (UserDefaults.standard.string(forKey: tvLastChartURLDefaultsKey) ?? "").isEmpty {
            UserDefaults.standard.set(tvURLString, forKey: tvLastChartURLDefaultsKey)
        }

        for sig in archive.signals {
            dataStore.upsertSignal(sig)
        }
        let existingLedgerById: [String: TradeLedgerSnapshot] = (mode == .merge)
            ? Dictionary(dataStore.fetchTradeLedger(limit: 0).map { ($0.fingerprint, $0) }, uniquingKeysWith: { first, _ in first })
            : [:]
        let existingOutcomesById: [String: SignalOutcomeRecord] = (mode == .merge)
            ? Dictionary(dataStore.fetchOutcomeRecords().map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })
            : [:]

        for ledger in archive.tradeLedger {
            if mode == .merge {
                let candRank = ledgerPrecedence(ledger.status)
                if let local = existingLedgerById[ledger.fingerprint] {
                    let localRank = ledgerPrecedence(local.status)
                    if candRank < localRank { continue }
                    if candRank == localRank && localRank >= 2 && local.status != ledger.status { continue }
                }
                if let localOutcome = existingOutcomesById[ledger.fingerprint] {
                    let localOutcomeRank = outcomePrecedence(localOutcome.status)
                    if candRank < localOutcomeRank { continue }
                }
            }
            dataStore.upsertTradeLedgerSnapshot(ledger)
        }

        var acceptedOutcomeCount = 0
        for outcome in archive.outcomes {
            if mode == .merge {
                let candRank = outcomePrecedence(outcome.status)
                if let localOutcome = existingOutcomesById[outcome.signalId] {
                    let localRank = outcomePrecedence(localOutcome.status)
                    if candRank < localRank { continue }
                    if candRank == localRank && localRank >= 2 && localOutcome.status != outcome.status { continue }
                    if candRank == localRank && localOutcome.filledAtEpochSeconds != nil && outcome.filledAtEpochSeconds == nil { continue }
                }
                if let localLedger = existingLedgerById[outcome.signalId] {
                    let localLedgerRank = ledgerPrecedence(localLedger.status)
                    if candRank < localLedgerRank { continue }
                }
            }
            dataStore.updateOutcome(outcome)
            acceptedOutcomeCount += 1
        }

        for entry in archive.journalEntries {
            dataStore.upsertJournalEntry(entry)
        }

        var acceptedTrackedCount = 0
        if !archive.trackedJournalEntries.isEmpty {
            let existingTrackedById: [String: TrackedJournalTrade] = (mode == .merge)
                ? Dictionary(dataStore.loadTrackedJournalEntries().map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                : [:]
            let toImport = archive.trackedJournalEntries.filter { candidate in
                guard mode == .merge, let local = existingTrackedById[candidate.id] else { return true }
                if !local.status.isOpen && candidate.status.isOpen { return false }
                if local.isWinLocked && !candidate.isWinLocked { return false }
                if local.isWinLocked && candidate.status == .loss { return false }
                if local.filledAt != nil && candidate.filledAt == nil { return false }
                let localRank = trackedPrecedence(local.status)
                let candRank = trackedPrecedence(candidate.status)
                if candRank < localRank { return false }
                if candRank == localRank && !local.status.isOpen && local.status != candidate.status { return false }
                return true
            }
            let violations = dataStore.upsertTrackedJournalEntries(toImport)
            acceptedTrackedCount = max(0, toImport.count - violations.count)
        }

        var importedTrapCount = 0
        for trapLog in archive.trapLogs {
            if dataStore.upsertTrapLogSnapshot(trapLog, mergeMode: mode == .merge) {
                importedTrapCount += 1
            }
        }

        // Always re-run lookahead quarantine audit after restore regardless of prior UserDefaults flag.
        _ = dataStore.runLookaheadQuarantineMigrationIfNeeded(force: true)

        return BackupImportSummary(
            signalsImported: archive.signals.count,
            outcomesImported: acceptedOutcomeCount,
            journalImported: acceptedTrackedCount + archive.journalEntries.count,
            settingsRestored: shouldRestoreSettings,
            schemaVersion: archive.schemaVersion,
            trapLogsImported: importedTrapCount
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
        let iso = ISO8601DateFormatter()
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
                iso.string(from: t.createdAt),
                t.exitedAt.map { iso.string(from: $0) } ?? "",
                t.alignedStrategyIDs.joined(separator: ";")
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n")
    }

    public static func buildJournalCSV(entries: [JournalEntrySnapshot]) -> String {
        let iso = ISO8601DateFormatter()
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
                iso.string(from: j.takenAt),
                j.closedAt.map { iso.string(from: $0) } ?? ""
            ]
            lines.append(row.map(csvEscape).joined(separator: ","))
        }
        return lines.joined(separator: "\r\n")
    }

    public static func buildTrackedJournalCSV(entries: [TrackedJournalTrade]) -> String {
        let iso = ISO8601DateFormatter()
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
                let tsPart = f.exitCandleTimestamp.map { iso.string(from: Date(timeIntervalSince1970: $0)) }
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
                iso.string(from: Date(timeIntervalSince1970: j.createdAt)),
                j.filledAt.map { iso.string(from: Date(timeIntervalSince1970: $0)) } ?? "",
                j.closedAt.map { iso.string(from: Date(timeIntervalSince1970: $0)) } ?? "",
                // Columns 25–45 (v2.1 forensic telemetry)
                f.dataProvider ?? "",
                iso.string(from: Date(timeIntervalSince1970: j.signalBarTimestamp)),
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
                f.fillCandleTimestamp.map { iso.string(from: Date(timeIntervalSince1970: $0)) } ?? "",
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
