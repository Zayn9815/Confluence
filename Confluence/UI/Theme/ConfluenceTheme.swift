import SwiftUI
import UIKit
import SignalEngine

// MARK: - Multi-Theme Presets & Liquid Glass Intensity

public enum TerminalThemePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case opalLiquidGlass = "opalLiquidGlass"
    case prismAurora = "prismAurora"
    case swissMonochrome = "swissMonochrome"
    case carbonEmber = "carbonEmber"
    case arcticTeal = "arcticTeal"
    case champagneObsidian = "champagneObsidian"
    case emeraldDesk = "emeraldDesk"
    case midnightCobalt = "midnightCobalt"
    case ivoryInstitutional = "ivoryInstitutional"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opalLiquidGlass: return "Opal Liquid Glass"
        case .prismAurora: return "Prism Aurora"
        case .swissMonochrome: return "Swiss Graphite"
        case .carbonEmber: return "Carbon Ember"
        case .arcticTeal: return "Arctic Glacier"
        case .champagneObsidian: return "Champagne Obsidian"
        case .emeraldDesk: return "Emerald Desk"
        case .midnightCobalt: return "Midnight Cobalt"
        case .ivoryInstitutional: return "Ivory Institutional"
        }
    }

    public var subtitle: String {
        switch self {
        case .opalLiquidGlass: return "Pearlescent ice-periwinkle light & deep indigo-iris dark"
        case .prismAurora: return "Frost lavender light & cosmic violet-cyan dark"
        case .swissMonochrome: return "Gallery white minimal light & precision titanium graphite dark"
        case .carbonEmber: return "Warm alabaster stone light & smoked carbon ember dark"
        case .arcticTeal: return "Glacial mist frost light & deep abyssal teal dark"
        case .champagneObsidian: return "Warm desert sand light & burnished gold obsidian dark"
        case .emeraldDesk: return "Crisp mint-sage paper light & tactical forest terminal dark"
        case .midnightCobalt: return "Cool ice-slate light & deep marine navy dark"
        case .ivoryInstitutional: return "Archival parchment light & rich espresso-bronze dark"
        }
    }

    public var swatchBackgroundHex: UInt32 {
        switch self {
        case .opalLiquidGlass: return 0xEBF1FD
        case .prismAurora: return 0x060812
        case .swissMonochrome: return 0x09090B
        case .carbonEmber: return 0x0E0C0B
        case .arcticTeal: return 0x050E12
        case .champagneObsidian: return 0x070605
        case .emeraldDesk: return 0x04100C
        case .midnightCobalt: return 0x050C1B
        case .ivoryInstitutional: return 0xEFE9DC
        }
    }

    public var swatchAccentHex: UInt32 {
        switch self {
        case .opalLiquidGlass: return 0x4652DF
        case .prismAurora: return 0x38BDF8
        case .swissMonochrome: return 0xE4E4E7
        case .carbonEmber: return 0xFB923C
        case .arcticTeal: return 0x2DD4BF
        case .champagneObsidian: return 0xE6BE68
        case .emeraldDesk: return 0x34D399
        case .midnightCobalt: return 0x60A5FA
        case .ivoryInstitutional: return 0x7C5410
        }
    }

    public var swatchSecondaryHex: UInt32 {
        switch self {
        case .opalLiquidGlass: return 0xDCE6FB
        case .prismAurora: return 0x1E2140
        case .swissMonochrome: return 0x202026
        case .carbonEmber: return 0x26211E
        case .arcticTeal: return 0x142B35
        case .champagneObsidian: return 0x211D17
        case .emeraldDesk: return 0x0C1F18
        case .midnightCobalt: return 0x0E1C36
        case .ivoryInstitutional: return 0xE5DCCB
        }
    }

    /// True for modern luminous Liquid Glass presets (Opal Daylight / Prism Aurora / Arctic Glacier).
    public var isLiquidGlassModern: Bool {
        self == .opalLiquidGlass || self == .prismAurora || self == .arcticTeal
    }
}

public enum LiquidGlassIntensity: String, Codable, Sendable, CaseIterable, Identifiable {
    case off = "off"
    case subtle = "subtle"
    case standard = "standard"
    case immersive = "immersive"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .off: return "Solid"
        case .subtle: return "Subtle"
        case .standard: return "Standard"
        case .immersive: return "Immersive"
        }
    }
}

// MARK: - Portable Color Tokens

