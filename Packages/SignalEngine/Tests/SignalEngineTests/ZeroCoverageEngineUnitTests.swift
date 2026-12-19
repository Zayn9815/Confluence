import Foundation
import XCTest
@testable import SignalEngine

/// Direct unit coverage for zero-/low-coverage SignalEngine units plus canonical JSON Schema fixture emission:
/// 1. `CanonicalSignalKey` (mappings, early-close override, legacy matching guards)
/// 2. `ConfluenceScorer.scoreTrap` (4 trigger weights, returned/RVOL bonuses, disabled macro gating, pillar caps, closed/crisis/OrderFlow)
/// 3. `WinRateBreakdown.byActiveProfile` (overall vs active profile + legacy baseline + Wilson 95% CIs)
/// 4. `SignalNarrativeBuilder.build(for:)` (trap alerts, closed market, rejection cautions, opposing/aligned/whipsaw macro, REST vs Live Order Flow)
/// 5. All 15 previously untested `StrategyChartEvidenceBuilder` strategies (causal geometry, direction, timestamp match, 48-vs-500 bar invariance, finite focus range)
/// 6. Live Swift `JSONEncoder` fixture emitter (`CONFLUENCE_SCHEMA_FIXTURE_DIR`) & lossless round-trip for all 4 cross-platform schemas
final class ZeroCoverageEngineUnitTests: XCTestCase {

    private static let baseEpoch: TimeInterval = 1_783_296_000 // Mon 2026-07-06T00:00:00Z

