import Foundation

// MARK: - Automatic 3-Section Journal Types

public enum JournalSection: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case strongSignals = "strong_signals"
    case weakAndFiltered = "weak_and_filtered"
    case trapAlerts = "trap_alerts"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .strongSignals: return "Strong Signals"
        case .weakAndFiltered: return "Weak & Filtered"
        case .trapAlerts: return "Trap Alerts"
        }
    }
}

public enum JournalTradeStatus: String, Codable, Sendable, CaseIterable, Hashable {
    case pending = "pending"
    case live = "live"
    case winTrackingTP2 = "win_tracking_tp2"
    case winTP1 = "win_tp1"
    case winTP2 = "win_tp2"
    case loss = "loss"
    case expired = "expired"

    public var isOpen: Bool {
        self == .pending || self == .live || self == .winTrackingTP2
    }

    public var isClosed: Bool {
        !isOpen
    }

    public var isCountedWin: Bool {
        self == .winTrackingTP2 || self == .winTP1 || self == .winTP2
    }

    public var isCountedLoss: Bool {
        self == .loss
    }

    public var isExcludedFromWinRate: Bool {
        self == .pending || self == .live || self == .expired
    }

    public var badgeLabel: String {
        switch self {
        case .pending: return "PENDING"
        case .live: return "LIVE"
        case .winTrackingTP2: return "WIN · TP1 → TP2"
        case .winTP1: return "WIN (TP1)"
        case .winTP2: return "WIN (TP2)"
        case .loss: return "LOSS"
        case .expired: return "EXPIRED"
        }
    }
}

public struct StrategyVote: Codable, Sendable, Equatable, Hashable {
    public let strategyID: String
    public let pillar: String
    public let vote: String
    public let weight: Double
    public let detail: String

    public init(strategyID: String, pillar: String, vote: String, weight: Double, detail: String) {
        self.strategyID = strategyID
        self.pillar = pillar
        self.vote = vote
        self.weight = weight
        self.detail = detail
    }
}

/// Versioned forensic payload stored inside `TrackedSignalJournalEntry.forensicsJSON` so all
/// causal quarantine, slippage, provenance, excursion, and strategy vote metadata persists
/// cleanly across app restarts with strictly additive SwiftData schema impact.
public struct JournalForensicsPayload: Codable, Sendable, Equatable, Hashable {
    public static let currentVersion = 1

    public var schemaVersion: Int
    public var quarantineReason: String?
    public var canonicalKey: String?
    public var trapKey: String?
    public var dataProvider: String?
    public var regime: MarketRegime?
    public var killzone: KillzoneSession?
    public var htfBias: TradeDirection?
    public var fillSlippageR: Double?
    public var frictionCostR: Double?
    public var signalRationale: String?
    public var confirmingStrategies: [String]
    public var opposingStrategies: [String]
    public var strategyVotes: [StrategyVote]
    public var rejectionDetails: [String]
    public var suppressedReasons: [String]
    public var trapVetoKey: String?
    public var fillTriggerType: String?
    public var fillCandleTimestamp: TimeInterval?
    public var mfeR: Double?
    public var maeR: Double?
    public var barsHeld: Int
    public var exitTriggerType: String?
    public var exitCandleTimestamp: TimeInterval?
    public var exitCandleOHLC: String?
    public var exitReason: String?
    public var touchedByLiveTick: Bool?
    public var runnerBarsElapsed: Int?
    public var pendingBarsElapsed: Int?
    public var origin: SignalOrigin?
    public var signalBarCloseEpochSeconds: TimeInterval?
    public var nearbyMacroEvents: [String]?
    public var nearbyNewsHeadlines: [String]?

    public init(
        schemaVersion: Int = Self.currentVersion,
        quarantineReason: String? = nil,
        canonicalKey: String? = nil,
        trapKey: String? = nil,
        dataProvider: String? = nil,
        regime: MarketRegime? = nil,
        killzone: KillzoneSession? = nil,
        htfBias: TradeDirection? = nil,
        fillSlippageR: Double? = nil,
        frictionCostR: Double? = nil,
        signalRationale: String? = nil,
        confirmingStrategies: [String] = [],
        opposingStrategies: [String] = [],
        strategyVotes: [StrategyVote] = [],
        rejectionDetails: [String] = [],
        suppressedReasons: [String] = [],
        trapVetoKey: String? = nil,
        fillTriggerType: String? = nil,
        fillCandleTimestamp: TimeInterval? = nil,
        mfeR: Double? = nil,
        maeR: Double? = nil,
        barsHeld: Int = 0,
        exitTriggerType: String? = nil,
        exitCandleTimestamp: TimeInterval? = nil,
        exitCandleOHLC: String? = nil,
        exitReason: String? = nil,
        touchedByLiveTick: Bool? = nil,
        runnerBarsElapsed: Int? = nil,
        pendingBarsElapsed: Int? = nil,
        origin: SignalOrigin? = nil,
        signalBarCloseEpochSeconds: TimeInterval? = nil,
        nearbyMacroEvents: [String]? = nil,
        nearbyNewsHeadlines: [String]? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.quarantineReason = quarantineReason
        self.canonicalKey = canonicalKey
        self.trapKey = trapKey
        self.dataProvider = dataProvider
        self.regime = regime
        self.killzone = killzone
        self.htfBias = htfBias
        self.fillSlippageR = fillSlippageR
        self.frictionCostR = frictionCostR
        self.signalRationale = signalRationale
        self.confirmingStrategies = confirmingStrategies
        self.opposingStrategies = opposingStrategies
        self.strategyVotes = strategyVotes
        self.rejectionDetails = rejectionDetails
        self.suppressedReasons = suppressedReasons
        self.trapVetoKey = trapVetoKey
        self.fillTriggerType = fillTriggerType
        self.fillCandleTimestamp = fillCandleTimestamp
        self.mfeR = mfeR
        self.maeR = maeR
        self.barsHeld = barsHeld
        self.exitTriggerType = exitTriggerType
        self.exitCandleTimestamp = exitCandleTimestamp
        self.exitCandleOHLC = exitCandleOHLC
        self.exitReason = exitReason
        self.touchedByLiveTick = touchedByLiveTick
        self.runnerBarsElapsed = runnerBarsElapsed
        self.pendingBarsElapsed = pendingBarsElapsed
        self.origin = origin
        self.signalBarCloseEpochSeconds = signalBarCloseEpochSeconds
        self.nearbyMacroEvents = nearbyMacroEvents
        self.nearbyNewsHeadlines = nearbyNewsHeadlines
    }

    enum CodingKeys: String, CodingKey {
        case schemaVersion, quarantineReason, canonicalKey, trapKey
        case dataProvider, regime, killzone, htfBias
        case fillSlippageR, frictionCostR
        case signalRationale, confirmingStrategies, opposingStrategies, strategyVotes
        case rejectionDetails, suppressedReasons, trapVetoKey
        case fillTriggerType, fillCandleTimestamp
        case mfeR, maeR, barsHeld
        case exitTriggerType, exitCandleTimestamp, exitCandleOHLC, exitReason
        case touchedByLiveTick, runnerBarsElapsed, pendingBarsElapsed
        case origin, signalBarCloseEpochSeconds
        case nearbyMacroEvents, nearbyNewsHeadlines
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = (try? c.decodeIfPresent(Int.self, forKey: .schemaVersion)) ?? Self.currentVersion
        quarantineReason = try c.decodeIfPresent(String.self, forKey: .quarantineReason)
        canonicalKey = try c.decodeIfPresent(String.self, forKey: .canonicalKey)
        trapKey = try c.decodeIfPresent(String.self, forKey: .trapKey)
        dataProvider = try c.decodeIfPresent(String.self, forKey: .dataProvider)
        regime = try c.decodeIfPresent(MarketRegime.self, forKey: .regime)
        killzone = try c.decodeIfPresent(KillzoneSession.self, forKey: .killzone)
        htfBias = try c.decodeIfPresent(TradeDirection.self, forKey: .htfBias)
        fillSlippageR = try c.decodeIfPresent(Double.self, forKey: .fillSlippageR)
        frictionCostR = try c.decodeIfPresent(Double.self, forKey: .frictionCostR)
        signalRationale = try c.decodeIfPresent(String.self, forKey: .signalRationale)
        confirmingStrategies = (try? c.decodeIfPresent([String].self, forKey: .confirmingStrategies)) ?? []
        opposingStrategies = (try? c.decodeIfPresent([String].self, forKey: .opposingStrategies)) ?? []
        strategyVotes = (try? c.decodeIfPresent([StrategyVote].self, forKey: .strategyVotes)) ?? []
        rejectionDetails = (try? c.decodeIfPresent([String].self, forKey: .rejectionDetails)) ?? []
        suppressedReasons = (try? c.decodeIfPresent([String].self, forKey: .suppressedReasons)) ?? []
        trapVetoKey = try c.decodeIfPresent(String.self, forKey: .trapVetoKey)
        fillTriggerType = try c.decodeIfPresent(String.self, forKey: .fillTriggerType)
        fillCandleTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .fillCandleTimestamp)
        mfeR = try c.decodeIfPresent(Double.self, forKey: .mfeR)
        maeR = try c.decodeIfPresent(Double.self, forKey: .maeR)
        barsHeld = (try? c.decodeIfPresent(Int.self, forKey: .barsHeld)) ?? 0
        exitTriggerType = try c.decodeIfPresent(String.self, forKey: .exitTriggerType)
        exitCandleTimestamp = try c.decodeIfPresent(TimeInterval.self, forKey: .exitCandleTimestamp)
        exitCandleOHLC = try c.decodeIfPresent(String.self, forKey: .exitCandleOHLC)
        exitReason = try c.decodeIfPresent(String.self, forKey: .exitReason)
        touchedByLiveTick = try c.decodeIfPresent(Bool.self, forKey: .touchedByLiveTick)
        runnerBarsElapsed = try c.decodeIfPresent(Int.self, forKey: .runnerBarsElapsed)
        pendingBarsElapsed = try c.decodeIfPresent(Int.self, forKey: .pendingBarsElapsed)
        origin = try c.decodeIfPresent(SignalOrigin.self, forKey: .origin)
        signalBarCloseEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .signalBarCloseEpochSeconds)
        nearbyMacroEvents = try c.decodeIfPresent([String].self, forKey: .nearbyMacroEvents)
        nearbyNewsHeadlines = try c.decodeIfPresent([String].self, forKey: .nearbyNewsHeadlines)
    }
}

