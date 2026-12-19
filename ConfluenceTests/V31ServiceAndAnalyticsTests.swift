import Foundation
import XCTest
@testable import Confluence
import SignalEngine

final class V31ServiceAndAnalyticsTests: XCTestCase {

    func testCalibrationAnalyticsStoreMultiplicativeReliabilityWeightsAndParity() {
        XCTAssertEqual(CalibrationAnalyticsStore.reliabilityMultiplierBounds, 0.80...1.25)

        let stats: [StrategyAccuracyStat] = [
            StrategyAccuracyStat(strategyId: StrategyID.ictBos.rawValue, totalResolved: 20, wins: 15, winRate: 0.75, expectancyR: 0.80),
            StrategyAccuracyStat(strategyId: StrategyID.ictDiscountEq.rawValue, totalResolved: 40, wins: 8, winRate: 0.20, expectancyR: -0.90),
            StrategyAccuracyStat(strategyId: StrategyID.momentumRvol.rawValue, totalResolved: 10, wins: 9, winRate: 0.90, expectancyR: 1.50),
            StrategyAccuracyStat(strategyId: StrategyID.candleDisplacement.rawValue, totalResolved: 25, wins: 12, winRate: 0.48, expectancyR: .nan)
        ]
        let summary = CalibrationSummary(
            totalSignals: 95,
            resolvedSignals: 95,
            tp1Hits: 44,
            tp2Hits: 0,
            slHits: 51,
            winRate: 44.0 / 95.0,
            expectancyR: 0.05,
            brierScore: 0.23,
            trapAccuracy: nil,
            macroCatalystHitRate: nil,
            strategyRankings: stats,
            marketBreakdown: [:]
        )

        let weights = CalibrationAnalyticsStore.buildReliabilityWeights(from: summary)
        let multipliers = CalibrationAnalyticsStore.buildReliabilityMultipliers(from: summary)
        XCTAssertEqual(weights, multipliers, "buildReliabilityMultipliers must match buildReliabilityWeights 1:1")

        // Low-sample and NaN-expectancy entries must be omitted
        XCTAssertNil(multipliers[StrategyID.momentumRvol.rawValue])
        XCTAssertNil(multipliers[StrategyID.candleDisplacement.rawValue])

        // ict_bos: shrunk = (0.80 * 20) / (20 + 20) = 0.40 -> 1.0 + 0.5*0.40 = 1.20
        XCTAssertEqual(multipliers[StrategyID.ictBos.rawValue] ?? 0.0, 1.20, accuracy: 1e-9)
        // ict_discount_eq: shrunk = (-0.90 * 40) / (40 + 20) = -0.60 -> raw 0.70 clamped to 0.80
        XCTAssertEqual(multipliers[StrategyID.ictDiscountEq.rawValue] ?? 0.0, 0.80, accuracy: 1e-9)

        // Effective multiplicative weight must match ConfluenceScorer.resolvedWeight across every strategy
        for sid in StrategyID.allCases {
            let storeEffective = CalibrationAnalyticsStore.effectiveStrategyWeight(
                for: sid,
                reliabilityMultipliers: multipliers
            )
            let engineResolved = ConfluenceScorer.resolvedWeight(
                for: sid,
                reliabilityWeights: multipliers
            )
            XCTAssertEqual(
                storeEffective,
                engineResolved,
                accuracy: 1e-9,
                "CalibrationAnalyticsStore.effectiveStrategyWeight must match ConfluenceScorer.resolvedWeight for \(sid.rawValue)"
            )
        }

        // Guard out-of-range, zero, negative, and non-finite multipliers safely
        let edgeMultipliers: [String: Double] = [
            StrategyID.ictBos.rawValue: 9.0,
            StrategyID.ictFvg.rawValue: 0.1,
            StrategyID.ictOrderBlock.rawValue: 0.0,
            StrategyID.momentumEmaPullback.rawValue: -1.5,
            StrategyID.macroSurpriseCatalyst.rawValue: .infinity
        ]
        XCTAssertEqual(
            CalibrationAnalyticsStore.effectiveStrategyWeight(for: .ictBos, reliabilityMultipliers: edgeMultipliers),
            ConfluenceScorer.defaultBaseWeight(for: .ictBos) * 1.25,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            CalibrationAnalyticsStore.effectiveStrategyWeight(for: .ictFvg, reliabilityMultipliers: edgeMultipliers),
            ConfluenceScorer.defaultBaseWeight(for: .ictFvg) * 0.80,
            accuracy: 1e-9
        )
        XCTAssertEqual(
            CalibrationAnalyticsStore.effectiveStrategyWeight(for: .ictOrderBlock, reliabilityMultipliers: edgeMultipliers),
            ConfluenceScorer.defaultBaseWeight(for: .ictOrderBlock),
            accuracy: 1e-9
        )
        XCTAssertEqual(
            CalibrationAnalyticsStore.effectiveStrategyWeight(for: .momentumEmaPullback, reliabilityMultipliers: edgeMultipliers),
            ConfluenceScorer.defaultBaseWeight(for: .momentumEmaPullback),
            accuracy: 1e-9
        )
        XCTAssertEqual(
            CalibrationAnalyticsStore.effectiveStrategyWeight(for: .macroSurpriseCatalyst, reliabilityMultipliers: edgeMultipliers),
            ConfluenceScorer.defaultBaseWeight(for: .macroSurpriseCatalyst),
            accuracy: 1e-9
        )
    }

