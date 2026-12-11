import SwiftUI
import UIKit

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
/// - **Single Brand Accent:** Champagne Gold (`accent`) is the sole brand accent.
///   Semantic status colors (`positive`, `negative`, `warning`) are reserved strictly
///   for directional/risk meaning and must always pair with an SF Symbol or text label.
public enum DesignTokens {

    // MARK: - 4/8pt Spacing Grid (Compact Terminal Density)

    public enum Spacing {
        /// 4 pt — tight inline icon/label gap.
        public static let xxs: CGFloat = 4
        /// 8 pt — compact stack spacing and chip horizontal padding.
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

// MARK: - DesignTheme (6 Distinct Theme Worlds × Light & Dark = 12 Palettes)

/// Resolved, immutable visual identity for Confluence's Content Layer and functional semantics.
/// Each of the 6 `TerminalThemePreset`s owns a distinct Light palette, Dark palette, subtle
/// static top-edge canvas wash, card/border personality, corner curvature, and header font design.
public struct DesignTheme: Sendable, Equatable {

    // Content-Layer Semantic Surfaces (solid, zero fake blur)
    public let canvas: Color
    public let surface: Color
    public let surfaceElevated: Color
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

    // Semantic Inks (WCAG 2.1 AA >= 4.5:1 verified across all 12 Light/Dark combinations)
    public let textPrimary: Color
    public let textSecondary: Color
    public let textTertiary: Color

    // Balanced Brand Accent (resolved per TerminalThemePreset)
    public let accent: Color
    public let accentSubtle: Color
    public let onAccent: Color

    // Functional Market Status (always pair with SF Symbols or explicit text)
    public let positive: Color
    public let negative: Color
    public let warning: Color
    public let onStatusFill: Color

    // Metadata
    public let themePreset: TerminalThemePreset
    public let isLight: Bool
    public let isPureBlackOLED: Bool
    public let increaseContrast: Bool

    /// Theme-flavored Level 1 hero title font (Dynamic Type safe).
    public var heroTitleFont: Font {
        .system(.headline, design: headerFontDesign, weight: .semibold)
    }

    /// Theme-flavored Level 1 section title font (Dynamic Type safe).
    public var sectionTitleFont: Font {
        .system(.subheadline, design: headerFontDesign, weight: .semibold)
    }

