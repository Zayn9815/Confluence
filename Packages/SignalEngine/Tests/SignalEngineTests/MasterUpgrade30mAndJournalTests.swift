import Foundation
import XCTest
@testable import SignalEngine

final class MasterUpgrade30mAndJournalTests: XCTestCase {

    // MARK: - Helpers

    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 250,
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

    private func makeSignal(
        id: String = "sig-30m-1",
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .m30,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        score: Double = 78.0,
        barOpen: TimeInterval = 1_760_001_600,
        entryLow: Double = 99.8,
        entryHigh: Double = 100.2,
        entryMid: Double = 100.0,
        stopLoss: Double = 98.0,
        tp1: Double = 104.0,
        tp2: Double = 107.0,
        isTP2Enabled: Bool = true,
        orderFlowStatus: String = "aligned",
        orderFlowSummary: ChartOrderFlowSummary? = nil
    ) -> TradeSignal {
        let levels = TradeLevels(
            entryLow: entryLow,
            entryHigh: entryHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: abs(entryMid - stopLoss) / entryMid * 100.0,
            reward1Percent: abs(tp1 - entryMid) / entryMid * 100.0,
            reward2Percent: abs(tp2 - entryMid) / entryMid * 100.0,
            riskRewardRatio: abs(tp1 - entryMid) / max(abs(entryMid - stopLoss), 1e-9),
            tp2RiskRewardRatio: abs(tp2 - entryMid) / max(abs(entryMid - stopLoss), 1e-9),
            isTP2Enabled: isTP2Enabled
        )
        let bar = makeBar(
            openTime: barOpen,
            step: timeframe.seconds,
            open: entryMid - 0.5,
            high: entryMid + 0.6,
            low: entryMid - 0.7,
            close: entryMid
        )
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Test",
            whatHappened: "Test setup",
            beginnerPsychology: "Beginner",
            proPsychology: "Pro",
            behavioralBadges: [],
            evidence: []
        )
        return TradeSignal(
            id: id,
            fingerprint: id,
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            tier: category == .strongSignal ? .highConviction : .weakFiltered,
            confidencePercent: score,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: barOpen + timeframe.seconds,
            barCloseEpochSeconds: barOpen + timeframe.seconds,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: category == .weakSignal ? ["Score 58 < 70"] : [],
            psychologyReport: psych,
            recentCandles: [bar],
            dataProvider: "Test",
            matchedStrategyIDs: [.ictBos, .ictFvg],
            activeStrategyProfileKey: "ict_bos+ict_fvg",
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary
        )
    }

    // MARK: - 1. 30m Timeframe Resampler, Scoring, ATR Levels, Order Flow Cap & Psychology

    func test30mTimeframeResamplerScoringATROrderFlowAndPsychology() throws {
        // Timeframe ordering & properties
        XCTAssertEqual(Timeframe.allCases, [.m15, .m30, .h1, .h4, .d1])
        XCTAssertEqual(Timeframe.m30.rawValue, "30m")
        XCTAssertEqual(Timeframe.m30.minutes, 30)
        XCTAssertEqual(Timeframe.m30.seconds, 1_800)
        XCTAssertEqual(Timeframe.m30.displayLabel, "30m")
        XCTAssertEqual(PassiveOutcomeEvaluator.defaultFillWindowBars(for: .m30), 12)
        XCTAssertEqual(OrderFlowAnalyzer.timeframeBaseWeight(for: .m30), 1.125, accuracy: 1e-9)
        XCTAssertGreaterThan(OrderFlowAnalyzer.timeframeBaseWeight(for: .m15), OrderFlowAnalyzer.timeframeBaseWeight(for: .m30))
        XCTAssertGreaterThan(OrderFlowAnalyzer.timeframeBaseWeight(for: .m30), OrderFlowAnalyzer.timeframeBaseWeight(for: .h1))

        // Exact :00 / :30 UTC resampling + OTC nil volume honesty + forming bar drop
        let boundary: TimeInterval = 1_760_000_400 // divisible by 1800 (1760000400 / 1800 = 977778)
        let m15Bars: [Candle] = [
            makeBar(openTime: boundary, step: 900, open: 100.0, high: 102.0, low: 99.0, close: 101.0, volume: nil),
            makeBar(openTime: boundary + 900, step: 900, open: 101.0, high: 104.0, low: 100.5, close: 103.5, volume: nil),
            makeBar(openTime: boundary + 1_800, step: 900, open: 103.5, high: 105.0, low: 102.0, close: 104.0, volume: nil) // 1st half of forming 30m bar
        ]
        // At boundary + 2700 (halfway through 2nd 30m bucket), only the 1st 30m bar is closed!
        let resampled = CandleHygieneEngine.resample15MTo30M(
            m15Candles: m15Bars,
            serverNowEpochSeconds: boundary + 2_700
        )
        XCTAssertEqual(resampled.count, 1)
        XCTAssertEqual(resampled[0].openTimeEpochSeconds, boundary)
        XCTAssertEqual(resampled[0].closeTimeEpochSeconds, boundary + 1_800)
        XCTAssertEqual(resampled[0].open, 100.0)
        XCTAssertEqual(resampled[0].high, 104.0)
        XCTAssertEqual(resampled[0].low, 99.0)
        XCTAssertEqual(resampled[0].close, 103.5)
        XCTAssertNil(resampled[0].volume, "OTC nil volume must remain nil")
        XCTAssertTrue(resampled[0].isClosed)

        // 30m SignalEngine scoring & compact reflex prompt emits "tf":"30m"
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let m30Pattern: [(o: Double, c: Double, h: Double, l: Double, vol: Double)] = [
            (0.0,  0.8,  1.1, -0.1, 400),
            (0.8,  1.7,  2.0,  0.7, 400),
            (1.7,  2.2,  2.55, 1.6, 400),
            (2.2,  1.5,  2.3,  1.4, 400),
            (1.5,  0.7,  1.6,  0.6, 400),
            (0.7,  0.0,  0.8, -0.6, 400),
            (0.0,  0.7,  0.9, -0.2, 400),
            (0.7,  0.0,  0.85,-0.1, 400),
            (0.0,  2.70, 2.85,-0.25, 1_200),
            (2.70, 3.3,  3.5,  2.6, 400),
            (3.3,  3.7,  3.9,  3.2, 400),
            (3.7,  3.5,  3.8,  3.4, 400)
        ]
        let stepPrice = 85.0
        let m30Series: [Candle] = (0..<57).map { i in
            let cyc = i / 12
            let m = i % 12
            let bp = 60_250.0 + Double(cyc) * 3.5 * stepPrice
            let p = m30Pattern[m]
            return makeBar(
                openTime: boundary + Double(i) * 1_800,
                step: 1_800,
                open: bp + p.o * stepPrice,
                high: bp + p.h * stepPrice,
                low: bp + p.l * stepPrice,
                close: bp + p.c * stepPrice,
                volume: p.vol
            )
        }
        let now = boundary + 57 * 1_800
        let cfg30m = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2)
        let output = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: m30Series,
            rawHTFCandles: [],
            timeframe: .m30,
            htfTimeframe: .h4,
            config: cfg30m,
            dataProvider: "Test",
            serverNowEpochSeconds: now
        )
        XCTAssertTrue(output.hygieneReport.isUsable)
        let sig = try XCTUnwrap(output.signal, "Expected deterministic 30m signal from breakout-pullback series")
        XCTAssertEqual(sig.timeframe, .m30)
        let prompt = SignalEngine.buildCompactReflexPrompt(for: sig)
        XCTAssertTrue(prompt.contains("\"tf\":\"30m\""))

        // 30m ATR levels & trap level synthesis
        let trap = BehavioralTrap(
            id: "trap-30m",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 62_000,
            extremePrice: 62_250,
            triggerBarIndex: 56,
            triggerEpochSeconds: now,
            state: .trigger,
            expiresAtEpochSeconds: now + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Swept 62,000 round level"
        )
        let trapLevels = TradeLevelCalculator.synthesizeTrapLevels(
            trap: trap,
            candles: m30Series,
            atr: 180.0,
            marketClass: .crypto,
            timeframe: .m30
        )
        let lv = try XCTUnwrap(trapLevels, "Expected deterministic 30m trap levels")
        XCTAssertGreaterThan(lv.stopLoss, lv.entryMid)
        XCTAssertLessThan(lv.tp1, lv.entryMid)
        XCTAssertLessThan(lv.tp2, lv.tp1)
        XCTAssertGreaterThanOrEqual(lv.riskRewardRatio, 1.5)

        // Psychology cadence threshold tuned smoothly for .m30 between .m15 and .h1
        XCTAssertEqual(PsychologyReportBuilder.healthyDailyCadenceLimit(for: .m30), 8)
        XCTAssertGreaterThan(PsychologyReportBuilder.healthyDailyCadenceLimit(for: .m15), PsychologyReportBuilder.healthyDailyCadenceLimit(for: .m30))
        XCTAssertGreaterThan(PsychologyReportBuilder.healthyDailyCadenceLimit(for: .m30), PsychologyReportBuilder.healthyDailyCadenceLimit(for: .h1))

        // StrategyID canonical displayName normalizer
        XCTAssertEqual(StrategyID.displayName(forRawKey: "ict_fvg"), "ICT Fair Value Gap (FVG)")
        XCTAssertEqual(StrategyID.displayName(forRawKey: "Ict Fvg"), "ICT Fair Value Gap (FVG)")
        XCTAssertEqual(StrategyID.displayName(forRawKey: "positioning_cot"), "COT Positioning")
        XCTAssertEqual(StrategyID.displayName(forRawKey: "Positioning Cot"), "COT Positioning")
    }

    // MARK: - 2. SignalJournalEngine Full Lifecycle & Invariants

    func testSignalJournalEngineFullLifecycleAndLockedWinInvariant() {
        let barOpen: TimeInterval = 1_760_000_400
        let created: TimeInterval = barOpen + 1_800 // 30m bar close

        // 0. Neutral direction MUST be rejected
        let neutralSig = makeSignal(category: .weakSignal, direction: .neutral, barOpen: barOpen)
        XCTAssertNil(SignalJournalEngine.createEntry(from: neutralSig, section: .weakAndFiltered, currentPrice: 100.0, now: created))

        // 1. Immediate In-Zone Fill initializes directly as .live
        let longSig = makeSignal(barOpen: barOpen, entryLow: 99.8, entryHigh: 100.2, entryMid: 100.0, stopLoss: 98.0, tp1: 104.0, tp2: 107.0)
        let immediateLive = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 100.1, now: created)
        XCTAssertEqual(immediateLive?.status, .live)
        XCTAssertEqual(immediateLive?.fillPrice, 100.1)
        XCTAssertEqual(immediateLive?.filledAt, created)

        // 2. PENDING -> LIVE -> WIN (TP1 tracking TP2) -> WIN (TP2)
        guard var t1 = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 101.0, now: created) else {
            return XCTFail("Expected pending journal trade")
        }
        XCTAssertEqual(t1.status, .pending)

        // Touch entry zone -> LIVE
        t1 = SignalJournalEngine.evaluateLiveTick(entry: t1, livePrice: 100.0, now: created + 300)
        XCTAssertEqual(t1.status, .live)
        XCTAssertEqual(t1.fillPrice, 100.0)

        // Hit TP1 (104.0) on post-fill bar -> WIN · TP1 -> TP2 (isWinLocked == true)
        t1 = SignalJournalEngine.evaluateLiveTick(entry: t1, livePrice: 104.2, now: created + 2_100)
        XCTAssertEqual(t1.status, .winTrackingTP2)
        XCTAssertTrue(t1.isWinLocked)
        XCTAssertTrue(t1.status.isCountedWin)

        // Hit TP2 (107.0) -> WIN (TP2) using unified 50/50 partial-TP:
        // leg1NetR = 2.0 - 0.075 = 1.925; leg2NetR = 3.5 - 0.075 = 3.425 -> 0.5*1.925 + 0.5*3.425 = 2.675
        t1 = SignalJournalEngine.evaluateLiveTick(entry: t1, livePrice: 107.5, now: created + 2_400)
        XCTAssertEqual(t1.status, .winTP2)
        XCTAssertEqual(t1.realizedR ?? 0, 2.675, accuracy: 1e-6)

        // 3. Locked WIN pullback to SL/breakeven MUST lock as .winTP1 and NEVER flip to .loss
        guard var pullbackTrade = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 100.0, now: created) else {
            return XCTFail("Expected live trade")
        }
        pullbackTrade = SignalJournalEngine.evaluateLiveTick(entry: pullbackTrade, livePrice: 104.5, now: created + 2_100)
        XCTAssertEqual(pullbackTrade.status, .winTrackingTP2)
        XCTAssertTrue(pullbackTrade.isWinLocked)

        // Price crashes all the way below stopLoss (96.0) -> MUST lock as .winTP1 (50% TP1 + 50% BE net of cost = 0.925R), NEVER .loss!
        pullbackTrade = SignalJournalEngine.evaluateLiveTick(entry: pullbackTrade, livePrice: 96.0, now: created + 2_400)
        XCTAssertEqual(pullbackTrade.status, .winTP1)
        XCTAssertNotEqual(pullbackTrade.status, .loss)
        XCTAssertEqual(pullbackTrade.realizedR ?? 0, 0.925, accuracy: 1e-6)

        // 4. Runner 2x-expiry lock (30m pending = 6h, runner = 12h)
        guard var runnerExp = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 100.0, now: created) else {
            return XCTFail("Expected live trade")
        }
        runnerExp = SignalJournalEngine.evaluateLiveTick(entry: runnerExp, livePrice: 104.1, now: created + 2_100)
        XCTAssertEqual(runnerExp.status, .winTrackingTP2)
        let expiryDelay = SignalJournalEngine.tp2RunnerExpirySeconds(for: .m30) // 12h
        runnerExp = SignalJournalEngine.evaluateLiveTick(entry: runnerExp, livePrice: 105.0, now: created + 2_100 + expiryDelay + 1)
        XCTAssertEqual(runnerExp.status, .winTP1)
        XCTAssertTrue(runnerExp.status.isCountedWin)

        // 5. PENDING -> EXPIRED (missed TP1 before fill, SL before fill, and timeout)
        guard var missedTP1 = SignalJournalEngine.createEntry(from: longSig, section: .weakAndFiltered, currentPrice: 101.5, now: created) else {
            return XCTFail("Expected pending trade")
        }
        missedTP1 = SignalJournalEngine.evaluateLiveTick(entry: missedTP1, livePrice: 104.5, now: created + 300)
        XCTAssertEqual(missedTP1.status, .expired)
        XCTAssertTrue(missedTP1.status.isExcludedFromWinRate)

        guard var missedTimeout = SignalJournalEngine.createEntry(from: longSig, section: .weakAndFiltered, currentPrice: 101.5, now: created) else {
            return XCTFail("Expected pending trade")
        }
        missedTimeout = SignalJournalEngine.evaluateLiveTick(entry: missedTimeout, livePrice: 101.2, now: created + SignalJournalEngine.pendingExpirySeconds(for: .m30) + 1)
        XCTAssertEqual(missedTimeout.status, .expired)

        // 6. Gap-safe closed-candle reconciliation:
        //    - Ignores signal bar (openTime == signalBarTimestamp)
        //    - Same-candle Entry + SL -> conservative .loss
        guard let pendingReconcile = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 101.0, now: created) else {
            return XCTFail("Expected pending trade")
        }
        let signalBarDuplicate = makeBar(openTime: barOpen, step: 1_800, open: 100, high: 108, low: 97, close: 105)
        let entryAndSLCandle = makeBar(openTime: barOpen + 1_800, step: 1_800, open: 101.0, high: 106.0, low: 97.5, close: 105.0)
        let reconciledLoss = SignalJournalEngine.reconcile(
            entry: pendingReconcile,
            againstClosedCandles: [signalBarDuplicate, entryAndSLCandle],
            livePrice: nil,
            now: barOpen + 3_600
        )
        XCTAssertEqual(reconciledLoss.status, .loss)
        XCTAssertEqual(reconciledLoss.fillPrice ?? 0, 100.2, accuracy: 1e-6)
        XCTAssertEqual(reconciledLoss.realizedR ?? 0, -1.175, accuracy: 1e-6)

        //    - Same-candle TP2 + breakeven pullback while .winTrackingTP2 -> conservative .winTP1 (never .loss)
        //      Dedicated fillCandle occupies [barOpen+1800, barOpen+3600) under half-open [bar.open, bar.close) isFillBar (SL-only).
        guard var trackingReconcile = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 100.0, now: created) else {
            return XCTFail("Expected live trade")
        }
        let fillCandle = makeBar(openTime: barOpen + 1_800, step: 1_800, open: 100.0, high: 101.2, low: 99.8, close: 100.5)
        let tp1Candle = makeBar(openTime: barOpen + 3_600, step: 1_800, open: 100.5, high: 104.5, low: 100.2, close: 104.2)
        let tp2AndBEWhipsaw = makeBar(openTime: barOpen + 5_400, step: 1_800, open: 104.2, high: 108.0, low: 99.5, close: 107.2)
        trackingReconcile = SignalJournalEngine.reconcile(
            entry: trackingReconcile,
            againstClosedCandles: [fillCandle, tp1Candle, tp2AndBEWhipsaw],
            livePrice: nil,
            now: barOpen + 7_200
        )
        XCTAssertEqual(trackingReconcile.status, .winTP1)
        XCTAssertTrue(trackingReconcile.isWinLocked)

        //    - Explicit clock-jitter parity (`now: created + 1.0` inside half-open `[fillCandle.open, fillCandle.close)`)
        guard var trackingJitter = SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 100.0, now: created + 1.0) else {
            return XCTFail("Expected live trade under +1s clock jitter")
        }
        trackingJitter = SignalJournalEngine.reconcile(
            entry: trackingJitter,
            againstClosedCandles: [fillCandle, tp1Candle, tp2AndBEWhipsaw],
            livePrice: nil,
            now: barOpen + 7_200
        )
        XCTAssertEqual(trackingJitter.status, .winTP1)
        XCTAssertTrue(trackingJitter.isWinLocked)
        XCTAssertEqual(trackingJitter.fillPrice, trackingReconcile.fillPrice)
        XCTAssertEqual(trackingJitter.realizedR ?? 0, trackingReconcile.realizedR ?? 0, accuracy: 1e-9)

        // 7. 3-Section WinRateBreakdown & Crypto Order Flow Edge Delta (default excludes live-tick t1; includeLiveTicks: true includes it)
        let stats = WinRateBreakdown.byJournalSection(entries: [t1, reconciledLoss, missedTP1, trackingReconcile])
        XCTAssertEqual(stats.count, 3)
        let strongStat = stats.first { $0.section == .strongSignals }
        XCTAssertEqual(strongStat?.wins, 2) // t1 (.winTP2) + trackingReconcile (.winTP1)
        XCTAssertEqual(strongStat?.losses, 1) // reconciledLoss (.loss)
        XCTAssertEqual(strongStat?.totalResolved, 3)

        let weakStat = stats.first { $0.section == .weakAndFiltered }
        XCTAssertEqual(weakStat?.totalResolved, 0, "Expired entries must be excluded from Win Rate denominator")
        XCTAssertEqual(weakStat?.expiredCount, 1)

        let ofDeltaClosedOnly = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [t1, reconciledLoss, trackingReconcile])
        XCTAssertEqual(ofDeltaClosedOnly.aligned.totalResolved, 2, "Default cryptoOrderFlowEdgeDelta must exclude live-tick resolution t1")
        XCTAssertTrue(ofDeltaClosedOnly.isLowConfidence)

        let ofDeltaWithLive = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [t1, reconciledLoss, trackingReconcile], includeLiveTicks: true)
        XCTAssertEqual(ofDeltaWithLive.aligned.totalResolved, 3)
        XCTAssertTrue(ofDeltaWithLive.isLowConfidence)
    }

    func testSignalJournalLimitFillWhenPriceBehindEntryAndSLCountsAsLoss() {
        let barOpen: TimeInterval = 1_760_000_400
        let created: TimeInterval = barOpen + 3_600

        // SHORT setup: Entry 71.30..71.36 (mid 71.33), SL 71.51, TP1 70.90, TP2 70.50
        // plannedRisk = 0.18; adverseTolerance = 0.018; adverseCeiling = 71.378
        let shortSig = makeSignal(
            id: "sig-short-limit",
            symbol: "USO/USD",
            marketClass: .stocks,
            timeframe: .h1,
            direction: .short,
            barOpen: barOpen,
            entryLow: 71.30,
            entryHigh: 71.36,
            entryMid: 71.33,
            stopLoss: 71.51,
            tp1: 70.90,
            tp2: 70.50
        )

        // 1A. SHORT created when live price is BEYOND adverseCeiling (71.41 > 71.378) -> rejected at creation (nil)
        XCTAssertNil(
            SignalJournalEngine.createEntry(from: shortSig, section: .weakAndFiltered, currentPrice: 71.41, now: created),
            "Falling-knife price beyond adverseCeiling must be rejected at creation"
        )

        // 1B. SHORT created INSIDE bounded adverse tolerance (71.37 <= 71.378) -> fills at 71.37 with fixed planned 1R (0.18)
        guard var shortBounded = SignalJournalEngine.createEntry(
            from: shortSig,
            section: .weakAndFiltered,
            currentPrice: 71.37,
            now: created
        ) else {
            return XCTFail("Expected bounded live short entry within 10% tolerance")
        }
        XCTAssertEqual(shortBounded.status, .live)
        XCTAssertEqual(shortBounded.fillPrice ?? 0, 71.37, accuracy: 1e-9)
        XCTAssertEqual(shortBounded.fillSlippageR ?? 0, (71.33 - 71.37) / 0.18, accuracy: 1e-6)
        XCTAssertEqual(shortBounded.liveRMultiple, 0.0, accuracy: 1e-9)

        // Move to 71.46: anchored strictly to fixed plannedRisk 0.18 -> (71.37 - 71.46) / 0.18 = -0.50R
        shortBounded = SignalJournalEngine.evaluateLiveTick(entry: shortBounded, livePrice: 71.46, now: created + 120)
        XCTAssertEqual(shortBounded.status, .live)
        XCTAssertEqual(shortBounded.liveRMultiple, -0.50, accuracy: 1e-6)

        // Reaching SL (71.51): anchored strictly to fixed plannedRisk 0.18 (NEVER shrunk!)
        let shortPlannedCostR = EntryFillPolicy.roundTripCostR(entryPrice: 71.33, stopLoss: 71.51, roundTripCostBps: MarketClass.stocks.defaultRoundTripCostBps)
        shortBounded = SignalJournalEngine.evaluateLiveTick(entry: shortBounded, livePrice: 71.51, now: created + 240)
        XCTAssertEqual(shortBounded.status, .loss)
        XCTAssertEqual(shortBounded.realizedR ?? 0, (71.37 - 71.51) / 0.18 - shortPlannedCostR, accuracy: 1e-6)
        XCTAssertTrue(shortBounded.status.isCountedLoss)

        // 2. SHORT filled within tolerance at 71.37 -> hits TP1 (70.90) -> locks 50% leg1NetR anchored to plannedRisk 0.18
        guard var shortWin = SignalJournalEngine.createEntry(
            from: shortSig,
            section: .strongSignals,
            currentPrice: 71.37,
            now: created
        ) else {
            return XCTFail("Expected bounded live short entry")
        }
        let expectedLeg1NetR = (71.37 - 70.90) / 0.18 - shortPlannedCostR
        shortWin = SignalJournalEngine.evaluateLiveTick(entry: shortWin, livePrice: 70.90, now: created + 3_600)
        XCTAssertEqual(shortWin.status, .winTrackingTP2)
        XCTAssertEqual(shortWin.realizedR ?? 0, 0.50 * expectedLeg1NetR, accuracy: 1e-6)
        // Breakeven pullback triggers at actual fill (71.37), NOT prematurely at planned entryMid (71.33)
        shortWin = SignalJournalEngine.evaluateLiveTick(entry: shortWin, livePrice: 71.35, now: created + 3_900)
        XCTAssertEqual(shortWin.status, .winTrackingTP2)
        shortWin = SignalJournalEngine.evaluateLiveTick(entry: shortWin, livePrice: 71.37, now: created + 4_200)
        XCTAssertEqual(shortWin.status, .winTP1)

        // 3. LONG: plannedRisk = 2.0, adverseTolerance = 0.20, adverseFloor = 99.60
        let longSig = makeSignal(
            id: "sig-long-limit",
            barOpen: barOpen,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 107.0
        )
        // Falling knife (99.0 < 99.60) rejected at creation
        XCTAssertNil(SignalJournalEngine.createEntry(from: longSig, section: .strongSignals, currentPrice: 99.0, now: created))

        guard var longBounded = SignalJournalEngine.createEntry(
            from: longSig,
            section: .strongSignals,
            currentPrice: 99.7,
            now: created
        ) else {
            return XCTFail("Expected bounded live long entry within 10% tolerance")
        }
        XCTAssertEqual(longBounded.status, .live)
        XCTAssertEqual(longBounded.fillPrice ?? 0, 99.7, accuracy: 1e-9)
        let longPlannedCostR = EntryFillPolicy.roundTripCostR(entryPrice: 100.0, stopLoss: 98.0, roundTripCostBps: MarketClass.crypto.defaultRoundTripCostBps)
        longBounded = SignalJournalEngine.evaluateLiveTick(entry: longBounded, livePrice: 98.0, now: created + 300)
        XCTAssertEqual(longBounded.status, .loss)
        XCTAssertEqual(longBounded.realizedR ?? 0, (98.0 - 99.7) / 2.0 - longPlannedCostR, accuracy: 1e-6)

        // 4. SHORT .pending (price ahead of entry at 71.15):
        guard let shortPendingBase = SignalJournalEngine.createEntry(
            from: shortSig,
            section: .strongSignals,
            currentPrice: 71.15,
            now: created
        ) else {
            return XCTFail("Expected pending short entry")
        }
        XCTAssertEqual(shortPendingBase.status, .pending)
        XCTAssertEqual(SignalJournalEngine.evaluateLiveTick(entry: shortPendingBase, livePrice: 71.25, now: created + 60).status, .pending)
        XCTAssertEqual(SignalJournalEngine.evaluateLiveTick(entry: shortPendingBase, livePrice: 70.85, now: created + 120).status, .expired)

        // Tick inside bounded tolerance (71.37) fills; tick gapping beyond adverseCeiling (71.41 or 71.55) invalidates pre-entry (.expired)
        let filledBoundedTick = SignalJournalEngine.evaluateLiveTick(entry: shortPendingBase, livePrice: 71.37, now: created + 120)
        XCTAssertEqual(filledBoundedTick.status, .live)
        XCTAssertEqual(filledBoundedTick.fillPrice ?? 0, 71.37, accuracy: 1e-9)

        let gappedBeyondBandTick = SignalJournalEngine.evaluateLiveTick(entry: shortPendingBase, livePrice: 71.55, now: created + 120)
        XCTAssertEqual(gappedBeyondBandTick.status, .expired, "Gap beyond adverseCeiling must invalidate pre-entry instead of market-filling a falling knife")

        // 5. Closed-candle reconcile: bar opening inside tolerance (71.37) fills & SL counts as .loss;
        //    bar opening beyond tolerance (71.41) invalidates pre-entry (.expired)
        let beyondBandBar = makeBar(openTime: barOpen + 3_600, step: 3_600, open: 71.41, high: 71.46, low: 71.38, close: 71.40)
        let reconciledInvalidated = SignalJournalEngine.reconcile(
            entry: shortPendingBase,
            againstClosedCandles: [beyondBandBar],
            livePrice: nil,
            now: barOpen + 7_200
        )
        XCTAssertEqual(reconciledInvalidated.status, .expired)

        let boundedBarClean = makeBar(openTime: barOpen + 3_600, step: 3_600, open: 71.37, high: 71.40, low: 71.35, close: 71.36)
        let slNextBar = makeBar(openTime: barOpen + 7_200, step: 3_600, open: 71.36, high: 71.55, low: 71.35, close: 71.52)
        let reconciledLossAfterBoundedFill = SignalJournalEngine.reconcile(
            entry: shortPendingBase,
            againstClosedCandles: [boundedBarClean, slNextBar],
            livePrice: nil,
            now: barOpen + 10_800
        )
        XCTAssertEqual(reconciledLossAfterBoundedFill.status, .loss)
        XCTAssertEqual(reconciledLossAfterBoundedFill.realizedR ?? 0, (71.37 - 71.51) / 0.18 - shortPlannedCostR, accuracy: 1e-6)

        // 6. Creation when live price is already at/beyond SL MUST return nil (NEVER stamp instant .loss!)
        XCTAssertNil(
            SignalJournalEngine.createEntry(from: shortSig, section: .strongSignals, currentPrice: 71.60, now: created),
            "Already-stopped-out setups must be rejected at creation (return nil)"
        )
    }

    // MARK: - 3. OrderFlowNarrativeBuilder Plain-English Verdict, Wall Map & REST Honesty

    func testOrderFlowNarrativeBuilderWallBlockingAndRESTNotEvaluatedHonesty() {
        let precision = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: 60_000)

        // Case A: Live WS confirmed Ask Wall blocking TP1 on Long
        let blockingSummary = ChartOrderFlowSummary(
            obiWeighted: -0.32,
            cvdRatio: 0.45,
            divergenceTag: nil,
            absorptionTag: "ABSORB-",
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            bidWallPrice: 59_500,
            bidWallConfirmed: true,
            askWallPrice: 60_800,
            askWallConfirmed: true,
            spreadBps: 0.8,
            bidWallDistanceBps: 83.0,
            askWallDistanceBps: 133.0,
            bidWallSizeMultiple: 4.2,
            askWallSizeMultiple: 6.5,
            compositeScore: -0.45,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 48,
            capturedAtEpochSeconds: 1_760_000_000,
            divergenceRaw: OrderFlowDivergence.none.rawValue,
            absorptionRaw: OrderFlowAbsorptionState.bearishAbsorption.rawValue,
            isLowLiquidity: false
        )
        let blockingNarrative = OrderFlowNarrativeBuilder.build(
            summary: blockingSummary,
            direction: .long,
            entry: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 64_000,
            precision: precision
        )
        XCTAssertTrue(blockingNarrative.heroVerdict.contains("Blocking Target 1"))
        let askComp = blockingNarrative.wallLevelComparisons.first { $0.side == "Ask Wall" }
        XCTAssertNotNil(askComp)
        XCTAssertTrue(askComp?.isBlockingTarget == true)
        XCTAssertEqual(askComp?.statusBadge, "Confirmed 6s+")
        XCTAssertTrue(blockingNarrative.actionableTakeaway.contains("60800.00"))

        // Case B: Batch REST scan -> .notEvaluated MUST clearly explain "Needs live stream window (batch REST scan)"
        let restSummary = ChartOrderFlowSummary(
            obiWeighted: 0.35,
            cvdRatio: 0.0,
            divergenceTag: nil,
            absorptionTag: nil,
            alignment: OrderFlowAlignment.aligned.rawValue,
            venue: "Bybit",
            isLiveStream: false,
            bidWallPrice: 59_800,
            bidWallConfirmed: false,
            askWallPrice: nil,
            askWallConfirmed: false,
            spreadBps: 1.2,
            tradeSampleCount: 0,
            divergenceRaw: OrderFlowDivergence.notEvaluated.rawValue,
            absorptionRaw: OrderFlowAbsorptionState.notEvaluated.rawValue
        )
        let restNarrative = OrderFlowNarrativeBuilder.build(
            summary: restSummary,
            direction: .long,
            entry: 60_000,
            stopLoss: 59_000,
            target1: 62_000,
            target2: 64_000,
            precision: precision
        )
        let divCard = restNarrative.eventCards.first { $0.id == "divergence" }
        let absCard = restNarrative.eventCards.first { $0.id == "absorption" }
        XCTAssertEqual(divCard?.isEvaluated, false)
        XCTAssertEqual(divCard?.detail, OrderFlowNarrativeBuilder.restWindowRequiredMessage)
        XCTAssertEqual(absCard?.isEvaluated, false)
        XCTAssertEqual(absCard?.detail, OrderFlowNarrativeBuilder.restWindowRequiredMessage)
        let bidComp = restNarrative.wallLevelComparisons.first { $0.side == "Bid Wall" }
        XCTAssertEqual(bidComp?.statusBadge, "Unconfirmed Flash")
    }
}
