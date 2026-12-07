import Foundation
import XCTest
@testable import SignalEngine

final class TradeValidityEvaluatorTests: XCTestCase {

    // MARK: - Helpers

    private func makePsychology(direction: TradeDirection = .long) -> PsychologyReport {
        PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Price-Action Proxies",
            whatHappened: "Institutional sweep and displacement.",
            beginnerPsychology: "Wait for clean structure.",
            proPsychology: "Smart money absorbed stops.",
            behavioralBadges: ["Sweep"],
            evidence: []
        )
    }

    private func makeSignal(
        symbol: String = "EUR/USD",
        marketClass: MarketClass = .forex,
        timeframe: Timeframe = .h1,
        direction: TradeDirection = .long,
        regime: MarketRegime = .trending,
        riskState: RiskState = .safe,
        killzone: KillzoneSession = .london,
        barCloseEpochSeconds: TimeInterval = 1_760_000_000,
        generatedAtEpochSeconds: TimeInterval? = nil,
        levels: TradeLevels? = nil,
        includeDefaultLevels: Bool = true,
        aiJudgment: ReflexJudgment? = nil,
        aiConfirmed: Bool = false
    ) -> TradeSignal {
        let resolvedLevels: TradeLevels?
        if let explicit = levels {
            resolvedLevels = explicit
        } else if includeDefaultLevels {
            if direction == .short {
                resolvedLevels = TradeLevels(
                    entryLow: 99.90,
                    entryHigh: 100.10,
                    entryMid: 100.00,
                    stopLoss: 101.00,
                    tp1: 98.00,
                    tp2: 96.50,
                    riskPercent: 1.0,
                    reward1Percent: 2.0,
                    reward2Percent: 3.5,
                    riskRewardRatio: 2.0,
                    tp2RiskRewardRatio: 3.5
                )
            } else {
                resolvedLevels = TradeLevels(
                    entryLow: 99.90,
                    entryHigh: 100.10,
                    entryMid: 100.00,
                    stopLoss: 99.00,
                    tp1: 102.00,
                    tp2: 103.50,
                    riskPercent: 1.0,
                    reward1Percent: 2.0,
                    reward2Percent: 3.5,
                    riskRewardRatio: 2.0,
                    tp2RiskRewardRatio: 3.5
                )
            }
        } else {
            resolvedLevels = nil
        }

        return TradeSignal(
            id: "sig-\(symbol)-\(timeframe.rawValue)",
            fingerprint: "fp-\(symbol)-\(timeframe.rawValue)-\(Int(barCloseEpochSeconds))",
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: direction,
            tier: .highConviction,
            confidencePercent: 78.0,
            regime: regime,
            riskState: riskState,
            killzone: killzone,
            htfBias: direction,
            generatedAtEpochSeconds: generatedAtEpochSeconds ?? (barCloseEpochSeconds + 600),
            barCloseEpochSeconds: barCloseEpochSeconds,
            levels: resolvedLevels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: makePsychology(direction: direction),
            aiJudgment: aiJudgment,
            aiConfirmed: aiConfirmed,
            dataProvider: "TestFeed"
        )
    }

    private func makeBar(
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        openTime: TimeInterval,
        duration: TimeInterval,
        volume: Double? = 1_000
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + duration,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: true
        )
    }

    // MARK: - Timeframe Windows & Bar Close Anchoring

    func testTimeframeValidityWindowsAndBarCloseAnchoring() {
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m15), 2_700)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .m30), 5_400)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .h1), 10_800)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .h4), 28_800)
        XCTAssertEqual(TradeValidityEvaluator.validityWindowSeconds(for: .d1), 86_400)

        let barClose: TimeInterval = 1_759_993_200 // 2025-10-09 07:00:00 UTC = 08:00:00 BST (.london)
        // Scan ran 30m after bar close; 15m window (45m) MUST anchor to barClose, NOT generatedAt
        let signal = makeSignal(
            timeframe: .m15,
            barCloseEpochSeconds: barClose,
            generatedAtEpochSeconds: barClose + 1_800
        )

        // At barClose + 44m -> still active (60s left, late timer caution)
        let beforeExpiry = TradeValidityEvaluator.evaluate(
            signal: signal,
            context: TradeValidityContext(
                nowEpochSeconds: barClose + 2_640,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: barClose + 2_635
            )
        )
        XCTAssertEqual(beforeExpiry.signalAnchorEpochSeconds, barClose)
        XCTAssertEqual(beforeExpiry.expiresAtEpochSeconds, barClose + 2_700)
        XCTAssertEqual(beforeExpiry.remainingSeconds, 60, accuracy: 0.001)
        XCTAssertEqual(beforeExpiry.status, .cautionRisk)
        XCTAssertEqual(beforeExpiry.primaryReasonCode, .lateValidityTimer)

        // At barClose + 45m (even though generatedAt was only 15m ago) -> EXPIRED!
        let atExpiry = TradeValidityEvaluator.evaluate(
            signal: signal,
            context: TradeValidityContext(
                nowEpochSeconds: barClose + 2_700,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: barClose + 2_695
            )
        )
        XCTAssertEqual(atExpiry.status, .invalidDoNotTrade)
        XCTAssertEqual(atExpiry.primaryReasonCode, .expired)
        XCTAssertTrue(atExpiry.isExpired)
    }

    // MARK: - Core 5 States (Long & Short)

    func testValidTakeNowLongAndShort() {
        let barClose: TimeInterval = 1_759_993_200 // 2025-10-09 07:00:00 UTC = 08:00:00 BST (.london)
        let now = barClose + 600 // 10m into 3h (1H) window

        let longSig = makeSignal(timeframe: .h1, direction: .long, barCloseEpochSeconds: barClose)
        let longRes = TradeValidityEvaluator.evaluate(
            signal: longSig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.02,
                liveQuoteEpochSeconds: now - 5
            )
        )
        XCTAssertEqual(longRes.status, .validTakeNow)
        XCTAssertEqual(longRes.primaryReasonCode, .cleanEntryWindow)
        XCTAssertTrue(longRes.isPriceInsideEntryZone)
        XCTAssertNotNil(longRes.livePrice)
        XCTAssertEqual(longRes.liveRiskReward ?? 0, 1.98 / 1.02, accuracy: 0.01)

        let shortSig = makeSignal(timeframe: .h1, direction: .short, barCloseEpochSeconds: barClose)
        let shortRes = TradeValidityEvaluator.evaluate(
            signal: shortSig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 99.98,
                liveQuoteEpochSeconds: now - 3
            )
        )
        XCTAssertEqual(shortRes.status, .validTakeNow)
        XCTAssertEqual(shortRes.primaryReasonCode, .cleanEntryWindow)
        XCTAssertTrue(shortRes.isPriceInsideEntryZone)
    }

    func testPriceStaleMissingUntrackedAndFutureSkewNeverShowValid() {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 300
        let sig = makeSignal(timeframe: .h1, barCloseEpochSeconds: barClose)

        // Missing quote
        let missing = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(nowEpochSeconds: now)
        )
        XCTAssertEqual(missing.status, .priceStale)
        XCTAssertEqual(missing.primaryReasonCode, .quoteMissing)
        XCTAssertNil(missing.livePrice)

        // Outside 8-symbol LRU cap
        let untracked = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                isLiveFeedTracked: false
            )
        )
        XCTAssertEqual(untracked.status, .priceStale)
        XCTAssertEqual(untracked.primaryReasonCode, .liveFeedUntracked)
        XCTAssertNil(untracked.livePrice)

        // Stale quote (> 60s old) — even if stale price happens to be past SL, MUST report Price Stale first
        let stale = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 98.50,
                liveQuoteEpochSeconds: now - 95
            )
        )
        XCTAssertEqual(stale.status, .priceStale)
        XCTAssertEqual(stale.primaryReasonCode, .quoteStale)
        XCTAssertNil(stale.livePrice)

        // Future-skewed timestamp (> now + 15s)
        let skewed = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now + 30
            )
        )
        XCTAssertEqual(skewed.status, .priceStale)
        XCTAssertEqual(skewed.primaryReasonCode, .quoteStale)
    }

    func testQuoteBasedInvalidatorsSLTP1AndChased() {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 300

        // LONG: entry 99.9..100.1 (mid 100), SL 99, TP1 102
        let longSig = makeSignal(timeframe: .h1, direction: .long, barCloseEpochSeconds: barClose)

        let slHit = TradeValidityEvaluator.evaluate(
            signal: longSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 98.95, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(slHit.status, .invalidDoNotTrade)
        XCTAssertEqual(slHit.primaryReasonCode, .stopLossBreached)

        let tp1Hit = TradeValidityEvaluator.evaluate(
            signal: longSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 102.05, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(tp1Hit.status, .invalidDoNotTrade)
        XCTAssertEqual(tp1Hit.primaryReasonCode, .tp1AlreadyReached)

        // Chased 65% toward TP1 (101.30 -> progress 0.65)
        let chasedProgress = TradeValidityEvaluator.evaluate(
            signal: longSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 101.30, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(chasedProgress.status, .invalidDoNotTrade)
        XCTAssertEqual(chasedProgress.primaryReasonCode, .chasedTooFar)

        // Chased live R:R < 0.80 (100.80 -> reward 1.20 / risk 1.80 = 0.67 < 0.80)
        let chasedRR = TradeValidityEvaluator.evaluate(
            signal: longSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 100.80, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(chasedRR.status, .invalidDoNotTrade)
        XCTAssertEqual(chasedRR.primaryReasonCode, .chasedTooFar)

        // SHORT: entry 99.9..100.1 (mid 100), SL 101, TP1 98
        let shortSig = makeSignal(timeframe: .h1, direction: .short, barCloseEpochSeconds: barClose)
        let shortSL = TradeValidityEvaluator.evaluate(
            signal: shortSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 101.00, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(shortSL.status, .invalidDoNotTrade)
        XCTAssertEqual(shortSL.primaryReasonCode, .stopLossBreached)

        let shortTP1 = TradeValidityEvaluator.evaluate(
            signal: shortSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 97.90, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(shortTP1.status, .invalidDoNotTrade)
        XCTAssertEqual(shortTP1.primaryReasonCode, .tp1AlreadyReached)
    }

    func testWaitPullbackOnProgressAndDegradedRR() {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 300

        // Wide 1:4 R:R setup so 35% progress still has liveRR > 1.3 -> triggers movedTowardTP1
        let wideLevels = TradeLevels(
            entryLow: 99.90,
            entryHigh: 100.10,
            entryMid: 100.00,
            stopLoss: 99.00,
            tp1: 104.00,
            tp2: 106.00,
            riskPercent: 1.0,
            reward1Percent: 4.0,
            reward2Percent: 6.0,
            riskRewardRatio: 4.0,
            tp2RiskRewardRatio: 6.0
        )
        let wideSig = makeSignal(timeframe: .h1, direction: .long, barCloseEpochSeconds: barClose, levels: wideLevels)
        let moved = TradeValidityEvaluator.evaluate(
            signal: wideSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 101.40, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(moved.status, .waitPullback)
        XCTAssertEqual(moved.primaryReasonCode, .movedTowardTP1)

        // Standard 1:2 setup at 100.40 -> progress = 0.20 (< 0.30), liveRR = 1.60 / 1.40 = 1.14 (< 1.30 floor) -> degradedRiskReward
        let stdSig = makeSignal(timeframe: .h1, direction: .long, barCloseEpochSeconds: barClose)
        let degraded = TradeValidityEvaluator.evaluate(
            signal: stdSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 100.40, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(degraded.status, .waitPullback)
        XCTAssertEqual(degraded.primaryReasonCode, .degradedRiskReward)
    }

    func testCautionRiskTriggersAndCryptoOffSessionExemption() {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 300

        // 1. Adverse drawdown > 50% toward SL (entryLow 99.9, SL 99.0 -> 50% is 99.45; test 99.35)
        let baseSig = makeSignal(timeframe: .h1, direction: .long, barCloseEpochSeconds: barClose)
        let ddRes = TradeValidityEvaluator.evaluate(
            signal: baseSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 99.35, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(ddRes.status, .cautionRisk)
        XCTAssertEqual(ddRes.primaryReasonCode, .adverseDrawdown)

        // 2. High-vol regime
        let hvSig = makeSignal(timeframe: .h1, regime: .highVol, barCloseEpochSeconds: barClose)
        let hvRes = TradeValidityEvaluator.evaluate(
            signal: hvSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 100.0, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(hvRes.status, .cautionRisk)
        XCTAssertEqual(hvRes.primaryReasonCode, .highVolatilityRegime)

        // 3. Off-session caution on Forex, but NOT on 24/7 Crypto
        let offSessionNow: TimeInterval = 1_760_000_600 // 2025-10-09 09:03:20 UTC = 10:03:20 BST / 05:03:20 EDT (.offSession)
        let offSessionBarClose: TimeInterval = offSessionNow - 300
        let fxOff = makeSignal(symbol: "EUR/USD", marketClass: .forex, killzone: .offSession, barCloseEpochSeconds: offSessionBarClose)
        let fxOffRes = TradeValidityEvaluator.evaluate(
            signal: fxOff,
            context: TradeValidityContext(nowEpochSeconds: offSessionNow, liveQuotePrice: 100.0, liveQuoteEpochSeconds: offSessionNow - 2)
        )
        XCTAssertEqual(fxOffRes.status, .cautionRisk)
        XCTAssertEqual(fxOffRes.primaryReasonCode, .offSessionLiquidity)

        let cryptoOff = makeSignal(symbol: "BTC/USDT", marketClass: .crypto, killzone: .offSession, barCloseEpochSeconds: offSessionBarClose)
        let cryptoOffRes = TradeValidityEvaluator.evaluate(
            signal: cryptoOff,
            context: TradeValidityContext(nowEpochSeconds: offSessionNow, liveQuotePrice: 100.0, liveQuoteEpochSeconds: offSessionNow - 2)
        )
        XCTAssertEqual(cryptoOffRes.status, .validTakeNow)

        // 4. Unconfirmed AI Judge flags caution
        let cautionJudgment = ReflexJudgment(
            regime: "trending",
            direction: .long,
            setupQuality: 1,
            confidence: 0.65,
            riskState: .safe,
            agree: false,
            catalystBias: "neutral",
            invalidationCheck: "Overhead supply nearby"
        )
        let aiSig = makeSignal(barCloseEpochSeconds: barClose, aiJudgment: cautionJudgment, aiConfirmed: false)
        let aiRes = TradeValidityEvaluator.evaluate(
            signal: aiSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 100.0, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(aiRes.status, .cautionRisk)
        XCTAssertEqual(aiRes.primaryReasonCode, .aiJudgeCaution)
    }

    // MARK: - Non-Quote Hard Invalidators & Priority Over Price Stale

    func testNonQuoteHardInvalidatorsTakePrecedenceOverMissingQuote() {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 300

        // Resolved journal trade (.winTP1, .winTP2, .winTrackingTP2, .loss, .expired) -> Invalid even with nil quote
        let sig = makeSignal(barCloseEpochSeconds: barClose)
        for resolved: JournalTradeStatus in [.winTP1, .winTP2, .winTrackingTP2, .loss, .expired] {
            let res = TradeValidityEvaluator.evaluate(
                signal: sig,
                context: TradeValidityContext(nowEpochSeconds: now, linkedJournalStatus: resolved)
            )
            XCTAssertEqual(res.status, .invalidDoNotTrade)
            XCTAssertEqual(res.primaryReasonCode, .linkedJournalResolved)
        }
        // Active journal statuses (.pending, .live) do NOT invalidate
        for active: JournalTradeStatus in [.pending, .live] {
            let res = TradeValidityEvaluator.evaluate(
                signal: sig,
                context: TradeValidityContext(
                    nowEpochSeconds: now,
                    liveQuotePrice: 100.0,
                    liveQuoteEpochSeconds: now - 2,
                    linkedJournalStatus: active
                )
            )
            XCTAssertEqual(res.status, .validTakeNow)
        }

        // Resolved PassiveOutcomeEvaluator status
        let outcomeRes = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(nowEpochSeconds: now, linkedOutcomeStatus: .hitSL)
        )
        XCTAssertEqual(outcomeRes.status, .invalidDoNotTrade)
        XCTAssertEqual(outcomeRes.primaryReasonCode, .linkedOutcomeResolved)

        // Crisis regime override
        let crisisRes = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(nowEpochSeconds: now, activeRegimeOverride: .crisis)
        )
        XCTAssertEqual(crisisRes.status, .invalidDoNotTrade)
        XCTAssertEqual(crisisRes.primaryReasonCode, .crisisRegime)

        // Market closed
        let closedRes = TradeValidityEvaluator.evaluate(
            signal: sig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                isMarketOpen: false,
                marketClosedReason: "Holiday · Good Friday"
            )
        )
        XCTAssertEqual(closedRes.status, .invalidDoNotTrade)
        XCTAssertEqual(closedRes.primaryReasonCode, .marketClosed)
        XCTAssertTrue(closedRes.primaryReason.contains("Good Friday"))

        // Missing levels
        let noLevelsSig = makeSignal(barCloseEpochSeconds: barClose, includeDefaultLevels: false)
        let noLevelsRes = TradeValidityEvaluator.evaluate(
            signal: noLevelsSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: 100.0, liveQuoteEpochSeconds: now - 2)
        )
        XCTAssertEqual(noLevelsRes.status, .invalidDoNotTrade)
        XCTAssertEqual(noLevelsRes.primaryReasonCode, .missingLevelsOrNeutral)
    }

    // MARK: - Pre-News Blackout & Pre-Actual Post-News Whipsaw Guard

    func testPostNewsWhipsawFiresBeforeActualPublishesAndOnForexFactoryFallback() {
        let barClose: TimeInterval = 1_759_993_200 // 2025-10-09 07:00:00 UTC = 08:00:00 BST (.london)
        let now = barClose + 600
        let goldSignal = makeSignal(symbol: "XAU/USD", marketClass: .metals, barCloseEpochSeconds: barClose)

        // 1. High-impact US CPI released 90s ago, actual == nil (unpublished biquote print)
        let unpublishedCPI = EconomicEvent(
            semanticKey: "US|cpi|2026-12-03",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI YoY",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now - 90,
            actual: nil,
            forecast: 2.8,
            previous: 2.9,
            supportsActualRelease: true
        )

        // Verify MacroSurpriseEngine.postNewsWhipsaw closes the t=0..5m hole
        let whipsawStatus = MacroSurpriseEngine.postNewsWhipsaw(
            for: WatchlistDefaults.descriptor(for: "XAU/USD")!,
            events: [unpublishedCPI],
            nowEpochSeconds: now,
            whipsawMinutesAfter: 5
        )
        XCTAssertNotNil(whipsawStatus)
        XCTAssertEqual(whipsawStatus?.elapsedSeconds ?? -1, 90, accuracy: 0.001)

        // Verify NewsTradeAnalyzer.summarize activates whipsaw guard even before actual publishes
        let newsSummary = NewsTradeAnalyzer.summarize(event: unpublishedCPI, nowEpochSeconds: now)
        XCTAssertTrue(newsSummary.isWhipsawGuardActive)
        XCTAssertEqual(newsSummary.headlineBias, .twoWayWhipsaw)

        // Verify TradeValidityEvaluator invalidates the signal during post-news whipsaw
        let validity = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [unpublishedCPI]
            )
        )
        XCTAssertEqual(validity.status, .invalidDoNotTrade)
        XCTAssertEqual(validity.primaryReasonCode, .highImpactPostNewsWhipsaw)

        // 2. Forex Factory schedule-only fallback (supportsActualRelease == false, actual == nil)
        let ffNFP = EconomicEvent(
            semanticKey: "US|nfp|ff",
            source: .forexFactory,
            countryCode: "US",
            currency: "USD",
            name: "Non-Farm Employment Change",
            canonicalIndicator: .nfp,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now - 180,
            actual: nil,
            forecast: 180,
            previous: 175,
            supportsActualRelease: false
        )
        let ffValidity = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [ffNFP]
            )
        )
        XCTAssertEqual(ffValidity.status, .invalidDoNotTrade)
        XCTAssertEqual(ffValidity.primaryReasonCode, .highImpactPostNewsWhipsaw)

        // 3. Tentative / non-exact timeMode MUST NOT trigger whipsaw or blackout
        let tentativeEvent = EconomicEvent(
            semanticKey: "US|fomc|tentative",
            source: .forexFactory,
            countryCode: "US",
            currency: "USD",
            name: "FOMC Statement",
            importance: .high,
            timeMode: .tentative,
            scheduledEpochSeconds: now - 60,
            actual: nil,
            supportsActualRelease: false
        )
        let tentativeValidity = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [tentativeEvent]
            )
        )
        XCTAssertEqual(tentativeValidity.status, .validTakeNow)

        // 4. Unrelated currency (JPY event on BTC/USDT) MUST NOT trigger whipsaw
        let jpyEvent = EconomicEvent(
            semanticKey: "JP|boj|1",
            source: .biquote,
            countryCode: "JP",
            currency: "JPY",
            name: "BOJ Rate Decision",
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now - 60,
            actual: nil,
            supportsActualRelease: true
        )
        let btcSig = makeSignal(symbol: "BTC/USDT", marketClass: .crypto, barCloseEpochSeconds: barClose)
        let unrelatedValidity = TradeValidityEvaluator.evaluate(
            signal: btcSig,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [jpyEvent]
            )
        )
        XCTAssertEqual(unrelatedValidity.status, .validTakeNow)

        // 5. High-impact upcoming in 10m -> pre-news blackout Invalid; in 30m -> Caution
        let pre10 = EconomicEvent(
            semanticKey: "US|cpi|pre10",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI",
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now + 600,
            actual: nil
        )
        let pre10Res = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [pre10]
            )
        )
        XCTAssertEqual(pre10Res.status, .invalidDoNotTrade)
        XCTAssertEqual(pre10Res.primaryReasonCode, .highImpactPreNewsBlackout)

        let pre30 = EconomicEvent(
            semanticKey: "US|cpi|pre30",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI",
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: now + 1_800,
            actual: nil
        )
        let pre30Res = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [pre30]
            )
        )
        XCTAssertEqual(pre30Res.status, .cautionRisk)
        XCTAssertEqual(pre30Res.primaryReasonCode, .highImpactNewsApproaching)

        // 6. Medium-impact event in [-15m, +5m] -> Caution
        let medEvent = EconomicEvent(
            semanticKey: "US|pmi|med",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "ISM Services PMI",
            importance: .medium,
            timeMode: .exact,
            scheduledEpochSeconds: now - 120,
            actual: nil
        )
        let medRes = TradeValidityEvaluator.evaluate(
            signal: goldSignal,
            context: TradeValidityContext(
                nowEpochSeconds: now,
                liveQuotePrice: 100.0,
                liveQuoteEpochSeconds: now - 2,
                calendarEvents: [medEvent]
            )
        )
        XCTAssertEqual(medRes.status, .cautionRisk)
        XCTAssertEqual(medRes.primaryReasonCode, .mediumImpactNewsWindow)
    }

    // MARK: - Broker Offset Additive Invariance & Codable Round-Trip

    func testBrokerOffsetInvarianceAndCodableRoundTrip() throws {
        let barClose: TimeInterval = 1_760_000_000
        let now = barClose + 600
        let offset = 12.50

        let rawLevels = TradeLevels(
            entryLow: 2_650.00,
            entryHigh: 2_652.00,
            entryMid: 2_651.00,
            stopLoss: 2_641.00,
            tp1: 2_671.00,
            tp2: 2_686.00,
            riskPercent: 0.38,
            reward1Percent: 0.75,
            reward2Percent: 1.32,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5
        )
        let shiftedLevels = TradeLevels(
            entryLow: rawLevels.entryLow + offset,
            entryHigh: rawLevels.entryHigh + offset,
            entryMid: rawLevels.entryMid + offset,
            stopLoss: rawLevels.stopLoss + offset,
            tp1: rawLevels.tp1 + offset,
            tp2: rawLevels.tp2 + offset,
            riskPercent: rawLevels.riskPercent,
            reward1Percent: rawLevels.reward1Percent,
            reward2Percent: rawLevels.reward2Percent,
            riskRewardRatio: rawLevels.riskRewardRatio,
            tp2RiskRewardRatio: rawLevels.tp2RiskRewardRatio
        )

        let rawSig = makeSignal(symbol: "XAU/USD", marketClass: .metals, barCloseEpochSeconds: barClose, levels: rawLevels)
        let shiftedSig = makeSignal(symbol: "XAU/USD", marketClass: .metals, barCloseEpochSeconds: barClose, levels: shiftedLevels)

        let rawQuote = 2_655.00
        let rawEval = TradeValidityEvaluator.evaluate(
            signal: rawSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: rawQuote, liveQuoteEpochSeconds: now - 3)
        )
        let shiftedEval = TradeValidityEvaluator.evaluate(
            signal: shiftedSig,
            context: TradeValidityContext(nowEpochSeconds: now, liveQuotePrice: rawQuote + offset, liveQuoteEpochSeconds: now - 3)
        )

        XCTAssertEqual(rawEval.status, shiftedEval.status)
        XCTAssertEqual(rawEval.primaryReasonCode, shiftedEval.primaryReasonCode)
        XCTAssertEqual(rawEval.liveRiskReward ?? -1, shiftedEval.liveRiskReward ?? -2, accuracy: 1e-9)
        XCTAssertEqual(rawEval.entryToTP1Progress ?? -1, shiftedEval.entryToTP1Progress ?? -2, accuracy: 1e-9)
        XCTAssertEqual(rawEval.entryToSLDrawdown ?? -1, shiftedEval.entryToSLDrawdown ?? -2, accuracy: 1e-9)

        let encoded = try JSONEncoder().encode(rawEval)
        let decoded = try JSONDecoder().decode(TradeValidityAssessment.self, from: encoded)
        XCTAssertEqual(decoded, rawEval)
    }

    // MARK: - TrapLifecycleEngine Prefix Invariance Across Varying Bar Durations

    func testTrapLifecyclePrefixInvarianceAcrossVaryingBarDurations() {
        let baseEpoch: TimeInterval = 1_760_000_000
        var bars: [Candle] = []
        var cursor = baseEpoch

        for _ in 0..<25 {
            bars.append(makeBar(open: 992, high: 996, low: 988, close: 993, openTime: cursor, duration: 3_600))
            cursor += 3_600
        }
        // Bar 25 triggers an Osler bull trap at 1000.0 on a 1H (3600s) bar
        bars.append(makeBar(open: 995, high: 1008, low: 994, close: 996, openTime: cursor, duration: 3_600))
        cursor += 3_600

        let prefixTraps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars)
        )
        let prefixTrap25 = prefixTraps.first { $0.triggerBarIndex == 25 }
        XCTAssertNotNil(prefixTrap25)

        // Append later bars where the last bar has a different duration (4H = 14400s).
        // Strictly causal prefix invariance requires trap 25's expiresAtEpochSeconds to remain identical!
        bars.append(makeBar(open: 996, high: 998, low: 989, close: 991, openTime: cursor, duration: 3_600))
        cursor += 3_600
        bars.append(makeBar(open: 991, high: 995, low: 987, close: 990, openTime: cursor, duration: 14_400))

        let extendedTraps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars)
        )
        let extendedTrap25 = extendedTraps.first { $0.triggerBarIndex == 25 }
        XCTAssertNotNil(extendedTrap25)
        XCTAssertEqual(prefixTrap25?.expiresAtEpochSeconds, extendedTrap25?.expiresAtEpochSeconds)
        XCTAssertEqual(extendedTrap25?.state, .active)
    }

    // MARK: - Live-Tick Anti-Leakage Guard in Calibration & Platt Scaling

    func testLiveTickJournalResolutionsNeverLeakIntoCalibrationOrPlatt() {
        let base: TimeInterval = 1_760_000_000
        let sig = makeSignal(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            barCloseEpochSeconds: base + 3_600
        )
        let fillBar = makeBar(open: 100.4, high: 100.6, low: 99.95, close: 100.3, openTime: base + 3_600, duration: 3_600)
        let tp1Bar = makeBar(open: 100.3, high: 102.4, low: 100.1, close: 102.1, openTime: base + 7_200, duration: 3_600)

        guard let pending = SignalJournalEngine.createEntry(
            from: sig,
            section: .strongSignals,
            currentPrice: 100.6,
            now: base + 3_600
        ) else {
            return XCTFail("Expected pending journal trade")
        }

        // 1. Live-tick fill & TP1 hit MUST NOT leak into PassiveOutcomeEvaluator or ConfidenceCalibrator
        let tickFilled = SignalJournalEngine.evaluateLiveTick(entry: pending, livePrice: 100.0, now: base + 4_000)
        let tickTP1 = SignalJournalEngine.evaluateLiveTick(entry: tickFilled, livePrice: 102.5, now: base + 4_500)
        XCTAssertEqual(tickTP1.status, .winTrackingTP2)
        XCTAssertTrue(tickTP1.isLiveTickDrivenResolution)

        let openPassive = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [fillBar])
        XCTAssertEqual(openPassive.status, .open)

        let leakedCheck = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: [openPassive],
            journalEntries: [tickTP1]
        )
        XCTAssertEqual(leakedCheck.count, 1)
        XCTAssertEqual(leakedCheck.first?.status, .open, "Live-tick journal hits must NEVER leak into calibration win rate")

        let plattFromLiveTick = ConfidenceCalibrator.fit(journalEntries: [tickTP1])
        XCTAssertEqual(plattFromLiveTick.sampleCount, 0, "Live-tick journal hits must NEVER enter Platt calibration")

        // 2. Closed-candle reconciliation remains 100% eligible for calibration parity
        let closedTP1 = SignalJournalEngine.reconcile(
            entry: pending,
            againstClosedCandles: [fillBar, tp1Bar],
            livePrice: nil,
            now: base + 10_800
        )
        XCTAssertEqual(closedTP1.status, .winTrackingTP2)
        XCTAssertFalse(closedTP1.isLiveTickDrivenResolution)

        let closedReconciled = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: [openPassive],
            journalEntries: [closedTP1]
        )
        XCTAssertEqual(closedReconciled.first?.status, .hitTP1)
    }

    func testWave1StaleTickGuardImmediateFillCatchUpStickyLiveTickRederivationAndLegacyTP2Decode() throws {
        let base: TimeInterval = 1_760_000_000
        let sig = makeSignal(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            barCloseEpochSeconds: base + 3_600
        )

        // 1. Stale pre-signal live tick (<= max(signalBarClose, createdAt)) MUST be rejected
        guard let immediateTrade = SignalJournalEngine.createEntry(
            from: sig,
            section: .strongSignals,
            currentPrice: 100.0,
            now: base + 3_660
        ) else {
            return XCTFail("Expected immediate in-zone live trade")
        }
        XCTAssertEqual(immediateTrade.status, .live)
        XCTAssertEqual(immediateTrade.forensics?.fillTriggerType, "immediate_zone_fill")
        XCTAssertEqual(immediateTrade.forensics?.tp2UserEnabled, true)

        let staleTickAtCreate = SignalJournalEngine.evaluateLiveTick(
            entry: immediateTrade,
            livePrice: 105.0,
            now: base + 3_660 // == createdAt -> stale!
        )
        XCTAssertEqual(staleTickAtCreate.status, .live, "Tick at/before max(signalBarClose, createdAt) must be rejected")
        XCTAssertFalse(staleTickAtCreate.isWinLocked)

        let staleTickBeforeSignalClose = SignalJournalEngine.evaluateLiveTick(
            entry: immediateTrade,
            livePrice: 95.0,
            now: base + 3_500 // before signalBarClose -> stale!
        )
        XCTAssertEqual(staleTickBeforeSignalClose.status, .live, "Pre-signal stale tick must not trigger SL")

        // Stale livePriceTimestamp passed via reconcile() must also be rejected
        let reconcileStaleTick = SignalJournalEngine.reconcile(
            entry: immediateTrade,
            againstClosedCandles: [],
            livePrice: 105.0,
            livePriceTimestamp: base + 3_600,
            now: base + 4_000
        )
        XCTAssertEqual(reconcileStaleTick.status, .live, "reconcile must pass real livePriceTimestamp to evaluateLiveTick")

        // 2. App-closed catch-up for immediate_zone_fill counts TP1 on first post-signal bar if SL wasn't hit
        let firstPostBarTP1 = makeBar(open: 100.1, high: 102.5, low: 99.6, close: 102.2, openTime: base + 3_600, duration: 3_600)
        let caughtUpTP1 = SignalJournalEngine.reconcile(
            entry: immediateTrade,
            againstClosedCandles: [firstPostBarTP1],
            livePrice: nil,
            now: base + 7_300
        )
        XCTAssertTrue(caughtUpTP1.isWinLocked, "Immediate zone fill must catch up TP1 on first post-signal closed bar when SL not hit")
        XCTAssertEqual(caughtUpTP1.status, .winTrackingTP2)

        // Same-bar SL + TP1 on first post-signal bar still resolves pessimistically as .loss
        let firstPostBarBoth = makeBar(open: 100.1, high: 102.5, low: 98.5, close: 102.0, openTime: base + 3_600, duration: 3_600)
        let caughtUpSL = SignalJournalEngine.reconcile(
            entry: immediateTrade,
            againstClosedCandles: [firstPostBarBoth],
            livePrice: nil,
            now: base + 7_300
        )
        XCTAssertEqual(caughtUpSL.status, .loss)

        // 3. Sticky hadLiveTickResolution survives closed_bar_be + Closed-candle re-derivation from stored candles
        let liveTP1 = SignalJournalEngine.evaluateLiveTick(entry: immediateTrade, livePrice: 102.5, now: base + 4_000)
        XCTAssertEqual(liveTP1.status, .winTrackingTP2)
        XCTAssertTrue(liveTP1.isLiveTickDrivenResolution)
        XCTAssertTrue(liveTP1.forensics?.hadLiveTickResolution == true)

        let closedBEBar = makeBar(open: 102.0, high: 102.2, low: 99.8, close: 100.0, openTime: base + 7_200, duration: 3_600)
        let closedAfterLive = SignalJournalEngine.reconcile(
            entry: liveTP1,
            againstClosedCandles: [closedBEBar],
            livePrice: nil,
            now: base + 10_900
        )
        XCTAssertEqual(closedAfterLive.status, .winTP1)
        XCTAssertEqual(closedAfterLive.forensics?.exitTriggerType, "closed_bar_be")
        XCTAssertTrue(closedAfterLive.isLiveTickDrivenResolution, "hadLiveTickResolution must stay sticky after closed_bar_be")

        // Without stored candles: closed-candle excludes live-tick trade (counted in exclusions), while inclLiveTicks includes it
        let closedNoBars = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: [],
            journalEntries: [closedAfterLive],
            includeLiveTicks: false,
            closedCandlesBySymbolTimeframe: [:]
        )
        XCTAssertTrue(closedNoBars.isEmpty)
        XCTAssertEqual(
            PassiveOutcomeEvaluator.countUnrederivedLiveTickExclusions(
                records: [],
                journalEntries: [closedAfterLive],
                closedCandlesBySymbolTimeframe: [:],
                filter: .headlineFixed
            ),
            1
        )
        let inclLive = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: [],
            journalEntries: [closedAfterLive],
            includeLiveTicks: true,
            closedCandlesBySymbolTimeframe: [:]
        )
        XCTAssertEqual(inclLive.count, 1)
        XCTAssertEqual(inclLive.first?.status, .hitTP1)

        // With stored closed candles: closed-candle calibration RE-DERIVES outcome instead of dropping it
        let rederivedClosed = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: [],
            journalEntries: [closedAfterLive],
            includeLiveTicks: false,
            closedCandlesBySymbolTimeframe: ["BTC/USDT|1h": [firstPostBarTP1, closedBEBar]]
        )
        XCTAssertEqual(rederivedClosed.count, 1, "Live-tick trade must be re-derived on closed candles when stored bars exist")
        XCTAssertEqual(rederivedClosed.first?.status, .hitTP1)
        XCTAssertEqual(
            PassiveOutcomeEvaluator.countUnrederivedLiveTickExclusions(
                records: [],
                journalEntries: [closedAfterLive],
                closedCandlesBySymbolTimeframe: ["BTC/USDT|1h": [firstPostBarTP1, closedBEBar]],
                filter: .headlineFixed
            ),
            0
        )

        // 4. Forward-only: already-closed legacy trade retains its stored realizedR untouched
        let legacyClosedJSON = """
        {
          "id": "legacy-closed-1",
          "symbol": "BTC/USDT",
          "assetClass": "crypto",
          "timeframe": "1h",
          "direction": "long",
          "section": "strong_signals",
          "status": "win_tp2",
          "score": 82.0,
          "signalBarTimestamp": 1760000000,
          "entryZoneLow": 99.8,
          "entryZoneHigh": 100.2,
          "entryPrice": 100.0,
          "fillPrice": 100.0,
          "stopLoss": 98.0,
          "target1": 104.0,
          "target2": 107.0,
          "isTP2Enabled": true,
          "currentPrice": 107.2,
          "realizedR": 2.675,
          "isWinLocked": true,
          "createdAt": 1760003600,
          "filledAt": 1760003600,
          "closedAt": 1760010800
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(TrackedJournalTrade.self, from: legacyClosedJSON)
        XCTAssertFalse(decodedLegacy.isTP2Enabled, "Legacy decoded row with isTP2Enabled=true and no forensics.tp2UserEnabled must NOT be treated as user-enabled TP2")
        XCTAssertFalse(decodedLegacy.hasDistinctTP2)
        XCTAssertEqual(decodedLegacy.realizedR ?? 0, 2.675, accuracy: 1e-6, "Old closed trade must retain its stored realizedR forward-only")
        let afterReconcile = SignalJournalEngine.reconcile(
            entry: decodedLegacy,
            againstClosedCandles: [firstPostBarTP1],
            livePrice: 95.0,
            now: base + 20_000
        )
        XCTAssertEqual(afterReconcile.realizedR ?? 0, 2.675, accuracy: 1e-6)
    }
}
