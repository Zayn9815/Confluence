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

    // MARK: - Phase 2: Forming Bar Preservation, Strict 1m->3m/5m Completeness & Tightened Scalp Staleness

    func testSanitizePreservesActiveFormingCandleWhileKeepingCandlesStrictlyClosed() {
        let base: TimeInterval = 1_781_096_400 // 2026-06-10 13:00:00 UTC (exact 1m/3m/5m boundary)
        let serverNow = base + 30.0 // halfway through active 1m bucket [base, base + 60)

        var raw: [Candle] = (0..<40).map { i in
            let t0 = base - Double(40 - i) * 60.0
            return makeBar(openTime: t0, step: 60, open: 1.1000, high: 1.1005, low: 1.0995, close: 1.1002, volume: 123.0, isClosed: true)
        }
        // Append active UTC forming candle (must NOT enter `candles`, MUST be preserved in `formingCandle` with nil OTC volume)
        raw.append(makeBar(openTime: base, step: 60, open: 1.1002, high: 1.1008, low: 1.1000, close: 1.1006, volume: 999.0, isClosed: false))

        let sanitized = CandleHygieneEngine.sanitize(
            rawCandles: raw,
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .m1,
            providerName: "Test",
            serverNowEpochSeconds: serverNow
        )

        XCTAssertEqual(sanitized.candles.count, 40)
        XCTAssertTrue(sanitized.candles.allSatisfy { $0.isClosed && $0.closeTimeEpochSeconds <= serverNow })
        XCTAssertEqual(sanitized.report.droppedOpenBars, 1)

        // Native active-bucket forming bar preserved separately with OTC nil volume
        XCTAssertNotNil(sanitized.formingCandle)
        XCTAssertEqual(sanitized.formingCandle?.isClosed, false)
        XCTAssertEqual(sanitized.formingCandle?.openTimeEpochSeconds, base)
        XCTAssertEqual(sanitized.formingCandle?.closeTimeEpochSeconds, base + 60.0)
        XCTAssertNil(sanitized.formingCandle?.volume)

        // Live tick enrichment updates H/L/C ONLY when formingCandle belongs to active bucket
        let enriched = CandleHygieneEngine.enrichFormingCandle(
            sanitized.formingCandle,
            withQuotePrice: 1.1011,
            quoteEpochSeconds: base + 42.0,
            timeframe: .m1,
            serverNowEpochSeconds: base + 42.0
        )
        XCTAssertEqual(enriched?.high, 1.1011)
        XCTAssertEqual(enriched?.close, 1.1011)
        XCTAssertEqual(enriched?.open, 1.1002)

        // After bucket rolls over to [base+60, base+120), old formingCandle MUST NOT be enriched
        let staleEnrich = CandleHygieneEngine.enrichFormingCandle(
            sanitized.formingCandle,
            withQuotePrice: 1.1015,
            quoteEpochSeconds: base + 65.0,
            timeframe: .m1,
            serverNowEpochSeconds: base + 65.0
        )
        XCTAssertNil(staleEnrich)
    }

    func testStrictConstituentCompletenessInResample1MTo3MAnd1MTo5M() {
        let base: TimeInterval = 1_781_096_400 // divisible by 180 and 300

        // Incomplete 3m bucket (missing middle 1m bar at base + 60) -> MUST be rejected even after bucketClose
        let incomplete3m = [
            makeBar(openTime: base, step: 60, open: 100, high: 102, low: 99, close: 101, volume: 10),
            makeBar(openTime: base + 120, step: 60, open: 101, high: 104, low: 100, close: 103, volume: 20)
        ]
        let res3m = CandleHygieneEngine.resample1MTo3M(m1Candles: incomplete3m, serverNowEpochSeconds: base + 300)
        XCTAssertTrue(res3m.isEmpty, "Incomplete 3m bucket missing constituent 1m bar must not seal")

        // Complete 5m bucket (all 5 bars) + incomplete 2nd 5m bucket (missing slot 2)
        var m1For5m: [Candle] = []
        for i in 0..<5 {
            let d = Double(i)
            m1For5m.append(
                makeBar(
                    openTime: base + d * 60.0,
                    step: 60,
                    open: 100.0 + d,
                    high: 102.0 + d,
                    low: 99.0 + d,
                    close: 101.0 + d,
                    volume: 10.0
                )
            )
        }
        // 2nd 5m bucket missing slot 2 (base + 420)
        for slot in [0, 1, 3, 4] {
            m1For5m.append(makeBar(openTime: base + 300.0 + Double(slot) * 60.0, step: 60, open: 105, high: 106, low: 104, close: 105.5, volume: 10.0))
        }
        let res5m = CandleHygieneEngine.resample1MTo5M(m1Candles: m1For5m, serverNowEpochSeconds: base + 700.0)
        XCTAssertEqual(res5m.count, 1)
        XCTAssertEqual(res5m[0].openTimeEpochSeconds, base)
        XCTAssertEqual(res5m[0].closeTimeEpochSeconds, base + 300.0)
        XCTAssertEqual(res5m[0].open, 100.0)
        XCTAssertEqual(res5m[0].high, 106.0)
        XCTAssertEqual(res5m[0].low, 99.0)
        XCTAssertEqual(res5m[0].close, 105.0)
        XCTAssertEqual(res5m[0].volume ?? -1, 50.0, accuracy: 1e-9)

        // Active forming 3m bucket derived from contiguous 1m bars starting at bucketStart
        let activeForming = CandleHygieneEngine.resampleActiveFormingBucket(
            m1Candles: [
                makeBar(openTime: base, step: 60, open: 200, high: 202, low: 199, close: 201, volume: 5),
                makeBar(openTime: base + 60, step: 60, open: 201, high: 205, low: 200, close: 204, volume: 7)
            ],
            formingM1Candle: makeBar(openTime: base + 120, step: 60, open: 204, high: 206, low: 203, close: 205, volume: 3, isClosed: false),
            targetTimeframe: .m3,
            marketClass: .crypto,
            serverNowEpochSeconds: base + 150.0
        )
        XCTAssertEqual(activeForming?.open, 200)
        XCTAssertEqual(activeForming?.high, 206)
        XCTAssertEqual(activeForming?.low, 199)
        XCTAssertEqual(activeForming?.close, 205)
        XCTAssertEqual(activeForming?.isClosed, false)
    }

    func testTightenedScalpStaleFeedFloorVsMainInvariance() {
        let base: TimeInterval = 1_781_096_400
        let m1Bars: [Candle] = (0..<40).map { i in
            let t0 = base - Double(40 - i) * 60.0
            return makeBar(openTime: t0, step: 60, open: 100_000, high: 100_100, low: 99_900, close: 100_020, volume: 50)
        }
        // Last 1m bar closed at `base`. At `base + 140s` (<= 150s) -> fresh; at `base + 160s` (> 150s) -> stale!
        let fresh1m = CandleHygieneEngine.sanitize(
            rawCandles: m1Bars,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m1,
            providerName: "Binance",
            serverNowEpochSeconds: base + 140.0
        )
        XCTAssertFalse(fresh1m.report.isStale)
        XCTAssertNil(fresh1m.report.rejectionReason)

        let stale1m = CandleHygieneEngine.sanitize(
            rawCandles: m1Bars,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m1,
            providerName: "Binance",
            serverNowEpochSeconds: base + 160.0
        )
        XCTAssertTrue(stale1m.report.isStale)
        XCTAssertEqual(stale1m.report.rejectionReason, .staleFeedDuringOpenSession)

        // Main 15m scanner stale floor remains 3,600s untouched (at +1,800s -> NOT stale)
        let m15Bars: [Candle] = (0..<40).map { i in
            let t0 = base - Double(40 - i) * 900.0
            return makeBar(openTime: t0, step: 900, open: 100_000, high: 100_200, low: 99_800, close: 100_050, volume: 500)
        }
        let main15m = CandleHygieneEngine.sanitize(
            rawCandles: m15Bars,
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m15,
            providerName: "Binance",
            serverNowEpochSeconds: base + 1_800.0
        )
        XCTAssertFalse(main15m.report.isStale)
    }
}