public struct TrackedJournalTrade: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String
    public var symbol: String
    public var assetClass: MarketClass
    public var timeframe: Timeframe
    public var direction: TradeDirection
    public var section: JournalSection
    public var status: JournalTradeStatus
    public var score: Double
    public var signalBarTimestamp: TimeInterval
    public var entryZoneLow: Double
    public var entryZoneHigh: Double
    public var entryPrice: Double
    public var fillPrice: Double?
    public var stopLoss: Double
    public var target1: Double
    public var target2: Double
    public var isTP2Enabled: Bool
    public var currentPrice: Double
    public var livePnLPercent: Double
    public var liveRMultiple: Double
    public var realizedR: Double?
    public var isWinLocked: Bool
    public var activeStrategyProfileKey: String
    public var orderFlowStatus: String
    public var orderFlowSummary: ChartOrderFlowSummary?
    public var orderFlowCapturedAt: TimeInterval?
    public var createdAt: TimeInterval
    public var filledAt: TimeInterval?
    public var tp1HitAt: TimeInterval?
    public var closedAt: TimeInterval?
    public var lastEvaluatedAt: TimeInterval
    public var filterReason: String?
    public var matchedStrategyIDs: [String]

    // v2.1 Causal Quarantine, Bounded Fill Slippage & Forensics (all backward-compatible via decodeIfPresent)
    public var isLookaheadQuarantined: Bool
    public var quarantineReason: String?
    public var canonicalKey: String?
    public var trapKey: String?
    public var fillSlippageR: Double?
    public var forensics: JournalForensicsPayload?
    public var origin: SignalOrigin

    public init(
        id: String = UUID().uuidString,
        symbol: String,
        assetClass: MarketClass,
        timeframe: Timeframe,
        direction: TradeDirection,
        section: JournalSection,
        status: JournalTradeStatus,
        score: Double,
        signalBarTimestamp: TimeInterval,
        entryZoneLow: Double,
        entryZoneHigh: Double,
        entryPrice: Double,
        fillPrice: Double? = nil,
        stopLoss: Double,
        target1: Double,
        target2: Double,
        isTP2Enabled: Bool = true,
        currentPrice: Double,
        livePnLPercent: Double = 0.0,
        liveRMultiple: Double = 0.0,
        realizedR: Double? = nil,
        isWinLocked: Bool = false,
        activeStrategyProfileKey: String = "",
        orderFlowStatus: String = "off",
        orderFlowSummary: ChartOrderFlowSummary? = nil,
        orderFlowCapturedAt: TimeInterval? = nil,
        createdAt: TimeInterval,
        filledAt: TimeInterval? = nil,
        tp1HitAt: TimeInterval? = nil,
        closedAt: TimeInterval? = nil,
        lastEvaluatedAt: TimeInterval? = nil,
        filterReason: String? = nil,
        matchedStrategyIDs: [String] = [],
        isLookaheadQuarantined: Bool = false,
        quarantineReason: String? = nil,
        canonicalKey: String? = nil,
        trapKey: String? = nil,
        fillSlippageR: Double? = nil,
        forensics: JournalForensicsPayload? = nil,
        origin: SignalOrigin? = nil
    ) {
        self.id = id
        self.symbol = symbol
        self.assetClass = assetClass
        self.timeframe = timeframe
        self.direction = direction
        self.section = section
        self.status = status
        self.score = score
        self.signalBarTimestamp = signalBarTimestamp
        self.entryZoneLow = min(entryZoneLow, entryZoneHigh)
        self.entryZoneHigh = max(entryZoneLow, entryZoneHigh)
        self.entryPrice = entryPrice
        self.fillPrice = fillPrice
        self.stopLoss = stopLoss
        self.target1 = target1
        self.target2 = target2
        self.isTP2Enabled = isTP2Enabled
        self.currentPrice = currentPrice
        self.livePnLPercent = livePnLPercent
        self.liveRMultiple = liveRMultiple
        self.realizedR = realizedR
        self.isWinLocked = isWinLocked
        self.activeStrategyProfileKey = activeStrategyProfileKey
        self.orderFlowStatus = orderFlowStatus
        self.orderFlowSummary = (assetClass == .crypto) ? orderFlowSummary : nil
        self.orderFlowCapturedAt = (assetClass == .crypto) ? orderFlowCapturedAt : nil
        self.createdAt = createdAt
        self.filledAt = filledAt
        self.tp1HitAt = tp1HitAt
        self.closedAt = closedAt
        self.lastEvaluatedAt = lastEvaluatedAt ?? createdAt
        self.filterReason = filterReason
        self.matchedStrategyIDs = matchedStrategyIDs
        self.isLookaheadQuarantined = isLookaheadQuarantined
        self.quarantineReason = quarantineReason ?? forensics?.quarantineReason
        self.canonicalKey = canonicalKey ?? forensics?.canonicalKey
        self.trapKey = trapKey ?? forensics?.trapKey
        self.fillSlippageR = fillSlippageR ?? forensics?.fillSlippageR
        self.forensics = forensics
        self.origin = origin ?? forensics?.origin ?? .scanner
    }

    enum CodingKeys: String, CodingKey {
        case id, symbol, assetClass, timeframe, direction, section, status, score
        case signalBarTimestamp, entryZoneLow, entryZoneHigh, entryPrice, fillPrice
        case stopLoss, target1, target2, isTP2Enabled, currentPrice
        case livePnLPercent, liveRMultiple, realizedR, isWinLocked
        case activeStrategyProfileKey, orderFlowStatus, orderFlowSummary, orderFlowCapturedAt
        case createdAt, filledAt, tp1HitAt, closedAt, lastEvaluatedAt
        case filterReason, matchedStrategyIDs
        case isLookaheadQuarantined, quarantineReason, canonicalKey, trapKey, fillSlippageR, forensics, origin
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        symbol = try c.decode(String.self, forKey: .symbol)
        assetClass = try c.decode(MarketClass.self, forKey: .assetClass)
        timeframe = try c.decode(Timeframe.self, forKey: .timeframe)
        direction = try c.decode(TradeDirection.self, forKey: .direction)
        section = try c.decode(JournalSection.self, forKey: .section)
        status = try c.decode(JournalTradeStatus.self, forKey: .status)
        score = try c.decode(Double.self, forKey: .score)
        signalBarTimestamp = try c.decode(TimeInterval.self, forKey: .signalBarTimestamp)
        let rawLow = try c.decode(Double.self, forKey: .entryZoneLow)
        let rawHigh = try c.decode(Double.self, forKey: .entryZoneHigh)
        entryZoneLow = min(rawLow, rawHigh)
        entryZoneHigh = max(rawLow, rawHigh)
        entryPrice = try c.decode(Double.self, forKey: .entryPrice)
        fillPrice = try c.decodeIfPresent(Double.self, forKey: .fillPrice)
        stopLoss = try c.decode(Double.self, forKey: .stopLoss)
        target1 = try c.decode(Double.self, forKey: .target1)
        target2 = try c.decode(Double.self, forKey: .target2)
        isTP2Enabled = (try? c.decodeIfPresent(Bool.self, forKey: .isTP2Enabled)) ?? true
        currentPrice = try c.decode(Double.self, forKey: .currentPrice)
        livePnLPercent = (try? c.decodeIfPresent(Double.self, forKey: .livePnLPercent)) ?? 0.0
        liveRMultiple = (try? c.decodeIfPresent(Double.self, forKey: .liveRMultiple)) ?? 0.0
        realizedR = try c.decodeIfPresent(Double.self, forKey: .realizedR)
        isWinLocked = (try? c.decodeIfPresent(Bool.self, forKey: .isWinLocked)) ?? false
        activeStrategyProfileKey = (try? c.decodeIfPresent(String.self, forKey: .activeStrategyProfileKey)) ?? ""
        orderFlowStatus = (try? c.decodeIfPresent(String.self, forKey: .orderFlowStatus)) ?? "off"
        let decodedOF = try c.decodeIfPresent(ChartOrderFlowSummary.self, forKey: .orderFlowSummary)
        let decodedOFCaptured = try c.decodeIfPresent(TimeInterval.self, forKey: .orderFlowCapturedAt)
        orderFlowSummary = (assetClass == .crypto) ? decodedOF : nil
        orderFlowCapturedAt = (assetClass == .crypto) ? decodedOFCaptured : nil
        createdAt = try c.decode(TimeInterval.self, forKey: .createdAt)
        filledAt = try c.decodeIfPresent(TimeInterval.self, forKey: .filledAt)
        tp1HitAt = try c.decodeIfPresent(TimeInterval.self, forKey: .tp1HitAt)
        closedAt = try c.decodeIfPresent(TimeInterval.self, forKey: .closedAt)
        lastEvaluatedAt = (try? c.decodeIfPresent(TimeInterval.self, forKey: .lastEvaluatedAt)) ?? createdAt
        filterReason = try c.decodeIfPresent(String.self, forKey: .filterReason)
        matchedStrategyIDs = (try? c.decodeIfPresent([String].self, forKey: .matchedStrategyIDs)) ?? []
        isLookaheadQuarantined = (try? c.decodeIfPresent(Bool.self, forKey: .isLookaheadQuarantined)) ?? false
        let decodedForensics = try c.decodeIfPresent(JournalForensicsPayload.self, forKey: .forensics)
        forensics = decodedForensics
        quarantineReason = (try? c.decodeIfPresent(String.self, forKey: .quarantineReason)) ?? decodedForensics?.quarantineReason
        canonicalKey = (try? c.decodeIfPresent(String.self, forKey: .canonicalKey)) ?? decodedForensics?.canonicalKey
        trapKey = (try? c.decodeIfPresent(String.self, forKey: .trapKey)) ?? decodedForensics?.trapKey
        fillSlippageR = (try? c.decodeIfPresent(Double.self, forKey: .fillSlippageR)) ?? decodedForensics?.fillSlippageR
        origin = (try? c.decodeIfPresent(SignalOrigin.self, forKey: .origin)) ?? decodedForensics?.origin ?? .scanner
    }

    public var anchorEntryPrice: Double {
        if let fp = fillPrice, fp.isFinite, fp > 0 { return fp }
        return entryPrice
    }

    public var hasDistinctTP2: Bool {
        guard isTP2Enabled, target2.isFinite, target1.isFinite else { return false }
        let tol = max(abs(entryPrice) * 1e-9, Double.leastNormalMagnitude)
        if direction == .long {
            return target2 > target1 + tol
        } else if direction == .short {
            return target2 < target1 - tol
        }
        return false
    }

    public var effectiveStrategyProfileKey: String {
        ActiveStrategyProfile.normalizedKey(activeStrategyProfileKey)
    }

    public var effectiveCanonicalKey: String {
        CanonicalSignalKey.make(for: self)
    }

    /// Best known R-multiple for stats aggregation (realized R when locked/closed, else -1 for loss or live R).
    public var effectiveRMultiple: Double {
        if let r = realizedR, r.isFinite { return r }
        if status == .loss { return -1.0 }
        return liveRMultiple.isFinite ? liveRMultiple : 0.0
    }

    /// True when this trade's fill or resolution was triggered by an unclosed live tick (`live_tick_*`)
    /// rather than strictly closed candles. Excluded from closed-candle `PassiveOutcomeEvaluator` and
    /// `ConfidenceCalibrator` statistics so live ticks never contaminate Win Rate or Brier calibration.
    public var isLiveTickDrivenResolution: Bool {
        if forensics?.touchedByLiveTick == true { return true }
        let fillTrigger = forensics?.fillTriggerType ?? ""
        let exitTrigger = forensics?.exitTriggerType ?? ""
        return fillTrigger.hasPrefix("live_tick_") || exitTrigger.hasPrefix("live_tick_")
    }

    /// Consolidated `JournalForensicsPayload` reflecting current trade metadata for SwiftData persistence.
    public func resolvedForensicsPayload() -> JournalForensicsPayload {
        var payload = forensics ?? JournalForensicsPayload()
        payload.quarantineReason = quarantineReason ?? payload.quarantineReason
        payload.canonicalKey = canonicalKey ?? effectiveCanonicalKey
        payload.trapKey = trapKey ?? payload.trapKey
        payload.fillSlippageR = fillSlippageR ?? payload.fillSlippageR
        payload.origin = origin
        if payload.frictionCostR == nil {
            payload.frictionCostR = EntryFillPolicy.roundTripCostR(
                entryPrice: entryPrice,
                stopLoss: stopLoss,
                roundTripCostBps: assetClass.defaultRoundTripCostBps
            )
        }
        return payload
    }
}

