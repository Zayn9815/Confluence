import SwiftUI
import UIKit
import SignalEngine

// MARK: - DesignTokens (iOS 27 Native Liquid Glass System)

/// Single source of truth for Confluence's iOS 27 visual system.
///
/// Architecture rules:
/// - **Content Layer stays solid/semantic:** Never apply `.glassEffect()` to list rows,
///   forms, or scrollable data cards. Separate surfaces with tonal contrast (`canvas` →
///   `surface` → `surfaceElevated`).
/// - **Control Layer owns Liquid Glass:** System `TabView`, `NavigationStack`, toolbars,
///   sheets, menus, and `.buttonStyle(.glass)` / `.buttonStyle(.glassProminent)` adopt
///   Liquid Glass automatically. Use `liquidGlassControl(...)` only for bespoke floating
///   controls (pills, chart HUD clusters) when no system control fits.
/// - **Single Brand Accent:** Preset accent (`accent`) is the sole brand accent.
///   Semantic status colors (`positive`, `negative`, `warning`) are reserved strictly
///   for directional/risk meaning and must always pair with an SF Symbol or text label.
public enum DesignTokens {

    // MARK: - 4/8pt Spacing Grid (Compact Terminal Density)

    public enum Spacing {
        /// 4 pt — tight inline icon/label gap.
        public static let xxs: CGFloat = 4
        /// 8 pt — compact stack spacing and chip horizontal padding (strict 4/8pt grid).
        public static let xs: CGFloat = 8
        /// 8 pt — nested element spacing and compact inner padding.
        public static let sm: CGFloat = 8
        /// 12 pt — compact screen margin and card padding (more content on 390pt iPhones).
        public static let md: CGFloat = 12
        /// 16 pt — comfortable section rhythm.
        public static let lg: CGFloat = 16
        /// 20 pt — major group separation.
        public static let xl: CGFloat = 20
        /// 24 pt — empty-state and hero breathing room.
        public static let xxl: CGFloat = 24

        /// 30 pt — sleek visible height for pills, filter chips, and compact action buttons.
        public static let controlVisualHeight: CGFloat = 30
        /// 44 pt — minimum Apple HIG invisible interactive hit target.
        public static let minHitTarget: CGFloat = 44
    }

    // MARK: - Concentric Corner Radii

    /// Concentric curvature tiers tuned for compact iOS 27 cards (`outer = inner + padding`).
    public enum Radius {
        /// 8 pt — compact inline badges and micro-pills inside controls.
        public static let micro: CGFloat = 8
        /// 10 pt — inner controls, metric tiles, and buttons nested inside a compact card.
        public static let control: CGFloat = 10
        /// 12 pt — nested sub-containers, timeframe bars, and floating bars.
        public static let inner: CGFloat = 12
        /// 16 pt — primary content-layer cards.
        public static let card: CGFloat = 16
        /// 24 pt — modal sheets and prominent floating clusters.
        public static let sheet: CGFloat = 24

        /// Computes an exact concentric inner radius (`max(micro, outer - padding)`).
        public static func concentricInner(outer: CGFloat, padding: CGFloat) -> CGFloat {
            max(micro, outer - padding)
        }
    }

    // MARK: - 3-Level Dynamic-Type-Safe Typography (Compact Terminal Scale)

    /// Strict 3-level typographic hierarchy tuned for crisp iPhone terminal density so badges never truncate.
    /// Never hardcode pixel sizes; apply `.monospacedDigit()` on all live numbers.
    public enum Typography {
        // Level 1: Hero / Title
        public static let heroTitle: Font = .headline.weight(.semibold)
        public static let sectionTitle: Font = .subheadline.weight(.semibold)

        // Level 2: Primary Body / Value
        public static let body: Font = .footnote
        public static let primaryLabel: Font = .footnote.weight(.semibold)
        public static let primaryValue: Font = .footnote.weight(.semibold).monospacedDigit()

        // Level 3: Secondary Caption / Label
        public static let secondary: Font = .caption
        public static let caption: Font = .caption2
        public static let compactValue: Font = .caption2.weight(.medium).monospacedDigit()
    }

    // MARK: - Motion

    public enum Motion {
        /// Brisk 0.22s spring for state transitions (always bypassed when Reduce Motion is enabled).
        public static let standard: Animation = .snappy(duration: 0.22)
        /// Crisp 0.18s easeOut for micro-feedback and disclosure toggles.
        public static let quick: Animation = .easeOut(duration: 0.18)
    }
}

// MARK: - Resolved Portable sRGB Token Snapshot (WCAG 2.1 Single Source of Truth)

