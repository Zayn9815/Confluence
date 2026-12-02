import Foundation
import XCTest
@testable import SignalEngine

final class AccuracyAndFloorsTests: XCTestCase {

    func testProvenWinnersPresetIsSymmetricAndMultiPillar() {
        let preset = StrategyID.provenWinners
        XCTAssertTrue(preset.contains(.ictPremiumEq), "Fresh-install preset must include Premium EQ for shorts")
        XCTAssertTrue(preset.contains(.ictDiscountEq), "Fresh-install preset must include Discount EQ for longs")
        let pillars = Set(preset.map(\.pillar))
        XCTAssertGreaterThanOrEqual(pillars.count, 3, "Fresh-install preset must span >= 3 orthogonal pillars to prevent multi-pillar deadlock")
    }

    func testOrderlyDailyBullTrendDoesNotFalseTriggerCrisisRegime() {
        let base: TimeInterval = 1_760_000_000
        var candles: [Candle] = []
        var price = 100.0
        for i in 0..<45 {
            let open = price
            let close = open * 1.0065 // steady +0.65%/day -> ~17% over 24 days, completely orderly!
            let high = close * 1.003
            let low = open * 0.997
            candles.append(Candle(
                openTimeEpochSeconds: base + Double(i) * 86_400,
                closeTimeEpochSeconds: base + Double(i + 1) * 86_400,
                open: open, high: high, low: low, close: close,
                volume: 1_000, isClosed: true
            ))
            price = close
        }

        let regime = MarketRegimeClassifier.classify(candles: candles, marketClass: .stocks, timeframe: .d1)
        XCTAssertNotEqual(regime.regime, .crisis, "Orderly daily uptrend must NEVER trip crisis circuit breaker")
        XCTAssertEqual(regime.riskState, .safe)
    }

    func testOrderFlowStrongConflictIgnoresAlignedAbsorption() {
        let assessment = OrderFlowAssessment(
            timestampEpochSeconds: 1_760_000_000,
            venue: "Binance",
            isLiveWebSocket: true,
            spreadBps: 1.2,
            isLowLiquidity: false,
            obiWeighted: -0.25,
            micropriceBias: -0.10,
            cvdRatio: -0.45,
            tradeSampleCount: 40,
            divergence: .none,
            absorptionState: .bullishAbsorption, // aligned with LONG!
            nearestBidWall: nil,
            nearestAskWall: nil,
            longLiquidationRatio: 0,
            shortLiquidationRatio: 0,
            liquidationExhaustionDirection: .neutral,
            compositeScore: -0.23,
            alignment: .conflicting,
            confirmedWallBlocksTP1: false,
            summary: "Test",
            warningNote: "Mild OBI lean",
            opposingDivergence: false,
            opposingAbsorption: false
        )
        XCTAssertFalse(assessment.isStrongConflict, "Aligned bullish absorption must never cause a hard strong-conflict veto against a LONG")
    }

    func testSignalsBelowFiftyPercentAreNeverEmitted() {
        let base: TimeInterval = 1_760_000_000
        let asset = WatchlistDefaults.descriptor(for: "EUR/USD")!
        let bar = Candle(
            openTimeEpochSeconds: base - 3_600,
            closeTimeEpochSeconds: base,
            open: 1.0850, high: 1.0865, low: 1.0840, close: 1.0855,
            volume: nil, isClosed: true
        )
        let ict = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .short, equilibriumPrice: 1.0850, dealingRangeHigh: 1.0900,
            dealingRangeLow: 1.0800, dealingZone: .premium,
            contributions: [
                StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 0.6, historicalWinRate: 0.50, detail: "Weak long"),
                StrategyContribution(id: "ict_fvg", name: "Bear FVG", group: .ictSmc, direction: .short, weight: 0.5, historicalWinRate: 0.50, detail: "Opposing short")
            ]
        )
        let mom = TrendMomentumSnapshot(
            ema20: 1.0850, ema50: 1.0860, ema200: 1.0880, rsi14: 48, atr14: 0.0012, rvol: nil,
            htfTrendDirection: .short, contributions: []
        )
        let regime = RegimeAssessment(
            regime: .highVol, riskState: .nearLimit, atrPercent: 0.9, atrZScore: 1.9,
            efficiencyRatio: 0.15, rollingDrawdownPercent: 1.5, summary: "HighVol"
        )
        // Counter-trend HTF + opposing signal + closed market -> raw confidence well below 50% -> MUST return nil
        let sig = ConfluenceScorer.score(
            asset: asset, timeframe: .h1, htfTimeframe: .h4, candles: [bar], htfBias: .short,
            ict: ict, htfICT: nil, candlestickContributions: [], momentum: mom, regimeAssessment: regime,
            traps: [], positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: EngineConfig(enabledStrategies: Set(StrategyID.allCases)),
            dataProvider: "Fixture", isMarketClosed: true, nowEpochSeconds: base
        )
        XCTAssertNil(sig, "ConfluenceScorer MUST drop all setups scoring below 50%")
    }
}
