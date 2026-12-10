import XCTest
@testable import SignalEngine

final class ScalpingAndHTFBiasTests: XCTestCase {
    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 500.0,
        isClosed: Bool = true
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    func testMainHTFTimeframesAndScalpHTFRules() {
        // Main timeframes & allCases stay 100% backwards-compatible
        XCTAssertEqual(Timeframe.allCases, [.m15, .m30, .h1, .h4, .d1])
        XCTAssertEqual(Timeframe.mainEntryTimeframes, [.m15, .m30, .h1, .h4, .d1])
        XCTAssertEqual(Timeframe.mainHTFTimeframes, [.h1, .h4, .d1])

        // Dedicated Scalp Desk timeframes
        XCTAssertEqual(Timeframe.scalpEntryTimeframes, [.m1, .m3, .m5])
        XCTAssertEqual(Timeframe.scalpHTFTimeframes, [.m5, .m15, .m30, .h1])
        XCTAssertTrue(Timeframe.m1.isScalpingTimeframe)
        XCTAssertTrue(Timeframe.m3.isScalpingTimeframe)
        XCTAssertTrue(Timeframe.m5.isScalpingTimeframe)
        XCTAssertFalse(Timeframe.m15.isScalpingTimeframe)
        XCTAssertFalse(Timeframe.h1.isScalpingTimeframe)

        // Recommended pairings: 1m -> 15m, 3m -> 15m, 5m -> 1H
        XCTAssertEqual(Timeframe.m1.recommendedScalpHTF, .m15)
        XCTAssertEqual(Timeframe.m3.recommendedScalpHTF, .m15)
        XCTAssertEqual(Timeframe.m5.recommendedScalpHTF, .h1)

        // Strictly prevent HTF <= Entry
        XCTAssertEqual(Timeframe.effectiveScalpHTF(for: .m1, configured: .m5), .m5)
        XCTAssertEqual(Timeframe.effectiveScalpHTF(for: .m3, configured: .m5), .m5)
        XCTAssertEqual(Timeframe.effectiveScalpHTF(for: .m5, configured: .m5), .h1)
        XCTAssertEqual(Timeframe.effectiveScalpHTF(for: .m5, configured: .m15), .m15)
        XCTAssertEqual(Timeframe.effectiveScalpHTF(for: .m1, configured: .m1), .m15)
    }

    func testCausalResample1MTo3MDropsFormingAndPreservesOTCNilVolume() {
        let base: TimeInterval = 1_760_000_400 // Divisible by 180 (3m)
        let m1Bars: [Candle] = [
            makeBar(openTime: base, step: 60, open: 2500.0, high: 2502.0, low: 2499.0, close: 2501.0, volume: nil),
            makeBar(openTime: base + 60, step: 60, open: 2501.0, high: 2505.0, low: 2500.5, close: 2504.0, volume: nil),
            makeBar(openTime: base + 120, step: 60, open: 2504.0, high: 2504.5, low: 2502.0, close: 2503.5, volume: nil),
            // Next 3m bucket: only 2 of 3 minutes elapsed -> MUST be dropped as forming!
            makeBar(openTime: base + 180, step: 60, open: 2503.5, high: 2506.0, low: 2503.0, close: 2505.5, volume: nil),
            makeBar(openTime: base + 240, step: 60, open: 2505.5, high: 2507.0, low: 2505.0, close: 2506.0, volume: nil)
        ]

        // At base + 300s (only 120s into the 2nd 3m bucket), strictly 1 closed 3m bar exists
        let resampled = CandleHygieneEngine.resample1MTo3M(m1Candles: m1Bars, serverNowEpochSeconds: base + 300)
        XCTAssertEqual(resampled.count, 1)
        XCTAssertEqual(resampled[0].openTimeEpochSeconds, base)
        XCTAssertEqual(resampled[0].closeTimeEpochSeconds, base + 180)
        XCTAssertEqual(resampled[0].open, 2500.0)
        XCTAssertEqual(resampled[0].high, 2505.0)
        XCTAssertEqual(resampled[0].low, 2499.0)
        XCTAssertEqual(resampled[0].close, 2503.5)
        XCTAssertNil(resampled[0].volume, "OTC nil volume must remain nil when aggregating 1m -> 3m")
        XCTAssertTrue(resampled[0].isClosed)

        // Volume-bearing crypto/stock bars sum cleanly
        let volBars = [
            makeBar(openTime: base, step: 60, open: 100, high: 102, low: 99, close: 101, volume: 10),
            makeBar(openTime: base + 60, step: 60, open: 101, high: 103, low: 100, close: 102, volume: 25),
            makeBar(openTime: base + 120, step: 60, open: 102, high: 104, low: 101, close: 103, volume: 15)
        ]
        let vol3m = CandleHygieneEngine.resample1MTo3M(m1Candles: volBars, serverNowEpochSeconds: base + 180)
        XCTAssertEqual(vol3m.count, 1)
        XCTAssertEqual(vol3m[0].volume ?? -1, 50.0, accuracy: 1e-9)
    }