/// Exact portable sRGB representations backing `DesignTheme`'s SwiftUI `Color` tokens,
/// enabling deterministic WCAG 2.1 contrast verification without duplicating hex tables.
public struct DesignThemeRGB: Sendable, Equatable {
    public let canvas: ConfluenceRGB
    public let surface: ConfluenceRGB
    public let surfaceElevated: ConfluenceRGB
    public let modalSurface: ConfluenceRGB
    public let textPrimary: ConfluenceRGB
    public let textSecondary: ConfluenceRGB
    public let textTertiary: ConfluenceRGB
    public let accent: ConfluenceRGB
    public let onAccent: ConfluenceRGB
    public let positive: ConfluenceRGB
    public let negative: ConfluenceRGB
    public let warning: ConfluenceRGB
    public let neutralAccent: ConfluenceRGB
    public let onStatusFill: ConfluenceRGB

    public init(
        canvas: ConfluenceRGB,
        surface: ConfluenceRGB,
        surfaceElevated: ConfluenceRGB,
        modalSurface: ConfluenceRGB,
        textPrimary: ConfluenceRGB,
        textSecondary: ConfluenceRGB,
        textTertiary: ConfluenceRGB,
        accent: ConfluenceRGB,
        onAccent: ConfluenceRGB,
        positive: ConfluenceRGB,
        negative: ConfluenceRGB,
        warning: ConfluenceRGB,
        neutralAccent: ConfluenceRGB,
        onStatusFill: ConfluenceRGB
    ) {
        self.canvas = canvas
        self.surface = surface
        self.surfaceElevated = surfaceElevated
        self.modalSurface = modalSurface
        self.textPrimary = textPrimary
        self.textSecondary = textSecondary
        self.textTertiary = textTertiary
        self.accent = accent
        self.onAccent = onAccent
        self.positive = positive
        self.negative = negative
        self.warning = warning
        self.neutralAccent = neutralAccent
        self.onStatusFill = onStatusFill
    }
}

// MARK: - DesignTheme (Single Unified System — 6 Theme Worlds × Light/Dark × OLED × Okabe-Ito × High Contrast)

/// Resolved, immutable visual identity for Confluence's Content Layer, Control-Layer glass intensity,
/// chart engine palette, and functional market semantics.
public struct DesignTheme: Sendable, Equatable {

    // Content-Layer Semantic Surfaces (solid, zero fake blur)
    public let canvas: Color
    public let surface: Color
    public let surfaceElevated: Color
    public let modalSurface: Color
    public let hairline: Color

    // Subtle Static Top-Edge Canvas Atmosphere (zero Metal shaders, zero idle GPU cost)
    public let canvasWashPrimary: Color
    public let canvasWashSecondary: Color

    // Card & Border Personality
    public let cardBorder: Color
    public let cardBorderWidth: CGFloat
    public let cardShadow: Color
    public let cardShadowRadius: CGFloat

    // Theme-Specific Concentric Curvature & Header Typography Flavor
    public let cardRadius: CGFloat
    public let innerRadius: CGFloat
    public let controlRadius: CGFloat
    public let headerFontDesign: Font.Design

    // Semantic Inks (WCAG 2.1 AA >= 4.5:1 verified across all presets, Light/Dark, OLED & Increase Contrast)
    public let textPrimary: Color
    public let textSecondary: Color
    public let textTertiary: Color

    // Balanced Brand Accent (resolved per TerminalThemePreset, WCAG 2.1 AA verified on elevated HC surfaces)
    public let accent: Color
    public let accentSubtle: Color
    public let onAccent: Color

    // Functional Market Status (always pair with SF Symbols or explicit text)
    public let positive: Color
    public let negative: Color
    public let warning: Color
    public let neutralAccent: Color
    public let onStatusFill: Color

    // Control-Layer Liquid Glass & Chart Engine Palette
    public let glassIntensity: LiquidGlassIntensity
    public let chart: ConfluenceChartPalette

    // Portable sRGB Tokens (exact backing values for WCAG 2.1 AA contrast tests)
    public let rgb: DesignThemeRGB

    // Metadata
    public let themePreset: TerminalThemePreset
    public let isLight: Bool
    public let isPureBlackOLED: Bool
    public let isColorBlindSafe: Bool
    public let increaseContrast: Bool

    /// Convenience semantic hairline border alias matching Content-Layer divider styling.
    public var border: Color { hairline }

    /// Theme-flavored Level 1 hero title font (Dynamic Type safe).
    public var heroTitleFont: Font {
        .system(.headline, design: headerFontDesign, weight: .semibold)
    }

    /// Theme-flavored Level 1 section title font (Dynamic Type safe).
    public var sectionTitleFont: Font {
        .system(.subheadline, design: headerFontDesign, weight: .semibold)
    }

    /// Semantic market color for directional setups (always pair with SF Symbol or explicit text).
    public func color(for direction: TradeDirection) -> Color {
        switch direction {
        case .long: return positive
        case .short: return negative
        case .neutral: return textSecondary
        }
    }

    /// Semantic market color for macro/volatility regimes (always pair with explicit label).
    public func color(for regime: MarketRegime) -> Color {
        switch regime {
        case .trending: return positive
        case .meanReverting: return neutralAccent
        case .highVol: return warning
        case .crisis: return negative
        }
    }

