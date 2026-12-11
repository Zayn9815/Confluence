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
public enum JournalStorageScope: String, Sendable, Equatable {
    case main
    case scalp
}

@MainActor
@Observable
public final class SignalJournalCoordinator {
    public static let maxClosedHistoryCount = 500
    public static let maxSuppressedHistoryCount = 100
    public static let quarantineMigrationDefaultsKey = "journal_migration_v2_quarantine_lookahead"
    private static let tickFlushIntervalNs: UInt64 = 500_000_000 // <= 2 Hz

    private let store: ConfluenceDataStore
    private let defaults: UserDefaults
    public let scope: JournalStorageScope

    public private(set) var allEntries: [TrackedJournalTrade] = []
    public private(set) var entriesBySection: [JournalSection: [TrackedJournalTrade]] = [
        .strongSignals: [],
        .weakAndFiltered: [],
        .trapAlerts: []
    ]
    public private(set) var statusByCanonicalKey: [String: JournalTradeStatus] = [:]
    public private(set) var sectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public private(set) var scalpPsychology: ScalpPsychologySummary = ScalpPsychologyAnalyzer.analyze(entries: [])
    public private(set) var scalpNextCandleRecords: [ScalpNextCandleJournalRecord] = []
    public private(set) var scalpPureCloseStats: ScalpDualModeJournalStats = ScalpDualModeJournalStats.compute(records: [], gradingMode: .pureClose)
    public private(set) var scalpSpreadAdjustedStats: ScalpDualModeJournalStats = ScalpDualModeJournalStats.compute(records: [], gradingMode: .spreadAdjusted)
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
    @ObservationIgnored private var lastDiskSyncAt: TimeInterval = 0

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

    public init(store: ConfluenceDataStore, defaults: UserDefaults = .standard, scope: JournalStorageScope = .main) {
        self.store = store
        self.defaults = defaults
        self.scope = scope
        if scope == .main {
            runLookaheadQuarantineMigrationIfNeeded()
        }
        loadFromStore()
    }

    private func loadScopedEntries() -> [TrackedJournalTrade] {
        switch scope {
        case .main: return store.loadTrackedJournalEntries()
        case .scalp: return store.loadScalpJournalEntries()
        }
    }

    @discardableResult
    private func upsertScopedEntries(_ trades: [TrackedJournalTrade], allowQuarantinedWrite: Bool = false) -> [String] {
        switch scope {
        case .main: return store.upsertTrackedJournalEntries(trades, allowQuarantinedWrite: allowQuarantinedWrite)
        case .scalp: return store.upsertScalpJournalEntries(trades, allowQuarantinedWrite: allowQuarantinedWrite)
        }
    }

    private func pruneScopedClosedEntries(keepingNewest limit: Int) {
        switch scope {
        case .main: store.pruneClosedJournalEntries(keepingNewest: limit)
        case .scalp: store.pruneClosedScalpJournalEntries(keepingNewest: limit)
        }
    }

    public func clearAllEntries() {
        switch scope {
        case .main: store.clearTrackedJournalEntries()
        case .scalp: store.clearScalpJournalEntries()
        }
        applyEntries([])
        if scope == .scalp {
            applyNextCandleRecords([])
        }
        onStatsChanged?()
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
        guard scope == .main else { return 0 }
        if !force && defaults.bool(forKey: Self.quarantineMigrationDefaultsKey) {
            return 0
        }
        let existing = loadScopedEntries()
        var toQuarantine: [TrackedJournalTrade] = []
        for var entry in existing where !entry.isLookaheadQuarantined {
            if let reason = SignalJournalEngine.detectLookaheadQuarantineReason(entry) {
                entry.isLookaheadQuarantined = true
                entry.quarantineReason = reason
                var forensics = entry.resolvedForensicsPayload()
                forensics.quarantineReason = reason
                entry.forensics = forensics
                toQuarantine.append(entry)
            }
        }
        if !toQuarantine.isEmpty {
            _ = upsertScopedEntries(toQuarantine, allowQuarantinedWrite: true)
            onDiagnosticWarning?("Lookahead quarantine migration flagged \(toQuarantine.count) historical journal row(s).")
        }
        if !force {
            defaults.set(true, forKey: Self.quarantineMigrationDefaultsKey)
        }
        return toQuarantine.count
    }

