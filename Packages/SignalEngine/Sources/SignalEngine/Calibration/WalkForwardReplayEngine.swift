import Foundation

public struct ReplayEquityPoint: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: Int { barIndex }
    public let barIndex: Int
    public let epochSeconds: TimeInterval
    public let strategyEquity: Double
    public let buyAndHoldEquity: Double

    public init(
        barIndex: Int,
        epochSeconds: TimeInterval,
        strategyEquity: Double,
        buyAndHoldEquity: Double
    ) {
        self.barIndex = barIndex
        self.epochSeconds = epochSeconds
        self.strategyEquity = strategyEquity.isFinite ? max(0.0, strategyEquity) : 0.0
        self.buyAndHoldEquity = buyAndHoldEquity.isFinite ? max(0.0, buyAndHoldEquity) : 100.0
    }
}

public struct ReplayTradeSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let direction: TradeDirection
    public let entryEpochSeconds: TimeInterval
    public let exitEpochSeconds: TimeInterval?
    public let entryPrice: Double
    public let stopLoss: Double
    public let tp1: Double
    public let tp2: Double
    public let status: SignalOutcomeStatus
    public let netRMultiple: Double
    public let confidencePercent: Double

    public init(
        id: String,
        direction: TradeDirection,
        entryEpochSeconds: TimeInterval,
        exitEpochSeconds: TimeInterval?,
        entryPrice: Double,
        stopLoss: Double,
        tp1: Double,
        tp2: Double,
        status: SignalOutcomeStatus,
        netRMultiple: Double,
        confidencePercent: Double
    ) {
        self.id = id
        self.direction = direction
        self.entryEpochSeconds = entryEpochSeconds
        self.exitEpochSeconds = exitEpochSeconds
        self.entryPrice = entryPrice
        self.stopLoss = stopLoss
        self.tp1 = tp1
        self.tp2 = tp2
        self.status = status
        self.netRMultiple = netRMultiple.isFinite ? netRMultiple : 0.0
        self.confidencePercent = confidencePercent.isFinite ? confidencePercent : 0.0
    }
}

public struct WalkForwardReplayReport: Codable, Sendable, Equatable {
    public let symbol: String
    public let timeframe: Timeframe
    public let barsEvaluated: Int
    public let strongSignalsEmitted: Int
    public let trapsDetected: Int
    public let strategyNetReturnPercent: Double
    public let buyAndHoldReturnPercent: Double
    public let maxDrawdownPercent: Double
    public let calibration: CalibrationSummary
    public let roundTripCostBps: Double
    public let equityCurve: [ReplayEquityPoint]
    public let trades: [ReplayTradeSummary]
    public let profitFactor: Double?
    public let sharpeRatio: Double?
    public let sortinoRatio: Double?
    public let fillRatePercent: Double?
    /// Student t-statistic `meanR / (stdR / sqrt(n))` on resolved filled trades when `n >= 2` and `stdR > 1e-9`.
    public let expectancyTStat: Double?
    /// Fraction of evaluated bars with >= 1 active `.open` or `.trackingTP2` position, clamped to `[0.0, 1.0]`.
    public let exposureFraction: Double?
    /// Deterministic plain-English sample-confidence badge based on resolved trade count and `expectancyTStat`.
    public let sampleConfidenceLabel: String?

    public init(
        symbol: String,
        timeframe: Timeframe,
        barsEvaluated: Int,
        strongSignalsEmitted: Int,
        trapsDetected: Int,
        strategyNetReturnPercent: Double,
        buyAndHoldReturnPercent: Double,
        maxDrawdownPercent: Double,
        calibration: CalibrationSummary,
        roundTripCostBps: Double,
        equityCurve: [ReplayEquityPoint] = [],
        trades: [ReplayTradeSummary] = [],
        profitFactor: Double? = nil,
        sharpeRatio: Double? = nil,
        sortinoRatio: Double? = nil,
        fillRatePercent: Double? = nil,
        expectancyTStat: Double? = nil,
        exposureFraction: Double? = nil,
        sampleConfidenceLabel: String? = nil
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.barsEvaluated = max(0, barsEvaluated)
        self.strongSignalsEmitted = max(0, strongSignalsEmitted)
        self.trapsDetected = max(0, trapsDetected)
        self.strategyNetReturnPercent = strategyNetReturnPercent.isFinite ? strategyNetReturnPercent : 0.0
        self.buyAndHoldReturnPercent = buyAndHoldReturnPercent.isFinite ? buyAndHoldReturnPercent : 0.0
        self.maxDrawdownPercent = maxDrawdownPercent.isFinite ? min(100.0, max(0.0, maxDrawdownPercent)) : 0.0
        self.calibration = calibration
        self.roundTripCostBps = roundTripCostBps.isFinite ? max(0.0, roundTripCostBps) : 0.0
        self.equityCurve = equityCurve
        self.trades = trades
        self.profitFactor = profitFactor.flatMap { ($0.isFinite && $0 >= 0.0) ? $0 : nil }
        self.sharpeRatio = sharpeRatio.flatMap { $0.isFinite ? $0 : nil }
        self.sortinoRatio = sortinoRatio.flatMap { $0.isFinite ? $0 : nil }
        self.fillRatePercent = fillRatePercent.flatMap { $0.isFinite ? min(100.0, max(0.0, $0)) : nil }
        self.expectancyTStat = expectancyTStat.flatMap { $0.isFinite ? $0 : nil }
        self.exposureFraction = exposureFraction.flatMap { $0.isFinite ? min(1.0, max(0.0, $0)) : nil }
        self.sampleConfidenceLabel = sampleConfidenceLabel
    }

