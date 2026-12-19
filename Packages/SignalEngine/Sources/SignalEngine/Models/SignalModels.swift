import Foundation

public struct TradeLevels: Codable, Sendable, Equatable, Hashable {
    public let entryLow: Double
    public let entryHigh: Double
    public let entryMid: Double
    public let stopLoss: Double
    public let tp1: Double
    public let tp2: Double
    public let riskPercent: Double
    public let reward1Percent: Double
    public let reward2Percent: Double
    public let riskRewardRatio: Double
    public let tp2RiskRewardRatio: Double
    public let isTP2Enabled: Bool
    /// Net TP1 risk-reward ratio after round-trip trading friction (additive optional; nil on legacy records).
    public let netRiskRewardRatio: Double?

    public init(
        entryLow: Double,
        entryHigh: Double,
        entryMid: Double,
        stopLoss: Double,
        tp1: Double,
        tp2: Double,
        riskPercent: Double,
        reward1Percent: Double,
        reward2Percent: Double,
        riskRewardRatio: Double,
        tp2RiskRewardRatio: Double,
        isTP2Enabled: Bool = true,
        netRiskRewardRatio: Double? = nil
    ) {
        self.entryLow = entryLow
        self.entryHigh = entryHigh
        self.entryMid = entryMid
        self.stopLoss = stopLoss
        self.tp1 = tp1
        self.tp2 = tp2
        self.riskPercent = riskPercent
        self.reward1Percent = reward1Percent
        self.reward2Percent = reward2Percent
        self.riskRewardRatio = riskRewardRatio
        self.tp2RiskRewardRatio = tp2RiskRewardRatio
        self.isTP2Enabled = isTP2Enabled
        self.netRiskRewardRatio = (netRiskRewardRatio?.isFinite == true && netRiskRewardRatio! >= 0)
            ? netRiskRewardRatio
            : nil
    }

    enum CodingKeys: String, CodingKey {
        case entryLow, entryHigh, entryMid, stopLoss, tp1, tp2
        case riskPercent, reward1Percent, reward2Percent
        case riskRewardRatio, tp2RiskRewardRatio, isTP2Enabled
        case netRiskRewardRatio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        entryLow = try c.decode(Double.self, forKey: .entryLow)
        entryHigh = try c.decode(Double.self, forKey: .entryHigh)
        entryMid = try c.decode(Double.self, forKey: .entryMid)
        stopLoss = try c.decode(Double.self, forKey: .stopLoss)
        tp1 = try c.decode(Double.self, forKey: .tp1)
        tp2 = try c.decode(Double.self, forKey: .tp2)
        riskPercent = try c.decode(Double.self, forKey: .riskPercent)
        reward1Percent = try c.decode(Double.self, forKey: .reward1Percent)
        reward2Percent = try c.decode(Double.self, forKey: .reward2Percent)
        riskRewardRatio = try c.decode(Double.self, forKey: .riskRewardRatio)
        tp2RiskRewardRatio = try c.decode(Double.self, forKey: .tp2RiskRewardRatio)
        isTP2Enabled = (try? c.decodeIfPresent(Bool.self, forKey: .isTP2Enabled)) ?? true
        let decodedNetRR = try c.decodeIfPresent(Double.self, forKey: .netRiskRewardRatio)
        netRiskRewardRatio = (decodedNetRR?.isFinite == true && decodedNetRR! >= 0) ? decodedNetRR : nil
    }

    /// Net-of-friction TP1 R:R when computed, falling back to planned `riskRewardRatio` on legacy records.
    public var effectiveRiskRewardRatio: Double {
        netRiskRewardRatio ?? riskRewardRatio
    }
}

public struct StrategyContribution: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let group: StrategyGroup
    public let direction: TradeDirection
    public let weight: Double
    public let historicalWinRate: Double
    public let detail: String
    /// Bounded continuous signal quality strength in `[0.5, 1.0]` (defaults to `1.0` for legacy callers/records).
    public let strength: Double

    public init(
        id: String,
        name: String,
        group: StrategyGroup,
        direction: TradeDirection,
        weight: Double,
        historicalWinRate: Double,
        detail: String,
        strength: Double = 1.0
    ) {
        self.id = id
        self.name = name
        self.group = group
        self.direction = direction
        self.weight = weight
        self.historicalWinRate = historicalWinRate
        self.detail = detail
        self.strength = strength.isFinite ? min(1.0, max(0.5, strength)) : 1.0
    }

    enum CodingKeys: String, CodingKey {
        case id, name, group, direction, weight, historicalWinRate, detail, strength
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        group = try c.decode(StrategyGroup.self, forKey: .group)
        direction = try c.decode(TradeDirection.self, forKey: .direction)
        weight = try c.decode(Double.self, forKey: .weight)
        historicalWinRate = try c.decode(Double.self, forKey: .historicalWinRate)
        detail = try c.decode(String.self, forKey: .detail)
        let rawStrength = (try? c.decodeIfPresent(Double.self, forKey: .strength)) ?? 1.0
        strength = rawStrength.isFinite ? min(1.0, max(0.5, rawStrength)) : 1.0
    }
}

public struct PriceZoneOverlay: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let kind: ZoneKind
    public let direction: TradeDirection
    public let top: Double
    public let bottom: Double
    public let startBarIndex: Int
    public let startEpochSeconds: TimeInterval?

    public enum ZoneKind: String, Codable, Sendable, Equatable, Hashable {
        case fvg
        case orderBlock
        case liquidityLevel
    }

    public init(
        id: String,
        label: String,
        kind: ZoneKind,
        direction: TradeDirection,
        top: Double,
        bottom: Double,
        startBarIndex: Int,
        startEpochSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.label = label
        self.kind = kind
        self.direction = direction
        self.top = top
        self.bottom = bottom
        self.startBarIndex = startBarIndex
        self.startEpochSeconds = (startEpochSeconds?.isFinite == true && startEpochSeconds! > 0) ? startEpochSeconds : nil
    }

    enum CodingKeys: String, CodingKey {
        case id, label, kind, direction, top, bottom, startBarIndex, startEpochSeconds
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        kind = try c.decode(ZoneKind.self, forKey: .kind)
        direction = try c.decode(TradeDirection.self, forKey: .direction)
        top = try c.decode(Double.self, forKey: .top)
        bottom = try c.decode(Double.self, forKey: .bottom)
        startBarIndex = try c.decode(Int.self, forKey: .startBarIndex)
        let rawEpoch = try c.decodeIfPresent(TimeInterval.self, forKey: .startEpochSeconds)
        startEpochSeconds = (rawEpoch?.isFinite == true && rawEpoch! > 0) ? rawEpoch : nil
    }
}

