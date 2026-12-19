import Foundation

public enum SignalLifecycleStatus: String, Codable, Sendable, Equatable {
    case pending = "PENDING"
    case filled = "FILLED"
    case notFilled = "NOT_FILLED"
    case invalidated = "INVALIDATED"
    case open = "OPEN"
    case resolved = "RESOLVED"
}

public enum SignalOutcomeStatus: String, Codable, Sendable, Equatable {
    case pending
    case open
    case hitTP2
    case hitTP1
    case hitSL
    case expired
    case notFilled
    case invalidated
}

public enum CalibrationWinDefinition: String, Codable, Sendable, CaseIterable, Identifiable {
    case tp1OrTp2 = "TP1 or TP2 = Win"
    case tp2Only = "TP2 Only = Win"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .tp1OrTp2: return "TP1/TP2"
        case .tp2Only: return "TP2 Only"
        }
    }
}

public enum CalibrationCategoryScope: String, Codable, Sendable, CaseIterable, Identifiable {
    case strongOnly = "Strong Signals Only"
    case strongAndTraps = "Include Trap Alerts"
    case allEvaluated = "All Evaluated Setups"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .strongOnly: return "Strong"
        case .strongAndTraps: return "Strong+Traps"
        case .allEvaluated: return "All"
        }
    }
}

public struct CalibrationFilterConfig: Codable, Sendable, Equatable {
    public var winDefinition: CalibrationWinDefinition
    public var categoryScope: CalibrationCategoryScope
    public var minimumConfidencePercent: Double
    public var minimumRiskReward: Double
    public var excludeLegacyImmediateFill: Bool

    public init(
        winDefinition: CalibrationWinDefinition = .tp1OrTp2,
        categoryScope: CalibrationCategoryScope = .strongOnly,
        minimumConfidencePercent: Double = 0.0,
        minimumRiskReward: Double = 0.0,
        excludeLegacyImmediateFill: Bool = false
    ) {
        self.winDefinition = winDefinition
        self.categoryScope = categoryScope
        self.minimumConfidencePercent = minimumConfidencePercent
        self.minimumRiskReward = minimumRiskReward
        self.excludeLegacyImmediateFill = excludeLegacyImmediateFill
    }

    enum CodingKeys: String, CodingKey {
        case winDefinition, categoryScope, minimumConfidencePercent, minimumRiskReward, excludeLegacyImmediateFill
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        winDefinition = (try? c.decodeIfPresent(CalibrationWinDefinition.self, forKey: .winDefinition)) ?? .tp1OrTp2
        categoryScope = (try? c.decodeIfPresent(CalibrationCategoryScope.self, forKey: .categoryScope)) ?? .strongOnly
        minimumConfidencePercent = (try? c.decodeIfPresent(Double.self, forKey: .minimumConfidencePercent)) ?? 0.0
        minimumRiskReward = (try? c.decodeIfPresent(Double.self, forKey: .minimumRiskReward)) ?? 0.0
        excludeLegacyImmediateFill = (try? c.decodeIfPresent(Bool.self, forKey: .excludeLegacyImmediateFill)) ?? false
    }

    /// Fixed un-cherry-pickable headline standard (v1.4): Strong Signals Only, TP1 or TP2 = Win,
    /// filled entries only, excluding pre-v1.4 `legacy-immediate-fill` records.
    public static let headlineFixed = CalibrationFilterConfig(
        winDefinition: .tp1OrTp2,
        categoryScope: .strongOnly,
        minimumConfidencePercent: 0.0,
        minimumRiskReward: 0.0,
        excludeLegacyImmediateFill: true
    )

    /// Default backwards-compatible config (counts Strong + Traps, TP1 or TP2 = Win, no conf/R:R floor).
    public static let legacyAll = CalibrationFilterConfig(
        winDefinition: .tp1OrTp2,
        categoryScope: .allEvaluated,
        minimumConfidencePercent: 0.0,
        minimumRiskReward: 0.0,
        excludeLegacyImmediateFill: false
    )

    public var summarySubtitle: String {
        var parts: [String] = [winDefinition.shortLabel, categoryScope.shortLabel]
        if excludeLegacyImmediateFill {
            parts.append("Filled v1.4+")
        }
        if minimumConfidencePercent > 0 {
            parts.append("Score ≥\(Int(minimumConfidencePercent.rounded()))")
        }
        if minimumRiskReward > 0 {
            parts.append("≥1:\(String(format: "%.1f", minimumRiskReward))")
        }
        return parts.joined(separator: " · ")
    }

    public func matchesCategory(_ category: SignalCategory) -> Bool {
        switch categoryScope {
        case .strongOnly: return category == .strongSignal
        case .strongAndTraps: return category == .strongSignal || category == .trapAlert
        case .allEvaluated: return true
        }
    }

    public func matchesRecordIgnoringLegacyFlag(_ record: SignalOutcomeRecord) -> Bool {
        guard matchesCategory(record.category) else { return false }
        let confPct = record.predictedProbability * 100.0
        if minimumConfidencePercent > 0 && confPct + 1e-6 < minimumConfidencePercent {
            return false
        }
        if minimumRiskReward > 0 {
            guard let rr = record.riskRewardRatio, rr + 1e-6 >= minimumRiskReward else {
                return false
            }
        }
        return true
    }

    public func matchesRecord(_ record: SignalOutcomeRecord) -> Bool {
        guard matchesRecordIgnoringLegacyFlag(record) else { return false }
        if excludeLegacyImmediateFill && record.effectiveIsLegacyImmediateFill {
            return false
        }
        return true
    }

    public func isCountedWin(_ status: SignalOutcomeStatus) -> Bool {
        switch winDefinition {
        case .tp1OrTp2: return status == .hitTP1 || status == .hitTP2
        case .tp2Only: return status == .hitTP2
        }
    }

    public func isCountedInWinRateDenominator(_ status: SignalOutcomeStatus) -> Bool {
        switch winDefinition {
        case .tp1OrTp2: return status == .hitTP1 || status == .hitTP2 || status == .hitSL
        case .tp2Only: return status == .hitTP2 || status == .hitSL // TP1 tracked separately as partial/breakeven
        }
    }
}

public struct SignalOutcomeRecord: Codable, Sendable, Equatable, Identifiable {
    public var id: String { signalId }
    public let signalId: String
    public let symbol: String
    public let marketClass: MarketClass
    public let category: SignalCategory
    public let direction: TradeDirection
    public let predictedProbability: Double
    public let status: SignalOutcomeStatus
    public let netReturnPercent: Double
    public let rMultiple: Double
    public let strategyIds: [String]
    public let hadMacroCatalyst: Bool
    public let resolvedAtEpochSeconds: TimeInterval?
    public let regime: MarketRegime?
    public let killzone: KillzoneSession?
    public let timeframe: Timeframe?
    public let dataProvider: String?
    public let riskRewardRatio: Double?
    public let entryBarCloseEpochSeconds: TimeInterval?
    public let lifecycleStatus: SignalLifecycleStatus?
    public let filledAtEpochSeconds: TimeInterval?
    public let fillWindowBars: Int?
    public let isLegacyImmediateFill: Bool?
    public let origin: SignalOrigin
    public let activeStrategyProfileKey: String
    public let enabledStrategyIDsCSV: String
    public let orderFlowStatus: String
    public let canonicalKey: String?
    public let fillSlippageR: Double?
    public var trapKey: String?

