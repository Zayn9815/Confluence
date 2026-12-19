import Foundation
import XCTest
@testable import SignalEngine

final class ForensicAuditRegressionTests: XCTestCase {

    func testA1_01_LiveTickLocksTP1ImmediatelyWhileClosedBarReconcileEnforcesFillBarSLOnly() {
        let barOpen: TimeInterval = 1_760_000_000
        let created: TimeInterval = barOpen + 3_600
        let levels = TradeLevels(
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 107.0,
            riskPercent: 2.0,
            reward1Percent: 4.0,
            reward2Percent: 7.0,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true
        )
        let bar = Candle(
            openTimeEpochSeconds: barOpen,
            closeTimeEpochSeconds: created,
            open: 99.5,
            high: 100.5,
            low: 99.2,
            close: 100.0,
            volume: 100,
            isClosed: true
        )
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Test",
            whatHappened: "Test setup",
            beginnerPsychology: "Beginner",
            proPsychology: "Pro",
            behavioralBadges: [],
            evidence: []
        )
        let sig = TradeSignal(
            id: "audit-a1-01",
            fingerprint: "fp-audit-a1-01",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 78.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: created,
            barCloseEpochSeconds: created,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            recentCandles: [bar],
            dataProvider: "Binance",
            matchedStrategyIDs: [.ictBos, .ictFvg],
            activeStrategyProfileKey: "ict_bos+ict_fvg",
            orderFlowStatus: "aligned",
            orderFlowSummary: nil
        )

        // 1. P0-01 Fill-Bar SL-Only containment: an unclosed live tick hitting TP1 inside the fill candle bucket
        //    (`created + 300 < created + 3600`) MUST NOT lock TP1; once the fill candle closes (`>= created + 3600`),
        //    a post-fill live tick hitting TP1 locks `.winTrackingTP2` with sticky `touchedByLiveTick == true`,
        //    and a subsequent drop below SL locks `.winTP1` (never `.loss`).
        guard var liveTrade = SignalJournalEngine.createEntry(
            from: sig,
            section: .strongSignals,
            currentPrice: 100.0,
            now: created + 60
        ) else {
            return XCTFail("Expected immediate live entry")
        }
        XCTAssertEqual(liveTrade.status, .live)

        liveTrade = SignalJournalEngine.evaluateLiveTick(entry: liveTrade, livePrice: 105.0, now: created + 300)
        XCTAssertEqual(liveTrade.status, .live, "Fill-bar live tick must NOT award TP1 before fill bar closes")
        XCTAssertFalse(liveTrade.isWinLocked)

        liveTrade = SignalJournalEngine.evaluateLiveTick(entry: liveTrade, livePrice: 105.0, now: created + 3_600)
        XCTAssertEqual(liveTrade.status, .winTrackingTP2)
        XCTAssertTrue(liveTrade.isWinLocked)
        XCTAssertTrue(liveTrade.isLiveTickDrivenResolution)
        XCTAssertEqual(liveTrade.forensics?.touchedByLiveTick, true)

        liveTrade = SignalJournalEngine.evaluateLiveTick(entry: liveTrade, livePrice: 97.5, now: created + 3_900)
        XCTAssertEqual(liveTrade.status, .winTP1)
        XCTAssertTrue(liveTrade.isWinLocked)
        XCTAssertTrue(liveTrade.isLiveTickDrivenResolution)