public struct ChartOverlayData: Codable, Sendable, Equatable, Hashable {
    public let zones: [PriceZoneOverlay]
    public let traps: [BehavioralTrap]
    public let structureEvents: [StructureOverlayEvent]
    public let equilibriumPrice: Double?
    public let ema20: Double?
    public let ema50: Double?
    public let ema200: Double?

    enum CodingKeys: String, CodingKey {
        case zones, traps, structureEvents, equilibriumPrice, ema20, ema50, ema200
    }

    public init(
        zones: [PriceZoneOverlay] = [],
        traps: [BehavioralTrap] = [],
        structureEvents: [StructureOverlayEvent] = [],
        equilibriumPrice: Double? = nil,
        ema20: Double? = nil,
        ema50: Double? = nil,
        ema200: Double? = nil
    ) {
        self.zones = zones
        self.traps = traps
        self.structureEvents = structureEvents
        self.equilibriumPrice = equilibriumPrice
        self.ema20 = ema20
        self.ema50 = ema50
        self.ema200 = ema200
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.zones = try c.decodeIfPresent([PriceZoneOverlay].self, forKey: .zones) ?? []
        self.traps = try c.decodeIfPresent([BehavioralTrap].self, forKey: .traps) ?? []
        self.structureEvents = try c.decodeIfPresent([StructureOverlayEvent].self, forKey: .structureEvents) ?? []
        self.equilibriumPrice = try c.decodeIfPresent(Double.self, forKey: .equilibriumPrice)
        self.ema20 = try c.decodeIfPresent(Double.self, forKey: .ema20)
        self.ema50 = try c.decodeIfPresent(Double.self, forKey: .ema50)
        self.ema200 = try c.decodeIfPresent(Double.self, forKey: .ema200)
    }
}

public struct ReflexJudgment: Codable, Sendable, Equatable, Hashable {
    public let regime: String
    public let direction: TradeDirection
    public let setupQuality: Int
    public let confidence: Double
    public let riskState: RiskState
    public let agree: Bool
    public let catalystBias: String
    public let invalidationCheck: String

    enum CodingKeys: String, CodingKey {
        case regime
        case direction
        case setupQuality = "setup_quality"
        case confidence
        case riskState = "risk_state"
        case agree
        case catalystBias = "catalyst_bias"
        case invalidationCheck = "invalidation_check"
    }

    public init(
        regime: String,
        direction: TradeDirection,
        setupQuality: Int,
        confidence: Double,
        riskState: RiskState,
        agree: Bool,
        catalystBias: String,
        invalidationCheck: String
    ) {
        self.regime = regime
        self.direction = direction
        self.setupQuality = setupQuality
        self.confidence = confidence
        self.riskState = riskState
        self.agree = agree
        self.catalystBias = catalystBias
        self.invalidationCheck = invalidationCheck
    }

    /// Returns a sanitized judgment or `nil` when LLM output violates numeric/schema bounds.
    public func isSchemaValid() -> Bool {
        let validRegimes: Set<String> = ["trending", "mean_reverting", "high_vol", "crisis"]
        let validCatalysts: Set<String> = ["bullish", "bearish", "neutral", "none"]
        guard validRegimes.contains(regime.lowercased()) else { return false }
        guard validCatalysts.contains(catalystBias.lowercased()) else { return false }
        guard confidence.isFinite, (0.0...1.0).contains(confidence) else { return false }
        guard (0...3).contains(setupQuality) else { return false }
        let trimmedCheck = invalidationCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCheck.isEmpty, trimmedCheck.count <= 220 else { return false }
        return true
    }

    /// Hard confirmation rule enforced purely in deterministic Swift code.
    public func isConfirmedByCodeRule(minimumConfidence: Double = 0.80) -> Bool {
        guard isSchemaValid(), minimumConfidence.isFinite else { return false }
        return agree && setupQuality >= 2 && confidence >= minimumConfidence && riskState == .safe && direction != .neutral && regime.lowercased() != "crisis"
    }
}

/// Per-module dynamic weight re-normalization record captured on every scored signal.
public struct StrategyModuleWeightEntry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let displayName: String
    public let baseWeight: Double
    /// Re-normalized weight summing strictly to `1.0` across all active modules (0 when skipped).
    public let effectiveWeight: Double
    /// Directional score in `[-1.0, +1.0]` (`+` aligns with setup, `-` opposes, `0` neutral/inactive).
    public let rawScore: Double
    public let isActive: Bool
    public let skippedReason: String?

    public init(
        id: String,
        displayName: String,
        baseWeight: Double,
        effectiveWeight: Double,
        rawScore: Double,
        isActive: Bool,
        skippedReason: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.baseWeight = baseWeight
        self.effectiveWeight = effectiveWeight
        self.rawScore = rawScore
        self.isActive = isActive
        self.skippedReason = skippedReason
    }
}

/// Deterministic pre-trade hard-gate proximity item attached to `SignalStrengthBreakdown`
/// so Weak/Filtered cards reveal exact numeric distance to each hard gate without softening rules.
public struct GateMarginItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let actualDisplay: String
    public let requiredDisplay: String
    public let passed: Bool
    public let marginRatio: Double

    public init(
        id: String,
        label: String,
        actualDisplay: String,
        requiredDisplay: String,
        passed: Bool,
        marginRatio: Double
    ) {
        self.id = id
        self.label = label
        self.actualDisplay = actualDisplay
        self.requiredDisplay = requiredDisplay
        self.passed = passed
        self.marginRatio = marginRatio.isFinite ? max(0.0, marginRatio) : 0.0
    }

    enum CodingKeys: String, CodingKey {
        case id, label, actualDisplay, requiredDisplay, passed, marginRatio
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        label = try c.decode(String.self, forKey: .label)
        actualDisplay = try c.decode(String.self, forKey: .actualDisplay)
        requiredDisplay = try c.decode(String.self, forKey: .requiredDisplay)
        passed = try c.decode(Bool.self, forKey: .passed)
        let rawRatio = try c.decode(Double.self, forKey: .marginRatio)
        marginRatio = rawRatio.isFinite ? max(0.0, rawRatio) : 0.0
    }

    public var compactDisplay: String {
        "\(label) \(actualDisplay)/\(requiredDisplay)"
    }
}