    public init(
        signalId: String,
        symbol: String,
        marketClass: MarketClass,
        category: SignalCategory,
        direction: TradeDirection,
        predictedProbability: Double,
        status: SignalOutcomeStatus,
        netReturnPercent: Double,
        rMultiple: Double,
        strategyIds: [String],
        hadMacroCatalyst: Bool,
        resolvedAtEpochSeconds: TimeInterval?,
        regime: MarketRegime? = nil,
        killzone: KillzoneSession? = nil,
        timeframe: Timeframe? = nil,
        dataProvider: String? = nil,
        riskRewardRatio: Double? = nil,
        entryBarCloseEpochSeconds: TimeInterval? = nil,
        lifecycleStatus: SignalLifecycleStatus? = nil,
        filledAtEpochSeconds: TimeInterval? = nil,
        fillWindowBars: Int? = nil,
        isLegacyImmediateFill: Bool? = nil,
        origin: SignalOrigin = .scanner,
        activeStrategyProfileKey: String = "",
        enabledStrategyIDsCSV: String = "",
        orderFlowStatus: String = "off",
        canonicalKey: String? = nil,
        fillSlippageR: Double? = nil,
        trapKey: String? = nil
    ) {
        self.signalId = signalId
        self.symbol = symbol
        self.marketClass = marketClass
        self.category = category
        self.direction = direction
        self.predictedProbability = predictedProbability
        self.status = status
        self.netReturnPercent = netReturnPercent
        self.rMultiple = rMultiple
        self.strategyIds = strategyIds
        self.hadMacroCatalyst = hadMacroCatalyst
        self.resolvedAtEpochSeconds = resolvedAtEpochSeconds
        self.regime = regime
        self.killzone = killzone
        self.timeframe = timeframe
        self.dataProvider = dataProvider
        self.riskRewardRatio = riskRewardRatio
        self.entryBarCloseEpochSeconds = entryBarCloseEpochSeconds
        self.lifecycleStatus = lifecycleStatus
        self.filledAtEpochSeconds = filledAtEpochSeconds
        self.fillWindowBars = fillWindowBars
        self.isLegacyImmediateFill = isLegacyImmediateFill
        self.origin = origin
        self.activeStrategyProfileKey = activeStrategyProfileKey
        self.enabledStrategyIDsCSV = enabledStrategyIDsCSV
        self.orderFlowStatus = orderFlowStatus
        self.canonicalKey = canonicalKey
        self.fillSlippageR = fillSlippageR
        self.trapKey = trapKey
    }

    enum CodingKeys: String, CodingKey {
        case signalId, symbol, marketClass, category, direction, predictedProbability
        case status, netReturnPercent, rMultiple, strategyIds, hadMacroCatalyst
        case resolvedAtEpochSeconds, regime, killzone, timeframe, dataProvider
        case riskRewardRatio, entryBarCloseEpochSeconds
        case lifecycleStatus, filledAtEpochSeconds, fillWindowBars, isLegacyImmediateFill
        case origin, activeStrategyProfileKey, enabledStrategyIDsCSV, orderFlowStatus
        case canonicalKey, fillSlippageR, trapKey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        signalId = try c.decode(String.self, forKey: .signalId)
        symbol = try c.decode(String.self, forKey: .symbol)
        marketClass = try c.decode(MarketClass.self, forKey: .marketClass)
        category = try c.decode(SignalCategory.self, forKey: .category)
        direction = try c.decode(TradeDirection.self, forKey: .direction)
        predictedProbability = try c.decode(Double.self, forKey: .predictedProbability)
        status = try c.decode(SignalOutcomeStatus.self, forKey: .status)
        netReturnPercent = try c.decode(Double.self, forKey: .netReturnPercent)
        rMultiple = try c.decode(Double.self, forKey: .rMultiple)
        strategyIds = (try? c.decodeIfPresent([String].self, forKey: .strategyIds)) ?? []
        hadMacroCatalyst = (try? c.decodeIfPresent(Bool.self, forKey: .hadMacroCatalyst)) ?? false
        resolvedAtEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .resolvedAtEpochSeconds)
        regime = try c.decodeIfPresent(MarketRegime.self, forKey: .regime)
        killzone = try c.decodeIfPresent(KillzoneSession.self, forKey: .killzone)
        timeframe = try c.decodeIfPresent(Timeframe.self, forKey: .timeframe)
        dataProvider = try c.decodeIfPresent(String.self, forKey: .dataProvider)
        riskRewardRatio = try c.decodeIfPresent(Double.self, forKey: .riskRewardRatio)
        entryBarCloseEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .entryBarCloseEpochSeconds)
        lifecycleStatus = try c.decodeIfPresent(SignalLifecycleStatus.self, forKey: .lifecycleStatus)
        filledAtEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .filledAtEpochSeconds)
        fillWindowBars = try c.decodeIfPresent(Int.self, forKey: .fillWindowBars)
        isLegacyImmediateFill = try c.decodeIfPresent(Bool.self, forKey: .isLegacyImmediateFill)
        origin = (try? c.decodeIfPresent(SignalOrigin.self, forKey: .origin)) ?? .scanner
        activeStrategyProfileKey = (try? c.decodeIfPresent(String.self, forKey: .activeStrategyProfileKey)) ?? ""
        enabledStrategyIDsCSV = (try? c.decodeIfPresent(String.self, forKey: .enabledStrategyIDsCSV)) ?? ""
        orderFlowStatus = (try? c.decodeIfPresent(String.self, forKey: .orderFlowStatus)) ?? "off"
        canonicalKey = try c.decodeIfPresent(String.self, forKey: .canonicalKey)
        fillSlippageR = try c.decodeIfPresent(Double.self, forKey: .fillSlippageR)
        trapKey = try c.decodeIfPresent(String.self, forKey: .trapKey)
    }

    /// Treats pre-upgrade records with empty `activeStrategyProfileKey` as `"legacy_baseline"`.
    public var effectiveStrategyProfileKey: String {
        ActiveStrategyProfile.normalizedKey(activeStrategyProfileKey)
    }

    public var isWin: Bool {
        status == .hitTP1 || status == .hitTP2
    }

    public var isResolved: Bool {
        status == .hitTP1 || status == .hitTP2 || status == .hitSL
    }

    public var isTerminal: Bool {
        switch status {
        case .hitTP1, .hitTP2, .hitSL, .expired, .notFilled, .invalidated:
            return true
        case .pending, .open:
            return false
        }
    }

    /// Pre-v1.4 records lacked `lifecycleStatus` & `isLegacyImmediateFill` and assumed immediate fill on bar close.
    public var effectiveIsLegacyImmediateFill: Bool {
        if let explicit = isLegacyImmediateFill {
            return explicit
        }
        return lifecycleStatus == nil
    }

    public var effectiveLifecycleStatus: SignalLifecycleStatus {
        if let explicit = lifecycleStatus {
            return explicit
        }
        switch status {
        case .pending: return .pending
        case .open: return .open
        case .notFilled: return .notFilled
        case .invalidated: return .invalidated
        case .hitTP1, .hitTP2, .hitSL, .expired: return .resolved
        }
    }
}

public struct StrategyAccuracyStat: Codable, Sendable, Equatable, Identifiable {
    public var id: String { strategyId }
    public let strategyId: String
    public let totalResolved: Int
    public let wins: Int
    public let winRate: Double
    public let expectancyR: Double
    public let winRateCI: WilsonInterval?

    public init(
        strategyId: String,
        totalResolved: Int,
        wins: Int,
        winRate: Double,
        expectancyR: Double,
        winRateCI: WilsonInterval? = nil
    ) {
        self.strategyId = strategyId
        self.totalResolved = totalResolved
        self.wins = wins
        self.winRate = winRate
        self.expectancyR = expectancyR
        self.winRateCI = winRateCI ?? WilsonInterval.compute(wins: wins, total: totalResolved)
    }
}

public struct MarketAccuracyStat: Codable, Sendable, Equatable {
    public let resolvedCount: Int
    public let wins: Int
    public let winRate: Double
    public let winRateCI: WilsonInterval?

    public init(resolvedCount: Int, wins: Int, winRate: Double, winRateCI: WilsonInterval? = nil) {
        self.resolvedCount = resolvedCount
        self.wins = wins
        self.winRate = winRate
        self.winRateCI = winRateCI ?? WilsonInterval.compute(wins: wins, total: resolvedCount)
    }
}

public struct StrategyDiagnosticBreakdown: Codable, Sendable, Equatable, Identifiable {
    public var id: String { strategyId }
    public let strategyId: String
    public let displayName: String
    public let totalSetups: Int
    public let wins: Int
    public let losses: Int
    public let winRate: Double
    public let expectancyR: Double
    public let brierContribution: Double
    public let bestPairs: [String]
    public let worstPairs: [String]
    public let bestRegimes: [String]
    public let worstRegimes: [String]
    public let winRateCI: WilsonInterval?

