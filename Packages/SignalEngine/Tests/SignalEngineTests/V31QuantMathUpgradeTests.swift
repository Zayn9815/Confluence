import Foundation
import XCTest
@testable import SignalEngine

/// Comprehensive deterministic verification suite for Phase 23 (v3.1 Quantitative Math Upgrade):
/// (a) Single-bar impulse anti-double-counting in `ConfluenceScorer`
/// (b) Causal HTF dealing-range location & opposing HTF obstacle penalties + high-efficiency breakout exemption
/// (c) Multiplicative `historicalReliabilityWeights` scaling across all detectors & scorer + Pillar 2 same-wick flush dampening
/// (d) Net-of-friction R:R, Option (A) gating, `.pullbackToZone` vs `.marketBracket`, regime-aware TP1/TP2, & multi-asset scale ordering
/// (e) `MarketRegimeClassifier` multi-bar hysteresis vs 1-bar immediate `.crisis` fast trip
/// (f) `WalkForwardReplayEngine` exposure-adjusted Sharpe/Sortino, `expectancyTStat`, `exposureFraction`, `sampleConfidenceLabel`, & edge cases
/// (g) `ExecutionForensicsAnalyzer` 3-way loss separation & backward-compatible `Codable` decoding
final class V31QuantMathUpgradeTests: XCTestCase {

    private static let nySessionMondayUTC: TimeInterval = 1_783_346_400 // Mon 2026-07-06T14:00:00Z (10:00 EDT / NY killzone)