        // 2. Closed-bar reconcile MUST still enforce the fill-bar SL-only rule (never award TP1 on fill candle)
        guard let pending = SignalJournalEngine.createEntry(
            from: sig,
            section: .strongSignals,
            currentPrice: 101.0,
            now: created + 60
        ) else {
            return XCTFail("Expected pending entry")
        }
        let fillAndTP1Bar = Candle(
            openTimeEpochSeconds: created,
            closeTimeEpochSeconds: created + 3_600,
            open: 101.0,
            high: 105.0,
            low: 99.9,
            close: 104.5,
            volume: 200,
            isClosed: true
        )
        let reconciled = SignalJournalEngine.reconcile(
            entry: pending,
            againstClosedCandles: [fillAndTP1Bar],
            livePrice: nil,
            now: created + 3_600
        )
        XCTAssertEqual(reconciled.status, .live)
        XCTAssertFalse(reconciled.isWinLocked)
    }

    func testP0_3_SynthesizeTrapLevelsPreservesMinimumRiskReward() {
        let base: TimeInterval = 1_760_000_000
        let candles = (0..<20).map { i in
            let o = 1.1000 + Double(i) * 0.00002
            return Candle(
                openTimeEpochSeconds: base + Double(i) * 900,
                closeTimeEpochSeconds: base + Double(i + 1) * 900,
                open: o,
                high: o + 0.00010,
                low: o - 0.00010,
                close: o + 0.00001,
                volume: nil,
                isClosed: true
            )
        }
        let trap = BehavioralTrap(
            id: "trap_p0_3_eurusd",
            symbol: "EUR/USD",
            direction: .bearTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 1.1000,
            extremePrice: 1.0998,
            triggerBarIndex: 19,
            triggerEpochSeconds: base + 20 * 900,
            state: .trigger,
            expiresAtEpochSeconds: base + 20 * 900 + 3_600,
            pierceATRMultiple: 0.5,
            detail: "Quiet session FX sweep"
        )
        let levels = TradeLevelCalculator.synthesizeTrapLevels(
            trap: trap,
            candles: candles,
            atr: 0.00005,
            marketClass: .forex,
            timeframe: .m15
        )
        XCTAssertNotNil(levels)
        XCTAssertGreaterThanOrEqual(levels?.riskRewardRatio ?? 0, 1.49)
        XCTAssertGreaterThan(levels?.tp2RiskRewardRatio ?? 0, levels?.riskRewardRatio ?? 0)
    }

    func testA1_03_ResampleFiltersInvalidPricesAndNonFiniteVolumes() {
        let base: TimeInterval = 1_760_000_000
        let aligned = floor(base / 3_600) * 3_600
        let badBar = Candle(
            openTimeEpochSeconds: aligned,
            closeTimeEpochSeconds: aligned + 900,
            open: 100,
            high: 101,
            low: -5,
            close: 100,
            volume: .nan,
            isClosed: true
        )
        let orphanGoodBar = Candle(
            openTimeEpochSeconds: aligned + 900,
            closeTimeEpochSeconds: aligned + 1_800,
            open: 100,
            high: 102,
            low: 99,
            close: 101,
            volume: 250,
            isClosed: true
        )
        // Complete valid 2nd 30m bucket (:30..:00) with finite positive volumes sums cleanly to 400
        let completeBar1 = Candle(
            openTimeEpochSeconds: aligned + 1_800,
            closeTimeEpochSeconds: aligned + 2_700,
            open: 101,
            high: 103,
            low: 100,
            close: 102,
            volume: 250,
            isClosed: true
        )
        let completeBar2 = Candle(
            openTimeEpochSeconds: aligned + 2_700,
            closeTimeEpochSeconds: aligned + 3_600,
            open: 102,
            high: 104,
            low: 101,
            close: 103,
            volume: 150,
            isClosed: true
        )
        // Incomplete bucket (after badBar is filtered out) MUST be dropped; complete 2-bar bucket emits cleanly.
        let resampled = CandleHygieneEngine.resample15MTo30M(
            m15Candles: [badBar, orphanGoodBar, completeBar1, completeBar2],
            serverNowEpochSeconds: aligned + 3_600
        )
        XCTAssertEqual(resampled.count, 1)
        XCTAssertEqual(resampled[0].openTimeEpochSeconds, aligned + 1_800)
        XCTAssertEqual(resampled[0].low, 100)
        XCTAssertEqual(resampled[0].high, 104)
        XCTAssertEqual(resampled[0].volume, 400)
    }

    func testA1_11_EngineConfigDecodesMissingFieldsAndUnknownStrategyIDs() throws {
        let validRaw = StrategyID.allCases.first?.rawValue ?? "ict_smc"
        let json = """
        {
          "minimumConfidencePercent": 77.5,
          "enabledStrategies": ["\(validRaw)", "legacy_removed_strategy"]
        }
        """
        let decoded = try JSONDecoder().decode(EngineConfig.self, from: Data(json.utf8))
        XCTAssertEqual(decoded.minimumConfidencePercent, 77.5)
        if let expected = StrategyID(rawValue: validRaw) {
            XCTAssertEqual(decoded.enabledStrategies, [expected])
        }
        XCTAssertEqual(decoded.entryTimeframe, .h1)
    }

    func testA1_12_ScanSchedulePolicyClampsNonFiniteActiveHours() {
        let estNaN = ScanSchedulePolicy.estimateDailyUsage(
            symbolCount: 5,
            configuredMinutes: 15,
            isLowPowerMode: false,
            activeHoursPerDay: .nan
        )
        XCTAssertEqual(estNaN.scansPerDay, 1)

        let estOver = ScanSchedulePolicy.estimateDailyUsage(
            symbolCount: 5,
            configuredMinutes: 60,
            isLowPowerMode: false,
            activeHoursPerDay: 999.0
        )
        XCTAssertEqual(estOver.scansPerDay, 24)
    }

    func testA1_13_ComputeRVOLRejectsNonFiniteVolumes() {
        let base: TimeInterval = 1_760_000_000
        var bars = (0..<10).map { i in
            Candle(
                openTimeEpochSeconds: base + Double(i) * 3_600,
                closeTimeEpochSeconds: base + Double(i + 1) * 3_600,
                open: 100,
                high: 101,
                low: 99,
                close: 100,
                volume: 100,
                isClosed: true
            )
        }
        bars.append(Candle(
            openTimeEpochSeconds: base + 10 * 3_600,
            closeTimeEpochSeconds: base + 11 * 3_600,
            open: 100,
            high: 101,
            low: 99,
            close: 100,
            volume: .infinity,
            isClosed: true
        ))
        XCTAssertNil(TrendMomentumDetector.computeRVOL(candles: bars, lastIdx: 10))
    }

    func testA1_15_DelayedTickDoesNotMutateGapConfirmationState() {
        let base: TimeInterval = 1_760_000_400
        let aligned = floor(base / 3_600) * 3_600
        let seed = Candle(
            openTimeEpochSeconds: aligned - 3_600,
            closeTimeEpochSeconds: aligned,
            open: 100,
            high: 101,
            low: 99,
            close: 100,
            volume: 10,
            isClosed: true
        )
        var agg = LiveCandleAggregator(timeframe: .h1, seed: seed, marketClass: .crypto)
        // Send 3 delayed ticks in an already-closed bucket with a huge price jump
        for offset in [10.0, 20.0, 30.0] {
            let res = agg.ingest(LiveTick(price: 150.0, epochSeconds: aligned - 1_800 + offset, volume: 1))
            if case .rejected = res {
                // expected
            } else {
                XCTFail("Delayed tick in closed bucket must be rejected")
            }
        }
        // A single bad tick in the active bucket must STILL be rejected (gap counter must not have reached 3)
        let badLive = agg.ingest(LiveTick(price: 150.0, epochSeconds: aligned + 60, volume: 1))
        if case .rejected = badLive {
            // expected
        } else {
            XCTFail("Single bad spike after delayed closed-bucket ticks must still be rejected")
        }
    }

    func testLocaleDecimalParserCommaAndDotLocales() {
        let de = Locale(identifier: "de_DE")
        let us = Locale(identifier: "en_US")

        // Single comma in comma-decimal locale -> decimal separator (never 1,000x stripped)
        XCTAssertEqual(LocaleDecimalParser.parse("154,325", locale: de) ?? -1, 154.325, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1,385", locale: de) ?? -1, 1.385, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("-1,250", locale: de) ?? 0, -1.25, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("10,000", locale: de) ?? -1, 10.0, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1,000,000", locale: de) ?? -1, 1_000_000.0, accuracy: 1e-6)

        // Dot-decimal locale -> comma treated as thousands grouping
        XCTAssertEqual(LocaleDecimalParser.parse("154,325", locale: us) ?? -1, 154_325.0, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1,385", locale: us) ?? -1, 1_385.0, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("-1,250", locale: us) ?? 0, -1_250.0, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("10,000", locale: us) ?? -1, 10_000.0, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1,000,000", locale: us) ?? -1, 1_000_000.0, accuracy: 1e-6)

        // Mixed dot & comma parsed unambiguously by last separator in both locales
        XCTAssertEqual(LocaleDecimalParser.parse("1,234.56", locale: de) ?? -1, 1_234.56, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1,234.56", locale: us) ?? -1, 1_234.56, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1.234,56", locale: de) ?? -1, 1_234.56, accuracy: 1e-6)
        XCTAssertEqual(LocaleDecimalParser.parse("1.234,56", locale: us) ?? -1, 1_234.56, accuracy: 1e-6)
    }
}
