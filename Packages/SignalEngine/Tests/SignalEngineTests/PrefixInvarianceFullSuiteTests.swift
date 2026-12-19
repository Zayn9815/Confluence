import Foundation
import XCTest
@testable import SignalEngine

/// Exhaustive prefix-invariance test suite enforcing AGENTS.md §3 causality across all 7 SignalEngine stages:
/// 1. `CausalICTDetector` (full `ICTAnalysis` equality incl. `intactSwingHighs`/`intactSwingLows`, EQ/dealing range, FVGs, OBs, sweeps)
/// 2. `CandlestickPatternDetector`
/// 3. `TrendMomentumDetector` (including multi-day NYSE US equity DST-safe NY Time-of-Day RVOL)
/// 4. `TrapLifecycleEngine` (across all 4 trap kinds + future macro impulse immunity)
/// 5. `MarketRegimeClassifier` (across `.crypto`, `.forex`, `.stocks` and `.m15`, `.h1`, `.h4`)
/// 6. `PositioningAnalyzer` (OKX with `isLiveEvaluation: false` + CFTC COT Friday 20:30 UTC lag)
/// 7. End-to-end `SignalEngine.analyze` & `SignalEngine.evaluateSanitized`
final class PrefixInvarianceFullSuiteTests: XCTestCase {

    // MARK: - Deterministic Multi-Phase Fixtures

    private static let mondayBaseUTC: TimeInterval = 1_783_296_000 // Mon 2026-07-06T00:00:00Z
    private static let nyseMondayOpenUTC: TimeInterval = 1_783_344_600 // Mon 2026-07-06T13:30:00Z (09:30 EDT)

    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3_600,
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

