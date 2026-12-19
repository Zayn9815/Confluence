import Foundation

public enum ConfluenceScorer {
    /// Deterministic signal fingerprint for cooldown deduplication.
    public static func makeFingerprint(
        symbol: String,
        timeframe: Timeframe,
        category: SignalCategory,
        direction: TradeDirection,
        barCloseEpochSeconds: TimeInterval
    ) -> String {
        let safeClose = barCloseEpochSeconds.isFinite ? barCloseEpochSeconds : 0.0
        let step = max(timeframe.seconds, 1.0)
        let rawBucket = floor(safeClose / step)
        let clampedBucket = max(Double(Int.min / 2), min(Double(Int.max / 2), rawBucket.isFinite ? rawBucket : 0.0))
        let bucket = Int(clampedBucket)
        return "\(symbol)|\(timeframe.rawValue)|\(category.rawValue)|\(direction.rawValue)|\(bucket)"
    }

    private static func parseFingerprintMetadata(_ fp: String) -> (timeframe: Timeframe, category: SignalCategory)? {
        let parts = fp.split(separator: "|", omittingEmptySubsequences: false)
        guard parts.count == 5,
              let tf = Timeframe(rawValue: String(parts[1])),
              let cat = SignalCategory(rawValue: String(parts[2]))
        else { return nil }
        return (tf, cat)
    }

