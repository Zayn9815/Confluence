import Foundation
import SwiftUI
import UIKit
import XCTest
@testable import Confluence
import SignalEngine

final class ThemeContrastAndTokensTests: XCTestCase {

    // MARK: - Exhaustive WCAG 2.1 AA Matrix (6 Presets × Light/Dark × OLED × Okabe-Ito × Increase Contrast)

    func testAllPresetsLightDarkOLEDOkabeItoAndIncreaseContrastMeetWCAG21AA() {
        var totalPairsChecked = 0
        var minimumObservedRatio = Double.greatestFiniteMagnitude
        var minimumPairLabel = ""

        func assertAA(
            foreground: ConfluenceRGB,
            background: ConfluenceRGB,
            label: String,
            threshold: Double = 4.5
        ) {
            let ratio = foreground.contrastRatio(against: background)
            totalPairsChecked += 1
            if ratio < minimumObservedRatio {
                minimumObservedRatio = ratio
                minimumPairLabel = label
            }
            XCTAssertGreaterThanOrEqual(
                ratio,
                threshold,
                String(format: "WCAG 2.1 AA failure (%.2f:1 < %.1f:1) for %@", ratio, threshold, label)
            )
        }

        func assertColorMatchesRGB(_ color: Color, expected: ConfluenceRGB, label: String) {
            guard let resolved = ConfluenceRGB(uiColor: UIColor(color)) else {
                XCTFail("Failed to extract sRGB components from SwiftUI Color for \(label)")
                return
            }
            XCTAssertEqual(resolved.r, expected.r, accuracy: 0.01, "Red mismatch for \(label)")
            XCTAssertEqual(resolved.g, expected.g, accuracy: 0.01, "Green mismatch for \(label)")
            XCTAssertEqual(resolved.b, expected.b, accuracy: 0.01, "Blue mismatch for \(label)")
        }

        for preset in TerminalThemePreset.allCases {
            for colorScheme in [ColorScheme.light, ColorScheme.dark] {
                let oledOptions = (colorScheme == .light) ? [false] : [false, true]
                for pureBlackOLED in oledOptions {
                    for colorBlindSafe in [false, true] {
                        for increaseContrast in [false, true] {
                            let theme = DesignTheme.resolve(
                                colorScheme: colorScheme,
                                pureBlackOLED: pureBlackOLED,
                                colorBlindSafe: colorBlindSafe,
                                increaseContrast: increaseContrast,
                                themePreset: preset,
                                glassIntensity: .standard
                            )
                            let ctx = "\(preset.rawValue) scheme=\(colorScheme) oled=\(pureBlackOLED) cb=\(colorBlindSafe) hc=\(increaseContrast)"

                            // 1. Verify zero drift between rendered SwiftUI Color and backing DesignThemeRGB
                            assertColorMatchesRGB(theme.canvas, expected: theme.rgb.canvas, label: "\(ctx) canvas")
                            assertColorMatchesRGB(theme.surface, expected: theme.rgb.surface, label: "\(ctx) surface")
                            assertColorMatchesRGB(theme.surfaceElevated, expected: theme.rgb.surfaceElevated, label: "\(ctx) surfaceElevated")
                            assertColorMatchesRGB(theme.modalSurface, expected: theme.rgb.modalSurface, label: "\(ctx) modalSurface")
                            assertColorMatchesRGB(theme.textPrimary, expected: theme.rgb.textPrimary, label: "\(ctx) textPrimary")
                            assertColorMatchesRGB(theme.textSecondary, expected: theme.rgb.textSecondary, label: "\(ctx) textSecondary")
                            assertColorMatchesRGB(theme.textTertiary, expected: theme.rgb.textTertiary, label: "\(ctx) textTertiary")
                            assertColorMatchesRGB(theme.accent, expected: theme.rgb.accent, label: "\(ctx) accent")
                            assertColorMatchesRGB(theme.positive, expected: theme.rgb.positive, label: "\(ctx) positive")
                            assertColorMatchesRGB(theme.negative, expected: theme.rgb.negative, label: "\(ctx) negative")
                            assertColorMatchesRGB(theme.warning, expected: theme.rgb.warning, label: "\(ctx) warning")
                            assertColorMatchesRGB(theme.neutralAccent, expected: theme.rgb.neutralAccent, label: "\(ctx) neutralAccent")

                            let surfaces: [(String, ConfluenceRGB)] = [
                                ("canvas", theme.rgb.canvas),
                                ("surface", theme.rgb.surface),
                                ("surfaceElevated", theme.rgb.surfaceElevated),
                                ("modalSurface", theme.rgb.modalSurface)
                            ]
                            let foregrounds: [(String, ConfluenceRGB)] = [
                                ("textPrimary", theme.rgb.textPrimary),
                                ("textSecondary", theme.rgb.textSecondary),
                                ("textTertiary", theme.rgb.textTertiary),
                                ("accent", theme.rgb.accent),
                                ("positive", theme.rgb.positive),
                                ("negative", theme.rgb.negative),
                                ("warning", theme.rgb.warning),
                                ("neutralAccent", theme.rgb.neutralAccent)
                            ]

                            // 2. Every foreground ink/status/accent against every solid Content-Layer surface
                            for (fgName, fgRGB) in foregrounds {
                                for (bgName, bgRGB) in surfaces {
                                    assertAA(
                                        foreground: fgRGB,
                                        background: bgRGB,
                                        label: "\(ctx): \(fgName)(\(fgRGB.hexString)) on \(bgName)(\(bgRGB.hexString))"
                                    )
                                }
                            }

                            // 3. Tinted 15% badges over surface + solid filled pills (onAccent / onStatusFill)
                            let tintedTokens: [(String, ConfluenceRGB, ConfluenceRGB)] = [
                                ("accent", theme.rgb.accent, theme.rgb.onAccent),
                                ("positive", theme.rgb.positive, theme.rgb.onStatusFill),
                                ("negative", theme.rgb.negative, theme.rgb.onStatusFill),
                                ("warning", theme.rgb.warning, theme.rgb.onStatusFill),
                                ("neutralAccent", theme.rgb.neutralAccent, theme.rgb.onStatusFill)
                            ]
                            for (tokName, tokRGB, onFillRGB) in tintedTokens {
                                let badgeBg = tokRGB.withAlpha(0.15).composited(over: theme.rgb.surface)
                                assertAA(
                                    foreground: tokRGB,
                                    background: badgeBg,
                                    label: "\(ctx): \(tokName)(\(tokRGB.hexString)) on 15%badge/surface"
                                )
                                assertAA(
                                    foreground: onFillRGB,
                                    background: tokRGB,
                                    label: "\(ctx): onFill(\(onFillRGB.hexString)) on filled \(tokName)(\(tokRGB.hexString))"
                                )
                            }

                            // 3b. WinRateBadgeView.compactBody 14% tinted capsule backed by opaque surface
                            let winRateStatusTokens: [(String, ConfluenceRGB)] = [
                                ("positive", theme.rgb.positive),
                                ("negative", theme.rgb.negative),
                                ("warning", theme.rgb.warning)
                            ]
                            for (statusName, statusRGB) in winRateStatusTokens {
                                let backedCapsuleBg = statusRGB.withAlpha(0.14).composited(over: theme.rgb.surface)
                                assertAA(
                                    foreground: statusRGB,
                                    background: backedCapsuleBg,
                                    label: "\(ctx): WinRateBadge \(statusName)(\(statusRGB.hexString)) on 14%tint/surface"
                                )
                                assertAA(
                                    foreground: theme.rgb.textSecondary,
                                    background: backedCapsuleBg,
                                    label: "\(ctx): WinRateBadge textSecondary(\(theme.rgb.textSecondary.hexString)) on 14%\(statusName)/surface"
                                )
                            }

                            // 4. Chart foregrounds against chart background & surface
                            let chartBgs: [(String, ConfluenceRGB)] = [
                                ("chart.background", theme.chart.background),
                                ("chart.surface", theme.chart.surface)
                            ]
                            let chartFgs: [(String, ConfluenceRGB)] = [
                                ("chart.axisText", theme.chart.axisText),
                                ("chart.bullCandle", theme.chart.bullCandle),
                                ("chart.bearCandle", theme.chart.bearCandle),
                                ("chart.entry", theme.chart.entry),
                                ("chart.stopLoss", theme.chart.stopLoss),
                                ("chart.tp1", theme.chart.tp1),
                                ("chart.tp2", theme.chart.tp2),
                                ("chart.trap", theme.chart.trap)
                            ]
                            for (fgName, fgRGB) in chartFgs {
                                for (bgName, bgRGB) in chartBgs {
                                    assertAA(
                                        foreground: fgRGB,
                                        background: bgRGB,
                                        label: "\(ctx): \(fgName)(\(fgRGB.hexString)) on \(bgName)(\(bgRGB.hexString))"
                                    )
                                }
                            }
                        }
                    }
                }
            }
        }

        // 72 combinations × (32 solid + 10 badge/pill + 6 WinRateBadge 14%/surface + 16 chart) = 4,608 verified pairs
        XCTAssertEqual(totalPairsChecked, 4_608)
        XCTAssertGreaterThanOrEqual(
            minimumObservedRatio,
            4.5,
            "Minimum WCAG pair \(minimumPairLabel) was \(minimumObservedRatio)"
        )
    }