public struct SignalStrengthBreakdown: Codable, Sendable, Equatable, Hashable {
    public let technicalScore: Double
    public let psychologyScore: Double
    public let newsMacroScore: Double
    public let regimeRiskAdjustment: Double
    public let finalConfidencePercent: Double
    public let strengthLabel: String
    public let notes: [String]
    public let moduleContributions: [StrategyModuleWeightEntry]
    public let activeModuleCount: Int
    public let totalApplicableModuleCount: Int
    public let orderFlowScore: Double?
    public let orderFlowStatus: String?
    public let gateMargins: [GateMarginItem]?

    public init(
        technicalScore: Double,
        psychologyScore: Double,
        newsMacroScore: Double,
        regimeRiskAdjustment: Double,
        finalConfidencePercent: Double,
        strengthLabel: String,
        notes: [String] = [],
        moduleContributions: [StrategyModuleWeightEntry] = [],
        activeModuleCount: Int = 0,
        totalApplicableModuleCount: Int = 0,
        orderFlowScore: Double? = nil,
        orderFlowStatus: String? = nil,
        gateMargins: [GateMarginItem]? = nil
    ) {
        self.technicalScore = technicalScore
        self.psychologyScore = psychologyScore
        self.newsMacroScore = newsMacroScore
        self.regimeRiskAdjustment = regimeRiskAdjustment
        self.finalConfidencePercent = finalConfidencePercent
        self.strengthLabel = strengthLabel
        self.notes = notes
        self.moduleContributions = moduleContributions
        self.activeModuleCount = activeModuleCount
        self.totalApplicableModuleCount = totalApplicableModuleCount
        self.orderFlowScore = orderFlowScore
        self.orderFlowStatus = orderFlowStatus
        self.gateMargins = gateMargins
    }

    enum CodingKeys: String, CodingKey {
        case technicalScore, psychologyScore, newsMacroScore, regimeRiskAdjustment
        case finalConfidencePercent, strengthLabel, notes
        case moduleContributions, activeModuleCount, totalApplicableModuleCount
        case orderFlowScore, orderFlowStatus, gateMargins
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        technicalScore = try c.decode(Double.self, forKey: .technicalScore)
        psychologyScore = try c.decode(Double.self, forKey: .psychologyScore)
        newsMacroScore = try c.decode(Double.self, forKey: .newsMacroScore)
        regimeRiskAdjustment = try c.decode(Double.self, forKey: .regimeRiskAdjustment)
        finalConfidencePercent = try c.decode(Double.self, forKey: .finalConfidencePercent)
        strengthLabel = try c.decode(String.self, forKey: .strengthLabel)
        notes = (try? c.decodeIfPresent([String].self, forKey: .notes)) ?? []
        moduleContributions = (try? c.decodeIfPresent([StrategyModuleWeightEntry].self, forKey: .moduleContributions)) ?? []
        activeModuleCount = (try? c.decodeIfPresent(Int.self, forKey: .activeModuleCount)) ?? 0
        totalApplicableModuleCount = (try? c.decodeIfPresent(Int.self, forKey: .totalApplicableModuleCount)) ?? 0
        orderFlowScore = try c.decodeIfPresent(Double.self, forKey: .orderFlowScore)
        orderFlowStatus = try c.decodeIfPresent(String.self, forKey: .orderFlowStatus)
        gateMargins = try c.decodeIfPresent([GateMarginItem].self, forKey: .gateMargins)
    }

    public var confluenceBreadthLabel: String? {
        guard totalApplicableModuleCount > 0 else { return nil }
        return "\(activeModuleCount)/\(totalApplicableModuleCount) active"
    }

    public var failedGateMargins: [GateMarginItem] {
        (gateMargins ?? []).filter { !$0.passed }
    }

    public var failedGateMarginSummary: String? {
        let failed = failedGateMargins
        guard !failed.isEmpty else { return nil }
        return failed.map(\.compactDisplay).joined(separator: " · ")
    }

    public func withGateMargins(_ margins: [GateMarginItem]?) -> SignalStrengthBreakdown {
        SignalStrengthBreakdown(
            technicalScore: technicalScore,
            psychologyScore: psychologyScore,
            newsMacroScore: newsMacroScore,
            regimeRiskAdjustment: regimeRiskAdjustment,
            finalConfidencePercent: finalConfidencePercent,
            strengthLabel: strengthLabel,
            notes: notes,
            moduleContributions: moduleContributions,
            activeModuleCount: activeModuleCount,
            totalApplicableModuleCount: totalApplicableModuleCount,
            orderFlowScore: orderFlowScore,
            orderFlowStatus: orderFlowStatus,
            gateMargins: margins
        )
    }
}

public enum SignalOrigin: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case scanner
    case news
}

