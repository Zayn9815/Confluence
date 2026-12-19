import Foundation

public struct EngineAnalysisOutput: Codable, Sendable, Equatable {
    public let signal: TradeSignal?
    public let hygieneReport: HygieneReport
    public let regimeAssessment: RegimeAssessment
    public let activeTraps: [BehavioralTrap]
    public let preNewsShield: PreNewsShieldStatus?
    public let macroImpulse: MacroClusterImpulse?

    public init(
        signal: TradeSignal?,
        hygieneReport: HygieneReport,
        regimeAssessment: RegimeAssessment,
        activeTraps: [BehavioralTrap],
        preNewsShield: PreNewsShieldStatus?,
        macroImpulse: MacroClusterImpulse?
    ) {
        self.signal = signal
        self.hygieneReport = hygieneReport
        self.regimeAssessment = regimeAssessment
        self.activeTraps = activeTraps
        self.preNewsShield = preNewsShield
        self.macroImpulse = macroImpulse
    }
}

public enum SignalEngine {
    /// Complete end-to-end deterministic analysis for a single asset.
    /// Sanitizes raw candles (dropping forming bars, enforcing OTC nil volume, clock-skew & staleness guards),
    /// computes HTF bias, ICT/SMC, Candlestick, Trend/Momentum, Behavioral Trap Lifecycle, Positioning,
    /// Pre-News Shield, Macro Surprise Impulse, Calibrated Confidence %, and exact numeric levels.
    public static func analyze(
        asset: AssetDescriptor,
        rawEntryCandles: [Candle],
        rawHTFCandles: [Candle],
        timeframe: Timeframe,
        htfTimeframe: Timeframe = .h4,
        okxDerivatives: OKXDerivativesSnapshot? = nil,
        cftcCOTRecords: [CFTCCOTRecord] = [],
        calendarEvents: [EconomicEvent] = [],
        breakingNews: [BreakingNewsItem] = [],
        fearGreed: FearGreedSnapshot? = nil,
        config: EngineConfig = EngineConfig(),
        dataProvider: String,
        serverNowEpochSeconds: TimeInterval,
        clockSkewSeconds: TimeInterval = 0.0,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        isLiveEvaluation: Bool = true
    ) -> EngineAnalysisOutput {
        let entrySeries = CandleHygieneEngine.sanitize(
            rawCandles: rawEntryCandles,
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            providerName: dataProvider,
            serverNowEpochSeconds: serverNowEpochSeconds,
            clockSkewSeconds: clockSkewSeconds,
            asset: asset
        )

        let htfSeries = CandleHygieneEngine.sanitize(
            rawCandles: rawHTFCandles,
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: htfTimeframe,
            providerName: dataProvider,
            serverNowEpochSeconds: serverNowEpochSeconds,
            clockSkewSeconds: clockSkewSeconds,
            enforceMinimumBars: false,
            asset: asset
        )

        guard entrySeries.report.isUsable else {
            let fallbackRegime = MarketRegimeClassifier.classify(
                candles: entrySeries.candles,
                marketClass: asset.marketClass,
                timeframe: timeframe
            )
            return EngineAnalysisOutput(
                signal: nil,
                hygieneReport: entrySeries.report,
                regimeAssessment: fallbackRegime,
                activeTraps: [],
                preNewsShield: MacroSurpriseEngine.preNewsShield(
                    for: asset,
                    events: calendarEvents,
                    nowEpochSeconds: serverNowEpochSeconds,
                    blackoutMinutesBefore: config.preNewsBlackoutMinutesBefore
                ),
                macroImpulse: nil
            )
        }

        // Compute causal positioning assessment (OKX for Crypto, CFTC COT for FX/Gold/Indices/CME BTC)
        var positioning: PositioningAssessment? = nil
        if asset.marketClass == .crypto, let okx = okxDerivatives, config.enabledStrategies.contains(.positioningOkx) {
            positioning = PositioningAnalyzer.analyzeOKX(snapshot: okx, candles: entrySeries.candles, timeframe: timeframe, isLiveEvaluation: isLiveEvaluation)
        }
        let isOKXNeutral = positioning.map { $0.proDirection == .neutral && $0.retailCrowdDirection == .neutral } ?? true
        if isOKXNeutral, !cftcCOTRecords.isEmpty, config.enabledStrategies.contains(.positioningCot) {
            if let cot = PositioningAnalyzer.analyzeCFTCCOT(records: cftcCOTRecords, asOfEpochSeconds: serverNowEpochSeconds) {
                positioning = cot
            }
        }

        // Anti-repainting hard guard: historical evaluations MUST never consume live order flow
        let effectiveOrderFlow: OrderFlowSnapshot? = (isLiveEvaluation && asset.marketClass == .crypto && config.isOrderFlowEnabled)
            ? orderFlowSnapshot
            : nil

        // Single unified evaluation pass (zero duplicate ICT / Macro / Trap computation)
        let eval = evaluateSanitizedDetailed(
            asset: asset,
            entryCandles: entrySeries.candles,
            htfCandles: htfSeries.report.isUsable ? htfSeries.candles : [],
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            positioning: positioning,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            config: config,
            dataProvider: dataProvider,
            isMarketClosed: entrySeries.report.isMarketClosed,
            marketClosedReason: entrySeries.report.marketClosedReason,
            nowEpochSeconds: serverNowEpochSeconds,
            orderFlowSnapshot: effectiveOrderFlow,
            isLiveEvaluation: isLiveEvaluation
        )

        return EngineAnalysisOutput(
            signal: eval.signal,
            hygieneReport: entrySeries.report,
            regimeAssessment: eval.regime,
            activeTraps: eval.traps.filter { $0.isActionable && ($0.computedScore ?? 0.0) >= 50.0 },
            preNewsShield: eval.preShield,
            macroImpulse: eval.latestMacro
        )
    }

