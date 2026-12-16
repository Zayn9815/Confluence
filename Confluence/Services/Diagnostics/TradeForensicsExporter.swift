import Foundation
import SignalEngine

// MARK: - Date Window Filter for Trade Forensics

public enum ForensicsDateWindow: String, CaseIterable, Identifiable, Codable, Sendable {
    case fiveDays = "5 Days"
    case sevenDays = "7 Days"
    case thirtyDays = "30 Days"
    case all = "All"

    public var id: String { rawValue }

    public var lookbackSeconds: TimeInterval? {
        switch self {
        case .fiveDays: return 5.0 * 86_400.0
        case .sevenDays: return 7.0 * 86_400.0
        case .thirtyDays: return 30.0 * 86_400.0
        case .all: return nil
        }
    }

    public var fileSlug: String {
        switch self {
        case .fiveDays: return "5d"
        case .sevenDays: return "7d"
        case .thirtyDays: return "30d"
        case .all: return "all"
        }
    }

    public func includes(epochSeconds: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard let lookback = lookbackSeconds else { return true }
        return epochSeconds >= (now - lookback)
    }
}

// MARK: - Section 1: System Logs Export Bundle (Crash + Error + Normal)

public struct SystemLogsExportBundle: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let appBuild: String
    public let summary: Summary
    public let crashLogs: [CrashLogSnapshot]
    public let errorLogs: [DiagnosticLogSnapshot]
    public let normalLogs: [DiagnosticLogSnapshot]
    public let feedHealth: [AntigravityDiagnosticBundle.FeedHealthSnapshot]

    public struct Summary: Codable, Sendable {
        public let totalCrashLogs: Int
        public let totalErrorLogs: Int
        public let totalWarningLogs: Int
        public let totalNormalLogs: Int
        public let timestampInvariantViolations: Int
    }
}

// MARK: - Section 2: Detailed Per-Trade Forensics Record & Antigravity Review Bundle

public struct TradeForensicsDetailRecord: Codable, Sendable, Identifiable {
    public let id: String
    public let symbol: String
    public let marketClass: String
    public let timeframe: String
    public let htfTimeframe: String?
    public let section: String
    public let direction: String
    public let createdAtISO8601: String
    public let filledAtISO8601: String?
    public let closedAtISO8601: String?
    public let createdAtEpochSeconds: TimeInterval

    // Outcome & Execution Metrics
    public let status: String
    public let outcomeLabel: String
    public let isWin: Bool
    public let isLoss: Bool
    public let isResolved: Bool
    public let scorePercent: Double
    public let plannedRR: Double
    public let netR: Double
    public let entryPrice: Double
    public let fillPrice: Double?
    public let fillSlippageR: Double?
    public let stopLoss: Double
    public let target1: Double
    public let target2: Double?
    public let mfeR: Double?
    public let maeR: Double?
    public let barsHeld: Int
    public let exitReason: String?

    // Why Signal Was Given + Strategies & Confirmations
    public let whyGiven: String
    public let confirmingStrategies: [String]
    public let opposingStrategies: [String]
    public let pillarsAligned: [String]
    public let rejectionReasons: [String]

    // Market Structure, Concepts, Psychology & Order Flow
    public let conceptsTriggered: [String]
    public let htfBias: String
    public let regime: String
    public let killzone: String
    public let dataProvider: String
    public let proDirection: String
    public let retailCrowdDirection: String
    public let psychologySummary: String
    public let behavioralBadges: [String]
    public let orderFlowStatus: String
    public let orderFlowSummaryText: String?

    // Macro & Breaking News Context at Signal Time
    public let preNewsBadge: String?
    public let postNewsCatalystBadge: String?
    public let nearbyMacroEvents: [String]
    public let nearbyNewsHeadlines: [String]

    // Automated Root-Cause Analysis for Antigravity
    public let winLossDiagnosis: String
}

public struct ForensicsWindowSummary: Codable, Sendable {
    public let totalTrades: Int
    public let strongTrades: Int
    public let trapTrades: Int
    public let filteredTrades: Int
    public let resolvedTrades: Int
    public let wins: Int
    public let losses: Int
    public let openTrades: Int
    public let pendingTrades: Int
    public let expiredOrInvalidated: Int
    public let winRatePercent: Double
    public let wilson95LowPercent: Double?
    public let wilson95HighPercent: Double?
    public let totalNetR: Double
    public let expectancyR: Double
    public let profitFactor: Double?
    public let crashCount: Int
    public let errorCount: Int
}