    enum CodingKeys: String, CodingKey {
        case symbol, timeframe, barsEvaluated, strongSignalsEmitted, trapsDetected
        case strategyNetReturnPercent, buyAndHoldReturnPercent, maxDrawdownPercent
        case calibration, roundTripCostBps
        case equityCurve, trades, profitFactor, sharpeRatio, sortinoRatio, fillRatePercent
        case expectancyTStat, exposureFraction, sampleConfidenceLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            symbol: try c.decode(String.self, forKey: .symbol),
            timeframe: try c.decode(Timeframe.self, forKey: .timeframe),
            barsEvaluated: try c.decode(Int.self, forKey: .barsEvaluated),
            strongSignalsEmitted: try c.decode(Int.self, forKey: .strongSignalsEmitted),
            trapsDetected: try c.decode(Int.self, forKey: .trapsDetected),
            strategyNetReturnPercent: try c.decode(Double.self, forKey: .strategyNetReturnPercent),
            buyAndHoldReturnPercent: try c.decode(Double.self, forKey: .buyAndHoldReturnPercent),
            maxDrawdownPercent: try c.decode(Double.self, forKey: .maxDrawdownPercent),
            calibration: try c.decode(CalibrationSummary.self, forKey: .calibration),
            roundTripCostBps: try c.decode(Double.self, forKey: .roundTripCostBps),
            equityCurve: (try? c.decodeIfPresent([ReplayEquityPoint].self, forKey: .equityCurve)) ?? [],
            trades: (try? c.decodeIfPresent([ReplayTradeSummary].self, forKey: .trades)) ?? [],
            profitFactor: try c.decodeIfPresent(Double.self, forKey: .profitFactor),
            sharpeRatio: try c.decodeIfPresent(Double.self, forKey: .sharpeRatio),
            sortinoRatio: try c.decodeIfPresent(Double.self, forKey: .sortinoRatio),
            fillRatePercent: try c.decodeIfPresent(Double.self, forKey: .fillRatePercent),
            expectancyTStat: try c.decodeIfPresent(Double.self, forKey: .expectancyTStat),
            exposureFraction: try c.decodeIfPresent(Double.self, forKey: .exposureFraction),
            sampleConfidenceLabel: try c.decodeIfPresent(String.self, forKey: .sampleConfidenceLabel)
        )
    }
}

public enum WalkForwardReplayEngine {
    private enum PositionPhase: Sendable {
        case pending
        case open
        case trackingTP2
    }

    private struct ActivePosition: Sendable {
        let signal: TradeSignal
        let levels: TradeLevels
        let orderedLow: Double
        let orderedHigh: Double
        let hasDistinctTP2: Bool
        let plannedRiskPct: Double
        let fillWindowBars: Int
        let maxLookforwardBars: Int
        let canonicalKey: String
        let trapKey: String?
        var phase: PositionPhase
        var barsWithoutFill: Int
        var barsHeld: Int
        var runnerBarsElapsed: Int
        var fillAnchorPrice: Double
        var fillSlippageR: Double?
        var filledAt: TimeInterval?
        var tp1HitAt: TimeInterval?
        var realizedLeg1R: Double
        var entryEquity: Double
    }

    private struct TrackedReplayTrap: Sendable {
        let key: String
        let trap: BehavioralTrap
        let atrReference: Double
        let startBarIndex: Int
    }

    /// Realistic annual closed-bar count for `(marketClass, timeframe)` used to annualize
    /// bar-level return Sharpe and Sortino ratios via `sqrt(barsPerYear)`.
    /// - Crypto (`.crypto`, 24/7): `365` calendar days/year.
    /// - Cash equities (`.stocks` or `isCashEquityETF`): `252` trading days × `6.5` RTH hours/day.
    /// - FX, Metals, and 24/5 Index CFDs: `252` active trading days × `24` hours/day.
    public static func barsPerYear(
        for timeframe: Timeframe,
        marketClass: MarketClass,
        isCashEquityETF: Bool = false
    ) -> Double {
        if marketClass.is24x7 {
            switch timeframe {
            case .m15: return 35_040.0  // 365 * 96
            case .m30: return 17_520.0  // 365 * 48
            case .h1:  return 8_760.0   // 365 * 24
            case .h4:  return 2_190.0   // 365 * 6
            case .d1:  return 365.0
            }
        }
        if marketClass == .stocks || isCashEquityETF {
            switch timeframe {
            case .m15: return 6_552.0   // 252 * 26
            case .m30: return 3_276.0   // 252 * 13
            case .h1:  return 1_638.0   // 252 * 6.5
            case .h4:  return 504.0     // 252 * 2
            case .d1:  return 252.0
            }
        }
        switch timeframe {
        case .m15: return 24_192.0      // 252 * 96
        case .m30: return 12_096.0      // 252 * 48
        case .h1:  return 6_048.0       // 252 * 24
        case .h4:  return 1_512.0       // 252 * 6
        case .d1:  return 252.0
        }
    }