    /// Deterministic 90-bar multi-phase series covering:
    /// - Oscillation & swing formation (0..<24)
    /// - Swing sweep, FVG, OB, BOS/MSS transitions (24..<48)
    /// - Squeeze compression, engulfing/hammer/shooting star & displacement (48..<72)
    /// - Osler round-number sweep, FOMO spike & breakout continuation (72..<90)
    private func makeRichMultiPhaseSeries(
        startPrice: Double = 59_700.0,
        stepPrice: Double = 110.0,
        stepSeconds: TimeInterval = 3_600,
        withVolume: Bool = true,
        openTimes: [TimeInterval]? = nil
    ) -> [Candle] {
        let cyclePattern: [(o: Double, c: Double, h: Double, l: Double, volMult: Double)] = [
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

        var bars: [Candle] = []
        bars.reserveCapacity(90)
        for i in 0..<90 {
            let openTs = openTimes?[i] ?? (Self.mondayBaseUTC + Double(i) * stepSeconds)
            let cyc = i / 12
            let m = i % 12
            let bp = startPrice + Double(cyc) * 3.5 * stepPrice
            let p = cyclePattern[m]

            // Inject specialized candlestick & trap geometries at well-spaced bars across the 90-bar series
            if i == 22 {
                // Hammer rejection wick at local low
                let base = bp + 0.4 * stepPrice
                bars.append(makeBar(
                    openTime: openTs,
                    step: stepSeconds,
                    open: base + 0.1 * stepPrice,
                    high: base + 0.35 * stepPrice,
                    low: base - 2.2 * stepPrice,
                    close: base + 0.25 * stepPrice,
                    volume: withVolume ? 950.0 : nil
                ))
            } else if i == 34 {
                // Shooting star + upper sweep wick
                let base = bp + 2.4 * stepPrice
                bars.append(makeBar(
                    openTime: openTs,
                    step: stepSeconds,
                    open: base + 0.1 * stepPrice,
                    high: base + 2.6 * stepPrice,
                    low: base - 0.15 * stepPrice,
                    close: base - 0.05 * stepPrice,
                    volume: withVolume ? 1_100.0 : nil
                ))
            } else if i == 64 {
                // High-RVOL exhaustion / FOMO upper-wick spike
                let base = bp + 1.8 * stepPrice
                bars.append(makeBar(
                    openTime: openTs,
                    step: stepSeconds,
                    open: base,
                    high: base + 4.8 * stepPrice,
                    low: base - 0.3 * stepPrice,
                    close: base + 0.6 * stepPrice,
                    volume: withVolume ? 2_400.0 : nil
                ))
            } else {
                bars.append(makeBar(
                    openTime: openTs,
                    step: stepSeconds,
                    open: bp + p.o * stepPrice,
                    high: bp + p.h * stepPrice,
                    low: bp + p.l * stepPrice,
                    close: bp + p.c * stepPrice,
                    volume: withVolume ? (400.0 * p.volMult) : nil
                ))
            }
        }
        return bars
    }

    private func mutateFutureBars(_ bars: [Candle], after cutIndex: Int) -> [Candle] {
        var mutated = bars
        guard cutIndex + 1 < mutated.count else { return mutated }
        for j in (cutIndex + 1)..<mutated.count {
            let b = mutated[j]
            let factor = (j % 2 == 0) ? 10.0 : 0.12
            let o = max(0.01, b.open * factor)
            let c = max(0.01, b.close * factor * 0.85)
            let h = max(o, c) * 1.15
            let l = max(0.005, min(o, c) * 0.70)
            mutated[j] = Candle(
                openTimeEpochSeconds: b.openTimeEpochSeconds,
                closeTimeEpochSeconds: b.closeTimeEpochSeconds,
                open: o,
                high: h,
                low: l,
                close: c,
                volume: b.volume.map { $0 * 25.0 },
                isClosed: b.isClosed
            )
        }
        return mutated
    }

    private func makeNYSEHourlyOpenTimes(count: Int) -> [TimeInterval] {
        var times: [TimeInterval] = []
        times.reserveCapacity(count)
        var dayOffset = 0
        while times.count < count {
            if (dayOffset % 7) < 5 {
                let dayOpen = Self.nyseMondayOpenUTC + Double(dayOffset) * 86_400.0
                for slot in 0..<6 where times.count < count {
                    times.append(dayOpen + Double(slot) * 3_600.0)
                }
            }
            dayOffset += 1
        }
        return times
    }

    // MARK: - 1. CausalICTDetector Full Prefix Invariance

    func testCausalICTDetectorFullPrefixInvariance() {
        let full = makeRichMultiPhaseSeries()
        let cuts = [25, 35, 45, 55, 65, 75]

        var sawNonEmptySwings = false
        var sawNonEmptyBreaks = false

        for t in cuts {
            let prefixOnly = Array(full[0...t])
            let mutatedFuture = mutateFutureBars(full, after: t)

            let ictPrefix = CausalICTDetector.analyze(candles: prefixOnly, symbol: "BTC/USDT", marketClass: .crypto)
            let ictUpTo = CausalICTDetector.analyze(candles: full, upTo: t, symbol: "BTC/USDT", marketClass: .crypto)
            let ictMutated = CausalICTDetector.analyze(candles: mutatedFuture, upTo: t, symbol: "BTC/USDT", marketClass: .crypto)

            XCTAssertEqual(ictUpTo, ictPrefix, "Full ICTAnalysis must be bit-for-bit prefix-invariant at t=\(t)")
            XCTAssertEqual(ictMutated, ictPrefix, "Extreme 10x/crash future bars after t=\(t) must not alter ICTAnalysis at t=\(t)")

            // Explicit field-by-field checks covering fields historically omitted by partial comparisons
            XCTAssertEqual(ictUpTo.swings, ictPrefix.swings)
            XCTAssertEqual(ictUpTo.structureBreaks, ictPrefix.structureBreaks)
            XCTAssertEqual(ictUpTo.fvgs, ictPrefix.fvgs)
            XCTAssertEqual(ictUpTo.orderBlocks, ictPrefix.orderBlocks)
            XCTAssertEqual(ictUpTo.liquiditySweeps, ictPrefix.liquiditySweeps)
            XCTAssertEqual(ictUpTo.currentStructureBias, ictPrefix.currentStructureBias)
            XCTAssertEqual(ictUpTo.equilibriumPrice, ictPrefix.equilibriumPrice)
            XCTAssertEqual(ictUpTo.dealingRangeHigh, ictPrefix.dealingRangeHigh)
            XCTAssertEqual(ictUpTo.dealingRangeLow, ictPrefix.dealingRangeLow)
            XCTAssertEqual(ictUpTo.dealingZone, ictPrefix.dealingZone)
            XCTAssertEqual(ictUpTo.contributions, ictPrefix.contributions)
            XCTAssertEqual(ictUpTo.intactSwingHighs, ictPrefix.intactSwingHighs)
            XCTAssertEqual(ictUpTo.intactSwingLows, ictPrefix.intactSwingLows)

            if !ictPrefix.swings.isEmpty { sawNonEmptySwings = true }
            if !ictPrefix.structureBreaks.isEmpty { sawNonEmptyBreaks = true }
        }

        XCTAssertTrue(sawNonEmptySwings, "Fixture must exercise non-trivial causal swings")
        XCTAssertTrue(sawNonEmptyBreaks, "Fixture must exercise non-trivial structure breaks")
    }

    // MARK: - 2. CandlestickPatternDetector Prefix Invariance

    func testCandlestickPatternDetectorPrefixInvariance() {
        let full = makeRichMultiPhaseSeries()
        // Include both requested standard cuts and known pattern bars (20, 22, 30, 34, 44, 45, 56, 60, 68, 75)
        let cuts = [20, 22, 30, 34, 45, 56, 60, 68, 75]
        var totalDetections = 0

        for t in cuts {
            let prefixOnly = Array(full[0...t])
            let mutatedFuture = mutateFutureBars(full, after: t)

            let detPrefix = CandlestickPatternDetector.detect(candles: prefixOnly)
            let detUpTo = CandlestickPatternDetector.detect(candles: full, upTo: t)
            let detMutated = CandlestickPatternDetector.detect(candles: mutatedFuture, upTo: t)

            XCTAssertEqual(detUpTo, detPrefix, "CandlestickPatternDetector must be prefix-invariant at t=\(t)")
            XCTAssertEqual(detMutated, detPrefix, "Future crash after t=\(t) must not alter candlestick detections at t=\(t)")
            totalDetections += detPrefix.count
        }

        XCTAssertGreaterThan(totalDetections, 0, "Fixture must trigger non-empty candlestick detections")
    }

    // MARK: - 3. TrendMomentumDetector Prefix Invariance (Crypto + Multi-Day NYSE US Equity ToD RVOL)

    func testTrendMomentumDetectorPrefixInvarianceIncludingUSEquityToDRVOL() {
        // 3a. Crypto 24/7 series
        let cryptoFull = makeRichMultiPhaseSeries(startPrice: 60_250.0, stepPrice: 110.0, withVolume: true)
        let cuts = [25, 35, 45, 55, 65, 75]
        for t in cuts {
            let prefixOnly = Array(cryptoFull[0...t])
            let mutatedFuture = mutateFutureBars(cryptoFull, after: t)

            let momPrefix = TrendMomentumDetector.analyze(candles: prefixOnly, marketClass: .crypto, timeframe: .h1)
            let momUpTo = TrendMomentumDetector.analyze(candles: cryptoFull, upTo: t, marketClass: .crypto, timeframe: .h1)
            let momMutated = TrendMomentumDetector.analyze(candles: mutatedFuture, upTo: t, marketClass: .crypto, timeframe: .h1)

            XCTAssertEqual(momUpTo, momPrefix, "Crypto TrendMomentumSnapshot must be prefix-invariant at t=\(t)")
            XCTAssertEqual(momMutated, momPrefix, "Crypto TrendMomentumSnapshot must ignore mutated future bars at t=\(t)")
            XCTAssertNotNil(momPrefix.ema20)
            XCTAssertNotNil(momPrefix.rsi14)
            XCTAssertGreaterThan(momPrefix.atr14, 0)
            XCTAssertNotNil(momPrefix.rvol)
        }

        // 3b. Multi-day NYSE US equity 1H series (15 trading days = 90 bars -> DST-safe NY Time-of-Day RVOL active!)
        let nyseTimes = makeNYSEHourlyOpenTimes(count: 90)
        let stockFull = makeRichMultiPhaseSeries(
            startPrice: 210.5,
            stepPrice: 0.35,
            stepSeconds: 3_600,
            withVolume: true,
            openTimes: nyseTimes
        )
        for t in [36, 45, 56, 68, 75] {
            let prefixOnly = Array(stockFull[0...t])
            let mutatedFuture = mutateFutureBars(stockFull, after: t)

            let eqPrefix = TrendMomentumDetector.analyze(
                candles: prefixOnly,
                marketClass: .stocks,
                isCashEquityETF: false,
                timeframe: .h1
            )
            let eqUpTo = TrendMomentumDetector.analyze(
                candles: stockFull,
                upTo: t,
                marketClass: .stocks,
                isCashEquityETF: false,
                timeframe: .h1
            )
            let eqMutated = TrendMomentumDetector.analyze(
                candles: mutatedFuture,
                upTo: t,
                marketClass: .stocks,
                isCashEquityETF: false,
                timeframe: .h1
            )

            XCTAssertEqual(eqUpTo, eqPrefix, "US Equity ToD-RVOL TrendMomentumSnapshot must be prefix-invariant at t=\(t)")
            XCTAssertEqual(eqMutated, eqPrefix, "US Equity ToD-RVOL TrendMomentumSnapshot must ignore future bars at t=\(t)")
            XCTAssertNotNil(eqPrefix.rvol, "Multi-day NYSE series must produce non-nil ToD RVOL at t=\(t)")
        }
    }

    // MARK: - 4. TrapLifecycleEngine Prefix Invariance Across All 4 Trap Kinds

    func testTrapLifecycleEnginePrefixInvarianceAcrossAllTrapKinds() {
        let base = Self.mondayBaseUTC
        let step: TimeInterval = 3_600
        var bars: [Candle] = []
        bars.reserveCapacity(80)

        // Build 80 bars containing all 4 TrapTriggerKind geometries:
        // - Bar 22: Osler Round-Number Sweep (sweeps 60,000 round level and closes back below)
        // - Bar 34: Liquidity Swing Sweep (sweeps confirmed swing high from bar 14 and reverses)
        // - Bar 48: Attention FOMO Spike (4.5x RVOL parabolic spike extended > 2 ATR above EMA20 with huge upper wick)
        // - Bar 62: Post-News Whipsaw Trap (1H bar spanning within 15m of a USD CPI release with >= 1.4x ATR range & upper wick >= 45%)
        for i in 0..<80 {
            let openTs = base + Double(i) * step
            switch i {
            case 0..<14:
                let p = 59_300.0 + Double(i) * 35.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 75, low: p - 75, close: p + 20, volume: 1_000))
            case 14:
                // Prominent swing high at 59_860 (well below 60_000 round level so swing sweep is distinct)
                bars.append(makeBar(openTime: openTs, open: 59_760, high: 59_860, low: 59_680, close: 59_720, volume: 1_000))
            case 15..<22:
                let p = 59_650.0 - Double(i - 15) * 15.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 70, low: p - 70, close: p - 10, volume: 1_000))
            case 22:
                // Osler Round-Number Sweep of 60_000 (pierces above 60_000, closes back below 60_000)
                bars.append(makeBar(openTime: openTs, open: 59_920, high: 60_260, low: 59_810, close: 59_860, volume: 1_600))
            case 23..<27:
                let p = 59_550.0 + Double(i - 23) * 35.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 60, low: p - 60, close: p + 25, volume: 1_000))
            case 27:
                // Fresh intact swing high at 59_820 (confirmed at bar 30 with wing=3, untouched until bar 34)
                bars.append(makeBar(openTime: openTs, open: 59_700, high: 59_820, low: 59_620, close: 59_660, volume: 1_000))
            case 28..<34:
                let p = 59_600.0 - Double(i - 28) * 15.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 65, low: p - 65, close: p - 10, volume: 1_000))
            case 34:
                // Liquidity Swing Sweep above bar-27 intact swing high (59_820), staying < 60_000 and closing back below 59_820
                bars.append(makeBar(openTime: openTs, open: 59_740, high: 59_940, low: 59_680, close: 59_710, volume: 1_400))
            case 35..<48:
                let p = 59_600.0 + Double(i % 2) * 15.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 60, low: p - 60, close: p + 5, volume: 1_000))
            case 48:
                // Attention FOMO Spike: 5x RVOL, extreme upper wick extended > 2 ATR above EMA20
                bars.append(makeBar(openTime: openTs, open: 59_650, high: 60_850, low: 59_620, close: 59_900, volume: 5_000))
            case 49..<62:
                let p = 59_550.0 + Double(i % 2) * 10.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 60, low: p - 60, close: p, volume: 1_000))
            case 62:
                // Post-News Whipsaw Trap on USD CPI release (bar.rangeSize >= 1.4*ATR, upperWick >= 45%, close < open)
                bars.append(makeBar(openTime: openTs, open: 59_600, high: 60_280, low: 59_420, close: 59_480, volume: 2_600))
            default:
                let p = 59_450.0 - Double(i - 63) * 10.0
                bars.append(makeBar(openTime: openTs, open: p, high: p + 60, low: p - 60, close: p - 5, volume: 1_000))
            }
        }

        let cpiReleaseEpoch = bars[62].openTimeEpochSeconds + 300.0 // 5m into bar 62
        let cpiEvent = EconomicEvent(
            semanticKey: "US|cpi|2026-07-08",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: cpiReleaseEpoch,
            actual: 3.5,
            forecast: 3.1,
            previous: 3.0
        )
        let cpiImpulses = MacroSurpriseEngine.buildClusters(
            events: [cpiEvent],
            nowEpochSeconds: cpiReleaseEpoch + 10.0,
            whipsawWindowMinutes: 5
        )
        XCTAssertFalse(cpiImpulses.isEmpty)

        // Future macro impulse strictly AFTER all tested cut indices
        let futureEvent = EconomicEvent(
            semanticKey: "US|nfp|2026-07-10",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US Nonfarm Payrolls",
            canonicalIndicator: .nfp,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: bars[79].closeTimeEpochSeconds + 7_200.0,
            actual: 280,
            forecast: 190,
            previous: 185
        )
        let futureImpulses = MacroSurpriseEngine.buildClusters(
            events: [futureEvent],
            nowEpochSeconds: futureEvent.scheduledEpochSeconds + 10.0,
            whipsawWindowMinutes: 5
        )

        var observedKinds = Set<TrapTriggerKind>()

        for t in [25, 40, 55, 70] {
            let prefixOnly = Array(bars[0...t])
            let ictPrefix = CausalICTDetector.analyze(candles: prefixOnly, symbol: "BTC/USDT", marketClass: .crypto)

            let trapsPrefix = TrapLifecycleEngine.evaluate(
                symbol: "BTC/USDT",
                roundNumberStep: 1_000.0,
                candles: prefixOnly,
                ict: ictPrefix,
                recentNewsImpulses: cpiImpulses
            )
            let trapsUpTo = TrapLifecycleEngine.evaluate(
                symbol: "BTC/USDT",
                roundNumberStep: 1_000.0,
                candles: bars,
                ict: ictPrefix,
                recentNewsImpulses: cpiImpulses,
                upTo: t
            )
            let trapsWithFutureMacro = TrapLifecycleEngine.evaluate(
                symbol: "BTC/USDT",
                roundNumberStep: 1_000.0,
                candles: bars,
                ict: ictPrefix,
                recentNewsImpulses: cpiImpulses + futureImpulses,
                upTo: t
            )

            XCTAssertEqual(trapsUpTo, trapsPrefix, "TrapLifecycleEngine must be strictly prefix-invariant at t=\(t)")
            XCTAssertEqual(trapsWithFutureMacro, trapsPrefix, "Appending future macro impulses must not alter TrapLifecycleEngine at t=\(t)")
            observedKinds.formUnion(trapsPrefix.map(\.triggerKind))
        }

        XCTAssertTrue(observedKinds.contains(.oslerRoundNumberSweep), "Fixture must trigger Osler Round-Number Sweep")
        XCTAssertTrue(observedKinds.contains(.liquiditySwingSweep), "Fixture must trigger Liquidity Swing Sweep")
        XCTAssertTrue(observedKinds.contains(.attentionFOMOSpike), "Fixture must trigger Attention FOMO Spike")
        XCTAssertTrue(observedKinds.contains(.postNewsWhipsawTrap), "Fixture must trigger Post-News Whipsaw Trap")
    }

    // MARK: - 5. MarketRegimeClassifier Prefix Invariance

    func testMarketRegimeClassifierPrefixInvariance() {
        let matrix: [(MarketClass, Timeframe, TimeInterval, Double, Double)] = [
            (.crypto, .m15, 900, 60_000.0, 60.0),
            (.forex, .h1, 3_600, 1.0850, 0.0014),
            (.stocks, .h4, 14_400, 210.0, 0.45)
        ]

        for (marketClass, timeframe, step, startPrice, priceStep) in matrix {
            let full = makeRichMultiPhaseSeries(
                startPrice: startPrice,
                stepPrice: priceStep,
                stepSeconds: step,
                withVolume: !marketClass.isOTCVolumeUnavailable
            )
            for t in [25, 40, 55, 70] {
                let prefixOnly = Array(full[0...t])
                // Append a violent -20% crisis crash strictly at t + 1
                var crashedFuture = prefixOnly
                let last = prefixOnly[t]
                let crashClose = last.close * 0.78
                crashedFuture.append(makeBar(
                    openTime: last.closeTimeEpochSeconds,
                    step: step,
                    open: last.close,
                    high: last.close * 1.01,
                    low: crashClose * 0.96,
                    close: crashClose,
                    volume: last.volume.map { $0 * 10.0 }
                ))

                let regPrefix = MarketRegimeClassifier.classify(candles: prefixOnly, marketClass: marketClass, timeframe: timeframe)
                let regUpTo = MarketRegimeClassifier.classify(candles: full, upTo: t, marketClass: marketClass, timeframe: timeframe)
                let regCrash = MarketRegimeClassifier.classify(candles: crashedFuture, upTo: t, marketClass: marketClass, timeframe: timeframe)

                XCTAssertEqual(regUpTo, regPrefix, "MarketRegimeClassifier must be prefix-invariant for \(marketClass.rawValue)/\(timeframe.rawValue) at t=\(t)")
                XCTAssertEqual(regCrash, regPrefix, "Appending -20% crisis crash at t+1 must not alter regime at t=\(t)")

                // Sanity check: the crash bar at t+1 DOES trigger crisis when included
                let regAtCrash = MarketRegimeClassifier.classify(candles: crashedFuture, marketClass: marketClass, timeframe: timeframe)
                XCTAssertEqual(regAtCrash.regime, .crisis)
                XCTAssertEqual(regAtCrash.riskState, .reduce)
            }
        }
    }

    // MARK: - 6. PositioningAnalyzer (OKX Causal Replay & CFTC COT) Prefix Invariance

    func testPositioningAnalyzerOKXAndCFTCCOTPrefixInvariance() {
        let base = Self.mondayBaseUTC
        let bars = makeRichMultiPhaseSeries(startPrice: 60_000.0, stepPrice: 90.0, stepSeconds: 3_600)
        let cut = 55
        let tClose = bars[cut].closeTimeEpochSeconds

        let prefixOI = (0..<6).map { d in
            OKXOpenInterestPoint(
                timestampEpochSeconds: base + Double(d) * 86_400.0,
                openInterestContracts: 40_000 - Double(d) * 900,
                openInterestCoin: 400 - Double(d) * 9,
                openInterestUSD: 2_600_000_000 - Double(d) * 60_000_000,
                period: "1Dutc"
            )
        }.filter { $0.timestampEpochSeconds <= tClose }

        let futureOI = (1...3).map { d in
            OKXOpenInterestPoint(
                timestampEpochSeconds: tClose + Double(d) * 86_400.0,
                openInterestContracts: 95_000,
                openInterestCoin: 950,
                openInterestUSD: 6_500_000_000,
                period: "1Dutc"
            )
        }

        let prefixFunding = (0..<14).map { i in
            OKXFundingPoint(
                fundingTimeEpochSeconds: tClose - Double(14 - i) * 28_800.0,
                fundingRate: 0.0001 + Double(i) * 0.00001,
                realizedRate: 0.0001 + Double(i) * 0.00001
            )
        }
        let futureFunding = (1...4).map { i in
            OKXFundingPoint(
                fundingTimeEpochSeconds: tClose + Double(i) * 28_800.0,
                fundingRate: 0.0045,
                realizedRate: 0.0045
            )
        }

        let snapPrefix = OKXDerivativesSnapshot(
            instId: "BTC-USDT-SWAP",
            currentFundingRate: -0.0008, // Ignored in causal replay mode (`isLiveEvaluation: false`)
            nextFundingTimeEpochSeconds: tClose + 28_800,
            liveOpenInterestUSD: 2_400_000_000,
            fundingHistory: prefixFunding,
            openInterestHistory: prefixOI,
            fetchedAtEpochSeconds: tClose
        )
        let snapWithFuture = OKXDerivativesSnapshot(
            instId: "BTC-USDT-SWAP",
            currentFundingRate: 0.0099, // Radically different live rate — must NOT leak when `isLiveEvaluation: false`!
            nextFundingTimeEpochSeconds: tClose + 90_000,
            liveOpenInterestUSD: 9_900_000_000,
            fundingHistory: prefixFunding + futureFunding,
            openInterestHistory: prefixOI + futureOI,
            fetchedAtEpochSeconds: tClose + 250_000
        )

        let prefixBars = Array(bars[0...cut])
        let okxPrefix = PositioningAnalyzer.analyzeOKX(
            snapshot: snapPrefix,
            candles: prefixBars,
            timeframe: .h1,
            isLiveEvaluation: false
        )
        let okxUpTo = PositioningAnalyzer.analyzeOKX(
            snapshot: snapPrefix,
            candles: bars,
            upTo: cut,
            timeframe: .h1,
            isLiveEvaluation: false
        )
        let okxFuturePolluted = PositioningAnalyzer.analyzeOKX(
            snapshot: snapWithFuture,
            candles: bars,
            upTo: cut,
            timeframe: .h1,
            isLiveEvaluation: false
        )

        XCTAssertEqual(okxUpTo, okxPrefix, "OKX causal analyzeOKX must be prefix-invariant across upTo vs slice")
        XCTAssertEqual(okxFuturePolluted, okxPrefix, "Appending future OI, future funding, and altered live currentFundingRate must not affect causal OKX output")

        // CFTC COT prefix invariance (Friday 20:30 UTC publication boundary)
        let week: TimeInterval = 7 * 86_400
        let causalCOT = (0..<6).map { w in
            let tuesday = tClose - Double(6 - w) * week
            let fridayRelease = tuesday + 3 * 86_400 + 20.5 * 3_600
            return CFTCCOTRecord(
                contractCode: "088691",
                marketName: "GOLD - COMEX",
                dataset: .disaggregatedFuturesOnly,
                reportDateEpochSeconds: tuesday,
                publishedAtEpochSeconds: fridayRelease,
                openInterest: 500_000,
                institutionalLong: 220_000 + Double(w) * 8_000,
                institutionalShort: 80_000,
                nonReportableLong: 25_000,
                nonReportableShort: 50_000
            )
        }
        let futureCOT = [
            CFTCCOTRecord(
                contractCode: "088691",
                marketName: "GOLD - COMEX",
                dataset: .disaggregatedFuturesOnly,
                reportDateEpochSeconds: tClose - 86_400, // Tuesday snapshot NOT yet published until Friday 20:30 UTC!
                publishedAtEpochSeconds: tClose + 36_000, // Strictly after tClose
                openInterest: 500_000,
                institutionalLong: 10_000,
                institutionalShort: 380_000, // Opposite extreme sentiment
                nonReportableLong: 180_000,
                nonReportableShort: 5_000
            )
        ]

        let cotPrefix = PositioningAnalyzer.analyzeCFTCCOT(records: causalCOT, asOfEpochSeconds: tClose)
        let cotWithFuture = PositioningAnalyzer.analyzeCFTCCOT(records: causalCOT + futureCOT, asOfEpochSeconds: tClose)
        XCTAssertNotNil(cotPrefix)
        XCTAssertEqual(cotWithFuture, cotPrefix, "Unpublished/future Friday-released CFTC COT records must never leak into causal evaluation")
    }

    // MARK: - 7. End-to-End SignalEngine.analyze & evaluateSanitized Prefix Invariance

    func testEndToEndSignalEngineEvaluateSanitizedAndAnalyzePrefixInvariance() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let full = makeRichMultiPhaseSeries(startPrice: 60_250.0, stepPrice: 110.0, stepSeconds: 3_600, withVolume: true)
        let cut = 56 // Breakout bar (56 % 12 == 8) guaranteed to emit a rich TradeSignal
        let prefixBars = Array(full[0...cut])
        let tClose = prefixBars[cut].closeTimeEpochSeconds

        // Causal inputs <= tClose
        let pastMacro = EconomicEvent(
            semanticKey: "US|cpi|2026-07-08-past",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: tClose - 3_600.0,
            actual: 2.7,
            forecast: 3.1,
            previous: 3.2
        )
        let pastNews = BreakingNewsItem(
            id: "news-past-1",
            title: "Bitcoin ETF inflows accelerate across institutional desks",
            summary: "Spot demand surges",
            source: "Wire",
            publishedEpochSeconds: tClose - 1_800.0,
            affectedAssets: ["BTC/USDT"],
            sentiment: .bullish,
            polarityScore: 0.75,
            matchedKeywords: ["inflows", "surges"]
        )

        // Future inputs strictly AFTER tClose (and outside pre-news blackout window!)
        let futureMacro = EconomicEvent(
            semanticKey: "US|cpi|2026-07-09-future",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: tClose + 7_200.0,
            actual: 4.9,
            forecast: 3.0,
            previous: 3.1
        )
        let futureNews = BreakingNewsItem(
            id: "news-future-1",
            title: "Bitcoin crashes sharply on emergency regulatory ban fears",
            summary: "Flash crash liquidation cascade",
            source: "Wire",
            publishedEpochSeconds: tClose + 3_600.0,
            affectedAssets: ["BTC/USDT"],
            sentiment: .bearish,
            polarityScore: -0.95,
            matchedKeywords: ["crashes", "ban", "liquidation"]
        )
        let futureCOT = CFTCCOTRecord(
            contractCode: "133741",
            marketName: "BITCOIN - CME",
            dataset: .tradersInFinancialFutures,
            reportDateEpochSeconds: tClose - 86_400,
            publishedAtEpochSeconds: tClose + 86_400,
            openInterest: 30_000,
            institutionalLong: 1_000,
            institutionalShort: 25_000,
            nonReportableLong: 10_000,
            nonReportableShort: 500
        )

        // Open forming bar after tClose
        let openFutureBar = makeBar(
            openTime: tClose,
            step: 3_600,
            open: prefixBars[cut].close,
            high: prefixBars[cut].close * 1.12,
            low: prefixBars[cut].close * 0.85,
            close: prefixBars[cut].close * 0.88,
            volume: 9_999,
            isClosed: false
        )
        let futureClosedBars = mutateFutureBars(full, after: cut)

        let cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2)

        // 7a. End-to-end SignalEngine.analyze
        let outPrefix = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: prefixBars,
            rawHTFCandles: [],
            timeframe: .h1,
            htfTimeframe: .h4,
            cftcCOTRecords: [],
            calendarEvents: [pastMacro],
            breakingNews: [pastNews],
            config: cfg,
            dataProvider: "Fixture",
            serverNowEpochSeconds: tClose,
            isLiveEvaluation: false
        )
        let outWithFuture = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: futureClosedBars + [openFutureBar],
            rawHTFCandles: [],
            timeframe: .h1,
            htfTimeframe: .h4,
            cftcCOTRecords: [futureCOT],
            calendarEvents: [pastMacro, futureMacro],
            breakingNews: [pastNews, futureNews],
            config: cfg,
            dataProvider: "Fixture",
            serverNowEpochSeconds: tClose,
            isLiveEvaluation: false
        )

        let sigPrefix = try XCTUnwrap(outPrefix.signal, "Expected non-nil TradeSignal at breakout bar t=\(cut)")
        XCTAssertEqual(outWithFuture.signal, sigPrefix, "End-to-end SignalEngine.analyze must be strictly prefix-invariant against future candles, open bars, COT, calendar & news")
        XCTAssertEqual(outWithFuture.regimeAssessment, outPrefix.regimeAssessment)
        XCTAssertEqual(outWithFuture.activeTraps, outPrefix.activeTraps)
        XCTAssertEqual(outWithFuture.macroImpulse, outPrefix.macroImpulse)

        // 7b. Direct SignalEngine.evaluateSanitized with prefix-only vs future-appended calendarEvents & breakingNews
        let evalPrefix = SignalEngine.evaluateSanitized(
            asset: btc,
            entryCandles: prefixBars,
            htfCandles: [],
            timeframe: .h1,
            htfTimeframe: .h4,
            positioning: nil,
            calendarEvents: [pastMacro],
            breakingNews: [pastNews],
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: tClose,
            isLiveEvaluation: false
        )
        let evalFuture = SignalEngine.evaluateSanitized(
            asset: btc,
            entryCandles: prefixBars,
            htfCandles: [],
            timeframe: .h1,
            htfTimeframe: .h4,
            positioning: nil,
            calendarEvents: [pastMacro, futureMacro],
            breakingNews: [pastNews, futureNews],
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: tClose,
            isLiveEvaluation: false
        )

        XCTAssertNotNil(evalPrefix)
        XCTAssertEqual(evalFuture, evalPrefix, "SignalEngine.evaluateSanitized must ignore future calendar events and future breaking news")
    }

    // MARK: - 8. v3.1 Every-Bar Regime Hysteresis & Causal HTF Cutoff Prefix Invariance

    func testMarketRegimeClassifierHysteresisEveryBarPrefixInvariance() {
        // Build a 110-bar series that transitions across calm mean-reversion, boundary-oscillating trend ramps,
        // a temporary elevated-volatility pocket, cooling mean-reversion, and a final single-bar crisis shock.
        var series: [Candle] = []
        series.reserveCapacity(110)
        var price = 100.0
        for i in 0..<110 {
            let openTs = Self.mondayBaseUTC + Double(i) * 3_600.0
            let open = price
            let close: Double
            let rangePad: Double
            if i < 28 {
                // Choppy mean-reverting range
                close = 100.0 + ((i % 2 == 0) ? 0.65 : -0.60)
                rangePad = 0.35
            } else if i < 55 {
                // Smooth directional trend ramp crossing ER hysteresis bands
                close = open + ((i % 5 == 0) ? -0.30 : 0.95)
                rangePad = 0.40
            } else if i < 72 {
                // Elevated volatility pocket (wider ranges without crashing)
                let swing: Double = (i % 2 == 0) ? 3.2 : -2.9
                close = open + swing
                rangePad = 1.6
            } else if i < 108 {
                // Cooled rotational mean reversion
                close = open + ((i % 2 == 0) ? 0.55 : -0.52)
                rangePad = 0.30
            } else {
                // Terminal crisis shock bar (-15% crash on final bar 109)
                close = (i == 108) ? (open - 0.25) : (open * 0.85)
                rangePad = (i == 109) ? 1.5 : 0.30
            }
            let hi = max(open, close) + rangePad
            let lo = max(1.0, min(open, close) - rangePad)
            series.append(makeBar(openTime: openTs, step: 3_600.0, open: open, high: hi, low: lo, close: close, volume: 600.0))
            price = close
        }

        var observedRegimes = Set<MarketRegime>()
        for t in 20..<series.count {
            let prefixOnly = Array(series[0...t])
            let mutatedFuture = mutateFutureBars(series, after: t)

            let regPrefix = MarketRegimeClassifier.classify(candles: prefixOnly, marketClass: .crypto, timeframe: .h1)
            let regUpTo = MarketRegimeClassifier.classify(candles: series, upTo: t, marketClass: .crypto, timeframe: .h1)
            let regMutated = MarketRegimeClassifier.classify(candles: mutatedFuture, upTo: t, marketClass: .crypto, timeframe: .h1)

            XCTAssertEqual(regUpTo, regPrefix, "MarketRegimeClassifier hysteresis must be bit-for-bit prefix-invariant at every bar t=\(t)")
            XCTAssertEqual(regMutated, regPrefix, "Mutating bars strictly after t=\(t) must never alter MarketRegimeClassifier state at t=\(t)")
            observedRegimes.insert(regPrefix.regime)
        }

        XCTAssertTrue(observedRegimes.contains(.meanReverting), "Series must exercise .meanReverting")
        XCTAssertTrue(observedRegimes.contains(.trending), "Series must exercise .trending")
        XCTAssertTrue(observedRegimes.contains(.highVol), "Series must exercise .highVol")
        XCTAssertTrue(observedRegimes.contains(.crisis), "Series must exercise .crisis fast trip")
    }

    func testSignalEngineCausalHTFCutoffAndLocationPrefixInvariance() throws {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let fullEntry = makeRichMultiPhaseSeries(startPrice: 60_250.0, stepPrice: 110.0, stepSeconds: 3_600, withVolume: true)
        let cut = 56
        let prefixEntry = Array(fullEntry[0...cut])
        let tClose = prefixEntry[cut].closeTimeEpochSeconds

        // Build 32 closed causal 4H HTF bars ending strictly <= tClose, plus 10 extreme future 4H bars > tClose
        let htfStep: TimeInterval = 14_400.0
        let htfStart = tClose - Double(32) * htfStep
        var causalHTF: [Candle] = []
        for i in 0..<32 {
            let openTs = htfStart + Double(i) * htfStep
            let base = 58_500.0 + Double(i) * 140.0 + ((i % 4 == 2) ? -180.0 : 90.0)
            causalHTF.append(makeBar(
                openTime: openTs,
                step: htfStep,
                open: base,
                high: base + 420.0,
                low: base - 260.0,
                close: base + 220.0,
                volume: 2_500.0
            ))
        }
        var futureHTF: [Candle] = []
        for j in 0..<10 {
            let openTs = tClose + Double(j) * htfStep
            // Massive opposite crash & extreme range strictly in the future
            let base = 35_000.0 - Double(j) * 1_500.0
            futureHTF.append(makeBar(
                openTime: openTs,
                step: htfStep,
                open: base + 2_000.0,
                high: base + 4_500.0,
                low: base - 3_000.0,
                close: base - 2_000.0,
                volume: 18_000.0
            ))
        }

        let cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2)
        let outPrefix = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: prefixEntry,
            rawHTFCandles: causalHTF,
            timeframe: .h1,
            htfTimeframe: .h4,
            config: cfg,
            dataProvider: "Fixture",
            serverNowEpochSeconds: tClose,
            isLiveEvaluation: false
        )
        let outWithFutureHTF = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: mutateFutureBars(fullEntry, after: cut),
            rawHTFCandles: causalHTF + futureHTF,
            timeframe: .h1,
            htfTimeframe: .h4,
            config: cfg,
            dataProvider: "Fixture",
            serverNowEpochSeconds: tClose,
            isLiveEvaluation: false
        )

        let sigPrefix = try XCTUnwrap(outPrefix.signal, "Expected signal at breakout bar t=\(cut) with HTF context")
        XCTAssertEqual(outWithFutureHTF.signal, sigPrefix, "Future HTF bars strictly after last entry bar close must never leak into HTF dealing-range location or levels")

        // Also test direct evaluateSanitized with future HTF candles included even when nowEpochSeconds is far in the future
        let evalPrefix = SignalEngine.evaluateSanitized(
            asset: btc,
            entryCandles: prefixEntry,
            htfCandles: causalHTF,
            timeframe: .h1,
            htfTimeframe: .h4,
            positioning: nil,
            calendarEvents: [],
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: tClose + 86_400.0,
            isLiveEvaluation: false
        )
        let evalWithFutureHTF = SignalEngine.evaluateSanitized(
            asset: btc,
            entryCandles: prefixEntry,
            htfCandles: causalHTF + futureHTF,
            timeframe: .h1,
            htfTimeframe: .h4,
            positioning: nil,
            calendarEvents: [],
            config: cfg,
            dataProvider: "Fixture",
            isMarketClosed: false,
            nowEpochSeconds: tClose + 86_400.0,
            isLiveEvaluation: false
        )
        XCTAssertNotNil(evalPrefix)
        XCTAssertEqual(evalWithFutureHTF, evalPrefix, "evaluateSanitized must clamp HTF bars strictly to <= min(lastBarCloseTime, nowEpochSeconds)")
    }
}
