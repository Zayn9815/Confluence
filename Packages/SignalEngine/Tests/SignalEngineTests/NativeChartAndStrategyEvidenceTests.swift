import Foundation
import XCTest
@testable import SignalEngine

final class NativeChartAndStrategyEvidenceTests: XCTestCase {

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
            whatHappened: "Smart money accumulated after sweeping stops below support.",
            beginnerPsychology: "Retail sold the breakdown.",
            proPsychology: "Institutions absorbed liquidity.",
            behavioralBadges: ["Sweep & Reclaim"],
            evidence: [
                BehavioralEvidence(
                    badge: "OKX Flow",
                    fact: "Funding dipped negative while open interest expanded +4.2%.",
                    proBias: .long,
                    retailBias: .short
                )
            ]
        )
    }

    private func makeSignal(
        candles: [Candle],
        strategies: [StrategyContribution],
        traps: [BehavioralTrap] = [],
        zones: [PriceZoneOverlay] = [],
        structureEvents: [StructureOverlayEvent] = [],
        levels: TradeLevels? = nil,
        direction: TradeDirection = .long
    ) -> TradeSignal {
        let last = candles.last!
        let lv = levels ?? TradeLevels(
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
        return TradeSignal(
            id: "sig-test-1",
            fingerprint: "sig-test-1",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: direction,
            tier: .aPlusInstitutional,
            confidencePercent: 84.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: last.closeTimeEpochSeconds + 5,
            barCloseEpochSeconds: last.closeTimeEpochSeconds,
            levels: lv,
            alignedStrategies: strategies,
            rejectionReasons: [],
            psychologyReport: makePsychology(),
            postNewsCatalystBadge: "US CPI Cool",
            overlays: ChartOverlayData(
                zones: zones,
                traps: traps,
                structureEvents: structureEvents,
                equilibriumPrice: last.close * 0.99,
                ema20: last.close * 0.995,
                ema50: last.close * 0.985,
                ema200: last.close * 0.96
            ),
            recentCandles: Array(candles.suffix(48)),
            dataProvider: "Binance Vision"
        )
    }

    // MARK: - 1. Horizontal Viewport, Opening Zoom & Anchored Pinch

    func testHorizontalViewportOpensAround42BarsWithRightBreathingRoom() {
        let total = 200
        let vp = NativeChartHorizontalViewport.initial(totalBars: total)
        XCTAssertTrue(vp.isAnchoredAtLatest)
        XCTAssertGreaterThan(vp.rightEdgeIndex, Double(total) + 2.0, "Must include right-side breathing room")
        let range = vp.visibleBarRange(totalBars: total)
        XCTAssertEqual(range.upperBound, total)
        XCTAssertTrue((39...45).contains(range.count), "Expected ~40-45 visible bars on open, got \(range.count)")
    }

    func testPinchZoomStaysAnchoredOnRightAtLatestAndAtPinchPointInHistory() {
        let total = 300
        // Case A: At latest bar -> zooming in/out keeps latest bar anchored on right edge (no kickback to old dates)
        let latestVP = NativeChartHorizontalViewport.initial(totalBars: total)
        let zoomedInLatest = latestVP.pinched(scale: 1.8, anchorFraction: 0.35, totalBars: total)
        XCTAssertTrue(zoomedInLatest.isAnchoredAtLatest)
        XCTAssertEqual(zoomedInLatest.visibleBarRange(totalBars: total).upperBound, total)
        XCTAssertLessThan(zoomedInLatest.visibleBars, latestVP.visibleBars)

        let zoomedOutLatest = latestVP.pinched(scale: 0.6, anchorFraction: 0.2, totalBars: total)
        XCTAssertTrue(zoomedOutLatest.isAnchoredAtLatest)
        XCTAssertEqual(zoomedOutLatest.visibleBarRange(totalBars: total).upperBound, total)
        XCTAssertGreaterThan(zoomedOutLatest.visibleBars, latestVP.visibleBars)

        // Case B: Panned back in history -> bar under pinch midpoint stays at exact same X coordinate
        let historicalVP = latestVP.panned(byBars: 110.0, totalBars: total)
        XCTAssertFalse(historicalVP.isAnchoredAtLatest)
        let anchorFrac = 0.62
        let plotW = 320.0
        let anchorBarBefore = historicalVP.leftEdgeIndex + anchorFrac * historicalVP.visibleBars
        let xBefore = historicalVP.xPosition(forLogicalIndex: anchorBarBefore, plotWidth: plotW)

        let zoomedHistory = historicalVP.pinched(scale: 1.5, anchorFraction: anchorFrac, totalBars: total)
        let xAfter = zoomedHistory.xPosition(forLogicalIndex: anchorBarBefore, plotWidth: plotW)
        XCTAssertEqual(xBefore, xAfter, accuracy: 1e-6, "Pinch must keep the pinched bar stationary on screen")
    }

    // MARK: - 2. Auto-Fit Y-Axis & Anti-Squash Strategy Edge Pill

    func testAutoFitYAlwaysIncludesEntrySLT1T2AtLatestAndAdaptsToHistory() {
        let bars = makeCandles(count: 100, startPrice: 100.0)
        let recent = Array(bars.suffix(42))
        let lastClose = recent.last!.close
        let overlay = ChartSignalOverlayModel(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            entryPrice: lastClose,
            entryLow: lastClose - 0.5,
            entryHigh: lastClose + 0.5,
            stopLoss: lastClose - 5.0,
            takeProfit1: lastClose + 9.0,
            takeProfit2: lastClose + 16.0,
            isTP2Enabled: true,
            livePrice: lastClose + 0.2
        )

        let fitLatest = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: recent,
            includeSetupLevels: true,
            overlayModel: overlay
        )
        XCTAssertLessThan(fitLatest.lowBound, overlay.stopLoss!)
        XCTAssertGreaterThan(fitLatest.highBound, overlay.takeProfit2!)
        XCTAssertLessThan(fitLatest.lowBound, recent.map(\.low).min()!)
        XCTAssertGreaterThan(fitLatest.highBound, recent.map(\.high).max()!)

        // When scrolled back to distant historical prices (say ~50), auto-fit tracks those historical candles cleanly
        let oldBars = makeCandles(count: 40, startPrice: 50.0)
        let fitHistory = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: oldBars,
            includeSetupLevels: false,
            overlayModel: overlay
        )
        XCTAssertLessThan(fitHistory.highBound, 75.0, "Historical auto-fit must not stretch up to latest setup levels")
        XCTAssertLessThan(fitHistory.lowBound, oldBars.map(\.low).min()!)
        XCTAssertGreaterThan(fitHistory.highBound, oldBars.map(\.high).max()!)
    }

    func testDistantStrategyZoneEmitsEdgePillWithoutSquashingCandles() {
        let bars = makeCandles(count: 42, startPrice: 100.0)
        let overlay = ChartSignalOverlayModel(
            symbol: "XAU/USD",
            marketClass: .metals,
            timeframe: .h1,
            direction: .long,
            entryPrice: 102.0,
            stopLoss: 99.0,
            takeProfit1: 106.0,
            takeProfit2: 109.0,
            isTP2Enabled: true
        )
        let baseFit = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: bars,
            includeSetupLevels: true,
            overlayModel: overlay
        )

        // Distant strategy zone far below current price
        let farZone = StrategyFocusPriceRange(strategyID: "ict_order_block", label: "Order Block", low: 60.0, high: 63.0)
        let farFit = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: bars,
            includeSetupLevels: true,
            overlayModel: overlay,
            focusedStrategyRange: farZone
        )
        XCTAssertEqual(farFit.lowBound, baseFit.lowBound, accuracy: 1e-6, "Candles must NOT be squashed for a distant zone")
        XCTAssertEqual(farFit.highBound, baseFit.highBound, accuracy: 1e-6)
        XCTAssertEqual(farFit.offScreenStrategyNotice?.direction, .below)
        XCTAssertEqual(farFit.offScreenStrategyNotice?.label, "Order Block")

        // Sliding to the edge pill centers on the zone while preserving candle span (zero squash)
        let slid = NativeChartVerticalBounds.centered(on: farZone.midpoint, preservingSpan: farFit.span)
        XCTAssertEqual(slid.high - slid.low, farFit.span, accuracy: 1e-6)
        XCTAssertTrue(slid.low < farZone.midpoint && farZone.midpoint < slid.high)
    }

    // MARK: - 3. Collision-Free Right-Axis Pills & X-Axis Date Ticks

    func testRightAxisPillLayoutNeverOverlapsAndPrioritizesEntryOverLive() throws {
        let inputs = [
            RightAxisPillInput(id: "entry", targetY: 140.0, priority: 100),
            RightAxisPillInput(id: "live", targetY: 141.0, priority: 80),
            RightAxisPillInput(id: "sl", targetY: 144.0, priority: 95),
            RightAxisPillInput(id: "t1", targetY: 138.0, priority: 90),
            RightAxisPillInput(id: "t2", targetY: 90.0, priority: 85),
            RightAxisPillInput(id: "trap", targetY: 142.0, priority: 70)
        ]

        let resolved = RightAxisPillLayout.resolve(items: inputs, plotHeight: 320.0, pillHeight: 15.0, minGap: 2.0)
        XCTAssertEqual(resolved.count, inputs.count)

        let sortedByY = resolved.sorted { $0.resolvedY < $1.resolvedY }
        for i in 1..<sortedByY.count {
            let spacing = sortedByY[i].resolvedY - sortedByY[i - 1].resolvedY
            XCTAssertGreaterThanOrEqual(spacing, 16.99, "Adjacent right-axis pills must never overlap (spacing=\(spacing))")
        }

        let entryPill = try XCTUnwrap(resolved.first { $0.id == "entry" })
        let livePill = try XCTUnwrap(resolved.first { $0.id == "live" })
        XCTAssertGreaterThanOrEqual(abs(entryPill.resolvedY - livePill.resolvedY), 16.99, "LIVE must never cover Entry")
    }

    func testXAxisTickLayoutGuaranteesNoCollidingLabels() {
        let vp = NativeChartHorizontalViewport.initial(totalBars: 200)
        let ticks = XAxisTickLayout.resolve(
            viewport: vp,
            totalBars: 200,
            plotWidth: 300.0,
            estimatedLabelWidth: 76.0,
            minGap: 10.0
        )
        XCTAssertFalse(ticks.isEmpty)
        for i in 1..<ticks.count {
            let deltaX = ticks[i].x - ticks[i - 1].x
            XCTAssertGreaterThanOrEqual(deltaX, 85.99, "Bottom date ticks must never collide (deltaX=\(deltaX))")
        }
    }

    // MARK: - 4. Strategy Chart Evidence Builder & Legacy Saved Signal Compatibility

    func testStrategyChartEvidenceBuilderCoversAllFiredStrategiesAndLegacyJSON() throws {
        // Construct a realistic candle sequence with clear swings, FVG, engulfing, and RVOL
        var bars = makeCandles(count: 45, startPrice: 100.0, volume: 300.0)
        // Force a crisp bullish engulfing + high RVOL on the final candle
        let prev = bars[bars.count - 2]
        let bearishPrev = Candle(
            openTimeEpochSeconds: prev.openTimeEpochSeconds,
            closeTimeEpochSeconds: prev.closeTimeEpochSeconds,
            open: prev.open + 0.5,
            high: prev.open + 0.7,
            low: prev.open - 0.6,
            close: prev.open - 0.4,
            volume: 300.0,
            isClosed: true
        )
        bars[bars.count - 2] = bearishPrev
        let last = bars[bars.count - 1]
        bars[bars.count - 1] = Candle(
            openTimeEpochSeconds: last.openTimeEpochSeconds,
            closeTimeEpochSeconds: last.closeTimeEpochSeconds,
            open: bearishPrev.close - 0.1,
            high: bearishPrev.open + 2.4,
            low: bearishPrev.close - 0.2,
            close: bearishPrev.open + 2.1,
            volume: 1_250.0,
            isClosed: true
        )

        let trap = BehavioralTrap(
            id: "trap-1",
            symbol: "BTC/USDT",
            direction: .bearTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 100.0,
            extremePrice: 99.1,
            triggerBarIndex: bars.count - 1,
            triggerEpochSeconds: bars.last!.closeTimeEpochSeconds,
            state: .trigger,
            expiresAtEpochSeconds: bars.last!.closeTimeEpochSeconds + 48 * 3_600,
            pierceATRMultiple: 0.65,
            rvolMultiple: 2.1,
            detail: "Swept round number 100.00"
        )

        let strategies: [StrategyContribution] = [
            StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "BOS long"),
            StrategyContribution(id: "ict_fvg", name: "Bullish FVG", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.57, detail: "Bullish FVG"),
            StrategyContribution(id: "ict_order_block", name: "Bullish Order Block", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.59, detail: "Bullish OB"),
            StrategyContribution(id: "ict_discount_eq", name: "Discount (<50% EQ)", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.55, detail: "Discount EQ"),
            StrategyContribution(id: "candle_bullish_engulfing", name: "Bullish Engulfing", group: .candlestick, direction: .long, weight: 1.0, historicalWinRate: 0.57, detail: "Engulfing"),
            StrategyContribution(id: "momentum_ema_pullback", name: "EMA Stack Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "EMA Pullback"),
            StrategyContribution(id: "momentum_rvol", name: "RVOL Confirmation", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.55, detail: "RVOL"),
            StrategyContribution(id: "trap_osler_round-number_sweep", name: "Osler Round-Number Sweep", group: .behavioralTrap, direction: .long, weight: 1.0, historicalWinRate: 0.60, detail: "Round sweep"),
            StrategyContribution(id: "positioning_okx", name: "OKX Positioning", group: .behavioralTrap, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "OKX bullish")
        ]

        let signal = makeSignal(candles: bars, strategies: strategies, traps: [trap])
        // Simulate existing saved signal round-trip through JSON
        let encoded = try JSONEncoder().encode(signal)
        let decoded = try JSONDecoder().decode(TradeSignal.self, from: encoded)

        let chips = StrategyChartEvidenceBuilder.availableChips(for: decoded)
        XCTAssertEqual(chips.count, strategies.count)

        for chip in chips {
            let ev = try XCTUnwrap(
                StrategyChartEvidenceBuilder.build(
                    chip: chip,
                    signal: decoded,
                    chartCandles: bars,
                    chartTimeframe: .h1
                ),
                "Expected evidence for \(chip.id)"
            )
            XCTAssertFalse(ev.formationExplanation.isEmpty, "Missing formation explanation for \(chip.id)")
            XCTAssertFalse(ev.causalCandles.isEmpty, "Missing causal candles for \(chip.id)")
            XCTAssertNotNil(ev.invalidationPrice, "Missing invalidation price for \(chip.id)")
            XCTAssertFalse(ev.invalidationHeadline.isEmpty, "Missing invalidation headline for \(chip.id)")
            XCTAssertFalse(ev.invalidationExplanation.isEmpty, "Missing invalidation explanation for \(chip.id)")
            XCTAssertFalse(ev.indicatorAnchor.label.isEmpty, "Missing indicator anchor for \(chip.id)")
        }

        // Verify EMA emphasis & RVOL bar emphasis flags
        let emaChip = try XCTUnwrap(chips.first { $0.strategyID == .momentumEmaPullback })
        let emaEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: emaChip, signal: decoded, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertTrue(emaEv.emphasizeEMA)

        let rvolChip = try XCTUnwrap(chips.first { $0.strategyID == .momentumRvol })
        let rvolEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: rvolChip, signal: decoded, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertEqual(rvolEv.emphasizeVolumeBarEpoch, bars.last?.openTimeEpochSeconds)
    }
}