    // MARK: - Verified Hex Tokens, Glass Intensity, Color Helpers & Dead Asset Removal

    @MainActor
    func testVerifiedWCAGHexesGlassIntensityAndDeadAssetPurge() {
        let lightStd = DesignTheme.resolve(
            colorScheme: .light,
            pureBlackOLED: false,
            colorBlindSafe: false,
            increaseContrast: true,
            themePreset: .champagneObsidian,
            glassIntensity: .off
        )
        XCTAssertTrue(lightStd.isLight)
        XCTAssertEqual(lightStd.glassIntensity, .off)
        XCTAssertEqual(lightStd.rgb.positive.hexString, "#0B5D2A")
        XCTAssertEqual(lightStd.rgb.negative.hexString, "#A4161A")
        XCTAssertEqual(lightStd.rgb.warning.hexString, "#813A05")
        XCTAssertEqual(lightStd.rgb.neutralAccent.hexString, "#025686")
        XCTAssertEqual(lightStd.rgb.accent.hexString, "#6E4C08")

        let lightCB = DesignTheme.resolve(
            colorScheme: .light,
            pureBlackOLED: false,
            colorBlindSafe: true,
            increaseContrast: true,
            themePreset: .opalLiquidGlass,
            glassIntensity: .subtle
        )
        XCTAssertTrue(lightCB.isColorBlindSafe)
        XCTAssertEqual(lightCB.glassIntensity, .subtle)
        XCTAssertEqual(lightCB.rgb.positive.hexString, "#005585")
        XCTAssertEqual(lightCB.rgb.negative.hexString, "#8C3600")
        XCTAssertEqual(lightCB.rgb.warning.hexString, "#704800")
        XCTAssertEqual(lightCB.chart.background.hexString, "#F4F7FC")
        XCTAssertEqual(lightCB.chart.entry.hexString, "#3A45CC")

        let darkEmeraldHC = DesignTheme.resolve(
            colorScheme: .dark,
            pureBlackOLED: false,
            colorBlindSafe: false,
            increaseContrast: true,
            themePreset: .emeraldDesk,
            glassIntensity: .immersive
        )
        XCTAssertEqual(darkEmeraldHC.glassIntensity, .immersive)
        XCTAssertEqual(darkEmeraldHC.rgb.negative.hexString, "#FB6B82")
        XCTAssertEqual(darkEmeraldHC.rgb.neutralAccent.hexString, "#38BDF8")
        // Verifies Emerald Desk Dark HC tertiaryInk typo (#98BDCE -> #98C2B2) stays fixed
        XCTAssertEqual(darkEmeraldHC.rgb.textTertiary.hexString, "#98C2B2")
        XCTAssertNotEqual(darkEmeraldHC.rgb.textTertiary.hexString, "#98BDCE")

        // Semantic helper mappings
        XCTAssertEqual(darkEmeraldHC.color(for: .long), darkEmeraldHC.positive)
        XCTAssertEqual(darkEmeraldHC.color(for: .short), darkEmeraldHC.negative)
        XCTAssertEqual(darkEmeraldHC.color(for: .neutral), darkEmeraldHC.textSecondary)
        XCTAssertEqual(darkEmeraldHC.color(for: .trending), darkEmeraldHC.positive)
        XCTAssertEqual(darkEmeraldHC.color(for: .meanReverting), darkEmeraldHC.neutralAccent)
        XCTAssertEqual(darkEmeraldHC.color(for: .highVol), darkEmeraldHC.warning)
        XCTAssertEqual(darkEmeraldHC.color(for: .crisis), darkEmeraldHC.negative)

        // OLED pure black canvas & chart background across all presets
        for preset in TerminalThemePreset.allCases {
            let oled = DesignTheme.resolve(colorScheme: .dark, pureBlackOLED: true, themePreset: preset)
            XCTAssertTrue(oled.isPureBlackOLED)
            XCTAssertEqual(oled.rgb.canvas.hexString, "#000000")
            XCTAssertEqual(oled.chart.background.hexString, "#000000")
        }

        // Brand emblem path remains live
        let emblemPath = ConfluenceEmblemShape().path(in: CGRect(x: 0, y: 0, width: 40, height: 40))
        XCTAssertFalse(emblemPath.isEmpty)

        // Purged 3D globe textures must NOT exist in app bundle
        for deadTexture in ["globe_continents_dots", "globe_emissive_glow"] {
            XCTAssertNil(
                Bundle.main.url(forResource: deadTexture, withExtension: "png"),
                "Dead globe texture \(deadTexture).png should not be bundled in Confluence.app"
            )
        }
    }

