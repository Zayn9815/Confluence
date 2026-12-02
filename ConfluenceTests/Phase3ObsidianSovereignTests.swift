import Foundation
import SwiftUI
import XCTest
@testable import Confluence
import SignalEngine

final class Phase3ObsidianSovereignTests: XCTestCase {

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

    func testObsidianSovereignPaletteTokensAndBrandEmblemGeometry() {
        let dark = ConfluencePalette.resolve(colorScheme: .dark, usePureBlackAMOLED: false, themePreset: .champagneObsidian)
        XCTAssertFalse(dark.isLight)
        XCTAssertEqual(dark.chart.background.hexString, "#040507")
        XCTAssertEqual(dark.chart.surface.hexString, "#0B0E14")
        XCTAssertEqual(dark.chart.entry.hexString, "#E6BE68")
        XCTAssertEqual(dark.chart.bullCandle.hexString, "#10E59B")
        XCTAssertEqual(dark.chart.bearCandle.hexString, "#F43F5E")

        let light = ConfluencePalette.resolve(colorScheme: .light, usePureBlackAMOLED: false, themePreset: .ivoryInstitutional)
        XCTAssertTrue(light.isLight)
        XCTAssertEqual(light.chart.background.hexString, "#F5F2EB")

        let emblemPath = ConfluenceEmblemShape().path(in: CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertFalse(emblemPath.isEmpty)

        let starPath = SovereignFourPointStarShape().path(in: CGRect(x: 0, y: 0, width: 20, height: 20))
        XCTAssertFalse(starPath.isEmpty)
    }

    @MainActor
    func testOpalLiquidGlassThemeHTFHierarchyAndStrongScoreFloor() {
        let opalLight = ConfluencePalette.resolve(colorScheme: .light, usePureBlackAMOLED: false, themePreset: .opalLiquidGlass)
        XCTAssertTrue(opalLight.isLight)
        XCTAssertTrue(opalLight.themePreset.isLiquidGlassModern)
        XCTAssertEqual(opalLight.chart.background.hexString, "#F4F7FC")
        XCTAssertEqual(opalLight.chart.entry.hexString, "#4652DF")

        let prismDark = ConfluencePalette.resolve(colorScheme: .dark, usePureBlackAMOLED: false, themePreset: .prismAurora)
        XCTAssertFalse(prismDark.isLight)
        XCTAssertEqual(prismDark.chart.background.hexString, "#060812")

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