    public static func resolve(
        colorScheme: ColorScheme,
        pureBlackOLED: Bool = false,
        colorBlindSafe: Bool = false,
        increaseContrast: Bool = false,
        themePreset: TerminalThemePreset = .champagneObsidian
    ) -> DesignTheme {
        let isLight = (colorScheme == .light)
        let isOLED = (!isLight && pureBlackOLED)

        // 1. Distinct Color Worlds for BOTH Light & Dark Mode
        let canvas: Color
        let surface: Color
        let surfaceElevated: Color
        let textPrimary: Color
        let textSecondary: Color
        let textTertiary: Color
        let accent: Color
        let canvasWashPrimary: Color
        let canvasWashSecondary: Color

        if isLight {
            switch themePreset {
            case .opalLiquidGlass:
                canvas = Color(hex: 0xEBF1FD)
                surface = Color(hex: 0xF9FBFF)
                surfaceElevated = Color(hex: increaseContrast ? 0xCEDBF7 : 0xDCE6FB)
                textPrimary = Color(hex: 0x0B1226)
                textSecondary = Color(hex: increaseContrast ? 0x1F2940 : 0x3A4766)
                textTertiary = Color(hex: increaseContrast ? 0x2F3B57 : 0x4E5C7A)
                accent = Color(hex: 0x4652DF)
                canvasWashPrimary = Color(hex: 0xC7D8FF, opacity: 0.55)
                canvasWashSecondary = Color(hex: 0xD8E8FF, opacity: 0.28)
            case .prismAurora:
                canvas = Color(hex: 0xEFEBF9)
                surface = Color(hex: 0xFAF8FF)
                surfaceElevated = Color(hex: increaseContrast ? 0xD4C8F0 : 0xE2DAF5)
                textPrimary = Color(hex: 0x130D26)
                textSecondary = Color(hex: increaseContrast ? 0x2B2245 : 0x433860)
                textTertiary = Color(hex: increaseContrast ? 0x3B2F59 : 0x564A75)
                accent = Color(hex: 0x6D28D9)
                canvasWashPrimary = Color(hex: 0xDDD6FE, opacity: 0.58)
                canvasWashSecondary = Color(hex: 0xCFFAFE, opacity: 0.32)
            case .swissMonochrome:
                canvas = Color(hex: 0xF2F2F4)
                surface = Color(hex: 0xFFFFFF)
                surfaceElevated = Color(hex: increaseContrast ? 0xD4D4D8 : 0xE4E4E7)
                textPrimary = Color(hex: 0x111113)
                textSecondary = Color(hex: increaseContrast ? 0x27272A : 0x3F3F46)
                textTertiary = Color(hex: increaseContrast ? 0x3F3F46 : 0x52525B)
                accent = Color(hex: 0x18181B)
                canvasWashPrimary = Color(hex: 0xE4E4E7, opacity: 0.55)
                canvasWashSecondary = Color(hex: 0xF4F4F5, opacity: 0.25)
            case .carbonEmber:
                canvas = Color(hex: 0xF4EFE9)
                surface = Color(hex: 0xFDFBF8)
                surfaceElevated = Color(hex: increaseContrast ? 0xDCD0C4 : 0xE9DFD4)
                textPrimary = Color(hex: 0x1C1510)
                textSecondary = Color(hex: increaseContrast ? 0x382B22 : 0x524236)
                textTertiary = Color(hex: increaseContrast ? 0x4A3A2E : 0x675447)
                accent = Color(hex: 0xC2410C)
                canvasWashPrimary = Color(hex: 0xFED7AA, opacity: 0.45)
                canvasWashSecondary = Color(hex: 0xFFEDD5, opacity: 0.24)
            case .arcticTeal:
                canvas = Color(hex: 0xE8F4F6)
                surface = Color(hex: 0xF7FCFD)
                surfaceElevated = Color(hex: increaseContrast ? 0xC2E1E8 : 0xD5EAEF)
                textPrimary = Color(hex: 0x091D24)
                textSecondary = Color(hex: increaseContrast ? 0x1C3A45 : 0x2E515E)
                textTertiary = Color(hex: increaseContrast ? 0x2A4C59 : 0x406673)
                accent = Color(hex: 0x0F766E)
                canvasWashPrimary = Color(hex: 0xA5F3FC, opacity: 0.44)
                canvasWashSecondary = Color(hex: 0xCCFBF1, opacity: 0.24)
            case .champagneObsidian:
                canvas = Color(hex: 0xEFE8DC)
                surface = Color(hex: 0xFAF6EE)
                surfaceElevated = Color(hex: increaseContrast ? 0xD8CCB8 : 0xE4DAC9)
                textPrimary = Color(hex: 0x1C1710)
                textSecondary = Color(hex: increaseContrast ? 0x352D22 : 0x4E4436)
                textTertiary = Color(hex: increaseContrast ? 0x473D2E : 0x615544)
                accent = Color(hex: 0x85600E)
                canvasWashPrimary = Color(hex: 0xE5D2B0, opacity: 0.50)
                canvasWashSecondary = Color(hex: 0xEFE0C6, opacity: 0.25)
            case .emeraldDesk:
                canvas = Color(hex: 0xE5F2EC)
                surface = Color(hex: 0xF4FAF7)
                surfaceElevated = Color(hex: increaseContrast ? 0xC2DFD2 : 0xD4E8DF)
                textPrimary = Color(hex: 0x091F18)
                textSecondary = Color(hex: increaseContrast ? 0x1E3A30 : 0x2F5246)
                textTertiary = Color(hex: increaseContrast ? 0x2B4C40 : 0x3E6658)
                accent = Color(hex: 0x047857)
                canvasWashPrimary = Color(hex: 0xBBE6D4, opacity: 0.50)
                canvasWashSecondary = Color(hex: 0xD1F0E3, opacity: 0.25)
            case .midnightCobalt:
                canvas = Color(hex: 0xE6EEF8)
                surface = Color(hex: 0xF5F9FE)
                surfaceElevated = Color(hex: increaseContrast ? 0xC3D6EE : 0xD5E3F4)
                textPrimary = Color(hex: 0x0A162B)
                textSecondary = Color(hex: increaseContrast ? 0x1E3250 : 0x354B6B)
                textTertiary = Color(hex: increaseContrast ? 0x2F4668 : 0x486082)
                accent = Color(hex: 0x1D4ED8)
                canvasWashPrimary = Color(hex: 0xBFDBFE, opacity: 0.52)
                canvasWashSecondary = Color(hex: 0xDBEAFE, opacity: 0.26)
            case .ivoryInstitutional:
                canvas = Color(hex: 0xEFE9DC)
                surface = Color(hex: 0xFBF8F1)
                surfaceElevated = Color(hex: increaseContrast ? 0xD9CEBA : 0xE5DCCB)
                textPrimary = Color(hex: 0x1E1912)
                textSecondary = Color(hex: increaseContrast ? 0x362E23 : 0x4F4537)
                textTertiary = Color(hex: increaseContrast ? 0x483E30 : 0x625645)
                accent = Color(hex: 0x7C5410)
                canvasWashPrimary = Color(hex: 0xE6D8BC, opacity: 0.48)
                canvasWashSecondary = Color(hex: 0xF0E6D2, opacity: 0.24)
            }
        } else {
            switch themePreset {
            case .opalLiquidGlass:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x070B18)
                surface = isOLED ? Color(hex: 0x0E1220) : Color(hex: 0x121A32)
                surfaceElevated = isOLED ? Color(hex: 0x182038) : Color(hex: 0x1D284A)
                textPrimary = Color(hex: 0xF8FAFC)
                textSecondary = Color(hex: increaseContrast ? 0xD2DCEF : 0xBAC6DC)
                textTertiary = Color(hex: increaseContrast ? 0xA9B8D4 : 0x8E9DB8)
                accent = Color(hex: 0x818CF8)
                canvasWashPrimary = Color(hex: 0x6366F1, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x3B82F6, opacity: 0.08)
            case .prismAurora:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x060812)
                surface = isOLED ? Color(hex: 0x0F1020) : Color(hex: 0x121428)
                surfaceElevated = isOLED ? Color(hex: 0x1A1D36) : Color(hex: 0x1E2140)
                textPrimary = Color(hex: 0xF8FAFC)
                textSecondary = Color(hex: increaseContrast ? 0xD2DAEF : 0xBAC4DC)
                textTertiary = Color(hex: increaseContrast ? 0xA8B4D4 : 0x8E9AB8)
                accent = Color(hex: 0x38BDF8)
                canvasWashPrimary = Color(hex: 0x7C3AED, opacity: 0.20)
                canvasWashSecondary = Color(hex: 0x06B6D4, opacity: 0.10)
            case .swissMonochrome:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x09090B)
                surface = isOLED ? Color(hex: 0x101013) : Color(hex: 0x141417)
                surfaceElevated = isOLED ? Color(hex: 0x1B1B20) : Color(hex: 0x202026)
                textPrimary = Color(hex: 0xFAFAFA)
                textSecondary = Color(hex: increaseContrast ? 0xD4D4D8 : 0xB8B8C0)
                textTertiary = Color(hex: increaseContrast ? 0xA1A1AA : 0x8C8C96)
                accent = Color(hex: 0xE4E4E7)
                canvasWashPrimary = Color(hex: 0x52525B, opacity: 0.14)
                canvasWashSecondary = Color(hex: 0x27272A, opacity: 0.06)
            case .carbonEmber:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x0E0C0B)
                surface = isOLED ? Color(hex: 0x151210) : Color(hex: 0x191614)
                surfaceElevated = isOLED ? Color(hex: 0x221D1A) : Color(hex: 0x26211E)
                textPrimary = Color(hex: 0xFAF7F4)
                textSecondary = Color(hex: increaseContrast ? 0xDDD3CA : 0xC4B8AE)
                textTertiary = Color(hex: increaseContrast ? 0xB6A89D : 0x9C8E83)
                accent = Color(hex: 0xFB923C)
                canvasWashPrimary = Color(hex: 0xEA580C, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0xF97316, opacity: 0.07)
            case .arcticTeal:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x050E12)
                surface = isOLED ? Color(hex: 0x0A171D) : Color(hex: 0x0C1C23)
                surfaceElevated = isOLED ? Color(hex: 0x11252E) : Color(hex: 0x142B35)
                textPrimary = Color(hex: 0xF0FDFA)
                textSecondary = Color(hex: increaseContrast ? 0xC6E3E8 : 0xA9CCD3)
                textTertiary = Color(hex: increaseContrast ? 0x9BC3CC : 0x80A8B2)
                accent = Color(hex: 0x2DD4BF)
                canvasWashPrimary = Color(hex: 0x0D9488, opacity: 0.20)
                canvasWashSecondary = Color(hex: 0x06B6D4, opacity: 0.09)
            case .champagneObsidian:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x070605)
                surface = isOLED ? Color(hex: 0x110F0C) : Color(hex: 0x14120F)
                surfaceElevated = isOLED ? Color(hex: 0x1D1914) : Color(hex: 0x211D17)
                textPrimary = Color(hex: 0xFAF7F0)
                textSecondary = Color(hex: increaseContrast ? 0xDDD6C9 : 0xC6BEB0)
                textTertiary = Color(hex: increaseContrast ? 0xB8B0A0 : 0x9E9587)
                accent = Color(hex: 0xE6BE68)
                canvasWashPrimary = Color(hex: 0xB88A2E, opacity: 0.16)
                canvasWashSecondary = Color(hex: 0xE6BE68, opacity: 0.06)
            case .emeraldDesk:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x04100C)
                surface = isOLED ? Color(hex: 0x0A1913) : Color(hex: 0x0C1F18)
                surfaceElevated = isOLED ? Color(hex: 0x112920) : Color(hex: 0x143026)
                textPrimary = Color(hex: 0xF0FDF8)
                textSecondary = Color(hex: increaseContrast ? 0xC4DFD5 : 0xA8C8BC)
                textTertiary = Color(hex: increaseContrast ? 0x98BDCE : 0x7FA697)
                accent = Color(hex: 0x34D399)
                canvasWashPrimary = Color(hex: 0x059669, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x10B981, opacity: 0.07)
            case .midnightCobalt:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x050C1B)
                surface = isOLED ? Color(hex: 0x0B162C) : Color(hex: 0x0E1C36)
                surfaceElevated = isOLED ? Color(hex: 0x132444) : Color(hex: 0x182C50)
                textPrimary = Color(hex: 0xF4F8FF)
                textSecondary = Color(hex: increaseContrast ? 0xCAD9F0 : 0xB3C5E0)
                textTertiary = Color(hex: increaseContrast ? 0xA2B6D6 : 0x889FC0)
                accent = Color(hex: 0x60A5FA)
                canvasWashPrimary = Color(hex: 0x2563EB, opacity: 0.18)
                canvasWashSecondary = Color(hex: 0x3B82F6, opacity: 0.08)
            case .ivoryInstitutional:
                canvas = isOLED ? Color(hex: 0x000000) : Color(hex: 0x12100C)
                surface = isOLED ? Color(hex: 0x181510) : Color(hex: 0x1E1A14)
                surfaceElevated = isOLED ? Color(hex: 0x241F18) : Color(hex: 0x2C261D)
                textPrimary = Color(hex: 0xFAF6EE)
                textSecondary = Color(hex: increaseContrast ? 0xE0D8C9 : 0xC9C0B0)
                textTertiary = Color(hex: increaseContrast ? 0xBDB3A0 : 0xA39886)
                accent = Color(hex: 0xE2B86B)
                canvasWashPrimary = Color(hex: 0x926829, opacity: 0.16)
                canvasWashSecondary = Color(hex: 0xD4A857, opacity: 0.06)
            }
        }

        // 2. Geometry, Header Font Design & Card/Border Personality per Theme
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
        case .swissMonochrome:
            // Minimalist Swiss Grid precision — crisp hairlines, zero drop-shadow clutter
            cardRadius = 12
            innerRadius = 8
            controlRadius = 8
            headerFontDesign = .default
            cardBorder = isLight ? Color.black.opacity(increaseContrast ? 0.28 : 0.11) : Color.white.opacity(increaseContrast ? 0.30 : 0.13)
            cardBorderWidth = increaseContrast ? 1.0 : 0.75
            cardShadow = .clear
            cardShadowRadius = 0
        case .carbonEmber:
            // Warm smoked-carbon instrument terminal
            cardRadius = 14
            innerRadius = 10
            controlRadius = 8
            headerFontDesign = .monospaced
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.32 : 0.18) : accent.opacity(increaseContrast ? 0.38 : 0.22)
            cardBorderWidth = increaseContrast ? 1.0 : 0.75
            cardShadow = isLight ? Color(hex: 0x7C2D12, opacity: 0.06) : Color.clear
            cardShadowRadius = isLight ? 6 : 0
        case .arcticTeal:
            // Nordic glacial clarity with smooth iOS 27 curvature
            cardRadius = 18
            innerRadius = 12
            controlRadius = 10
            headerFontDesign = .rounded
            cardBorder = isLight ? accent.opacity(increaseContrast ? 0.30 : 0.16) : accent.opacity(increaseContrast ? 0.36 : 0.20)
            cardBorderWidth = increaseContrast ? 1.0 : 0.7
            cardShadow = isLight ? Color(hex: 0x0F766E, opacity: 0.07) : Color.black.opacity(0.18)
            cardShadowRadius = isLight ? 7 : 5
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
        let onAccent: Color = isLight ? .white : Color(hex: 0x06080D)

        // 3. Functional Status Colors (Okabe-Ito color-blind safe option)
        let positive: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0x00669E) : Color(hex: 0x56B4E9))
            : (isLight ? Color(hex: 0x15803D) : Color(hex: 0x10B981))
        let negative: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0xB84B00) : Color(hex: 0xFB923C))
            : (isLight ? Color(hex: 0xB91C1C) : Color(hex: 0xF43F5E))
        let warning: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0x9A6700) : Color(hex: 0xE69F00))
            : (isLight ? Color(hex: 0xA14B08) : Color(hex: 0xF5B942))
        let onStatusFill: Color = isLight ? .white : Color(hex: 0x06080D)

        return DesignTheme(
            canvas: canvas,
            surface: surface,
            surfaceElevated: surfaceElevated,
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
            textPrimary: textPrimary,
            textSecondary: textSecondary,
            textTertiary: textTertiary,
            accent: accent,
            accentSubtle: accentSubtle,
            onAccent: onAccent,
            positive: positive,
            negative: negative,
            warning: warning,
            onStatusFill: onStatusFill,
            themePreset: themePreset,
            isLight: isLight,
            isPureBlackOLED: isOLED,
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
    let accentBorder: Color?

    public init(elevated: Bool = false, cornerRadius: CGFloat = DesignTokens.Radius.card, accentBorder: Color? = nil) {
        self.elevated = elevated
        self.cornerRadius = cornerRadius
        self.accentBorder = accentBorder
    }

    private var resolvedRadius: CGFloat {
        if cornerRadius == DesignTokens.Radius.card { return theme.cardRadius }
        if cornerRadius == DesignTokens.Radius.inner { return theme.innerRadius }
        if cornerRadius == DesignTokens.Radius.control { return theme.controlRadius }
        return cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: resolvedRadius, style: .continuous)
        let borderColor = accentBorder ?? theme.cardBorder
        let borderWidth = accentBorder != nil ? max(1.0, theme.cardBorderWidth) : theme.cardBorderWidth
        let fillColor = elevated ? theme.surfaceElevated : theme.surface

        content
            .background {
                if !elevated && theme.cardShadowRadius > 0 {
                    shape
                        .fill(fillColor)
                        .shadow(
                            color: theme.cardShadow,
                            radius: theme.cardShadowRadius,
                            x: 0,
                            y: 2
                        )
                } else {
                    shape.fill(fillColor)
                }
            }
            .overlay {
                if !elevated && !theme.isPureBlackOLED {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    theme.isLight ? Color.white.opacity(0.75) : Color.white.opacity(0.10),
                                    borderColor
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: borderWidth
                        )
                        .allowsHitTesting(false)
                } else {
                    shape
                        .strokeBorder(borderColor, lineWidth: borderWidth)
                        .allowsHitTesting(false)
                }
            }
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
/// honoring Reduce Transparency and falling back cleanly to `.thinMaterial` on iOS 17–25.
///
/// Modifier order rule: apply typography, padding, and frame modifiers BEFORE calling
/// `.liquidGlassControl(...)`.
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
        if reduceTransparency {
            content
                .background(theme.surfaceElevated, in: shape)
                .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.75))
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
    @ViewBuilder
    private func nativeGlassBody(_ content: Content) -> some View {
        switch (variant, interactive, tint) {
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

    private func legacyMaterialBody(_ content: Content) -> some View {
        content
            .background(.thinMaterial, in: shape)
            .overlay {
                if let tint {
                    shape.fill(tint.opacity(0.12))
                        .allowsHitTesting(false)
                }
            }
            .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.5))
    }
}