    /// Semantic market color for signal conviction tiers.
    public func color(for tier: SignalTier) -> Color {
        switch tier {
        case .aPlusInstitutional: return accent
        case .highConviction: return positive
        case .aligned: return accent
        case .trapWarning: return warning
        case .weakFiltered: return textSecondary
        }
    }

    public static func resolve(
        colorScheme: ColorScheme,
        pureBlackOLED: Bool = false,
        colorBlindSafe: Bool = false,
        increaseContrast: Bool = false,
        themePreset: TerminalThemePreset = .champagneObsidian,
        glassIntensity: LiquidGlassIntensity = .standard
    ) -> DesignTheme {
        let isLight = (colorScheme == .light)
        let isOLED = (!isLight && pureBlackOLED)

        // 1. Distinct Color Worlds for BOTH Light & Dark Mode (WCAG 2.1 AA >= 4.5:1 verified)
        let canvasHex: UInt32
        let surfaceHex: UInt32
        let surfaceElevatedHex: UInt32
        let modalSurfaceHex: UInt32
        let chartCanvasHex: UInt32
        let chartSurfaceHex: UInt32
        let textPrimaryHex: UInt32
        let textSecondaryHex: UInt32
        let textTertiaryHex: UInt32
        let accentHex: UInt32
        let canvasWashPrimary: Color
        let canvasWashSecondary: Color

        if isLight {
            switch themePreset {
            case .opalLiquidGlass:
                canvasHex = 0xEBF1FD
                surfaceHex = 0xF9FBFF
                surfaceElevatedHex = increaseContrast ? 0xCEDBF7 : 0xDCE6FB
                modalSurfaceHex = 0xF9FBFF
                chartCanvasHex = 0xF4F7FC
                chartSurfaceHex = 0xF9FBFF
                textPrimaryHex = 0x0B1226
                textSecondaryHex = increaseContrast ? 0x1F2940 : 0x3A4766
                textTertiaryHex = increaseContrast ? 0x2F3B57 : 0x4E5C7A
                accentHex = 0x3A45CC
                canvasWashPrimary = Color(hex: 0xC7D8FF, opacity: 0.55)
                canvasWashSecondary = Color(hex: 0xD8E8FF, opacity: 0.28)
            case .prismAurora:
                canvasHex = 0xEFEBF9
                surfaceHex = 0xFAF8FF
                surfaceElevatedHex = increaseContrast ? 0xD4C8F0 : 0xE2DAF5
                modalSurfaceHex = 0xFAF8FF
                chartCanvasHex = 0xEFEBF9
                chartSurfaceHex = 0xFAF8FF
                textPrimaryHex = 0x130D26
                textSecondaryHex = increaseContrast ? 0x2B2245 : 0x433860
                textTertiaryHex = increaseContrast ? 0x3B2F59 : 0x564A75
                accentHex = 0x6523CE
                canvasWashPrimary = Color(hex: 0xDDD6FE, opacity: 0.58)
                canvasWashSecondary = Color(hex: 0xCFFAFE, opacity: 0.32)
            case .champagneObsidian:
                canvasHex = 0xEFE8DC
                surfaceHex = 0xFAF6EE
                surfaceElevatedHex = increaseContrast ? 0xD8CCB8 : 0xE4DAC9
                modalSurfaceHex = 0xFAF6EE
                chartCanvasHex = 0xEFE8DC
                chartSurfaceHex = 0xFAF6EE
                textPrimaryHex = 0x1C1710
                textSecondaryHex = increaseContrast ? 0x352D22 : 0x4E4436
                textTertiaryHex = increaseContrast ? 0x473D2E : 0x615544
                accentHex = 0x6E4C08
                canvasWashPrimary = Color(hex: 0xE5D2B0, opacity: 0.50)
                canvasWashSecondary = Color(hex: 0xEFE0C6, opacity: 0.25)
            case .emeraldDesk:
                canvasHex = 0xE5F2EC
                surfaceHex = 0xF4FAF7
                surfaceElevatedHex = increaseContrast ? 0xC2DFD2 : 0xD4E8DF
                modalSurfaceHex = 0xF4FAF7
                chartCanvasHex = 0xE5F2EC
                chartSurfaceHex = 0xF4FAF7
                textPrimaryHex = 0x091F18
                textSecondaryHex = increaseContrast ? 0x1E3A30 : 0x2F5246
                textTertiaryHex = increaseContrast ? 0x2B4C40 : 0x3E6658
                accentHex = 0x04684B
                canvasWashPrimary = Color(hex: 0xBBE6D4, opacity: 0.50)
                canvasWashSecondary = Color(hex: 0xD1F0E3, opacity: 0.25)
            case .midnightCobalt:
                canvasHex = 0xE6EEF8
                surfaceHex = 0xF5F9FE
                surfaceElevatedHex = increaseContrast ? 0xC3D6EE : 0xD5E3F4
                modalSurfaceHex = 0xF5F9FE
                chartCanvasHex = 0xE6EEF8
                chartSurfaceHex = 0xF5F9FE
                textPrimaryHex = 0x0A162B
                textSecondaryHex = increaseContrast ? 0x1E3250 : 0x354B6B
                textTertiaryHex = increaseContrast ? 0x2F4668 : 0x486082
                accentHex = 0x1A47C7
                canvasWashPrimary = Color(hex: 0xBFDBFE, opacity: 0.52)
                canvasWashSecondary = Color(hex: 0xDBEAFE, opacity: 0.26)
            case .ivoryInstitutional:
                canvasHex = 0xEFE9DC
                surfaceHex = 0xFBF8F1
                surfaceElevatedHex = increaseContrast ? 0xD9CEBA : 0xE5DCCB
                modalSurfaceHex = 0xFBF8F1
                chartCanvasHex = 0xF5F2EB
                chartSurfaceHex = 0xFBF8F1
                textPrimaryHex = 0x1E1912
                textSecondaryHex = increaseContrast ? 0x362E23 : 0x4F4537
                textTertiaryHex = increaseContrast ? 0x483E30 : 0x625645
                accentHex = 0x6F4A0B
                canvasWashPrimary = Color(hex: 0xE6D8BC, opacity: 0.48)
                canvasWashSecondary = Color(hex: 0xF0E6D2, opacity: 0.24)
            }
        } else {
            switch themePreset {
            case .opalLiquidGlass:
                canvasHex = isOLED ? 0x000000 : 0x070B18
                surfaceHex = isOLED ? 0x0E1220 : 0x121A32
                surfaceElevatedHex = isOLED ? 0x182038 : 0x1D284A
                modalSurfaceHex = isOLED ? 0x090C16 : 0x0E1529
                chartCanvasHex = isOLED ? 0x000000 : 0x070B18
                chartSurfaceHex = surfaceHex
                textPrimaryHex = 0xF8FAFC
                textSecondaryHex = increaseContrast ? 0xD2DCEF : 0xBAC6DC
                textTertiaryHex = increaseContrast ? 0xA9B8D4 : 0x8E9DB8
                accentHex = 0x818CF8
                canvasWashPrimary = Color(hex: 0x6366F1, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x3B82F6, opacity: 0.08)
            case .prismAurora:
                canvasHex = isOLED ? 0x000000 : 0x060812
                surfaceHex = isOLED ? 0x0F1020 : 0x121428
                surfaceElevatedHex = isOLED ? 0x1A1D36 : 0x1E2140
                modalSurfaceHex = isOLED ? 0x090A16 : 0x0D0F20
                chartCanvasHex = isOLED ? 0x000000 : 0x060812
                chartSurfaceHex = surfaceHex
                textPrimaryHex = 0xF8FAFC
                textSecondaryHex = increaseContrast ? 0xD2DAEF : 0xBAC4DC
                textTertiaryHex = increaseContrast ? 0xA8B4D4 : 0x8E9AB8
                accentHex = 0x38BDF8
                canvasWashPrimary = Color(hex: 0x7C3AED, opacity: 0.20)
                canvasWashSecondary = Color(hex: 0x06B6D4, opacity: 0.10)
            case .champagneObsidian:
                canvasHex = isOLED ? 0x000000 : 0x070605
                surfaceHex = isOLED ? 0x110F0C : 0x14120F
                surfaceElevatedHex = isOLED ? 0x1D1914 : 0x211D17
                modalSurfaceHex = isOLED ? 0x0B0907 : 0x0F0D0B
                chartCanvasHex = isOLED ? 0x000000 : 0x040507
                chartSurfaceHex = isOLED ? 0x110F0C : 0x0B0E14
                textPrimaryHex = 0xFAF7F0
                textSecondaryHex = increaseContrast ? 0xDDD6C9 : 0xC6BEB0
                textTertiaryHex = increaseContrast ? 0xB8B0A0 : 0x9E9587
                accentHex = 0xE6BE68
                canvasWashPrimary = Color(hex: 0xB88A2E, opacity: 0.16)
                canvasWashSecondary = Color(hex: 0xE6BE68, opacity: 0.06)
            case .emeraldDesk:
                canvasHex = isOLED ? 0x000000 : 0x04100C
                surfaceHex = isOLED ? 0x0A1913 : 0x0C1F18
                surfaceElevatedHex = isOLED ? 0x112920 : 0x143026
                modalSurfaceHex = isOLED ? 0x06120E : 0x081813
                chartCanvasHex = isOLED ? 0x000000 : 0x04100C
                chartSurfaceHex = surfaceHex
                textPrimaryHex = 0xF0FDF8
                textSecondaryHex = increaseContrast ? 0xC4DFD5 : 0xA8C8BC
                textTertiaryHex = increaseContrast ? 0x98C2B2 : 0x7FA697
                accentHex = 0x34D399
                canvasWashPrimary = Color(hex: 0x059669, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x10B981, opacity: 0.07)
            case .midnightCobalt:
                canvasHex = isOLED ? 0x000000 : 0x050C1B
                surfaceHex = isOLED ? 0x0B162C : 0x0E1C36
                surfaceElevatedHex = isOLED ? 0x132444 : 0x182C50
                modalSurfaceHex = isOLED ? 0x071022 : 0x0A152A
                chartCanvasHex = isOLED ? 0x000000 : 0x050C1B
                chartSurfaceHex = surfaceHex
                textPrimaryHex = 0xF4F8FF
                textSecondaryHex = increaseContrast ? 0xCAD9F0 : 0xB3C5E0
                textTertiaryHex = increaseContrast ? 0xA2B6D6 : 0x889FC0
                accentHex = 0x60A5FA
                canvasWashPrimary = Color(hex: 0x2563EB, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x3B82F6, opacity: 0.08)
            case .ivoryInstitutional:
                canvasHex = isOLED ? 0x000000 : 0x12100C
                surfaceHex = isOLED ? 0x181510 : 0x1E1A14
                surfaceElevatedHex = isOLED ? 0x241F18 : 0x2C261D
                modalSurfaceHex = isOLED ? 0x100E0A : 0x181510
                chartCanvasHex = isOLED ? 0x000000 : 0x12100C
                chartSurfaceHex = surfaceHex
                textPrimaryHex = 0xFAF6EE
                textSecondaryHex = increaseContrast ? 0xE0D8C9 : 0xC9C0B0
                textTertiaryHex = increaseContrast ? 0xBDB3A0 : 0xA39886
                accentHex = 0xE2B86B
                canvasWashPrimary = Color(hex: 0x926829, opacity: 0.16)
                canvasWashSecondary = Color(hex: 0xD4A857, opacity: 0.06)
            }
        }

        // 2. Functional Market Status & Neutral Accents (increaseContrast-verified >= 4.89:1 WCAG 2.1 AA)
        let positiveHex: UInt32 = colorBlindSafe
            ? (isLight ? 0x005585 : 0x56B4E9)
            : (isLight ? 0x0B5D2A : 0x10B981)
        let negativeHex: UInt32 = colorBlindSafe
            ? (isLight ? 0x8C3600 : 0xFB923C)
            : (isLight ? 0xA4161A : 0xFB6B82)
        let warningHex: UInt32 = colorBlindSafe
            ? (isLight ? 0x704800 : 0xE69F00)
            : (isLight ? 0x813A05 : 0xF5B942)
        let neutralAccentHex: UInt32 = isLight ? 0x025686 : 0x38BDF8
        let onFillHex: UInt32 = isLight ? 0xFFFFFF : 0x06080D
        let tp2Hex: UInt32 = colorBlindSafe
            ? (isLight ? 0x025686 : 0x38BDF8)
            : (isLight ? 0x04684B : 0x34D399)

        let rgb = DesignThemeRGB(
            canvas: ConfluenceRGB(hex: canvasHex),
            surface: ConfluenceRGB(hex: surfaceHex),
            surfaceElevated: ConfluenceRGB(hex: surfaceElevatedHex),
            modalSurface: ConfluenceRGB(hex: modalSurfaceHex),
            textPrimary: ConfluenceRGB(hex: textPrimaryHex),
            textSecondary: ConfluenceRGB(hex: textSecondaryHex),
            textTertiary: ConfluenceRGB(hex: textTertiaryHex),
            accent: ConfluenceRGB(hex: accentHex),
            onAccent: ConfluenceRGB(hex: onFillHex),
            positive: ConfluenceRGB(hex: positiveHex),
            negative: ConfluenceRGB(hex: negativeHex),
            warning: ConfluenceRGB(hex: warningHex),
            neutralAccent: ConfluenceRGB(hex: neutralAccentHex),
            onStatusFill: ConfluenceRGB(hex: onFillHex)
        )

        let accent = rgb.accent.color

        // 3. Geometry, Header Font Design & Card/Border Personality per Theme
        let cardRadius: CGFloat
        let innerRadius: CGFloat
        let controlRadius: CGFloat
        let headerFontDesign: Font.Design
        let cardBorder: Color
        let cardBorderWidth: CGFloat
        let cardShadow: Color
        let cardShadowRadius: CGFloat

        switch themePreset {
        case .opalLiquidGlass:
            cardRadius = 20
            innerRadius = 14
            controlRadius = 12
            headerFontDesign = .rounded
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.28 : 0.14) : accent.opacity(increaseContrast ? 0.34 : 0.18)
            cardBorderWidth = increaseContrast ? 1.0 : 0.65
            cardShadow = isLight ? Color(hex: 0x3B4B75, opacity: 0.08) : Color.black.opacity(0.22)
            cardShadowRadius = isLight ? 8 : 6
        case .prismAurora:
            cardRadius = 18
            innerRadius = 12
            controlRadius = 10
            headerFontDesign = .default
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.30 : 0.16) : accent.opacity(increaseContrast ? 0.36 : 0.22)
            cardBorderWidth = increaseContrast ? 1.0 : 0.75
            cardShadow = isLight ? Color(hex: 0x4C1D95, opacity: 0.06) : Color.clear
            cardShadowRadius = isLight ? 6 : 0
        case .champagneObsidian:
            cardRadius = 16
            innerRadius = 12
            controlRadius = 10
            headerFontDesign = .serif
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.30 : 0.16) : accent.opacity(increaseContrast ? 0.34 : 0.18)
            cardBorderWidth = increaseContrast ? 1.0 : 0.65
            cardShadow = isLight ? Color(hex: 0x4A3B22, opacity: 0.07) : Color.clear
            cardShadowRadius = isLight ? 7 : 0
        case .emeraldDesk:
            // Sharp tactical quant terminal
            cardRadius = 10
            innerRadius = 8
            controlRadius = 8
            headerFontDesign = .monospaced
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.38 : 0.24) : accent.opacity(increaseContrast ? 0.42 : 0.24)
            cardBorderWidth = increaseContrast ? 1.25 : 1.0
            cardShadow = .clear
            cardShadowRadius = 0
        case .midnightCobalt:
            // Crisp institutional precision
            cardRadius = 12
            innerRadius = 10
            controlRadius = 8
            headerFontDesign = .default
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.30 : 0.16) : accent.opacity(increaseContrast ? 0.36 : 0.20)
            cardBorderWidth = increaseContrast ? 1.0 : 0.75
            cardShadow = isLight ? Color(hex: 0x1E3A8A, opacity: 0.05) : Color.clear
            cardShadowRadius = isLight ? 5 : 0
        case .ivoryInstitutional:
            // Warm editorial print
            cardRadius = 14
            innerRadius = 10
            controlRadius = 8
            headerFontDesign = .serif
            cardBorder = isLight ? Color(hex: 0x5C4F3D, opacity: increaseContrast ? 0.28 : 0.13) : Color(hex: 0xE2B86B, opacity: increaseContrast ? 0.30 : 0.15)
            cardBorderWidth = increaseContrast ? 1.0 : 0.6
            cardShadow = isLight ? Color(hex: 0x4A3C28, opacity: 0.08) : Color.clear
            cardShadowRadius = isLight ? 8 : 0
        }

        let hairline: Color = isLight
            ? Color.black.opacity(increaseContrast ? 0.20 : 0.08)
            : Color.white.opacity(increaseContrast ? 0.24 : 0.10)

        let accentSubtle = accent.opacity(isLight ? 0.12 : 0.16)

        // 4. Unified Chart Engine Palette (WCAG 2.1 AA aligned with Light/Dark/OLED/Okabe-Ito)
        let chart = ConfluenceChartPalette(
            background: ConfluenceRGB(hex: chartCanvasHex),
            surface: ConfluenceRGB(hex: chartSurfaceHex),
            grid: ConfluenceRGB(hex: isLight ? 0xCBD5E1 : 0x2A3244, alpha: isLight ? 0.55 : 0.35),
            axisText: rgb.textSecondary,
            border: ConfluenceRGB(hex: isLight ? 0x94A3B8 : 0x334155, alpha: isLight ? 0.45 : 0.35),
            bullCandle: rgb.positive,
            bearCandle: rgb.negative,
            entry: rgb.accent,
            stopLoss: rgb.negative,
            tp1: rgb.positive,
            tp2: ConfluenceRGB(hex: tp2Hex),
            trap: rgb.warning,
            ema20: ConfluenceRGB(hex: isLight ? 0x2563EB : 0x94A3B8, alpha: 0.75),
            ema50: ConfluenceRGB(hex: isLight ? 0x7C3AED : 0xE6BE68, alpha: 0.65),
            ema200: rgb.neutralAccent.withAlpha(0.55),
            equilibrium: rgb.textTertiary.withAlpha(0.75)
        )

        return DesignTheme(
            canvas: rgb.canvas.color,
            surface: rgb.surface.color,
            surfaceElevated: rgb.surfaceElevated.color,
            modalSurface: rgb.modalSurface.color,
            hairline: hairline,
            canvasWashPrimary: canvasWashPrimary,
            canvasWashSecondary: canvasWashSecondary,
            cardBorder: cardBorder,
            cardBorderWidth: cardBorderWidth,
            cardShadow: cardShadow,
            cardShadowRadius: cardShadowRadius,
            cardRadius: cardRadius,
            innerRadius: innerRadius,
            controlRadius: controlRadius,
            headerFontDesign: headerFontDesign,
            textPrimary: rgb.textPrimary.color,
            textSecondary: rgb.textSecondary.color,
            textTertiary: rgb.textTertiary.color,
            accent: accent,
            accentSubtle: accentSubtle,
            onAccent: rgb.onAccent.color,
            positive: rgb.positive.color,
            negative: rgb.negative.color,
            warning: rgb.warning.color,
            neutralAccent: rgb.neutralAccent.color,
            onStatusFill: rgb.onStatusFill.color,
            glassIntensity: glassIntensity,
            chart: chart,
            rgb: rgb,
            themePreset: themePreset,
            isLight: isLight,
            isPureBlackOLED: isOLED,
            isColorBlindSafe: colorBlindSafe,
            increaseContrast: increaseContrast
        )
    }
}

