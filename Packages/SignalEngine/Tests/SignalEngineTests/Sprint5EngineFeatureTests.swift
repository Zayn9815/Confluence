import Foundation
import XCTest
@testable import SignalEngine

/// Comprehensive deterministic unit & causality regression suite covering all 12 Sprint 5 Track 5A features:
/// 1. `ExecutionForensicsAnalyzer` (signed MAE -> adverseDepthR, stop tightness, quarantine/live-tick exclusion)
/// 2. `GateMarginItem`, `SignalStrengthBreakdown.gateMargins`, `PriceZoneOverlay.startEpochSeconds` & Codable compat
/// 3. `PositionSizeCalculator.buildMultiTargetPlan` & `estimatedLeverage`
/// 4. `WalkForwardReplayEngine` equity curve, trades, profitFactor/Sharpe/Sortino, fillRate, feeBps + slippageBps
/// 5. `CausalLiquidityPoolDetector` (PDH/PDL, Asia/London DST sessions, EQH/EQL, prefix invariance, TP fallback)
/// 6. `MTFConfluenceAnalyzer` (weighted 15m/1H/4H/1D alignment, HTF fallback, strict `asOfEpochSeconds` causality)
/// 7. `ConfidenceCalibrator` reliability diagram & drift detection + `WinRateBreakdown` 2D heatmaps & `CaseIterable`
/// 8. `PositioningAnalyzer` multi-venue failover labels, top-trader L/S ratio, strict anti-lookahead, ETH COT `146021`
/// 9. `MacroSurpriseEngine` `revisionZScore` & `MacroRegimeTag` simultaneous cluster classification
/// 10. `StrategyChartEvidenceBuilder.buildBundle` & timestamp-first `startEpochSeconds` zone anchoring
/// 11. `MarketHolidayCalendar.nextSessionOpen`, `SessionCalendar.nextSessionOpen`, & `TradeValidityEvaluator` paused TradFi countdowns
/// 12. `PortfolioHeatEstimator` (`sqrt(w^T Sigma w)`, exact hedge = 0%, Jacobi PSD projection, cluster warnings, marginal delta)
final class Sprint5EngineFeatureTests: XCTestCase {

    private static let mondayUTC: TimeInterval = 1_783_296_000 // Mon 2026-07-06T00:00:00Z (EDT/BST)