    public init(
        strategyId: String,
        displayName: String,
        totalSetups: Int,
        wins: Int,
        losses: Int,
        winRate: Double,
        expectancyR: Double,
        brierContribution: Double,
        bestPairs: [String],
        worstPairs: [String],
        bestRegimes: [String],
        worstRegimes: [String],
        winRateCI: WilsonInterval? = nil
    ) {
        self.strategyId = strategyId
        self.displayName = displayName
        self.totalSetups = totalSetups
        self.wins = wins
        self.losses = losses
        self.winRate = winRate
        self.expectancyR = expectancyR
        self.brierContribution = brierContribution
        self.bestPairs = bestPairs
        self.worstPairs = worstPairs
        self.bestRegimes = bestRegimes
        self.worstRegimes = worstRegimes
        self.winRateCI = winRateCI ?? WilsonInterval.compute(wins: wins, total: totalSetups)
    }
}

public enum TrapRespectOutcome: String, Codable, Sendable, Equatable {
    case pending = "PENDING"
    case respected = "RESPECTED"
    case invalidated = "INVALIDATED"
}

public struct TrapAccuracyStats: Sendable, Equatable {
    public let respectedCount: Int
    public let invalidatedCount: Int
    public let backfilledExcludedCount: Int

    public init(respectedCount: Int, invalidatedCount: Int, backfilledExcludedCount: Int = 0) {
        self.respectedCount = respectedCount
        self.invalidatedCount = invalidatedCount
        self.backfilledExcludedCount = backfilledExcludedCount
    }

    public var accuracy: Double? {
        let total = respectedCount + invalidatedCount
        guard total > 0 else { return nil }
        return Double(respectedCount) / Double(total)
    }
}

public enum TrapEvaluationHelper {
    /// Checks strictly forward closed candles (`bar.openTimeEpochSeconds >= trap.triggerEpochSeconds`)
    /// after trap activation to verify whether price invalidated or respected the trap:
    /// - NEVER latches `.respected` on a `1.0x ATR` wick while `.active`.
    /// - Checks **invalidation FIRST** (`bar.low <= invalidationLevel || bar.close < trap.level` for bear trap;
    ///   `bar.high >= invalidationLevel || bar.close > trap.level` for bull trap).
    /// - Marks `.respected` only on `>= 1.5 * safeATR` favorable follow-through or a linked TP1 hit after activation.
    public static func evaluateTrapRespect(
        trap: BehavioralTrap,
        subsequentClosedCandles: [Candle],
        atrReference: Double,
        linkedTP1Hit: Bool = false
    ) -> TrapRespectOutcome {
        guard trap.level.isFinite, trap.level > 0, trap.extremePrice.isFinite, trap.extremePrice > 0 else {
            return trap.state == .invalid ? .invalidated : .pending
        }
        let levelFloor = max(trap.level * 0.002, Double.leastNormalMagnitude)
        let safeATR = (atrReference.isFinite && atrReference > 0)
            ? max(atrReference, levelFloor)
            : levelFloor
        let invalidationLevel = trap.extremePrice
        var dedupByOpen: [TimeInterval: Candle] = [:]
        for bar in subsequentClosedCandles {
            guard bar.isClosed,
                  bar.openTimeEpochSeconds.isFinite,
                  bar.closeTimeEpochSeconds.isFinite,
                  bar.openTimeEpochSeconds >= trap.triggerEpochSeconds,
                  bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                  bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                  bar.high >= max(bar.open, bar.close),
                  bar.low <= min(bar.open, bar.close)
            else { continue }
            dedupByOpen[bar.openTimeEpochSeconds] = bar
        }
        let future = dedupByOpen.values
            .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
            .prefix(24)

        for bar in future {
            switch trap.direction {
            case .bullTrap:
                // Invalidation checked strictly FIRST
                if bar.high >= invalidationLevel || bar.close > trap.level {
                    return .invalidated
                }
                if bar.low <= trap.level - (1.5 * safeATR) {
                    return .respected
                }
            case .bearTrap:
                // Invalidation checked strictly FIRST
                if bar.low <= invalidationLevel || bar.close < trap.level {
                    return .invalidated
                }
                if bar.high >= trap.level + (1.5 * safeATR) {
                    return .respected
                }
            }
        }
        if trap.state == .invalid {
            return .invalidated
        }
        if linkedTP1Hit && (trap.state == .active || trap.state == .returned) {
            return .respected
        }
        return .pending
    }
}

public struct CalibrationSummary: Codable, Sendable, Equatable {
    public let totalSignals: Int
    public let resolvedSignals: Int
    public let tp1Hits: Int
    public let tp2Hits: Int
    public let slHits: Int
    public let tp1PartialsExcluded: Int
    public let notFilledCount: Int
    public let invalidatedCount: Int
    public let openCount: Int
    public let pendingCount: Int
    public let legacyExcludedCount: Int
    public let winRate: Double
    public let winRateCI: WilsonInterval?
    public let expectancyR: Double
    public let brierScore: Double
    public let trapAccuracy: Double?
    public let trapRespectedCount: Int
    public let trapInvalidatedCount: Int
    public let trapBackfilledExcludedCount: Int
    public let macroCatalystHitRate: Double?
    public let strategyRankings: [StrategyAccuracyStat]
    public let marketBreakdown: [MarketClass: Double]
    public let marketStats: [MarketClass: MarketAccuracyStat]
    public let isCalibrationActive: Bool
    public let calibrationSampleCount: Int
    /// Optional Brier score (`nil` when `resolvedSignals == 0`, preventing 0.0 from mimicking a perfect oracle).
    public let effectiveBrierScore: Double?
    /// Strictly causal expanding-window out-of-sample Platt Brier score (`nil` until `N > 100`).
    public let oosBrierScore: Double?
    /// Out-of-sample Brier Skill Score `1 - Brier_OOS / Brier_clim` (`> 0` beats constant climatology).
    public let brierSkillScore: Double?
    /// Out-of-sample 10-bin Expected Calibration Error (`0.0...1.0`, lower is better).
    public let expectedCalibrationError: Double?

    public init(
        totalSignals: Int,
        resolvedSignals: Int,
        tp1Hits: Int,
        tp2Hits: Int,
        slHits: Int,
        tp1PartialsExcluded: Int = 0,
        notFilledCount: Int = 0,
        invalidatedCount: Int = 0,
        openCount: Int = 0,
        pendingCount: Int = 0,
        legacyExcludedCount: Int = 0,
        winRate: Double,
        winRateCI: WilsonInterval? = nil,
        expectancyR: Double,
        brierScore: Double,
        trapAccuracy: Double?,
        trapRespectedCount: Int = 0,
        trapInvalidatedCount: Int = 0,
        trapBackfilledExcludedCount: Int = 0,
        macroCatalystHitRate: Double?,
        strategyRankings: [StrategyAccuracyStat],
        marketBreakdown: [MarketClass: Double],
        marketStats: [MarketClass: MarketAccuracyStat] = [:],
        isCalibrationActive: Bool = false,
        calibrationSampleCount: Int = 0,
        effectiveBrierScore: Double? = nil,
        oosBrierScore: Double? = nil,
        brierSkillScore: Double? = nil,
        expectedCalibrationError: Double? = nil
    ) {
        self.totalSignals = totalSignals
        self.resolvedSignals = resolvedSignals
        self.tp1Hits = tp1Hits
        self.tp2Hits = tp2Hits
        self.slHits = slHits
        self.tp1PartialsExcluded = tp1PartialsExcluded
        self.notFilledCount = notFilledCount
        self.invalidatedCount = invalidatedCount
        self.openCount = openCount
        self.pendingCount = pendingCount
        self.legacyExcludedCount = legacyExcludedCount
        self.winRate = winRate
        self.winRateCI = winRateCI
        self.expectancyR = expectancyR
        self.brierScore = brierScore
        self.trapAccuracy = trapAccuracy
        self.trapRespectedCount = trapRespectedCount
        self.trapInvalidatedCount = trapInvalidatedCount
        self.trapBackfilledExcludedCount = trapBackfilledExcludedCount
        self.macroCatalystHitRate = macroCatalystHitRate
        self.strategyRankings = strategyRankings
        self.marketBreakdown = marketBreakdown
        self.marketStats = marketStats
        self.isCalibrationActive = isCalibrationActive
        self.calibrationSampleCount = calibrationSampleCount
        self.effectiveBrierScore = effectiveBrierScore ?? (resolvedSignals > 0 ? brierScore : nil)
        self.oosBrierScore = oosBrierScore
        self.brierSkillScore = brierSkillScore
        self.expectedCalibrationError = expectedCalibrationError
    }