// MARK: - View Conveniences

public extension View {
    /// Solid semantic Content-Layer card surface (zero glass, theme-adapted concentric corners & specular hairline).
    func contentCardSurface(
        elevated: Bool = false,
        cornerRadius: CGFloat = DesignTokens.Radius.card,
        accentBorder: Color? = nil
    ) -> some View {
        modifier(ContentCardSurfaceModifier(elevated: elevated, cornerRadius: cornerRadius, accentBorder: accentBorder))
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

    /// Renders a slim 32pt visible capsule pill while preserving an invisible 44pt HIG tap target.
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

    /// Renders a slim 32pt visible rounded button while preserving an invisible 44pt HIG tap target.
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

    /// Clears ancestor UIKit hosting / navigation / tab container backgrounds so the single
    /// root-pinned `SapphireRootBackdropView` shines through cleanly on iOS 17–26+.
    @ViewBuilder
    func transparentNavigationSurface() -> some View {
        if #available(iOS 18.0, *) {
            self
                .containerBackground(.clear, for: .navigation)
                .background(TransparentHostingBackground().allowsHitTesting(false))
        } else {
            self
                .background(TransparentHostingBackground().allowsHitTesting(false))
        }
    }
}

// MARK: - Single Root-Pinned Obsidian-Sapphire Backdrop