public struct TradeSignal: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let fingerprint: String
    public let symbol: String
    public let displayName: String
    public let marketClass: MarketClass
    public let timeframe: Timeframe
    public let htfTimeframe: Timeframe
    public let category: SignalCategory
    public let direction: TradeDirection
    public let trapDirection: TrapDirection?
    public let tier: SignalTier
    public let confidencePercent: Double
    public let regime: MarketRegime
    public let riskState: RiskState
    public let killzone: KillzoneSession
    public let htfBias: TradeDirection
    public let generatedAtEpochSeconds: TimeInterval
    public let barCloseEpochSeconds: TimeInterval
    public let levels: TradeLevels?
    public let alignedStrategies: [StrategyContribution]
    public let rejectionReasons: [String]
    public let psychologyReport: PsychologyReport
    public let preNewsBadge: String?
    public let postNewsCatalystBadge: String?
    public let overlays: ChartOverlayData
    public let recentCandles: [Candle]
    public let aiJudgment: ReflexJudgment?
    public let aiConfirmed: Bool
    public let dataProvider: String
    public let isMarketClosedSnapshot: Bool
    public let marketClosedReason: String?
    public let strengthBreakdown: SignalStrengthBreakdown?
    /// Display-only Platt-calibrated win probability (nil until >= 100 resolved filled trades).
    /// NEVER replaces `confidencePercent` in the `minimumConfidencePercent` gate.
    public let calibratedProbability: Double?
    public let calibrationSampleCount: Int?
    public let origin: SignalOrigin
    /// Exact `StrategyID` list that fired for this signal/trap card (provenance tagging).
    public let matchedStrategyIDs: [StrategyID]
    /// Canonical `ActiveStrategyProfile.profileKey` active when this signal was scored (empty for pre-upgrade legacy records).
    public let activeStrategyProfileKey: String
    /// Crypto-only Order Flow status (`"aligned"`, `"neutral"`, `"conflicting"`, `"off"`, `"non_crypto"`, `"unavailable"`).
    public let orderFlowStatus: String
    /// Optional compact Crypto-Only Order Flow summary for Chart HUD and AI Reflex Judge.
    public let orderFlowSummary: ChartOrderFlowSummary?
    /// Plain-English deterministic trade narrative ("Why Consider This Trade" / "Why Not to Take This Trade").
    public let narrative: SignalNarrative?

    public init(
        id: String,
        fingerprint: String,
        symbol: String,
        displayName: String,
        marketClass: MarketClass,
        timeframe: Timeframe,
        htfTimeframe: Timeframe,
        category: SignalCategory,
        direction: TradeDirection,
        trapDirection: TrapDirection? = nil,
        tier: SignalTier,
        confidencePercent: Double,
        regime: MarketRegime,
        riskState: RiskState,
        killzone: KillzoneSession,
        htfBias: TradeDirection,
        generatedAtEpochSeconds: TimeInterval,
        barCloseEpochSeconds: TimeInterval,
        levels: TradeLevels?,
        alignedStrategies: [StrategyContribution],
        rejectionReasons: [String],
        psychologyReport: PsychologyReport,
        preNewsBadge: String? = nil,
        postNewsCatalystBadge: String? = nil,
        overlays: ChartOverlayData = ChartOverlayData(),
        recentCandles: [Candle] = [],
        aiJudgment: ReflexJudgment? = nil,
        aiConfirmed: Bool = false,
        dataProvider: String,
        isMarketClosedSnapshot: Bool = false,
        marketClosedReason: String? = nil,
        strengthBreakdown: SignalStrengthBreakdown? = nil,
        calibratedProbability: Double? = nil,
        calibrationSampleCount: Int? = nil,
        origin: SignalOrigin = .scanner,
        matchedStrategyIDs: [StrategyID]? = nil,
        activeStrategyProfileKey: String = "",
        orderFlowStatus: String = "off",
        orderFlowSummary: ChartOrderFlowSummary? = nil,
        narrative: SignalNarrative? = nil
    ) {
        self.id = id
        self.fingerprint = fingerprint
        self.symbol = symbol
        self.displayName = displayName
        self.marketClass = marketClass
        self.timeframe = timeframe
        self.htfTimeframe = htfTimeframe
        self.category = category
        self.direction = direction
        self.trapDirection = trapDirection
        self.tier = tier
        self.confidencePercent = confidencePercent
        self.regime = regime
        self.riskState = riskState
        self.killzone = killzone
        self.htfBias = htfBias
        self.generatedAtEpochSeconds = generatedAtEpochSeconds
        self.barCloseEpochSeconds = barCloseEpochSeconds
        self.levels = levels
        self.alignedStrategies = alignedStrategies
        self.rejectionReasons = rejectionReasons
        self.psychologyReport = psychologyReport
        self.preNewsBadge = preNewsBadge
        self.postNewsCatalystBadge = postNewsCatalystBadge
        self.overlays = overlays
        self.recentCandles = recentCandles
        self.aiJudgment = aiJudgment
        self.aiConfirmed = aiConfirmed
        self.dataProvider = dataProvider
        self.isMarketClosedSnapshot = isMarketClosedSnapshot
        self.marketClosedReason = marketClosedReason
        self.strengthBreakdown = strengthBreakdown
        self.calibratedProbability = calibratedProbability
        self.calibrationSampleCount = calibrationSampleCount
        self.origin = origin
        self.matchedStrategyIDs = matchedStrategyIDs ?? StrategyID.resolveMatched(alignedStrategies: alignedStrategies, category: category, trapDirection: trapDirection, traps: overlays.traps)
        self.activeStrategyProfileKey = activeStrategyProfileKey
        self.orderFlowStatus = orderFlowStatus
        self.orderFlowSummary = (marketClass == .crypto) ? orderFlowSummary : nil
        self.narrative = narrative
    }

    enum CodingKeys: String, CodingKey {
        case id, fingerprint, symbol, displayName, marketClass, timeframe, htfTimeframe
        case category, direction, trapDirection, tier, confidencePercent, regime, riskState
        case killzone, htfBias, generatedAtEpochSeconds, barCloseEpochSeconds, levels
        case alignedStrategies, rejectionReasons, psychologyReport, preNewsBadge
        case postNewsCatalystBadge, overlays, recentCandles, aiJudgment, aiConfirmed
        case dataProvider, isMarketClosedSnapshot, marketClosedReason, strengthBreakdown
        case calibratedProbability, calibrationSampleCount, origin, matchedStrategyIDs
        case activeStrategyProfileKey, orderFlowStatus, orderFlowSummary, narrative
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        fingerprint = try c.decode(String.self, forKey: .fingerprint)
        symbol = try c.decode(String.self, forKey: .symbol)
        displayName = try c.decode(String.self, forKey: .displayName)
        marketClass = try c.decode(MarketClass.self, forKey: .marketClass)
        timeframe = try c.decode(Timeframe.self, forKey: .timeframe)
        htfTimeframe = try c.decode(Timeframe.self, forKey: .htfTimeframe)
        category = try c.decode(SignalCategory.self, forKey: .category)
        direction = try c.decode(TradeDirection.self, forKey: .direction)
        trapDirection = try c.decodeIfPresent(TrapDirection.self, forKey: .trapDirection)
        tier = try c.decode(SignalTier.self, forKey: .tier)
        confidencePercent = try c.decode(Double.self, forKey: .confidencePercent)
        regime = try c.decode(MarketRegime.self, forKey: .regime)
        riskState = try c.decode(RiskState.self, forKey: .riskState)
        killzone = try c.decode(KillzoneSession.self, forKey: .killzone)
        htfBias = try c.decode(TradeDirection.self, forKey: .htfBias)
        generatedAtEpochSeconds = try c.decode(TimeInterval.self, forKey: .generatedAtEpochSeconds)
        barCloseEpochSeconds = try c.decode(TimeInterval.self, forKey: .barCloseEpochSeconds)
        levels = try c.decodeIfPresent(TradeLevels.self, forKey: .levels)
        alignedStrategies = (try? c.decodeIfPresent([StrategyContribution].self, forKey: .alignedStrategies)) ?? []
        rejectionReasons = (try? c.decodeIfPresent([String].self, forKey: .rejectionReasons)) ?? []
        psychologyReport = try c.decode(PsychologyReport.self, forKey: .psychologyReport)
        preNewsBadge = try c.decodeIfPresent(String.self, forKey: .preNewsBadge)
        postNewsCatalystBadge = try c.decodeIfPresent(String.self, forKey: .postNewsCatalystBadge)
        overlays = (try? c.decodeIfPresent(ChartOverlayData.self, forKey: .overlays)) ?? ChartOverlayData()
        recentCandles = (try? c.decodeIfPresent([Candle].self, forKey: .recentCandles)) ?? []
        aiJudgment = try c.decodeIfPresent(ReflexJudgment.self, forKey: .aiJudgment)
        aiConfirmed = (try? c.decodeIfPresent(Bool.self, forKey: .aiConfirmed)) ?? false
        dataProvider = try c.decode(String.self, forKey: .dataProvider)
        isMarketClosedSnapshot = (try? c.decodeIfPresent(Bool.self, forKey: .isMarketClosedSnapshot)) ?? false
        marketClosedReason = try c.decodeIfPresent(String.self, forKey: .marketClosedReason)
        strengthBreakdown = try c.decodeIfPresent(SignalStrengthBreakdown.self, forKey: .strengthBreakdown)
        calibratedProbability = try c.decodeIfPresent(Double.self, forKey: .calibratedProbability)
        calibrationSampleCount = try c.decodeIfPresent(Int.self, forKey: .calibrationSampleCount)
        origin = (try? c.decodeIfPresent(SignalOrigin.self, forKey: .origin)) ?? .scanner
        if let decodedIDs = try? c.decodeIfPresent([StrategyID].self, forKey: .matchedStrategyIDs) {
            matchedStrategyIDs = decodedIDs
        } else {
            matchedStrategyIDs = StrategyID.resolveMatched(alignedStrategies: alignedStrategies, category: category, trapDirection: trapDirection, traps: overlays.traps)
        }
        activeStrategyProfileKey = (try? c.decodeIfPresent(String.self, forKey: .activeStrategyProfileKey)) ?? ""
        orderFlowStatus = (try? c.decodeIfPresent(String.self, forKey: .orderFlowStatus)) ?? "off"
        let decodedOF = try c.decodeIfPresent(ChartOrderFlowSummary.self, forKey: .orderFlowSummary)
        orderFlowSummary = (marketClass == .crypto) ? decodedOF : nil
        narrative = try c.decodeIfPresent(SignalNarrative.self, forKey: .narrative)
    }

    public func withAIJudgment(_ judgment: ReflexJudgment, threshold: Double) -> TradeSignal {
        guard judgment.isSchemaValid() else {
            // Reject NaN / out-of-bounds / invalid-enum LLM payloads before attaching or persisting
            return self
        }
        let codeAllowsConfirmation = (category == .strongSignal)
            && (riskState == .safe)
            && (regime != .crisis)
            && (direction != .neutral)
            && (judgment.direction == direction)
            && (judgment.regime.lowercased() != "crisis")
        let confirmed = codeAllowsConfirmation && judgment.isConfirmedByCodeRule(minimumConfidence: threshold)
        return TradeSignal(
            id: id,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: displayName,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: tier,
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: generatedAtEpochSeconds,
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychologyReport,
            preNewsBadge: preNewsBadge,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: judgment,
            aiConfirmed: confirmed,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosedSnapshot,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: strengthBreakdown,
            calibratedProbability: calibratedProbability,
            calibrationSampleCount: calibrationSampleCount,
            origin: origin,
            matchedStrategyIDs: matchedStrategyIDs,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            narrative: narrative
        )
    }

    /// Attaches display-only calibrated probability without altering raw `confidencePercent`, `category`, or gating.
    public func withCalibratedProbability(_ probability: Double?, sampleCount: Int?) -> TradeSignal {
        TradeSignal(
            id: id,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: displayName,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: tier,
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: generatedAtEpochSeconds,
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychologyReport,
            preNewsBadge: preNewsBadge,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosedSnapshot,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: strengthBreakdown,
            calibratedProbability: probability,
            calibrationSampleCount: sampleCount,
            origin: origin,
            matchedStrategyIDs: matchedStrategyIDs,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            narrative: narrative
        )
    }

    /// Returns a copy with an explicit `generatedAtEpochSeconds` so rescans/re-evaluations of an
    /// existing fingerprint never overwrite its original first-seen generation timestamp.
    public func withGeneratedAt(_ epochSeconds: TimeInterval) -> TradeSignal {
        TradeSignal(
            id: id,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: displayName,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: tier,
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: epochSeconds,
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychologyReport,
            preNewsBadge: preNewsBadge,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosedSnapshot,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: strengthBreakdown,
            calibratedProbability: calibratedProbability,
            calibrationSampleCount: calibrationSampleCount,
            origin: origin,
            matchedStrategyIDs: matchedStrategyIDs,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            narrative: narrative
        )
    }

    public func withOrigin(_ newOrigin: SignalOrigin) -> TradeSignal {
        TradeSignal(
            id: id,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: displayName,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: tier,
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: generatedAtEpochSeconds,
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychologyReport,
            preNewsBadge: preNewsBadge,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosedSnapshot,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: strengthBreakdown,
            calibratedProbability: calibratedProbability,
            calibrationSampleCount: calibrationSampleCount,
            origin: newOrigin,
            matchedStrategyIDs: matchedStrategyIDs,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            narrative: narrative
        )
    }

    public func withNarrative(_ newNarrative: SignalNarrative?) -> TradeSignal {
        TradeSignal(
            id: id,
            fingerprint: fingerprint,
            symbol: symbol,
            displayName: displayName,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: tier,
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: generatedAtEpochSeconds,
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychologyReport,
            preNewsBadge: preNewsBadge,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosedSnapshot,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: strengthBreakdown,
            calibratedProbability: calibratedProbability,
            calibrationSampleCount: calibrationSampleCount,
            origin: origin,
            matchedStrategyIDs: matchedStrategyIDs,
            activeStrategyProfileKey: activeStrategyProfileKey,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary,
            narrative: newNarrative
        )
    }

    public func formattedCopyText(decimals: Int) -> String {
        let fmt = "%.\(decimals)f"
        let header: String
        if let trap = trapDirection, category == .trapAlert {
            header = "CONFLUENCE \(trap.rawValue) | \(symbol) (\(timeframe.displayLabel))"
        } else {
            header = "CONFLUENCE \(direction.rawValue.uppercased()) | \(symbol) (\(timeframe.displayLabel))"
        }
        let roundedScore = Int((confidencePercent.isFinite ? confidencePercent : 0.0).rounded())
        let scoreLinePrefix: String
        if let cal = calibratedProbability, cal.isFinite, let n = calibrationSampleCount, n >= 100 {
            scoreLinePrefix = "Score \(roundedScore)/100 (Cal. Win Prob: \(Int((cal * 100.0).rounded()))%, n=\(n))"
        } else {
            scoreLinePrefix = "Score \(roundedScore)/100"
        }
        var lines: [String] = [
            header,
            "\(scoreLinePrefix) (\(tier.displayName)) | Regime: \(regime.badgeLabel) | \(killzone.displayName)"
        ]
        if let lv = levels {
            lines.append("Entry Zone: \(String(format: fmt, lv.entryLow)) - \(String(format: fmt, lv.entryHigh))")
            lines.append("Stop Loss: \(String(format: fmt, lv.stopLoss)) (-\(String(format: "%.2f", lv.riskPercent))%)")
            lines.append("TP1: \(String(format: fmt, lv.tp1)) (+\(String(format: "%.2f", lv.reward1Percent))%) | R:R 1:\(String(format: "%.2f", lv.riskRewardRatio))")
            if lv.isTP2Enabled {
                lines.append("TP2: \(String(format: fmt, lv.tp2)) (+\(String(format: "%.2f", lv.reward2Percent))%)")
            }
        }
        lines.append("Pro vs Retail: Pro \(psychologyReport.proDirection.rawValue.uppercased()) vs Retail \(psychologyReport.retailCrowdDirection.rawValue.uppercased()) (\(psychologyReport.provenanceBadge))")
        lines.append("Note: \(psychologyReport.whatHappened)")
        return lines.joined(separator: "\n")
    }
}

