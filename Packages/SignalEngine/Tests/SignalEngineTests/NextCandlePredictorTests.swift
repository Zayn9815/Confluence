import Foundation
import XCTest
@testable import SignalEngine

final class NextCandlePredictorTests: XCTestCase {
    private let btcAsset = WatchlistDefaults.descriptor(for: "BTC/USDT")!
    private let eurAsset = WatchlistDefaults.descriptor(for: "EUR/USD")!
    private let gbpAsset = WatchlistDefaults.descriptor(for: "GBP/USD")!
    private let us500Asset = WatchlistDefaults.descriptor(for: "US500")!

    /// Wednesday 2026-06-10 13:00:00 UTC (09:00 EDT — London/NY overlap, away from funding/rollover/US auction).
    private let cleanSessionAnchor: TimeInterval = 1_781_096_400

    // MARK: - 1. CandleClockStateMachine Exact Non-Overlapping Boundaries

    func testCandleClockExactBoundariesFor1m3m5mAndWSWake() {
        let base: TimeInterval = 1_781_096_400 // exact multiple of 300s (13:00:00 UTC)

        // 1m: settlement [0, 1.5), early [1.5, 15], pullback (15, 21], lockout (21, 48), prep [48, 60)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 0.0).phase, .settlementHold)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 1.49).phase, .settlementHold)
        // WS bar-close event wakes immediately out of settlementHold into earlyBarEntry
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 0.2, didReceiveBarCloseEvent: true).phase, .earlyBarEntry)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 1.5).phase, .earlyBarEntry)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 15.0).phase, .earlyBarEntry)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 15.01).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 21.0).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 21.01).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 47.99).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 48.0).phase, .preClosePrep)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: base + 59.9).phase, .preClosePrep)

        // 3m: early <= 45s, pullback <= 63s (35%), lockout < 165s, prep [165, 180)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 45.0).phase, .earlyBarEntry)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 45.1).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 63.0).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 63.1).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 164.9).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m3, serverNowEpochSeconds: base + 165.0).phase, .preClosePrep)

        // 5m: early <= 75s, pullback <= 120s (40%), lockout < 285s, prep [285, 300)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 75.0).phase, .earlyBarEntry)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 75.1).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 120.0).phase, .midBarPullbackOnly)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 120.1).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 284.9).phase, .lateBarLockout)
        XCTAssertEqual(CandleClockStateMachine.evaluate(timeframe: .m5, serverNowEpochSeconds: base + 285.0).phase, .preClosePrep)
    }

    // MARK: - 2. ScalpAntiFlipGuard Pure Struct 2-Stage Rejection, Invalidation, Runaway & Cutoff

    func testScalpAntiFlipGuardTwoStageRejectionNeverFiresIntoAdverseVelocity() {
        let barOpen: TimeInterval = cleanSessionAnchor
        // BUY: open = 100, ATR = 1.0, band = [99.65, 99.80], invalidation = 99.50 (0.15 below 99.65)
        var guardState = ScalpAntiFlipGuard(
            symbol: "BTC/USDT",
            timeframe: .m1,
            lockedDirection: .long,
            barOpenEpochSeconds: barOpen,
            barOpenPrice: 100.0,
            atr7: 1.0,
            marginBandLow: 99.65,
            marginBandHigh: 99.80
        )

        // Stage 1: enters margin band going down — MUST NOT trigger immediately
        let t1 = guardState.processTick(price: 99.78, tickEpochSeconds: barOpen + 4.0)
        XCTAssertEqual(t1.currentState, .inMarginZone(extremePrice: 99.78))
        XCTAssertFalse(t1.currentState.isTriggered)

        // Continues falling inside band — updates extreme, still MUST NOT trigger
        let t2 = guardState.processTick(price: 99.68, tickEpochSeconds: barOpen + 6.0)
        XCTAssertEqual(t2.currentState, .inMarginZone(extremePrice: 99.68))
        XCTAssertFalse(t2.currentState.isTriggered)

        // Small bounce < 0.07 * ATR (only +0.03) — 1 favorable tick is not enough
        let t3 = guardState.processTick(price: 99.71, tickEpochSeconds: barOpen + 8.0)
        XCTAssertEqual(t3.currentState, .inMarginZone(extremePrice: 99.68))
        XCTAssertEqual(guardState.consecutiveFavorableTicks, 1)

        // Stage 2: bounce >= 0.07 * ATR (99.68 + 0.08 = 99.76) -> TRIGGERS EXECUTE
        let t4 = guardState.processTick(price: 99.76, tickEpochSeconds: barOpen + 10.0)
        XCTAssertEqual(t4.currentState, .marginRejectedTrigger(triggerPrice: 99.76))
        XCTAssertTrue(t4.currentState.isTriggered)

        // Direction stays locked and terminal state stays immutable on subsequent ticks
        let t5 = guardState.processTick(price: 99.40, tickEpochSeconds: barOpen + 14.0)
        XCTAssertEqual(t5.currentState, .marginRejectedTrigger(triggerPrice: 99.76))
        XCTAssertEqual(guardState.lockedDirection, .long)
    }

    func testScalpAntiFlipGuardInvalidationRunawayAndCutoff() {
        let barOpen: TimeInterval = cleanSessionAnchor

        // A. 0.15 * ATR invalidation slice past far edge (bandLow 99.65 - 0.15 = 99.50)
        var invGuard = ScalpAntiFlipGuard(
            symbol: "BTC/USDT",
            timeframe: .m1,
            lockedDirection: .long,
            barOpenEpochSeconds: barOpen,
            barOpenPrice: 100.0,
            atr7: 1.0,
            marginBandLow: 99.65,
            marginBandHigh: 99.80
        )
        _ = invGuard.processTick(price: 99.72, tickEpochSeconds: barOpen + 3.0)
        let breached = invGuard.processTick(price: 99.49, tickEpochSeconds: barOpen + 5.0)
        XCTAssertEqual(breached.currentState, .invalidatedTooDeep(breachPrice: 99.49))

        // B. 0.45 * ATR runaway cancel without dipping into margin
        var runGuard = ScalpAntiFlipGuard(
            symbol: "BTC/USDT",
            timeframe: .m1,
            lockedDirection: .long,
            barOpenEpochSeconds: barOpen,
            barOpenPrice: 100.0,
            atr7: 1.0,
            marginBandLow: 99.65,
            marginBandHigh: 99.80
        )
        let runaway = runGuard.processTick(price: 100.46, tickEpochSeconds: barOpen + 7.0)
        XCTAssertEqual(runaway.currentState, .missedRunaway(peakPrice: 100.46))

        // C. 35% cutoff cancel on 1m (> 21s)
        var cutGuard = ScalpAntiFlipGuard(
            symbol: "BTC/USDT",
            timeframe: .m1,
            lockedDirection: .long,
            barOpenEpochSeconds: barOpen,
            barOpenPrice: 100.0,
            atr7: 1.0,
            marginBandLow: 99.65,
            marginBandHigh: 99.80
        )
        let expired = cutGuard.processTick(price: 99.90, tickEpochSeconds: barOpen + 22.0)
        XCTAssertEqual(expired.currentState, .missedCutoff(elapsedSeconds: 22.0))
    }

    // MARK: - 3. ScalpRegimeVetoEngine Dead-Tape, OTC Spread Fallback, Funding & Asian Vetoes

    func testRegimeVetoDeadTapeCrypto5_2BpsFloorAndOTCSpreadFallback() {
        // Dead tape: ATR(10) ~ 2 bps on BTC 1m -> must veto (< 5.2 bps)
        let deadBars = makeTrendingBars(
            count: 50,
            startPrice: 100_000.0,
            stepPrice: 5.0,
            barRange: 20.0, // 2 bps
            timeframe: .m1,
            endEpoch: cleanSessionAnchor
        )
        let deadVeto = ScalpRegimeVetoEngine.evaluate(
            asset: btcAsset,
            timeframe: .m1,
            candles: deadBars,
            serverNowEpochSeconds: cleanSessionAnchor + 2.0
        )
        XCTAssertTrue(deadVeto.isVetoed)
        XCTAssertTrue(deadVeto.reasons.contains { $0.code == .deadTapeATRFloor })

        // Active 1m tape: ATR(10) ~ 10 bps (below old 21 bps swing floor, above new 5.2 bps scalp floor) -> NOT vetoed for dead tape
        let activeBars = makeTrendingBars(
            count: 50,
            startPrice: 100_000.0,
            stepPrice: 35.0,
            barRange: 100.0, // 10 bps
            timeframe: .m1,
            endEpoch: cleanSessionAnchor
        )
        let activeVeto = ScalpRegimeVetoEngine.evaluate(
            asset: btcAsset,
            timeframe: .m1,
            candles: activeBars,
            serverNowEpochSeconds: cleanSessionAnchor + 2.0
        )
        XCTAssertFalse(activeVeto.reasons.contains { $0.code == .deadTapeATRFloor })

        // OTC FX spread fallback sets isSpreadEstimated = true
        let eurBars = makeTrendingBars(
            count: 50,
            startPrice: 1.10000,
            stepPrice: 0.00012,
            barRange: 0.00040,
            timeframe: .m1,
            endEpoch: cleanSessionAnchor,
            volume: nil
        )
        let eurVeto = ScalpRegimeVetoEngine.evaluate(
            asset: eurAsset,
            timeframe: .m1,
            candles: eurBars,
            serverNowEpochSeconds: cleanSessionAnchor + 2.0,
            payoffMode: .spotCFD
        )
        XCTAssertTrue(eurVeto.spread.isSpreadEstimated)
        XCTAssertGreaterThan(eurVeto.spread.effectiveSpreadBps, 0.0)
    }

    func testRegimeVetoCryptoFundingAndEURUSDAsianDeadHoursAndNewsBlackout() {
        // 1. Crypto funding settlement at 08:00 UTC (2026-06-10 07:58 UTC = -2m)
        let fundingEpoch = makeUTCEpoch(year: 2026, month: 6, day: 10, hour: 7, minute: 58)
        let btcBars = makeTrendingBars(count: 45, startPrice: 100_000, stepPrice: 40, barRange: 100, timeframe: .m1, endEpoch: fundingEpoch)
        let fundingVeto = ScalpRegimeVetoEngine.evaluate(
            asset: btcAsset,
            timeframe: .m1,
            candles: btcBars,
            serverNowEpochSeconds: fundingEpoch + 2.0
        )
        XCTAssertTrue(fundingVeto.reasons.contains { $0.code == .cryptoFundingSettlement })

        // 2. EUR/USD & GBP/USD Asian dead hours (02:00 UTC)
        let asianEpoch = makeUTCEpoch(year: 2026, month: 6, day: 10, hour: 2, minute: 0)
        let fxBars = makeTrendingBars(count: 45, startPrice: 1.1000, stepPrice: 0.0001, barRange: 0.00035, timeframe: .m1, endEpoch: asianEpoch, volume: nil)
        let eurAsian = ScalpRegimeVetoEngine.evaluate(asset: eurAsset, timeframe: .m1, candles: fxBars, serverNowEpochSeconds: asianEpoch + 2.0)
        let gbpAsian = ScalpRegimeVetoEngine.evaluate(asset: gbpAsset, timeframe: .m1, candles: fxBars, serverNowEpochSeconds: asianEpoch + 2.0)
        XCTAssertTrue(eurAsian.reasons.contains { $0.code == .asianDeadHours })
        XCTAssertTrue(gbpAsian.reasons.contains { $0.code == .asianDeadHours })

        // 3. US Open 5m auction (09:32 EDT = 13:32 UTC on 2026-06-10)
        let usOpenEpoch = makeUTCEpoch(year: 2026, month: 6, day: 10, hour: 13, minute: 32)
        let idxBars = makeTrendingBars(count: 45, startPrice: 5_500.0, stepPrice: 1.5, barRange: 4.0, timeframe: .m1, endEpoch: usOpenEpoch)
        let usOpenVeto = ScalpRegimeVetoEngine.evaluate(asset: us500Asset, timeframe: .m1, candles: idxBars, serverNowEpochSeconds: usOpenEpoch + 2.0)
        XCTAssertTrue(usOpenVeto.reasons.contains { $0.code == .usOpenAuction })

        // 4. High-impact exact-clock news blackout [-15m, +5m]
        let cpiEvent = EconomicEvent(
            semanticKey: "US|cpi|2026-06-10",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI YoY",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: cleanSessionAnchor + 600.0 // 10 minutes ahead
        )
        let newsBars = makeTrendingBars(count: 45, startPrice: 100_000, stepPrice: 40, barRange: 100, timeframe: .m1, endEpoch: cleanSessionAnchor)
        let newsVeto = ScalpRegimeVetoEngine.evaluate(
            asset: btcAsset,
            timeframe: .m1,
            candles: newsBars,
            serverNowEpochSeconds: cleanSessionAnchor + 2.0,
            calendarEvents: [cpiEvent]
        )
        XCTAssertTrue(newsVeto.reasons.contains { $0.code == .macroNewsBlackout })
    }

    // MARK: - 4. TrapLifecycleEngine 20 / 16 / 14 Bar Scalp Lifetime Fix

    func testTrapLifecycleScalpLifetime20_16_14AndMainInvariance() {
        for (tf, expectedBars) in [(Timeframe.m1, 20.0), (Timeframe.m3, 16.0), (Timeframe.m5, 14.0)] {
            var bars = makeTrendingBars(
                count: 25,
                startPrice: 99_800,
                stepPrice: 5.0,
                barRange: 40.0,
                timeframe: tf,
                endEpoch: cleanSessionAnchor
            )
            // Force a clean Osler round-number bull trap on the last bar piercing 100,000
            let last = bars[bars.count - 1]
            bars[bars.count - 1] = Candle(
                openTimeEpochSeconds: last.openTimeEpochSeconds,
                closeTimeEpochSeconds: last.closeTimeEpochSeconds,
                open: 99_990.0,
                high: 100_080.0,
                low: 99_940.0,
                close: 99_955.0,
                volume: 500.0,
                isClosed: true
            )
            let ict = CausalICTDetector.analyze(candles: bars, swingWing: 1)
            let traps = TrapLifecycleEngine.evaluate(
                symbol: "BTC/USDT",
                roundNumberStep: 1_000.0,
                candles: bars,
                ict: ict
            )
            let lastTrap = try? XCTUnwrap(traps.last)
            XCTAssertNotNil(lastTrap, "Expected Osler trap on \(tf.displayLabel)")
            if let trap = lastTrap {
                let lifetimeSeconds = trap.expiresAtEpochSeconds - trap.triggerEpochSeconds
                XCTAssertEqual(lifetimeSeconds, tf.seconds * expectedBars, accuracy: 1.0, "Expected \(expectedBars) bars on \(tf.displayLabel)")
            }
        }

        // Verify 15m Main Scanner trap lifetime remains >= 12h untouched
        var m15Bars = makeTrendingBars(count: 25, startPrice: 99_800, stepPrice: 5.0, barRange: 40.0, timeframe: .m15, endEpoch: cleanSessionAnchor)
        let last15 = m15Bars[m15Bars.count - 1]
        m15Bars[m15Bars.count - 1] = Candle(
            openTimeEpochSeconds: last15.openTimeEpochSeconds,
            closeTimeEpochSeconds: last15.closeTimeEpochSeconds,
            open: 99_990.0,
            high: 100_080.0,
            low: 99_940.0,
            close: 99_955.0,
            volume: 500.0,
            isClosed: true
        )
        let m15Traps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: m15Bars,
            ict: CausalICTDetector.analyze(candles: m15Bars)
        )
        if let trap = m15Traps.last {
            XCTAssertGreaterThanOrEqual(trap.expiresAtEpochSeconds - trap.triggerEpochSeconds, 12.0 * 3_600.0)
        }
    }

    // MARK: - 5. 60-Bar ±0.22 Micro-Regime Stability, OTC Re-Normalization & Prefix Invariance

    func testMicroRegime60BarDeadbandAndOTCCluster4Renormalization() {
        // Alternating +/- returns -> strong negative rho1 <= -0.22 -> meanReverting
        var meanRevBars: [Candle] = []
        var px = 100.0
        for i in 0..<65 {
            let open = px
            let delta = (i % 2 == 0) ? 0.50 : -0.48
            let close = open + delta
            let hi = max(open, close) + 0.10
            let lo = min(open, close) - 0.10
            let t0 = cleanSessionAnchor - Double(65 - i) * 60.0
            meanRevBars.append(Candle(openTimeEpochSeconds: t0, closeTimeEpochSeconds: t0 + 60.0, open: open, high: hi, low: lo, close: close, volume: 100, isClosed: true))
            px = close
        }
        let mrRegime = NextCandleFeatureExtractor.computeMicroRegime60(candles: meanRevBars, atr7: 0.70)
        XCTAssertLessThanOrEqual(mrRegime.lag1Autocorrelation60, -0.22)
        XCTAssertEqual(mrRegime.kind, .meanReverting)

        // OTC FX: Cluster 4 weight must be 0.0 and active weights sum strictly to 1.0 (35/40/25)
        let fxBars = makeTrendingBars(count: 70, startPrice: 1.1000, stepPrice: 0.00015, barRange: 0.00035, timeframe: .m1, endEpoch: cleanSessionAnchor, volume: nil)
        let fxFeatures = NextCandleFeatureExtractor.extract(
            asset: eurAsset,
            timeframe: .m1,
            candles: fxBars,
            historicalResolvedCount: 12,
            historicalWins: 8
        )
        XCTAssertNotNil(fxFeatures)
        if let f = fxFeatures {
            let flowCluster = f.clusters.last!
            XCTAssertEqual(flowCluster.weight, 0.0, accuracy: 1e-9)
            XCTAssertFalse(flowCluster.isAvailable)
            let totalWeight = f.clusters.reduce(0.0) { $0 + $1.weight }
            XCTAssertEqual(totalWeight, 1.0, accuracy: 1e-9)
            XCTAssertEqual(f.hitRate.displayLabel, "Warmup (12/40)")
            XCTAssertNil(f.hitRate.winRate)
        }

        // Prefix invariance: evaluating at index 50 on 51 bars == evaluating upTo: 50 on 70 bars
        let prefix50 = NextCandleFeatureExtractor.extract(asset: eurAsset, timeframe: .m1, candles: Array(fxBars[0...50]))
        let fullAt50 = NextCandleFeatureExtractor.extract(asset: eurAsset, timeframe: .m1, candles: fxBars, upTo: 50)
        XCTAssertEqual(prefix50, fullAt50)
    }

    // MARK: - 6. Unconditional Conditional Win-Rate Adverse Selection Rejection

    func testWickMarginRejectsAdverseSelectionWhenDipsLose() {
        // Construct 80 bars where:
        // - Bars that NEVER dip below open - 0.15*ATR close UP (open-entry wins ~50%)
        // - Every bar that dips >= 0.20*ATR below open crashes and closes BELOW open - 0.60*ATR (conditional win rate = 0%)
        var bars: [Candle] = []
        var price = 100.0
        for i in 0..<80 {
            let t0 = cleanSessionAnchor - Double(80 - i) * 60.0
            let open = price
            if i % 2 == 0 {
                // Clean green bar with tiny lower wick (no dip)
                let close = open + 0.60
                bars.append(Candle(openTimeEpochSeconds: t0, closeTimeEpochSeconds: t0 + 60.0, open: open, high: close + 0.10, low: open - 0.05, close: close, volume: 100, isClosed: true))
                price = close
            } else {
                // Dipping bar that dumps straight through -> adverse selection!
                let close = open - 0.70
                bars.append(Candle(openTimeEpochSeconds: t0, closeTimeEpochSeconds: t0 + 60.0, open: open, high: open + 0.05, low: close - 0.05, close: close, volume: 100, isClosed: true))
                price = close + 0.70 // keep price stationary
            }
        }
        let (openWR, dipResults) = WickMarginAnalyzer.computeUnconditionalConditionalWinRates(
            direction: .long,
            bars: bars,
            atr7: 0.70,
            spreadCost: 0.0
        )
        XCTAssertGreaterThan(openWR, 0.40)
        XCTAssertTrue(dipResults.allSatisfy { !$0.beatsOpenEntry }, "Adverse-selection dipping bars must NOT confirm WAIT FOR MARGIN")
    }

    // MARK: - 7. NextCandleWalkForwardHarness PenetrationBuffer Anti-Illusion & Gap-Through Test

    func testWalkForwardPenetrationBufferPreventsFillIllusionAndRejectsGapThrough() {
        let baseBars = makeTrendingBars(count: 50, startPrice: 100.0, stepPrice: 0.20, barRange: 0.60, timeframe: .m1, endEpoch: cleanSessionAnchor)
        let features = NextCandleFeatureExtractor.extract(asset: btcAsset, timeframe: .m1, candles: baseBars)!
        let clock = CandleClockStateMachine.evaluate(timeframe: .m1, serverNowEpochSeconds: cleanSessionAnchor + 2.0, didReceiveBarCloseEvent: true)
        let veto = ScalpRegimeVetoEngine.evaluate(asset: btcAsset, timeframe: .m1, candles: baseBars, serverNowEpochSeconds: cleanSessionAnchor + 2.0)

        let target = 109.50
        let invalidation = 109.10
        let syntheticVerdict = NextCandleScalpVerdict(
            symbol: btcAsset.symbol,
            marketClass: btcAsset.marketClass,
            timeframe: .m1,
            payoffMode: .fixedExpiry,
            verdict: .waitForMarginBuy,
            direction: .long,
            confirmationStamp: .confirmed,
            isArmedPreview: false,
            clock: clock,
            targetBarOpenEpochSeconds: cleanSessionAnchor,
            targetBarCloseEpochSeconds: cleanSessionAnchor + 60.0,
            referenceOpenPrice: 109.80,
            immediateEntryPrice: nil,
            marginTargetPrice: target,
            marginBandLow: 109.40,
            marginBandHigh: 109.60,
            invalidationPrice: invalidation,
            deltaFromOpenPrice: -0.30,
            convictionScore: 72.0,
            pillarAgreementPercent: 75.0,
            pWick: 0.55,
            hitRate: ScalpHitRateSummary(resolvedCount: 0, wins: 0),
            fixedExpiryBreakevenWinRate: 0.5405,
            spread: veto.spread,
            primaryReason: "Test Margin",
            vetoResult: veto,
            trapResult: .clear,
            features: features,
            wickMargin: nil,
            spotProtectiveLevels: nil,
            antiFlipGuard: nil
        )

        // 1. Exact kiss of marginTarget WITHOUT penetrating by penetrationBuffer (0.05 * ATR) -> MUST be .notFilled
        let kissBar = Candle(
            openTimeEpochSeconds: cleanSessionAnchor,
            closeTimeEpochSeconds: cleanSessionAnchor + 60.0,
            open: 109.80,
            high: 110.20,
            low: target, // exact touch, zero penetration!
            close: 110.10,
            volume: 200,
            isClosed: true
        )
        let kissGraded = NextCandleWalkForwardHarness.gradeSingleBar(
            barIndex: 49,
            verdict: syntheticVerdict,
            nextBar: kissBar,
            penetrationBufferATRMultiple: 0.05
        )
        XCTAssertEqual(kissGraded?.outcome, .notFilled)
        XCTAssertEqual(kissGraded?.counterfactualImmediateWin, true)

        // 2. Gap-through open <= marginTarget -> MUST be .gappedThrough
        let gapBar = Candle(
            openTimeEpochSeconds: cleanSessionAnchor,
            closeTimeEpochSeconds: cleanSessionAnchor + 60.0,
            open: target - 0.05,
            high: 110.10,
            low: target - 0.10,
            close: 110.00,
            volume: 200,
            isClosed: true
        )
        let gapGraded = NextCandleWalkForwardHarness.gradeSingleBar(
            barIndex: 49,
            verdict: syntheticVerdict,
            nextBar: gapBar,
            penetrationBufferATRMultiple: 0.05
        )
        XCTAssertEqual(gapGraded?.outcome, .gappedThrough)

        // 3. Genuine penetration below target - buffer (above invalidation) & close > target -> .win
        let filledBar = Candle(
            openTimeEpochSeconds: cleanSessionAnchor,
            closeTimeEpochSeconds: cleanSessionAnchor + 60.0,
            open: 109.80,
            high: 110.20,
            low: target - (features.atr7 * 0.08),
            close: 110.05,
            volume: 200,
            isClosed: true
        )
        let winGraded = NextCandleWalkForwardHarness.gradeSingleBar(
            barIndex: 49,
            verdict: syntheticVerdict,
            nextBar: filledBar,
            penetrationBufferATRMultiple: 0.05
        )
        XCTAssertEqual(winGraded?.outcome, .win)
    }

    // MARK: - 8. Standalone FormingCandle Pre-Close Armed Preview

    func testStandaloneFormingCandleArmedPreviewDuringPreClosePrep() {
        let barOpen = cleanSessionAnchor
        let closed = makeTrendingBars(
            count: 65,
            startPrice: 100_000,
            stepPrice: 45,
            barRange: 110,
            timeframe: .m1,
            endEpoch: barOpen
        )
        let lastClose = closed.last!.close
        let forming = Candle(
            openTimeEpochSeconds: barOpen,
            closeTimeEpochSeconds: barOpen + 60.0,
            open: lastClose,
            high: lastClose + 95.0,
            low: lastClose - 15.0,
            close: lastClose + 80.0,
            volume: 300.0,
            isClosed: false
        )

        // At T = +52s (inside 1m preClosePrep [48s, 60s)), formingCandle is accepted for ARMED PREVIEW
        let input = NextCandleScalpInput(
            asset: btcAsset,
            timeframe: .m1,
            closedCandles: closed,
            formingCandle: forming,
            serverNowEpochSeconds: barOpen + 52.0
        )
        let verdict = NextCandleScalpEngine.evaluate(input)
        XCTAssertTrue(verdict.isArmedPreview)
        XCTAssertEqual(verdict.clock.phase, .preClosePrep)
        XCTAssertEqual(verdict.targetBarOpenEpochSeconds, barOpen + 60.0)
    }

    // MARK: - 9. ScalpTrapDefenseFilter Single-Bar Sweep 4-Gate Fade, 2-Bar Fakeout & Climax Absorption

    func testTrapDefenseSingleBarSweepFadeAndTwoBarFakeoutAndClimaxAbsorption() {
        // A. Single-bar upper wick sweep with all 4 gates passing -> flipToFade (.short)
        var sweepBars = makeTrendingBars(count: 25, startPrice: 100.0, stepPrice: 0.15, barRange: 0.50, timeframe: .m1, endEpoch: cleanSessionAnchor)
        let priorHigh = sweepBars.dropLast().suffix(15).map(\.high).max()!
        let last = sweepBars[sweepBars.count - 1]
        sweepBars[sweepBars.count - 1] = Candle(
            openTimeEpochSeconds: last.openTimeEpochSeconds,
            closeTimeEpochSeconds: last.closeTimeEpochSeconds,
            open: priorHigh - 0.10,
            high: priorHigh + 0.45, // >= 0.15 * ATR pierce
            low: priorHigh - 0.25,
            close: priorHigh - 0.18, // closes back inside, CLV <= 0.35, upper wick >= 55%
            volume: 300.0,
            isClosed: true
        )
        let fadeResult = ScalpTrapDefenseFilter.evaluate(
            timeframe: .m1,
            candles: sweepBars,
            atr7: 0.50,
            htfBias: .short,
            runwayClearanceATRForFade: { _ in 1.2 },
            orderFlowAlignmentForFade: { _ in .aligned }
        )
        XCTAssertEqual(fadeResult.action, .flipToFade)
        XCTAssertEqual(fadeResult.fadeDirection, .short)
        XCTAssertEqual(fadeResult.reclaimGatesPassedCount, 4)

        // Same sweep with conflicting order flow -> blocks chasing instead of fading
        let blockedResult = ScalpTrapDefenseFilter.evaluate(
            timeframe: .m1,
            candles: sweepBars,
            atr7: 0.50,
            htfBias: .short,
            runwayClearanceATRForFade: { _ in 1.2 },
            orderFlowAlignmentForFade: { _ in .conflicting }
        )
        XCTAssertEqual(blockedResult.action, .blockChasing)
        XCTAssertEqual(blockedResult.trappedDirection, .long)

        // B. 2-bar fakeout & reclaim
        var fakeoutBars = makeTrendingBars(count: 26, startPrice: 100.0, stepPrice: 0.10, barRange: 0.45, timeframe: .m1, endEpoch: cleanSessionAnchor)
        let prevRangeHigh = fakeoutBars[9..<24].map(\.high).max()!
        let b24 = fakeoutBars[24]
        let b25 = fakeoutBars[25]
        fakeoutBars[24] = Candle(
            openTimeEpochSeconds: b24.openTimeEpochSeconds,
            closeTimeEpochSeconds: b24.closeTimeEpochSeconds,
            open: prevRangeHigh - 0.05,
            high: prevRangeHigh + 0.25, // shallow <= 0.75 * ATR (0.50)
            low: prevRangeHigh - 0.08,
            close: prevRangeHigh + 0.12,
            volume: 250.0,
            isClosed: true
        )
        fakeoutBars[25] = Candle(
            openTimeEpochSeconds: b25.openTimeEpochSeconds,
            closeTimeEpochSeconds: b25.closeTimeEpochSeconds,
            open: prevRangeHigh + 0.10,
            high: prevRangeHigh + 0.15,
            low: prevRangeHigh - 0.25,
            close: prevRangeHigh - 0.18, // closes back inside and engulfs prev.open
            volume: 300.0,
            isClosed: true
        )
        let twoBar = ScalpTrapDefenseFilter.evaluate(
            timeframe: .m1,
            candles: fakeoutBars,
            atr7: 0.50,
            htfBias: .neutral,
            runwayClearanceATRForFade: { _ in 1.0 },
            orderFlowAlignmentForFade: { _ in .neutral }
        )
        XCTAssertEqual(twoBar.action, .blockChasing)
        XCTAssertEqual(twoBar.pattern, .twoBarFakeoutReclaim)
        XCTAssertEqual(twoBar.trappedDirection, .long)

        // C. Climax absorption (RVOL >= 2.5, body <= 28%, opposing wick >= 45% at extreme)
        var climaxBars = makeTrendingBars(count: 25, startPrice: 100.0, stepPrice: 0.10, barRange: 0.45, timeframe: .m1, endEpoch: cleanSessionAnchor, volume: 100.0)
        let climaxPriorHigh = climaxBars.dropLast().suffix(15).map(\.high).max()!
        let cLast = climaxBars[24]
        climaxBars[24] = Candle(
            openTimeEpochSeconds: cLast.openTimeEpochSeconds,
            closeTimeEpochSeconds: cLast.closeTimeEpochSeconds,
            open: climaxPriorHigh + 0.02,
            high: climaxPriorHigh + 0.30,
            low: climaxPriorHigh - 0.10,
            close: climaxPriorHigh + 0.08, // body = 0.06 / 0.40 = 15% <= 28%, upperWick = 0.22 / 0.40 = 55% >= 45%
            volume: 350.0, // RVOL = 3.5 >= 2.5
            isClosed: true
        )
        let climax = ScalpTrapDefenseFilter.evaluate(
            timeframe: .m1,
            candles: climaxBars,
            atr7: 0.50,
            htfBias: .neutral,
            runwayClearanceATRForFade: { _ in 1.0 },
            orderFlowAlignmentForFade: { _ in .neutral }
        )
        XCTAssertEqual(climax.action, .blockChasing)
        XCTAssertEqual(climax.pattern, .climaxAbsorption)
    }

    // MARK: - 10. End-to-End Purged Walk-Forward Run

    func testWalkForwardHarnessEndToEndPurgedFoldsZeroNaN() {
        let bars = makeTrendingBars(
            count: 140,
            startPrice: 100_000.0,
            stepPrice: 40.0,
            barRange: 110.0,
            timeframe: .m1,
            endEpoch: cleanSessionAnchor
        )
        let report = NextCandleWalkForwardHarness.run(
            asset: btcAsset,
            timeframe: .m1,
            closedCandles: bars,
            payoffMode: .fixedExpiry,
            warmupBars: 65,
            foldCount: 3,
            purgeBars: 5
        )
        XCTAssertEqual(report.folds.count, 3)
        XCTAssertGreaterThan(report.evaluatedBars, 0)
        XCTAssertTrue(report.evPerEmittedSignal.isFinite)
        XCTAssertTrue(report.fillRate.isFinite)
        XCTAssertTrue(report.combinedFilledWinRate.isFinite)
    }

    // MARK: - Fixture Helpers

    private func makeTrendingBars(
        count: Int,
        startPrice: Double,
        stepPrice: Double,
        barRange: Double,
        timeframe: Timeframe,
        endEpoch: TimeInterval,
        volume: Double? = 250.0
    ) -> [Candle] {
        var out: [Candle] = []
        out.reserveCapacity(count)
        var price = startPrice
        let stepSec = timeframe.seconds
        for i in 0..<count {
            let closeEpoch = endEpoch - Double(count - 1 - i) * stepSec
            let openEpoch = closeEpoch - stepSec
            let open = price
            let close = open + stepPrice
            let halfExtra = max(0.0, (barRange - abs(stepPrice)) * 0.5)
            let high = max(open, close) + halfExtra
            let low = min(open, close) - halfExtra
            out.append(
                Candle(
                    openTimeEpochSeconds: openEpoch,
                    closeTimeEpochSeconds: closeEpoch,
                    open: open,
                    high: high,
                    low: low,
                    close: close,
                    volume: volume,
                    isClosed: true
                )
            )
            price = close
        }
        return out
    }

    private func makeUTCEpoch(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> TimeInterval {
        var comps = DateComponents()
        comps.calendar = MarketHolidayCalendar.utcCalendar
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return comps.date!.timeIntervalSince1970
    }
}
