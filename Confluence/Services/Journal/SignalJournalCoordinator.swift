import Foundation
import Observation
import SignalEngine

public struct JournalLiveTickMetrics: Sendable, Equatable {
    public let price: Double
    public let pnlPercent: Double
    public let rMultiple: Double

    public init(price: Double, pnlPercent: Double, rMultiple: Double) {
        self.price = price
        self.pnlPercent = pnlPercent
        self.rMultiple = rMultiple
    }
}

/// Isolated per-entry live tick slot so ticks on one open journal trade NEVER invalidate sibling cards.
@MainActor
@Observable
public final class JournalLiveTickSlot {
    public let entryID: String
    public fileprivate(set) var metrics: JournalLiveTickMetrics?

    public init(entryID: String, metrics: JournalLiveTickMetrics? = nil) {
        self.entryID = entryID
        self.metrics = metrics
    }
}

/// 100% Automatic 3-Section Live Journal Coordinator (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`).
///
/// - **Auto-Capture & Strict Deduplication:** Uses `CanonicalSignalKey`, restricts Rule 2 blocking strictly to
///   pre-TP1 active exposure (`.pending` / `.live` — never letting `.winTrackingTP2` block fresh signals),
///   enforces dual-layer trap recency & dynamic trap score gates, resolves opposing direction conflicts,
///   and logs every suppressed signal into a 100-item ring buffer (zero silent drops).
/// - **Fail-Closed Causal Persistence & Quarantine Migration:** Validates timestamp invariants before every
///   store write and runs `journal_migration_v2_quarantine_lookahead` to quarantine historical lookahead rows.
/// - **Battery-Safe Live Tracking (Zero Duplicate WebSockets):** Consumes `MarketScannerCoordinator`'s existing
///   `LivePriceService` ticks, coalesced to `<= 2 Hz`, evaluated off `@MainActor`, updating isolated per-entry
///   `JournalLiveTickSlot` objects so only the affected leaf row redraws.
@MainActor
@Observable
public final class SignalJournalCoordinator {
    public static let maxClosedHistoryCount = 500
    public static let maxSuppressedHistoryCount = 100
    public static let quarantineMigrationDefaultsKey = "journal_migration_v2_quarantine_lookahead"
    private static let tickFlushIntervalNs: UInt64 = 500_000_000 // <= 2 Hz

    private let store: ConfluenceDataStore
    private let defaults: UserDefaults

    public private(set) var allEntries: [TrackedJournalTrade] = []
    public private(set) var entriesBySection: [JournalSection: [TrackedJournalTrade]] = [
        .strongSignals: [],
        .weakAndFiltered: [],
        .trapAlerts: []
    ]
    public private(set) var statusByCanonicalKey: [String: JournalTradeStatus] = [:]
    public private(set) var sectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public private(set) var suppressedSignals: [SuppressedSignalEvent] = []
    public private(set) var timestampInvariantViolations: Int = 0
    public private(set) var journalMutationVersion: Int = 0

    public var onStatsChanged: (() -> Void)?
    public var onDiagnosticWarning: ((String) -> Void)?

    @ObservationIgnored private var tickSlotsByEntryID: [String: JournalLiveTickSlot] = [:]
    @ObservationIgnored private var latestTicksCache: [String: JournalLiveTickMetrics] = [:]
    @ObservationIgnored private var lastPersistedPriceByEntryID: [String: Double] = [:]
    @ObservationIgnored private var pendingQuotesBySymbol: [String: LivePriceQuote] = [:]
    @ObservationIgnored private var tickCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var serialTail: Task<Void, Never>?
    @ObservationIgnored private var serialToken: UInt64 = 0

    /// Returns the isolated `@Observable` tick slot for `entryID`.
    /// Safe to read inside SwiftUI `View.body` (backed by `@ObservationIgnored` storage).
    public func liveTickSlot(for entryID: String) -> JournalLiveTickSlot {
        if let existing = tickSlotsByEntryID[entryID] {
            return existing
        }
        let slot = JournalLiveTickSlot(entryID: entryID, metrics: latestTicksCache[entryID])
        tickSlotsByEntryID[entryID] = slot
        return slot
    }

    public var liveTicksByEntryID: [String: JournalLiveTickMetrics] {
        latestTicksCache
    }

    public init(
        store: ConfluenceDataStore,
        defaults: UserDefaults = .standard,
        runInitialLoad: Bool = true
    ) {
        self.store = store
        self.defaults = defaults
        if runInitialLoad {
            runLookaheadQuarantineMigrationIfNeeded()
            loadFromStore()
        }
    }

    public var openTrackedSymbols: [String] {
        Array(Set(allEntries.filter { !$0.isLookaheadQuarantined && $0.status.isOpen }.map(\.symbol))).sorted()
    }

    public func entries(for section: JournalSection) -> [TrackedJournalTrade] {
        entriesBySection[section] ?? []
    }

    public func stat(for section: JournalSection) -> JournalSectionStat {
        sectionStats.first { $0.section == section } ?? JournalSectionStat(
            section: section,
            title: section.displayName,
            wins: 0,
            losses: 0,
            liveCount: 0,
            pendingCount: 0,
            expiredCount: 0,
            totalResolved: 0,
            winRate: 0,
            winRateCI: nil,
            averageR: 0
        )
    }

    /// Idempotent one-time load migration (`journal_migration_v2_quarantine_lookahead`) that quarantines
    /// any existing `.trapAlerts` row with timestamp inversions or `createdAt - signalBarTimestamp > 2 * tf.seconds`.
    @discardableResult
    public func runLookaheadQuarantineMigrationIfNeeded(force: Bool = false) -> Int {
        let count = store.runLookaheadQuarantineMigrationIfNeeded(force: force, defaults: defaults)
        if count > 0 {
            onDiagnosticWarning?("Lookahead quarantine migration flagged \(count) historical journal row(s).")
        }
        return count
    }