    // MARK: - Helpers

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
        let safeHigh = max(high, max(open, close))
        let safeLow = min(low, min(open, close))
        return Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: safeHigh,
            low: safeLow,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    private func makePsychology(
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        badges: [String] = ["Liquidity Sweep"],
        evidence: [BehavioralEvidence] = []
    ) -> PsychologyReport {
        PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Structure + OKX Funding/OI",
            whatHappened: "Institutional absorption followed a stop sweep.",
            beginnerPsychology: "Wait for closed-candle confirmation inside the marked zone.",
            proPsychology: "Smart money absorbed opposing stops before displacement.",
            behavioralBadges: badges,
            evidence: evidence,
            macroPositioningDirection: direction,
            macroPositioningLabel: "Weekly COT Aligned",
            macroAlignsWithSetup: true
        )
    }

    private func makeLevels(
        direction: TradeDirection = .long,
        anchor: Double = 100.0,
        netRiskRewardRatio: Double? = nil
    ) -> TradeLevels {
        if direction == .short {
            return TradeLevels(
                entryLow: anchor - 0.10,
                entryHigh: anchor + 0.10,
                entryMid: anchor,
                stopLoss: anchor + 2.0,
                tp1: anchor - 4.0,
                tp2: anchor - 7.0,
                riskPercent: 2.0,
                reward1Percent: 4.0,
                reward2Percent: 7.0,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.5,
                isTP2Enabled: true,
                netRiskRewardRatio: netRiskRewardRatio
            )
        }
        return TradeLevels(
            entryLow: anchor - 0.10,
            entryHigh: anchor + 0.10,
            entryMid: anchor,
            stopLoss: anchor - 2.0,
            tp1: anchor + 4.0,
            tp2: anchor + 7.0,
            riskPercent: 2.0,
            reward1Percent: 4.0,
            reward2Percent: 7.0,
            riskRewardRatio: 2.0,
            tp2RiskRewardRatio: 3.5,
            isTP2Enabled: true,
            netRiskRewardRatio: netRiskRewardRatio
        )
    }

    private func makeSignal(
        id: String = "sig-unit-1",
        symbol: String = "BTC/USDT",
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection = .long,
        trapDirection: TrapDirection? = nil,
        confidence: Double = 81.0,
        barClose: TimeInterval = baseEpoch + 500 * 3_600,
        levels: TradeLevels? = nil,
        alignedStrategies: [StrategyContribution] = [],
        rejectionReasons: [String] = [],
        psychology: PsychologyReport? = nil,
        postNewsCatalystBadge: String? = nil,
        overlays: ChartOverlayData = ChartOverlayData(),
        recentCandles: [Candle] = [],
        isMarketClosed: Bool = false,
        orderFlowStatus: String = "off",
        orderFlowSummary: ChartOrderFlowSummary? = nil
    ) -> TradeSignal {
        TradeSignal(
            id: id,
            fingerprint: ConfluenceScorer.makeFingerprint(
                symbol: symbol,
                timeframe: timeframe,
                category: category,
                direction: direction,
                barCloseEpochSeconds: barClose
            ),
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            trapDirection: trapDirection,
            tier: category == .trapAlert ? .trapWarning : (category == .weakSignal ? .weakFiltered : .aPlusInstitutional),
            confidencePercent: confidence,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: barClose + 15.0,
            barCloseEpochSeconds: barClose,
            levels: levels,
            alignedStrategies: alignedStrategies,
            rejectionReasons: rejectionReasons,
            psychologyReport: psychology ?? makePsychology(category: category, direction: direction),
            preNewsBadge: nil,
            postNewsCatalystBadge: postNewsCatalystBadge,
            overlays: overlays,
            recentCandles: recentCandles,
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: "Fixture",
            isMarketClosedSnapshot: isMarketClosed,
            marketClosedReason: isMarketClosed ? "Weekend" : nil,
            strengthBreakdown: nil,
            origin: .scanner,
            activeStrategyProfileKey: "default_profile",
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary
        )
    }

    /// Builds a 500-bar series where bars `0..<452` are neutral flat context and bars `452..<500`
    /// hold the exact 48-bar test geometry, enabling strict 48-vs-500 frame invariance assertions.
    private func prependContextPrefix(
        for tail48: [Candle],
        prefixPrice: Double,
        step: TimeInterval = 3_600
    ) -> [Candle] {
        precondition(tail48.count == 48)
        let firstOpen = tail48[0].openTimeEpochSeconds
        let padCount = 452
        var out: [Candle] = []
        out.reserveCapacity(500)
        for i in 0..<padCount {
            let openTs = firstOpen - Double(padCount - i) * step
            let jitter = (i % 2 == 0) ? 0.0005 : -0.0005
            let o = prefixPrice * (1.0 + jitter)
            let c = prefixPrice * (1.0 - jitter)
            out.append(makeBar(
                openTime: openTs,
                step: step,
                open: o,
                high: max(o, c) + prefixPrice * 0.001,
                low: min(o, c) - prefixPrice * 0.001,
                close: c,
                volume: 500.0
            ))
        }
        out.append(contentsOf: tail48)
        return out
    }

    // MARK: - 1. CanonicalSignalKey Direct Suite

    func testCanonicalSignalKeyMappingsEarlyCloseAndLegacyMatcher() {
        // Section <-> Category round-trip across all 3 categories
        for category in [SignalCategory.strongSignal, .weakSignal, .trapAlert] {
            let section = CanonicalSignalKey.section(for: category)
            XCTAssertEqual(CanonicalSignalKey.category(for: section), category)
        }

        // Symbol normalization trims whitespace & uppercases
        XCTAssertEqual(CanonicalSignalKey.normalizedSymbol("  btc/usdt \n"), "BTC/USDT")
        XCTAssertEqual(CanonicalSignalKey.normalizedSymbol("\teur/usd "), "EUR/USD")

        // Non-standard early-close bar (e.g., 13:00 ET half-hour/early-close bar: open + 1,800s instead of 3,600s)
        let barOpen: TimeInterval = Self.baseEpoch + 10 * 3_600
        let earlyClose: TimeInterval = barOpen + 1_800 // 30m early-close bar on a 1H signal
        let sig = makeSignal(
            id: "sig-early-1",
            symbol: " aapl ",
            marketClass: .stocks,
            timeframe: .h1,
            category: .strongSignal,
            direction: .long,
            barClose: earlyClose,
            levels: makeLevels(direction: .long, anchor: 210.0)
        )
        let trade = TrackedJournalTrade(
            id: "trade-early-1",
            symbol: "AAPL",
            assetClass: .stocks,
            timeframe: .h1,
            direction: .long,
            section: .strongSignals,
            status: .winTP1,
            score: 81.0,
            signalBarTimestamp: barOpen,
            entryZoneLow: 209.8,
            entryZoneHigh: 210.2,
            entryPrice: 210.0,
            fillPrice: 210.0,
            stopLoss: 208.0,
            target1: 214.0,
            target2: 217.0,
            currentPrice: 214.2,
            realizedR: 1.9,
            isWinLocked: true,
            createdAt: earlyClose,
            filledAt: earlyClose + 300,
            tp1HitAt: earlyClose + 3_600,
            closedAt: earlyClose + 7_200,
            canonicalKey: nil,
            forensics: JournalForensicsPayload(signalBarCloseEpochSeconds: earlyClose)
        )
        let outcome = SignalOutcomeRecord(
            signalId: "outcome-early-1",
            symbol: "aapl",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.81,
            status: .hitTP1,
            netReturnPercent: 3.8,
            rMultiple: 1.9,
            strategyIds: ["ict_bos"],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: earlyClose,
            lifecycleStatus: .resolved,
            isLegacyImmediateFill: false
        )

        let sigKey = CanonicalSignalKey.make(for: sig)
        let tradeKey = CanonicalSignalKey.make(for: trade)
        let outcomeKey = CanonicalSignalKey.make(for: outcome)
        XCTAssertEqual(sigKey, "AAPL|1h|strong_signals|long|\(Int(earlyClose))")
        XCTAssertEqual(tradeKey, sigKey, "forensics.signalBarCloseEpochSeconds must override signalBarTimestamp + timeframe.seconds")
        XCTAssertEqual(outcomeKey, sigKey)

        // legacyMatches:
        // (a) Exact signalId match
        let sameIdOutcome = SignalOutcomeRecord(
            signalId: trade.id,
            symbol: "OTHER",
            marketClass: .crypto,
            category: .weakSignal,
            direction: .short,
            predictedProbability: 0.50,
            status: .hitSL,
            netReturnPercent: -1.0,
            rMultiple: -1.0,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: nil
        )
        XCTAssertTrue(CanonicalSignalKey.legacyMatches(outcome: sameIdOutcome, trade: trade))

        // (b) Canonical key match
        XCTAssertTrue(CanonicalSignalKey.legacyMatches(outcome: outcome, trade: trade))

        // (c) Rejects mismatched timeframe
        let wrongTFOutcome = SignalOutcomeRecord(
            signalId: "out-wrong-tf",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.81,
            status: .hitTP1,
            netReturnPercent: 3.8,
            rMultiple: 1.9,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: .h4,
            entryBarCloseEpochSeconds: earlyClose
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: wrongTFOutcome, trade: trade))

        // (d) Rejects nil timeframe when entryBarCloseEpochSeconds == nil
        let nilTFOutcome = SignalOutcomeRecord(
            signalId: "out-nil-tf",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.81,
            status: .hitTP1,
            netReturnPercent: 3.8,
            rMultiple: 1.9,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: nil,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: nilTFOutcome, trade: trade))

        // (e) Rejects score mismatch > 2.0 when entryBarCloseEpochSeconds == nil
        let badScoreOutcome = SignalOutcomeRecord(
            signalId: "out-bad-score",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.75, // 75 vs 81 -> diff 6.0 > 2.0
            status: .hitTP1,
            netReturnPercent: 3.8,
            rMultiple: 1.9,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_200,
            timeframe: .h1,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertFalse(CanonicalSignalKey.legacyMatches(outcome: badScoreOutcome, trade: trade))

        // (f) Accepts tight <= 60s tolerance on matching timeframe + score + exit timestamp
        let tightLegacyOutcome = SignalOutcomeRecord(
            signalId: "out-tight-legacy",
            symbol: "AAPL",
            marketClass: .stocks,
            category: .strongSignal,
            direction: .long,
            predictedProbability: 0.80, // 80 vs 81 -> diff 1.0 <= 2.0
            status: .hitTP1,
            netReturnPercent: 3.8,
            rMultiple: 1.9,
            strategyIds: [],
            hadMacroCatalyst: false,
            resolvedAtEpochSeconds: earlyClose + 7_245, // +45s <= 60s
            timeframe: .h1,
            entryBarCloseEpochSeconds: nil
        )
        XCTAssertTrue(CanonicalSignalKey.legacyMatches(outcome: tightLegacyOutcome, trade: trade))
    }

    // MARK: - 2. ConfluenceScorer.scoreTrap Direct Suite

    func testConfluenceScorerScoreTrapWeightsCapsGatingAndOrderFlow() {
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .short, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let emptyMom = TrendMomentumSnapshot(
            ema20: 60_000, ema50: 60_500, ema200: 61_000, rsi14: 45, atr14: 250,
            rvol: nil, htfTrendDirection: .short, contributions: []
        )
        let trending = RegimeAssessment(
            regime: .trending, riskState: .safe, atrPercent: 0.5, atrZScore: 0.1,
            efficiencyRatio: 0.65, rollingDrawdownPercent: 0.8, summary: "Trending"
        )
        let crisis = RegimeAssessment(
            regime: .crisis, riskState: .reduce, atrPercent: 3.8, atrZScore: 3.4,
            efficiencyRatio: 0.20, rollingDrawdownPercent: 14.0, summary: "Crisis"
        )

        func makeTrap(
            kind: TrapTriggerKind,
            state: TrapLifecycleState = .active,
            rvol: Double? = nil
        ) -> BehavioralTrap {
            BehavioralTrap(
                id: "t-\(kind.rawValue)",
                symbol: "BTC/USDT",
                direction: .bullTrap, // institutional direction = .short
                triggerKind: kind,
                level: 60_000,
                extremePrice: 60_250,
                triggerBarIndex: 25,
                triggerEpochSeconds: Self.baseEpoch + 25 * 3_600,
                state: state,
                expiresAtEpochSeconds: Self.baseEpoch + 41 * 3_600,
                pierceATRMultiple: 0.6,
                rvolMultiple: rvol,
                detail: "Trap fixture"
            )
        }

        // 1. All 4 TrapTriggerKind intrinsic weight ordering
        let newsScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .postNewsWhipsawTrap), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score
        let swingScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score
        let fomoScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .attentionFOMOSpike), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score
        let oslerScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .oslerRoundNumberSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score

        XCTAssertGreaterThan(newsScore, swingScore)
        XCTAssertGreaterThan(swingScore, fomoScore)
        XCTAssertGreaterThan(fomoScore, oslerScore)

        // 2. .returned (+4.0) bonus & rvolMultiple >= 1.5 bonus
        let returnedScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .oslerRoundNumberSweep, state: .returned), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score
        let highRVOLScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .oslerRoundNumberSweep, state: .active, rvol: 2.8), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        ).score
        XCTAssertGreaterThan(returnedScore, oslerScore)
        XCTAssertGreaterThan(highRVOLScore, oslerScore)

        // 3. Disabled .macroSurpriseCatalyst completely ignores aligned macroImpulse
        let hotCPI = EconomicEvent(
            semanticKey: "US|cpi|trap-macro",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: Self.baseEpoch + 24 * 3_600,
            actual: 3.7,
            forecast: 3.1,
            previous: 3.0
        )
        let alignedMacro = MacroSurpriseEngine.buildClusters(
            events: [hotCPI],
            nowEpochSeconds: Self.baseEpoch + 25 * 3_600,
            whipsawWindowMinutes: 5
        ).first! // Hawkish USD inflation -> bearish (.short) for BTC -> aligns with bullTrap (.short)!

        let withMacroEnabled = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: alignedMacro,
            killzone: .newYork, isMarketClosed: false,
            enabledStrategies: StrategyID.allSet
        )
        let withoutMacro = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false,
            enabledStrategies: StrategyID.allSet
        )
        let disabledMacroSet = StrategyID.allSet.subtracting([.macroSurpriseCatalyst])
        let withMacroDisabled = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: alignedMacro,
            killzone: .newYork, isMarketClosed: false,
            enabledStrategies: disabledMacroSet
        )
        XCTAssertGreaterThan(withMacroEnabled.score, withoutMacro.score)
        XCTAssertEqual(withMacroDisabled.score, withoutMacro.score, accuracy: 1e-9)
        XCTAssertEqual(withMacroDisabled.alignedPillarCount, withoutMacro.alignedPillarCount)

        // 4. Per-pillar correlation cap: 5 ICT contributions cannot exceed single-pillar cap (+7.5) already saturated by 2
        let twoICT = [
            StrategyContribution(id: "ict_bos", name: "BOS", group: .ictSmc, direction: .short, weight: 1.2, historicalWinRate: 0.6, detail: "BOS", strength: 1.0),
            StrategyContribution(id: "ict_fvg", name: "FVG", group: .ictSmc, direction: .short, weight: 1.2, historicalWinRate: 0.6, detail: "FVG", strength: 1.0)
        ]
        let fiveICT = twoICT + [
            StrategyContribution(id: "ict_order_block", name: "OB", group: .ictSmc, direction: .short, weight: 1.2, historicalWinRate: 0.6, detail: "OB", strength: 1.0),
            StrategyContribution(id: "ict_liquidity_sweep", name: "Sweep", group: .ictSmc, direction: .short, weight: 1.2, historicalWinRate: 0.6, detail: "Sweep", strength: 1.0),
            StrategyContribution(id: "ict_premium_eq", name: "Premium", group: .ictSmc, direction: .short, weight: 0.9, historicalWinRate: 0.55, detail: "Premium", strength: 1.0)
        ]
        let ict2 = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .short, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: twoICT
        )
        let ict5 = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .short, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: fiveICT
        )
        let res2 = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: ict2, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        )
        let res5 = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: ict5, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        )
        XCTAssertEqual(res5.score, res2.score, accuracy: 1e-9, "5 correlated ICT contributions must saturate at single-pillar +7.5 cap")
        XCTAssertEqual(res5.alignedPillarCount, res2.alignedPillarCount)

        // 5. Market-closed cap <= 70.0 & .crisis -18.0 penalty
        let closedRes = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .postNewsWhipsawTrap, state: .returned, rvol: 3.5), asset: btc, htfBias: .short,
            ict: ict5,
            candlestickContributions: [StrategyContribution(id: "candle_shooting_star", name: "Star", group: .candlestick, direction: .short, weight: 1.0, historicalWinRate: 0.6, detail: "Star")],
            momentum: TrendMomentumSnapshot(ema20: 60_000, ema50: 60_500, ema200: 61_000, rsi14: 42, atr14: 250, rvol: 3.5, htfTrendDirection: .short, contributions: [
                StrategyContribution(id: "momentum_rvol", name: "RVOL", group: .trendMomentum, direction: .short, weight: 1.0, historicalWinRate: 0.58, detail: "RVOL")
            ]),
            regimeAssessment: trending, positioning: nil, macroImpulse: alignedMacro,
            killzone: .newYork, isMarketClosed: true
        )
        XCTAssertLessThanOrEqual(closedRes.score, 70.0, "Closed market must cap trap score <= 70.0")

        let crisisRes = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .postNewsWhipsawTrap, state: .returned), asset: btc, htfBias: .short,
            ict: ict2, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: crisis, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        )
        let normalRes = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .postNewsWhipsawTrap, state: .returned), asset: btc, htfBias: .short,
            ict: ict2, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false
        )
        XCTAssertLessThan(crisisRes.score, normalRes.score - 8.0, "Crisis regime must heavily penalize trap score")

        // 6. Aligned vs Strong-Conflicting OrderFlowAssessment moves score directionally
        let alignedOF = OrderFlowAssessment(
            timestampEpochSeconds: Self.baseEpoch + 25 * 3_600, venue: "Binance", isLiveWebSocket: true,
            spreadBps: 1.2, isLowLiquidity: false, obiWeighted: -0.55, micropriceBias: -0.40,
            cvdRatio: -0.60, tradeSampleCount: 40, divergence: .bearish, absorptionState: .bearishAbsorption,
            nearestBidWall: nil, nearestAskWall: OrderFlowWallInfo(price: 60_050, distanceBps: 8, sizeMultipleOfMedian: 5.0, isConfirmed: true),
            longLiquidationRatio: 0.2, shortLiquidationRatio: 0.0, liquidationExhaustionDirection: .neutral,
            compositeScore: -0.65, alignment: .aligned, confirmedWallBlocksTP1: false,
            summary: "Aligned bearish flow", warningNote: nil
        )
        let conflictingOF = OrderFlowAssessment(
            timestampEpochSeconds: Self.baseEpoch + 25 * 3_600, venue: "Binance", isLiveWebSocket: true,
            spreadBps: 1.2, isLowLiquidity: false, obiWeighted: 0.72, micropriceBias: 0.65,
            cvdRatio: 0.75, tradeSampleCount: 40, divergence: .bullish, absorptionState: .bullishAbsorption,
            nearestBidWall: OrderFlowWallInfo(price: 59_900, distanceBps: 10, sizeMultipleOfMedian: 6.5, isConfirmed: true),
            nearestAskWall: nil, longLiquidationRatio: 0.0, shortLiquidationRatio: 0.3, liquidationExhaustionDirection: .long,
            compositeScore: 0.78, alignment: .conflicting, confirmedWallBlocksTP1: true,
            summary: "Strong opposing bullish flow", warningNote: "Opposing bid wall",
            opposingDivergence: true, opposingAbsorption: true
        )
        let ofAlignedScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false, orderFlowAssessment: alignedOF, timeframe: .m15
        ).score
        let ofNeutralScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false, orderFlowAssessment: nil, timeframe: .m15
        ).score
        let ofConflictingScore = ConfluenceScorer.scoreTrap(
            trap: makeTrap(kind: .liquiditySwingSweep), asset: btc, htfBias: .short,
            ict: emptyICT, candlestickContributions: [], momentum: emptyMom,
            regimeAssessment: trending, positioning: nil, macroImpulse: nil,
            killzone: .newYork, isMarketClosed: false, orderFlowAssessment: conflictingOF, timeframe: .m15
        ).score
        XCTAssertGreaterThan(ofAlignedScore, ofNeutralScore)
        XCTAssertLessThan(ofConflictingScore, ofNeutralScore)
    }

    // MARK: - 3. WinRateBreakdown.byActiveProfile Direct Suite

    func testWinRateBreakdownByActiveProfileAndLegacyBaseline() throws {
        func makeRec(
            id: String,
            status: SignalOutcomeStatus,
            profileKey: String,
            r: Double
        ) -> SignalOutcomeRecord {
            SignalOutcomeRecord(
                signalId: id,
                symbol: "BTC/USDT",
                marketClass: .crypto,
                category: .strongSignal,
                direction: .long,
                predictedProbability: 0.80,
                status: status,
                netReturnPercent: r * 1.0,
                rMultiple: r,
                strategyIds: ["ict_bos"],
                hadMacroCatalyst: false,
                resolvedAtEpochSeconds: Self.baseEpoch + 7_200,
                timeframe: .h1,
                entryBarCloseEpochSeconds: Self.baseEpoch,
                lifecycleStatus: (status == .hitTP1 || status == .hitTP2 || status == .hitSL) ? .resolved : .pending,
                isLegacyImmediateFill: false,
                activeStrategyProfileKey: profileKey
            )
        }

        let records: [SignalOutcomeRecord] = [
            // Legacy empty profile key -> maps to "legacy_baseline" (1W, 1L)
            makeRec(id: "leg-1", status: .hitTP1, profileKey: "", r: 1.5),
            makeRec(id: "leg-2", status: .hitSL, profileKey: "", r: -1.0),
            // Profile A (3W, 1L)
            makeRec(id: "a-1", status: .hitTP2, profileKey: "profile_a", r: 2.5),
            makeRec(id: "a-2", status: .hitTP1, profileKey: "profile_a", r: 1.4),
            makeRec(id: "a-3", status: .hitTP1, profileKey: "profile_a", r: 1.2),
            makeRec(id: "a-4", status: .hitSL, profileKey: "profile_a", r: -1.0),
            // Profile B (0W, 2L)
            makeRec(id: "b-1", status: .hitSL, profileKey: "profile_b", r: -1.0),
            makeRec(id: "b-2", status: .hitSL, profileKey: "profile_b", r: -1.0),
            // Non-denominator statuses MUST be excluded from both overall and activeProfile
            makeRec(id: "excl-1", status: .notFilled, profileKey: "profile_a", r: 0.0),
            makeRec(id: "excl-2", status: .invalidated, profileKey: "profile_a", r: 0.0),
            makeRec(id: "excl-3", status: .open, profileKey: "profile_a", r: 0.0)
        ]

        let compA = WinRateBreakdown.byActiveProfile(records: records, activeProfileKey: "profile_a", filter: .headlineFixed)
        XCTAssertEqual(compA.activeProfileKey, "profile_a")
        XCTAssertEqual(compA.overall.totalResolved, 8)
        XCTAssertEqual(compA.overall.wins, 4)
        XCTAssertEqual(compA.overall.losses, 4)
        XCTAssertEqual(compA.overall.winRate, 0.50, accuracy: 1e-9)
        let overallCI = try XCTUnwrap(compA.overall.winRateCI)
        XCTAssertEqual(overallCI, WilsonInterval.compute(wins: 4, total: 8))

        XCTAssertEqual(compA.activeProfile.totalResolved, 4)
        XCTAssertEqual(compA.activeProfile.wins, 3)
        XCTAssertEqual(compA.activeProfile.losses, 1)
        XCTAssertEqual(compA.activeProfile.winRate, 0.75, accuracy: 1e-9)
        let activeCI = try XCTUnwrap(compA.activeProfile.winRateCI)
        XCTAssertEqual(activeCI, WilsonInterval.compute(wins: 3, total: 4))

        // Empty activeProfileKey queries normalized "legacy_baseline"
        let compLegacy = WinRateBreakdown.byActiveProfile(records: records, activeProfileKey: "", filter: .headlineFixed)
        XCTAssertEqual(compLegacy.activeProfileKey, "legacy_baseline")
        XCTAssertEqual(compLegacy.activeProfile.totalResolved, 2)
        XCTAssertEqual(compLegacy.activeProfile.wins, 1)
        XCTAssertEqual(compLegacy.activeProfile.losses, 1)
        XCTAssertEqual(compLegacy.activeProfile.winRateCI, WilsonInterval.compute(wins: 1, total: 2))
    }

    // MARK: - 4. SignalNarrativeBuilder Trap, Closed, Rejection & Backdrop Narratives

    func testSignalNarrativeBuilderTrapClosedRejectionAndBackdropVariants() throws {
        let aligned = [
            StrategyContribution(id: "ict_liquidity_sweep", name: "Liquidity Sweep", group: .ictSmc, direction: .short, weight: 1.2, historicalWinRate: 0.60, detail: "Swept high"),
            StrategyContribution(id: "candle_shooting_star", name: "Shooting Star", group: .candlestick, direction: .short, weight: 1.0, historicalWinRate: 0.58, detail: "Upper wick")
        ]

        // 4a. Trap Alert with aligned concepts + Live Order Flow + Aligned Macro Catalyst
        let liveOF = ChartOrderFlowSummary(
            obiWeighted: -0.45, cvdRatio: -0.52, absorptionTag: "ABSORB-", alignment: "aligned",
            venue: "Binance", isLiveStream: true
        )
        let trapOpen = makeSignal(
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            confidence: 78.0,
            levels: makeLevels(direction: .short, anchor: 60_000),
            alignedStrategies: aligned,
            psychology: makePsychology(category: .trapAlert, direction: .short, badges: ["Macro Catalyst Aligned"]),
            postNewsCatalystBadge: "US CPI Hawkish",
            isMarketClosed: false,
            orderFlowStatus: "aligned",
            orderFlowSummary: liveOF
        )
        let trapNarr = SignalNarrativeBuilder.build(for: trapOpen)
        XCTAssertEqual(trapNarr.title, "Why Consider This Trap Setup")
        XCTAssertTrue(trapNarr.summary.contains("BULL TRAP"))
        XCTAssertTrue(trapNarr.summary.contains("bearish (Short)"))
        XCTAssertTrue(trapNarr.summary.contains("score 78/100"))
        XCTAssertFalse(trapNarr.summary.contains("78%"), "Score honesty: raw confluence score must use /100, not %")
        XCTAssertTrue(trapNarr.summary.contains("stop-run liquidity sweep"))
        XCTAssertTrue(trapNarr.summary.contains("Target 1"))
        XCTAssertTrue(trapNarr.summary.contains("Target 2"))
        XCTAssertTrue(trapNarr.summary.contains("live exchange order flow shows passive absorption"))
        XCTAssertTrue(trapNarr.summary.contains("backed by an aligned recent macro catalyst"))

        // 4b. Closed market snapshot -> actionHint mentions "Market is closed"
        let trapClosed = makeSignal(
            category: .trapAlert,
            direction: .long,
            trapDirection: .bearTrap,
            confidence: 68.0,
            levels: makeLevels(direction: .long, anchor: 210),
            alignedStrategies: [],
            isMarketClosed: true
        )
        let closedNarr = SignalNarrativeBuilder.build(for: trapClosed)
        XCTAssertTrue(closedNarr.summary.contains("BEAR TRAP"))
        XCTAssertTrue(try XCTUnwrap(closedNarr.actionHint).contains("Market is closed"))

        // 4c. Non-empty rejectionReasons -> actionHint starts with "Caution:" & humanizes reasons
        let trapWithCaution = makeSignal(
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            confidence: 71.0,
            levels: makeLevels(direction: .short, anchor: 60_000),
            rejectionReasons: ["R:R 1:1.40 below 1:2.0 floor"]
        )
        let cautionHint = try XCTUnwrap(SignalNarrativeBuilder.build(for: trapWithCaution).actionHint)
        XCTAssertTrue(cautionHint.hasPrefix("Caution:"))
        XCTAssertTrue(cautionHint.contains("reward-to-risk ratio"))

        // 4d. Opposing vs Whipsaw macro + REST Order Flow honesty
        let restOF = ChartOrderFlowSummary(
            obiWeighted: 0.42, cvdRatio: 0.0, alignment: "aligned",
            venue: "OKX", isLiveStream: false
        )
        let opposingMacroSig = makeSignal(
            category: .strongSignal,
            direction: .long,
            confidence: 82.0,
            levels: makeLevels(direction: .long, anchor: 60_000),
            psychology: makePsychology(category: .strongSignal, direction: .long, badges: ["Macro Catalyst Opposes"]),
            postNewsCatalystBadge: "US CPI Hot",
            orderFlowStatus: "aligned",
            orderFlowSummary: restOF
        )
        let opposingNarr = SignalNarrativeBuilder.build(for: opposingMacroSig)
        XCTAssertTrue(opposingNarr.summary.contains("resting order book snapshot (REST) leans in the setup direction"))
        XCTAssertTrue(opposingNarr.summary.contains("forming against an opposing recent macro catalyst"))

        let whipsawSig = makeSignal(
            category: .strongSignal,
            direction: .long,
            confidence: 76.0,
            levels: makeLevels(direction: .long, anchor: 60_000),
            psychology: makePsychology(category: .strongSignal, direction: .long, badges: ["News Whipsaw Risk"]),
            postNewsCatalystBadge: "Mixed NFP / Unemployment"
        )
        let whipsawNarr = SignalNarrativeBuilder.build(for: whipsawSig)
        XCTAssertTrue(whipsawNarr.summary.contains("forming amid post-news whipsaw caution"))
    }

    // MARK: - 5. All 15 Previously Untested StrategyChartEvidenceBuilder Strategies

    private func assertValidEvidenceAndFrameInvariance(
        sid: StrategyID,
        direction: TradeDirection,
        signal: TradeSignal,
        bars48: [Candle],
        bars500: [Candle],
        expectZones: Bool = false,
        expectLines: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line
    ) throws -> StrategyChartEvidence {
        let chip = StrategyChipItem(
            id: sid.rawValue,
            strategyID: sid,
            shortTitle: StrategyChartEvidenceBuilder.shortChipTitle(for: sid),
            fullTitle: sid.displayName,
            direction: direction
        )

        let ev48 = try XCTUnwrap(
            StrategyChartEvidenceBuilder.build(chip: chip, signal: signal, chartCandles: bars48, chartTimeframe: signal.timeframe),
            "Expected non-nil evidence for \(sid.rawValue) on 48 bars",
            file: file,
            line: line
        )
        let ev500 = try XCTUnwrap(
            StrategyChartEvidenceBuilder.build(chip: chip, signal: signal, chartCandles: bars500, chartTimeframe: signal.timeframe),
            "Expected non-nil evidence for \(sid.rawValue) on 500 bars",
            file: file,
            line: line
        )

        XCTAssertFalse(ev48.formationExplanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file: file, line: line)
        XCTAssertFalse(ev48.causalCandles.isEmpty, "Expected causalCandles for \(sid.rawValue)", file: file, line: line)
        for c in ev48.causalCandles {
            XCTAssertLessThanOrEqual(c.barEpochSeconds, signal.barCloseEpochSeconds, "Causal candle leaked past signal barClose", file: file, line: line)
        }
        let invalidation = try XCTUnwrap(ev48.invalidationPrice, "Expected valid invalidationPrice for \(sid.rawValue)", file: file, line: line)
        XCTAssertTrue(invalidation.isFinite && invalidation > 0, file: file, line: line)

        let focus = try XCTUnwrap(ev48.focusPriceRange, "Expected finite focusPriceRange for \(sid.rawValue)", file: file, line: line)
        XCTAssertTrue(focus.low.isFinite && focus.high.isFinite && focus.low > 0 && focus.low <= focus.high && focus.high < 1e12, file: file, line: line)

        XCTAssertEqual(ev48.indicatorAnchor.direction, direction, "Direction mismatch on \(sid.rawValue)", file: file, line: line)
        if expectZones {
            XCTAssertFalse(ev48.zones.isEmpty, "Expected zone geometry for \(sid.rawValue)", file: file, line: line)
        }
        if expectLines {
            XCTAssertFalse(ev48.lines.isEmpty, "Expected line geometry for \(sid.rawValue)", file: file, line: line)
        }

        // Strict 48-bar vs 500-bar frame invariance on timestamp anchors
        XCTAssertEqual(
            ev48.indicatorAnchor.epochSeconds,
            ev500.indicatorAnchor.epochSeconds,
            accuracy: 1.0,
            "48-bar vs 500-bar indicatorAnchor timestamp drift on \(sid.rawValue)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            ev48.zones.map(\.startEpochSeconds),
            ev500.zones.map(\.startEpochSeconds),
            "48-bar vs 500-bar zone timestamp drift on \(sid.rawValue)",
            file: file,
            line: line
        )
        XCTAssertEqual(
            ev48.lines.map(\.endEpochSeconds),
            ev500.lines.map(\.endEpochSeconds),
            "48-bar vs 500-bar line end timestamp drift on \(sid.rawValue)",
            file: file,
            line: line
        )
        return ev48
    }

    func testStrategyChartEvidence15UntestedICTAndCandlestickStrategies() throws {
        let tailStart = Self.baseEpoch + 452 * 3_600

        // 1. .ictMss + 2. .ictPremiumEq (uptrend BOS -> bearish MSS breakdown -> close in premium half of bearish dealing leg)
        var mssBars48: [Candle] = []
        for i in 0..<48 {
            let openTs = tailStart + Double(i) * 3_600
            switch i {
            case 0..<8:
                let p = 100.0 + Double(i) * 0.4
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.5, low: p - 0.5, close: p + 0.3))
            case 8:
                // Initial swing high at 105.0 (confirmed at 11)
                mssBars48.append(makeBar(openTime: openTs, open: 103.5, high: 105.0, low: 103.0, close: 104.2))
            case 9..<16:
                let p = 103.8 - Double(i - 9) * 0.35
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.4, low: p - 0.4, close: p - 0.2))
            case 16:
                // Bullish BOS breaking above 105.0 -> establishes bullish bias
                mssBars48.append(makeBar(openTime: openTs, open: 102.0, high: 106.5, low: 101.8, close: 106.0))
            case 17..<22:
                let p = 106.0 - Double(i - 17) * 0.4
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.4, low: p - 0.4, close: p - 0.3))
            case 22:
                // Higher swing low at 103.0 (confirmed at 25)
                mssBars48.append(makeBar(openTime: openTs, open: 104.0, high: 104.5, low: 103.0, close: 103.8))
            case 23..<30:
                let p = 104.2 + Double(i - 23) * 0.65
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.5, low: p - 0.4, close: p + 0.5))
            case 30:
                // Major swing high at 112.0 (confirmed at 33)
                mssBars48.append(makeBar(openTime: openTs, open: 109.5, high: 112.0, low: 109.0, close: 110.2))
            case 31..<38:
                let p = 109.5 - Double(i - 31) * 0.75
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.5, low: p - 0.5, close: p - 0.5))
            case 38:
                // Bearish MSS breaking strictly below confirmed higher low 103.0 (range high=112, low=100 -> EQ=106)
                mssBars48.append(makeBar(openTime: openTs, open: 104.5, high: 105.0, low: 100.0, close: 101.2))
            default:
                // Retrace upward into premium half (> 106.0, below 112.0) for .ictPremiumEq + keep MSS fresh
                let p = 102.0 + Double(i - 39) * 0.80
                mssBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.4, low: p - 0.4, close: p + 0.6))
            }
        }
        let mssBars500 = prependContextPrefix(for: mssBars48, prefixPrice: 101.0)
        let mssSig = makeSignal(
            id: "sig-mss-prem",
            direction: .short,
            barClose: mssBars48.last!.closeTimeEpochSeconds,
            levels: makeLevels(direction: .short, anchor: mssBars48.last!.close),
            overlays: ChartOverlayData(equilibriumPrice: 106.0),
            recentCandles: mssBars48
        )
        let evMSS = try assertValidEvidenceAndFrameInvariance(
            sid: .ictMss, direction: .short, signal: mssSig, bars48: mssBars48, bars500: mssBars500, expectLines: true
        )
        XCTAssertTrue(evMSS.formationExplanation.contains("MSS"))
        let evPrem = try assertValidEvidenceAndFrameInvariance(
            sid: .ictPremiumEq, direction: .short, signal: mssSig, bars48: mssBars48, bars500: mssBars500, expectZones: true, expectLines: true
        )
        XCTAssertTrue(evPrem.formationExplanation.contains("premium"))

        // 3. .ictLiquiditySweep (confirmed swing high at bar 34 swept on bar 46 and closed back inside)
        var sweepBars48: [Candle] = []
        for i in 0..<48 {
            let openTs = tailStart + Double(i) * 3_600
            if i == 34 {
                sweepBars48.append(makeBar(openTime: openTs, open: 101.5, high: 104.0, low: 101.0, close: 102.0))
            } else if i == 46 {
                sweepBars48.append(makeBar(openTime: openTs, open: 102.2, high: 105.2, low: 101.8, close: 102.0))
            } else {
                let p = 100.5 + Double(i % 4) * 0.3
                sweepBars48.append(makeBar(openTime: openTs, open: p, high: p + 0.7, low: p - 0.7, close: p + 0.1))
            }
        }
        let sweepBars500 = prependContextPrefix(for: sweepBars48, prefixPrice: 100.5)
        let sweepSig = makeSignal(
            id: "sig-sweep",
            direction: .short,
            barClose: sweepBars48.last!.closeTimeEpochSeconds,
            levels: makeLevels(direction: .short, anchor: sweepBars48.last!.close),
            recentCandles: sweepBars48
        )
        let evSweep = try assertValidEvidenceAndFrameInvariance(
            sid: .ictLiquiditySweep, direction: .short, signal: sweepSig, bars48: sweepBars48, bars500: sweepBars500, expectLines: true
        )
        XCTAssertEqual(evSweep.indicatorAnchor.epochSeconds, sweepBars48[46].openTimeEpochSeconds, accuracy: 1.0)

        // 4-8. All 5 untested Candlestick strategies:
        // .candleBearishEngulfing, .candleHammerPinbar, .candleShootingStar, .candleDisplacement, .candleInsideBreakout
        func makeTailWithLastBars(_ tailOverrides: [Int: (o: Double, h: Double, l: Double, c: Double)]) -> [Candle] {
            (0..<48).map { i in
                let openTs = tailStart + Double(i) * 3_600
                if let ov = tailOverrides[i] {
                    return makeBar(openTime: openTs, open: ov.o, high: ov.h, low: ov.l, close: ov.c, volume: 900)
                }
                let p = 100.0 + sin(Double(i) * 0.3) * 0.6
                return makeBar(openTime: openTs, open: p, high: p + 0.7, low: p - 0.7, close: p + 0.1, volume: 500)
            }
        }

        // 4. .candleBearishEngulfing
        let bearEng48 = makeTailWithLastBars([
            46: (o: 100.0, h: 101.2, l: 99.8, c: 101.0),
            47: (o: 101.1, h: 101.3, l: 98.7, c: 99.0)
        ])
        let bearEng500 = prependContextPrefix(for: bearEng48, prefixPrice: 100.0)
        let bearEngSig = makeSignal(id: "sig-beareng", direction: .short, barClose: bearEng48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .short, anchor: 99.0), recentCandles: bearEng48)
        let evBearEng = try assertValidEvidenceAndFrameInvariance(sid: .candleBearishEngulfing, direction: .short, signal: bearEngSig, bars48: bearEng48, bars500: bearEng500)
        XCTAssertEqual(evBearEng.causalCandles.count, 2)
        XCTAssertEqual(evBearEng.indicatorAnchor.epochSeconds, bearEng48[47].openTimeEpochSeconds, accuracy: 1.0)

        // 5. .candleHammerPinbar
        let hammer48 = makeTailWithLastBars([
            47: (o: 99.6, h: 99.9, l: 96.4, c: 99.8)
        ])
        let hammer500 = prependContextPrefix(for: hammer48, prefixPrice: 100.0)
        let hammerSig = makeSignal(id: "sig-hammer", direction: .long, barClose: hammer48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .long, anchor: 99.8), recentCandles: hammer48)
        let evHammer = try assertValidEvidenceAndFrameInvariance(sid: .candleHammerPinbar, direction: .long, signal: hammerSig, bars48: hammer48, bars500: hammer500)
        XCTAssertEqual(evHammer.invalidationPrice ?? 0, 96.4, accuracy: 1e-6)

        // 6. .candleShootingStar
        let star48 = makeTailWithLastBars([
            47: (o: 100.6, h: 104.2, l: 100.2, c: 100.4)
        ])
        let star500 = prependContextPrefix(for: star48, prefixPrice: 100.0)
        let starSig = makeSignal(id: "sig-star", direction: .short, barClose: star48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .short, anchor: 100.4), recentCandles: star48)
        let evStar = try assertValidEvidenceAndFrameInvariance(sid: .candleShootingStar, direction: .short, signal: starSig, bars48: star48, bars500: star500)
        XCTAssertEqual(evStar.invalidationPrice ?? 0, 104.2, accuracy: 1e-6)

        // 7. .candleDisplacement
        let disp48 = makeTailWithLastBars([
            47: (o: 100.0, h: 103.9, l: 99.8, c: 103.7)
        ])
        let disp500 = prependContextPrefix(for: disp48, prefixPrice: 100.0)
        let dispSig = makeSignal(id: "sig-disp", direction: .long, barClose: disp48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .long, anchor: 103.7), recentCandles: disp48)
        let evDisp = try assertValidEvidenceAndFrameInvariance(sid: .candleDisplacement, direction: .long, signal: dispSig, bars48: disp48, bars500: disp500)
        XCTAssertTrue(evDisp.formationExplanation.contains("solid body"))

        // 8. .candleInsideBreakout
        let inside48 = makeTailWithLastBars([
            45: (o: 99.5, h: 102.0, l: 99.0, c: 101.2), // Mother bar
            46: (o: 100.8, h: 101.5, l: 99.8, c: 100.4), // Inside bar
            47: (o: 100.5, h: 103.4, l: 100.3, c: 103.1) // Breakout close > mother.high (102.0)
        ])
        let inside500 = prependContextPrefix(for: inside48, prefixPrice: 100.0)
        let insideSig = makeSignal(id: "sig-inside", direction: .long, barClose: inside48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .long, anchor: 103.1), recentCandles: inside48)
        let evInside = try assertValidEvidenceAndFrameInvariance(sid: .candleInsideBreakout, direction: .long, signal: insideSig, bars48: inside48, bars500: inside500, expectZones: true)
        XCTAssertEqual(evInside.causalCandles.count, 3)
        XCTAssertEqual(evInside.invalidationPrice ?? 0, 99.0, accuracy: 1e-6)
    }

    func testStrategyChartEvidence15UntestedMomentumTrapPositioningAndMacroStrategies() throws {
        let tailStart = Self.baseEpoch + 452 * 3_600

        // 9. .momentumRsiDivergence (bullish: sharp selloff to local low at bar 41, bounce, then lower wick low at bar 47 with higher close/RSI!)
        var rsi48: [Candle] = []
        for i in 0..<48 {
            let openTs = tailStart + Double(i) * 3_600
            if i < 34 {
                let p = 110.0 - Double(i) * 0.05
                rsi48.append(makeBar(openTime: openTs, open: p, high: p + 0.5, low: p - 0.5, close: p - 0.05))
            } else if i <= 41 {
                // Sharp drop driving RSI deep oversold (< 25) by bar 41 (local low = 94.0)
                let stepIdx = Double(i - 33)
                let p = 108.0 - stepIdx * 1.7
                rsi48.append(makeBar(openTime: openTs, open: p + 1.2, high: p + 1.4, low: i == 41 ? 94.0 : p - 0.3, close: p))
            } else if i < 47 {
                // Relief bounce lifting RSI back toward ~48
                let stepIdx = Double(i - 41)
                let p = 94.8 + stepIdx * 1.15
                rsi48.append(makeBar(openTime: openTs, open: p - 0.8, high: p + 0.5, low: p - 0.9, close: p))
            } else {
                // Bar 47: lower wick low (93.2 < 94.0) while closing higher (~101.2) -> clear bullish RSI divergence!
                rsi48.append(makeBar(openTime: openTs, open: 100.2, high: 101.6, low: 93.2, close: 101.4))
            }
        }
        let rsi500 = prependContextPrefix(for: rsi48, prefixPrice: 110.0)
        let rsiSig = makeSignal(id: "sig-rsidiv", direction: .long, barClose: rsi48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .long, anchor: 101.4), recentCandles: rsi48)
        let evRSI = try assertValidEvidenceAndFrameInvariance(sid: .momentumRsiDivergence, direction: .long, signal: rsiSig, bars48: rsi48, bars500: rsi500, expectLines: true)
        XCTAssertEqual(evRSI.causalCandles.count, 2)
        XCTAssertTrue(evRSI.formationExplanation.contains("RSI(14)"))

        // 10. .momentumAtrSqueeze (bars 0..<39 normal range 2.0, bars 39..<47 tight 0.35 squeeze box, bar 47 expansion breakout)
        var sq48: [Candle] = []
        for i in 0..<48 {
            let openTs = tailStart + Double(i) * 3_600
            if i < 39 {
                let p = 100.0 + sin(Double(i) * 0.4) * 1.2
                sq48.append(makeBar(openTime: openTs, open: p, high: p + 1.2, low: p - 1.2, close: p + 0.2))
            } else if i < 47 {
                let p = 100.0 + (i % 2 == 0 ? 0.08 : -0.08)
                sq48.append(makeBar(openTime: openTs, open: p, high: p + 0.18, low: p - 0.18, close: p))
            } else {
                sq48.append(makeBar(openTime: openTs, open: 100.1, high: 103.6, low: 99.9, close: 103.4))
            }
        }
        let sq500 = prependContextPrefix(for: sq48, prefixPrice: 100.0)
        let sqSig = makeSignal(id: "sig-squeeze", direction: .long, barClose: sq48.last!.closeTimeEpochSeconds, levels: makeLevels(direction: .long, anchor: 103.4), recentCandles: sq48)
        let evSq = try assertValidEvidenceAndFrameInvariance(sid: .momentumAtrSqueeze, direction: .long, signal: sqSig, bars48: sq48, bars500: sq500, expectZones: true)
        XCTAssertEqual(evSq.zones.first?.label, "Squeeze Box")

        // 11-13. All 3 untested Behavioral Trap strategies (.trapNewsWhipsaw, .trapLiquiditySwingSweep, .trapAttentionFomo)
        // Includes explicit returnedAtEpochSeconds verifying timestamp-anchored retest bar invariance across 48 vs 500 bars!
        let trapBars48: [Candle] = (0..<48).map { i in
            let openTs = tailStart + Double(i) * 3_600
            let p = 100.0 + Double(i % 5) * 0.2
            return makeBar(openTime: openTs, open: p, high: p + 0.8, low: p - 0.6, close: p + 0.1)
        }
        let trapBars500 = prependContextPrefix(for: trapBars48, prefixPrice: 100.0)
        let triggerClose = trapBars48[40].closeTimeEpochSeconds
        let retestClose = trapBars48[44].closeTimeEpochSeconds

        let trapCases: [(StrategyID, TrapTriggerKind, String)] = [
            (.trapNewsWhipsaw, .postNewsWhipsawTrap, "post-news whipsaw"),
            (.trapLiquiditySwingSweep, .liquiditySwingSweep, "prior swing liquidity"),
            (.trapAttentionFomo, .attentionFOMOSpike, "crowd FOMO")
        ]
        for (sid, kind, expectedPhrase) in trapCases {
            let trap = BehavioralTrap(
                id: "trap-\(sid.rawValue)",
                symbol: "BTC/USDT",
                direction: .bullTrap, // institutional direction = .short
                triggerKind: kind,
                level: 101.2,
                extremePrice: 102.4,
                triggerBarIndex: 40,
                triggerEpochSeconds: triggerClose,
                state: .returned,
                returnedAtBarIndex: 44,
                invalidatedAtBarIndex: nil,
                expiresAtEpochSeconds: triggerClose + 16 * 3_600,
                pierceATRMultiple: 0.9,
                rvolMultiple: 3.2,
                detail: "Trap \(kind.rawValue)",
                computedScore: 79.0,
                alignedPillarCount: 3,
                returnedAtEpochSeconds: retestClose
            )
            let sig = makeSignal(
                id: "sig-\(sid.rawValue)",
                category: .trapAlert,
                direction: .short,
                trapDirection: .bullTrap,
                barClose: trapBars48.last!.closeTimeEpochSeconds,
                levels: makeLevels(direction: .short, anchor: 100.5),
                overlays: ChartOverlayData(traps: [trap]),
                recentCandles: trapBars48
            )
            let ev = try assertValidEvidenceAndFrameInvariance(
                sid: sid, direction: .short, signal: sig, bars48: trapBars48, bars500: trapBars500, expectZones: true, expectLines: true
            )
            XCTAssertTrue(ev.formationExplanation.contains(expectedPhrase), "Expected '\(expectedPhrase)' in \(sid.rawValue) explanation")
            XCTAssertEqual(ev.causalCandles.count, 2, "Expected trigger + retest candle for .returned \(sid.rawValue)")
            XCTAssertEqual(ev.causalCandles[0].barEpochSeconds, trapBars48[40].openTimeEpochSeconds, accuracy: 1.0)
            XCTAssertEqual(ev.causalCandles[1].barEpochSeconds, trapBars48[44].openTimeEpochSeconds, accuracy: 1.0)
        }

        // 14. .positioningCot & 15. .macroSurpriseCatalyst
        let contextSig = makeSignal(
            id: "sig-cot-macro",
            symbol: "XAU/USD",
            marketClass: .metals,
            direction: .long,
            barClose: trapBars48.last!.closeTimeEpochSeconds,
            levels: makeLevels(direction: .long, anchor: 2_350.0),
            alignedStrategies: [
                StrategyContribution(id: "positioning_cot", name: "COT Positioning", group: .behavioralTrap, direction: .long, weight: 0.9, historicalWinRate: 0.59, detail: "Managed money net long at P84."),
                StrategyContribution(id: "macro_surprise_catalyst", name: "Macro Surprise Catalyst", group: .macroCatalyst, direction: .long, weight: 1.2, historicalWinRate: 0.61, detail: "Dovish US CPI boosted Gold.")
            ],
            postNewsCatalystBadge: "US CPI Dovish",
            recentCandles: trapBars48
        )
        let evCOT = try assertValidEvidenceAndFrameInvariance(
            sid: .positioningCot, direction: .long, signal: contextSig, bars48: trapBars48, bars500: trapBars500
        )
        XCTAssertTrue(evCOT.formationExplanation.contains("COT"))

        let evMacro = try assertValidEvidenceAndFrameInvariance(
            sid: .macroSurpriseCatalyst, direction: .long, signal: contextSig, bars48: trapBars48, bars500: trapBars500
        )
        XCTAssertTrue(evMacro.formationExplanation.contains("US CPI Dovish"))
    }

    // MARK: - 6. Live Canonical JSON Schema Fixture Emitter & Lossless Round-Trip

    func testEmitAndRoundTripCanonicalSchemaFixtures() throws {
        let base = Self.baseEpoch
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let decoder = JSONDecoder()

        // 1. Candle (standard with volume) & OTC Candle (volume: nil)
        let candle = Candle(
            openTimeEpochSeconds: base,
            closeTimeEpochSeconds: base + 3_600,
            open: 61_200.0,
            high: 61_580.0,
            low: 61_050.0,
            close: 61_490.0,
            volume: 1_482.5,
            isClosed: true
        )
        let candleOTC = Candle(
            openTimeEpochSeconds: base,
            closeTimeEpochSeconds: base + 3_600,
            open: 1.0842,
            high: 1.0865,
            low: 1.0831,
            close: 1.0858,
            volume: nil,
            isClosed: true
        )

        // 2. EconomicEvent (full canonical indicator + revision)
        let economicEvent = EconomicEvent(
            semanticKey: "US|cpi|2026-07-06",
            source: .biquote,
            upstreamEventId: "bq-cpi-202607",
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: base + 45_000,
            unit: "%",
            multiplier: nil,
            actual: 2.8,
            forecast: 3.1,
            previous: 3.2,
            revisedPrevious: 3.1,
            supportsActualRelease: true
        )

        // 3. ReflexJudgment (valid schema)
        let reflexJudgment = ReflexJudgment(
            regime: "trending",
            direction: .long,
            setupQuality: 3,
            confidence: 0.86,
            riskState: .safe,
            agree: true,
            catalystBias: "bullish",
            invalidationCheck: "Invalidated on 1H close below 60,400 swing low."
        )
        XCTAssertTrue(reflexJudgment.isSchemaValid())

        // 4. TradeSignal (Strong — every nested struct & Sprint 1/2/3/4 field populated!)
        let trap = BehavioralTrap(
            id: "btc-osler-beartrap-48",
            symbol: "BTC/USDT",
            direction: .bearTrap,
            triggerKind: .oslerRoundNumberSweep,
            level: 61_000.0,
            extremePrice: 60_810.0,
            triggerBarIndex: 44,
            triggerEpochSeconds: base + 45 * 3_600,
            state: .returned,
            returnedAtBarIndex: 46,
            invalidatedAtBarIndex: nil,
            expiresAtEpochSeconds: base + 61 * 3_600,
            pierceATRMultiple: 0.65,
            rvolMultiple: 2.4,
            detail: "Swept 61,000 round stop cluster and reclaimed above.",
            computedScore: 81.5,
            alignedPillarCount: 3,
            returnedAtEpochSeconds: base + 47 * 3_600
        )
        let overlays = ChartOverlayData(
            zones: [
                PriceZoneOverlay(id: "fvg-46-0", label: "Bull FVG", kind: .fvg, direction: .long, top: 61_350.0, bottom: 61_150.0, startBarIndex: 46, startEpochSeconds: base + 44 * 3_600),
                PriceZoneOverlay(id: "ob-45-0", label: "Bull OB", kind: .orderBlock, direction: .long, top: 61_180.0, bottom: 60_920.0, startBarIndex: 45, startEpochSeconds: base + 45 * 3_600),
                PriceZoneOverlay(id: "liq-pdh-20260706", label: "PDH", kind: .liquidityLevel, direction: .short, top: 62_120.0, bottom: 62_080.0, startBarIndex: 20, startEpochSeconds: base + 20 * 3_600)
            ],
            traps: [trap],
            structureEvents: [
                StructureOverlayEvent(id: "struct-BOS-47-0", kind: .bos, direction: .long, price: 61_380.0, timestampEpochSeconds: base + 47 * 3_600, label: "Bull BOS")
            ],
            equilibriumPrice: 61_100.0,
            ema20: 61_220.0,
            ema50: 60_880.0,
            ema200: 59_950.0
        )
        let breakdown = SignalStrengthBreakdown(
            technicalScore: 34.5,
            psychologyScore: 22.0,
            newsMacroScore: 12.5,
            regimeRiskAdjustment: 4.0,
            finalConfidencePercent: 84.0,
            strengthLabel: "Institutional A+",
            notes: ["HTF 4H structure aligned", "Live Order Flow aligned"],
            moduleContributions: [
                StrategyModuleWeightEntry(id: "ict_bos", displayName: "ICT BOS", baseWeight: 1.2, effectiveWeight: 0.5, rawScore: 0.92, isActive: true, skippedReason: nil),
                StrategyModuleWeightEntry(id: "candle_bullish_engulfing", displayName: "Bullish Engulfing", baseWeight: 1.05, effectiveWeight: 0.5, rawScore: 0.85, isActive: true, skippedReason: nil)
            ],
            activeModuleCount: 2,
            totalApplicableModuleCount: 2,
            orderFlowScore: 0.62,
            orderFlowStatus: "aligned",
            gateMargins: [
                GateMarginItem(id: "strategies", label: "Strategies", actualDisplay: "3", requiredDisplay: "3", passed: true, marginRatio: 1.0),
                GateMarginItem(id: "score", label: "Score", actualDisplay: "84.0", requiredDisplay: "70", passed: true, marginRatio: 1.2),
                GateMarginItem(id: "risk_reward", label: "R:R", actualDisplay: "2.00", requiredDisplay: "2.00", passed: true, marginRatio: 1.0),
                GateMarginItem(id: "stop_loss", label: "SL", actualDisplay: "2.00%", requiredDisplay: "3.0%", passed: true, marginRatio: 1.5)
            ]
        )
        let ofSummary = ChartOrderFlowSummary(
            obiWeighted: 0.58,
            cvdRatio: 0.64,
            divergenceTag: "DIV+",
            absorptionTag: "ABSORB+",
            alignment: "aligned",
            venue: "Binance",
            isLiveStream: true,
            bidWallPrice: 61_020.0,
            bidWallConfirmed: true,
            askWallPrice: 63_200.0,
            askWallConfirmed: true,
            spreadBps: 1.1,
            bidWallDistanceBps: 45.0,
            askWallDistanceBps: 270.0,
            bidWallSizeMultiple: 5.4,
            askWallSizeMultiple: 4.1,
            longLiquidationRatio: 0.05,
            shortLiquidationRatio: 0.32,
            liquidationExhaustionDirectionRaw: "long",
            compositeScore: 0.62,
            confirmedWallBlocksTP1: false,
            tradeSampleCount: 120,
            capturedAtEpochSeconds: base + 48 * 3_600,
            divergenceRaw: "bullish_div",
            absorptionRaw: "bullish_absorption",
            isLowLiquidity: false,
            blockingWallPrice: 63_200.0
        )
        let strongBase = TradeSignal(
            id: "fixture-signal-strong-1",
            fingerprint: ConfluenceScorer.makeFingerprint(symbol: "BTC/USDT", timeframe: .h1, category: .strongSignal, direction: .long, barCloseEpochSeconds: base + 48 * 3_600),
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            trapDirection: .bearTrap,
            tier: .aPlusInstitutional,
            confidencePercent: 84.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: base + 48 * 3_600 + 5.0,
            barCloseEpochSeconds: base + 48 * 3_600,
            levels: makeLevels(direction: .long, anchor: 61_400.0, netRiskRewardRatio: 1.88),
            alignedStrategies: [
                StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.62, detail: "Closed above swing high 61,380.", strength: 0.92),
                StrategyContribution(id: "candle_bullish_engulfing", name: "Bullish Engulfing", group: .candlestick, direction: .long, weight: 1.05, historicalWinRate: 0.58, detail: "Engulfed prior red bar.", strength: 0.85),
                StrategyContribution(id: "momentum_ema_pullback", name: "EMA Stack Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.59, detail: "Bounced off EMA-20.", strength: 0.88)
            ],
            rejectionReasons: [],
            psychologyReport: makePsychology(
                category: .strongSignal,
                direction: .long,
                badges: ["Bear Trap", "Macro Catalyst Aligned"],
                evidence: [
                    BehavioralEvidence(badge: "OKX Flow", fact: "Short squeeze with falling OI.", proBias: .long, retailBias: .short)
                ]
            ),
            preNewsBadge: nil,
            postNewsCatalystBadge: "US CPI Dovish",
            overlays: overlays,
            recentCandles: [candle],
            aiJudgment: reflexJudgment,
            aiConfirmed: true,
            dataProvider: "Binance Vision",
            isMarketClosedSnapshot: false,
            marketClosedReason: nil,
            strengthBreakdown: breakdown,
            calibratedProbability: 0.71,
            calibrationSampleCount: 128,
            origin: .scanner,
            matchedStrategyIDs: [.ictBos, .candleBullishEngulfing, .momentumEmaPullback, .trapOslerRoundNumber],
            activeStrategyProfileKey: "all_strategies_of_on",
            orderFlowStatus: "aligned",
            orderFlowSummary: ofSummary,
            narrative: nil
        )
        let signalStrong = TradeSignal(
            id: strongBase.id,
            fingerprint: strongBase.fingerprint,
            symbol: strongBase.symbol,
            displayName: strongBase.displayName,
            marketClass: strongBase.marketClass,
            timeframe: strongBase.timeframe,
            htfTimeframe: strongBase.htfTimeframe,
            category: strongBase.category,
            direction: strongBase.direction,
            trapDirection: strongBase.trapDirection,
            tier: strongBase.tier,
            confidencePercent: strongBase.confidencePercent,
            regime: strongBase.regime,
            riskState: strongBase.riskState,
            killzone: strongBase.killzone,
            htfBias: strongBase.htfBias,
            generatedAtEpochSeconds: strongBase.generatedAtEpochSeconds,
            barCloseEpochSeconds: strongBase.barCloseEpochSeconds,
            levels: strongBase.levels,
            alignedStrategies: strongBase.alignedStrategies,
            rejectionReasons: strongBase.rejectionReasons,
            psychologyReport: strongBase.psychologyReport,
            preNewsBadge: strongBase.preNewsBadge,
            postNewsCatalystBadge: strongBase.postNewsCatalystBadge,
            overlays: strongBase.overlays,
            recentCandles: strongBase.recentCandles,
            aiJudgment: strongBase.aiJudgment,
            aiConfirmed: strongBase.aiConfirmed,
            dataProvider: strongBase.dataProvider,
            isMarketClosedSnapshot: strongBase.isMarketClosedSnapshot,
            marketClosedReason: strongBase.marketClosedReason,
            strengthBreakdown: strongBase.strengthBreakdown,
            calibratedProbability: strongBase.calibratedProbability,
            calibrationSampleCount: strongBase.calibrationSampleCount,
            origin: strongBase.origin,
            matchedStrategyIDs: strongBase.matchedStrategyIDs,
            activeStrategyProfileKey: strongBase.activeStrategyProfileKey,
            orderFlowStatus: strongBase.orderFlowStatus,
            orderFlowSummary: strongBase.orderFlowSummary,
            narrative: SignalNarrativeBuilder.build(for: strongBase)
        )

        // 5. TradeSignal (Weak — nil levels, nil aiJudgment, rejectionReasons populated)
        let weakDraft = makeSignal(
            id: "fixture-signal-weak-1",
            symbol: "EUR/USD",
            marketClass: .forex,
            timeframe: .h1,
            category: .weakSignal,
            direction: .long,
            confidence: 58.0,
            barClose: base + 48 * 3_600,
            levels: nil,
            alignedStrategies: [
                StrategyContribution(id: "ict_discount_eq", name: "Discount EQ", group: .ictSmc, direction: .long, weight: 0.9, historicalWinRate: 0.55, detail: "Below 50% EQ", strength: 0.72)
            ],
            rejectionReasons: ["Only 1/3 independent strategies aligned", "Confidence 58.0 below 70 gate"],
            psychology: makePsychology(category: .weakSignal, direction: .long, badges: ["Filtered Setup"]),
            recentCandles: [candleOTC],
            orderFlowStatus: "non_crypto",
            orderFlowSummary: nil
        )
        let signalWeak = TradeSignal(
            id: weakDraft.id,
            fingerprint: weakDraft.fingerprint,
            symbol: weakDraft.symbol,
            displayName: weakDraft.displayName,
            marketClass: weakDraft.marketClass,
            timeframe: weakDraft.timeframe,
            htfTimeframe: weakDraft.htfTimeframe,
            category: weakDraft.category,
            direction: weakDraft.direction,
            trapDirection: nil,
            tier: .weakFiltered,
            confidencePercent: weakDraft.confidencePercent,
            regime: weakDraft.regime,
            riskState: weakDraft.riskState,
            killzone: weakDraft.killzone,
            htfBias: weakDraft.htfBias,
            generatedAtEpochSeconds: weakDraft.generatedAtEpochSeconds,
            barCloseEpochSeconds: weakDraft.barCloseEpochSeconds,
            levels: nil,
            alignedStrategies: weakDraft.alignedStrategies,
            rejectionReasons: weakDraft.rejectionReasons,
            psychologyReport: weakDraft.psychologyReport,
            overlays: ChartOverlayData(),
            recentCandles: [candleOTC],
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: "Yahoo Finance",
            activeStrategyProfileKey: "default_profile",
            orderFlowStatus: "non_crypto",
            orderFlowSummary: nil,
            narrative: SignalNarrativeBuilder.build(for: weakDraft)
        )

        // 6. TradeSignal (Trap Alert — trapDirection, narrative, traps populated)
        let bullTrap = BehavioralTrap(
            id: "btc-fomo-bulltrap-48",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .attentionFOMOSpike,
            level: 62_000.0,
            extremePrice: 62_450.0,
            triggerBarIndex: 47,
            triggerEpochSeconds: base + 48 * 3_600,
            state: .trigger,
            expiresAtEpochSeconds: base + 64 * 3_600,
            pierceATRMultiple: 1.15,
            rvolMultiple: 3.9,
            detail: "Attention spike extended above EMA-20 with exhaustion wick.",
            computedScore: 76.0,
            alignedPillarCount: 2
        )
        let trapDraft = makeSignal(
            id: "fixture-signal-trap-1",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m30,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            confidence: 76.0,
            barClose: base + 48 * 3_600,
            levels: makeLevels(direction: .short, anchor: 61_900.0),
            alignedStrategies: [
                StrategyContribution(id: "candle_shooting_star", name: "Shooting Star", group: .candlestick, direction: .short, weight: 0.95, historicalWinRate: 0.58, detail: "Upper wick rejection.", strength: 0.84)
            ],
            rejectionReasons: ["Only 1/3 independent strategies aligned"],
            psychology: makePsychology(category: .trapAlert, direction: .short, badges: ["Bull Trap"]),
            overlays: ChartOverlayData(traps: [bullTrap]),
            recentCandles: [candle],
            orderFlowStatus: "off"
        )
        let signalTrap = TradeSignal(
            id: trapDraft.id,
            fingerprint: trapDraft.fingerprint,
            symbol: trapDraft.symbol,
            displayName: trapDraft.displayName,
            marketClass: trapDraft.marketClass,
            timeframe: trapDraft.timeframe,
            htfTimeframe: trapDraft.htfTimeframe,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            tier: .trapWarning,
            confidencePercent: trapDraft.confidencePercent,
            regime: trapDraft.regime,
            riskState: trapDraft.riskState,
            killzone: trapDraft.killzone,
            htfBias: trapDraft.htfBias,
            generatedAtEpochSeconds: trapDraft.generatedAtEpochSeconds,
            barCloseEpochSeconds: trapDraft.barCloseEpochSeconds,
            levels: trapDraft.levels,
            alignedStrategies: trapDraft.alignedStrategies,
            rejectionReasons: trapDraft.rejectionReasons,
            psychologyReport: trapDraft.psychologyReport,
            overlays: trapDraft.overlays,
            recentCandles: trapDraft.recentCandles,
            aiJudgment: nil,
            aiConfirmed: false,
            dataProvider: "OKX",
            activeStrategyProfileKey: "default_profile",
            orderFlowStatus: "off",
            orderFlowSummary: nil,
            narrative: SignalNarrativeBuilder.build(for: trapDraft)
        )

        // Encode & lossless JSON round-trip every canonical fixture
        let candleData = try encoder.encode(candle)
        let candleOTCData = try encoder.encode(candleOTC)
        let eventData = try encoder.encode(economicEvent)
        let judgmentData = try encoder.encode(reflexJudgment)
        let strongData = try encoder.encode(signalStrong)
        let weakData = try encoder.encode(signalWeak)
        let trapData = try encoder.encode(signalTrap)

        XCTAssertEqual(try decoder.decode(Candle.self, from: candleData), candle)
        XCTAssertEqual(try decoder.decode(Candle.self, from: candleOTCData), candleOTC)
        XCTAssertEqual(try decoder.decode(EconomicEvent.self, from: eventData), economicEvent)
        XCTAssertEqual(try decoder.decode(ReflexJudgment.self, from: judgmentData), reflexJudgment)
        XCTAssertEqual(try decoder.decode(TradeSignal.self, from: strongData), signalStrong)
        XCTAssertEqual(try decoder.decode(TradeSignal.self, from: weakData), signalWeak)
        XCTAssertEqual(try decoder.decode(TradeSignal.self, from: trapData), signalTrap)

        // Emit live Swift JSONEncoder fixtures when CI sets CONFLUENCE_SCHEMA_FIXTURE_DIR
        if let dirPath = ProcessInfo.processInfo.environment["CONFLUENCE_SCHEMA_FIXTURE_DIR"], !dirPath.isEmpty {
            let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
            try FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)
            let fixtures: [(String, Data)] = [
                ("candle.json", candleData),
                ("candle_otc.json", candleOTCData),
                ("economic_event.json", eventData),
                ("reflex_judgment.json", judgmentData),
                ("signal_strong.json", strongData),
                ("signal_weak.json", weakData),
                ("signal_trap.json", trapData)
            ]
            for (filename, data) in fixtures {
                try data.write(to: dirURL.appendingPathComponent(filename), options: .atomic)
            }
        }
    }
}
