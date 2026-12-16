import Foundation
import XCTest
@testable import SignalEngine

/// Comprehensive Sprint 1 Track 1A regression suite covering P0-01 through P0-06 and P0-14 through P0-16.
final class Sprint1P0RegressionTests: XCTestCase {

    // MARK: - Shared Deterministic Fixtures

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
        id: String,
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        trapDirection: TrapDirection? = nil,
        barOpen: TimeInterval = 1_760_000_000,
        entryLow: Double = 99.8,
        entryHigh: Double = 100.2,
        entryMid: Double = 100.0,
        stopLoss: Double = 98.0,
        tp1: Double = 104.0,
        tp2: Double = 107.0,
        isTP2Enabled: Bool = true,
        orderFlowStatus: String = "aligned",
        traps: [BehavioralTrap] = []
    ) -> TradeSignal {
        let risk = abs(entryMid - stopLoss)
        let r1 = abs(tp1 - entryMid)
        let r2 = abs(tp2 - entryMid)
        let levels = TradeLevels(
            entryLow: entryLow,
            entryHigh: entryHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: (risk / entryMid) * 100.0,
            reward1Percent: (r1 / entryMid) * 100.0,
            reward2Percent: (r2 / entryMid) * 100.0,
            riskRewardRatio: r1 / max(risk, 1e-9),
            tp2RiskRewardRatio: r2 / max(risk, 1e-9),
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
        let bar = makeBar(openTime: barOpen, step: timeframe.seconds, open: entryMid, high: entryHigh, low: entryLow, close: entryMid)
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
            trapDirection: trapDirection,
            tier: category == .strongSignal ? .highConviction : (category == .trapAlert ? .trapWarning : .weakFiltered),
            confidencePercent: 78.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: barOpen + timeframe.seconds,
            barCloseEpochSeconds: barOpen + timeframe.seconds,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: traps),
            recentCandles: [bar],
            dataProvider: "Fixture",
            matchedStrategyIDs: [.ictBos, .ictFvg],
            activeStrategyProfileKey: "ict_bos+ict_fvg",
            orderFlowStatus: orderFlowStatus
        )
    }

    // MARK: - P0-01: Sticky Live-Tick Quarantine, Fill-Bar SL-Only & Order Flow Edge Delta

    func testP0_01_StickyLiveTickQuarantineAcrossClosedBarReconcileAndOrderFlowDelta() throws {
        let base: TimeInterval = 1_760_000_400 // aligned 1H UTC boundary
        let sig = makeSignal(id: "p0-01-live", timeframe: .h1, barOpen: base, orderFlowStatus: "aligned")
        let created = base + 3_600

        // 1. Live-tick fill inside Bar 1 [base+3600, base+7200) must enforce Fill-Bar SL-Only containment
        guard let pending = SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.8, now: created) else {
            return XCTFail("Expected pending trade")
        }
        let filledByTick = SignalJournalEngine.evaluateLiveTick(entry: pending, livePrice: 100.1, now: base + 4_000)
        XCTAssertEqual(filledByTick.status, .live)
        XCTAssertEqual(filledByTick.forensics?.fillTriggerType, "live_tick_zone_fill")
        XCTAssertEqual(filledByTick.forensics?.touchedByLiveTick, true)
        XCTAssertTrue(filledByTick.isLiveTickDrivenResolution)

        // Intrabar tick touching TP1 BEFORE fillBarCloseEpoch (base + 7200) must NOT lock TP1
        let intrabarTP1 = SignalJournalEngine.evaluateLiveTick(entry: filledByTick, livePrice: 105.0, now: base + 5_000)
        XCTAssertEqual(intrabarTP1.status, .live, "Unclosed fill-bar live tick must NOT lock TP1")
        XCTAssertFalse(intrabarTP1.isWinLocked)

        // Post-fill-bar tick (>= base + 7200) touching TP1 locks .winTrackingTP2
        let postBarTP1 = SignalJournalEngine.evaluateLiveTick(entry: intrabarTP1, livePrice: 105.0, now: base + 7_200)
        XCTAssertEqual(postBarTP1.status, .winTrackingTP2)
        XCTAssertTrue(postBarTP1.isWinLocked)
        XCTAssertEqual(postBarTP1.forensics?.touchedByLiveTick, true)

        // 2. Sticky touchedByLiveTick survives closed-bar reconcile overwriting exitTriggerType -> "closed_bar_be"
        let closedFillBar = makeBar(openTime: base + 3_600, step: 3_600, open: 100.5, high: 100.8, low: 99.9, close: 100.4)
        let closedBarFilled = SignalJournalEngine.reconcile(
            entry: pending,
            againstClosedCandles: [closedFillBar],
            livePrice: nil,
            now: base + 7_200
        )
        XCTAssertEqual(closedBarFilled.status, .live)
        XCTAssertFalse(closedBarFilled.isLiveTickDrivenResolution)
        XCTAssertNil(closedBarFilled.forensics?.touchedByLiveTick)

        // Live tick locks TP1 during Bar 2 [base+7200, base+10800)
        let liveTP1 = SignalJournalEngine.evaluateLiveTick(entry: closedBarFilled, livePrice: 104.5, now: base + 7_800)
        XCTAssertEqual(liveTP1.status, .winTrackingTP2)
        XCTAssertEqual(liveTP1.forensics?.exitTriggerType, "live_tick_tp1_tracking")
        XCTAssertEqual(liveTP1.forensics?.touchedByLiveTick, true)

        // Closed Bar 3 pulls back to breakeven -> exitTriggerType overwritten to "closed_bar_be"
        let bar2 = makeBar(openTime: base + 7_200, step: 3_600, open: 100.4, high: 104.8, low: 100.3, close: 104.2)
        let bar3BE = makeBar(openTime: base + 10_800, step: 3_600, open: 104.2, high: 104.3, low: 99.5, close: 100.0)
        let closedOverLive = SignalJournalEngine.reconcile(
            entry: liveTP1,
            againstClosedCandles: [bar2, bar3BE],
            livePrice: nil,
            now: base + 14_400
        )
        XCTAssertEqual(closedOverLive.status, .winTP1)
        XCTAssertEqual(closedOverLive.forensics?.exitTriggerType, "closed_bar_be")
        XCTAssertEqual(closedOverLive.forensics?.touchedByLiveTick, true, "touchedByLiveTick MUST stay immutable after closed-bar reconcile")
        XCTAssertTrue(closedOverLive.isLiveTickDrivenResolution, "Sticky touchedByLiveTick must keep trade quarantined even after exitTriggerType becomes closed_bar_be")

        // Verify quarantine blocks leakage into PassiveOutcomeEvaluator & ConfidenceCalibrator
        let openPassive = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [closedFillBar])
        let reconciled = PassiveOutcomeEvaluator.reconcileWithJournal(records: [openPassive], journalEntries: [closedOverLive])
        XCTAssertEqual(reconciled.first?.status, .open, "Sticky live-tick-touched trade must NEVER upgrade PassiveOutcomeEvaluator")
        let platt = ConfidenceCalibrator.fit(journalEntries: Array(repeating: closedOverLive, count: 120))
        XCTAssertEqual(platt.sampleCount, 0)

        // 3. cryptoOrderFlowEdgeDelta(entries:) defaults to strongSignals + closed-candle only (includeLiveTicks: false)
        let closedWinBar2 = makeBar(openTime: base + 7_200, step: 3_600, open: 100.4, high: 108.0, low: 100.3, close: 107.5)
        let sigClosed = makeSignal(id: "p0-01-closed", timeframe: .h1, barOpen: base, orderFlowStatus: "aligned")
        let pendingClosed = try XCTUnwrap(SignalJournalEngine.createEntry(from: sigClosed, section: .strongSignals, currentPrice: 100.8, now: created))
        let pureClosedStrong = SignalJournalEngine.reconcile(
            entry: pendingClosed,
            againstClosedCandles: [closedFillBar, closedWinBar2],
            livePrice: nil,
            now: base + 10_800
        )
        XCTAssertEqual(pureClosedStrong.status, .winTP2)
        XCTAssertFalse(pureClosedStrong.isLiveTickDrivenResolution)

        let weakSig = makeSignal(id: "p0-01-weak", timeframe: .h1, category: .weakSignal, barOpen: base, orderFlowStatus: "aligned")
        let pendingWeak = try XCTUnwrap(SignalJournalEngine.createEntry(from: weakSig, section: .weakAndFiltered, currentPrice: 100.8, now: created))
        let pureClosedWeak = SignalJournalEngine.reconcile(
            entry: pendingWeak,
            againstClosedCandles: [closedFillBar, closedWinBar2],
            livePrice: nil,
            now: base + 10_800
        )

        let deltaDefault = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [closedOverLive, pureClosedStrong, pureClosedWeak])
        XCTAssertEqual(deltaDefault.aligned.totalResolved, 1, "Default cryptoOrderFlowEdgeDelta must keep only closed-bar strongSignals")
        let deltaWithLive = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [closedOverLive, pureClosedStrong, pureClosedWeak], includeLiveTicks: true)
        XCTAssertEqual(deltaWithLive.aligned.totalResolved, 2, "includeLiveTicks: true includes live-tick strongSignals while still excluding weakAndFiltered")

        // 4. Codable backward-compatibility of additive JournalForensicsPayload fields
        let legacyForensicsJSON = Data("{\"schemaVersion\":1,\"barsHeld\":3,\"exitTriggerType\":\"closed_bar_tp2\"}".utf8)
        let decodedLegacy = try JSONDecoder().decode(JournalForensicsPayload.self, from: legacyForensicsJSON)
        XCTAssertNil(decodedLegacy.touchedByLiveTick)
        XCTAssertNil(decodedLegacy.runnerBarsElapsed)
        XCTAssertNil(decodedLegacy.pendingBarsElapsed)
        let roundTripped = try JSONDecoder().decode(
            JournalForensicsPayload.self,
            from: JSONEncoder().encode(JournalForensicsPayload(touchedByLiveTick: true, runnerBarsElapsed: 7, pendingBarsElapsed: 4))
        )
        XCTAssertEqual(roundTripped.touchedByLiveTick, true)
        XCTAssertEqual(roundTripped.runnerBarsElapsed, 7)
        XCTAssertEqual(roundTripped.pendingBarsElapsed, 4)
    }

    // MARK: - P0-02: Active-Set Projected Newton Platt Calibration Solver

    func testP0_02_PlattActiveSetNewtonEliminatesNoisyInvertedAndFlatBias() throws {
        func makeRecord(idx: Int, rawScore: Double, isWin: Bool) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: "platt-\(idx)",
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: .strongSignal,
                direction: .long,
                predictedProbability: rawScore / 100.0,
                status: isWin ? .hitTP1 : .hitSL,
                netReturnPercent: isWin ? 2.0 : -1.0,
                rMultiple: isWin ? 2.0 : -1.0,
                strategyIds: ["ict_bos"],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: 1_760_000_000 + Double(idx) * 3_600,
                lifecycleStatus: .resolved,
                filledAtEpochSeconds: 1_760_000_000 + Double(idx) * 3_600 - 1_800,
                fillWindowBars: 12,
                isLegacyImmediateFill: false
            )
        }

        func meanCalibratedProb(_ cal: ConfidenceCalibrator, for records: [SignalOutcomeRecord]) -> Double {
            let sum = records.reduce(0.0) { acc, rec in
                acc + (cal.calibratedProbability(forRawScore: rec.predictedProbability * 100.0) ?? 0.0)
            }
            return sum / Double(records.count)
        }

        // 1. Noisy dataset (N=120, empirical WR = 55/120 = 45.833%; old solver had +3.67% bias)
        var noisy: [SignalOutcomeRecord] = []
        for i in 0..<120 {
            let score = 55.0 + Double((i * 17) % 36)
            noisy.append(makeRecord(idx: i, rawScore: score, isWin: i < 55))
        }
        let noisyCal = ConfidenceCalibrator.fit(records: noisy, filter: .headlineFixed)
        XCTAssertTrue(noisyCal.isActive)
        XCTAssertGreaterThanOrEqual(noisyCal.slopeA, 0.05 - 1e-12)
        XCTAssertEqual(meanCalibratedProb(noisyCal, for: noisy), 55.0 / 120.0, accuracy: 0.005)

        // 2. Inverted dataset (N=120: 88->40% WR, 60->70% WR, overall 55.0%; old solver aborted at 76.32%)
        var inverted: [SignalOutcomeRecord] = []
        for i in 0..<60 {
            inverted.append(makeRecord(idx: i, rawScore: 88.0, isWin: i < 24))
        }
        for i in 0..<60 {
            inverted.append(makeRecord(idx: 60 + i, rawScore: 60.0, isWin: i < 42))
        }
        let invertedCal = ConfidenceCalibrator.fit(records: inverted, filter: .headlineFixed)
        XCTAssertTrue(invertedCal.isActive)
        XCTAssertEqual(invertedCal.slopeA, 0.05, accuracy: 1e-6)
        XCTAssertEqual(meanCalibratedProb(invertedCal, for: inverted), 0.55, accuracy: 0.005)
        XCTAssertGreaterThanOrEqual(
            invertedCal.calibratedProbability(forRawScore: 88.0) ?? 0,
            invertedCal.calibratedProbability(forRawScore: 60.0) ?? 1,
            "Monotonicity floor a >= 0.05 must hold"
        )

        // 3. Extreme inversion (N=120: 90->0% WR, 60->100% WR, overall 50.0%; old solver aborted at 78.91%)
        var extremeInv: [SignalOutcomeRecord] = []
        for i in 0..<60 {
            extremeInv.append(makeRecord(idx: i, rawScore: 90.0, isWin: false))
            extremeInv.append(makeRecord(idx: 60 + i, rawScore: 60.0, isWin: true))
        }
        let extremeCal = ConfidenceCalibrator.fit(records: extremeInv, filter: .headlineFixed)
        XCTAssertTrue(extremeCal.isActive)
        XCTAssertEqual(extremeCal.slopeA, 0.05, accuracy: 1e-6)
        XCTAssertEqual(meanCalibratedProb(extremeCal, for: extremeInv), 0.50, accuracy: 0.005)

        // 4. Flat dataset (N=120: 50% WR across scores 60/75/90)
        var flat: [SignalOutcomeRecord] = []
        for i in 0..<120 {
            let scores = [60.0, 75.0, 90.0]
            flat.append(makeRecord(idx: i, rawScore: scores[i % 3], isWin: (i / 3) % 2 == 0))
        }
        let flatCal = ConfidenceCalibrator.fit(records: flat, filter: .headlineFixed)
        XCTAssertTrue(flatCal.isActive)
        XCTAssertEqual(meanCalibratedProb(flatCal, for: flat), 0.50, accuracy: 0.005)

        // 5. Preserves uncentered Codable wire format (slopeA, interceptB)
        let encoded = try JSONEncoder().encode(invertedCal)
        let decoded = try JSONDecoder().decode(ConfidenceCalibrator.self, from: encoded)
        XCTAssertEqual(decoded, invertedCal)
        XCTAssertEqual(
            decoded.calibratedProbability(forRawScore: 75.0) ?? 0,
            invertedCal.calibratedProbability(forRawScore: 75.0) ?? -1,
            accuracy: 1e-12
        )
    }

    // MARK: - P0-03: WinRateBreakdown.byOrigin Trap Deduplication via trapKey

    func testP0_03_ByOriginDeduplicatesTrapRecordsAcrossTrapKeyCanonicalKeyAndNonFilled() throws {
        let base: TimeInterval = 1_760_000_400
        let triggerEpoch = base + 3_600
        let btcTrap = BehavioralTrap(
            id: "trap-btc-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 100.0,
            extremePrice: 101.0,
            triggerBarIndex: 10,
            triggerEpochSeconds: triggerEpoch,
            state: .trigger,
            expiresAtEpochSeconds: triggerEpoch + 86_400,
            pierceATRMultiple: 0.6,
            detail: "Bull trap at 100",
            computedScore: 72.0
        )
        let expectedBTCTrapKey = "BTC/USDT|1h|BULL TRAP|\(Int(triggerEpoch))"

        // 1. PassiveOutcomeEvaluator.evaluate populates trapKey on .trapAlert outcome records
        let trapSig = makeSignal(
            id: "fp-btc-trap",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            barOpen: base,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 102.0,
            tp1: 96.0,
            tp2: 93.0,
            traps: [btcTrap]
        )
        let fillBar = makeBar(openTime: base + 3_600, step: 3_600, open: 100.0, high: 100.5, low: 99.5, close: 99.6)
        let tp1Bar = makeBar(openTime: base + 7_200, step: 3_600, open: 99.6, high: 99.8, low: 95.5, close: 95.8)
        let tp2Bar = makeBar(openTime: base + 10_800, step: 3_600, open: 95.8, high: 96.0, low: 92.5, close: 92.8)
        let btcOutcome = PassiveOutcomeEvaluator.evaluate(signal: trapSig, subsequentClosedCandles: [fillBar, tp1Bar, tp2Bar])
        XCTAssertEqual(btcOutcome.status, .hitTP2)
        XCTAssertEqual(btcOutcome.trapKey, expectedBTCTrapKey)

        // 2. reconcileWithJournal propagates TrackedJournalTrade.trapKey onto SignalOutcomeRecord
        let ethTrapKey = "ETH/USDT|1h|BEAR TRAP|\(Int(triggerEpoch))"
        let ethJournalTrap = TrackedJournalTrade(
            id: "ETH/USDT|1h|trap_alerts|long|\(Int(triggerEpoch))",
            symbol: "ETH/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: .trapAlerts,
            status: .winTP1,
            score: 70.0,
            signalBarTimestamp: base,
            entryZoneLow: 2_990,
            entryZoneHigh: 3_010,
            entryPrice: 3_000,
            fillPrice: 3_000,
            stopLoss: 2_950,
            target1: 3_100,
            target2: 3_150,
            currentPrice: 3_100,
            realizedR: 1.5,
            isWinLocked: true,
            createdAt: triggerEpoch,
            filledAt: triggerEpoch + 3_600,
            tp1HitAt: triggerEpoch + 7_200,
            closedAt: triggerEpoch + 10_800,
            canonicalKey: "ETH/USDT|1h|trap_alerts|long|\(Int(triggerEpoch))",
            trapKey: ethTrapKey
        )
        let merged = PassiveOutcomeEvaluator.reconcileWithJournal(records: [btcOutcome], journalEntries: [ethJournalTrap])
        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[1].trapKey, ethTrapKey)

        // 3. Include an .invalidated trapAlert record (non-filled) whose trapKey must ALSO block trapOutcomes double-counting
        let xauTrapKey = "XAU/USD|1h|BULL TRAP|\(Int(triggerEpoch + 3_600))"
        let invalidatedTrapRec = SignalOutcomeRecord(
            signalId: "fp-xau-inv",
            symbol: "XAU/USD",
            marketClass: .metals,
            category: .trapAlert,
            direction: .short,
            predictedProbability: 0.70,
            status: .invalidated,
            netReturnPercent: 0.0,
            rMultiple: 0.0,
            strategyIds: ["trap_osler_round_number"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: triggerEpoch + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: triggerEpoch + 3_600,
            lifecycleStatus: .invalidated,
            isLegacyImmediateFill: false,
            trapKey: xauTrapKey
        )

        // 4. Pass overlapping trapOutcomes + a duplicate unique trap (latest resolution = .invalidated)
        let solUniqueKey = "SOL/USDT|1h|BULL TRAP|\(Int(triggerEpoch + 7_200))"
        let trapOutcomes: [TrapOutcomeSummaryItem] = [
            TrapOutcomeSummaryItem(id: expectedBTCTrapKey, outcome: .respected), // duplicate of btcOutcome
            TrapOutcomeSummaryItem(id: ethTrapKey, outcome: .respected),         // duplicate of ethJournalTrap
            TrapOutcomeSummaryItem(id: xauTrapKey, outcome: .respected),         // already tracked as invalidatedTrapRec
            TrapOutcomeSummaryItem(id: solUniqueKey, outcome: .respected),       // earlier duplicate
            TrapOutcomeSummaryItem(id: solUniqueKey, outcome: .invalidated)      // latest resolution wins -> 1 loss
        ]

        let breakdown = WinRateBreakdown.byOrigin(records: merged + [invalidatedTrapRec], trapOutcomes: trapOutcomes)
        let trapsStat = try XCTUnwrap(breakdown.first { $0.group == .trapAlerts })
        XCTAssertEqual(trapsStat.wins, 2, "Only btcOutcome + ethJournalTrap should count as wins (zero double-counting)")
        XCTAssertEqual(trapsStat.losses, 1, "Duplicate solUniqueKey must dedup to 1 entry keeping latest .invalidated resolution")
        XCTAssertEqual(trapsStat.totalResolved, 3)

        // Backward-compatible decode of SignalOutcomeRecord without trapKey
        let legacyRecJSON = Data("""
        {
          "signalId":"old-1","symbol":"BTC/USDT","marketClass":"crypto","category":"TRAP_ALERT",
          "direction":"short","predictedProbability":0.7,"status":"hitTP1","netReturnPercent":2.0,
          "rMultiple":2.0,"strategyIds":[],"hadMacroCatalyst":false,"resolvedAtEpochSeconds":1760010000
        }
        """.utf8)
        let decodedOld = try JSONDecoder().decode(SignalOutcomeRecord.self, from: legacyRecJSON)
        XCTAssertNil(decodedOld.trapKey)
    }

    // MARK: - P0-04: Non-Crypto Closed-Bar Runner Expiry (Weekend & Overnight Survival)

    func testP0_04_NonCryptoRunnerSurvivesWeekendAndOvernightAndExpiresByClosedBarCount() throws {
        let base: TimeInterval = 1_760_000_400 // 1H aligned
        // 1. Metals (XAU/USD, 1H): defaultFillWindowBars(.h1) = 12 -> runner window = 24 strictly post-TP1 closed bars
        let goldSig = makeSignal(
            id: "p0-04-gold",
            symbol: "XAU/USD",
            marketClass: .metals,
            timeframe: .h1,
            barOpen: base,
            entryLow: 2_600.0,
            entryHigh: 2_602.0,
            entryMid: 2_601.0,
            stopLoss: 2_590.0,
            tp1: 2_625.0,
            tp2: 2_650.0,
            isTP2Enabled: true
        )
        let created = base + 3_600
        var trade = try XCTUnwrap(SignalJournalEngine.createEntry(from: goldSig, section: .strongSignals, currentPrice: 2_601.0, now: created))
        XCTAssertEqual(trade.status, .live)

        // Bar 1 (Friday): fills already immediate, Bar 2 hits TP1 -> .winTrackingTP2
        let bar1 = makeBar(openTime: base + 3_600, step: 3_600, open: 2_601.0, high: 2_615.0, low: 2_600.0, close: 2_612.0, volume: nil)
        let bar2TP1 = makeBar(openTime: base + 7_200, step: 3_600, open: 2_612.0, high: 2_628.0, low: 2_610.0, close: 2_626.0, volume: nil)
        trade = SignalJournalEngine.reconcile(entry: trade, againstClosedCandles: [bar1, bar2TP1], livePrice: nil, now: base + 10_800)
        XCTAssertEqual(trade.status, .winTrackingTP2)
        XCTAssertEqual(trade.forensics?.runnerBarsElapsed, 0)

        // 48-hour weekend gap (wall-clock 48h >> 24h tp2RunnerExpirySeconds(.h1)):
        // Both reconcile (no bars) AND evaluateLiveTick MUST NOT expire non-crypto runner!
        let sundayWallClock = base + 10_800 + 48 * 3_600
        trade = SignalJournalEngine.reconcile(entry: trade, againstClosedCandles: [], livePrice: 2_630.0, now: sundayWallClock)
        XCTAssertEqual(trade.status, .winTrackingTP2, "Non-crypto runner MUST survive 48h weekend closure")
        trade = SignalJournalEngine.evaluateLiveTick(entry: trade, livePrice: 2_632.0, now: sundayWallClock + 7_200)
        XCTAssertEqual(trade.status, .winTrackingTP2, "Live tick after 50h weekend gap MUST NOT expire non-crypto runner")

        // Feed 23 strictly post-TP1 closed bars starting Monday (staying between entry 2601 and TP2 2650) -> STILL .winTrackingTP2
        let mondayStart = sundayWallClock + 7_200
        let first23Bars = (0..<23).map { i in
            makeBar(
                openTime: mondayStart + Double(i) * 3_600,
                step: 3_600,
                open: 2_630.0,
                high: 2_640.0,
                low: 2_620.0,
                close: 2_631.0,
                volume: nil
            )
        }
        trade = SignalJournalEngine.reconcile(
            entry: trade,
            againstClosedCandles: first23Bars,
            livePrice: nil,
            now: mondayStart + 23 * 3_600
        )
        XCTAssertEqual(trade.status, .winTrackingTP2)
        XCTAssertEqual(trade.forensics?.runnerBarsElapsed, 23)

        // 24th post-TP1 closed bar (2 * defaultFillWindowBars(.h1) == 24) -> expires cleanly as .winTP1
        let bar24 = makeBar(
            openTime: mondayStart + 23 * 3_600,
            step: 3_600,
            open: 2_631.0,
            high: 2_640.0,
            low: 2_620.0,
            close: 2_632.0,
            volume: nil
        )
        trade = SignalJournalEngine.reconcile(
            entry: trade,
            againstClosedCandles: [bar24],
            livePrice: nil,
            now: mondayStart + 24 * 3_600
        )
        XCTAssertEqual(trade.status, .winTP1, "Non-crypto runner must expire on 24th post-TP1 closed bar")
        XCTAssertEqual(trade.forensics?.runnerBarsElapsed, 24)
        XCTAssertEqual(trade.forensics?.exitTriggerType, "runner_expiry")

        // 2. US Stock (AAPL, 15m): survives 17.5h overnight close (> 8h wall-clock) and wins TP2 on open
        let stockSig = makeSignal(
            id: "p0-04-aapl",
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .m15,
            barOpen: base,
            entryLow: 200.0,
            entryHigh: 200.5,
            entryMid: 200.25,
            stopLoss: 198.0,
            tp1: 205.0,
            tp2: 209.0,
            isTP2Enabled: true
        )
        var stockTrade = try XCTUnwrap(SignalJournalEngine.createEntry(from: stockSig, section: .strongSignals, currentPrice: 200.25, now: base + 900))
        let stockBar1 = makeBar(openTime: base + 900, step: 900, open: 200.3, high: 202.0, low: 200.1, close: 201.8)
        let stockBar2TP1 = makeBar(openTime: base + 1_800, step: 900, open: 201.8, high: 205.5, low: 201.5, close: 205.2)
        stockTrade = SignalJournalEngine.reconcile(entry: stockTrade, againstClosedCandles: [stockBar1, stockBar2TP1], livePrice: nil, now: base + 2_700)
        XCTAssertEqual(stockTrade.status, .winTrackingTP2)

        // Next morning (+17.5h overnight > 8h wall-clock): TP2 bar wins .winTP2!
        let nextMorning = base + 2_700 + 17.5 * 3_600
        let stockTP2Bar = makeBar(openTime: nextMorning, step: 900, open: 205.5, high: 209.5, low: 205.0, close: 209.2)
        stockTrade = SignalJournalEngine.reconcile(entry: stockTrade, againstClosedCandles: [stockTP2Bar], livePrice: nil, now: nextMorning + 900)
        XCTAssertEqual(stockTrade.status, .winTP2, "Stock runner surviving overnight close must still achieve TP2")

        // 3. Crypto (24/7) continues to enforce wall-clock runner expiry
        let btcSig = makeSignal(id: "p0-04-btc", symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1, barOpen: base)
        var btcTrade = try XCTUnwrap(SignalJournalEngine.createEntry(from: btcSig, section: .strongSignals, currentPrice: 100.0, now: created))
        btcTrade = SignalJournalEngine.evaluateLiveTick(entry: btcTrade, livePrice: 104.5, now: created + 3_600)
        XCTAssertEqual(btcTrade.status, .winTrackingTP2)
        let cryptoExpired = SignalJournalEngine.reconcile(
            entry: btcTrade,
            againstClosedCandles: [],
            livePrice: nil,
            now: created + 3_600 + SignalJournalEngine.tp2RunnerExpirySeconds(for: .h1) + 1
        )
        XCTAssertEqual(cryptoExpired.status, .winTP1, "24/7 Crypto must retain wall-clock runner expiry")
    }

    // MARK: - P0-05: EntryFillPolicy Finite Guards, nextUp/nextDown & Causal Pullback Edge Fills

    func testP0_05_EntryFillPolicyGuardsFiniteNextUpAndCausalPullbackEdgeFill() {
        let base: TimeInterval = 1_760_000_000
        let normalBar = makeBar(openTime: base, open: 100.0, high: 101.0, low: 99.0, close: 100.5)

        // 1. Non-finite / non-positive entryZoneLow or entryZoneHigh MUST return .invalidatedPreEntry
        XCTAssertEqual(
            EntryFillPolicy.evaluateTick(price: 100.0, direction: .long, entryZoneLow: .nan, entryZoneHigh: 100.2, entryPrice: 100.0, stopLoss: 98.0),
            .invalidatedPreEntry
        )
        XCTAssertEqual(
            EntryFillPolicy.evaluateTick(price: 100.0, direction: .long, entryZoneLow: 99.8, entryZoneHigh: .infinity, entryPrice: 100.0, stopLoss: 98.0),
            .invalidatedPreEntry
        )
        XCTAssertEqual(
            EntryFillPolicy.evaluateBar(bar: normalBar, direction: .long, entryZoneLow: 0.0, entryZoneHigh: 100.2, entryPrice: 100.0, stopLoss: 98.0),
            .invalidatedPreEntry
        )
        XCTAssertEqual(
            EntryFillPolicy.evaluateBar(bar: normalBar, direction: .short, entryZoneLow: 99.8, entryZoneHigh: .nan, entryPrice: 100.0, stopLoss: 102.0),
            .invalidatedPreEntry
        )

        // 2. stopLoss.nextUp / stopLoss.nextDown work strictly on large prices (where stopLoss + .ulpOfOne == stopLoss)
        let bigSL = 60_000.0
        XCTAssertEqual(bigSL + .ulpOfOne, bigSL, "Sanity: ulpOfOne is a no-op at 60,000")
        XCTAssertGreaterThan(bigSL.nextUp, bigSL)
        XCTAssertLessThan(bigSL.nextDown, bigSL)

        // Long with entryLow=60_000.2, entryMid=60_005.0, SL=60_000.0 -> adverseFloor = max(59_999.7, bigSL.nextUp) == bigSL.nextUp
        XCTAssertEqual(
            EntryFillPolicy.evaluateTick(price: bigSL, direction: .long, entryZoneLow: 60_000.2, entryZoneHigh: 60_010.0, entryPrice: 60_005.0, stopLoss: bigSL),
            .invalidatedPreEntry
        )
        if case .fill(let fillP, _) = EntryFillPolicy.evaluateTick(
            price: bigSL.nextUp, direction: .long, entryZoneLow: 60_000.2, entryZoneHigh: 60_010.0, entryPrice: 60_005.0, stopLoss: bigSL
        ) {
            XCTAssertEqual(fillP, bigSL.nextUp)
        } else {
            XCTFail("Tick at stopLoss.nextUp inside adverse tolerance must fill cleanly")
        }

        // Short with entryHigh=59_999.8, entryMid=59_995.0, SL=60_000.0 -> adverseCeiling == bigSL.nextDown
        XCTAssertEqual(
            EntryFillPolicy.evaluateTick(price: bigSL, direction: .short, entryZoneLow: 59_990.0, entryZoneHigh: 59_999.8, entryPrice: 59_995.0, stopLoss: bigSL),
            .invalidatedPreEntry
        )
        if case .fill(let fillP, _) = EntryFillPolicy.evaluateTick(
            price: bigSL.nextDown, direction: .short, entryZoneLow: 59_990.0, entryZoneHigh: 59_999.8, entryPrice: 59_995.0, stopLoss: bigSL
        ) {
            XCTAssertEqual(fillP, bigSL.nextDown)
        } else {
            XCTFail("Short tick at stopLoss.nextDown inside adverse tolerance must fill cleanly")
        }

        // 3. Causal pullback fill matches evaluateTick 1:1 (near band edge, NEVER clairvoyant wick low/high)
        let longPullbackBar = makeBar(openTime: base, open: 101.0, high: 101.5, low: 99.9, close: 100.8)
        let longDecision = EntryFillPolicy.evaluateBar(
            bar: longPullbackBar,
            direction: .long,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            stopLoss: 98.0
        )
        if case .fill(let fillP, let slipR) = longDecision {
            XCTAssertEqual(fillP, 100.2, accuracy: 1e-12, "Long pullback must fill causally at orderedHigh (100.2), never clairvoyant 100.0/99.9")
            XCTAssertEqual(slipR, 0.10, accuracy: 1e-12)
        } else {
            XCTFail("Expected causal fill at orderedHigh")
        }

        let shortRallyBar = makeBar(openTime: base, open: 99.0, high: 100.1, low: 98.8, close: 99.1)
        let shortDecision = EntryFillPolicy.evaluateBar(
            bar: shortRallyBar,
            direction: .short,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            stopLoss: 102.0
        )
        if case .fill(let fillP, let slipR) = shortDecision {
            XCTAssertEqual(fillP, 99.8, accuracy: 1e-12, "Short rally must fill causally at orderedLow (99.8), never clairvoyant 100.0/100.1")
            XCTAssertEqual(slipR, 0.10, accuracy: 1e-12)
        } else {
            XCTFail("Expected causal fill at orderedLow")
        }
    }

    // MARK: - P0-06: Event-Driven WalkForwardReplayEngine (OTC Hygiene, Concurrency Cap & Drawdown Bounds)

    func testP0_06_WalkForwardReplayEventLoopSanitizesOTCVolumeAndPreventsOverlappingPositions() {
        let base: TimeInterval = 1_760_000_400
        let eur = WatchlistDefaults.descriptor(for: "EUR/USD")!
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!

        func makeSeries(start: Double, step: Double, count: Int, volume: Double?) -> [Candle] {
            var bars: [Candle] = []
            var p = start
            for i in 0..<count {
                let mod = i % 10
                let delta = (mod == 4 || mod == 5) ? -step * 0.65 : step
                let o = p
                let c = max(0.5, p + delta)
                let h = max(o, c) + step * 0.45
                let l = min(o, c) - step * 0.45
                bars.append(makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: o, high: h, low: l, close: c, volume: volume))
                p = c
            }
            return bars
        }

        // 1. FX OTC synthetic volume MUST be stripped identically to nil volume, and malformed/open/duplicate bars dropped
        let cleanFX = makeSeries(start: 1.0800, step: 0.0018, count: 90, volume: nil)
        var dirtyFX = makeSeries(start: 1.0800, step: 0.0018, count: 90, volume: 9_999.0) // fake OTC volume!
        dirtyFX.append(dirtyFX[10]) // duplicate timestamp
        dirtyFX.append(Candle(openTimeEpochSeconds: base + 91 * 3_600, closeTimeEpochSeconds: base + 92 * 3_600, open: 1.15, high: 1.10, low: 1.16, close: 1.14, volume: 500, isClosed: true)) // malformed high < low
        dirtyFX.append(makeBar(openTime: base + 92 * 3_600, step: 3_600, open: 1.15, high: 1.16, low: 1.14, close: 1.155, volume: 500, isClosed: false)) // open forming bar

        let cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.3)
        let cleanReport = WalkForwardReplayEngine.run(asset: eur, entryCandles: cleanFX, timeframe: .h1, config: cfg, warmupBars: 45)
        let dirtyReport = WalkForwardReplayEngine.run(asset: eur, entryCandles: dirtyFX, timeframe: .h1, config: cfg, warmupBars: 45)

        XCTAssertEqual(dirtyReport.barsEvaluated, cleanReport.barsEvaluated, "Malformed, duplicate, and open bars must be sanitized out")
        XCTAssertEqual(dirtyReport.strongSignalsEmitted, cleanReport.strongSignalsEmitted, "Synthetic OTC volume must never alter FX replay")
        XCTAssertEqual(dirtyReport.strategyNetReturnPercent, cleanReport.strategyNetReturnPercent, accuracy: 1e-9)
        XCTAssertEqual(dirtyReport.maxDrawdownPercent, cleanReport.maxDrawdownPercent, accuracy: 1e-9)

        // 2. Non-overlapping concurrency cap (default 1) + bounded equity/drawdown invariants
        let btcBars = makeSeries(start: 60_000.0, step: 220.0, count: 120, volume: 800.0)
        let singlePosReport = WalkForwardReplayEngine.run(
            asset: btc,
            entryCandles: btcBars,
            timeframe: .h1,
            config: cfg,
            warmupBars: 45,
            maxConcurrentPositionsPerSymbol: 1
        )
        let multiPosReport = WalkForwardReplayEngine.run(
            asset: btc,
            entryCandles: btcBars,
            timeframe: .h1,
            config: cfg,
            warmupBars: 45,
            maxConcurrentPositionsPerSymbol: 4
        )
        XCTAssertEqual(singlePosReport.barsEvaluated, 120 - 45 - 1)
        XCTAssertGreaterThanOrEqual(singlePosReport.strategyNetReturnPercent, -100.0, "Bankruptcy floor must keep equity >= 0")
        XCTAssertGreaterThanOrEqual(singlePosReport.maxDrawdownPercent, 0.0)
        XCTAssertLessThanOrEqual(singlePosReport.maxDrawdownPercent, 100.0)
        XCTAssertLessThanOrEqual(singlePosReport.strongSignalsEmitted, multiPosReport.strongSignalsEmitted)
    }

    // MARK: - P0-14 & P0-15: Trap Flip Clean Rejections/Levels/Conviction & Ghost Trap Exclusion

    func testP0_14_and_P0_15_TrapFlipCleanRejectionsLevelsAndSub50GhostTrapExclusion() throws {
        let base: TimeInterval = 1_760_000_400
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = (0..<30).map { i in
            let p = 60_000.0 + Double(i) * 120.0
            return makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: p - 60, high: p + 140, low: p - 120, close: p + 80, volume: 600)
        }
        let nowEpoch = base + 30 * 3_600

        // 4 aligned retail LONG strategies across 3 orthogonal pillars
        let ict = ICTAnalysis(
            swings: [
                SwingPivot(index: 22, confirmedAtIndex: 24, price: 62_300, isHigh: false),
                SwingPivot(index: 25, confirmedAtIndex: 27, price: 63_200, isHigh: true)
            ],
            structureBreaks: [
                StructureBreak(kind: .bos, direction: .long, brokenLevel: 63_200, breakBarIndex: 28, brokenSwingIndex: 25)
            ],
            fvgs: [],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .long,
            equilibriumPrice: 62_750,
            dealingRangeHigh: 63_200,
            dealingRangeLow: 62_300,
            dealingZone: .discount,
            contributions: [
                StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.62, detail: "BOS"),
                StrategyContribution(id: "ict_fvg", name: "Bull FVG", group: .ictSmc, direction: .long, weight: 1.1, historicalWinRate: 0.61, detail: "FVG")
            ]
        )
        let candleContribs = [
            StrategyContribution(id: "candle_bullish_engulfing", name: "Bullish Engulfing", group: .candlestick, direction: .long, weight: 1.1, historicalWinRate: 0.60, detail: "Engulfing")
        ]
        let momentum = TrendMomentumSnapshot(
            ema20: 63_000, ema50: 62_400, ema200: 60_800,
            rsi14: 58, atr14: 350, rvol: 1.8, htfTrendDirection: .long,
            contributions: [
                StrategyContribution(id: "momentum_ema_pullback", name: "EMA Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.59, detail: "EMA"),
                StrategyContribution(id: "momentum_rvol", name: "RVOL", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "RVOL")
            ]
        )
        let regime = RegimeAssessment(regime: .trending, riskState: .safe, atrPercent: 0.55, atrZScore: 0.2, efficiencyRatio: 0.72, rollingDrawdownPercent: 1.0, summary: "Trending")
        var cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2, isOrderFlowEnabled: false)
        cfg.enabledStrategies = Set(StrategyID.allCases)

        // P0-15: Sub-50% ghost opposing Bull Trap (computedScore: 32.0) MUST NOT veto Strong Signal or hijack trapAlert
        let ghostBullTrap = BehavioralTrap(
            id: "ghost-trap-32",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 63_600.0,
            extremePrice: 63_850.0,
            triggerBarIndex: 29,
            triggerEpochSeconds: nowEpoch,
            state: .trigger,
            expiresAtEpochSeconds: nowEpoch + 86_400,
            pierceATRMultiple: 0.5,
            detail: "Low-conviction ghost noise trap",
            computedScore: 32.0,
            alignedPillarCount: 1
        )
        let unblockedSig = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: regime, traps: [ghostBullTrap],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: nil, isLiveEvaluation: false
        ))
        XCTAssertEqual(unblockedSig.category, .strongSignal, "Sub-50% ghost trap must NOT veto strongSignal")
        XCTAssertEqual(unblockedSig.direction, .long)
        XCTAssertTrue(unblockedSig.rejectionReasons.isEmpty)

        // P0-14: High-conviction opposing Bull Trap (computedScore: 74.0) flips direction to .short,
        // clears stale opposing rejectionReasons, produces non-nil short levels, and is NOT dropped below 50%!
        let strongBullTrap = BehavioralTrap(
            id: "strong-trap-74",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 63_600.0,
            extremePrice: 63_900.0,
            triggerBarIndex: 29,
            triggerEpochSeconds: nowEpoch,
            state: .trigger,
            expiresAtEpochSeconds: nowEpoch + 86_400,
            pierceATRMultiple: 0.85,
            rvolMultiple: 2.4,
            detail: "High-conviction liquidity sweep bull trap",
            computedScore: 74.0,
            alignedPillarCount: 3
        )
        let flippedTrapSig = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: regime, traps: [strongBullTrap],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: nil, isLiveEvaluation: false
        ), "High-conviction trap (74%) must NOT be silently dropped below 50% by opposing retail strategies")
        XCTAssertEqual(flippedTrapSig.category, .trapAlert)
        XCTAssertEqual(flippedTrapSig.direction, .short)
        XCTAssertEqual(flippedTrapSig.trapDirection, .bullTrap)
        XCTAssertGreaterThanOrEqual(flippedTrapSig.confidencePercent, 74.0 - 1e-6)
        XCTAssertNotNil(flippedTrapSig.levels)
        if let lv = flippedTrapSig.levels {
            XCTAssertGreaterThan(lv.stopLoss, lv.entryMid)
            XCTAssertLessThan(lv.tp1, lv.entryMid)
        }
        XCTAssertFalse(
            flippedTrapSig.rejectionReasons.contains(where: { $0.contains("Opposing unresolved BULL TRAP") }),
            "Stale pre-flip opposing trap rejection MUST be cleared on direction flip"
        )
        XCTAssertTrue(
            flippedTrapSig.rejectionReasons.contains(where: { $0.contains("Counter-HTF structure") }),
            "Post-flip HTF conflict (htfBias=.long vs finalDirection=.short) must be freshly evaluated"
        )
    }

    // MARK: - P0-16: LocaleDecimalParser Strict Grouping, Typo Rejection & Signed Offsets

    func testP0_16_LocaleDecimalParserStrictGroupingTyposAndSignedOffsets() {
        let de = Locale(identifier: "de_DE")
        let us = Locale(identifier: "en_US")

        // European vs US thousands & decimal discrimination
        XCTAssertEqual(LocaleDecimalParser.parse("10.000", locale: de) ?? -1, 10_000.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("10.000", locale: us) ?? -1, 10.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("10,000", locale: us) ?? -1, 10_000.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("10,000", locale: de) ?? -1, 10.0, accuracy: 1e-9)

        // Pasted non-3-digit comma decimal in US locale must parse as decimal (never stripped 10x)
        XCTAssertEqual(LocaleDecimalParser.parse("1,5", locale: us) ?? -1, 1.5, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("12,75", locale: us) ?? -1, 12.75, accuracy: 1e-9)

        // Leading-zero sub-unit decimals must NEVER be treated as thousands grouping (no 1,000x corruption)
        XCTAssertEqual(LocaleDecimalParser.parse("0.001", locale: de) ?? -1, 0.001, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("0,001", locale: us) ?? -1, 0.001, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("-0.001", locale: de) ?? 0, -0.001, accuracy: 1e-9)

        // Leading +/- signs preserved for broker price offsets
        XCTAssertEqual(LocaleDecimalParser.parse("-100", locale: us) ?? 0, -100.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("+100", locale: us) ?? 0, 100.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("-1,250.50", locale: us) ?? 0, -1_250.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("-1.250,50", locale: de) ?? 0, -1_250.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("-10.000", locale: de) ?? 0, -10_000.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("+0.0025", locale: us) ?? 0, 0.0025, accuracy: 1e-9)

        // Malformed double-dot typos & invalid grouping MUST return nil
        for bad in ["100.50.2", "1,23,456", "12,34.56", "1,234.56.78", "100.", "100,", "1,234.", "1.234,", "", "-", "+", ".", ",", "NaN", "inf", "12a", "--5"] {
            XCTAssertNil(LocaleDecimalParser.parse(bad, locale: us), "Expected nil in en_US for malformed input '\(bad)'")
            XCTAssertNil(LocaleDecimalParser.parse(bad, locale: de), "Expected nil in de_DE for malformed input '\(bad)'")
        }

        // Iteration 2 (P0-16 Challenger): fr_FR (NNBSP grouping), de_CH (apostrophe grouping), and en_US double-dot typos
        let fr = Locale(identifier: "fr_FR")
        let ch = Locale(identifier: "de_CH")

        // fr_FR: '.' is NOT fr_FR's groupingSeparator (NNBSP), so 3-decimal FX/JPY prices parse as decimals (zero 1,000x jump)
        XCTAssertEqual(LocaleDecimalParser.parse("150.250", locale: fr) ?? -1, 150.25, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1.085", locale: fr) ?? -1, 1.085, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1.250", locale: fr) ?? -1, 1.25, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("10.000", locale: fr) ?? -1, 10.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1\u{202F}000,50", locale: fr) ?? -1, 1_000.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1\u{00A0}000,50", locale: fr) ?? -1, 1_000.50, accuracy: 1e-9)
        XCTAssertNil(LocaleDecimalParser.parse("1.085.000", locale: fr))

        // de_CH: Swiss apostrophe (' and U+2019) validated 3-digit grouping + comma does NOT trigger 1,000x grouping
        XCTAssertEqual(LocaleDecimalParser.parse("1'250.50", locale: ch) ?? -1, 1_250.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1\u{2019}250.50", locale: ch) ?? -1, 1_250.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1'250'000", locale: ch) ?? -1, 1_250_000.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("-1'250.50", locale: ch) ?? 0, -1_250.50, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1,250", locale: ch) ?? -1, 1.25, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1,25", locale: ch) ?? -1, 1.25, accuracy: 1e-9)
        for badApostrophe in ["1'23.4", "1''000", "'1000", "1000'", "0'001", "1.23'4", "1'234,567.89", "1'000.", "'"] {
            XCTAssertNil(LocaleDecimalParser.parse(badApostrophe, locale: ch), "Malformed apostrophe '\(badApostrophe)' must return nil")
        }

        // en_US double-dot typos rejected as nil while valid grouping stays intact
        XCTAssertNil(LocaleDecimalParser.parse("1.085.000", locale: us))
        XCTAssertNil(LocaleDecimalParser.parse("100.500.200", locale: us))
        XCTAssertNil(LocaleDecimalParser.parse("1.234.567", locale: us))
        XCTAssertEqual(LocaleDecimalParser.parse("1,234,567", locale: us) ?? -1, 1_234_567.0, accuracy: 1e-9)
        XCTAssertEqual(LocaleDecimalParser.parse("1.234.567", locale: de) ?? -1, 1_234_567.0, accuracy: 1e-9)
    }

    // MARK: - Iteration 2 Challenger Regression Tests (P0-14, P0-03, P0-06)

    func testP0_14_LiveBearishOrderFlowConfirmingOpposingBullTrapFlipsToTrapAlert() throws {
        let base: TimeInterval = 1_760_000_400
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = (0..<30).map { i in
            let p = 60_000.0 + Double(i) * 120.0
            return makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: p - 60, high: p + 140, low: p - 120, close: p + 80, volume: 600)
        }
        let nowEpoch = base + 30 * 3_600

        let ict = ICTAnalysis(
            swings: [
                SwingPivot(index: 22, confirmedAtIndex: 24, price: 62_300, isHigh: false),
                SwingPivot(index: 25, confirmedAtIndex: 27, price: 63_200, isHigh: true)
            ],
            structureBreaks: [
                StructureBreak(kind: .bos, direction: .long, brokenLevel: 63_200, breakBarIndex: 28, brokenSwingIndex: 25)
            ],
            fvgs: [],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .long,
            equilibriumPrice: 62_750,
            dealingRangeHigh: 63_200,
            dealingRangeLow: 62_300,
            dealingZone: .discount,
            contributions: [
                StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.62, detail: "BOS"),
                StrategyContribution(id: "ict_fvg", name: "Bull FVG", group: .ictSmc, direction: .long, weight: 1.1, historicalWinRate: 0.61, detail: "FVG")
            ]
        )
        let candleContribs = [
            StrategyContribution(id: "candle_bullish_engulfing", name: "Bullish Engulfing", group: .candlestick, direction: .long, weight: 1.1, historicalWinRate: 0.60, detail: "Engulfing")
        ]
        let momentum = TrendMomentumSnapshot(
            ema20: 63_000, ema50: 62_400, ema200: 60_800,
            rsi14: 58, atr14: 350, rvol: 1.8, htfTrendDirection: .long,
            contributions: [
                StrategyContribution(id: "momentum_ema_pullback", name: "EMA Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.59, detail: "EMA"),
                StrategyContribution(id: "momentum_rvol", name: "RVOL", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "RVOL")
            ]
        )
        let trendingRegime = RegimeAssessment(regime: .trending, riskState: .safe, atrPercent: 0.55, atrZScore: 0.2, efficiencyRatio: 0.72, rollingDrawdownPercent: 1.0, summary: "Trending")
        let crisisRegime = RegimeAssessment(regime: .crisis, riskState: .reduce, atrPercent: 3.5, atrZScore: 3.2, efficiencyRatio: 0.25, rollingDrawdownPercent: 12.0, summary: "Crisis")
        var cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2, isOrderFlowEnabled: true)
        cfg.enabledStrategies = Set(StrategyID.allCases)

        let bullTrap82 = BehavioralTrap(
            id: "bull-trap-82",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 63_600.0,
            extremePrice: 63_900.0,
            triggerBarIndex: 29,
            triggerEpochSeconds: nowEpoch,
            state: .trigger,
            expiresAtEpochSeconds: nowEpoch + 86_400,
            pierceATRMultiple: 0.85,
            rvolMultiple: 2.5,
            detail: "High-conviction Bull Trap confirmed by bearish Order Flow",
            computedScore: 82.0,
            alignedPillarCount: 3
        )

        // Strongly Bearish live Order Flow: conflicts hard with retail .long, ALIGNS with Bull Trap .short
        let sellTrades = (0..<24).map { i in
            OrderFlowTrade(
                price: 63_540.0 - Double(i) * 2.0,
                quantity: 12.0,
                isBuyerMaker: true,
                timestampEpochSeconds: nowEpoch - Double(24 - i)
            )
        }
        let bearishOF = OrderFlowSnapshot(
            timestampEpochSeconds: nowEpoch,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: 63_550.0,
            bestBid: 63_545.0,
            bestAsk: 63_555.0,
            spreadBps: 1.57,
            bids: [
                OrderBookLevel(price: 63_545.0, quantity: 2.0),
                OrderBookLevel(price: 63_500.0, quantity: 2.0),
                OrderBookLevel(price: 63_450.0, quantity: 2.0)
            ],
            asks: [
                OrderBookLevel(price: 63_555.0, quantity: 120.0),
                OrderBookLevel(price: 63_600.0, quantity: 240.0),
                OrderBookLevel(price: 63_700.0, quantity: 300.0)
            ],
            recentTrades: sellTrades,
            recentLiquidations: [],
            confirmedWallPrices: [63_600.0, 63_700.0]
        )

        // 1. Pre-flip OF hard veto against retail .long MUST NOT suppress opposing Bull Trap when OF aligns with .short
        let flipped = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: trendingRegime, traps: [bullTrap82],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "OKX", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: bearishOF, isLiveEvaluation: true
        ))
        XCTAssertEqual(flipped.category, .trapAlert, "Bearish OF confirming Bull Trap must emit .trapAlert, never kill it to .weakSignal")
        XCTAssertEqual(flipped.direction, .short)
        XCTAssertEqual(flipped.trapDirection, .bullTrap)
        XCTAssertGreaterThanOrEqual(flipped.confidencePercent, 82.0 - 1e-6)
        XCTAssertEqual(flipped.orderFlowStatus, "aligned")
        XCTAssertFalse(flipped.rejectionReasons.contains { $0.contains("Order Flow conflict veto") })
        XCTAssertFalse(flipped.rejectionReasons.contains { $0.contains("Opposing unresolved BULL TRAP") })

        // 2. Crisis regime STILL overrides everything and forces .weakSignal even with opposing Bull Trap
        let crisisTrap = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: crisisRegime, traps: [bullTrap82],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "OKX", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: bearishOF, isLiveEvaluation: true
        )
        XCTAssertEqual(crisisTrap?.category, .weakSignal, "Crisis circuit-breaker must always force .weakSignal")

        // 3. Post-flip Order Flow hard veto: strongly Bullish OF conflicts with flipped .short -> downgrades to .weakSignal
        let buyTrades = (0..<24).map { i in
            OrderFlowTrade(
                price: 63_560.0 + Double(i) * 2.0,
                quantity: 12.0,
                isBuyerMaker: false,
                timestampEpochSeconds: nowEpoch - Double(24 - i)
            )
        }
        let bullishOF = OrderFlowSnapshot(
            timestampEpochSeconds: nowEpoch,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: 63_550.0,
            bestBid: 63_545.0,
            bestAsk: 63_555.0,
            spreadBps: 1.57,
            bids: [
                OrderBookLevel(price: 63_545.0, quantity: 120.0),
                OrderBookLevel(price: 63_500.0, quantity: 240.0),
                OrderBookLevel(price: 63_400.0, quantity: 300.0)
            ],
            asks: [
                OrderBookLevel(price: 63_555.0, quantity: 2.0),
                OrderBookLevel(price: 63_600.0, quantity: 2.0),
                OrderBookLevel(price: 63_700.0, quantity: 2.0)
            ],
            recentTrades: buyTrades,
            recentLiquidations: [],
            confirmedWallPrices: [63_500.0, 63_400.0]
        )
        let postFlipVetoed = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: trendingRegime, traps: [bullTrap82],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "OKX", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: bullishOF, isLiveEvaluation: true
        )
        XCTAssertNotEqual(postFlipVetoed?.category, .trapAlert, "Post-flip strong opposing OF must downgrade flipped trap and skip trap conviction floor")
        XCTAssertNil(postFlipVetoed, "Downgraded flipped trap with opposing technicals + opposing OF drops below 50% floor")

        // 3b. Non-flipping aligned Bear Trap (.long) + retail .long + strongly Bearish OF -> hard vetoed to .weakSignal
        let alignedBearTrap = BehavioralTrap(
            id: "aligned-bear-trap-82",
            symbol: "BTC/USDT",
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            level: 63_400.0,
            extremePrice: 63_100.0,
            triggerBarIndex: 29,
            triggerEpochSeconds: nowEpoch,
            state: .trigger,
            expiresAtEpochSeconds: nowEpoch + 86_400,
            pierceATRMultiple: 0.85,
            rvolMultiple: 2.5,
            detail: "Aligned Bear Trap blocked by bearish Order Flow",
            computedScore: 82.0,
            alignedPillarCount: 3
        )
        let alignedTrapVetoed = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: trendingRegime, traps: [alignedBearTrap],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "OKX", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: bearishOF, isLiveEvaluation: true
        ))
        XCTAssertEqual(alignedTrapVetoed.category, .weakSignal, "Same-direction trap with strong opposing OF must still be hard-vetoed to .weakSignal")
        XCTAssertTrue(alignedTrapVetoed.rejectionReasons.contains { $0.contains("Order Flow conflict veto") })

        // 4. Non-flip .trapAlert where TradeLevelCalculator.calculate returns nil:
        //    synthesizeTrapLevels produces valid levels AND strips stale "Could not anchor structural invalidation levels",
        //    and nil computedScore applies the 50.0 default conviction floor instead of dropping below 50%.
        var invertedLastCandles = candles
        let lastBar = invertedLastCandles[invertedLastCandles.count - 1]
        invertedLastCandles[invertedLastCandles.count - 1] = Candle(
            openTimeEpochSeconds: lastBar.openTimeEpochSeconds,
            closeTimeEpochSeconds: lastBar.closeTimeEpochSeconds,
            open: lastBar.open,
            high: lastBar.low - 10.0, // forces TradeLevelCalculator.calculate to return nil
            low: lastBar.high + 10.0,
            close: lastBar.close,
            volume: lastBar.volume,
            isClosed: true
        )
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .neutral, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let neutralMom = TrendMomentumSnapshot(
            ema20: 63_000, ema50: 62_400, ema200: 60_800,
            rsi14: 50, atr14: 350, rvol: 1.5, htfTrendDirection: .neutral, contributions: []
        )
        let nilScoreTrap = BehavioralTrap(
            id: "nil-score-trap",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 63_600.0,
            extremePrice: 63_900.0,
            triggerBarIndex: 29,
            triggerEpochSeconds: nowEpoch,
            state: .trigger,
            expiresAtEpochSeconds: nowEpoch + 86_400,
            pierceATRMultiple: 0.75,
            detail: "Direct scorer trap with nil computedScore",
            computedScore: nil
        )
        var nonFlipCfg = EngineConfig(minimumConfidencePercent: 70.0, minimumRiskReward: 1.2, isOrderFlowEnabled: false)
        nonFlipCfg.enabledStrategies = Set(StrategyID.allCases)
        let nonFlipTrap = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: invertedLastCandles, htfBias: .long, ict: emptyICT, htfICT: nil,
            candlestickContributions: [], momentum: neutralMom,
            regimeAssessment: trendingRegime, traps: [nilScoreTrap],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: nonFlipCfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: nowEpoch, orderFlowSnapshot: nil, isLiveEvaluation: false
        ), "Trap with nil computedScore must use 50% conviction floor and not be silently dropped")
        XCTAssertEqual(nonFlipTrap.category, .trapAlert)
        XCTAssertEqual(nonFlipTrap.direction, .short)
        XCTAssertNotNil(nonFlipTrap.levels, "Non-flip trapAlert must synthesize trap levels when calculate() returns nil")
        XCTAssertGreaterThanOrEqual(nonFlipTrap.confidencePercent, 50.0)
        XCTAssertFalse(
            nonFlipTrap.rejectionReasons.contains("Could not anchor structural invalidation levels"),
            "Stale invalidation-level rejection must be removed once synthesizeTrapLevels succeeds"
        )
    }

    func testP0_03_ByOriginSynthesizesFallbackTrapKeyForLegacyNilTrapKeyRecords() throws {
        let triggerEpoch: TimeInterval = 1_760_004_000
        let legacyShortTrap = SignalOutcomeRecord(
            signalId: "legacy-fp-bull-trap",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            category: .trapAlert,
            direction: .short,
            predictedProbability: 0.72,
            status: .hitTP1,
            netReturnPercent: 2.0,
            rMultiple: 2.0,
            strategyIds: ["trap_liquidity_swing_sweep"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: triggerEpoch + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: triggerEpoch,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: triggerEpoch + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false,
            trapKey: nil
        )
        let legacyLongTrap = SignalOutcomeRecord(
            signalId: "legacy-fp-bear-trap",
            symbol: "ETH/USDT",
            marketClass: .crypto,
            category: .trapAlert,
            direction: .long,
            predictedProbability: 0.70,
            status: .hitSL,
            netReturnPercent: -1.0,
            rMultiple: -1.0,
            strategyIds: ["trap_liquidity_swing_sweep"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: triggerEpoch + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: triggerEpoch,
            lifecycleStatus: .resolved,
            filledAtEpochSeconds: triggerEpoch + 3_600,
            fillWindowBars: 12,
            isLegacyImmediateFill: false,
            trapKey: nil
        )

        let matchingTrapOutcomes: [TrapOutcomeSummaryItem] = [
            TrapOutcomeSummaryItem(id: "BTC/USDT|1h|BULL TRAP|\(Int(triggerEpoch))", outcome: .respected),
            TrapOutcomeSummaryItem(id: "ETH/USDT|1h|BEAR TRAP|\(Int(triggerEpoch))", outcome: .invalidated)
        ]

        let breakdown = WinRateBreakdown.byOrigin(
            records: [legacyShortTrap, legacyLongTrap],
            trapOutcomes: matchingTrapOutcomes
        )
        let trapsStat = try XCTUnwrap(breakdown.first { $0.group == .trapAlerts })
        XCTAssertEqual(trapsStat.wins, 1, "Legacy trapKey == nil short trapAlert must deduplicate against BULL TRAP TrapOutcomeSummaryItem")
        XCTAssertEqual(trapsStat.losses, 1, "Legacy trapKey == nil long trapAlert must deduplicate against BEAR TRAP TrapOutcomeSummaryItem")
        XCTAssertEqual(trapsStat.totalResolved, 2, "Zero double-counting on pre-Sprint-1 legacy trap records")
    }

    func testP0_06_WalkForwardReplaySplitLegCompoundingMatchesSameBarAndZeroPhantomBEDrawdown() {
        let base: TimeInterval = 1_760_000_400
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!

        // Build 46 deterministic warmup + trigger bars ending with a Bullish Engulfing closing at 100.0 on bar 45
        func makePrefixBars() -> [Candle] {
            var bars: [Candle] = []
            for i in 0..<44 {
                let c = 90.0 + Double(i) * 0.22
                let o = c - 0.18
                let pad = (i % 2 == 0) ? 0.42 : 0.48
                bars.append(makeBar(
                    openTime: base + Double(i) * 3_600,
                    step: 3_600,
                    open: o,
                    high: c + pad,
                    low: o - pad,
                    close: c,
                    volume: 500.0
                ))
            }
            // Bar 44: bearish pullback bar
            bars.append(makeBar(openTime: base + 44 * 3_600, step: 3_600, open: 99.45, high: 99.65, low: 98.85, close: 99.05, volume: 500.0))
            // Bar 45: strong bullish engulfing closing at exactly 100.0 (SL=98, TP1=104, TP2=108 under fixedPercent)
            bars.append(makeBar(openTime: base + 45 * 3_600, step: 3_600, open: 99.00, high: 100.10, low: 98.95, close: 100.00, volume: 650.0))
            // Bar 46: fills cleanly at open=100.0 (slippageR=0) and stays safely above SL=98.0
            bars.append(makeBar(openTime: base + 46 * 3_600, step: 3_600, open: 100.00, high: 100.30, low: 99.90, close: 100.20, volume: 500.0))
            return bars
        }

        let cfg = EngineConfig(
            minimumConfidencePercent: 52.0,
            minimumRiskReward: 1.5,
            maxStopLossPercentCryptoStocks: 3.0,
            levelCalculationMode: .fixedPercent,
            fixedStopLossPercent: 2.0,
            fixedTP1Percent: 4.0,
            fixedTP2Percent: 8.0,
            enableTP2Target: true,
            minimumAlignedStrategies: 1,
            signalCooldownSeconds: 86_400 * 30,
            enabledStrategies: [.candleBullishEngulfing],
            isOrderFlowEnabled: false
        )

        // Scenario A: Same-bar TP2 on bar 47 (expected net R = 0.5*(1.9) + 0.5*(3.9) = 2.90R -> +2.90%)
        var sameBarTP2 = makePrefixBars()
        sameBarTP2.append(makeBar(openTime: base + 47 * 3_600, step: 3_600, open: 100.20, high: 108.50, low: 100.10, close: 108.20, volume: 600.0))
        for i in 48..<52 {
            sameBarTP2.append(makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: 108.20, high: 108.30, low: 108.10, close: 108.25, volume: 500.0))
        }

        // Scenario B: Split-bar TP1 (bar 47) -> TP2 (bar 48) (must match same-bar TP2 equity identically: +2.90%, NOT +2.918%)
        var splitBarTP2 = makePrefixBars()
        splitBarTP2.append(makeBar(openTime: base + 47 * 3_600, step: 3_600, open: 100.20, high: 105.00, low: 100.10, close: 104.50, volume: 600.0))
        splitBarTP2.append(makeBar(openTime: base + 48 * 3_600, step: 3_600, open: 104.50, high: 108.50, low: 104.00, close: 108.20, volume: 600.0))
        for i in 49..<52 {
            splitBarTP2.append(makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: 108.20, high: 108.30, low: 108.10, close: 108.25, volume: 500.0))
        }

        // Scenario C: Split-bar TP1 (bar 47) -> BE (bar 48) (expected net R = 0.5*(1.9) + 0.5*(-0.1) = 0.90R -> +0.90%, maxDrawdown == 0.0%)
        var splitBarBE = makePrefixBars()
        splitBarBE.append(makeBar(openTime: base + 47 * 3_600, step: 3_600, open: 100.20, high: 105.00, low: 100.10, close: 104.50, volume: 600.0))
        splitBarBE.append(makeBar(openTime: base + 48 * 3_600, step: 3_600, open: 104.50, high: 104.60, low: 99.80, close: 100.20, volume: 600.0))
        for i in 49..<52 {
            splitBarBE.append(makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: 100.20, high: 100.30, low: 100.10, close: 100.25, volume: 500.0))
        }

        // Scenario D: Future-timestamped malformed bar (high < low) must not corrupt replayServerNow
        var withMalformedFuture = sameBarTP2
        withMalformedFuture.append(Candle(
            openTimeEpochSeconds: base + 500 * 3_600,
            closeTimeEpochSeconds: base + 501 * 3_600,
            open: 110.0, high: 100.0, low: 120.0, close: 105.0,
            volume: 500.0, isClosed: true
        ))

        let sameReport = WalkForwardReplayEngine.run(asset: btc, entryCandles: sameBarTP2, timeframe: .h1, config: cfg, warmupBars: 45, roundTripCostBps: 20.0)
        let splitTP2Report = WalkForwardReplayEngine.run(asset: btc, entryCandles: splitBarTP2, timeframe: .h1, config: cfg, warmupBars: 45, roundTripCostBps: 20.0)
        let splitBEReport = WalkForwardReplayEngine.run(asset: btc, entryCandles: splitBarBE, timeframe: .h1, config: cfg, warmupBars: 45, roundTripCostBps: 20.0)
        let malformedReport = WalkForwardReplayEngine.run(asset: btc, entryCandles: withMalformedFuture, timeframe: .h1, config: cfg, warmupBars: 45, roundTripCostBps: 20.0)

        XCTAssertEqual(sameReport.strongSignalsEmitted, 1)
        XCTAssertEqual(splitTP2Report.strongSignalsEmitted, 1)
        XCTAssertEqual(splitBEReport.strongSignalsEmitted, 1)

        XCTAssertEqual(sameReport.strategyNetReturnPercent, 2.90, accuracy: 1e-9)
        XCTAssertEqual(
            splitTP2Report.strategyNetReturnPercent,
            sameReport.strategyNetReturnPercent,
            accuracy: 1e-9,
            "Split-bar TP1 -> TP2 must anchor both legs to fill-time entryEquity and match same-bar TP2 identically"
        )
        XCTAssertEqual(splitTP2Report.maxDrawdownPercent, 0.0, accuracy: 1e-12)

        XCTAssertEqual(splitBEReport.strategyNetReturnPercent, 0.90, accuracy: 1e-9)
        XCTAssertEqual(
            splitBEReport.maxDrawdownPercent,
            0.0,
            accuracy: 1e-12,
            "Split-bar TP1 -> BE realizing net profit must produce 0.0% phantom drawdown"
        )

        XCTAssertEqual(malformedReport.barsEvaluated, sameReport.barsEvaluated)
        XCTAssertEqual(malformedReport.strategyNetReturnPercent, sameReport.strategyNetReturnPercent, accuracy: 1e-12)
    }
}