    // MARK: - Helpers

    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3_600,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 600.0,
        isClosed: Bool = true
    ) -> Candle {
        let hi = max(high, max(open, close))
        let lo = min(low, min(open, close))
        return Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: hi,
            low: lo,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    private func makeTrendingBars(
        count: Int,
        startEpoch: TimeInterval,
        step: TimeInterval = 3_600,
        startPrice: Double = 100.0,
        slopePerBar: Double = 0.6
    ) -> [Candle] {
        var bars: [Candle] = []
        bars.reserveCapacity(count)
        for i in 0..<count {
            let t = startEpoch + Double(i) * step
            let wave = sin(Double(i) * 0.65) * abs(slopePerBar) * 1.4
            let o = max(1.0, startPrice + Double(i) * slopePerBar + wave)
            let c = max(1.0, o + slopePerBar * 0.85)
            let h = max(o, c) + abs(slopePerBar) * 0.9 + 0.15
            let l = max(0.5, min(o, c) - abs(slopePerBar) * 0.9 - 0.15)
            bars.append(makeBar(openTime: t, step: step, open: o, high: h, low: l, close: c, volume: 800.0))
        }
        return bars
    }

    private func makeJournalTrade(
        id: String,
        section: JournalSection = .strongSignals,
        status: JournalTradeStatus,
        realizedR: Double?,
        mfeR: Double?,
        maeR: Double?,
        barsHeld: Int = 6,
        fillSlippageR: Double? = 0.02,
        frictionCostR: Double? = 0.05,
        regime: MarketRegime? = .trending,
        killzone: KillzoneSession? = .newYork,
        touchedByLiveTick: Bool = false,
        isLookaheadQuarantined: Bool = false
    ) -> TrackedJournalTrade {
        TrackedJournalTrade(
            id: id,
            symbol: "BTC/USDT",
            assetClass: .crypto,
            timeframe: .h1,
            direction: .long,
            section: section,
            status: status,
            score: 80.0,
            signalBarTimestamp: Self.mondayUTC,
            entryZoneLow: 99.8,
            entryZoneHigh: 100.2,
            entryPrice: 100.0,
            fillPrice: 100.04,
            stopLoss: 98.0,
            target1: 104.0,
            target2: 107.0,
            currentPrice: 100.0,
            realizedR: realizedR,
            isWinLocked: status.isCountedWin,
            createdAt: Self.mondayUTC + 3_600,
            filledAt: Self.mondayUTC + 7_200,
            closedAt: Self.mondayUTC + Double(barsHeld + 2) * 3_600,
            isLookaheadQuarantined: isLookaheadQuarantined,
            fillSlippageR: fillSlippageR,
            forensics: JournalForensicsPayload(
                regime: regime,
                killzone: killzone,
                fillSlippageR: fillSlippageR,
                frictionCostR: frictionCostR,
                fillTriggerType: touchedByLiveTick ? "live_tick_fill" : "closed_bar_zone_fill",
                mfeR: mfeR,
                maeR: maeR,
                barsHeld: barsHeld,
                exitTriggerType: touchedByLiveTick ? "live_tick_sl" : (status.isCountedWin ? "closed_bar_tp1" : "closed_bar_sl"),
                touchedByLiveTick: touchedByLiveTick
            )
        )
    }

    private func makeOutcome(
        id: String,
        prob: Double,
        status: SignalOutcomeStatus,
        r: Double,
        resolvedAt: TimeInterval,
        regime: MarketRegime? = .trending,
        killzone: KillzoneSession? = .newYork,
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe? = .h1
    ) -> SignalOutcomeRecord {
        SignalOutcomeRecord(
            signalId: id,
            symbol: marketClass == .crypto ? "BTC/USDT" : "EUR/USD",
            marketClass: marketClass,
            category: .strongSignal,
            direction: .long,
            predictedProbability: prob,
            status: status,
            netReturnPercent: r,
            rMultiple: r,
            strategyIds: ["ict_bos"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: resolvedAt,
            regime: regime,
            killzone: killzone,
            timeframe: timeframe,
            entryBarCloseEpochSeconds: resolvedAt - 7_200,
            lifecycleStatus: .resolved,
            isLegacyImmediateFill: false
        )
    }

    // MARK: - 1. ExecutionForensicsAnalyzer

    func testExecutionForensicsAnalyzerExcursionsStopTightnessAndQuarantine() throws {
        let cleanWin = makeJournalTrade(id: "t1", status: .winTP1, realizedR: 1.80, mfeR: 2.25, maeR: -0.25, barsHeld: 5)
        let deepRecoveryWin = makeJournalTrade(id: "t2", status: .winTP2, realizedR: 2.60, mfeR: 3.10, maeR: -0.82, barsHeld: 9)
        let gaveBackOneRLoss = makeJournalTrade(id: "t3", status: .loss, realizedR: -1.05, mfeR: 1.25, maeR: -1.05, barsHeld: 8)
        let whipsawLoss = makeJournalTrade(id: "t4", status: .loss, realizedR: -1.05, mfeR: 0.65, maeR: -1.05, barsHeld: 4)
        let noExcursionLoss = makeJournalTrade(id: "t5", status: .loss, realizedR: -1.05, mfeR: nil, maeR: nil, barsHeld: 2)
        let liveTickLoss = makeJournalTrade(id: "t6", status: .loss, realizedR: -1.05, mfeR: 1.80, maeR: -1.05, touchedByLiveTick: true)
        let quarantinedWin = makeJournalTrade(id: "t7", status: .winTP1, realizedR: 2.0, mfeR: 2.5, maeR: -0.1, isLookaheadQuarantined: true)
        let pendingTrade = makeJournalTrade(id: "t8", status: .pending, realizedR: nil, mfeR: nil, maeR: nil)

        let fClean = ExecutionForensicsAnalyzer.evaluate(trade: cleanWin)
        XCTAssertEqual(fClean.stopTightnessFlag, .cleanExecution)
        XCTAssertEqual(try XCTUnwrap(fClean.maeR), -0.25, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fClean.adverseDepthR), 0.25, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(fClean.captureEfficiency), 1.80 / 2.25, accuracy: 1e-9)
        XCTAssertFalse(fClean.hitHalfRBeforeLoss)
        XCTAssertFalse(fClean.hitOneRBeforeLoss)

        let fDeep = ExecutionForensicsAnalyzer.evaluate(trade: deepRecoveryWin)
        XCTAssertEqual(fDeep.stopTightnessFlag, .deepDrawdownRecovery)
        XCTAssertEqual(try XCTUnwrap(fDeep.adverseDepthR), 0.82, accuracy: 1e-9)
        XCTAssertEqual(fDeep.stopTightnessFlag.displayLabel, "Deep Drawdown Recovery")

        let fOneR = ExecutionForensicsAnalyzer.evaluate(trade: gaveBackOneRLoss)
        XCTAssertEqual(fOneR.stopTightnessFlag, .gaveBackOneR)
        XCTAssertTrue(fOneR.hitHalfRBeforeLoss)
        XCTAssertTrue(fOneR.hitOneRBeforeLoss)

        let fWhip = ExecutionForensicsAnalyzer.evaluate(trade: whipsawLoss)
        XCTAssertEqual(fWhip.stopTightnessFlag, .tightStopWhipsaw)
        XCTAssertTrue(fWhip.hitHalfRBeforeLoss)
        XCTAssertFalse(fWhip.hitOneRBeforeLoss)

        let fNoData = ExecutionForensicsAnalyzer.evaluate(trade: noExcursionLoss)
        XCTAssertEqual(fNoData.stopTightnessFlag, .noExcursionData)
        XCTAssertNil(fNoData.adverseDepthR)

        let allEntries = [cleanWin, deepRecoveryWin, gaveBackOneRLoss, whipsawLoss, noExcursionLoss, liveTickLoss, quarantinedWin, pendingTrade]
        let reportClosedOnly = ExecutionForensicsAnalyzer.analyze(entries: allEntries, section: .strongSignals, includeLiveTicks: false)
        XCTAssertEqual(reportClosedOnly.totalEvaluated, 5)
        XCTAssertEqual(reportClosedOnly.winCount, 2)
        XCTAssertEqual(reportClosedOnly.lossCount, 3)
        XCTAssertEqual(reportClosedOnly.withExcursionCount, 4)
        XCTAssertEqual(reportClosedOnly.excludedLiveTickCount, 1)
        XCTAssertEqual(reportClosedOnly.excludedQuarantinedCount, 1)
        XCTAssertEqual(reportClosedOnly.lossesReachingOneRCount, 1)
        XCTAssertEqual(reportClosedOnly.lossesReachingHalfRCount, 2)
        XCTAssertEqual(reportClosedOnly.lossesReachingOneRPercent, (1.0 / 3.0) * 100.0, accuracy: 1e-6)
        XCTAssertEqual(reportClosedOnly.lossesReachingHalfRPercent, (2.0 / 3.0) * 100.0, accuracy: 1e-6)
        XCTAssertEqual(reportClosedOnly.deepDrawdownRecoveryCount, 1)
        XCTAssertEqual(reportClosedOnly.deepDrawdownRecoveryPercent, 50.0, accuracy: 1e-6)
        XCTAssertEqual(reportClosedOnly.winnerMFE.sampleCount, 2)
        XCTAssertEqual(reportClosedOnly.winnerAdverseDepth.sampleCount, 2)
        XCTAssertNotNil(reportClosedOnly.averageCaptureEfficiency)
        XCTAssertNotNil(reportClosedOnly.averageFrictionCostR)
        XCTAssertNotNil(reportClosedOnly.averageFillSlippageR)
        XCTAssertNotNil(reportClosedOnly.averageBarsHeld)
        XCTAssertFalse(reportClosedOnly.stopTightnessSummary.isEmpty)

        // When includeLiveTicks == true, live-tick trade enters while lookahead-quarantined STILL stays excluded
        let reportWithLive = ExecutionForensicsAnalyzer.analyze(entries: allEntries, section: .strongSignals, includeLiveTicks: true)
        XCTAssertEqual(reportWithLive.totalEvaluated, 6)
        XCTAssertEqual(reportWithLive.excludedLiveTickCount, 0)
        XCTAssertEqual(reportWithLive.excludedQuarantinedCount, 1)
        XCTAssertEqual(reportWithLive.lossesReachingOneRCount, 2)
    }

    // MARK: - 2. GateMarginItem & PriceZoneOverlay.startEpochSeconds

    func testGateMarginsAndPriceZoneOverlayBackwardCompat() throws {
        let itemPass = GateMarginItem(id: "score", label: "Score", actualDisplay: "74.0", requiredDisplay: "70", passed: true, marginRatio: 74.0 / 70.0)
        let itemFail = GateMarginItem(id: "risk_reward", label: "R:R", actualDisplay: "1.82", requiredDisplay: "2.00", passed: false, marginRatio: 0.91)
        XCTAssertEqual(itemFail.compactDisplay, "R:R 1.82/2.00")

        let base = SignalStrengthBreakdown(
            technicalScore: 20.0,
            psychologyScore: 4.0,
            newsMacroScore: 0.0,
            regimeRiskAdjustment: 0.0,
            finalConfidencePercent: 74.0,
            strengthLabel: "Strong"
        )
        let enriched = base.withGateMargins([itemPass, itemFail])
        XCTAssertEqual(enriched.failedGateMargins, [itemFail])
        XCTAssertEqual(enriched.failedGateMarginSummary, "R:R 1.82/2.00")

        // Backward-compatible decode of legacy SignalStrengthBreakdown & PriceZoneOverlay JSON lacking Sprint 5 keys
        let legacyBreakdownJSON = """
        {"technicalScore":15.0,"psychologyScore":2.0,"newsMacroScore":0.0,"regimeRiskAdjustment":0.0,"finalConfidencePercent":68.0,"strengthLabel":"Moderate","notes":[],"moduleContributions":[],"activeModuleCount":1,"totalApplicableModuleCount":3}
        """
        let decodedLegacyBreakdown = try JSONDecoder().decode(SignalStrengthBreakdown.self, from: Data(legacyBreakdownJSON.utf8))
        XCTAssertNil(decodedLegacyBreakdown.gateMargins)
        XCTAssertTrue(decodedLegacyBreakdown.failedGateMargins.isEmpty)
        XCTAssertNil(decodedLegacyBreakdown.failedGateMarginSummary)

        let legacyZoneJSON = """
        {"id":"fvg-1","label":"Bull FVG","kind":"fvg","direction":"long","top":105.0,"bottom":103.0,"startBarIndex":12}
        """
        let decodedLegacyZone = try JSONDecoder().decode(PriceZoneOverlay.self, from: Data(legacyZoneJSON.utf8))
        XCTAssertNil(decodedLegacyZone.startEpochSeconds)

        // Overlay model helper surfaces only .liquidityLevel zones
        let overlayModel = ChartSignalOverlayModel(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            zones: [
                PriceZoneOverlay(id: "fvg-1", label: "Bull FVG", kind: .fvg, direction: .long, top: 105, bottom: 104, startBarIndex: 10, startEpochSeconds: Self.mondayUTC),
                PriceZoneOverlay(id: "liq-pdh", label: "PDH", kind: .liquidityLevel, direction: .short, top: 110.2, bottom: 109.8, startBarIndex: 5, startEpochSeconds: Self.mondayUTC)
            ]
        )
        XCTAssertEqual(overlayModel.liquidityPoolZones.map(\.id), ["liq-pdh"])
    }

    // MARK: - 3. PositionSizeCalculator MultiTargetSizingPlan

    func testPositionSizeCalculatorMultiTargetSizingPlanAndLeverage() throws {
        let input = PositionSizeInput(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            entryPrice: 60_000.0,
            stopLossPrice: 59_000.0,
            tp1Price: 62_000.0,
            accountBalance: 10_000.0,
            riskPercent: 1.0,
            accountCurrency: .usd,
            tp2Price: 64_000.0,
            tp1AllocationFraction: 0.60
        )
        let result = try XCTUnwrap(PositionSizeCalculator.calculate(input))
        // Risk = $100, stopDist = $1,000 -> 0.10 BTC, Notional = $6,000, Leverage = 0.60x
        XCTAssertEqual(result.primaryQuantity, 0.10, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.estimatedLeverage), 0.60, accuracy: 1e-9)

        let plan = try XCTUnwrap(result.multiTargetPlan)
        XCTAssertEqual(plan.tp1AllocationFraction, 0.60, accuracy: 1e-9)
        XCTAssertEqual(plan.tp2AllocationFraction, 0.40, accuracy: 1e-9)
        XCTAssertEqual(plan.tp1Quantity, 0.06, accuracy: 1e-9)
        XCTAssertEqual(plan.tp2Quantity, 0.04, accuracy: 1e-9)
        XCTAssertEqual(plan.tp1RiskReward, 2.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(plan.tp2RiskReward), 4.0, accuracy: 1e-9)
        XCTAssertEqual(plan.blendedRiskReward, 0.60 * 2.0 + 0.40 * 4.0, accuracy: 1e-9)
        XCTAssertEqual(plan.tp1ProfitAccount, 120.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(plan.tp2ProfitAccount), 160.0, accuracy: 1e-9)
        XCTAssertEqual(plan.totalBlendedProfitAccount, 280.0, accuracy: 1e-9)
        XCTAssertEqual(plan.breakevenStopPrice, 60_000.0, accuracy: 1e-9)
        XCTAssertEqual(plan.lockedProfitAtBreakevenAccount, 120.0, accuracy: 1e-9)
        XCTAssertTrue(plan.copyableSummaryText.contains("READ-ONLY"))
        XCTAssertTrue(plan.copyableSummaryText.contains("BTC/USDT"))

        // Single-target TP1-only (tp2Price == nil) allocates 100% to TP1
        let singleInput = PositionSizeInput(
            symbol: "EUR/USD",
            marketClass: .forex,
            entryPrice: 1.1000,
            stopLossPrice: 1.1050, // short
            tp1Price: 1.0900,
            accountBalance: 20_000.0,
            riskPercent: 1.0
        )
        let singleRes = try XCTUnwrap(PositionSizeCalculator.calculate(singleInput))
        let singlePlan = try XCTUnwrap(singleRes.multiTargetPlan)
        XCTAssertEqual(singlePlan.tp1AllocationFraction, 1.0, accuracy: 1e-9)
        XCTAssertEqual(singlePlan.tp2AllocationFraction, 0.0, accuracy: 1e-9)
        XCTAssertNil(singlePlan.tp2RiskReward)
        XCTAssertNil(singlePlan.tp2ProfitAccount)
        XCTAssertEqual(singlePlan.tp1SecondaryQuantity ?? 0.0, singleRes.secondaryQuantity ?? -1.0, accuracy: 1e-6)

        // Pre-Sprint-5 JSON decode compatibility for PositionSizeInput
        let legacyInputJSON = """
        {"symbol":"AAPL","marketClass":"stocks","entryPrice":200.0,"stopLossPrice":195.0,"tp1Price":210.0,"accountBalance":10000.0,"riskPercent":1.0,"accountCurrency":"USD","usdToAccountRate":1.0,"contractSpec":{"contractSize":1.0,"pointValue":1.0}}
        """
        let decodedInput = try JSONDecoder().decode(PositionSizeInput.self, from: Data(legacyInputJSON.utf8))
        XCTAssertNil(decodedInput.tp2Price)
        XCTAssertEqual(decodedInput.tp1AllocationFraction, 0.50, accuracy: 1e-9)
    }

    // MARK: - 4. WalkForwardReplayEngine Upgrade

    func testWalkForwardReplayEngineEquityCurveTradesRatiosAndCostSplit() throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let bars = makeTrendingBars(count: 340, startEpoch: Self.mondayUTC, step: 3_600, startPrice: 50_000.0, slopePerBar: 45.0)

        let reportSplit = WalkForwardReplayEngine.run(
            asset: btc,
            entryCandles: bars,
            timeframe: .h1,
            warmupBars: 45,
            feeBps: 8.0,
            slippageBps: 7.0
        )
        XCTAssertEqual(reportSplit.roundTripCostBps, 15.0, accuracy: 1e-9)
        XCTAssertFalse(reportSplit.equityCurve.isEmpty)
        XCTAssertLessThanOrEqual(reportSplit.equityCurve.count, 250)
        XCTAssertEqual(reportSplit.equityCurve.first?.barIndex, 45)
        XCTAssertEqual(reportSplit.equityCurve.last?.barIndex, bars.count - 1)
        if let fr = reportSplit.fillRatePercent {
            XCTAssertGreaterThanOrEqual(fr, 0.0)
            XCTAssertLessThanOrEqual(fr, 100.0)
        }
        XCTAssertEqual(reportSplit.trades.count, reportSplit.strongSignalsEmitted)

        // Explicit roundTripCostBps takes priority over feeBps + slippageBps
        let reportExplicit = WalkForwardReplayEngine.run(
            asset: btc,
            entryCandles: bars,
            timeframe: .h1,
            warmupBars: 45,
            roundTripCostBps: 22.0,
            feeBps: 8.0,
            slippageBps: 7.0
        )
        XCTAssertEqual(reportExplicit.roundTripCostBps, 22.0, accuracy: 1e-9)

        // Codable round-trip
        let data = try JSONEncoder().encode(reportSplit)
        let decoded = try JSONDecoder().decode(WalkForwardReplayReport.self, from: data)
        XCTAssertEqual(decoded, reportSplit)
    }

    // MARK: - 5. CausalLiquidityPoolDetector & Prefix Invariance & TP Fallback

    func testCausalLiquidityPoolDetectorSessionsEQHPrefixInvarianceAndTPFallback() throws {
        // 48 hourly bars across Mon 2026-07-06 (00:00..23:00 UTC) and Tue 2026-07-07 (00:00..23:00 UTC)
        // July is UK BST (UTC+1): London 07:00..10:00 Europe/London == 06:00..09:00 UTC!
        var bars: [Candle] = []
        bars.reserveCapacity(48)
        for i in 0..<48 {
            let openTs = Self.mondayUTC + Double(i) * 3_600.0
            let base = 100.0 + Double(i % 4) * 0.2
            if i == 10 {
                // Mon PDH peak at 112.50
                bars.append(makeBar(openTime: openTs, open: 101.0, high: 112.50, low: 100.5, close: 101.2))
            } else if i == 15 {
                // Mon PDL trough at 91.20
                bars.append(makeBar(openTime: openTs, open: 100.2, high: 100.8, low: 91.20, close: 100.4))
            } else if i == 27 {
                // Tue 03:00 UTC (Asia 00:00..07:00 UTC): Asia High = 106.40
                bars.append(makeBar(openTime: openTs, open: 101.0, high: 106.40, low: 100.5, close: 101.2))
            } else if i == 28 {
                // Tue 04:00 UTC (Asia): Asia Low = 96.80
                bars.append(makeBar(openTime: openTs, open: 100.4, high: 100.8, low: 96.80, close: 100.5))
            } else if i == 31 {
                // Tue 07:00 UTC = 08:00 BST (London 07:00..10:00 Europe/London): London High = 108.10
                bars.append(makeBar(openTime: openTs, open: 101.0, high: 108.10, low: 100.6, close: 101.1))
            } else if i == 32 {
                // Tue 08:00 UTC = 09:00 BST (London): London Low = 95.40
                bars.append(makeBar(openTime: openTs, open: 100.3, high: 100.7, low: 95.40, close: 100.4))
            } else {
                bars.append(makeBar(openTime: openTs, open: base, high: base + 0.6, low: base - 0.6, close: base + 0.1))
            }
        }

        // At bar 28 (Tue 04:00..05:00 UTC), Asia is NOT finished yet -> Tue Asia H/L must NOT appear yet!
        let midAsiaPools = CausalLiquidityPoolDetector.detect(
            candles: bars,
            upTo: 28,
            intactSwingHighs: [],
            intactSwingLows: [],
            atr: 1.0,
            marketClass: .crypto
        )
        let tueAsiaAt28 = midAsiaPools.filter { $0.kind == .asiaHigh && $0.formedAtBarIndex == 27 }
        XCTAssertTrue(tueAsiaAt28.isEmpty, "In-progress Asia session must NEVER be emitted before 07:00 UTC close")

        // At bar 35 (Tue 11:00..12:00 UTC), Mon PDH/PDL, Tue Asia H/L, and Tue London H/L are all completed & intact!
        let eqHighs = [
            SwingPivot(index: 5, confirmedAtIndex: 8, price: 104.00, isHigh: true),
            SwingPivot(index: 20, confirmedAtIndex: 23, price: 104.08, isHigh: true) // diff 0.08 <= 0.15 * 1.0
        ]
        let eqLows = [
            SwingPivot(index: 6, confirmedAtIndex: 9, price: 98.00, isHigh: false),
            SwingPivot(index: 21, confirmedAtIndex: 24, price: 98.05, isHigh: false)
        ]

        let poolsAt35 = CausalLiquidityPoolDetector.detect(
            candles: bars,
            upTo: 35,
            intactSwingHighs: eqHighs,
            intactSwingLows: eqLows,
            atr: 1.0,
            marketClass: .crypto
        )
        let kinds = Set(poolsAt35.map(\.kind))
        XCTAssertTrue(kinds.contains(.pdh))
        XCTAssertTrue(kinds.contains(.pdl))
        XCTAssertTrue(kinds.contains(.asiaHigh))
        XCTAssertTrue(kinds.contains(.asiaLow))
        XCTAssertTrue(kinds.contains(.londonHigh))
        XCTAssertTrue(kinds.contains(.londonLow))
        XCTAssertTrue(kinds.contains(.equalHighs))
        XCTAssertTrue(kinds.contains(.equalLows))

        let pdh = try XCTUnwrap(poolsAt35.first { $0.kind == .pdh })
        XCTAssertEqual(pdh.price, 112.50, accuracy: 1e-9)
        XCTAssertTrue(pdh.isIntact)

        let eqh = try XCTUnwrap(poolsAt35.first { $0.kind == .equalHighs })
        XCTAssertEqual(eqh.touchCount, 2)
        XCTAssertEqual(eqh.price, 104.04, accuracy: 1e-9)

        // Strict bit-for-bit prefix invariance even if future bars 36..47 explode 10x
        let prefixOnly = Array(bars[0...35])
        let poolsPrefixOnly = CausalLiquidityPoolDetector.detect(
            candles: prefixOnly,
            intactSwingHighs: eqHighs,
            intactSwingLows: eqLows,
            atr: 1.0,
            marketClass: .crypto
        )
        var mutated = bars
        for j in 36..<48 {
            mutated[j] = makeBar(openTime: bars[j].openTimeEpochSeconds, open: 900, high: 1_200, low: 10, close: 1_050)
        }
        let poolsMutated = CausalLiquidityPoolDetector.detect(
            candles: mutated,
            upTo: 35,
            intactSwingHighs: eqHighs,
            intactSwingLows: eqLows,
            atr: 1.0,
            marketClass: .crypto
        )
        XCTAssertEqual(poolsAt35, poolsPrefixOnly)
        XCTAssertEqual(poolsMutated, poolsPrefixOnly)

        // TradeLevelCalculator fallback target magnet: when intact swings are empty, TP1 snaps to intact PDH pool inside [minTargetDist, maxTP1Dist]
        let sampleBars = [makeBar(openTime: Self.mondayUTC, open: 99.8, high: 100.3, low: 99.6, close: 100.0)]
        let poolMagnet = LiquidityPoolLevel(
            id: "liq-pdh-magnet",
            kind: .pdh,
            price: 101.80,
            bandLow: 101.75,
            bandHigh: 101.85,
            formedAtBarIndex: 0,
            formedAtEpochSeconds: Self.mondayUTC,
            isSwept: false
        )
        let ictWithPool = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: [],
            intactSwingHighs: [], intactSwingLows: [], liquidityPools: [poolMagnet]
        )
        let lv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long,
            candles: sampleBars,
            ict: ictWithPool,
            htfICT: nil,
            atr: 1.0,
            minimumRiskReward: 2.0,
            timeframe: .h1,
            marketClass: .forex
        ))
        XCTAssertEqual(lv.tp1, 101.80, accuracy: 1e-6, "TP1 should snap to intact buy-side liquidity pool magnet when no intact swing matches")
    }

    // MARK: - 6. MTFConfluenceAnalyzer

    func testMTFConfluenceAnalyzerWeightedAlignmentHTFFallbackAndCausality() {
        let up15m = makeTrendingBars(count: 60, startEpoch: Self.mondayUTC, step: 900, startPrice: 100.0, slopePerBar: 0.4)
        let up1H = makeTrendingBars(count: 60, startEpoch: Self.mondayUTC, step: 3_600, startPrice: 100.0, slopePerBar: 0.8)
        let down4H = makeTrendingBars(count: 60, startEpoch: Self.mondayUTC, step: 14_400, startPrice: 200.0, slopePerBar: -1.5)
        let down1D = makeTrendingBars(count: 60, startEpoch: Self.mondayUTC, step: 86_400, startPrice: 300.0, slopePerBar: -2.0)

        let snap = MTFConfluenceAnalyzer.analyze(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            candlesByTimeframe: [.m15: up15m, .h1: up1H, .h4: down4H, .d1: down1D],
            referenceDirection: .short
        )
        XCTAssertEqual(snap.availableCount, 4)
        XCTAssertFalse(snap.usedHTFFallback)
        XCTAssertEqual(snap.consensusDirection, .short) // 1D (0.35) + 4H (0.30) = 0.65 > 1H (0.20) + 15m (0.15) = 0.35
        XCTAssertEqual(snap.alignedCount, 2)
        XCTAssertEqual(snap.opposingCount, 2)
        XCTAssertEqual(snap.alignmentScore, 65.0, accuracy: 1e-6)

        // HTF fallback flag when 4H and 1D are absent
        let fallbackSnap = MTFConfluenceAnalyzer.analyze(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            candlesByTimeframe: [.m15: up15m, .h1: up1H],
            referenceDirection: .long
        )
        XCTAssertTrue(fallbackSnap.usedHTFFallback)
        XCTAssertEqual(fallbackSnap.availableCount, 2)
        XCTAssertEqual(fallbackSnap.alignmentScore, 100.0, accuracy: 1e-6)

        // Strict asOfEpochSeconds causality: appending catastrophic future bars strictly after cutoff changes nothing
        let cutoff = up1H[39].closeTimeEpochSeconds
        let truncated1H = Array(up1H[0...39])
        var futureCrash1H = truncated1H
        for k in 0..<20 {
            let t = cutoff + Double(k) * 3_600.0
            futureCrash1H.append(makeBar(openTime: t, step: 3_600, open: 20.0, high: 22.0, low: 5.0, close: 6.0))
        }
        let causalA = MTFConfluenceAnalyzer.analyze(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            candlesByTimeframe: [.h1: truncated1H],
            referenceDirection: .long,
            timeframes: [.h1],
            asOfEpochSeconds: cutoff
        )
        let causalB = MTFConfluenceAnalyzer.analyze(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            candlesByTimeframe: [.h1: futureCrash1H],
            referenceDirection: .long,
            timeframes: [.h1],
            asOfEpochSeconds: cutoff
        )
        XCTAssertEqual(causalA, causalB)
    }

    // MARK: - 7. Reliability Diagram, Calibration Drift & 2D Heatmaps

    func testConfidenceCalibratorReliabilityDiagramDriftAnd2DHeatmaps() throws {
        var records: [SignalOutcomeRecord] = []
        // Baseline 40 trades: 75% win rate at 0.75 predicted prob (well calibrated)
        for i in 0..<40 {
            let isWin = (i % 4 != 0)
            records.append(makeOutcome(
                id: "base-\(i)",
                prob: 0.75,
                status: isWin ? .hitTP1 : .hitSL,
                r: isWin ? 1.8 : -1.0,
                resolvedAt: Self.mondayUTC + Double(i) * 3_600.0,
                regime: .trending,
                killzone: .newYork,
                marketClass: .crypto,
                timeframe: .h1
            ))
        }
        // Recent 30 trades: severe regime shift — 30% win rate at 0.75 predicted prob -> Drift Alert!
        for i in 0..<30 {
            let isWin = (i % 10 < 3)
            records.append(makeOutcome(
                id: "rec-\(i)",
                prob: 0.75,
                status: isWin ? .hitTP1 : .hitSL,
                r: isWin ? 1.6 : -1.0,
                resolvedAt: Self.mondayUTC + Double(100 + i) * 3_600.0,
                regime: .meanReverting,
                killzone: .london,
                marketClass: .forex,
                timeframe: .h4
            ))
        }

        let bins = ConfidenceCalibrator.reliabilityDiagram(records: records, filter: .headlineFixed, calibrator: nil, binCount: 10)
        XCTAssertEqual(bins.count, 1)
        let bin = try XCTUnwrap(bins.first)
        XCTAssertEqual(bin.sampleCount, 70)
        XCTAssertEqual(bin.wins, 39)
        XCTAssertNotNil(bin.winRateCI)

        let drift = try XCTUnwrap(ConfidenceCalibrator.detectDrift(records: records, filter: .headlineFixed, recentWindow: 30))
        XCTAssertEqual(drift.baselineSampleCount, 40)
        XCTAssertEqual(drift.recentSampleCount, 30)
        XCTAssertTrue(drift.isDrifting)
        XCTAssertEqual(drift.statusLabel, "Drift Alert")
        XCTAssertLessThan(drift.winRateDelta, -0.35)
        XCTAssertGreaterThan(drift.brierDelta, 0.10)

        // Insufficient sample count returns nil
        XCTAssertNil(ConfidenceCalibrator.detectDrift(records: Array(records.prefix(25)), filter: .headlineFixed, recentWindow: 30))

        // 2D Heatmaps & CaseIterable conformance
        XCTAssertEqual(MarketRegime.allCases.count, 4)
        XCTAssertEqual(KillzoneSession.allCases.count, 9)

        let rkCells = WinRateBreakdown.byRegimeAndKillzone(records: records, filter: .headlineFixed)
        XCTAssertEqual(rkCells.count, 2)
        let mtCells = WinRateBreakdown.byMarketAndTimeframe(records: records, filter: .headlineFixed)
        XCTAssertEqual(mtCells.count, 2)

        let jWin = makeJournalTrade(id: "jw1", status: .winTP1, realizedR: 1.5, mfeR: 2.0, maeR: -0.2, regime: .trending, killzone: .london)
        let jLive = makeJournalTrade(id: "jl1", status: .loss, realizedR: -1.0, mfeR: 0.1, maeR: -1.0, regime: .trending, killzone: .london, touchedByLiveTick: true)
        let jCells = WinRateBreakdown.byRegimeAndKillzone(entries: [jWin, jLive], section: .strongSignals, includeLiveTicks: false)
        XCTAssertEqual(jCells.count, 1)
        XCTAssertEqual(jCells[0].totalResolved, 1)
        XCTAssertEqual(jCells[0].wins, 1)
    }

    // MARK: - 8. PositioningAnalyzer Multi-Venue & Anti-Lookahead Top-Trader Ratio

    func testPositioningAnalyzerMultiVenueTopTraderRatioAndAntiLookahead() throws {
        let bars = makeTrendingBars(count: 30, startEpoch: Self.mondayUTC, step: 3_600, startPrice: 60_000.0, slopePerBar: 10.0)
        let cutEpoch = bars[15].closeTimeEpochSeconds

        // ETH/USDT CFTC COT code 146021 already configured
        XCTAssertEqual(WatchlistDefaults.descriptor(for: "ETH/USDT")?.cftcContractCode, "146021")

        // Live multi-venue snapshot (Bybit) with top-trader ratio
        let liveSnap = OKXDerivativesSnapshot(
            instId: "BTCUSDT",
            currentFundingRate: 0.0001,
            nextFundingTimeEpochSeconds: nil,
            liveOpenInterestUSD: 1_500_000_000,
            fundingHistory: [],
            openInterestHistory: [],
            fetchedAtEpochSeconds: bars.last!.closeTimeEpochSeconds,
            venueName: "Bybit",
            longShortRatio: 0.55,
            topTraderLongShortRatio: 1.62,
            topTraderRatioHistory: [
                PositioningRatioPoint(timestampEpochSeconds: bars[10].closeTimeEpochSeconds, longShortRatio: 1.48)
            ]
        )
        let liveAssess = PositioningAnalyzer.analyzeOKX(snapshot: liveSnap, candles: bars, isLiveEvaluation: true)
        XCTAssertEqual(liveAssess.venueName, "Bybit")
        XCTAssertTrue(liveAssess.summary.hasPrefix("Bybit BTCUSDT:"))
        XCTAssertEqual(try XCTUnwrap(liveAssess.topTraderLongShortRatio), 1.62, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(liveAssess.retailLongShortRatio), 0.55, accuracy: 1e-9)
        XCTAssertEqual(liveAssess.proDirection, .long)
        XCTAssertEqual(liveAssess.retailCrowdDirection, .short)

        // Strict anti-lookahead in historical mode: live ratios & future history points MUST be ignored
        let histSnapA = OKXDerivativesSnapshot(
            instId: "BTC-USDT-SWAP",
            currentFundingRate: 0.0001,
            nextFundingTimeEpochSeconds: nil,
            liveOpenInterestUSD: nil,
            fundingHistory: [],
            openInterestHistory: [],
            fetchedAtEpochSeconds: cutEpoch,
            venueName: "OKX",
            longShortRatio: 2.50,
            topTraderLongShortRatio: 0.30, // opposing live ratio MUST NOT leak into bar 15
            topTraderRatioHistory: [
                PositioningRatioPoint(timestampEpochSeconds: bars[12].closeTimeEpochSeconds, longShortRatio: 1.50)
            ]
        )
        let histSnapB = OKXDerivativesSnapshot(
            instId: "BTC-USDT-SWAP",
            currentFundingRate: 0.0001,
            nextFundingTimeEpochSeconds: nil,
            liveOpenInterestUSD: nil,
            fundingHistory: [],
            openInterestHistory: [],
            fetchedAtEpochSeconds: bars.last!.closeTimeEpochSeconds,
            venueName: "OKX",
            longShortRatio: 0.25,
            topTraderLongShortRatio: 3.10,
            topTraderRatioHistory: [
                PositioningRatioPoint(timestampEpochSeconds: bars[12].closeTimeEpochSeconds, longShortRatio: 1.50),
                PositioningRatioPoint(timestampEpochSeconds: bars[25].closeTimeEpochSeconds, longShortRatio: 0.40) // future!
            ]
        )
        let histA = PositioningAnalyzer.analyzeOKX(snapshot: histSnapA, candles: Array(bars[0...15]), isLiveEvaluation: false)
        let histB = PositioningAnalyzer.analyzeOKX(snapshot: histSnapB, candles: bars, upTo: 15, isLiveEvaluation: false)
        XCTAssertEqual(histA, histB)
        XCTAssertEqual(try XCTUnwrap(histA.topTraderLongShortRatio), 1.50, accuracy: 1e-9)
        XCTAssertNil(histA.retailLongShortRatio)
    }

    // MARK: - 9. MacroSurpriseEngine Revision Z-Score & Regime Tags

    func testMacroSurpriseEngineRevisionZScoreAndRegimeTags() throws {
        let releaseEpoch = Self.mondayUTC + 12.5 * 3_600.0
        let nowEpoch = releaseEpoch + 600.0

        // Hot CPI (+0.3 vs forecast, +0.2 prior revision -> revisionZScore = +0.2 / 0.10 = +2.0)
        let hotCPI = EconomicEvent(
            semanticKey: "US|cpi|rev-test",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 3.5,
            forecast: 3.2,
            previous: 3.0,
            revisedPrevious: 3.2
        )
        // Weak NFP (actual 90K vs forecast 190K -> dovish realGrowth)
        let weakNFP = EconomicEvent(
            semanticKey: "US|nfp|rev-test",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US Nonfarm Payrolls",
            canonicalIndicator: .nfp,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 90.0,
            forecast: 190.0,
            previous: 185.0,
            revisedPrevious: 150.0
        )

        let cpiRes = try XCTUnwrap(MacroSurpriseEngine.evaluateSurprise(event: hotCPI, nowEpochSeconds: nowEpoch))
        XCTAssertEqual(try XCTUnwrap(cpiRes.revisionZScore), 2.0, accuracy: 1e-9)
        XCTAssertEqual(cpiRes.regimeTag, .hawkishInflationShock)

        // Unpublished event (actual == nil) must strictly return nil (never fabricate revisionZScore!)
        let unpublished = EconomicEvent(
            semanticKey: "US|cpi|unpub",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: nil,
            forecast: 3.2,
            previous: 3.0,
            revisedPrevious: 3.4
        )
        XCTAssertNil(MacroSurpriseEngine.evaluateSurprise(event: unpublished, nowEpochSeconds: nowEpoch))

        // Simultaneous hot CPI + weak NFP -> .stagflationShock + .mixedWhipsaw!
        let stagflationCluster = try XCTUnwrap(MacroSurpriseEngine.buildClusters(events: [hotCPI, weakNFP], nowEpochSeconds: nowEpoch).first)
        XCTAssertTrue(stagflationCluster.regimeTags.contains(.stagflationShock))
        XCTAssertEqual(stagflationCluster.primaryRegimeTag, .stagflationShock)
        XCTAssertEqual(try XCTUnwrap(stagflationCluster.maxRevisionZScore), 2.0, accuracy: 1e-9)

        // Simultaneous hot NFP + cooling Average Hourly Earnings -> .hotGrowthCoolingWages!
        let hotNFP = EconomicEvent(
            semanticKey: "US|nfp|hot",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US Nonfarm Payrolls",
            canonicalIndicator: .nfp,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 280.0,
            forecast: 190.0,
            previous: 185.0
        )
        let coolWages = EconomicEvent(
            semanticKey: "US|ahe|cool",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US Average Hourly Earnings m/m",
            canonicalIndicator: .averageHourlyEarnings,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: releaseEpoch,
            actual: 0.1,
            forecast: 0.3,
            previous: 0.3
        )
        let growthCoolCluster = try XCTUnwrap(MacroSurpriseEngine.buildClusters(events: [hotNFP, coolWages], nowEpochSeconds: nowEpoch).first)
        XCTAssertTrue(growthCoolCluster.regimeTags.contains(.hotGrowthCoolingWages))
    }

    // MARK: - 10. StrategyChartEvidenceBundle & Timestamp-First Zone Anchor

    func testStrategyChartEvidenceBundleAndTimestampFirstZoneLookup() throws {
        let bars = makeTrendingBars(count: 60, startEpoch: Self.mondayUTC, step: 3_600, startPrice: 500.0, slopePerBar: 1.5)
        let lastBar = try XCTUnwrap(bars.last)
        let targetOriginBar = bars[22]

        // Intentionally give a WRONG stale startBarIndex (999) while setting exact startEpochSeconds = bars[22].openTimeEpochSeconds
        let obOverlay = PriceZoneOverlay(
            id: "ob-persisted",
            label: "Bull OB",
            kind: .orderBlock,
            direction: .long,
            top: targetOriginBar.high,
            bottom: targetOriginBar.low,
            startBarIndex: 999,
            startEpochSeconds: targetOriginBar.openTimeEpochSeconds
        )
        let signal = TradeSignal(
            id: "sig-bundle-1",
            fingerprint: "BTC/USDT|1h|STRONG_SIGNAL|long|1",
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
            generatedAtEpochSeconds: lastBar.closeTimeEpochSeconds + 5.0,
            barCloseEpochSeconds: lastBar.closeTimeEpochSeconds,
            levels: nil,
            alignedStrategies: [
                StrategyContribution(id: "ict_order_block", name: "Bullish Order Block", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.59, detail: "OB"),
                StrategyContribution(id: "momentum_ema_pullback", name: "EMA Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "EMA")
            ],
            rejectionReasons: [],
            psychologyReport: PsychologyReport(
                signalCategory: .strongSignal,
                proDirection: .long,
                retailCrowdDirection: .short,
                provenanceBadge: "Structure",
                whatHappened: "Trend bounce.",
                beginnerPsychology: "Wait for close.",
                proPsychology: "Continuation.",
                behavioralBadges: [],
                evidence: []
            ),
            overlays: ChartOverlayData(zones: [obOverlay]),
            recentCandles: Array(bars.suffix(48)),
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: "Fixture"
        )

        let bundle = StrategyChartEvidenceBuilder.buildBundle(for: signal, chartCandles: bars, chartTimeframe: .h1)
        XCTAssertEqual(bundle.signalID, signal.id)
        XCTAssertEqual(bundle.chips.count, 2)
        let obEv = try XCTUnwrap(bundle.evidence(for: "ict_order_block"))
        XCTAssertEqual(obEv.causalCandles.first?.barEpochSeconds, targetOriginBar.openTimeEpochSeconds)
        XCTAssertNotNil(bundle.evidence(for: "momentum_ema_pullback"))

        // Codable lossless round-trip
        let data = try JSONEncoder().encode(bundle)
        let decoded = try JSONDecoder().decode(StrategyChartEvidenceBundle.self, from: data)
        XCTAssertEqual(decoded, bundle)
    }

    // MARK: - 11. Next Session Open & Session-Paused TradFi Countdowns

    func testNextSessionOpenAndSessionPausedTradFiCountdowns() throws {
        let nyCal = MarketHolidayCalendar.newYorkCalendar
        // Fri 2026-07-10 18:00 EDT (closed weekend for FX, Indices, Metals, Stocks)
        let friEvening = try XCTUnwrap(nyCal.date(from: DateComponents(year: 2026, month: 7, day: 10, hour: 18, minute: 0))).timeIntervalSince1970

        let fxReopen = try XCTUnwrap(MarketHolidayCalendar.nextSessionOpen(marketClass: .forex, after: friEvening))
        XCTAssertEqual(MarketHolidayCalendar.formatNextReopenLabel(epochSeconds: fxReopen), "Sun 17:00 ET")

        let idxReopen = try XCTUnwrap(MarketHolidayCalendar.nextSessionOpen(marketClass: .indices, after: friEvening))
        XCTAssertEqual(MarketHolidayCalendar.formatNextReopenLabel(epochSeconds: idxReopen), "Sun 18:00 ET")

        let stockReopen = try XCTUnwrap(MarketHolidayCalendar.nextSessionOpen(marketClass: .stocks, after: friEvening))
        XCTAssertEqual(MarketHolidayCalendar.formatNextReopenLabel(epochSeconds: stockReopen), "Mon 09:30 ET")

        // Good Friday 2026 is Apr 3, 2026 -> Thu Apr 2 17:00 EDT must skip Good Friday + Weekend to Mon Apr 6 09:30 ET!
        let thuBeforeGoodFriday = try XCTUnwrap(nyCal.date(from: DateComponents(year: 2026, month: 4, day: 2, hour: 17, minute: 0))).timeIntervalSince1970
        let postHolidayStockOpen = try XCTUnwrap(MarketHolidayCalendar.nextSessionOpen(marketClass: .stocks, after: thuBeforeGoodFriday))
        let postHolidayComps = nyCal.dateComponents([.year, .month, .day, .hour, .minute], from: Date(timeIntervalSince1970: postHolidayStockOpen))
        XCTAssertEqual(postHolidayComps.month, 4)
        XCTAssertEqual(postHolidayComps.day, 6)
        XCTAssertEqual(postHolidayComps.hour, 9)
        XCTAssertEqual(postHolidayComps.minute, 30)

        // Crypto is 24/7 -> nil
        XCTAssertNil(MarketHolidayCalendar.nextSessionOpen(marketClass: .crypto, after: friEvening))

        // SessionCalendar wrapper + TradeValidityEvaluator paused TradFi countdown
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        XCTAssertEqual(SessionCalendar.nextSessionOpen(for: eurusd, after: friEvening), fxReopen)

        let countdown = TradeValidityEvaluator.sessionCountdown(
            symbol: "EUR/USD",
            marketClass: .forex,
            remainingValiditySeconds: 18_000,
            nowEpochSeconds: friEvening
        )
        XCTAssertTrue(countdown.isPausedForMarketClose)
        XCTAssertEqual(countdown.nextSessionOpenEpochSeconds, fxReopen)
        XCTAssertEqual(countdown.label, "Paused · Market Closed (Resumes Sun 17:00 ET)")

        // TradeValidityEvaluator.evaluate keeps .invalidDoNotTrade + .marketClosed while attaching paused countdown metadata
        let fxSignal = TradeSignal(
            id: "fx-weekend",
            fingerprint: "EUR/USD|1h|STRONG_SIGNAL|long|1",
            symbol: "EUR/USD",
            displayName: "EUR/USD",
            marketClass: .forex,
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
            generatedAtEpochSeconds: friEvening - 3_600,
            barCloseEpochSeconds: friEvening - 3_600,
            levels: TradeLevels(
                entryLow: 1.0990, entryHigh: 1.1010, entryMid: 1.1000,
                stopLoss: 1.0950, tp1: 1.1100, tp2: 1.1150,
                riskPercent: 0.45, reward1Percent: 0.91, reward2Percent: 1.36,
                riskRewardRatio: 2.0, tp2RiskRewardRatio: 3.0, isTP2Enabled: true
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: PsychologyReport(
                signalCategory: .strongSignal, proDirection: .long, retailCrowdDirection: .short,
                provenanceBadge: "Structure", whatHappened: "Setup", beginnerPsychology: "Wait",
                proPsychology: "Hold", behavioralBadges: [], evidence: []
            ),
            overlays: ChartOverlayData(),
            recentCandles: [],
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: "Yahoo"
        )
        let assessment = TradeValidityEvaluator.evaluate(
            signal: fxSignal,
            context: TradeValidityContext(
                nowEpochSeconds: friEvening,
                isMarketOpen: false,
                marketClosedReason: "Weekend"
            )
        )
        XCTAssertEqual(assessment.status, .invalidDoNotTrade)
        XCTAssertEqual(assessment.primaryReasonCode, .marketClosed)
        XCTAssertTrue(assessment.isTimerPausedForMarketClose)
        XCTAssertEqual(assessment.nextSessionOpenEpochSeconds, fxReopen)
        XCTAssertEqual(assessment.sessionCountdownLabel, "Paused · Market Closed (Resumes Sun 17:00 ET)")
    }

    // MARK: - 12. PortfolioHeatEstimator

    func testPortfolioHeatEstimatorExactMathHedgeClusterAndMarginalImpact() throws {
        // Empty portfolio
        let empty = PortfolioHeatEstimator.estimate(positions: [])
        XCTAssertEqual(empty.positionCount, 0)
        XCTAssertEqual(empty.correlatedHeatPercent, 0.0, accuracy: 1e-9)
        XCTAssertEqual(empty.heatLevel, .low)

        // Exact same-symbol hedge (+1% LONG BTC + 1% SHORT BTC -> 0.0% correlated heat!)
        let hedged = PortfolioHeatEstimator.estimate(positions: [
            PortfolioHeatPosition(id: "btc-l", symbol: "BTC/USDT", marketClass: .crypto, direction: .long, riskPercent: 1.0),
            PortfolioHeatPosition(id: "btc-s", symbol: "BTC/USDT", marketClass: .crypto, direction: .short, riskPercent: 1.0)
        ])
        XCTAssertEqual(hedged.undiversifiedRiskPercent, 2.0, accuracy: 1e-9)
        XCTAssertEqual(hedged.correlatedHeatPercent, 0.0, accuracy: 1e-9)
        XCTAssertEqual(hedged.diversificationRatio, 0.0, accuracy: 1e-9)

        // Independent uncorrelated clusters (BTC Crypto-Beta vs EUR/USD USD -> rho = 0 -> sqrt(1^2 + 1^2) = sqrt(2)!)
        let uncorrelated = PortfolioHeatEstimator.estimate(positions: [
            PortfolioHeatPosition(symbol: "BTC/USDT", marketClass: .crypto, direction: .long, riskPercent: 1.0),
            PortfolioHeatPosition(symbol: "EUR/USD", marketClass: .forex, direction: .long, riskPercent: 1.0)
        ])
        XCTAssertEqual(uncorrelated.correlatedHeatPercent, sqrt(2.0), accuracy: 1e-9)
        XCTAssertLessThan(uncorrelated.correlatedHeatPercent, uncorrelated.undiversifiedRiskPercent)

        // Inverse-quoted stacked -USD risk: LONG EUR/USD (USD sign -1, dir +1 -> -USD) + SHORT USD/JPY (USD sign +1, dir -1 -> -USD)
        // Fallback rho = (-1)*(+1)*0.75 = -0.75; w = [+1, -1]; w^T R w = 1 + 1 + 2*(+1)*(-1)*(-0.75) = 3.5 -> sqrt(3.5) ≈ 1.8708%
        let stackedUSD = PortfolioHeatEstimator.estimate(
            positions: [
                PortfolioHeatPosition(symbol: "EUR/USD", marketClass: .forex, direction: .long, riskPercent: 1.0),
                PortfolioHeatPosition(symbol: "USD/JPY", marketClass: .forex, direction: .short, riskPercent: 1.0)
            ],
            accountBalance: 10_000.0,
            fallbackClusterCorrelation: 0.75
        )
        XCTAssertEqual(stackedUSD.correlatedHeatPercent, sqrt(3.5), accuracy: 1e-6)
        XCTAssertEqual(stackedUSD.usedFallbackClusterPairs, 1)
        XCTAssertEqual(try XCTUnwrap(stackedUSD.estimatedRiskAccount), 10_000.0 * sqrt(3.5) / 100.0, accuracy: 1e-4)
        XCTAssertFalse(stackedUSD.clusterWarnings.isEmpty)
        XCTAssertEqual(stackedUSD.clusterWarnings.first?.clusterName, "USD")

        // Marginal impact: adding correlated ETH LONG to BTC LONG increases heat more than adding uncorrelated EUR/USD LONG
        let baseBTC = [PortfolioHeatPosition(symbol: "BTC/USDT", marketClass: .crypto, direction: .long, riskPercent: 2.0)]
        let addETH = PortfolioHeatEstimator.evaluateMarginalImpact(
            existing: baseBTC,
            candidate: PortfolioHeatPosition(symbol: "ETH/USDT", marketClass: .crypto, direction: .long, riskPercent: 2.0)
        )
        let addEUR = PortfolioHeatEstimator.evaluateMarginalImpact(
            existing: baseBTC,
            candidate: PortfolioHeatPosition(symbol: "EUR/USD", marketClass: .forex, direction: .long, riskPercent: 2.0)
        )
        XCTAssertGreaterThan(addETH.marginalHeatDeltaPercent, addEUR.marginalHeatDeltaPercent)
        XCTAssertLessThanOrEqual(addETH.afterReport.correlatedHeatPercent, addETH.afterReport.undiversifiedRiskPercent)

        // Pairwise non-PSD asynchronous candle correlation matrix triggers pure-Swift Jacobi PSD projection cleanly
        var seriesA: [Candle] = []
        var seriesB: [Candle] = []
        var seriesC: [Candle] = []
        var pA = 100.0
        var pB = 100.0
        var pC = 100.0
        for i in 0..<75 {
            let t = Self.mondayUTC + Double(i) * 3_600.0
            let stepWave = (i % 2 == 0) ? 0.015 : -0.012
            if i < 50 {
                // Window 1 (0..<50): A and B move together (+0.95), C absent -> overlap A-B
                pA *= (1.0 + stepWave)
                pB *= (1.0 + stepWave * 0.98)
                seriesA.append(makeBar(openTime: t, open: pA, high: pA * 1.005, low: pA * 0.995, close: pA))
                seriesB.append(makeBar(openTime: t, open: pB, high: pB * 1.005, low: pB * 0.995, close: pB))
            } else {
                // Window 2 (50..<75): A and C move together (+0.98), B and C move oppositely (-0.98)
                pA *= (1.0 + stepWave)
                pC *= (1.0 + stepWave * 0.99)
                pB *= (1.0 - stepWave * 0.99)
                seriesA.append(makeBar(openTime: t, open: pA, high: pA * 1.005, low: pA * 0.995, close: pA))
                seriesB.append(makeBar(openTime: t, open: pB, high: pB * 1.005, low: pB * 0.995, close: pB))
                seriesC.append(makeBar(openTime: t, open: pC, high: pC * 1.005, low: pC * 0.995, close: pC))
            }
        }
        let nonPSDReport = PortfolioHeatEstimator.estimate(
            positions: [
                PortfolioHeatPosition(symbol: "SYM_A", marketClass: .stocks, direction: .long, riskPercent: 1.5),
                PortfolioHeatPosition(symbol: "SYM_B", marketClass: .stocks, direction: .long, riskPercent: 1.5),
                PortfolioHeatPosition(symbol: "SYM_C", marketClass: .stocks, direction: .long, riskPercent: 1.5)
            ],
            candlesBySymbol: ["SYM_A": seriesA, "SYM_B": seriesB, "SYM_C": seriesC]
        )
        XCTAssertTrue(nonPSDReport.correlatedHeatPercent.isFinite)
        XCTAssertGreaterThanOrEqual(nonPSDReport.correlatedHeatPercent, 0.0)
        XCTAssertLessThanOrEqual(nonPSDReport.correlatedHeatPercent, nonPSDReport.undiversifiedRiskPercent + 1e-9)
        XCTAssertEqual(nonPSDReport.usedLiveCorrelationPairs, 3)
    }
}
