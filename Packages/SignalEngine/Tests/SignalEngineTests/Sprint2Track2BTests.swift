import Foundation
import XCTest
@testable import SignalEngine

/// Comprehensive Sprint 2 Track 2B regression suite covering SignalJournalEngine,
/// CanonicalSignalKey, PassiveOutcomeEvaluator, TradeValidityEvaluator,
/// ConfidenceCalibrator, WinRateBreakdown, LiveCandleAggregator, and HistoryMerge.
final class Sprint2Track2BTests: XCTestCase {

    // MARK: - Helpers

    private func makeBar(
        openTime: TimeInterval,
        closeTime: TimeInterval? = nil,
        step: TimeInterval = 3_600,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 500.0,
        isClosed: Bool = true
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: closeTime ?? (openTime + step),
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    private func nyEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        return MarketHolidayCalendar.newYorkCalendar.date(from: c)!.timeIntervalSince1970
    }

    private func utcEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        return MarketHolidayCalendar.utcCalendar.date(from: c)!.timeIntervalSince1970
    }

    private func makeSignal(
        id: String = "s2-2b-sig",
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        regime: MarketRegime = .trending,
        killzone: KillzoneSession = .newYork,
        barOpen: TimeInterval = 1_760_000_400,
        barClose: TimeInterval? = nil,
        entryLow: Double = 99.8,
        entryHigh: Double = 100.2,
        entryMid: Double = 100.0,
        stopLoss: Double = 98.0,
        tp1: Double = 104.0,
        tp2: Double = 107.0,
        isTP2Enabled: Bool = true,
        confidencePercent: Double = 78.0,
        origin: SignalOrigin = .scanner,
        orderFlowStatus: String = "aligned",
        aiJudgment: ReflexJudgment? = nil,
        aiConfirmed: Bool = false
    ) -> TradeSignal {
        let closeEpoch = barClose ?? (barOpen + timeframe.seconds)
        let risk = max(abs(entryMid - stopLoss), 1e-9)
        let r1 = abs(tp1 - entryMid)
        let r2 = abs(tp2 - entryMid)
        let levels = TradeLevels(
            entryLow: entryLow,
            entryHigh: entryHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: (risk / max(entryMid, 1e-9)) * 100.0,
            reward1Percent: (r1 / max(entryMid, 1e-9)) * 100.0,
            reward2Percent: (r2 / max(entryMid, 1e-9)) * 100.0,
            riskRewardRatio: r1 / risk,
            tp2RiskRewardRatio: r2 / risk,
            isTP2Enabled: isTP2Enabled
        )
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Fixture",
            whatHappened: "Fixture setup",
            beginnerPsychology: "Beginner",
            proPsychology: "Pro",
            behavioralBadges: [],
            evidence: []
        )
        let signalBar = makeBar(
            openTime: barOpen,
            closeTime: closeEpoch,
            step: timeframe.seconds,
            open: entryMid,
            high: max(entryHigh, entryMid),
            low: min(entryLow, entryMid),
            close: entryMid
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
            confidencePercent: confidencePercent,
            regime: regime,
            riskState: .safe,
            killzone: killzone,
            htfBias: direction,
            generatedAtEpochSeconds: closeEpoch,
            barCloseEpochSeconds: closeEpoch,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            recentCandles: [signalBar],
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: "Fixture",
            origin: origin,
            matchedStrategyIDs: [.ictBos, .ictFvg],
            activeStrategyProfileKey: "ict_bos+ict_fvg",
            orderFlowStatus: orderFlowStatus
        )
    }

    // MARK: - 1. SignalJournalEngine: Half-Open isFillBar Determinism, isTP1Bar BE Protection, Sanitization & Origin

    func testHalfOpenIsFillBarDeterminismAtZeroAndOneSecondJitter() throws {
        let barOpen: TimeInterval = 1_760_000_400
        let step: TimeInterval = 1_800 // 30m
        let barClose = barOpen + step
        let sig = makeSignal(id: "jitter-test", timeframe: .m30, barOpen: barOpen)

        // Immediate fill at exact boundary (now == barClose) vs realistic 1s latency (now == barClose + 1)
        let entryExact = try XCTUnwrap(SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.0, now: barClose))
        let entryPlus1s = try XCTUnwrap(SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.0, now: barClose + 1.0))

        // Bar 1 [barClose, barClose+step) spikes above TP1 (104.0): MUST enforce Fill-Bar SL-Only for BOTH!
        let bar1TP1Spike = makeBar(openTime: barClose, step: step, open: 100.1, high: 105.0, low: 99.9, close: 104.5)
        let afterExact = SignalJournalEngine.reconcile(entry: entryExact, againstClosedCandles: [bar1TP1Spike], livePrice: nil, now: barClose + step)
        let afterPlus1s = SignalJournalEngine.reconcile(entry: entryPlus1s, againstClosedCandles: [bar1TP1Spike], livePrice: nil, now: barClose + step)

        XCTAssertEqual(afterExact.status, .live, "Half-open [open, close) must treat bar1 as fill bar even when now == bar.open")
        XCTAssertEqual(afterPlus1s.status, .live, "Half-open [open, close) must treat bar1 as fill bar when now == bar.open + 1s")
        XCTAssertFalse(afterExact.isWinLocked)
        XCTAssertFalse(afterPlus1s.isWinLocked)

        // Bar 2 [barClose+step, barClose+2*step) hits TP1 -> BOTH transition identically to .winTrackingTP2
        let bar2TP1 = makeBar(openTime: barClose + step, step: step, open: 104.2, high: 104.8, low: 103.8, close: 104.6)
        let bar2Exact = SignalJournalEngine.reconcile(entry: afterExact, againstClosedCandles: [bar2TP1], livePrice: nil, now: barClose + 2 * step)
        let bar2Plus1s = SignalJournalEngine.reconcile(entry: afterPlus1s, againstClosedCandles: [bar2TP1], livePrice: nil, now: barClose + 2 * step)
        XCTAssertEqual(bar2Exact.status, .winTrackingTP2)
        XCTAssertEqual(bar2Plus1s.status, .winTrackingTP2)

        // Verify closed_bar_zone_fill on bar1 STILL allows TP1 on bar2 (filledAt == bar2.open must NOT make bar2 a fill bar)
        let pending = try XCTUnwrap(SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.8, now: barClose))
        let fillBar = makeBar(openTime: barClose, step: step, open: 100.8, high: 101.0, low: 99.9, close: 100.4)
        let closedFilled = SignalJournalEngine.reconcile(entry: pending, againstClosedCandles: [fillBar, bar2TP1], livePrice: nil, now: barClose + 2 * step)
        XCTAssertEqual(closedFilled.status, .winTrackingTP2, "Closed-bar fill on bar1 must allow TP1 on bar2")
    }

    func testWinTrackingTP2ProtectsAgainstPreTP1IntrabarBreakevenStopOut() throws {
        let barOpen: TimeInterval = 1_760_000_400
        let step: TimeInterval = 3_600
        let barClose = barOpen + step
        let sig = makeSignal(id: "tp1-bar-be-guard", timeframe: .h1, barOpen: barOpen)

        let pending = try XCTUnwrap(SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.8, now: barClose))
        let fillBar = makeBar(openTime: barClose, step: step, open: 100.8, high: 101.0, low: 99.9, close: 100.4)
        let liveTrade = SignalJournalEngine.reconcile(entry: pending, againstClosedCandles: [fillBar], livePrice: nil, now: barClose + step)
        XCTAssertEqual(liveTrade.status, .live)

        // During Bar 2 [barClose+step, barClose+2*step), price wicked below entry early, then live tick locked TP1 at +600s
        let tp1TickTime = barClose + step + 600
        let liveTP1 = SignalJournalEngine.evaluateLiveTick(entry: liveTrade, livePrice: 104.5, now: tp1TickTime)
        XCTAssertEqual(liveTP1.status, .winTrackingTP2)
        XCTAssertEqual(liveTP1.tp1HitAt, tp1TickTime)

        // When Bar 2 closes, its candle low (99.5) reflects the PRE-TP1 wick below breakeven (100.2).
        // reconcile MUST NOT stop out the runner at BE on its own TP1 candle!
        let bar2WithPreTP1Low = makeBar(openTime: barClose + step, step: step, open: 100.4, high: 104.8, low: 99.5, close: 104.2)
        let afterBar2 = SignalJournalEngine.reconcile(entry: liveTP1, againstClosedCandles: [bar2WithPreTP1Low], livePrice: nil, now: barClose + 2 * step)
        XCTAssertEqual(afterBar2.status, .winTrackingTP2, "Must NOT stop out at BE on the TP1 bar itself (pre-TP1 intrabar wick)")
        XCTAssertTrue(afterBar2.isLiveTickDrivenResolution)

        // Strictly post-TP1 Bar 3 pulls back to BE -> NOW cleanly locks .winTP1
        let bar3BE = makeBar(openTime: barClose + 2 * step, step: step, open: 104.2, high: 104.4, low: 99.8, close: 100.1)
        let afterBar3 = SignalJournalEngine.reconcile(entry: afterBar2, againstClosedCandles: [bar3BE], livePrice: nil, now: barClose + 3 * step)
        XCTAssertEqual(afterBar3.status, .winTP1)
        XCTAssertEqual(afterBar3.forensics?.exitTriggerType, "closed_bar_be")
        XCTAssertTrue(afterBar3.isLiveTickDrivenResolution, "Sticky touchedByLiveTick must survive closed-bar exit")
    }

    func testReconcileSanitizesDeduplicatesAndPersistsPendingBarsElapsedAcrossShortBatches() throws {
        let barOpen: TimeInterval = 1_760_000_400
        let step: TimeInterval = 86_400 // 1D -> defaultFillWindowBars == 3
        let barClose = barOpen + step
        let sig = makeSignal(id: "pending-persist", symbol: "AAPL", marketClass: .stocks, timeframe: .d1, barOpen: barOpen)

        var trade = try XCTUnwrap(SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 101.0, now: barClose))
        XCTAssertEqual(trade.status, .pending)

        // Batch 1 contains: malformed low=0 bar, future lookahead bar (closeTime > now), and 2 duplicate copies of Bar 1
        let malformedBar = makeBar(openTime: barClose, step: step, open: 101.0, high: 102.0, low: 0.0, close: 101.5)
        let bar1DupA = makeBar(openTime: barClose, step: step, open: 101.0, high: 102.0, low: 100.8, close: 101.5)
        let bar1DupB = makeBar(openTime: barClose, step: step, open: 101.0, high: 102.0, low: 100.8, close: 101.6)
        let futureBar = makeBar(openTime: barClose + step, step: step, open: 101.6, high: 102.0, low: 99.9, close: 100.5)

        trade = SignalJournalEngine.reconcile(
            entry: trade,
            againstClosedCandles: [malformedBar, bar1DupA, bar1DupB, futureBar],
            livePrice: nil,
            now: barClose + step // futureBar closes at barClose + 2*step > now!
        )
        XCTAssertEqual(trade.status, .pending, "Future lookahead bar must be ignored and duplicates must count once")
        XCTAssertEqual(trade.forensics?.pendingBarsElapsed, 1)

        // Sliding Batch 2 contains ONLY Bar 2 (Bar 1 omitted from caller's short sliding window!)
        let bar2Miss = makeBar(openTime: barClose + step, step: step, open: 101.5, high: 102.2, low: 100.9, close: 101.8)
        trade = SignalJournalEngine.reconcile(entry: trade, againstClosedCandles: [bar2Miss], livePrice: nil, now: barClose + 2 * step)
        XCTAssertEqual(trade.status, .pending)
        XCTAssertEqual(trade.forensics?.pendingBarsElapsed, 2, "Persisted pendingBarsElapsed must accumulate across short sliding batches")

        // Sliding Batch 3 contains ONLY Bar 3 -> hits 3-bar 1D fill window limit and expires cleanly
        let bar3Miss = makeBar(openTime: barClose + 2 * step, step: step, open: 101.8, high: 102.5, low: 101.0, close: 102.0)
        trade = SignalJournalEngine.reconcile(entry: trade, againstClosedCandles: [bar3Miss], livePrice: nil, now: barClose + 3 * step)
        XCTAssertEqual(trade.status, .expired)
        XCTAssertEqual(trade.forensics?.pendingBarsElapsed, 3)
    }

    func testSignalJournalCreateEntryGeometryGuardAndOriginPersistence() throws {
        let barOpen: TimeInterval = 1_760_000_400
        let barClose = barOpen + 3_600

        // Invalid long geometry: entryLow <= stopLoss -> rejected
        let badLong = makeSignal(id: "bad-geom-long", direction: .long, barOpen: barOpen, entryLow: 98.0, entryHigh: 100.2, entryMid: 100.0, stopLoss: 98.0, tp1: 104.0, tp2: 107.0)
        XCTAssertNil(SignalJournalEngine.createEntry(from: badLong, section: .strongSignals, currentPrice: 100.0, now: barClose))

        // Invalid short geometry: entryLow <= tp1 -> rejected
        let badShort = makeSignal(id: "bad-geom-short", direction: .short, barOpen: barOpen, entryLow: 96.0, entryHigh: 100.2, entryMid: 100.0, stopLoss: 102.0, tp1: 96.0, tp2: 93.0)
        XCTAssertNil(SignalJournalEngine.createEntry(from: badShort, section: .strongSignals, currentPrice: 100.0, now: barClose))

        // Valid .news origin signal persists through Codable AND forensics payload
        let newsSig = makeSignal(id: "news-origin", barOpen: barOpen, origin: .news)
        let trade = try XCTUnwrap(SignalJournalEngine.createEntry(from: newsSig, section: .strongSignals, currentPrice: 100.0, now: barClose))
        XCTAssertEqual(trade.origin, .news)
        XCTAssertEqual(trade.resolvedForensicsPayload().origin, .news)

        let roundTripped = try JSONDecoder().decode(TrackedJournalTrade.self, from: JSONEncoder().encode(trade))
        XCTAssertEqual(roundTripped.origin, .news)

        // Reconstructing TrackedJournalTrade without explicit origin restores from forensics (SwiftData disk reopen parity)
        let reopened = TrackedJournalTrade(
            id: trade.id,
            symbol: trade.symbol,
            assetClass: trade.assetClass,
            timeframe: trade.timeframe,
            direction: trade.direction,
            section: trade.section,
            status: trade.status,
            score: trade.score,
            signalBarTimestamp: trade.signalBarTimestamp,
            entryZoneLow: trade.entryZoneLow,
            entryZoneHigh: trade.entryZoneHigh,
            entryPrice: trade.entryPrice,
            stopLoss: trade.stopLoss,
            target1: trade.target1,
            target2: trade.target2,
            currentPrice: trade.currentPrice,
            createdAt: trade.createdAt,
            forensics: trade.resolvedForensicsPayload()
        )
        XCTAssertEqual(reopened.origin, .news)
    }

    // MARK: - 2. CanonicalSignalKey: Early-Close Anchor, Normalization & Tight legacyMatches

    func testCanonicalSignalKeyEarlyCloseAnchorAndTightLegacyMatches() throws {
        // NYSE early close 1H bar: 12:30 ET -> 13:00 ET (1,800s duration != 3,600s nominal 1H!)
        let earlyOpen = nyEpoch(2026, 11, 27, 12, 30)
        let earlyClose = nyEpoch(2026, 11, 27, 13, 0)
        let earlySig = makeSignal(
            id: "early-close-aapl",
            symbol: " aapl ",
            marketClass: .stocks,
            timeframe: .h1,
            barOpen: earlyOpen,
            barClose: earlyClose
        )
        let trade = try XCTUnwrap(SignalJournalEngine.createEntry(from: earlySig, section: .strongSignals, currentPrice: 100.0, now: earlyClose))
        let sigKey = CanonicalSignalKey.make(for: earlySig)
        let tradeKey = CanonicalSignalKey.make(for: trade)
        XCTAssertEqual(sigKey, tradeKey, "Early-close signal and journal trade must share identical barCloseEpochSeconds canonical key")
        XCTAssertTrue(sigKey.hasPrefix("AAPL|"), "Symbol must be trimmed & uppercased")

        // Even if canonicalKey is cleared, make(for: trade) anchors via forensics.signalBarCloseEpochSeconds
        var clearedKeyTrade = trade
        clearedKeyTrade.canonicalKey = nil
        XCTAssertEqual(CanonicalSignalKey.make(for: clearedKeyTrade), sigKey)

        // Tight legacyMatches: reject adjacent bar (shifted by 1 full bar = 3600s)
        let adjacentOutcome = SignalOutcomeRecord(
            signalId: "legacy-adj",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.78,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: earlyClose + 3_600
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: adjacentOutcome, trade: clearedKeyTrade), "Adjacent bar must never legacy-match")

        // Reject nil-timeframe fallback collision when entryBarCloseEpochSeconds is missing
        var closedTrade = clearedKeyTrade
        closedTrade.closedAt = earlyClose + 7_200
        let nilTfOutcome = SignalOutcomeRecord(
            signalId: "legacy-niltf",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.78,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: nil,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: nilTfOutcome, trade: closedTrade), "Missing timeframe must NOT match arbitrary trades by exit timestamp")

        // Reject mismatched score when falling back to resolvedAt ≈ closedAt
        let mismatchedScoreOutcome = SignalOutcomeRecord(
            signalId: "legacy-diff-score",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.62, // 62 vs 78
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: mismatchedScoreOutcome, trade: closedTrade))

        // Match when timeframe, score (<= 2 pts), and exit time (<= 60s) all agree
        let validLegacyOutcome = SignalOutcomeRecord(
            signalId: "legacy-ok",
            symbol: "aapl",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.78,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_230,
            timeframe: .h1,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertTrue(CanonicalSignalKey.legacyMatches(outcome: validLegacyOutcome, trade: closedTrade))
    }

    // MARK: - 3. PassiveOutcomeEvaluator: Runner Window, Actual Exit Timestamp, Effective Brier, .tp2Only Expectancy, NaN ATR & Monotonic reconcileWithJournal

    func testPassiveOutcomeRunnerWindowActualExitResolvedAtSanitizationAndGeometry() {
        let barOpen: TimeInterval = 1_760_000_400
        let step: TimeInterval = 86_400 // 1D -> fillWindow = 3 -> runnerWindow = 6
        let barClose = barOpen + step
        let sig = makeSignal(id: "passive-1d-runner", symbol: "BTC/USDT", timeframe: .d1, barOpen: barOpen)

        // Bar 1 fills; Bar 2 hits TP1; Bars 3..8 (6 post-TP1 bars) stay between BE and TP2 -> expires on Bar 8 (NOT 48!)
        let bar1Fill = makeBar(openTime: barClose, step: step, open: 100.0, high: 101.0, low: 99.8, close: 100.5)
        let bar2TP1 = makeBar(openTime: barClose + step, step: step, open: 100.5, high: 104.5, low: 100.3, close: 104.2)
        let runnerBars = (0..<6).map { i in
            makeBar(openTime: barClose + Double(i + 2) * step, step: step, open: 104.2, high: 105.5, low: 102.0, close: 104.5)
        }
        // Inject a duplicate and malformed bar to verify sanitization/dedup
        let duplicateBar1 = makeBar(openTime: barClose, step: step, open: 100.0, high: 101.0, low: 99.8, close: 100.5)
        let corruptedSLBar = makeBar(openTime: barClose + 2 * step, step: step, open: 104.0, high: 105.0, low: 0.0, close: 104.5)

        let res = PassiveOutcomeEvaluator.evaluate(
            signal: sig,
            subsequentClosedCandles: [corruptedSLBar, duplicateBar1, bar1Fill, bar2TP1] + runnerBars
        )
        XCTAssertEqual(res.status, .hitTP1)
        XCTAssertEqual(res.resolvedAtEpochSeconds, runnerBars.last?.closeTimeEpochSeconds, "Runner expiry must stamp actual exit bar closeTime, NOT backdated tp1Time")
        XCTAssertNotEqual(res.resolvedAtEpochSeconds, bar2TP1.closeTimeEpochSeconds)

        // BE pullback on Bar 4 after TP1 on Bar 2 must stamp Bar 4 closeTime (never Bar 2 tp1Time!)
        let bar3Hold = makeBar(openTime: barClose + 2 * step, step: step, open: 104.2, high: 105.0, low: 102.5, close: 103.0)
        let bar4BE = makeBar(openTime: barClose + 3 * step, step: step, open: 103.0, high: 103.5, low: 99.5, close: 100.0)
        let beRes = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [bar1Fill, bar2TP1, bar3Hold, bar4BE])
        XCTAssertEqual(beRes.status, .hitTP1)
        XCTAssertEqual(beRes.resolvedAtEpochSeconds, bar4BE.closeTimeEpochSeconds, "BE exit must stamp actual BE bar closeTime")

        // Invalid level geometry -> .invalidated
        let badGeomSig = makeSignal(id: "passive-bad-geom", barOpen: barOpen, entryLow: 97.5, entryHigh: 100.2, entryMid: 100.0, stopLoss: 98.0, tp1: 104.0, tp2: 107.0)
        let badRes = PassiveOutcomeEvaluator.evaluate(signal: badGeomSig, subsequentClosedCandles: [bar1Fill])
        XCTAssertEqual(badRes.status, .invalidated)
        XCTAssertEqual(badRes.lifecycleStatus, .invalidated)
    }

    func testPassiveOutcomeSummarizeEffectiveBrierTP2OnlyExpectancyAndTrapNaNATRGuard() {
        // 1. Empty sample -> effectiveBrierScore == nil (not mimicking 0.0 oracle), legacy brierScore == 0.0
        let empty = PassiveOutcomeEvaluator.summarize(records: [], filter: .headlineFixed)
        XCTAssertEqual(empty.brierScore, 0.0)
        XCTAssertNil(empty.effectiveBrierScore, "Empty calibration sample must return nil effectiveBrierScore")

        // 2. .tp2Only expectancyR includes ALL resolved filled trades (including .hitTP1 partials!)
        let records: [SignalOutcomeRecord] = [
            SignalOutcomeRecord(
                signalId: "r-tp2", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.80, status: .hitTP2,
                netReturnPercent: 6.0, rMultiple: 3.0, strategyIds: ["ict_fvg"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: 1_760_010_000,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            ),
            SignalOutcomeRecord(
                signalId: "r-tp1", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.80, status: .hitTP1,
                netReturnPercent: 3.0, rMultiple: 1.5, strategyIds: ["ict_fvg"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: 1_760_020_000,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            ),
            SignalOutcomeRecord(
                signalId: "r-sl", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.80, status: .hitSL,
                netReturnPercent: -2.0, rMultiple: -1.0, strategyIds: ["ict_fvg"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: 1_760_030_000,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            )
        ]
        let tp2Filter = CalibrationFilterConfig(winDefinition: .tp2Only, categoryScope: .strongOnly, excludeLegacyImmediateFill: true)
        let tp2Summary = PassiveOutcomeEvaluator.summarize(records: records, filter: tp2Filter)
        let expectedAllResolvedExpR = (3.0 + 1.5 - 1.0) / 3.0
        XCTAssertEqual(tp2Summary.winRate, 0.5, accuracy: 1e-9)
        XCTAssertEqual(tp2Summary.expectancyR, expectedAllResolvedExpR, accuracy: 1e-6, ".tp2Only expectancyR must include .hitTP1 partial profits")
        XCTAssertEqual(tp2Summary.strategyRankings.first?.expectancyR ?? 0, expectedAllResolvedExpR, accuracy: 1e-6)
        XCTAssertNotNil(tp2Summary.effectiveBrierScore)
        XCTAssertEqual(tp2Summary.effectiveBrierScore ?? -1, tp2Summary.brierScore, accuracy: 1e-12)

        // 3. TrapEvaluationHelper NaN ATR guard: must NOT propagate Double.nan through Swift.max(.nan, x)
        let triggerTs: TimeInterval = 1_760_004_000
        let bullTrap = BehavioralTrap(
            id: "nan-atr-trap",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 100.0,
            extremePrice: 102.0,
            triggerBarIndex: 10,
            triggerEpochSeconds: triggerTs,
            state: .active,
            expiresAtEpochSeconds: triggerTs + 86_400,
            pierceATRMultiple: 0.6,
            detail: "Bull trap"
        )
        // levelFloor = 100 * 0.002 = 0.2 -> 1.5 * 0.2 = 0.3 -> low <= 99.7 must trigger .respected even with atrReference = .nan
        let followBar = makeBar(openTime: triggerTs, step: 3_600, open: 99.9, high: 100.0, low: 99.0, close: 99.2)
        let outcome = TrapEvaluationHelper.evaluateTrapRespect(trap: bullTrap, subsequentClosedCandles: [followBar], atrReference: .nan)
        XCTAssertEqual(outcome, .respected, "NaN atrReference must fall back to level floor instead of poisoning comparisons")
    }

    func testReconcileWithJournalMonotonicProgressionAndOriginPreservation() {
        let barOpen: TimeInterval = 1_760_000_400
        let step: TimeInterval = 3_600
        let barClose = barOpen + step
        let sig = makeSignal(id: "reconcile-mono", timeframe: .h1, barOpen: barOpen)
        let key = CanonicalSignalKey.make(for: sig)

        // 1. .pending passive record advances to .open when journal is .live, and to .invalidated when journal expired pre-entry
        let passivePending = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [])
        XCTAssertEqual(passivePending.status, .pending)

        let liveJournal = TrackedJournalTrade(
            id: key, symbol: sig.symbol, assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .live, score: 78.0, signalBarTimestamp: barOpen,
            entryZoneLow: 99.8, entryZoneHigh: 100.2, entryPrice: 100.0, fillPrice: 100.0,
            stopLoss: 98.0, target1: 104.0, target2: 107.0, currentPrice: 100.5,
            createdAt: barClose, filledAt: barClose + step, canonicalKey: key
        )
        let afterLive = PassiveOutcomeEvaluator.reconcileWithJournal(records: [passivePending], journalEntries: [liveJournal])
        XCTAssertEqual(afterLive.first?.status, .open, ".pending passive record must advance to .open from closed-bar .live journal")

        let invalidatedJournal = TrackedJournalTrade(
            id: key, symbol: sig.symbol, assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .expired, score: 78.0, signalBarTimestamp: barOpen,
            entryZoneLow: 99.8, entryZoneHigh: 100.2, entryPrice: 100.0,
            stopLoss: 98.0, target1: 104.0, target2: 107.0, currentPrice: 104.5,
            createdAt: barClose, closedAt: barClose + step, canonicalKey: key,
            forensics: JournalForensicsPayload(exitReason: "Invalidated pre-entry (TP1 touched before fill)")
        )
        let afterInv = PassiveOutcomeEvaluator.reconcileWithJournal(records: [passivePending], journalEntries: [invalidatedJournal])
        XCTAssertEqual(afterInv.first?.status, .invalidated, ".pending passive record must advance to .invalidated")

        // 2. .hitTP1 (from .winTrackingTP2 partial R) upgrades to .hitTP2 when journal hits TP2
        let trackingR = EntryFillPolicy.partialTP1LockedR(
            tp1: 104.0, fillAnchor: 100.0, entryPrice: 100.0, stopLoss: 98.0,
            direction: .long, roundTripCostBps: MarketClass.crypto.defaultRoundTripCostBps, hasDistinctTP2: true
        )
        let finalizedTP1R = EntryFillPolicy.finalizedTP1NetR(
            tp1: 104.0, fillAnchor: 100.0, entryPrice: 100.0, stopLoss: 98.0,
            direction: .long, roundTripCostBps: MarketClass.crypto.defaultRoundTripCostBps, hasDistinctTP2: true
        )
        let finalizedTP2R = EntryFillPolicy.finalizedTP2NetR(
            tp1: 104.0, tp2: 107.0, fillAnchor: 100.0, entryPrice: 100.0, stopLoss: 98.0,
            direction: .long, roundTripCostBps: MarketClass.crypto.defaultRoundTripCostBps, hasDistinctTP2: true
        )

        let existingTP1Tracking = SignalOutcomeRecord(
            signalId: sig.id, symbol: sig.symbol, marketClass: .crypto, category: .strongSignal,
            direction: .long, predictedProbability: 0.78, status: .hitTP1,
            netReturnPercent: trackingR * 2.0, rMultiple: trackingR, strategyIds: ["ict_bos"],
            hadMacroCatalyst: false, resolvedAtEpochSeconds: barClose + 2 * step,
            timeframe: .h1, entryBarCloseEpochSeconds: barClose, lifecycleStatus: .resolved,
            isLegacyImmediateFill: false, canonicalKey: key
        )
        let journalTP2 = TrackedJournalTrade(
            id: key, symbol: sig.symbol, assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .winTP2, score: 78.0, signalBarTimestamp: barOpen,
            entryZoneLow: 99.8, entryZoneHigh: 100.2, entryPrice: 100.0, fillPrice: 100.0,
            stopLoss: 98.0, target1: 104.0, target2: 107.0, currentPrice: 107.2,
            realizedR: finalizedTP2R, isWinLocked: true, createdAt: barClose,
            filledAt: barClose + step, tp1HitAt: barClose + 2 * step, closedAt: barClose + 3 * step,
            canonicalKey: key
        )
        let upgradedToTP2 = PassiveOutcomeEvaluator.reconcileWithJournal(records: [existingTP1Tracking], journalEntries: [journalTP2])
        XCTAssertEqual(upgradedToTP2.first?.status, .hitTP2, "reconcileWithJournal must upgrade .hitTP1 -> .hitTP2")
        XCTAssertEqual(upgradedToTP2.first?.rMultiple ?? 0, finalizedTP2R, accuracy: 1e-6)

        // 3. .hitTP1 (tracking partial R) updates to finalized .winTP1 net R (deducting leg-2 cost) and exit timestamp
        let journalFinalTP1 = TrackedJournalTrade(
            id: key, symbol: sig.symbol, assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .winTP1, score: 78.0, signalBarTimestamp: barOpen,
            entryZoneLow: 99.8, entryZoneHigh: 100.2, entryPrice: 100.0, fillPrice: 100.0,
            stopLoss: 98.0, target1: 104.0, target2: 107.0, currentPrice: 100.0,
            realizedR: finalizedTP1R, isWinLocked: true, createdAt: barClose,
            filledAt: barClose + step, tp1HitAt: barClose + 2 * step, closedAt: barClose + 5 * step,
            canonicalKey: key
        )
        let finalizedTP1 = PassiveOutcomeEvaluator.reconcileWithJournal(records: [existingTP1Tracking], journalEntries: [journalFinalTP1])
        XCTAssertEqual(finalizedTP1.first?.status, .hitTP1)
        XCTAssertEqual(finalizedTP1.first?.rMultiple ?? 0, finalizedTP1R, accuracy: 1e-6, "Must deduct leg-2 exit friction when .winTrackingTP2 finalizes to .winTP1")
        XCTAssertEqual(finalizedTP1.first?.resolvedAtEpochSeconds, barClose + 5 * step)

        // 4. Unmatched journal-only .news row preserves origin == .news (never hardcoded .scanner)
        let newsKey = CanonicalSignalKey.make(symbol: "XAU/USD", timeframe: .h1, section: .strongSignals, direction: .long, closedBarEpochSeconds: barClose)
        let newsJournal = TrackedJournalTrade(
            id: newsKey, symbol: "XAU/USD", assetClass: .metals, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .winTP1, score: 80.0, signalBarTimestamp: barOpen,
            entryZoneLow: 2_600, entryZoneHigh: 2_602, entryPrice: 2_601, fillPrice: 2_601,
            stopLoss: 2_590, target1: 2_625, target2: 2_640, currentPrice: 2_625,
            realizedR: 1.0, isWinLocked: true, createdAt: barClose,
            filledAt: barClose + step, tp1HitAt: barClose + 2 * step, closedAt: barClose + 3 * step,
            canonicalKey: newsKey, origin: .news
        )
        let unmatchedMerged = PassiveOutcomeEvaluator.reconcileWithJournal(records: [], journalEntries: [newsJournal])
        XCTAssertEqual(unmatchedMerged.first?.origin, .news, "Unmatched journal trade must preserve .news origin")
    }

    // MARK: - 4. TradeValidityEvaluator: Fill Window, Weekend/Overnight Session Awareness, 0.10R Falling Knife, Geometry & WaitPullback Cautions

    func testTradeValidityFillWindowSessionAwarenessFallingKnifeAndWaitPullbackCautions() {
        // 1. Validity window aligned 1:1 with PassiveOutcomeEvaluator.defaultFillWindowBars
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m15), 14_400)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m30), 21_600)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .h1), 43_200)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .h4), 86_400)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .d1), 259_200)

        // 2. Aging 15m setup at 50m (> 45m fresh window, < 4h fill window) -> .cautionRisk, NOT hard .expired; hard .expired at 4h
        let btcAnchor = utcEpoch(2026, 7, 15, 12, 0)
        let btc15m = makeSignal(id: "btc-15m-aging", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .m15, barOpen: btcAnchor - 900, barClose: btcAnchor)
        let aging = TradeValidityEvaluator.evaluate(
            signal: btc15m,
            context: TradeValidityContext(nowEpochSeconds: btcAnchor + 3_000, liveQuotePrice: 100.0, liveQuoteEpochSeconds: btcAnchor + 2_995)
        )
        XCTAssertEqual(aging.status, .cautionRisk, "Aging setup inside 16-bar fill window must caution instead of prematurely expiring")
        XCTAssertEqual(aging.primaryReasonCode, .lateValidityTimer)

        let hardExpired = TradeValidityEvaluator.evaluate(
            signal: btc15m,
            context: TradeValidityContext(nowEpochSeconds: btcAnchor + 14_400, liveQuotePrice: 100.0, liveQuoteEpochSeconds: btcAnchor + 14_395)
        )
        XCTAssertEqual(hardExpired.status, .invalidDoNotTrade)
        XCTAssertEqual(hardExpired.primaryReasonCode, .expired)

        // 3. TradFi weekend survival: EUR/USD 1H anchored Friday 16:00 ET, evaluated Sunday 18:00 ET (50h wall-clock, 2h open session)
        let fri1600ET = nyEpoch(2026, 7, 17, 16, 0) // Friday 16:00 EDT (FX closes Fri 17:00 ET, reopens Sun 17:00 ET)
        let sun1800ET = nyEpoch(2026, 7, 19, 18, 0) // Sunday 18:00 EDT (2h open elapsed: Fri 16-17 + Sun 17-18)
        let eurSig = makeSignal(id: "eur-weekend", symbol: "EUR/USD", marketClass: .forex, timeframe: .h1, barOpen: fri1600ET - 3_600, barClose: fri1600ET)
        let weekendEval = TradeValidityEvaluator.evaluate(
            signal: eurSig,
            context: TradeValidityContext(nowEpochSeconds: sun1800ET, liveQuotePrice: 100.0, liveQuoteEpochSeconds: sun1800ET - 3)
        )
        XCTAssertNotEqual(weekendEval.primaryReasonCode, .expired, "EUR/USD 1H signal must NOT expire over weekend closure")
        XCTAssertEqual(weekendEval.ageSeconds, 7_200, accuracy: 1.0, "Only 2h of open session elapsed across 50h weekend")

        // 4. US Stock overnight survival: AAPL 15m anchored Thu 15:45 ET (barClose 16:00 ET), evaluated Fri 09:45 ET (15m open elapsed!)
        let thu1600ET = nyEpoch(2026, 7, 16, 16, 0)
        let fri0945ET = nyEpoch(2026, 7, 17, 9, 45)
        let aaplSig = makeSignal(id: "aapl-overnight", symbol: "AAPL", marketClass: .stocks, timeframe: .m15, barOpen: thu1600ET - 900, barClose: thu1600ET)
        let overnightEval = TradeValidityEvaluator.evaluate(
            signal: aaplSig,
            context: TradeValidityContext(nowEpochSeconds: fri0945ET, liveQuotePrice: 100.0, liveQuoteEpochSeconds: fri0945ET - 2)
        )
        XCTAssertEqual(overnightEval.status, .validTakeNow, "AAPL 15m setup must survive 17.5h overnight close with only 15m open elapsed")
        XCTAssertEqual(overnightEval.ageSeconds, 900, accuracy: 1.0)

        // 5. Falling knife beyond 0.10R adverse tolerance MUST NOT be .validTakeNow!
        // LONG: entryLow=99, entryMid=100, entryHigh=101, SL=95 -> plannedRisk=5, 0.10R=0.50 -> adverseFloor=98.50
        let knifeSig = makeSignal(
            id: "knife-test", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
            barOpen: btcAnchor - 3_600, barClose: btcAnchor,
            entryLow: 99.0, entryHigh: 101.0, entryMid: 100.0, stopLoss: 95.0, tp1: 110.0, tp2: 115.0
        )
        let withinTolerance = TradeValidityEvaluator.evaluate(
            signal: knifeSig,
            context: TradeValidityContext(nowEpochSeconds: btcAnchor + 300, liveQuotePrice: 98.70, liveQuoteEpochSeconds: btcAnchor + 298)
        )
        XCTAssertEqual(withinTolerance.status, .validTakeNow, "Within 0.10R adverse tolerance remains validTakeNow")

        let pastTolerance = TradeValidityEvaluator.evaluate(
            signal: knifeSig,
            context: TradeValidityContext(nowEpochSeconds: btcAnchor + 300, liveQuotePrice: 97.50, liveQuoteEpochSeconds: btcAnchor + 298)
        )
        XCTAssertEqual(pastTolerance.status, .cautionRisk, "Falling knife past 0.10R adverse tolerance must NOT return .validTakeNow")
        XCTAssertEqual(pastTolerance.primaryReasonCode, .adverseDrawdown)

        // 6. Tight isLevelGeometryValid rejects zone overlapping SL or TP1
        let badZoneSig = makeSignal(
            id: "bad-zone", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
            barOpen: btcAnchor - 3_600, barClose: btcAnchor,
            entryLow: 94.5, entryHigh: 101.0, entryMid: 100.0, stopLoss: 95.0, tp1: 110.0, tp2: 115.0
        )
        let badZoneEval = TradeValidityEvaluator.evaluate(
            signal: badZoneSig,
            context: TradeValidityContext(nowEpochSeconds: btcAnchor + 300, liveQuotePrice: 100.0, liveQuoteEpochSeconds: btcAnchor + 298)
        )
        XCTAssertEqual(badZoneEval.status, .invalidDoNotTrade)
        XCTAssertEqual(badZoneEval.primaryReasonCode, .missingLevelsOrNeutral)

        // 7. Priority-5 cautions MUST attach to .waitPullback.secondaryReasons (never hidden!)
        let nowPullback = btcAnchor + 300
        let approachingCPI = EconomicEvent(
            semanticKey: "US|cpi|wait-caution",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: nowPullback + 1_500, // 25m ahead -> highImpactNewsApproaching
            actual: nil
        )
        let cautionAI = ReflexJudgment(
            regime: "highVol", direction: .long, setupQuality: 1, confidence: 0.6,
            riskState: .safe, agree: false, catalystBias: "neutral", invalidationCheck: "Macro event ahead"
        )
        let pullbackSig = makeSignal(
            id: "wait-cautions", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
            regime: .highVol, barOpen: btcAnchor - 3_600, barClose: btcAnchor,
            entryLow: 99.9, entryHigh: 100.1, entryMid: 100.0, stopLoss: 99.0, tp1: 104.0, tp2: 106.0,
            aiJudgment: cautionAI, aiConfirmed: false
        )
        // Quote 101.40 -> 35% toward TP1 -> .waitPullback
        let pullbackEval = TradeValidityEvaluator.evaluate(
            signal: pullbackSig,
            context: TradeValidityContext(
                nowEpochSeconds: nowPullback,
                liveQuotePrice: 101.40,
                liveQuoteEpochSeconds: nowPullback - 2,
                calendarEvents: [approachingCPI]
            )
        )
        XCTAssertEqual(pullbackEval.status, .waitPullback)
        XCTAssertTrue(pullbackEval.secondaryReasons.contains(where: { $0.contains("US CPI") }), "Approaching CPI caution must not be hidden by .waitPullback")
        XCTAssertTrue(pullbackEval.secondaryReasons.contains(where: { $0.contains("High-volatility") }), "High-vol caution must not be hidden by .waitPullback")
        XCTAssertTrue(pullbackEval.secondaryReasons.contains(where: { $0.contains("AI Judge") }), "AI caution must not be hidden by .waitPullback")
    }

    // MARK: - 5. ConfidenceCalibrator: Smooth Empirical Bayes Shrinkage (No N=99->100 Cliff) & Chronological OOS Brier/BSS/ECE

    func testConfidenceCalibratorSmoothEmpiricalBayesNoCliffAndChronologicalOOS() throws {
        func makeRec(idx: Int, score: Double, isWin: Bool, profile: String) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: "eb-\(profile)-\(idx)",
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: .strongSignal,
                direction: .long,
                predictedProbability: score / 100.0,
                status: isWin ? .hitTP1 : .hitSL,
                netReturnPercent: isWin ? 2.0 : -1.0,
                rMultiple: isWin ? 2.0 : -1.0,
                strategyIds: ["ict_bos"],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: 1_760_000_000 + Double(idx) * 3_600,
                lifecycleStatus: .resolved,
                filledAtEpochSeconds: 1_760_000_000 + Double(idx) * 3_600 - 1_800,
                fillWindowBars: 12,
                isLegacyImmediateFill: false,
                activeStrategyProfileKey: profile
            )
        }

        // 1. Disjoint global baseline (150 trades, ~45% WR) vs active profile (75% WR): smooth transition across n = 99 -> 100
        let otherRecords = (0..<150).map { i in
            makeRec(idx: i, score: (i % 2 == 0) ? 70.0 : 85.0, isWin: (i % 20) < 9, profile: "profile_other")
        }
        let match99 = (0..<99).map { i in
            makeRec(idx: 200 + i, score: 75.0 + Double(i % 2) * 10.0, isWin: (i % 4) != 0, profile: "profile_active")
        }
        let match100 = match99 + [makeRec(idx: 299, score: 85.0, isWin: true, profile: "profile_active")]

        let cal0 = ConfidenceCalibrator.fit(records: otherRecords, filter: .headlineFixed, activeProfileKey: "profile_active")
        let cal25 = ConfidenceCalibrator.fit(records: otherRecords + Array(match99.prefix(25)), filter: .headlineFixed, activeProfileKey: "profile_active")
        let cal99 = ConfidenceCalibrator.fit(records: otherRecords + match99, filter: .headlineFixed, activeProfileKey: "profile_active")
        let cal100 = ConfidenceCalibrator.fit(records: otherRecords + match100, filter: .headlineFixed, activeProfileKey: "profile_active")

        let p0 = try XCTUnwrap(cal0.calibratedProbability(forRawScore: 80.0))
        let p25 = try XCTUnwrap(cal25.calibratedProbability(forRawScore: 80.0))
        let p99 = try XCTUnwrap(cal99.calibratedProbability(forRawScore: 80.0))
        let p100 = try XCTUnwrap(cal100.calibratedProbability(forRawScore: 80.0))

        XCTAssertLessThan(p0, p25, "Higher-WR active profile should smoothly pull posterior upward from disjoint prior")
        XCTAssertLessThan(p25, p99, "More active-profile evidence should move posterior closer to 75% empirical rate")
        XCTAssertLessThan(abs(p100 - p99), 0.01, "Hierarchical Empirical Bayes L2 prior must eliminate the abrupt N=99->100 cliff")
        XCTAssertEqual(cal99.sampleCount, 249)
        XCTAssertEqual(cal100.sampleCount, 250, "Sample count must remain continuous across n=99->100")

        // 2. Chronological expanding-window OOS evaluation (N=150 predictive series: 88 -> 80% WR, 62 -> 30% WR)
        let predictive = (0..<150).map { i in
            let high = (i % 2 == 0)
            let score = high ? 88.0 : 62.0
            let isWin = high ? ((i % 10) < 8) : ((i % 10) < 3)
            return makeRec(idx: i, score: score, isWin: isWin, profile: "predictive")
        }
        let oos = try XCTUnwrap(ConfidenceCalibrator.evaluateOutOfSample(records: predictive, filter: .headlineFixed))
        XCTAssertEqual(oos.oosSampleCount, 50)
        XCTAssertLessThan(oos.oosBrierScore, oos.climatologyBrierScore)
        XCTAssertGreaterThan(oos.brierSkillScore ?? -1.0, 0.15, "Predictive score series must achieve positive OOS Brier Skill Score")
        XCTAssertGreaterThanOrEqual(oos.expectedCalibrationError, 0.0)
        XCTAssertLessThanOrEqual(oos.expectedCalibrationError, 1.0)

        let summary = PassiveOutcomeEvaluator.summarize(records: predictive, filter: .headlineFixed)
        XCTAssertEqual(summary.oosBrierScore ?? -1, oos.oosBrierScore, accuracy: 1e-12)
        XCTAssertEqual(summary.brierSkillScore ?? -1, oos.brierSkillScore ?? -2, accuracy: 1e-12)
        XCTAssertEqual(summary.expectedCalibrationError ?? -1, oos.expectedCalibrationError, accuracy: 1e-12)

        // 3. Verify Sprint 1 P0-02 active-set solver still converges cleanly on inverted scores & WilsonInterval guards NaN z
        var inverted: [SignalOutcomeRecord] = []
        for i in 0..<60 {
            inverted.append(makeRec(idx: i, score: 88.0, isWin: i < 24, profile: "inv"))
            inverted.append(makeRec(idx: 60 + i, score: 60.0, isWin: i < 42, profile: "inv"))
        }
        let invCal = ConfidenceCalibrator.fit(records: inverted, filter: .headlineFixed)
        XCTAssertEqual(invCal.slopeA, 0.05, accuracy: 1e-6)
        let meanInvP = inverted.reduce(0.0) { $0 + (invCal.calibratedProbability(forRawScore: $1.predictedProbability * 100.0) ?? 0.0) } / Double(inverted.count)
        XCTAssertEqual(meanInvP, 0.55, accuracy: 0.005)
        XCTAssertNil(WilsonInterval.compute(wins: 5, total: 10, z: .nan))
    }

    // MARK: - 6. WinRateBreakdown: .neutral, Newcombe-Wilson CI, isLowConfidence, byOrigin Filters, <50 Bucket & No Tracking Double-Count

    func testWinRateBreakdownNeutralNewcombeWilsonCILowConfidenceByOriginSub50AndNoDoubleCount() throws {
        func makeCryptoOutcome(idx: Int, ofStatus: String, isWin: Bool, score: Double = 78.0, rr: Double = 2.2, category: SignalCategory = .strongSignal) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: "of-\(idx)-\(ofStatus)",
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: category,
                direction: .long,
                predictedProbability: score / 100.0,
                status: isWin ? .hitTP1 : .hitSL,
                netReturnPercent: isWin ? 2.0 : -1.0,
                rMultiple: isWin ? 2.0 : -1.0,
                strategyIds: ["ict_bos"],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: 1_760_000_000 + Double(idx) * 3_600,
                riskRewardRatio: rr,
                lifecycleStatus: .resolved,
                isLegacyImmediateFill: false,
                orderFlowStatus: ofStatus
            )
        }

        // 1. Low-confidence check: 1 aligned + 1 conflicting + 40 off + 5 neutral (totalSamples = 47 >= 30) MUST stay isLowConfidence == true!
        var smallLegRecords: [SignalOutcomeRecord] = [
            makeCryptoOutcome(idx: 1, ofStatus: OrderFlowAlignment.aligned.rawValue, isWin: true),
            makeCryptoOutcome(idx: 2, ofStatus: OrderFlowAlignment.conflicting.rawValue, isWin: false)
        ]
        for i in 0..<5 {
            smallLegRecords.append(makeCryptoOutcome(idx: 10 + i, ofStatus: OrderFlowAlignment.neutral.rawValue, isWin: i < 3))
        }
        for i in 0..<40 {
            smallLegRecords.append(makeCryptoOutcome(idx: 100 + i, ofStatus: "off", isWin: i < 20))
        }
        let smallDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: smallLegRecords, filter: .headlineFixed)
        XCTAssertEqual(smallDelta.neutral.totalResolved, 5, "OrderFlowAlignment.neutral must be tracked instead of silently dropped")
        XCTAssertEqual(smallDelta.totalSamples, 47, "totalSamples must sum aligned + neutral + conflicting + off")
        XCTAssertTrue(smallDelta.isLowConfidence, "isLowConfidence must require BOTH aligned >= 30 AND conflicting >= 30")
        XCTAssertNotNil(smallDelta.differenceCI95Low)
        XCTAssertNotNil(smallDelta.differenceCI95High)

        // 2. High-confidence + Newcombe-Wilson 95% CI verification (36/50 aligned vs 20/50 conflicting -> +32%, CI ~[0.1257, 0.4826])
        var largeRecords: [SignalOutcomeRecord] = []
        for i in 0..<50 {
            largeRecords.append(makeCryptoOutcome(idx: i, ofStatus: OrderFlowAlignment.aligned.rawValue, isWin: i < 36))
            largeRecords.append(makeCryptoOutcome(idx: 100 + i, ofStatus: OrderFlowAlignment.conflicting.rawValue, isWin: i < 20))
        }
        let largeDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: largeRecords, filter: .headlineFixed)
        XCTAssertFalse(largeDelta.isLowConfidence)
        XCTAssertEqual(largeDelta.winRateDeltaAlignedVsConflicting ?? 0, 0.32, accuracy: 1e-6)
        XCTAssertEqual(largeDelta.differenceCI95Low ?? 0, 0.1257, accuracy: 0.005)
        XCTAssertEqual(largeDelta.differenceCI95High ?? 0, 0.4826, accuracy: 0.005)

        // Codable backward compatibility on CryptoOrderFlowEdgeDelta missing neutral/CI keys
        let decodedLarge = try JSONDecoder().decode(CryptoOrderFlowEdgeDelta.self, from: JSONEncoder().encode(largeDelta))
        XCTAssertEqual(decodedLarge, largeDelta)

        // 3. byOrigin enforces minimumConfidencePercent and minimumRiskReward
        let filterRecs: [SignalOutcomeRecord] = [
            makeCryptoOutcome(idx: 1, ofStatus: "off", isWin: true, score: 85.0, rr: 2.5, category: .strongSignal),
            makeCryptoOutcome(idx: 2, ofStatus: "off", isWin: false, score: 65.0, rr: 2.5, category: .strongSignal), // fails conf >= 80
            makeCryptoOutcome(idx: 3, ofStatus: "off", isWin: false, score: 85.0, rr: 1.5, category: .strongSignal)  // fails rr >= 2.0
        ]
        let traps = [
            TrapOutcomeSummaryItem(id: "t-hi", outcome: .respected, confidencePercent: 85.0),
            TrapOutcomeSummaryItem(id: "t-lo", outcome: .invalidated, confidencePercent: 60.0)
        ]
        let strictFilter = CalibrationFilterConfig(
            winDefinition: .tp1OrTp2,
            categoryScope: .allEvaluated,
            minimumConfidencePercent: 80.0,
            minimumRiskReward: 2.0,
            excludeLegacyImmediateFill: true
        )
        let filteredOrigin = WinRateBreakdown.byOrigin(records: filterRecs, trapOutcomes: traps, filter: strictFilter)
        XCTAssertEqual(filteredOrigin.first { $0.group == .strongSignals }?.totalResolved, 1)
        XCTAssertEqual(filteredOrigin.first { $0.group == .trapAlerts }?.totalResolved, 1)

        // 4. byStrengthBucket includes <50 bucket when legacy <50 rows exist, and preserves 4 buckets otherwise
        let legacySub50 = [
            makeCryptoOutcome(idx: 1, ofStatus: "off", isWin: false, score: 42.0),
            makeCryptoOutcome(idx: 2, ofStatus: "off", isWin: true, score: 75.0)
        ]
        let withSub50 = WinRateBreakdown.byStrengthBucket(records: legacySub50, filter: .headlineFixed)
        XCTAssertEqual(withSub50.count, 5)
        XCTAssertEqual(withSub50.first?.label, "<50")
        XCTAssertEqual(withSub50.first?.totalResolved, 1)
        XCTAssertEqual(withSub50.reduce(0) { $0 + $1.totalResolved }, 2)

        // 5. byJournalSection must NOT double-count .winTrackingTP2 in liveCount
        let baseTs: TimeInterval = 1_760_000_400
        let trackingEntry = TrackedJournalTrade(
            id: "j-track", symbol: "BTC/USDT", assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .winTrackingTP2, score: 80.0, signalBarTimestamp: baseTs,
            entryZoneLow: 99, entryZoneHigh: 101, entryPrice: 100, fillPrice: 100,
            stopLoss: 98, target1: 104, target2: 107, currentPrice: 105, realizedR: 0.9, isWinLocked: true,
            orderFlowStatus: OrderFlowAlignment.neutral.rawValue, createdAt: baseTs + 3_600
        )
        let pureLiveEntry = TrackedJournalTrade(
            id: "j-live", symbol: "BTC/USDT", assetClass: .crypto, timeframe: .h1, direction: .long,
            section: .strongSignals, status: .live, score: 80.0, signalBarTimestamp: baseTs + 3_600,
            entryZoneLow: 99, entryZoneHigh: 101, entryPrice: 100, fillPrice: 100,
            stopLoss: 98, target1: 104, target2: 107, currentPrice: 101, createdAt: baseTs + 7_200
        )
        let sectionStats = WinRateBreakdown.byJournalSection(entries: [trackingEntry, pureLiveEntry])
        let strongSec = try XCTUnwrap(sectionStats.first { $0.section == .strongSignals })
        XCTAssertEqual(strongSec.wins, 1)
        XCTAssertEqual(strongSec.liveCount, 1, "liveCount must count strictly .live without double-counting .winTrackingTP2")
        XCTAssertEqual(strongSec.trackingTP2Count, 1)
        XCTAssertEqual(strongSec.wins + strongSec.losses + strongSec.liveCount + strongSec.pendingCount + strongSec.expiredCount, 2)

        let entryOFDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [trackingEntry])
        XCTAssertEqual(entryOFDelta.neutral.totalResolved, 1)
    }

    // MARK: - 7. LiveCandleAggregator & HistoryMerge: TradFi Phase Offset, 3-Tick Gap Replay/Guards, Synthetic Rollover & Finite Timestamps

    func testLiveCandleAggregatorTradFiPhaseOffsetGapReplayAndSyntheticRollover() {
        // 1. US Stock 1H (:30-offset seed [13:30 UTC, 14:30 UTC]) accepts 14:31 UTC & 14:55 UTC ticks (previously 50% dropped!)
        let open1330 = utcEpoch(2026, 7, 15, 13, 30)
        let close1430 = utcEpoch(2026, 7, 15, 14, 30)
        let stock1HSeed = makeBar(openTime: open1330, closeTime: close1430, open: 200, high: 202, low: 199, close: 201, volume: 1_000)
        var agg1H = LiveCandleAggregator(timeframe: .h1, seed: stock1HSeed, marketClass: .stocks)
        XCTAssertEqual(agg1H.bucketPhaseOffsetSeconds, 1_800, accuracy: 1e-6)

        // Delayed tick inside closed seed [13:30, 14:30) rejected
        if case .rejected = agg1H.ingest(LiveTick(price: 201.2, epochSeconds: open1330 + 1_200, volume: 10)) {
            // expected
        } else {
            XCTFail("Delayed tick before seed.closeTime must be rejected")
        }

        // Live tick at 14:31 UTC ACCEPTED into phase-aligned [14:30, 15:30] bucket
        let u1H = agg1H.ingest(LiveTick(price: 201.5, epochSeconds: close1430 + 60, volume: 50))
        if case .formingUpdated(let bar) = u1H {
            XCTAssertEqual(bar.openTimeEpochSeconds, close1430, accuracy: 1e-6)
            XCTAssertEqual(bar.closeTimeEpochSeconds, close1430 + 3_600, accuracy: 1e-6)
            XCTAssertEqual(bar.open, 201.5)
        } else {
            XCTFail("14:31 UTC tick on :30-offset 1H US stock seed MUST be accepted")
        }

        // 2. US Stock 1D (13:30 UTC seed) accepts next-day 14:00 UTC tick (previously 100% dropped!)
        let day1Open = utcEpoch(2026, 7, 15, 13, 30)
        let day2Open = utcEpoch(2026, 7, 16, 13, 30)
        let stock1DSeed = makeBar(openTime: day1Open, closeTime: day2Open, open: 200, high: 205, low: 198, close: 204, volume: 50_000)
        var agg1D = LiveCandleAggregator(timeframe: .d1, seed: stock1DSeed, marketClass: .stocks)
        let u1D = agg1D.ingest(LiveTick(price: 204.5, epochSeconds: day2Open + 1_800, volume: 1_200))
        if case .formingUpdated(let bar) = u1D {
            XCTAssertEqual(bar.openTimeEpochSeconds, day2Open, accuracy: 1e-6)
            XCTAssertEqual(bar.close, 204.5)
        } else {
            XCTFail("Next-day 14:00 UTC tick on 13:30 UTC 1D US stock seed MUST be accepted")
        }

        // 3. Drifting ramp exploit (100 -> 109 -> 117 -> 126 on 8% crypto guard) REJECTED because anchored to initial 109
        let base: TimeInterval = 1_760_004_000
        let cryptoSeed = makeBar(openTime: base - 3_600, closeTime: base, open: 100, high: 101, low: 99, close: 100, volume: 100)
        var rampAgg = LiveCandleAggregator(timeframe: .h1, seed: cryptoSeed, marketClass: .crypto)
        if case .rejected = rampAgg.ingest(LiveTick(price: 109.0, epochSeconds: base + 10)) {} else { XCTFail("Tick 1 must reject") }
        if case .rejected = rampAgg.ingest(LiveTick(price: 117.0, epochSeconds: base + 20)) {} else { XCTFail("Tick 2 must reject") }
        if case .rejected = rampAgg.ingest(LiveTick(price: 126.0, epochSeconds: base + 30)) {} else { XCTFail("Drifting ramp tick 3 (>8% from initial 109) MUST reject") }

        // 4. Duplicate-timestamp bad-tick spike (115@t=10, 115@t=10, 115@t=10) REJECTED
        var dupAgg = LiveCandleAggregator(timeframe: .h1, seed: cryptoSeed, marketClass: .crypto)
        for _ in 0..<4 {
            if case .rejected = dupAgg.ingest(LiveTick(price: 115.0, epochSeconds: base + 10)) {
                // expected
            } else {
                XCTFail("Duplicate-epoch bad ticks must NEVER confirm a gap")
            }
        }

        // 5. Legitimate 3-tick gap replays ALL 3 buffered ticks preserving tick #1 open, tick #2 high, tick #3 close & summed volume
        var gapAgg = LiveCandleAggregator(timeframe: .h1, seed: cryptoSeed, marketClass: .crypto)
        if case .rejected = gapAgg.ingest(LiveTick(price: 115.0, epochSeconds: base + 10, volume: 10)) {} else { XCTFail("Gap tick 1 must buffer") }
        if case .rejected = gapAgg.ingest(LiveTick(price: 118.0, epochSeconds: base + 20, volume: 15)) {} else { XCTFail("Gap tick 2 must buffer") }
        let confirmed = gapAgg.ingest(LiveTick(price: 116.0, epochSeconds: base + 30, volume: 20))
        if case .formingUpdated(let bar) = confirmed {
            XCTAssertEqual(bar.open, 115.0, accuracy: 1e-6, "Replay must preserve Tick #1 gap open")
            XCTAssertEqual(bar.high, 118.0, accuracy: 1e-6, "Replay must preserve Tick #2 gap high")
            XCTAssertEqual(bar.low, 115.0, accuracy: 1e-6, "Replay must preserve Tick #1 gap low")
            XCTAssertEqual(bar.close, 116.0, accuracy: 1e-6)
            XCTAssertEqual(bar.volume ?? 0, 45.0, accuracy: 1e-6, "Replay must sum all 3 buffered tick volumes")
        } else {
            XCTFail("3rd clustered advancing gap tick must confirm and replay all 3 ticks")
        }

        // 6. Synthetic rollover metadata flagged on rollover & cleared when authoritative exchange closed bar arrives
        XCTAssertFalse(gapAgg.isSyntheticRollover)
        let rollUpdate = gapAgg.ingest(LiveTick(price: 116.5, epochSeconds: base + 3_605, volume: 5))
        XCTAssertTrue(rollUpdate.isSyntheticRollover)
        XCTAssertTrue(gapAgg.isSyntheticRollover)
        if case .rolledOver(let closed, _) = rollUpdate {
            XCTAssertTrue(gapAgg.isSyntheticRolloverBar(openTimeEpochSeconds: closed.openTimeEpochSeconds))
            gapAgg.acknowledgeAuthoritativeClosedBars([closed])
            XCTAssertFalse(gapAgg.isSyntheticRollover)
            XCTAssertFalse(gapAgg.isSyntheticRolloverBar(openTimeEpochSeconds: closed.openTimeEpochSeconds))
        } else {
            XCTFail("Expected rollover")
        }
    }

    func testHistoryMergeRejectsNonFiniteAndNegativeTimestampsAndSanitizesVolume() {
        let base: TimeInterval = 1_760_000_000
        let step: TimeInterval = 3_600
        let now = base + 5 * step

        let validBar = makeBar(openTime: base, step: step, open: 100, high: 102, low: 99, close: 101, volume: 10)
        let nanOpen = Candle(openTimeEpochSeconds: .nan, closeTimeEpochSeconds: base + step, open: 100, high: 102, low: 99, close: 101, volume: 10, isClosed: true)
        let negInfOpen = Candle(openTimeEpochSeconds: -.infinity, closeTimeEpochSeconds: base + step, open: 100, high: 102, low: 99, close: 101, volume: 10, isClosed: true)
        let posInfClose = Candle(openTimeEpochSeconds: base + step, closeTimeEpochSeconds: .infinity, open: 100, high: 102, low: 99, close: 101, volume: 10, isClosed: true)
        let zeroOpen = Candle(openTimeEpochSeconds: 0, closeTimeEpochSeconds: step, open: 100, high: 102, low: 99, close: 101, volume: 10, isClosed: true)
        let nanVolumeBar = makeBar(openTime: base + step, step: step, open: 101, high: 103, low: 100, close: 102, volume: .nan)

        let merged = HistoryMerge.merge(
            existing: [validBar, nanOpen, negInfOpen, posInfClose, zeroOpen, nanVolumeBar],
            older: [],
            serverNowEpochSeconds: now
        )
        XCTAssertEqual(merged.count, 2, "All non-finite / non-positive timestamp bars must be dropped")
        XCTAssertEqual(merged[0].openTimeEpochSeconds, base)
        XCTAssertEqual(merged[1].openTimeEpochSeconds, base + step)
        XCTAssertNil(merged[1].volume, "Non-finite volume must be sanitized to nil")

        // Non-finite serverNowEpochSeconds returns []
        XCTAssertTrue(HistoryMerge.merge(existing: [validBar], older: [], serverNowEpochSeconds: .nan).isEmpty)
    }

    func testBlendedTrackingTP2LiveRDeductsLeg2FrictionMonotonically() {
        let costBps = 20.0 // 0.20% round-trip cost -> 0.10R on a 2% planned stop

        // LONG: entry 100, fill 100.1, SL 98 (plannedRisk = 2.0), TP1 104, TP2 108
        let longAtBE = EntryFillPolicy.blendedTrackingTP2LiveR(
            tp1: 104.0, markPrice: 100.1, fillAnchor: 100.1,
            entryPrice: 100.0, stopLoss: 98.0, direction: .long, roundTripCostBps: costBps
        )
        let longFinalTP1 = EntryFillPolicy.finalizedTP1NetR(
            tp1: 104.0, fillAnchor: 100.1,
            entryPrice: 100.0, stopLoss: 98.0, direction: .long, roundTripCostBps: costBps, hasDistinctTP2: true
        )
        XCTAssertEqual(longAtBE, longFinalTP1, accuracy: 1e-12, "Live blended R at breakeven must equal finalizedTP1NetR without downward step")

        let longMid = EntryFillPolicy.blendedTrackingTP2LiveR(
            tp1: 104.0, markPrice: 105.0, fillAnchor: 100.1,
            entryPrice: 100.0, stopLoss: 98.0, direction: .long, roundTripCostBps: costBps
        )
        let longAtTP2 = EntryFillPolicy.blendedTrackingTP2LiveR(
            tp1: 104.0, markPrice: 108.0, fillAnchor: 100.1,
            entryPrice: 100.0, stopLoss: 98.0, direction: .long, roundTripCostBps: costBps
        )
        let longFinalTP2 = EntryFillPolicy.finalizedTP2NetR(
            tp1: 104.0, tp2: 108.0, fillAnchor: 100.1,
            entryPrice: 100.0, stopLoss: 98.0, direction: .long, roundTripCostBps: costBps, hasDistinctTP2: true
        )
        XCTAssertEqual(longAtTP2, longFinalTP2, accuracy: 1e-12, "Live blended R at TP2 must equal finalizedTP2NetR")
        XCTAssertLessThan(longAtBE, longMid)
        XCTAssertLessThan(longMid, longAtTP2)

        // SHORT: entry 100, fill 99.9, SL 102, TP1 96, TP2 92
        let shortAtBE = EntryFillPolicy.blendedTrackingTP2LiveR(
            tp1: 96.0, markPrice: 99.9, fillAnchor: 99.9,
            entryPrice: 100.0, stopLoss: 102.0, direction: .short, roundTripCostBps: costBps
        )
        let shortFinalTP1 = EntryFillPolicy.finalizedTP1NetR(
            tp1: 96.0, fillAnchor: 99.9,
            entryPrice: 100.0, stopLoss: 102.0, direction: .short, roundTripCostBps: costBps, hasDistinctTP2: true
        )
        XCTAssertEqual(shortAtBE, shortFinalTP1, accuracy: 1e-12)

        let shortAtTP2 = EntryFillPolicy.blendedTrackingTP2LiveR(
            tp1: 96.0, markPrice: 92.0, fillAnchor: 99.9,
            entryPrice: 100.0, stopLoss: 102.0, direction: .short, roundTripCostBps: costBps
        )
        let shortFinalTP2 = EntryFillPolicy.finalizedTP2NetR(
            tp1: 96.0, tp2: 92.0, fillAnchor: 99.9,
            entryPrice: 100.0, stopLoss: 102.0, direction: .short, roundTripCostBps: costBps, hasDistinctTP2: true
        )
        XCTAssertEqual(shortAtTP2, shortFinalTP2, accuracy: 1e-12)
    }

    func testLiveCandleAggregatorRejectsAfterHoursUSStockTicksAfterClosed1DAndFinal1HSeeds() {
        // 1. Closed 1D US equity seed [Mon 13:30 UTC, Mon 20:00 UTC] (EDT): after-hours tick at Mon 20:01 UTC
        //    maps back to Mon 13:30 UTC (< minAllowedOpenEpochSeconds = Mon 20:00 UTC) and MUST be rejected!
        let monOpen1D = utcEpoch(2026, 6, 15, 13, 30)
        let monClose = utcEpoch(2026, 6, 15, 20, 0)
        let tueOpen = utcEpoch(2026, 6, 16, 13, 30)
        let closed1DSeed = makeBar(openTime: monOpen1D, closeTime: monClose, open: 200, high: 206, low: 199, close: 205, volume: 50_000)
        var agg1D = LiveCandleAggregator(timeframe: .d1, seed: closed1DSeed, marketClass: .stocks)

        let afterHours1D = agg1D.ingest(LiveTick(price: 205.4, epochSeconds: monClose + 60, volume: 100))
        if case .rejected = afterHours1D {
            XCTAssertNil(agg1D.formingCandle, "Rejected after-hours 1D tick must not create a forming bar overwriting the closed seed")
        } else {
            XCTFail("After-hours Mon 20:01 UTC tick after closed [13:30, 20:00] 1D US equity seed MUST be rejected")
        }

        // Next morning's regular open tick at Tue 13:30:05 UTC MUST be accepted cleanly!
        let nextDay1D = agg1D.ingest(LiveTick(price: 206.0, epochSeconds: tueOpen + 5, volume: 250))
        if case .formingUpdated(let bar) = nextDay1D {
            XCTAssertEqual(bar.openTimeEpochSeconds, tueOpen, accuracy: 1e-6)
            XCTAssertEqual(bar.open, 206.0, accuracy: 1e-6)
        } else {
            XCTFail("Next-morning Tue 13:30:05 UTC tick MUST start a new 1D forming bar")
        }

        // 2. Closed final 1H 30m US equity seed [Mon 19:30 UTC, Mon 20:00 UTC]: after-hours tick at Mon 20:01 UTC
        //    maps back to Mon 19:30 UTC (< Mon 20:00 UTC) and MUST be rejected!
        let monFinal1HOpen = utcEpoch(2026, 6, 15, 19, 30)
        let closedFinal1HSeed = makeBar(openTime: monFinal1HOpen, closeTime: monClose, open: 204.5, high: 205.5, low: 204.0, close: 205.0, volume: 8_000)
        var agg1H = LiveCandleAggregator(timeframe: .h1, seed: closedFinal1HSeed, marketClass: .stocks)

        let afterHours1H = agg1H.ingest(LiveTick(price: 205.2, epochSeconds: monClose + 60, volume: 50))
        if case .rejected = afterHours1H {
            XCTAssertNil(agg1H.formingCandle, "Rejected after-hours 1H tick must not overwrite final closed 1H bar")
        } else {
            XCTFail("After-hours Mon 20:01 UTC tick after closed [19:30, 20:00] final 1H US equity seed MUST be rejected")
        }

        let nextDay1H = agg1H.ingest(LiveTick(price: 206.1, epochSeconds: tueOpen + 5, volume: 120))
        if case .formingUpdated(let bar) = nextDay1H {
            XCTAssertEqual(bar.openTimeEpochSeconds, tueOpen, accuracy: 1e-6)
            XCTAssertEqual(bar.open, 206.1, accuracy: 1e-6)
        } else {
            XCTFail("Next-morning Tue 13:30:05 UTC tick MUST be accepted on 1H aggregator")
        }
    }

    func testAnalyzeStrategyPerformanceTP2OnlyPreservesTP1ExpectancyR() throws {
        let base: TimeInterval = 1_760_000_000
        let records: [SignalOutcomeRecord] = [
            SignalOutcomeRecord(
                signalId: "tp2-win", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.80, status: .hitTP2,
                netReturnPercent: 6.0, rMultiple: 3.0, strategyIds: ["ict_bos"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: base + 3_600,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            ),
            SignalOutcomeRecord(
                signalId: "tp1-partial", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.75, status: .hitTP1,
                netReturnPercent: 2.0, rMultiple: 1.0, strategyIds: ["ict_bos"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: base + 7_200,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            ),
            SignalOutcomeRecord(
                signalId: "sl-loss", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.70, status: .hitSL,
                netReturnPercent: -2.0, rMultiple: -1.0, strategyIds: ["ict_bos"],
                hadMacroCatalyst: false, resolvedAtEpochSeconds: base + 10_800,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false
            )
        ]

        let tp2Filter = CalibrationFilterConfig(winDefinition: .tp2Only, excludeLegacyImmediateFill: true)
        let summary = PassiveOutcomeEvaluator.summarize(records: records, filter: tp2Filter)
        let diag = try XCTUnwrap(PassiveOutcomeEvaluator.analyzeStrategyPerformance(records: records, filter: tp2Filter).first { $0.strategyId == "ict_bos" })

        XCTAssertEqual(diag.totalSetups, 2, "TP2-only win rate denominator excludes .hitTP1 partial")
        XCTAssertEqual(diag.wins, 1)
        XCTAssertEqual(diag.expectancyR, 1.0, accuracy: 1e-9, "expectancyR must average all 3 resolved filled trades (3.0 + 1.0 - 1.0)/3 = 1.0R")
        XCTAssertEqual(diag.expectancyR, summary.expectancyR, accuracy: 1e-9, "analyzeStrategyPerformance expectancyR must match summarize under .tp2Only")
    }
}