    /// Cooldown duplicate suppression backward-compatible overload.
    /// Automatically scopes cooldown by `(symbol, timeframe, direction)` whenever canonical fingerprints embed timeframe,
    /// and never allows a prior `.weakSignal` to suppress a `.strongSignal` upgrade.
    public static func shouldSuppressDuplicate(
        fingerprint: String,
        symbol: String,
        direction: TradeDirection,
        nowEpochSeconds: TimeInterval,
        recentHistory: [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)],
        cooldownSeconds: TimeInterval
    ) -> Bool {
        if recentHistory.contains(where: { $0.fingerprint == fingerprint }) {
            return true
        }
        let candidateMeta = parseFingerprintMetadata(fingerprint)
        return recentHistory.contains { item in
            let elapsed = nowEpochSeconds - item.epochSeconds
            guard item.symbol == symbol,
                  item.direction == direction,
                  elapsed.isFinite,
                  elapsed >= 0,
                  elapsed < cooldownSeconds
            else { return false }

            if let cMeta = candidateMeta, let iMeta = parseFingerprintMetadata(item.fingerprint) {
                if cMeta.timeframe != iMeta.timeframe {
                    return false
                }
                if iMeta.category == .weakSignal && cMeta.category == .strongSignal {
                    return false
                }
            }
            return true
        }
    }

    /// Explicit timeframe- and category-scoped cooldown duplicate suppression by `(symbol, timeframe, direction)`.
    public static func shouldSuppressDuplicate(
        fingerprint: String,
        symbol: String,
        timeframe: Timeframe,
        direction: TradeDirection,
        category: SignalCategory = .strongSignal,
        nowEpochSeconds: TimeInterval,
        recentHistory: [(fingerprint: String, symbol: String, timeframe: Timeframe, direction: TradeDirection, category: SignalCategory, epochSeconds: TimeInterval)],
        cooldownSeconds: TimeInterval
    ) -> Bool {
        if recentHistory.contains(where: { $0.fingerprint == fingerprint }) {
            return true
        }
        return recentHistory.contains { item in
            let elapsed = nowEpochSeconds - item.epochSeconds
            guard item.symbol == symbol,
                  item.timeframe == timeframe,
                  item.direction == direction,
                  elapsed.isFinite,
                  elapsed >= 0,
                  elapsed < cooldownSeconds
            else { return false }
            if item.category == .weakSignal && category == .strongSignal {
                return false
            }
            return true
        }
    }

    /// Default base weight per strategy module before dynamic re-normalization.
    public static func defaultBaseWeight(for strategyID: StrategyID) -> Double {
        switch strategyID {
        case .ictBos, .ictMss, .ictOrderBlock, .ictFvg, .ictLiquiditySweep:
            return 1.20
        case .ictPremiumEq, .ictDiscountEq:
            return 0.90
        case .trapOslerRoundNumber, .trapLiquiditySwingSweep, .trapNewsWhipsaw, .trapAttentionFomo:
            return 1.25
        case .candleBullishEngulfing, .candleBearishEngulfing, .candleDisplacement:
            return 1.05
        case .candleShootingStar, .candleHammerPinbar, .candleInsideBreakout:
            return 0.95
        case .momentumEmaPullback, .momentumRsiDivergence, .momentumRvol, .momentumAtrSqueeze:
            return 1.00
        case .positioningOkx:
            return 1.10
        case .positioningCot:
            return 0.90
        case .macroSurpriseCatalyst:
            return 1.20
        }
    }

    /// Strategies that can co-fire from a single large breakout/expansion candle across
    /// Structure/ICT, Price Action, and Momentum without genuine cross-domain confirmation.
    public static let singleBarImpulseStrategies: Set<StrategyID> = [
        .ictBos,
        .ictFvg,
        .candleDisplacement,
        .momentumRvol,
        .momentumAtrSqueeze
    ]

    /// Empirical Bayes reliability multiplier clamped strictly to `[0.80, 1.25]` and centered at `1.0`.
    /// Missing, non-finite, or non-positive entries safely default to `1.0`.
    public static func reliabilityMultiplier(
        for strategyID: StrategyID,
        reliabilityWeights: [String: Double]
    ) -> Double {
        guard let raw = reliabilityWeights[strategyID.rawValue],
              raw.isFinite,
              raw > 0
        else { return 1.0 }
        return min(1.25, max(0.80, raw))
    }

    /// Resolves effective module weight multiplicatively (`defaultBaseWeight * reliabilityMultiplier`),
    /// preventing Empirical Bayes `[0.80, 1.25]` multipliers from overwriting structural base weights.
    public static func resolvedWeight(
        for strategyID: StrategyID,
        reliabilityWeights: [String: Double]
    ) -> Double {
        defaultBaseWeight(for: strategyID) * reliabilityMultiplier(for: strategyID, reliabilityWeights: reliabilityWeights)
    }

    /// Clean consistent deterministic baseline win-rate prior across strategy modules
    /// (replaces scattered hardcoded literals while structural differentiation lives in `defaultBaseWeight`).
    public static func defaultHistoricalWinRate(for strategyID: StrategyID) -> Double {
        switch strategyID {
        case .ictBos, .ictMss, .ictOrderBlock, .ictFvg, .ictLiquiditySweep, .ictPremiumEq, .ictDiscountEq,
             .trapOslerRoundNumber, .trapLiquiditySwingSweep, .trapNewsWhipsaw, .trapAttentionFomo,
             .candleBullishEngulfing, .candleBearishEngulfing, .candleHammerPinbar, .candleShootingStar,
             .candleDisplacement, .candleInsideBreakout,
             .momentumEmaPullback, .momentumRsiDivergence, .momentumAtrSqueeze, .momentumRvol,
             .positioningOkx, .positioningCot,
             .macroSurpriseCatalyst:
            return 0.56
        }
    }

    /// Computes 100% dynamically re-normalized module weights (`effectiveWeight[i] = baseWeight[i] / sum(activeBaseWeights)`).
    /// - Active modules' `effectiveWeight` values sum strictly to `1.0` (zero dead weight from disabled/non-applicable modules).
    /// - Safely returns all-zero `effectiveWeight` entries with zero NaN/Inf when all modules are disabled.
    public static func computeNormalizedModuleWeights(
        profile: ActiveStrategyProfile,
        marketClass: MarketClass,
        timeframe: Timeframe,
        isLiveEvaluation: Bool,
        orderFlowAssessment: OrderFlowAssessment?,
        alignedIDs: Set<String> = [],
        opposingIDs: Set<String> = [],
        reliabilityWeights: [String: Double] = [:],
        strengthByID: [String: Double] = [:]
    ) -> [StrategyModuleWeightEntry] {
        struct Draft {
            let id: String
            let displayName: String
            let baseWeight: Double
            let rawScore: Double
            let isActive: Bool
            let skippedReason: String?
        }

        var drafts: [Draft] = []
        drafts.reserveCapacity(StrategyID.allCases.count + 1)

        for sid in StrategyID.allCases {
            let baseW = resolvedWeight(for: sid, reliabilityWeights: reliabilityWeights)

            let isEnabled = profile.enabledStrategies.contains(sid)
            let isApplicable = sid.isApplicable(to: marketClass)
            let isActive = isEnabled && isApplicable
            let reason: String?
            if !isEnabled {
                reason = "Disabled in Settings"
            } else if !isApplicable {
                reason = "Not applicable on \(marketClass.displayName)"
            } else {
                reason = nil
            }

            let boundedStrength: Double = {
                if let s = strengthByID[sid.rawValue], s.isFinite {
                    return min(1.0, max(0.5, s))
                }
                return 1.0
            }()

            let rawScore: Double
            if !isActive {
                rawScore = 0.0
            } else if alignedIDs.contains(sid.rawValue) {
                rawScore = boundedStrength
            } else if opposingIDs.contains(sid.rawValue) {
                rawScore = -boundedStrength
            } else {
                rawScore = 0.0
            }

            drafts.append(Draft(
                id: sid.rawValue,
                displayName: sid.displayName,
                baseWeight: baseW,
                rawScore: rawScore,
                isActive: isActive,
                skippedReason: reason
            ))
        }

        // Optional Crypto-Only Live Order Flow module with timeframe-aware base weight
        let ofBaseWeight = OrderFlowAnalyzer.timeframeBaseWeight(for: timeframe)
        let ofActive = profile.isOrderFlowEnabled
            && marketClass == .crypto
            && isLiveEvaluation
            && (orderFlowAssessment?.alignment ?? .unavailable) != .unavailable
        let ofSkippedReason: String?
        if !profile.isOrderFlowEnabled {
            ofSkippedReason = "Disabled in Settings"
        } else if marketClass != .crypto {
            ofSkippedReason = "Crypto-only module skipped on \(marketClass.displayName)"
        } else if !isLiveEvaluation {
            ofSkippedReason = "Excluded from historical replay (anti-repainting)"
        } else if !ofActive {
            ofSkippedReason = orderFlowAssessment?.unavailableReason ?? "Live snapshot unavailable"
        } else {
            ofSkippedReason = nil
        }

        let ofRawScore: Double
        if ofActive, let of = orderFlowAssessment {
            switch of.alignment {
            case .aligned: ofRawScore = max(0.25, abs(of.compositeScore))
            case .conflicting: ofRawScore = -max(0.25, abs(of.compositeScore))
            case .neutral, .unavailable: ofRawScore = 0.0
            }
        } else {
            ofRawScore = 0.0
        }

        drafts.append(Draft(
            id: "crypto_order_flow",
            displayName: "Order Flow (Crypto Only)",
            baseWeight: ofBaseWeight,
            rawScore: ofRawScore,
            isActive: ofActive,
            skippedReason: ofSkippedReason
        ))

        let activeBaseSum = drafts
            .filter(\.isActive)
            .reduce(0.0) { $0 + $1.baseWeight }

        return drafts.map { d in
            let effW: Double
            if d.isActive && activeBaseSum.isFinite && activeBaseSum > 0 {
                effW = d.baseWeight / activeBaseSum
            } else {
                effW = 0.0
            }
            return StrategyModuleWeightEntry(
                id: d.id,
                displayName: d.displayName,
                baseWeight: d.baseWeight,
                effectiveWeight: effW.isFinite ? effW : 0.0,
                rawScore: d.rawScore.isFinite ? d.rawScore : 0.0,
                isActive: d.isActive,
                skippedReason: d.skippedReason
            )
        }
    }

    /// Evaluates full multi-strategy confluence, calibrated Confidence %, Trap warnings,
    /// Crypto-Only live Order Flow & Absorption, dynamic weight re-normalization,
    /// and weak-setup rejection diagnostics strictly in deterministic Swift code.
    public static func score(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        htfTimeframe: Timeframe,
        candles: [Candle],
        htfBias: TradeDirection,
        ict: ICTAnalysis,
        htfICT: ICTAnalysis?,
        candlestickContributions: [StrategyContribution],
        momentum: TrendMomentumSnapshot,
        regimeAssessment: RegimeAssessment,
        traps: [BehavioralTrap],
        positioning: PositioningAssessment?,
        preNewsShield: PreNewsShieldStatus?,
        macroImpulse: MacroClusterImpulse?,
        config: EngineConfig,
        dataProvider: String,
        isMarketClosed: Bool,
        nowEpochSeconds: TimeInterval,
        newsCatalyst: NewsCatalystAssessment? = nil,
        marketClosedReason: String? = nil,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        isLiveEvaluation: Bool = true,
        postNewsWhipsaw: PostNewsWhipsawStatus? = nil
    ) -> TradeSignal? {
        guard let lastBar = candles.last else { return nil }
        let profile = config.activeStrategyProfile

        // Safe all-disabled guard: zero NaN/Inf, neutral/no-signal when user disables every module
        if profile.enabledStrategies.isEmpty && !profile.isOrderFlowApplicable(for: asset.marketClass) {
            return nil
        }

        let killzone = SessionCalendar.killzone(for: asset, candle: lastBar)

        // Hard per-strategy gate: disabled detectors and sub-50% ghost noise traps contribute zero traps and zero vetoes.
        let enabled = config.enabledStrategies
        let traps = traps.filter { trap in
            guard StrategyID.forTrapKind(trap.triggerKind).map({ enabled.contains($0) }) ?? false else {
                return false
            }
            if trap.isActionable, let score = trap.computedScore, score < 50.0 {
                return false
            }
            return true
        }
        let positioning: PositioningAssessment? = positioning.flatMap { pos in
            enabled.contains(pos.provenance == .okxFundingOI ? .positioningOkx : .positioningCot) ? pos : nil
        }

        // Gather all enabled strategy contributions (individual `enabledStrategies` is the single source of truth)
        var allContributions: [StrategyContribution] = []
        allContributions.append(contentsOf: ict.contributions)
        allContributions.append(contentsOf: candlestickContributions)
        allContributions.append(contentsOf: momentum.contributions)

        let effectiveTraps = traps
        let effectivePositioning = positioning
        let trapFreshnessBars: Int
        switch timeframe {
        case .m15: trapFreshnessBars = 5
        case .m30: trapFreshnessBars = 4
        case .h1: trapFreshnessBars = 4
        case .h4: trapFreshnessBars = 3
        case .d1: trapFreshnessBars = 2
        }
        let actionableTraps = effectiveTraps.filter { $0.isActionable && ($0.computedScore ?? 50.0) >= 50.0 }
        let freshTrap = actionableTraps.last(where: { candles.count - 1 - $0.triggerBarIndex <= trapFreshnessBars || $0.state == .returned })
        if let trap = freshTrap {
            let trapSID = StrategyID.forTrapKind(trap.triggerKind)
            let trapID = trapSID?.rawValue ?? "trap_\(trap.triggerKind.rawValue.lowercased().replacingOccurrences(of: " ", with: "_"))"
            let trapWeight = trapSID.map { resolvedWeight(for: $0, reliabilityWeights: config.historicalReliabilityWeights) } ?? 1.25
            let trapWinRate = trapSID.map { defaultHistoricalWinRate(for: $0) } ?? 0.56
            allContributions.append(
                StrategyContribution(
                    id: trapID,
                    name: "\(trap.direction.rawValue) (\(trap.state.rawValue.capitalized))",
                    group: .behavioralTrap,
                    direction: trap.direction.institutionalDirection,
                    weight: trapWeight,
                    historicalWinRate: trapWinRate,
                    detail: trap.detail
                )
            )
        }

        // Positioning contribution (OKX Funding/OI or CFTC COT)
        if let pos = effectivePositioning, pos.proDirection != .neutral {
            let posSID: StrategyID = (pos.provenance == .okxFundingOI) ? .positioningOkx : .positioningCot
            let posWeight = resolvedWeight(for: posSID, reliabilityWeights: config.historicalReliabilityWeights)
            allContributions.append(
                StrategyContribution(
                    id: posSID.rawValue,
                    name: pos.provenance == .okxFundingOI ? "OKX Pro/OI Flow" : "CFTC COT Smart Money",
                    group: .behavioralTrap,
                    direction: pos.proDirection,
                    weight: posWeight,
                    historicalWinRate: defaultHistoricalWinRate(for: posSID),
                    detail: pos.summary
                )
            )
        }

        // Macro Surprise catalyst contribution (two-channel inflation/rates vs growth/labor polarity)
        var macroAlignedDir: TradeDirection = .neutral
        if enabled.contains(.macroSurpriseCatalyst), let imp = macroImpulse {
            macroAlignedDir = MacroPolarityTable.impactDirection(for: asset, impulse: imp)
            if macroAlignedDir != .neutral && !imp.isWhipsawCautionActive {
                let macroWeight = resolvedWeight(for: .macroSurpriseCatalyst, reliabilityWeights: config.historicalReliabilityWeights)
                allContributions.append(
                    StrategyContribution(
                        id: StrategyID.macroSurpriseCatalyst.rawValue,
                        name: "Macro Surprise Catalyst",
                        group: .macroCatalyst,
                        direction: macroAlignedDir,
                        weight: macroWeight,
                        historicalWinRate: defaultHistoricalWinRate(for: .macroSurpriseCatalyst),
                        detail: imp.headlineStrip
                    )
                )
            }
        }

        // Drop any contribution whose StrategyID is disabled (defense in depth; detectors already gate at source)
        allContributions = allContributions.filter { contrib in
            guard let sid = contrib.strategyID else { return true }
            return enabled.contains(sid)
        }

        // Split long vs short independent strategy contributions
        let longContribs = deduplicateById(allContributions.filter { $0.direction == .long })
        let shortContribs = deduplicateById(allContributions.filter { $0.direction == .short })

        let longScore = longContribs.reduce(0.0) { $0 + ($1.weight * $1.strength) }
        let shortScore = shortContribs.reduce(0.0) { $0 + ($1.weight * $1.strength) }

        let dominantDirection: TradeDirection
        let aligned: [StrategyContribution]
        let opposing: [StrategyContribution]

        if longScore > shortScore && !longContribs.isEmpty {
            dominantDirection = .long
            aligned = longContribs
            opposing = shortContribs
        } else if shortScore > longScore && !shortContribs.isEmpty {
            dominantDirection = .short
            aligned = shortContribs
            opposing = longContribs
        } else if let trap = freshTrap {
            dominantDirection = trap.direction.institutionalDirection
            aligned = dominantDirection == .long ? longContribs : shortContribs
            opposing = dominantDirection == .long ? shortContribs : longContribs
        } else {
            dominantDirection = .neutral
            aligned = []
            opposing = []
        }

        // Calculate numeric levels purely in code (with regime awareness, timeframe-aware R:R, friction-aware SL floor & ATR ceilings)
        let levels = TradeLevelCalculator.calculate(
            direction: dominantDirection,
            candles: candles,
            ict: ict,
            htfICT: htfICT,
            atr: momentum.atr14,
            minimumRiskReward: config.minimumRiskReward,
            mode: config.levelCalculationMode,
            fixedStopLossPercent: config.fixedStopLossPercent,
            fixedTP1Percent: config.fixedTP1Percent,
            fixedTP2Percent: config.fixedTP2Percent,
            enableTP2Target: config.enableTP2Target,
            timeframe: timeframe,
            marketClass: asset.marketClass,
            entryMode: config.entryMode,
            regimeAssessment: regimeAssessment
        )

        // Crypto-Only Live Order Flow & Institutional Absorption evaluation (strictly nil/skipped on non-crypto or historical replays)
        let orderFlowEval = OrderFlowAnalyzer.evaluate(
            snapshot: isLiveEvaluation ? orderFlowSnapshot : nil,
            marketClass: asset.marketClass,
            isOrderFlowEnabled: config.isOrderFlowEnabled,
            isLiveEvaluation: isLiveEvaluation,
            candidateDirection: dominantDirection,
            entryPrice: levels?.entryMid,
            takeProfit1: levels?.tp1,
            nowEpochSeconds: nowEpochSeconds,
            symbol: asset.symbol
        )
        let orderFlowStatusString: String = {
            if !config.isOrderFlowEnabled { return "off" }
            if asset.marketClass != .crypto { return "non_crypto" }
            if !isLiveEvaluation || orderFlowEval.alignment == .unavailable { return "unavailable" }
            return orderFlowEval.alignment.rawValue
        }()

        // Causal HTF dealing-range location & opposing HTF obstacle assessment
        let primaryHTFLocation = evaluateHTFDealingRangeLocation(
            direction: dominantDirection,
            htfICT: htfICT,
            lastClose: lastBar.close,
            atr14: momentum.atr14,
            htfBias: htfBias,
            regimeAssessment: regimeAssessment,
            aligned: aligned
        )

        // Calibrated 4-Pillar + Dynamic Re-Normalized Signal Strength & Logistic Confidence (capped <= 92%, closed-market <= 72%)
        let breakdown = computeStrengthBreakdown(
            aligned: aligned,
            opposing: opposing,
            dominantDirection: dominantDirection,
            htfBias: htfBias,
            htfICT: htfICT,
            lastClose: lastBar.close,
            atr14: momentum.atr14,
            killzone: killzone,
            regimeAssessment: regimeAssessment,
            positioning: effectivePositioning,
            macroAlignedDir: macroAlignedDir,
            macroImpulse: macroImpulse,
            newsCatalyst: newsCatalyst,
            preNewsShield: preNewsShield,
            freshTrap: freshTrap,
            isMarketClosed: isMarketClosed,
            profile: profile,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            isLiveEvaluation: isLiveEvaluation,
            orderFlowAssessment: orderFlowEval,
            orderFlowStatus: orderFlowStatusString,
            reliabilityWeights: config.historicalReliabilityWeights
        )
        let confidence = breakdown.finalConfidencePercent

        // Hard Gate Checks (all enforced in deterministic Swift code)
        var rejectionReasons: [String] = []
        let primaryPillarCheck = evaluatePillarIndependence(
            aligned: aligned,
            direction: dominantDirection,
            htfBias: htfBias,
            htfLocation: primaryHTFLocation,
            orderFlowAssessment: orderFlowEval,
            marketClass: asset.marketClass,
            isLiveEvaluation: isLiveEvaluation,
            isOrderFlowEnabled: config.isOrderFlowEnabled
        )
        let applicableForMarket = profile.applicableStrategies(for: asset.marketClass)
        let applicableCount = max(1, applicableForMarket.count)
        let requiredAlignedCount = min(max(3, config.minimumAlignedStrategies), applicableCount)
        let enabledPillarCount = Set(applicableForMarket.map(\.pillar)).count

        if dominantDirection == .neutral || aligned.count < requiredAlignedCount {
            rejectionReasons.append("Only \(aligned.count)/\(requiredAlignedCount) independent strategies aligned")
        }
        let requireTwoPillars = (requiredAlignedCount >= 2 && enabledPillarCount >= 2)
        if requireTwoPillars && primaryPillarCheck.effectiveIndependentPillarCount < 2 && aligned.count >= requiredAlignedCount {
            if primaryPillarCheck.isPureSingleBarImpulse && !primaryPillarCheck.hasContextualBacking {
                rejectionReasons.append("Lacks multi-pillar independence (single-bar impulse requires structural, HTF location, or flow backing)")
            } else {
                rejectionReasons.append("Lacks multi-pillar independence (only \(primaryPillarCheck.effectiveIndependentPillarCount) orthogonal pillar)")
            }
        }
        if confidence < config.minimumConfidencePercent {
            rejectionReasons.append("Confidence \(String(format: "%.1f", confidence)) below \(String(format: "%.0f", config.minimumConfidencePercent)) gate")
        }
        let useNetRRForPrimary = (config.levelCalculationMode != .fixedPercent)
        if let lv = levels {
            let primaryRR = gatedRiskRewardRatio(for: lv, useNetRiskReward: useNetRRForPrimary)
            if primaryRR < config.minimumRiskReward - 1e-6 {
                rejectionReasons.append(
                    riskRewardRejectionReason(
                        levels: lv,
                        minimumRiskReward: config.minimumRiskReward,
                        useNetRiskReward: useNetRRForPrimary
                    )
                )
            }
            let maxSL = config.maxStopLossPercent(for: asset.marketClass)
            if lv.riskPercent > maxSL {
                rejectionReasons.append("Stop-loss \(String(format: "%.2f", lv.riskPercent))% exceeds \(String(format: "%.1f", maxSL))% cap")
            }
        } else {
            rejectionReasons.append("Could not anchor structural invalidation levels")
        }
        // Hard Crisis Circuit-Breaker: crisis regime ALWAYS vetoes STRONG_SIGNAL (never ledger-eligible)
        if regimeAssessment.regime == .crisis {
            rejectionReasons.append("Crisis regime active (risk_state=reduce; hard circuit-breaker veto)")
        }
        // Crypto Order-Flow Strong Conflict Hard Veto (only when Order Flow is ON and strong conflict confirmed)
        let isOrderFlowHardVeto = config.isOrderFlowEnabled
            && asset.marketClass == .crypto
            && isLiveEvaluation
            && orderFlowEval.isStrongConflict
        if isOrderFlowHardVeto {
            let note = orderFlowEval.warningNote ?? "Strong opposing institutional order flow"
            rejectionReasons.append("Order Flow conflict veto: \(note)")
        }
        if let shield = preNewsShield, shield.isBlackoutActive && config.pauseSignalsDuringPreNewsWindow {
            rejectionReasons.append("Pre-News Volatility Shield active (\(shield.badgeText))")
        }
        if let imp = macroImpulse, imp.isWhipsawCautionActive {
            rejectionReasons.append("Post-news 5m whipsaw / mixed-print caution active")
        } else if let postWhipsaw = postNewsWhipsaw, config.pauseSignalsDuringPreNewsWindow {
            rejectionReasons.append("Post-News Whipsaw Guard active (\(postWhipsaw.badgeText))")
        }
        // Unresolved opposing behavioral trap blocks primary signal
        if let opposingTrap = actionableTraps.last(where: { $0.direction.institutionalDirection == dominantDirection.opposite }) {
            let priceFmt = ChartPricePrecision.resolve(symbol: asset.symbol, marketClass: asset.marketClass, referencePrice: opposingTrap.level)
            rejectionReasons.append("Opposing unresolved \(opposingTrap.direction.rawValue) active at \(priceFmt.format(opposingTrap.level))")
        }

        // Determine final SignalCategory & Tier
        var category: SignalCategory
        var tier: SignalTier
        let trapDir: TrapDirection?

        if rejectionReasons.isEmpty {
            category = .strongSignal
            trapDir = freshTrap?.direction
            if confidence >= 80.0 {
                tier = .aPlusInstitutional
            } else if confidence >= 73.0 {
                tier = .highConviction
            } else {
                tier = .aligned
            }
        } else if regimeAssessment.regime == .crisis {
            // Hard crisis circuit-breaker ALWAYS forces weak_and_filtered (never strongSignal or trapAlert)
            category = .weakSignal
            tier = .weakFiltered
            trapDir = freshTrap?.direction
        } else if let trap = freshTrap,
                  (trap.state == .trigger || trap.state == .returned || trap.triggerKind == .postNewsWhipsawTrap),
                  (trap.direction.institutionalDirection != dominantDirection || !isOrderFlowHardVeto) {
            // Allow opposing traps to flip so post-flip Order Flow hard-veto is evaluated strictly against `finalDirection`
            category = .trapAlert
            tier = .trapWarning
            trapDir = trap.direction
        } else if isOrderFlowHardVeto {
            // Hard Order Flow veto forces weak_and_filtered (never strongSignal or non-flipping trapAlert)
            category = .weakSignal
            tier = .weakFiltered
            trapDir = freshTrap?.direction
        } else {
            category = .weakSignal
            tier = .weakFiltered
            trapDir = freshTrap?.direction
        }

        let finalDirection: TradeDirection
        let finalLevels: TradeLevels?
        let finalAligned: [StrategyContribution]
        let finalBreakdown: SignalStrengthBreakdown
        let finalConfidence: Double
        let finalOrderFlowEval: OrderFlowAssessment
        let finalOrderFlowStatus: String
        let finalHTFLocation: HTFLocationAssessment
        let finalUseNetRiskReward: Bool

        func applyTrapConvictionFloor(
            to base: SignalStrengthBreakdown,
            isTrapCategory: Bool
        ) -> (breakdown: SignalStrengthBreakdown, confidence: Double) {
            guard isTrapCategory, let trap = freshTrap else {
                return (base, base.finalConfidencePercent)
            }
            let trapScore: Double
            if let computed = trap.computedScore {
                guard computed.isFinite else {
                    return (base, base.finalConfidencePercent)
                }
                trapScore = computed
            } else {
                // Direct ConfluenceScorer.score() callers may omit computedScore; match the L257 50.0 default floor
                trapScore = 50.0
            }
            let cappedTrapScore = isMarketClosed ? min(trapScore, 72.0) : min(92.0, trapScore)
            let lifted = max(base.finalConfidencePercent, cappedTrapScore)
            guard lifted > base.finalConfidencePercent + 1e-6 else {
                return (base, base.finalConfidencePercent)
            }
            let liftedLabel: String
            if lifted >= 80.0 {
                liftedLabel = "Institutional A+"
            } else if lifted >= 73.0 {
                liftedLabel = "Strong"
            } else if lifted >= 65.0 {
                liftedLabel = "Moderate"
            } else {
                liftedLabel = "Weak"
            }
            let updatedBreakdown = SignalStrengthBreakdown(
                technicalScore: base.technicalScore,
                psychologyScore: base.psychologyScore,
                newsMacroScore: base.newsMacroScore,
                regimeRiskAdjustment: base.regimeRiskAdjustment,
                finalConfidencePercent: lifted,
                strengthLabel: liftedLabel,
                notes: base.notes + ["Behavioral trap conviction aligned (\(Int(lifted.rounded())))"],
                moduleContributions: base.moduleContributions,
                activeModuleCount: base.activeModuleCount,
                totalApplicableModuleCount: base.totalApplicableModuleCount,
                orderFlowScore: base.orderFlowScore,
                orderFlowStatus: base.orderFlowStatus,
                gateMargins: base.gateMargins
            )
            return (updatedBreakdown, lifted)
        }

        if category == .trapAlert, let td = trapDir, td.institutionalDirection != dominantDirection {
            finalDirection = td.institutionalDirection
            finalAligned = opposing
            finalHTFLocation = evaluateHTFDealingRangeLocation(
                direction: finalDirection,
                htfICT: htfICT,
                lastClose: lastBar.close,
                atr14: momentum.atr14,
                htfBias: htfBias,
                regimeAssessment: regimeAssessment,
                aligned: finalAligned
            )
            let calculatedLevels = TradeLevelCalculator.calculate(
                direction: finalDirection,
                candles: candles,
                ict: ict,
                htfICT: htfICT,
                atr: momentum.atr14,
                minimumRiskReward: config.minimumRiskReward,
                mode: config.levelCalculationMode,
                fixedStopLossPercent: config.fixedStopLossPercent,
                fixedTP1Percent: config.fixedTP1Percent,
                fixedTP2Percent: config.fixedTP2Percent,
                enableTP2Target: config.enableTP2Target,
                timeframe: timeframe,
                marketClass: asset.marketClass,
                entryMode: config.entryMode,
                regimeAssessment: regimeAssessment
            )
            if let calculatedLevels {
                finalLevels = calculatedLevels
                finalUseNetRiskReward = (config.levelCalculationMode != .fixedPercent)
            } else if let trap = freshTrap {
                finalLevels = TradeLevelCalculator.synthesizeTrapLevels(
                    trap: trap,
                    candles: candles,
                    atr: momentum.atr14,
                    marketClass: asset.marketClass,
                    timeframe: timeframe,
                    enableTP2Target: config.enableTP2Target,
                    maxStopLossPercent: config.maxStopLossPercent(for: asset.marketClass)
                )
                finalUseNetRiskReward = true
            } else {
                finalLevels = nil
                finalUseNetRiskReward = (config.levelCalculationMode != .fixedPercent)
            }
            finalOrderFlowEval = OrderFlowAnalyzer.evaluate(
                snapshot: isLiveEvaluation ? orderFlowSnapshot : nil,
                marketClass: asset.marketClass,
                isOrderFlowEnabled: config.isOrderFlowEnabled,
                isLiveEvaluation: isLiveEvaluation,
                candidateDirection: finalDirection,
                entryPrice: finalLevels?.entryMid,
                takeProfit1: finalLevels?.tp1,
                nowEpochSeconds: nowEpochSeconds,
                symbol: asset.symbol
            )
            finalOrderFlowStatus = {
                if !config.isOrderFlowEnabled { return "off" }
                if asset.marketClass != .crypto { return "non_crypto" }
                if !isLiveEvaluation || finalOrderFlowEval.alignment == .unavailable { return "unavailable" }
                return finalOrderFlowEval.alignment.rawValue
            }()

            // Clear stale opposing pre-flip rejections and recompute post-flip validations strictly for `finalDirection`
            rejectionReasons = []
            if htfBias == finalDirection.opposite {
                rejectionReasons.append("Counter-HTF structure (\(htfTimeframe.rawValue) bias is \(htfBias.rawValue))")
            }
            if let lv = finalLevels {
                let flipRR = gatedRiskRewardRatio(for: lv, useNetRiskReward: finalUseNetRiskReward)
                if flipRR < config.minimumRiskReward - 1e-6 {
                    rejectionReasons.append(
                        riskRewardRejectionReason(
                            levels: lv,
                            minimumRiskReward: config.minimumRiskReward,
                            useNetRiskReward: finalUseNetRiskReward
                        )
                    )
                }
                let maxSL = config.maxStopLossPercent(for: asset.marketClass)
                if lv.riskPercent > maxSL {
                    rejectionReasons.append("Stop-loss \(String(format: "%.2f", lv.riskPercent))% exceeds \(String(format: "%.1f", maxSL))% cap")
                }
            } else {
                rejectionReasons.append("Could not anchor structural invalidation levels")
            }
            if let shield = preNewsShield, shield.isBlackoutActive && config.pauseSignalsDuringPreNewsWindow {
                rejectionReasons.append("Pre-News Volatility Shield active (\(shield.badgeText))")
            }
            if let imp = macroImpulse, imp.isWhipsawCautionActive {
                rejectionReasons.append("Post-news 5m whipsaw / mixed-print caution active")
            } else if let postWhipsaw = postNewsWhipsaw, config.pauseSignalsDuringPreNewsWindow {
                rejectionReasons.append("Post-News Whipsaw Guard active (\(postWhipsaw.badgeText))")
            }
            if let postFlipOpposingTrap = actionableTraps.last(where: { $0.direction.institutionalDirection == finalDirection.opposite }) {
                let priceFmt = ChartPricePrecision.resolve(symbol: asset.symbol, marketClass: asset.marketClass, referencePrice: postFlipOpposingTrap.level)
                rejectionReasons.append("Opposing unresolved \(postFlipOpposingTrap.direction.rawValue) active at \(priceFmt.format(postFlipOpposingTrap.level))")
            }

            let isPostFlipOrderFlowHardVeto = config.isOrderFlowEnabled
                && asset.marketClass == .crypto
                && isLiveEvaluation
                && finalOrderFlowEval.isStrongConflict
            if isPostFlipOrderFlowHardVeto {
                let note = finalOrderFlowEval.warningNote ?? "Strong opposing institutional order flow"
                rejectionReasons.append("Order Flow conflict veto: \(note)")
                category = .weakSignal
                tier = .weakFiltered
            }
            let rawFlipBreakdown = computeStrengthBreakdown(
                aligned: opposing,
                opposing: aligned,
                dominantDirection: finalDirection,
                htfBias: htfBias,
                htfICT: htfICT,
                lastClose: lastBar.close,
                atr14: momentum.atr14,
                killzone: killzone,
                regimeAssessment: regimeAssessment,
                positioning: effectivePositioning,
                macroAlignedDir: macroAlignedDir,
                macroImpulse: macroImpulse,
                newsCatalyst: newsCatalyst,
                preNewsShield: preNewsShield,
                freshTrap: freshTrap,
                isMarketClosed: isMarketClosed,
                profile: profile,
                marketClass: asset.marketClass,
                timeframe: timeframe,
                isLiveEvaluation: isLiveEvaluation,
                orderFlowAssessment: finalOrderFlowEval,
                orderFlowStatus: finalOrderFlowStatus,
                reliabilityWeights: config.historicalReliabilityWeights
            )
            let resolved = applyTrapConvictionFloor(to: rawFlipBreakdown, isTrapCategory: category == .trapAlert)
            finalBreakdown = resolved.breakdown
            finalConfidence = resolved.confidence
        } else {
            finalDirection = dominantDirection
            finalHTFLocation = primaryHTFLocation
            var didSynthesizeTrapLevels = false
            if let levels {
                finalLevels = levels
                finalUseNetRiskReward = useNetRRForPrimary
            } else if category == .trapAlert, let trap = freshTrap {
                let synthesized = TradeLevelCalculator.synthesizeTrapLevels(
                    trap: trap,
                    candles: candles,
                    atr: momentum.atr14,
                    marketClass: asset.marketClass,
                    timeframe: timeframe,
                    enableTP2Target: config.enableTP2Target,
                    maxStopLossPercent: config.maxStopLossPercent(for: asset.marketClass)
                )
                finalLevels = synthesized
                if let lv = synthesized {
                    didSynthesizeTrapLevels = true
                    finalUseNetRiskReward = true
                    rejectionReasons.removeAll { $0 == "Could not anchor structural invalidation levels" }
                    let synthRR = gatedRiskRewardRatio(for: lv, useNetRiskReward: true)
                    if synthRR < config.minimumRiskReward - 1e-6 {
                        rejectionReasons.append(
                            riskRewardRejectionReason(
                                levels: lv,
                                minimumRiskReward: config.minimumRiskReward,
                                useNetRiskReward: true
                            )
                        )
                    }
                    let maxSL = config.maxStopLossPercent(for: asset.marketClass)
                    if lv.riskPercent > maxSL {
                        rejectionReasons.append("Stop-loss \(String(format: "%.2f", lv.riskPercent))% exceeds \(String(format: "%.1f", maxSL))% cap")
                    }
                } else {
                    finalUseNetRiskReward = useNetRRForPrimary
                }
            } else {
                finalLevels = nil
                finalUseNetRiskReward = useNetRRForPrimary
            }
            finalAligned = aligned

            // Sprint 1 Carry-Forward Note 1: if a non-flipping live Crypto `.trapAlert` synthesized trap levels,
            // re-evaluate Order Flow against the real synthesized `(entryMid, tp1)` so blocking-wall checks reflect real targets!
            if didSynthesizeTrapLevels && config.isOrderFlowEnabled && asset.marketClass == .crypto && isLiveEvaluation {
                finalOrderFlowEval = OrderFlowAnalyzer.evaluate(
                    snapshot: orderFlowSnapshot,
                    marketClass: asset.marketClass,
                    isOrderFlowEnabled: config.isOrderFlowEnabled,
                    isLiveEvaluation: isLiveEvaluation,
                    candidateDirection: finalDirection,
                    entryPrice: finalLevels?.entryMid,
                    takeProfit1: finalLevels?.tp1,
                    nowEpochSeconds: nowEpochSeconds,
                    symbol: asset.symbol
                )
                finalOrderFlowStatus = (finalOrderFlowEval.alignment == .unavailable)
                    ? "unavailable"
                    : finalOrderFlowEval.alignment.rawValue
                if finalOrderFlowEval.isStrongConflict {
                    let note = finalOrderFlowEval.warningNote ?? "Strong opposing institutional order flow"
                    rejectionReasons.append("Order Flow conflict veto: \(note)")
                    category = .weakSignal
                    tier = .weakFiltered
                }
                let reevaluatedBreakdown = computeStrengthBreakdown(
                    aligned: finalAligned,
                    opposing: opposing,
                    dominantDirection: finalDirection,
                    htfBias: htfBias,
                    htfICT: htfICT,
                    lastClose: lastBar.close,
                    atr14: momentum.atr14,
                    killzone: killzone,
                    regimeAssessment: regimeAssessment,
                    positioning: effectivePositioning,
                    macroAlignedDir: macroAlignedDir,
                    macroImpulse: macroImpulse,
                    newsCatalyst: newsCatalyst,
                    preNewsShield: preNewsShield,
                    freshTrap: freshTrap,
                    isMarketClosed: isMarketClosed,
                    profile: profile,
                    marketClass: asset.marketClass,
                    timeframe: timeframe,
                    isLiveEvaluation: isLiveEvaluation,
                    orderFlowAssessment: finalOrderFlowEval,
                    orderFlowStatus: finalOrderFlowStatus,
                    reliabilityWeights: config.historicalReliabilityWeights
                )
                let resolved = applyTrapConvictionFloor(to: reevaluatedBreakdown, isTrapCategory: category == .trapAlert)
                finalBreakdown = resolved.breakdown
                finalConfidence = resolved.confidence
            } else {
                finalOrderFlowEval = orderFlowEval
                finalOrderFlowStatus = orderFlowStatusString
                let resolved = applyTrapConvictionFloor(to: breakdown, isTrapCategory: category == .trapAlert)
                finalBreakdown = resolved.breakdown
                finalConfidence = resolved.confidence
            }
        }

        // Hard minimum confirmation floor: NEVER emit any signal (Traps, Filtered, or Strong) below 50%.
        // Allow crisis/order-flow hard-vetoed weak diagnostics only if >= 50% (sub-50% setups are pure noise).
        if finalConfidence < 50.0 {
            return nil
        }

        // Attach deterministic pre-trade hard-gate proximity telemetry for both normal & post-flip paths
        let finalPillarCheck = evaluatePillarIndependence(
            aligned: finalAligned,
            direction: finalDirection,
            htfBias: htfBias,
            htfLocation: finalHTFLocation,
            orderFlowAssessment: finalOrderFlowEval,
            marketClass: asset.marketClass,
            isLiveEvaluation: isLiveEvaluation,
            isOrderFlowEnabled: config.isOrderFlowEnabled
        )
        let finalDistinctPillars = finalPillarCheck.effectiveIndependentPillarCount
        let requiredPillars = requireTwoPillars ? 2 : 1
        let maxSL = config.maxStopLossPercent(for: asset.marketClass)
        let showNetRRInGate = finalUseNetRiskReward && (finalLevels.map(hasMaterialFrictionDrag) == true)
        let computedGateMargins: [GateMarginItem] = [
            GateMarginItem(
                id: "strategies",
                label: "Strategies",
                actualDisplay: "\(finalAligned.count)",
                requiredDisplay: "\(requiredAlignedCount)",
                passed: finalDirection != .neutral && finalAligned.count >= requiredAlignedCount,
                marginRatio: Double(finalAligned.count) / Double(max(1, requiredAlignedCount))
            ),
            GateMarginItem(
                id: "pillars",
                label: "Pillars",
                actualDisplay: (finalPillarCheck.isPureSingleBarImpulse && !finalPillarCheck.hasContextualBacking && finalPillarCheck.rawDistinctPillarCount >= 2)
                    ? "1 (impulse)"
                    : "\(finalDistinctPillars)",
                requiredDisplay: "\(requiredPillars)",
                passed: !requireTwoPillars || finalDistinctPillars >= 2,
                marginRatio: Double(finalDistinctPillars) / Double(max(1, requiredPillars))
            ),
            GateMarginItem(
                id: "score",
                label: "Score",
                actualDisplay: String(format: "%.1f", finalConfidence),
                requiredDisplay: String(format: "%.0f", config.minimumConfidencePercent),
                passed: finalConfidence >= config.minimumConfidencePercent,
                marginRatio: config.minimumConfidencePercent > 1e-9
                    ? (finalConfidence / config.minimumConfidencePercent)
                    : 1.0
            ),
            GateMarginItem(
                id: "risk_reward",
                label: showNetRRInGate ? "Net R:R" : "R:R",
                actualDisplay: finalLevels.map {
                    String(format: "%.2f", gatedRiskRewardRatio(for: $0, useNetRiskReward: finalUseNetRiskReward))
                } ?? "N/A",
                requiredDisplay: String(format: "%.2f", config.minimumRiskReward),
                passed: finalLevels.map {
                    gatedRiskRewardRatio(for: $0, useNetRiskReward: finalUseNetRiskReward) >= config.minimumRiskReward - 1e-6
                } ?? false,
                marginRatio: finalLevels.map {
                    config.minimumRiskReward > 1e-9
                        ? (gatedRiskRewardRatio(for: $0, useNetRiskReward: finalUseNetRiskReward) / config.minimumRiskReward)
                        : 1.0
                } ?? 0.0
            ),
            GateMarginItem(
                id: "stop_loss",
                label: "SL",
                actualDisplay: finalLevels.map { String(format: "%.2f%%", $0.riskPercent) } ?? "N/A",
                requiredDisplay: String(format: "%.1f%%", maxSL),
                passed: finalLevels.map { $0.riskPercent <= maxSL } ?? false,
                marginRatio: finalLevels.map { lv in
                    if lv.riskPercent > 1e-9 && maxSL > 0 {
                        return maxSL / lv.riskPercent
                    }
                    return lv.riskPercent <= maxSL ? 1.0 : 0.0
                } ?? 0.0
            )
        ]
        let enrichedBreakdown = finalBreakdown.withGateMargins(computedGateMargins)

        let psychReport = PsychologyReportBuilder.build(
            category: category,
            signalDirection: finalDirection,
            ict: ict,
            traps: effectiveTraps,
            positioning: effectivePositioning,
            macroImpulse: macroImpulse,
            rejectionReasons: rejectionReasons,
            rvol: momentum.rvol,
            regime: regimeAssessment.regime,
            newsCatalyst: newsCatalyst,
            asset: asset,
            activeProfile: profile,
            orderFlow: finalOrderFlowEval
        )

        // Chart overlay data (unmitigated FVGs, OBs, nearest intact liquidity pools, active traps, EQ, EMAs)
        var zones: [PriceZoneOverlay] = []
        for (idx, fvg) in ict.fvgs.filter(\.isUnmitigated).suffix(3).enumerated() {
            let originIdx = max(0, fvg.formedAtIndex - 2)
            let originEpoch: TimeInterval? = (originIdx >= 0 && originIdx < candles.count)
                ? candles[originIdx].openTimeEpochSeconds
                : nil
            zones.append(PriceZoneOverlay(
                id: "fvg-\(fvg.formedAtIndex)-\(idx)",
                label: fvg.direction == .long ? "Bull FVG" : "Bear FVG",
                kind: .fvg,
                direction: fvg.direction,
                top: fvg.top,
                bottom: fvg.bottom,
                startBarIndex: fvg.formedAtIndex,
                startEpochSeconds: originEpoch
            ))
        }
        for (idx, ob) in ict.orderBlocks.filter(\.isUnmitigated).suffix(2).enumerated() {
            let originEpoch: TimeInterval? = (ob.originBarIndex >= 0 && ob.originBarIndex < candles.count)
                ? candles[ob.originBarIndex].openTimeEpochSeconds
                : nil
            zones.append(PriceZoneOverlay(
                id: "ob-\(ob.originBarIndex)-\(idx)",
                label: ob.direction == .long ? "Bull OB" : "Bear OB",
                kind: .orderBlock,
                direction: ob.direction,
                top: ob.top,
                bottom: ob.bottom,
                startBarIndex: ob.originBarIndex,
                startEpochSeconds: originEpoch
            ))
        }
        let nearestIntactPools = ict.liquidityPools
            .filter { $0.isIntact && $0.price.isFinite && $0.price > 0 && $0.bandLow.isFinite && $0.bandHigh.isFinite && $0.bandLow > 0 }
            .sorted { lhs, rhs in
                let dL = abs(lhs.price - lastBar.close)
                let dR = abs(rhs.price - lastBar.close)
                if abs(dL - dR) > 1e-12 { return dL < dR }
                return lhs.id < rhs.id
            }
            .prefix(4)
        for pool in nearestIntactPools {
            zones.append(PriceZoneOverlay(
                id: pool.id,
                label: pool.kind.shortLabel,
                kind: .liquidityLevel,
                direction: pool.direction,
                top: max(pool.bandHigh, pool.bandLow),
                bottom: min(pool.bandHigh, pool.bandLow),
                startBarIndex: pool.formedAtBarIndex,
                startEpochSeconds: pool.formedAtEpochSeconds
            ))
        }

        var structureEvents: [StructureOverlayEvent] = []
        for (idx, brk) in ict.structureBreaks.suffix(4).enumerated() {
            guard brk.breakBarIndex >= 0, brk.breakBarIndex < candles.count else { continue }
            let bar = candles[brk.breakBarIndex]
            let kind: StructureOverlayEvent.Kind = (brk.kind == .bos) ? .bos : .choch
            let dirTag = (brk.direction == .long) ? "Bull" : "Bear"
            structureEvents.append(StructureOverlayEvent(
                id: "struct-\(kind.rawValue)-\(brk.breakBarIndex)-\(idx)",
                kind: kind,
                direction: brk.direction,
                price: brk.brokenLevel,
                timestampEpochSeconds: bar.openTimeEpochSeconds,
                label: "\(dirTag) \(kind.rawValue)"
            ))
        }
        for (idx, sweep) in ict.liquiditySweeps.suffix(3).enumerated() {
            guard sweep.sweepBarIndex >= 0, sweep.sweepBarIndex < candles.count else { continue }
            let bar = candles[sweep.sweepBarIndex]
            let dirTag = (sweep.reversalDirection == .long) ? "SSL" : "BSL"
            structureEvents.append(StructureOverlayEvent(
                id: "sweep-\(sweep.sweepBarIndex)-\(idx)",
                kind: .liquiditySweep,
                direction: sweep.reversalDirection,
                price: sweep.sweptLevel,
                timestampEpochSeconds: bar.openTimeEpochSeconds,
                label: "\(dirTag) Sweep"
            ))
        }
        structureEvents.sort { $0.timestampEpochSeconds < $1.timestampEpochSeconds }

        let overlays = ChartOverlayData(
            zones: zones,
            traps: effectiveTraps,
            structureEvents: structureEvents,
            equilibriumPrice: ict.equilibriumPrice,
            ema20: momentum.ema20,
            ema50: momentum.ema50,
            ema200: momentum.ema200
        )

        let fingerprint = makeFingerprint(
            symbol: asset.symbol,
            timeframe: timeframe,
            category: category,
            direction: finalDirection,
            barCloseEpochSeconds: lastBar.closeTimeEpochSeconds
        )

        let combinedCatalystBadge = macroImpulse?.headlineStrip ?? newsCatalyst?.headlineBadge

        let draftSignal = TradeSignal(
            id: fingerprint,
            fingerprint: fingerprint,
            symbol: asset.symbol,
            displayName: asset.displayName,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            category: category,
            direction: finalDirection,
            trapDirection: trapDir,
            tier: tier,
            confidencePercent: finalConfidence,
            regime: regimeAssessment.regime,
            riskState: regimeAssessment.riskState,
            killzone: killzone,
            htfBias: htfBias,
            generatedAtEpochSeconds: nowEpochSeconds,
            barCloseEpochSeconds: lastBar.closeTimeEpochSeconds,
            levels: finalLevels,
            alignedStrategies: finalAligned,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychReport,
            preNewsBadge: preNewsShield?.badgeText ?? postNewsWhipsaw?.badgeText,
            postNewsCatalystBadge: combinedCatalystBadge,
            overlays: overlays,
            recentCandles: Array(candles.suffix(48)),
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: dataProvider,
            isMarketClosedSnapshot: isMarketClosed,
            marketClosedReason: marketClosedReason,
            strengthBreakdown: enrichedBreakdown,
            matchedStrategyIDs: StrategyID.resolveMatched(
                alignedStrategies: finalAligned,
                category: category,
                trapDirection: trapDir,
                traps: effectiveTraps
            ),
            activeStrategyProfileKey: profile.profileKey,
            orderFlowStatus: finalOrderFlowStatus,
            orderFlowSummary: finalOrderFlowEval.chartSummary
        )
        return draftSignal.withNarrative(SignalNarrativeBuilder.build(for: draftSignal))
    }

    private static func regimeStrategyMultiplier(
        strategyID: StrategyID?,
        regime: MarketRegime,
        efficiencyRatio: Double,
        htfBias: TradeDirection,
        dominantDirection: TradeDirection
    ) -> Double {
        guard let sid = strategyID else { return 1.0 }
        let trendStrategies: Set<StrategyID> = [.momentumEmaPullback, .ictBos, .candleDisplacement, .momentumAtrSqueeze]
        let meanRevStrategies: Set<StrategyID> = [.ictLiquiditySweep, .momentumRsiDivergence, .candleHammerPinbar, .candleShootingStar, .ictMss]

        switch regime {
        case .trending:
            if trendStrategies.contains(sid) {
                return 1.15
            }
            if meanRevStrategies.contains(sid) {
                let isCounterTrendStrong = (htfBias == dominantDirection.opposite) && efficiencyRatio.isFinite && efficiencyRatio >= 0.55
                return isCounterTrendStrong ? 0.70 : 0.95
            }
            return 1.0
        case .meanReverting:
            if meanRevStrategies.contains(sid) {
                return 1.15
            }
            if trendStrategies.contains(sid) {
                return 0.85
            }
            return 1.0
        case .highVol, .crisis:
            return 1.0
        }
    }

    private struct HTFLocationAssessment: Sendable {
        let scoreAdjustment: Double
        let note: String?
        let isDeepChasing: Bool
        let isBlockedByHTFZone: Bool
        let hasBreakoutExemption: Bool
        let isNonExtremeHTFLocation: Bool
        let rangePosition: Double?
        let hasValidHTFContext: Bool

        static let none = HTFLocationAssessment(
            scoreAdjustment: 0.0,
            note: nil,
            isDeepChasing: false,
            isBlockedByHTFZone: false,
            hasBreakoutExemption: false,
            isNonExtremeHTFLocation: false,
            rangePosition: nil,
            hasValidHTFContext: false
        )
    }

    private struct PillarIndependenceAssessment: Sendable {
        let rawDistinctPillarCount: Int
        let effectiveIndependentPillarCount: Int
        let isPureSingleBarImpulse: Bool
        let hasContextualBacking: Bool
    }

    private static func hasMaterialFrictionDrag(_ levels: TradeLevels) -> Bool {
        guard let netRR = levels.netRiskRewardRatio,
              netRR.isFinite,
              levels.riskRewardRatio.isFinite
        else { return false }
        return (levels.riskRewardRatio - netRR) > 0.02
    }

    private static func gatedRiskRewardRatio(
        for levels: TradeLevels,
        useNetRiskReward: Bool
    ) -> Double {
        let rr = useNetRiskReward ? levels.effectiveRiskRewardRatio : levels.riskRewardRatio
        return rr.isFinite ? rr : 0.0
    }

    private static func riskRewardRejectionReason(
        levels: TradeLevels,
        minimumRiskReward: Double,
        useNetRiskReward: Bool
    ) -> String {
        let rr = gatedRiskRewardRatio(for: levels, useNetRiskReward: useNetRiskReward)
        if useNetRiskReward && hasMaterialFrictionDrag(levels) {
            return "Net R:R 1:\(String(format: "%.2f", rr)) (gross 1:\(String(format: "%.2f", levels.riskRewardRatio))) below 1:\(String(format: "%.1f", minimumRiskReward)) floor"
        }
        return "R:R 1:\(String(format: "%.2f", rr)) below 1:\(String(format: "%.1f", minimumRiskReward)) floor"
    }

    /// Evaluates causal HTF dealing-range position and proximity to unmitigated HTF opposing OB/FVG
    /// and intact HTF opposing liquidity pools/swings, penalizing extreme chasing unless backed by
    /// high-efficiency aligned breakout structure.
    private static func evaluateHTFDealingRangeLocation(
        direction: TradeDirection,
        htfICT: ICTAnalysis?,
        lastClose: Double,
        atr14: Double,
        htfBias: TradeDirection,
        regimeAssessment: RegimeAssessment,
        aligned: [StrategyContribution]
    ) -> HTFLocationAssessment {
        guard direction == .long || direction == .short,
              let htf = htfICT,
              lastClose.isFinite, lastClose > 0
        else { return .none }

        let safeATR = (atr14.isFinite && atr14 > 0)
            ? atr14
            : max(lastClose * 0.002, Double.leastNormalMagnitude)
        let zoneProximity = safeATR * 1.0
        let liquidityProximity = safeATR * 0.85

        let rangePos = MTFConfluenceAnalyzer.dealingRangePosition(
            close: lastClose,
            low: htf.dealingRangeLow,
            high: htf.dealingRangeHigh
        )

        let resolvedZone: DealingRangeZone? = {
            if let pos = rangePos {
                if pos > 0.54 { return .premium }
                if pos < 0.46 { return .discount }
                return .equilibrium
            }
            if let eq = htf.equilibriumPrice, eq.isFinite, eq > 0 {
                let band = safeATR * 0.25
                if lastClose > eq + band { return .premium }
                if lastClose < eq - band { return .discount }
                return .equilibrium
            }
            return htf.dealingZone
        }()

        var opposingObstacleLabel: String? = nil
        if direction == .long {
            if htf.orderBlocks.contains(where: { ob in
                ob.direction == .short && ob.isUnmitigated &&
                ob.bottom.isFinite && ob.top.isFinite && ob.top > ob.bottom &&
                lastClose <= ob.top && (ob.bottom - lastClose) <= zoneProximity
            }) {
                opposingObstacleLabel = "HTF Bearish OB"
            } else if htf.fvgs.contains(where: { fvg in
                fvg.direction == .short && fvg.isUnmitigated &&
                fvg.bottom.isFinite && fvg.top.isFinite && fvg.top > fvg.bottom &&
                lastClose <= fvg.top && (fvg.bottom - lastClose) <= zoneProximity
            }) {
                opposingObstacleLabel = "HTF Bearish FVG"
            } else if let pool = htf.liquidityPools.first(where: { pool in
                pool.isIntact && pool.kind.isBuySide &&
                pool.price.isFinite && pool.bandLow.isFinite && pool.bandHigh.isFinite &&
                lastClose <= pool.bandHigh && (pool.bandLow - lastClose) <= liquidityProximity
            }) {
                opposingObstacleLabel = "HTF \(pool.kind.shortLabel) liquidity"
            } else if htf.intactSwingHighs.contains(where: { sw in
                sw.isHigh && sw.price.isFinite &&
                sw.price > lastClose && (sw.price - lastClose) <= liquidityProximity
            }) {
                opposingObstacleLabel = "HTF swing high"
            }
        } else {
            if htf.orderBlocks.contains(where: { ob in
                ob.direction == .long && ob.isUnmitigated &&
                ob.bottom.isFinite && ob.top.isFinite && ob.top > ob.bottom &&
                lastClose >= ob.bottom && (lastClose - ob.top) <= zoneProximity
            }) {
                opposingObstacleLabel = "HTF Bullish OB"
            } else if htf.fvgs.contains(where: { fvg in
                fvg.direction == .long && fvg.isUnmitigated &&
                fvg.bottom.isFinite && fvg.top.isFinite && fvg.top > fvg.bottom &&
                lastClose >= fvg.bottom && (lastClose - fvg.top) <= zoneProximity
            }) {
                opposingObstacleLabel = "HTF Bullish FVG"
            } else if let pool = htf.liquidityPools.first(where: { pool in
                pool.isIntact && !pool.kind.isBuySide &&
                pool.price.isFinite && pool.bandLow.isFinite && pool.bandHigh.isFinite &&
                lastClose >= pool.bandLow && (lastClose - pool.bandHigh) <= liquidityProximity
            }) {
                opposingObstacleLabel = "HTF \(pool.kind.shortLabel) liquidity"
            } else if htf.intactSwingLows.contains(where: { sw in
                !sw.isHigh && sw.price.isFinite &&
                sw.price < lastClose && (lastClose - sw.price) <= liquidityProximity
            }) {
                opposingObstacleLabel = "HTF swing low"
            }
        }

        let hasActiveEntryBreakout = aligned.contains { contrib in
            guard let sid = contrib.strategyID else { return false }
            return sid == .ictBos || sid == .ictMss || sid == .momentumAtrSqueeze || sid == .candleInsideBreakout
        }
        let hasActiveHTFBreakout = htf.contributions.contains { contrib in
            contrib.direction == direction && (contrib.strategyID == .ictBos || contrib.strategyID == .ictMss)
        }
        let hasBreakoutExemption = (regimeAssessment.regime == .trending)
            && regimeAssessment.efficiencyRatio.isFinite
            && regimeAssessment.efficiencyRatio >= 0.50
            && (htfBias == direction)
            && (hasActiveEntryBreakout || hasActiveHTFBreakout)

        let isDeepChasing: Bool
        var rangePenalty = 0.0
        var supportiveBonus = 0.0

        if let pos = rangePos {
            if direction == .long {
                if pos >= 0.72 {
                    isDeepChasing = true
                    let depthFrac = min(1.0, max(0.0, (pos - 0.72) / 0.28))
                    rangePenalty = 4.0 + depthFrac * 2.5
                } else {
                    isDeepChasing = false
                    if pos <= 0.42 && opposingObstacleLabel == nil {
                        supportiveBonus = 2.5
                    }
                }
            } else {
                if pos <= 0.28 {
                    isDeepChasing = true
                    let depthFrac = min(1.0, max(0.0, (0.28 - pos) / 0.28))
                    rangePenalty = 4.0 + depthFrac * 2.5
                } else {
                    isDeepChasing = false
                    if pos >= 0.58 && opposingObstacleLabel == nil {
                        supportiveBonus = 2.5
                    }
                }
            }
        } else {
            isDeepChasing = false
            if let zone = resolvedZone {
                if (direction == .long && zone == .premium) || (direction == .short && zone == .discount) {
                    rangePenalty = 2.5
                } else if ((direction == .long && zone == .discount) || (direction == .short && zone == .premium)) && opposingObstacleLabel == nil {
                    supportiveBonus = 2.0
                }
            }
        }

        let isBlockedByHTFZone = (opposingObstacleLabel != nil)
        let hasValidHTFContext = (rangePos != nil || resolvedZone != nil || htf.currentStructureBias != .neutral)
        let isNonExtremeHTFLocation: Bool = {
            guard hasValidHTFContext, !isBlockedByHTFZone else { return false }
            if rangePos != nil {
                return !isDeepChasing
            }
            return rangePenalty <= 0.0
        }()

        var totalAdj = 0.0
        var note: String? = nil

        if isDeepChasing || isBlockedByHTFZone || rangePenalty > 0 {
            if hasBreakoutExemption {
                totalAdj = 0.0
                let zoneTag = (direction == .long) ? "HTF Premium" : "HTF Discount"
                if let obstacle = opposingObstacleLabel {
                    note = "Breakout into \(obstacle) backed by high-efficiency trend (ER=\(String(format: "%.2f", regimeAssessment.efficiencyRatio)))"
                } else {
                    note = "\(zoneTag) breakout backed by high-efficiency trend (ER=\(String(format: "%.2f", regimeAssessment.efficiencyRatio)))"
                }
            } else {
                let obstaclePenalty: Double
                if isBlockedByHTFZone {
                    obstaclePenalty = (rangePenalty > 0) ? 2.5 : 4.0
                } else {
                    obstaclePenalty = 0.0
                }
                let totalPenalty = min(8.5, rangePenalty + obstaclePenalty)
                totalAdj = -totalPenalty

                let dirWord = (direction == .long) ? "Long" : "Short"
                if isDeepChasing, let pos = rangePos {
                    let pct = Int((pos * 100.0).rounded())
                    let region = (direction == .long) ? "deep HTF Premium" : "deep HTF Discount"
                    let obsSuffix = opposingObstacleLabel.map { " near \($0)" } ?? ""
                    note = "Chasing \(dirWord) in \(region) (\(pct)% of range\(obsSuffix)) (-\(String(format: "%.1f", totalPenalty)))"
                } else if let obstacle = opposingObstacleLabel {
                    let sideWord = (direction == .long) ? "below" : "above"
                    note = "\(dirWord) directly \(sideWord) \(obstacle) (-\(String(format: "%.1f", totalPenalty)))"
                } else {
                    let region = (direction == .long) ? "HTF Premium" : "HTF Discount"
                    note = "\(dirWord) in \(region) (-\(String(format: "%.1f", totalPenalty)))"
                }
            }
        } else if supportiveBonus > 0 {
            totalAdj = supportiveBonus
            let region = (direction == .long) ? "HTF Discount" : "HTF Premium"
            if let pos = rangePos {
                let pct = Int((pos * 100.0).rounded())
                note = "Favorable \(region) location (\(pct)% of range, +\(String(format: "%.1f", supportiveBonus)))"
            } else {
                note = "Favorable \(region) location (+\(String(format: "%.1f", supportiveBonus)))"
            }
        }

        return HTFLocationAssessment(
            scoreAdjustment: totalAdj.isFinite ? totalAdj : 0.0,
            note: note,
            isDeepChasing: isDeepChasing,
            isBlockedByHTFZone: isBlockedByHTFZone,
            hasBreakoutExemption: hasBreakoutExemption,
            isNonExtremeHTFLocation: isNonExtremeHTFLocation,
            rangePosition: rangePos,
            hasValidHTFContext: hasValidHTFContext
        )
    }

    /// Evaluates true cross-domain pillar independence so single-bar impulse derivatives
    /// (`ict_bos`, `ict_fvg`, `candle_displacement`, `momentum_rvol`, `momentum_atr_squeeze`)
    /// cannot alone satisfy multi-pillar independence without structural or contextual backing.
    private static func evaluatePillarIndependence(
        aligned: [StrategyContribution],
        direction: TradeDirection,
        htfBias: TradeDirection,
        htfLocation: HTFLocationAssessment,
        orderFlowAssessment: OrderFlowAssessment,
        marketClass: MarketClass,
        isLiveEvaluation: Bool,
        isOrderFlowEnabled: Bool
    ) -> PillarIndependenceAssessment {
        let rawCount = Set(aligned.map(\.pillar)).count
        guard !aligned.isEmpty else {
            return PillarIndependenceAssessment(
                rawDistinctPillarCount: 0,
                effectiveIndependentPillarCount: 0,
                isPureSingleBarImpulse: false,
                hasContextualBacking: false
            )
        }

        let isPureSingleBarImpulse = aligned.allSatisfy { contrib in
            guard let sid = contrib.strategyID else { return false }
            return singleBarImpulseStrategies.contains(sid)
        }

        guard isPureSingleBarImpulse else {
            return PillarIndependenceAssessment(
                rawDistinctPillarCount: rawCount,
                effectiveIndependentPillarCount: rawCount,
                isPureSingleBarImpulse: false,
                hasContextualBacking: true
            )
        }

        let hasAlignedNonExtremeHTF = (direction != .neutral)
            && (htfBias == direction)
            && htfLocation.hasValidHTFContext
            && htfLocation.isNonExtremeHTFLocation
        let hasAlignedLiveOrderFlow = isOrderFlowEnabled
            && marketClass == .crypto
            && isLiveEvaluation
            && orderFlowAssessment.alignment == .aligned
        let hasContextualBacking = hasAlignedNonExtremeHTF || hasAlignedLiveOrderFlow

        let effectiveCount = hasContextualBacking ? min(rawCount, 2) : min(rawCount, 1)
        return PillarIndependenceAssessment(
            rawDistinctPillarCount: rawCount,
            effectiveIndependentPillarCount: effectiveCount,
            isPureSingleBarImpulse: true,
            hasContextualBacking: hasContextualBacking
        )
    }

    private static func computeStrengthBreakdown(
        aligned: [StrategyContribution],
        opposing: [StrategyContribution],
        dominantDirection: TradeDirection,
        htfBias: TradeDirection,
        htfICT: ICTAnalysis?,
        lastClose: Double,
        atr14: Double,
        killzone: KillzoneSession,
        regimeAssessment: RegimeAssessment,
        positioning: PositioningAssessment?,
        macroAlignedDir: TradeDirection,
        macroImpulse: MacroClusterImpulse?,
        newsCatalyst: NewsCatalystAssessment?,
        preNewsShield: PreNewsShieldStatus?,
        freshTrap: BehavioralTrap?,
        isMarketClosed: Bool,
        profile: ActiveStrategyProfile,
        marketClass: MarketClass,
        timeframe: Timeframe,
        isLiveEvaluation: Bool,
        orderFlowAssessment: OrderFlowAssessment,
        orderFlowStatus: String,
        reliabilityWeights: [String: Double]
    ) -> SignalStrengthBreakdown {
        let regime = regimeAssessment.regime
        let alignedIDSet = Set(aligned.map { $0.id.lowercased() })
        let opposingIDSet = Set(opposing.map { $0.id.lowercased() })
        var strengthByID: [String: Double] = [:]
        for item in opposing {
            let key = item.id.lowercased()
            strengthByID[key] = max(strengthByID[key] ?? 0.5, item.strength)
        }
        for item in aligned {
            let key = item.id.lowercased()
            strengthByID[key] = item.strength
        }
        let moduleWeights = computeNormalizedModuleWeights(
            profile: profile,
            marketClass: marketClass,
            timeframe: timeframe,
            isLiveEvaluation: isLiveEvaluation,
            orderFlowAssessment: orderFlowAssessment,
            alignedIDs: alignedIDSet,
            opposingIDs: opposingIDSet,
            reliabilityWeights: reliabilityWeights,
            strengthByID: strengthByID
        )
        let activeEntries = moduleWeights.filter(\.isActive)
        let alignedActiveCount = activeEntries.filter { $0.rawScore > 0 }.count
        let totalApplicableActive = activeEntries.count

        guard dominantDirection != .neutral, !aligned.isEmpty else {
            return SignalStrengthBreakdown(
                technicalScore: 0,
                psychologyScore: 0,
                newsMacroScore: 0,
                regimeRiskAdjustment: 0,
                finalConfidencePercent: 25.0,
                strengthLabel: "Weak",
                notes: ["No directional multi-strategy consensus"],
                moduleContributions: moduleWeights,
                activeModuleCount: 0,
                totalApplicableModuleCount: totalApplicableActive,
                orderFlowScore: orderFlowAssessment.alignment != .unavailable ? orderFlowAssessment.compositeScore : nil,
                orderFlowStatus: orderFlowStatus
            )
        }

        var notes: [String] = []

        // Pillar 1: Technical Math (ICT/SMC + Candlesticks + Trend/Momentum + HTF + HTF Location + Killzone)
        // Filter strictly to technical pillars so Trap/Positioning/Macro are NOT double-counted across Pillar 1 and Pillars 2-3.
        // Modulate causally by continuous strength [0.5, 1.0] and market regime, capped per orthogonal pillar.
        let technicalPillars: Set<StrategyPillar> = [.structureICT, .priceAction, .momentum]
        let techAligned = aligned.filter { technicalPillars.contains($0.pillar) }
        let techOpposing = opposing.filter { technicalPillars.contains($0.pillar) }
        var pillarSums: [StrategyPillar: Double] = [:]
        for item in techAligned {
            let regMult = regimeStrategyMultiplier(
                strategyID: item.strategyID,
                regime: regime,
                efficiencyRatio: regimeAssessment.efficiencyRatio,
                htfBias: htfBias,
                dominantDirection: dominantDirection
            )
            pillarSums[item.pillar, default: 0.0] += item.weight * item.historicalWinRate * item.strength * regMult
        }
        let cappedICTSum = min(1.55, pillarSums[.structureICT] ?? 0.0)
        let cappedPriceActionSum = min(1.25, pillarSums[.priceAction] ?? 0.0)
        let cappedMomentumSum = min(1.35, pillarSums[.momentum] ?? 0.0)
        let weightedSum = cappedICTSum + cappedPriceActionSum + cappedMomentumSum
        let opposingPenalty = techOpposing.reduce(0.0) { $0 + ($1.weight * $1.strength * 4.5) }
        let distinctTechPillars = Set(techAligned.map(\.pillar)).count
        let isTechPureSingleBarImpulse = !techAligned.isEmpty && techAligned.allSatisfy { contrib in
            guard let sid = contrib.strategyID else { return false }
            return singleBarImpulseStrategies.contains(sid)
        }
        let effectiveTechPillars = isTechPureSingleBarImpulse ? min(distinctTechPillars, 1) : distinctTechPillars

        // Collapse mutually exclusive directional strategy pairs (`max(pair)`) in `techWeightDenom`
        // so full directional setups aren't penalized by impossible-to-co-fire opposite pairs.
        let techActiveEntries = activeEntries.filter { entry in
            guard let sid = StrategyID(rawValue: entry.id) else { return false }
            return technicalPillars.contains(sid.pillar)
        }
        let techEntryByID = Dictionary(uniqueKeysWithValues: techActiveEntries.map { ($0.id, $0) })
        let exclusivePairs: [(String, String)] = [
            (StrategyID.ictBos.rawValue, StrategyID.ictMss.rawValue),
            (StrategyID.ictPremiumEq.rawValue, StrategyID.ictDiscountEq.rawValue),
            (StrategyID.candleBullishEngulfing.rawValue, StrategyID.candleBearishEngulfing.rawValue),
            (StrategyID.candleHammerPinbar.rawValue, StrategyID.candleShootingStar.rawValue)
        ]
        var pairedIDs = Set<String>()
        var techWeightDenom = 0.0
        var alignedTechW = 0.0
        for (idA, idB) in exclusivePairs {
            pairedIDs.insert(idA)
            pairedIDs.insert(idB)
            let eA = techEntryByID[idA]
            let eB = techEntryByID[idB]
            let slotDenom = max(eA?.effectiveWeight ?? 0.0, eB?.effectiveWeight ?? 0.0)
            if slotDenom > 0 {
                techWeightDenom += slotDenom
                let wA = (eA != nil && eA!.rawScore > 0) ? (eA!.effectiveWeight * eA!.rawScore) : 0.0
                let wB = (eB != nil && eB!.rawScore > 0) ? (eB!.effectiveWeight * eB!.rawScore) : 0.0
                alignedTechW += min(slotDenom, max(wA, wB))
            }
        }
        for entry in techActiveEntries where !pairedIDs.contains(entry.id) {
            techWeightDenom += entry.effectiveWeight
            if entry.rawScore > 0 {
                alignedTechW += entry.effectiveWeight * entry.rawScore
            }
        }

        let normalizedAlignedShare: Double = techWeightDenom > 1e-9
            ? min(1.0, max(0.0, alignedTechW / techWeightDenom))
            : 0.0
        let rawTech = weightedSum * 11.5
        // When user narrows enabled profile (e.g. 1–4 strategies), re-normalized weight prevents dead-weight drag
        let normalizedTechFloor = min(22.0, normalizedAlignedShare * 24.0)
        var techScore = min(28.0, max(rawTech, (rawTech * 0.65) + (normalizedTechFloor * 0.55)))
        techScore += Double(max(0, effectiveTechPillars - 1)) * 4.0
        if isTechPureSingleBarImpulse && distinctTechPillars >= 2 {
            notes.append("Single-bar impulse signals collapsed to 1 technical pillar")
        }
        techScore -= opposingPenalty
        if htfBias == dominantDirection {
            techScore += 7.0
            notes.append("HTF trend aligned (+7)")
        } else if htfBias == dominantDirection.opposite {
            techScore -= 9.0
            notes.append("Counter-HTF structure (-9)")
        }

        let htfLocation = evaluateHTFDealingRangeLocation(
            direction: dominantDirection,
            htfICT: htfICT,
            lastClose: lastClose,
            atr14: atr14,
            htfBias: htfBias,
            regimeAssessment: regimeAssessment,
            aligned: aligned
        )
        if htfLocation.scoreAdjustment.isFinite && abs(htfLocation.scoreAdjustment) > 1e-9 {
            techScore += htfLocation.scoreAdjustment
        }
        if let htfLocationNote = htfLocation.note {
            notes.append(htfLocationNote)
        }

        if killzone.isPrimeLiquidity {
            techScore += 3.0
            notes.append("\(killzone.displayName) liquidity (+3)")
        }
        if totalApplicableActive > 0 {
            notes.append("Active breadth: \(alignedActiveCount)/\(totalApplicableActive) enabled")
        }

        // Dynamic normalized weight propagation to Pillars 2 & 3 (prevents flat-score starvation when technicals are narrowed/disabled)
        let p2ActiveWeight = activeEntries.reduce(0.0) { acc, entry in
            if entry.id == "crypto_order_flow" { return acc + entry.effectiveWeight }
            if let sid = StrategyID(rawValue: entry.id), sid.pillar == .trap || sid.pillar == .positioning {
                return acc + entry.effectiveWeight
            }
            return acc
        }
        let p3ActiveWeight = activeEntries.reduce(0.0) { acc, entry in
            if let sid = StrategyID(rawValue: entry.id), sid.pillar == .macro {
                return acc + entry.effectiveWeight
            }
            return acc
        }
        let p2DynamicScale = min(1.85, max(1.0, p2ActiveWeight / 0.30))
        let p3DynamicScale = min(1.85, max(1.0, p3ActiveWeight / 0.08))

        func reliabilityRatio(for sid: StrategyID) -> Double {
            reliabilityMultiplier(for: sid, reliabilityWeights: reliabilityWeights)
        }

        // Pillar 2: Psychology, Positioning & Live Crypto-Only Order Flow
        // Smoothly dampen stacked bonuses when aligned trap, OKX funding/OI extreme/squeeze, and
        // live crypto liquidation exhaustion / passive absorption co-fire on the same liquidity-flush wick.
        var psychScore = 0.0
        var correlatedFlushComponents: [(label: String, bonus: Double)] = []

        if let trap = freshTrap {
            let trapRel = StrategyID.forTrapKind(trap.triggerKind).map(reliabilityRatio(for:)) ?? 1.0
            let trapRegimeMult: Double = (regime == .meanReverting) ? 1.20 : 1.0
            if trap.direction.institutionalDirection == dominantDirection {
                let trapBonus = 5.0 * p2DynamicScale * trapRel * trapRegimeMult
                correlatedFlushComponents.append((label: "trap", bonus: trapBonus))
                notes.append("\(trap.direction.rawValue) aligned (+\(String(format: "%.1f", trapBonus)))")
            } else {
                psychScore -= 10.0
                notes.append("Opposing \(trap.direction.rawValue) (-10)")
            }
        }
        if let pos = positioning, pos.proDirection != .neutral {
            if pos.provenance == .okxFundingOI {
                let posScale = p2DynamicScale * reliabilityRatio(for: .positioningOkx)
                if pos.proDirection == dominantDirection {
                    var okxBonus = 5.0 * posScale
                    if pos.retailCrowdDirection == dominantDirection.opposite {
                        okxBonus += 3.0 * posScale
                    }
                    let finiteFundingRate = (pos.fundingRate?.isFinite == true) ? pos.fundingRate : nil
                    let finiteFundingPct = (pos.fundingPercentile?.isFinite == true) ? pos.fundingPercentile : nil
                    let isSqueezeOrFlush = (pos.priceOIDivergence == .shortSqueeze || pos.priceOIDivergence == .longLiquidation)
                    let isExtremePosFunding = (finiteFundingRate.map { $0 >= 0.0005 } ?? false)
                        || ((finiteFundingRate ?? 0.0) > 0.0 && (finiteFundingPct ?? 50.0) >= 90.0)
                    let isExtremeNegFunding = (finiteFundingRate.map { $0 <= -0.0003 } ?? false)
                        || ((finiteFundingRate ?? 0.0) < 0.0 && (finiteFundingPct ?? 50.0) <= 10.0)

                    if isSqueezeOrFlush || isExtremePosFunding || isExtremeNegFunding {
                        correlatedFlushComponents.append((label: "okx_flush", bonus: okxBonus))
                    } else {
                        psychScore += okxBonus
                    }
                    notes.append("OKX Funding/OI flow aligned")
                } else if pos.proDirection == dominantDirection.opposite {
                    psychScore -= 6.0
                    notes.append("OKX Funding/OI opposing (-6)")
                }
            } else {
                // Weekly CFTC COT informs macro backdrop without overpowering intraday structure
                let posScale = p2DynamicScale * reliabilityRatio(for: .positioningCot)
                if pos.proDirection == dominantDirection {
                    psychScore += 4.0 * posScale
                    if pos.retailCrowdDirection == dominantDirection.opposite {
                        psychScore += 2.0 * posScale
                    }
                    notes.append("Weekly COT macro aligned")
                } else if pos.proDirection == dominantDirection.opposite {
                    psychScore -= 4.0
                    notes.append("Counter-trend vs Weekly COT (-4)")
                }
            }
        }

        // Crypto-Only Live Order Flow & Absorption contribution (timeframe-aware base weight, bounded damper on conflict)
        var orderFlowScoreOut: Double? = nil
        if orderFlowAssessment.alignment != .unavailable && marketClass == .crypto && isLiveEvaluation && profile.isOrderFlowEnabled {
            orderFlowScoreOut = orderFlowAssessment.compositeScore
            let tfWeight = OrderFlowAnalyzer.timeframeBaseWeight(for: timeframe)
            switch orderFlowAssessment.alignment {
            case .aligned:
                let boost = min(9.0 * p2DynamicScale, max(2.0, abs(orderFlowAssessment.compositeScore) * 7.5) * tfWeight * p2DynamicScale)
                let hasAlignedLiquidationExhaustion = (orderFlowAssessment.liquidationExhaustionDirection == dominantDirection)
                let hasAlignedAbsorption = (dominantDirection == .long && orderFlowAssessment.absorptionState == .bullishAbsorption)
                    || (dominantDirection == .short && orderFlowAssessment.absorptionState == .bearishAbsorption)
                if hasAlignedLiquidationExhaustion || hasAlignedAbsorption {
                    correlatedFlushComponents.append((label: "order_flow_flush", bonus: boost))
                } else {
                    psychScore += boost
                }
                if orderFlowAssessment.absorptionState.isDetected {
                    notes.append("Crypto \(orderFlowAssessment.venue) passive absorption aligned (+\(String(format: "%.1f", boost)))")
                } else {
                    notes.append("Crypto \(orderFlowAssessment.venue) Order Flow aligned (+\(String(format: "%.1f", boost)))")
                }
            case .conflicting:
                let baseDamper = max(3.5, abs(orderFlowAssessment.compositeScore) * 8.5) * tfWeight
                let wallExtra = orderFlowAssessment.confirmedWallBlocksTP1 ? (3.5 * tfWeight) : 0.0
                let damper = min(13.0, baseDamper + wallExtra)
                psychScore -= damper
                let warn = orderFlowAssessment.warningNote ?? "Order Flow opposes setup"
                notes.append("⚠︎ \(warn) (-\(String(format: "%.1f", damper)))")
            case .neutral, .unavailable:
                break
            }
        }

        if correlatedFlushComponents.count == 1 {
            psychScore += correlatedFlushComponents[0].bonus
        } else if correlatedFlushComponents.count >= 2 {
            // Preserve the strongest flush component at 100%, smoothly dampen correlated secondary/tertiary
            // same-wick bonuses (0.55x, 0.30x) so Pillar 2 does not saturate the logistic curve.
            let sortedFlush = correlatedFlushComponents.sorted { lhs, rhs in
                if abs(lhs.bonus - rhs.bonus) > 1e-12 {
                    return lhs.bonus > rhs.bonus
                }
                return lhs.label < rhs.label
            }
            let decayFactors = [1.0, 0.55, 0.30]
            var rawFlushSum = 0.0
            var dampenedFlushSum = 0.0
            for (idx, comp) in sortedFlush.enumerated() {
                let mult = idx < decayFactors.count ? decayFactors[idx] : 0.25
                rawFlushSum += comp.bonus
                dampenedFlushSum += comp.bonus * mult
            }
            psychScore += dampenedFlushSum
            let reduction = rawFlushSum - dampenedFlushSum
            if reduction.isFinite && reduction > 1e-6 {
                notes.append("Same-wick flush correlation dampened (-\(String(format: "%.1f", reduction)) across \(sortedFlush.count) Pillar 2 signals)")
            }
        }

        let psychCap = 18.0 * p2DynamicScale
        psychScore = max(-18.0, min(psychCap, psychScore))

        // Pillar 3: News & Macro Calendar Impact (Macro dynamically scaled when technicals narrowed; Breaking News ±4 pts capped)
        var newsMacroScore = 0.0
        if let imp = macroImpulse {
            let macroScale = p3DynamicScale * reliabilityRatio(for: .macroSurpriseCatalyst)
            if imp.isWhipsawCautionActive {
                newsMacroScore -= 10.0
                notes.append("Post-news whipsaw caution (-10)")
            } else if macroAlignedDir == dominantDirection {
                let bonus = min(15.0, 8.0 * macroScale)
                newsMacroScore += bonus
                notes.append("Macro release aligned (+\(String(format: "%.1f", bonus)))")
            } else if macroAlignedDir == dominantDirection.opposite {
                newsMacroScore -= 8.0
                notes.append("Macro release opposing (-8)")
            }
        }
        if let catalyst = newsCatalyst {
            let cappedWeight = min(4.0, abs(catalyst.netScore) * 2.0)
            if catalyst.direction == dominantDirection {
                newsMacroScore += cappedWeight
                notes.append("\(catalyst.headlineBadge) (+\(String(format: "%.1f", cappedWeight)))")
            } else if catalyst.direction == dominantDirection.opposite {
                newsMacroScore -= cappedWeight
                notes.append("\(catalyst.headlineBadge) opposes (-\(String(format: "%.1f", cappedWeight)))")
            } else if catalyst.isHighVolatilityNeutral {
                newsMacroScore -= 2.0
                notes.append("Volatile headline watch (-2)")
            }
        }
        if let shield = preNewsShield, shield.isBlackoutActive {
            newsMacroScore -= 12.0
            notes.append("Pre-news blackout (-12)")
        }

        // Pillar 4: Regime & Market Session Risk Adjustment
        var regimeAdj = 0.0
        switch regime {
        case .trending:
            if htfBias == dominantDirection {
                regimeAdj += 4.0
            } else if htfBias == dominantDirection.opposite && regimeAssessment.efficiencyRatio.isFinite && regimeAssessment.efficiencyRatio >= 0.55 {
                regimeAdj -= 5.5
                notes.append("Counter-trend fade in strong trend (ER=\(String(format: "%.2f", regimeAssessment.efficiencyRatio))) (-5.5)")
            } else {
                regimeAdj -= 3.0
            }
        case .meanReverting:
            regimeAdj += (freshTrap != nil) ? 3.5 : -1.0
        case .highVol:
            regimeAdj -= 4.0
            notes.append("High-vol expansion (-4)")
        case .crisis:
            regimeAdj -= 18.0
            notes.append("Crisis regime (-18)")
        }
        if isMarketClosed {
            regimeAdj -= 12.0
            notes.append("Market closed penalty (-12, capped ≤72/100)")
        }

        // Smooth calibrated logistic probability mapping (prevents overconfident 85-95% saturation)
        let totalRaw = techScore + psychScore + newsMacroScore + regimeAdj
        let safeTotalRaw = totalRaw.isFinite ? totalRaw : 0.0
        let logistic = 1.0 / (1.0 + exp(-0.042 * (safeTotalRaw - 10.0)))
        var calibrated = 15.0 + 77.0 * logistic
        if isMarketClosed {
            calibrated = min(calibrated, 72.0)
        }
        calibrated = min(92.0, max(15.0, calibrated.isFinite ? calibrated : 25.0))

        let strengthLabel: String
        if calibrated >= 80.0 {
            strengthLabel = "Institutional A+"
        } else if calibrated >= 73.0 {
            strengthLabel = "Strong"
        } else if calibrated >= 65.0 {
            strengthLabel = "Moderate"
        } else {
            strengthLabel = "Weak"
        }

        return SignalStrengthBreakdown(
            technicalScore: techScore,
            psychologyScore: psychScore,
            newsMacroScore: newsMacroScore,
            regimeRiskAdjustment: regimeAdj,
            finalConfidencePercent: calibrated,
            strengthLabel: strengthLabel,
            notes: notes,
            moduleContributions: moduleWeights,
            activeModuleCount: alignedActiveCount,
            totalApplicableModuleCount: totalApplicableActive,
            orderFlowScore: orderFlowScoreOut,
            orderFlowStatus: orderFlowStatus
        )
    }

    /// Dynamically scores an actionable `BehavioralTrap` inside `SignalEngine` using multi-pillar confluence,
    /// per-pillar caps, disabled-macro gating, HTF alignment, session killzone, trap geometry/RVOL,
    /// regime adjustment, and timeframe-weighted Crypto Order Flow.
    public static func scoreTrap(
        trap: BehavioralTrap,
        asset: AssetDescriptor,
        htfBias: TradeDirection,
        ict: ICTAnalysis,
        candlestickContributions: [StrategyContribution],
        momentum: TrendMomentumSnapshot,
        regimeAssessment: RegimeAssessment,
        positioning: PositioningAssessment?,
        macroImpulse: MacroClusterImpulse?,
        killzone: KillzoneSession,
        isMarketClosed: Bool,
        orderFlowAssessment: OrderFlowAssessment? = nil,
        timeframe: Timeframe = .h1,
        enabledStrategies: Set<StrategyID>? = nil
    ) -> (score: Double, alignedPillarCount: Int) {
        let dir = trap.direction.institutionalDirection
        var alignedPillars: Set<StrategyPillar> = [.trap]
        var rawPoints = 0.0

        // Trap intrinsic quality
        switch trap.triggerKind {
        case .postNewsWhipsawTrap: rawPoints += 6.0
        case .liquiditySwingSweep: rawPoints += 5.0
        case .attentionFOMOSpike: rawPoints += 4.5
        case .oslerRoundNumberSweep: rawPoints += 2.0
        }
        if trap.state == .returned {
            rawPoints += 4.0
        }
        if trap.pierceATRMultiple.isFinite {
            rawPoints += min(4.0, max(0.0, trap.pierceATRMultiple * 3.0))
        }
        if let rvol = trap.rvolMultiple, rvol.isFinite, rvol >= 1.5 {
            rawPoints += min(4.0, (rvol - 1.0) * 1.5)
        }

        // Gather independent directional pillars confirming or opposing the trap's institutional direction
        // with per-pillar correlation caps so correlated sub-indicators from one pillar cannot saturate alone.
        var allContribs: [StrategyContribution] = []
        allContribs.append(contentsOf: ict.contributions)
        allContribs.append(contentsOf: candlestickContributions)
        allContribs.append(contentsOf: momentum.contributions)
        if let enabled = enabledStrategies {
            allContribs = allContribs.filter { c in
                guard let sid = c.strategyID else { return true }
                return enabled.contains(sid)
            }
        }

        let aligned = deduplicateById(allContribs.filter { $0.direction == dir })
        let opposing = deduplicateById(allContribs.filter { $0.direction == dir.opposite })

        var alignedByPillar: [StrategyPillar: Double] = [:]
        for c in aligned {
            alignedPillars.insert(c.pillar)
            alignedByPillar[c.pillar, default: 0.0] += 4.5 * c.strength
        }
        let cappedAlignedPts = min(16.0, alignedByPillar.values.reduce(0.0) { $0 + min(7.5, $1) })

        var opposingByPillar: [StrategyPillar: Double] = [:]
        for c in opposing {
            opposingByPillar[c.pillar, default: 0.0] += 3.5 * c.strength
        }
        let cappedOpposingPts = min(14.0, opposingByPillar.values.reduce(0.0) { $0 + min(6.5, $1) })

        rawPoints += cappedAlignedPts
        rawPoints -= cappedOpposingPts

        if htfBias == dir {
            rawPoints += 6.0
        } else if htfBias == dir.opposite {
            rawPoints -= 7.0
        }
        if killzone.isPrimeLiquidity {
            rawPoints += 3.0
        }
        if let pos = positioning, pos.proDirection != .neutral {
            let posAllowed: Bool = {
                guard let enabled = enabledStrategies else { return true }
                return enabled.contains(pos.provenance == .okxFundingOI ? .positioningOkx : .positioningCot)
            }()
            if posAllowed {
                if pos.proDirection == dir {
                    alignedPillars.insert(.positioning)
                    rawPoints += 5.0
                } else if pos.proDirection == dir.opposite {
                    rawPoints -= 5.0
                }
            }
        }
        let macroAllowed = enabledStrategies?.contains(.macroSurpriseCatalyst) ?? true
        if macroAllowed, let imp = macroImpulse, !imp.isWhipsawCautionActive {
            let macroDir = MacroPolarityTable.impactDirection(for: asset, impulse: imp)
            if macroDir == dir {
                alignedPillars.insert(.macro)
                rawPoints += 5.0
            } else if macroDir == dir.opposite {
                rawPoints -= 5.0
            }
        }
        if let of = orderFlowAssessment, of.alignment != .unavailable {
            let tfWeight = OrderFlowAnalyzer.timeframeBaseWeight(for: timeframe)
            switch of.alignment {
            case .aligned:
                rawPoints += min(7.0, 5.0 * tfWeight)
            case .conflicting:
                rawPoints -= of.isStrongConflict ? min(13.0, 10.0 * tfWeight) : min(6.0, 4.0 * tfWeight)
            case .neutral, .unavailable:
                break
            }
        }

        // Multi-pillar breadth bonus
        rawPoints += Double(max(0, alignedPillars.count - 1)) * 4.5

        // Regime & market-closed adjustments
        switch regimeAssessment.regime {
        case .trending:
            rawPoints += (htfBias == dir) ? 2.0 : -2.0
        case .meanReverting:
            rawPoints += 3.0
        case .highVol:
            rawPoints -= 3.0
        case .crisis:
            rawPoints -= 18.0
        }
        if isMarketClosed {
            rawPoints -= 10.0
        }

        let safeRaw = rawPoints.isFinite ? rawPoints : 0.0
        let logistic = 1.0 / (1.0 + exp(-0.055 * (safeRaw - 12.0)))
        var score = 25.0 + 65.0 * logistic
        if isMarketClosed {
            score = min(score, 70.0)
        }
        score = min(90.0, max(25.0, score.isFinite ? score : 45.0))
        return (score: score, alignedPillarCount: alignedPillars.count)
    }

    private static func deduplicateById(_ items: [StrategyContribution]) -> [StrategyContribution] {
        var seen = Set<String>()
        var out: [StrategyContribution] = []
        for item in items where !seen.contains(item.id) {
            seen.insert(item.id)
            out.append(item)
        }
        return out
    }
}