    func testMain1HHTFBiasGenuinelyUses1HCandles() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let endEpoch: TimeInterval = 1_760_000_400

        // 58 bars of steady uptrend (v20 > v50), bar 58 bearish pullback to EMA20, bar 59 bullish engulfing off EMA20
        var entry15m: [Candle] = []
        var price = 60_000.0
        for i in 0..<58 {
            let openT = endEpoch - Double(60 - i) * 900.0
            let o = price
            let c = price + 40.0
            entry15m.append(makeBar(openTime: openT, step: 900, open: o, high: c + 30.0, low: o - 30.0, close: c, volume: 500))
            price = c
        }
        // Bar 58 (bearish pullback dipping toward EMA20)
        let bar58OpenT = endEpoch - 2 * 900.0
        let b58O = price
        let b58C = price - 160.0
        entry15m.append(makeBar(openTime: bar58OpenT, step: 900, open: b58O, high: b58O + 20.0, low: b58C - 20.0, close: b58C, volume: 550))

        // Bar 59 (bullish engulfing sweeping low <= EMA20 and closing strongly above bar 58 open)
        let bar59OpenT = endEpoch - 900.0
        let b59O = b58C - 10.0
        let b59C = b58O + 120.0
        entry15m.append(makeBar(openTime: bar59OpenT, step: 900, open: b59O, high: b59C + 25.0, low: b59O - 220.0, close: b59C, volume: 1_200))

        // Strongly bullish 1H candles vs strongly bearish 1H candles
        var bullish1H: [Candle] = []
        var bearish1H: [Candle] = []
        var prevBull = 54_000.0
        var prevBear = 72_000.0
        for i in 0..<60 {
            let openT = endEpoch - Double(60 - i) * 3_600.0
            let bullC = 54_000.0 + Double(i) * 190.0 + sin(Double(i) * 0.5) * 260.0
            bullish1H.append(makeBar(openTime: openT, step: 3_600, open: prevBull, high: max(prevBull, bullC) + 140, low: min(prevBull, bullC) - 110, close: bullC, volume: 900))
            prevBull = bullC

            let bearC = 72_000.0 - Double(i) * 190.0 + sin(Double(i) * 0.5) * 260.0
            bearish1H.append(makeBar(openTime: openT, step: 3_600, open: prevBear, high: max(prevBear, bearC) + 110, low: min(prevBear, bearC) - 140, close: bearC, volume: 900))
            prevBear = bearC
        }