public enum TradeLevelMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case structureATR = "Structure / ATR (Default)"
    case fixedPercent = "Fixed % Ratio"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .structureATR: return "Structure/ATR"
        case .fixedPercent: return "Fixed %"
        }
    }
}

/// Deterministic entry-zone anchoring policy for `TradeLevelCalculator`:
/// - `.marketBracket` (default): brackets `lastBar.close` (or nearby FVG up to close).
/// - `.pullbackToZone`: anchors `[entryLow, entryHigh]` strictly to an unmitigated aligned FVG/OB `0.25–1.25 ATR` behind close.
public enum EntryMode: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case marketBracket = "market_bracket"
    case pullbackToZone = "pullback_to_zone"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .marketBracket: return "Market Bracket"
        case .pullbackToZone: return "Pullback to Zone"
        }
    }
}

public enum StrategySelectionMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case defaultAll = "Default (All Enabled)"
    case custom = "Custom (Select Strategies)"

    public var id: String { rawValue }

    public var shortLabel: String {
        switch self {
        case .defaultAll: return "All Enabled"
        case .custom: return "Custom"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        switch raw {
        case Self.custom.rawValue, "custom":
            self = .custom
        default:
            // Legacy "Random Subset" / "randomSubset" and any unknown value safely decode to .defaultAll
            self = .defaultAll
        }
    }
}