    // MARK: - Shared Deterministic Fixtures

    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3_600.0,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 500.0,
        isClosed: Bool = true
    ) -> Candle {
        let safeHigh = max(high, max(open, close))
        let safeLow = min(low, min(open, close))
        return Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: safeHigh,
            low: safeLow,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    private func makeCleanCandles(
        count: Int = 40,
        basePrice: Double = 100.0,
        step: TimeInterval = 3_600.0,
        atrUnit: Double = 1.0,
        endingClose: Double? = nil
    ) -> [Candle] {
        var bars: [Candle] = []
        bars.reserveCapacity(count)
        let start = Self.nySessionMondayUTC - Double(count) * step
        for i in 0..<count {
            let openTs = start + Double(i) * step
            let isLast = (i == count - 1)
            let c = (isLast ? endingClose : nil) ?? (basePrice + Double(i) * (atrUnit * 0.05))
            let o = c - atrUnit * 0.20
            bars.append(makeBar(
                openTime: openTs,
                step: step,
                open: o,
                high: c + atrUnit * 0.35,
                low: max(basePrice * 0.01, o - atrUnit * 0.45),
                close: c,
                volume: 800.0
            ))
        }
        return bars
    }

    private func makeContrib(
        _ sid: StrategyID,
        direction: TradeDirection = .long,
        strength: Double = 0.90,
        reliabilityWeights: [String: Double] = [:]
    ) -> StrategyContribution {
        let group: StrategyGroup
        switch sid.pillar {
        case .structureICT: group = .ictSmc
        case .priceAction: group = .candlestick
        case .momentum: group = .trendMomentum
        case .trap, .positioning: group = .behavioralTrap
        case .macro: group = .macroCatalyst
        }
        return StrategyContribution(
            id: sid.rawValue,
            name: sid.displayName,
            group: group,
            direction: direction,
            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: reliabilityWeights),
            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
            detail: "Deterministic test fixture (\(sid.rawValue)).",
            strength: strength
        )
    }

    private func makeEmptyICT(
        bias: TradeDirection = .neutral,
        eq: Double? = nil,
        rangeLow: Double? = nil,
        rangeHigh: Double? = nil,
        zone: DealingRangeZone? = nil,
        fvgs: [FairValueGap] = [],
        orderBlocks: [OrderBlock] = [],
        intactHighs: [SwingPivot] = [],
        intactLows: [SwingPivot] = [],
        pools: [LiquidityPoolLevel] = [],
        contributions: [StrategyContribution] = []
    ) -> ICTAnalysis {
        ICTAnalysis(
            swings: intactHighs + intactLows,
            structureBreaks: [],
            fvgs: fvgs,
            orderBlocks: orderBlocks,
            liquiditySweeps: [],
            currentStructureBias: bias,
            equilibriumPrice: eq,
            dealingRangeHigh: rangeHigh,
            dealingRangeLow: rangeLow,
            dealingZone: zone,
            contributions: contributions,
            intactSwingHighs: intactHighs,
            intactSwingLows: intactLows,
            liquidityPools: pools
        )
    }

    private func makeMomentum(
        atr14: Double = 1.0,
        htfTrend: TradeDirection = .long,
        contributions: [StrategyContribution] = []
    ) -> TrendMomentumSnapshot {
        TrendMomentumSnapshot(
            ema20: 100.0,
            ema50: 99.0,
            ema200: 97.0,
            rsi14: 58.0,
            atr14: atr14,
            rvol: 2.2,
            htfTrendDirection: htfTrend,
            contributions: contributions
        )
    }

    private func makeRegime(
        _ regime: MarketRegime = .trending,
        risk: RiskState = .safe,
        er: Double = 0.42
    ) -> RegimeAssessment {
        RegimeAssessment(
            regime: regime,
            riskState: risk,
            atrPercent: 1.0,
            atrZScore: 0.4,
            efficiencyRatio: er,
            rollingDrawdownPercent: 0.5,
            summary: "Fixture regime"
        )
    }

    private func makeAlignedOrderFlowSnapshot(
        midPrice: Double,
        nowEpoch: TimeInterval,
        withFlushAbsorptionAndLiquidation: Bool
    ) -> OrderFlowSnapshot {
        let bids = (1...6).map { i in
            OrderBookLevel(price: midPrice - Double(i) * (midPrice * 0.0002), quantity: 140.0)
        }
        let asks = (1...6).map { i in
            OrderBookLevel(price: midPrice + Double(i) * (midPrice * 0.0002), quantity: 35.0)
        }
        let trades: [OrderFlowTrade]
        let liqs: [OrderFlowLiquidation]
        if withFlushAbsorptionAndLiquidation {
            // Heavy aggressive selling (`isBuyerMaker == true` -> cvdRatio = -1.0 <= -0.35) while price holds flat -> `.bullishAbsorption`
            trades = (0..<24).map { i in
                OrderFlowTrade(
                    price: midPrice + Double(i) * (midPrice * 0.000002),
                    quantity: 10.0,
                    isBuyerMaker: true,
                    timestampEpochSeconds: nowEpoch - Double(24 - i)
                )
            }
            // Forced long liquidations >= 15% of trade volume -> `liquidationExhaustionDirection == .long`
            liqs = [
                OrderFlowLiquidation(
                    price: midPrice * 0.999,
                    sizeInSameUnits: 80.0,
                    isLongLiquidation: true,
                    timestampEpochSeconds: nowEpoch - 15.0
                )
            ]
        } else {
            // Clean aggressive buying moving price steadily higher (no passive absorption, no liquidations)
            trades = (0..<24).map { i in
                OrderFlowTrade(
                    price: midPrice + Double(i) * (midPrice * 0.00012),
                    quantity: 10.0,
                    isBuyerMaker: false,
                    timestampEpochSeconds: nowEpoch - Double(24 - i)
                )
            }
            liqs = []
        }

        return OrderFlowSnapshot(
            timestampEpochSeconds: nowEpoch - 2.0,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: midPrice,
            bestBid: bids[0].price,
            bestAsk: asks[0].price,
            spreadBps: 4.0,
            bids: bids,
            asks: asks,
            recentTrades: trades,
            recentLiquidations: liqs,
            confirmedWallPrices: []
        )
    }

    // MARK: - (a) Single-Bar Impulse Anti-Double-Counting

    func testSingleBarImpulseWithoutContextualBackingFailsMultiPillarIndependence() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = makeCleanCandles(count: 40, basePrice: 60_000.0, atrUnit: 300.0, endingClose: 61_000.0)
        let nowEpoch = candles.last!.closeTimeEpochSeconds

        // Five single-bar impulse strategies spanning 3 raw pillars (.structureICT, .priceAction, .momentum)
        let ict = makeEmptyICT(
            bias: .long,
            contributions: [
                makeContrib(.ictBos, direction: .long, strength: 0.95),
                makeContrib(.ictFvg, direction: .long, strength: 0.90)
            ]
        )
        let candlestick = [makeContrib(.candleDisplacement, direction: .long, strength: 0.95)]
        let momentum = makeMomentum(
            atr14: 300.0,
            htfTrend: .neutral,
            contributions: [
                makeContrib(.momentumRvol, direction: .long, strength: 0.90),
                makeContrib(.momentumAtrSqueeze, direction: .long, strength: 0.90)
            ]
        )

        var cfg = EngineConfig(minimumConfidencePercent: 60.0, minimumRiskReward: 1.5)
        cfg.isOrderFlowEnabled = false

        let sig = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc,
            timeframe: .h1,
            htfTimeframe: .h4,
            candles: candles,
            htfBias: .neutral,
            ict: ict,
            htfICT: nil,
            candlestickContributions: candlestick,
            momentum: momentum,
            regimeAssessment: makeRegime(.trending, er: 0.45),
            traps: [],
            positioning: nil,
            preNewsShield: nil,
            macroImpulse: nil,
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: nowEpoch,
            orderFlowSnapshot: nil,
            isLiveEvaluation: false
        ))

        XCTAssertEqual(sig.category, .weakSignal, "Pure single-bar impulse breakout without contextual backing must NOT pass as strongSignal")
        XCTAssertTrue(
            sig.rejectionReasons.contains(where: { $0.contains("multi-pillar independence") && $0.contains("single-bar impulse") }),
            "Rejection reasons must preserve 'multi-pillar independence' and explain single-bar impulse collapse: \(sig.rejectionReasons)"
        )
        let pillarGate = try XCTUnwrap(sig.strengthBreakdown?.gateMargins?.first(where: { $0.id == "pillars" }))
        XCTAssertFalse(pillarGate.passed)
        XCTAssertEqual(pillarGate.actualDisplay, "1 (impulse)")
        XCTAssertTrue(
            sig.strengthBreakdown?.notes.contains(where: { $0.contains("Single-bar impulse signals collapsed to 1 technical pillar") }) == true,
            "Breakdown notes should document collapsed technical breadth"
        )
        XCTAssertFalse(sig.narrative?.summary.isEmpty ?? true, "SignalNarrativeBuilder must generate a clean narrative for impulse-collapsed rejection")
    }

    func testSingleBarImpulseWithCrossDomainBackingPassesMultiPillarIndependence() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = makeCleanCandles(count: 40, basePrice: 60_000.0, atrUnit: 300.0, endingClose: 61_000.0)
        let nowEpoch = candles.last!.closeTimeEpochSeconds

        let baseImpulseICT = makeEmptyICT(
            bias: .long,
            contributions: [
                makeContrib(.ictBos, direction: .long, strength: 0.95),
                makeContrib(.ictFvg, direction: .long, strength: 0.90)
            ]
        )
        let candlestick = [makeContrib(.candleDisplacement, direction: .long, strength: 0.95)]
        let baseImpulseMom = makeMomentum(
            atr14: 300.0,
            htfTrend: .long,
            contributions: [
                makeContrib(.momentumRvol, direction: .long, strength: 0.90),
                makeContrib(.momentumAtrSqueeze, direction: .long, strength: 0.90)
            ]
        )

        var cfg = EngineConfig(minimumConfidencePercent: 60.0, minimumRiskReward: 1.5)
        cfg.isOrderFlowEnabled = false

        // 1. Non-impulse structural/pullback strategy backing (`ict_order_block`)
        let backedICT = makeEmptyICT(
            bias: .long,
            contributions: baseImpulseICT.contributions + [makeContrib(.ictOrderBlock, direction: .long, strength: 0.90)]
        )
        let sigWithOB = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc,
            timeframe: .h1,
            htfTimeframe: .h4,
            candles: candles,
            htfBias: .neutral,
            ict: backedICT,
            htfICT: nil,
            candlestickContributions: candlestick,
            momentum: baseImpulseMom,
            regimeAssessment: makeRegime(.trending, er: 0.45),
            traps: [],
            positioning: nil,
            preNewsShield: nil,
            macroImpulse: nil,
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: nowEpoch,
            orderFlowSnapshot: nil,
            isLiveEvaluation: false
        ))
        XCTAssertEqual(sigWithOB.category, .strongSignal)
        let obPillarGate = try XCTUnwrap(sigWithOB.strengthBreakdown?.gateMargins?.first(where: { $0.id == "pillars" }))
        XCTAssertTrue(obPillarGate.passed)
        XCTAssertEqual(obPillarGate.actualDisplay, "3")

        // 2. Aligned HTF bias + valid non-extreme HTF dealing-range location (~38% of HTF range, no opposing obstacle)
        let htfGoodLocation = makeEmptyICT(
            bias: .long,
            eq: 62_000.0,
            rangeLow: 58_000.0,
            rangeHigh: 66_000.0,
            zone: .discount
        )
        let sigWithHTF = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc,
            timeframe: .h1,
            htfTimeframe: .h4,
            candles: candles,
            htfBias: .long,
            ict: baseImpulseICT,
            htfICT: htfGoodLocation,
            candlestickContributions: candlestick,
            momentum: baseImpulseMom,
            regimeAssessment: makeRegime(.trending, er: 0.45),
            traps: [],
            positioning: nil,
            preNewsShield: nil,
            macroImpulse: nil,
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: nowEpoch,
            orderFlowSnapshot: nil,
            isLiveEvaluation: false
        ))
        XCTAssertEqual(sigWithHTF.category, .strongSignal)
        let htfPillarGate = try XCTUnwrap(sigWithHTF.strengthBreakdown?.gateMargins?.first(where: { $0.id == "pillars" }))
        XCTAssertTrue(htfPillarGate.passed)
        XCTAssertEqual(htfPillarGate.actualDisplay, "2")

        // 2b. Negative check: Aligned HTF bias with DEEP HTF Premium chasing (~88% of HTF range) does NOT qualify as non-extreme HTF backing
        let htfDeepPremium = makeEmptyICT(
            bias: .long,
            eq: 58_000.0,
            rangeLow: 54_000.0,
            rangeHigh: 62_000.0,
            zone: .premium
        )
        let sigWithExtremeHTF = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc,
            timeframe: .h1,
            htfTimeframe: .h4,
            candles: candles,
            htfBias: .long,
            ict: baseImpulseICT,
            htfICT: htfDeepPremium,
            candlestickContributions: candlestick,
            momentum: baseImpulseMom,
            regimeAssessment: makeRegime(.trending, er: 0.40),
            traps: [],
            positioning: nil,
            preNewsShield: nil,
            macroImpulse: nil,
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: nowEpoch,
            orderFlowSnapshot: nil,
            isLiveEvaluation: false
        ))
        XCTAssertEqual(sigWithExtremeHTF.category, .weakSignal)
        let extremePillarGate = try XCTUnwrap(sigWithExtremeHTF.strengthBreakdown?.gateMargins?.first(where: { $0.id == "pillars" }))
        XCTAssertFalse(extremePillarGate.passed)
        XCTAssertEqual(extremePillarGate.actualDisplay, "1 (impulse)")

        // 3. Aligned live Crypto Order Flow backing
        var ofCfg = cfg
        ofCfg.isOrderFlowEnabled = true
        let liveOF = makeAlignedOrderFlowSnapshot(midPrice: 61_000.0, nowEpoch: nowEpoch, withFlushAbsorptionAndLiquidation: false)
        let sigWithOF = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc,
            timeframe: .h1,
            htfTimeframe: .h4,
            candles: candles,
            htfBias: .neutral,
            ict: baseImpulseICT,
            htfICT: nil,
            candlestickContributions: candlestick,
            momentum: baseImpulseMom,
            regimeAssessment: makeRegime(.trending, er: 0.45),
            traps: [],
            positioning: nil,
            preNewsShield: nil,
            macroImpulse: nil,
            config: ofCfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: nowEpoch,
            orderFlowSnapshot: liveOF,
            isLiveEvaluation: true
        ))
        XCTAssertEqual(sigWithOF.category, .strongSignal)
        let ofPillarGate = try XCTUnwrap(sigWithOF.strengthBreakdown?.gateMargins?.first(where: { $0.id == "pillars" }))
        XCTAssertTrue(ofPillarGate.passed)
        XCTAssertEqual(ofPillarGate.actualDisplay, "2")
    }

    // MARK: - (b) Causal HTF Dealing-Range Location & Breakout Exemption

    func testHTFDealingRangeLocationPenaltiesObstaclesAndBreakoutExemption() throws {
        let eur = WatchlistDefaults.descriptor(for: "EUR/USD")!
        let longCandles = makeCleanCandles(count: 40, basePrice: 1.0800, atrUnit: 0.0020, endingClose: 1.0885)
        let shortCandles = makeCleanCandles(count: 40, basePrice: 1.0880, atrUnit: 0.0020, endingClose: 1.0815)
        let nowEpoch = longCandles.last!.closeTimeEpochSeconds

        let longICT = makeEmptyICT(
            bias: .long,
            contributions: [
                makeContrib(.ictBos, direction: .long, strength: 0.90),
                makeContrib(.ictOrderBlock, direction: .long, strength: 0.90)
            ]
        )
        let longCandle = [makeContrib(.candleBullishEngulfing, direction: .long, strength: 0.85)]
        let longMom = makeMomentum(atr14: 0.0020, htfTrend: .long, contributions: [makeContrib(.momentumEmaPullback, direction: .long, strength: 0.85)])

        let cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2)

        // HTF range [1.0800, 1.0900]: close 1.0885 -> 85% (deep HTF Premium for Long!)
        let htfDeepPremium = makeEmptyICT(bias: .long, eq: 1.0850, rangeLow: 1.0800, rangeHigh: 1.0900, zone: .premium)
        // HTF range [1.0850, 1.0950]: close 1.0885 -> 35% (favorable HTF Discount for Long!)
        let htfFavorableDiscount = makeEmptyICT(bias: .long, eq: 1.0900, rangeLow: 1.0850, rangeHigh: 1.0950, zone: .discount)

        let sigChasingLong = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: longCandles, htfBias: .long,
            ict: longICT, htfICT: htfDeepPremium, candlestickContributions: longCandle, momentum: longMom,
            regimeAssessment: makeRegime(.meanReverting, er: 0.25), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let sigDiscountLong = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: longCandles, htfBias: .long,
            ict: longICT, htfICT: htfFavorableDiscount, candlestickContributions: longCandle, momentum: longMom,
            regimeAssessment: makeRegime(.meanReverting, er: 0.25), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))

        XCTAssertLessThan(
            sigChasingLong.strengthBreakdown!.technicalScore,
            sigDiscountLong.strengthBreakdown!.technicalScore - 6.0,
            "Chasing Long in deep HTF Premium (85%) must score strictly below favorable HTF Discount (35%)"
        )
        XCTAssertTrue(sigChasingLong.strengthBreakdown!.notes.contains(where: { $0.contains("Chasing Long in deep HTF Premium") }))
        XCTAssertTrue(sigDiscountLong.strengthBreakdown!.notes.contains(where: { $0.contains("Favorable HTF Discount location") }))

        // Mirror: Short chasing in deep HTF Discount (15% of [1.0800, 1.0900] at 1.0815) vs favorable HTF Premium (75% of [1.0740, 1.0840])
        let shortICT = makeEmptyICT(
            bias: .short,
            contributions: [
                makeContrib(.ictBos, direction: .short, strength: 0.90),
                makeContrib(.ictOrderBlock, direction: .short, strength: 0.90)
            ]
        )
        let shortCandle = [makeContrib(.candleBearishEngulfing, direction: .short, strength: 0.85)]
        let shortMom = makeMomentum(atr14: 0.0020, htfTrend: .short, contributions: [makeContrib(.momentumEmaPullback, direction: .short, strength: 0.85)])

        let htfDeepDiscountForShort = makeEmptyICT(bias: .short, eq: 1.0850, rangeLow: 1.0800, rangeHigh: 1.0900, zone: .discount)
        let htfFavorablePremiumForShort = makeEmptyICT(bias: .short, eq: 1.0790, rangeLow: 1.0740, rangeHigh: 1.0840, zone: .premium)

        let sigChasingShort = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: shortCandles, htfBias: .short,
            ict: shortICT, htfICT: htfDeepDiscountForShort, candlestickContributions: shortCandle, momentum: shortMom,
            regimeAssessment: makeRegime(.meanReverting, er: 0.25), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let sigPremiumShort = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: shortCandles, htfBias: .short,
            ict: shortICT, htfICT: htfFavorablePremiumForShort, candlestickContributions: shortCandle, momentum: shortMom,
            regimeAssessment: makeRegime(.meanReverting, er: 0.25), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        XCTAssertLessThan(sigChasingShort.strengthBreakdown!.technicalScore, sigPremiumShort.strengthBreakdown!.technicalScore - 6.0)
        XCTAssertTrue(sigChasingShort.strengthBreakdown!.notes.contains(where: { $0.contains("Chasing Short in deep HTF Discount") }))
        XCTAssertTrue(sigPremiumShort.strengthBreakdown!.notes.contains(where: { $0.contains("Favorable HTF Premium location") }))

        // Proximity to unmitigated opposing HTF OB, FVG, and intact liquidity pool directly above close (1.0885, ATR=0.0020)
        let htfWithBearOB = makeEmptyICT(
            bias: .long, eq: 1.0900, rangeLow: 1.0850, rangeHigh: 1.0950, zone: .discount,
            orderBlocks: [OrderBlock(direction: .short, top: 1.0910, bottom: 1.0895, originBarIndex: 10, validFromIndex: 12, mitigatedAtIndex: nil)]
        )
        let htfWithBearFVG = makeEmptyICT(
            bias: .long, eq: 1.0900, rangeLow: 1.0850, rangeHigh: 1.0950, zone: .discount,
            fvgs: [FairValueGap(direction: .short, top: 1.0910, bottom: 1.0895, formedAtIndex: 14, mitigatedAtIndex: nil)]
        )
        let htfWithBuySidePool = makeEmptyICT(
            bias: .long, eq: 1.0900, rangeLow: 1.0850, rangeHigh: 1.0950, zone: .discount,
            pools: [LiquidityPoolLevel(id: "pdh-1", kind: .pdh, price: 1.0896, bandLow: 1.0894, bandHigh: 1.0898, formedAtBarIndex: 10, formedAtEpochSeconds: nowEpoch - 20_000)]
        )

        for (label, obstacleHTF, expectedToken) in [
            ("OB", htfWithBearOB, "HTF Bearish OB"),
            ("FVG", htfWithBearFVG, "HTF Bearish FVG"),
            ("Pool", htfWithBuySidePool, "HTF PDH liquidity")
        ] {
            let blockedSig = try XCTUnwrap(ConfluenceScorer.score(
                asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: longCandles, htfBias: .long,
                ict: longICT, htfICT: obstacleHTF, candlestickContributions: longCandle, momentum: longMom,
                regimeAssessment: makeRegime(.meanReverting, er: 0.25), traps: [], positioning: nil,
                preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
            ))
            XCTAssertLessThan(
                blockedSig.strengthBreakdown!.technicalScore,
                sigDiscountLong.strengthBreakdown!.technicalScore - 5.0,
                "Long directly below \(label) must lose discount bonus and incur opposing HTF obstacle penalty"
            )
            XCTAssertTrue(
                blockedSig.strengthBreakdown!.notes.contains(where: { $0.contains(expectedToken) }),
                "Expected note mentioning \(expectedToken), got \(blockedSig.strengthBreakdown!.notes)"
            )
        }

        // High-efficiency trending breakout exemption (`.trending`, `ER >= 0.50`, aligned HTF bias + active BOS)
        let sigNonExemptLowER = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: longCandles, htfBias: .long,
            ict: longICT, htfICT: htfDeepPremium, candlestickContributions: longCandle, momentum: longMom,
            regimeAssessment: makeRegime(.trending, er: 0.45), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let sigExemptHighER = try XCTUnwrap(ConfluenceScorer.score(
            asset: eur, timeframe: .h1, htfTimeframe: .h4, candles: longCandles, htfBias: .long,
            ict: longICT, htfICT: htfDeepPremium, candlestickContributions: longCandle, momentum: longMom,
            regimeAssessment: makeRegime(.trending, er: 0.58), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        XCTAssertGreaterThan(
            sigExemptHighER.strengthBreakdown!.technicalScore,
            sigNonExemptLowER.strengthBreakdown!.technicalScore + 4.0,
            "High-efficiency trending breakout (ER >= 0.50 + aligned HTF bias + BOS) must exempt HTF Premium chasing penalty"
        )
        XCTAssertTrue(
            sigExemptHighER.strengthBreakdown!.notes.contains(where: { $0.contains("backed by high-efficiency trend") }),
            "Breakout exemption must emit deterministic note"
        )

        // MTFConfluenceAnalyzer dealingRangePosition helper + backward-compatible Codable
        XCTAssertEqual(MTFConfluenceAnalyzer.dealingRangePosition(close: 150, low: 100, high: 200) ?? -1, 0.50, accuracy: 1e-9)
        XCTAssertEqual(MTFConfluenceAnalyzer.dealingRangePosition(close: 250, low: 100, high: 200) ?? -1, 1.0, accuracy: 1e-9)
        XCTAssertEqual(MTFConfluenceAnalyzer.dealingRangePosition(close: 50, low: 100, high: 200) ?? -1, 0.0, accuracy: 1e-9)
        XCTAssertNil(MTFConfluenceAnalyzer.dealingRangePosition(close: 150, low: 200, high: 200))
        XCTAssertNil(MTFConfluenceAnalyzer.dealingRangePosition(close: .nan, low: 100, high: 200))

        let legacySnapJSON = Data("""
        {
          "timeframe": "4h",
          "direction": "long",
          "structureBias": "long",
          "emaTrendDirection": "long",
          "barCount": 40,
          "isAvailable": true
        }
        """.utf8)
        let decodedLegacySnap = try JSONDecoder().decode(TimeframeBiasSnapshot.self, from: legacySnapJSON)
        XCTAssertNil(decodedLegacySnap.dealingRangePosition)
    }

    // MARK: - (c) Multiplicative historicalReliabilityWeights & Pillar 2 Same-Wick Flush Dampening

    func testHistoricalReliabilityWeightsMultiplicativeAcrossDetectorsAndScorer() throws {
        // 1. Clamping & defaults
        let weights: [String: Double] = [
            StrategyID.ictBos.rawValue: 1.20,
            StrategyID.ictFvg.rawValue: 0.40,               // clamps to 0.80
            StrategyID.ictDiscountEq.rawValue: 2.50,        // clamps to 1.25
            StrategyID.candleBullishEngulfing.rawValue: 1.15,
            StrategyID.candleDisplacement.rawValue: 0.85,
            StrategyID.momentumRvol.rawValue: 1.10,
            StrategyID.positioningOkx.rawValue: 1.00,       // neutral multiplier MUST preserve exact base weight
            StrategyID.macroSurpriseCatalyst.rawValue: .nan // non-finite defaults to 1.0
        ]

        XCTAssertEqual(ConfluenceScorer.reliabilityMultiplier(for: .ictBos, reliabilityWeights: weights), 1.20, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.reliabilityMultiplier(for: .ictFvg, reliabilityWeights: weights), 0.80, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.reliabilityMultiplier(for: .ictDiscountEq, reliabilityWeights: weights), 1.25, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.reliabilityMultiplier(for: .macroSurpriseCatalyst, reliabilityWeights: weights), 1.0, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.reliabilityMultiplier(for: .ictOrderBlock, reliabilityWeights: weights), 1.0, accuracy: 1e-9)

        // Multiplicative scaling (defaultBaseWeight * multiplier), NEVER overwriting base weight
        XCTAssertEqual(ConfluenceScorer.resolvedWeight(for: .ictBos, reliabilityWeights: weights), 1.20 * 1.20, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.resolvedWeight(for: .ictFvg, reliabilityWeights: weights), 1.20 * 0.80, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.resolvedWeight(for: .ictDiscountEq, reliabilityWeights: weights), 0.90 * 1.25, accuracy: 1e-9)
        XCTAssertEqual(ConfluenceScorer.resolvedWeight(for: .positioningOkx, reliabilityWeights: weights), 1.10 * 1.00, accuracy: 1e-9)

        // Unified baseline prior 0.56 across all 24 strategies
        for sid in StrategyID.allCases {
            XCTAssertEqual(ConfluenceScorer.defaultHistoricalWinRate(for: sid), 0.56, accuracy: 1e-9)
        }

        // 2. computeNormalizedModuleWeights uses resolvedWeight & normalizes active weights to 1.0
        let moduleWeights = ConfluenceScorer.computeNormalizedModuleWeights(
            profile: ActiveStrategyProfile(),
            marketClass: .crypto,
            timeframe: .h1,
            isLiveEvaluation: false,
            orderFlowAssessment: nil,
            reliabilityWeights: weights
        )
        let bosEntry = try XCTUnwrap(moduleWeights.first(where: { $0.id == StrategyID.ictBos.rawValue }))
        let discEntry = try XCTUnwrap(moduleWeights.first(where: { $0.id == StrategyID.ictDiscountEq.rawValue }))
        XCTAssertEqual(bosEntry.baseWeight, 1.44, accuracy: 1e-9)
        XCTAssertEqual(discEntry.baseWeight, 1.125, accuracy: 1e-9)
        let activeEffSum = moduleWeights.filter(\.isActive).reduce(0.0) { $0 + $1.effectiveWeight }
        XCTAssertEqual(activeEffSum, 1.0, accuracy: 1e-9)

        // 3. Real detector outputs: CandlestickPatternDetector, TrendMomentumDetector, CausalICTDetector
        // Build a 36-bar series ending with a large bullish engulfing + displacement + high-RVOL breakout bar
        var bars: [Candle] = []
        let start = Self.nySessionMondayUTC - 36.0 * 3_600.0
        for i in 0..<34 {
            let openTs = start + Double(i) * 3_600.0
            let wave = sin(Double(i) * 0.7) * 2.0
            let base = 100.0 + Double(i) * 0.2 + wave
            bars.append(makeBar(openTime: openTs, open: base, high: base + 1.2, low: base - 1.2, close: base + 0.3, volume: 400.0))
        }
        // Bar 34: small red bar
        let prevClose = bars.last!.close
        bars.append(makeBar(openTime: start + 34.0 * 3_600.0, open: prevClose + 0.6, high: prevClose + 0.9, low: prevClose - 0.5, close: prevClose - 0.3, volume: 420.0))
        // Bar 35: huge bullish engulfing + displacement + RVOL breakout above all prior highs
        let maxPriorHigh = bars.map(\.high).max() ?? 110.0
        bars.append(makeBar(
            openTime: start + 35.0 * 3_600.0,
            open: prevClose - 0.4,
            high: maxPriorHigh + 6.5,
            low: prevClose - 0.5,
            close: maxPriorHigh + 6.2,
            volume: 2_600.0
        ))

        let candleContribs = CandlestickPatternDetector.detect(candles: bars, weights: weights)
        let momSnap = TrendMomentumDetector.analyze(candles: bars, weights: weights, marketClass: .crypto, timeframe: .h1)
        let ictAnalysis = CausalICTDetector.analyze(candles: bars, weights: weights, symbol: "BTC/USDT", marketClass: .crypto)

        XCTAssertFalse(candleContribs.isEmpty, "Fixture must trigger candlestick contributions")
        XCTAssertFalse(momSnap.contributions.isEmpty, "Fixture must trigger momentum contributions")
        XCTAssertFalse(ictAnalysis.contributions.isEmpty, "Fixture must trigger ICT contributions")

        for c in candleContribs + momSnap.contributions + ictAnalysis.contributions {
            let sid = try XCTUnwrap(c.strategyID)
            XCTAssertEqual(
                c.weight,
                ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                accuracy: 1e-9,
                "Detector contribution \(sid.rawValue) must use multiplicative resolvedWeight"
            )
            XCTAssertEqual(c.historicalWinRate, 0.56, accuracy: 1e-9)
        }

        // 4. Pillar 2/3 neutral multiplier parity: passing ["positioning_okx": 1.0] must match [:] exactly
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let flatCandles = makeCleanCandles(count: 40, basePrice: 60_000.0, atrUnit: 300.0, endingClose: 61_000.0)
        let nowEpoch = flatCandles.last!.closeTimeEpochSeconds
        let okxPos = PositioningAssessment(
            provenance: .okxFundingOI,
            proDirection: .long,
            retailCrowdDirection: .short,
            priceOIDivergence: .freshLongs,
            fundingRate: 0.0001,
            fundingPercentile: 55.0,
            summary: "Steady fresh longs",
            badges: ["OKX Fresh Longs"]
        )
        let cfgEmpty = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2, historicalReliabilityWeights: [:])
        let cfgNeutral = EngineConfig(
            minimumConfidencePercent: 55.0,
            minimumRiskReward: 1.2,
            historicalReliabilityWeights: [StrategyID.positioningOkx.rawValue: 1.0]
        )
        let baseICT = makeEmptyICT(bias: .long, contributions: [makeContrib(.ictOrderBlock), makeContrib(.ictLiquiditySweep)])
        let baseCand = [makeContrib(.candleBullishEngulfing)]
        let baseMom = makeMomentum(atr14: 300.0, htfTrend: .long, contributions: [makeContrib(.momentumEmaPullback)])

        let sigEmpty = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: flatCandles, htfBias: .long,
            ict: baseICT, htfICT: nil, candlestickContributions: baseCand, momentum: baseMom,
            regimeAssessment: makeRegime(.trending, er: 0.45), traps: [], positioning: okxPos,
            preNewsShield: nil, macroImpulse: nil, config: cfgEmpty, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let sigNeutral = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: flatCandles, htfBias: .long,
            ict: baseICT, htfICT: nil, candlestickContributions: baseCand, momentum: baseMom,
            regimeAssessment: makeRegime(.trending, er: 0.45), traps: [], positioning: okxPos,
            preNewsShield: nil, macroImpulse: nil, config: cfgNeutral, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        XCTAssertEqual(
            sigNeutral.strengthBreakdown!.psychologyScore,
            sigEmpty.strengthBreakdown!.psychologyScore,
            accuracy: 1e-9,
            "Neutral 1.0 multiplier on positioning_okx must produce identical Pillar 2 score (no division by defaultBaseWeight)"
        )
    }

    func testPillar2SameWickLiquidityFlushDampeningPreventsSaturation() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = makeCleanCandles(count: 40, basePrice: 60_000.0, atrUnit: 300.0, endingClose: 61_000.0)
        let nowEpoch = candles.last!.closeTimeEpochSeconds

        let ict = makeEmptyICT(bias: .long, contributions: [makeContrib(.ictOrderBlock), makeContrib(.ictLiquiditySweep)])
        let cand = [makeContrib(.candleBullishEngulfing)]
        let mom = makeMomentum(atr14: 300.0, htfTrend: .long, contributions: [makeContrib(.momentumEmaPullback)])

        var cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2)
        cfg.isOrderFlowEnabled = true

        let alignedTrap = BehavioralTrap(
            id: "trap-bear-1",
            symbol: "BTC/USDT",
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            level: 60_600.0,
            extremePrice: 60_200.0,
            triggerBarIndex: candles.count - 1,
            triggerEpochSeconds: nowEpoch,
            state: .returned,
            expiresAtEpochSeconds: nowEpoch + 14_400.0,
            pierceATRMultiple: 0.9,
            rvolMultiple: 2.8,
            detail: "Swept low and reclaimed",
            computedScore: 72.0,
            alignedPillarCount: 3
        )
        let okxFlushPos = PositioningAssessment(
            provenance: .okxFundingOI,
            proDirection: .long,
            retailCrowdDirection: .short,
            priceOIDivergence: .shortSqueeze,
            fundingRate: -0.0005,
            fundingPercentile: 5.0,
            summary: "Short squeeze extreme negative funding",
            badges: ["Short Squeeze"]
        )
        let ofFlush = makeAlignedOrderFlowSnapshot(midPrice: 61_000.0, nowEpoch: nowEpoch, withFlushAbsorptionAndLiquidation: true)

        func scoreWith(traps: [BehavioralTrap], pos: PositioningAssessment?, ofSnap: OrderFlowSnapshot?) throws -> SignalStrengthBreakdown {
            let sig = try XCTUnwrap(ConfluenceScorer.score(
                asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: candles, htfBias: .long,
                ict: ict, htfICT: nil, candlestickContributions: cand, momentum: mom,
                regimeAssessment: makeRegime(.trending, er: 0.45), traps: traps, positioning: pos,
                preNewsShield: nil, macroImpulse: nil, config: cfg, dataProvider: "Fixture", isMarketClosed: false,
                nowEpochSeconds: nowEpoch, orderFlowSnapshot: ofSnap, isLiveEvaluation: true
            ))
            return try XCTUnwrap(sig.strengthBreakdown)
        }

        // Single-source baselines must NOT dampen
        let bdTrapOnly = try scoreWith(traps: [alignedTrap], pos: nil, ofSnap: nil)
        let bdOKXOnly = try scoreWith(traps: [], pos: okxFlushPos, ofSnap: nil)
        let bdOFOnly = try scoreWith(traps: [], pos: nil, ofSnap: ofFlush)

        XCTAssertFalse(bdTrapOnly.notes.contains(where: { $0.contains("Same-wick flush correlation dampened") }))
        XCTAssertFalse(bdOKXOnly.notes.contains(where: { $0.contains("Same-wick flush correlation dampened") }))
        XCTAssertFalse(bdOFOnly.notes.contains(where: { $0.contains("Same-wick flush correlation dampened") }))

        // All 3 flush components co-firing -> dampened strictly below additive sum (1.0x + 0.55x + 0.30x)
        let bdAllThree = try scoreWith(traps: [alignedTrap], pos: okxFlushPos, ofSnap: ofFlush)
        let additiveSum = bdTrapOnly.psychologyScore + bdOKXOnly.psychologyScore + bdOFOnly.psychologyScore
        let sortedSingles = [bdTrapOnly.psychologyScore, bdOKXOnly.psychologyScore, bdOFOnly.psychologyScore].sorted(by: >)
        let expectedDampened = min(18.0, sortedSingles[0] * 1.0 + sortedSingles[1] * 0.55 + sortedSingles[2] * 0.30)

        XCTAssertTrue(
            bdAllThree.notes.contains(where: { $0.contains("Same-wick flush correlation dampened") }),
            "Co-firing 3 flush components must emit correlation dampening note"
        )
        XCTAssertLessThan(bdAllThree.psychologyScore, additiveSum - 3.0)
        XCTAssertEqual(bdAllThree.psychologyScore, expectedDampened, accuracy: 0.25)

        // Non-flush OKX (`freshLongs` with normal funding) + regular non-absorption Order Flow must NOT dampen
        let okxNonFlush = PositioningAssessment(
            provenance: .okxFundingOI,
            proDirection: .long,
            retailCrowdDirection: .neutral,
            priceOIDivergence: .freshLongs,
            fundingRate: 0.0001,
            fundingPercentile: 50.0,
            summary: "Normal OI build",
            badges: ["Fresh Longs"]
        )
        let ofRegular = makeAlignedOrderFlowSnapshot(midPrice: 61_000.0, nowEpoch: nowEpoch, withFlushAbsorptionAndLiquidation: false)
        let bdNonFlush = try scoreWith(traps: [alignedTrap], pos: okxNonFlush, ofSnap: ofRegular)
        XCTAssertFalse(
            bdNonFlush.notes.contains(where: { $0.contains("Same-wick flush correlation dampened") }),
            "Non-extreme OKX freshLongs + plain OBI/CVD flow without absorption/liquidation must not trigger same-wick flush dampening"
        )
    }

    // MARK: - (d) Net-of-Friction R:R, Option (A) Gating, Pullback Geometry, Regime-Aware TP1/TP2, & Multi-Asset Scale

    func testNetRiskRewardOptionAGatingAndLegacyCodable() throws {
        // 1. Legacy TradeLevels decoding omits netRiskRewardRatio -> nil, effectiveRiskRewardRatio == riskRewardRatio
        let legacyJSON = Data("""
        {
          "entryLow": 99.5,
          "entryHigh": 100.5,
          "entryMid": 100.0,
          "stopLoss": 98.0,
          "tp1": 104.0,
          "tp2": 107.0,
          "riskPercent": 2.0,
          "reward1Percent": 4.0,
          "reward2Percent": 7.0,
          "riskRewardRatio": 2.0,
          "tp2RiskRewardRatio": 3.5,
          "isTP2Enabled": true
        }
        """.utf8)
        let legacyLevels = try JSONDecoder().decode(TradeLevels.self, from: legacyJSON)
        XCTAssertNil(legacyLevels.netRiskRewardRatio)
        XCTAssertEqual(legacyLevels.effectiveRiskRewardRatio, 2.0, accuracy: 1e-9)

        // Non-finite or negative netRiskRewardRatio is sanitized to nil
        let sanitizedNeg = TradeLevels(
            entryLow: 99.5, entryHigh: 100.5, entryMid: 100.0, stopLoss: 98.0, tp1: 104.0, tp2: 107.0,
            riskPercent: 2.0, reward1Percent: 4.0, reward2Percent: 7.0, riskRewardRatio: 2.0, tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true, netRiskRewardRatio: -0.5
        )
        XCTAssertNil(sanitizedNeg.netRiskRewardRatio)

        // 2. Option (A) gating in ConfluenceScorer:
        // Setup on BTC/USDT (defaultRoundTripCostBps = 14 bps = 0.0014):
        // close = 10_000, ATR = 50 -> entryMid ≈ 9_996.25, riskDistance ≈ 112 (1.12%), friction = 14.0 (~0.125R)
        // Put an intact blocking swing high at gross ~2.04R ahead so gross RR >= 2.00 while net RR ≈ 1.91 < 2.00!
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = makeCleanCandles(count: 40, basePrice: 10_000.0, atrUnit: 50.0, endingClose: 10_000.0)
        let nowEpoch = candles.last!.closeTimeEpochSeconds
        let swingLow = SwingPivot(index: 30, confirmedAtIndex: 32, price: 9_900.0, isHigh: false)
        // Probe unconstrained levels first to place an exact blocking swing between gross 2.04R and net < 2.00R
        let probeICT = makeEmptyICT(bias: .long, intactLows: [swingLow])
        let probeLevels = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: candles, ict: probeICT, htfICT: nil, atr: 50.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .crypto
        ))
        let riskDist = abs(probeLevels.entryMid - probeLevels.stopLoss)
        let blockingPrice = probeLevels.entryMid + riskDist * 2.04
        let blockingSwing = SwingPivot(index: 25, confirmedAtIndex: 27, price: blockingPrice, isHigh: true)

        let obstructedICT = makeEmptyICT(
            bias: .long,
            intactHighs: [blockingSwing],
            intactLows: [swingLow],
            contributions: [makeContrib(.ictOrderBlock), makeContrib(.ictLiquiditySweep)]
        )
        let cand = [makeContrib(.candleBullishEngulfing)]
        let mom = makeMomentum(atr14: 50.0, htfTrend: .long, contributions: [makeContrib(.momentumEmaPullback)])

        var cfgStruct = EngineConfig(minimumConfidencePercent: 60.0, minimumRiskReward: 2.0)
        cfgStruct.levelCalculationMode = .structureATR
        cfgStruct.isOrderFlowEnabled = false

        let sigStruct = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: candles, htfBias: .long,
            ict: obstructedICT, htfICT: nil, candlestickContributions: cand, momentum: mom,
            regimeAssessment: makeRegime(.trending, er: 0.42), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfgStruct, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let structLv = try XCTUnwrap(sigStruct.levels)
        let structNetRR = try XCTUnwrap(structLv.netRiskRewardRatio)
        XCTAssertGreaterThanOrEqual(structLv.riskRewardRatio, 2.0, "Gross R:R should be >= 2.0")
        XCTAssertLessThan(structNetRR, 2.0, "Net R:R after crypto 14bps friction should drop below 2.0")
        XCTAssertEqual(sigStruct.category, .weakSignal, "Option (A): .structureATR must gate on net R:R")
        XCTAssertTrue(
            sigStruct.rejectionReasons.contains(where: { $0.contains("Net R:R 1:") && $0.contains("gross 1:") }),
            "Net R:R rejection must clearly show net and gross R:R: \(sigStruct.rejectionReasons)"
        )
        let rrGateStruct = try XCTUnwrap(sigStruct.strengthBreakdown?.gateMargins?.first(where: { $0.id == "risk_reward" }))
        XCTAssertEqual(rrGateStruct.label, "Net R:R")
        XCTAssertFalse(rrGateStruct.passed)

        // Verify compact reflex prompt uses effectiveRiskRewardRatio (net R:R)
        let promptJSON = SignalEngine.buildCompactReflexPrompt(for: sigStruct)
        let promptObj = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(promptJSON.utf8)) as? [String: Any])
        let promptRR = try XCTUnwrap(promptObj["rr"] as? Double)
        XCTAssertEqual(promptRR, (structNetRR * 100.0).rounded() / 100.0, accuracy: 1e-6)

        // 3. Option (A) `.fixedPercent` mode: gated on verbatim planned R:R while still computing `netRiskRewardRatio`
        var cfgFixed = EngineConfig(minimumConfidencePercent: 60.0, minimumRiskReward: 2.0)
        cfgFixed.levelCalculationMode = .fixedPercent
        cfgFixed.fixedStopLossPercent = 0.50
        cfgFixed.fixedTP1Percent = 1.00 // gross RR == 2.00; 14bps crypto friction -> net RR = (1.00 - 0.14)/0.50 = 1.72 < 2.0
        cfgFixed.fixedTP2Percent = 1.75
        cfgFixed.isOrderFlowEnabled = false

        let sigFixed = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: candles, htfBias: .long,
            ict: obstructedICT, htfICT: nil, candlestickContributions: cand, momentum: mom,
            regimeAssessment: makeRegime(.trending, er: 0.42), traps: [], positioning: nil,
            preNewsShield: nil, macroImpulse: nil, config: cfgFixed, dataProvider: "Fixture", isMarketClosed: false, nowEpochSeconds: nowEpoch, isLiveEvaluation: false
        ))
        let fixedLv = try XCTUnwrap(sigFixed.levels)
        let expectedFixedNetRR = (1.00 - (MarketClass.crypto.defaultRoundTripCostBps / 100.0)) / 0.50
        XCTAssertEqual(fixedLv.riskRewardRatio, 2.0, accuracy: 1e-6)
        XCTAssertEqual(try XCTUnwrap(fixedLv.netRiskRewardRatio), expectedFixedNetRR, accuracy: 1e-6)
        XCTAssertEqual(sigFixed.category, .strongSignal, "Option (A): .fixedPercent must remain gated verbatim on planned R:R")
        let rrGateFixed = try XCTUnwrap(sigFixed.strengthBreakdown?.gateMargins?.first(where: { $0.id == "risk_reward" }))
        XCTAssertEqual(rrGateFixed.label, "R:R")
        XCTAssertTrue(rrGateFixed.passed)
    }

    func testPullbackToZoneVsMarketBracketFillGeometryAndFriction() throws {
        let candles = makeCleanCandles(count: 40, basePrice: 100.0, atrUnit: 2.0, endingClose: 104.0)
        // Unmitigated bullish FVG sitting 0.6 ATR behind close=104.0: [102.0, 102.8] (dist = 1.2 in [0.5, 2.5])
        let bullFVG = FairValueGap(direction: .long, top: 102.8, bottom: 102.0, formedAtIndex: 34, mitigatedAtIndex: nil)
        let longICT = makeEmptyICT(bias: .long, fvgs: [bullFVG])

        let lvPullback = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: candles, ict: longICT, htfICT: nil, atr: 2.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .crypto,
            entryMode: .pullbackToZone, roundTripCostBps: 20.0
        ))
        let lvMarket = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: candles, ict: longICT, htfICT: nil, atr: 2.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .crypto,
            entryMode: .marketBracket, roundTripCostBps: 20.0
        ))

        // Long pullback anchors passive limit fill to near zone edge (`entryHigh`)
        XCTAssertEqual(lvPullback.entryHigh, 102.8, accuracy: 1e-9)
        XCTAssertEqual(lvPullback.entryMid, lvPullback.entryHigh, accuracy: 1e-9)
        XCTAssertLessThan(lvPullback.entryMid, candles.last!.close)
        // Market bracket anchors at midpoint
        XCTAssertEqual(lvMarket.entryMid, (lvMarket.entryLow + lvMarket.entryHigh) * 0.5, accuracy: 1e-9)
        // Verify passive pullback friction drag (`0.70x`) vs aggressive market friction (`1.00x`)
        let pbRisk = abs(lvPullback.entryMid - lvPullback.stopLoss)
        let pbExpectedDrag = (lvPullback.entryMid * (20.0 * 0.70 / 10_000.0)) / pbRisk
        XCTAssertEqual(lvPullback.riskRewardRatio - (lvPullback.netRiskRewardRatio ?? 0.0), pbExpectedDrag, accuracy: 1e-6)
        XCTAssertLessThanOrEqual(
            EntryFillPolicy.roundTripCostR(entryPrice: lvPullback.entryMid, stopLoss: lvPullback.stopLoss, roundTripCostBps: 20.0),
            0.125 + 1e-6
        )

        // Mirror Short: unmitigated bearish OB sitting 0.6 ATR above close=104.0: [105.2, 106.0]
        let bearOB = OrderBlock(direction: .short, top: 106.0, bottom: 105.2, originBarIndex: 32, validFromIndex: 34, mitigatedAtIndex: nil)
        let shortICT = makeEmptyICT(bias: .short, orderBlocks: [bearOB])
        let lvShortPullback = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .short, candles: candles, ict: shortICT, htfICT: nil, atr: 2.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .crypto,
            entryMode: .pullbackToZone, roundTripCostBps: 20.0
        ))
        XCTAssertEqual(lvShortPullback.entryLow, 105.2, accuracy: 1e-9)
        XCTAssertEqual(lvShortPullback.entryMid, lvShortPullback.entryLow, accuracy: 1e-9)
        XCTAssertGreaterThan(lvShortPullback.entryMid, candles.last!.close)
    }

    func testRegimeAwareTP1AndTP2TargetingForMeanRevertingVsHighEfficiencyTrending() throws {
        let candles = makeCleanCandles(count: 40, basePrice: 100.0, atrUnit: 1.0, endingClose: 100.0)
        let nowEpoch = candles.last!.closeTimeEpochSeconds
        let swingLow = SwingPivot(index: 30, confirmedAtIndex: 32, price: 99.0, isHigh: false)
        // Dealing range [97.0, 104.4], EQ = 102.85 (sits cleanly above 2.0R min target)
        // Plus intact external PDH pool at 105.6 and HTF intact swing high at 106.0 (inside 5.25R trending ceiling ~106.25)
        let entryICT = makeEmptyICT(
            bias: .long,
            eq: 102.85,
            rangeLow: 97.0,
            rangeHigh: 104.4,
            zone: .discount,
            intactHighs: [SwingPivot(index: 20, confirmedAtIndex: 22, price: 103.6, isHigh: true)],
            intactLows: [swingLow],
            pools: [
                LiquidityPoolLevel(id: "pdh-ext", kind: .pdh, price: 105.6, bandLow: 105.5, bandHigh: 105.7, formedAtBarIndex: 10, formedAtEpochSeconds: nowEpoch - 50_000)
            ]
        )
        let htfICT = makeEmptyICT(
            bias: .long,
            intactHighs: [SwingPivot(index: 12, confirmedAtIndex: 14, price: 106.0, isHigh: true)]
        )

        let lvMeanRev = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: candles, ict: entryICT, htfICT: htfICT, atr: 1.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .forex,
            regimeAssessment: makeRegime(.meanReverting, er: 0.22)
        ))
        let lvHighEffTrend = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: candles, ict: entryICT, htfICT: htfICT, atr: 1.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .forex,
            regimeAssessment: makeRegime(.trending, er: 0.65)
        ))

        XCTAssertEqual(lvMeanRev.tp1, 102.85, accuracy: 0.05, ".meanReverting TP1 should target equilibriumPrice when inside valid window")
        XCTAssertLessThanOrEqual(lvMeanRev.tp2, 104.4 + 1e-6, ".meanReverting TP2 must respect dealingRangeHigh cap")
        XCTAssertGreaterThan(lvHighEffTrend.tp2, lvMeanRev.tp2 + 1.0, "High-efficiency .trending (ER >= 0.45) must stretch TP2 toward external pool / HTF swing")
        XCTAssertEqual(lvHighEffTrend.tp2, 106.0, accuracy: 0.05, "High-efficiency .trending TP2 should prioritize intact external PDH/HTF swing target")

        // Mirror Short check
        let shortSwingHigh = SwingPivot(index: 30, confirmedAtIndex: 32, price: 101.0, isHigh: true)
        let shortEntryICT = makeEmptyICT(
            bias: .short,
            eq: 97.15,
            rangeLow: 95.6,
            rangeHigh: 103.0,
            zone: .premium,
            intactHighs: [shortSwingHigh],
            intactLows: [SwingPivot(index: 20, confirmedAtIndex: 22, price: 96.4, isHigh: false)],
            pools: [
                LiquidityPoolLevel(id: "pdl-ext", kind: .pdl, price: 94.4, bandLow: 94.3, bandHigh: 94.5, formedAtBarIndex: 10, formedAtEpochSeconds: nowEpoch - 50_000)
            ]
        )
        let shortHTFICT = makeEmptyICT(
            bias: .short,
            intactLows: [SwingPivot(index: 12, confirmedAtIndex: 14, price: 94.0, isHigh: false)]
        )
        let lvShortMR = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .short, candles: candles, ict: shortEntryICT, htfICT: shortHTFICT, atr: 1.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .forex,
            regimeAssessment: makeRegime(.meanReverting, er: 0.20)
        ))
        let lvShortTrend = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .short, candles: candles, ict: shortEntryICT, htfICT: shortHTFICT, atr: 1.0,
            minimumRiskReward: 2.0, mode: .structureATR, timeframe: .h1, marketClass: .forex,
            regimeAssessment: makeRegime(.trending, er: 0.65)
        ))
        XCTAssertEqual(lvShortMR.tp1, 97.15, accuracy: 0.05)
        XCTAssertGreaterThanOrEqual(lvShortMR.tp2, 95.6 - 1e-6)
        XCTAssertLessThan(lvShortTrend.tp2, lvShortMR.tp2 - 1.0)
        XCTAssertEqual(lvShortTrend.tp2, 94.0, accuracy: 0.05)
    }

    func testMultiAssetScaleStrictValidLevelOrdering() throws {
        let matrix: [(symbol: String, marketClass: MarketClass, price: Double, atr: Double)] = [
            ("PEPE/USDT", .crypto, 0.00000845, 0.00000018),
            ("BTC/USDT", .crypto, 96_420.0, 620.0),
            ("EUR/USD", .forex, 1.08420, 0.00220),
            ("XAU/USD", .metals, 2_685.50, 11.50),
            ("AAPL", .stocks, 228.40, 2.40)
        ]

        for item in matrix {
            let candles = makeCleanCandles(count: 35, basePrice: item.price, atrUnit: item.atr, endingClose: item.price)
            let nowEpoch = candles.last!.closeTimeEpochSeconds
            let bullFVG = FairValueGap(
                direction: .long,
                top: item.price - item.atr * 0.55,
                bottom: item.price - item.atr * 0.95,
                formedAtIndex: 30,
                mitigatedAtIndex: nil
            )
            let bearFVG = FairValueGap(
                direction: .short,
                top: item.price + item.atr * 0.95,
                bottom: item.price + item.atr * 0.55,
                formedAtIndex: 30,
                mitigatedAtIndex: nil
            )
            let ict = makeEmptyICT(
                bias: .long,
                eq: item.price,
                rangeLow: item.price - item.atr * 5.0,
                rangeHigh: item.price + item.atr * 5.0,
                fvgs: [bullFVG, bearFVG]
            )

            for dir in [TradeDirection.long, .short] {
                for mode in [TradeLevelMode.structureATR, .fixedPercent] {
                    for entryMode in [EntryMode.marketBracket, .pullbackToZone] {
                        for reg in [makeRegime(.meanReverting, er: 0.20), makeRegime(.trending, er: 0.62)] {
                            let lv = try XCTUnwrap(TradeLevelCalculator.calculate(
                                direction: dir,
                                candles: candles,
                                ict: ict,
                                htfICT: nil,
                                atr: item.atr,
                                minimumRiskReward: 2.0,
                                mode: mode,
                                timeframe: .h1,
                                marketClass: item.marketClass,
                                entryMode: entryMode,
                                regimeAssessment: reg
                            ), "Expected valid levels for \(item.symbol) \(dir) \(mode) \(entryMode)")

                            let netRR = try XCTUnwrap(lv.netRiskRewardRatio, "netRiskRewardRatio must be populated for \(item.symbol)")
                            XCTAssertTrue(lv.riskRewardRatio.isFinite && netRR.isFinite)
                            XCTAssertGreaterThanOrEqual(netRR, 0.0)
                            XCTAssertLessThanOrEqual(netRR, lv.riskRewardRatio + 1e-12)
                            if dir == .long {
                                XCTAssertGreaterThan(lv.stopLoss, 0.0)
                                XCTAssertLessThan(lv.stopLoss, lv.entryLow)
                                XCTAssertLessThanOrEqual(lv.entryLow, lv.entryMid)
                                XCTAssertLessThanOrEqual(lv.entryMid, lv.entryHigh)
                                XCTAssertLessThan(lv.entryHigh, lv.tp1)
                                XCTAssertLessThan(lv.tp1, lv.tp2)
                            } else {
                                XCTAssertGreaterThan(lv.tp2, 0.0)
                                XCTAssertLessThan(lv.tp2, lv.tp1)
                                XCTAssertLessThan(lv.tp1, lv.entryLow)
                                XCTAssertLessThanOrEqual(lv.entryLow, lv.entryMid)
                                XCTAssertLessThanOrEqual(lv.entryMid, lv.entryHigh)
                                XCTAssertLessThan(lv.entryHigh, lv.stopLoss)
                            }
                            if mode == .structureATR {
                                let costR = EntryFillPolicy.roundTripCostR(
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    roundTripCostBps: item.marketClass.defaultRoundTripCostBps
                                )
                                XCTAssertLessThanOrEqual(costR, 0.125 + 1e-5, "SL micro-floor must cap roundTripCostR <= 0.125R for \(item.symbol)")
                            }
                        }
                    }
                }

                // Trap synthesis path across every asset scale
                let trap = BehavioralTrap(
                    id: "trap-\(item.symbol)-\(dir.rawValue)",
                    symbol: item.symbol,
                    direction: dir == .long ? .bearTrap : .bullTrap,
                    triggerKind: .liquiditySwingSweep,
                    level: item.price,
                    extremePrice: dir == .long ? (item.price - item.atr * 0.9) : (item.price + item.atr * 0.9),
                    triggerBarIndex: candles.count - 1,
                    triggerEpochSeconds: nowEpoch,
                    state: .returned,
                    expiresAtEpochSeconds: nowEpoch + 14_400.0,
                    pierceATRMultiple: 0.9,
                    rvolMultiple: 2.5,
                    detail: "Sweep"
                )
                let synth = try XCTUnwrap(TradeLevelCalculator.synthesizeTrapLevels(
                    trap: trap, candles: candles, atr: item.atr, marketClass: item.marketClass, timeframe: .h1
                ))
                let synthNet = try XCTUnwrap(synth.netRiskRewardRatio)
                XCTAssertGreaterThanOrEqual(synthNet, 0.0)
                XCTAssertLessThanOrEqual(synthNet, synth.riskRewardRatio + 1e-12)
                if dir == .long {
                    XCTAssertLessThan(synth.stopLoss, synth.entryLow)
                    XCTAssertLessThan(synth.entryHigh, synth.tp1)
                    XCTAssertLessThan(synth.tp1, synth.tp2)
                } else {
                    XCTAssertLessThan(synth.tp2, synth.tp1)
                    XCTAssertLessThan(synth.tp1, synth.entryLow)
                    XCTAssertLessThan(synth.entryHigh, synth.stopLoss)
                }
            }
        }
    }

    // MARK: - (e) MarketRegimeClassifier Multi-Bar Hysteresis & Immediate Crisis Fast Trip

    func testMarketRegimeHysteresisEliminatesBoundaryFlickerWhileCrisisTripsInOneBar() {
        // 1. ER boundary hysteresis: start in clean mean-reversion (ER ≈ 0.0), nudge 1 bar into [0.34, 0.48),
        // then step back -> must stay .meanReverting (zero 1-bar flicker!). Then sustain 2 consecutive bars >= 0.34 -> enters .trending.
        // Once in .trending, a 1-bar dip into [0.20, 0.28) stays .trending; 2 consecutive bars < 0.28 exits back to .meanReverting.
        var erBars: [Candle] = []
        let baseTs = Self.nySessionMondayUTC - 100.0 * 3_600.0
        // Bars 0...20: alternating ±1.0 around 100.0 (step=1.0, 20-bar pathLength=20.0, ER ≈ 0.0 -> .meanReverting)
        var closes: [Double] = []
        for i in 0...20 {
            closes.append(i % 2 == 0 ? 100.0 : 101.0)
        }
        // Create 1-bar ER pop into ~0.36 (< 0.48) on bar 21 (delta = +7.5? Wait: keep TR < 2.6x ATR to avoid highVol!)
        // Instead, ramp gradually from bar 21 so each bar step is small (<= 1.0, constant TR = 1.6) while 20-bar ER crosses 0.34 gently!
        var cur = closes.last!
        // Phase A: gentle upward drift (alternating +1.1 / -0.3 -> net +0.8 per 2 bars) until 1st bar reaches ER in [0.34, 0.47)
        func buildCandles(from closeSeries: [Double]) -> [Candle] {
            var out: [Candle] = []
            out.reserveCapacity(closeSeries.count)
            for idx in 0..<closeSeries.count {
                let c = closeSeries[idx]
                let o = idx == 0 ? c : closeSeries[idx - 1]
                let hi = max(o, c) + 0.35
                let lo = min(o, c) - 0.35
                out.append(makeBar(openTime: baseTs + Double(idx) * 3_600.0, open: o, high: hi, low: lo, close: c))
            }
            return out
        }

        var firstCrossIndex: Int? = nil
        for stepIdx in 0..<25 {
            let delta: Double = (stepIdx % 2 == 0) ? 1.0 : -0.25
            cur += delta
            closes.append(cur)
            let assessment = MarketRegimeClassifier.classify(candles: buildCandles(from: closes), marketClass: .crypto, timeframe: .h1)
            if firstCrossIndex == nil && assessment.efficiencyRatio >= 0.34 && assessment.efficiencyRatio < 0.48 {
                firstCrossIndex = closes.count - 1
                XCTAssertEqual(
                    assessment.regime,
                    .meanReverting,
                    "Single bar entering [0.34, 0.48) ER band must NOT flicker into .trending (ER=\(assessment.efficiencyRatio))"
                )
                break
            }
        }
        XCTAssertNotNil(firstCrossIndex, "Expected deterministic first crossing into [0.34, 0.48) ER band")

        // Next bar continues upward -> 2nd consecutive bar with ER >= 0.34 must transition cleanly to .trending!
        cur += 0.90
        closes.append(cur)
        let enteredTrend = MarketRegimeClassifier.classify(candles: buildCandles(from: closes), marketClass: .crypto, timeframe: .h1)
        XCTAssertGreaterThanOrEqual(enteredTrend.efficiencyRatio, 0.34)
        XCTAssertEqual(enteredTrend.regime, .trending, "Two consecutive bars with ER >= 0.34 must enter .trending")

        // Now oscillate slightly downward until 1st bar dips into [0.20, 0.28): must REMAIN .trending (hysteresis hold!)
        var firstDipIndex: Int? = nil
        for stepIdx in 0..<30 {
            let delta: Double = (stepIdx % 2 == 0) ? -0.85 : 0.25
            cur += delta
            closes.append(cur)
            let assessment = MarketRegimeClassifier.classify(candles: buildCandles(from: closes), marketClass: .crypto, timeframe: .h1)
            if firstDipIndex == nil && assessment.efficiencyRatio < 0.28 && assessment.efficiencyRatio >= 0.20 {
                firstDipIndex = closes.count - 1
                XCTAssertEqual(
                    assessment.regime,
                    .trending,
                    "Single bar dipping into [0.20, 0.28) ER band must hold .trending without flickering (ER=\(assessment.efficiencyRatio))"
                )
                break
            }
        }
        XCTAssertNotNil(firstDipIndex, "Expected deterministic 1-bar dip into [0.20, 0.28) ER hysteresis band")

        // Next bar stays below 0.28 -> 2nd consecutive bar < 0.28 must exit cleanly back to .meanReverting
        cur -= 0.45
        closes.append(cur)
        let exitedTrend = MarketRegimeClassifier.classify(candles: buildCandles(from: closes), marketClass: .crypto, timeframe: .h1)
        XCTAssertLessThan(exitedTrend.efficiencyRatio, 0.28)
        XCTAssertEqual(exitedTrend.regime, .meanReverting, "Two consecutive bars with ER < 0.28 must exit .trending")

        erBars = buildCandles(from: closes)

        // 2. `.highVol` hysteresis: calm baseline bars + 1 moderate elevated bar (2.65x avg ATR, < 2.8x decisive surge) stays non-highVol;
        // a 2nd consecutive elevated bar enters `.highVol`!
        var hvBars: [Candle] = []
        for i in 0..<45 {
            let openTs = baseTs + Double(i) * 3_600.0
            let o = 100.0 + ((i % 2 == 0) ? 0.0 : 0.2)
            let c = 100.0 + ((i % 2 == 0) ? 0.2 : 0.0)
            // Stable true range = 1.0 (0.95..1.05 slight variance so stdATRPct > 0)
            let jitter = Double(i % 3) * 0.04
            hvBars.append(makeBar(openTime: openTs, open: o, high: max(o, c) + 0.40 + jitter, low: min(o, c) - 0.40, close: c))
        }
        let bar45Ts = baseTs + 45.0 * 3_600.0
        // Baseline meanATRPct ≈ 1.04%: TR=2.78 -> barTRMult ≈ 2.67 in [2.60, 2.80) -> 1 bar must NOT trip .highVol
        hvBars.append(makeBar(openTime: bar45Ts, open: 100.0, high: 101.44, low: 98.66, close: 100.1))
        let hvOneBar = MarketRegimeClassifier.classify(candles: hvBars, marketClass: .crypto, timeframe: .h1)
        XCTAssertNotEqual(hvOneBar.regime, .highVol, "Single borderline elevated-vol bar (2.6 <= barTRMult < 2.8) must NOT flicker into .highVol")
        XCTAssertNotEqual(hvOneBar.regime, .crisis)

        // Bar 46: 2nd consecutive elevated bar (TR=2.82 -> barTRMult ≈ 2.68 in [2.60, 2.80)) -> enters .highVol!
        hvBars.append(makeBar(openTime: bar45Ts + 3_600.0, open: 100.1, high: 101.47, low: 98.65, close: 100.0))
        let hvTwoBars = MarketRegimeClassifier.classify(candles: hvBars, marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(hvTwoBars.regime, .highVol, "Two consecutive elevated volatility bars must enter .highVol")
        XCTAssertEqual(hvTwoBars.riskState, .nearLimit)

        // Bar 47: moderately elevated bar (TR=2.45 -> barTRMult ≈ 2.30 >= 2.20 exit threshold) -> holds .highVol!
        hvBars.append(makeBar(openTime: bar45Ts + 7_200.0, open: 100.0, high: 101.25, low: 98.80, close: 100.0))
        let hvHold = MarketRegimeClassifier.classify(candles: hvBars, marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(hvHold.regime, .highVol, "Hysteresis must hold .highVol until volatility cools below exit band")

        // 3. Immediate 1-bar `.crisis` fast trip (`riskState = .reduce`) from calm state on crash shock, blowoff shock, and >= 4.2x TR spike
        let calmTail = erBars.last!
        let crashBar = makeBar(
            openTime: calmTail.closeTimeEpochSeconds,
            open: calmTail.close,
            high: calmTail.close * 1.005,
            low: calmTail.close * 0.85,
            close: calmTail.close * 0.86
        )
        let crisisCrash = MarketRegimeClassifier.classify(candles: erBars + [crashBar], marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(crisisCrash.regime, .crisis)
        XCTAssertEqual(crisisCrash.riskState, .reduce)

        let blowoffBar = makeBar(
            openTime: calmTail.closeTimeEpochSeconds,
            open: calmTail.close,
            high: calmTail.close * 1.15,
            low: calmTail.close * 0.995,
            close: calmTail.close * 1.14
        )
        let crisisBlowoff = MarketRegimeClassifier.classify(candles: erBars + [blowoffBar], marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(crisisBlowoff.regime, .crisis)
        XCTAssertEqual(crisisBlowoff.riskState, .reduce)

        // Pure TR spike >= 4.2x without large drawdown (forex 4.5x wick bar)
        let calmForexTail = hvBars[44]
        let trSpikeBar = makeBar(
            openTime: calmForexTail.closeTimeEpochSeconds,
            open: 100.1,
            high: 102.6,
            low: 97.6,
            close: 100.2
        )
        let crisisTRSpike = MarketRegimeClassifier.classify(candles: Array(hvBars[0...44]) + [trSpikeBar], marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(crisisTRSpike.regime, .crisis)
        XCTAssertEqual(crisisTRSpike.riskState, .reduce)
    }

    // MARK: - (f) WalkForwardReplayEngine Exposure-Adjusted Ratios, t-Stat, & Zero-NaN Edge Cases

    func testWalkForwardReplayMetricsEdgeCasesAndCodableBackwardCompat() throws {
        // 1. barsPerYear verification across market classes & timeframes
        XCTAssertEqual(WalkForwardReplayEngine.barsPerYear(for: .h1, marketClass: .crypto), 8_760.0)
        XCTAssertEqual(WalkForwardReplayEngine.barsPerYear(for: .d1, marketClass: .crypto), 365.0)
        XCTAssertEqual(WalkForwardReplayEngine.barsPerYear(for: .h1, marketClass: .stocks), 1_638.0)
        XCTAssertEqual(WalkForwardReplayEngine.barsPerYear(for: .h1, marketClass: .indices, isCashEquityETF: true), 1_638.0)
        XCTAssertEqual(WalkForwardReplayEngine.barsPerYear(for: .h1, marketClass: .forex), 6_048.0)

        // 2. sampleConfidenceLabel across every branch
        XCTAssertNil(WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 0, expectancyTStat: nil))
        XCTAssertEqual(WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 7, expectancyTStat: 3.1), "Low sample (n=7)")
        XCTAssertEqual(WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 22, expectancyTStat: 2.5), "Moderate sample (n=22)")
        XCTAssertEqual(
            WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 35, expectancyTStat: 2.45),
            "Statistically meaningful (t=2.45, n=35)"
        )
        XCTAssertEqual(
            WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 35, expectancyTStat: 1.15),
            "Inconclusive edge (n=35)"
        )
        XCTAssertEqual(
            WalkForwardReplayEngine.sampleConfidenceLabel(sampleCount: 35, expectancyTStat: nil),
            "Inconclusive edge (n=35)"
        )

        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!

        // 3. Flat zero-variance / 0-trade series -> zero NaN/Inf, exposureFraction == 0.0
        var flatBars: [Candle] = []
        let start = Self.nySessionMondayUTC - 120.0 * 3_600.0
        for i in 0..<80 {
            let ts = start + Double(i) * 3_600.0
            flatBars.append(makeBar(openTime: ts, open: 50_000.0, high: 50_010.0, low: 49_990.0, close: 50_000.0, volume: 100.0))
        }
        let flatReport = WalkForwardReplayEngine.run(
            asset: btc, entryCandles: flatBars, timeframe: .h1, warmupBars: 45
        )
        XCTAssertEqual(flatReport.strongSignalsEmitted, 0)
        XCTAssertEqual(flatReport.exposureFraction ?? -1, 0.0, accuracy: 1e-9)
        XCTAssertNil(flatReport.sharpeRatio)
        XCTAssertNil(flatReport.sortinoRatio)
        XCTAssertNil(flatReport.expectancyTStat)
        XCTAssertNil(flatReport.profitFactor)
        XCTAssertNil(flatReport.sampleConfidenceLabel)
        XCTAssertTrue(flatReport.strategyNetReturnPercent.isFinite)
        XCTAssertTrue(flatReport.maxDrawdownPercent.isFinite)

        // 4. Short warmup-insufficient series -> 0 bars evaluated, exposureFraction == nil
        let shortReport = WalkForwardReplayEngine.run(
            asset: btc, entryCandles: Array(flatBars.prefix(30)), timeframe: .h1, warmupBars: 45
        )
        XCTAssertEqual(shortReport.barsEvaluated, 0)
        XCTAssertNil(shortReport.exposureFraction)
        XCTAssertNil(shortReport.sharpeRatio)
        XCTAssertNil(shortReport.sortinoRatio)

        // 5. Rich multi-cycle replay + exposure-dilution test (appending idle flat bars lowers exposureFraction & dilutes annualized Sharpe)
        var multiCycle: [Candle] = []
        let pattern: [(o: Double, c: Double, h: Double, l: Double, vol: Double)] = [
            (0.0,  0.8,  1.1, -0.1, 1.0),
            (0.8,  1.7,  2.0,  0.7, 1.0),
            (1.7,  2.2,  2.55, 1.6, 1.0),
            (2.2,  1.5,  2.3,  1.4, 1.0),
            (1.5,  0.7,  1.6,  0.6, 1.0),
            (0.7,  0.0,  0.8, -0.6, 1.0),
            (0.0,  0.7,  0.9, -0.2, 1.0),
            (0.7,  0.0,  0.85,-0.1, 1.0),
            (0.0,  2.70, 2.85,-0.25, 3.0),
            (2.70, 3.3,  3.5,  2.6, 1.0),
            (3.3,  3.7,  3.9,  3.2, 1.0),
            (3.7,  3.5,  3.8,  3.4, 1.0)
        ]
        for i in 0..<180 {
            let cyc = i / 12
            let m = i % 12
            let bp = 50_000.0 + Double(cyc) * 350.0
            let p = pattern[m]
            let openTs = start + Double(i) * 3_600.0
            multiCycle.append(makeBar(
                openTime: openTs,
                open: bp + p.o * 110.0,
                high: bp + p.h * 110.0,
                low: bp + p.l * 110.0,
                close: bp + p.c * 110.0,
                volume: 400.0 * p.vol
            ))
        }

        let replayCfg = EngineConfig(
            minimumConfidencePercent: 52.0,
            minimumRiskReward: 1.0,
            signalCooldownSeconds: 0.0
        )
        let activeReport = WalkForwardReplayEngine.run(
            asset: btc, entryCandles: multiCycle, timeframe: .h1, config: replayCfg, warmupBars: 45
        )
        let activeExp = try XCTUnwrap(activeReport.exposureFraction)
        XCTAssertGreaterThanOrEqual(activeReport.strongSignalsEmitted, 2, "Multi-cycle fixture must emit >= 2 strong signals")
        XCTAssertGreaterThanOrEqual(activeReport.calibration.resolvedSignals, 2, "Multi-cycle fixture must resolve >= 2 filled trades")
        XCTAssertGreaterThan(activeExp, 0.0, "Active trades must yield strictly positive exposureFraction")
        XCTAssertLessThanOrEqual(activeExp, 1.0)
        XCTAssertNotNil(activeReport.sampleConfidenceLabel)
        let activeSharpe = try XCTUnwrap(activeReport.sharpeRatio, "Multi-trade replay must produce finite exposure-adjusted Sharpe")
        XCTAssertTrue(activeSharpe.isFinite)
        if let so = activeReport.sortinoRatio { XCTAssertTrue(so.isFinite) }
        if let t = activeReport.expectancyTStat { XCTAssertTrue(t.isFinite) }

        // If 0 losses in winning streak, verify Sortino & Profit Factor safely stay nil (zero NaN/Inf)
        if activeReport.calibration.slHits == 0 {
            XCTAssertNil(activeReport.profitFactor)
            XCTAssertNil(activeReport.sortinoRatio)
        }

        // Appending 180 dead-flat cash bars strictly dilutes exposureFraction AND bar-level annualized Sharpe
        let lastClose = multiCycle.last!.close
        let lastEnd = multiCycle.last!.closeTimeEpochSeconds
        var diluted = multiCycle
        for k in 0..<180 {
            let ts = lastEnd + Double(k) * 3_600.0
            diluted.append(makeBar(openTime: ts, open: lastClose, high: lastClose + 1.0, low: lastClose - 1.0, close: lastClose, volume: 100.0))
        }
        let dilutedReport = WalkForwardReplayEngine.run(
            asset: btc, entryCandles: diluted, timeframe: .h1, config: replayCfg, warmupBars: 45
        )
        let dilutedExp = try XCTUnwrap(dilutedReport.exposureFraction)
        let dilutedSharpe = try XCTUnwrap(dilutedReport.sharpeRatio)
        XCTAssertLessThan(dilutedExp, activeExp, "Adding idle cash bars must dilute exposureFraction")
        if abs(activeSharpe) > 1e-6 {
            XCTAssertLessThan(abs(dilutedSharpe), abs(activeSharpe), "Exposure-adjusted bar-level Sharpe must dilute when idle cash bars are appended")
        }

        // Single-trade run: slice right after the first resolved trade's exit so resolvedSignals == 1
        if let firstResolvedExit = activeReport.trades.first(where: {
            ($0.status == .hitTP1 || $0.status == .hitTP2 || $0.status == .hitSL) && $0.exitEpochSeconds != nil
        })?.exitEpochSeconds {
            let oneTradeBars = multiCycle.filter { $0.closeTimeEpochSeconds <= firstResolvedExit }
            if oneTradeBars.count > 50 {
                let oneTradeReport = WalkForwardReplayEngine.run(
                    asset: btc, entryCandles: oneTradeBars, timeframe: .h1, config: replayCfg, warmupBars: 45
                )
                if oneTradeReport.calibration.resolvedSignals == 1 {
                    XCTAssertNil(oneTradeReport.sharpeRatio, "1-trade run must return nil Sharpe (zero NaN/Inf)")
                    XCTAssertNil(oneTradeReport.sortinoRatio, "1-trade run must return nil Sortino (zero NaN/Inf)")
                    XCTAssertNil(oneTradeReport.expectancyTStat, "1-trade run must return nil t-stat")
                    XCTAssertEqual(oneTradeReport.sampleConfidenceLabel, "Low sample (n=1)")
                }
            }
        }

        // 6. Backward-compatible Codable decoding (legacy JSON missing expectancyTStat, exposureFraction, sampleConfidenceLabel)
        let encoded = try JSONEncoder().encode(activeReport)
        var rawDict = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        rawDict.removeValue(forKey: "expectancyTStat")
        rawDict.removeValue(forKey: "exposureFraction")
        rawDict.removeValue(forKey: "sampleConfidenceLabel")
        let legacyData = try JSONSerialization.data(withJSONObject: rawDict)
        let decodedLegacy = try JSONDecoder().decode(WalkForwardReplayReport.self, from: legacyData)
        XCTAssertNil(decodedLegacy.expectancyTStat)
        XCTAssertNil(decodedLegacy.exposureFraction)
        XCTAssertNil(decodedLegacy.sampleConfidenceLabel)
        XCTAssertEqual(decodedLegacy.symbol, activeReport.symbol)

        // Sanitizing init rejects non-finite & out-of-range inputs
        let sanitizedReport = WalkForwardReplayReport(
            symbol: "BTC/USDT",
            timeframe: .h1,
            barsEvaluated: 100,
            strongSignalsEmitted: 2,
            trapsDetected: 0,
            strategyNetReturnPercent: .nan,
            buyAndHoldReturnPercent: .infinity,
            maxDrawdownPercent: 150.0,
            calibration: PassiveOutcomeEvaluator.summarize(records: []),
            roundTripCostBps: -5.0,
            profitFactor: .infinity,
            sharpeRatio: .nan,
            sortinoRatio: -.infinity,
            expectancyTStat: .nan,
            exposureFraction: 1.5,
            sampleConfidenceLabel: "Low sample (n=2)"
        )
        XCTAssertEqual(sanitizedReport.strategyNetReturnPercent, 0.0)
        XCTAssertEqual(sanitizedReport.buyAndHoldReturnPercent, 0.0)
        XCTAssertEqual(sanitizedReport.maxDrawdownPercent, 100.0)
        XCTAssertEqual(sanitizedReport.roundTripCostBps, 0.0)
        XCTAssertNil(sanitizedReport.profitFactor)
        XCTAssertNil(sanitizedReport.sharpeRatio)
        XCTAssertNil(sanitizedReport.sortinoRatio)
        XCTAssertNil(sanitizedReport.expectancyTStat)
        XCTAssertEqual(sanitizedReport.exposureFraction, 1.0)
    }

    // MARK: - (g) ExecutionForensicsAnalyzer 3-Way Loss Separation & Backward-Compat Codable

    private func makeTrackedTrade(
        id: String,
        status: JournalTradeStatus,
        realizedR: Double?,
        mfeR: Double?,
        maeR: Double?,
        touchedByLiveTick: Bool = false,
        isLookaheadQuarantined: Bool = false
    ) -> TrackedJournalTrade {
        TrackedJournalTrade(
            id: id,
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: status,
            score: 78.0,
            signalBarTimestamp: Self.nySessionMondayUTC,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.0,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 107.0,
            currentPrice: 100.0,
            realizedR: realizedR,
            isWinLocked: status.isCountedWin,
            createdAt: Self.nySessionMondayUTC + 3_600.0,
            filledAt: Self.nySessionMondayUTC + 7_200.0,
            closedAt: Self.nySessionMondayUTC + 18_000.0,
            isLookaheadQuarantined: isLookaheadQuarantined,
            forensics: JournalForensicsPayload(
                mfeR: mfeR,
                maeR: maeR,
                barsHeld: 4,
                touchedByLiveTick: touchedByLiveTick
            )
        )
    }

    func testExecutionForensicsThreeWayLossSeparationAndCodableBackwardCompat() throws {
        // 1. Exact boundary checks on classifyLossExcursion
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: nil, maeR: nil), .noExcursionData)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: nil, maeR: -1.0), .cleanExecution)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 1.00, maeR: -1.0), .gaveBackOneR)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 1.45, maeR: -1.0), .gaveBackOneR)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.99, maeR: -1.0), .tightStopWhipsaw)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.50, maeR: -1.0), .tightStopWhipsaw)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.49, maeR: -1.0), .cleanExecution)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.25, maeR: -1.0), .cleanExecution)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.24, maeR: -1.0), .immediateAdverseStop)
        XCTAssertEqual(ExecutionForensicsAnalyzer.classifyLossExcursion(mfeR: 0.0, maeR: -1.0), .immediateAdverseStop)
        XCTAssertEqual(StopTightnessCategory.immediateAdverseStop.displayLabel, "Immediate Adverse Stop")

        // 2. Per-trade & aggregate 3-way loss split
        let winClean = makeTrackedTrade(id: "w1", status: .winTP1, realizedR: 2.0, mfeR: 2.2, maeR: -0.2)
        let lossGiveback = makeTrackedTrade(id: "l1", status: .loss, realizedR: -1.0, mfeR: 1.25, maeR: -1.0)
        let lossWhipsaw = makeTrackedTrade(id: "l2", status: .loss, realizedR: -1.0, mfeR: 0.72, maeR: -1.0)
        let lossImmediate = makeTrackedTrade(id: "l3", status: .loss, realizedR: -1.0, mfeR: 0.12, maeR: -1.0)
        let lossCleanBand = makeTrackedTrade(id: "l4", status: .loss, realizedR: -1.0, mfeR: 0.35, maeR: -1.0)
        let breakevenGiveback = makeTrackedTrade(id: "be1", status: .expired, realizedR: 0.0, mfeR: 1.15, maeR: -0.2)
        let liveTickExcluded = makeTrackedTrade(id: "lt1", status: .loss, realizedR: -1.0, mfeR: 0.05, maeR: -1.0, touchedByLiveTick: true)
        let quarantinedExcluded = makeTrackedTrade(id: "q1", status: .loss, realizedR: -1.0, mfeR: 0.05, maeR: -1.0, isLookaheadQuarantined: true)

        let evalGiveback = ExecutionForensicsAnalyzer.evaluate(trade: lossGiveback)
        XCTAssertEqual(evalGiveback.stopTightnessFlag, .gaveBackOneR)
        XCTAssertTrue(evalGiveback.hitHalfRBeforeLoss)
        XCTAssertTrue(evalGiveback.hitOneRBeforeLoss)
        XCTAssertFalse(evalGiveback.immediateAdverseStopBeforeQuarterR)

        let evalWhipsaw = ExecutionForensicsAnalyzer.evaluate(trade: lossWhipsaw)
        XCTAssertEqual(evalWhipsaw.stopTightnessFlag, .tightStopWhipsaw)
        XCTAssertTrue(evalWhipsaw.hitHalfRBeforeLoss)
        XCTAssertFalse(evalWhipsaw.hitOneRBeforeLoss)
        XCTAssertFalse(evalWhipsaw.immediateAdverseStopBeforeQuarterR)

        let evalImmediate = ExecutionForensicsAnalyzer.evaluate(trade: lossImmediate)
        XCTAssertEqual(evalImmediate.stopTightnessFlag, .immediateAdverseStop)
        XCTAssertFalse(evalImmediate.hitHalfRBeforeLoss)
        XCTAssertFalse(evalImmediate.hitOneRBeforeLoss)
        XCTAssertTrue(evalImmediate.immediateAdverseStopBeforeQuarterR)

        let evalCleanLoss = ExecutionForensicsAnalyzer.evaluate(trade: lossCleanBand)
        XCTAssertEqual(evalCleanLoss.stopTightnessFlag, .cleanExecution)
        XCTAssertFalse(evalCleanLoss.immediateAdverseStopBeforeQuarterR)

        let evalBE = ExecutionForensicsAnalyzer.evaluate(trade: breakevenGiveback)
        XCTAssertEqual(evalBE.stopTightnessFlag, .gaveBackOneR)

        let report = ExecutionForensicsAnalyzer.analyze(
            entries: [winClean, lossGiveback, lossWhipsaw, lossImmediate, lossCleanBand, breakevenGiveback, liveTickExcluded, quarantinedExcluded],
            section: .strongSignals,
            includeLiveTicks: false
        )
        XCTAssertEqual(report.totalEvaluated, 5)
        XCTAssertEqual(report.winCount, 1)
        XCTAssertEqual(report.lossCount, 4)
        XCTAssertEqual(report.excludedLiveTickCount, 1)
        XCTAssertEqual(report.excludedQuarantinedCount, 1)
        XCTAssertEqual(report.lossesReachingHalfRCount, 2, "Cumulative >=0.5R counter must remain intact")
        XCTAssertEqual(report.lossesReachingOneRCount, 1)
        XCTAssertEqual(report.tightStopWhipsawCount, 1, "Strict 0.50..<1.00R whipsaw counter")
        XCTAssertEqual(report.immediateAdverseStopCount, 1, "Strict <0.25R immediate adverse counter")
        XCTAssertEqual(report.lossesReachingHalfRPercent, 50.0, accuracy: 1e-6)
        XCTAssertEqual(report.lossesReachingOneRPercent, 25.0, accuracy: 1e-6)
        XCTAssertEqual(report.tightStopWhipsawPercent, 25.0, accuracy: 1e-6)
        XCTAssertEqual(report.immediateAdverseStopPercent, 25.0, accuracy: 1e-6)
        XCTAssertTrue(report.stopTightnessSummary.contains("1 whipsaw") || report.stopTightnessSummary.contains("whipsaw"))

        // Dominant immediate-adverse summary branch (>= 45%)
        let adverseReport = ExecutionForensicsAnalyzer.analyze(
            entries: [lossImmediate, makeTrackedTrade(id: "l5", status: .loss, realizedR: -1.0, mfeR: 0.08, maeR: -1.0)],
            section: .strongSignals
        )
        XCTAssertEqual(adverseReport.immediateAdverseStopCount, 2)
        XCTAssertEqual(adverseReport.immediateAdverseStopPercent, 100.0, accuracy: 1e-6)
        XCTAssertTrue(adverseReport.stopTightnessSummary.contains("stopped out immediately (<+0.25R MFE)"))

        // 3. Backward-compatible Codable decoding for TradeExecutionForensics & ExecutionForensicsReport
        let encodedTrade = try JSONEncoder().encode(evalImmediate)
        var tradeDict = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedTrade) as? [String: Any])
        tradeDict.removeValue(forKey: "immediateAdverseStopBeforeQuarterR")
        let decodedLegacyTrade = try JSONDecoder().decode(
            TradeExecutionForensics.self,
            from: try JSONSerialization.data(withJSONObject: tradeDict)
        )
        XCTAssertFalse(decodedLegacyTrade.immediateAdverseStopBeforeQuarterR)
        XCTAssertEqual(decodedLegacyTrade.stopTightnessFlag, .immediateAdverseStop)

        let encodedReport = try JSONEncoder().encode(report)
        var reportDict = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedReport) as? [String: Any])
        reportDict.removeValue(forKey: "tightStopWhipsawCount")
        reportDict.removeValue(forKey: "tightStopWhipsawPercent")
        reportDict.removeValue(forKey: "immediateAdverseStopCount")
        reportDict.removeValue(forKey: "immediateAdverseStopPercent")
        let decodedLegacyReport = try JSONDecoder().decode(
            ExecutionForensicsReport.self,
            from: try JSONSerialization.data(withJSONObject: reportDict)
        )
        XCTAssertEqual(decodedLegacyReport.tightStopWhipsawCount, 0)
        XCTAssertEqual(decodedLegacyReport.tightStopWhipsawPercent, 0.0)
        XCTAssertEqual(decodedLegacyReport.immediateAdverseStopCount, 0)
        XCTAssertEqual(decodedLegacyReport.immediateAdverseStopPercent, 0.0)
        XCTAssertEqual(decodedLegacyReport.lossesReachingOneRCount, 1)
    }
}