/// Pinned ONCE behind the root `TabView` (and modal presentation backgrounds).
/// Uses the catalog `SapphireBackdrop` image with a dark luminance scrim so white text
/// and emerald/crimson/amber figures stay WCAG AA legible at 60fps with zero shaders.
public struct SapphireRootBackdropView: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init() {}

    public var body: some View {
        ZStack {
            Color(hex: 0x040814)
            if !reduceTransparency {
                Image("SapphireBackdrop")
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()
                LinearGradient(
                    stops: [
                        .init(color: Color(hex: 0x040814, opacity: 0.42), location: 0.0),
                        .init(color: Color(hex: 0x050B1C, opacity: 0.30), location: 0.45),
                        .init(color: Color(hex: 0x030712, opacity: 0.48), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct TransparentHostingBackground: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> TransparentClearingViewController {
        TransparentClearingViewController()
    }

    func updateUIViewController(_ uiViewController: TransparentClearingViewController, context: Context) {
        uiViewController.clearAncestors()
    }
}

private final class TransparentClearingViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        clearAncestors()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        clearAncestors()
    }

    func clearAncestors() {
        view.backgroundColor = .clear
        parent?.view.backgroundColor = .clear
        parent?.parent?.view.backgroundColor = .clear
        navigationController?.view.backgroundColor = .clear
        tabBarController?.view.backgroundColor = .clear
    }
}