/// Canonical 12 selectable trading strategies/concepts mapped 1:1 to deterministic `StrategyContribution.id` outputs.
public enum StrategyConcept: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case ictFVG = "ict_fvg"
    case ictOrderBlock = "ict_order_block"
    case ictBosMss = "ict_bos_mss"
    case ictLiquiditySweep = "ict_liquidity_sweep"
    case ictPremiumDiscount = "ict_premium_discount"
    case candlestickPatterns = "candlestick_patterns"
    case emaPullback = "momentum_ema_pullback"
    case rsiDivergence = "momentum_rsi_divergence"
    case rvolConfirmation = "momentum_rvol"
    case positioningFlow = "positioning_flow"
    case behavioralTraps = "behavioral_traps"
    case macroCatalyst = "macro_surprise_catalyst"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ictFVG: return "ICT Fair Value Gap (FVG)"
        case .ictOrderBlock: return "ICT Order Block (OB)"
        case .ictBosMss: return "ICT BOS / MSS Structure"
        case .ictLiquiditySweep: return "ICT Liquidity Sweep"
        case .ictPremiumDiscount: return "Premium / Discount EQ"
        case .candlestickPatterns: return "Candlestick Patterns"
        case .emaPullback: return "EMA Stack Pullback"
        case .rsiDivergence: return "RSI Divergence"
        case .rvolConfirmation: return "RVOL / ATR Squeeze"
        case .positioningFlow: return "Positioning (OKX / COT)"
        case .behavioralTraps: return "Behavioral Traps"
        case .macroCatalyst: return "Macro Surprise Catalyst"
        }
    }

    public var group: StrategyGroup {
        switch self {
        case .ictFVG, .ictOrderBlock, .ictBosMss, .ictLiquiditySweep, .ictPremiumDiscount:
            return .ictSmc
        case .candlestickPatterns:
            return .candlestick
        case .emaPullback, .rsiDivergence, .rvolConfirmation:
            return .trendMomentum
        case .positioningFlow, .behavioralTraps:
            return .behavioralTrap
        case .macroCatalyst:
            return .macroCatalyst
        }
    }

    public func matches(contributionId: String) -> Bool {
        let lower = contributionId.lowercased()
        switch self {
        case .ictFVG: return lower == "ict_fvg"
        case .ictOrderBlock: return lower == "ict_order_block"
        case .ictBosMss: return lower == "ict_bos" || lower == "ict_mss"
        case .ictLiquiditySweep: return lower == "ict_liquidity_sweep"
        case .ictPremiumDiscount: return lower == "ict_discount_eq" || lower == "ict_premium_eq"
        case .candlestickPatterns: return lower.hasPrefix("candle_")
        case .emaPullback: return lower == "momentum_ema_pullback"
        case .rsiDivergence: return lower == "momentum_rsi_divergence"
        case .rvolConfirmation: return lower == "momentum_rvol" || lower == "momentum_atr_squeeze"
        case .positioningFlow: return lower.hasPrefix("positioning_")
        case .behavioralTraps: return lower.hasPrefix("trap_")
        case .macroCatalyst: return lower == "macro_surprise_catalyst"
        }
    }
}

