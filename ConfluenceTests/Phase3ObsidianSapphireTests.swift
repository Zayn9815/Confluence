import Foundation
import SwiftUI
import XCTest
@testable import Confluence
import SignalEngine

final class Phase3ObsidianSapphireTests: XCTestCase {

    func testMarketSentimentSnapshotHonestEmptyAndLiveDirectionalWeighting() {
        // 1. Zero signals -> honest empty state (no fake percentage)
        let empty = MarketSentimentSnapshot.compute(from: [])
        XCTAssertFalse(empty.hasData)
        XCTAssertEqual(empty.dominantPercent, 0)
        XCTAssertEqual(empty.label, "Ready")
        XCTAssertEqual(empty.direction, .neutral)

        // 2. Real directional signals -> weighted bullish majority
        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: PositioningProvenance.okxFundingOI.rawValue,
            whatHappened: "Aligned structure",
            beginnerPsychology: "Chasing",
            proPsychology: "Accumulating",
            behavioralBadges: [],
            evidence: []
        )
        func makeSig(id: String, dir: TradeDirection, cat: SignalCategory) -> TradeSignal {
            TradeSignal(
                id: id,
                fingerprint: id,
                symbol: "BTC/USDT",
                displayName: "Bitcoin",
                marketClass: .crypto,
                timeframe: .h1,
                htfTimeframe: .h4,
                category: cat,
                direction: dir,
                tier: cat == .strongSignal ? .aPlusInstitutional : .weakFiltered,
                confidencePercent: 82,
                regime: .trending,
                riskState: .safe,
                killzone: .newYork,
                htfBias: dir,
                generatedAtEpochSeconds: 1_760_000_000,
                barCloseEpochSeconds: 1_760_000_000,
                levels: nil,
                alignedStrategies: [],
                rejectionReasons: [],
                psychologyReport: psych,
                dataProvider: "Binance Vision"
            )
        }

        let signals = [
            makeSig(id: "s1", dir: .long, cat: .strongSignal),   // +1.5 bull
            makeSig(id: "s2", dir: .long, cat: .strongSignal),   // +1.5 bull
            makeSig(id: "s3", dir: .short, cat: .trapAlert)      // +1.0 bear
        ]
        let snap = MarketSentimentSnapshot.compute(from: signals)
        XCTAssertTrue(snap.hasData)
        XCTAssertEqual(snap.direction, .long)
        XCTAssertEqual(snap.label, "Bullish")
        XCTAssertEqual(snap.dominantPercent, 75)
        XCTAssertEqual(snap.sampleCount, 3)
    }

    func testBundledHolographicGlobeTexturesPresentInAppBundle() {
        for name in ["globe_continents_dots", "globe_emissive_glow"] {
            let url = Bundle.main.url(forResource: name, withExtension: "png")
            XCTAssertNotNil(url, "Missing bundled holographic globe texture \(name).png in Confluence.app")
        }
    }

    func testObsidianSapphirePaletteTokens() {
        let dark = ConfluencePalette.resolve(useColorBlindSafe: false, increaseContrast: false)
        XCTAssertFalse(dark.isLight)
        XCTAssertEqual(dark.chart.bullCandle.hexString, "#00FF88")
        XCTAssertEqual(dark.chart.bearCandle.hexString, "#FF3B6B")
        XCTAssertEqual(dark.chart.trap.hexString, "#FFD23F")

        let cb = ConfluencePalette.resolve(useColorBlindSafe: true, increaseContrast: true)
        XCTAssertFalse(cb.isLight)
        XCTAssertEqual(cb.chart.bullCandle.hexString, "#56B4E9")
    }

    @MainActor
    func testHTFHierarchyAndStrongScoreFloor() {
        let theme = DesignTheme.resolve(colorBlindSafe: false, increaseContrast: false)
        XCTAssertFalse(theme.isLight)

        // Strict HTF hierarchy (never inverted 4H HTF on 1D entry)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .d1, configured: .h4), .d1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h4, configured: .h4), .d1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h1, configured: .h4), .h4)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .m15, configured: .m15), .h1)

        // Production Strong Signal floor enforced >= 70%
        let suiteName = "com.bilal.confluence.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.payload.minimumConfidencePercent = 55.0
        let cfg = settings.buildEngineConfig()
        XCTAssertGreaterThanOrEqual(cfg.minimumConfidencePercent, 70.0)
    }
}
