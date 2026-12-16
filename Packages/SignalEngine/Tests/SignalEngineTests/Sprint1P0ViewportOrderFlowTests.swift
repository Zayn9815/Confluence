import Foundation
import XCTest
@testable import SignalEngine

final class Sprint1P0ViewportOrderFlowTests: XCTestCase {

    // MARK: - Helpers

    private func makeCandles(
        count: Int,
        startPrice: Double = 100.0,
        stepSeconds: TimeInterval = 3_600,
        baseEpoch: TimeInterval = 1_760_000_000,
        volume: Double? = 500.0
    ) -> [Candle] {
        var bars: [Candle] = []
        bars.reserveCapacity(count)
        var price = startPrice
        for i in 0..<count {
            let open = price
            let wave = sin(Double(i) * 0.35) * 0.9 + 0.15
            let close = max(1.0, open + wave)
            let high = max(open, close) + 0.65
            let low = max(0.5, min(open, close) - 0.60)
            bars.append(
                Candle(
                    openTimeEpochSeconds: baseEpoch + Double(i) * stepSeconds,
                    closeTimeEpochSeconds: baseEpoch + Double(i + 1) * stepSeconds,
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
        return bars
    }

    private func makePsychology() -> PsychologyReport {
        PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: PositioningProvenance.okxFundingOI.rawValue,
            whatHappened: "Institutions accumulated after sweeping local stop liquidity.",
            beginnerPsychology: "Retail chased the breakdown.",
            proPsychology: "Smart money absorbed passive sell orders.",
            behavioralBadges: ["Sweep & Reclaim"],
            evidence: [
                BehavioralEvidence(
                    badge: "OKX Flow",
                    fact: "Funding dipped negative while open interest expanded +4.5%.",
                    proBias: .long,
                    retailBias: .short
                )
            ]
        )
    }

    private func makeAllStrategySignal(candles: [Candle]) -> TradeSignal {
        let last = candles.last!
        let lv = TradeLevels(
            entryLow: last.close - 0.4,
            entryHigh: last.close + 0.2,
            entryMid: last.close - 0.1,
            stopLoss: last.close - 2.0,
            tp1: last.close + 4.0,
            tp2: last.close + 6.5,
            riskPercent: 1.8,
            reward1Percent: 3.6,
            reward2Percent: 5.9,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.25,
            isTP2Enabled: true
        )

        let traps: [BehavioralTrap] = [
            BehavioralTrap(
                id: "trap-osler",
                symbol: "BTC/USDT",
                direction: .bearTrap,
                triggerKind: .oslerRoundNumberSweep,
                level: last.close - 0.5,
                extremePrice: last.low,
                triggerBarIndex: candles.count - 1,
                triggerEpochSeconds: last.closeTimeEpochSeconds,
                state: .trigger,
                expiresAtEpochSeconds: last.closeTimeEpochSeconds + 48 * 3_600,
                pierceATRMultiple: 0.6,
                rvolMultiple: 1.9,
                detail: "Round-number bear trap"
            ),
            BehavioralTrap(
                id: "trap-news",
                symbol: "BTC/USDT",
                direction: .bearTrap,
                triggerKind: .postNewsWhipsawTrap,
                level: last.close - 0.4,
                extremePrice: last.low,
                triggerBarIndex: candles.count - 1,
                triggerEpochSeconds: last.closeTimeEpochSeconds,
                state: .active,
                expiresAtEpochSeconds: last.closeTimeEpochSeconds + 48 * 3_600,
                pierceATRMultiple: 0.7,
                rvolMultiple: 2.2,
                detail: "Post-news whipsaw trap"
            ),
            BehavioralTrap(
                id: "trap-swing",
                symbol: "BTC/USDT",
                direction: .bearTrap,
                triggerKind: .liquiditySwingSweep,
                level: last.close - 0.6,
                extremePrice: last.low,
                triggerBarIndex: candles.count - 1,
                triggerEpochSeconds: last.closeTimeEpochSeconds,
                state: .active,
                expiresAtEpochSeconds: last.closeTimeEpochSeconds + 48 * 3_600,
                pierceATRMultiple: 0.55,
                rvolMultiple: 1.7,
                detail: "Liquidity swing sweep trap"
            ),
            BehavioralTrap(
                id: "trap-fomo",
                symbol: "BTC/USDT",
                direction: .bullTrap,
                triggerKind: .attentionFOMOSpike,
                level: last.close + 0.5,
                extremePrice: last.high,
                triggerBarIndex: candles.count - 1,
                triggerEpochSeconds: last.closeTimeEpochSeconds,
                state: .trigger,
                expiresAtEpochSeconds: last.closeTimeEpochSeconds + 48 * 3_600,
                pierceATRMultiple: 0.8,
                rvolMultiple: 2.4,
                detail: "Crowd FOMO spike trap"
            )
        ]

        let contributions: [StrategyContribution] = StrategyID.allCases.map { sid in
            let dir: TradeDirection
            switch sid {
            case .ictPremiumEq, .candleShootingStar, .candleBearishEngulfing, .trapAttentionFomo:
                dir = .short
            default:
                dir = .long
            }
            return StrategyContribution(
                id: sid.rawValue,
                name: sid.displayName,
                group: sid.group,
                direction: dir,
                weight: 1.0,
                historicalWinRate: 0.58,
                detail: "Fired \(sid.displayName)"
            )
        }

        return TradeSignal(
            id: "sig-p017-all24",
            fingerprint: "sig-p017-all24",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .aPlusInstitutional,
            confidencePercent: 85.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: last.closeTimeEpochSeconds + 5,
            barCloseEpochSeconds: last.closeTimeEpochSeconds,
            levels: lv,
            alignedStrategies: contributions,
            rejectionReasons: [],
            psychologyReport: makePsychology(),
            postNewsCatalystBadge: "US CPI Cool",
            overlays: ChartOverlayData(
                zones: [],
                traps: traps,
                structureEvents: [],
                equilibriumPrice: last.close * 0.99,
                ema20: last.close * 0.995,
                ema50: last.close * 0.985,
                ema200: last.close * 0.96
            ),
            recentCandles: Array(candles.suffix(48)),
            dataProvider: "Binance Vision"
        )
    }

    // MARK: - P0-17: Empty-Candle Y-Axis Bounds & All 24 Strategy Focus Ranges

    func testComputeAutoFitEmptyCandlesWithoutSetupLevelsProducesFiniteValidBounds() {
        // Case A: Empty candles, includeSetupLevels == false, overlay with NO levels (pure blank frame)
        let blankOverlay = ChartSignalOverlayModel(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1
        )
        let blankResult = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: [],
            includeSetupLevels: false,
            overlayModel: blankOverlay
        )
        XCTAssertTrue(blankResult.lowBound.isFinite, "lowBound must be finite on empty candles")
        XCTAssertTrue(blankResult.highBound.isFinite, "highBound must be finite on empty candles")
        XCTAssertGreaterThan(blankResult.lowBound, 0.0)
        XCTAssertLessThan(blankResult.lowBound, blankResult.highBound, "Bounds must never invert")
        XCTAssertLessThan(blankResult.highBound, 1e100, "Must never produce +/-1.8e308 Double.greatestFiniteMagnitude bounds")
        XCTAssertEqual(blankResult.lowBound, 0.9878, accuracy: 0.05)
        XCTAssertEqual(blankResult.highBound, 1.0122, accuracy: 0.05)

        // Case B: Empty candles, includeSetupLevels == false, overlay carries entryPrice
        let entryOverlay = ChartSignalOverlayModel(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            entryPrice: 62_500.0,
            stopLoss: 61_500.0,
            takeProfit1: 64_500.0
        )
        let entryFallback = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: [],
            includeSetupLevels: false,
            overlayModel: entryOverlay
        )
        XCTAssertTrue(entryFallback.lowBound.isFinite && entryFallback.highBound.isFinite)
        XCTAssertLessThan(entryFallback.lowBound, 62_500.0)
        XCTAssertGreaterThan(entryFallback.highBound, 62_500.0)
        XCTAssertLessThan(entryFallback.highBound - entryFallback.lowBound, 5_000.0)

        // Case C: Corrupted candles (NaN / inverted low > high) with includeSetupLevels == false
        let badCandles = [
            Candle(
                openTimeEpochSeconds: 1_760_000_000,
                closeTimeEpochSeconds: 1_760_003_600,
                open: .nan,
                high: .nan,
                low: .nan,
                close: .nan,
                volume: nil,
                isClosed: true
            ),
            Candle(
                openTimeEpochSeconds: 1_760_003_600,
                closeTimeEpochSeconds: 1_760_007_200,
                open: 100.0,
                high: 90.0, // inverted high < low
                low: 110.0,
                close: 95.0,
                volume: nil,
                isClosed: true
            )
        ]
        let badResult = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: badCandles,
            includeSetupLevels: false,
            overlayModel: blankOverlay
        )
        XCTAssertTrue(badResult.lowBound.isFinite && badResult.highBound.isFinite)
        XCTAssertGreaterThan(badResult.lowBound, 0.0)
        XCTAssertLessThan(badResult.lowBound, badResult.highBound)
        XCTAssertLessThan(badResult.highBound, 1e100)
    }

    func testStrategyFocusPriceRangeFiniteAndValidAcrossAll24StrategiesAndGenericFallback() throws {
        XCTAssertEqual(StrategyID.allCases.count, 24, "Expected all 24 canonical StrategyID cases")

        var bars = makeCandles(count: 45, startPrice: 100.0, volume: 300.0)
        // Shape the final two bars so engulfing / displacement / RVOL have distinct highs/lows
        let prev = bars[bars.count - 2]
        bars[bars.count - 2] = Candle(
            openTimeEpochSeconds: prev.openTimeEpochSeconds,
            closeTimeEpochSeconds: prev.closeTimeEpochSeconds,
            open: prev.open + 0.5,
            high: prev.open + 0.7,
            low: prev.open - 0.6,
            close: prev.open - 0.4,
            volume: 300.0,
            isClosed: true
        )
        let last = bars[bars.count - 1]
        bars[bars.count - 1] = Candle(
            openTimeEpochSeconds: last.openTimeEpochSeconds,
            closeTimeEpochSeconds: last.closeTimeEpochSeconds,
            open: bars[bars.count - 2].close - 0.1,
            high: bars[bars.count - 2].open + 2.4,
            low: bars[bars.count - 2].close - 0.2,
            close: bars[bars.count - 2].open + 2.1,
            volume: 1_250.0,
            isClosed: true
        )

        let signal = makeAllStrategySignal(candles: bars)
        let chips = StrategyChartEvidenceBuilder.availableChips(for: signal)
        XCTAssertEqual(chips.count, 24)

        let previouslyBrokenEmptyZoneStrategies: Set<StrategyID> = [
            .candleBullishEngulfing,
            .candleBearishEngulfing,
            .candleHammerPinbar,
            .candleShootingStar,
            .candleDisplacement,
            .momentumRvol,
            .positioningOkx,
            .positioningCot,
            .macroSurpriseCatalyst
        ]

        for sid in StrategyID.allCases {
            let chip = try XCTUnwrap(chips.first { $0.strategyID == sid }, "Missing chip for \(sid.rawValue)")
            let evidence = try XCTUnwrap(
                StrategyChartEvidenceBuilder.build(
                    chip: chip,
                    signal: signal,
                    chartCandles: bars,
                    chartTimeframe: .h1
                ),
                "Expected evidence for \(sid.rawValue)"
            )
            let focus = try XCTUnwrap(evidence.focusPriceRange, "focusPriceRange must be non-nil for \(sid.rawValue)")
            XCTAssertTrue(focus.low.isFinite, "focus.low must be finite for \(sid.rawValue)")
            XCTAssertTrue(focus.high.isFinite, "focus.high must be finite for \(sid.rawValue)")
            XCTAssertGreaterThan(focus.low, 0.0, "focus.low must be positive for \(sid.rawValue)")
            XCTAssertGreaterThan(focus.high, 0.0, "focus.high must be positive for \(sid.rawValue)")
            XCTAssertLessThanOrEqual(focus.low, focus.high, "focus.low must be <= focus.high for \(sid.rawValue)")
            XCTAssertLessThan(focus.high, 1e100, "focus.high must not be Double.greatestFiniteMagnitude for \(sid.rawValue)")

            if previouslyBrokenEmptyZoneStrategies.contains(sid) {
                XCTAssertTrue(evidence.zones.isEmpty && evidence.lines.isEmpty)
                let expectedLow = try XCTUnwrap(evidence.causalCandles.map(\.low).min())
                let expectedHigh = try XCTUnwrap(evidence.causalCandles.map(\.high).max())
                XCTAssertEqual(focus.low, expectedLow, accuracy: 1e-9, "Expected causalCandles low fallback for \(sid.rawValue)")
                XCTAssertEqual(focus.high, expectedHigh, accuracy: 1e-9, "Expected causalCandles high fallback for \(sid.rawValue)")
            }
        }

        // Verify generic fallback (unknown/legacy contribution with strategyID == nil) also produces valid causalCandles focusPriceRange
        let genericChip = StrategyChipItem(
            id: "legacy_custom_concept",
            strategyID: nil,
            shortTitle: "Legacy Concept",
            fullTitle: "Legacy Custom Concept",
            direction: .long
        )
        let genericEvidence = try XCTUnwrap(
            StrategyChartEvidenceBuilder.build(
                chip: genericChip,
                signal: signal,
                chartCandles: bars,
                chartTimeframe: .h1
            )
        )
        let genericFocus = try XCTUnwrap(genericEvidence.focusPriceRange)
        XCTAssertTrue(genericFocus.low.isFinite && genericFocus.high.isFinite)
        XCTAssertGreaterThan(genericFocus.low, 0.0)
        XCTAssertLessThanOrEqual(genericFocus.low, genericFocus.high)
        XCTAssertEqual(genericFocus.low, bars.last!.low, accuracy: 1e-9)
        XCTAssertEqual(genericFocus.high, bars.last!.high, accuracy: 1e-9)

        // Verify computeAutoFit actively evaluates one of the previously broken strategies (e.g. RVOL) and emits an off-screen notice when far from visible bars
        let rvolChip = try XCTUnwrap(chips.first { $0.strategyID == .momentumRvol })
        let rvolEvidence = try XCTUnwrap(
            StrategyChartEvidenceBuilder.build(chip: rvolChip, signal: signal, chartCandles: bars, chartTimeframe: .h1)
        )
        let rvolFocus = try XCTUnwrap(rvolEvidence.focusPriceRange)
        let distantHistoryBars = makeCandles(count: 40, startPrice: 40.0)
        let distantOverlay = ChartSignalOverlayModel(symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1)
        let autoFit = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: distantHistoryBars,
            includeSetupLevels: false,
            overlayModel: distantOverlay,
            focusedStrategyRange: rvolFocus
        )
        XCTAssertNotNil(autoFit.offScreenStrategyNotice, "Previously broken RVOL focus range must now trigger off-screen edge notice instead of being silently dropped")
        XCTAssertEqual(autoFit.offScreenStrategyNotice?.direction, .above)
    }

    func testFocusPriceRangeFallsBackToIndicatorAnchorAndRejectsNonFinitePrices() {
        let chip = StrategyChipItem(
            id: "custom_anchor_only",
            strategyID: nil,
            shortTitle: "Anchor Only",
            fullTitle: "Anchor Only",
            direction: .long
        )
        let anchorOnly = StrategyChartEvidence(
            chip: chip,
            symbol: "BTC/USDT",
            signalTimeframe: .h1,
            chartTimeframe: .h1,
            formationExplanation: "Test",
            causalCandles: [],
            invalidationPrice: nil,
            invalidationHeadline: "",
            invalidationExplanation: "",
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: "TEST",
                epochSeconds: 1_760_000_000,
                price: 105.5,
                direction: .long,
                placeAboveBar: false
            )
        )
        XCTAssertEqual(anchorOnly.focusPriceRange?.low, 105.5)
        XCTAssertEqual(anchorOnly.focusPriceRange?.high, 105.5)

        let invalidEvidence = StrategyChartEvidence(
            chip: chip,
            symbol: "BTC/USDT",
            signalTimeframe: .h1,
            chartTimeframe: .h1,
            formationExplanation: "Test",
            causalCandles: [],
            invalidationPrice: nil,
            invalidationHeadline: "",
            invalidationExplanation: "",
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: "INVALID",
                epochSeconds: 1_760_000_000,
                price: .nan,
                direction: .long,
                placeAboveBar: false
            )
        )
        XCTAssertNil(invalidEvidence.focusPriceRange)
    }

    // MARK: - P0-18: Blocking Confirmed Wall Propagation & Narrative Honesty

    func testOrderFlowBlockingWallPropagatesConfirmedWallOverUnconfirmedFlashWallLong() throws {
        let now: TimeInterval = 1_760_000_000
        let entry = 60_100.0
        let stopLoss = 59_400.0
        let tp1 = 61_200.0
        let tp2 = 62_400.0
        let unconfirmedFlashWallPrice = 60_050.0 // outside (entry, tp1) & closer to bestAsk/entry
        let confirmedBlockingWallPrice = 60_650.0 // strictly inside (entry, tp1) & confirmed >= 6s

        let bids = [
            OrderBookLevel(price: 59_995.0, quantity: 10.0),
            OrderBookLevel(price: 59_900.0, quantity: 10.0),
            OrderBookLevel(price: 59_700.0, quantity: 45.0), // confirmed bid support
            OrderBookLevel(price: 59_500.0, quantity: 10.0)
        ]
        let asks = [
            OrderBookLevel(price: 60_005.0, quantity: 10.0),
            OrderBookLevel(price: 60_020.0, quantity: 10.0),
            OrderBookLevel(price: unconfirmedFlashWallPrice, quantity: 50.0), // 5.0x median — UNCONFIRMED flash wall
            OrderBookLevel(price: 60_200.0, quantity: 10.0),
            OrderBookLevel(price: confirmedBlockingWallPrice, quantity: 65.0), // 6.5x median — CONFIRMED blocking wall
            OrderBookLevel(price: 61_000.0, quantity: 10.0)
        ]
        let trades = (0..<24).map { i in
            OrderFlowTrade(
                price: 60_000.0,
                quantity: 5.0,
                isBuyerMaker: (i % 2 == 0),
                timestampEpochSeconds: now - Double(24 - i)
            )
        }
        let snapshot = OrderFlowSnapshot(
            timestampEpochSeconds: now,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: 60_000.0,
            bestBid: 59_995.0,
            bestAsk: 60_005.0,
            spreadBps: 1.67,
            bids: bids,
            asks: asks,
            recentTrades: trades,
            confirmedWallPrices: [59_700.0, confirmedBlockingWallPrice]
        )

        let eval = OrderFlowAnalyzer.evaluate(
            snapshot: snapshot,
            marketClass: .crypto,
            isOrderFlowEnabled: true,
            isLiveEvaluation: true,
            candidateDirection: .long,
            entryPrice: entry,
            takeProfit1: tp1,
            nowEpochSeconds: now
        )

        XCTAssertTrue(eval.confirmedWallBlocksTP1)
        XCTAssertEqual(eval.alignment, .conflicting)
        XCTAssertTrue(eval.isStrongConflict)
        // Nearest ask wall is the closer unconfirmed flash wall
        XCTAssertEqual(eval.nearestAskWall?.price, unconfirmedFlashWallPrice)
        XCTAssertEqual(eval.nearestAskWall?.isConfirmed, false)
        // Blocking wall MUST carry the confirmed wall strictly inside (entry, tp1)
        XCTAssertEqual(eval.blockingWall?.price, confirmedBlockingWallPrice)
        XCTAssertEqual(eval.blockingWall?.isConfirmed, true)

        let summary = try XCTUnwrap(eval.chartSummary)
        XCTAssertEqual(summary.confirmedWallBlocksTP1, true)
        XCTAssertEqual(summary.blockingWallPrice, confirmedBlockingWallPrice)
        XCTAssertEqual(summary.askWallPrice, unconfirmedFlashWallPrice)
        XCTAssertFalse(summary.askWallConfirmed)

        let precision = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: entry)
        let narrative = OrderFlowNarrativeBuilder.build(
            summary: summary,
            direction: .long,
            entry: entry,
            stopLoss: stopLoss,
            target1: tp1,
            target2: tp2,
            precision: precision
        )

        // Hero verdict and takeaway must cite the CONFIRMED blocking wall (60650.00), NEVER the flash wall (60050.00)
        XCTAssertTrue(narrative.heroVerdict.contains("Blocking Target 1"))
        XCTAssertTrue(narrative.heroVerdict.contains("60650.00"), "Hero must show confirmed blocking wall price: \(narrative.heroVerdict)")
        XCTAssertFalse(narrative.heroVerdict.contains("60050"), "Hero must NEVER show unconfirmed flash wall price")
        XCTAssertTrue(narrative.actionableTakeaway.contains("60650.00"), "Takeaway must show confirmed blocking wall price: \(narrative.actionableTakeaway)")
        XCTAssertFalse(narrative.actionableTakeaway.contains("60050"), "Takeaway must NEVER show unconfirmed flash wall price")

        // Ask Wall card must identify the actual confirmed blocking wall consistently
        let askCard = try XCTUnwrap(narrative.wallLevelComparisons.first { $0.side == "Ask Wall" })
        XCTAssertEqual(askCard.price, confirmedBlockingWallPrice)
        XCTAssertEqual(askCard.formattedPrice, "60650.00")
        XCTAssertTrue(askCard.isConfirmed)
        XCTAssertEqual(askCard.statusBadge, "Confirmed 6s+")
        XCTAssertTrue(askCard.isBlockingTarget)
        XCTAssertTrue(askCard.levelRelation.contains("61200.00"))
        XCTAssertNil(askCard.sizeMultiple, "Must not copy unconfirmed flash wall depth onto distinct blocking wall")
        XCTAssertFalse(
            narrative.wallLevelComparisons.contains { $0.formattedPrice.contains("60050") },
            "Unconfirmed flash wall must not appear as the Ask Wall card when shadowed by a confirmed blocking wall"
        )

        // Convenience assessment overload must produce identical narrative
        let fromAssessment = OrderFlowNarrativeBuilder.build(
            assessment: eval,
            direction: .long,
            entry: entry,
            stopLoss: stopLoss,
            target1: tp1,
            target2: tp2,
            precision: precision
        )
        XCTAssertEqual(fromAssessment, narrative)
    }

    func testOrderFlowBlockingWallPropagatesConfirmedWallOverFlashWallsShort() throws {
        let now: TimeInterval = 1_760_000_000
        let entry = 59_900.0
        let stopLoss = 60_600.0
        let tp1 = 58_800.0
        let tp2 = 57_600.0
        let outerFlashBidPrice = 59_950.0 // outside (tp1, entry), closest to bestBid
        let innerFlashBidPrice = 59_750.0 // inside (tp1, entry), closer to entry, but UNCONFIRMED
        let confirmedBlockingBidPrice = 59_350.0 // strictly inside (tp1, entry) & CONFIRMED

        let bids = [
            OrderBookLevel(price: 59_995.0, quantity: 10.0),
            OrderBookLevel(price: outerFlashBidPrice, quantity: 50.0),
            OrderBookLevel(price: innerFlashBidPrice, quantity: 55.0),
            OrderBookLevel(price: 59_600.0, quantity: 10.0),
            OrderBookLevel(price: confirmedBlockingBidPrice, quantity: 70.0),
            OrderBookLevel(price: 59_100.0, quantity: 10.0),
            OrderBookLevel(price: 58_900.0, quantity: 10.0)
        ]
        let asks = [
            OrderBookLevel(price: 60_005.0, quantity: 10.0),
            OrderBookLevel(price: 60_150.0, quantity: 10.0),
            OrderBookLevel(price: 60_300.0, quantity: 45.0),
            OrderBookLevel(price: 60_500.0, quantity: 10.0)
        ]
        let trades = (0..<24).map { i in
            OrderFlowTrade(
                price: 60_000.0,
                quantity: 5.0,
                isBuyerMaker: (i % 2 == 0),
                timestampEpochSeconds: now - Double(24 - i)
            )
        }
        let snapshot = OrderFlowSnapshot(
            timestampEpochSeconds: now,
            venue: "Bybit",
            isLiveWebSocket: true,
            midPrice: 60_000.0,
            bestBid: 59_995.0,
            bestAsk: 60_005.0,
            spreadBps: 1.67,
            bids: bids,
            asks: asks,
            recentTrades: trades,
            confirmedWallPrices: [60_300.0, confirmedBlockingBidPrice]
        )

        let eval = OrderFlowAnalyzer.evaluate(
            snapshot: snapshot,
            marketClass: .crypto,
            isOrderFlowEnabled: true,
            isLiveEvaluation: true,
            candidateDirection: .short,
            entryPrice: entry,
            takeProfit1: tp1,
            nowEpochSeconds: now
        )

        XCTAssertTrue(eval.confirmedWallBlocksTP1)
        XCTAssertEqual(eval.nearestBidWall?.price, outerFlashBidPrice)
        XCTAssertEqual(eval.nearestBidWall?.isConfirmed, false)
        XCTAssertEqual(eval.blockingWall?.price, confirmedBlockingBidPrice)
        XCTAssertEqual(eval.blockingWall?.isConfirmed, true)

        let summary = try XCTUnwrap(eval.chartSummary)
        XCTAssertEqual(summary.blockingWallPrice, confirmedBlockingBidPrice)

        let precision = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: entry)
        let narrative = OrderFlowNarrativeBuilder.build(
            summary: summary,
            direction: .short,
            entry: entry,
            stopLoss: stopLoss,
            target1: tp1,
            target2: tp2,
            precision: precision
        )

        XCTAssertTrue(narrative.heroVerdict.contains("59350.00"))
        XCTAssertFalse(narrative.heroVerdict.contains("59950"))
        XCTAssertFalse(narrative.heroVerdict.contains("59750"))
        XCTAssertTrue(narrative.actionableTakeaway.contains("59350.00"))
        XCTAssertFalse(narrative.actionableTakeaway.contains("59950"))
        XCTAssertFalse(narrative.actionableTakeaway.contains("59750"))

        let bidCard = try XCTUnwrap(narrative.wallLevelComparisons.first { $0.side == "Bid Wall" })
        XCTAssertEqual(bidCard.price, confirmedBlockingBidPrice)
        XCTAssertEqual(bidCard.formattedPrice, "59350.00")
        XCTAssertTrue(bidCard.isConfirmed)
        XCTAssertEqual(bidCard.statusBadge, "Confirmed 6s+")
        XCTAssertTrue(bidCard.isBlockingTarget)
    }

    func testChartOrderFlowSummaryAndAssessmentCodableBackwardCompatibility() throws {
        // 1. Round-trip ChartOrderFlowSummary with blockingWallPrice
        let summary = ChartOrderFlowSummary(
            obiWeighted: -0.20,
            cvdRatio: 0.10,
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            bidWallPrice: 59_700.0,
            bidWallConfirmed: true,
            askWallPrice: 60_050.0,
            askWallConfirmed: false,
            spreadBps: 1.5,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 30,
            capturedAtEpochSeconds: 1_760_000_000,
            blockingWallPrice: 60_650.0
        )
        let encoded = try JSONEncoder().encode(summary)
        let decoded = try JSONDecoder().decode(ChartOrderFlowSummary.self, from: encoded)
        XCTAssertEqual(decoded.blockingWallPrice, 60_650.0)
        XCTAssertEqual(decoded, summary)

        // 2. Legacy JSON without "blockingWallPrice" must decode cleanly to nil
        var jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObj.removeValue(forKey: "blockingWallPrice")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let legacyDecoded = try JSONDecoder().decode(ChartOrderFlowSummary.self, from: legacyData)
        XCTAssertNil(legacyDecoded.blockingWallPrice)
        XCTAssertEqual(legacyDecoded.confirmedWallBlocksTP1, true)
        XCTAssertEqual(legacyDecoded.askWallPrice, 60_050.0)

        // Legacy summary with confirmedWallBlocksTP1 == true, blockingWallPrice == nil, and UNCONFIRMED askWall
        // must NEVER fabricate the unconfirmed flash wall price in hero or takeaway
        let precision = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: 60_100.0)
        let legacyNarrative = OrderFlowNarrativeBuilder.build(
            summary: legacyDecoded,
            direction: .long,
            entry: 60_100.0,
            stopLoss: 59_400.0,
            target1: 61_200.0,
            target2: 62_400.0,
            precision: precision
        )
        XCTAssertTrue(legacyNarrative.heroVerdict.contains("Blocking Target 1"))
        XCTAssertFalse(legacyNarrative.heroVerdict.contains("60050"))
        XCTAssertFalse(legacyNarrative.actionableTakeaway.contains("60050"))

        // 3. Invalid blockingWallPrice (NaN / non-positive) is sanitized to nil
        let sanitized = ChartOrderFlowSummary(
            obiWeighted: 0.0,
            cvdRatio: 0.0,
            venue: "OKX",
            isLiveStream: true,
            blockingWallPrice: -10.0
        )
        XCTAssertNil(sanitized.blockingWallPrice)

        // 4. Round-trip OrderFlowAssessment with blockingWall + legacy JSON without "blockingWall"
        let wallInfo = OrderFlowWallInfo(price: 60_650.0, distanceBps: 107.5, sizeMultipleOfMedian: 6.5, isConfirmed: true)
        let assessment = OrderFlowAssessment(
            timestampEpochSeconds: 1_760_000_000,
            venue: "OKX",
            isLiveWebSocket: true,
            spreadBps: 1.5,
            isLowLiquidity: false,
            obiWeighted: -0.20,
            micropriceBias: -0.05,
            cvdRatio: 0.10,
            tradeSampleCount: 30,
            divergence: .none,
            absorptionState: .none,
            nearestBidWall: nil,
            nearestAskWall: OrderFlowWallInfo(price: 60_050.0, distanceBps: 7.5, sizeMultipleOfMedian: 5.0, isConfirmed: false),
            longLiquidationRatio: 0.0,
            shortLiquidationRatio: 0.0,
            liquidationExhaustionDirection: .neutral,
            compositeScore: -0.15,
            alignment: .conflicting,
            confirmedWallBlocksTP1: true,
            summary: "OKX Live · Wall Blocks TP1",
            warningNote: "Confirmed Ask Wall blocks TP1 near 60650.00",
            blockingWall: wallInfo
        )
        let encodedAssessment = try JSONEncoder().encode(assessment)
        let decodedAssessment = try JSONDecoder().decode(OrderFlowAssessment.self, from: encodedAssessment)
        XCTAssertEqual(decodedAssessment.blockingWall, wallInfo)

        var assessmentJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: encodedAssessment) as? [String: Any])
        assessmentJSON.removeValue(forKey: "blockingWall")
        let legacyAssessmentData = try JSONSerialization.data(withJSONObject: assessmentJSON)
        let legacyAssessment = try JSONDecoder().decode(OrderFlowAssessment.self, from: legacyAssessmentData)
        XCTAssertNil(legacyAssessment.blockingWall)
    }

    func testLegacyConfirmedNonBlockingNearestWallOutsideEntryTP1IsNeverDisplayedAsBlocking() throws {
        let precision = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: 60_100.0)

        // 1. Long legacy summary (blockingWallPrice == nil, confirmedWallBlocksTP1 == true) with a CONFIRMED
        //    nearest ask wall at 60_050 strictly BELOW entry 60_100 (outside (60_100, 61_200)).
        let legacyLongOutside = ChartOrderFlowSummary(
            obiWeighted: -0.25,
            cvdRatio: 0.05,
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            askWallPrice: 60_050.0,
            askWallConfirmed: true,
            spreadBps: 1.5,
            askWallDistanceBps: 8.3,
            askWallSizeMultiple: 5.2,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 30,
            capturedAtEpochSeconds: 1_760_000_000,
            blockingWallPrice: nil
        )
        let longNarrative = OrderFlowNarrativeBuilder.build(
            summary: legacyLongOutside,
            direction: .long,
            entry: 60_100.0,
            stopLoss: 59_400.0,
            target1: 61_200.0,
            target2: 62_400.0,
            precision: precision
        )
        XCTAssertTrue(longNarrative.heroVerdict.contains("Blocking Target 1"))
        XCTAssertFalse(longNarrative.heroVerdict.contains("60050"), "Confirmed wall below entry must NEVER be printed as blocking TP1")
        XCTAssertFalse(longNarrative.actionableTakeaway.contains("60050"), "Takeaway must NEVER cite a non-blocking wall outside (entry, target1)")
        let longAskCard = try XCTUnwrap(longNarrative.wallLevelComparisons.first { $0.side == "Ask Wall" })
        XCTAssertFalse(longAskCard.isBlockingTarget, "Wall at 60050 outside (60100, 61200) must not be marked isBlockingTarget")

        // 2. Short mirror: confirmed nearest bid wall at 60_200 strictly ABOVE entry 60_100 (outside (59_000, 60_100))
        let legacyShortOutside = ChartOrderFlowSummary(
            obiWeighted: 0.25,
            cvdRatio: -0.05,
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            bidWallPrice: 60_200.0,
            bidWallConfirmed: true,
            spreadBps: 1.5,
            bidWallDistanceBps: 16.6,
            bidWallSizeMultiple: 4.8,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 30,
            capturedAtEpochSeconds: 1_760_000_000,
            blockingWallPrice: nil
        )
        let shortNarrative = OrderFlowNarrativeBuilder.build(
            summary: legacyShortOutside,
            direction: .short,
            entry: 60_100.0,
            stopLoss: 60_700.0,
            target1: 59_000.0,
            target2: 58_000.0,
            precision: precision
        )
        XCTAssertTrue(shortNarrative.heroVerdict.contains("Blocking Target 1"))
        XCTAssertFalse(shortNarrative.heroVerdict.contains("60200"))
        XCTAssertFalse(shortNarrative.actionableTakeaway.contains("60200"))
        let shortBidCard = try XCTUnwrap(shortNarrative.wallLevelComparisons.first { $0.side == "Bid Wall" })
        XCTAssertFalse(shortBidCard.isBlockingTarget)

        // 3. Unconfirmed flash wall within 5 bps of confirmed blockingWallPrice must NEVER lend its sizeMultiple
        let flashNearbyAsk = ChartOrderFlowSummary(
            obiWeighted: -0.20,
            cvdRatio: 0.0,
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            askWallPrice: 60_640.0, // 1.65 bps away from 60_650.0, but UNCONFIRMED!
            askWallConfirmed: false,
            spreadBps: 1.5,
            askWallDistanceBps: 89.8,
            askWallSizeMultiple: 3.1,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 30,
            capturedAtEpochSeconds: 1_760_000_000,
            blockingWallPrice: 60_650.0
        )
        let flashAskNarrative = OrderFlowNarrativeBuilder.build(
            summary: flashNearbyAsk,
            direction: .long,
            entry: 60_100.0,
            stopLoss: 59_400.0,
            target1: 61_200.0,
            target2: 62_400.0,
            precision: precision
        )
        let confirmedAskCard = try XCTUnwrap(flashAskNarrative.wallLevelComparisons.first { $0.side == "Ask Wall" })
        XCTAssertEqual(confirmedAskCard.price, 60_650.0)
        XCTAssertTrue(confirmedAskCard.isConfirmed)
        XCTAssertNil(confirmedAskCard.sizeMultiple, "Unconfirmed flash wall within 5 bps must NEVER lend its sizeMultiple to confirmed blocking wall")

        let flashNearbyBid = ChartOrderFlowSummary(
            obiWeighted: 0.20,
            cvdRatio: 0.0,
            alignment: OrderFlowAlignment.conflicting.rawValue,
            venue: "OKX",
            isLiveStream: true,
            bidWallPrice: 59_360.0, // 1.68 bps away from 59_350.0, but UNCONFIRMED!
            bidWallConfirmed: false,
            spreadBps: 1.5,
            bidWallDistanceBps: 90.0,
            bidWallSizeMultiple: 3.4,
            confirmedWallBlocksTP1: true,
            tradeSampleCount: 30,
            capturedAtEpochSeconds: 1_760_000_000,
            blockingWallPrice: 59_350.0
        )
        let flashBidNarrative = OrderFlowNarrativeBuilder.build(
            summary: flashNearbyBid,
            direction: .short,
            entry: 59_900.0,
            stopLoss: 60_600.0,
            target1: 58_800.0,
            target2: 57_600.0,
            precision: precision
        )
        let confirmedBidCard = try XCTUnwrap(flashBidNarrative.wallLevelComparisons.first { $0.side == "Bid Wall" })
        XCTAssertEqual(confirmedBidCard.price, 59_350.0)
        XCTAssertTrue(confirmedBidCard.isConfirmed)
        XCTAssertNil(confirmedBidCard.sizeMultiple, "Unconfirmed flash bid wall within 5 bps must NEVER lend its sizeMultiple")
    }

    func testComputeAutoFitOverflowSafeOnExtremeMagnitudeCandles() {
        let blankOverlay = ChartSignalOverlayModel(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1
        )
        let hugeCandles = [
            Candle(
                openTimeEpochSeconds: 1_760_000_000,
                closeTimeEpochSeconds: 1_760_003_600,
                open: 1e308,
                high: 1.79e308,
                low: 1e308,
                close: 1.5e308,
                volume: 10.0,
                isClosed: true
            )
        ]
        let hugeFit = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: hugeCandles,
            includeSetupLevels: false,
            overlayModel: blankOverlay
        )
        XCTAssertTrue(hugeFit.lowBound.isFinite, "lowBound must remain finite on extreme 1e308 candles")
        XCTAssertTrue(hugeFit.highBound.isFinite, "highBound must remain finite on extreme 1e308 candles")
        XCTAssertGreaterThan(hugeFit.lowBound, 0.0)
        XCTAssertLessThan(hugeFit.lowBound, hugeFit.highBound)
    }
}