public struct EngineConfig: Codable, Sendable, Equatable {
    public var htfTimeframe: Timeframe
    public var entryTimeframe: Timeframe
    public var minimumConfidencePercent: Double
    public var minimumRiskReward: Double
    public var maxStopLossPercentCryptoStocks: Double
    public var maxStopLossPercentFXMetalsIndices: Double
    public var levelCalculationMode: TradeLevelMode
    public var fixedStopLossPercent: Double
    public var fixedTP1Percent: Double
    public var fixedTP2Percent: Double
    public var enableTP2Target: Bool
    public var minimumAlignedStrategies: Int
    public var pauseSignalsDuringPreNewsWindow: Bool
    public var preNewsBlackoutMinutesBefore: Int
    public var postNewsWhipsawMinutesAfter: Int
    public var suppressAlertsInCrisisRegime: Bool
    public var aiConfirmationThreshold: Double
    public var signalCooldownSeconds: TimeInterval
    public var historicalReliabilityWeights: [String: Double]
    /// Individually enabled detectors. Disabled strategies emit zero contributions/traps and add 0 to the score.
    public var enabledStrategies: Set<StrategyID>
    /// Crypto-only live Order Flow & Absorption module (automatically skipped on Forex/TradFi & historical replays).
    public var isOrderFlowEnabled: Bool
    /// Deterministic entry-zone anchoring mode (`.marketBracket` default vs `.pullbackToZone`).
    public var entryMode: EntryMode

    public init(
        htfTimeframe: Timeframe = .h4,
        entryTimeframe: Timeframe = .h1,
        minimumConfidencePercent: Double = 70.0,
        minimumRiskReward: Double = 2.0,
        maxStopLossPercentCryptoStocks: Double = 3.0,
        maxStopLossPercentFXMetalsIndices: Double = 1.5,
        levelCalculationMode: TradeLevelMode = .structureATR,
        fixedStopLossPercent: Double = 1.0,
        fixedTP1Percent: Double = 2.0,
        fixedTP2Percent: Double = 3.5,
        enableTP2Target: Bool = true,
        minimumAlignedStrategies: Int = 3,
        pauseSignalsDuringPreNewsWindow: Bool = true,
        preNewsBlackoutMinutesBefore: Int = 15,
        postNewsWhipsawMinutesAfter: Int = 5,
        suppressAlertsInCrisisRegime: Bool = true,
        aiConfirmationThreshold: Double = 0.80,
        signalCooldownSeconds: TimeInterval = 3_600,
        historicalReliabilityWeights: [String: Double] = [:],
        enabledStrategies: Set<StrategyID> = StrategyID.allSet,
        isOrderFlowEnabled: Bool = false,
        entryMode: EntryMode = .marketBracket
    ) {
        self.htfTimeframe = htfTimeframe
        self.entryTimeframe = entryTimeframe
        self.minimumConfidencePercent = minimumConfidencePercent
        self.minimumRiskReward = minimumRiskReward
        self.maxStopLossPercentCryptoStocks = maxStopLossPercentCryptoStocks
        self.maxStopLossPercentFXMetalsIndices = maxStopLossPercentFXMetalsIndices
        self.levelCalculationMode = levelCalculationMode
        self.fixedStopLossPercent = fixedStopLossPercent
        self.fixedTP1Percent = fixedTP1Percent
        self.fixedTP2Percent = fixedTP2Percent
        self.enableTP2Target = enableTP2Target
        self.minimumAlignedStrategies = minimumAlignedStrategies
        self.pauseSignalsDuringPreNewsWindow = pauseSignalsDuringPreNewsWindow
        self.preNewsBlackoutMinutesBefore = preNewsBlackoutMinutesBefore
        self.postNewsWhipsawMinutesAfter = postNewsWhipsawMinutesAfter
        self.suppressAlertsInCrisisRegime = suppressAlertsInCrisisRegime
        self.aiConfirmationThreshold = aiConfirmationThreshold
        self.signalCooldownSeconds = signalCooldownSeconds
        self.historicalReliabilityWeights = historicalReliabilityWeights
        self.enabledStrategies = enabledStrategies
        self.isOrderFlowEnabled = isOrderFlowEnabled
        self.entryMode = entryMode
    }