// MARK: - Deterministic Automatic Signal Journal State Machine

public enum SignalJournalEngine {
    /// Timeframe-aware entry-zone pending expiration window aligned 1:1 with `PassiveOutcomeEvaluator.defaultFillWindowBars`.
    public static func pendingExpirySeconds(for timeframe: Timeframe) -> TimeInterval {
        Double(PassiveOutcomeEvaluator.defaultFillWindowBars(for: timeframe)) * timeframe.seconds
    }

    /// Runner expiration window after TP1 is locked (2× the pending expiry window).
    public static func tp2RunnerExpirySeconds(for timeframe: Timeframe) -> TimeInterval {
        2.0 * pendingExpirySeconds(for: timeframe)
    }

    /// Validates causal timestamp ordering before every store write (fail-closed persistence invariant).
    /// - Returns `nil` when valid, or a descriptive violation reason string when invalid.
    public static func validateTimestampInvariants(_ trade: TrackedJournalTrade) -> String? {
        guard trade.createdAt.isFinite, trade.signalBarTimestamp.isFinite else {
            return "Non-finite timestamp on \(trade.id)"
        }
        let nextBarOpen = CanonicalSignalKey.resolvedBarCloseEpoch(for: trade)
        if let filledAt = trade.filledAt {
            guard filledAt.isFinite else { return "Non-finite filledAt on \(trade.id)" }
            let withinCreatedTolerance = filledAt + 1.0 >= trade.createdAt
            let legitimateClosedBarFill = (filledAt + 1.0 >= nextBarOpen) && ((trade.createdAt - filledAt) <= trade.timeframe.seconds + 1.0)
            if !withinCreatedTolerance && !legitimateClosedBarFill {
                return "filledAt (\(Int(filledAt))) precedes createdAt (\(Int(trade.createdAt))) beyond tolerance on \(trade.id)"
            }
        }
        if let closedAt = trade.closedAt {
            guard closedAt.isFinite else { return "Non-finite closedAt on \(trade.id)" }
            let floor = max(trade.createdAt, trade.filledAt ?? trade.createdAt)
            if closedAt + 1.0 < floor {
                return "closedAt (\(Int(closedAt))) precedes max(createdAt, filledAt) (\(Int(floor))) on \(trade.id)"
            }
        }
        return nil
    }

    /// Identifies historical lookahead/inverted `.trapAlerts` rows for the one-time quarantine migration
    /// (`journal_migration_v2_quarantine_lookahead`).
    public static func detectLookaheadQuarantineReason(_ trade: TrackedJournalTrade) -> String? {
        if let inv = validateTimestampInvariants(trade) {
            return inv
        }
        if trade.section == .trapAlerts {
            let lag = trade.createdAt - trade.signalBarTimestamp
            if lag > 2.0 * trade.timeframe.seconds {
                return "Stale lookahead trap capture (lag \(Int(lag))s > 2x \(trade.timeframe.rawValue))"
            }
        }
        return nil
    }