public struct ConfluenceRGB: Sendable, Equatable, Hashable {
    public let r: Double
    public let g: Double
    public let b: Double
    public let a: Double

    public init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    public init(hex: UInt32, alpha: Double = 1.0) {
        self.r = Double((hex & 0xFF0000) >> 16) / 255.0
        self.g = Double((hex & 0x00FF00) >> 8) / 255.0
        self.b = Double(hex & 0x0000FF) / 255.0
        self.a = alpha
    }

    public var color: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    public var uiColor: UIColor {
        UIColor(red: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: CGFloat(a))
    }

    public var hexString: String {
        let ri = Int((max(0, min(1, r)) * 255.0).rounded())
        let gi = Int((max(0, min(1, g)) * 255.0).rounded())
        let bi = Int((max(0, min(1, b)) * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }
}

public struct ConfluenceBadgeToken: Sendable {
    public let foreground: Color
    public let background: Color
    public let border: Color

    public init(foreground: Color, background: Color, border: Color) {
        self.foreground = foreground
        self.background = background
        self.border = border
    }
}

public struct ConfluenceChartPalette: Sendable, Equatable {
    public let background: ConfluenceRGB
    public let surface: ConfluenceRGB
    public let grid: ConfluenceRGB
    public let axisText: ConfluenceRGB
    public let border: ConfluenceRGB
    public let bullCandle: ConfluenceRGB
    public let bearCandle: ConfluenceRGB
    public let entry: ConfluenceRGB
    public let stopLoss: ConfluenceRGB
    public let tp1: ConfluenceRGB
    public let tp2: ConfluenceRGB
    public let trap: ConfluenceRGB
    public let ema20: ConfluenceRGB
    public let ema50: ConfluenceRGB
    public let ema200: ConfluenceRGB
    public let equilibrium: ConfluenceRGB

    public init(
        background: ConfluenceRGB,
        surface: ConfluenceRGB,
        grid: ConfluenceRGB,
        axisText: ConfluenceRGB,
        border: ConfluenceRGB,
        bullCandle: ConfluenceRGB,
        bearCandle: ConfluenceRGB,
        entry: ConfluenceRGB,
        stopLoss: ConfluenceRGB,
        tp1: ConfluenceRGB,
        tp2: ConfluenceRGB,
        trap: ConfluenceRGB,
        ema20: ConfluenceRGB,
        ema50: ConfluenceRGB,
        ema200: ConfluenceRGB,
        equilibrium: ConfluenceRGB
    ) {
        self.background = background
        self.surface = surface
        self.grid = grid
        self.axisText = axisText
        self.border = border
        self.bullCandle = bullCandle
        self.bearCandle = bearCandle
        self.entry = entry
        self.stopLoss = stopLoss
        self.tp1 = tp1
        self.tp2 = tp2
        self.trap = trap
        self.ema20 = ema20
        self.ema50 = ema50
        self.ema200 = ema200
        self.equilibrium = equilibrium
    }
}

// MARK: - ConfluencePalette

public struct ConfluencePalette: Sendable {
    public let canvas: Color
    public let surface: Color
    public let elevatedSurface: Color
    public let modalSurface: Color
    public let border: Color
    public let hairlineDivider: Color
    public let cardShadow: Color
    public let primaryInk: Color
    public let secondaryInk: Color
    public let tertiaryInk: Color
    public let onAccentInk: Color
    public let onDestructiveInk: Color

    // Institutional signal accents (switches to Okabe-Ito Blue/Vermilion when Color-Blind Safe is ON)
    public let longEmerald: Color
    public let shortCrimson: Color
    public let champagneGold: Color
    public let trapAmber: Color
    /// Neutral muted slate (remapped from legacy electric cyan for calm dark/light hierarchy).
    public let macroIceBlue: Color

    // Liquid Glass tokens
    public let glassTint: Color
    public let glassBorder: Color
    public let glassOpaqueFallback: Color
    public let glassIntensity: LiquidGlassIntensity

    // Semantic Badge tokens
    public let bullBadge: ConfluenceBadgeToken
    public let bearBadge: ConfluenceBadgeToken
    public let neutralBadge: ConfluenceBadgeToken
    public let accentBadge: ConfluenceBadgeToken
    public let trapBadge: ConfluenceBadgeToken

    // Unified Chart Engine Palette
    public let chart: ConfluenceChartPalette

    // Metadata
    public let themePreset: TerminalThemePreset
    public let isLight: Bool
    public let isPureBlackAMOLED: Bool

    public init(
        canvas: Color,
        surface: Color,
        elevatedSurface: Color,
        modalSurface: Color? = nil,
        border: Color,
        hairlineDivider: Color? = nil,
        cardShadow: Color = .clear,
        primaryInk: Color,
        secondaryInk: Color,
        tertiaryInk: Color,
        onAccentInk: Color = Color(hex: 0x090D16),
        onDestructiveInk: Color = .white,
        longEmerald: Color = Color(hex: 0x10B981),
        shortCrimson: Color = Color(hex: 0xEF4444),
        champagneGold: Color = Color(hex: 0xDEB853),
        trapAmber: Color = Color(hex: 0xF59E0B),
        macroIceBlue: Color = Color(hex: 0x94A3B8),
        glassTint: Color = Color.white.opacity(0.06),
        glassBorder: Color = Color.white.opacity(0.14),
        glassOpaqueFallback: Color? = nil,
        glassIntensity: LiquidGlassIntensity = .standard,
        bullBadge: ConfluenceBadgeToken? = nil,
        bearBadge: ConfluenceBadgeToken? = nil,
        neutralBadge: ConfluenceBadgeToken? = nil,
        accentBadge: ConfluenceBadgeToken? = nil,
        trapBadge: ConfluenceBadgeToken? = nil,
        chart: ConfluenceChartPalette? = nil,
        themePreset: TerminalThemePreset = .champagneObsidian,
        isLight: Bool = false,
        isPureBlackAMOLED: Bool = false
    ) {
        self.canvas = canvas
        self.surface = surface
        self.elevatedSurface = elevatedSurface
        self.modalSurface = modalSurface ?? surface
        self.border = border
        self.hairlineDivider = hairlineDivider ?? border
        self.cardShadow = cardShadow
        self.primaryInk = primaryInk
        self.secondaryInk = secondaryInk
        self.tertiaryInk = tertiaryInk
        self.onAccentInk = onAccentInk
        self.onDestructiveInk = onDestructiveInk
        self.longEmerald = longEmerald
        self.shortCrimson = shortCrimson
        self.champagneGold = champagneGold
        self.trapAmber = trapAmber
        self.macroIceBlue = macroIceBlue
        self.glassTint = glassTint
        self.glassBorder = glassBorder
        self.glassOpaqueFallback = glassOpaqueFallback ?? elevatedSurface
        self.glassIntensity = glassIntensity
        self.bullBadge = bullBadge ?? ConfluenceBadgeToken(
            foreground: longEmerald,
            background: longEmerald.opacity(0.14),
            border: longEmerald.opacity(0.28)
        )
        self.bearBadge = bearBadge ?? ConfluenceBadgeToken(
            foreground: shortCrimson,
            background: shortCrimson.opacity(0.14),
            border: shortCrimson.opacity(0.28)
        )
        self.neutralBadge = neutralBadge ?? ConfluenceBadgeToken(
            foreground: secondaryInk,
            background: elevatedSurface,
            border: border
        )
        self.accentBadge = accentBadge ?? ConfluenceBadgeToken(
            foreground: champagneGold,
            background: champagneGold.opacity(0.15),
            border: champagneGold.opacity(0.32)
        )
        self.trapBadge = trapBadge ?? ConfluenceBadgeToken(
            foreground: trapAmber,
            background: trapAmber.opacity(0.15),
            border: trapAmber.opacity(0.32)
        )
        self.chart = chart ?? ConfluenceChartPalette(
            background: ConfluenceRGB(hex: isLight ? 0xFFFFFF : (isPureBlackAMOLED ? 0x000000 : 0x0B0D11)),
            surface: ConfluenceRGB(hex: isLight ? 0xF4F5F7 : (isPureBlackAMOLED ? 0x0E1116 : 0x13161C)),
            grid: ConfluenceRGB(hex: isLight ? 0xCBD5E1 : 0x334155, alpha: isLight ? 0.55 : 0.35),
            axisText: ConfluenceRGB(hex: isLight ? 0x475569 : 0x94A3B8),
            border: ConfluenceRGB(hex: isLight ? 0xCBD5E1 : 0x334155, alpha: 0.5),
            bullCandle: ConfluenceRGB(hex: isLight ? 0x15803D : 0x10B981),
            bearCandle: ConfluenceRGB(hex: isLight ? 0xB91C1C : 0xEF4444),
            entry: ConfluenceRGB(hex: isLight ? 0x85600E : 0xDEB853),
            stopLoss: ConfluenceRGB(hex: isLight ? 0xB91C1C : 0xEF4444),
            tp1: ConfluenceRGB(hex: isLight ? 0x15803D : 0x10B981),
            tp2: ConfluenceRGB(hex: isLight ? 0x047857 : 0x34D399),
            trap: ConfluenceRGB(hex: isLight ? 0xB45309 : 0xF59E0B),
            ema20: ConfluenceRGB(hex: isLight ? 0x2563EB : 0x60A5FA),
            ema50: ConfluenceRGB(hex: isLight ? 0x7C3AED : 0xA78BFA),
            ema200: ConfluenceRGB(hex: isLight ? 0x475569 : 0x94A3B8),
            equilibrium: ConfluenceRGB(hex: isLight ? 0x64748B : 0x94A3B8, alpha: 0.7)
        )
        self.themePreset = themePreset
        self.isLight = isLight
        self.isPureBlackAMOLED = isPureBlackAMOLED
    }

    public static func resolve(
        colorScheme: ColorScheme,
        usePureBlackAMOLED: Bool,
        useColorBlindSafe: Bool = false,
        increaseContrast: Bool = false,
        themePreset: TerminalThemePreset = .champagneObsidian,
        glassIntensity: LiquidGlassIntensity = .standard
    ) -> ConfluencePalette {
        let isLight = (colorScheme == .light)
        let isOLED = (!isLight && usePureBlackAMOLED)

        // Semantic directional colors (Obsidian Sovereign dark + WCAG 2.1 AA >= 4.5:1 verified)
        let longHex: UInt32 = useColorBlindSafe
            ? (isLight ? 0x00669E : 0x56B4E9)
            : (isLight ? 0x15803D : 0x10E59B)
        let shortHex: UInt32 = useColorBlindSafe
            ? (isLight ? 0xB84B00 : 0xFB923C)
            : (isLight ? 0xB91C1C : 0xF43F5E)
        // WCAG AA Light Color-Blind trapAmber (#9A6700 >= 4.7:1 on white)
        let amberHex: UInt32 = useColorBlindSafe
            ? (isLight ? 0x9A6700 : 0xE69F00)
            : (isLight ? 0xA14B08 : 0xF5B942)

        // Preset accent color (distinct per theme across Light & Dark, WCAG AA >= 5.0:1 verified)
        let accentHex: UInt32
        switch themePreset {
        case .opalLiquidGlass:
            accentHex = isLight ? 0x4652DF : 0x818CF8
        case .prismAurora:
            accentHex = isLight ? 0x6D28D9 : 0x38BDF8
        case .swissMonochrome:
            accentHex = isLight ? 0x18181B : 0xE4E4E7
        case .carbonEmber:
            accentHex = isLight ? 0xC2410C : 0xFB923C
        case .arcticTeal:
            accentHex = isLight ? 0x0F766E : 0x2DD4BF
        case .champagneObsidian:
            accentHex = isLight ? 0x85600E : 0xE6BE68
        case .emeraldDesk:
            accentHex = isLight ? 0x047857 : 0x34D399
        case .midnightCobalt:
            accentHex = isLight ? 0x1D4ED8 : 0x60A5FA
        case .ivoryInstitutional:
            accentHex = isLight ? 0x7C5410 : 0xE2B86B
        }

        let mutedSlateHex: UInt32 = themePreset.isLiquidGlassModern
            ? (isLight ? 0x0284C7 : 0x38BDF8)
            : (isLight ? 0x475569 : 0x94A3B8)
        let longColor = Color(hex: longHex)
        let shortColor = Color(hex: shortHex)
        let accentColor = Color(hex: accentHex)
        let amberColor = Color(hex: amberHex)
        let mutedSlate = Color(hex: mutedSlateHex)

        // Adaptive ink on filled accent / destructive pills (WCAG 2.1 AA >= 4.5:1 across dark/light & Okabe-Ito)
        let onAccentInk: Color = isLight ? .white : Color(hex: 0x06080D)
        let onDestructiveInk: Color = isLight ? .white : Color(hex: 0x06080D)

        // Surface hierarchy by light / OLED / preset (18 unmistakably distinct color worlds)
        let canvasHex: UInt32
        let chartCanvasHex: UInt32
        let surfaceHex: UInt32
        let chartSurfaceHex: UInt32
        let elevatedHex: UInt32
        let modalHex: UInt32
        let primaryInkHex: UInt32
        let secondaryInkHex: UInt32
        let tertiaryInkHex: UInt32

        if isLight {
            switch themePreset {
            case .opalLiquidGlass:
                canvasHex = 0xEBF1FD
                chartCanvasHex = 0xF4F7FC
                surfaceHex = 0xF9FBFF
                elevatedHex = increaseContrast ? 0xCEDBF7 : 0xDCE6FB
                modalHex = 0xF9FBFF
                primaryInkHex = 0x0B1226
                secondaryInkHex = increaseContrast ? 0x1F2940 : 0x3A4766
                tertiaryInkHex = increaseContrast ? 0x2F3B57 : 0x4E5C7A
            case .prismAurora:
                canvasHex = 0xEFEBF9
                chartCanvasHex = 0xEFEBF9
                surfaceHex = 0xFAF8FF
                elevatedHex = increaseContrast ? 0xD4C8F0 : 0xE2DAF5
                modalHex = 0xFAF8FF
                primaryInkHex = 0x130D26
                secondaryInkHex = increaseContrast ? 0x2B2245 : 0x433860
                tertiaryInkHex = increaseContrast ? 0x3B2F59 : 0x564A75
            case .swissMonochrome:
                canvasHex = 0xF2F2F4
                chartCanvasHex = 0xF2F2F4
                surfaceHex = 0xFFFFFF
                elevatedHex = increaseContrast ? 0xD4D4D8 : 0xE4E4E7
                modalHex = 0xFFFFFF
                primaryInkHex = 0x111113
                secondaryInkHex = increaseContrast ? 0x27272A : 0x3F3F46
                tertiaryInkHex = increaseContrast ? 0x3F3F46 : 0x52525B
            case .carbonEmber:
                canvasHex = 0xF4EFE9
                chartCanvasHex = 0xF4EFE9
                surfaceHex = 0xFDFBF8
                elevatedHex = increaseContrast ? 0xDCD0C4 : 0xE9DFD4
                modalHex = 0xFDFBF8
                primaryInkHex = 0x1C1510
                secondaryInkHex = increaseContrast ? 0x382B22 : 0x524236
                tertiaryInkHex = increaseContrast ? 0x4A3A2E : 0x675447
            case .arcticTeal:
                canvasHex = 0xE8F4F6
                chartCanvasHex = 0xE8F4F6
                surfaceHex = 0xF7FCFD
                elevatedHex = increaseContrast ? 0xC2E1E8 : 0xD5EAEF
                modalHex = 0xF7FCFD
                primaryInkHex = 0x091D24
                secondaryInkHex = increaseContrast ? 0x1C3A45 : 0x2E515E
                tertiaryInkHex = increaseContrast ? 0x2A4C59 : 0x406673
            case .champagneObsidian:
                canvasHex = 0xEFE8DC
                chartCanvasHex = 0xEFE8DC
                surfaceHex = 0xFAF6EE
                elevatedHex = increaseContrast ? 0xD8CCB8 : 0xE4DAC9
                modalHex = 0xFAF6EE
                primaryInkHex = 0x1C1710
                secondaryInkHex = increaseContrast ? 0x352D22 : 0x4E4436
                tertiaryInkHex = increaseContrast ? 0x473D2E : 0x615544
            case .emeraldDesk:
                canvasHex = 0xE5F2EC
                chartCanvasHex = 0xE5F2EC
                surfaceHex = 0xF4FAF7
                elevatedHex = increaseContrast ? 0xC2DFD2 : 0xD4E8DF
                modalHex = 0xF4FAF7
                primaryInkHex = 0x091F18
                secondaryInkHex = increaseContrast ? 0x1E3A30 : 0x2F5246
                tertiaryInkHex = increaseContrast ? 0x2B4C40 : 0x3E6658
            case .midnightCobalt:
                canvasHex = 0xE6EEF8
                chartCanvasHex = 0xE6EEF8
                surfaceHex = 0xF5F9FE
                elevatedHex = increaseContrast ? 0xC3D6EE : 0xD5E3F4
                modalHex = 0xF5F9FE
                primaryInkHex = 0x0A162B
                secondaryInkHex = increaseContrast ? 0x1E3250 : 0x354B6B
                tertiaryInkHex = increaseContrast ? 0x2F4668 : 0x486082
            case .ivoryInstitutional:
                canvasHex = 0xEFE9DC
                chartCanvasHex = 0xF5F2EB
                surfaceHex = 0xFBF8F1
                elevatedHex = increaseContrast ? 0xD9CEBA : 0xE5DCCB
                modalHex = 0xFBF8F1
                primaryInkHex = 0x1E1912
                secondaryInkHex = increaseContrast ? 0x362E23 : 0x4F4537
                tertiaryInkHex = increaseContrast ? 0x483E30 : 0x625645
            }
            chartSurfaceHex = surfaceHex
        } else if isOLED {
            canvasHex = 0x000000
            chartCanvasHex = 0x000000
            surfaceHex = 0x0E1117
            chartSurfaceHex = 0x0E1117
            elevatedHex = 0x181E28
            modalHex = 0x090C11
            primaryInkHex = 0xF8FAFC
            secondaryInkHex = increaseContrast ? 0xCBD5E1 : 0xB4C0D2
            tertiaryInkHex = increaseContrast ? 0xA8B5C9 : 0x8B98AE
        } else {
            switch themePreset {
            case .opalLiquidGlass:
                canvasHex = 0x070B18
                chartCanvasHex = 0x070B18
                surfaceHex = 0x121A32
                chartSurfaceHex = 0x121A32
                elevatedHex = 0x1D284A
                modalHex = 0x0E1529
                primaryInkHex = 0xF8FAFC
                secondaryInkHex = increaseContrast ? 0xD2DCEF : 0xBAC6DC
                tertiaryInkHex = increaseContrast ? 0xA9B8D4 : 0x8E9DB8
            case .prismAurora:
                canvasHex = 0x060812
                chartCanvasHex = 0x060812
                surfaceHex = 0x121428
                chartSurfaceHex = 0x121428
                elevatedHex = 0x1E2140
                modalHex = 0x0D0F20
                primaryInkHex = 0xF8FAFC
                secondaryInkHex = increaseContrast ? 0xD2DAEF : 0xBAC4DC
                tertiaryInkHex = increaseContrast ? 0xA8B4D4 : 0x8E9AB8
            case .swissMonochrome:
                canvasHex = 0x09090B
                chartCanvasHex = 0x09090B
                surfaceHex = 0x141417
                chartSurfaceHex = 0x141417
                elevatedHex = 0x202026
                modalHex = 0x0F0F12
                primaryInkHex = 0xFAFAFA
                secondaryInkHex = increaseContrast ? 0xD4D4D8 : 0xB8B8C0
                tertiaryInkHex = increaseContrast ? 0xA1A1AA : 0x8C8C96
            case .carbonEmber:
                canvasHex = 0x0E0C0B
                chartCanvasHex = 0x0E0C0B
                surfaceHex = 0x191614
                chartSurfaceHex = 0x191614
                elevatedHex = 0x26211E
                modalHex = 0x141110
                primaryInkHex = 0xFAF7F4
                secondaryInkHex = increaseContrast ? 0xDDD3CA : 0xC4B8AE
                tertiaryInkHex = increaseContrast ? 0xB6A89D : 0x9C8E83
            case .arcticTeal:
                canvasHex = 0x050E12
                chartCanvasHex = 0x050E12
                surfaceHex = 0x0C1C23
                chartSurfaceHex = 0x0C1C23
                elevatedHex = 0x142B35
                modalHex = 0x08151B
                primaryInkHex = 0xF0FDFA
                secondaryInkHex = increaseContrast ? 0xC6E3E8 : 0xA9CCD3
                tertiaryInkHex = increaseContrast ? 0x9BC3CC : 0x80A8B2
            case .champagneObsidian:
                canvasHex = 0x070605
                chartCanvasHex = 0x040507
                surfaceHex = 0x14120F
                chartSurfaceHex = 0x0B0E14
                elevatedHex = 0x211D17
                modalHex = 0x0F0D0B
                primaryInkHex = 0xFAF7F0
                secondaryInkHex = increaseContrast ? 0xDDD6C9 : 0xC6BEB0
                tertiaryInkHex = increaseContrast ? 0xB8B0A0 : 0x9E9587
            case .emeraldDesk:
                canvasHex = 0x04100C
                chartCanvasHex = 0x04100C
                surfaceHex = 0x0C1F18
                chartSurfaceHex = 0x0C1F18
                elevatedHex = 0x143026
                modalHex = 0x081813
                primaryInkHex = 0xF0FDF8
                secondaryInkHex = increaseContrast ? 0xC4DFD5 : 0xA8C8BC
                tertiaryInkHex = increaseContrast ? 0x98BDCE : 0x7FA697
            case .midnightCobalt:
                canvasHex = 0x050C1B
                chartCanvasHex = 0x050C1B
                surfaceHex = 0x0E1C36
                chartSurfaceHex = 0x0E1C36
                elevatedHex = 0x182C50
                modalHex = 0x0A152A
                primaryInkHex = 0xF4F8FF
                secondaryInkHex = increaseContrast ? 0xCAD9F0 : 0xB3C5E0
                tertiaryInkHex = increaseContrast ? 0xA2B6D6 : 0x889FC0
            case .ivoryInstitutional:
                canvasHex = 0x12100C
                chartCanvasHex = 0x12100C
                surfaceHex = 0x1E1A14
                chartSurfaceHex = 0x1E1A14
                elevatedHex = 0x2C261D
                modalHex = 0x181510
                primaryInkHex = 0xFAF6EE
                secondaryInkHex = increaseContrast ? 0xE0D8C9 : 0xC9C0B0
                tertiaryInkHex = increaseContrast ? 0xBDB3A0 : 0xA39886
            }
        }

        // Subtle theme-tinted hairlines (never harsh neon borders)
        let borderColor: Color = isLight
            ? Color.black.opacity(increaseContrast ? 0.22 : 0.08)
            : Color.white.opacity(increaseContrast ? 0.24 : 0.10)
        let hairlineColor: Color = isLight
            ? Color.black.opacity(increaseContrast ? 0.18 : 0.07)
            : Color.white.opacity(increaseContrast ? 0.22 : 0.08)

        let glassTintAlpha: Double
        let glassBorderAlpha: Double
        switch glassIntensity {
        case .off:
            glassTintAlpha = 1.0
            glassBorderAlpha = isLight ? 0.12 : 0.16
        case .subtle:
            glassTintAlpha = isLight ? 0.80 : 0.78
            glassBorderAlpha = isLight ? 0.12 : 0.16
        case .standard:
            glassTintAlpha = isLight ? 0.68 : 0.66
            glassBorderAlpha = isLight ? 0.14 : 0.18
        case .immersive:
            glassTintAlpha = isLight ? 0.52 : 0.56
            glassBorderAlpha = isLight ? 0.16 : 0.20
        }

        let glassTint = Color(hex: surfaceHex, opacity: glassTintAlpha)
        let glassBorder: Color = isLight
            ? Color.black.opacity(increaseContrast ? 0.24 : glassBorderAlpha)
            : Color.white.opacity(increaseContrast ? 0.28 : glassBorderAlpha)
        let glassOpaqueFallback = Color(hex: elevatedHex)

        let chartPalette = ConfluenceChartPalette(
            background: ConfluenceRGB(hex: chartCanvasHex),
            surface: ConfluenceRGB(hex: chartSurfaceHex),
            grid: ConfluenceRGB(hex: isLight ? 0xCBD5E1 : 0x2A3244, alpha: isLight ? 0.55 : 0.35),
            axisText: ConfluenceRGB(hex: secondaryInkHex),
            border: ConfluenceRGB(hex: isLight ? 0x94A3B8 : 0x334155, alpha: isLight ? 0.45 : 0.35),
            bullCandle: ConfluenceRGB(hex: longHex),
            bearCandle: ConfluenceRGB(hex: shortHex),
            entry: ConfluenceRGB(hex: accentHex),
            stopLoss: ConfluenceRGB(hex: shortHex),
            tp1: ConfluenceRGB(hex: longHex),
            tp2: ConfluenceRGB(hex: useColorBlindSafe ? (isLight ? 0x0369A1 : 0x38BDF8) : (isLight ? 0x047857 : 0x34F5B2)),
            trap: ConfluenceRGB(hex: amberHex),
            ema20: ConfluenceRGB(hex: isLight ? 0x2563EB : 0x94A3B8, alpha: 0.75),
            ema50: ConfluenceRGB(hex: isLight ? 0x7C3AED : 0xE6BE68, alpha: 0.65),
            ema200: ConfluenceRGB(hex: mutedSlateHex, alpha: 0.55),
            equilibrium: ConfluenceRGB(hex: tertiaryInkHex, alpha: 0.75)
        )

        return ConfluencePalette(
            canvas: Color(hex: canvasHex),
            surface: Color(hex: surfaceHex),
            elevatedSurface: Color(hex: elevatedHex),
            modalSurface: Color(hex: modalHex),
            border: borderColor,
            hairlineDivider: hairlineColor,
            cardShadow: isLight ? Color.black.opacity(0.05) : Color.clear,
            primaryInk: Color(hex: primaryInkHex),
            secondaryInk: Color(hex: secondaryInkHex),
            tertiaryInk: Color(hex: tertiaryInkHex),
            onAccentInk: onAccentInk,
            onDestructiveInk: onDestructiveInk,
            longEmerald: longColor,
            shortCrimson: shortColor,
            champagneGold: accentColor,
            trapAmber: amberColor,
            macroIceBlue: mutedSlate,
            glassTint: glassTint,
            glassBorder: glassBorder,
            glassOpaqueFallback: glassOpaqueFallback,
            glassIntensity: glassIntensity,
            chart: chartPalette,
            themePreset: themePreset,
            isLight: isLight,
            isPureBlackAMOLED: isOLED
        )
    }

    public func color(for direction: TradeDirection) -> Color {
        switch direction {
        case .long: return longEmerald
        case .short: return shortCrimson
        case .neutral: return secondaryInk
        }
    }

    public func color(for regime: MarketRegime) -> Color {
        switch regime {
        case .trending: return longEmerald
        case .meanReverting: return macroIceBlue
        case .highVol: return trapAmber
        case .crisis: return shortCrimson
        }
    }

    public func color(for tier: SignalTier) -> Color {
        switch tier {
        case .aPlusInstitutional: return champagneGold
        case .highConviction: return longEmerald
        case .aligned: return champagneGold
        case .trapWarning: return trapAmber
        case .weakFiltered: return secondaryInk
        }
    }
}

// MARK: - SwiftUI Environment Key

private struct ConfluencePaletteEnvironmentKey: EnvironmentKey {
    static let defaultValue: ConfluencePalette = .resolve(colorScheme: .dark, usePureBlackAMOLED: false)
}

public extension EnvironmentValues {
    var confluencePalette: ConfluencePalette {
        get { self[ConfluencePaletteEnvironmentKey.self] }
        set { self[ConfluencePaletteEnvironmentKey.self] = newValue }
    }
}

// MARK: - Helpers & Modifiers

public extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex & 0xFF0000) >> 16) / 255.0
        let g = Double((hex & 0x00FF00) >> 8) / 255.0
        let b = Double(hex & 0x0000FF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

public struct InstitutionalCardModifier: ViewModifier {
    let palette: ConfluencePalette
    let accentBorder: Color?

    public func body(content: Content) -> some View {
        content
            .contentCardSurface(
                elevated: false,
                cornerRadius: DesignTokens.Radius.card,
                accentBorder: accentBorder
            )
    }
}

/// Zero-dependency SwiftUI skeleton shimmer that respects `@Environment(\.accessibilityReduceMotion)`
/// and adapts highlight contrast cleanly across Light and Dark modes.
public struct NativeShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase: CGFloat = -0.6

    public func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.65)
        } else {
            let highlightColor = (colorScheme == .light)
                ? Color.black.opacity(0.08)
                : Color.white.opacity(0.14)
            content
                .overlay {
                    GeometryReader { geo in
                        let w = max(geo.size.width, 1)
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0.0),
                                .init(color: highlightColor, location: 0.5),
                                .init(color: .clear, location: 1.0)
                            ],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: w * 0.7)
                        .offset(x: phase * w)
                        .clipped()
                    }
                    .allowsHitTesting(false)
                }
                .mask(content)
                .onAppear {
                    withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                        phase = 1.4
                    }
                }
        }
    }
}

public extension View {
    func institutionalCard(palette: ConfluencePalette, accentBorder: Color? = nil) -> some View {
        modifier(InstitutionalCardModifier(palette: palette, accentBorder: accentBorder))
    }

    func nativeShimmer() -> some View {
        modifier(NativeShimmerModifier())
    }
}

public enum PriceFormatHelper {
    public static func format(_ price: Double, decimals: Int) -> String {
        String(format: "%.\(decimals)f", price)
    }

    public static func decimals(for symbol: String, marketClass: MarketClass? = nil, referencePrice: Double? = nil) -> Int {
        ChartPricePrecision.resolve(symbol: symbol, marketClass: marketClass, referencePrice: referencePrice).precision
    }

    public static func precision(for symbol: String, marketClass: MarketClass? = nil, referencePrice: Double? = nil) -> ChartPricePrecision {
        ChartPricePrecision.resolve(symbol: symbol, marketClass: marketClass, referencePrice: referencePrice)
    }
}
