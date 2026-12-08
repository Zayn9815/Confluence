import Foundation
import XCTest
@testable import SignalEngine

final class Phase1ExecutionIntegrityTests: XCTestCase {
    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3600,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 100.0
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: true
        )
    }

    private func makeSignal(
        id: String,
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        barOpen: TimeInterval,
        entryLow: Double,
        entryHigh: Double,
        entryMid: Double,
        stopLoss: Double,
        tp1: Double,
        tp2: Double,
        isTP2Enabled: Bool = true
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
            tier: .highConviction,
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
            recentCandles: [bar],
            dataProvider: "Fixture"
        )
    }

    // MARK: - 1.1 Dual-Layer Trap Recency Gate, Causal Reconcile Cursor & Timestamp Invariants

    func testDualLayerTrapRecencyGateAndNoInstantStoppedOutLoss() {
        let tf: Timeframe = .h1
        let base: TimeInterval = 1_760_000_000
        let eth = WatchlistDefaults.descriptor(for: "ETH/USDT")!
        let staleTrap = BehavioralTrap(
            id: "trap-stale-1",
            symbol: "ETH/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 3_000.0,
            extremePrice: 3_030.0,
            triggerBarIndex: 10,
            triggerEpochSeconds: base + tf.seconds,
            state: .active,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Sweep",
            computedScore: 72.0,
            alignedPillarCount: 3
        )

        // 1. Stale by closed-bar lag (latestClosedBar.openTime - signalBarTs > tf.seconds) -> rejected (nil)
        let lagCandles = [
            makeBar(openTime: base, step: tf.seconds, open: 3_000, high: 3_030, low: 2_985, close: 2_990),
            makeBar(openTime: base + tf.seconds, step: tf.seconds, open: 2_990, high: 2_998, low: 2_970, close: 2_980),
            makeBar(openTime: base + 2 * tf.seconds, step: tf.seconds, open: 2_980, high: 2_995, low: 2_960, close: 2_975)
        ]
        XCTAssertNil(
            SignalJournalEngine.createTrapEntry(
                from: staleTrap,
                asset: eth,
                timeframe: tf,
                candles: lagCandles,
                atr: 25.0,
                currentPrice: 2_995.0,
                now: base + 3 * tf.seconds,
                score: 72.0
            ),
            "Stale trap (>1 bar lag) must be rejected at creation"
        )

        // 2. Stale by wall-clock (now - signalBarTs > 2 * tf.seconds) even with 1-bar candle window -> rejected (nil)
        let freshBars = [
            makeBar(openTime: base, step: tf.seconds, open: 3_000, high: 3_030, low: 2_985, close: 2_990),
            makeBar(openTime: base + tf.seconds, step: tf.seconds, open: 2_990, high: 3_005, low: 2_985, close: 2_995)
        ]
        XCTAssertNil(
            SignalJournalEngine.createTrapEntry(
                from: staleTrap,
                asset: eth,
                timeframe: tf,
                candles: freshBars,
                atr: 25.0,
                currentPrice: 2_995.0,
                now: base + 2 * tf.seconds + 60,
                score: 72.0
            ),
            "Trap older than 2*timeframe.seconds must be rejected"
        )

        // 3. Fresh trap already stopped out (price above extremePrice 3030 -> beyond SL) -> rejected (nil), NEVER instant .loss
        XCTAssertNil(
            SignalJournalEngine.createTrapEntry(
                from: staleTrap,
                asset: eth,
                timeframe: tf,
                candles: freshBars,
                atr: 25.0,
                currentPrice: 3_060.0,
                now: base + tf.seconds + 10,
                score: 72.0
            ),
            "Already-stopped-out trap must return nil rather than stamping instant .loss"
        )

        // 4. Fresh valid trap inside recency & entry bounds -> created cleanly with valid timestamp invariants
        let validTrapEntry = SignalJournalEngine.createTrapEntry(
            from: staleTrap,
            asset: eth,
            timeframe: tf,
            candles: freshBars,
            atr: 25.0,
            currentPrice: 2_998.0,
            now: base + tf.seconds + 10,
            score: 72.0
        )
        XCTAssertNotNil(validTrapEntry)
        XCTAssertEqual(validTrapEntry?.score ?? 0, 72.0, accuracy: 1e-6)
        XCTAssertNil(validTrapEntry.flatMap { SignalJournalEngine.validateTimestampInvariants($0) })
    }

    func testReconcilePendingCursorDoesNotSkipFirstPostSignalBarWhenCreatedAfterClose() {
        let tf: Timeframe = .m30
        let barOpen: TimeInterval = 1_760_000_000
        // Signal bar closes at barOpen + 1800; scan captures 45s later (createdAt = barOpen + 1845)
        let createdAt = barOpen + tf.seconds + 45
        let sig = makeSignal(
            id: "sig-cursor-1",
            timeframe: tf,
            barOpen: barOpen,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 107.0
        )
        guard let pending = SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 101.0, now: createdAt) else {
            return XCTFail("Expected pending entry")
        }
        XCTAssertEqual(pending.status, .pending)

        // First post-signal bar opens at barOpen + 1800 (< createdAt 1845!) and touches entry zone [99.8, 100.2]
        let firstPostSignalBar = makeBar(openTime: barOpen + tf.seconds, step: tf.seconds, open: 100.8, high: 101.0, low: 99.9, close: 100.5)
        let secondBarTP1 = makeBar(openTime: barOpen + 2 * tf.seconds, step: tf.seconds, open: 100.5, high: 104.5, low: 100.4, close: 104.2)

        let reconciled = SignalJournalEngine.reconcile(
            entry: pending,
            againstClosedCandles: [firstPostSignalBar, secondBarTP1],
            livePrice: nil,
            now: barOpen + 3 * tf.seconds
        )
        XCTAssertEqual(reconciled.status, .winTrackingTP2, "First post-signal bar must NOT be skipped when createdAt is seconds after bar close")
        XCTAssertNotNil(reconciled.filledAt)
        XCTAssertNil(SignalJournalEngine.validateTimestampInvariants(reconciled))
    }

    func testTimestampInvariantValidationAndQuarantineDetection() {
        let base: TimeInterval = 1_760_000_000
        var inverted = TrackedJournalTrade(
            id: "bad-ts-1",
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .short,
            section: .trapAlerts,
            status: .loss,
            score: 65.0,
            signalBarTimestamp: base,
            entryZoneLow: 100.0,
            entryZoneHigh: 101.0,
            entryPrice: 100.5,
            fillPrice: 100.5,
            stopLoss: 102.0,
            target1: 97.5,
            target2: 95.0,
            currentPrice: 102.0,
            createdAt: base + 14_400, // 4h after signal bar (> 2 * 1H)
            filledAt: base + 3_600,   // filled 3h BEFORE createdAt!
            closedAt: base + 7_200    // closed 2h BEFORE createdAt!
        )
        XCTAssertNotNil(SignalJournalEngine.validateTimestampInvariants(inverted))
        XCTAssertNotNil(SignalJournalEngine.detectLookaheadQuarantineReason(inverted))

        // Quarantine excludes row from section stats and confidence calibrator
        inverted.isLookaheadQuarantined = true
        let stats = WinRateBreakdown.byJournalSection(entries: [inverted])
        let trapStat = stats.first { $0.section == .trapAlerts }
        XCTAssertEqual(trapStat?.totalResolved, 0)
        XCTAssertEqual(trapStat?.losses, 0)
    }

    // MARK: - 1.2 & 1.4 Unified 50/50 Partial-TP Parity & Canonical Reconciliation

    func testUnifiedPartialTPParityBetweenJournalAndPassiveOutcomeEvaluator() {
        let base: TimeInterval = 1_760_000_000
        let sig = makeSignal(
            id: "sig-parity-1",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            barOpen: base,
            entryLow: 99.8,
            entryHigh: 100.2,
            entryMid: 100.0,
            stopLoss: 98.0,
            tp1: 104.0,
            tp2: 107.0,
            isTP2Enabled: true
        )
        let fillBar = makeBar(openTime: base + 3600, step: 3600, open: 100.5, high: 100.8, low: 99.9, close: 100.4)
        let tp1Bar = makeBar(openTime: base + 7200, step: 3600, open: 100.4, high: 104.5, low: 100.2, close: 104.2)
        let tp2Bar = makeBar(openTime: base + 10_800, step: 3600, open: 104.2, high: 107.5, low: 104.0, close: 107.2)
        let beBar = makeBar(openTime: base + 10_800, step: 3600, open: 104.2, high: 104.5, low: 99.5, close: 100.0)

        guard let pending = SignalJournalEngine.createEntry(from: sig, section: .strongSignals, currentPrice: 100.8, now: base + 3600) else {
            return XCTFail("Expected pending entry")
        }

        // Case A: Informational TP2 touch -> Journal & PassiveOutcomeEvaluator MUST both book 100% TP1 Net R (1.925R)
        let journalTP2 = SignalJournalEngine.reconcile(entry: pending, againstClosedCandles: [fillBar, tp1Bar, tp2Bar], livePrice: nil, now: base + 14_400)
        let passiveTP2 = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [fillBar, tp1Bar, tp2Bar])
        XCTAssertEqual(journalTP2.status, .winTP2)
        XCTAssertEqual(passiveTP2.status, .hitTP2)
        XCTAssertEqual(journalTP2.realizedR ?? 0, passiveTP2.rMultiple, accuracy: 1e-6)
        XCTAssertEqual(journalTP2.realizedR ?? 0, 1.925, accuracy: 1e-6)

        // Case B: TP1 hit then BE pullback -> Journal & PassiveOutcomeEvaluator MUST both book full 100% TP1 Net R (1.925R)
        let journalTP1 = SignalJournalEngine.reconcile(entry: pending, againstClosedCandles: [fillBar, tp1Bar, beBar], livePrice: nil, now: base + 14_400)
        let passiveTP1 = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [fillBar, tp1Bar, beBar])
        XCTAssertEqual(journalTP1.status, .winTP1)
        XCTAssertEqual(passiveTP1.status, .hitTP1)
        XCTAssertEqual(journalTP1.realizedR ?? 0, passiveTP1.rMultiple, accuracy: 1e-6)
        XCTAssertEqual(journalTP1.realizedR ?? 0, 1.925, accuracy: 1e-6)

        // Case C: Canonical reconciliation credits .winTrackingTP2 (active TP1 hit) into calibration summary
        let journalTracking = SignalJournalEngine.reconcile(entry: pending, againstClosedCandles: [fillBar, tp1Bar], livePrice: nil, now: base + 10_800)
        XCTAssertEqual(journalTracking.status, .winTrackingTP2)
        let pendingPassive = PassiveOutcomeEvaluator.evaluate(signal: sig, subsequentClosedCandles: [fillBar]) // still .open
        XCTAssertEqual(pendingPassive.status, .open)

        let reconciled = PassiveOutcomeEvaluator.reconcileWithJournal(records: [pendingPassive], journalEntries: [journalTracking])
        XCTAssertEqual(reconciled.first?.status, .hitTP1, "Canonical reconciliation must credit .winTrackingTP2 TP1 hits")

        let trapStats = TrapAccuracyStats(respectedCount: 3, invalidatedCount: 1, backfilledExcludedCount: 5)
        let summary = PassiveOutcomeEvaluator.summarize(records: reconciled, trapStats: trapStats, filter: .headlineFixed)
        XCTAssertEqual(summary.resolvedSignals, 1)
        XCTAssertEqual(summary.tp1Hits, 1)
        XCTAssertEqual(summary.trapAccuracy ?? 0, 0.75, accuracy: 1e-6)
        XCTAssertEqual(summary.trapRespectedCount, 3)
        XCTAssertEqual(summary.trapInvalidatedCount, 1)
        XCTAssertEqual(summary.trapBackfilledExcludedCount, 5)
    }

    // MARK: - 1.5 Friction-Aware Micro-SL Floor & Intraday TP Caps

    func testFrictionAwareMicroSLFloorAndIntradayTPCaps() {
        // USD/JPY tight range (ATR = 0.015 on 155.0 -> 0.0096% risk without floor)
        let base: TimeInterval = 1_760_000_000
        let jpyBars = (0..<25).map { i in
            makeBar(openTime: base + Double(i) * 900, step: 900, open: 155.00, high: 155.015, low: 154.985, close: 155.005, volume: nil)
        }
        let ict = ICTAnalysis(
            swings: [
                SwingPivot(index: 18, confirmedAtIndex: 20, price: 154.98, isHigh: false),
                SwingPivot(index: 20, confirmedAtIndex: 22, price: 155.02, isHigh: true)
            ],
            structureBreaks: [],
            fvgs: [],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .long,
            equilibriumPrice: 155.00,
            dealingRangeHigh: 155.02,
            dealingRangeLow: 154.98,
            dealingZone: .discount,
            contributions: []
        )
        let levels = TradeLevelCalculator.calculate(
            direction: .long,
            candles: jpyBars,
            ict: ict,
            htfICT: nil,
            atr: 0.015,
            minimumRiskReward: 1.5,
            enableTP2Target: true,
            timeframe: .m15,
            marketClass: .forex
        )
        XCTAssertNotNil(levels)
        if let lv = levels {
            // Forex defaultRoundTripCostBps = 6 bps (0.06%). Floor = 8 * 0.06% = 0.48% -> costR <= 0.125R!
            let costR = EntryFillPolicy.roundTripCostR(entryPrice: lv.entryMid, stopLoss: lv.stopLoss, roundTripCostBps: MarketClass.forex.defaultRoundTripCostBps)
            XCTAssertLessThanOrEqual(costR, 0.126, "Friction-aware SL floor must cap round-trip friction <= 0.125R")
            // Intraday 15m TP1 cap <= max(minRR, 2.25), TP2 cap <= max(minRR * 1.5, 3.25)
            XCTAssertLessThanOrEqual(lv.riskRewardRatio, 2.25 + 1e-6)
            XCTAssertLessThanOrEqual(lv.tp2RiskRewardRatio, 3.25 + 1e-6)
        }
    }

    // MARK: - 1.6 Asset-Class Killzones, Macro 4h/2h TTL, Crisis Veto & Crypto OrderFlow Veto

    func testAssetClassKillzonesAndResilientDecoding() throws {
        // 2026-07-15 14:00 UTC = 10:00 ET (EDT, UTC-4) -> US Equities NY Open (09:30–11:00 ET)
        let nyOpenEpoch = ISO8601DateFormatter().date(from: "2026-07-15T14:00:00Z")!.timeIntervalSince1970
        XCTAssertEqual(SessionCalendar.killzone(for: .stocks, at: nyOpenEpoch), .nyOpen)
        XCTAssertEqual(SessionCalendar.killzone(for: .indices, at: nyOpenEpoch), .nyOpen)

        // 2026-07-15 16:30 UTC = 12:30 ET -> US Lunch (12:00–13:30 ET)
        let usLunchEpoch = ISO8601DateFormatter().date(from: "2026-07-15T16:30:00Z")!.timeIntervalSince1970
        XCTAssertEqual(SessionCalendar.killzone(for: .stocks, at: usLunchEpoch), .usLunch)

        // 2026-07-15 18:30 UTC = 14:30 ET -> US RTH
        let usRthEpoch = ISO8601DateFormatter().date(from: "2026-07-15T18:30:00Z")!.timeIntervalSince1970
        XCTAssertEqual(SessionCalendar.killzone(for: .stocks, at: usRthEpoch), .usRTH)

        // Crypto 8h funding window: 00:00 UTC +/- 60m -> .cryptoFunding
        let fundingEpoch = ISO8601DateFormatter().date(from: "2026-07-15T00:25:00Z")!.timeIntervalSince1970
        XCTAssertEqual(SessionCalendar.killzone(for: .crypto, at: fundingEpoch), .cryptoFunding)

        // Resilient decoding of unknown KillzoneSession raw value -> .offSession
        let decoded = try JSONDecoder().decode(KillzoneSession.self, from: Data("\"futureSession\"".utf8))
        XCTAssertEqual(decoded, .offSession)
    }

    func testMacroSurpriseStrictTTL() {
        let releaseEpoch: TimeInterval = 1_760_000_000
        let cpi = EconomicEvent(
            semanticKey: "US|cpi|1",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 3.4,
            forecast: 3.0,
            previous: 2.9
        )
        // 1h after CPI release (< 2h TTL) -> valid surprise
        XCTAssertNotNil(MacroSurpriseEngine.evaluateSurprise(event: cpi, nowEpochSeconds: releaseEpoch + 3600))
        // 2.5h after CPI release (> 2h TTL for CPI/NFP/CentralBankRate) -> expired (nil)
        XCTAssertNil(MacroSurpriseEngine.evaluateSurprise(event: cpi, nowEpochSeconds: releaseEpoch + 9000))

        let gdp = EconomicEvent(
            semanticKey: "US|gdp|1",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US GDP q/q",
            canonicalIndicator: .gdp,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 3.2,
            forecast: 2.5,
            previous: 2.4
        )
        // 3h after GDP (< 4h TTL) -> valid; 4.5h after GDP (> 4h TTL) -> expired
        XCTAssertNotNil(MacroSurpriseEngine.evaluateSurprise(event: gdp, nowEpochSeconds: releaseEpoch + 10_800))
        XCTAssertNil(MacroSurpriseEngine.evaluateSurprise(event: gdp, nowEpochSeconds: releaseEpoch + 16_200))
    }

    func testCrisisRegimeHardCircuitBreakerAndCryptoOrderFlowConflictVeto() {
        let base: TimeInterval = 1_760_000_000
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let candles = (0..<30).map { i in
            let p = 60_000.0 + Double(i) * 120.0
            return makeBar(openTime: base + Double(i) * 3600, step: 3600, open: p - 60, high: p + 140, low: p - 120, close: p + 80, volume: 500)
        }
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
                StrategyContribution(id: "ict_bos", name: "BOS", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.62, detail: "BOS"),
                StrategyContribution(id: "ict_fvg", name: "FVG", group: .ictSmc, direction: .long, weight: 1.1, historicalWinRate: 0.61, detail: "FVG")
            ]
        )
        let candleContribs = [
            StrategyContribution(id: "candle_bullish_engulfing", name: "Bullish Engulfing", group: .candlestick, direction: .long, weight: 1.1, historicalWinRate: 0.60, detail: "Engulfing")
        ]
        let momentum = TrendMomentumSnapshot(
            ema20: 63_000, ema50: 62_400, ema200: 60_800,
            rsi14: 58, atr14: 350,
            rvol: 1.8,
            htfTrendDirection: .long,
            contributions: [
                StrategyContribution(id: "momentum_ema_pullback", name: "EMA Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.59, detail: "EMA"),
                StrategyContribution(id: "momentum_rvol", name: "RVOL", group: .trendMomentum, direction: .long, weight: 0.9, historicalWinRate: 0.58, detail: "RVOL")
            ]
        )
        let trendingRegime = RegimeAssessment(regime: .trending, riskState: .safe, atrPercent: 0.55, atrZScore: 0.2, efficiencyRatio: 0.72, rollingDrawdownPercent: 1.0, summary: "Trending")
        let crisisRegime = RegimeAssessment(regime: .crisis, riskState: .reduce, atrPercent: 3.5, atrZScore: 3.2, efficiencyRatio: 0.25, rollingDrawdownPercent: 12.0, summary: "Crisis")
        var cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.2, isOrderFlowEnabled: true)
        cfg.enabledStrategies = Set(StrategyID.allCases)

        // 1. In .trending with neutral/nil order flow (zero penalty) -> .strongSignal
        let strongSig = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: trendingRegime, traps: [],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: base + 30 * 3600,
            orderFlowSnapshot: nil, isLiveEvaluation: true
        )
        XCTAssertEqual(strongSig?.category, .strongSignal)

        // 2. In .crisis -> HARD circuit breaker forces .weakSignal (never .strongSignal)
        let crisisSig = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: crisisRegime, traps: [],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: base + 30 * 3600,
            orderFlowSnapshot: nil, isLiveEvaluation: true
        )
        XCTAssertEqual(crisisSig?.category, .weakSignal, "Crisis regime MUST veto strong signals to .weakSignal")

        // 3. Crypto live strong order-flow conflict -> HARD veto to .weakSignal
        let sellTrades = (0..<20).map { i in
            OrderFlowTrade(
                price: 63_480.0 - Double(i) * 2.0,
                quantity: 12.0,
                isBuyerMaker: true, // aggressive market SELL
                timestampEpochSeconds: base + 30 * 3600 - Double(20 - i)
            )
        }
        let conflictingOF = OrderFlowSnapshot(
            timestampEpochSeconds: base + 30 * 3600,
            venue: "Binance",
            isLiveWebSocket: true,
            midPrice: 63_500,
            bestBid: 63_495,
            bestAsk: 63_505,
            spreadBps: 1.5,
            bids: [
                OrderBookLevel(price: 63_495, quantity: 2.0),
                OrderBookLevel(price: 63_480, quantity: 2.0),
                OrderBookLevel(price: 63_460, quantity: 2.0)
            ],
            asks: [
                OrderBookLevel(price: 63_505, quantity: 120.0),
                OrderBookLevel(price: 63_550, quantity: 240.0),
                OrderBookLevel(price: 63_650, quantity: 300.0)
            ],
            recentTrades: sellTrades,
            recentLiquidations: [],
            confirmedWallPrices: [63_550, 63_650]
        )
        let vetoedOF = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: candles, htfBias: .long, ict: ict, htfICT: nil,
            candlestickContributions: candleContribs, momentum: momentum,
            regimeAssessment: trendingRegime, traps: [],
            positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "Fixture", isMarketClosed: false,
            nowEpochSeconds: base + 30 * 3600,
            orderFlowSnapshot: conflictingOF, isLiveEvaluation: true
        )
        XCTAssertEqual(vetoedOF?.category, .weakSignal, "Strong conflicting live crypto Order Flow MUST veto to .weakSignal")
    }

    func testWalkForwardReplayRunsCleanlyAcrossCryptoForexAndStocksWithoutStarvingStocks() {
        let base: TimeInterval = 1_760_000_000
        func makeTrendingSeries(startPrice: Double, stepPrice: Double, withVolume: Bool) -> [Candle] {
            var bars: [Candle] = []
            var price = startPrice
            for i in 0..<90 {
                let mod = i % 10
                let delta = (mod == 4 || mod == 5) ? -stepPrice * 0.65 : stepPrice
                let o = price
                let c = max(1.0, price + delta)
                let h = max(o, c) + stepPrice * 0.45
                let l = min(o, c) - stepPrice * 0.45
                let vol: Double? = withVolume ? (mod == 6 ? 900.0 : 400.0) : nil
                bars.append(makeBar(openTime: base + Double(i) * 3600, step: 3600, open: o, high: h, low: l, close: c, volume: vol))
                price = c
            }
            return bars
        }

        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let eur = WatchlistDefaults.descriptor(for: "EUR/USD")!
        let aapl = WatchlistDefaults.descriptor(for: "AAPL")!

        let cfg = EngineConfig(minimumConfidencePercent: 55.0, minimumRiskReward: 1.3)
        let btcReport = WalkForwardReplayEngine.run(asset: btc, entryCandles: makeTrendingSeries(startPrice: 60_000, stepPrice: 220, withVolume: true), timeframe: .h1, config: cfg)
        let eurReport = WalkForwardReplayEngine.run(asset: eur, entryCandles: makeTrendingSeries(startPrice: 1.0800, stepPrice: 0.0018, withVolume: false), timeframe: .h1, config: cfg)
        let aaplReport = WalkForwardReplayEngine.run(asset: aapl, entryCandles: makeTrendingSeries(startPrice: 210.0, stepPrice: 1.15, withVolume: true), timeframe: .h1, config: cfg)

        XCTAssertGreaterThan(btcReport.barsEvaluated, 0)
        XCTAssertGreaterThan(eurReport.barsEvaluated, 0)
        XCTAssertGreaterThan(aaplReport.barsEvaluated, 0)
        XCTAssertGreaterThanOrEqual(aaplReport.strongSignalsEmitted + btcReport.strongSignalsEmitted + eurReport.strongSignalsEmitted, 1)
    }

    func testOptInChopAndShockGatesDefaultOffAndRuleCostScorecardMeasuresEdge() {
        // 1. New skeptic gates MUST default to OFF
        let defaultCfg = EngineConfig()
        XCTAssertFalse(defaultCfg.enableChopFreeze)
        XCTAssertFalse(defaultCfg.enableShockCooldown)

        // 2. VetoRuleID inference maps deterministic filter strings accurately
        XCTAssertEqual(VetoRuleID.infer(fromReason: "Chop freeze active (mean-reverting range regime)"), .chopFreeze)
        XCTAssertEqual(VetoRuleID.infer(fromReason: "Volatility shock cooldown active (elevated ATR expansion)"), .shockCooldown)
        XCTAssertEqual(VetoRuleID.infer(fromReason: "Order Flow conflict veto: Strong opposing flow"), .orderFlowConflict)
        XCTAssertEqual(VetoRuleID.infer(fromReason: "Pre-News Volatility Shield active (CPI in 8m)"), .preNewsWindow)

        // 3. RuleCostScorecard measures positive netRSaved when blocking net losers, negative when blocking net winners
        let now: TimeInterval = 1_760_000_000
        func makeShadow(id: String, reason: String, status: JournalTradeStatus, r: Double) -> TrackedJournalTrade {
            TrackedJournalTrade(
                id: id,
                symbol: "BTC/USDT",
                assetClass: .crypto,
                timeframe: .h1,
                direction: .long,
                section: .weakAndFiltered,
                status: status,
                score: 76,
                signalBarTimestamp: now - 7_200,
                entryZoneLow: 99.5,
                entryZoneHigh: 100.5,
                entryPrice: 100,
                fillPrice: 100,
                stopLoss: 98,
                target1: 104,
                target2: 106,
                isTP2Enabled: false,
                currentPrice: status == .loss ? 98 : 104,
                realizedR: r,
                isWinLocked: status == .winTP1,
                createdAt: now - 7_200,
                filledAt: now - 7_200,
                closedAt: now - 3_600,
                filterReason: reason
            )
        }
        let entries: [TrackedJournalTrade] = [
            // Chop freeze blocked 4 losers (-1R each) & 1 winner (+2R) -> saved +2.0R ("Saving Edge")
            makeShadow(id: "c1", reason: "Chop freeze active (mean-reverting range regime)", status: .loss, r: -1.0),
            makeShadow(id: "c2", reason: "Chop freeze active (mean-reverting range regime)", status: .loss, r: -1.0),
            makeShadow(id: "c3", reason: "Chop freeze active (mean-reverting range regime)", status: .loss, r: -1.0),
            makeShadow(id: "c4", reason: "Chop freeze active (mean-reverting range regime)", status: .loss, r: -1.0),
            makeShadow(id: "c5", reason: "Chop freeze active (mean-reverting range regime)", status: .winTP1, r: 2.0),
            // Shock cooldown blocked 3 winners (+2R each) & 2 losers (-1R each) -> cost -4.0R ("Costing Edge")
            makeShadow(id: "s1", reason: "Volatility shock cooldown active (elevated ATR expansion)", status: .winTP1, r: 2.0),
            makeShadow(id: "s2", reason: "Volatility shock cooldown active (elevated ATR expansion)", status: .winTP1, r: 2.0),
            makeShadow(id: "s3", reason: "Volatility shock cooldown active (elevated ATR expansion)", status: .winTP1, r: 2.0),
            makeShadow(id: "s4", reason: "Volatility shock cooldown active (elevated ATR expansion)", status: .loss, r: -1.0),
            makeShadow(id: "s5", reason: "Volatility shock cooldown active (elevated ATR expansion)", status: .loss, r: -1.0)
        ]

        let scorecard = RuleCostScorecard.build(from: entries)
        XCTAssertEqual(scorecard.totalShadowEvaluated, 10)
        let chopRow = scorecard.rows.first { $0.rule == .chopFreeze }
        let shockRow = scorecard.rows.first { $0.rule == .shockCooldown }
        XCTAssertEqual(chopRow?.blockedLosers, 4)
        XCTAssertEqual(chopRow?.blockedWinners, 1)
        XCTAssertEqual(chopRow?.netRSaved ?? 0, 2.0, accuracy: 1e-6)
        XCTAssertEqual(chopRow?.verdictLabel, "Saving Edge")

        XCTAssertEqual(shockRow?.blockedWinners, 3)
        XCTAssertEqual(shockRow?.blockedLosers, 2)
        XCTAssertEqual(shockRow?.netRSaved ?? 0, -4.0, accuracy: 1e-6)
        XCTAssertEqual(shockRow?.verdictLabel, "Costing Edge")
    }

    func testTakenTradeStatsComputesPersonalMetricsAndSoftTakenOnlyStreakAdvisory() {
        let base: TimeInterval = 1_760_000_000
        func makeTrade(id: String, status: JournalTradeStatus, r: Double, closedOffset: TimeInterval) -> TrackedJournalTrade {
            TrackedJournalTrade(
                id: id,
                symbol: "BTC/USDT",
                assetClass: .crypto,
                timeframe: .h1,
                direction: .long,
                section: .strongSignals,
                status: status,
                score: 82,
                signalBarTimestamp: base + closedOffset - 3_600,
                entryZoneLow: 99.5,
                entryZoneHigh: 100.5,
                entryPrice: 100,
                fillPrice: 100,
                stopLoss: 98,
                target1: 104,
                target2: 106,
                isTP2Enabled: false,
                currentPrice: status == .loss ? 98 : 104,
                realizedR: r,
                isWinLocked: status == .winTP1,
                createdAt: base + closedOffset - 3_600,
                filledAt: base + closedOffset - 3_600,
                closedAt: base + closedOffset
            )
        }
        // Taken: +2.0R win, -1.0R loss, -1.0R loss -> WR 33.3%, AvgR 0.0, Peak +2.0 -> Trough 0.0 => Drawdown 2.0R, 2 consecutive losses
        // Untaken: 3 consecutive losses that MUST NOT affect TakenTradeStats or streak advisory!
        let trades = [
            makeTrade(id: "taken-1", status: .winTP1, r: 2.0, closedOffset: 3_600),
            makeTrade(id: "untaken-1", status: .loss, r: -1.0, closedOffset: 7_200),
            makeTrade(id: "taken-2", status: .loss, r: -1.0, closedOffset: 10_800),
            makeTrade(id: "untaken-2", status: .loss, r: -1.0, closedOffset: 14_400),
            makeTrade(id: "taken-3", status: .loss, r: -1.0, closedOffset: 18_000),
            makeTrade(id: "untaken-3", status: .loss, r: -1.0, closedOffset: 21_600)
        ]

        let stats = TakenTradeStats.compute(entries: trades, takenKeys: ["taken-1", "taken-2", "taken-3"])
        XCTAssertEqual(stats.totalTaken, 3)
        XCTAssertEqual(stats.resolvedTaken, 3)
        XCTAssertEqual(stats.wins, 1)
        XCTAssertEqual(stats.losses, 2)
        XCTAssertEqual(stats.winRate, 1.0 / 3.0, accuracy: 1e-6)
        XCTAssertEqual(stats.avgR, 0.0, accuracy: 1e-6)
        XCTAssertEqual(stats.maxDrawdownR, 2.0, accuracy: 1e-6)
        XCTAssertEqual(stats.consecutiveTakenLosses, 2, "Only taken losses count toward streak")
        XCTAssertNotNil(stats.softStreakAdvisory)

        // When user only took the winner, untaken losses must produce ZERO streak advisory
        let winOnlyStats = TakenTradeStats.compute(entries: trades, takenKeys: ["taken-1"])
        XCTAssertEqual(winOnlyStats.consecutiveTakenLosses, 0)
        XCTAssertNil(winOnlyStats.softStreakAdvisory)
    }

    func testSignalBackfireAnalyzerExtractsRealRiskWarningsWithoutMutatingGates() {
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "OKX Funding",
            whatHappened: "Aligned structure",
            beginnerPsychology: "Chasing",
            proPsychology: "Accumulating",
            behavioralBadges: [],
            evidence: [],
            macroPositioningDirection: .short,
            macroPositioningLabel: "Weekly COT net short",
            macroAlignsWithSetup: false
        )
        let levels = TradeLevels(
            entryLow: 99.5, entryHigh: 100.5, entryMid: 100.0,
            stopLoss: 97.2, tp1: 106.0, tp2: 109.0,
            riskPercent: 2.8, reward1Percent: 6.0, reward2Percent: 9.0,
            riskRewardRatio: 2.14, tp2RiskRewardRatio: 3.21, isTP2Enabled: false
        )
        let sig = TradeSignal(
            id: "bf-1",
            fingerprint: "bf-1",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 79,
            regime: .highVol,
            riskState: .nearLimit,
            killzone: .offSession,
            htfBias: .short,
            generatedAtEpochSeconds: 1_760_000_000,
            barCloseEpochSeconds: 1_760_000_000,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            preNewsBadge: "US CPI in 25m",
            dataProvider: "Binance Vision"
        )
        let report = SignalBackfireAnalyzer.build(
            for: sig,
            aiCounterCaseOverride: "Overhead daily supply sits directly below TP1."
        )
        let ids = Set(report.warnings.map(\.id))
        XCTAssertTrue(ids.contains("counter_htf"))
        XCTAssertTrue(ids.contains("high_vol_regime"))
        XCTAssertTrue(ids.contains("thin_session"))
        XCTAssertTrue(ids.contains("macro_divergence"))
        XCTAssertTrue(ids.contains("pre_news"))
        XCTAssertTrue(ids.contains("wide_stop"))
        XCTAssertTrue(ids.contains("risk_state"))
        XCTAssertEqual(report.aiCounterCase, "Overhead daily supply sits directly below TP1.")
        // Strictly display-only: signal category and score remain untouched
        XCTAssertEqual(sig.category, .strongSignal)
        XCTAssertEqual(sig.confidencePercent, 79)
    }
}