    /// Creates a tracked automatic journal entry from a `TradeSignal`.
    /// - Rejects `.neutral` direction, invalid levels, and any setup already past the bounded entry band
    ///   (`.invalidatedPreEntry`, including `alreadyStoppedOut` falling knives — NEVER logs an instant `.loss`).
    public static func createEntry(
        from signal: TradeSignal,
        section: JournalSection,
        currentPrice: Double,
        now: TimeInterval,
        filterReason: String? = nil
    ) -> TrackedJournalTrade? {
        guard signal.direction == .long || signal.direction == .short,
              let lv = signal.levels,
              lv.entryLow.isFinite, lv.entryHigh.isFinite, lv.entryMid.isFinite,
              lv.stopLoss.isFinite, lv.tp1.isFinite, lv.tp2.isFinite,
              lv.entryLow > 0, lv.entryHigh > 0, lv.entryMid > 0,
              lv.stopLoss > 0, lv.tp1 > 0
        else { return nil }

        let orderedLow = min(lv.entryLow, lv.entryHigh)
        let orderedHigh = max(lv.entryLow, lv.entryHigh)
        let validGeometry: Bool = (signal.direction == .long)
            ? (lv.stopLoss < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.tp1 && lv.stopLoss < lv.entryMid && lv.entryMid < lv.tp1)
            : (lv.tp1 < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.stopLoss && lv.tp1 < lv.entryMid && lv.entryMid < lv.stopLoss)
        guard validGeometry else { return nil }

        let riskDist = abs(lv.entryMid - lv.stopLoss)
        guard riskDist.isFinite, riskDist > max(lv.entryMid * 1e-12, Double.leastNormalMagnitude) else {
            return nil
        }

        let safeCurrent = (currentPrice.isFinite && currentPrice > 0)
            ? currentPrice
            : (signal.recentCandles.last?.close ?? lv.entryMid)

        let signalBarTs: TimeInterval = {
            if let lastOpen = signal.recentCandles.last?.openTimeEpochSeconds, lastOpen.isFinite, lastOpen > 0 {
                return lastOpen
            }
            return max(0, signal.barCloseEpochSeconds - signal.timeframe.seconds)
        }()

        // Bounded two-sided EntryFillPolicy: reject alreadyStoppedOut & falling knives at creation
        let fillDecision = EntryFillPolicy.evaluateTick(
            price: safeCurrent,
            direction: signal.direction,
            entryZoneLow: orderedLow,
            entryZoneHigh: orderedHigh,
            entryPrice: lv.entryMid,
            stopLoss: lv.stopLoss
        )
        let initialStatus: JournalTradeStatus
        let fillPrice: Double?
        let filledAt: TimeInterval?
        let fillSlippageR: Double?
        let fillTriggerType: String?

        switch fillDecision {
        case .invalidatedPreEntry:
            return nil
        case .fill(let price, let slippageR):
            initialStatus = .live
            fillPrice = price
            filledAt = now
            fillSlippageR = slippageR
            fillTriggerType = "immediate_zone_fill"
        case .pending:
            initialStatus = .pending
            fillPrice = nil
            filledAt = nil
            fillSlippageR = nil
            fillTriggerType = nil
        }

        // Anchor directly to signal.barCloseEpochSeconds to match CanonicalSignalKey.make(for: signal)
        // even on NYSE 13:00 ET early-close bars where (close - open) != timeframe.seconds.
        let closedBarEpoch: TimeInterval = (signal.barCloseEpochSeconds.isFinite && signal.barCloseEpochSeconds > 0)
            ? signal.barCloseEpochSeconds
            : (signalBarTs + signal.timeframe.seconds)
        let canonical = CanonicalSignalKey.make(
            symbol: signal.symbol,
            timeframe: signal.timeframe,
            section: section,
            direction: signal.direction,
            closedBarEpochSeconds: closedBarEpoch
        )
        let ofCaptured: TimeInterval? = (signal.marketClass == .crypto && signal.orderFlowSummary != nil)
            ? (signal.orderFlowSummary?.capturedAtEpochSeconds ?? now)
            : nil

        let resolvedFilterReason: String? = {
            if let explicit = filterReason, !explicit.isEmpty { return explicit }
            if section == .weakAndFiltered {
                return signal.rejectionReasons.first
            }
            return nil
        }()

        let costR = EntryFillPolicy.roundTripCostR(
            entryPrice: lv.entryMid,
            stopLoss: lv.stopLoss,
            roundTripCostBps: signal.marketClass.defaultRoundTripCostBps
        )
        let trapKey: String? = {
            guard section == .trapAlerts,
                  let td = signal.trapDirection,
                  let matchingTrap = signal.overlays.traps.last(where: { $0.direction == td && $0.isActionable })
            else { return nil }
            return "\(matchingTrap.symbol)|\(signal.timeframe.rawValue)|\(matchingTrap.direction.rawValue)|\(Int(matchingTrap.triggerEpochSeconds))"
        }()

        let trapVetoKey: String? = {
            guard let opposingTrap = signal.overlays.traps.last(where: {
                $0.isActionable && $0.direction.institutionalDirection == signal.direction.opposite
            }) else { return nil }
            return "\(opposingTrap.symbol)|\(signal.timeframe.rawValue)|\(opposingTrap.direction.rawValue)|\(Int(opposingTrap.triggerEpochSeconds))"
        }()

        let confirmingIDs = signal.alignedStrategies.map(\.id)
        let confirmingIDSet = Set(confirmingIDs.map { $0.lowercased() })
        let opposingModules = (signal.strengthBreakdown?.moduleContributions ?? []).filter {
            $0.isActive && $0.rawScore < 0 && !confirmingIDSet.contains($0.id.lowercased())
        }
        let opposingIDs = opposingModules.map(\.id)

        var strategyVotes: [StrategyVote] = signal.alignedStrategies.map { c in
            StrategyVote(
                strategyID: c.id,
                pillar: c.pillar.rawValue,
                vote: "confirm",
                weight: c.weight,
                detail: c.detail
            )
        }
        for mod in opposingModules {
            let pillarName = StrategyID(contributionId: mod.id)?.pillar.rawValue ?? "orderFlow"
            strategyVotes.append(StrategyVote(
                strategyID: mod.id,
                pillar: pillarName,
                vote: "oppose",
                weight: mod.effectiveWeight,
                detail: "\(mod.displayName) opposes setup (score \(String(format: "%.2f", mod.rawScore)))"
            ))
        }

        let narrativeSummary = (signal.narrative ?? SignalNarrativeBuilder.build(for: signal)).summary
        var suppressedList: [String] = []
        if section == .weakAndFiltered {
            suppressedList = signal.rejectionReasons
            if let reason = resolvedFilterReason, !suppressedList.contains(reason) {
                suppressedList.append(reason)
            }
        }

        let forensics = JournalForensicsPayload(
            canonicalKey: canonical,
            trapKey: trapKey,
            dataProvider: signal.dataProvider,
            regime: signal.regime,
            killzone: signal.killzone,
            htfBias: signal.htfBias,
            fillSlippageR: fillSlippageR,
            frictionCostR: costR,
            signalRationale: narrativeSummary,
            confirmingStrategies: confirmingIDs,
            opposingStrategies: opposingIDs,
            strategyVotes: strategyVotes,
            rejectionDetails: signal.rejectionReasons,
            suppressedReasons: suppressedList,
            trapVetoKey: trapVetoKey,
            fillTriggerType: fillTriggerType,
            fillCandleTimestamp: filledAt,
            origin: signal.origin,
            signalBarCloseEpochSeconds: closedBarEpoch
        )

        return TrackedJournalTrade(
            id: canonical,
            symbol: signal.symbol,
            assetClass: signal.marketClass,
            timeframe: signal.timeframe,
            direction: signal.direction,
            section: section,
            status: initialStatus,
            score: signal.confidencePercent,
            signalBarTimestamp: signalBarTs,
            entryZoneLow: orderedLow,
            entryZoneHigh: orderedHigh,
            entryPrice: lv.entryMid,
            fillPrice: fillPrice,
            stopLoss: lv.stopLoss,
            target1: lv.tp1,
            target2: lv.isTP2Enabled ? lv.tp2 : lv.tp1,
            isTP2Enabled: lv.isTP2Enabled,
            currentPrice: safeCurrent,
            livePnLPercent: 0.0,
            liveRMultiple: 0.0,
            realizedR: nil,
            isWinLocked: false,
            activeStrategyProfileKey: signal.activeStrategyProfileKey,
            orderFlowStatus: signal.orderFlowStatus,
            orderFlowSummary: signal.orderFlowSummary,
            orderFlowCapturedAt: ofCaptured,
            createdAt: now,
            filledAt: filledAt,
            tp1HitAt: nil,
            closedAt: nil,
            lastEvaluatedAt: closedBarEpoch,
            filterReason: resolvedFilterReason,
            matchedStrategyIDs: signal.matchedStrategyIDs.map(\.rawValue),
            isLookaheadQuarantined: false,
            quarantineReason: nil,
            canonicalKey: canonical,
            trapKey: trapKey,
            fillSlippageR: fillSlippageR,
            forensics: forensics,
            origin: signal.origin
        )
    }