    // MARK: - WinRateBadgeView Score Honesty & Wilson 95% CI

    @MainActor
    func testWinRateBadgeViewHonestEmptyWilsonCIAndRawScoreLabel() {
        // Raw score label NEVER appends "%"
        let score78 = WinRateBadgeView.rawScoreLabel(78.4)
        XCTAssertEqual(score78, "Score 78/100")
        XCTAssertFalse(score78.contains("%"))
        XCTAssertEqual(WinRateBadgeView.rawScoreLabel(.nan), "Score 0/100")
        XCTAssertEqual(WinRateBadgeView.rawScoreLabel(125.0), "Score 100/100")
        XCTAssertEqual(WinRateBadgeView.rawScoreLabel(-12.0), "Score 0/100")

        // Zero resolved trades -> honest empty display
        let empty = WinRateBadgeView(wins: 0, totalResolved: 0)
        XCTAssertFalse(empty.hasResolvedTrades)
        XCTAssertEqual(empty.formattedWinRateText, "No resolved trades")
        XCTAssertEqual(empty.formattedSampleText, "n=0")
        XCTAssertNil(empty.formattedIntervalText)

        // Resolved sample -> exact Wilson 95% CI + n
        let badge = WinRateBadgeView(wins: 32, totalResolved: 50)
        let expectedCI = WilsonInterval.compute(wins: 32, total: 50)!
        XCTAssertTrue(badge.hasResolvedTrades)
        XCTAssertEqual(badge.formattedWinRateText, "64.0%")
        XCTAssertEqual(badge.formattedSampleText, "n=50")
        XCTAssertEqual(badge.formattedIntervalText, "95% CI \(expectedCI.percentRangeLabel)")
        XCTAssertTrue(badge.accessibilitySummary.contains("64.0 percent"))
        XCTAssertTrue(badge.accessibilitySummary.contains("50 resolved trades"))

        // Fallback Wilson CI computed automatically when caller passes nil for resolvedCount > 0
        let fallback = WinRateBadgeView(winRatePercent: 60.0, resolvedCount: 10, confidenceInterval: nil, compact: true)
        XCTAssertNotNil(fallback.confidenceInterval)
        XCTAssertNotNil(fallback.formattedIntervalText)
        XCTAssertEqual(fallback.formattedSampleText, "n=10")
    }