public struct ForensicsGroupBreakdown: Codable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let total: Int
    public let wins: Int
    public let losses: Int
    public let winRatePercent: Double
    public let totalNetR: Double
    public let expectancyR: Double
}

public struct AntigravityTradeForensicsBundle: Codable, Sendable {
    public static let currentSchemaVersion = 3

    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let appBuild: String
    public let bundleId: String
    public let dateWindow: String
    public let activeStrategyProfileKey: String
    public let enabledStrategies: [String]
    public let thresholds: ThresholdConfig
    public let summary: ForensicsWindowSummary
    public let byStrategy: [ForensicsGroupBreakdown]
    public let byRegime: [ForensicsGroupBreakdown]
    public let bySymbol: [ForensicsGroupBreakdown]
    public let byKillzone: [ForensicsGroupBreakdown]
    public let trades: [TradeForensicsDetailRecord]
    public let trapLogs: [TrapLogSnapshot]
    public let suppressedSignals: [SuppressedSignalEvent]

    public struct ThresholdConfig: Codable, Sendable {
        public let strongSignalMinScore: Double
        public let trapsAndFilteredMinScore: Double
        public let minimumRiskReward: Double
        public let entryTimeframe: String
        public let htfTimeframe: String
        public let orderFlowEnabled: Bool
    }
}

// MARK: - Exporter Implementation

public enum TradeForensicsExporter {
    private static func isoString(from date: Date) -> String {
        date.ISO8601Format()
    }