// MARK: - SwiftUI Environment Integration

private struct DesignThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: DesignTheme = .resolve(colorScheme: .dark)
}

public extension EnvironmentValues {
    var designTheme: DesignTheme {
        get { self[DesignThemeEnvironmentKey.self] }
        set { self[DesignThemeEnvironmentKey.self] = newValue }
    }
}

// MARK: - Layer 1: Content-Layer Surface & Static Canvas Atmosphere Modifiers (Zero Glass, Zero Metal Shaders)

public struct ContentCardSurfaceModifier: ViewModifier {
    @Environment(\.designTheme) private var theme

    let elevated: Bool
    let cornerRadius: CGFloat

    public init(elevated: Bool = false, cornerRadius: CGFloat = DesignTokens.Radius.card) {
        self.elevated = elevated
        self.cornerRadius = cornerRadius
    }

    private var resolvedRadius: CGFloat {
        if cornerRadius == DesignTokens.Radius.card { return theme.cardRadius }
        if cornerRadius == DesignTokens.Radius.inner { return theme.innerRadius }
        if cornerRadius == DesignTokens.Radius.control { return theme.controlRadius }
        return cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        content
            .background(elevated ? theme.surfaceElevated : theme.surface, in: shape)
            .overlay(shape.strokeBorder(theme.cardBorder, lineWidth: theme.cardBorderWidth))
            .shadow(
                color: elevated ? .clear : theme.cardShadow,
                radius: elevated ? 0 : theme.cardShadowRadius,
                x: 0,
                y: elevated ? 0 : 3
            )
    }
}