    func testExecutionForensicsThreeWayLossDiagnosticsContractForJournalUI() {
        XCTAssertTrue(StopTightnessCategory.allCases.contains(.immediateAdverseStop))
        XCTAssertEqual(StopTightnessCategory.immediateAdverseStop.displayLabel, "Immediate Adverse Stop")

        let base: TimeInterval = 1_783_346_400
        func makeLoss(id: String, mfeR: Double) -> TrackedJournalTrade {
            TrackedJournalTrade(
                id: id,
                symbol: "EUR/USD",
                assetClass: .forex,
                timeframe: .h1,
                direction: .long,
                section: .strongSignals,
                status: .loss,
                score: 76.0,
                signalBarTimestamp: base,
                entryZoneLow: 1.0800,
                entryZoneHigh: 1.0804,
                entryPrice: 1.0802,
                fillPrice: 1.0802,
                stopLoss: 1.0782,
                target1: 1.0842,
                target2: 1.0862,
                currentPrice: 1.0782,
                realizedR: -1.0,
                isWinLocked: false,
                createdAt: base + 3_600.0,
                filledAt: base + 7_200.0,
                closedAt: base + 14_400.0,
                forensics: JournalForensicsPayload(mfeR: mfeR, maeR: -1.0, barsHeld: 3)
            )
        }

        let entries = [
            makeLoss(id: "whip-1", mfeR: 0.70),
            makeLoss(id: "give-1", mfeR: 1.30),
            makeLoss(id: "adv-1", mfeR: 0.10)
        ]
        let report = ExecutionForensicsAnalyzer.analyze(entries: entries, section: .strongSignals)
        XCTAssertEqual(report.lossCount, 3)
        XCTAssertEqual(report.tightStopWhipsawCount, 1)
        XCTAssertEqual(report.lossesReachingOneRCount, 1)
        XCTAssertEqual(report.immediateAdverseStopCount, 1)
        XCTAssertEqual(report.tightStopWhipsawPercent, 100.0 / 3.0, accuracy: 1e-6)
        XCTAssertEqual(report.lossesReachingOneRPercent, 100.0 / 3.0, accuracy: 1e-6)
        XCTAssertEqual(report.immediateAdverseStopPercent, 100.0 / 3.0, accuracy: 1e-6)
    }
}
