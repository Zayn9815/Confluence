import Foundation
import SwiftUI
import XCTest
@testable import Confluence
import SignalEngine

final class Phase3ObsidianSovereignTests: XCTestCase {

    func testHolographicGlobeTexturesAreRemovedFromAppBundle() {
        for name in ["globe_continents_dots", "globe_emissive_glow"] {
            let url = Bundle.main.url(forResource: name, withExtension: "png")
            XCTAssertNil(url, "Deleted 3D globe texture \(name).png should not be bundled in Confluence.app")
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