/// Lightweight static top-edge tonal canvas wash tuned per theme (zero Metal shaders, zero idle GPU drain).
/// Collapses cleanly to solid `theme.canvas` when Reduce Transparency or OLED Pure Black is active.
public struct ThemedCanvasBackgroundModifier: ViewModifier {
    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public func body(content: Content) -> some View {
        content.background {
            ZStack(alignment: .top) {
                theme.canvas
                if !reduceTransparency && !theme.isPureBlackOLED {
                    LinearGradient(
                        stops: [
                            .init(color: theme.canvasWashPrimary, location: 0.0),
                            .init(color: theme.canvasWashSecondary, location: 0.45),
                            .init(color: .clear, location: 1.0)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 260)
                    .allowsHitTesting(false)
                }
            }
            .ignoresSafeArea()
        }
    }
}

// MARK: - Layer 2: Control-Layer Native Liquid Glass Modifier

/// Variant selector for bespoke floating controls when no system Liquid Glass component fits.
public enum LiquidGlassControlVariant: Sendable {
    /// Default Liquid Glass for floating pills, HUDs, and tool clusters.
    case regular
    /// Clear Liquid Glass — use ONLY over visually rich charts/media where background provides contrast.
    case clear
}

/// Applies native iOS 26/27 `.glassEffect(_:in:)` strictly to Control-Layer elements,
/// honoring both `accessibilityReduceTransparency` and `theme.glassIntensity` (`.off` renders
/// opaque `theme.surfaceElevated` with `theme.border` and zero blur), while falling back cleanly
/// to system materials on iOS 17–25.
///
/// Modifier order rule: apply typography, padding, and frame modifiers BEFORE calling
/// `.liquidGlassControl(...)`. Never apply an opaque fill before `.glassEffect(...)`.
public struct LiquidGlassControlModifier<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.designTheme) private var theme

    let variant: LiquidGlassControlVariant
    let shape: S
    let interactive: Bool
    let tint: Color?

    public init(
        variant: LiquidGlassControlVariant = .regular,
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil
    ) {
        self.variant = variant
        self.shape = shape
        self.interactive = interactive
        self.tint = tint
    }

    public func body(content: Content) -> some View {
        if reduceTransparency || theme.glassIntensity == .off {
            content
                .background(theme.surfaceElevated, in: shape)
                .overlay(
                    shape.strokeBorder(
                        theme.border,
                        lineWidth: theme.increaseContrast ? 1.0 : 0.75
                    )
                )
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                nativeGlassBody(content)
            } else {
                legacyMaterialBody(content)
            }
            #else
            legacyMaterialBody(content)
            #endif
        }
    }

    #if compiler(>=6.2)
    @available(iOS 26.0, *)
    private var resolvedNativeGlassVariant: LiquidGlassControlVariant {
        switch theme.glassIntensity {
        case .off, .subtle:
            return .regular
        case .standard, .immersive:
            return variant
        }
    }

    @available(iOS 26.0, *)
    private var resolvedNativeGlassTint: Color? {
        switch theme.glassIntensity {
        case .off:
            return nil
        case .subtle:
            if let tint {
                return tint.opacity(0.24)
            }
            return theme.surface.opacity(theme.isLight ? 0.34 : 0.30)
        case .standard:
            return tint?.opacity(0.18)
        case .immersive:
            if let tint {
                return tint.opacity(0.10)
            }
            return theme.accent.opacity(theme.isLight ? 0.06 : 0.08)
        }
    }

    @available(iOS 26.0, *)
    @ViewBuilder
    private func nativeGlassBody(_ content: Content) -> some View {
        switch (resolvedNativeGlassVariant, interactive, resolvedNativeGlassTint) {
        case (.regular, false, .none):
            content.glassEffect(.regular, in: shape)
        case (.regular, true, .none):
            content.glassEffect(.regular.interactive(), in: shape)
        case (.regular, false, .some(let tintColor)):
            content.glassEffect(.regular.tint(tintColor), in: shape)
        case (.regular, true, .some(let tintColor)):
            content.glassEffect(.regular.tint(tintColor).interactive(), in: shape)
        case (.clear, false, .none):
            content.glassEffect(.clear, in: shape)
        case (.clear, true, .none):
            content.glassEffect(.clear.interactive(), in: shape)
        case (.clear, false, .some(let tintColor)):
            content.glassEffect(.clear.tint(tintColor), in: shape)
        case (.clear, true, .some(let tintColor)):
            content.glassEffect(.clear.tint(tintColor).interactive(), in: shape)
        }
    }
    #endif

    @ViewBuilder
    private func legacyMaterialBody(_ content: Content) -> some View {
        switch theme.glassIntensity {
        case .off:
            content
                .background(theme.surfaceElevated, in: shape)
                .overlay(shape.strokeBorder(theme.border, lineWidth: 0.75))
        case .subtle:
            content
                .background(.regularMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(0.14))
                            .allowsHitTesting(false)
                    }
                }
                .overlay(shape.strokeBorder(theme.border, lineWidth: 0.6))
        case .standard:
            content
                .background(.thinMaterial, in: shape)
                .overlay {
                    if let tint {
                        shape.fill(tint.opacity(0.12))
                            .allowsHitTesting(false)
                    }
                }
                .overlay(shape.strokeBorder(theme.border, lineWidth: 0.5))
        case .immersive:
            content
                .background(.ultraThinMaterial, in: shape)
                .overlay {
                    shape.fill((tint ?? theme.accent).opacity(0.09))
                        .allowsHitTesting(false)
                }
                .overlay(shape.strokeBorder(theme.cardBorder, lineWidth: 0.5))
        }
    }
}

