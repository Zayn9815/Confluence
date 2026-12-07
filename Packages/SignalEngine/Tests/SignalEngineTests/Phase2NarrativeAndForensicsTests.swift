import Foundation
import XCTest
@testable import SignalEngine

final class Phase2NarrativeAndForensicsTests: XCTestCase {

    private func makeBaseSignal(
        category: SignalCategory,
        direction: TradeDirection = .long,
        marketClass: MarketClass = .crypto,
        symbol: String = "BTC/USDT",
        confidence: Double = 82.0,
        rejectionReasons: [String] = [],
        orderFlowStatus: String = "aligned",
        orderFlowSummary: ChartOrderFlowSummary? = nil,
        moduleContributions: [StrategyModuleWeightEntry] = [],
        traps: [BehavioralTrap] = []
    ) -> TradeSignal {
        let lv = TradeLevels(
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
        let aligned: [StrategyContribution] = [
            StrategyContribution(
                id: StrategyID.ictBos.rawValue,
                name: "ICT BOS",
                group: .ictSmc,
                direction: direction,
                weight: 1.25,
                historicalWinRate: 0.62,
                detail: "Bullish break of prior swing high"
            ),
            StrategyContribution(
                id: StrategyID.candleBullishEngulfing.rawValue,
                name: "Bullish Engulfing",
                group: .candlestick,
                direction: direction,
                weight: 1.05,
                historicalWinRate: 0.58,
                detail: "Engulfing close above prior candle"
            ),
            StrategyContribution(
                id: StrategyID.momentumEmaPullback.rawValue,
                name: "EMA Pullback",
                group: .trendMomentum,
                direction: direction,
                weight: 1.00,
                historicalWinRate: 0.57,
                detail: "Trend pullback to 20 EMA"
            )
        ]
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: PositioningProvenance.okxFundingOI.rawValue,
            whatHappened: "Smart money accumulated on pullback.",
            beginnerPsychology: "Retail hesitated at local resistance.",
            proPsychology: "Institutions absorbed sell liquidity.",
            behavioralBadges: [],
            evidence: []
        )
        let breakdown = SignalStrengthBreakdown(
            technicalScore: 26.0,
            psychologyScore: 8.0,
            newsMacroScore: 0.0,
            regimeRiskAdjustment: 4.0,
            finalConfidencePercent: confidence,
            strengthLabel: confidence >= 80 ? "Institutional A+" : "Weak",
            notes: [],
            moduleContributions: moduleContributions,
            activeModuleCount: 3,
            totalApplicableModuleCount: 6,
            orderFlowScore: orderFlowStatus == "aligned" ? 0.65 : nil,
            orderFlowStatus: orderFlowStatus
        )
        let baseCandle = Candle(
            openTimeEpochSeconds: 1_760_000_000,
            closeTimeEpochSeconds: 1_760_003_600,
            open: 99.5,
            high: 100.5,
            low: 99.2,
            close: 100.1,
            volume: 1200,
            isClosed: true
        )
        return TradeSignal(
            id: "sig-p2-\(category.rawValue)",
            fingerprint: "sig-p2-\(category.rawValue)",
            symbol: symbol,
            displayName: symbol,
            marketClass: marketClass,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            trapDirection: category == .trapAlert ? .bearTrap : nil,
            tier: category == .strongSignal ? .aPlusInstitutional : (category == .trapAlert ? .trapWarning : .weakFiltered),
            confidencePercent: confidence,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: 1_760_003_610,
            barCloseEpochSeconds: 1_760_003_600,
            levels: lv,
            alignedStrategies: aligned,
            rejectionReasons: rejectionReasons,
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: traps),
            recentCandles: [baseCandle],
            dataProvider: "Binance Vision",
            strengthBreakdown: breakdown,
            orderFlowStatus: orderFlowStatus,
            orderFlowSummary: orderFlowSummary
        )
    }

    func testSignalNarrativeBuilderStrongCardGeneratesPlainEnglishThesis() {
        let ofSummary = ChartOrderFlowSummary(
            obiWeighted: 0.55,
            cvdRatio: 0.48,
            absorptionTag: "Passive Bid Absorption",
            alignment: "aligned",
            venue: "OKX",
            isLiveStream: true,
            compositeScore: 0.72
        )
        let sig = makeBaseSignal(
            category: .strongSignal,
            confidence: 84.0,
            orderFlowStatus: "aligned",
            orderFlowSummary: ofSummary
        )
        let narrative = SignalNarrativeBuilder.build(for: sig)

        XCTAssertEqual(narrative.title, "Why Consider This Trade")
        XCTAssertTrue(narrative.summary.contains("BTC/USDT"))
        XCTAssertTrue(narrative.summary.contains("84/100"))
        XCTAssertTrue(narrative.summary.contains("break of market structure"))
        XCTAssertTrue(narrative.summary.contains("bullish engulfing reversal"))
        XCTAssertTrue(narrative.summary.contains("moving-average trend pullback"))
        XCTAssertTrue(narrative.summary.contains("passive absorption"))
        XCTAssertTrue(narrative.summary.contains("1:2.00"))
        XCTAssertTrue(narrative.summary.contains("1:3.50"))
        XCTAssertNil(narrative.actionHint)
    }

    func testSignalNarrativeBuilderWeakFilteredCardExplainsGatesAndActionHint() {
        let sig = makeBaseSignal(
            category: .weakSignal,
            confidence: 58.0,
            rejectionReasons: [
                "Confidence 58% below 70% gate",
                "R:R 1:1.40 below 1:2.0 floor",
                "Order Flow conflict veto: Strong opposing institutional order flow"
            ],
            orderFlowStatus: "conflicting"
        )
        let narrative = SignalNarrativeBuilder.build(for: sig)

        XCTAssertEqual(narrative.title, "Why Not to Take This Trade")
        XCTAssertTrue(narrative.summary.contains("filtered out"))
        XCTAssertTrue(narrative.summary.contains("below your minimum quality threshold"))
        XCTAssertTrue(narrative.summary.contains("reward-to-risk ratio"))
        XCTAssertTrue(narrative.summary.contains("order flow strongly opposes"))
        XCTAssertNotNil(narrative.actionHint)
        XCTAssertTrue(narrative.actionHint?.hasPrefix("Valid only if:") == true)
    }

    func testTradeSignalCodablePreservesNarrativeAndDecodesLegacyWithoutNarrative() throws {
        let sig = makeBaseSignal(category: .strongSignal)
        let withNarr = sig.withNarrative(SignalNarrativeBuilder.build(for: sig))

        let encoded = try JSONEncoder().encode(withNarr)
        let decoded = try JSONDecoder().decode(TradeSignal.self, from: encoded)
        XCTAssertEqual(decoded.narrative, withNarr.narrative)

        // Preserve narrative across copy helpers
        let withOrigin = withNarr.withOrigin(.news)
        XCTAssertEqual(withOrigin.narrative, withNarr.narrative)
        let withCal = withNarr.withCalibratedProbability(0.68, sampleCount: 120)
        XCTAssertEqual(withCal.narrative, withNarr.narrative)

        // Legacy JSON missing "narrative" key must decode cleanly to nil
        var jsonObj = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        jsonObj.removeValue(forKey: "narrative")
        let legacyData = try JSONSerialization.data(withJSONObject: jsonObj)
        let decodedLegacy = try JSONDecoder().decode(TradeSignal.self, from: legacyData)
        XCTAssertNil(decodedLegacy.narrative)
    }

    func testJournalForensicsPayloadPopulatesVotesExcursionAndExitDetails() {
        let opposingTrap = BehavioralTrap(
            id: "trap-opp-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 103.5,
            extremePrice: 104.0,
            triggerBarIndex: 0,
            triggerEpochSeconds: 1_760_003_600,
            state: .trigger,
            expiresAtEpochSeconds: 1_760_014_400,
            pierceATRMultiple: 0.4,
            rvolMultiple: 1.8,
            detail: "Opposing bull trap above highs"
        )
        let opposingModule = StrategyModuleWeightEntry(
            id: StrategyID.momentumRsiDivergence.rawValue,
            displayName: "RSI Divergence",
            baseWeight: 1.0,
            effectiveWeight: 0.20,
            rawScore: -1.0,
            isActive: true
        )
        let sig = makeBaseSignal(
            category: .strongSignal,
            moduleContributions: [opposingModule],
            traps: [opposingTrap]
        ).withNarrative(SignalNarrative(title: "Why Consider This Trade", summary: "Thesis summary here."))

        let signalBarOpen: TimeInterval = 1_760_000_000
        let createdAt: TimeInterval = 1_760_003_615

        guard let pending = SignalJournalEngine.createEntry(
            from: sig,
            section: .strongSignals,
            currentPrice: 101.0,
            now: createdAt
        ) else {
            return XCTFail("Expected pending tracked entry")
        }

        let initialForensics = pending.resolvedForensicsPayload()
        XCTAssertEqual(initialForensics.dataProvider, "Binance Vision")
        XCTAssertEqual(initialForensics.regime, .trending)
        XCTAssertEqual(initialForensics.killzone, .newYork)
        XCTAssertEqual(initialForensics.htfBias, .long)
        XCTAssertEqual(initialForensics.signalRationale, "Thesis summary here.")
        XCTAssertEqual(initialForensics.confirmingStrategies.count, 3)
        XCTAssertEqual(initialForensics.opposingStrategies, [StrategyID.momentumRsiDivergence.rawValue])
        XCTAssertEqual(initialForensics.strategyVotes.count, 4)
        XCTAssertTrue(initialForensics.strategyVotes.contains(where: { $0.vote == "oppose" && $0.strategyID == StrategyID.momentumRsiDivergence.rawValue }))
        XCTAssertNotNil(initialForensics.trapVetoKey)

        // Bar 1 fills in zone; Bar 2 reaches TP2
        let fillBar = Candle(
            openTimeEpochSeconds: signalBarOpen + 3_600,
            closeTimeEpochSeconds: signalBarOpen + 7_200,
            open: 100.8,
            high: 101.5,
            low: 99.9,
            close: 101.2,
            volume: 1500,
            isClosed: true
        )
        let exitBar = Candle(
            openTimeEpochSeconds: signalBarOpen + 7_200,
            closeTimeEpochSeconds: signalBarOpen + 10_800,
            open: 101.2,
            high: 107.5,
            low: 99.0,
            close: 107.2,
            volume: 2200,
            isClosed: true
        )
        let reconciled = SignalJournalEngine.reconcile(
            entry: pending,
            againstClosedCandles: [fillBar, exitBar],
            now: signalBarOpen + 10_810
        )

        XCTAssertEqual(reconciled.status, .winTP2)
        let f = reconciled.resolvedForensicsPayload()
        XCTAssertEqual(f.fillTriggerType, "closed_bar_zone_fill")
        XCTAssertEqual(f.fillCandleTimestamp, fillBar.openTimeEpochSeconds)
        XCTAssertEqual(f.barsHeld, 2)
        XCTAssertGreaterThan(f.mfeR ?? 0, 3.0)
        XCTAssertLessThan(f.maeR ?? 0, 0.0)
        XCTAssertEqual(f.exitTriggerType, "closed_bar_tp2")
        XCTAssertEqual(f.exitCandleTimestamp, exitBar.openTimeEpochSeconds)
        XCTAssertNotNil(f.exitCandleOHLC)
        XCTAssertTrue(f.exitCandleOHLC?.contains("H:107.50000") == true)
        XCTAssertEqual(f.exitReason, "Target 2 reached (informational; full TP1 R booked)")
    }
}