    public func loadFromStore() {
        let loaded = store.loadTrackedJournalEntries()
        applyEntries(loaded)
    }

    /// Hydrates journal state from a background `@ModelActor` snapshot without a duplicate SQLite read.
    public func applyLoadedEntries(_ entries: [TrackedJournalTrade]) {
        applyEntries(entries)
    }

    /// Enforces **at most 1 net directional bias per `(symbol, timeframe)`**:
    /// - If opposing `.long` and `.short` candidates exist for the same `(symbol, timeframe)` and their
    ///   confidence score spread is `< 15`, BOTH are demoted to `.weakSignal` (chop) and logged.
    /// - Otherwise, the weaker opposing side is suppressed and logged into `suppressedSignals`.
    public func resolveDirectionConflicts(_ signals: [TradeSignal]) -> [TradeSignal] {
        var grouped: [String: [TradeSignal]] = [:]
        for sig in signals {
            let key = "\(sig.symbol)|\(sig.timeframe.rawValue)"
            grouped[key, default: []].append(sig)
        }

        var resolved: [TradeSignal] = []
        for (_, group) in grouped {
            let longs = group.filter { $0.direction == .long && $0.category != .weakSignal }
            let shorts = group.filter { $0.direction == .short && $0.category != .weakSignal }
            let others = group.filter { $0.direction == .neutral || $0.category == .weakSignal }
            resolved.append(contentsOf: others)

            guard let bestLong = longs.max(by: { $0.confidencePercent < $1.confidencePercent }),
                  let bestShort = shorts.max(by: { $0.confidencePercent < $1.confidencePercent })
            else {
                resolved.append(contentsOf: longs)
                resolved.append(contentsOf: shorts)
                continue
            }

            let spread = abs(bestLong.confidencePercent - bestShort.confidencePercent)
            if spread < 15.0 {
                let chopReason = "Direction conflict chop (long \(Int(bestLong.confidencePercent.rounded())) vs short \(Int(bestShort.confidencePercent.rounded())), spread < 15)"
                for s in longs + shorts {
                    recordSuppressed(
                        symbol: s.symbol,
                        timeframe: s.timeframe,
                        direction: s.direction,
                        section: CanonicalSignalKey.section(for: s.category),
                        reason: chopReason
                    )
                    resolved.append(Self.demoteSignalToWeak(s, reason: chopReason))
                }
            } else if bestLong.confidencePercent >= bestShort.confidencePercent {
                resolved.append(contentsOf: longs)
                let reason = "Suppressed opposing SHORT (\(Int(bestShort.confidencePercent.rounded()))) vs stronger LONG (\(Int(bestLong.confidencePercent.rounded())))"
                for s in shorts {
                    recordSuppressed(
                        symbol: s.symbol,
                        timeframe: s.timeframe,
                        direction: s.direction,
                        section: CanonicalSignalKey.section(for: s.category),
                        reason: reason
                    )
                }
            } else {
                resolved.append(contentsOf: shorts)
                let reason = "Suppressed opposing LONG (\(Int(bestLong.confidencePercent.rounded()))) vs stronger SHORT (\(Int(bestShort.confidencePercent.rounded())))"
                for s in longs {
                    recordSuppressed(
                        symbol: s.symbol,
                        timeframe: s.timeframe,
                        direction: s.direction,
                        section: CanonicalSignalKey.section(for: s.category),
                        reason: reason
                    )
                }
            }
        }
        return resolved
    }