    /// Creates a tracked automatic `.trapAlerts` (or `.weakAndFiltered`) journal entry from an actionable `BehavioralTrap`.
    /// - Enforces a hard dual-layer recency gate (`latestClosedBar.openTime - signalBarTs <= tf.seconds` AND `now - signalBarTs <= 2 * tf.seconds`).
    /// - Requires an explicit dynamic `score` computed inside `SignalEngine` (no hardcoded `65.0` default).
    /// - Rejects already stopped-out or out-of-band entries (`return nil`) rather than logging instant `.loss`.
    public static func createTrapEntry(
        from trap: BehavioralTrap,
        asset: AssetDescriptor,
        timeframe: Timeframe,
        candles: [Candle],
        atr: Double,
        currentPrice: Double,
        now: TimeInterval,
        score: Double,
        section: JournalSection = .trapAlerts,
        filterReason: String? = nil,
        activeStrategyProfileKey: String = "",
        orderFlowStatus: String = "off",
        orderFlowSummary: ChartOrderFlowSummary? = nil,
        dataProvider: String? = nil,
        regime: MarketRegime? = nil,
        killzone: KillzoneSession? = nil,
        htfBias: TradeDirection? = nil,
        origin: SignalOrigin = .scanner
    ) -> TrackedJournalTrade? {
        guard trap.isActionable, score.isFinite else { return nil }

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

        // Dual-layer recency gate: kill lookahead traps from historical bars before creating journal rows
        let latestClosedBar = candles.last(where: \.isClosed) ?? candles.last
        if let latestClosedBar {
            if (latestClosedBar.openTimeEpochSeconds - signalBarTs) > timeframe.seconds {
                return nil
            }
        }
        if (now - signalBarTs) > (2.0 * timeframe.seconds) {
            return nil
        }

        guard let lv = TradeLevelCalculator.synthesizeTrapLevels(
            trap: trap,
            candles: candles,
            atr: atr,
            marketClass: asset.marketClass,
            timeframe: timeframe
        ) else { return nil }

        let dir = trap.direction.institutionalDirection
        guard dir == .long || dir == .short else { return nil }

        let orderedLow = min(lv.entryLow, lv.entryHigh)
        let orderedHigh = max(lv.entryLow, lv.entryHigh)
        let validGeometry: Bool = (dir == .long)
            ? (lv.stopLoss < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.tp1 && lv.stopLoss < lv.entryMid && lv.entryMid < lv.tp1)
            : (lv.tp1 < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.stopLoss && lv.tp1 < lv.entryMid && lv.entryMid < lv.stopLoss)
        guard orderedLow > 0, orderedHigh > 0, validGeometry else { return nil }

        let safeCurrent = (currentPrice.isFinite && currentPrice > 0)
            ? currentPrice
            : (candles.last?.close ?? lv.entryMid)

        // Bounded two-sided EntryFillPolicy: reject alreadyStoppedOut & falling knives at creation
        let fillDecision = EntryFillPolicy.evaluateTick(
            price: safeCurrent,
            direction: dir,
            entryZoneLow: orderedLow,
            entryZoneHigh: orderedHigh,
            entryPrice: lv.entryMid,
            stopLoss: lv.stopLoss
        )
        let initialStatus: JournalTradeStatus
        let fillPrice: Double?
        let filledAt: TimeInterval?
        let fillSlippageR: Double?
        let fillTriggerType: String?

        switch fillDecision {
        case .invalidatedPreEntry:
            return nil
        case .fill(let price, let slippageR):
            initialStatus = .live
            fillPrice = price
            filledAt = now
            fillSlippageR = slippageR
            fillTriggerType = "immediate_zone_fill"
        case .pending:
            initialStatus = .pending
            fillPrice = nil
            filledAt = nil
            fillSlippageR = nil
            fillTriggerType = nil
        }

        let closedBarEpoch: TimeInterval = (trap.triggerEpochSeconds.isFinite && trap.triggerEpochSeconds > 0)
            ? trap.triggerEpochSeconds
            : (signalBarTs + timeframe.seconds)
        let canonical = CanonicalSignalKey.make(
            symbol: asset.symbol,
            timeframe: timeframe,
            section: section,
            direction: dir,
            closedBarEpochSeconds: closedBarEpoch
        )
        let trapKey = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
        let strategyTag = StrategyID.forTrapKind(trap.triggerKind)?.rawValue
        let ofCaptured: TimeInterval? = (asset.marketClass == .crypto && orderFlowSummary != nil)
            ? (orderFlowSummary?.capturedAtEpochSeconds ?? now)
            : nil

        let costR = EntryFillPolicy.roundTripCostR(
            entryPrice: lv.entryMid,
            stopLoss: lv.stopLoss,
            roundTripCostBps: asset.marketClass.defaultRoundTripCostBps
        )
        let resolvedReason = filterReason ?? "\(trap.direction.rawValue) · \(trap.triggerKind.rawValue)"
        let resolvedKillzone = killzone ?? SessionCalendar.killzone(for: asset.marketClass, at: trap.triggerEpochSeconds)
        let trapVote = StrategyVote(
            strategyID: strategyTag ?? trap.triggerKind.rawValue,
            pillar: StrategyPillar.trap.rawValue,
            vote: "confirm",
            weight: 1.25,
            detail: trap.detail
        )

        let forensics = JournalForensicsPayload(
            canonicalKey: canonical,
            trapKey: trapKey,
            dataProvider: dataProvider,
            regime: regime,
            killzone: resolvedKillzone,
            htfBias: htfBias,
            fillSlippageR: fillSlippageR,
            frictionCostR: costR,
            signalRationale: trap.detail,
            confirmingStrategies: strategyTag.map { [$0] } ?? [],
            opposingStrategies: [],
            strategyVotes: [trapVote],
            rejectionDetails: (section == .weakAndFiltered) ? [resolvedReason] : [],
            suppressedReasons: (section == .weakAndFiltered) ? [resolvedReason] : [],
            trapVetoKey: nil,
            fillTriggerType: fillTriggerType,
            fillCandleTimestamp: filledAt,
            origin: origin,
            signalBarCloseEpochSeconds: closedBarEpoch
        )

        return TrackedJournalTrade(
            id: canonical,
            symbol: asset.symbol,
            assetClass: asset.marketClass,
            timeframe: timeframe,
            direction: dir,
            section: section,
            status: initialStatus,
            score: score,
            signalBarTimestamp: signalBarTs,
            entryZoneLow: orderedLow,
            entryZoneHigh: orderedHigh,
            entryPrice: lv.entryMid,
            fillPrice: fillPrice,
            stopLoss: lv.stopLoss,
            target1: lv.tp1,
            target2: lv.tp2,
            isTP2Enabled: lv.isTP2Enabled,
            currentPrice: safeCurrent,
            livePnLPercent: 0.0,
            liveRMultiple: 0.0,
            realizedR: nil,
            isWinLocked: false,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            orderFlowCapturedAt: ofCaptured,
            createdAt: now,
            filledAt: filledAt,
            tp1HitAt: nil,
            closedAt: nil,
            lastEvaluatedAt: max(closedBarEpoch, latestClosedBar?.closeTimeEpochSeconds ?? closedBarEpoch),
            filterReason: resolvedReason,
            matchedStrategyIDs: strategyTag.map { [$0] } ?? [],
            isLookaheadQuarantined: false,
            quarantineReason: nil,
            canonicalKey: canonical,
            trapKey: trapKey,
            fillSlippageR: fillSlippageR,
            forensics: forensics,
            origin: origin
        )
    }

    /// Evaluates a single live price tick against an open journal trade.
    /// **Hard Invariants:**
    /// - Enforces Fill-Bar SL-Only containment (`now >= fillBarCloseEpoch`) before locking any TP1/TP2 win.
    /// - Stamps sticky `forensics.touchedByLiveTick = true` on every live-tick state transition (never cleared by later `reconcile`).
    /// - Once `isWinLocked == true` (TP1 reached), the trade can NEVER transition to `.loss`.
    public static func evaluateLiveTick(
        entry: TrackedJournalTrade,
        livePrice: Double,
        now: TimeInterval
    ) -> TrackedJournalTrade {
        guard entry.status.isOpen,
              livePrice.isFinite, livePrice > 0,
              now.isFinite
        else { return entry }

        var updated = entry
        updated.currentPrice = livePrice
        // Do NOT advance `lastEvaluatedAt` on open live ticks so subsequent closed-candle
        // reconciliation cannot skip a newly-closed bar whose closeTime <= tick timestamp.

        switch updated.status {
        case .pending:
            if updated.assetClass == .crypto && (now - updated.createdAt) >= pendingExpirySeconds(for: updated.timeframe) {
                expirePending(&updated, closedAt: now, reason: "Fill window expired", triggerType: "live_tick_expired")
                return updated
            }

            let decision = EntryFillPolicy.evaluateTick(
                price: livePrice,
                direction: updated.direction,
                entryZoneLow: updated.entryZoneLow,
                entryZoneHigh: updated.entryZoneHigh,
                entryPrice: updated.entryPrice,
                stopLoss: updated.stopLoss
            )

            switch decision {
            case .invalidatedPreEntry:
                // Falling knife / gapped past adverse tolerance floor/ceiling: invalidate pre-entry (never market-fill falling knives)
                expirePending(&updated, closedAt: now, reason: "Invalidated pre-entry (beyond adverse tolerance)", triggerType: "live_tick_expired")
                return updated

            case .fill(let fillP, let slippageR):
                updated.status = .live
                updated.fillPrice = fillP
                updated.fillSlippageR = slippageR
                updated.filledAt = now
                updateForensics(&updated) { f in
                    f.fillSlippageR = slippageR
                    f.fillTriggerType = "live_tick_zone_fill"
                    f.fillCandleTimestamp = now
                    f.touchedByLiveTick = true
                }
                applyLiveMetrics(&updated, markPrice: livePrice)
                return updated

            case .pending:
                // Pre-fill miss on TP side: price hit TP1 without ever pulling back to entry -> .expired
                if isTargetHit(price: livePrice, target: updated.target1, direction: updated.direction) {
                    expirePending(&updated, closedAt: now, reason: "Invalidated pre-entry (TP1 touched before fill)", triggerType: "live_tick_expired")
                    return updated
                }

                updated.livePnLPercent = 0.0
                updated.liveRMultiple = 0.0
                return updated
            }

        case .live:
            updateExcursion(&updated, price: livePrice)
            applyLiveMetrics(&updated, markPrice: livePrice)

            // Pessimistic: check SL first (always allowed on fill bar and subsequent bars)
            if isStopLossHit(price: livePrice, stopLoss: updated.stopLoss, direction: updated.direction) {
                applyLoss(&updated, closedAt: now, triggerType: "live_tick_sl", candle: nil)
                return updated
            }

            // Fill-Bar SL-Only containment: never award TP1/TP2 on an unclosed live tick inside the fill candle
            guard now >= fillBarCloseEpoch(for: updated) else {
                return updated
            }

            // TP1 reached on post-fill bar -> lock WIN!
            if isTargetHit(price: livePrice, target: updated.target1, direction: updated.direction) {
                updated.isWinLocked = true
                updated.tp1HitAt = updated.tp1HitAt ?? now

                if updated.hasDistinctTP2 && isTargetHit(price: livePrice, target: updated.target2, direction: updated.direction) {
                    applyTP2Win(&updated, closedAt: now, triggerType: "live_tick_tp2", candle: nil)
                } else if !updated.hasDistinctTP2 {
                    applyTP1Win(&updated, closedAt: now, triggerType: "live_tick_tp1", candle: nil, reason: "Target 1 reached")
                } else {
                    updated.status = .winTrackingTP2
                    updated.realizedR = EntryFillPolicy.partialTP1LockedR(
                        tp1: updated.target1,
                        fillAnchor: updated.anchorEntryPrice,
                        entryPrice: updated.entryPrice,
                        stopLoss: updated.stopLoss,
                        direction: updated.direction,
                        roundTripCostBps: updated.assetClass.defaultRoundTripCostBps,
                        hasDistinctTP2: true
                    )
                    updateForensics(&updated) { f in
                        f.exitTriggerType = "live_tick_tp1_tracking"
                        f.touchedByLiveTick = true
                        if f.runnerBarsElapsed == nil {
                            f.runnerBarsElapsed = 0
                        }
                    }
                    applyLiveMetrics(&updated, markPrice: livePrice)
                }
            }
            return updated

        case .winTrackingTP2:
            // Hard invariant: once isWinLocked == true, NEVER transition to .loss
            updated.isWinLocked = true
            updateExcursion(&updated, price: livePrice)
            applyLiveMetrics(&updated, markPrice: livePrice)

            // TP2 hit -> full WIN (TP2) using unified 50/50 partial-TP accounting
            if updated.hasDistinctTP2 && isTargetHit(price: livePrice, target: updated.target2, direction: updated.direction) {
                applyTP2Win(&updated, closedAt: now, triggerType: "live_tick_tp2", candle: nil)
                return updated
            }

            // Pullback to entry/breakeven or SL, OR crypto wall-clock runner expiry (non-crypto expires by closed bar count only)
            let pulledBackToBreakeven = isPullbackToBreakevenOrSL(price: livePrice, entry: updated)
            let runnerOrigin = updated.tp1HitAt ?? updated.filledAt ?? updated.createdAt
            let runnerExpired = (updated.assetClass == .crypto)
                && ((now - runnerOrigin) >= tp2RunnerExpirySeconds(for: updated.timeframe))

            if pulledBackToBreakeven || runnerExpired {
                let reason = pulledBackToBreakeven ? "TP1 locked; runner stopped at breakeven" : "TP1 locked; runner window expired"
                let trigger = pulledBackToBreakeven ? "live_tick_be" : "live_tick_runner_expiry"
                applyTP1Win(&updated, closedAt: now, triggerType: trigger, candle: nil, reason: reason)
            }
            return updated

        case .winTP1, .winTP2, .loss, .expired:
            return updated
        }
    }