    private enum CodingKeys: String, CodingKey {
        case htfTimeframe
        case entryTimeframe
        case minimumConfidencePercent
        case minimumRiskReward
        case maxStopLossPercentCryptoStocks
        case maxStopLossPercentFXMetalsIndices
        case levelCalculationMode
        case fixedStopLossPercent
        case fixedTP1Percent
        case fixedTP2Percent
        case enableTP2Target
        case minimumAlignedStrategies
        case pauseSignalsDuringPreNewsWindow
        case preNewsBlackoutMinutesBefore
        case postNewsWhipsawMinutesAfter
        case suppressAlertsInCrisisRegime
        case aiConfirmationThreshold
        case signalCooldownSeconds
        case historicalReliabilityWeights
        case enabledStrategies
        case isOrderFlowEnabled
        case entryMode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = EngineConfig()
        htfTimeframe = (try? c.decodeIfPresent(Timeframe.self, forKey: .htfTimeframe)) ?? defaults.htfTimeframe
        entryTimeframe = (try? c.decodeIfPresent(Timeframe.self, forKey: .entryTimeframe)) ?? defaults.entryTimeframe
        minimumConfidencePercent = (try? c.decodeIfPresent(Double.self, forKey: .minimumConfidencePercent)) ?? defaults.minimumConfidencePercent
        minimumRiskReward = (try? c.decodeIfPresent(Double.self, forKey: .minimumRiskReward)) ?? defaults.minimumRiskReward
        maxStopLossPercentCryptoStocks = (try? c.decodeIfPresent(Double.self, forKey: .maxStopLossPercentCryptoStocks)) ?? defaults.maxStopLossPercentCryptoStocks
        maxStopLossPercentFXMetalsIndices = (try? c.decodeIfPresent(Double.self, forKey: .maxStopLossPercentFXMetalsIndices)) ?? defaults.maxStopLossPercentFXMetalsIndices
        levelCalculationMode = (try? c.decodeIfPresent(TradeLevelMode.self, forKey: .levelCalculationMode)) ?? defaults.levelCalculationMode
        fixedStopLossPercent = (try? c.decodeIfPresent(Double.self, forKey: .fixedStopLossPercent)) ?? defaults.fixedStopLossPercent
        fixedTP1Percent = (try? c.decodeIfPresent(Double.self, forKey: .fixedTP1Percent)) ?? defaults.fixedTP1Percent
        fixedTP2Percent = (try? c.decodeIfPresent(Double.self, forKey: .fixedTP2Percent)) ?? defaults.fixedTP2Percent
        enableTP2Target = (try? c.decodeIfPresent(Bool.self, forKey: .enableTP2Target)) ?? defaults.enableTP2Target
        minimumAlignedStrategies = (try? c.decodeIfPresent(Int.self, forKey: .minimumAlignedStrategies)) ?? defaults.minimumAlignedStrategies
        pauseSignalsDuringPreNewsWindow = (try? c.decodeIfPresent(Bool.self, forKey: .pauseSignalsDuringPreNewsWindow)) ?? defaults.pauseSignalsDuringPreNewsWindow
        preNewsBlackoutMinutesBefore = (try? c.decodeIfPresent(Int.self, forKey: .preNewsBlackoutMinutesBefore)) ?? defaults.preNewsBlackoutMinutesBefore
        postNewsWhipsawMinutesAfter = (try? c.decodeIfPresent(Int.self, forKey: .postNewsWhipsawMinutesAfter)) ?? defaults.postNewsWhipsawMinutesAfter
        suppressAlertsInCrisisRegime = (try? c.decodeIfPresent(Bool.self, forKey: .suppressAlertsInCrisisRegime)) ?? defaults.suppressAlertsInCrisisRegime
        aiConfirmationThreshold = (try? c.decodeIfPresent(Double.self, forKey: .aiConfirmationThreshold)) ?? defaults.aiConfirmationThreshold
        signalCooldownSeconds = (try? c.decodeIfPresent(TimeInterval.self, forKey: .signalCooldownSeconds)) ?? defaults.signalCooldownSeconds
        historicalReliabilityWeights = (try? c.decodeIfPresent([String: Double].self, forKey: .historicalReliabilityWeights)) ?? defaults.historicalReliabilityWeights
        if let rawIDs = try? c.decodeIfPresent([String].self, forKey: .enabledStrategies) {
            if rawIDs.isEmpty {
                // Preserve explicit empty selection [] instead of resetting to all strategies
                enabledStrategies = []
            } else {
                let parsed = Set(rawIDs.compactMap(StrategyID.init(rawValue:)))
                enabledStrategies = parsed.isEmpty ? defaults.enabledStrategies : parsed
            }
        } else {
            enabledStrategies = defaults.enabledStrategies
        }
        isOrderFlowEnabled = (try? c.decodeIfPresent(Bool.self, forKey: .isOrderFlowEnabled)) ?? defaults.isOrderFlowEnabled
        entryMode = (try? c.decodeIfPresent(EntryMode.self, forKey: .entryMode)) ?? defaults.entryMode
    }

    /// Canonical active strategy profile threaded across scoring, AI Judge, calibration & psychology.
    public var activeStrategyProfile: ActiveStrategyProfile {
        ActiveStrategyProfile(
            enabledStrategies: enabledStrategies,
            isOrderFlowEnabled: isOrderFlowEnabled
        )
    }

    /// `min(configured, max(1, enabled count))` so 1–2 strategy selections can still fire.
    public func effectiveMinConfluence(configured: Int) -> Int {
        min(configured, max(1, enabledStrategies.count))
    }

    /// Market-class-aware minimum confluence matching `ConfluenceScorer.score` applicability.
    public func effectiveMinConfluence(configured: Int, marketClass: MarketClass) -> Int {
        let applicable = activeStrategyProfile.applicableStrategies(for: marketClass).count
        return min(max(1, configured), max(1, applicable))
    }

    public func maxStopLossPercent(for marketClass: MarketClass) -> Double {
        switch marketClass {
        case .crypto, .stocks:
            return maxStopLossPercentCryptoStocks
        case .forex, .metals, .indices:
            return maxStopLossPercentFXMetalsIndices
        }
    }
}