    /// Evaluates already-sanitized causal candle arrays (used by both live `analyze` and `WalkForwardReplayEngine`).
    public static func evaluateSanitized(
        asset: AssetDescriptor,
        entryCandles: [Candle],
        htfCandles: [Candle],
        timeframe: Timeframe,
        htfTimeframe: Timeframe,
        positioning: PositioningAssessment?,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem] = [],
        fearGreed: FearGreedSnapshot? = nil,
        config: EngineConfig,
        dataProvider: String,
        isMarketClosed: Bool,
        marketClosedReason: String? = nil,
        nowEpochSeconds: TimeInterval,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        isLiveEvaluation: Bool = true
    ) -> TradeSignal? {
        guard entryCandles.count >= CandleHygieneEngine.minimumRequiredBars else { return nil }
        let effectiveOrderFlow: OrderFlowSnapshot? = (isLiveEvaluation && asset.marketClass == .crypto && config.isOrderFlowEnabled)
            ? orderFlowSnapshot
            : nil
        return evaluateSanitizedDetailed(
            asset: asset,
            entryCandles: entryCandles,
            htfCandles: htfCandles,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            positioning: positioning,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            config: config,
            dataProvider: dataProvider,
            isMarketClosed: isMarketClosed,
            marketClosedReason: marketClosedReason,
            nowEpochSeconds: nowEpochSeconds,
            orderFlowSnapshot: effectiveOrderFlow,
            isLiveEvaluation: isLiveEvaluation
        ).signal
    }

    internal struct ReplayBarEvaluation: Sendable {
        let signal: TradeSignal?
        let activeTraps: [BehavioralTrap]
        let atr14: Double
    }

    internal static func evaluateSanitizedWithReplayContext(
        asset: AssetDescriptor,
        entryCandles: [Candle],
        htfCandles: [Candle],
        timeframe: Timeframe,
        htfTimeframe: Timeframe,
        positioning: PositioningAssessment?,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem] = [],
        fearGreed: FearGreedSnapshot? = nil,
        config: EngineConfig,
        dataProvider: String,
        isMarketClosed: Bool,
        marketClosedReason: String? = nil,
        nowEpochSeconds: TimeInterval,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        isLiveEvaluation: Bool = false
    ) -> ReplayBarEvaluation {
        guard entryCandles.count >= CandleHygieneEngine.minimumRequiredBars else {
            return ReplayBarEvaluation(signal: nil, activeTraps: [], atr14: 0.0)
        }
        let effectiveOrderFlow: OrderFlowSnapshot? = (isLiveEvaluation && asset.marketClass == .crypto && config.isOrderFlowEnabled)
            ? orderFlowSnapshot
            : nil
        let eval = evaluateSanitizedDetailed(
            asset: asset,
            entryCandles: entryCandles,
            htfCandles: htfCandles,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            positioning: positioning,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            config: config,
            dataProvider: dataProvider,
            isMarketClosed: isMarketClosed,
            marketClosedReason: marketClosedReason,
            nowEpochSeconds: nowEpochSeconds,
            orderFlowSnapshot: effectiveOrderFlow,
            isLiveEvaluation: isLiveEvaluation
        )
        return ReplayBarEvaluation(
            signal: eval.signal,
            activeTraps: eval.traps.filter { $0.isActionable && ($0.computedScore ?? 0.0) >= 50.0 },
            atr14: eval.atr14
        )
    }

    private struct DetailedSanitizedEvaluation: Sendable {
        let signal: TradeSignal?
        let regime: RegimeAssessment
        let traps: [BehavioralTrap]
        let preShield: PreNewsShieldStatus?
        let latestMacro: MacroClusterImpulse?
        let atr14: Double
    }

    private static func evaluateSanitizedDetailed(
        asset: AssetDescriptor,
        entryCandles: [Candle],
        htfCandles: [Candle],
        timeframe: Timeframe,
        htfTimeframe: Timeframe,
        positioning: PositioningAssessment?,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem],
        fearGreed: FearGreedSnapshot?,
        config: EngineConfig,
        dataProvider: String,
        isMarketClosed: Bool,
        marketClosedReason: String? = nil,
        nowEpochSeconds: TimeInterval,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        isLiveEvaluation: Bool = true
    ) -> DetailedSanitizedEvaluation {
        let regime = MarketRegimeClassifier.classify(candles: entryCandles, marketClass: asset.marketClass, timeframe: timeframe)
        let enabled = config.enabledStrategies
        let ict = CausalICTDetector.analyze(
            candles: entryCandles,
            weights: config.historicalReliabilityWeights,
            enabled: enabled,
            symbol: asset.symbol,
            marketClass: asset.marketClass
        )
        let candlestick = CandlestickPatternDetector.detect(candles: entryCandles, weights: config.historicalReliabilityWeights, enabled: enabled)
        let momentum = TrendMomentumDetector.analyze(
            candles: entryCandles,
            weights: config.historicalReliabilityWeights,
            enabled: enabled,
            marketClass: asset.marketClass,
            isCashEquityETF: asset.isCashEquityETF,
            timeframe: timeframe
        )

        let lastBarCloseTime = entryCandles.last?.closeTimeEpochSeconds ?? nowEpochSeconds
        let causalCutoff = min(lastBarCloseTime, nowEpochSeconds)
        let causalHTFCandles = htfCandles.filter { bar in
            bar.isClosed &&
            bar.closeTimeEpochSeconds.isFinite &&
            bar.closeTimeEpochSeconds <= causalCutoff
        }

        let htfICT: ICTAnalysis?
        let htfBias: TradeDirection
        if causalHTFCandles.count >= 25 {
            let hICT = CausalICTDetector.analyze(
                candles: causalHTFCandles,
                weights: config.historicalReliabilityWeights,
                enabled: enabled,
                symbol: asset.symbol,
                marketClass: asset.marketClass
            )
            let hMom = TrendMomentumDetector.analyze(
                candles: causalHTFCandles,
                weights: config.historicalReliabilityWeights,
                enabled: enabled,
                marketClass: asset.marketClass,
                isCashEquityETF: asset.isCashEquityETF,
                timeframe: htfTimeframe
            )
            htfICT = hICT
            htfBias = hICT.currentStructureBias != .neutral ? hICT.currentStructureBias : hMom.htfTrendDirection
        } else {
            htfICT = nil
            htfBias = momentum.htfTrendDirection
        }

        let preShield = MacroSurpriseEngine.preNewsShield(
            for: asset,
            events: calendarEvents,
            nowEpochSeconds: nowEpochSeconds,
            blackoutMinutesBefore: config.preNewsBlackoutMinutesBefore
        )

        let postWhipsaw = MacroSurpriseEngine.postNewsWhipsaw(
            for: asset,
            events: calendarEvents,
            nowEpochSeconds: nowEpochSeconds,
            whipsawMinutesAfter: config.postNewsWhipsawMinutesAfter
        )

        let exposedCurrencies = asset.exposedMacroCurrencies
        let recentEvents = calendarEvents.filter { ev in
            exposedCurrencies.contains(ev.currency.uppercased()) &&
            ev.isPublished &&
            nowEpochSeconds - ev.scheduledEpochSeconds >= 0 &&
            nowEpochSeconds - ev.scheduledEpochSeconds <= 4 * 3_600
        }
        let macroClusters = MacroSurpriseEngine.buildClusters(
            events: recentEvents,
            nowEpochSeconds: nowEpochSeconds,
            whipsawWindowMinutes: config.postNewsWhipsawMinutesAfter
        )
        let latestMacro = macroClusters.last

        // Group 3 #1: Decouple causal trap macro history (120h / 26-bar window) from the 2h/4h catalyst TTL,
        // strictly requiring `scheduledEpochSeconds < lastBarCloseTime` (and `<= nowEpochSeconds`)
        // and filtering by `asset.exposedMacroCurrencies` so Friday post-news whipsaw traps survive weekends
        // and 3-day holiday weekends with 100% prefix invariance.
        let trapMacroCutoff = causalCutoff
        let oldestWindowCandleOpen = entryCandles.isEmpty
            ? trapMacroCutoff
            : entryCandles[max(0, entryCandles.count - 26)].openTimeEpochSeconds
        let trapMacroLowerBound = min(
            trapMacroCutoff - TrapLifecycleEngine.defaultTrapMacroHistoryWindowSeconds,
            oldestWindowCandleOpen - 900.0
        )
        let trapMacroEvents = calendarEvents
            .filter { ev in
                exposedCurrencies.contains(ev.currency.uppercased()) &&
                ev.isPublished &&
                ev.scheduledEpochSeconds.isFinite &&
                ev.scheduledEpochSeconds < trapMacroCutoff &&
                ev.scheduledEpochSeconds >= trapMacroLowerBound
            }
            .sorted { $0.scheduledEpochSeconds < $1.scheduledEpochSeconds }
        var trapMacroClusters: [MacroClusterImpulse] = []
        if !trapMacroEvents.isEmpty {
            var eventGroups: [[EconomicEvent]] = []
            for ev in trapMacroEvents {
                if let idx = eventGroups.firstIndex(where: { grp in
                    guard let first = grp.first else { return false }
                    return first.currency.uppercased() == ev.currency.uppercased() &&
                        abs(first.scheduledEpochSeconds - ev.scheduledEpochSeconds) <= 120.0
                }) {
                    eventGroups[idx].append(ev)
                } else {
                    eventGroups.append([ev])
                }
            }
            for grp in eventGroups {
                guard let maxTs = grp.map(\.scheduledEpochSeconds).max() else { continue }
                let built = MacroSurpriseEngine.buildClusters(
                    events: grp,
                    nowEpochSeconds: maxTs + 1.0,
                    whipsawWindowMinutes: config.postNewsWhipsawMinutesAfter
                )
                trapMacroClusters.append(contentsOf: built)
            }
            trapMacroClusters.sort { $0.clusterEpochSeconds < $1.clusterEpochSeconds }
        }

        let newsCatalyst = HeadlineSentimentClassifier.analyzeNewsCatalyst(
            for: asset,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            nowEpochSeconds: nowEpochSeconds
        )

        let rawTraps = TrapLifecycleEngine.evaluate(
            symbol: asset.symbol,
            roundNumberStep: asset.roundNumberStep,
            candles: entryCandles,
            ict: ict,
            recentNewsImpulses: trapMacroClusters,
            enabled: enabled,
            exposedMacroCurrencies: asset.exposedMacroCurrencies
        )

        // Group 1 #2: Evaluate killzone at `lastBar.closeTimeEpochSeconds - 1.0` so session-closing bars never read `.offSession`
        let killzone = entryCandles.last.map {
            SessionCalendar.killzone(for: asset, candle: $0)
        } ?? .offSession
        let traps: [BehavioralTrap] = rawTraps.map { trap in
            guard trap.isActionable else { return trap }
            let trapOF: OrderFlowAssessment? = (isLiveEvaluation && asset.marketClass == .crypto && config.isOrderFlowEnabled)
                ? OrderFlowAnalyzer.evaluate(
                    snapshot: orderFlowSnapshot,
                    marketClass: asset.marketClass,
                    isOrderFlowEnabled: config.isOrderFlowEnabled,
                    isLiveEvaluation: isLiveEvaluation,
                    candidateDirection: trap.direction.institutionalDirection,
                    nowEpochSeconds: nowEpochSeconds,
                    symbol: asset.symbol
                )
                : nil
            let scored = ConfluenceScorer.scoreTrap(
                trap: trap,
                asset: asset,
                htfBias: htfBias,
                ict: ict,
                candlestickContributions: candlestick,
                momentum: momentum,
                regimeAssessment: regime,
                positioning: positioning,
                macroImpulse: enabled.contains(.macroSurpriseCatalyst) ? latestMacro : nil,
                killzone: killzone,
                isMarketClosed: isMarketClosed,
                orderFlowAssessment: trapOF,
                timeframe: timeframe,
                enabledStrategies: enabled
            )
            return trap.withScore(scored.score, alignedPillarCount: scored.alignedPillarCount)
        }

        // Exclude sub-50% actionable ghost noise traps before scoring so they match activeTraps 1:1
        let qualifiedTraps = traps.filter { !$0.isActionable || ($0.computedScore ?? 0.0) >= 50.0 }

        let signal = ConfluenceScorer.score(
            asset: asset,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            candles: entryCandles,
            htfBias: htfBias,
            ict: ict,
            htfICT: htfICT,
            candlestickContributions: candlestick,
            momentum: momentum,
            regimeAssessment: regime,
            traps: qualifiedTraps,
            positioning: positioning,
            preNewsShield: preShield,
            macroImpulse: latestMacro,
            config: config,
            dataProvider: dataProvider,
            isMarketClosed: isMarketClosed,
            nowEpochSeconds: nowEpochSeconds,
            newsCatalyst: newsCatalyst,
            marketClosedReason: marketClosedReason,
            orderFlowSnapshot: orderFlowSnapshot,
            isLiveEvaluation: isLiveEvaluation,
            postNewsWhipsaw: postWhipsaw
        )

        return DetailedSanitizedEvaluation(
            signal: signal,
            regime: regime,
            traps: traps,
            preShield: preShield,
            latestMacro: latestMacro,
            atr14: momentum.atr14
        )
    }

    private struct CompactStrategyProfilePayload: Encodable, Sendable {
        let profile_key: String
        let enabled_modules: [String]
        let disabled_count: Int
        let breadth: String?
        let order_flow_enabled: Bool
        let judge_rule: String
    }

    private struct CompactOrderFlowPayload: Encodable, Sendable {
        let venue: String
        let live_ws: Bool
        let obi_weighted: Double
        let cvd_ratio: Double
        let divergence: String?
        let absorption: String?
        let alignment: String
        let bid_wall_confirmed: Bool
        let ask_wall_confirmed: Bool
    }

    private struct CompactReflexSnapshot: Encodable, Sendable {
        let symbol: String
        let market: String
        let tf: String
        let htf_bias: String
        let category: String
        let dir: String
        let conf_pct: Int
        let regime: String
        let risk_state: String
        let killzone: String
        let aligned: [String]
        let pro_dir: String
        let retail_dir: String
        let psych_badges: [String]
        let rr: Double?
        let sl_pct: Double?
        let pre_news: String?
        let post_news: String?
        let strategy_profile: CompactStrategyProfilePayload
        let order_flow: CompactOrderFlowPayload?
    }

    /// Builds a compact causal JSON snapshot for optional AI second-opinion judges.
    /// Includes the active strategy profile (explicitly instructing AI never to penalize user-disabled
    /// strategies or absent Order Flow on Forex/TradFi) and compact Crypto-Only Order Flow metrics when fresh.
    public static func buildCompactReflexPrompt(
        for signal: TradeSignal,
        activeProfile: ActiveStrategyProfile? = nil
    ) -> String {
        let safeConf = signal.confidencePercent.isFinite ? Int(min(100.0, max(0.0, signal.confidencePercent)).rounded()) : 0
        let rrRounded: Double? = signal.levels.flatMap { lv in
            let rr = lv.effectiveRiskRewardRatio
            guard rr.isFinite else { return nil }
            return (rr * 100.0).rounded() / 100.0
        }
        let slRounded: Double? = signal.levels.flatMap { lv in
            guard lv.riskPercent.isFinite else { return nil }
            return (lv.riskPercent * 100.0).rounded() / 100.0
        }

        let enabledList: [String]
        let disabledCount: Int
        let orderFlowOn: Bool
        if let profile = activeProfile {
            enabledList = profile.applicableStrategies(for: signal.marketClass).map(\.rawValue).sorted()
            disabledCount = profile.disabledStrategies.count
            orderFlowOn = profile.isOrderFlowApplicable(for: signal.marketClass)
        } else if let entries = signal.strengthBreakdown?.moduleContributions, !entries.isEmpty {
            enabledList = entries.filter(\.isActive).map(\.id).sorted()
            disabledCount = entries.filter { !$0.isActive }.count
            orderFlowOn = (signal.marketClass == .crypto && signal.orderFlowSummary != nil)
        } else {
            let parsedFromKey = signal.activeStrategyProfileKey
                .split(separator: "+")
                .compactMap { StrategyID(rawValue: String($0)) }
            if !parsedFromKey.isEmpty {
                let enabledSet = Set(parsedFromKey)
                enabledList = enabledSet.filter { $0.isApplicable(to: signal.marketClass) }.map(\.rawValue).sorted()
                disabledCount = max(0, StrategyID.allCases.count - enabledSet.count)
            } else {
                let allApplicable = StrategyID.allCases.filter { $0.isApplicable(to: signal.marketClass) }
                enabledList = allApplicable.map(\.rawValue).sorted()
                disabledCount = 0
            }
            orderFlowOn = (signal.marketClass == .crypto && signal.orderFlowSummary != nil)
        }

        let profilePayload = CompactStrategyProfilePayload(
            profile_key: ActiveStrategyProfile.normalizedKey(activeProfile?.profileKey ?? signal.activeStrategyProfileKey),
            enabled_modules: enabledList,
            disabled_count: disabledCount,
            breadth: signal.strengthBreakdown?.confluenceBreadthLabel,
            order_flow_enabled: orderFlowOn,
            judge_rule: "Never penalize user-disabled strategies or absent Order Flow on non-crypto markets."
        )

        let orderFlowPayload: CompactOrderFlowPayload?
        if signal.marketClass == .crypto, let of = signal.orderFlowSummary {
            let safeOBI = of.obiWeighted.isFinite ? (of.obiWeighted * 100.0).rounded() / 100.0 : 0.0
            let safeCVD = of.cvdRatio.isFinite ? (of.cvdRatio * 100.0).rounded() / 100.0 : 0.0
            orderFlowPayload = CompactOrderFlowPayload(
                venue: of.venue,
                live_ws: of.isLiveStream,
                obi_weighted: safeOBI,
                cvd_ratio: safeCVD,
                divergence: of.divergenceTag,
                absorption: of.absorptionTag,
                alignment: of.alignment,
                bid_wall_confirmed: of.bidWallConfirmed,
                ask_wall_confirmed: of.askWallConfirmed
            )
        } else {
            orderFlowPayload = nil
        }

        let snapshot = CompactReflexSnapshot(
            symbol: signal.symbol,
            market: signal.marketClass.rawValue,
            tf: signal.timeframe.rawValue,
            htf_bias: signal.htfBias.rawValue,
            category: signal.category.rawValue,
            dir: signal.direction.rawValue,
            conf_pct: safeConf,
            regime: signal.regime.rawValue,
            risk_state: signal.riskState.rawValue,
            killzone: signal.killzone.rawValue,
            aligned: signal.alignedStrategies.map(\.name),
            pro_dir: signal.psychologyReport.proDirection.rawValue,
            retail_dir: signal.psychologyReport.retailCrowdDirection.rawValue,
            psych_badges: signal.psychologyReport.behavioralBadges,
            rr: rrRounded,
            sl_pct: slRounded,
            pre_news: signal.preNewsBadge,
            post_news: signal.postNewsCatalystBadge,
            strategy_profile: profilePayload,
            order_flow: orderFlowPayload
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(snapshot),
           let json = String(data: data, encoding: .utf8) {
            return json
        }
        return "{\"symbol\":\"\(signal.symbol)\",\"dir\":\"\(signal.direction.rawValue)\"}"
    }
}
