import Foundation
import XCTest
@testable import SignalEngine

final class Sprint2Track2CTests: XCTestCase {

    // MARK: - Helpers

    private func makeBar(
        index: Int,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 1_000.0,
        step: TimeInterval = 3_600.0,
        baseEpoch: TimeInterval = 1_760_000_000
    ) -> Candle {
        let t = baseEpoch + Double(index) * step
        return Candle(
            openTimeEpochSeconds: t,
            closeTimeEpochSeconds: t + step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: true
        )
    }

    private func makeTradeSignal(
        id: String = "sig-2c-test",
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        trapDirection: TrapDirection? = nil,
        candles: [Candle],
        strategies: [StrategyContribution] = [],
        traps: [BehavioralTrap] = [],
        zones: [PriceZoneOverlay] = [],
        structureEvents: [StructureOverlayEvent] = [],
        equilibriumPrice: Double? = nil,
        postNewsCatalystBadge: String? = nil,
        behavioralBadges: [String] = [],
        evidence: [BehavioralEvidence] = [],
        orderFlowStatus: String = "off",
        orderFlowSummary: ChartOrderFlowSummary? = nil,
        recentCandlesOverride: [Candle]? = nil
    ) -> TradeSignal {
        let last = candles.last!
        let isLong = (direction != .short)
        let lv = TradeLevels(
            entryLow: last.close - 0.4,
            entryHigh: last.close + 0.4,
            entryMid: last.close,
            stopLoss: isLong ? last.close - 2.0 : last.close + 2.0,
            tp1: isLong ? last.close + 4.0 : last.close - 4.0,
            tp2: isLong ? last.close + 7.0 : last.close - 7.0,
            riskPercent: 2.0,
            reward1Percent: 4.0,
            reward2Percent: 7.0,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true
        )
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: PositioningProvenance.structureVolumeWickProxy.rawValue,
            whatHappened: "Test thesis.",
            beginnerPsychology: "Retail chased.",
            proPsychology: "Institutions positioned cleanly.",
            behavioralBadges: behavioralBadges,
            evidence: evidence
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
            trapDirection: trapDirection,
            tier: category == .strongSignal ? .aPlusInstitutional : (category == .trapAlert ? .trapWarning : .weakFiltered),
            confidencePercent: 82.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: last.closeTimeEpochSeconds + 5.0,
            barCloseEpochSeconds: last.closeTimeEpochSeconds,
            levels: lv,
            alignedStrategies: strategies,
            rejectionReasons: [],
            psychologyReport: psych,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: ChartOverlayData(
                zones: zones,
                traps: traps,
                structureEvents: structureEvents,
                equilibriumPrice: equilibriumPrice,
                ema20: last.close * 0.995,
                ema50: last.close * 0.985,
                ema200: last.close * 0.96
            ),
            recentCandles: recentCandlesOverride ?? Array(candles.suffix(48)),
            dataProvider: "TestFeed",
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary
        )
    }

    // MARK: - 1. TrapLifecycleEngine & BehavioralTrap

    func testTrapLifecyclePostNewsPrefixInvarianceAntiLookaheadAndCurrencyScope() throws {
        let base: TimeInterval = 1_760_000_000
        var bars: [Candle] = []
        for i in 0..<20 {
            bars.append(makeBar(index: i, open: 100.0, high: 101.0, low: 99.0, close: 100.2, baseEpoch: base))
        }
        // Bar 20: 1H bar [base+20h, base+21h] with sharp upper-wick reversal (>= 1.4x ATR, upperWick >= 45%, close < open)
        let bar20Open = base + 20.0 * 3_600.0
        let bar20Close = base + 21.0 * 3_600.0
        bars.append(makeBar(index: 20, open: 100.5, high: 106.0, low: 99.5, close: 99.8, baseEpoch: base))

        // (a) Strict `< bar.closeTimeEpochSeconds` anti-lookahead: release exactly AT bar20Close MUST NOT match bar 20!
        let exactCloseEvent = EconomicEvent(
            semanticKey: "US|cpi|exact-close",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: bar20Close,
            actual: 3.5,
            forecast: 3.0,
            supportsActualRelease: true
        )
        let exactCloseImpulses = MacroSurpriseEngine.buildClusters(
            events: [exactCloseEvent],
            nowEpochSeconds: bar20Close + 60.0,
            ttlOverrideSeconds: 48.0 * 3_600.0
        )
        let lookaheadTraps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars),
            recentNewsImpulses: exactCloseImpulses,
            enabled: [.trapNewsWhipsaw]
        )
        XCTAssertTrue(lookaheadTraps.isEmpty, "Release at exact bar.closeTimeEpochSeconds must NEVER trigger lookahead trap on prior bar")

        // (b) Currency scoping: JPY macro impulse inside bar 20 MUST NOT trigger on BTC/USDT (USD-only)
        let jpyEvent = EconomicEvent(
            semanticKey: "JP|cpi|1",
            source: .biquote,
            countryCode: "JP",
            currency: "JPY",
            name: "Tokyo CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: bar20Open + 1_800.0,
            actual: 3.1,
            forecast: 2.5,
            supportsActualRelease: true
        )
        let jpyImpulses = MacroSurpriseEngine.buildClusters(
            events: [jpyEvent],
            nowEpochSeconds: bar20Close + 60.0,
            ttlOverrideSeconds: 48.0 * 3_600.0
        )
        let leakedTraps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars),
            recentNewsImpulses: jpyImpulses,
            enabled: [.trapNewsWhipsaw]
        )
        XCTAssertTrue(leakedTraps.isEmpty, "JPY release must NEVER leak onto BTC/USDT post-news whipsaw traps")

        // (c) Prefix invariance past 2h/4h directional catalyst TTL + returnedAtEpochSeconds stamping
        let usdEvent = EconomicEvent(
            semanticKey: "US|cpi|in-bar",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: bar20Open + 1_800.0,
            actual: 3.5,
            forecast: 3.0,
            supportsActualRelease: true
        )
        let impulsesAt20 = TrapLifecycleEngine.buildTrapMacroImpulses(
            events: [usdEvent],
            exposedCurrencies: ["USD"],
            upToEpochSeconds: bar20Close
        )
        let trapsAt20 = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars),
            recentNewsImpulses: impulsesAt20,
            enabled: [.trapNewsWhipsaw]
        )
        let triggerTrap = try XCTUnwrap(trapsAt20.first { $0.triggerBarIndex == 20 && $0.triggerKind == .postNewsWhipsawTrap })
        XCTAssertEqual(triggerTrap.state, .trigger)

        // Append 5 hours of bars (> 2h CPI TTL and > 4h default TTL), with bar 24 retesting trap level without closing through
        bars.append(makeBar(index: 21, open: 99.8, high: 100.8, low: 98.5, close: 99.0, baseEpoch: base))
        bars.append(makeBar(index: 22, open: 99.0, high: 100.0, low: 98.0, close: 98.8, baseEpoch: base))
        bars.append(makeBar(index: 23, open: 98.8, high: 99.9, low: 98.2, close: 99.1, baseEpoch: base))
        let retestBar = makeBar(index: 24, open: 99.1, high: triggerTrap.level + 0.4, low: 98.9, close: triggerTrap.level - 0.5, baseEpoch: base)
        bars.append(retestBar)
        bars.append(makeBar(index: 25, open: 100.0, high: 100.5, low: 98.0, close: 98.5, baseEpoch: base))

        let impulsesAt25 = TrapLifecycleEngine.buildTrapMacroImpulses(
            events: [usdEvent],
            exposedCurrencies: ["USD"],
            upToEpochSeconds: bars.last!.closeTimeEpochSeconds
        )
        let trapsAt25 = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: bars),
            recentNewsImpulses: impulsesAt25,
            enabled: [.trapNewsWhipsaw]
        )
        let persistedTrap = try XCTUnwrap(trapsAt25.first { $0.triggerBarIndex == 20 && $0.triggerKind == .postNewsWhipsawTrap })
        XCTAssertEqual(persistedTrap.state, .returned, "Post-news trap must survive past 2h/4h catalyst TTL via 48h history window")
        XCTAssertEqual(persistedTrap.returnedAtBarIndex, 24)
        XCTAssertEqual(persistedTrap.returnedAtEpochSeconds, retestBar.closeTimeEpochSeconds)

        // Verify exact prefix invariance at index 20 when given full 26-bar array with `upTo: 20`
        let prefixUpTo20 = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: bars,
            ict: CausalICTDetector.analyze(candles: Array(bars[0...20])),
            recentNewsImpulses: impulsesAt25,
            upTo: 20,
            enabled: [.trapNewsWhipsaw]
        )
        XCTAssertEqual(prefixUpTo20, trapsAt20, "TrapLifecycleEngine must remain strictly prefix-invariant")

        // BehavioralTrap Codable round-trip & legacy decode missing `returnedAtEpochSeconds`
        let encoded = try JSONEncoder().encode(persistedTrap)
        let decoded = try JSONDecoder().decode(BehavioralTrap.self, from: encoded)
        XCTAssertEqual(decoded.returnedAtEpochSeconds, retestBar.closeTimeEpochSeconds)
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        json.removeValue(forKey: "returnedAtEpochSeconds")
        let legacyDecoded = try JSONDecoder().decode(BehavioralTrap.self, from: try JSONSerialization.data(withJSONObject: json))
        XCTAssertNil(legacyDecoded.returnedAtEpochSeconds)
    }

    func testTrapLifecycleWeekendSurvivalDailyBarLifetimeCoOccurrenceAndDynamicOslerStep() throws {
        // 1. TradFi weekend survival: 64h wall-clock gap between Friday bar 25 and Monday bar 26 MUST NOT expire a 1H trap
        let fridayBase: TimeInterval = 1_760_000_000
        var weekendBars: [Candle] = []
        for i in 0..<25 {
            weekendBars.append(makeBar(index: i, open: 992, high: 996, low: 988, close: 993, baseEpoch: fridayBase))
        }
        weekendBars.append(makeBar(index: 25, open: 995, high: 1008, low: 994, close: 996, baseEpoch: fridayBase))
        // Monday bar 26: 64 hours after Friday close
        let mondayOpen = weekendBars.last!.closeTimeEpochSeconds + 64.0 * 3_600.0
        weekendBars.append(Candle(
            openTimeEpochSeconds: mondayOpen,
            closeTimeEpochSeconds: mondayOpen + 3_600.0,
            open: 995, high: 998, low: 990, close: 992, volume: 1_000, isClosed: true
        ))
        let weekendTraps = TrapLifecycleEngine.evaluate(
            symbol: "US500",
            roundNumberStep: 1_000.0,
            candles: weekendBars,
            ict: CausalICTDetector.analyze(candles: weekendBars),
            enabled: [.trapOslerRoundNumber]
        )
        let mondayTrap = try XCTUnwrap(weekendTraps.first { $0.triggerBarIndex == 25 })
        XCTAssertEqual(mondayTrap.state, .active, "Closed-bar-count expiry must keep Friday TradFi traps active across 64h weekend gaps")

        // 2. 1D lifetime lasts 10 closed bars (not 3 bars!) and expires strictly on bar +11
        var dailyBars: [Candle] = []
        for i in 0..<20 {
            dailyBars.append(makeBar(index: i, open: 992, high: 996, low: 988, close: 993, step: 86_400.0, baseEpoch: fridayBase))
        }
        dailyBars.append(makeBar(index: 20, open: 995, high: 1008, low: 994, close: 996, step: 86_400.0, baseEpoch: fridayBase))
        for i in 21...30 {
            dailyBars.append(makeBar(index: i, open: 994, high: 997, low: 989, close: 992, step: 86_400.0, baseEpoch: fridayBase))
        }
        let dailyAtBar30 = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: dailyBars,
            ict: CausalICTDetector.analyze(candles: dailyBars),
            enabled: [.trapOslerRoundNumber]
        )
        XCTAssertEqual(dailyAtBar30.first { $0.triggerBarIndex == 20 }?.state, .active, "1D trap must remain active through 10 closed bars")
        dailyBars.append(makeBar(index: 31, open: 994, high: 997, low: 989, close: 992, step: 86_400.0, baseEpoch: fridayBase))
        let dailyAtBar31 = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: dailyBars,
            ict: CausalICTDetector.analyze(candles: dailyBars),
            enabled: [.trapOslerRoundNumber]
        )
        XCTAssertEqual(dailyAtBar31.first { $0.triggerBarIndex == 20 }?.state, .invalid, "1D trap must expire on closed bar 11 (>10)")

        // 3. Co-occurring Osler + ICT Liquidity Swing Sweep on the same bar MUST BOTH emit (no cross-kind continue!)
        let syntheticICT = ICTAnalysis(
            swings: [],
            structureBreaks: [],
            fvgs: [],
            orderBlocks: [],
            liquiditySweeps: [
                LiquiditySweep(reversalDirection: .short, sweptLevel: 1000.0, sweepBarIndex: 25, extremePrice: 1008.0, pierceDepth: 8.0)
            ],
            currentStructureBias: .neutral,
            equilibriumPrice: nil,
            dealingRangeHigh: nil,
            dealingRangeLow: nil,
            dealingZone: nil,
            contributions: []
        )
        let concurrentTraps = TrapLifecycleEngine.evaluate(
            symbol: "BTC/USDT",
            roundNumberStep: 1_000.0,
            candles: Array(weekendBars[0...25]),
            ict: syntheticICT,
            enabled: [.trapOslerRoundNumber, .trapLiquiditySwingSweep]
        )
        XCTAssertTrue(concurrentTraps.contains { $0.triggerBarIndex == 25 && $0.triggerKind == .oslerRoundNumberSweep })
        XCTAssertTrue(concurrentTraps.contains { $0.triggerBarIndex == 25 && $0.triggerKind == .liquiditySwingSweep })

        // 4. Dynamic ATR-scaled Osler step: baseStep 10 on ATR 60 scales up to 50.0 (not noisy $10 hits)
        XCTAssertEqual(TrapLifecycleEngine.effectiveOslerStep(baseStep: 10.0, atr: 60.0), 50.0, accuracy: 1e-9)
        XCTAssertEqual(TrapLifecycleEngine.effectiveOslerStep(baseStep: 1_000.0, atr: 400.0), 1_000.0, accuracy: 1e-9)
    }

    // MARK: - 2. PositioningAnalyzer (OKX Reconciliation, 1Dutc Step-Back & CFTC COT)

    func testOKXShortSqueezeOverheatedFundingReconciliationAndGenuine1DutcStepBack() {
        let day0: TimeInterval = 1_760_000_000
        // 38 hours of rising 1H candles (day0 00:00 -> day1 14:00)
        let bars = (0..<38).map { i in
            let p = 60_000.0 + Double(i) * 120.0
            return makeBar(index: i, open: p, high: p + 80, low: p - 60, close: p + 100, step: 3_600.0, baseEpoch: day0)
        }
        // Genuine 86,400s-spaced 1Dutc OI points at day0 00:00 and day1 00:00 (evaluated at day1 14:00!)
        let oiPoints = [
            OKXOpenInterestPoint(timestampEpochSeconds: day0, openInterestContracts: 50_000, openInterestCoin: 500, openInterestUSD: 3_000_000_000, period: "1Dutc"),
            OKXOpenInterestPoint(timestampEpochSeconds: day0 + 86_400.0, openInterestContracts: 45_000, openInterestCoin: 450, openInterestUSD: 2_700_000_000, period: "1Dutc")
        ]
        // Extreme positive funding (+8 bps) colliding with Short Squeeze
        let snapConflict = OKXDerivativesSnapshot(
            instId: "BTC-USDT-SWAP",
            currentFundingRate: 0.0008,
            nextFundingTimeEpochSeconds: day0 + 40 * 3_600,
            liveOpenInterestUSD: 2_700_000_000,
            fundingHistory: [],
            openInterestHistory: oiPoints,
            fetchedAtEpochSeconds: day0 + 38 * 3_600
        )

        let pos = PositioningAnalyzer.analyzeOKX(snapshot: snapConflict, candles: bars, timeframe: .h1)
        XCTAssertNotNil(pos.oiChangePercent, "Genuine 86,400s 1Dutc OI evaluated at 14:00 UTC must step back to causalOI[count-2], not drop to nil")
        XCTAssertEqual(pos.oiChangePercent ?? 0, -10.0, accuracy: 1e-6)
        XCTAssertEqual(pos.priceOIDivergence, .shortSqueeze)
        XCTAssertEqual(pos.proDirection, .neutral, "Short Squeeze + Extreme Positive Funding conflict must reconcile to .neutral")
        XCTAssertTrue(pos.badges.contains("Short Squeeze · Funding Overheated"))
        XCTAssertFalse(pos.badges.contains("Short Squeeze") && pos.badges.contains("Overcrowded Retail Longs"), "Must NEVER emit mutually contradictory badges")
    }

    func testCFTCCOTMultiCurrencyInversionStalenessCapRetailFallbackAndTFFLabel() throws {
        let now: TimeInterval = 1_760_500_000
        let freshPub = now - 3.0 * 86_400.0

        // 1. CHF (092741), CAD (090741), MXN (095741) invert institutional net long -> spot USD/Foreign SHORT
        for code in ["092741", "090741", "095741"] {
            let rec = CFTCCOTRecord(
                contractCode: code,
                marketName: "CME FX \(code)",
                dataset: .tradersInFinancialFutures,
                reportDateEpochSeconds: freshPub - 3 * 86_400,
                publishedAtEpochSeconds: freshPub,
                openInterest: 100_000,
                institutionalLong: 70_000,
                institutionalShort: 20_000, // net long foreign currency futures
                nonReportableLong: 5_000,
                nonReportableShort: 20_000  // net short foreign currency futures -> inverted spot retail LONG
            )
            let assessed = try XCTUnwrap(PositioningAnalyzer.analyzeCFTCCOT(records: [rec], asOfEpochSeconds: now))
            XCTAssertEqual(assessed.proDirection, .short, "Contract \(code) must invert to USD/FX SHORT")
            XCTAssertEqual(assessed.retailCrowdDirection, .long, "<4 record fallback must invert non-reportable net short to spot LONG")
            XCTAssertTrue(assessed.summary.contains("Leveraged Funds / Asset Managers"), "TFF dataset must NOT mislabel as Managed Money")
            XCTAssertFalse(assessed.summary.contains("Managed Money"))
        }

        // 2. Extreme TFF institutional percentile badge must NOT say "Managed Money"
        let tffRecords: [CFTCCOTRecord] = (0..<10).map { (i: Int) -> CFTCCOTRecord in
            let reportDate = freshPub - Double(10 - i) * 7.0 * 86_400.0
            let publishedAt = freshPub - Double(9 - i) * 7.0 * 86_400.0
            let instLong = 60_000.0 + Double(i) * 10_000.0
            return CFTCCOTRecord(
                contractCode: "099741",
                marketName: "EURO FX",
                dataset: .tradersInFinancialFutures,
                reportDateEpochSeconds: reportDate,
                publishedAtEpochSeconds: publishedAt,
                openInterest: 200_000,
                institutionalLong: instLong,
                institutionalShort: 40_000,
                nonReportableLong: 20_000,
                nonReportableShort: 25_000
            )
        }
        let tffAssessed = try XCTUnwrap(PositioningAnalyzer.analyzeCFTCCOT(records: tffRecords, asOfEpochSeconds: now))
        XCTAssertTrue(tffAssessed.badges.contains("Leveraged Funds / Asset Managers Net Long Extreme"))
        XCTAssertFalse(tffAssessed.badges.contains { $0.contains("Managed Money") })

        // 3. Stale COT record (> 21 days old) must return nil
        let staleRecord = CFTCCOTRecord(
            contractCode: "088691",
            marketName: "GOLD - COMEX",
            dataset: .disaggregatedFuturesOnly,
            reportDateEpochSeconds: now - 35 * 86_400,
            publishedAtEpochSeconds: now - 25 * 86_400,
            openInterest: 500_000,
            institutionalLong: 300_000,
            institutionalShort: 100_000,
            nonReportableLong: 20_000,
            nonReportableShort: 10_000
        )
        XCTAssertNil(PositioningAnalyzer.analyzeCFTCCOT(records: [staleRecord], asOfEpochSeconds: now), "COT older than 21 days must be rejected as stale")
    }

    // MARK: - 3. PsychologyReportBuilder (Verified Strong-Only Audit, Per-Symbol Cadence & JPY Precision)

    func testPsychologyReportBuilderAuditExcludesContaminatedRecordsAndUsesPerSymbolCadence() {
        let base: TimeInterval = 1_760_000_000
        let profile = ActiveStrategyProfile(enabledStrategies: StrategyID.provenWinners, isOrderFlowEnabled: true)

        // Legacy immediate-fill & weakSignal outcome records must be excluded
        let legacyOutcome = SignalOutcomeRecord(
            signalId: "legacy-1", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
            direction: .long, predictedProbability: 0.78, status: .hitSL, netReturnPercent: -1.0,
            rMultiple: -1.0, strategyIds: ["ict_bos"], hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 100, lifecycleStatus: nil, isLegacyImmediateFill: true,
            activeStrategyProfileKey: "ict_bos", orderFlowStatus: "conflicting"
        )
        let weakOutcome = SignalOutcomeRecord(
            signalId: "weak-1", symbol: "BTC/USDT", marketClass: .crypto, category: .weakSignal,
            direction: .long, predictedProbability: 0.55, status: .hitSL, netReturnPercent: -1.0,
            rMultiple: -1.0, strategyIds: ["ict_bos"], hadMacroCatalyst: false,
            resolvedAtEpochSeconds: base + 200, lifecycleStatus: .resolved, isLegacyImmediateFill: false,
            activeStrategyProfileKey: "ict_fvg", orderFlowStatus: "conflicting"
        )

        // Contaminated journal entries: weakAndFiltered, lookahead-quarantined, and live-tick resolved
        func makeJournal(
            id: String,
            symbol: String = "BTC/USDT",
            section: JournalSection = .strongSignals,
            ofStatus: String = "conflicting",
            quarantined: Bool = false,
            liveTick: Bool = false,
            tsOffset: TimeInterval
        ) -> TrackedJournalTrade {
            TrackedJournalTrade(
                id: id, symbol: symbol, assetClass: .crypto, timeframe: .h1, direction: .long,
                section: section, status: .loss, score: 80.0, signalBarTimestamp: base + tsOffset - 3_600,
                entryZoneLow: 99, entryZoneHigh: 101, entryPrice: 100, fillPrice: 100,
                stopLoss: 98, target1: 104, target2: 108, currentPrice: 98, realizedR: -1.0,
                activeStrategyProfileKey: "ict_bos+\(id)", orderFlowStatus: ofStatus,
                createdAt: base + tsOffset - 3_500, closedAt: base + tsOffset,
                isLookaheadQuarantined: quarantined,
                forensics: liveTick ? JournalForensicsPayload(exitTriggerType: "live_tick_sl", touchedByLiveTick: true) : nil
            )
        }

        let contaminatedJournal = [
            makeJournal(id: "j-weak", section: .weakAndFiltered, tsOffset: 300),
            makeJournal(id: "j-quar", quarantined: true, tsOffset: 400),
            makeJournal(id: "j-live", liveTick: true, tsOffset: 500)
        ]

        let cleanAudit = PsychologyReportBuilder.buildBehavioralAudit(
            outcomes: [legacyOutcome, weakOutcome],
            journalEntries: contaminatedJournal,
            activeProfile: profile,
            entryTimeframe: .h1
        )
        XCTAssertEqual(cleanAudit.conflictingOrderFlowTrades, 0, "Legacy, weak/filtered, quarantined, and live-tick trades must never contaminate Order Flow coaching")
        XCTAssertFalse(cleanAudit.filterHoppingDetected)
        XCTAssertGreaterThanOrEqual(cleanAudit.disciplineScorePercent, 90.0)

        // Per-symbol cadence: 10 distinct symbols with 1 trade each in 24h (> 6 total, but 1 per symbol) -> NO overtrading alarm
        let multiSymbolOutcomes: [SignalOutcomeRecord] = (0..<10).map { (i: Int) -> SignalOutcomeRecord in
            let resolvedAt = base + Double(i) * 600.0
            return SignalOutcomeRecord(
                signalId: "sym-\(i)", symbol: "ASSET\(i)/USD", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.78, status: .hitTP1, netReturnPercent: 2.0,
                rMultiple: 2.0, strategyIds: ["ict_bos"], hadMacroCatalyst: false,
                resolvedAtEpochSeconds: resolvedAt, timeframe: .h1,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false,
                activeStrategyProfileKey: "ict_bos", orderFlowStatus: "aligned"
            )
        }
        let multiSymAudit = PsychologyReportBuilder.buildBehavioralAudit(
            outcomes: multiSymbolOutcomes,
            activeProfile: profile,
            entryTimeframe: .h1
        )
        XCTAssertFalse(multiSymAudit.insights.contains { $0.id == "cadence_overtrading" }, "1 trade/day across 10 symbols must NOT trigger single-symbol cadence overtrading")

        // Same symbol firing 7 resolved 1H trades in 24h (> 6/day ceiling) -> DOES trigger cadence_overtrading
        let singleSymOutcomes: [SignalOutcomeRecord] = (0..<7).map { (i: Int) -> SignalOutcomeRecord in
            let resolvedAt = base + Double(i) * 1_800.0
            return SignalOutcomeRecord(
                signalId: "btc-\(i)", symbol: "BTC/USDT", marketClass: .crypto, category: .strongSignal,
                direction: .long, predictedProbability: 0.78, status: .hitTP1, netReturnPercent: 2.0,
                rMultiple: 2.0, strategyIds: ["ict_bos"], hadMacroCatalyst: false,
                resolvedAtEpochSeconds: resolvedAt, timeframe: .h1,
                lifecycleStatus: .resolved, isLegacyImmediateFill: false,
                activeStrategyProfileKey: "ict_bos", orderFlowStatus: "aligned"
            )
        }
        let singleSymAudit = PsychologyReportBuilder.buildBehavioralAudit(
            outcomes: singleSymOutcomes,
            activeProfile: profile,
            entryTimeframe: .h1
        )
        XCTAssertTrue(singleSymAudit.insights.contains { $0.id == "cadence_overtrading" })

        // JPY 3-decimal formatting in PsychologyReportBuilder.build
        let usdjpy = WatchlistDefaults.descriptor(for: "USD/JPY")!
        let ict = ICTAnalysis(
            swings: [],
            structureBreaks: [StructureBreak(kind: .bos, direction: .long, brokenLevel: 154.325, breakBarIndex: 10, brokenSwingIndex: 5)],
            fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil, dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let jpyReport = PsychologyReportBuilder.build(
            category: .strongSignal, signalDirection: .long, ict: ict, traps: [],
            positioning: nil, macroImpulse: nil, rejectionReasons: [], rvol: nil, regime: .trending, asset: usdjpy
        )
        XCTAssertTrue(jpyReport.whatHappened.contains("154.325"), "USD/JPY levels must format to 3 decimal places: \(jpyReport.whatHappened)")
    }

    // MARK: - 4. MacroModels, MacroPolarityTable & MacroSurpriseEngine

    func testMacroTwoChannelPolarityWholeWordMatchingAndCalibratedSurpriseRevisions() throws {
        let now: TimeInterval = 1_760_000_000
        let us500 = WatchlistDefaults.descriptor(for: "US500")!
        let aapl = WatchlistDefaults.descriptor(for: "AAPL")!
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let gold = WatchlistDefaults.descriptor(for: "XAU/USD")!
        let eurusd = WatchlistDefaults.descriptor(for: "EUR/USD")!

        // 1. Two-channel polarity: pro-growth USD beat (.realGrowth) is LONG equities & NEUTRAL crypto (NEVER hardcoded SHORT!)
        XCTAssertEqual(MacroPolarityTable.transmissionChannel(for: .gdp), .realGrowth)
        XCTAssertEqual(MacroPolarityTable.transmissionChannel(for: .retailSales), .realGrowth)
        XCTAssertEqual(MacroPolarityTable.transmissionChannel(for: .ismPmi), .realGrowth)
        XCTAssertEqual(MacroPolarityTable.transmissionChannel(for: .nfp), .realGrowth)
        XCTAssertEqual(MacroPolarityTable.transmissionChannel(for: .cpi), .inflationAndRates)

        XCTAssertEqual(MacroPolarityTable.impactDirection(for: us500, currency: "USD", stance: .hawkish, channel: .realGrowth), .long)
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: aapl, currency: "USD", stance: .hawkish, channel: .realGrowth), .long)
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: btc, currency: "USD", stance: .hawkish, channel: .realGrowth), .neutral)
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: gold, currency: "USD", stance: .hawkish, channel: .realGrowth), .short)
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: eurusd, currency: "USD", stance: .hawkish, channel: .realGrowth), .short)

        // Inflation beat (.inflationAndRates) remains bearish equities, crypto, and Gold
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: us500, currency: "USD", stance: .hawkish, channel: .inflationAndRates), .short)
        XCTAssertEqual(MacroPolarityTable.impactDirection(for: btc, currency: "USD", stance: .hawkish, channel: .inflationAndRates), .short)

        // 2. Whole-word canonicalIndicator matching excludes "Optimism", "FOMC Minutes", "Fed Chair Speaks"
        XCTAssertNil(MacroPolarityTable.canonicalIndicator(for: "NFIB Small Business Optimism"))
        XCTAssertNil(MacroPolarityTable.canonicalIndicator(for: "FOMC Minutes"))
        XCTAssertNil(MacroPolarityTable.canonicalIndicator(for: "FOMC Member Speaks"))
        XCTAssertEqual(MacroPolarityTable.canonicalIndicator(for: "ISM Manufacturing PMI"), .ismPmi)
        XCTAssertEqual(MacroPolarityTable.canonicalIndicator(for: "FOMC Rate Decision"), .centralBankRate)

        // 3. EconomicEvent JSON decoder uppercases lowercase currency ("usd" -> "USD")
        let lowerJSON = """
        {
          "semanticKey": "US|cpi|lower",
          "source": "biquote",
          "countryCode": "us",
          "currency": "usd",
          "name": "US CPI y/y",
          "canonicalIndicator": "cpi",
          "importance": "high",
          "timeMode": "exact",
          "scheduledEpochSeconds": \(now + 600),
          "supportsActualRelease": true
        }
        """
        let decodedEvent = try JSONDecoder().decode(EconomicEvent.self, from: Data(lowerJSON.utf8))
        XCTAssertEqual(decodedEvent.currency, "USD")
        XCTAssertEqual(decodedEvent.countryCode, "US")
        XCTAssertNotNil(MacroSurpriseEngine.preNewsShield(for: gold, events: [decodedEvent], nowEpochSeconds: now))

        // 4. Unknown indicator defaults strictly to .neutral (never hawkish)
        let unknownEvent = EconomicEvent(
            semanticKey: "US|crude|1", source: .biquote, countryCode: "US", currency: "USD",
            name: "Crude Oil Inventories", canonicalIndicator: nil, importance: .medium,
            timeMode: .exact, scheduledEpochSeconds: now - 300, actual: 5.2, forecast: 1.0
        )
        let unknownRes = try XCTUnwrap(MacroSurpriseEngine.evaluateSurprise(event: unknownEvent, nowEpochSeconds: now))
        XCTAssertEqual(unknownRes.currencyStance, .neutral)
        XCTAssertNil(unknownRes.surpriseZScore)

        // 5. Calibrated materiality eliminates 1.5% noise on NFP (+3K), Jobless Claims (+4K), Retail Sales (0.01 vs 0.00), CPI (2.54 vs 2.50)
        let nfpNoise = EconomicEvent(
            semanticKey: "US|nfp|noise", source: .biquote, countryCode: "US", currency: "USD",
            name: "Nonfarm Payrolls", canonicalIndicator: .nfp, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 600, multiplier: "K", actual: 183, forecast: 180
        )
        let claimsNoise = EconomicEvent(
            semanticKey: "US|claims|noise", source: .biquote, countryCode: "US", currency: "USD",
            name: "Initial Jobless Claims", canonicalIndicator: .initialJoblessClaims, importance: .medium, timeMode: .exact,
            scheduledEpochSeconds: now - 600, multiplier: "K", actual: 224, forecast: 220
        )
        let retailNoise = EconomicEvent(
            semanticKey: "US|retail|noise", source: .biquote, countryCode: "US", currency: "USD",
            name: "Retail Sales m/m", canonicalIndicator: .retailSales, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 600, unit: "%", actual: 0.01, forecast: 0.0
        )
        let cpiNoise = EconomicEvent(
            semanticKey: "US|cpi|noise", source: .biquote, countryCode: "US", currency: "USD",
            name: "US CPI y/y", canonicalIndicator: .cpi, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 600, unit: "%", actual: 2.54, forecast: 2.50
        )
        XCTAssertEqual(MacroSurpriseEngine.evaluateSurprise(event: nfpNoise, nowEpochSeconds: now)?.currencyStance, .neutral)
        XCTAssertEqual(MacroSurpriseEngine.evaluateSurprise(event: claimsNoise, nowEpochSeconds: now)?.currencyStance, .neutral)
        XCTAssertEqual(MacroSurpriseEngine.evaluateSurprise(event: retailNoise, nowEpochSeconds: now)?.currencyStance, .neutral)
        XCTAssertEqual(MacroSurpriseEngine.evaluateSurprise(event: cpiNoise, nowEpochSeconds: now)?.currencyStance, .neutral)

        // 6. Revision-adjusted delta: NFP headline beat (+20K) offset by -120K prior revision -> net -40K (dovish!)
        let nfpRevised = EconomicEvent(
            semanticKey: "US|nfp|rev", source: .biquote, countryCode: "US", currency: "USD",
            name: "Nonfarm Payrolls", canonicalIndicator: .nfp, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 600, multiplier: "K",
            actual: 200, forecast: 180, previous: 220, revisedPrevious: 100
        )
        let revRes = try XCTUnwrap(MacroSurpriseEngine.evaluateSurprise(event: nfpRevised, nowEpochSeconds: now))
        XCTAssertEqual(revRes.revisionAdjustedDelta ?? 0, -40.0, accuracy: 1e-6)
        XCTAssertEqual(revRes.currencyStance, .dovish)
        XCTAssertLessThan(revRes.surpriseZScore ?? 0, -1.0)

        // Null-actual guard: even with revisedPrevious != nil, actual == nil MUST return nil!
        let unpublishedWithRevision = EconomicEvent(
            semanticKey: "US|nfp|null-actual", source: .biquote, countryCode: "US", currency: "USD",
            name: "Nonfarm Payrolls", canonicalIndicator: .nfp, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 600, actual: nil, forecast: 180, previous: 220, revisedPrevious: 100
        )
        XCTAssertNil(MacroSurpriseEngine.evaluateSurprise(event: unpublishedWithRevision, nowEpochSeconds: now))

        // 7. 40-slot pre-news priority: earlier Medium events NEVER starve later High events, and 5m survives cap before 60m
        var mixedEvents: [EconomicEvent] = []
        for i in 1...20 {
            mixedEvents.append(EconomicEvent(
                semanticKey: "US|med|\(i)", source: .biquote, countryCode: "US", currency: "USD",
                name: "Medium Event \(i)", importance: .medium, timeMode: .exact,
                scheduledEpochSeconds: now + Double(i + 1) * 3_600.0 // >= +2h so 60m lead is strictly in the future
            ))
        }
        for i in 1...10 {
            mixedEvents.append(EconomicEvent(
                semanticKey: "US|high|\(i)", source: .biquote, countryCode: "US", currency: "USD",
                name: "High CPI/FOMC \(i)", importance: .high, timeMode: .exact,
                scheduledEpochSeconds: now + 48.0 * 3_600.0 + Double(i) * 3_600.0
            ))
        }
        let slots = MacroSurpriseEngine.planPreNewsNotificationSlots(
            events: mixedEvents,
            nowEpochSeconds: now,
            leadTimesMinutes: [60, 15, 5],
            minimumImportance: .medium,
            maxSlots: 40
        )
        XCTAssertEqual(slots.count, 40)
        let highSlots = slots.filter { $0.event.importance == .high }
        XCTAssertEqual(highSlots.count, 30, "All 10 later High-impact events (30 alerts) must beat earlier Medium events")
        // For the boundary 4th Medium event (1 slot remaining out of 10 medium slots), 5m must survive before 60m!
        let med4Slots = slots.filter { $0.event.semanticKey == "US|med|4" }
        XCTAssertEqual(med4Slots.map(\.leadMinutes), [5], "Critical 5m alert must survive cap truncation before 60m alert")
    }

    // MARK: - 5. HeadlineSentimentClassifier & NewsTradeAnalyzer

    func testHeadlineNegationSlashTokensAdditiveUSDMacroProximityCBAndFearGreedTTL() {
        let now: TimeInterval = 1_760_000_000
        let eurusd = WatchlistDefaults.descriptor(for: "EUR/USD")!
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!

        // 1. 3-token negation window
        let rulesOut = HeadlineSentimentClassifier.classify(
            id: "neg-1", title: "Fed rules out rate cut as inflation persists", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(rulesOut.sentiment, .bearish, "Negated 'rate cut' must flip bearish")
        XCTAssertLessThan(rulesOut.polarityScore, -0.8)

        let noCuts = HeadlineSentimentClassifier.classify(
            id: "neg-2", title: "Powell says no rate cuts in 2026", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(noCuts.sentiment, .bearish)

        let deniesETF = HeadlineSentimentClassifier.classify(
            id: "neg-3", title: "SEC denies spot ETF approval for altcoin trust", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(deniesETF.sentiment, .bearish)

        let dropsLawsuit = HeadlineSentimentClassifier.classify(
            id: "neg-4", title: "SEC drops lawsuit against crypto exchange", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dropsLawsuit.sentiment, .bullish)

        let pausesHikes = HeadlineSentimentClassifier.classify(
            id: "neg-5", title: "Fed pauses rate hikes following softer prints", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(pausesHikes.sentiment, .bullish)

        // 2. Slash & hyphen token splitting
        let slashBTC = HeadlineSentimentClassifier.classify(
            id: "tok-1", title: "BTC/USDT surges 6% on bitcoin-etf record inflows", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(slashBTC.affectedAssets.contains("BTC/USDT"), "Slash/hyphen tokens must tag BTC/USDT")

        // 3. Additive USD macro tagging (US500 must NOT starve XAU/USD, EUR/USD, NAS100, BTC/USDT!)
        let fedCPI = HeadlineSentimentClassifier.classify(
            id: "macro-1", title: "Fed signals hotter inflation, Powell hawkish on CPI", source: "Wire", publishedEpochSeconds: now - 300
        )
        for expected in ["US500", "NAS100", "XAU/USD", "EUR/USD", "GBP/USD", "USD/JPY", "BTC/USDT"] {
            XCTAssertTrue(fedCPI.affectedAssets.contains(expected), "Fed/CPI/Powell headline must tag \(expected)")
        }

        // 4. Proximity CB attribution ("Fed rate hike hits ECB" -> USD, NOT EUR!) + English "us" pronoun guard
        let fedHitsECB = HeadlineSentimentClassifier.classify(
            id: "cb-1", title: "Fed rate hike hits ECB outlook", source: "Wire", publishedEpochSeconds: now - 300
        )
        let eurusdPol = HeadlineSentimentClassifier.currencyAwarePolarity(for: fedHitsECB, asset: eurusd)
        XCTAssertLessThan(eurusdPol, 0.0, "Fed rate hike must be BEARISH EUR/USD via proximity CB attribution")

        let rbaPronoun = HeadlineSentimentClassifier.classify(
            id: "cb-2", title: "RBA warns us of hawkish rate hike ahead", source: "Wire", publishedEpochSeconds: now - 300
        )
        let eurusdFromRBA = HeadlineSentimentClassifier.currencyAwarePolarity(for: rbaPronoun, asset: eurusd)
        XCTAssertEqual(eurusdFromRBA, 0.0, accuracy: 1e-9, "English pronoun 'us' must NEVER misattribute an RBA hike to USD")

        // 5. Fear & Greed 48h staleness cap
        let staleFG = FearGreedSnapshot(value: 10, classification: "Extreme Fear", updatedEpochSeconds: now - 72.0 * 3_600.0, source: "Alt")
        XCTAssertNil(HeadlineSentimentClassifier.analyzeNewsCatalyst(for: btc, breakingNews: [], fearGreed: staleFG, nowEpochSeconds: now))
        let freshFG = FearGreedSnapshot(value: 10, classification: "Extreme Fear", updatedEpochSeconds: now - 12.0 * 3_600.0, source: "Alt")
        XCTAssertNotNil(HeadlineSentimentClassifier.analyzeNewsCatalyst(for: btc, breakingNews: [], fearGreed: freshFG, nowEpochSeconds: now))

        // 6. Negation clause barriers: everyday bearish "drops/halts on/after/as/amid ..." MUST stay bearish (never invert!)
        let xau = WatchlistDefaults.descriptor(for: "XAU/USD")!
        let btcDropsHack = HeadlineSentimentClassifier.classify(
            id: "bar-1", title: "Bitcoin drops after exchange hack", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(btcDropsHack.sentiment, .bearish, "'Bitcoin drops after exchange hack' must NOT falsely negate to bullish")
        XCTAssertLessThan(btcDropsHack.polarityScore, -0.8)

        let goldDropsInflation = HeadlineSentimentClassifier.classify(
            id: "bar-2", title: "Gold drops on hotter inflation", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(goldDropsInflation.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: goldDropsInflation, asset: xau), 0.0)

        let eurDropsFedHike = HeadlineSentimentClassifier.classify(
            id: "bar-3", title: "EUR/USD drops on Fed rate hike", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(eurDropsFedHike.sentiment, .bearish)
        XCTAssertLessThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: eurDropsFedHike, asset: eurusd),
            0.0,
            "'EUR/USD drops on Fed rate hike' must yield negative EUR/USD currencyAwarePolarity"
        )

        let stocksDropPowell = HeadlineSentimentClassifier.classify(
            id: "bar-4", title: "Stocks drop on hawkish Powell", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(stocksDropPowell.sentiment, .bearish)

        let appleDropsMiss = HeadlineSentimentClassifier.classify(
            id: "bar-5", title: "Apple drops after earnings miss", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(appleDropsMiss.sentiment, .bearish)

        let haltsAfterHack = HeadlineSentimentClassifier.classify(
            id: "bar-6", title: "Exchange halts withdrawals after hack", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(haltsAfterHack.sentiment, .bearish)

        // Phrasal two-word negators + "on" MUST remain negated
        let holdsOffRateCut = HeadlineSentimentClassifier.classify(
            id: "bar-7", title: "Fed holds off on rate cut", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(holdsOffRateCut.sentiment, .bearish, "'Fed holds off on rate cut' must remain negated bearish")
        XCTAssertLessThan(holdsOffRateCut.polarityScore, -0.8)

        let walksBackCuts = HeadlineSentimentClassifier.classify(
            id: "bar-8", title: "Powell walks back on rate cuts", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(walksBackCuts.sentiment, .bearish)

        // 7. Multi-word central-bank token span distance attribution
        let ecbHawkishUSD = HeadlineSentimentClassifier.classify(
            id: "span-1", title: "European Central Bank hawkish on USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbHawkishUSD, asset: eurusd),
            0.0,
            "'European Central Bank hawkish on USD' must attribute hawkish stance to EUR (bullish EUR/USD), not USD"
        )

        let rbaHikeLiftsUSD = HeadlineSentimentClassifier.classify(
            id: "span-2", title: "Reserve Bank of Australia rate hike lifts USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        let audusd = AssetDescriptor(
            symbol: "AUD/USD", displayName: "AUD/USD", marketClass: .forex,
            baseCurrency: "AUD", quoteCurrency: "USD", roundNumberStep: 0.01, priceDecimals: 4
        )
        XCTAssertGreaterThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: rbaHikeLiftsUSD, asset: audusd),
            0.0,
            "'Reserve Bank of Australia rate hike lifts USD' must attribute rate hike to AUD (bullish AUD/USD)"
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: rbaHikeLiftsUSD, asset: eurusd),
            0.0,
            accuracy: 1e-9,
            "RBA rate hike must not misattribute to USD and leak onto EUR/USD"
        )
    }

    func testHeadlineClauseBoundariesChallenger17AndContractionParity() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let usdjpy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "USD/JPY"))
        let xau = try XCTUnwrap(WatchlistDefaults.descriptor(for: "XAU/USD"))
        let us500 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "US500"))
        let nas100 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "NAS100"))

        // 1. All 17 Challenger 1 headlines (title+summary, :, —, ;, ,, with, into, in, before, double negations)
        let titleSummaryHack = HeadlineSentimentClassifier.classify(
            id: "c1-1",
            title: "Bitcoin drops",
            summary: "Exchange hack drains $100M from platform",
            source: "RSS",
            publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(titleSummaryHack.sentiment, .bearish, "title->summary boundary must stop 'drops' from inverting 'exchange hack'")
        XCTAssertEqual(titleSummaryHack.polarityScore, -2.2, accuracy: 1e-9)

        let titleSummaryInflation = HeadlineSentimentClassifier.classify(
            id: "c1-2",
            title: "Gold drops sharply",
            summary: "Hotter inflation pushes yields higher",
            source: "RSS",
            publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(titleSummaryInflation.sentiment, .bearish)
        XCTAssertEqual(titleSummaryInflation.polarityScore, -1.6, accuracy: 1e-9)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: titleSummaryInflation, asset: xau), 0.0)

        let colonHack = HeadlineSentimentClassifier.classify(
            id: "c1-3", title: "Bitcoin drops: exchange hack sparks selloff", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(colonHack.sentiment, .bearish)
        XCTAssertEqual(colonHack.polarityScore, -3.2, accuracy: 1e-9)

        let emDashInflation = HeadlineSentimentClassifier.classify(
            id: "c1-4", title: "Gold drops \u{2014} hotter inflation lifts dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(emDashInflation.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: emDashInflation, asset: xau), 0.0)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: emDashInflation, asset: usdjpy), 0.0)

        let semicolonPowell = HeadlineSentimentClassifier.classify(
            id: "c1-5", title: "Stocks drop; hawkish Powell rattles Wall Street", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(semicolonPowell.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: semicolonPowell, asset: us500), 0.0)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: semicolonPowell, asset: nas100), 0.0)

        let commaOutflows = HeadlineSentimentClassifier.classify(
            id: "c1-6", title: "Ethereum drops 5%, outflows accelerate", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(commaOutflows.sentiment, .bearish)
        XCTAssertEqual(commaOutflows.polarityScore, -1.3, accuracy: 1e-9)

        let emDashEarningsMiss = HeadlineSentimentClassifier.classify(
            id: "c1-7", title: "Apple drops 4% \u{2014} earnings miss weighs on tech", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(emDashEarningsMiss.sentiment, .bearish)
        XCTAssertEqual(emDashEarningsMiss.polarityScore, -1.5, accuracy: 1e-9)

        let commaFedHike = HeadlineSentimentClassifier.classify(
            id: "c1-8", title: "EUR/USD drops 1%, Fed rate hike looms", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(commaFedHike.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: commaFedHike, asset: eurusd), 0.0)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: commaFedHike, asset: usdjpy), 0.0)

        let withInflation = HeadlineSentimentClassifier.classify(
            id: "c1-9", title: "Gold drops with hotter inflation", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(withInflation.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: withInflation, asset: xau), 0.0)

        let intoLiquidation = HeadlineSentimentClassifier.classify(
            id: "c1-10", title: "Bitcoin drops into liquidation cascade", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(intoLiquidation.sentiment, .bearish)
        XCTAssertEqual(intoLiquidation.polarityScore, -1.5, accuracy: 1e-9)

        let inCrash = HeadlineSentimentClassifier.classify(
            id: "c1-11", title: "Bitcoin drops 6% in crash", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(inCrash.sentiment, .bearish)
        XCTAssertEqual(inCrash.polarityScore, -1.3, accuracy: 1e-9)

        let beforeEarningsMiss = HeadlineSentimentClassifier.classify(
            id: "c1-12", title: "Apple drops before earnings miss", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(beforeEarningsMiss.sentiment, .bearish)
        XCTAssertEqual(beforeEarningsMiss.polarityScore, -1.5, accuracy: 1e-9)

        let dblRuleOut = HeadlineSentimentClassifier.classify(
            id: "c1-13", title: "Fed does not rule out rate hike", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dblRuleOut.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: dblRuleOut, asset: eurusd), 0.0)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: dblRuleOut, asset: usdjpy), 0.0)

        let dblPause = HeadlineSentimentClassifier.classify(
            id: "c1-14", title: "Fed will not pause rate hikes", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dblPause.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: dblPause, asset: eurusd), 0.0)

        let dblDropLawsuit = HeadlineSentimentClassifier.classify(
            id: "c1-15", title: "SEC does not drop lawsuit", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dblDropLawsuit.sentiment, .bearish)
        XCTAssertEqual(dblDropLawsuit.polarityScore, -1.4, accuracy: 1e-9)

        let dblCannotAvoid = HeadlineSentimentClassifier.classify(
            id: "c1-16", title: "Crypto lender cannot avoid bankruptcy", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dblCannotAvoid.sentiment, .bearish)
        XCTAssertEqual(dblCannotAvoid.polarityScore, -2.2, accuracy: 1e-9)

        let dblFailsAvoid = HeadlineSentimentClassifier.classify(
            id: "c1-17", title: "Exchange fails to avoid insolvency", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(dblFailsAvoid.sentiment, .bearish)
        XCTAssertEqual(dblFailsAvoid.polarityScore, -2.2, accuracy: 1e-9)

        // 2. All 19 n't contractions (straight & curly apostrophe) in single & double negation + Treasury guard
        let contractions = [
            "doesn't", "don't", "didn't", "won't", "wouldn't",
            "can't", "couldn't", "isn't", "aren't", "wasn't", "weren't",
            "hasn't", "haven't", "hadn't", "shouldn't", "mustn't", "mightn't", "needn't", "ain't"
        ]
        for contraction in contractions {
            for apostrophe in ["'", "\u{2019}"] {
                let variant = contraction.replacingOccurrences(of: "'", with: apostrophe)
                let singleNeg = HeadlineSentimentClassifier.classify(
                    id: "ctr-s-\(variant)",
                    title: "Fed \(variant) expect rate cut",
                    source: "Wire",
                    publishedEpochSeconds: now - 300
                )
                XCTAssertEqual(singleNeg.sentiment, .bearish, "Single contraction '\(variant)' must negate 'rate cut'")

                let doubleNeg = HeadlineSentimentClassifier.classify(
                    id: "ctr-d-\(variant)",
                    title: "Fed \(variant) rule out rate hike",
                    source: "Wire",
                    publishedEpochSeconds: now - 300
                )
                XCTAssertEqual(doubleNeg.sentiment, .bearish, "Double negation '\(variant) rule out rate hike' must remain bearish")
                XCTAssertLessThan(
                    HeadlineSentimentClassifier.currencyAwarePolarity(for: doubleNeg, asset: eurusd),
                    0.0,
                    "Double negation '\(variant) rule out rate hike' must stay hawkish USD (bearish EUR/USD)"
                )
            }
        }

        // Treasury compound guard ("Can T-bills rally?" / "Korean won T-bill rally") vs genuine "can't"
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "tb-1", title: "Can T-bills rally?", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish,
            "'Can T-bills rally?' must NOT trigger split contraction 'can'+'t'"
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "tb-2", title: "Korean won T-bill rally accelerates", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish,
            "'Korean won T-bill rally' must NOT trigger split contraction 'won'+'t'"
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "tb-3", title: "T-bills can\u{2019}t rally", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )

        // 3. All 5 phrasal negator families in single & double negation
        let singlePhrasalBearish = [
            "Fed rules out rate cut", "Fed ruled out rate cut", "Fed ruling out rate cut", "Fed to rule out rate cut",
            "Fed holds off on rate cut", "Fed held off on rate cut", "Fed holding off on a March rate cut", "Fed holds off from rate cut",
            "Powell walks back on rate cuts", "Powell walked back on rate cuts", "Powell walking back from rate cuts",
            "ECB pushes back on rate cuts", "ECB pushes back against rate cuts",
            "Fed backs off on rate cuts", "Fed backed off from rate cuts"
        ]
        for headline in singlePhrasalBearish {
            let item = HeadlineSentimentClassifier.classify(
                id: "phr-s-\(headline.count)", title: headline, source: "Wire", publishedEpochSeconds: now - 300
            )
            XCTAssertEqual(item.sentiment, .bearish, "Single phrasal negation failed for: \(headline)")
        }

        let doublePhrasalBearish = [
            "Fed will not hold off on rate hike",
            "Fed won\u{2019}t hold off on a rate hike",
            "Fed no longer rules out rate hike",
            "Powell won't walk back on rate hikes",
            "ECB won't push back against rate hikes",
            "SEC won't back off on lawsuit",
            "SEC refuses to back off from lawsuit",
            "Powell isn\u{2019}t ruling out rate hike",
            "Fed hasn't ruled out rate hike"
        ]
        for headline in doublePhrasalBearish {
            let item = HeadlineSentimentClassifier.classify(
                id: "phr-d-\(headline.count)", title: headline, source: "Wire", publishedEpochSeconds: now - 300
            )
            XCTAssertEqual(item.sentiment, .bearish, "Double phrasal negation failed for: \(headline)")
        }

        let ecbNoPushBackCuts = HeadlineSentimentClassifier.classify(
            id: "phr-d-ecb", title: "ECB does not push back on rate cuts", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(ecbNoPushBackCuts.sentiment, .bullish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbNoPushBackCuts, asset: eurusd), 0.0)

        // 4. Subtle barrier, idiom, terminal negator, and parity edge cases
        let subtleExpected: [(String, NewsSentiment)] = [
            ("Gold drops on no rate cut", .bearish),
            ("Fed unlikely to pause rate hikes", .bearish),
            ("Powell is not for rate cuts", .bearish),
            ("Powell isn\u{2019}t for rate cuts", .bearish),
            ("Fed sees no need for rate cuts", .bearish),
            ("Powell in no rush for a rate cut", .bearish),
            ("Fed no longer expects rate cut", .bearish),
            ("Powell is not as hawkish as feared", .bullish),
            ("Powell isn't as hawkish as feared", .bullish),
            ("Powell is not that hawkish", .bullish),
            ("Powell isn't that hawkish", .bullish),
            ("CEO denies that exchange hack occurred", .bullish),
            ("Fed does not deny that rate hike looms", .bearish),
            ("Exchange halted by hack", .bearish),
            ("ETF delayed by SEC lawsuit", .bearish),
            ("Exchange halts trading for hack investigation", .bearish),
            ("No bailout for bankruptcy", .bearish),
            ("Markets not ready for crash", .bearish),
            ("Insurer won't pay for exchange hack", .bearish),
            ("No doubt that rate hike is coming", .bearish),
            ("No doubt rate hike is coming", .bearish),
            ("Bitcoin drops without ETF approval", .bearish),
            ("Move is not without rate hike risk", .bearish),
            ("Fed acts without pausing rate hikes", .bearish),
            ("Neither hack nor crash hit platform", .bullish),
            ("Fed neither pauses nor delays rate hikes", .bearish),
            ("Bitcoin drops and crashes", .bearish),
            ("SEC drops and dismisses lawsuit", .bullish),
            ("Fed delays and pauses rate hikes", .bullish),
            ("Bitcoin drops sparking selloff", .bearish),
            ("Bitcoin drops triggering liquidation cascade", .bearish),
            ("ETF news not sparking rally", .bearish),
            ("Bitcoin not only rallies but breaks out", .bullish),
            ("Not only does Fed rule out rate cut", .bearish),
            ("Non-farm payrolls surge", .bullish),
            ("Fed not unlikely to pause rate hikes", .bullish)
        ]
        for (idx, (headline, expected)) in subtleExpected.enumerated() {
            let item = HeadlineSentimentClassifier.classify(
                id: "sub-\(idx)", title: headline, source: "Wire", publishedEpochSeconds: now - 300
            )
            XCTAssertEqual(item.sentiment, expected, "Subtle negation/barrier case failed for: \(headline)")
        }

        // Higher-for-longer stance negation & double negation
        let hflNegated = HeadlineSentimentClassifier.classify(
            id: "hfl-1", title: "Fed won't keep rates higher for longer", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: hflNegated, asset: eurusd), 0.0)
        let hflDouble = HeadlineSentimentClassifier.classify(
            id: "hfl-2", title: "Fed does not rule out higher for longer", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: hflDouble, asset: eurusd), 0.0)
    }

    func testHeadlineAbbreviationsDecimalsPossessivesAndPublicNormalizedTokenString() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbpusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))

        // 1. Public normalizedTokenString backward compatibility (100% unchanged contract)
        XCTAssertEqual(
            HeadlineSentimentClassifier.normalizedTokenString("BTC/USDT: S&P 500!"),
            " btc usdt s&p 500 "
        )

        // 2. Cross-field & colon multi-word isolation
        let crossField = HeadlineSentimentClassifier.classify(
            id: "iso-1", title: "Rate", summary: "hike", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(crossField.sentiment, .volatileNeutral)
        XCTAssertEqual(crossField.polarityScore, 0.0, accuracy: 1e-9)

        let colonSplit = HeadlineSentimentClassifier.classify(
            id: "iso-2", title: "Fed: cuts", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(colonSplit.sentiment, .volatileNeutral)
        XCTAssertEqual(colonSplit.polarityScore, 0.0, accuracy: 1e-9)

        // 3. Abbreviations (initialisms, honorifics, months, corporate/domain dots) vs unit/ordinal sentence-ends
        let usCPI = HeadlineSentimentClassifier.classify(
            id: "abb-1", title: "U.S. CPI surges", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(usCPI.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: usCPI, asset: eurusd), 0.0)

        let usPossCPI = HeadlineSentimentClassifier.classify(
            id: "abb-2", title: "U.S.'s CPI surges", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(usPossCPI.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: usPossCPI, asset: eurusd), 0.0)

        let no1Hack = HeadlineSentimentClassifier.classify(
            id: "abb-3", title: "No. 1 exchange hack", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(no1Hack.sentiment, .bearish, "'No. 1' must break at '.' so it never negates 'exchange hack'")
        XCTAssertEqual(no1Hack.polarityScore, -2.2, accuracy: 1e-9)

        let pctSentenceEnd = HeadlineSentimentClassifier.classify(
            id: "abb-4", title: "Bitcoin drops 5 pct. Exchange hack drains $100M.", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(pctSentenceEnd.sentiment, .bearish, "'5 pct.' must emit a clause barrier before 'Exchange hack'")
        XCTAssertEqual(pctSentenceEnd.polarityScore, -2.2, accuracy: 1e-9)

        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "abb-5", title: "Fed rules out Mar. rate cut", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "abb-6", title: "SEC drops Binance.US lawsuit", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "abb-7", title: "Dr. Powell hawkish", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "abb-8", title: "Gold vs. Bitcoin rally", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish
        )

        // 4. Decimals, comma-grouped numbers, en-dash ranges, sentence-ending percentages, and parentheticals
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-1", title: "Fed rules out 0.25% rate cut", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-2", title: "No 0.25% July rate cut", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish,
            "Preserving '0.25' as a single token must keep 'No' within 3-token negation reach of 'rate cut'"
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-3", title: "No $100,000 breakout yet", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-4", title: "Fed pauses 0.25\u{2013}0.50% rate hikes", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-5", title: "Bitcoin drops 5%. Exchange hack drains $100.5M.", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )
        let cpi30 = HeadlineSentimentClassifier.classify(
            id: "num-6", title: "CPI hits 3.0. Fed turns hawkish.", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(cpi30.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: cpi30, asset: eurusd), 0.0)
        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "num-7", title: "Bitcoin drops (exchange hack drains $100M)", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bearish
        )

        // 5. Possessives ('s stripped cleanly for straight and curly apostrophes) & compound tickers
        let fedPoss = HeadlineSentimentClassifier.classify(
            id: "pos-1", title: "Fed\u{2019}s rate hike hits EUR/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(fedPoss.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedPoss, asset: eurusd), 0.0)

        let boeView = HeadlineSentimentClassifier.classify(
            id: "pos-2", title: "BoE's hawkish USD view", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeView, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeView, asset: eurusd), 0.0, accuracy: 1e-9)

        let powellECB = HeadlineSentimentClassifier.classify(
            id: "pos-3", title: "Powell's hawkish ECB speech", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: powellECB, asset: eurusd), 0.0)

        let secLawsuit = HeadlineSentimentClassifier.classify(
            id: "pos-4", title: "SEC's lawsuit", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(secLawsuit.sentiment, .bearish)
        XCTAssertEqual(secLawsuit.polarityScore, -1.8, accuracy: 1e-9, "Stripping possessive 's must match 'sec lawsuit' (-1.8)")

        XCTAssertEqual(
            HeadlineSentimentClassifier.classify(id: "pos-5", title: "SEC drops Ripple's crypto lawsuit", source: "Wire", publishedEpochSeconds: now - 300).sentiment,
            .bullish
        )

        let spRally = HeadlineSentimentClassifier.classify(
            id: "pos-6", title: "S&P 500's rally accelerates", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(spRally.sentiment, .bullish)
        XCTAssertTrue(spRally.affectedAssets.contains("US500"))
        XCTAssertTrue(spRally.affectedAssets.contains("SPY"))

        let btcDash = HeadlineSentimentClassifier.classify(
            id: "pos-7", title: "BTC-USD surges", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(btcDash.sentiment, .bullish)
        XCTAssertTrue(btcDash.affectedAssets.contains("BTC/USDT"))
    }

    func testHeadlineColonCBAttributionFXPairSuppressionRBNZAndNewsAnalyzerParity() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbpusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))
        let usdjpy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "USD/JPY"))
        let nzdusd = AssetDescriptor(
            symbol: "NZD/USD", displayName: "NZD/USD", marketClass: .forex,
            baseCurrency: "NZD", quoteCurrency: "USD", roundNumberStep: 0.01, priceDecimals: 4
        )

        // 1. Colon-prefixed FX pair + explicit Central Bank (Challenger 1 Challenge 2 + NewsTradeAnalyzer parity)
        let usdJpyFed = HeadlineSentimentClassifier.classify(
            id: "cb-col-1", title: "USD/JPY: hawkish Federal Reserve", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: usdJpyFed, asset: usdjpy),
            0.0,
            "'USD/JPY: hawkish Federal Reserve' must attribute hawkishness to USD (LONG USD/JPY)"
        )
        let usdJpySummary = NewsTradeAnalyzer.summarize(newsItem: usdJpyFed)
        XCTAssertEqual(usdJpySummary.assetImpacts.first { $0.symbol == "USD/JPY" }?.direction, .bullish)
        let usdJpyCatalyst = HeadlineSentimentClassifier.analyzeNewsCatalyst(
            for: usdjpy, breakingNews: [usdJpyFed], fearGreed: nil, nowEpochSeconds: now
        )
        XCTAssertEqual(usdJpyCatalyst?.direction, .long)

        let eurUsdBoE = HeadlineSentimentClassifier.classify(
            id: "cb-col-2", title: "EUR/USD: dovish Bank of England", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(eurUsdBoE.affectedAssets.contains("GBP/USD"), "Enriched assetMatchers must tag GBP/USD on 'Bank of England'")
        XCTAssertTrue(eurUsdBoE.affectedAssets.contains("EUR/USD"))
        XCTAssertEqual(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: eurUsdBoE, asset: eurusd),
            0.0,
            accuracy: 1e-9,
            "Dovish Bank of England must not leak false polarity onto EUR/USD"
        )
        XCTAssertLessThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: eurUsdBoE, asset: gbpusd),
            0.0,
            "Dovish Bank of England must yield negative polarity on GBP/USD"
        )
        let boeSummary = NewsTradeAnalyzer.summarize(newsItem: eurUsdBoE)
        XCTAssertEqual(boeSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .neutral)
        XCTAssertEqual(boeSummary.assetImpacts.first { $0.symbol == "GBP/USD" }?.direction, .bearish)
        let gbpCatalyst = HeadlineSentimentClassifier.analyzeNewsCatalyst(
            for: gbpusd, breakingNews: [eurUsdBoE], fearGreed: nil, nowEpochSeconds: now
        )
        XCTAssertEqual(gbpCatalyst?.direction, .short)

        let usdEcb = HeadlineSentimentClassifier.classify(
            id: "cb-col-3", title: "USD: hawkish European Central Bank", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(usdEcb.affectedAssets.contains("EUR/USD"))
        XCTAssertGreaterThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: usdEcb, asset: eurusd),
            0.0,
            "'USD: hawkish European Central Bank' must attribute hawkishness to EUR (LONG EUR/USD)"
        )

        // 2. Colon-CB speaker prefix scoping + FX-pair adjacent-ISO cue suppression
        let fedWeighsEUR = HeadlineSentimentClassifier.classify(
            id: "cb-spk-1", title: "Fed: rate hike weighs on EUR/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedWeighsEUR, asset: eurusd), 0.0)

        let fedCutLiftsEUR = HeadlineSentimentClassifier.classify(
            id: "cb-spk-2", title: "Fed: rate cut lifts EUR/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedCutLiftsEUR, asset: eurusd), 0.0)

        let bojHitsJPY = HeadlineSentimentClassifier.classify(
            id: "cb-spk-3", title: "BoJ: hawkish pivot hits USD/JPY", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojHitsJPY, asset: usdjpy), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojHitsJPY, asset: eurusd), 0.0, accuracy: 1e-9)

        let ecbRattlesDollar = HeadlineSentimentClassifier.classify(
            id: "cb-spk-4", title: "ECB: rate hike rattles dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbRattlesDollar, asset: eurusd), 0.0)

        let lagardeColon = HeadlineSentimentClassifier.classify(
            id: "cb-spk-5", title: "ECB's Lagarde: hawkish stance hits dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(lagardeColon.affectedAssets.contains("EUR/USD"))
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: lagardeColon, asset: eurusd), 0.0)

        let fedHawkishECB = HeadlineSentimentClassifier.classify(
            id: "cb-spk-6", title: "Fed: hawkish ECB lifts euro", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: fedHawkishECB, asset: eurusd),
            0.0,
            "Same-clause ECB (dist 1) must beat colon-prefix Fed (dist 2)"
        )

        let ecbPausesUSCPI = HeadlineSentimentClassifier.classify(
            id: "cb-spk-7", title: "ECB pauses; U.S. CPI surges", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(ecbPausesUSCPI.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbPausesUSCPI, asset: eurusd), 0.0)

        let bojSteadyEuroCPI = HeadlineSentimentClassifier.classify(
            id: "cb-spk-8", title: "BoJ holds steady, eurozone CPI surges", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojSteadyEuroCPI, asset: eurusd), 0.0)

        let ecbWarnsFed = HeadlineSentimentClassifier.classify(
            id: "cb-spk-9", title: "ECB warns. Hawkish Fed lifts dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbWarnsFed, asset: eurusd), 0.0)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbWarnsFed, asset: usdjpy), 0.0)

        let hotterHitsEUR = HeadlineSentimentClassifier.classify(
            id: "cb-spk-10", title: "Hotter inflation hits EUR/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(hotterHitsEUR.sentiment, .bearish)
        XCTAssertLessThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: hotterHitsEUR, asset: eurusd),
            0.0,
            "FX-pair ISO suppression must prevent 'Hotter inflation hits EUR/USD' from inverting to bullish EUR/USD"
        )

        // 3. Cross-clause summary fallback, RBNZ cue, and enriched governor/CB assetMatchers
        let summaryFallback = HeadlineSentimentClassifier.classify(
            id: "cb-fb-1",
            title: "Rate hike looms",
            summary: "Fed signals tightening",
            source: "RSS",
            publishedEpochSeconds: now - 300
        )
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: summaryFallback, asset: eurusd), 0.0)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: summaryFallback, asset: usdjpy), 0.0)

        let rbnzHike = HeadlineSentimentClassifier.classify(
            id: "cb-rbnz-1", title: "Reserve Bank of New Zealand rate hike lifts USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzHike, asset: nzdusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzHike, asset: eurusd), 0.0, accuracy: 1e-9)

        let rbnzShort = HeadlineSentimentClassifier.classify(
            id: "cb-rbnz-2", title: "RBNZ hawkish pivot lifts USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzShort, asset: nzdusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzShort, asset: eurusd), 0.0, accuracy: 1e-9)

        let eurDropsDecimalPct = HeadlineSentimentClassifier.classify(
            id: "cb-pct-1", title: "EUR/USD drops 1.5%. Fed rate hike looms", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(eurDropsDecimalPct.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: eurDropsDecimalPct, asset: eurusd), 0.0)

        let uedaItem = HeadlineSentimentClassifier.classify(
            id: "cb-gov-1", title: "Ueda signals hawkish pivot", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(uedaItem.affectedAssets.contains("USD/JPY"))
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: uedaItem, asset: usdjpy), 0.0)

        let baileyItem = HeadlineSentimentClassifier.classify(
            id: "cb-gov-2", title: "Bailey signals dovish shift", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(baileyItem.affectedAssets.contains("GBP/USD"))
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: baileyItem, asset: gbpusd), 0.0)
    }

    func testHeadlineBarrierKindCBPrefixesParentheticalsAndFourTierDisambiguation() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbpusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))
        let usdjpy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "USD/JPY"))
        let us500 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "US500"))
        let audusd = AssetDescriptor(
            symbol: "AUD/USD", displayName: "AUD/USD", marketClass: .forex,
            baseCurrency: "AUD", quoteCurrency: "USD", roundNumberStep: 0.01, priceDecimals: 4
        )
        let nzdusd = AssetDescriptor(
            symbol: "NZD/USD", displayName: "NZD/USD", marketClass: .forex,
            baseCurrency: "NZD", quoteCurrency: "USD", roundNumberStep: 0.01, priceDecimals: 4
        )

        func classifyHeadline(_ title: String, summary: String? = nil, id: String) -> BreakingNewsItem {
            HeadlineSentimentClassifier.classify(
                id: id, title: title, summary: summary, source: "Wire", publishedEpochSeconds: now - 300
            )
        }

        // 1. Colon 1-modifier, timestamp, pre-stance currency, and single-quoted stance cases
        let ecb1430 = classifyHeadline("ECB: 14:30 rate hike rattles dollar", id: "i4-col-1")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecb1430, asset: eurusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecb1430, asset: usdjpy), 0.0, accuracy: 1e-9)

        let eurColonCases = [
            "ECB: surprise rate hike rattles dollar",
            "ECB: June rate hike hits dollar",
            "ECB: 25bp rate hike rattles dollar",
            "ECB's Lagarde: 25bp rate hike rattles dollar",
            "ECB: dollar drops on rate hike",
            "ECB: 'No rate cuts' rattles dollar"
        ]
        for (idx, headline) in eurColonCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-col-eur-\(idx)")
            XCTAssertGreaterThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected EUR hawkish attribution for: \(headline)"
            )
        }

        let usdColonCases = [
            "Fed: surprise rate hike hits euro",
            "Fed: June rate hike hits yen",
            "Fed's Powell: 25bp rate hike hits euro",
            "Fed: euro drops on rate hike"
        ]
        for (idx, headline) in usdColonCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-col-usd-\(idx)")
            XCTAssertLessThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected USD hawkish attribution for: \(headline)"
            )
        }

        let boe25 = classifyHeadline("BoE: 25bp rate hike hits dollar", id: "i4-col-boe-1")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boe25, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: boe25, asset: eurusd), 0.0, accuracy: 1e-9)

        let boeBailey25 = classifyHeadline("BoE's Bailey: 25bp rate hike hits dollar", id: "i4-col-boe-2")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeBailey25, asset: gbpusd), 0.0)

        let bojUeda25 = classifyHeadline("BoJ's Ueda: 25bp rate hike hits dollar", id: "i4-col-boj-1")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojUeda25, asset: usdjpy), 0.0)

        let bojSlides = classifyHeadline("BoJ: dollar slides on hawkish pivot", id: "i4-col-boj-2")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojSlides, asset: usdjpy), 0.0)

        // 2. Non-head speakers, institutional titles, parenthetical & merged-barrier colons
        let eurSpeakerColonCases = [
            "ECB's Lane: hawkish stance hits dollar",
            "ECB President: rate hike rattles dollar",
            "ECB official: rate hike rattles dollar",
            "ECB's chief economist Lane: 25bp rate hike rattles dollar",
            "ECB (Eurozone): rate hike rattles dollar",
            "[ECB]: 14:30 rate hike rattles dollar",
            "ECB: [Flash] rate hike rattles dollar",
            "ECB: (14:30) rate hike rattles dollar",
            "ECB: 0.25%\u{2013}0.50% rate hike rattles dollar"
        ]
        for (idx, headline) in eurSpeakerColonCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-spk-eur-\(idx)")
            XCTAssertGreaterThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected EUR colon speaker attribution for: \(headline)"
            )
        }

        let usdSpeakerColonCases = [
            "Fed's Waller: hawkish stance hits euro",
            "Fed Chair: rate hike hits euro",
            "Fed Vice Chair Jefferson: 25bp rate hike hits euro"
        ]
        for (idx, headline) in usdSpeakerColonCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-spk-usd-\(idx)")
            XCTAssertLessThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected USD colon speaker attribution for: \(headline)"
            )
        }

        let boePill = classifyHeadline("BoE's Pill: hawkish stance hits dollar", id: "i4-spk-boe-1")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boePill, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: boePill, asset: eurusd), 0.0, accuracy: 1e-9)

        let boeGov = classifyHeadline("BoE Governor: hawkish stance hits dollar", id: "i4-spk-boe-2")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeGov, asset: gbpusd), 0.0)

        let bojUchida = classifyHeadline("BoJ's Uchida: hawkish pivot hits dollar", id: "i4-spk-boj-1")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojUchida, asset: usdjpy), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojUchida, asset: eurusd), 0.0, accuracy: 1e-9)

        // 3. Trailing-colon title+summary, hard-seam precedence, degenerate colon safety, and comma-vs-semicolon after colon
        let ecbTitleColon = classifyHeadline("ECB:", summary: "Rate hike rattles dollar", id: "i4-ts-1")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbTitleColon, asset: eurusd), 0.0)

        let bojTitleColon = classifyHeadline("BoJ:", summary: "Hawkish pivot hits dollar", id: "i4-ts-2")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojTitleColon, asset: usdjpy), 0.0)

        let ecbParenTitleColon = classifyHeadline("ECB (Eurozone):", summary: "Rate hike rattles dollar", id: "i4-ts-3")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbParenTitleColon, asset: eurusd), 0.0)

        let ecbTitleHardBreak = classifyHeadline("ECB:", summary: "Growth slows. Hotter inflation lifts dollar", id: "i4-ts-4")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbTitleHardBreak, asset: eurusd), 0.0)

        let ecbDotColonSeam = classifyHeadline("ECB.:", summary: "Dollar rises on rate hike", id: "i4-ts-5")
        XCTAssertLessThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbDotColonSeam, asset: eurusd),
            0.0,
            "Coalesced '. :' must retain hard barrier precedence so ECB does not leak across title->summary"
        )

        let ecbNonColonSeam = classifyHeadline("ECB: rates steady", summary: "Dollar rises on rate hike", id: "i4-ts-6")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbNonColonSeam, asset: eurusd), 0.0)

        let degenerateColon = classifyHeadline("ECB:", summary: nil, id: "i4-ts-7")
        XCTAssertEqual(degenerateColon.sentiment, .volatileNeutral)
        XCTAssertEqual(degenerateColon.polarityScore, 0.0, accuracy: 1e-9)

        let ecbCommaAfterColon = classifyHeadline("ECB: rates steady, hawkish tone hits dollar", id: "i4-cc-1")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbCommaAfterColon, asset: eurusd), 0.0)

        let ecbSemiAfterColon = classifyHeadline("ECB: rates steady; dollar rises on rate hike", id: "i4-cc-2")
        XCTAssertLessThan(
            HeadlineSentimentClassifier.currencyAwarePolarity(for: ecbSemiAfterColon, asset: eurusd),
            0.0,
            "Hard semicolon after colon must break colon prefix scope"
        )

        let fedCommaAfterColon = classifyHeadline("Fed: growth slows, hawkish tone hits euro", id: "i4-cc-3")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedCommaAfterColon, asset: eurusd), 0.0)

        let bojCommaAfterColon = classifyHeadline("BoJ: inflation steady, hawkish pivot hits dollar", id: "i4-cc-4")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojCommaAfterColon, asset: usdjpy), 0.0)

        // 4. Parenthetical acronym / bracket / dash CB prefixes + strict soft-barrier verb-em-dash non-leakage
        let eurSoftPrefixCases = [
            "European Central Bank (ECB) rate hike rattles dollar",
            "[ECB] rate hike rattles dollar",
            "ECB - rate hike rattles dollar",
            "ECB \u{2014} rate hike rattles dollar"
        ]
        for (idx, headline) in eurSoftPrefixCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-soft-eur-\(idx)")
            XCTAssertGreaterThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected EUR soft-barrier prefix attribution for: \(headline)"
            )
        }

        let usdSoftPrefixCases = [
            "Federal Reserve (Fed) rate hike hits euro",
            "(Fed) rate hike hits euro"
        ]
        for (idx, headline) in usdSoftPrefixCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-soft-usd-\(idx)")
            XCTAssertLessThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected USD soft-barrier prefix attribution for: \(headline)"
            )
        }

        let bojParen = classifyHeadline("Bank of Japan (BoJ) hawkish pivot hits dollar", id: "i4-soft-boj")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojParen, asset: usdjpy), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: bojParen, asset: eurusd), 0.0, accuracy: 1e-9)

        let boeParen = classifyHeadline("Bank of England (BoE) rate hike weighs on dollar", id: "i4-soft-boe")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeParen, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeParen, asset: eurusd), 0.0, accuracy: 1e-9)

        let rbaParen = classifyHeadline("Reserve Bank of Australia (RBA) rate hike lifts USD", id: "i4-soft-rba")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbaParen, asset: audusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbaParen, asset: eurusd), 0.0, accuracy: 1e-9)

        let rbnzParen = classifyHeadline("Reserve Bank of New Zealand (RBNZ) rate hike lifts USD", id: "i4-soft-rbnz")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzParen, asset: nzdusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: rbnzParen, asset: eurusd), 0.0, accuracy: 1e-9)

        // Non-leakage guards: verb + em-dash, hard period after parenthetical, and parenthetical negation barrier
        let softNonLeakageUSD = [
            "ECB pauses \u{2014} hotter inflation lifts dollar",
            "ECB holds steady \u{2014} hotter inflation lifts dollar",
            "ECB (Eurozone) pauses \u{2014} hotter inflation lifts dollar",
            "ECB (Eurozone). U.S. CPI surges"
        ]
        for (idx, headline) in softNonLeakageUSD.enumerated() {
            let item = classifyHeadline(headline, id: "i4-noleak-\(idx)")
            XCTAssertLessThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "ECB must not leak across verb+em-dash or hard period on: \(headline)"
            )
        }

        let stocksDropPowell = classifyHeadline("Stocks drop (hawkish Powell)", id: "i4-noleak-powell")
        XCTAssertEqual(stocksDropPowell.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: stocksDropPowell, asset: us500), 0.0)

        // 5. 4-tier CB disambiguation & multi-CB same-clause ranking
        let fourTierEUR = [
            "ECB: surprise rate hike hits Fed outlook",
            "ECB: 14:30 surprise 25bp rate hike hits Fed outlook",
            "European Central Bank (ECB) surprise rate hike hits Fed outlook",
            "ECB: rates steady, rate hike hits Fed outlook",
            "ECB signals surprise rate hike hitting dollar",
            "Fed warns ECB rate hike could slow growth",
            "Fed: ECB: rate hike rattles dollar",
            "Dollar drops as rate hike by ECB rattles markets"
        ]
        for (idx, headline) in fourTierEUR.enumerated() {
            let item = classifyHeadline(headline, id: "i4-4t-eur-\(idx)")
            XCTAssertGreaterThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected EUR via 4-tier CB disambiguation for: \(headline)"
            )
        }

        let fourTierUSD = [
            "ECB: Fed rate hike hits euro",
            "ECB: rates steady, hawkish Fed lifts dollar",
            "ECB pauses: U.S. CPI surges",
            "BoJ eyes U.S. rate hike",
            "U.S. rate hike hits ECB outlook",
            "ECB echoes Fed rate hike warning"
        ]
        for (idx, headline) in fourTierUSD.enumerated() {
            let item = classifyHeadline(headline, id: "i4-4t-usd-\(idx)")
            XCTAssertLessThan(
                HeadlineSentimentClassifier.currencyAwarePolarity(for: item, asset: eurusd),
                0.0,
                "Expected USD via 4-tier CB disambiguation for: \(headline)"
            )
        }

        let boeUnexpected = classifyHeadline("BoE delivers unexpected rate hike rattling dollar", id: "i4-4t-boe")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeUnexpected, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: boeUnexpected, asset: eurusd), 0.0, accuracy: 1e-9)
    }

    func testHeadlineCompoundNounNegatorGuardsUnicodeApostropheAmpersandRangesAndParityCompleteness() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbpusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))
        let xauusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "XAU/USD"))

        func classifyHeadline(_ title: String, id: String) -> BreakingNewsItem {
            HeadlineSentimentClassifier.classify(
                id: id, title: title, source: "Wire", publishedEpochSeconds: now - 300
            )
        }

        // 1. Bare "end" / "block" compound-noun guards (non-negated + double-negation trap fixes) & verbal preservations
        let compoundNounExpected: [(String, NewsSentiment)] = [
            ("Year-end rally lifts S&P 500", .bullish),
            ("Month-end selloff hits tech stocks", .bearish),
            ("Quarter-end outflows accelerate", .bearish),
            ("Long-end Treasury selloff deepens", .bearish),
            ("Front-end yields surge on CPI", .bullish),
            ("End-of-year rally builds momentum", .bullish),
            ("End of month selloff weighs on BTC", .bearish),
            ("No year-end rally expected", .bearish),
            ("No month-end selloff seen", .bullish),
            ("Block Inc. earnings beat lifts fintech", .bullish),
            ("Block shares surge after guidance", .bullish),
            ("Bitcoin block size upgrade approved", .bullish),
            ("Block trade triggers selloff", .bearish)
        ]
        for (idx, (headline, expected)) in compoundNounExpected.enumerated() {
            let item = classifyHeadline(headline, id: "i4-noun-\(idx)")
            XCTAssertEqual(item.sentiment, expected, "Compound-noun end/block guard failed for: \(headline)")
        }

        let yearEndECB = classifyHeadline("Year-end ECB rate hike rattles dollar", id: "i4-noun-ecb")
        XCTAssertEqual(yearEndECB.sentiment, .bearish)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: yearEndECB, asset: eurusd), 0.0)

        let verbalEndBlockExpected: [(String, NewsSentiment)] = [
            ("SEC ends lawsuit", .bullish),
            ("Fed ends rate hikes", .bullish),
            ("Regulator blocks ETF approval", .bearish),
            ("Regulators block ETF approval", .bearish),
            ("SEC will not end lawsuit", .bearish),
            ("SEC cannot block ETF approval", .bullish),
            ("Fed unlikely to end rate hikes", .bearish),
            ("Regulator moves to block ETF approval", .bearish),
            ("Fed does not yet end rate hikes", .bearish)
        ]
        for (idx, (headline, expected)) in verbalEndBlockExpected.enumerated() {
            let item = classifyHeadline(headline, id: "i4-verb-\(idx)")
            XCTAssertEqual(item.sentiment, expected, "Verbal end/block preservation failed for: \(headline)")
        }
        let fedNotYetEnd = classifyHeadline("Fed does not yet end rate hikes", id: "i4-verb-notyet")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedNotYetEnd, asset: eurusd), 0.0)

        // 2. U+02BC (ʼ) modifier-letter apostrophe parity with ASCII '
        let u02bcContraction = classifyHeadline("Fed doesn\u{02BC}t rule out rate hike", id: "i4-u02bc-1")
        XCTAssertEqual(u02bcContraction.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: u02bcContraction, asset: eurusd), 0.0)

        let u02bcBoE = classifyHeadline("BoE\u{02BC}s hawkish USD view", id: "i4-u02bc-2")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: u02bcBoE, asset: gbpusd), 0.0)
        XCTAssertEqual(HeadlineSentimentClassifier.currencyAwarePolarity(for: u02bcBoE, asset: eurusd), 0.0, accuracy: 1e-9)

        let u02bcSEC = classifyHeadline("SEC\u{02BC}s lawsuit", id: "i4-u02bc-3")
        XCTAssertEqual(u02bcSEC.polarityScore, -1.8, accuracy: 1e-9)

        // 3. Standalone "&" clause barrier (zero regression on S&P 500)
        let ampCases = [
            "Bitcoin drops & crashes below $60k",
            "Stocks drop & selloff deepens",
            "Fed rejects & denies rate cut"
        ]
        for (idx, headline) in ampCases.enumerated() {
            let item = classifyHeadline(headline, id: "i4-amp-\(idx)")
            XCTAssertEqual(item.sentiment, .bearish, "Standalone '&' barrier failed for: \(headline)")
        }
        let goldAmp = classifyHeadline("Gold drops & hotter inflation lifts dollar", id: "i4-amp-gold")
        XCTAssertEqual(goldAmp.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: goldAmp, asset: xauusd), 0.0)

        // 4. Formatted en-dash numeric ranges (single-token merge) vs spaced/word-adjacent dash barriers
        let fedRangeCut = classifyHeadline("Fed rules out 0.25%\u{2013}0.50% rate cut", id: "i4-rng-1")
        XCTAssertEqual(fedRangeCut.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedRangeCut, asset: eurusd), 0.0)

        let fedRangePause = classifyHeadline("Fed pauses 5.25%\u{2013}5.50% rate hikes", id: "i4-rng-2")
        XCTAssertEqual(fedRangePause.sentiment, .bullish)
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedRangePause, asset: eurusd), 0.0)

        let fedRangeHoldOff = classifyHeadline("Fed holds off on 0.25%\u{2013}0.50% rate cut", id: "i4-rng-3")
        XCTAssertEqual(fedRangeHoldOff.sentiment, .bearish)
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedRangeHoldOff, asset: eurusd), 0.0)

        let formattedRangeBearish = [
            "No 0.25%\u{2013}0.50% July rate cut",
            "No $90,000\u{2013}$100,000 breakout yet",
            "No \u{20AC}1.05\u{2013}\u{20AC}1.10 breakout yet",
            "No $90k\u{2013}$100k breakout yet",
            "Fed rules out 25bp\u{2013}50bp rate cut",
            "Apple drops 4% \u{2013} earnings miss",
            "Bitcoin drops\u{2013}exchange hack"
        ]
        for (idx, headline) in formattedRangeBearish.enumerated() {
            let item = classifyHeadline(headline, id: "i4-rng-b-\(idx)")
            XCTAssertEqual(item.sentiment, .bearish, "Formatted en-dash range/barrier failed for: \(headline)")
        }

        // 5. Outer-hop "for"/"that", "denying"/"never", causal participles, conjunctions (not "yet"), and "prevent*"
        let parityExpected: [(String, NewsSentiment)] = [
            ("Fed sees no need for pausing rate hikes", .bearish),
            ("Powell is not for pausing rate hikes", .bearish),
            ("Powell denies that Fed paused rate hikes", .bearish),
            ("Fed denies that it ruled out rate hike", .bearish),
            ("CEO denies that SEC dropped lawsuit", .bearish),
            ("Fed says it's unlikely that SEC drops lawsuit", .bearish),
            ("Fed does not deny that SEC dropped lawsuit", .bullish),
            ("CEO denying that exchange hack occurred", .bullish),
            ("Powell was never that hawkish", .bullish),
            ("Powell isn t that hawkish", .bullish),
            ("Exchange halts withdrawals citing hack", .bearish),
            ("Bank halts withdrawals citing insolvency", .bearish),
            ("Fed pauses citing hotter inflation", .bearish),
            ("Gold drops though hotter inflation persists", .bearish),
            ("Bitcoin drops although outflows accelerate", .bearish),
            ("Fed pauses then rate hike resumes", .bearish),
            ("Fed does not yet rule out rate hike", .bearish),
            ("Exchange fails to prevent exploit", .bearish),
            ("Fed cannot prevent rate hike", .bearish),
            ("Circuit breaker prevents crash", .bullish),
            ("Hotter inflation prevents Fed from pausing rate hikes", .bearish),
            ("Court prevents SEC from blocking ETF approval", .bullish)
        ]
        for (idx, (headline, expected)) in parityExpected.enumerated() {
            let item = classifyHeadline(headline, id: "i4-par-\(idx)")
            XCTAssertEqual(item.sentiment, expected, "Negation parity/barrier case failed for: \(headline)")
        }

        let noNeedPausing = classifyHeadline("Fed sees no need for pausing rate hikes", id: "i4-par-eur-1")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: noNeedPausing, asset: eurusd), 0.0)

        let neverHawkish = classifyHeadline("Powell was never that hawkish", id: "i4-par-eur-2")
        XCTAssertGreaterThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: neverHawkish, asset: eurusd), 0.0)

        let fedCitingInflation = classifyHeadline("Fed pauses citing hotter inflation", id: "i4-par-eur-3")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: fedCitingInflation, asset: eurusd), 0.0)

        let goldThoughInflation = classifyHeadline("Gold drops though hotter inflation persists", id: "i4-par-xau-1")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: goldThoughInflation, asset: xauusd), 0.0)

        let notYetRuleOut = classifyHeadline("Fed does not yet rule out rate hike", id: "i4-par-eur-4")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: notYetRuleOut, asset: eurusd), 0.0)

        let cannotPreventHike = classifyHeadline("Fed cannot prevent rate hike", id: "i4-par-eur-5")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: cannotPreventHike, asset: eurusd), 0.0)

        let preventFromPausing = classifyHeadline("Hotter inflation prevents Fed from pausing rate hikes", id: "i4-par-eur-6")
        XCTAssertLessThan(HeadlineSentimentClassifier.currencyAwarePolarity(for: preventFromPausing, asset: eurusd), 0.0)

        // Inner-search "from" guard: "outflows" after "from" must stay un-negated
        let bailoutFromOutflows = classifyHeadline("Bailout prevents bankruptcy from outflows", id: "i4-par-from-guard")
        XCTAssertEqual(bailoutFromOutflows.sentiment, .bullish)
        XCTAssertTrue(bailoutFromOutflows.matchedKeywords.contains("negated:bankruptcy"))
        XCTAssertTrue(bailoutFromOutflows.matchedKeywords.contains("outflows"))
        XCTAssertFalse(bailoutFromOutflows.matchedKeywords.contains("negated:outflows"))
    }

    func testHeadlineHigherForLongerEurozoneAndDownstreamNewsTradeAnalyzerParity() throws {
        let now: TimeInterval = 1_760_000_000
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbpusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))
        let usdjpy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "USD/JPY"))
        let xauusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "XAU/USD"))

        // 1. "higher for longer" bearishTerms parity across classify, analyzeNewsCatalyst, and NewsTradeAnalyzer.summarize
        let powellHFL = HeadlineSentimentClassifier.classify(
            id: "i4-hfl-1", title: "Powell signals higher for longer", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(powellHFL.sentiment, .bearish)
        XCTAssertEqual(powellHFL.polarityScore, -1.6, accuracy: 1e-9)
        let powellHFLSummary = NewsTradeAnalyzer.summarize(newsItem: powellHFL)
        XCTAssertEqual(powellHFLSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bearish)
        XCTAssertEqual(powellHFLSummary.assetImpacts.first { $0.symbol == "XAU/USD" }?.direction, .bearish)
        XCTAssertEqual(powellHFLSummary.assetImpacts.first { $0.symbol == "USD/JPY" }?.direction, .bullish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [powellHFL], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: xauusd, breakingNews: [powellHFL], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: usdjpy, breakingNews: [powellHFL], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )

        let fomcHFL = HeadlineSentimentClassifier.classify(
            id: "i4-hfl-2", title: "FOMC signals higher for longer", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(fomcHFL.sentiment, .bearish)
        let fomcHFLSummary = NewsTradeAnalyzer.summarize(newsItem: fomcHFL)
        XCTAssertEqual(fomcHFLSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bearish)
        XCTAssertEqual(fomcHFLSummary.assetImpacts.first { $0.symbol == "USD/JPY" }?.direction, .bullish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [fomcHFL], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: usdjpy, breakingNews: [fomcHFL], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )

        let powellGBP = HeadlineSentimentClassifier.classify(
            id: "i4-hfl-3", title: "Powell: higher for longer weighs on GBP/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(powellGBP.sentiment, .bearish)
        XCTAssertEqual(NewsTradeAnalyzer.summarize(newsItem: powellGBP).assetImpacts.first { $0.symbol == "GBP/USD" }?.direction, .bearish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: gbpusd, breakingNews: [powellGBP], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )

        let hflMixed = HeadlineSentimentClassifier.classify(
            id: "i4-hfl-4", title: "Powell signals higher for longer despite cooler inflation", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(hflMixed.sentiment, .volatileNeutral)
        XCTAssertEqual(hflMixed.polarityScore, 0.0, accuracy: 1e-9)
        let hflMixedSummary = NewsTradeAnalyzer.summarize(newsItem: hflMixed)
        XCTAssertEqual(hflMixedSummary.headlineBias, .twoWayWhipsaw)
        XCTAssertEqual(hflMixedSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .twoWayWhipsaw)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [hflMixed], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .neutral
        )

        // 2. "eurozone" assetMatchers parity for EUR/USD
        let eurozoneHike = HeadlineSentimentClassifier.classify(
            id: "i4-ez-1", title: "Eurozone rate hike looms", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(eurozoneHike.affectedAssets.contains("EUR/USD"))
        XCTAssertEqual(NewsTradeAnalyzer.summarize(newsItem: eurozoneHike).assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bullish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [eurozoneHike], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )

        let eurozoneCut = HeadlineSentimentClassifier.classify(
            id: "i4-ez-2", title: "Eurozone rate cut looms", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertTrue(eurozoneCut.affectedAssets.contains("EUR/USD"))
        XCTAssertEqual(NewsTradeAnalyzer.summarize(newsItem: eurozoneCut).assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bearish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [eurozoneCut], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )

        // 3. Cross-field summary, bare FX pair, parenthetical CB, and non-exposed currency isolation parity
        let jacksonHole = HeadlineSentimentClassifier.classify(
            id: "i4-par-jh",
            title: "Powell speaks at Jackson Hole",
            summary: "Rate hike weighs on EUR/USD",
            source: "RSS",
            publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(NewsTradeAnalyzer.summarize(newsItem: jacksonHole).assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bearish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [jacksonHole], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .short
        )

        let rateCutLiftsEUR = HeadlineSentimentClassifier.classify(
            id: "i4-par-rc", title: "Rate cut lifts EUR/USD", source: "Wire", publishedEpochSeconds: now - 300
        )
        XCTAssertEqual(NewsTradeAnalyzer.summarize(newsItem: rateCutLiftsEUR).assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bullish)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [rateCutLiftsEUR], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )

        let ecbEurozoneColon = HeadlineSentimentClassifier.classify(
            id: "i4-par-ecb", title: "ECB (Eurozone): rate hike rattles dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        let ecbEurozoneSummary = NewsTradeAnalyzer.summarize(newsItem: ecbEurozoneColon)
        XCTAssertEqual(ecbEurozoneSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .bullish)
        XCTAssertEqual(ecbEurozoneSummary.assetImpacts.first { $0.symbol == "USD/JPY" }?.direction, .neutral)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [ecbEurozoneColon], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: usdjpy, breakingNews: [ecbEurozoneColon], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .neutral
        )

        let boeParenParity = HeadlineSentimentClassifier.classify(
            id: "i4-par-boe", title: "Bank of England (BoE) rate hike weighs on dollar", source: "Wire", publishedEpochSeconds: now - 300
        )
        let boeParenSummary = NewsTradeAnalyzer.summarize(newsItem: boeParenParity)
        XCTAssertEqual(boeParenSummary.assetImpacts.first { $0.symbol == "GBP/USD" }?.direction, .bullish)
        XCTAssertEqual(boeParenSummary.assetImpacts.first { $0.symbol == "EUR/USD" }?.direction, .neutral)
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: gbpusd, breakingNews: [boeParenParity], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .long
        )
        XCTAssertEqual(
            HeadlineSentimentClassifier.analyzeNewsCatalyst(for: eurusd, breakingNews: [boeParenParity], fearGreed: nil, nowEpochSeconds: now)?.direction,
            .neutral
        )
    }

    func testNewsTradeAnalyzerExpiredTTLForexFactoryPendingOrderFlowOriginAndNeutralVerdict() {
        let now: TimeInterval = 1_760_000_000
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!

        // 1. Expired TTL published event with forecast MUST report expired window, NOT "without a consensus forecast"
        let expiredCPI = EconomicEvent(
            semanticKey: "US|cpi|exp", source: .biquote, countryCode: "US", currency: "USD",
            name: "US CPI y/y", canonicalIndicator: .cpi, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 5.0 * 3_600.0, unit: "%",
            actual: 3.4, forecast: 3.0, previous: 2.9, supportsActualRelease: true
        )
        let expiredSummary = NewsTradeAnalyzer.summarize(event: expiredCPI, nowEpochSeconds: now)
        XCTAssertTrue(expiredSummary.recap.lowercased().contains("expired"), "Expired event must mention TTL expiry: \(expiredSummary.recap)")
        XCTAssertFalse(expiredSummary.recap.contains("without a consensus forecast"))

        // 2. Forex Factory schedule-only past event MUST NOT stay locked pending for 60m after release
        let ffPastEvent = EconomicEvent(
            semanticKey: "US|cpi|ff-past", source: .forexFactory, countryCode: "US", currency: "USD",
            name: "US CPI y/y", canonicalIndicator: .cpi, importance: .high, timeMode: .exact,
            scheduledEpochSeconds: now - 1_200.0, actual: nil, forecast: 3.0, supportsActualRelease: false
        )
        let ffSummary = NewsTradeAnalyzer.summarize(event: ffPastEvent, nowEpochSeconds: now)
        XCTAssertFalse(ffSummary.isPreReleasePending, "Forex Factory schedule-only past event must not hold a 60m pending lock")

        // 3. Clean closed candles that score <50% floor must NOT claim "insufficient closed candles"
        let flatCandles = (0..<60).map { i in
            makeBar(index: i, open: 50_000, high: 50_020, low: 49_980, close: 50_000, step: 3_600, baseEpoch: now - 61 * 3_600)
        }
        let neutralSummary = NewsMarketSummary(
            title: "Routine Market Update", source: "Wire", timestampEpochSeconds: now - 600,
            url: nil, severity: .low, headlineBias: .neutral, recap: "In-line update.",
            whyItMovesMarket: [], assetImpacts: [
                NewsAssetImpactSummary(symbol: "BTC/USDT", displayName: "Bitcoin", direction: .neutral, rationale: "Neutral", severity: .low)
            ],
            isPreReleasePending: false, isWhipsawGuardActive: false
        )
        let strictCfg = EngineConfig(
            minimumConfidencePercent: 95.0,
            minimumRiskReward: 5.0,
            minimumAlignedStrategies: 6,
            enabledStrategies: [.ictBos]
        )
        let floorEval = NewsTradeAnalyzer.evaluateTrade(
            summary: neutralSummary,
            asset: btc,
            rawEntryCandles: flatCandles,
            rawHTFCandles: [],
            timeframe: .h1,
            config: strictCfg,
            dataProvider: "Binance Vision",
            serverNowEpochSeconds: now
        )
        XCTAssertEqual(floorEval.verdict, .waitNoTrade)
        XCTAssertFalse(floorEval.headlineSummary.lowercased().contains("insufficient closed candles"), "Clean feed below 50% floor must not report insufficient closed candles")

        // 4. Shared currency-aware polarity in NewsTradeAnalyzer.summarize(newsItem:) matches HeadlineSentimentClassifier
        let fedItem = HeadlineSentimentClassifier.classify(
            id: "shared-1", title: "Fed rate hike hits ECB outlook", source: "Wire", publishedEpochSeconds: now - 300
        )
        let newsSummary = NewsTradeAnalyzer.summarize(newsItem: fedItem)
        let eurImpact = newsSummary.assetImpacts.first { $0.symbol == "EUR/USD" }
        XCTAssertEqual(eurImpact?.direction, .bearish, "NewsTradeAnalyzer must delegate to shared proximity-aware currencyAwarePolarity")
    }

    func testNewsTradeAnalyzerStrongSignalOriginTechnicalOnlyAndOrderFlowVeto() throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        // Anchor final bar close at 16:00 UTC (crypto funding prime window)
        var utcComps = DateComponents()
        utcComps.year = 2026
        utcComps.month = 6
        utcComps.day = 15
        utcComps.hour = 16
        utcComps.minute = 0
        let now = MarketHolidayCalendar.utcCalendar.date(from: utcComps)!.timeIntervalSince1970
        let baseEpoch = now - 65.0 * 3_600.0

        // Construct clean uptrending 65-bar BTC/USDT 1H series aligning 4 independent strategies across 2 pillars:
        // candle_bullish_engulfing + candle_displacement (.priceAction) and momentum_ema_pullback + momentum_rvol (.momentum),
        // with trending regime (ER ~0.61, lastBarTRMult ~1.51) and breakout above all prior highs (zero blocking swings).
        var trendCandles: [Candle] = []
        var price = 60_000.0
        for i in 0..<62 {
            let o = price
            let c = price + 25.0
            trendCandles.append(makeBar(
                index: i, open: o, high: c + 190.0, low: o - 190.0, close: c,
                volume: 1_000.0, step: 3_600.0, baseEpoch: baseEpoch
            ))
            price = c
        }
        // Bar 62: modest pullback toward EMA-20
        trendCandles.append(makeBar(
            index: 62, open: price, high: price + 80.0, low: price - 200.0, close: price - 140.0,
            volume: 1_000.0, step: 3_600.0, baseEpoch: baseEpoch
        ))
        price -= 140.0
        // Bar 63 (prev): bearish pullback dipping into EMA-20
        let b63Open = price
        let b63Close = price - 100.0
        trendCandles.append(makeBar(
            index: 63, open: b63Open, high: b63Open + 80.0, low: b63Close - 80.0, close: b63Close,
            volume: 1_000.0, step: 3_600.0, baseEpoch: baseEpoch
        ))
        // Bar 64 (last): bullish engulfing + displacement (~1.54x ATR, 92% body) + EMA-20 bounce + 3.2x RVOL
        let b64Open = b63Close - 10.0
        let b64Close = b63Open + 460.0
        trendCandles.append(makeBar(
            index: 64, open: b64Open, high: b64Close + 25.0, low: b64Open - 25.0, close: b64Close,
            volume: 3_200.0, step: 3_600.0, baseEpoch: baseEpoch
        ))

        let liveCfg = EngineConfig(
            minimumConfidencePercent: 65.0,
            minimumRiskReward: 1.5,
            minimumAlignedStrategies: 3,
            enabledStrategies: [.candleBullishEngulfing, .candleDisplacement, .momentumEmaPullback, .momentumRvol],
            isOrderFlowEnabled: true
        )

        let neutralSummary = NewsMarketSummary(
            title: "In-Line Macro Update", source: "Wire", timestampEpochSeconds: now - 300,
            url: nil, severity: .low, headlineBias: .neutral, recap: "In-line macro print.",
            whyItMovesMarket: [], assetImpacts: [
                NewsAssetImpactSummary(symbol: "BTC/USDT", displayName: "Bitcoin", direction: .neutral, rationale: "Neutral", severity: .low)
            ],
            isPreReleasePending: false, isWhipsawGuardActive: false
        )

        // 1. Neutral news + real strong signal -> origin == .news AND verdict == .technicalOnlySetup (NOT .actionableSetup!)
        let neutralEval = NewsTradeAnalyzer.evaluateTrade(
            summary: neutralSummary,
            asset: btc,
            rawEntryCandles: trendCandles,
            rawHTFCandles: [],
            timeframe: .h1,
            config: liveCfg,
            dataProvider: "OKX",
            serverNowEpochSeconds: now,
            orderFlowSnapshot: nil
        )
        let baseSignal = try XCTUnwrap(neutralEval.signal, "Clean 4-strategy trending BTC setup must produce a signal")
        XCTAssertEqual(baseSignal.category, .strongSignal, "Baseline BTC setup must clear all technical gates as .strongSignal")
        XCTAssertEqual(baseSignal.direction, .long)
        XCTAssertEqual(baseSignal.origin, .news, "NewsTradeAnalyzer.evaluateTrade must stamp signal.origin == .news")
        XCTAssertEqual(neutralEval.verdict, .technicalOnlySetup, "Neutral news with strong technical setup must yield .technicalOnlySetup (NOT .actionableSetup)")

        // 2. Bullish news + same strong signal without conflicting Order Flow -> .actionableSetup
        let bullishSummary = NewsMarketSummary(
            title: "Spot Bitcoin ETF Record Inflows", source: "Wire", timestampEpochSeconds: now - 300,
            url: nil, severity: .high, headlineBias: .bullish, recap: "Strong institutional inflows.",
            whyItMovesMarket: [], assetImpacts: [
                NewsAssetImpactSummary(symbol: "BTC/USDT", displayName: "Bitcoin", direction: .bullish, rationale: "Bullish inflows", severity: .high)
            ],
            isPreReleasePending: false, isWhipsawGuardActive: false
        )
        let alignedEval = NewsTradeAnalyzer.evaluateTrade(
            summary: bullishSummary,
            asset: btc,
            rawEntryCandles: trendCandles,
            rawHTFCandles: [],
            timeframe: .h1,
            config: liveCfg,
            dataProvider: "OKX",
            serverNowEpochSeconds: now,
            orderFlowSnapshot: nil
        )
        XCTAssertEqual(alignedEval.signal?.origin, .news)
        XCTAssertEqual(alignedEval.verdict, .actionableSetup)

        // 3. Forward conflicting crypto OrderFlowSnapshot (confirmed blocking Ask Wall strictly between entry & TP1)
        //    -> orderFlowStatus == "conflicting", hard veto downgrades category, and verdict == .waitNoTrade!
        let lv = try XCTUnwrap(baseSignal.levels)
        let mid = lv.entryMid
        let wallPrice = (lv.entryMid + lv.tp1) * 0.5
        let sellTrades = (0..<24).map { i in
            OrderFlowTrade(
                price: mid - Double(i) * 5.0,
                quantity: 8.0,
                isBuyerMaker: true,
                timestampEpochSeconds: now - Double(24 - i)
            )
        }
        let conflictingOF = OrderFlowSnapshot(
            timestampEpochSeconds: now - 1.0,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: mid,
            bestBid: mid - 5.0,
            bestAsk: mid + 5.0,
            spreadBps: (10.0 / mid) * 10_000.0,
            bids: [
                OrderBookLevel(price: mid - 5.0, quantity: 6.0),
                OrderBookLevel(price: mid - 25.0, quantity: 6.0),
                OrderBookLevel(price: mid - 50.0, quantity: 6.0)
            ],
            asks: [
                OrderBookLevel(price: mid + 5.0, quantity: 10.0),
                OrderBookLevel(price: wallPrice, quantity: 140.0), // 14x median confirmed Ask Wall blocking Entry -> TP1
                OrderBookLevel(price: lv.tp1 + 50.0, quantity: 10.0)
            ],
            recentTrades: sellTrades,
            recentLiquidations: [],
            confirmedWallPrices: [wallPrice]
        )

        let vetoedEval = NewsTradeAnalyzer.evaluateTrade(
            summary: bullishSummary,
            asset: btc,
            rawEntryCandles: trendCandles,
            rawHTFCandles: [],
            timeframe: .h1,
            config: liveCfg,
            dataProvider: "OKX",
            serverNowEpochSeconds: now,
            orderFlowSnapshot: conflictingOF
        )
        let vetoedSignal = try XCTUnwrap(vetoedEval.signal)
        XCTAssertEqual(vetoedSignal.origin, .news)
        XCTAssertEqual(vetoedSignal.orderFlowStatus, "conflicting", "Forwarded blocking Ask Wall snapshot must set orderFlowStatus == 'conflicting'")
        XCTAssertNotEqual(vetoedSignal.category, .strongSignal, "Confirmed blocking Ask Wall must hard-veto .strongSignal")
        XCTAssertEqual(vetoedEval.verdict, .waitNoTrade, "Hard Order Flow conflict must downgrade NewsTradeAnalyzer verdict to .waitNoTrade")
    }

    // MARK: - 6. OrderFlowAnalyzer & OrderFlowNarrativeBuilder

    func testOrderFlowBBOMicropriceLiquidationTTLFlowDenominatorAndMemeCoinWallTolerance() {
        let now: TimeInterval = 1_760_000_000
        // 1. Balanced BBO (99.99 / 100.01, equal top qty) with offset snap.midPrice (100.10) -> micropriceBias MUST be 0.0!
        let balancedBids = [
            OrderBookLevel(price: 99.99, quantity: 20.0),
            OrderBookLevel(price: 99.95, quantity: 20.0),
            OrderBookLevel(price: 99.90, quantity: 20.0)
        ]
        let balancedAsks = [
            OrderBookLevel(price: 100.01, quantity: 20.0),
            OrderBookLevel(price: 100.05, quantity: 20.0),
            OrderBookLevel(price: 100.10, quantity: 20.0)
        ]
        // Include a stale liquidation (> 300s old) AND test REST snapshot (0 trades) liquidation zeroing
        let staleLiq = OrderFlowLiquidation(price: 100.0, sizeInSameUnits: 500.0, isLongLiquidation: true, timestampEpochSeconds: now - 450.0)
        let freshLiq = OrderFlowLiquidation(price: 100.0, sizeInSameUnits: 50.0, isLongLiquidation: true, timestampEpochSeconds: now - 30.0)

        let offsetMidSnap = OrderFlowSnapshot(
            timestampEpochSeconds: now, venue: "OKX", isLiveWebSocket: true,
            midPrice: 100.10, bestBid: 99.99, bestAsk: 100.01, spreadBps: 2.0,
            bids: balancedBids, asks: balancedAsks,
            recentTrades: [], // 0 trades -> flow-vs-flow liq ratio MUST be 0 (never divided by book stock!)
            recentLiquidations: [staleLiq, freshLiq]
        )
        let evalOffset = OrderFlowAnalyzer.evaluate(
            snapshot: offsetMidSnap, marketClass: .crypto, isOrderFlowEnabled: true, isLiveEvaluation: true,
            candidateDirection: .long, nowEpochSeconds: now
        )
        XCTAssertEqual(evalOffset.micropriceBias, 0.0, accuracy: 1e-9, "Balanced BBO must yield 0.0 micropriceBias even when snap.midPrice is offset")
        XCTAssertEqual(evalOffset.longLiquidationRatio, 0.0, accuracy: 1e-9, "Zero trade volume must not divide liquidations by orderbook stock")

        // With live trades, ONLY fresh (<= 300s) liquidation is counted (50 / 100 = 0.50, not 550 / 100 = 5.0!)
        let trades = (0..<20).map { i in
            OrderFlowTrade(price: 100.0, quantity: 5.0, isBuyerMaker: (i % 2 == 0), timestampEpochSeconds: now - Double(20 - i))
        }
        let liveLiqSnap = OrderFlowSnapshot(
            timestampEpochSeconds: now, venue: "OKX", isLiveWebSocket: true,
            midPrice: 100.0, bestBid: 99.99, bestAsk: 100.01, spreadBps: 2.0,
            bids: balancedBids, asks: balancedAsks,
            recentTrades: trades,
            recentLiquidations: [staleLiq, freshLiq]
        )
        let evalLiq = OrderFlowAnalyzer.evaluate(
            snapshot: liveLiqSnap, marketClass: .crypto, isOrderFlowEnabled: true, isLiveEvaluation: true,
            candidateDirection: .long, nowEpochSeconds: now
        )
        XCTAssertEqual(evalLiq.longLiquidationRatio, 0.50, accuracy: 1e-6, "Stale >300s liquidations must be pruned")

        // 2. Sub-cent meme coin (PEPE at 0.00000800): confirmed wall at 0.00000800 must NOT confirm unrelated wall 50 bps away (0.00000804, delta 4e-8)
        let pepeBids = [
            OrderBookLevel(price: 0.00000799, quantity: 1_000_000),
            OrderBookLevel(price: 0.00000798, quantity: 1_000_000),
            OrderBookLevel(price: 0.00000797, quantity: 1_000_000)
        ]
        let pepeAsks = [
            OrderBookLevel(price: 0.00000801, quantity: 1_000_000),
            OrderBookLevel(price: 0.00000804, quantity: 6_000_000), // 6x wall, 50 bps above 0.00000800 (delta = 4e-8)
            OrderBookLevel(price: 0.00000808, quantity: 1_000_000)
        ]
        let pepeSnap = OrderFlowSnapshot(
            timestampEpochSeconds: now, venue: "OKX", isLiveWebSocket: true,
            midPrice: 0.00000800, bestBid: 0.00000799, bestAsk: 0.00000801, spreadBps: 25.0,
            bids: pepeBids, asks: pepeAsks,
            confirmedWallPrices: [0.00000800] // 50 bps away from 0.00000804!
        )
        let pepeEval = OrderFlowAnalyzer.evaluate(
            snapshot: pepeSnap, marketClass: .crypto, isOrderFlowEnabled: true, isLiveEvaluation: true,
            candidateDirection: .long, nowEpochSeconds: now
        )
        XCTAssertEqual(pepeEval.nearestAskWall?.price, 0.00000804)
        XCTAssertEqual(pepeEval.nearestAskWall?.isConfirmed, false, "Scale-invariant relative wall tolerance must NOT falsely confirm sub-cent meme wall 50 bps away")
    }

    func testOrderFlowNarrativeRESTHonestyLiveWarmupLowLiquidityAndWallRelations() throws {
        let prec = ChartPricePrecision.resolve(symbol: "BTC/USDT", marketClass: .crypto, referencePrice: 60_000.0)

        // 1. High-OBI REST snapshot (aligned, 0 trades, isLiveStream == false) MUST NOT claim "Aggressive Buyers Confirming"
        let restAligned = ChartOrderFlowSummary(
            obiWeighted: 0.65, cvdRatio: 0.0, alignment: OrderFlowAlignment.aligned.rawValue,
            venue: "OKX", isLiveStream: false, spreadBps: 1.5, compositeScore: 0.28,
            tradeSampleCount: 0, divergenceRaw: OrderFlowDivergence.notEvaluated.rawValue,
            absorptionRaw: OrderFlowAbsorptionState.notEvaluated.rawValue
        )
        let restNarr = OrderFlowNarrativeBuilder.build(
            summary: restAligned, direction: .long, entry: 60_000, stopLoss: 59_000, target1: 62_000, target2: 64_000, precision: prec
        )
        XCTAssertFalse(restNarr.heroVerdict.contains("Aggressive Buyers Confirming"))
        XCTAssertTrue(restNarr.heroVerdict.contains("REST Book Only"))
        XCTAssertTrue(restNarr.actionableTakeaway.contains("REST snapshot"))

        // 2. Live WebSocket warming up (< 20 trades) must show "Warming up live tape (7/20)", NEVER "batch REST scan"
        let warmupLive = ChartOrderFlowSummary(
            obiWeighted: 0.50, cvdRatio: 0.10, alignment: OrderFlowAlignment.aligned.rawValue,
            venue: "Bybit", isLiveStream: true, spreadBps: 1.5, compositeScore: 0.25,
            tradeSampleCount: 7, divergenceRaw: OrderFlowDivergence.notEvaluated.rawValue,
            absorptionRaw: OrderFlowAbsorptionState.notEvaluated.rawValue
        )
        let warmupNarr = OrderFlowNarrativeBuilder.build(
            summary: warmupLive, direction: .long, entry: 60_000, stopLoss: 59_000, target1: 62_000, target2: 64_000, precision: prec
        )
        XCTAssertFalse(warmupNarr.heroVerdict.contains("Aggressive Buyers Confirming"))
        for card in warmupNarr.eventCards {
            XCTAssertFalse(card.detail.contains("batch REST scan"), "Live WS warm-up card must NEVER say batch REST scan: \(card.detail)")
            XCTAssertTrue(card.detail.contains("7/20"), "Live WS warm-up card must report progress: \(card.detail)")
        }

        // 3. Low-liquidity / unavailable state must be consistent across ALL narrative fields
        let thinSummary = ChartOrderFlowSummary(
            obiWeighted: 0.0, cvdRatio: 0.0, alignment: OrderFlowAlignment.unavailable.rawValue,
            venue: "OKX", isLiveStream: true, spreadBps: 95.0, isLowLiquidity: true
        )
        let thinNarr = OrderFlowNarrativeBuilder.build(
            summary: thinSummary, direction: .long, entry: 60_000, stopLoss: 59_000, target1: 62_000, target2: 64_000, precision: prec
        )
        XCTAssertFalse(thinNarr.restingBookSummary.contains("Balanced resting book"))
        XCTAssertFalse(thinNarr.actionableTakeaway.contains("Order flow is neutral"))
        let liqCard = try XCTUnwrap(thinNarr.eventCards.first { $0.id == "liquidations" })
        XCTAssertFalse(liqCard.isEvaluated)
        XCTAssertNotEqual(liqCard.statusLabel, "Calm Tape")

        // 4. Non-blocking ask wall strictly below Long Entry & bid wall strictly above Short Entry
        let askBelowEntry = ChartOrderFlowSummary(
            obiWeighted: -0.1, cvdRatio: 0.0, alignment: OrderFlowAlignment.neutral.rawValue,
            venue: "OKX", isLiveStream: true, askWallPrice: 60_050.0, askWallConfirmed: true,
            tradeSampleCount: 30
        )
        let longWallNarr = OrderFlowNarrativeBuilder.build(
            summary: askBelowEntry, direction: .long, entry: 60_100.0, stopLoss: 59_400.0, target1: 61_200.0, target2: 62_400.0, precision: prec
        )
        let askCard = try XCTUnwrap(longWallNarr.wallLevelComparisons.first { $0.side == "Ask Wall" })
        XCTAssertFalse(askCard.levelRelation.contains("Overhead ask liquidity above targets"), "Ask wall below Long entry must not claim 'above targets'")
        XCTAssertTrue(askCard.levelRelation.contains("below your Long Entry"))

        let bidAboveEntry = ChartOrderFlowSummary(
            obiWeighted: 0.1, cvdRatio: 0.0, alignment: OrderFlowAlignment.neutral.rawValue,
            venue: "OKX", isLiveStream: true, bidWallPrice: 60_200.0, bidWallConfirmed: true,
            tradeSampleCount: 30
        )
        let shortWallNarr = OrderFlowNarrativeBuilder.build(
            summary: bidAboveEntry, direction: .short, entry: 60_100.0, stopLoss: 60_700.0, target1: 59_000.0, target2: 58_000.0, precision: prec
        )
        let bidCard = try XCTUnwrap(shortWallNarr.wallLevelComparisons.first { $0.side == "Bid Wall" })
        XCTAssertFalse(bidCard.levelRelation.contains("Lower bid liquidity beyond targets"), "Bid wall above Short entry must not claim 'beyond targets'")
        XCTAssertTrue(bidCard.levelRelation.contains("above your Short Entry"))
    }

    // MARK: - 7. SignalNarrativeBuilder (Catalyst Alignment, REST OF & Trap Alert Narrative)

    func testSignalNarrativeBuilderCatalystAlignmentRESTOrderFlowAndTrapNarrative() {
        let bars = [makeBar(index: 0, open: 100, high: 102, low: 99, close: 101)]

        // Opposing bearish catalyst on LONG must NEVER say "backed by recent macro catalyst"
        let opposingSig = makeTradeSignal(
            direction: .long,
            candles: bars,
            postNewsCatalystBadge: "News Bearish (3)",
            behavioralBadges: ["Macro Catalyst Opposes"],
            orderFlowStatus: "aligned",
            orderFlowSummary: ChartOrderFlowSummary(obiWeighted: 0.6, cvdRatio: 0.0, alignment: "aligned", venue: "OKX", isLiveStream: false)
        )
        let oppNarr = SignalNarrativeBuilder.build(for: opposingSig)
        XCTAssertFalse(oppNarr.summary.contains("backed by"), "Opposing bearish catalyst must NEVER say 'backed by': \(oppNarr.summary)")
        XCTAssertTrue(oppNarr.summary.contains("opposing recent macro catalyst"))
        XCTAssertFalse(oppNarr.summary.contains("live exchange order flow"), "REST order flow must NOT say 'live exchange order flow'")

        // Whipsaw catalyst
        let whipsawSig = makeTradeSignal(
            direction: .long,
            candles: bars,
            postNewsCatalystBadge: "Mixed USD Prints -> High Whipsaw Caution",
            behavioralBadges: ["News Whipsaw Risk"]
        )
        let whipNarr = SignalNarrativeBuilder.build(for: whipsawSig)
        XCTAssertTrue(whipNarr.summary.contains("whipsaw caution"))
        XCTAssertFalse(whipNarr.summary.contains("backed by"))

        // Aligned catalyst
        let alignedSig = makeTradeSignal(
            direction: .long,
            candles: bars,
            postNewsCatalystBadge: "Dovish US CPI -> XAU/USD ↑",
            behavioralBadges: ["Macro Catalyst Aligned"]
        )
        let alignedNarr = SignalNarrativeBuilder.build(for: alignedSig)
        XCTAssertTrue(alignedNarr.summary.contains("backed by an aligned recent macro catalyst"))

        // Trap Alert narrative coverage
        let trapSig = makeTradeSignal(
            category: .trapAlert,
            direction: .long,
            trapDirection: .bearTrap,
            candles: bars
        )
        let trapNarr = SignalNarrativeBuilder.build(for: trapSig)
        XCTAssertEqual(trapNarr.title, "Why Consider This Trap Setup")
        XCTAssertTrue(trapNarr.summary.contains("BEAR TRAP"))
        XCTAssertNotNil(trapNarr.actionHint)
    }

    // MARK: - 8. StrategyChartEvidenceBuilder, ChartSignalOverlayModel & NativeChartViewportMath

    func testStrategyChartEvidenceDirectionStrictnessExactOpenTimeTimestampRetestAndGuards() throws {
        let base: TimeInterval = 1_760_000_000
        let bars = (0..<60).map { i in
            makeBar(index: i, open: 100.0, high: 101.0, low: 99.0, close: 100.2, volume: nil, step: 3_600.0, baseEpoch: base)
        }

        // 1. Exact open-time match (no -1 bar off-by-one!) + non-backwards line geometry
        let targetBarIdx = 25
        let targetEvent = StructureOverlayEvent(
            id: "bos-25",
            kind: .bos,
            direction: .long,
            price: 100.8,
            timestampEpochSeconds: bars[targetBarIdx].openTimeEpochSeconds,
            label: "BOS ↑"
        )
        // Also add an opposite-direction SHORT Order Block & SHORT Bull Trap to verify strict direction filtering
        let opposingOB = PriceZoneOverlay(id: "ob-short", label: "Bear OB", kind: .orderBlock, direction: .short, top: 102.0, bottom: 101.0, startBarIndex: 20)
        let opposingTrap = BehavioralTrap(
            id: "bull-trap-short", symbol: "BTC/USDT", direction: .bullTrap, triggerKind: .oslerRoundNumberSweep,
            level: 101.0, extremePrice: 101.5, triggerBarIndex: 30, triggerEpochSeconds: bars[30].closeTimeEpochSeconds,
            state: .active, expiresAtEpochSeconds: bars[30].closeTimeEpochSeconds + 36_000,
            pierceATRMultiple: 0.5, detail: "Opposing bull trap"
        )
        let alignedTrap = BehavioralTrap(
            id: "bear-trap-long", symbol: "BTC/USDT", direction: .bearTrap, triggerKind: .oslerRoundNumberSweep,
            level: 99.0, extremePrice: 98.5, triggerBarIndex: 185, triggerEpochSeconds: bars[40].closeTimeEpochSeconds,
            state: .returned, returnedAtBarIndex: 189, invalidatedAtBarIndex: nil,
            expiresAtEpochSeconds: bars[40].closeTimeEpochSeconds + 36_000,
            pierceATRMultiple: 0.5, detail: "Aligned bear trap",
            returnedAtEpochSeconds: bars[44].closeTimeEpochSeconds
        )

        let sig = makeTradeSignal(
            direction: .long,
            candles: bars,
            strategies: [
                StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.6, detail: "BOS long"),
                StrategyContribution(id: "ict_order_block", name: "Order Block", group: .ictSmc, direction: .long, weight: 1.0, historicalWinRate: 0.6, detail: "Bull OB detail"),
                StrategyContribution(id: "trap_osler_round-number_sweep", name: "Round Trap", group: .behavioralTrap, direction: .long, weight: 1.0, historicalWinRate: 0.6, detail: "Trap detail"),
                StrategyContribution(id: "momentum_rvol", name: "RVOL", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.55, detail: "RVOL detail"),
                StrategyContribution(id: "momentum_rsi_divergence", name: "RSI Div", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.55, detail: "RSI div detail")
            ],
            traps: [opposingTrap, alignedTrap],
            zones: [opposingOB],
            structureEvents: [targetEvent]
        )

        // (a) Persisted BOS open-time match must land on bar 25 (NOT bar 24!) and line start <= end
        let bosChip = StrategyChipItem(id: "ict_bos", strategyID: .ictBos, shortTitle: "BOS", fullTitle: "ICT BOS", direction: .long)
        let bosEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: bosChip, signal: sig, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertEqual(bosEv.causalCandles.first?.barEpochSeconds, bars[targetBarIdx].openTimeEpochSeconds, "barMatchingOpenTime must match bar[k], never bar[k-1]")
        if let line = bosEv.lines.first {
            XCTAssertLessThanOrEqual(line.startEpochSeconds, line.endEpochSeconds, "Structure line must never run backwards in time")
        }

        // (b) LONG Order Block chip must NEVER highlight the opposing SHORT Bear OB
        let obChip = StrategyChipItem(id: "ict_order_block", strategyID: .ictOrderBlock, shortTitle: "Order Block", fullTitle: "Order Block", direction: .long)
        let obEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: obChip, signal: sig, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertTrue(obEv.zones.allSatisfy { $0.direction == .long }, "LONG OB chip must never emit a SHORT zone")

        // (c) Timestamp-anchored trap retest must land on exact bar 44 (even though raw returnedAtBarIndex is 189!)
        let trapChip = StrategyChipItem(id: "trap_osler_round-number_sweep", strategyID: .trapOslerRoundNumber, shortTitle: "Round-Num Trap", fullTitle: "Round-Num Trap", direction: .long)
        let trapEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: trapChip, signal: sig, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertEqual(trapEv.indicatorAnchor.direction, .long, "Trap evidence must match LONG chip direction")
        XCTAssertEqual(trapEv.causalCandles.count, 2)
        XCTAssertEqual(trapEv.causalCandles[1].barEpochSeconds, bars[44].openTimeEpochSeconds, "Timestamp-anchored retest must match bar 44, not raw index 189")

        // (d) RVOL nil grammar must NEVER produce "surged to elevated the 20-bar average"
        let rvolChip = StrategyChipItem(id: "momentum_rvol", strategyID: .momentumRvol, shortTitle: "RVOL", fullTitle: "RVOL", direction: .long)
        let rvolEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: rvolChip, signal: sig, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertFalse(rvolEv.formationExplanation.contains("elevated the 20-bar"), "RVOL nil grammar bug must be fixed: \(rvolEv.formationExplanation)")

        // (e) Non-divergent RSI flat series must NOT fabricate contradictory "lower low" copy
        let rsiChip = StrategyChipItem(id: "momentum_rsi_divergence", strategyID: .momentumRsiDivergence, shortTitle: "RSI Div", fullTitle: "RSI Div", direction: .long)
        let rsiEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: rsiChip, signal: sig, chartCandles: bars, chartTimeframe: .h1))
        XCTAssertFalse(rsiEv.formationExplanation.contains("Price pushed to a lower low"), "Non-divergent series must fall back instead of fabricating RSI divergence")

        // (f) Empty recentCandles + switched timeframe must still enforce barCloseEpochSeconds cutoff
        let sigEmptyRecent = makeTradeSignal(
            direction: .long,
            candles: Array(bars[0..<30]),
            recentCandlesOverride: []
        )
        let futureChip = StrategyChipItem(id: "candle_displacement", strategyID: .candleDisplacement, shortTitle: "Displacement", fullTitle: "Displacement", direction: .long)
        let cutoffEv = try XCTUnwrap(StrategyChartEvidenceBuilder.build(chip: futureChip, signal: sigEmptyRecent, chartCandles: bars, chartTimeframe: .h4))
        XCTAssertLessThanOrEqual(cutoffEv.indicatorAnchor.epochSeconds, bars[29].openTimeEpochSeconds, "Empty recentCandles fallback must still enforce causal cutoff")

        // (g) ChartSignalOverlayModel zone top>=bottom filter & directional R:R validation
        let badZone = PriceZoneOverlay(id: "bad", label: "Inverted", kind: .orderBlock, direction: .long, top: 90.0, bottom: 100.0, startBarIndex: 1)
        let overlayBad = ChartSignalOverlayModel(
            symbol: "BTC/USDT", marketClass: .crypto, timeframe: .h1,
            direction: .long, entryPrice: 100.0, stopLoss: 98.0, takeProfit1: 95.0, // inverted TP1 < entry for LONG!
            zones: [badZone]
        )
        XCTAssertTrue(overlayBad.zones.isEmpty, "Inverted zone (top < bottom) must be filtered out")
        XCTAssertNil(overlayBad.computedLiveRiskReward, "Inverted LONG TP1 < entry must yield nil R:R")
    }

    func testNativeChartViewportLeftPanInertiaFramingWideFormationPrependShiftAndNonFinitePills() {
        let total = 200
        let initial = NativeChartHorizontalViewport.initial(totalBars: total)
        XCTAssertTrue(initial.isAnchoredAtLatest)

        // 1. Small 120Hz left-pan inertia delta (0.25 bars) MUST move left instead of snapping back to maxRight!
        let pannedLeft = initial.panned(byBars: 0.25, totalBars: total)
        XCTAssertFalse(pannedLeft.isAnchoredAtLatest, "Left pan from right edge must unlock isAnchoredAtLatest")
        XCTAssertEqual(pannedLeft.rightEdgeIndex, initial.rightEdgeIndex - 0.25, accuracy: 1e-6)

        // 2. Panning right back toward latest within 0.35 bars snaps cleanly to maxRight
        let pannedBackRight = pannedLeft.panned(byBars: -0.10, totalBars: total)
        XCTAssertTrue(pannedBackRight.isAnchoredAtLatest)
        XCTAssertEqual(pannedBackRight.rightEdgeIndex, initial.rightEdgeIndex, accuracy: 1e-6)

        // 3. Framing a wide historical formation (span = 136 bars, > 110) must NOT clip minIdx off the left edge
        let wideFramed = initial.framing(indices: [20, 155], totalBars: 400)
        XCTAssertLessThanOrEqual(wideFramed.leftEdgeIndex, 20.0, "Wide historical formation must not clip minIdx")
        XCTAssertGreaterThanOrEqual(wideFramed.rightEdgeIndex, 156.0, "Wide historical formation must include maxIdx")

        // 4. Prepending older history preserves exact visible bar identity
        let shifted = pannedLeft.shifted(byPrependedBars: 50, newTotalBars: total + 50)
        XCTAssertEqual(shifted.rightEdgeIndex, pannedLeft.rightEdgeIndex + 50.0, accuracy: 1e-6)
        XCTAssertFalse(shifted.isAnchoredAtLatest)

        // 5. RightAxisPillLayout safely filters NaN targetY & rejects invalid pillHeight/minGap
        let pills = RightAxisPillLayout.resolve(
            items: [
                RightAxisPillInput(id: "nan", targetY: .nan, priority: 100),
                RightAxisPillInput(id: "valid", targetY: 120.0, priority: 90)
            ],
            plotHeight: 300.0
        )
        XCTAssertEqual(pills.map(\.id), ["valid"])
        XCTAssertTrue(RightAxisPillLayout.resolve(items: [RightAxisPillInput(id: "a", targetY: 100, priority: 90)], plotHeight: 300, pillHeight: .nan).isEmpty)
        XCTAssertTrue(RightAxisPillLayout.resolve(items: [RightAxisPillInput(id: "a", targetY: 100, priority: 90)], plotHeight: 300, minGap: -1.0).isEmpty)
    }

    func testStrategyChartEvidenceRSIDivergenceIncludesLastIdxMinus2Pivot() throws {
        // Construct 41 bars (indices 0...40, lastIdx = 40, windowStart = 28, windowEnd = 38 = lastIdx - 2)
        // where the ONLY local swing low pivot inside 28...38 is strictly at i == 38 (lastIdx - 2).
        let base: TimeInterval = 1_760_000_000
        var bars: [Candle] = []
        for i in 0..<38 {
            let p = 130.0 - Double(i) * 1.0
            let o = p + 0.4
            let c = p - 0.5
            bars.append(makeBar(index: i, open: o, high: o + 0.3, low: c - 0.3, close: c, step: 3_600.0, baseEpoch: base))
        }
        // Bar 38 (lastIdx - 2): sharp flush forming the sole local swing low (low = 88.0, oversold RSI < 40)
        bars.append(makeBar(index: 38, open: 92.5, high: 92.8, low: 88.0, close: 88.5, step: 3_600.0, baseEpoch: base))
        // Bar 39 (lastIdx - 1): bounce confirming bar 38 as local low pivot
        bars.append(makeBar(index: 39, open: 88.8, high: 95.5, low: 88.8, close: 95.0, step: 3_600.0, baseEpoch: base))
        // Bar 40 (lastIdx): sweeps lower low (87.5 < 88.0) and closes strongly bullish with higher RSI
        bars.append(makeBar(index: 40, open: 95.0, high: 98.0, low: 87.5, close: 97.5, step: 3_600.0, baseEpoch: base))

        let mom = TrendMomentumDetector.analyze(candles: bars, enabled: [.momentumRsiDivergence])
        let divContrib = try XCTUnwrap(
            mom.contributions.first(where: { $0.id == "momentum_rsi_divergence" && $0.direction == .long }),
            "TrendMomentumDetector must detect bullish RSI divergence anchored to lastIdx - 2 pivot"
        )

        let sig = makeTradeSignal(
            direction: .long,
            candles: bars,
            strategies: [divContrib]
        )
        let rsiChip = StrategyChipItem(
            id: "momentum_rsi_divergence",
            strategyID: .momentumRsiDivergence,
            shortTitle: "RSI Div",
            fullTitle: "Bullish RSI Divergence",
            direction: .long
        )
        let evidence = try XCTUnwrap(
            StrategyChartEvidenceBuilder.build(chip: rsiChip, signal: sig, chartCandles: bars, chartTimeframe: .h1)
        )
        XCTAssertTrue(
            evidence.formationExplanation.contains("Price pushed to a lower low"),
            "buildRSIDivergence must match lastIdx - 2 pivot instead of falling back to generic evidence: \(evidence.formationExplanation)"
        )
        XCTAssertEqual(evidence.causalCandles.count, 2)
        XCTAssertEqual(evidence.causalCandles[0].barEpochSeconds, bars[38].openTimeEpochSeconds, "Badge #1 must highlight bar[lastIdx - 2]")
        XCTAssertEqual(evidence.causalCandles[1].barEpochSeconds, bars[40].openTimeEpochSeconds, "Badge #2 must highlight bar[lastIdx]")
        XCTAssertFalse(evidence.lines.isEmpty, "Divergence evidence must include the connecting swing-low line")
    }
}
