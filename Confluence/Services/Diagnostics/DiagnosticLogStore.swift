import Foundation
import OSLog
import SignalEngine

/// Mandatory secret scrubber applied before ANY diagnostic log is persisted or exported.
public enum SecretRedactor {
    private struct CompiledRule: @unchecked Sendable {
        let regex: NSRegularExpression
        let replacement: String
    }

    private static let compiledRules: [CompiledRule] = {
        let rawPatterns: [(String, String)] = [
            // 1. JSON string key-value pairs (runs before header rules so JSON quotes terminate cleanly)
            (#"(?i)("(?:x-goog-api-key|x-finnhub-token|x-api-key|x-mbx-apikey|api_key|apikey|authorization|proxy-authorization|token|access_token|refresh_token|client_secret|cookie|set-cookie|secret|password|sessionid|sessionid_sign)"\s*:\s*")(?:[^"\\]|\\.)+(")"#, "$1[REDACTED]$2"),
            // 2. Full Cookie / Set-Cookie header lines (JSON-escape aware so escaped quotes never corrupt JSON or leak secrets)
            (#"(?i)(^|[\r\n\s(\[{,"'])((?:set-)?cookie)\s*:\s*(?:\\.|[^\\"\r\n])+"#, "$1$2: [REDACTED]"),
            // 3. Space-delimited Bearer tokens & API keys (MUST precede generic KV `auth=` so `auth=Bearer <jwt>` scrubs the token too)
            (#"(?i)\bbearer\s+[A-Za-z0-9\-_\.=+/]+"#, "Bearer [REDACTED]"),
            (#"(?i)\bapikey\s+[A-Za-z0-9\-_\.=]{8,}"#, "apikey [REDACTED]"),
            // 4. Word/delimiter-bounded query/kv pairs (preserves benign identifiers like profileKey=, trapKey=, and semanticKey=)
            (#"(?i)(^|[?&\s;,(\[{"'])(apikey|api_key|api-key|x-goog-api-key|x-api-key|x-finnhub-token|token|access_token|refresh_token|id_token|client_secret|key|secret|password|auth|sessionid|sessionid_sign|tv_ecuid|device_t)\s*=\s*[^&\s"'`\\;,)\]}]+"#, "$1$2=[REDACTED]"),
            // 5. Sensitive HTTP headers (including Proxy-Authorization and quoted/JSON-value-leading headers)
            (#"(?i)(^|[\r\n\s(\[{,"'])(x-goog-api-key|x-finnhub-token|x-api-key|x-mbx-apikey|authorization|proxy-authorization)\s*:\s*[^\r\n,;"{}\[\]\\']+"#, "$1$2: [REDACTED]"),
            // 6. Known provider secret prefixes
            (#"AIza[0-9A-Za-z\-_]{20,}"#, "[REDACTED_GEMINI_KEY]"),
            (#"sk-or-[A-Za-z0-9\-_]{16,}"#, "[REDACTED_OPENROUTER_KEY]"),
            (#"gsk_[A-Za-z0-9\-_]{16,}"#, "[REDACTED_GROQ_KEY]"),
            (#"sk-[A-Za-z0-9\-_]{16,}"#, "[REDACTED_API_KEY]")
        ]
        return rawPatterns.compactMap { pattern, replacement in
            guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
            return CompiledRule(regex: regex, replacement: replacement)
        }
    }()

    public static func redact(_ input: String) -> String {
        guard !input.isEmpty else { return input }
        var result = input
        for rule in compiledRules {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = rule.regex.stringByReplacingMatches(in: result, options: [], range: range, withTemplate: rule.replacement)
        }
        return result
    }
}

public struct AntigravityDiagnosticBundle: Codable, Sendable {
    public static let currentSchemaVersion = 2

    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let appBuild: String
    public let bundleId: String
    public let feedHealth: [FeedHealthSnapshot]
    public let calibrationSummary: CalibrationSummary
    public let strategyBreakdowns: [StrategyDiagnosticBreakdown]
    public let tradeLedger: [TradeLedgerSnapshot]
    public let trapLogs: [TrapLogSnapshot]
    public let journalForensics: [TrackedJournalTrade]
    public let suppressedSignals: [SuppressedSignalEvent]
    public let timestampInvariantViolations: Int
    public let recentRuntimeLogs: [DiagnosticLogSnapshot]
    public let errorLogs: [DiagnosticLogSnapshot]
    public let crashLogs: [CrashLogSnapshot]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        exportedAtISO8601: String,
        appVersion: String,
        appBuild: String,
        bundleId: String,
        feedHealth: [FeedHealthSnapshot],
        calibrationSummary: CalibrationSummary,
        strategyBreakdowns: [StrategyDiagnosticBreakdown],
        tradeLedger: [TradeLedgerSnapshot],
        trapLogs: [TrapLogSnapshot],
        journalForensics: [TrackedJournalTrade] = [],
        suppressedSignals: [SuppressedSignalEvent],
        timestampInvariantViolations: Int,
        recentRuntimeLogs: [DiagnosticLogSnapshot],
        errorLogs: [DiagnosticLogSnapshot],
        crashLogs: [CrashLogSnapshot]
    ) {
        self.schemaVersion = schemaVersion
        self.exportedAtISO8601 = exportedAtISO8601
        self.appVersion = appVersion
        self.appBuild = appBuild
        self.bundleId = bundleId
        self.feedHealth = feedHealth
        self.calibrationSummary = calibrationSummary
        self.strategyBreakdowns = strategyBreakdowns
        self.tradeLedger = tradeLedger
        self.trapLogs = trapLogs
        self.journalForensics = journalForensics
        self.suppressedSignals = suppressedSignals
        self.timestampInvariantViolations = timestampInvariantViolations
        self.recentRuntimeLogs = recentRuntimeLogs
        self.errorLogs = errorLogs
        self.crashLogs = crashLogs
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, exportedAtISO8601, appVersion, appBuild, bundleId
        case feedHealth, calibrationSummary, strategyBreakdowns, tradeLedger
        case trapLogs, journalForensics, suppressedSignals, timestampInvariantViolations
        case recentRuntimeLogs, errorLogs, crashLogs
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? 1
        exportedAtISO8601 = try c.decode(String.self, forKey: .exportedAtISO8601)
        appVersion = try c.decode(String.self, forKey: .appVersion)
        appBuild = try c.decode(String.self, forKey: .appBuild)
        bundleId = try c.decode(String.self, forKey: .bundleId)
        feedHealth = (try? c.decodeIfPresent([FeedHealthSnapshot].self, forKey: .feedHealth)) ?? []
        calibrationSummary = try c.decode(CalibrationSummary.self, forKey: .calibrationSummary)
        strategyBreakdowns = (try? c.decodeIfPresent([StrategyDiagnosticBreakdown].self, forKey: .strategyBreakdowns)) ?? []
        tradeLedger = (try? c.decodeIfPresent([TradeLedgerSnapshot].self, forKey: .tradeLedger)) ?? []
        trapLogs = (try? c.decodeIfPresent([TrapLogSnapshot].self, forKey: .trapLogs)) ?? []
        journalForensics = (try? c.decodeIfPresent([TrackedJournalTrade].self, forKey: .journalForensics)) ?? []
        suppressedSignals = (try? c.decodeIfPresent([SuppressedSignalEvent].self, forKey: .suppressedSignals)) ?? []
        timestampInvariantViolations = (try? c.decodeIfPresent(Int.self, forKey: .timestampInvariantViolations)) ?? 0
        recentRuntimeLogs = (try? c.decodeIfPresent([DiagnosticLogSnapshot].self, forKey: .recentRuntimeLogs)) ?? []
        errorLogs = (try? c.decodeIfPresent([DiagnosticLogSnapshot].self, forKey: .errorLogs)) ?? []
        crashLogs = (try? c.decodeIfPresent([CrashLogSnapshot].self, forKey: .crashLogs)) ?? []
    }

    public struct FeedHealthSnapshot: Codable, Sendable {
        public let name: String
        public let healthy: Bool
        public let latencyMs: Double
        public let detail: String
        public let successCount: Int
        public let failureCount: Int
        public let fallbackCount: Int
        public let lastLatencyMs: Double
        public let droppedFormingBars: Int
        public let closedBarCount: Int
        public let lastBarTimestampISO8601: String?
        public let lastError: String?
    }
}

@MainActor
@Observable
public final class DiagnosticLogStore {
    private let store: ConfluenceDataStore
    private let osLogger = Logger(subsystem: AppVersionMetadata.bundleIdentifier, category: "diagnostics")

    public private(set) var entries: [DiagnosticLogSnapshot] = []

    public init(store: ConfluenceDataStore) {
        self.store = store
        self.entries = store.fetchDiagnosticLogs()
        if store.didQuarantineCorruptStore {
            log(.warn, category: .engine, message: "Recovered from incompatible SQLite store via quarantine backup.")
        }
    }

    public func log(
        _ severity: DiagnosticSeverity,
        category: DiagnosticCategory,
        message: String,
        detail: String? = nil
    ) {
        let safeMsg = SecretRedactor.redact(message)
        let safeDetail = detail.map(SecretRedactor.redact)
        let entry = DiagnosticLogSnapshot(
            severity: severity,
            category: category,
            message: safeMsg,
            detail: safeDetail
        )
        // Coalesced 2s/20-row write batching is owned inside ConfluenceDataStore (zero double-buffering).
        store.appendDiagnosticLog(entry)
        entries.insert(entry, at: 0)
        if entries.count > ConfluenceDataStore.maxStoredLogs {
            entries = Array(entries.prefix(ConfluenceDataStore.maxStoredLogs))
        }

        switch severity {
        case .info:
            osLogger.info("[\(category.rawValue, privacy: .public)] \(safeMsg, privacy: .public)")
        case .warn:
            osLogger.warning("[\(category.rawValue, privacy: .public)] \(safeMsg, privacy: .public)")
        case .error:
            osLogger.error("[\(category.rawValue, privacy: .public)] \(safeMsg, privacy: .public)")
        }
    }

    public func flushPendingLogs() {
        store.flushDiagnosticLogs()
    }

    public func flushPendingLogsAsync() async {
        await store.flushDiagnosticLogsAsync()
    }

    public func reload() {
        flushPendingLogs()
        entries = store.fetchDiagnosticLogs()
    }

    public func clear() {
        flushPendingLogs()
        store.clearDiagnosticLogs()
        entries = []
    }

    public var errorAndCriticalEntries: [DiagnosticLogSnapshot] {
        entries.filter { $0.severity == .error || $0.severity == .warn }
    }

    public var errorOnlyEntries: [DiagnosticLogSnapshot] {
        entries.filter { $0.severity == .error }
    }

    public var errorOnlyCount: Int {
        errorOnlyEntries.count
    }

    public var warnAndErrorCount: Int {
        errorAndCriticalEntries.count
    }

    // MARK: - 1-Tap Antigravity Diagnostic Exports (Strictly Scrubbed)

    public func buildAntigravityMarkdownReport(
        appVersion: String,
        appBuild: String,
        feedHealth: [FeedHealthEntry],
        calibration: CalibrationSummary,
        strategyBreakdowns: [StrategyDiagnosticBreakdown],
        tradeLedger: [TradeLedgerSnapshot],
        trapLogs: [TrapLogSnapshot],
        crashLogs: [CrashLogSnapshot] = [],
        suppressedSignals: [SuppressedSignalEvent] = [],
        timestampInvariantViolations: Int = 0,
        journalForensics: [TrackedJournalTrade] = []
    ) -> String {
        let iso = Date().ISO8601Format()
        var lines: [String] = []
        lines.append("# Confluence Antigravity Diagnostic Report")
        lines.append("- **Schema Version:** \(AntigravityDiagnosticBundle.currentSchemaVersion)")
        lines.append("- **Generated:** \(iso)")
        lines.append("- **App:** Confluence \(appVersion) (\(appBuild)) · `\(AppVersionMetadata.bundleIdentifier)`")
        lines.append("- **Timestamp Invariant Violations:** \(timestampInvariantViolations)")

        lines.append("\n## Feed Health")
        if feedHealth.isEmpty {
            lines.append("- Not checked in this session.")
        } else {
            for f in feedHealth {
                let icon = f.healthy ? "OK" : "FAIL"
                let stats = "ok=\(f.successCount) fail=\(f.failureCount) fallback=\(f.fallbackCount) closed=\(f.closedBarCount) dropped=\(f.droppedFormingBars)"
                lines.append("- [\(icon)] \(f.name): \(SecretRedactor.redact(f.detail)) (\(Int(f.lastLatencyMs.rounded()))ms · \(stats))")
            }
        }

        lines.append("\n## Calibration & Trade Ledger")
        let trapAccText: String = {
            if let acc = calibration.trapAccuracy {
                return "\(Int((acc * 100).rounded()))% (\(calibration.trapRespectedCount)R/\(calibration.trapInvalidatedCount)I, \(calibration.trapBackfilledExcludedCount) backfilled excluded)"
            }
            return "N/A (\(calibration.trapBackfilledExcludedCount) backfilled excluded)"
        }()
        lines.append("- Resolved: \(calibration.resolvedSignals) (\(calibration.tp2Hits) TP2, \(calibration.tp1Hits) TP1, \(calibration.slHits) SL) · Win Rate: \(Int((calibration.winRate * 100).rounded()))% · Net Expectancy: \(String(format: "%+.2fR", calibration.expectancyR)) · Brier: \(String(format: "%.3f", calibration.brierScore)) · Trap Accuracy: \(trapAccText)")
        let recentTrades = tradeLedger.prefix(10)
        for t in recentTrades {
            lines.append("  - \(t.symbol) \(t.timeframe.displayLabel) \(t.direction.rawValue.uppercased()) [\(t.status.rawValue)] \(String(format: "%+.2fR", t.netRMultiple)) · Score \(Int(t.confidencePercent.rounded()))/100 · \(t.regime.badgeLabel) · \(t.dataProvider)")
        }

        lines.append("\n## Journal Forensics (\(journalForensics.count))")
        if journalForensics.isEmpty {
            lines.append("- No automatic journal entries recorded yet.")
        } else {
            let quarantinedCount = journalForensics.filter(\.isLookaheadQuarantined).count
            lines.append("- Total tracked: \(journalForensics.count) · Quarantined: \(quarantinedCount)")
            for j in journalForensics.prefix(15) {
                let f = j.resolvedForensicsPayload()
                let mfeStr = f.mfeR.map { String(format: "%+.2fR", $0) } ?? "n/a"
                let maeStr = f.maeR.map { String(format: "%+.2fR", $0) } ?? "n/a"
                let exitTag = f.exitReason ?? f.exitTriggerType ?? "open"
                let prov = f.dataProvider ?? "unknown"
                let reg = f.regime?.rawValue ?? "n/a"
                let qTag = j.isLookaheadQuarantined ? " [QUARANTINED]" : ""
                lines.append("  - \(j.symbol) \(j.timeframe.displayLabel) \(j.direction.rawValue.uppercased()) [\(j.section.rawValue)/\(j.status.rawValue)] Score:\(Int(j.score.rounded())) · MFE:\(mfeStr) MAE:\(maeStr) Bars:\(f.barsHeld) · Votes:\(f.confirmingStrategies.count)+/\(f.opposingStrategies.count)- · \(prov)/\(reg) · Exit: \(exitTag)\(qTag)")
            }
        }

        lines.append("\n## Per-Strategy Performance & Failures")
        if strategyBreakdowns.isEmpty {
            lines.append("- No resolved strategy outcomes yet.")
        } else {
            for s in strategyBreakdowns {
                let best = s.bestPairs.isEmpty ? "none" : s.bestPairs.joined(separator: ",")
                let worst = s.worstPairs.isEmpty ? "none" : s.worstPairs.joined(separator: ",")
                let bestReg = s.bestRegimes.isEmpty ? "none" : s.bestRegimes.joined(separator: ",")
                let worstReg = s.worstRegimes.isEmpty ? "none" : s.worstRegimes.joined(separator: ",")
                lines.append("- **\(s.displayName):** \(s.wins)W/\(s.losses)L (\(Int((s.winRate * 100).rounded()))%, \(String(format: "%+.2fR", s.expectancyR)), Brier \(String(format: "%.3f", s.brierContribution))) | Best: \(best) [\(bestReg)] | Worst: \(worst) [\(worstReg)]")
            }
        }

        lines.append("\n## Recent Trap Lifecycle Logs")
        if trapLogs.isEmpty {
            lines.append("- No behavioral traps recorded yet.")
        } else {
            for tr in trapLogs.prefix(12) {
                let bf = tr.isBackfilled ? " [BACKFILLED]" : ""
                let priceText = ChartPricePrecision.resolve(
                    symbol: tr.symbol,
                    referencePrice: tr.priceLevel
                ).format(tr.priceLevel)
                lines.append("- \(tr.symbol) \(tr.timeframe.displayLabel) \(tr.direction.rawValue) (\(tr.triggerKind.rawValue)) @ \(priceText) · State: \(tr.currentState.rawValue.uppercased()) · Outcome: \(tr.postTrapOutcome.rawValue)\(bf)")
            }
        }

        lines.append("\n## Suppressed Signals (\(suppressedSignals.count))")
        if suppressedSignals.isEmpty {
            lines.append("- Zero suppressed signals recorded in this session.")
        } else {
            for sup in suppressedSignals.prefix(15) {
                lines.append("- \(sup.symbol) \(sup.timeframe.displayLabel) \(sup.direction.rawValue.uppercased()) [\(sup.section.displayName)]: \(sup.reason)")
            }
        }

        lines.append("\n## Crash & Hang Logs (\(crashLogs.count))")
        if crashLogs.isEmpty {
            lines.append("- Zero crashes or MetricKit hangs recorded.")
        } else {
            for c in crashLogs.prefix(10) {
                let ts = c.timestamp.ISO8601Format()
                lines.append("- [\(c.source.rawValue)] \(ts) · v\(c.appVersion) (\(c.appBuild)) · **\(c.crashType)**: \(c.summary)")
                let previewFrames = c.stackTrace.components(separatedBy: .newlines).prefix(6).joined(separator: " | ")
                if !previewFrames.isEmpty {
                    lines.append("  - Stack: `\(previewFrames)`")
                }
            }
        }

        lines.append("\n## Error & Warning Logs (\(errorAndCriticalEntries.count))")
        let issues = errorAndCriticalEntries.prefix(30)
        if issues.isEmpty {
            lines.append("- Zero warnings or errors recorded.")
        } else {
            for e in issues {
                let ts = e.timestamp.ISO8601Format()
                lines.append("- [\(e.severity.rawValue)][\(e.category.rawValue)] \(ts): \(e.message)")
            }
        }

        return SecretRedactor.redact(lines.joined(separator: "\n"))
    }

    public func exportAntigravityJSONFile(
        appVersion: String,
        appBuild: String,
        feedHealth: [FeedHealthEntry],
        calibration: CalibrationSummary,
        strategyBreakdowns: [StrategyDiagnosticBreakdown],
        tradeLedger: [TradeLedgerSnapshot],
        trapLogs: [TrapLogSnapshot],
        crashLogs: [CrashLogSnapshot] = [],
        suppressedSignals: [SuppressedSignalEvent] = [],
        timestampInvariantViolations: Int = 0,
        journalForensics: [TrackedJournalTrade] = []
    ) -> URL? {
        flushPendingLogs()
        let bundle = AntigravityDiagnosticBundle(
            schemaVersion: AntigravityDiagnosticBundle.currentSchemaVersion,
            exportedAtISO8601: Date().ISO8601Format(),
            appVersion: appVersion,
            appBuild: appBuild,
            bundleId: AppVersionMetadata.bundleIdentifier,
            feedHealth: feedHealth.map {
                .init(
                    name: $0.name,
                    healthy: $0.healthy,
                    latencyMs: $0.latencyMs,
                    detail: SecretRedactor.redact($0.detail),
                    successCount: $0.successCount,
                    failureCount: $0.failureCount,
                    fallbackCount: $0.fallbackCount,
                    lastLatencyMs: $0.lastLatencyMs,
                    droppedFormingBars: $0.droppedFormingBars,
                    closedBarCount: $0.closedBarCount,
                    lastBarTimestampISO8601: $0.lastBarTimestampISO8601,
                    lastError: $0.lastError.map(SecretRedactor.redact)
                )
            },
            calibrationSummary: calibration,
            strategyBreakdowns: strategyBreakdowns,
            tradeLedger: tradeLedger,
            trapLogs: trapLogs,
            journalForensics: Array(journalForensics.prefix(200)),
            suppressedSignals: suppressedSignals,
            timestampInvariantViolations: timestampInvariantViolations,
            recentRuntimeLogs: Array(entries.prefix(250)),
            errorLogs: Array(errorAndCriticalEntries.prefix(100)),
            crashLogs: Array(crashLogs.prefix(50))
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let rawData = try? encoder.encode(bundle),
              let rawString = String(data: rawData, encoding: .utf8)
        else { return nil }

        let scrubbed = SecretRedactor.redact(rawString)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Confluence_Antigravity_Diagnostics.json")
        do {
            try Data(scrubbed.utf8).write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