    /// Gap-safe closed-candle reconciler executed on app foreground resume and after every scan.
    /// - Evaluates `.pending` fills and expiry strictly on sanitized, deduplicated closed bars with
    ///   `bar.openTimeEpochSeconds >= signalBarClose` and `bar.closeTimeEpochSeconds <= now`.
    /// - Evaluates `.live` / `.winTrackingTP2` exits strictly on closed bars with `bar.closeTimeEpochSeconds > filledAt`,
    ///   using half-open `[bar.open, bar.close)` for `isFillBar` (eliminating 1s clock-jitter non-determinism)
    ///   and protecting `.winTrackingTP2` against pre-TP1 intrabar breakeven stop-outs on the TP1 bar itself.
    /// - Non-crypto `.winTrackingTP2` runners expire strictly by strictly post-TP1 closed bar count (`2 * defaultFillWindowBars`),
    ///   never by wall-clock seconds across weekends or overnight market closures.
    public static func reconcile(
        entry: TrackedJournalTrade,
        againstClosedCandles candles: [Candle],
        livePrice: Double? = nil,
        now: TimeInterval
    ) -> TrackedJournalTrade {
        guard entry.status.isOpen else { return entry }
        var current = entry
        let effectiveNow = now.isFinite ? now : current.lastEvaluatedAt
        let firstPostSignalBarOpen = CanonicalSignalKey.resolvedBarCloseEpoch(for: current)

        // Strictly sanitize and deduplicate closed post-signal bars by close timestamp (causal: closeTime <= now).
        var dedupByClose: [TimeInterval: Candle] = [:]
        dedupByClose.reserveCapacity(candles.count)
        for bar in candles {
            guard bar.isClosed,
                  bar.openTimeEpochSeconds.isFinite,
                  bar.closeTimeEpochSeconds.isFinite,
                  bar.openTimeEpochSeconds > 0,
                  bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds,
                  bar.openTimeEpochSeconds >= firstPostSignalBarOpen,
                  bar.closeTimeEpochSeconds <= effectiveNow,
                  bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                  bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                  bar.high >= max(bar.open, bar.close),
                  bar.low <= min(bar.open, bar.close)
            else { continue }
            dedupByClose[bar.closeTimeEpochSeconds] = bar
        }
        let sanitizedPostSignal = dedupByClose.values.sorted {
            if $0.closeTimeEpochSeconds != $1.closeTimeEpochSeconds {
                return $0.closeTimeEpochSeconds < $1.closeTimeEpochSeconds
            }
            return $0.openTimeEpochSeconds < $1.openTimeEpochSeconds
        }
        let eligible = sanitizedPostSignal.filter { $0.closeTimeEpochSeconds > current.lastEvaluatedAt }

        let maxFillBars = PassiveOutcomeEvaluator.defaultFillWindowBars(for: current.timeframe)
        let priorPostSignalClosedBars = sanitizedPostSignal.filter {
            $0.closeTimeEpochSeconds <= current.lastEvaluatedAt
        }.count
        var postSignalClosedBarsProcessed = max(priorPostSignalClosedBars, current.forensics?.pendingBarsElapsed ?? 0)

        for bar in eligible {
            guard current.status.isOpen else { break }
            let barClose = bar.closeTimeEpochSeconds
            current.currentPrice = bar.close
            current.lastEvaluatedAt = max(current.lastEvaluatedAt, barClose)

            switch current.status {
            case .pending:
                postSignalClosedBarsProcessed += 1
                updateForensics(&current) { $0.pendingBarsElapsed = postSignalClosedBarsProcessed }
                let expiryCutoff = firstPostSignalBarOpen + pendingExpirySeconds(for: current.timeframe)
                let isBarExpired: Bool = (current.assetClass == .crypto)
                    ? (bar.openTimeEpochSeconds >= expiryCutoff)
                    : (postSignalClosedBarsProcessed > maxFillBars)
                if isBarExpired {
                    let closeTs = (current.assetClass == .crypto) ? max(expiryCutoff, current.createdAt) : max(barClose, current.createdAt)
                    expirePending(&current, closedAt: closeTs, reason: "Fill window expired", candle: bar)
                    continue
                }

                let decision = EntryFillPolicy.evaluateBar(
                    bar: bar,
                    direction: current.direction,
                    entryZoneLow: current.entryZoneLow,
                    entryZoneHigh: current.entryZoneHigh,
                    entryPrice: current.entryPrice,
                    stopLoss: current.stopLoss
                )

                switch decision {
                case .invalidatedPreEntry:
                    expirePending(&current, closedAt: max(barClose, current.createdAt), reason: "Invalidated pre-entry (bar opened beyond adverse tolerance)", candle: bar)
                    continue

                case .fill(let fillP, let slippageR):
                    current.fillPrice = fillP
                    current.fillSlippageR = slippageR
                    current.filledAt = barClose
                    current.status = .live
                    updateForensics(&current) { f in
                        f.fillSlippageR = slippageR
                        f.fillTriggerType = "closed_bar_zone_fill"
                        f.fillCandleTimestamp = bar.openTimeEpochSeconds
                        f.barsHeld += 1
                    }
                    updateExcursion(&current, bar: bar)

                    // Conservative Fill-Bar Rule: check SL ONLY on the fill candle (never TP on the same bar)
                    let slHit = (current.direction == .long)
                        ? (bar.low <= current.stopLoss)
                        : (bar.high >= current.stopLoss)
                    if slHit {
                        applyLoss(&current, closedAt: max(barClose, current.createdAt), triggerType: "fill_bar_sl", candle: bar)
                    } else {
                        applyLiveMetrics(&current, markPrice: bar.close)
                    }
                    continue

                case .pending:
                    // Pre-fill miss on TP side: TP1 hit without pulling back to entry, or timeout elapsed
                    let tp1BeforeFill = (current.direction == .long)
                        ? (bar.high >= current.target1)
                        : (bar.low <= current.target1)
                    let timedOut: Bool = (current.assetClass == .crypto)
                        ? (barClose >= expiryCutoff)
                        : (postSignalClosedBarsProcessed >= maxFillBars)

                    if tp1BeforeFill || timedOut {
                        let reason = tp1BeforeFill ? "Invalidated pre-entry (TP1 touched before fill)" : "Fill window expired"
                        expirePending(&current, closedAt: max(barClose, current.createdAt), reason: reason, candle: bar)
                    }
                }

            case .live:
                // Strictly post-fill closed bars (`bar.closeTimeEpochSeconds > filledAt`)
                if let filledAt = current.filledAt, barClose <= filledAt {
                    continue
                }
                updateForensics(&current) { $0.barsHeld += 1 }
                updateExcursion(&current, bar: bar)

                let slHit = (current.direction == .long)
                    ? (bar.low <= current.stopLoss)
                    : (bar.high >= current.stopLoss)

                // Fill-Bar SL-Only invariant using deterministic half-open `[bar.open, bar.close)`:
                // - For `closed_bar_zone_fill`, the fill bar already executed SL-only inline during `.pending -> .fill`.
                // - For `immediate_zone_fill` / `live_tick_zone_fill`, `filledAt` inside `[bar.open, bar.close)`
                //   identifies the fill candle deterministically whether `now == bar.open` or `now == bar.open + 1s`.
                let isFillBar: Bool = {
                    if current.forensics?.fillTriggerType == "closed_bar_zone_fill" {
                        if let fillOpen = current.forensics?.fillCandleTimestamp, fillOpen.isFinite {
                            return abs(bar.openTimeEpochSeconds - fillOpen) < 1.0
                        }
                        return false
                    }
                    guard let filledAt = current.filledAt, filledAt.isFinite else { return false }
                    return filledAt >= bar.openTimeEpochSeconds && filledAt < barClose
                }()
                if isFillBar {
                    if slHit {
                        applyLoss(&current, closedAt: max(barClose, current.createdAt), triggerType: "fill_bar_sl", candle: bar)
                    } else {
                        applyLiveMetrics(&current, markPrice: bar.close)
                    }
                    continue
                }

                let tp1Hit = (current.direction == .long)
                    ? (bar.high >= current.target1)
                    : (bar.low <= current.target1)
                let tp2Hit = current.hasDistinctTP2 && ((current.direction == .long)
                    ? (bar.high >= current.target2)
                    : (bar.low <= current.target2))

                // Conservative same-bar SL + TP1 -> .loss
                if slHit {
                    applyLoss(&current, closedAt: max(barClose, current.createdAt), triggerType: "closed_bar_sl", candle: bar)
                } else if tp2Hit {
                    current.isWinLocked = true
                    current.tp1HitAt = current.tp1HitAt ?? barClose
                    applyTP2Win(&current, closedAt: max(barClose, current.createdAt), triggerType: "closed_bar_tp2", candle: bar)
                } else if tp1Hit {
                    current.isWinLocked = true
                    current.tp1HitAt = barClose
                    if !current.hasDistinctTP2 {
                        applyTP1Win(&current, closedAt: max(barClose, current.createdAt), triggerType: "closed_bar_tp1", candle: bar, reason: "Target 1 reached")
                    } else {
                        current.status = .winTrackingTP2
                        current.realizedR = EntryFillPolicy.partialTP1LockedR(
                            tp1: current.target1,
                            fillAnchor: current.anchorEntryPrice,
                            entryPrice: current.entryPrice,
                            stopLoss: current.stopLoss,
                            direction: current.direction,
                            roundTripCostBps: current.assetClass.defaultRoundTripCostBps,
                            hasDistinctTP2: true
                        )
                        updateForensics(&current) { f in
                            f.exitTriggerType = "closed_bar_tp1_tracking"
                            f.runnerBarsElapsed = 0
                        }
                        applyLiveMetrics(&current, markPrice: bar.close)
                    }
                } else {
                    applyLiveMetrics(&current, markPrice: bar.close)
                }

            case .winTrackingTP2:
                if let filledAt = current.filledAt, barClose <= filledAt {
                    continue
                }
                // Guard against pre-TP1 intrabar breakeven stop-outs on the TP1 bar itself:
                // skip bars closed at/before `tp1HitAt`, and when `tp1HitAt` occurred intrabar
                // inside `[bar.open, bar.close)` (live-tick TP1 lock), do NOT run BE stop-out
                // on that bar because a wick below entry may have happened BEFORE TP1 was touched.
                if let tp1At = current.tp1HitAt, tp1At.isFinite {
                    if barClose <= tp1At {
                        continue
                    }
                    let isClosedBarTP1 = (current.forensics?.exitTriggerType == "closed_bar_tp1_tracking")
                    let isLiveTickTP1 = (current.forensics?.exitTriggerType == "live_tick_tp1_tracking")
                        || (current.forensics?.touchedByLiveTick == true)
                    let isTP1Bar: Bool
                    if isClosedBarTP1 {
                        isTP1Bar = false
                    } else if isLiveTickTP1 {
                        isTP1Bar = tp1At >= bar.openTimeEpochSeconds && tp1At < barClose
                    } else {
                        isTP1Bar = tp1At > bar.openTimeEpochSeconds && tp1At < barClose
                    }
                    if isTP1Bar {
                        current.isWinLocked = true
                        updateForensics(&current) { $0.barsHeld += 1 }
                        updateExcursion(&current, bar: bar)
                        applyLiveMetrics(&current, markPrice: bar.close)
                        continue
                    }
                }

                current.isWinLocked = true
                updateForensics(&current) { $0.barsHeld += 1 }
                updateExcursion(&current, bar: bar)

                let pullbackHit = isBarPullbackToBreakevenOrSL(bar: bar, entry: current)
                let tp2Hit = current.hasDistinctTP2 && ((current.direction == .long)
                    ? (bar.high >= current.target2)
                    : (bar.low <= current.target2))
                let runnerOrigin = current.tp1HitAt ?? current.filledAt ?? current.createdAt
                let maxRunnerBars = 2 * maxFillBars
                let runnerExpired: Bool
                if current.assetClass == .crypto {
                    runnerExpired = (barClose - runnerOrigin) >= tp2RunnerExpirySeconds(for: current.timeframe)
                } else {
                    var elapsedRunnerBars = current.forensics?.runnerBarsElapsed ?? 0
                    if barClose > runnerOrigin {
                        elapsedRunnerBars += 1
                        updateForensics(&current) { $0.runnerBarsElapsed = elapsedRunnerBars }
                    }
                    runnerExpired = elapsedRunnerBars >= maxRunnerBars
                }

                // Conservative same-bar TP2 + breakeven/SL -> lock WIN (TP1) (never .loss!)
                if pullbackHit {
                    applyTP1Win(&current, closedAt: max(barClose, current.createdAt), triggerType: "closed_bar_be", candle: bar, reason: "TP1 locked; runner stopped at breakeven")
                } else if tp2Hit {
                    applyTP2Win(&current, closedAt: max(barClose, current.createdAt), triggerType: "closed_bar_tp2", candle: bar)
                } else if runnerExpired {
                    applyTP1Win(&current, closedAt: max(barClose, current.createdAt), triggerType: "runner_expiry", candle: bar, reason: "TP1 locked; runner window expired")
                } else {
                    applyLiveMetrics(&current, markPrice: bar.close)
                }

            case .winTP1, .winTP2, .loss, .expired:
                break
            }
        }

        // Check elapsed-time expiries as of `now` even if no new closed bar arrived yet (strictly 24/7 crypto only)
        if current.status == .pending && current.assetClass == .crypto && (now - current.createdAt) >= pendingExpirySeconds(for: current.timeframe) {
            expirePending(&current, closedAt: now, reason: "Fill window expired")
            current.lastEvaluatedAt = max(current.lastEvaluatedAt, now)
            return current
        }
        if current.status == .winTrackingTP2 && current.assetClass == .crypto {
            let runnerOrigin = current.tp1HitAt ?? current.filledAt ?? current.createdAt
            if (now - runnerOrigin) >= tp2RunnerExpirySeconds(for: current.timeframe) {
                applyTP1Win(&current, closedAt: now, triggerType: "runner_expiry", candle: nil, reason: "TP1 locked; runner window expired")
                current.lastEvaluatedAt = max(current.lastEvaluatedAt, now)
                return current
            }
        }

        // Finally apply live price tick if trade is still open
        if let lp = livePrice, lp.isFinite, lp > 0, current.status.isOpen {
            current = evaluateLiveTick(entry: current, livePrice: lp, now: now)
        } else if current.status.isOpen && current.status != .pending {
            applyLiveMetrics(&current, markPrice: current.currentPrice)
        }

        return current
    }