    /// Deterministic plain-English sample-confidence badge derived from resolved filled trade count `n`
    /// and Student t-statistic `expectancyTStat = meanR / (stdR / sqrt(n))`.
    /// - `n == 0` -> `nil`
    /// - `1..<15` -> `"Low sample (n=\(n))"`
    /// - `15..<30` -> `"Moderate sample (n=\(n))"`
    /// - `n >= 30 && t >= 2.0` -> `"Statistically meaningful (t=\(fmt), n=\(n))"`
    /// - Otherwise -> `"Inconclusive edge (n=\(n))"`
    public static func sampleConfidenceLabel(
        sampleCount n: Int,
        expectancyTStat: Double?
    ) -> String? {
        guard n > 0 else { return nil }
        if n < 15 {
            return "Low sample (n=\(n))"
        }
        if n < 30 {
            return "Moderate sample (n=\(n))"
        }
        if let t = expectancyTStat, t.isFinite, t >= 2.0 {
            return "Statistically meaningful (t=\(String(format: "%.2f", t)), n=\(n))"
        }
        return "Inconclusive edge (n=\(n))"
    }

    /// Strictly causal bar-by-bar event-driven walk-forward simulator.
    /// - Pre-sanitizes entry & HTF candles via `CandleHygieneEngine.sanitize(...)` (stripping synthetic OTC volume and malformed/duplicate bars).
    /// - Enforces non-overlapping position concurrency (`maxConcurrentPositionsPerSymbol = 1` default) with explicit `pending -> open -> trackingTP2 -> closed` lifecycle.
    /// - Queries `SessionCalendar.sessionStatus(asset:at:)` at every bar close instead of hardcoding `isMarketClosed = false`.
    /// - Realizes equity & drawdown strictly on exit bars (and leg-1 TP1 locked-floor bars when TP2 is split), anchored additively to fill-time `entryEquity` with a hard `equity = max(0.0, equity)` bankruptcy floor.
    /// - Computes exposure-diluted annualized bar-level Sharpe & Sortino ratios across all evaluated bars (including idle cash bars with `r = 0`), active exposure fraction, Student `expectancyTStat`, and `sampleConfidenceLabel`.
    /// - Uses rolling 300-bar slices to eliminate `O(N^2)` prefix copying and computes causal `trapAccuracy` via `TrapEvaluationHelper`.
    public static func run(
        asset: AssetDescriptor,
        entryCandles: [Candle],
        htfCandles: [Candle] = [],
        timeframe: Timeframe,
        htfTimeframe: Timeframe = .h4,
        config: EngineConfig = EngineConfig(),
        warmupBars: Int = 45,
        roundTripCostBps: Double? = nil,
        maxConcurrentPositionsPerSymbol: Int = 1,
        feeBps: Double? = nil,
        slippageBps: Double? = nil
    ) -> WalkForwardReplayReport {
        let costBps: Double = {
            if let explicit = roundTripCostBps, explicit.isFinite {
                return max(0.0, explicit)
            }
            if feeBps != nil || slippageBps != nil {
                let f = feeBps.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
                let s = slippageBps.flatMap { $0.isFinite ? $0 : nil } ?? 0.0
                return max(0.0, f + s)
            }
            return asset.marketClass.defaultRoundTripCostBps
        }()
        let effectiveMaxConcurrent = max(1, maxConcurrentPositionsPerSymbol)
        let effectiveWarmup = max(0, warmupBars)

        let replayServerNow: TimeInterval = entryCandles
            .filter { bar in
                bar.isClosed
                    && bar.openTimeEpochSeconds.isFinite
                    && bar.closeTimeEpochSeconds.isFinite
                    && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
                    && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
                    && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
                    && bar.high >= max(bar.open, bar.close)
                    && bar.low <= min(bar.open, bar.close)
            }
            .map(\.closeTimeEpochSeconds)
            .max() ?? 0.0

        let sanitizedEntry = CandleHygieneEngine.sanitize(
            rawCandles: entryCandles,
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            providerName: "WalkForwardFixture",
            serverNowEpochSeconds: replayServerNow,
            clockSkewSeconds: 0.0,
            enforceMinimumBars: false,
            asset: asset
        )
        let sorted = sanitizedEntry.candles

        let sanitizedHTF: [Candle] = htfCandles.isEmpty
            ? []
            : CandleHygieneEngine.sanitize(
                rawCandles: htfCandles,
                symbol: asset.symbol,
                marketClass: asset.marketClass,
                timeframe: htfTimeframe,
                providerName: "WalkForwardFixture",
                serverNowEpochSeconds: replayServerNow,
                clockSkewSeconds: 0.0,
                enforceMinimumBars: false,
                asset: asset
            ).candles

        guard sorted.count > effectiveWarmup + 5, let finalBar = sorted.last else {
            return WalkForwardReplayReport(
                symbol: asset.symbol,
                timeframe: timeframe,
                barsEvaluated: 0,
                strongSignalsEmitted: 0,
                trapsDetected: 0,
                strategyNetReturnPercent: 0,
                buyAndHoldReturnPercent: 0,
                maxDrawdownPercent: 0,
                calibration: PassiveOutcomeEvaluator.summarize(records: []),
                roundTripCostBps: costBps
            )
        }

        let startPrice = sorted[effectiveWarmup].close
        let endPrice = finalBar.close
        let rawBuyAndHoldPct = (startPrice.isFinite && endPrice.isFinite && startPrice > 0.0)
            ? ((endPrice - startPrice) / startPrice) * 100.0
            : 0.0
        let buyAndHoldPct = rawBuyAndHoldPct.isFinite ? rawBuyAndHoldPct : 0.0

        var outcomes: [SignalOutcomeRecord] = []
        var tradeSummaries: [ReplayTradeSummary] = []
        var rawEquityPoints: [ReplayEquityPoint] = []
        rawEquityPoints.reserveCapacity(max(0, sorted.count - effectiveWarmup))
        var activePositions: [ActivePosition] = []
        var recentHistory: [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] = []
        var seenTrapKeys = Set<String>()
        var pendingTraps: [TrackedReplayTrap] = []
        var trapRespectedCount = 0
        var trapInvalidatedCount = 0

        var equity = 100.0
        var peakEquity = 100.0
        var maxDrawdown = 0.0
        var strongCount = 0
        var trapCount = 0
        var htfCursor = 0
        var activeExposureBars = 0

        func recordTradeSummary(
            for pos: ActivePosition,
            status: SignalOutcomeStatus,
            rMultiple: Double,
            resolvedAt: TimeInterval?
        ) {
            tradeSummaries.append(ReplayTradeSummary(
                id: pos.signal.id,
                direction: pos.signal.direction,
                entryEpochSeconds: pos.filledAt ?? pos.signal.barCloseEpochSeconds,
                exitEpochSeconds: resolvedAt,
                entryPrice: pos.filledAt != nil ? pos.fillAnchorPrice : pos.levels.entryMid,
                stopLoss: pos.levels.stopLoss,
                tp1: pos.levels.tp1,
                tp2: pos.levels.tp2,
                status: status,
                netRMultiple: rMultiple,
                confidencePercent: pos.signal.confidencePercent
            ))
        }

        func realizeEquity(deltaR: Double, baseEquity: Double) {
            guard deltaR.isFinite, baseEquity.isFinite, baseEquity > 0.0, equity > 0.0 else { return }
            // Fixed 1% risk per trade (1R = 1% of fill-time entryEquity) with hard bankruptcy floor at 0.0.
            // Scaling split-leg realizations additively off `pos.entryEquity` ensures split-bar TP1 -> TP2
            // matches same-bar TP2 compounding exactly without compounding leg 2 on leg-1's modified equity.
            let nextEquity = max(0.0, equity + baseEquity * (deltaR / 100.0))
            equity = nextEquity.isFinite ? nextEquity : 0.0
            peakEquity = max(peakEquity, equity)
            if peakEquity > 0.0 {
                let dd = ((peakEquity - equity) / peakEquity) * 100.0
                if dd.isFinite {
                    maxDrawdown = max(maxDrawdown, min(100.0, max(0.0, dd)))
                }
            }
        }

        func makeOutcome(
            for pos: ActivePosition,
            status: SignalOutcomeStatus,
            lifecycle: SignalLifecycleStatus,
            rMultiple: Double,
            resolvedAt: TimeInterval?
        ) -> SignalOutcomeRecord {
            let sig = pos.signal
            let prob = min(0.99, max(0.01, sig.confidencePercent / 100.0))
            recordTradeSummary(for: pos, status: status, rMultiple: rMultiple, resolvedAt: resolvedAt)
            return SignalOutcomeRecord(
                signalId: sig.id,
                symbol: sig.symbol,
                marketClass: sig.marketClass,
                category: sig.category,
                direction: sig.direction,
                predictedProbability: prob,
                status: status,
                netReturnPercent: rMultiple * pos.plannedRiskPct,
                rMultiple: rMultiple,
                strategyIds: sig.alignedStrategies.map(\.id),
                hadMacroCatalyst: sig.postNewsCatalystBadge != nil,
                resolvedAtEpochSeconds: resolvedAt,
                regime: sig.regime,
                killzone: sig.killzone,
                timeframe: sig.timeframe,
                dataProvider: sig.dataProvider,
                riskRewardRatio: pos.levels.riskRewardRatio,
                entryBarCloseEpochSeconds: sig.barCloseEpochSeconds,
                lifecycleStatus: lifecycle,
                filledAtEpochSeconds: pos.filledAt,
                fillWindowBars: pos.fillWindowBars,
                isLegacyImmediateFill: false,
                origin: sig.origin,
                activeStrategyProfileKey: sig.activeStrategyProfileKey,
                enabledStrategyIDsCSV: sig.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ","),
                orderFlowStatus: sig.orderFlowStatus,
                canonicalKey: pos.canonicalKey,
                fillSlippageR: pos.fillSlippageR,
                trapKey: pos.trapKey
            )
        }