    // MARK: - TimeDisplayFormatter UTC Date Formatting & Non-Finite Guard

    func testTimeDisplayFormatterDateOnlyAndNonFiniteNowGuard() {
        // 2025-12-16 00:00:00 UTC
        let epoch: TimeInterval = 1_765_843_200
        XCTAssertEqual(TimeDisplayFormatter.formatDate(epoch, useUTCTimeZone: true), "Dec 16, 2025 UTC")
        XCTAssertEqual(TimeDisplayFormatter.formatDate(.nan, useUTCTimeZone: true), "—")

        let given = TimeDisplayFormatter.formatSignalGivenTime(
            barCloseEpochSeconds: epoch,
            nowEpochSeconds: .nan,
            use24Hour: true,
            useUTC: true
        )
        XCTAssertTrue(given.contains("00:00 UTC"))
        XCTAssertTrue(given.contains("(just now)"))
        XCTAssertFalse(given.lowercased().contains("nan"))
    }

    // MARK: - AppSettingsStore Clamping, Legacy Key Tolerance & HTF Hierarchy

    @MainActor
    func testAppSettingsClampsMinConfidenceAndDecodesLegacyRemovedKeys() throws {
        // Strict HTF hierarchy (never inverted 4H HTF on 1D entry)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .d1, configured: .h4), .d1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h4, configured: .h4), .d1)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .h1, configured: .h4), .h4)
        XCTAssertEqual(AppSettingsStore.effectiveHTFTimeframe(for: .m15, configured: .m15), .h1)

        // Legacy persisted JSON with removed arrivalAnimationsEnabled/defaultChartViewMode & sub-70 confidence
        let legacyJSON = Data("""
        {
          "arrivalAnimationsEnabled": false,
          "defaultChartViewMode": "confluence",
          "minimumConfidencePercent": 52.0
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(PersistedSettingsPayload.self, from: legacyJSON)
        XCTAssertEqual(decoded.minimumConfidencePercent, 70.0, accuracy: 1e-6)

        // Setter clamping on isolated UserDefaults suite
        let suiteName = "com.bilal.confluence.test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = AppSettingsStore(defaults: defaults)
        settings.payload.minimumConfidencePercent = 55.0
        XCTAssertEqual(settings.payload.minimumConfidencePercent, 70.0, accuracy: 1e-6)
        XCTAssertGreaterThanOrEqual(settings.buildEngineConfig().minimumConfidencePercent, 70.0)

        settings.payload.minimumConfidencePercent = .nan
        XCTAssertEqual(settings.payload.minimumConfidencePercent, 70.0, accuracy: 1e-6)

        settings.payload.minimumConfidencePercent = 82.0
        XCTAssertEqual(settings.payload.minimumConfidencePercent, 82.0, accuracy: 1e-6)
    }

    @MainActor
    func testAppSettingsStoreNormalizesChartEngineWhenTradingViewOptionIsDisabled() throws {
        // 1. JSON decoding with showTradingViewOption=false normalizes default or explicit tradingViewWeb -> nativeLevels
        let implicitJSON = Data("""
        { "showTradingViewOption": false }
        """.utf8)
        let decodedImplicit = try JSONDecoder().decode(PersistedSettingsPayload.self, from: implicitJSON)
        XCTAssertFalse(decodedImplicit.showTradingViewOption)
        XCTAssertEqual(decodedImplicit.chartEngine, .nativeLevels)

        let explicitJSON = Data("""
        { "showTradingViewOption": false, "chartEngine": "tradingViewWeb" }
        """.utf8)
        let decodedExplicit = try JSONDecoder().decode(PersistedSettingsPayload.self, from: explicitJSON)
        XCTAssertFalse(decodedExplicit.showTradingViewOption)
        XCTAssertEqual(decodedExplicit.chartEngine, .nativeLevels)

        // 2. Legacy UserDefaults upgrade ("candleKit" / "dgCharts" / "swiftTradingView") while showTradingViewOption=false
        for legacyEngine in ["candleKit", "dgCharts", "swiftTradingView"] {
            let suiteName = "com.bilal.confluence.test.chartEngine.\(legacyEngine).\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
            defer { defaults.removePersistentDomain(forName: suiteName) }

            let seed = AppSettingsStore(defaults: defaults)
            seed.payload.showTradingViewOption = false
            // Simulate pre-Sprint-3 UserDefaults engine key present alongside showTradingViewOption == false
            defaults.set(legacyEngine, forKey: ChartEngineOption.appStorageKey)

            let reloaded = AppSettingsStore(defaults: defaults)
            XCTAssertFalse(reloaded.payload.showTradingViewOption)
            XCTAssertEqual(
                reloaded.payload.chartEngine,
                .nativeLevels,
                "Legacy engine '\(legacyEngine)' must normalize to .nativeLevels when showTradingViewOption is false"
            )
        }

        // 3. Runtime mutations maintain invariant
        let runtimeSuite = "com.bilal.confluence.test.chartEngine.runtime.\(UUID().uuidString)"
        let runtimeDefaults = try XCTUnwrap(UserDefaults(suiteName: runtimeSuite))
        defer { runtimeDefaults.removePersistentDomain(forName: runtimeSuite) }

        let store = AppSettingsStore(defaults: runtimeDefaults)
        store.payload.showTradingViewOption = true
        store.payload.chartEngine = .tradingViewWeb
        XCTAssertEqual(store.payload.chartEngine, .tradingViewWeb)

        store.payload.showTradingViewOption = false
        XCTAssertEqual(store.payload.chartEngine, .nativeLevels)

        store.payload.chartEngine = .tradingViewWeb
        XCTAssertEqual(store.payload.chartEngine, .nativeLevels)

        // 4. R1 regression guard: explicit Settings Picker selection of .tradingViewWeb while
        // showTradingViewOption == false must atomically enable showTradingViewOption BEFORE
        // assigning chartEngine so normalizeChartEngineIfNeeded() does not discard the pick.
        store.setChartEngine(.tradingViewWeb)
        XCTAssertTrue(store.payload.showTradingViewOption)
        XCTAssertEqual(store.payload.chartEngine, .tradingViewWeb)
        XCTAssertEqual(
            runtimeDefaults.string(forKey: ChartEngineOption.appStorageKey),
            ChartEngineOption.tradingViewWeb.rawValue
        )

        let reloadedAfterSelect = AppSettingsStore(defaults: runtimeDefaults)
        XCTAssertTrue(reloadedAfterSelect.payload.showTradingViewOption)
        XCTAssertEqual(reloadedAfterSelect.payload.chartEngine, .tradingViewWeb)

        // Turning off via setShowTradingViewOption(false) normalizes back to .nativeLevels
        store.setShowTradingViewOption(false)
        XCTAssertFalse(store.payload.showTradingViewOption)
        XCTAssertEqual(store.payload.chartEngine, .nativeLevels)

        // Selecting .nativeLevels while showTradingViewOption == false leaves toggle off
        store.setChartEngine(.nativeLevels)
        XCTAssertFalse(store.payload.showTradingViewOption)
        XCTAssertEqual(store.payload.chartEngine, .nativeLevels)

        // Re-enabling showTradingViewOption preserves .nativeLevels until user picks .tradingViewWeb
        store.setShowTradingViewOption(true)
        XCTAssertTrue(store.payload.showTradingViewOption)
        XCTAssertEqual(store.payload.chartEngine, .nativeLevels)
    }
}