    // MARK: - Private Math, Partial-TP & Forensics Helpers

    private static func fillBarCloseEpoch(for entry: TrackedJournalTrade) -> TimeInterval {
        let step = max(entry.timeframe.seconds, 1.0)
        if entry.forensics?.fillTriggerType == "closed_bar_zone_fill" {
            if let fillOpen = entry.forensics?.fillCandleTimestamp, fillOpen.isFinite {
                return fillOpen + step
            }
            if let filledAt = entry.filledAt, filledAt.isFinite {
                return filledAt
            }
        }
        let fillRef = entry.filledAt ?? entry.createdAt
        guard fillRef.isFinite, entry.signalBarTimestamp.isFinite else {
            return fillRef
        }
        let elapsedFromSignalOpen = max(0.0, fillRef - entry.signalBarTimestamp)
        let barIndex = floor(elapsedFromSignalOpen / step)
        return entry.signalBarTimestamp + (barIndex + 1.0) * step
    }

    private static func expirePending(
        _ entry: inout TrackedJournalTrade,
        closedAt: TimeInterval,
        reason: String,
        candle: Candle? = nil,
        triggerType: String = "expired"
    ) {
        entry.status = .expired
        entry.closedAt = max(closedAt, entry.createdAt)
        entry.realizedR = nil
        entry.livePnLPercent = 0.0
        entry.liveRMultiple = 0.0
        let exitTimestamp = candle?.openTimeEpochSeconds ?? entry.closedAt
        updateForensics(&entry) { f in
            f.exitTriggerType = triggerType
            f.exitCandleTimestamp = exitTimestamp
            f.exitCandleOHLC = candle.map(formatOHLC)
            f.exitReason = reason
            if triggerType.hasPrefix("live_tick_") {
                f.touchedByLiveTick = true
            }
        }
    }