        let maxLookforwardBars = 48

        for t in effectiveWarmup..<sorted.count {
            let bar = sorted[t]
            let nowEpoch = bar.closeTimeEpochSeconds
            var barHadActiveExposure = activePositions.contains {
                $0.phase == .open || $0.phase == .trackingTP2
            }

            // 1. Advance active positions emitted on strictly earlier bars (< t) on newly closed `bar`
            if !activePositions.isEmpty {
                var nextPositions: [ActivePosition] = []
                nextPositions.reserveCapacity(activePositions.count)

                for var pos in activePositions {
                    let dir = pos.signal.direction
                    let lv = pos.levels

                    switch pos.phase {
                    case .pending:
                        let decision = EntryFillPolicy.evaluateBar(
                            bar: bar,
                            direction: dir,
                            entryZoneLow: pos.orderedLow,
                            entryZoneHigh: pos.orderedHigh,
                            entryPrice: lv.entryMid,
                            stopLoss: lv.stopLoss
                        )
                        switch decision {
                        case .invalidatedPreEntry:
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .invalidated,
                                lifecycle: .invalidated,
                                rMultiple: 0.0,
                                resolvedAt: nowEpoch
                            ))

                        case .fill(let fillP, let slippageR):
                            barHadActiveExposure = true
                            pos.phase = .open
                            pos.fillAnchorPrice = fillP
                            pos.fillSlippageR = slippageR
                            pos.filledAt = nowEpoch
                            pos.barsHeld = 1
                            pos.entryEquity = equity

                            // Conservative Fill-Bar Rule: check SL ONLY on the fill bar (TP begins next bar)
                            let slHitOnFill = (dir == .long) ? (bar.low <= lv.stopLoss) : (bar.high >= lv.stopLoss)
                            if slHitOnFill {
                                let finalR = EntryFillPolicy.finalizedLossNetR(
                                    fillAnchor: fillP,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps
                                )
                                realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .hitSL,
                                    lifecycle: .resolved,
                                    rMultiple: finalR,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                nextPositions.append(pos)
                            }

                        case .pending:
                            let reachedTP1BeforeFill = (dir == .long) ? (bar.high >= lv.tp1) : (bar.low <= lv.tp1)
                            if reachedTP1BeforeFill {
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .invalidated,
                                    lifecycle: .invalidated,
                                    rMultiple: 0.0,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                pos.barsWithoutFill += 1
                                if pos.barsWithoutFill >= pos.fillWindowBars {
                                    outcomes.append(makeOutcome(
                                        for: pos,
                                        status: .notFilled,
                                        lifecycle: .notFilled,
                                        rMultiple: 0.0,
                                        resolvedAt: nowEpoch
                                    ))
                                } else {
                                    nextPositions.append(pos)
                                }
                            }
                        }

                    case .open:
                        pos.barsHeld += 1
                        let slHit = (dir == .long) ? (bar.low <= lv.stopLoss) : (bar.high >= lv.stopLoss)
                        let tp2Hit = pos.hasDistinctTP2 && ((dir == .long) ? (bar.high >= lv.tp2) : (bar.low <= lv.tp2))
                        let tp1Hit = (dir == .long) ? (bar.high >= lv.tp1) : (bar.low <= lv.tp1)

                        // Pessimistic same-bar SL-first resolution
                        if slHit {
                            let finalR = EntryFillPolicy.finalizedLossNetR(
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps
                            )
                            realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitSL,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp2Hit {
                            let finalR = EntryFillPolicy.finalizedTP2NetR(
                                tp1: lv.tp1,
                                tp2: lv.tp2,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP2,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp1Hit {
                            if !pos.hasDistinctTP2 {
                                let finalR = EntryFillPolicy.finalizedTP1NetR(
                                    tp1: lv.tp1,
                                    fillAnchor: pos.fillAnchorPrice,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps,
                                    hasDistinctTP2: false
                                )
                                realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .hitTP1,
                                    lifecycle: .resolved,
                                    rMultiple: finalR,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                // Realize the guaranteed locked TP1+BE floor (`0.50 * leg1NetR - 0.50 * costR`)
                                // off fill-time `entryEquity` so TP1 -> BE produces zero phantom drawdown
                                // and TP1 -> TP2 realizes the exact remaining leg-2 upside cleanly.
                                let leg1LockedFloorR = EntryFillPolicy.finalizedTP1NetR(
                                    tp1: lv.tp1,
                                    fillAnchor: pos.fillAnchorPrice,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps,
                                    hasDistinctTP2: true
                                )
                                realizeEquity(deltaR: leg1LockedFloorR, baseEquity: pos.entryEquity)
                                pos.phase = .trackingTP2
                                pos.tp1HitAt = nowEpoch
                                pos.runnerBarsElapsed = 0
                                pos.realizedLeg1R = leg1LockedFloorR
                                nextPositions.append(pos)
                            }
                        } else if pos.barsHeld >= pos.maxLookforwardBars {
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .expired,
                                lifecycle: .resolved,
                                rMultiple: 0.0,
                                resolvedAt: nowEpoch
                            ))
                        } else {
                            nextPositions.append(pos)
                        }

                    case .trackingTP2:
                        pos.barsHeld += 1
                        pos.runnerBarsElapsed += 1
                        let beHit: Bool = (dir == .long)
                            ? (bar.low <= max(pos.fillAnchorPrice, lv.stopLoss))
                            : (bar.high >= min(pos.fillAnchorPrice, lv.stopLoss))
                        let tp2Hit = pos.hasDistinctTP2 && ((dir == .long) ? (bar.high >= lv.tp2) : (bar.low <= lv.tp2))
                        let runnerExpired = pos.runnerBarsElapsed >= (2 * pos.fillWindowBars) || pos.barsHeld >= pos.maxLookforwardBars

                        // Conservative same-bar BE + TP2 -> lock TP1 win
                        if beHit {
                            let finalR = EntryFillPolicy.finalizedTP1NetR(
                                tp1: lv.tp1,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP1,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp2Hit {
                            let finalR = EntryFillPolicy.finalizedTP2NetR(
                                tp1: lv.tp1,
                                tp2: lv.tp2,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP2,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if runnerExpired {
                            let finalR = EntryFillPolicy.finalizedTP1NetR(
                                tp1: lv.tp1,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP1,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else {
                            nextPositions.append(pos)
                        }
                    }
                }
                activePositions = nextPositions
            }

            if barHadActiveExposure {
                activeExposureBars += 1
            }

            // Record causal equity point on bar `t` right after bar exits have been realized
            let rawBHEquity = (startPrice.isFinite && bar.close.isFinite && startPrice > 0.0)
                ? (100.0 * bar.close / startPrice)
                : 100.0
            let bhEquity = rawBHEquity.isFinite ? rawBHEquity : 100.0
            rawEquityPoints.append(ReplayEquityPoint(
                barIndex: t,
                epochSeconds: nowEpoch,
                strategyEquity: equity,
                buyAndHoldEquity: bhEquity
            ))

            // 2. Causally advance tracked traps on newly closed `bar` via TrapEvaluationHelper
            if !pendingTraps.isEmpty {
                var remainingTraps: [TrackedReplayTrap] = []
                remainingTraps.reserveCapacity(pendingTraps.count)
                for tracked in pendingTraps {
                    guard t > tracked.startBarIndex else {
                        remainingTraps.append(tracked)
                        continue
                    }
                    let forwardEnd = min(t, tracked.startBarIndex + 24)
                    let forwardSlice = Array(sorted[(tracked.startBarIndex + 1)...forwardEnd])
                    let trapOutcome = TrapEvaluationHelper.evaluateTrapRespect(
                        trap: tracked.trap,
                        subsequentClosedCandles: forwardSlice,
                        atrReference: tracked.atrReference
                    )
                    switch trapOutcome {
                    case .respected:
                        trapRespectedCount += 1
                    case .invalidated:
                        trapInvalidatedCount += 1
                    case .pending:
                        if (t - tracked.startBarIndex) < 24 {
                            remainingTraps.append(tracked)
                        }
                    }
                }
                pendingTraps = remainingTraps
            }

            // 3. Emit new signals strictly on bars `warmupBars..<(sorted.count - 1)`
            guard t < sorted.count - 1 else { continue }

            while htfCursor < sanitizedHTF.count && sanitizedHTF[htfCursor].closeTimeEpochSeconds <= nowEpoch {
                htfCursor += 1
            }

            let entrySlice = Array(sorted[max(0, t - 299)...t])
            let htfSlice: [Candle] = htfCursor > 0
                ? Array(sanitizedHTF[max(0, htfCursor - 300)..<htfCursor])
                : []
            let sessionStatus = SessionCalendar.sessionStatus(asset: asset, at: nowEpoch)

            let eval = SignalEngine.evaluateSanitizedWithReplayContext(
                asset: asset,
                entryCandles: entrySlice,
                htfCandles: htfSlice,
                timeframe: timeframe,
                htfTimeframe: htfTimeframe,
                positioning: nil,
                calendarEvents: [],
                config: config,
                dataProvider: "WalkForwardFixture",
                isMarketClosed: !sessionStatus.isOpen,
                marketClosedReason: sessionStatus.closedReason,
                nowEpochSeconds: nowEpoch,
                orderFlowSnapshot: nil,
                isLiveEvaluation: false
            )

            // Register newly detected actionable traps for causal TrapEvaluationHelper accuracy tracking
            for trap in eval.activeTraps {
                let key = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
                if seenTrapKeys.insert(key).inserted {
                    pendingTraps.append(TrackedReplayTrap(
                        key: key,
                        trap: trap,
                        atrReference: eval.atr14,
                        startBarIndex: t
                    ))
                }
            }

            if eval.signal?.category == .trapAlert {
                trapCount += 1
            }

            // Respect maxConcurrentPositionsPerSymbol (default 1 = strictly non-overlapping) and bankruptcy guard
            guard activePositions.count < effectiveMaxConcurrent, equity > 0.0 else { continue }
            guard let signal = eval.signal,
                  signal.category == .strongSignal,
                  let lv = signal.levels,
                  signal.direction == .long || signal.direction == .short
            else { continue }

            if ConfluenceScorer.shouldSuppressDuplicate(
                fingerprint: signal.fingerprint,
                symbol: signal.symbol,
                direction: signal.direction,
                nowEpochSeconds: nowEpoch,
                recentHistory: recentHistory,
                cooldownSeconds: config.signalCooldownSeconds
            ) {
                continue
            }

            strongCount += 1
            recentHistory.append((signal.fingerprint, signal.symbol, signal.direction, nowEpoch))

            let tol = max(abs(lv.entryMid) * 1e-9, Double.leastNormalMagnitude)
            let hasDistinctTP2: Bool = lv.isTP2Enabled && (
                (signal.direction == .long && lv.tp2 > lv.tp1 + tol) ||
                (signal.direction == .short && lv.tp2 < lv.tp1 - tol)
            )
            let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: lv.entryMid, stopLoss: lv.stopLoss)
            let fillWindow = PassiveOutcomeEvaluator.defaultFillWindowBars(for: signal.timeframe)
            let canonical = CanonicalSignalKey.make(for: signal)
            let resolvedTrapKey: String? = {
                guard let td = signal.trapDirection,
                      let matching = signal.overlays.traps.last(where: { $0.direction == td && $0.isActionable })
                else { return nil }
                return "\(matching.symbol)|\(signal.timeframe.rawValue)|\(matching.direction.rawValue)|\(Int(matching.triggerEpochSeconds))"
            }()

            activePositions.append(ActivePosition(
                signal: signal,
                levels: lv,
                orderedLow: min(lv.entryLow, lv.entryHigh),
                orderedHigh: max(lv.entryLow, lv.entryHigh),
                hasDistinctTP2: hasDistinctTP2,
                plannedRiskPct: plannedRiskPct,
                fillWindowBars: fillWindow,
                maxLookforwardBars: maxLookforwardBars,
                canonicalKey: canonical,
                trapKey: resolvedTrapKey,
                phase: .pending,
                barsWithoutFill: 0,
                barsHeld: 0,
                runnerBarsElapsed: 0,
                fillAnchorPrice: lv.entryMid,
                fillSlippageR: nil,
                filledAt: nil,
                tp1HitAt: nil,
                realizedLeg1R: 0.0,
                entryEquity: equity
            ))
        }

        // Record any positions still open at the end of the replay window
        for pos in activePositions {
            switch pos.phase {
            case .pending:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .pending,
                    lifecycle: .pending,
                    rMultiple: 0.0,
                    resolvedAt: nil
                ))
            case .open:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .open,
                    lifecycle: .open,
                    rMultiple: 0.0,
                    resolvedAt: nil
                ))
            case .trackingTP2:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .hitTP1,
                    lifecycle: .resolved,
                    rMultiple: pos.realizedLeg1R,
                    resolvedAt: pos.tp1HitAt
                ))
            }
        }

        let trapStats: TrapAccuracyStats? = (trapRespectedCount + trapInvalidatedCount) > 0
            ? TrapAccuracyStats(respectedCount: trapRespectedCount, invalidatedCount: trapInvalidatedCount)
            : nil
        let summary = PassiveOutcomeEvaluator.summarize(records: outcomes, trapStats: trapStats)

        let downsampledCurve = downsampleEquityCurve(rawEquityPoints, maxPoints: 250)

        let barsEvaluated = max(0, sorted.count - effectiveWarmup - 1)
        let exposureFraction: Double? = barsEvaluated > 0
            ? min(1.0, max(0.0, Double(activeExposureBars) / Double(barsEvaluated)))
            : nil

        let resolvedFilled = outcomes.filter {
            $0.status == .hitTP1 || $0.status == .hitTP2 || $0.status == .hitSL
        }
        let rs = resolvedFilled.map(\.rMultiple).filter(\.isFinite)
        let grossProfit = rs.reduce(0.0) { $0 + max(0.0, $1) }
        let grossLoss = rs.reduce(0.0) { $0 + max(0.0, -$1) }
        let rawProfitFactor: Double? = (grossLoss > 1e-9) ? (grossProfit / grossLoss) : nil
        let profitFactor: Double? = rawProfitFactor.flatMap { ($0.isFinite && $0 >= 0.0) ? $0 : nil }

        // Student t-statistic on resolved filled trade R-multiples: t = mean(R) / (std(R) / sqrt(n)).
        let expectancyTStat: Double? = {
            guard rs.count >= 2 else { return nil }
            let n = Double(rs.count)
            let meanR = rs.reduce(0.0, +) / n
            let sampleVar = rs.reduce(0.0) { acc, r in
                let d = r - meanR
                return acc + d * d
            } / Double(rs.count - 1)
            let stdR = sqrt(max(0.0, sampleVar))
            guard stdR > 1e-9 else { return nil }
            let seR = stdR / sqrt(n)
            guard seR > 1e-12 else { return nil }
            let tStat = meanR / seR
            return tStat.isFinite ? tStat : nil
        }()
        let sampleConfidence = sampleConfidenceLabel(sampleCount: rs.count, expectancyTStat: expectancyTStat)

        // Exposure-diluted annualized bar-level Sharpe & Sortino ratios across all evaluated bars:
        // - For each bar interval k = 1..<rawEquityPoints.count, simple return r_k = (E_k - E_{k-1}) / E_{k-1}
        //   (0.0 on idle cash bars and post-bankruptcy bars where E_{k-1} <= 1e-12).
        // - Including every evaluated bar (including zero-return idle cash bars) honestly dilutes
        //   risk-adjusted ratios by time-in-market instead of flattering rare lucky trades via per-trade R variance.
        // - Annualized by sqrt(barsPerYear(timeframe, marketClass, isCashEquityETF)).
        // - Strictly requires >= 2 resolved filled trades and >= 2 bar intervals; zero-variance series
        //   yield nil Sharpe, and zero-loss / zero-negative-return series yield nil Sortino.
        let sharpeRatio: Double?
        let sortinoRatio: Double?
        if rs.count >= 2 && rawEquityPoints.count >= 3 {
            var barReturns: [Double] = []
            barReturns.reserveCapacity(rawEquityPoints.count - 1)
            for i in 1..<rawEquityPoints.count {
                let prev = rawEquityPoints[i - 1].strategyEquity
                let curr = rawEquityPoints[i].strategyEquity
                if prev.isFinite && curr.isFinite && prev > 1e-12 {
                    let r = (curr - prev) / prev
                    barReturns.append(r.isFinite ? r : 0.0)
                } else {
                    barReturns.append(0.0)
                }
            }

            let k = Double(barReturns.count)
            let meanBarReturn = barReturns.reduce(0.0, +) / k
            let sampleVar = barReturns.reduce(0.0) { acc, r in
                let d = r - meanBarReturn
                return acc + d * d
            } / Double(barReturns.count - 1)
            let stdBarReturn = sqrt(max(0.0, sampleVar))
            let annualScale = sqrt(
                barsPerYear(
                    for: timeframe,
                    marketClass: asset.marketClass,
                    isCashEquityETF: asset.isCashEquityETF
                )
            )

            if stdBarReturn > 1e-12 && meanBarReturn.isFinite && annualScale.isFinite {
                let candidateSharpe = (meanBarReturn / stdBarReturn) * annualScale
                sharpeRatio = candidateSharpe.isFinite ? candidateSharpe : nil
            } else {
                sharpeRatio = nil
            }

            // Target downside deviation (MAR = 0) averaged over all K evaluated bar periods.
            let downsideSq = barReturns.reduce(0.0) { acc, r in
                let d = min(0.0, r)
                return acc + d * d
            }
            let downsideDev = sqrt(max(0.0, downsideSq / k))
            if downsideDev > 1e-12 && meanBarReturn.isFinite && annualScale.isFinite {
                let candidateSortino = (meanBarReturn / downsideDev) * annualScale
                sortinoRatio = candidateSortino.isFinite ? candidateSortino : nil
            } else {
                sortinoRatio = nil
            }
        } else {
            sharpeRatio = nil
            sortinoRatio = nil
        }

        let fillRatePercent: Double?
        if !outcomes.isEmpty {
            let filledCount = outcomes.filter { rec in
                rec.filledAtEpochSeconds != nil
                    || rec.status == .hitTP1
                    || rec.status == .hitTP2
                    || rec.status == .hitSL
                    || rec.status == .open
                    || rec.status == .expired
            }.count
            let rawFillRate = (Double(filledCount) / Double(outcomes.count)) * 100.0
            fillRatePercent = rawFillRate.isFinite ? min(100.0, max(0.0, rawFillRate)) : nil
        } else {
            fillRatePercent = nil
        }

        let strategyReturnPct = (equity - 100.0).isFinite ? (equity - 100.0) : -100.0

        return WalkForwardReplayReport(
            symbol: asset.symbol,
            timeframe: timeframe,
            barsEvaluated: barsEvaluated,
            strongSignalsEmitted: strongCount,
            trapsDetected: trapCount,
            strategyNetReturnPercent: strategyReturnPct,
            buyAndHoldReturnPercent: buyAndHoldPct,
            maxDrawdownPercent: maxDrawdown,
            calibration: summary,
            roundTripCostBps: costBps,
            equityCurve: downsampledCurve,
            trades: tradeSummaries,
            profitFactor: profitFactor,
            sharpeRatio: sharpeRatio,
            sortinoRatio: sortinoRatio,
            fillRatePercent: fillRatePercent,
            expectancyTStat: expectancyTStat,
            exposureFraction: exposureFraction,
            sampleConfidenceLabel: sampleConfidence
        )
    }

    /// Downsamples an equity curve to at most `maxPoints` (250) while strictly preserving
    /// the first point, the last point, and realized equity-change (exit) inflections.
    private static func downsampleEquityCurve(
        _ points: [ReplayEquityPoint],
        maxPoints: Int
    ) -> [ReplayEquityPoint] {
        guard maxPoints >= 2, points.count > maxPoints else { return points }

        var mustKeep = Set<Int>([0, points.count - 1])
        var changeIndices: [Int] = []
        for i in 1..<(points.count - 1) {
            if abs(points[i].strategyEquity - points[i - 1].strategyEquity) > 1e-9 {
                changeIndices.append(i)
            }
        }

        let interiorBudget = maxPoints - 2
        if changeIndices.count <= interiorBudget {
            for idx in changeIndices {
                mustKeep.insert(idx)
            }
            let remaining = maxPoints - mustKeep.count
            if remaining > 0 {
                let strideStep = Double(points.count - 1) / Double(remaining + 1)
                for k in 1...remaining {
                    let candidate = min(points.count - 2, max(1, Int((Double(k) * strideStep).rounded())))
                    mustKeep.insert(candidate)
                }
            }
        } else {
            // More equity-change bars than budget: keep evenly spaced change inflections + first/last
            let step = Double(changeIndices.count - 1) / Double(max(1, interiorBudget - 1))
            for k in 0..<interiorBudget {
                let pos = min(changeIndices.count - 1, Int((Double(k) * step).rounded()))
                mustKeep.insert(changeIndices[pos])
            }
        }

        return mustKeep.sorted().prefix(maxPoints).map { points[$0] }
    }
}