        let bullCfg = EngineConfig(
            htfTimeframe: .h1,
            entryTimeframe: .m15,
            enabledStrategies: [.candleBullishEngulfing, .momentumEmaPullback]
        )
        let bullOut = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: entry15m,
            rawHTFCandles: bullish1H,
            timeframe: .m15,
            htfTimeframe: .h1,
            config: bullCfg,
            dataProvider: "Test",
            serverNowEpochSeconds: endEpoch
        )
        let counterOut = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: entry15m,
            rawHTFCandles: bearish1H,
            timeframe: .m15,
            htfTimeframe: .h1,
            config: bullCfg,
            dataProvider: "Test",
            serverNowEpochSeconds: endEpoch
        )

        XCTAssertTrue(bullOut.hygieneReport.isUsable)
        XCTAssertTrue(counterOut.hygieneReport.isUsable)
        let bullSig = try XCTUnwrap(bullOut.signal, "Expected signal when 15m pullback+engulfing aligns with bullish 1H HTF")
        XCTAssertEqual(bullSig.htfTimeframe, .h1)
        XCTAssertEqual(bullSig.htfBias, .long)
        // Swapping ONLY the 1H HTF candles to bearish either suppresses the counter-trend setup below 50% or scores strictly lower with htfBias == .short
        if let counterSig = counterOut.signal {
            XCTAssertEqual(counterSig.htfTimeframe, .h1)
            XCTAssertEqual(counterSig.htfBias, .short)
            XCTAssertGreaterThan(bullSig.confidencePercent, counterSig.confidencePercent)
        }

        // Mirrored bearish 15m downtrend + bearish engulfing off EMA20 aligned with bearish 1H candles -> htfBias == .short
        var bearEntry15m: [Candle] = []
        var bPrice = 70_000.0
        for i in 0..<58 {
            let openT = endEpoch - Double(60 - i) * 900.0
            let o = bPrice
            let c = bPrice - 40.0
            bearEntry15m.append(makeBar(openTime: openT, step: 900, open: o, high: o + 30.0, low: c - 30.0, close: c, volume: 500))
            bPrice = c
        }
        let bb58O = bPrice
        let bb58C = bPrice + 160.0
        bearEntry15m.append(makeBar(openTime: endEpoch - 2 * 900.0, step: 900, open: bb58O, high: bb58C + 20.0, low: bb58O - 20.0, close: bb58C, volume: 550))
        let bb59O = bb58C + 10.0
        let bb59C = bb58O - 120.0
        bearEntry15m.append(makeBar(openTime: endEpoch - 900.0, step: 900, open: bb59O, high: bb59O + 220.0, low: bb59C - 25.0, close: bb59C, volume: 1_200))

        let bearCfg = EngineConfig(
            htfTimeframe: .h1,
            entryTimeframe: .m15,
            enabledStrategies: [.candleBearishEngulfing, .momentumEmaPullback]
        )
        let bearAlignedOut = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: bearEntry15m,
            rawHTFCandles: bearish1H,
            timeframe: .m15,
            htfTimeframe: .h1,
            config: bearCfg,
            dataProvider: "Test",
            serverNowEpochSeconds: endEpoch
        )
        let bearAlignedSig = try XCTUnwrap(bearAlignedOut.signal, "Expected signal when bearish 15m setup aligns with bearish 1H HTF")
        XCTAssertEqual(bearAlignedSig.htfTimeframe, .h1)
        XCTAssertEqual(bearAlignedSig.htfBias, .short)
    }

    func testScalpingFastExpiryAndDeadChopFiltering() {
        // Fast expiry windows for scalping vs unchanged Main windows
        XCTAssertEqual(PassiveOutcomeEvaluator.defaultFillWindowBars(for: .m1), 5)
        XCTAssertEqual(PassiveOutcomeEvaluator.defaultFillWindowBars(for: .m3), 5)
        XCTAssertEqual(PassiveOutcomeEvaluator.defaultFillWindowBars(for: .m5), 4)
        XCTAssertEqual(PassiveOutcomeEvaluator.defaultFillWindowBars(for: .m15), 16)

        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m1), 300.0)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m3), 540.0)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m5), 900.0)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m15), 2_700.0)

        // Dead flat/low-volatility 1m BTC tape (ATR < spread floor) must NEVER emit a strong scalp signal
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let endEpoch: TimeInterval = 1_760_000_400
        var deadTape: [Candle] = []
        for i in 0..<60 {
            let openT = endEpoch - Double(60 - i) * 60.0
            let jitter = (i % 2 == 0) ? 1.0 : -1.0 // ~0.3 bps range vs 15 bps crypto round-trip cost
            let o = 60_000.0 + jitter
            let c = 60_000.0 - jitter
            deadTape.append(makeBar(openTime: openT, step: 60, open: o, high: max(o, c) + 1.0, low: min(o, c) - 1.0, close: c, volume: 50))
        }
        let out = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: deadTape,
            rawHTFCandles: deadTape,
            timeframe: .m1,
            htfTimeframe: .m15,
            config: EngineConfig(htfTimeframe: .m15, entryTimeframe: .m1),
            dataProvider: "Test",
            serverNowEpochSeconds: endEpoch
        )
        if let sig = out.signal {
            XCTAssertNotEqual(sig.category, .strongSignal, "Dead micro-range tape below spread floor must never trigger a strong scalp")
        }
    }

    func testScalpPsychologyAnalyzerStreaksCadenceAndTiltGuard() {
        let now: TimeInterval = 1_760_010_000

        // Empty state is honest and calm
        let empty = ScalpPsychologyAnalyzer.analyze(entries: [], nowEpochSeconds: now)
        XCTAssertEqual(empty.totalResolved, 0)
        XCTAssertEqual(empty.tiltState, .calm)
        XCTAssertEqual(empty.currentStreakKind, .none)

        func makeTrade(id: String, status: JournalTradeStatus, closedOffsetSec: TimeInterval, r: Double) -> TrackedJournalTrade {
            TrackedJournalTrade(
                id: id,
                symbol: "BTC/USDT",
                assetClass: .crypto,
                timeframe: .m1,
                direction: .long,
                section: .strongSignals,
                status: status,
                score: 78,
                signalBarTimestamp: now - closedOffsetSec - 300,
                entryZoneLow: 59_950,
                entryZoneHigh: 60_050,
                entryPrice: 60_000,
                fillPrice: 60_000,
                stopLoss: 59_800,
                target1: 60_350,
                target2: 60_550,
                isTP2Enabled: true,
                currentPrice: status == .loss ? 59_800 : 60_350,
                livePnLPercent: status == .loss ? -0.33 : 0.58,
                liveRMultiple: r,
                realizedR: r,
                isWinLocked: status.isCountedWin,
                createdAt: now - closedOffsetSec - 240,
                filledAt: now - closedOffsetSec - 180,
                closedAt: now - closedOffsetSec,
                lastEvaluatedAt: now - closedOffsetSec
            )
        }

        // 3 consecutive losses -> tiltWarning ("Cool Down")
        let losingTrades = [
            makeTrade(id: "s1", status: .winTP1, closedOffsetSec: 2_400, r: 1.7),
            makeTrade(id: "s2", status: .loss, closedOffsetSec: 1_800, r: -1.0),
            makeTrade(id: "s3", status: .loss, closedOffsetSec: 1_200, r: -1.0),
            makeTrade(id: "s4", status: .loss, closedOffsetSec: 600, r: -1.0)
        ]
        let tilt = ScalpPsychologyAnalyzer.analyze(entries: losingTrades, nowEpochSeconds: now)
        XCTAssertEqual(tilt.currentStreakKind, .loss)
        XCTAssertEqual(tilt.currentStreakCount, 3)
        XCTAssertEqual(tilt.maxLossStreak, 3)
        XCTAssertEqual(tilt.tiltState, .tiltWarning)
        XCTAssertEqual(tilt.tradesLast60Minutes, 4)

        // 3 consecutive wins -> calm ("Locked In")
        let winningTrades = [
            makeTrade(id: "w1", status: .winTP1, closedOffsetSec: 1_800, r: 1.6),
            makeTrade(id: "w2", status: .winTP2, closedOffsetSec: 1_200, r: 2.4),
            makeTrade(id: "w3", status: .winTP1, closedOffsetSec: 600, r: 1.8)
        ]
        let lockedIn = ScalpPsychologyAnalyzer.analyze(entries: winningTrades, nowEpochSeconds: now)
        XCTAssertEqual(lockedIn.currentStreakKind, .win)
        XCTAssertEqual(lockedIn.currentStreakCount, 3)
        XCTAssertEqual(lockedIn.tiltState, .calm)
    }
}