    private static func applyLiveMetrics(_ entry: inout TrackedJournalTrade, markPrice: Double) {
        let anchor = entry.anchorEntryPrice
        guard anchor.isFinite, anchor > 0, markPrice.isFinite, markPrice > 0 else {
            entry.livePnLPercent = 0.0
            entry.liveRMultiple = 0.0
            return
        }
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: entry.entryPrice, stopLoss: entry.stopLoss)
        let r: Double
        if entry.status == .winTrackingTP2 && entry.hasDistinctTP2 {
            r = EntryFillPolicy.blendedTrackingTP2LiveR(
                tp1: entry.target1,
                markPrice: markPrice,
                fillAnchor: anchor,
                entryPrice: entry.entryPrice,
                stopLoss: entry.stopLoss,
                direction: entry.direction,
                roundTripCostBps: entry.assetClass.defaultRoundTripCostBps
            )
        } else {
            r = EntryFillPolicy.grossR(
                markPrice: markPrice,
                fillAnchor: anchor,
                entryPrice: entry.entryPrice,
                stopLoss: entry.stopLoss,
                direction: entry.direction
            )
        }
        entry.liveRMultiple = r.isFinite ? r : 0.0
        let pct = entry.liveRMultiple * plannedRiskPct
        entry.livePnLPercent = pct.isFinite ? pct : 0.0
    }

    private static func applyTP1Win(
        _ entry: inout TrackedJournalTrade,
        closedAt: TimeInterval,
        triggerType: String,
        candle: Candle?,
        reason: String
    ) {
        let finalR = EntryFillPolicy.finalizedTP1NetR(
            tp1: entry.target1,
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction,
            roundTripCostBps: entry.assetClass.defaultRoundTripCostBps,
            hasDistinctTP2: entry.hasDistinctTP2
        )
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: entry.entryPrice, stopLoss: entry.stopLoss)
        entry.isWinLocked = true
        entry.status = .winTP1
        entry.closedAt = max(closedAt, max(entry.createdAt, entry.filledAt ?? entry.createdAt))
        entry.lastEvaluatedAt = max(entry.lastEvaluatedAt, entry.closedAt ?? closedAt)
        entry.realizedR = finalR
        // Gross-vs-net parity: freeze terminal liveRMultiple & livePnLPercent strictly NET of friction
        entry.liveRMultiple = finalR
        entry.livePnLPercent = finalR * plannedRiskPct
        let exitTimestamp = candle?.openTimeEpochSeconds ?? entry.closedAt
        updateForensics(&entry) { f in
            f.exitTriggerType = triggerType
            f.exitCandleTimestamp = exitTimestamp
            f.exitCandleOHLC = candle.map(formatOHLC)
            f.exitReason = reason
            if triggerType.hasPrefix("live_tick_") {
                f.touchedByLiveTick = true
            }
        }
    }

    private static func applyTP2Win(
        _ entry: inout TrackedJournalTrade,
        closedAt: TimeInterval,
        triggerType: String,
        candle: Candle?
    ) {
        let finalR = EntryFillPolicy.finalizedTP2NetR(
            tp1: entry.target1,
            tp2: entry.target2,
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction,
            roundTripCostBps: entry.assetClass.defaultRoundTripCostBps,
            hasDistinctTP2: entry.hasDistinctTP2
        )
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: entry.entryPrice, stopLoss: entry.stopLoss)
        entry.isWinLocked = true
        entry.status = .winTP2
        entry.closedAt = max(closedAt, max(entry.createdAt, entry.filledAt ?? entry.createdAt))
        entry.lastEvaluatedAt = max(entry.lastEvaluatedAt, entry.closedAt ?? closedAt)
        entry.realizedR = finalR
        // Gross-vs-net parity: freeze terminal liveRMultiple & livePnLPercent strictly NET of friction
        entry.liveRMultiple = finalR
        entry.livePnLPercent = finalR * plannedRiskPct
        let exitTimestamp = candle?.openTimeEpochSeconds ?? entry.closedAt
        updateForensics(&entry) { f in
            f.exitTriggerType = triggerType
            f.exitCandleTimestamp = exitTimestamp
            f.exitCandleOHLC = candle.map(formatOHLC)
            f.exitReason = "Target 2 reached (50/50 blended TP1+TP2)"
            if triggerType.hasPrefix("live_tick_") {
                f.touchedByLiveTick = true
            }
        }
    }

    private static func applyLoss(
        _ entry: inout TrackedJournalTrade,
        closedAt: TimeInterval,
        triggerType: String,
        candle: Candle?
    ) {
        // Defense in depth: locked winners can NEVER become .loss
        guard !entry.isWinLocked else {
            let guardTrigger = triggerType.hasPrefix("live_tick_") ? "live_tick_locked_win_guard" : "locked_win_guard"
            applyTP1Win(&entry, closedAt: closedAt, triggerType: guardTrigger, candle: candle, reason: "TP1 locked; runner stopped at breakeven")
            return
        }
        let finalR = EntryFillPolicy.finalizedLossNetR(
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction,
            roundTripCostBps: entry.assetClass.defaultRoundTripCostBps
        )
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: entry.entryPrice, stopLoss: entry.stopLoss)
        entry.status = .loss
        entry.closedAt = max(closedAt, max(entry.createdAt, entry.filledAt ?? entry.createdAt))
        entry.lastEvaluatedAt = max(entry.lastEvaluatedAt, entry.closedAt ?? closedAt)
        entry.realizedR = finalR
        // Gross-vs-net parity: freeze terminal liveRMultiple & livePnLPercent strictly NET of friction
        entry.liveRMultiple = finalR
        entry.livePnLPercent = finalR * plannedRiskPct
        let exitTimestamp = candle?.openTimeEpochSeconds ?? entry.closedAt
        updateForensics(&entry) { f in
            f.exitTriggerType = triggerType
            f.exitCandleTimestamp = exitTimestamp
            f.exitCandleOHLC = candle.map(formatOHLC)
            f.exitReason = "Stop loss hit"
            if triggerType.hasPrefix("live_tick_") {
                f.touchedByLiveTick = true
            }
        }
    }

    private static func updateForensics(_ entry: inout TrackedJournalTrade, _ mutate: (inout JournalForensicsPayload) -> Void) {
        var payload = entry.resolvedForensicsPayload()
        mutate(&payload)
        entry.forensics = payload
    }

    private static func updateExcursion(_ entry: inout TrackedJournalTrade, bar: Candle) {
        let favPrice = (entry.direction == .long) ? bar.high : bar.low
        let advPrice = (entry.direction == .long) ? bar.low : bar.high
        let favR = EntryFillPolicy.grossR(
            markPrice: favPrice,
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction
        )
        let advR = EntryFillPolicy.grossR(
            markPrice: advPrice,
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction
        )
        updateForensics(&entry) { f in
            f.mfeR = max(f.mfeR ?? favR, favR)
            f.maeR = min(f.maeR ?? advR, advR)
        }
    }

    private static func updateExcursion(_ entry: inout TrackedJournalTrade, price: Double) {
        let r = EntryFillPolicy.grossR(
            markPrice: price,
            fillAnchor: entry.anchorEntryPrice,
            entryPrice: entry.entryPrice,
            stopLoss: entry.stopLoss,
            direction: entry.direction
        )
        guard r.isFinite else { return }
        updateForensics(&entry) { f in
            f.mfeR = max(f.mfeR ?? r, r)
            f.maeR = min(f.maeR ?? r, r)
        }
    }

    private static func formatOHLC(_ bar: Candle) -> String {
        String(format: "O:%.5f H:%.5f L:%.5f C:%.5f", bar.open, bar.high, bar.low, bar.close)
    }

    private static func isStopLossHit(price: Double, stopLoss: Double, direction: TradeDirection) -> Bool {
        switch direction {
        case .long: return price <= stopLoss
        case .short: return price >= stopLoss
        case .neutral: return false
        }
    }

    private static func isTargetHit(price: Double, target: Double, direction: TradeDirection) -> Bool {
        switch direction {
        case .long: return price >= target
        case .short: return price <= target
        case .neutral: return false
        }
    }

    private static func isPullbackToBreakevenOrSL(price: Double, entry: TrackedJournalTrade) -> Bool {
        let beFloor: Double
        switch entry.direction {
        case .long:
            beFloor = max(entry.anchorEntryPrice, entry.stopLoss)
            return price <= beFloor
        case .short:
            beFloor = min(entry.anchorEntryPrice, entry.stopLoss)
            return price >= beFloor
        case .neutral:
            return false
        }
    }

    private static func isBarPullbackToBreakevenOrSL(bar: Candle, entry: TrackedJournalTrade) -> Bool {
        switch entry.direction {
        case .long:
            let beLevel = max(entry.anchorEntryPrice, entry.stopLoss)
            return bar.low <= beLevel
        case .short:
            let beLevel = min(entry.anchorEntryPrice, entry.stopLoss)
            return bar.high >= beLevel
        case .neutral:
            return false
        }
    }
}