    public func loadFromStore() {
        let loaded = loadScopedEntries()
        applyEntries(loaded)
        if scope == .scalp {
            reloadNextCandleRecordsFromStore()
        }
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

    /// Automatically captures newly scanned signals and actionable traps into the 3 Journal sections
    /// with canonical deduplication, dual-layer trap recency gating, dynamic trap scoring gates,
    /// direction-conflict resolution, and fail-closed timestamp invariant validation.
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
                    // Rule 1: Skip if ANY entry (open or closed) exists for the same signal bar
                    if abs(existing.signalBarTimestamp - candidate.signalBarTimestamp) < 1.0 {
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

            // Dual-layer recency gate for trapAlert TradeSignals too
            if section == .trapAlerts {
                let signalBarTs = signal.recentCandles.last?.openTimeEpochSeconds
                    ?? max(0, signal.barCloseEpochSeconds - signal.timeframe.seconds)
                if let latestClosed = candlesBySymbol[signal.symbol]?.last(where: \.isClosed),
                   (latestClosed.openTimeEpochSeconds - signalBarTs) > signal.timeframe.seconds {
                    recordSuppressed(
                        symbol: signal.symbol,
                        timeframe: signal.timeframe,
                        direction: signal.direction,
                        section: .trapAlerts,
                        reason: "Rejected stale trap signal (bar lag > 1 bar)"
                    )
                    continue
                }
                if (now - signalBarTs) > (2.0 * signal.timeframe.seconds) {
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

            let currentPrice = livePrices[signal.symbol]
                ?? candlesBySymbol[signal.symbol]?.last?.close
                ?? signal.recentCandles.last?.close
                ?? signal.levels?.entryMid
                ?? 0

            guard let candidate = SignalJournalEngine.createEntry(
                from: signal,
                section: section,
                currentPrice: currentPrice,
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

            // Prevent double-logging a trap already captured in Step 1 (.trapAlerts or trap-origin .weakAndFiltered) on the same bar
            let alreadyCapturedSameBar = working.contains { existing in
                existing.symbol == trap.symbol &&
                existing.timeframe == timeframe &&
                abs(existing.signalBarTimestamp - signalBarTs) < 1.0 &&
                (existing.section == .trapAlerts || (existing.section == .weakAndFiltered && existing.trapKey != nil))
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
            let regime = regimeBySymbol[trap.symbol] ?? matchingSig?.regime ?? .meanReverting
            let trapScore = trap.computedScore ?? matchingSig?.confidencePercent ?? 45.0
            let alignedPillars = trap.alignedPillarCount ?? 1

            // Dynamic Trap Capture Gate: require score >= 55, alignedPillarCount >= 2, regime != .crisis,
            // and disallow standalone Osler Round-Number Sweep (< 2 pillars).
            // Failed traps route to `.weakAndFiltered` with explicit filterReason.
            var trapFailReasons: [String] = []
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
            let currentPrice = livePrices[trap.symbol] ?? candles.last?.close ?? trap.level

            guard let candidate = SignalJournalEngine.createTrapEntry(
                from: trap,
                asset: asset,
                timeframe: timeframe,
                candles: candles,
                atr: atr,
                currentPrice: currentPrice,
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

        let violations = upsertScopedEntries(inserted)
        recordTimestampViolations(violations)
        pruneScopedClosedEntries(keepingNewest: Self.maxClosedHistoryCount)
        loadFromStore()
        onStatsChanged?()
        return inserted.count - violations.count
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
                    if !self.pendingQuotesBySymbol.isEmpty,
                       let nextQuote = self.pendingQuotesBySymbol.values.first {
                        self.enqueueLiveQuote(nextQuote)
                    }
                }
            }
            try? await Task.sleep(nanoseconds: Self.tickFlushIntervalNs)
            guard let self, !Task.isCancelled else { return }
            await self.flushPendingLiveTicks()
        }
    }

    @ObservationIgnored private var liveEntryShadowById: [String: TrackedJournalTrade] = [:]

    private static func lifecycleRank(_ status: JournalTradeStatus) -> Int {
        switch status {
        case .pending: return 0
        case .live: return 1
        case .winTrackingTP2: return 2
        case .winTP1, .winTP2, .loss, .expired: return 3
        }
    }

    /// Monotonic non-regressing merge guard: never overwrite an already-closed entry, never regress lifecycle stage,
    /// never drop `filledAt`, and never regress `isWinLocked == true` to `false`.
    private static func canApplyUpdate(current: TrackedJournalTrade, candidate: TrackedJournalTrade) -> Bool {
        if current.isLookaheadQuarantined { return false }
        if !current.status.isOpen { return false }
        if current.isWinLocked && !candidate.isWinLocked { return false }
        if current.isWinLocked && candidate.status == .loss { return false }
        if lifecycleRank(candidate.status) < lifecycleRank(current.status) { return false }
        if current.filledAt != nil && candidate.filledAt == nil { return false }
        return true
    }

    private func flushPendingLiveTicks() async {
        let quotes = pendingQuotesBySymbol
        pendingQuotesBySymbol.removeAll(keepingCapacity: true)
        guard !quotes.isEmpty else { return }

        let openToEval: [TrackedJournalTrade] = allEntries.compactMap { entry in
            guard !entry.isLookaheadQuarantined, entry.status.isOpen, quotes[entry.symbol] != nil else { return nil }
            return liveEntryShadowById[entry.id] ?? entry
        }
        guard !openToEval.isEmpty else { return }

        let updatedBatch: [(original: TrackedJournalTrade, updated: TrackedJournalTrade)] = await Task.detached(priority: .utility) {
            var results: [(TrackedJournalTrade, TrackedJournalTrade)] = []
            results.reserveCapacity(openToEval.count)
            for entry in openToEval {
                guard let quote = quotes[entry.symbol] else { continue }
                let next = SignalJournalEngine.evaluateLiveTick(
                    entry: entry,
                    livePrice: quote.price,
                    now: quote.asOfEpochSeconds
                )
                results.append((entry, next))
            }
            return results
        }.value

        var statusChanged = false
        var entriesNeedingPersist: [TrackedJournalTrade] = []
        var invalidatedTrapKeys: [(String, TimeInterval)] = []
        let indexById = Dictionary(uniqueKeysWithValues: allEntries.enumerated().map { ($1.id, $0) })
        let now = Date().timeIntervalSince1970
        let shouldPeriodicDiskSync = (now - lastDiskSyncAt) >= 15.0

        for (orig, next) in updatedBatch {
            guard let idx = indexById[next.id] else { continue }
            let latestInMemory = liveEntryShadowById[next.id] ?? allEntries[idx]
            guard Self.canApplyUpdate(current: latestInMemory, candidate: next) else { continue }

            // Preserve MFE/MAE excursions & previousPrice across ticks without triggering SwiftUI list redraws
            if next.status.isOpen {
                liveEntryShadowById[next.id] = next
            } else {
                liveEntryShadowById.removeValue(forKey: next.id)
            }

            let metrics = JournalLiveTickMetrics(
                price: next.currentPrice,
                pnlPercent: next.livePnLPercent,
                rMultiple: next.liveRMultiple
            )
            updateTickSlot(entryID: next.id, metrics: metrics)
            if orig.status != next.status || latestInMemory.status != next.status {
                statusChanged = true
                entriesNeedingPersist.append(next)
                lastPersistedPriceByEntryID[next.id] = next.currentPrice
                if next.section == .trapAlerts && next.status == .loss, let tk = next.trapKey {
                    invalidatedTrapKeys.append((tk, next.closedAt ?? now))
                }
            } else if shouldPeriodicDiskSync && (
                lastPersistedPriceByEntryID[next.id] != next.currentPrice ||
                next.forensics?.mfeR != orig.forensics?.mfeR ||
                next.forensics?.maeR != orig.forensics?.maeR
            ) {
                entriesNeedingPersist.append(next)
                lastPersistedPriceByEntryID[next.id] = next.currentPrice
            }
        }

        if !entriesNeedingPersist.isEmpty {
            let violations = upsertScopedEntries(entriesNeedingPersist)
            recordTimestampViolations(violations)
            if scope == .main {
                for (tk, ts) in invalidatedTrapKeys {
                    store.invalidateTrapLog(trapKey: tk, at: ts)
                }
            }
            if statusChanged {
                pruneScopedClosedEntries(keepingNewest: Self.maxClosedHistoryCount)
            }
            lastDiskSyncAt = now
        }

        if statusChanged {
            applyEntries(loadScopedEntries())
            onStatsChanged?()
        }
    }

    /// Reconciles open non-quarantined entries strictly matching `candlesTimeframe` against closed candles
    /// (run on foreground resume and after every scan).
    public func reconcileClosedCandles(
        candlesBySymbol: [String: [Candle]],
        candlesTimeframe: Timeframe,
        livePrices: [String: Double],
        now: TimeInterval = Date().timeIntervalSince1970
    ) async {
        let openEntries = allEntries
            .map { liveEntryShadowById[$0.id] ?? $0 }
            .filter { !$0.isLookaheadQuarantined && $0.status.isOpen && $0.timeframe == candlesTimeframe }
        guard !openEntries.isEmpty else { return }

        let reconciled: [TrackedJournalTrade] = await Task.detached(priority: .utility) {
            var changed: [TrackedJournalTrade] = []
            for entry in openEntries {
                let bars = candlesBySymbol[entry.symbol] ?? []
                let liveP = livePrices[entry.symbol]
                let next = SignalJournalEngine.reconcile(
                    entry: entry,
                    againstClosedCandles: bars,
                    livePrice: liveP,
                    now: now
                )
                if next != entry {
                    changed.append(next)
                }
            }
            return changed
        }.value

        guard !reconciled.isEmpty else { return }
        let currentById = Dictionary(allEntries.map { ($0.id, liveEntryShadowById[$0.id] ?? $0) }, uniquingKeysWith: { first, _ in first })
        let safeUpdates = reconciled.filter { candidate in
            guard let current = currentById[candidate.id] else { return false }
            return Self.canApplyUpdate(current: current, candidate: candidate)
        }
        guard !safeUpdates.isEmpty else { return }

        let violations = upsertScopedEntries(safeUpdates)
        recordTimestampViolations(violations)
        if scope == .main {
            for trade in safeUpdates where trade.section == .trapAlerts && trade.status == .loss {
                if let tk = trade.trapKey {
                    store.invalidateTrapLog(trapKey: tk, at: trade.closedAt ?? now)
                }
            }
        }
        pruneScopedClosedEntries(keepingNewest: Self.maxClosedHistoryCount)
        loadFromStore()
        onStatsChanged?()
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
        let openIDs = Set(sorted.filter(\.status.isOpen).map(\.id))
        liveEntryShadowById = liveEntryShadowById.filter { openIDs.contains($0.key) }
        for entry in sorted where entry.status.isOpen {
            if let shadow = liveEntryShadowById[entry.id],
               shadow.status == entry.status,
               shadow.lastEvaluatedAt >= entry.lastEvaluatedAt {
                var merged = entry
                let mergedMfeR: Double? = switch (entry.forensics?.mfeR, shadow.forensics?.mfeR) {
                case let (a?, b?): max(a, b)
                case let (a?, nil): a
                case let (nil, b?): b
                case (nil, nil): nil
                }
                let mergedMaeR: Double? = switch (entry.forensics?.maeR, shadow.forensics?.maeR) {
                case let (a?, b?): min(a, b)
                case let (a?, nil): a
                case let (nil, b?): b
                case (nil, nil): nil
                }
                if mergedMfeR != nil || mergedMaeR != nil {
                    var forensics = merged.resolvedForensicsPayload()
                    forensics.mfeR = mergedMfeR
                    forensics.maeR = mergedMaeR
                    merged.forensics = forensics
                }
                if entry.currentPrice == lastPersistedPriceByEntryID[entry.id] {
                    merged.currentPrice = shadow.currentPrice
                    merged.livePnLPercent = shadow.livePnLPercent
                    merged.liveRMultiple = shadow.liveRMultiple
                    merged.lastEvaluatedAt = max(entry.lastEvaluatedAt, shadow.lastEvaluatedAt)
                }
                liveEntryShadowById[entry.id] = merged
            } else {
                liveEntryShadowById[entry.id] = entry
            }
        }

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
            lastPersistedPriceByEntryID[item.id] = item.currentPrice
            if !item.isLookaheadQuarantined {
                let canonicalKey = item.effectiveCanonicalKey
                if canonicalStatusMap[canonicalKey] == nil {
                    canonicalStatusMap[canonicalKey] = item.status
                }
            }
            let displayItem = (item.status.isOpen ? liveEntryShadowById[item.id] : nil) ?? item
            updateTickSlot(
                entryID: item.id,
                metrics: JournalLiveTickMetrics(
                    price: displayItem.currentPrice,
                    pnlPercent: displayItem.livePnLPercent,
                    rMultiple: displayItem.liveRMultiple
                )
            )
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
        if scope == .scalp {
            self.scalpPsychology = ScalpPsychologyAnalyzer.analyze(entries: sorted)
        }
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

    // MARK: - V3.2 Isolated Next-Candle Dual-Mode Scalp Journal Recording & Reconciliation

    public func dualModeStats(for gradingMode: ScalpJournalGradingMode) -> ScalpDualModeJournalStats {
        switch gradingMode {
        case .pureClose: return scalpPureCloseStats
        case .spreadAdjusted: return scalpSpreadAdjustedStats
        }
    }

    public func reloadNextCandleRecordsFromStore() {
        guard scope == .scalp else { return }
        applyNextCandleRecords(store.loadScalpNextCandleRecords())
    }

    private func applyNextCandleRecords(_ records: [ScalpNextCandleJournalRecord]) {
        let sorted = records.sorted { $0.createdAtEpoch > $1.createdAtEpoch }
        self.scalpNextCandleRecords = sorted
        self.scalpPureCloseStats = ScalpDualModeJournalStats.compute(records: sorted, gradingMode: .pureClose)
        self.scalpSpreadAdjustedStats = ScalpDualModeJournalStats.compute(records: sorted, gradingMode: .spreadAdjusted)
    }

    /// Automatically persists an actionable Next-Candle verdict (non-preview) into the isolated Scalp Journal.
    /// Deduplicates strictly by `(symbol, timeframe, targetBarOpenEpoch)`.
    public func recordNextCandleVerdict(
        _ verdict: NextCandleScalpVerdict,
        marginFillPrice: Double? = nil,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard scope == .scalp, verdict.verdict.isActionable, !verdict.isArmedPreview else { return }
        let entryMode: ScalpNextCandleEntryMode = verdict.verdict.isImmediate ? .immediate : .waitForMargin
        let recordID = "nc_\(verdict.symbol)_\(verdict.timeframe.rawValue)_\(Int(verdict.targetBarOpenEpochSeconds))"

        var working = scalpNextCandleRecords
        if let idx = working.firstIndex(where: { $0.id == recordID }) {
            // Update fill price if a margin trigger fired live
            if let fill = marginFillPrice, working[idx].fillPrice == nil {
                working[idx].fillPrice = fill
                working[idx].lastEvaluatedAtEpoch = nowEpochSeconds
                store.upsertScalpNextCandleRecords([working[idx]])
                applyNextCandleRecords(working)
                onStatsChanged?()
            }
            return
        }

        let entryPrice = verdict.verdict.isImmediate
            ? (verdict.immediateEntryPrice ?? verdict.referenceOpenPrice)
            : (verdict.marginTargetPrice ?? verdict.referenceOpenPrice)

        let record = ScalpNextCandleJournalRecord(
            id: recordID,
            symbol: verdict.symbol,
            assetClass: verdict.marketClass,
            timeframe: verdict.timeframe,
            direction: verdict.direction,
            entryMode: entryMode,
            payoffMode: verdict.payoffMode,
            convictionScore: verdict.convictionScore,
            targetBarOpenEpoch: verdict.targetBarOpenEpochSeconds,
            targetBarCloseEpoch: verdict.targetBarCloseEpochSeconds,
            targetBarOpenPrice: verdict.referenceOpenPrice,
            entryPrice: entryPrice,
            fillPrice: verdict.verdict.isImmediate ? entryPrice : marginFillPrice,
            expiryClosePrice: nil,
            marginBandLow: verdict.marginBandLow,
            marginBandHigh: verdict.marginBandHigh,
            marginTargetPrice: verdict.marginTargetPrice,
            invalidationPrice: verdict.invalidationPrice,
            effectiveSpreadBps: verdict.spread.effectiveSpreadBps,
            isSpreadEstimated: verdict.spread.isSpreadEstimated,
            pWick: verdict.pWick,
            pureCloseOutcome: nil,
            spreadAdjustedOutcome: nil,
            realizedR: nil,
            createdAtEpoch: nowEpochSeconds,
            closedAtEpoch: nil,
            lastEvaluatedAtEpoch: nowEpochSeconds
        )
        working.insert(record, at: 0)
        store.upsertScalpNextCandleRecords([record])
        applyNextCandleRecords(working)
        onStatsChanged?()
    }

    /// Reconciles exact 1-candle expiry-close outcomes (`Pure Close` and `Spread-Adjusted`)
    /// strictly from closed candles matching each open record's `(symbol, targetBarOpenEpoch)`.
    @discardableResult
    public func reconcileNextCandleOutcomes(
        closedCandlesBySymbol: [String: [Candle]],
        timeframe: Timeframe,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> Int {
        guard scope == .scalp else { return 0 }
        var working = scalpNextCandleRecords
        var updated: [ScalpNextCandleJournalRecord] = []

        for idx in working.indices {
            guard !working[idx].isResolved, working[idx].timeframe == timeframe else { continue }
            let rec = working[idx]
            guard let bars = closedCandlesBySymbol[rec.symbol],
                  let expiryBar = bars.first(where: {
                      $0.isClosed && abs($0.openTimeEpochSeconds - rec.targetBarOpenEpoch) <= 1.0
                  })
            else { continue }

            let spreadPrice = max(0.0, rec.entryPrice * (rec.effectiveSpreadBps / 10_000.0))
            let (pureOut, spreadOut, resolvedFill) = Self.gradeExpiryBar(
                record: rec,
                expiryBar: expiryBar,
                spreadPrice: spreadPrice
            )

            working[idx].fillPrice = resolvedFill
            working[idx].expiryClosePrice = expiryBar.close
            working[idx].pureCloseOutcome = pureOut
            working[idx].spreadAdjustedOutcome = spreadOut
            working[idx].realizedR = (pureOut == .win) ? 0.85 : ((pureOut == .loss || pureOut == .invalidated) ? -1.0 : 0.0)
            working[idx].closedAtEpoch = expiryBar.closeTimeEpochSeconds
            working[idx].lastEvaluatedAtEpoch = nowEpochSeconds
            updated.append(working[idx])
        }

        if !updated.isEmpty {
            store.upsertScalpNextCandleRecords(updated)
            applyNextCandleRecords(working)
            onStatsChanged?()
        }
        return updated.count
    }

    public static func gradeExpiryBar(
        record: ScalpNextCandleJournalRecord,
        expiryBar: Candle,
        spreadPrice: Double
    ) -> (pureClose: NextCandleTradeOutcome, spreadAdjusted: NextCandleTradeOutcome, fillPrice: Double?) {
        switch record.entryMode {
        case .immediate:
            let entry = expiryBar.open
            let pureWin: Bool
            let spreadWin: Bool
            if record.direction == .long {
                pureWin = expiryBar.close > entry
                spreadWin = expiryBar.close > (entry + spreadPrice)
            } else {
                pureWin = expiryBar.close < entry
                spreadWin = expiryBar.close < (entry - spreadPrice)
            }
            return (pureWin ? .win : .loss, spreadWin ? .win : .loss, entry)

        case .waitForMargin:
            let target = record.fillPrice ?? record.marginTargetPrice ?? record.entryPrice
            let penetrationBuffer = max(0.0, expiryBar.rangeSize * NextCandleWalkForwardHarness.defaultPenetrationBufferATRMultiple)
            if record.direction == .long {
                if record.fillPrice == nil {
                    guard expiryBar.open > target else { return (.gappedThrough, .gappedThrough, nil) }
                    guard expiryBar.low <= (target - penetrationBuffer) else { return (.notFilled, .notFilled, nil) }
                }
                if let inv = record.invalidationPrice, expiryBar.low <= inv {
                    return (.invalidated, .invalidated, target)
                }
                let pureWin = expiryBar.close > target
                let spreadWin = expiryBar.close > (target + spreadPrice)
                return (pureWin ? .win : .loss, spreadWin ? .win : .loss, target)
            } else {
                if record.fillPrice == nil {
                    guard expiryBar.open < target else { return (.gappedThrough, .gappedThrough, nil) }
                    guard expiryBar.high >= (target + penetrationBuffer) else { return (.notFilled, .notFilled, nil) }
                }
                if let inv = record.invalidationPrice, expiryBar.high >= inv {
                    return (.invalidated, .invalidated, target)
                }
                let pureWin = expiryBar.close < target
                let spreadWin = expiryBar.close < (target - spreadPrice)
                return (pureWin ? .win : .loss, spreadWin ? .win : .loss, target)
            }
        }
    }
}
