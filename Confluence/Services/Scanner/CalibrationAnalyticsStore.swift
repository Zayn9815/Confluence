import Foundation
import Observation
import SignalEngine

/// `@MainActor @Observable` store owning Calibration KPIs, Empirical Bayes expectancy reliability weights,
/// Platt confidence calibration, strategy diagnostics, order-flow edge delta, and trade ledger views.
@MainActor
@Observable
public final class CalibrationAnalyticsStore {
    public var headlineCalibrationSummary: CalibrationSummary = PassiveOutcomeEvaluator.summarize(records: [], filter: .headlineFixed)
    public var calibrationSummary: CalibrationSummary = PassiveOutcomeEvaluator.summarize(records: [])
    public var confidenceCalibrator: ConfidenceCalibrator = .inactive
    public var outcomeRecords: [SignalOutcomeRecord] = [] {
        didSet { tradeLedgerVersion &+= 1 }
    }
    public var outcomeBySignalId: [String: SignalOutcomeRecord] = [:]
    public var strategyBreakdowns: [StrategyDiagnosticBreakdown] = []
    public var tradeLedger: [TradeLedgerSnapshot] = [] {
        didSet { tradeLedgerVersion &+= 1 }
    }
    public private(set) var tradeLedgerVersion: Int = 0
    public var trapLogs: [TrapLogSnapshot] = []
    public var journalSectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public var originWinRates: [OriginWinRateStat] = WinRateBreakdown.byOrigin(records: [])
    public var strengthBuckets: [StrengthBucketStat] = WinRateBreakdown.byStrengthBucket(records: [])
    public var profileWinRateComparison: ProfileWinRateComparison = WinRateBreakdown.byActiveProfile(records: [], activeProfileKey: "")
    public var cryptoOrderFlowEdgeDelta: CryptoOrderFlowEdgeDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: [])
    public var traderPsychologyReport: TraderPsychologyCoachReport = PsychologyReportBuilder.buildBehavioralAudit(outcomes: [], activeProfile: ActiveStrategyProfile())
    public private(set) var reliabilityBins: [ReliabilityBinStat] = []
    public private(set) var calibrationDriftReport: CalibrationDriftReport? = nil
    public private(set) var regimeKillzoneHeatmap: [RegimeKillzoneCellStat] = []

    @ObservationIgnored private var reconciledOutcomes: [SignalOutcomeRecord] = []

    public init() {}

    /// Bounded Empirical Bayes multiplier range (`[0.80, 1.25]`, centered at neutral `1.0`).
    /// Values returned by `buildReliabilityWeights(from:minimumSamples:priorStrength:)` are
    /// dimensionless **multipliers** applied multiplicatively to `ConfluenceScorer.defaultBaseWeight(for:)`
    /// — never raw base-weight replacements.
    public nonisolated static let reliabilityMultiplierBounds: ClosedRange<Double> = 0.80...1.25

    /// Single unified Empirical Bayes reliability multiplier builder shared across live scans,
    /// cached profile re-evaluation, walk-forward replay, and interactive News + Math trade analysis.
    /// - Returns a dictionary mapping `StrategyID.rawValue` -> bounded **multiplier** in `[0.80, 1.25]`
    ///   centered at `1.0` (`1.0` = neutral prior, `< 1.0` = dampening, `> 1.0` = boost).
    /// - Downstream scoring (`ConfluenceScorer`) applies each value **multiplicatively** against
    ///   `ConfluenceScorer.defaultBaseWeight(for:)` (`defaultBaseWeight * multiplier`), never as a
    ///   raw replacement for the strategy's base weight.
    /// - Strictly reads the locked `.headlineFixed` summary (never mutable UI filter state),
    ///   shrinking mean expectancy R toward `0.0R` with Empirical Bayes prior `m = 20`.
    public nonisolated static func buildReliabilityWeights(
        from headlineSummary: CalibrationSummary,
        minimumSamples: Int = 15,
        priorStrength: Double = 20.0
    ) -> [String: Double] {
        let minSamples = max(0, minimumSamples)
        let prior = (priorStrength.isFinite && priorStrength >= 0.0) ? priorStrength : 20.0
        var multipliers: [String: Double] = [:]
        for stat in headlineSummary.strategyRankings where stat.totalResolved >= minSamples {
            guard stat.expectancyR.isFinite else { continue }
            let n = Double(stat.totalResolved)
            let denom = n + prior
            guard denom > 0.0 else { continue }
            let sumR = stat.expectancyR * n
            let shrunkExpectancyR = (sumR + prior * 0.0) / denom
            let rawMultiplier = 1.0 + (0.5 * shrunkExpectancyR)
            guard rawMultiplier.isFinite else { continue }
            multipliers[stat.strategyId] = min(
                reliabilityMultiplierBounds.upperBound,
                max(reliabilityMultiplierBounds.lowerBound, rawMultiplier)
            )
        }
        return multipliers
    }

    /// Semantic alias for `buildReliabilityWeights(from:minimumSamples:priorStrength:)` emphasizing
    /// that returned values are bounded `[0.80, 1.25]` Empirical Bayes multipliers centered at `1.0`.
    public nonisolated static func buildReliabilityMultipliers(
        from headlineSummary: CalibrationSummary,
        minimumSamples: Int = 15,
        priorStrength: Double = 20.0
    ) -> [String: Double] {
        buildReliabilityWeights(
            from: headlineSummary,
            minimumSamples: minimumSamples,
            priorStrength: priorStrength
        )
    }

    /// Resolves the effective multiplicative weight (`ConfluenceScorer.defaultBaseWeight(for:) * clampedMultiplier`)
    /// for diagnostics and UI display parity, defaulting to neutral `1.0` when a strategy has no override.
    public nonisolated static func effectiveStrategyWeight(
        for strategyID: StrategyID,
        reliabilityMultipliers: [String: Double]
    ) -> Double {
        let baseWeight = ConfluenceScorer.defaultBaseWeight(for: strategyID)
        guard let rawMultiplier = reliabilityMultipliers[strategyID.rawValue],
              rawMultiplier.isFinite,
              rawMultiplier > 0.0
        else {
            return baseWeight
        }
        let clampedMultiplier = min(
            reliabilityMultiplierBounds.upperBound,
            max(reliabilityMultiplierBounds.lowerBound, rawMultiplier)
        )
        return baseWeight * clampedMultiplier
    }

    /// Returns the current bounded `[0.80, 1.25]` Empirical Bayes strategy multipliers derived strictly
    /// from the locked `.headlineFixed` calibration summary.
    public func currentReliabilityWeights() -> [String: Double] {
        Self.buildReliabilityWeights(from: headlineCalibrationSummary)
    }

    /// Recomputes Calibration KPIs (fixed headline + active custom filter), slice-aware Platt calibrator,
    /// Crypto Order Flow edge delta, active-profile stats, and adaptive Psychology coaching report.
    public func recompute(
        signalsByFingerprint: [String: TradeSignal],
        trackedEntries: [TrackedJournalTrade],
        filter: CalibrationFilterConfig,
        activeProfile: ActiveStrategyProfile,
        entryTimeframe: Timeframe
    ) {
        let enriched: [SignalOutcomeRecord] = outcomeRecords.map { rec in
            if rec.riskRewardRatio != nil
                && rec.entryBarCloseEpochSeconds != nil
                && !rec.activeStrategyProfileKey.isEmpty
                && rec.canonicalKey != nil
                && (rec.category != .trapAlert || rec.trapKey != nil) {
                return rec
            }
            let sig = signalsByFingerprint[rec.signalId]
            let derivedTrapKey: String? = rec.trapKey ?? {
                guard let sig, sig.category == .trapAlert, let td = sig.trapDirection else { return nil }
                if let matchedTrap = sig.overlays.traps.last(where: { $0.direction == td && $0.isActionable })
                    ?? sig.overlays.traps.last(where: { $0.direction == td }) {
                    return "\(sig.symbol)|\(sig.timeframe.rawValue)|\(matchedTrap.direction.rawValue)|\(Int(matchedTrap.triggerEpochSeconds))"
                }
                return "\(sig.symbol)|\(sig.timeframe.rawValue)|\(td.rawValue)|\(Int(sig.barCloseEpochSeconds))"
            }()
            return SignalOutcomeRecord(
                signalId: rec.signalId,
                symbol: rec.symbol,
                marketClass: rec.marketClass,
                category: rec.category,
                direction: rec.direction,
                predictedProbability: rec.predictedProbability,
                status: rec.status,
                netReturnPercent: rec.netReturnPercent,
                rMultiple: rec.rMultiple,
                strategyIds: rec.strategyIds,
                hadMacroCatalyst: rec.hadMacroCatalyst,
                resolvedAtEpochSeconds: rec.resolvedAtEpochSeconds,
                regime: rec.regime ?? sig?.regime,
                killzone: rec.killzone ?? sig?.killzone,
                timeframe: rec.timeframe ?? sig?.timeframe,
                dataProvider: rec.dataProvider ?? sig?.dataProvider,
                riskRewardRatio: rec.riskRewardRatio ?? sig?.levels?.riskRewardRatio,
                entryBarCloseEpochSeconds: rec.entryBarCloseEpochSeconds ?? sig?.barCloseEpochSeconds,
                lifecycleStatus: rec.lifecycleStatus,
                filledAtEpochSeconds: rec.filledAtEpochSeconds,
                fillWindowBars: rec.fillWindowBars,
                isLegacyImmediateFill: rec.isLegacyImmediateFill,
                origin: sig?.origin ?? rec.origin,
                activeStrategyProfileKey: rec.activeStrategyProfileKey.isEmpty ? (sig?.activeStrategyProfileKey ?? "") : rec.activeStrategyProfileKey,
                enabledStrategyIDsCSV: rec.enabledStrategyIDsCSV,
                orderFlowStatus: rec.orderFlowStatus == "off" ? (sig?.orderFlowStatus ?? rec.orderFlowStatus) : rec.orderFlowStatus,
                canonicalKey: rec.canonicalKey ?? sig.map { CanonicalSignalKey.make(for: $0) },
                fillSlippageR: rec.fillSlippageR,
                trapKey: derivedTrapKey
            )
        }

        let reconciled = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: enriched,
            journalEntries: trackedEntries
        )
        self.journalSectionStats = WinRateBreakdown.byJournalSection(entries: trackedEntries)

        let forwardTraps = trapLogs.filter { !$0.isBackfilled }
        let trapStats = TrapAccuracyStats(
            respectedCount: forwardTraps.filter { $0.postTrapOutcome == .respected }.count,
            invalidatedCount: forwardTraps.filter { $0.postTrapOutcome == .invalidated }.count,
            backfilledExcludedCount: trapLogs.count - forwardTraps.count
        )

        let recordCalibrator = ConfidenceCalibrator.fit(
            records: reconciled,
            filter: .headlineFixed,
            activeProfileKey: activeProfile.profileKey
        )
        let journalCalibrator = ConfidenceCalibrator.fit(journalEntries: trackedEntries)
        if recordCalibrator.isActive {
            self.confidenceCalibrator = recordCalibrator
        } else if journalCalibrator.isActive || journalCalibrator.sampleCount > recordCalibrator.sampleCount {
            self.confidenceCalibrator = journalCalibrator
        } else {
            self.confidenceCalibrator = recordCalibrator
        }

        self.headlineCalibrationSummary = PassiveOutcomeEvaluator.summarize(
            records: reconciled,
            trapStats: trapStats,
            filter: .headlineFixed
        )
        self.calibrationSummary = PassiveOutcomeEvaluator.summarize(
            records: reconciled,
            trapStats: trapStats,
            filter: filter
        )
        self.reconciledOutcomes = reconciled
        self.strategyBreakdowns = PassiveOutcomeEvaluator.analyzeStrategyPerformance(records: reconciled, filter: filter)
        self.outcomeBySignalId = Dictionary(reconciled.map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })

        let trapSummaryItems = forwardTraps.map {
            TrapOutcomeSummaryItem(id: $0.trapKey, outcome: $0.postTrapOutcome)
        }
        self.originWinRates = WinRateBreakdown.byOrigin(
            records: reconciled,
            trapOutcomes: trapSummaryItems,
            filter: .headlineFixed
        )
        self.strengthBuckets = WinRateBreakdown.byStrengthBucket(
            records: reconciled,
            filter: .headlineFixed
        )
        self.profileWinRateComparison = WinRateBreakdown.byActiveProfile(
            records: reconciled,
            activeProfileKey: activeProfile.profileKey,
            filter: .headlineFixed
        )
        let journalOFDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: trackedEntries)
        let recordOFDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: reconciled, filter: .headlineFixed)
        self.cryptoOrderFlowEdgeDelta = journalOFDelta.totalSamples >= recordOFDelta.totalSamples
            ? journalOFDelta
            : recordOFDelta
        self.traderPsychologyReport = PsychologyReportBuilder.buildBehavioralAudit(
            outcomes: reconciled,
            journalEntries: trackedEntries,
            activeProfile: activeProfile,
            entryTimeframe: entryTimeframe
        )
        self.reliabilityBins = ConfidenceCalibrator.reliabilityDiagram(
            records: reconciled,
            filter: .headlineFixed,
            calibrator: self.confidenceCalibrator
        )
        self.calibrationDriftReport = ConfidenceCalibrator.detectDrift(
            records: reconciled,
            filter: .headlineFixed
        )
        let recordHeatmap = WinRateBreakdown.byRegimeAndKillzone(
            records: reconciled,
            filter: .headlineFixed
        )
        let journalHeatmap = WinRateBreakdown.byRegimeAndKillzone(
            entries: trackedEntries,
            section: .strongSignals,
            includeLiveTicks: false
        )
        let recordHeatmapTotal = recordHeatmap.reduce(0) { $0 + $1.totalResolved }
        let journalHeatmapTotal = journalHeatmap.reduce(0) { $0 + $1.totalResolved }
        self.regimeKillzoneHeatmap = journalHeatmapTotal > recordHeatmapTotal ? journalHeatmap : recordHeatmap
    }

    /// Returns the exact strategy breakdown for `strategyId` under any `CalibrationFilterConfig`
    /// using the same journal-reconciled outcome pool as `Strategy Performance`.
    public func strategyBreakdown(
        forStrategyId strategyId: String,
        filter: CalibrationFilterConfig
    ) -> StrategyDiagnosticBreakdown? {
        let source = reconciledOutcomes.isEmpty ? outcomeRecords : reconciledOutcomes
        return PassiveOutcomeEvaluator.analyzeStrategyPerformance(records: source, filter: filter)
            .first { $0.strategyId == strategyId }
    }

    /// Returns recorded trades that included `strategyId`, merging journal-reconciled `SignalOutcomeRecord`,
    /// `TradeLedgerSnapshot`, automatic `TrackedJournalTrade`, and persisted `TradeSignal`.
    public func trades(
        forStrategyId strategyId: String,
        filter: CalibrationFilterConfig? = nil,
        signalsByFingerprint: [String: TradeSignal],
        trackedEntries: [TrackedJournalTrade]
    ) -> [StrategyTradeItem] {
        let outcomesByFP: [String: SignalOutcomeRecord] = outcomeBySignalId.isEmpty
            ? Dictionary(outcomeRecords.map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })
            : outcomeBySignalId
        let ledgerByFP = Dictionary(tradeLedger.map { ($0.fingerprint, $0) }, uniquingKeysWith: { _, latest in latest })
        let journalById = Dictionary(
            trackedEntries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let journalByCanonical = Dictionary(
            trackedEntries.map { (CanonicalSignalKey.make(for: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var fingerprints = Set<String>()
        for rec in outcomesByFP.values where rec.strategyIds.contains(strategyId) {
            fingerprints.insert(rec.signalId)
        }
        for entry in tradeLedger where entry.alignedStrategyIDs.contains(strategyId) {
            fingerprints.insert(entry.fingerprint)
        }
        for (fp, sig) in signalsByFingerprint where sig.alignedStrategies.contains(where: { $0.id == strategyId }) && sig.levels != nil {
            fingerprints.insert(fp)
        }

        let canonicalKeyForLedger: (TradeLedgerSnapshot) -> String? = { ledger in
            let parts = ledger.fingerprint.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 5,
                  let cat = SignalCategory(rawValue: String(parts[2])),
                  let bucket = Int(parts[4])
            else { return nil }
            let closedBar = TimeInterval(bucket) * ledger.timeframe.seconds
            return CanonicalSignalKey.make(
                symbol: ledger.symbol,
                timeframe: ledger.timeframe,
                category: cat,
                direction: ledger.direction,
                closedBarEpochSeconds: closedBar
            )
        }

        var matchedCanonicalKeys = Set<String>()
        var matchedJournalIDs = Set<String>()
        var items: [StrategyTradeItem] = []

        for fp in fingerprints {
            let sig = signalsByFingerprint[fp]
            let outcome = outcomesByFP[fp]
            let ledger = ledgerByFP[fp]
            let canonicalKey: String? = sig.map { CanonicalSignalKey.make(for: $0) }
                ?? outcome.flatMap { CanonicalSignalKey.make(for: $0) }
                ?? ledger.flatMap(canonicalKeyForLedger)
            let journal: TrackedJournalTrade? = journalById[fp]
                ?? canonicalKey.flatMap { journalByCanonical[$0] }
                ?? outcome.flatMap { out in
                    trackedEntries.first { CanonicalSignalKey.legacyMatches(outcome: out, trade: $0) }
                }

            if let cKey = canonicalKey {
                matchedCanonicalKeys.insert(cKey)
            }
            if let j = journal {
                matchedCanonicalKeys.insert(CanonicalSignalKey.make(for: j))
                matchedJournalIDs.insert(j.id)
            }

            let resolvedLevels: TradeLevels?
            if let sLevels = sig?.levels {
                resolvedLevels = sLevels
            } else if let l = ledger {
                let riskDist = abs(l.entryMid - l.stopLoss)
                let r1Dist = abs(l.tp1 - l.entryMid)
                let r2Dist = abs(l.tp2 - l.entryMid)
                let safeMid = max(l.entryMid, 1e-9)
                let safeRisk = max(riskDist, 1e-9)
                resolvedLevels = TradeLevels(
                    entryLow: l.entryLow,
                    entryHigh: l.entryHigh,
                    entryMid: l.entryMid,
                    stopLoss: l.stopLoss,
                    tp1: l.tp1,
                    tp2: l.tp2,
                    riskPercent: (riskDist / safeMid) * 100.0,
                    reward1Percent: (r1Dist / safeMid) * 100.0,
                    reward2Percent: (r2Dist / safeMid) * 100.0,
                    riskRewardRatio: r1Dist / safeRisk,
                    tp2RiskRewardRatio: r2Dist / safeRisk,
                    isTP2Enabled: abs(l.tp2 - l.tp1) > 1e-9
                )
            } else if let j = journal {
                let riskDist = abs(j.entryPrice - j.stopLoss)
                let r1Dist = abs(j.target1 - j.entryPrice)
                let r2Dist = abs(j.target2 - j.entryPrice)
                let safeMid = max(j.entryPrice, 1e-9)
                let safeRisk = max(riskDist, 1e-9)
                resolvedLevels = TradeLevels(
                    entryLow: j.entryZoneLow,
                    entryHigh: j.entryZoneHigh,
                    entryMid: j.entryPrice,
                    stopLoss: j.stopLoss,
                    tp1: j.target1,
                    tp2: j.target2,
                    riskPercent: (riskDist / safeMid) * 100.0,
                    reward1Percent: (r1Dist / safeMid) * 100.0,
                    reward2Percent: (r2Dist / safeMid) * 100.0,
                    riskRewardRatio: r1Dist / safeRisk,
                    tp2RiskRewardRatio: r2Dist / safeRisk,
                    isTP2Enabled: j.isTP2Enabled
                )
            } else {
                resolvedLevels = nil
            }

            guard let levels = resolvedLevels else { continue }

            let status: TradeLedgerStatus
            if let out = outcome {
                switch out.status {
                case .hitTP2: status = .tp2Win
                case .hitTP1: status = .tp1Win
                case .hitSL: status = .slLoss
                case .expired: status = .expired
                case .notFilled: status = .notFilled
                case .invalidated: status = .invalidated
                case .open: status = .open
                case .pending: status = .pending
                }
            } else if let l = ledger {
                status = l.status
            } else if let j = journal {
                switch j.status {
                case .winTP2: status = .tp2Win
                case .winTP1, .winTrackingTP2: status = .tp1Win
                case .loss: status = .slLoss
                case .expired: status = .expired
                case .live: status = .open
                case .pending: status = .pending
                }
            } else {
                status = .pending
            }

            let symbol = sig?.symbol ?? ledger?.symbol ?? outcome?.symbol ?? journal?.symbol ?? ""
            guard !symbol.isEmpty else { continue }
            let marketClass = sig?.marketClass ?? ledger?.marketClass ?? outcome?.marketClass ?? journal?.assetClass ?? .crypto
            let timeframe = sig?.timeframe ?? ledger?.timeframe ?? outcome?.timeframe ?? journal?.timeframe ?? .h1
            let direction = sig?.direction ?? ledger?.direction ?? outcome?.direction ?? journal?.direction ?? .neutral
            let conf = sig?.confidencePercent
                ?? ledger?.confidencePercent
                ?? journal?.score
                ?? ((outcome?.predictedProbability ?? 0.7) * 100.0)
            let category: SignalCategory = sig?.category
                ?? outcome?.category
                ?? journal.map { CanonicalSignalKey.category(for: $0.section) }
                ?? (conf >= 70.0 ? .strongSignal : .weakSignal)

            if let activeFilter = filter {
                if let out = outcome {
                    guard activeFilter.matchesRecord(out) else { continue }
                } else {
                    guard activeFilter.matchesCategory(category) else { continue }
                    if activeFilter.minimumConfidencePercent > 0 && conf + 1e-6 < activeFilter.minimumConfidencePercent {
                        continue
                    }
                    if activeFilter.minimumRiskReward > 0 && levels.riskRewardRatio + 1e-6 < activeFilter.minimumRiskReward {
                        continue
                    }
                }
            }

            let netR = outcome?.rMultiple ?? ledger?.netRMultiple ?? journal?.realizedR ?? 0.0
            let provider = sig?.dataProvider ?? ledger?.dataProvider ?? outcome?.dataProvider ?? journal?.forensics?.dataProvider ?? "Live Feed"
            let entryEpoch = sig?.barCloseEpochSeconds
                ?? outcome?.entryBarCloseEpochSeconds
                ?? journal.map { $0.signalBarTimestamp + $0.timeframe.seconds }
                ?? ledger?.createdAt.timeIntervalSince1970
                ?? Date().timeIntervalSince1970
            let exitEpoch = outcome?.resolvedAtEpochSeconds ?? ledger?.exitedAt?.timeIntervalSince1970 ?? journal?.closedAt
            let stratIDs = sig?.alignedStrategies.map(\.id)
                ?? ledger?.alignedStrategyIDs
                ?? outcome?.strategyIds
                ?? journal?.matchedStrategyIDs
                ?? [strategyId]

            items.append(StrategyTradeItem(
                fingerprint: fp,
                symbol: symbol,
                displayName: sig?.displayName ?? WatchlistDefaults.descriptor(for: symbol)?.displayName ?? symbol,
                marketClass: marketClass,
                timeframe: timeframe,
                direction: direction,
                category: category,
                confidencePercent: conf,
                levels: levels,
                status: status,
                netRMultiple: netR,
                dataProvider: provider,
                entryEpochSeconds: entryEpoch,
                exitEpochSeconds: exitEpoch,
                alignedStrategyIDs: stratIDs,
                sourceSignal: sig
            ))
        }

        // Append genuine journal-only fallback rows (never duplicating entries already matched above)
        for entry in trackedEntries where !entry.isLookaheadQuarantined && entry.matchedStrategyIDs.contains(strategyId) {
            let cKey = CanonicalSignalKey.make(for: entry)
            if matchedJournalIDs.contains(entry.id) || matchedCanonicalKeys.contains(cKey) || fingerprints.contains(entry.id) {
                continue
            }
            matchedJournalIDs.insert(entry.id)
            matchedCanonicalKeys.insert(cKey)

            guard !entry.symbol.isEmpty else { continue }
            let riskDist = abs(entry.entryPrice - entry.stopLoss)
            let r1Dist = abs(entry.target1 - entry.entryPrice)
            let r2Dist = abs(entry.target2 - entry.entryPrice)
            let safeMid = max(entry.entryPrice, 1e-9)
            let safeRisk = max(riskDist, 1e-9)
            let levels = TradeLevels(
                entryLow: entry.entryZoneLow,
                entryHigh: entry.entryZoneHigh,
                entryMid: entry.entryPrice,
                stopLoss: entry.stopLoss,
                tp1: entry.target1,
                tp2: entry.target2,
                riskPercent: (riskDist / safeMid) * 100.0,
                reward1Percent: (r1Dist / safeMid) * 100.0,
                reward2Percent: (r2Dist / safeMid) * 100.0,
                riskRewardRatio: r1Dist / safeRisk,
                tp2RiskRewardRatio: r2Dist / safeRisk,
                isTP2Enabled: entry.isTP2Enabled
            )

            let status: TradeLedgerStatus
            switch entry.status {
            case .winTP2: status = .tp2Win
            case .winTP1, .winTrackingTP2: status = .tp1Win
            case .loss: status = .slLoss
            case .expired: status = .expired
            case .live: status = .open
            case .pending: status = .pending
            }

            let category = CanonicalSignalKey.category(for: entry.section)
            if let activeFilter = filter {
                guard activeFilter.matchesCategory(category) else { continue }
                if activeFilter.minimumConfidencePercent > 0 && entry.score + 1e-6 < activeFilter.minimumConfidencePercent {
                    continue
                }
                if activeFilter.minimumRiskReward > 0 && levels.riskRewardRatio + 1e-6 < activeFilter.minimumRiskReward {
                    continue
                }
                let isLegacyImmediateFill = entry.forensics?.fillTriggerType == "legacy_immediate_fill"
                    || ((entry.status.isCountedWin || entry.status.isCountedLoss) && entry.filledAt == nil)
                if activeFilter.excludeLegacyImmediateFill && isLegacyImmediateFill {
                    continue
                }
                if status == .notFilled || status == .expired || status == .invalidated {
                    continue
                }
            }

            items.append(StrategyTradeItem(
                fingerprint: entry.id,
                symbol: entry.symbol,
                displayName: WatchlistDefaults.descriptor(for: entry.symbol)?.displayName ?? entry.symbol,
                marketClass: entry.assetClass,
                timeframe: entry.timeframe,
                direction: entry.direction,
                category: category,
                confidencePercent: entry.score,
                levels: levels,
                status: status,
                netRMultiple: entry.realizedR ?? 0.0,
                dataProvider: entry.forensics?.dataProvider ?? "Live Feed",
                entryEpochSeconds: entry.signalBarTimestamp + entry.timeframe.seconds,
                exitEpochSeconds: entry.closedAt,
                alignedStrategyIDs: entry.matchedStrategyIDs.isEmpty ? [strategyId] : entry.matchedStrategyIDs,
                sourceSignal: nil
            ))
        }

        return items.sorted { $0.entryEpochSeconds > $1.entryEpochSeconds }
    }

    // MARK: - Passive Outcome Evaluation & Replay Window Continuity

    /// Evaluates a single persisted signal against combined cached + fresh closed candles,
    /// building an entry-anchored replay window while refusing to regress earliest post-signal coverage on open trades.
    public nonisolated static func evaluateSingleOutcome(
        prior: TradeSignal,
        freshBars: [Candle],
        cachedBars: [Candle]
    ) -> (outcome: SignalOutcomeRecord, replaySave: ReplayCandleSaveInput?)? {
        let combinedBars: [Candle] = cachedBars.isEmpty
            ? freshBars
            : ConfluenceDataStore.deduplicateAndSortCandles(cachedBars + freshBars)
        let fillWindowSec = Double(PassiveOutcomeEvaluator.defaultFillWindowBars(for: prior.timeframe)) * prior.timeframe.seconds
        let maxContinuityGapSec: TimeInterval = (prior.marketClass == .crypto)
            ? fillWindowSec
            : max(fillWindowSec, 4.0 * 86_400.0)
        if let firstPost = combinedBars.first(where: { $0.openTimeEpochSeconds >= prior.barCloseEpochSeconds }),
           (firstPost.openTimeEpochSeconds - prior.barCloseEpochSeconds) > maxContinuityGapSec {
            return nil
        }
        let outcome = PassiveOutcomeEvaluator.evaluate(signal: prior, subsequentClosedCandles: combinedBars)
        guard outcome.status != .pending else { return nil }

        let mergedWindow = MarketDataCacheAndReplayService.buildReplayWindow(
            preEntryCandles: prior.recentCandles,
            subsequentCandles: combinedBars,
            entryEpochSeconds: prior.barCloseEpochSeconds,
            exitEpochSeconds: outcome.resolvedAtEpochSeconds,
            timeframe: prior.timeframe
        )
        let preserveExistingWindow: Bool = {
            guard outcome.status == .open, !cachedBars.isEmpty else { return false }
            let cachedFirstPost = cachedBars.first(where: { $0.closeTimeEpochSeconds > prior.barCloseEpochSeconds + 1.0 })?.openTimeEpochSeconds
            let newFirstPost = mergedWindow.first(where: { $0.closeTimeEpochSeconds > prior.barCloseEpochSeconds + 1.0 })?.openTimeEpochSeconds
            if let oldFirst = cachedFirstPost, let newFirst = newFirstPost, oldFirst < newFirst - 1.0 {
                return true
            }
            return false
        }()
        let replaySave: ReplayCandleSaveInput? = preserveExistingWindow ? nil : ReplayCandleSaveInput(
            fingerprint: prior.fingerprint,
            symbol: prior.symbol,
            timeframe: prior.timeframe,
            providerName: prior.dataProvider,
            candles: mergedWindow
        )
        return (outcome, replaySave)
    }

    public func evaluatePersistedOutcomesSync(
        store: ConfluenceDataStore,
        sanitizedClosedBySymbol: [String: [Candle]],
        entryTimeframe: Timeframe
    ) {
        let existingById = Dictionary(
            store.fetchOutcomeRecords().map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for prior in store.fetchAllSignals(includeDismissed: true) where prior.levels != nil {
            if let existing = existingById[prior.fingerprint], existing.isTerminal { continue }
            guard prior.timeframe == entryTimeframe,
                  let freshBars = sanitizedClosedBySymbol[prior.symbol], !freshBars.isEmpty
            else { continue }
            let cachedBars = store.fetchReplayCandles(fingerprint: prior.fingerprint)?.candles ?? []
            guard let evaluated = Self.evaluateSingleOutcome(prior: prior, freshBars: freshBars, cachedBars: cachedBars) else { continue }
            store.updateOutcome(evaluated.outcome)
            if let replay = evaluated.replaySave {
                store.saveReplayCandles(
                    fingerprint: replay.fingerprint,
                    symbol: replay.symbol,
                    timeframe: replay.timeframe,
                    providerName: replay.providerName,
                    candles: replay.candles
                )
            }
        }
    }

    public func evaluatePersistedOutcomesAsync(
        store: ConfluenceDataStore,
        candlesByTimeframe: [Timeframe: [String: [Candle]]]
    ) async {
        let existingById = Dictionary(
            (await store.fetchOutcomeRecordsAsync()).map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let persisted = await store.fetchAllSignalsAsync(includeDismissed: true)
        var outcomesToSave: [SignalOutcomeRecord] = []
        var replaySaves: [ReplayCandleSaveInput] = []

        for prior in persisted where prior.levels != nil {
            if let existing = existingById[prior.fingerprint], existing.isTerminal { continue }
            guard let freshBars = candlesByTimeframe[prior.timeframe]?[prior.symbol], !freshBars.isEmpty else { continue }
            let cachedBars = (await store.fetchReplayCandlesAsync(fingerprint: prior.fingerprint))?.candles ?? []
            guard let evaluated = Self.evaluateSingleOutcome(prior: prior, freshBars: freshBars, cachedBars: cachedBars) else { continue }
            outcomesToSave.append(evaluated.outcome)
            if let replay = evaluated.replaySave {
                replaySaves.append(replay)
            }
        }
        if !outcomesToSave.isEmpty || !replaySaves.isEmpty {
            _ = await store.updateOutcomesAndReplayCandlesAsync(outcomes: outcomesToSave, replaySaves: replaySaves)
        }
    }

    public func collectOpenTimeframeKeys(
        store: ConfluenceDataStore,
        journalEntries: [TrackedJournalTrade],
        excludingPrimaryTF primaryTF: Timeframe
    ) async -> Set<SymbolTimeframeKey> {
        var keys = Set<SymbolTimeframeKey>()
        for entry in journalEntries where !entry.isLookaheadQuarantined && entry.status.isOpen && entry.timeframe != primaryTF {
            keys.insert(SymbolTimeframeKey(symbol: entry.symbol, timeframe: entry.timeframe))
        }
        let existingById = Dictionary(
            (await store.fetchOutcomeRecordsAsync()).map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for prior in await store.fetchAllSignalsAsync(includeDismissed: true) where prior.levels != nil && prior.timeframe != primaryTF {
            if let existing = existingById[prior.fingerprint], existing.isTerminal { continue }
            keys.insert(SymbolTimeframeKey(symbol: prior.symbol, timeframe: prior.timeframe))
        }
        return keys
    }

    /// Collects every open `(symbol, timeframe)` pair across BOTH automatic journal entries and unresolved
    /// passive outcome signals (including the active primary timeframe) for the MTF reconciliation watchdog.
    public func collectAllOpenTimeframeKeys(
        store: ConfluenceDataStore,
        journalEntries: [TrackedJournalTrade]
    ) async -> Set<SymbolTimeframeKey> {
        var keys = Set<SymbolTimeframeKey>()
        for entry in journalEntries where !entry.isLookaheadQuarantined && entry.status.isOpen {
            keys.insert(SymbolTimeframeKey(symbol: entry.symbol, timeframe: entry.timeframe))
        }
        let existingById = Dictionary(
            (await store.fetchOutcomeRecordsAsync()).map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        for prior in await store.fetchAllSignalsAsync(includeDismissed: true) where prior.levels != nil {
            if let existing = existingById[prior.fingerprint], existing.isTerminal { continue }
            keys.insert(SymbolTimeframeKey(symbol: prior.symbol, timeframe: prior.timeframe))
        }
        return keys
    }
}