    enum CodingKeys: String, CodingKey {
        case totalSignals, resolvedSignals, tp1Hits, tp2Hits, slHits, tp1PartialsExcluded
        case notFilledCount, invalidatedCount, openCount, pendingCount, legacyExcludedCount
        case winRate, winRateCI, expectancyR, brierScore, trapAccuracy
        case trapRespectedCount, trapInvalidatedCount, trapBackfilledExcludedCount
        case macroCatalystHitRate, strategyRankings, marketBreakdown, marketStats
        case isCalibrationActive, calibrationSampleCount
        case effectiveBrierScore, oosBrierScore, brierSkillScore, expectedCalibrationError
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalSignals = try c.decode(Int.self, forKey: .totalSignals)
        resolvedSignals = try c.decode(Int.self, forKey: .resolvedSignals)
        tp1Hits = try c.decode(Int.self, forKey: .tp1Hits)
        tp2Hits = try c.decode(Int.self, forKey: .tp2Hits)
        slHits = try c.decode(Int.self, forKey: .slHits)
        tp1PartialsExcluded = (try? c.decodeIfPresent(Int.self, forKey: .tp1PartialsExcluded)) ?? 0
        notFilledCount = (try? c.decodeIfPresent(Int.self, forKey: .notFilledCount)) ?? 0
        invalidatedCount = (try? c.decodeIfPresent(Int.self, forKey: .invalidatedCount)) ?? 0
        openCount = (try? c.decodeIfPresent(Int.self, forKey: .openCount)) ?? 0
        pendingCount = (try? c.decodeIfPresent(Int.self, forKey: .pendingCount)) ?? 0
        legacyExcludedCount = (try? c.decodeIfPresent(Int.self, forKey: .legacyExcludedCount)) ?? 0
        winRate = try c.decode(Double.self, forKey: .winRate)
        winRateCI = try c.decodeIfPresent(WilsonInterval.self, forKey: .winRateCI)
        expectancyR = try c.decode(Double.self, forKey: .expectancyR)
        brierScore = try c.decode(Double.self, forKey: .brierScore)
        trapAccuracy = try c.decodeIfPresent(Double.self, forKey: .trapAccuracy)
        trapRespectedCount = (try? c.decodeIfPresent(Int.self, forKey: .trapRespectedCount)) ?? 0
        trapInvalidatedCount = (try? c.decodeIfPresent(Int.self, forKey: .trapInvalidatedCount)) ?? 0
        trapBackfilledExcludedCount = (try? c.decodeIfPresent(Int.self, forKey: .trapBackfilledExcludedCount)) ?? 0
        macroCatalystHitRate = try c.decodeIfPresent(Double.self, forKey: .macroCatalystHitRate)
        strategyRankings = (try? c.decodeIfPresent([StrategyAccuracyStat].self, forKey: .strategyRankings)) ?? []
        marketBreakdown = (try? c.decodeIfPresent([MarketClass: Double].self, forKey: .marketBreakdown)) ?? [:]
        marketStats = (try? c.decodeIfPresent([MarketClass: MarketAccuracyStat].self, forKey: .marketStats)) ?? [:]
        isCalibrationActive = (try? c.decodeIfPresent(Bool.self, forKey: .isCalibrationActive)) ?? false
        calibrationSampleCount = (try? c.decodeIfPresent(Int.self, forKey: .calibrationSampleCount)) ?? resolvedSignals
        effectiveBrierScore = (try? c.decodeIfPresent(Double.self, forKey: .effectiveBrierScore)) ?? (resolvedSignals > 0 ? brierScore : nil)
        oosBrierScore = try c.decodeIfPresent(Double.self, forKey: .oosBrierScore)
        brierSkillScore = try c.decodeIfPresent(Double.self, forKey: .brierSkillScore)
        expectedCalibrationError = try c.decodeIfPresent(Double.self, forKey: .expectedCalibrationError)
    }
}

public enum PassiveOutcomeEvaluator {
    /// Default entry-zone fill expiration window by timeframe (v1.4).
    public static func defaultFillWindowBars(for timeframe: Timeframe) -> Int {
        switch timeframe {
        case .m15: return 16
        case .m30: return 12
        case .h1: return 12
        case .h4: return 6
        case .d1: return 3
        }
    }