    /// Freezes capture-time macro events (`±3h`, exposed currencies) and relevant breaking news (`±6h`)
    /// onto `trade.forensics` so historical forensics reports remain accurate days/weeks later.
    public nonisolated static func freezeMacroAndNewsContext(
        for trade: TrackedJournalTrade,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem]
    ) -> TrackedJournalTrade {
        guard !calendarEvents.isEmpty || !breakingNews.isEmpty else { return trade }
        let assetDesc = WatchlistDefaults.descriptor(for: trade.symbol)
        let exposedCurrencies = assetDesc?.exposedMacroCurrencies ?? ["USD"]

        var updated = trade
        var payload = trade.resolvedForensicsPayload()

        if !calendarEvents.isEmpty {
            let matchedMacro = calendarEvents
                .filter { ev in
                    exposedCurrencies.contains(ev.currency)
                    && abs(ev.scheduledEpochSeconds - trade.createdAt) <= 3.0 * 3_600.0
                }
                .sorted { lhs, rhs in
                    let lDist = abs(lhs.scheduledEpochSeconds - trade.createdAt)
                    let rDist = abs(rhs.scheduledEpochSeconds - trade.createdAt)
                    if abs(lDist - rDist) > 1e-6 { return lDist < rDist }
                    return lhs.semanticKey < rhs.semanticKey
                }
                .prefix(4)
                .map { ev -> String in
                    let act = ev.actual.map { String(format: "%.2f", $0) } ?? "pending"
                    let fc = ev.forecast.map { String(format: "%.2f", $0) } ?? "n/a"
                    return "\(ev.currency) \(ev.name) (\(ev.importance.rawValue), actual: \(act), forecast: \(fc))"
                }
            payload.nearbyMacroEvents = Array(matchedMacro)
        }

        if !breakingNews.isEmpty {
            let matchedNews = breakingNews
                .filter { item in
                    abs(item.publishedEpochSeconds - trade.createdAt) <= 6.0 * 3_600.0
                    && (item.affectedAssets.contains(trade.symbol)
                        || item.affectedAssets.contains(where: { exposedCurrencies.contains($0) })
                        || item.affectedAssets.isEmpty)
                }
                .sorted { lhs, rhs in
                    let lDist = abs(lhs.publishedEpochSeconds - trade.createdAt)
                    let rDist = abs(rhs.publishedEpochSeconds - trade.createdAt)
                    if abs(lDist - rDist) > 1e-6 { return lDist < rDist }
                    return lhs.title < rhs.title
                }
                .prefix(3)
                .map { "[\($0.sentiment.rawValue)] \($0.title) (\($0.source))" }
            payload.nearbyNewsHeadlines = Array(matchedNews)
        }

        updated.forensics = payload
        return updated
    }

    /// Automatically captures newly scanned signals and actionable traps into the 3 Journal sections
    /// with canonical deduplication, dual-layer trap recency gating, dynamic trap scoring gates,
    /// direction-conflict resolution, capture-time macro/news freezing, and fail-closed timestamp validation.
    @discardableResult
    public func captureFromScan(
        signals: [TradeSignal],
        traps: [BehavioralTrap],
        candlesBySymbol: [String: [Candle]],
        livePrices: [String: Double],
        timeframe: Timeframe,
        activeProfileKey: String = "",
        regimeBySymbol: [String: MarketRegime] = [:],
        providerBySymbol: [String: String] = [:],
        calendarEvents: [EconomicEvent] = [],
        breakingNews: [BreakingNewsItem] = [],
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> Int {
        var working = allEntries.filter { !$0.isLookaheadQuarantined }
        var inserted: [TrackedJournalTrade] = []

        func duplicateReason(for candidate: TrackedJournalTrade) -> String? {
            let candKey = candidate.effectiveCanonicalKey
            for existing in working {
                if existing.id == candidate.id || existing.effectiveCanonicalKey == candKey {
                    return "Duplicate canonical key \(candKey)"
                }
                if existing.symbol == candidate.symbol &&
                   existing.timeframe == candidate.timeframe &&
                   existing.section == candidate.section {
                    // Rule 1: Same-bar dedup. For `.weakAndFiltered`, require matching direction so BOTH
                    // opposing chop sides demoted by `resolveDirectionConflicts` are preserved cleanly.
                    let sameBar = abs(existing.signalBarTimestamp - candidate.signalBarTimestamp) < 1.0
                    if sameBar && (candidate.section != .weakAndFiltered || existing.direction == candidate.direction) {
                        return "Duplicate signal bar timestamp (\(Int(candidate.signalBarTimestamp)))"
                    }
                    // Rule 2: Restrict blocking strictly to pre-TP1 active exposure (.pending or .live).
                    // A locked `.winTrackingTP2` runner NEVER blocks a fresh STRONG_SIGNAL on a newer bar!
                    let isPreTP1Active = (existing.status == .pending || existing.status == .live)
                    if isPreTP1Active && existing.direction == candidate.direction {
                        return "Active pre-TP1 exposure (\(existing.status.rawValue)) already open for \(candidate.symbol) \(candidate.direction.rawValue)"
                    }
                }
            }
            return nil
        }

        // Resolve opposing directional bias conflicts per (symbol, timeframe)
        let conflictResolvedSignals = resolveDirectionConflicts(signals)
        var step1HandledTrapBarKeys: Set<String> = []

        // 1. Route scanned TradeSignals -> Strong Signals / Weak & Filtered / Trap Alerts
        for signal in conflictResolvedSignals {
            let section: JournalSection
            let reason: String?
            switch signal.category {
            case .strongSignal:
                section = .strongSignals
                reason = nil
            case .weakSignal:
                section = .weakAndFiltered
                reason = Self.conciseFilterReason(for: signal)
            case .trapAlert:
                section = .trapAlerts
                reason = signal.trapDirection?.rawValue ?? signal.rejectionReasons.first
            }

            let step1SignalBarTs: TimeInterval = signal.recentCandles.last?.openTimeEpochSeconds
                ?? max(0, signal.barCloseEpochSeconds - signal.timeframe.seconds)
            let isAlignedTrapSignal = signal.trapDirection.map { $0.institutionalDirection == signal.direction } ?? false
            let isChopDemoted = signal.rejectionReasons.contains { $0.localizedCaseInsensitiveContains("Direction conflict chop") }
                || (reason?.localizedCaseInsensitiveContains("Direction conflict chop") == true)
            if section == .weakAndFiltered {
                if isChopDemoted {
                    step1HandledTrapBarKeys.insert("\(signal.symbol)|\(signal.timeframe.rawValue)|\(Int(step1SignalBarTs))|\(TradeDirection.long.rawValue)")
                    step1HandledTrapBarKeys.insert("\(signal.symbol)|\(signal.timeframe.rawValue)|\(Int(step1SignalBarTs))|\(TradeDirection.short.rawValue)")
                } else if isAlignedTrapSignal {
                    step1HandledTrapBarKeys.insert("\(signal.symbol)|\(signal.timeframe.rawValue)|\(Int(step1SignalBarTs))|\(signal.direction.rawValue)")
                }
            }

            // Dual-layer recency gate for trapAlert TradeSignals too
            if section == .trapAlerts {
                if let latestClosed = candlesBySymbol[signal.symbol]?.last(where: \.isClosed),
                   (latestClosed.openTimeEpochSeconds - step1SignalBarTs) > signal.timeframe.seconds {
                    recordSuppressed(
                        symbol: signal.symbol,
                        timeframe: signal.timeframe,
                        direction: signal.direction,
                        section: .trapAlerts,
                        reason: "Rejected stale trap signal (bar lag > 1 bar)"
                    )
                    continue
                }
                if (now - step1SignalBarTs) > (2.0 * signal.timeframe.seconds) {
                    recordSuppressed(
                        symbol: signal.symbol,
                        timeframe: signal.timeframe,
                        direction: signal.direction,
                        section: .trapAlerts,
                        reason: "Rejected stale trap signal (age > 2x timeframe)"
                    )
                    continue
                }
            }

            // Strictly closed-candle authoritative creation price (never unclosed live WebSocket ticks).
            let closedPrice = candlesBySymbol[signal.symbol]?.last(where: \.isClosed)?.close
                ?? candlesBySymbol[signal.symbol]?.last?.close
                ?? signal.recentCandles.last(where: \.isClosed)?.close
                ?? signal.recentCandles.last?.close
                ?? signal.levels?.entryMid
                ?? 0

            guard let rawCandidate = SignalJournalEngine.createEntry(
                from: signal,
                section: section,
                currentPrice: closedPrice,
                now: now,
                filterReason: reason
            ) else {
                if signal.direction == .long || signal.direction == .short {
                    recordSuppressed(
                        symbol: signal.symbol,
                        timeframe: signal.timeframe,
                        direction: signal.direction,
                        section: section,
                        reason: "Rejected at creation (pre-entry invalidated or invalid levels)"
                    )
                }
                continue
            }

            var candidate = Self.freezeMacroAndNewsContext(
                for: rawCandidate,
                calendarEvents: calendarEvents,
                breakingNews: breakingNews
            )

            // Preserve canonical trapKey strictly on Step-1 directionally-aligned weak/chop-demoted
            // trap signals (never when `trapDirection` is an opposing-direction veto on a weak signal)
            // so Step 2 never resurrects them into `.trapAlerts` while leaving opposing traps untouched.
            if candidate.trapKey == nil,
               section == .weakAndFiltered,
               let td = signal.trapDirection,
               td.institutionalDirection == signal.direction {
                let triggerEpoch: TimeInterval = signal.overlays.traps
                    .last(where: { $0.direction == td && $0.isActionable })?.triggerEpochSeconds
                    ?? signal.barCloseEpochSeconds
                let derivedTrapKey = "\(signal.symbol)|\(signal.timeframe.rawValue)|\(td.rawValue)|\(Int(triggerEpoch))"
                candidate.trapKey = derivedTrapKey
                var payload = candidate.resolvedForensicsPayload()
                payload.trapKey = derivedTrapKey
                candidate.forensics = payload
            }

            if section == .weakAndFiltered {
                if isChopDemoted {
                    step1HandledTrapBarKeys.insert("\(candidate.symbol)|\(candidate.timeframe.rawValue)|\(Int(candidate.signalBarTimestamp))|\(TradeDirection.long.rawValue)")
                    step1HandledTrapBarKeys.insert("\(candidate.symbol)|\(candidate.timeframe.rawValue)|\(Int(candidate.signalBarTimestamp))|\(TradeDirection.short.rawValue)")
                } else if isAlignedTrapSignal {
                    step1HandledTrapBarKeys.insert("\(candidate.symbol)|\(candidate.timeframe.rawValue)|\(Int(candidate.signalBarTimestamp))|\(candidate.direction.rawValue)")
                }
            }

            if let dupReason = duplicateReason(for: candidate) {
                recordSuppressed(
                    symbol: candidate.symbol,
                    timeframe: candidate.timeframe,
                    direction: candidate.direction,
                    section: candidate.section,
                    reason: dupReason
                )
                continue
            }

            working.insert(candidate, at: 0)
            inserted.append(candidate)
        }

        // 2. Route actionable BehavioralTraps with dual-layer recency gate & dynamic trap scoring gate
        let signalBySymbol = Dictionary(
            conflictResolvedSignals.map { ($0.symbol, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        for trap in traps where trap.isActionable {
            guard let asset = WatchlistDefaults.descriptor(for: trap.symbol) else { continue }
            let candles = candlesBySymbol[trap.symbol] ?? []
            let dir = trap.direction.institutionalDirection

            let signalBarTs: TimeInterval = {
                if let matched = candles.first(where: { abs($0.closeTimeEpochSeconds - trap.triggerEpochSeconds) < 1.0 }) {
                    return matched.openTimeEpochSeconds
                }
                if trap.triggerBarIndex >= 0 && trap.triggerBarIndex < candles.count {
                    let candidate = candles[trap.triggerBarIndex]
                    if abs(candidate.closeTimeEpochSeconds - trap.triggerEpochSeconds) <= timeframe.seconds {
                        return candidate.openTimeEpochSeconds
                    }
                }
                return max(0, trap.triggerEpochSeconds - timeframe.seconds)
            }()

            // Dual-layer recency gate in captureFromScan (in addition to SignalJournalEngine.createTrapEntry)
            if let latestClosed = candles.last(where: \.isClosed) ?? candles.last,
               (latestClosed.openTimeEpochSeconds - signalBarTs) > timeframe.seconds {
                recordSuppressed(
                    symbol: trap.symbol,
                    timeframe: timeframe,
                    direction: dir,
                    section: .trapAlerts,
                    reason: "Rejected lookahead trap (latestClosed - signalBarTs > \(Int(timeframe.seconds))s)"
                )
                continue
            }
            if (now - signalBarTs) > (2.0 * timeframe.seconds) {
                recordSuppressed(
                    symbol: trap.symbol,
                    timeframe: timeframe,
                    direction: dir,
                    section: .trapAlerts,
                    reason: "Rejected stale trap (now - signalBarTs > 2x \(timeframe.rawValue))"
                )
                continue
            }

            // Prevent double-logging or resurrecting a trap already handled in Step 1
            // (.trapAlerts, directionally-aligned weak-filtered trap with trapKey, or any chop-demoted bar).
            let candidateTrapKey = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
            let step1Key = "\(trap.symbol)|\(timeframe.rawValue)|\(Int(signalBarTs))|\(dir.rawValue)"
            let alreadyCapturedSameBar = step1HandledTrapBarKeys.contains(step1Key) || working.contains { existing in
                guard existing.symbol == trap.symbol,
                      existing.timeframe == timeframe
                else { return false }
                let existingTrapKey = existing.trapKey ?? existing.forensics?.trapKey
                if let existingTrapKey,
                   existingTrapKey == candidateTrapKey,
                   (existing.section == .trapAlerts || existing.direction == dir) {
                    return true
                }
                let sameBar = abs(existing.signalBarTimestamp - signalBarTs) < 1.0
                guard sameBar else { return false }
                if existing.section == .trapAlerts {
                    return true
                }
                if existing.section == .weakAndFiltered {
                    let isPersistedChopDemotion =
                        (existing.filterReason?.localizedCaseInsensitiveContains("Direction conflict chop") == true)
                        || (existing.forensics?.rejectionDetails.contains(where: {
                            $0.localizedCaseInsensitiveContains("Direction conflict chop")
                        }) == true)
                        || (existing.forensics?.suppressedReasons.contains(where: {
                            $0.localizedCaseInsensitiveContains("Direction conflict chop")
                        }) == true)
                    if isPersistedChopDemotion {
                        return true
                    }
                    if existing.direction == dir && existingTrapKey != nil {
                        return true
                    }
                }
                return false
            }
            if alreadyCapturedSameBar {
                recordSuppressed(
                    symbol: trap.symbol,
                    timeframe: timeframe,
                    direction: dir,
                    section: .trapAlerts,
                    reason: "Duplicate trap already captured on signal bar (\(Int(signalBarTs)))"
                )
                continue
            }

            let matchingSig = signalBySymbol[trap.symbol]
            let alignedSig = (matchingSig?.direction == dir) ? matchingSig : nil
            let regime = regimeBySymbol[trap.symbol] ?? matchingSig?.regime ?? .meanReverting
            // Never borrow confidence score from an opposite-direction signal
            let trapScore = trap.computedScore ?? alignedSig?.confidencePercent ?? 45.0
            let alignedPillars = trap.alignedPillarCount ?? 1

            // Dynamic Trap Capture Gate: require score >= 55, alignedPillarCount >= 2, regime != .crisis,
            // disallow standalone Osler Round-Number Sweep (< 2 pillars), and never allow an opposing
            // Trap Alert to coexist with a Step-1 Strong Signal on the exact same bar.
            var trapFailReasons: [String] = []
            let hasOpposingStrongOnBar = working.contains { existing in
                existing.symbol == trap.symbol &&
                existing.timeframe == timeframe &&
                existing.section == .strongSignals &&
                existing.direction == dir.opposite &&
                abs(existing.signalBarTimestamp - signalBarTs) < 1.0
            }
            if hasOpposingStrongOnBar {
                let conflictReason = "Conflicting trap (\(dir.rawValue.uppercased())) against active Strong Signal (\(dir.opposite.rawValue.uppercased())) on same bar"
                trapFailReasons.append(conflictReason)
                recordSuppressed(
                    symbol: trap.symbol,
                    timeframe: timeframe,
                    direction: dir,
                    section: .trapAlerts,
                    reason: conflictReason
                )
            }
            if regime == .crisis {
                trapFailReasons.append("Crisis regime veto")
            }
            if trap.triggerKind == .oslerRoundNumberSweep && alignedPillars < 2 {
                trapFailReasons.append("Standalone Osler Round-Number Sweep (<2 pillars)")
            } else if alignedPillars < 2 {
                trapFailReasons.append("Trap lacks multi-pillar confirmation (\(alignedPillars) pillar)")
            }
            if trapScore < 55.0 {
                trapFailReasons.append("Trap score \(Int(trapScore.rounded())) below 55 floor")
            }

            let targetSection: JournalSection = trapFailReasons.isEmpty ? .trapAlerts : .weakAndFiltered
            let trapFilterReason: String? = trapFailReasons.isEmpty
                ? "\(trap.direction.rawValue) · \(trap.triggerKind.rawValue)"
                : "Filtered Trap: \(trapFailReasons.joined(separator: "; "))"

            let atrSeries = TrendMomentumDetector.computeATR(candles: candles, period: 14)
            let atr = atrSeries.last ?? (candles.last?.rangeSize ?? (trap.level * 0.003))
            // Strictly closed-candle authoritative creation price (never unclosed live WebSocket ticks).
            let closedPrice = candles.last(where: \.isClosed)?.close
                ?? candles.last?.close
                ?? trap.level

            guard let rawCandidate = SignalJournalEngine.createTrapEntry(
                from: trap,
                asset: asset,
                timeframe: timeframe,
                candles: candles,
                atr: atr,
                currentPrice: closedPrice,
                now: now,
                score: trapScore,
                section: targetSection,
                filterReason: trapFilterReason,
                activeStrategyProfileKey: activeProfileKey,
                orderFlowStatus: matchingSig?.orderFlowStatus ?? "off",
                orderFlowSummary: matchingSig?.orderFlowSummary,
                dataProvider: providerBySymbol[trap.symbol] ?? matchingSig?.dataProvider,
                regime: regime,
                killzone: matchingSig?.killzone,
                htfBias: matchingSig?.htfBias
            ) else {
                recordSuppressed(
                    symbol: trap.symbol,
                    timeframe: timeframe,
                    direction: dir,
                    section: targetSection,
                    reason: "Trap rejected at creation (pre-entry invalidated or recency gate)"
                )
                continue
            }

            let candidate = Self.freezeMacroAndNewsContext(
                for: rawCandidate,
                calendarEvents: calendarEvents,
                breakingNews: breakingNews
            )

            if let dupReason = duplicateReason(for: candidate) {
                recordSuppressed(
                    symbol: candidate.symbol,
                    timeframe: candidate.timeframe,
                    direction: candidate.direction,
                    section: candidate.section,
                    reason: dupReason
                )
                continue
            }

            working.insert(candidate, at: 0)
            inserted.append(candidate)
        }

        guard !inserted.isEmpty else { return 0 }

        let result = store.upsertTrackedJournalEntriesDetailed(inserted)
        recordTimestampViolations(result.violations)
        store.pruneClosedJournalEntries(keepingNewest: Self.maxClosedHistoryCount)
        loadFromStore()

        // Reserve livePrices strictly for display-only JournalLiveTickSlot updates on newly captured open entries.
        let insertedIDs = result.didSave ? result.acceptedIDs : Set<String>()
        for entry in allEntries where insertedIDs.contains(entry.id) && !entry.isLookaheadQuarantined && entry.status.isOpen {
            if let liveP = livePrices[entry.symbol], liveP.isFinite, liveP > 0 {
                let metrics = Self.computeDisplayLiveMetrics(for: entry, livePrice: liveP)
                updateTickSlot(entryID: entry.id, metrics: metrics)
            }
        }

        onStatsChanged?()
        return result.didSave ? result.acceptedIDs.count : 0
    }

    /// Buffers an incoming live quote from `LivePriceService` and evaluates open trades off `@MainActor`
    /// coalesced to `<= 2 Hz`.
    public func enqueueLiveQuote(_ quote: LivePriceQuote) {
        guard quote.price.isFinite, quote.price > 0 else { return }
        guard allEntries.contains(where: { !$0.isLookaheadQuarantined && $0.symbol == quote.symbol && $0.status.isOpen }) else { return }

        pendingQuotesBySymbol[quote.symbol] = quote
        guard tickCoalesceTask == nil else { return }

        tickCoalesceTask = Task { [weak self] in
            defer {
                if let self {
                    self.tickCoalesceTask = nil
                    let openSyms = Set(self.openTrackedSymbols)
                    self.pendingQuotesBySymbol = self.pendingQuotesBySymbol.filter { openSyms.contains($0.key) }
                    if let nextQuote = self.pendingQuotesBySymbol.values.first {
                        self.enqueueLiveQuote(nextQuote)
                    }
                }
            }
            try? await Task.sleep(nanoseconds: Self.tickFlushIntervalNs)
            guard let self, !Task.isCancelled else { return }
            await self.flushPendingLiveTicks()
        }
    }

    private func runSerialized(_ operation: @escaping @MainActor () async -> Void) async {
        serialToken &+= 1
        let token = serialToken
        let previous = serialTail
        let task = Task { @MainActor [weak self] in
            _ = await previous?.value
            await operation()
            if let self, self.serialToken == token {
                self.serialTail = nil
            }
        }
        serialTail = task
        await task.value
    }

    private nonisolated static func lifecycleRank(_ status: JournalTradeStatus) -> Int {
        switch status {
        case .pending: return 0
        case .live: return 1
        case .winTrackingTP2: return 2
        case .winTP1, .winTP2, .loss, .expired: return 3
        }
    }

    /// Monotonic non-regressing merge guard: never overwrite an already-closed entry, never regress lifecycle stage,
    /// never regress `lastEvaluatedAt` within the same lifecycle rank, never drop `filledAt`,
    /// never regress `isWinLocked == true` to `false`, and never strip `touchedByLiveTick`.
    internal nonisolated static func canApplyUpdate(current: TrackedJournalTrade, candidate: TrackedJournalTrade) -> Bool {
        if current.isLookaheadQuarantined { return false }
        if !current.status.isOpen { return false }
        if current.isWinLocked && !candidate.isWinLocked { return false }
        if current.isWinLocked && (candidate.status == .loss || candidate.status == .expired) { return false }
        let curRank = lifecycleRank(current.status)
        let candRank = lifecycleRank(candidate.status)
        if candRank < curRank { return false }
        if candRank == curRank && candidate.lastEvaluatedAt + 1e-6 < current.lastEvaluatedAt { return false }
        if current.filledAt != nil && candidate.filledAt == nil { return false }
        if current.forensics?.touchedByLiveTick == true && candidate.forensics?.touchedByLiveTick != true { return false }
        return true
    }

    /// Merges candidate reconciliation updates monotonically with `current` so `mfeR`, `maeR`, `barsHeld`,
    /// `lastEvaluatedAt`, sticky `touchedByLiveTick`, and frozen capture-time macro/news context never regress.
    internal nonisolated static func monotonicMerge(
        current: TrackedJournalTrade,
        candidate: TrackedJournalTrade
    ) -> TrackedJournalTrade {
        var merged = candidate
        merged.lastEvaluatedAt = max(current.lastEvaluatedAt, candidate.lastEvaluatedAt)

        let curF = current.resolvedForensicsPayload()
        var candF = candidate.resolvedForensicsPayload()

        if let curMFE = curF.mfeR, curMFE.isFinite {
            if let candMFE = candF.mfeR, candMFE.isFinite {
                candF.mfeR = max(curMFE, candMFE)
            } else {
                candF.mfeR = curMFE
            }
        }
        if let curMAE = curF.maeR, curMAE.isFinite {
            if let candMAE = candF.maeR, candMAE.isFinite {
                candF.maeR = min(curMAE, candMAE)
            } else {
                candF.maeR = curMAE
            }
        }
        candF.barsHeld = max(curF.barsHeld, candF.barsHeld)
        candF.touchedByLiveTick = (curF.touchedByLiveTick == true || candF.touchedByLiveTick == true) ? true : nil
        if candF.nearbyMacroEvents == nil {
            candF.nearbyMacroEvents = curF.nearbyMacroEvents
        }
        if candF.nearbyNewsHeadlines == nil {
            candF.nearbyNewsHeadlines = curF.nearbyNewsHeadlines
        }

        merged.forensics = candF
        return merged
    }

    /// Pure display-only live mark-to-market calculation for `JournalLiveTickSlot`.
    /// Never mutates authoritative `TrackedJournalTrade` status, fill state, or calibration outcomes.
    internal nonisolated static func computeDisplayLiveMetrics(
        for entry: TrackedJournalTrade,
        livePrice: Double
    ) -> JournalLiveTickMetrics {
        guard livePrice.isFinite, livePrice > 0 else {
            return JournalLiveTickMetrics(
                price: entry.currentPrice,
                pnlPercent: entry.livePnLPercent,
                rMultiple: entry.liveRMultiple
            )
        }
        guard entry.status != .pending else {
            return JournalLiveTickMetrics(price: livePrice, pnlPercent: 0.0, rMultiple: 0.0)
        }
        let anchor = entry.anchorEntryPrice
        guard anchor.isFinite, anchor > 0 else {
            return JournalLiveTickMetrics(price: livePrice, pnlPercent: 0.0, rMultiple: 0.0)
        }
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: entry.entryPrice, stopLoss: entry.stopLoss)
        let rValue: Double
        if entry.status == .winTrackingTP2 && entry.hasDistinctTP2 {
            rValue = EntryFillPolicy.blendedTrackingTP2LiveR(
                tp1: entry.target1,
                markPrice: livePrice,
                fillAnchor: anchor,
                entryPrice: entry.entryPrice,
                stopLoss: entry.stopLoss,
                direction: entry.direction,
                roundTripCostBps: entry.assetClass.defaultRoundTripCostBps
            )
        } else {
            rValue = EntryFillPolicy.grossR(
                markPrice: livePrice,
                fillAnchor: anchor,
                entryPrice: entry.entryPrice,
                stopLoss: entry.stopLoss,
                direction: entry.direction
            )
        }
        let safeR = rValue.isFinite ? rValue : 0.0
        let rawPct = safeR * plannedRiskPct
        let safePct = rawPct.isFinite ? rawPct : 0.0
        return JournalLiveTickMetrics(price: livePrice, pnlPercent: safePct, rMultiple: safeR)
    }

    /// Flushes coalesced live quotes strictly into display-only `JournalLiveTickSlot` metrics.
    /// Authoritative fill/TP/SL/expiry transitions are owned exclusively by closed-candle `reconcileClosedCandles`
    /// so unclosed live ticks can NEVER contaminate calibration outcomes or strip `touchedByLiveTick`.
    internal func flushPendingLiveTicks() async {
        await runSerialized { [weak self] in
            guard let self else { return }
            let quotes = self.pendingQuotesBySymbol
            self.pendingQuotesBySymbol.removeAll(keepingCapacity: true)
            guard !quotes.isEmpty else { return }

            let openToEval: [TrackedJournalTrade] = self.allEntries.filter { entry in
                !entry.isLookaheadQuarantined && entry.status.isOpen && quotes[entry.symbol] != nil
            }
            guard !openToEval.isEmpty else { return }

            let metricsBatch: [(entryID: String, metrics: JournalLiveTickMetrics)] = await Task.detached(priority: .utility) {
                var results: [(String, JournalLiveTickMetrics)] = []
                results.reserveCapacity(openToEval.count)
                for entry in openToEval {
                    guard let quote = quotes[entry.symbol] else { continue }
                    let metrics = SignalJournalCoordinator.computeDisplayLiveMetrics(for: entry, livePrice: quote.price)
                    results.append((entry.id, metrics))
                }
                return results
            }.value

            let openIDs = Set(self.allEntries.filter { !$0.isLookaheadQuarantined && $0.status.isOpen }.map(\.id))
            for (entryID, metrics) in metricsBatch where openIDs.contains(entryID) {
                self.updateTickSlot(entryID: entryID, metrics: metrics)
            }
        }
    }

    /// Reconciles open non-quarantined entries strictly matching `candlesTimeframe` against authoritative
    /// closed candles (`livePrice: nil` so unclosed/fallback prices never stamp `"live_tick_*"` outcomes),
    /// then refreshes display-only `JournalLiveTickSlot` metrics from genuinely fresh `livePrices`.
    public func reconcileClosedCandles(
        candlesBySymbol: [String: [Candle]],
        candlesTimeframe: Timeframe,
        livePrices: [String: Double],
        now: TimeInterval = Date().timeIntervalSince1970
    ) async {
        await runSerialized { [weak self] in
            guard let self else { return }
            let openEntries = self.allEntries.filter {
                !$0.isLookaheadQuarantined && $0.status.isOpen && $0.timeframe == candlesTimeframe
            }
            guard !openEntries.isEmpty else { return }

            let reconciled: [TrackedJournalTrade] = await Task.detached(priority: .utility) {
                var changed: [TrackedJournalTrade] = []
                for entry in openEntries {
                    let bars = candlesBySymbol[entry.symbol] ?? []
                    let next = SignalJournalEngine.reconcile(
                        entry: entry,
                        againstClosedCandles: bars,
                        livePrice: nil,
                        now: now
                    )
                    if next != entry {
                        changed.append(next)
                    }
                }
                return changed
            }.value

            if !reconciled.isEmpty {
                let currentById = Dictionary(self.allEntries.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                let safeUpdates: [TrackedJournalTrade] = reconciled.compactMap { candidate in
                    guard let current = currentById[candidate.id],
                          Self.canApplyUpdate(current: current, candidate: candidate)
                    else { return nil }
                    return Self.monotonicMerge(current: current, candidate: candidate)
                }
                if !safeUpdates.isEmpty {
                    let result = self.store.upsertTrackedJournalEntriesDetailed(safeUpdates)
                    self.recordTimestampViolations(result.violations)
                    if result.didSave {
                        for trade in safeUpdates where trade.section == .trapAlerts && trade.status == .loss {
                            guard result.acceptedIDs.contains(trade.id) else { continue }
                            if let tk = trade.trapKey {
                                self.store.invalidateTrapLog(trapKey: tk, at: trade.closedAt ?? now)
                            }
                        }
                    }
                    self.store.pruneClosedJournalEntries(keepingNewest: Self.maxClosedHistoryCount)
                    self.loadFromStore()
                    self.onStatsChanged?()
                }
            }

            // Refresh display-only live tick slots for entries that remain open after closed-candle reconciliation
            for entry in self.allEntries where !entry.isLookaheadQuarantined && entry.status.isOpen && entry.timeframe == candlesTimeframe {
                if let liveP = livePrices[entry.symbol], liveP.isFinite, liveP > 0 {
                    let metrics = Self.computeDisplayLiveMetrics(for: entry, livePrice: liveP)
                    self.updateTickSlot(entryID: entry.id, metrics: metrics)
                }
            }
        }
    }

    // MARK: - Private Helpers

    private func recordSuppressed(
        symbol: String,
        timeframe: Timeframe,
        direction: TradeDirection,
        section: JournalSection,
        reason: String
    ) {
        let ev = SuppressedSignalEvent(
            symbol: symbol,
            timeframe: timeframe,
            direction: direction,
            section: section,
            reason: reason
        )
        suppressedSignals.insert(ev, at: 0)
        if suppressedSignals.count > Self.maxSuppressedHistoryCount {
            suppressedSignals = Array(suppressedSignals.prefix(Self.maxSuppressedHistoryCount))
        }
    }

    private func recordTimestampViolations(_ violations: [String]) {
        guard !violations.isEmpty else { return }
        timestampInvariantViolations += violations.count
        for v in violations {
            onDiagnosticWarning?("Rejected journal write (timestamp invariant): \(v)")
        }
    }

    private func updateTickSlot(entryID: String, metrics: JournalLiveTickMetrics) {
        if latestTicksCache[entryID] != metrics {
            latestTicksCache[entryID] = metrics
        }
        if let slot = tickSlotsByEntryID[entryID] {
            if slot.metrics != metrics {
                slot.metrics = metrics
            }
        } else {
            tickSlotsByEntryID[entryID] = JournalLiveTickSlot(entryID: entryID, metrics: metrics)
        }
    }

    private func applyEntries(_ entries: [TrackedJournalTrade]) {
        let sorted = entries.sorted { $0.createdAt > $1.createdAt }
        self.allEntries = sorted
        self.journalMutationVersion &+= 1

        var grouped: [JournalSection: [TrackedJournalTrade]] = [
            .strongSignals: [],
            .weakAndFiltered: [],
            .trapAlerts: []
        ]
        var canonicalStatusMap: [String: JournalTradeStatus] = [:]
        canonicalStatusMap.reserveCapacity(sorted.count)
        var activeIDs: Set<String> = []
        activeIDs.reserveCapacity(sorted.count)
        for item in sorted {
            grouped[item.section, default: []].append(item)
            activeIDs.insert(item.id)
            if !item.isLookaheadQuarantined {
                let canonicalKey = item.effectiveCanonicalKey
                if canonicalStatusMap[canonicalKey] == nil {
                    canonicalStatusMap[canonicalKey] = item.status
                }
            }
            let closedMetrics = JournalLiveTickMetrics(
                price: item.currentPrice,
                pnlPercent: item.livePnLPercent,
                rMultiple: item.liveRMultiple
            )
            // Keep fresher display-only live tick metrics on open trades if persisted closed price did not advance
            let previousPersisted = lastPersistedPriceByEntryID[item.id]
            lastPersistedPriceByEntryID[item.id] = item.currentPrice
            if item.status.isOpen,
               previousPersisted == item.currentPrice,
               let existingLive = latestTicksCache[item.id] {
                updateTickSlot(entryID: item.id, metrics: existingLive)
            } else {
                updateTickSlot(entryID: item.id, metrics: closedMetrics)
            }
        }
        if latestTicksCache.count > activeIDs.count {
            latestTicksCache = latestTicksCache.filter { activeIDs.contains($0.key) }
        }
        if tickSlotsByEntryID.count > activeIDs.count {
            tickSlotsByEntryID = tickSlotsByEntryID.filter { activeIDs.contains($0.key) }
        }
        if lastPersistedPriceByEntryID.count > activeIDs.count {
            lastPersistedPriceByEntryID = lastPersistedPriceByEntryID.filter { activeIDs.contains($0.key) }
        }
        if self.statusByCanonicalKey != canonicalStatusMap {
            self.statusByCanonicalKey = canonicalStatusMap
        }
        self.entriesBySection = grouped
        self.sectionStats = WinRateBreakdown.byJournalSection(entries: sorted)
    }

    private static func demoteSignalToWeak(_ signal: TradeSignal, reason: String) -> TradeSignal {
        var reasons = signal.rejectionReasons
        if !reasons.contains(reason) {
            reasons.insert(reason, at: 0)
        }
        return TradeSignal(
            id: signal.id,
            fingerprint: signal.fingerprint,
            symbol: signal.symbol,
            displayName: signal.displayName,
            marketClass: signal.marketClass,
            timeframe: signal.timeframe,
            htfTimeframe: signal.htfTimeframe,
            category: .weakSignal,
            direction: signal.direction,
            trapDirection: signal.trapDirection,
            tier: .weakFiltered,
            confidencePercent: signal.confidencePercent,
            regime: signal.regime,
            riskState: signal.riskState,
            killzone: signal.killzone,
            htfBias: signal.htfBias,
            generatedAtEpochSeconds: signal.generatedAtEpochSeconds,
            barCloseEpochSeconds: signal.barCloseEpochSeconds,
            levels: signal.levels,
            alignedStrategies: signal.alignedStrategies,
            rejectionReasons: reasons,
            psychologyReport: signal.psychologyReport,
            preNewsBadge: signal.preNewsBadge,
            postNewsCatalystBadge: signal.postNewsCatalystBadge,
            overlays: signal.overlays,
            recentCandles: signal.recentCandles,
            aiJudgment: signal.aiJudgment,
            aiConfirmed: false,
            dataProvider: signal.dataProvider,
            isMarketClosedSnapshot: signal.isMarketClosedSnapshot,
            marketClosedReason: signal.marketClosedReason,
            strengthBreakdown: signal.strengthBreakdown,
            calibratedProbability: signal.calibratedProbability,
            calibrationSampleCount: signal.calibrationSampleCount,
            origin: signal.origin,
            matchedStrategyIDs: signal.matchedStrategyIDs,
            activeStrategyProfileKey: signal.activeStrategyProfileKey,
            orderFlowStatus: signal.orderFlowStatus,
            orderFlowSummary: signal.orderFlowSummary,
            narrative: signal.narrative
        )
    }

    private static func conciseFilterReason(for signal: TradeSignal) -> String {
        if let first = signal.rejectionReasons.first, !first.isEmpty {
            return first
        }
        if signal.killzone == .offSession {
            return "Off-Session"
        }
        return "Score \(Int(signal.confidencePercent.rounded())) filtered"
    }
}