    /// Builds rich, human- and AI-readable trade forensic records by joining automatic Journal trades
    /// with their persisted `TradeSignal`, economic calendar events, and breaking news context.
    @MainActor
    public static func buildTradeRecords(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [TradeForensicsDetailRecord] {
        let signalsByFP = coordinator.store.fetchSignalsByFingerprint(limit: 500)
        let signalsByCanonical: [String: TradeSignal] = Dictionary(
            signalsByFP.values.map { (CanonicalSignalKey.make(for: $0), $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let allEntries = coordinator.journalCoordinator.allEntries
            .filter { !$0.isLookaheadQuarantined && window.includes(epochSeconds: $0.createdAt, now: now) }
            .sorted { $0.createdAt > $1.createdAt }

        let calendar = coordinator.calendarEvents
        let headlines = coordinator.breakingNews

        return allEntries.map { trade in
            let canonical = trade.canonicalKey ?? CanonicalSignalKey.make(for: trade)
            let sig = signalsByCanonical[canonical]
                ?? signalsByFP.values.first(where: {
                    $0.symbol == trade.symbol
                    && $0.timeframe == trade.timeframe
                    && $0.direction == trade.direction
                    && abs($0.barCloseEpochSeconds - (trade.signalBarTimestamp + trade.timeframe.seconds)) <= trade.timeframe.seconds * 2.0
                })
            let f = trade.resolvedForensicsPayload()

            let confirmingNames: [String] = {
                if !f.confirmingStrategies.isEmpty {
                    return f.confirmingStrategies.map { StrategyID.displayName(forRawKey: $0) }
                }
                if let sig, !sig.alignedStrategies.isEmpty {
                    return sig.alignedStrategies.map(\.name)
                }
                return trade.matchedStrategyIDs.map { StrategyID.displayName(forRawKey: $0) }
            }()

            let opposingNames = f.opposingStrategies.map { StrategyID.displayName(forRawKey: $0) }

            let pillars: [String] = {
                let rawIDs = !f.confirmingStrategies.isEmpty ? f.confirmingStrategies : trade.matchedStrategyIDs
                var seen: [String] = []
                for raw in rawIDs {
                    if let sid = StrategyID(rawValue: raw) {
                        let p = sid.pillar.rawValue
                        if !seen.contains(p) { seen.append(p) }
                    }
                }
                if seen.isEmpty, let sig {
                    for s in sig.alignedStrategies {
                        let p = s.pillar.rawValue
                        if !seen.contains(p) { seen.append(p) }
                    }
                }
                return seen
            }()

            let concepts: [String] = {
                var list: [String] = []
                if let sig {
                    for s in sig.alignedStrategies {
                        let item = "\(s.name): \(s.detail)"
                        if !list.contains(item) { list.append(item) }
                    }
                }
                if list.isEmpty {
                    for vote in f.strategyVotes where vote.vote == "confirm" || vote.vote == "aligned" {
                        let item = "\(StrategyID.displayName(forRawKey: vote.strategyID)): \(vote.detail)"
                        if !list.contains(item) { list.append(item) }
                    }
                }
                if list.isEmpty {
                    list = confirmingNames
                }
                return list
            }()

            let plannedRisk = abs(trade.entryPrice - trade.stopLoss)
            let plannedRR = plannedRisk > 1e-9 ? abs(trade.target1 - trade.entryPrice) / plannedRisk : 0.0
            let netR = trade.realizedR ?? (trade.status.isOpen ? trade.liveRMultiple : 0.0)

            let regimeLabel = (f.regime ?? sig?.regime)?.badgeLabel ?? "Unknown"
            let killzoneLabel = (f.killzone ?? sig?.killzone)?.displayName ?? "Unknown"
            let htfBiasLabel = (f.htfBias ?? sig?.htfBias)?.rawValue.uppercased() ?? "NEUTRAL"
            let providerLabel = f.dataProvider ?? sig?.dataProvider ?? "Live Feed"

            let psychSummary = sig?.psychologyReport.whatHappened
                ?? f.signalRationale
                ?? "Deterministic \(trade.section.displayName) evaluation."
            let proDir = sig?.psychologyReport.proDirection.rawValue.uppercased() ?? "NEUTRAL"
            let retailDir = sig?.psychologyReport.retailCrowdDirection.rawValue.uppercased() ?? "NEUTRAL"
            let badges = sig?.psychologyReport.behavioralBadges ?? []

            let ofText: String? = {
                if let of = trade.orderFlowSummary ?? sig?.orderFlowSummary {
                    var parts = [
                        of.venue,
                        String(format: "OBI %+.0f%%", of.obiWeighted * 100),
                        String(format: "CVD %+.0f%%", of.cvdRatio * 100)
                    ]
                    if let a = of.absorptionTag { parts.append(a) }
                    if let d = of.divergenceTag { parts.append(d) }
                    return parts.joined(separator: " · ")
                }
                return nil
            }()

            // Match nearby economic calendar prints (±3h around signal time) and breaking news (±6h)
            let assetDesc = WatchlistDefaults.descriptor(for: trade.symbol)
            let exposedCurrencies = assetDesc?.exposedMacroCurrencies ?? ["USD"]
            let nearbyMacro = calendar
                .filter { ev in
                    exposedCurrencies.contains(ev.currency)
                    && abs(ev.scheduledEpochSeconds - trade.createdAt) <= 3.0 * 3_600.0
                }
                .prefix(4)
                .map { ev -> String in
                    let act = ev.actual.map { String(format: "%.2f", $0) } ?? "pending"
                    let fc = ev.forecast.map { String(format: "%.2f", $0) } ?? "n/a"
                    return "\(ev.currency) \(ev.name) (\(ev.importance.rawValue), actual: \(act), forecast: \(fc))"
                }

            let nearbyNews = headlines
                .filter { item in
                    abs(item.publishedEpochSeconds - trade.createdAt) <= 6.0 * 3_600.0
                    && (item.affectedAssets.contains(trade.symbol)
                        || item.affectedAssets.contains(where: { exposedCurrencies.contains($0) })
                        || item.affectedAssets.isEmpty)
                }
                .prefix(3)
                .map { "[\($0.sentiment.rawValue)] \($0.title) (\($0.source))" }

            let whyGiven: String = {
                if let rationale = f.signalRationale, !rationale.isEmpty {
                    return rationale
                }
                let stratPart = confirmingNames.isEmpty ? "Technical confluence" : confirmingNames.prefix(4).joined(separator: " + ")
                let pillarPart = pillars.isEmpty ? "" : " across \(pillars.count) pillar(s)"
                return "\(trade.direction.rawValue.uppercased()) setup (Score \(Int(trade.score.rounded()))/100\(pillarPart)) driven by \(stratPart) in \(regimeLabel) / \(killzoneLabel) with HTF \(htfBiasLabel)."
            }()

            let rejectionReasons = !f.rejectionDetails.isEmpty
                ? f.rejectionDetails
                : (sig?.rejectionReasons ?? (trade.filterReason.map { [$0] } ?? []))

            let diagnosis: String = buildDiagnosis(
                trade: trade,
                netR: netR,
                htfBias: f.htfBias ?? sig?.htfBias,
                regime: f.regime ?? sig?.regime,
                opposingCount: opposingNames.count,
                mfeR: f.mfeR,
                maeR: f.maeR,
                exitReason: f.exitReason,
                preNews: sig?.preNewsBadge,
                postNews: sig?.postNewsCatalystBadge,
                nearbyMacroCount: nearbyMacro.count
            )

            return TradeForensicsDetailRecord(
                id: trade.id,
                symbol: trade.symbol,
                marketClass: trade.assetClass.displayName,
                timeframe: trade.timeframe.displayLabel,
                htfTimeframe: sig?.htfTimeframe.displayLabel,
                section: trade.section.displayName,
                direction: trade.direction.rawValue.uppercased(),
                createdAtISO8601: isoString(from: Date(timeIntervalSince1970: trade.createdAt)),
                filledAtISO8601: trade.filledAt.map { isoString(from: Date(timeIntervalSince1970: $0)) },
                closedAtISO8601: trade.closedAt.map { isoString(from: Date(timeIntervalSince1970: $0)) },
                createdAtEpochSeconds: trade.createdAt,
                status: trade.status.rawValue,
                outcomeLabel: trade.status.badgeLabel,
                isWin: trade.status.isCountedWin,
                isLoss: trade.status.isCountedLoss,
                isResolved: trade.status.isCountedWin || trade.status.isCountedLoss,
                scorePercent: (trade.score * 10.0).rounded() / 10.0,
                plannedRR: (plannedRR * 100.0).rounded() / 100.0,
                netR: (netR * 100.0).rounded() / 100.0,
                entryPrice: trade.entryPrice,
                fillPrice: trade.fillPrice,
                fillSlippageR: trade.fillSlippageR,
                stopLoss: trade.stopLoss,
                target1: trade.target1,
                target2: trade.isTP2Enabled ? trade.target2 : nil,
                mfeR: f.mfeR,
                maeR: f.maeR,
                barsHeld: f.barsHeld,
                exitReason: f.exitReason,
                whyGiven: SecretRedactor.redact(whyGiven),
                confirmingStrategies: confirmingNames,
                opposingStrategies: opposingNames,
                pillarsAligned: pillars,
                rejectionReasons: rejectionReasons,
                conceptsTriggered: concepts.map(SecretRedactor.redact),
                htfBias: htfBiasLabel,
                regime: regimeLabel,
                killzone: killzoneLabel,
                dataProvider: providerLabel,
                proDirection: proDir,
                retailCrowdDirection: retailDir,
                psychologySummary: SecretRedactor.redact(psychSummary),
                behavioralBadges: badges,
                orderFlowStatus: trade.orderFlowStatus,
                orderFlowSummaryText: ofText,
                preNewsBadge: sig?.preNewsBadge,
                postNewsCatalystBadge: sig?.postNewsCatalystBadge,
                nearbyMacroEvents: Array(nearbyMacro),
                nearbyNewsHeadlines: Array(nearbyNews),
                winLossDiagnosis: SecretRedactor.redact(diagnosis)
            )
        }
    }

    /// Computes KPI summary for a set of trade forensic records.
    public static func summarize(
        records: [TradeForensicsDetailRecord],
        crashCount: Int,
        errorCount: Int
    ) -> ForensicsWindowSummary {
        let resolved = records.filter(\.isResolved)
        let wins = resolved.filter(\.isWin)
        let losses = resolved.filter(\.isLoss)
        let winRate = resolved.isEmpty ? 0.0 : (Double(wins.count) / Double(resolved.count)) * 100.0
        let ci = WilsonInterval.compute(wins: wins.count, total: resolved.count)
        let totalNetR = resolved.reduce(0.0) { $0 + $1.netR }
        let expectancyR = resolved.isEmpty ? 0.0 : totalNetR / Double(resolved.count)

        let grossWinR = wins.reduce(0.0) { $0 + max(0.0, $1.netR) }
        let grossLossR = losses.reduce(0.0) { $0 + abs(min(0.0, $1.netR)) }
        let pf: Double? = grossLossR > 1e-6 ? ((grossWinR / grossLossR) * 100.0).rounded() / 100.0 : nil

        return ForensicsWindowSummary(
            totalTrades: records.count,
            strongTrades: records.filter { $0.section == JournalSection.strongSignals.displayName }.count,
            trapTrades: records.filter { $0.section == JournalSection.trapAlerts.displayName }.count,
            filteredTrades: records.filter { $0.section == JournalSection.weakAndFiltered.displayName }.count,
            resolvedTrades: resolved.count,
            wins: wins.count,
            losses: losses.count,
            openTrades: records.filter { $0.status == JournalTradeStatus.live.rawValue }.count,
            pendingTrades: records.filter { $0.status == JournalTradeStatus.pending.rawValue }.count,
            expiredOrInvalidated: records.filter { $0.status == JournalTradeStatus.expired.rawValue }.count,
            winRatePercent: (winRate * 10.0).rounded() / 10.0,
            wilson95LowPercent: ci.map { ($0.lower * 1000.0).rounded() / 10.0 },
            wilson95HighPercent: ci.map { ($0.upper * 1000.0).rounded() / 10.0 },
            totalNetR: (totalNetR * 100.0).rounded() / 100.0,
            expectancyR: (expectancyR * 100.0).rounded() / 100.0,
            profitFactor: pf,
            crashCount: crashCount,
            errorCount: errorCount
        )
    }

    /// Exports Section 1 (`System Logs`: Crash + Error + Normal logs + Feed Health) as a scrubbed JSON file.
    @MainActor
    public static func exportSystemLogsJSONFile(
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> URL? {
        let allLogs = coordinator.diagnosticLog.entries
        let errors = allLogs.filter { $0.severity == .error || $0.severity == .warn }
        let normal = allLogs.filter { $0.severity == .info }
        let crashes = coordinator.crashLogStore.entries

        let bundle = SystemLogsExportBundle(
            schemaVersion: 2,
            exportedAtISO8601: isoString(from: Date()),
            appVersion: appVersion,
            appBuild: appBuild,
            summary: .init(
                totalCrashLogs: crashes.count,
                totalErrorLogs: allLogs.filter { $0.severity == .error }.count,
                totalWarningLogs: allLogs.filter { $0.severity == .warn }.count,
                totalNormalLogs: normal.count,
                timestampInvariantViolations: coordinator.journalCoordinator.timestampInvariantViolations
            ),
            crashLogs: crashes,
            errorLogs: errors,
            normalLogs: normal,
            feedHealth: coordinator.feedHealthResults.map {
                AntigravityDiagnosticBundle.FeedHealthSnapshot(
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
            }
        )

        return writeRedactedJSON(bundle, filename: "Confluence_System_Logs_\(Int(Date().timeIntervalSince1970)).json")
    }

    /// Exports Section 2 (`Trade Forensics`: complete 5d / 7d / 30d / all AI analysis bundle) as a scrubbed JSON file.
    @MainActor
    public static func exportTradeForensicsJSONFile(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> URL? {
        let now = Date().timeIntervalSince1970
        let trades = buildTradeRecords(window: window, coordinator: coordinator, now: now)
        let summary = summarize(
            records: trades,
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )
        let resolved = trades.filter(\.isResolved)

        let byStrategy = buildMultiKeyBreakdown(records: resolved) { $0.confirmingStrategies }
        let byRegime = buildSingleKeyBreakdown(records: resolved) { $0.regime }
        let bySymbol = buildSingleKeyBreakdown(records: resolved) { $0.symbol }
        let byKillzone = buildSingleKeyBreakdown(records: resolved) { $0.killzone }

        let windowedTraps = coordinator.trapLogs.filter {
            window.includes(epochSeconds: $0.triggeredAt.timeIntervalSince1970, now: now)
        }
        let windowedSuppressed = coordinator.journalCoordinator.suppressedSignals.filter {
            window.includes(epochSeconds: $0.timestamp.timeIntervalSince1970, now: now)
        }

        let effectiveHTF = AppSettingsStore.effectiveHTFTimeframe(
            for: coordinator.settings.payload.entryTimeframe,
            configured: coordinator.settings.payload.htfTimeframe
        )

        let bundle = AntigravityTradeForensicsBundle(
            schemaVersion: AntigravityTradeForensicsBundle.currentSchemaVersion,
            exportedAtISO8601: isoString(from: Date()),
            appVersion: appVersion,
            appBuild: appBuild,
            bundleId: "com.bilal.confluence",
            dateWindow: window.rawValue,
            activeStrategyProfileKey: coordinator.settings.activeStrategyProfile.profileKey,
            enabledStrategies: coordinator.settings.payload.enabledStrategies.map(\.displayName).sorted(),
            thresholds: .init(
                strongSignalMinScore: max(70.0, coordinator.settings.payload.minimumConfidencePercent),
                trapsAndFilteredMinScore: 50.0,
                minimumRiskReward: coordinator.settings.payload.minimumRiskReward,
                entryTimeframe: coordinator.settings.payload.entryTimeframe.displayLabel,
                htfTimeframe: effectiveHTF.displayLabel,
                orderFlowEnabled: coordinator.settings.payload.isOrderFlowEnabled
            ),
            summary: summary,
            byStrategy: byStrategy,
            byRegime: byRegime,
            bySymbol: bySymbol,
            byKillzone: byKillzone,
            trades: trades,
            trapLogs: windowedTraps,
            suppressedSignals: windowedSuppressed
        )

        return writeRedactedJSON(bundle, filename: "Confluence_Trade_Forensics_\(window.fileSlug)_\(Int(now)).json")
    }

    /// Builds a concise, paste-ready Markdown summary of the selected window for instant Antigravity chat review.
    @MainActor
    public static func buildAntigravityForensicsMarkdown(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> String {
        let now = Date().timeIntervalSince1970
        let trades = buildTradeRecords(window: window, coordinator: coordinator, now: now)
        let summary = summarize(
            records: trades,
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )
        let resolved = trades.filter(\.isResolved)
        let byStrategy = buildMultiKeyBreakdown(records: resolved) { $0.confirmingStrategies }

        var lines: [String] = [
            "# Confluence Trade Forensics Report (\(window.rawValue))",
            "- **Generated:** \(isoString(from: Date())) · v\(appVersion) (\(appBuild))",
            "- **Summary:** \(summary.totalTrades) trades (\(summary.wins)W / \(summary.losses)L · \(String(format: "%.1f%%", summary.winRatePercent)) WR · \(String(format: "%+.2fR", summary.totalNetR)) net · \(String(format: "%+.2fR", summary.expectancyR)) avg)",
            "- **System Health:** \(summary.crashCount) crashes · \(summary.errorCount) errors"
        ]

        if !byStrategy.isEmpty {
            lines.append("\n## Strategy Performance")
            for s in byStrategy {
                lines.append("- **\(s.label):** \(s.wins)W/\(s.losses)L (\(String(format: "%.0f%%", s.winRatePercent)), \(String(format: "%+.2fR", s.totalNetR)) net, \(String(format: "%+.2fR", s.expectancyR)) avg)")
            }
        }

        lines.append("\n## Detailed Trade Breakdown (\(trades.count))")
        if trades.isEmpty {
            lines.append("- No trades recorded in the \(window.rawValue) window.")
        } else {
            for t in trades.prefix(40) {
                let strats = t.confirmingStrategies.isEmpty ? "None" : t.confirmingStrategies.joined(separator: ", ")
                let newsInfo = t.postNewsCatalystBadge ?? t.preNewsBadge ?? (t.nearbyMacroEvents.first ?? "No macro conflict")
                lines.append("- **\(t.symbol) \(t.timeframe) \(t.direction)** [\(t.section) · \(t.outcomeLabel) · \(String(format: "%+.2fR", t.netR)) · Score \(Int(t.scorePercent.rounded()))/100]")
                lines.append("  - Why: \(t.whyGiven)")
                lines.append("  - Strategies: \(strats) | HTF: \(t.htfBias) | Regime: \(t.regime) | Killzone: \(t.killzone)")
                lines.append("  - News/Macro: \(newsInfo) | Psych: Pro \(t.proDirection) vs Retail \(t.retailCrowdDirection)")
                lines.append("  - Diagnosis: \(t.winLossDiagnosis)")
            }
        }

        return SecretRedactor.redact(lines.joined(separator: "\n"))
    }

    // MARK: - Private Helpers

    private static func buildDiagnosis(
        trade: TrackedJournalTrade,
        netR: Double,
        htfBias: TradeDirection?,
        regime: MarketRegime?,
        opposingCount: Int,
        mfeR: Double?,
        maeR: Double?,
        exitReason: String?,
        preNews: String?,
        postNews: String?,
        nearbyMacroCount: Int
    ) -> String {
        let htfAligned = (htfBias != nil && htfBias == trade.direction)
        let htfCounter = (htfBias != nil && htfBias != .neutral && htfBias != trade.direction)

        switch trade.status {
        case .winTP2:
            return "Full TP2 expansion (\(String(format: "%+.2fR", netR))). \(htfAligned ? "HTF trend aligned cleanly." : "Captured full move despite non-aligned HTF.")"
        case .winTP1, .winTrackingTP2:
            let runner = (trade.status == .winTrackingTP2) ? "Runner tracking TP2 with breakeven protection." : "Locked TP1 profit."
            return "TP1 target achieved (\(String(format: "%+.2fR", netR))). \(runner)"
        case .loss:
            var factors: [String] = []
            if htfCounter { factors.append("counter-trend against HTF bias") }
            if regime == .highVol || regime == .crisis { factors.append("elevated \(regime?.badgeLabel ?? "volatility") regime") }
            if opposingCount >= 2 { factors.append("\(opposingCount) opposing strategy votes") }
            if preNews != nil || postNews != nil || nearbyMacroCount > 0 { factors.append("nearby macro/news volatility") }
            if let mfe = mfeR, mfe >= 0.8 { factors.append("reversed after reaching \(String(format: "+%.2fR", mfe)) MFE") }
            if let mae = maeR, mae <= -0.95 && (mfeR ?? 0) < 0.25 { factors.append("immediate adverse sweep after fill") }
            let reason = factors.isEmpty ? (exitReason ?? "Stopped out at structural invalidation.") : "Likely drivers: \(factors.joined(separator: ", "))."
            return "Stopped out (\(String(format: "%+.2fR", netR))). \(reason)"
        case .live:
            return "Active live trade (\(String(format: "%+.2fR", netR)) floating)."
        case .pending:
            return "Awaiting entry zone pullback fill."
        case .expired:
            return exitReason ?? "Entry zone expired without fill or invalidated before entry."
        }
    }

    private static func buildSingleKeyBreakdown(
        records: [TradeForensicsDetailRecord],
        key: (TradeForensicsDetailRecord) -> String
    ) -> [ForensicsGroupBreakdown] {
        let grouped = Dictionary(grouping: records, by: key)
        return grouped.map { label, items in
            makeBreakdown(label: label, items: items)
        }.sorted { $0.totalNetR > $1.totalNetR }
    }

    private static func buildMultiKeyBreakdown(
        records: [TradeForensicsDetailRecord],
        keys: (TradeForensicsDetailRecord) -> [String]
    ) -> [ForensicsGroupBreakdown] {
        var bucket: [String: [TradeForensicsDetailRecord]] = [:]
        for rec in records {
            for k in Set(keys(rec)) where !k.isEmpty {
                bucket[k, default: []].append(rec)
            }
        }
        return bucket.map { label, items in
            makeBreakdown(label: label, items: items)
        }.sorted { $0.totalNetR > $1.totalNetR }
    }

    private static func makeBreakdown(label: String, items: [TradeForensicsDetailRecord]) -> ForensicsGroupBreakdown {
        let wins = items.filter(\.isWin).count
        let losses = items.filter(\.isLoss).count
        let wr = items.isEmpty ? 0.0 : (Double(wins) / Double(items.count)) * 100.0
        let totalR = items.reduce(0.0) { $0 + $1.netR }
        let expR = items.isEmpty ? 0.0 : totalR / Double(items.count)
        return ForensicsGroupBreakdown(
            label: label,
            total: items.count,
            wins: wins,
            losses: losses,
            winRatePercent: (wr * 10.0).rounded() / 10.0,
            totalNetR: (totalR * 100.0).rounded() / 100.0,
            expectancyR: (expR * 100.0).rounded() / 100.0
        )
    }

    private static func writeRedactedJSON<T: Encodable>(_ payload: T, filename: String) -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload),
              let raw = String(data: data, encoding: .utf8)
        else { return nil }
        let scrubbed = SecretRedactor.redact(raw)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(filename)
        do {
            try scrubbed.data(using: .utf8)?.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