// MARK: - View Conveniences

public extension View {
    /// Solid semantic Content-Layer card surface (zero glass, theme-adapted concentric corners & border personality).
    func contentCardSurface(
        elevated: Bool = false,
        cornerRadius: CGFloat = DesignTokens.Radius.card
    ) -> some View {
        modifier(ContentCardSurfaceModifier(elevated: elevated, cornerRadius: cornerRadius))
    }

    /// Lightweight static top-edge tonal canvas wash tuned per theme (collapses to solid canvas on OLED / Reduce Transparency).
    func themedCanvasBackground() -> some View {
        modifier(ThemedCanvasBackgroundModifier())
    }

    /// Native Liquid Glass surface strictly for Control-Layer floating pills and HUDs.
    /// Apply typography, padding, and frame modifiers BEFORE this modifier.
    func liquidGlassControl<S: InsettableShape>(
        _ variant: LiquidGlassControlVariant = .regular,
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(LiquidGlassControlModifier(variant: variant, in: shape, interactive: interactive, tint: tint))
    }

    /// Native Liquid Glass capsule surface for floating pills and compact controls.
    /// Apply typography, padding, and frame modifiers BEFORE this modifier.
    func liquidGlassControl(
        _ variant: LiquidGlassControlVariant = .regular,
        interactive: Bool = false,
        tint: Color? = nil
    ) -> some View {
        modifier(LiquidGlassControlModifier(variant: variant, in: Capsule(), interactive: interactive, tint: tint))
    }

    /// Enables iOS 26/27 native tab bar minimization on scroll when available.
    @ViewBuilder
    func nativeTabBarMinimizeOnScroll() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            self
        }
        #else
        self
        #endif
    }

    /// Enforces Apple HIG 44x44pt minimum hit target without visually inflating compact icons.
    func minimumHitTarget() -> some View {
        self
            .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
    }

    /// Renders a slim 30pt visible capsule pill while preserving an invisible 44pt HIG tap target.
    func compactPillChrome(
        fill: Color,
        horizontalPadding: CGFloat = DesignTokens.Spacing.md
    ) -> some View {
        self
            .padding(.horizontal, horizontalPadding)
            .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
            .background(fill, in: Capsule())
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
    }

    /// Renders a slim 30pt visible rounded button while preserving an invisible 44pt HIG tap target.
    func compactButtonChrome(
        fill: Color,
        cornerRadius: CGFloat = DesignTokens.Radius.control,
        expandWidth: Bool = false
    ) -> some View {
        self
            .frame(maxWidth: expandWidth ? .infinity : nil, minHeight: DesignTokens.Spacing.controlVisualHeight)
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .frame(maxWidth: expandWidth ? .infinity : nil, minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
    }
}