    /// Passively evaluates a historical signal strictly against SUBSEQUENT closed candles using
    /// shared `EntryFillPolicy` bounded two-sided fill rules, fixed planned `1R`, and unified 50/50 partial-TP accounting:
    /// 1. Signal starts `.pending` until a subsequent closed bar fills inside the bounded entry band.
    ///    If a bar opens past the `0.10 * plannedRisk` adverse tolerance (falling knife), returns `.invalidated`.
    /// 2. Before fill: touching TP1 without filling -> `.invalidated`; exceeding `fillWindowBars` -> `.notFilled`.
    /// 3. **Fill-Bar Rule (Pessimistic):** On the fill bar itself, check SL ONLY (TP checks start on the NEXT bar).
    /// 4. **Same-Bar Rule (Pessimistic):** On any subsequent bar after fill, SL beats TP (unless TP1 already hit on a prior bar).
    /// 5. Deducts realistic round-trip fee + slippage costs anchored strictly to planned `1R`.
    public static func evaluate(
        signal: TradeSignal,
        subsequentClosedCandles: [Candle],
        roundTripCostBps: Double? = nil,
        maxLookforwardBars: Int = 48,
        fillWindowBars: Int? = nil
    ) -> SignalOutcomeRecord {
        let prob = min(0.99, max(0.01, signal.confidencePercent / 100.0))
        let strategyIds = signal.alignedStrategies.map(\.id)
        let hasMacro = signal.postNewsCatalystBadge != nil
        let effectiveFillWindow = max(1, fillWindowBars ?? defaultFillWindowBars(for: signal.timeframe))
        let effectiveMaxLookforward = max(1, maxLookforwardBars)
        let maxRunnerBars = 2 * effectiveFillWindow
        let canonical = CanonicalSignalKey.make(for: signal)
        let resolvedTrapKey: String? = {
            guard signal.category == .trapAlert,
                  let td = signal.trapDirection,
                  let matchingTrap = signal.overlays.traps.last(where: { $0.direction == td && $0.isActionable })
                    ?? signal.overlays.traps.last(where: { $0.direction == td })
            else { return nil }
            return "\(matchingTrap.symbol)|\(signal.timeframe.rawValue)|\(matchingTrap.direction.rawValue)|\(Int(matchingTrap.triggerEpochSeconds))"
        }()

        func makeRecord(
            status: SignalOutcomeStatus,
            lifecycle: SignalLifecycleStatus,
            netReturnPercent: Double,
            rMultiple: Double,
            filledAt: TimeInterval?,
            resolvedAt: TimeInterval?,
            fillSlippageR: Double? = nil
        ) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: signal.id,
                symbol: signal.symbol,
                marketClass: signal.marketClass,
                category: signal.category,
                direction: signal.direction,
                predictedProbability: prob,
                status: status,
                netReturnPercent: netReturnPercent,
                rMultiple: rMultiple,
                strategyIds: strategyIds,
                hadMacroCatalyst: hasMacro,
                resolvedAtEpochSeconds: resolvedAt,
                regime: signal.regime,
                killzone: signal.killzone,
                timeframe: signal.timeframe,
                dataProvider: signal.dataProvider,
                riskRewardRatio: signal.levels?.riskRewardRatio,
                entryBarCloseEpochSeconds: signal.barCloseEpochSeconds,
                lifecycleStatus: lifecycle,
                filledAtEpochSeconds: filledAt,
                fillWindowBars: effectiveFillWindow,
                isLegacyImmediateFill: false,
                origin: signal.origin,
                activeStrategyProfileKey: signal.activeStrategyProfileKey,
                enabledStrategyIDsCSV: signal.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ","),
                orderFlowStatus: signal.orderFlowStatus,
                canonicalKey: canonical,
                fillSlippageR: fillSlippageR,
                trapKey: resolvedTrapKey
            )
        }

        guard let lv = signal.levels,
              signal.direction == .long || signal.direction == .short,
              lv.entryLow.isFinite, lv.entryHigh.isFinite, lv.entryMid.isFinite,
              lv.stopLoss.isFinite, lv.tp1.isFinite, lv.tp2.isFinite,
              lv.entryLow > 0, lv.entryHigh > 0, lv.entryMid > 0,
              lv.stopLoss > 0, lv.tp1 > 0
        else {
            return makeRecord(
                status: .expired,
                lifecycle: .resolved,
                netReturnPercent: 0,
                rMultiple: 0,
                filledAt: nil,
                resolvedAt: nil
            )
        }

        let orderedLow = min(lv.entryLow, lv.entryHigh)
        let orderedHigh = max(lv.entryLow, lv.entryHigh)
        let validGeometry: Bool = (signal.direction == .long)
            ? (lv.stopLoss < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.tp1 && lv.stopLoss < lv.entryMid && lv.entryMid < lv.tp1)
            : (lv.tp1 < orderedLow && orderedLow <= orderedHigh && orderedHigh < lv.stopLoss && lv.tp1 < lv.entryMid && lv.entryMid < lv.stopLoss)
        guard validGeometry else {
            return makeRecord(
                status: .invalidated,
                lifecycle: .invalidated,
                netReturnPercent: 0,
                rMultiple: 0,
                filledAt: nil,
                resolvedAt: nil
            )
        }

        let effectiveCostBps = roundTripCostBps ?? signal.marketClass.defaultRoundTripCostBps
        let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: lv.entryMid, stopLoss: lv.stopLoss)

        let tol = max(abs(lv.entryMid) * 1e-9, Double.leastNormalMagnitude)
        let hasDistinctTP2: Bool = lv.isTP2Enabled && (
            (signal.direction == .long && lv.tp2 > lv.tp1 + tol) ||
            (signal.direction == .short && lv.tp2 < lv.tp1 - tol)
        )

        // Strictly sanitize and deduplicate subsequent closed bars by open timestamp.
        var dedupByOpen: [TimeInterval: Candle] = [:]
        dedupByOpen.reserveCapacity(subsequentClosedCandles.count)
        for bar in subsequentClosedCandles {
            guard bar.isClosed,
                  bar.openTimeEpochSeconds.isFinite,
                  bar.closeTimeEpochSeconds.isFinite,
                  bar.openTimeEpochSeconds > 0,
                  bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds,
                  bar.openTimeEpochSeconds >= signal.barCloseEpochSeconds,
                  bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                  bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                  bar.high >= max(bar.open, bar.close),
                  bar.low <= min(bar.open, bar.close)
            else { continue }
            dedupByOpen[bar.openTimeEpochSeconds] = bar
        }
        let futureBars = Array(
            dedupByOpen.values
                .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
                .prefix(effectiveMaxLookforward)
        )

        var isFilled = false
        var fillAnchorPrice: Double = lv.entryMid
        var recordedSlippageR: Double? = nil
        var filledAt: TimeInterval? = nil
        var barsWithoutFill = 0
        var hitTP1 = false
        var runnerBarsElapsed = 0

        for bar in futureBars {
            if !isFilled {
                let decision = EntryFillPolicy.evaluateBar(
                    bar: bar,
                    direction: signal.direction,
                    entryZoneLow: orderedLow,
                    entryZoneHigh: orderedHigh,
                    entryPrice: lv.entryMid,
                    stopLoss: lv.stopLoss
                )

                switch decision {
                case .invalidatedPreEntry:
                    return makeRecord(
                        status: .invalidated,
                        lifecycle: .invalidated,
                        netReturnPercent: 0,
                        rMultiple: 0,
                        filledAt: nil,
                        resolvedAt: bar.closeTimeEpochSeconds
                    )

                case .fill(let fillP, let slippageR):
                    isFilled = true
                    fillAnchorPrice = fillP
                    recordedSlippageR = slippageR
                    filledAt = bar.closeTimeEpochSeconds

                    // Fill-Bar Rule: check SL ONLY on the fill bar (pessimistic). TP checks start on the NEXT bar.
                    let slHitOnFillBar = (signal.direction == .long)
                        ? (bar.low <= lv.stopLoss)
                        : (bar.high >= lv.stopLoss)
                    if slHitOnFillBar {
                        let finalR = EntryFillPolicy.finalizedLossNetR(
                            fillAnchor: fillAnchorPrice,
                            entryPrice: lv.entryMid,
                            stopLoss: lv.stopLoss,
                            direction: signal.direction,
                            roundTripCostBps: effectiveCostBps
                        )
                        return makeRecord(
                            status: .hitSL,
                            lifecycle: .resolved,
                            netReturnPercent: finalR * plannedRiskPct,
                            rMultiple: finalR,
                            filledAt: filledAt,
                            resolvedAt: bar.closeTimeEpochSeconds,
                            fillSlippageR: recordedSlippageR
                        )
                    }
                    continue

                case .pending:
                    // Pre-fill invalidation on TP side: bar reaches TP1 without ever pulling back to fill
                    let reachedTP1BeforeFill = (signal.direction == .long)
                        ? (bar.high >= lv.tp1)
                        : (bar.low <= lv.tp1)

                    if reachedTP1BeforeFill {
                        return makeRecord(
                            status: .invalidated,
                            lifecycle: .invalidated,
                            netReturnPercent: 0,
                            rMultiple: 0,
                            filledAt: nil,
                            resolvedAt: bar.closeTimeEpochSeconds
                        )
                    }

                    barsWithoutFill += 1
                    if barsWithoutFill >= effectiveFillWindow {
                        return makeRecord(
                            status: .notFilled,
                            lifecycle: .notFilled,
                            netReturnPercent: 0,
                            rMultiple: 0,
                            filledAt: nil,
                            resolvedAt: bar.closeTimeEpochSeconds
                        )
                    }
                    continue
                }
            }

            // Strictly post-fill bars: pessimistic same-bar SL-first resolution + unified 50/50 partial-TP accounting
            let wasAlreadyHitTP1 = hitTP1
            if signal.direction == .long {
                let beFloor = max(fillAnchorPrice, lv.stopLoss)
                if hitTP1 && bar.low <= beFloor {
                    let finalR = EntryFillPolicy.finalizedTP1NetR(
                        tp1: lv.tp1,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .long,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: hasDistinctTP2
                    )
                    return makeRecord(
                        status: .hitTP1,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if bar.low <= lv.stopLoss {
                    let finalR = EntryFillPolicy.finalizedLossNetR(
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .long,
                        roundTripCostBps: effectiveCostBps
                    )
                    return makeRecord(
                        status: .hitSL,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if hasDistinctTP2 && bar.high >= lv.tp2 {
                    let finalR = EntryFillPolicy.finalizedTP2NetR(
                        tp1: lv.tp1,
                        tp2: lv.tp2,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .long,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: true
                    )
                    return makeRecord(
                        status: .hitTP2,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if !hitTP1 && bar.high >= lv.tp1 {
                    if !hasDistinctTP2 {
                        let finalR = EntryFillPolicy.finalizedTP1NetR(
                            tp1: lv.tp1,
                            fillAnchor: fillAnchorPrice,
                            entryPrice: lv.entryMid,
                            stopLoss: lv.stopLoss,
                            direction: .long,
                            roundTripCostBps: effectiveCostBps,
                            hasDistinctTP2: false
                        )
                        return makeRecord(
                            status: .hitTP1,
                            lifecycle: .resolved,
                            netReturnPercent: finalR * plannedRiskPct,
                            rMultiple: finalR,
                            filledAt: filledAt,
                            resolvedAt: bar.closeTimeEpochSeconds,
                            fillSlippageR: recordedSlippageR
                        )
                    }
                    hitTP1 = true
                }
            } else {
                let beCeiling = min(fillAnchorPrice, lv.stopLoss)
                if hitTP1 && bar.high >= beCeiling {
                    let finalR = EntryFillPolicy.finalizedTP1NetR(
                        tp1: lv.tp1,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .short,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: hasDistinctTP2
                    )
                    return makeRecord(
                        status: .hitTP1,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if bar.high >= lv.stopLoss {
                    let finalR = EntryFillPolicy.finalizedLossNetR(
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .short,
                        roundTripCostBps: effectiveCostBps
                    )
                    return makeRecord(
                        status: .hitSL,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if hasDistinctTP2 && bar.low <= lv.tp2 {
                    let finalR = EntryFillPolicy.finalizedTP2NetR(
                        tp1: lv.tp1,
                        tp2: lv.tp2,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: .short,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: true
                    )
                    return makeRecord(
                        status: .hitTP2,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                if !hitTP1 && bar.low <= lv.tp1 {
                    if !hasDistinctTP2 {
                        let finalR = EntryFillPolicy.finalizedTP1NetR(
                            tp1: lv.tp1,
                            fillAnchor: fillAnchorPrice,
                            entryPrice: lv.entryMid,
                            stopLoss: lv.stopLoss,
                            direction: .short,
                            roundTripCostBps: effectiveCostBps,
                            hasDistinctTP2: false
                        )
                        return makeRecord(
                            status: .hitTP1,
                            lifecycle: .resolved,
                            netReturnPercent: finalR * plannedRiskPct,
                            rMultiple: finalR,
                            filledAt: filledAt,
                            resolvedAt: bar.closeTimeEpochSeconds,
                            fillSlippageR: recordedSlippageR
                        )
                    }
                    hitTP1 = true
                }
            }

            // Align runner expiry window with SignalJournalEngine (`2 * defaultFillWindowBars(for: timeframe)`)
            // stamping actual exit bar closeTime (never backdating resolvedAt to tp1Time).
            if wasAlreadyHitTP1 {
                runnerBarsElapsed += 1
                if runnerBarsElapsed >= maxRunnerBars {
                    let finalR = EntryFillPolicy.finalizedTP1NetR(
                        tp1: lv.tp1,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: signal.direction,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: hasDistinctTP2
                    )
                    return makeRecord(
                        status: .hitTP1,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: bar.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
            }
        }

        if isFilled {
            if futureBars.count >= effectiveMaxLookforward {
                if hitTP1 {
                    let finalR = EntryFillPolicy.finalizedTP1NetR(
                        tp1: lv.tp1,
                        fillAnchor: fillAnchorPrice,
                        entryPrice: lv.entryMid,
                        stopLoss: lv.stopLoss,
                        direction: signal.direction,
                        roundTripCostBps: effectiveCostBps,
                        hasDistinctTP2: hasDistinctTP2
                    )
                    return makeRecord(
                        status: .hitTP1,
                        lifecycle: .resolved,
                        netReturnPercent: finalR * plannedRiskPct,
                        rMultiple: finalR,
                        filledAt: filledAt,
                        resolvedAt: futureBars.last?.closeTimeEpochSeconds,
                        fillSlippageR: recordedSlippageR
                    )
                }
                return makeRecord(
                    status: .expired,
                    lifecycle: .resolved,
                    netReturnPercent: 0,
                    rMultiple: 0,
                    filledAt: filledAt,
                    resolvedAt: futureBars.last?.closeTimeEpochSeconds,
                    fillSlippageR: recordedSlippageR
                )
            }
            return makeRecord(
                status: .open,
                lifecycle: .open,
                netReturnPercent: 0,
                rMultiple: 0,
                filledAt: filledAt,
                resolvedAt: nil,
                fillSlippageR: recordedSlippageR
            )
        }

        return makeRecord(
            status: .pending,
            lifecycle: .pending,
            netReturnPercent: 0,
            rMultiple: 0,
            filledAt: nil,
            resolvedAt: nil
        )
    }

    /// Reconciles `SignalOutcomeRecord` rows with forward-only, non-quarantined `TrackedJournalTrade` rows
    /// on one `CanonicalSignalKey` (with one-time legacy fallback matcher), crediting `.winTrackingTP2` TP1 hits
    /// into `tp1Hits`, `winRate`, `strategyBreakdowns`, and `marketStats`.
    public static func reconcileWithJournal(
        records: [SignalOutcomeRecord],
        journalEntries: [TrackedJournalTrade]
    ) -> [SignalOutcomeRecord] {
        var merged: [SignalOutcomeRecord] = records
        var indexByCanonical: [String: Int] = [:]
        for (idx, rec) in merged.enumerated() {
            if let key = CanonicalSignalKey.make(for: rec) {
                indexByCanonical[key] = idx
            }
        }

        // Exclude both lookahead-quarantined trades AND live-tick-driven resolutions so unclosed
        // display/live ticks NEVER leak into closed-candle Win Rate or Brier calibration.
        let validJournal = journalEntries.filter {
            !$0.isLookaheadQuarantined && !$0.isLiveTickDrivenResolution
        }

        for trade in validJournal {
            let key = CanonicalSignalKey.make(for: trade)
            let mappedStatus: SignalOutcomeStatus
            let mappedLifecycle: SignalLifecycleStatus
            let rValue: Double
            let resolvedAt: TimeInterval?

            switch trade.status {
            case .pending:
                mappedStatus = .pending
                mappedLifecycle = .pending
                rValue = 0.0
                resolvedAt = nil
            case .live:
                mappedStatus = .open
                mappedLifecycle = .open
                rValue = 0.0
                resolvedAt = nil
            case .winTrackingTP2:
                mappedStatus = .hitTP1
                mappedLifecycle = .resolved
                rValue = trade.realizedR ?? EntryFillPolicy.partialTP1LockedR(
                    tp1: trade.target1,
                    fillAnchor: trade.anchorEntryPrice,
                    entryPrice: trade.entryPrice,
                    stopLoss: trade.stopLoss,
                    direction: trade.direction,
                    roundTripCostBps: trade.assetClass.defaultRoundTripCostBps,
                    hasDistinctTP2: trade.hasDistinctTP2
                )
                resolvedAt = trade.tp1HitAt ?? trade.lastEvaluatedAt
            case .winTP1:
                mappedStatus = .hitTP1
                mappedLifecycle = .resolved
                rValue = trade.realizedR ?? trade.effectiveRMultiple
                resolvedAt = trade.closedAt ?? trade.tp1HitAt
            case .winTP2:
                mappedStatus = .hitTP2
                mappedLifecycle = .resolved
                rValue = trade.realizedR ?? trade.effectiveRMultiple
                resolvedAt = trade.closedAt
            case .loss:
                mappedStatus = .hitSL
                mappedLifecycle = .resolved
                rValue = trade.realizedR ?? -1.0
                resolvedAt = trade.closedAt
            case .expired:
                let reasonLower = (trade.forensics?.exitReason ?? "").lowercased()
                if reasonLower.contains("invalidated") {
                    mappedStatus = .invalidated
                    mappedLifecycle = .invalidated
                } else {
                    mappedStatus = .notFilled
                    mappedLifecycle = .notFilled
                }
                rValue = 0.0
                resolvedAt = trade.closedAt
            }

            let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: trade.entryPrice, stopLoss: trade.stopLoss)
            let plannedRR = EntryFillPolicy.grossR(
                markPrice: trade.target1,
                fillAnchor: trade.entryPrice,
                entryPrice: trade.entryPrice,
                stopLoss: trade.stopLoss,
                direction: trade.direction
            )
            let journalRecord = SignalOutcomeRecord(
                signalId: trade.id,
                symbol: trade.symbol,
                marketClass: trade.assetClass,
                category: CanonicalSignalKey.category(for: trade.section),
                direction: trade.direction,
                predictedProbability: min(0.99, max(0.01, trade.score / 100.0)),
                status: mappedStatus,
                netReturnPercent: rValue * plannedRiskPct,
                rMultiple: rValue,
                strategyIds: trade.matchedStrategyIDs,
                hadMacroCatalyst: trade.matchedStrategyIDs.contains(StrategyID.macroSurpriseCatalyst.rawValue),
                resolvedAtEpochSeconds: resolvedAt,
                regime: trade.forensics?.regime,
                killzone: trade.forensics?.killzone,
                timeframe: trade.timeframe,
                dataProvider: trade.forensics?.dataProvider,
                riskRewardRatio: plannedRR.isFinite ? plannedRR : nil,
                entryBarCloseEpochSeconds: CanonicalSignalKey.resolvedBarCloseEpoch(for: trade),
                lifecycleStatus: mappedLifecycle,
                filledAtEpochSeconds: trade.filledAt,
                fillWindowBars: defaultFillWindowBars(for: trade.timeframe),
                isLegacyImmediateFill: false,
                origin: trade.origin,
                activeStrategyProfileKey: trade.activeStrategyProfileKey,
                enabledStrategyIDsCSV: trade.matchedStrategyIDs.sorted().joined(separator: ","),
                orderFlowStatus: trade.orderFlowStatus,
                canonicalKey: key,
                fillSlippageR: trade.fillSlippageR,
                trapKey: trade.trapKey ?? trade.forensics?.trapKey
            )

            let existingIdx: Int? = indexByCanonical[key] ?? merged.firstIndex(where: {
                CanonicalSignalKey.legacyMatches(outcome: $0, trade: trade)
            })

            if let idx = existingIdx {
                let existing = merged[idx]
                // Monotonic progression check:
                // 1. Non-resolved -> resolved, or `.pending` lifecycle advance (`.open`/`.notFilled`/`.invalidated`),
                //    or `.open` terminal expiry/invalidation
                // 2. Active TP1 runner (`.hitTP1`) upgrading to finalized `.hitTP2`
                // 3. Active TP1 runner (`.winTrackingTP2` -> `.hitTP1`) finalizing to `.winTP1` with updated net R
                //    (deducting leg-2 exit friction) or actual exit timestamp
                let shouldUpdate: Bool = {
                    if !existing.isResolved && journalRecord.isResolved {
                        return true
                    }
                    if existing.status == .pending && journalRecord.status != .pending {
                        return true
                    }
                    if existing.status == .open
                        && (journalRecord.status == .expired || journalRecord.status == .notFilled || journalRecord.status == .invalidated) {
                        return true
                    }
                    if existing.status == .hitTP1 && journalRecord.status == .hitTP2 {
                        return true
                    }
                    if existing.status == .hitTP1 && journalRecord.status == .hitTP1 && trade.status == .winTP1 {
                        let rChanged = abs(existing.rMultiple - journalRecord.rMultiple) > 1e-6
                        let resolvedAdvanced = (journalRecord.resolvedAtEpochSeconds ?? 0) > (existing.resolvedAtEpochSeconds ?? 0) + 1e-6
                        if rChanged || resolvedAdvanced {
                            return true
                        }
                    }
                    return false
                }()

                if shouldUpdate {
                    let combinedStrategies = existing.strategyIds.isEmpty ? journalRecord.strategyIds : existing.strategyIds
                    let resolvedOrigin: SignalOrigin = (existing.origin != .scanner) ? existing.origin : journalRecord.origin
                    merged[idx] = SignalOutcomeRecord(
                        signalId: existing.signalId,
                        symbol: existing.symbol,
                        marketClass: existing.marketClass,
                        category: existing.category,
                        direction: existing.direction,
                        predictedProbability: existing.predictedProbability,
                        status: journalRecord.status,
                        netReturnPercent: journalRecord.netReturnPercent,
                        rMultiple: journalRecord.rMultiple,
                        strategyIds: combinedStrategies,
                        hadMacroCatalyst: existing.hadMacroCatalyst || journalRecord.hadMacroCatalyst,
                        resolvedAtEpochSeconds: journalRecord.resolvedAtEpochSeconds,
                        regime: existing.regime ?? journalRecord.regime,
                        killzone: existing.killzone ?? journalRecord.killzone,
                        timeframe: existing.timeframe ?? journalRecord.timeframe,
                        dataProvider: existing.dataProvider ?? journalRecord.dataProvider,
                        riskRewardRatio: existing.riskRewardRatio ?? journalRecord.riskRewardRatio,
                        entryBarCloseEpochSeconds: existing.entryBarCloseEpochSeconds ?? journalRecord.entryBarCloseEpochSeconds,
                        lifecycleStatus: journalRecord.lifecycleStatus,
                        filledAtEpochSeconds: existing.filledAtEpochSeconds ?? journalRecord.filledAtEpochSeconds,
                        fillWindowBars: existing.fillWindowBars ?? journalRecord.fillWindowBars,
                        isLegacyImmediateFill: false,
                        origin: resolvedOrigin,
                        activeStrategyProfileKey: existing.activeStrategyProfileKey.isEmpty ? journalRecord.activeStrategyProfileKey : existing.activeStrategyProfileKey,
                        enabledStrategyIDsCSV: existing.enabledStrategyIDsCSV.isEmpty ? journalRecord.enabledStrategyIDsCSV : existing.enabledStrategyIDsCSV,
                        orderFlowStatus: existing.orderFlowStatus == "off" ? journalRecord.orderFlowStatus : existing.orderFlowStatus,
                        canonicalKey: key,
                        fillSlippageR: existing.fillSlippageR ?? journalRecord.fillSlippageR,
                        trapKey: existing.trapKey ?? journalRecord.trapKey
                    )
                } else if existing.trapKey == nil, let jtKey = journalRecord.trapKey, !jtKey.isEmpty {
                    var enriched = existing
                    enriched.trapKey = jtKey
                    merged[idx] = enriched
                }
            } else {
                indexByCanonical[key] = merged.count
                merged.append(journalRecord)
            }
        }

        return merged
    }

    /// Computes per-strategy win/loss/expectancy/Brier contribution plus Wilson 95% CI and best/worst pairs & regimes.
    /// Always populates whenever `resolvedSignals > 0` (never gated on `isCalibrationActive`).
    public static func analyzeStrategyPerformance(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .legacyAll
    ) -> [StrategyDiagnosticBreakdown] {
        let scopedResolved = records.filter { filter.matchesRecord($0) && $0.isResolved }
        var groupedAll: [String: [SignalOutcomeRecord]] = [:]
        for rec in scopedResolved {
            for sid in Set(rec.strategyIds) {
                groupedAll[sid, default: []].append(rec)
            }
        }

        return groupedAll.compactMap { sid, allItems -> StrategyDiagnosticBreakdown? in
            let countedItems = allItems.filter { filter.isCountedInWinRateDenominator($0.status) }
            guard !countedItems.isEmpty else { return nil }
            let wins = countedItems.filter { filter.isCountedWin($0.status) }.count
            let losses = countedItems.count - wins
            let winRate = Double(wins) / Double(max(countedItems.count, 1))
            // Compute expectancyR across ALL resolved filled trades (including .hitTP1 partials even under .tp2Only),
            // matching `summarize` and `strategyRankings` 1:1.
            let expR = allItems.reduce(0.0) { $0 + $1.rMultiple } / Double(max(allItems.count, 1))
            let brier = countedItems.reduce(0.0) { acc, rec in
                let y = filter.isCountedWin(rec.status) ? 1.0 : 0.0
                let d = rec.predictedProbability - y
                return acc + d * d
            } / Double(max(countedItems.count, 1))

            let byPair = Dictionary(grouping: allItems, by: \.symbol).map { sym, list in
                (sym, list.reduce(0.0) { $0 + $1.rMultiple } / Double(max(list.count, 1)))
            }
            let bestPairs = byPair.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
            let worstPairs = byPair.filter { $0.1 <= 0 }.sorted { $0.1 < $1.1 }.prefix(3).map(\.0)

            let byRegime = Dictionary(grouping: allItems, by: { $0.regime?.badgeLabel ?? "UNKNOWN" }).map { reg, list in
                (reg, list.reduce(0.0) { $0 + $1.rMultiple } / Double(max(list.count, 1)))
            }
            let bestRegimes = byRegime.filter { $0.1 > 0 }.sorted { $0.1 > $1.1 }.prefix(2).map(\.0)
            let worstRegimes = byRegime.filter { $0.1 <= 0 }.sorted { $0.1 < $1.1 }.prefix(2).map(\.0)

            let prettyName = StrategyID.displayName(forRawKey: sid)

            return StrategyDiagnosticBreakdown(
                strategyId: sid,
                displayName: prettyName,
                totalSetups: countedItems.count,
                wins: wins,
                losses: losses,
                winRate: winRate,
                expectancyR: expR,
                brierContribution: brier,
                bestPairs: bestPairs,
                worstPairs: worstPairs,
                bestRegimes: bestRegimes,
                worstRegimes: worstRegimes,
                winRateCI: WilsonInterval.compute(wins: wins, total: countedItems.count)
            )
        }.sorted { $0.expectancyR > $1.expectancyR }
    }

    /// Computes Brier score (`mean((p - y)^2)`), win-rate + Wilson 95% CI, expectancy, trap accuracy,
    /// macro hit rate, lifecycle counts, legacy exclusion counts, and per-strategy/per-market stats.
    public static func summarize(
        records: [SignalOutcomeRecord],
        trapStats: TrapAccuracyStats? = nil,
        filter: CalibrationFilterConfig = .legacyAll
    ) -> CalibrationSummary {
        let legacyExcludedCount: Int
        if filter.excludeLegacyImmediateFill {
            legacyExcludedCount = records.filter {
                filter.matchesRecordIgnoringLegacyFlag($0) && $0.effectiveIsLegacyImmediateFill && $0.isResolved
            }.count
        } else {
            legacyExcludedCount = 0
        }

        // Compute pendingCount before filled-only filtering
        let scoped = records.filter { filter.matchesRecord($0) }
        let pendingCount = scoped.filter { $0.status == .pending }.count
        let notFilledCount = scoped.filter { $0.status == .notFilled }.count
        let invalidatedCount = scoped.filter { $0.status == .invalidated }.count
        let openCount = scoped.filter { $0.status == .open }.count

        let allResolved = scoped.filter(\.isResolved)
        let counted = allResolved.filter { filter.isCountedInWinRateDenominator($0.status) }

        let tp1 = allResolved.filter { $0.status == .hitTP1 }.count
        let tp2 = allResolved.filter { $0.status == .hitTP2 }.count
        let sl = allResolved.filter { $0.status == .hitSL }.count
        let tp1PartialsExcluded = (filter.winDefinition == .tp2Only) ? tp1 : 0
        let wins = counted.filter { filter.isCountedWin($0.status) }.count

        let winRate = counted.isEmpty ? 0.0 : Double(wins) / Double(counted.count)
        let winRateCI = WilsonInterval.compute(wins: wins, total: counted.count)
        // Compute expectancyR across ALL resolved filled trades (including .hitTP1 partials even under .tp2Only)
        // so partial profits are never dropped from realized expectancy.
        let expectancyR = allResolved.isEmpty ? 0.0 : allResolved.reduce(0.0) { $0 + $1.rMultiple } / Double(allResolved.count)

        let brier: Double
        let effectiveBrier: Double?
        if counted.isEmpty {
            brier = 0.0
            effectiveBrier = nil
        } else {
            let sumSq = counted.reduce(0.0) { acc, rec in
                let y = filter.isCountedWin(rec.status) ? 1.0 : 0.0
                let diff = rec.predictedProbability - y
                return acc + diff * diff
            }
            let meanBrier = sumSq / Double(counted.count)
            brier = meanBrier
            effectiveBrier = meanBrier
        }

        let oosMetrics = ConfidenceCalibrator.evaluateOutOfSample(records: records, filter: filter)

        let trapAcc: Double?
        let trapRespected: Int
        let trapInvalidated: Int
        let trapBackfilledExcluded: Int
        if let ts = trapStats {
            trapAcc = ts.accuracy
            trapRespected = ts.respectedCount
            trapInvalidated = ts.invalidatedCount
            trapBackfilledExcluded = ts.backfilledExcludedCount
        } else {
            let trapResolved = records.filter { rec in
                guard rec.category == .trapAlert else { return false }
                if filter.excludeLegacyImmediateFill && rec.effectiveIsLegacyImmediateFill { return false }
                let confPct = rec.predictedProbability * 100.0
                if filter.minimumConfidencePercent > 0 && confPct + 1e-6 < filter.minimumConfidencePercent { return false }
                if filter.minimumRiskReward > 0 {
                    guard let rr = rec.riskRewardRatio, rr + 1e-6 >= filter.minimumRiskReward else { return false }
                }
                return filter.isCountedInWinRateDenominator(rec.status)
            }
            trapRespected = trapResolved.filter { filter.isCountedWin($0.status) }.count
            trapInvalidated = trapResolved.count - trapRespected
            trapBackfilledExcluded = 0
            trapAcc = trapResolved.isEmpty ? nil : Double(trapRespected) / Double(trapResolved.count)
        }

        let macroResolved = counted.filter(\.hadMacroCatalyst)
        let macroHit: Double? = macroResolved.isEmpty ? nil : Double(macroResolved.filter { filter.isCountedWin($0.status) }.count) / Double(macroResolved.count)

        // Per-strategy rankings with Wilson 95% CI (populated whenever resolvedSignals > 0).
        // Expectancy R uses ALL resolved filled trades for each strategy (preserving .hitTP1 partials under .tp2Only).
        var stratMap: [String: (wins: Int, total: Int, rSum: Double, rCount: Int)] = [:]
        for rec in allResolved {
            let isInDenom = filter.isCountedInWinRateDenominator(rec.status)
            let isCountedWin = isInDenom && filter.isCountedWin(rec.status)
            for sid in Set(rec.strategyIds) {
                var entry = stratMap[sid] ?? (0, 0, 0.0, 0)
                if isInDenom {
                    entry.total += 1
                    if isCountedWin { entry.wins += 1 }
                }
                entry.rSum += rec.rMultiple
                entry.rCount += 1
                stratMap[sid] = entry
            }
        }
        let rankings = stratMap.compactMap { key, val -> StrategyAccuracyStat? in
            guard val.total > 0 else { return nil }
            return StrategyAccuracyStat(
                strategyId: key,
                totalResolved: val.total,
                wins: val.wins,
                winRate: Double(val.wins) / Double(max(val.total, 1)),
                expectancyR: val.rSum / Double(max(val.rCount, 1)),
                winRateCI: WilsonInterval.compute(wins: val.wins, total: val.total)
            )
        }.sorted { $0.expectancyR > $1.expectancyR }

        var marketBreakdown: [MarketClass: Double] = [:]
        var marketStats: [MarketClass: MarketAccuracyStat] = [:]
        for mc in MarketClass.allCases {
            let slice = counted.filter { $0.marketClass == mc }
            if !slice.isEmpty {
                let mWins = slice.filter { filter.isCountedWin($0.status) }.count
                let rate = Double(mWins) / Double(slice.count)
                marketBreakdown[mc] = rate
                marketStats[mc] = MarketAccuracyStat(
                    resolvedCount: slice.count,
                    wins: mWins,
                    winRate: rate,
                    winRateCI: WilsonInterval.compute(wins: mWins, total: slice.count)
                )
            }
        }

        return CalibrationSummary(
            totalSignals: scoped.count,
            resolvedSignals: counted.count,
            tp1Hits: tp1,
            tp2Hits: tp2,
            slHits: sl,
            tp1PartialsExcluded: tp1PartialsExcluded,
            notFilledCount: notFilledCount,
            invalidatedCount: invalidatedCount,
            openCount: openCount,
            pendingCount: pendingCount,
            legacyExcludedCount: legacyExcludedCount,
            winRate: winRate,
            winRateCI: winRateCI,
            expectancyR: expectancyR,
            brierScore: brier,
            trapAccuracy: trapAcc,
            trapRespectedCount: trapRespected,
            trapInvalidatedCount: trapInvalidated,
            trapBackfilledExcludedCount: trapBackfilledExcluded,
            macroCatalystHitRate: macroHit,
            strategyRankings: rankings,
            marketBreakdown: marketBreakdown,
            marketStats: marketStats,
            isCalibrationActive: counted.count >= ConfidenceCalibrator.minimumSamples,
            calibrationSampleCount: counted.count,
            effectiveBrierScore: effectiveBrier,
            oosBrierScore: oosMetrics?.oosBrierScore,
            brierSkillScore: oosMetrics?.brierSkillScore,
            expectedCalibrationError: oosMetrics?.expectedCalibrationError
        )
    }
}
