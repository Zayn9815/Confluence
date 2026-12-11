import SwiftUI
import UIKit
import SignalEngine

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

public struct ConfluenceBadgeToken: Sendable, Equatable {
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

// MARK: - Canonical Obsidian-Sapphire Hex Constants

public enum ObsidianSapphireHex {
    public static let baseCanvas: UInt32 = 0x020617
    public static let cardTop: UInt32 = 0x0E2248
    public static let cardBottom: UInt32 = 0x050D22
    public static let cardOpaque: UInt32 = 0x08132B
    public static let traySurface: UInt32 = 0x050C1E
    public static let elevatedSurface: UInt32 = 0x0D1E40
    public static let modalSurface: UInt32 = 0x050D22

    public static let textPrimary: UInt32 = 0xFFFFFF
    public static let textSecondary: UInt32 = 0xA8C0E4
    public static let textSecondaryHighContrast: UInt32 = 0xCEE0F8
    public static let textTertiary: UInt32 = 0x7E9AC4
    public static let textTertiaryHighContrast: UInt32 = 0xA8C0E4

    public static let sapphireAccent: UInt32 = 0x0070FF
    public static let sapphireGlow: UInt32 = 0x00C6FF
    public static let sapphireDeep: UInt32 = 0x0048C8
    public static let icySpecular: UInt32 = 0x00E5FF

    public static let positive: UInt32 = 0x00FF88
    public static let positiveTP2: UInt32 = 0x33FFA3
    public static let negative: UInt32 = 0xFF3B6B
    public static let warning: UInt32 = 0xFFD23F

    // Okabe-Ito Color-Blind Safe alternatives (WCAG AA on dark obsidian-navy)
    public static let positiveColorBlind: UInt32 = 0x56B4E9
    public static let negativeColorBlind: UInt32 = 0xFB923C
    public static let warningColorBlind: UInt32 = 0xE69F00
}

// MARK: - ConfluencePalette (Locked Obsidian-Sapphire Dark Theme)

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

    // Semantic directional accents (switches to Okabe-Ito when Color-Blind Safe is ON)
    public let longEmerald: Color
    public let shortCrimson: Color
    /// Unified sapphire highlight accent (retains symbol name for cross-module source stability).
    public let champagneGold: Color
    public let trapAmber: Color
    public let macroIceBlue: Color

    // Control-layer Liquid Glass tokens
    public let glassTint: Color
    public let glassBorder: Color
    public let glassOpaqueFallback: Color

    // Semantic Badge tokens
    public let bullBadge: ConfluenceBadgeToken
    public let bearBadge: ConfluenceBadgeToken
    public let neutralBadge: ConfluenceBadgeToken
    public let accentBadge: ConfluenceBadgeToken
    public let trapBadge: ConfluenceBadgeToken

    // Unified Chart Engine Palette
    public let chart: ConfluenceChartPalette

    // Locked dark theme metadata
    public let isLight: Bool = false

    public init(
        canvas: Color,
        surface: Color,
        elevatedSurface: Color,
        modalSurface: Color,
        border: Color,
        hairlineDivider: Color,
        cardShadow: Color,
        primaryInk: Color,
        secondaryInk: Color,
        tertiaryInk: Color,
        onAccentInk: Color,
        onDestructiveInk: Color,
        longEmerald: Color,
        shortCrimson: Color,
        champagneGold: Color,
        trapAmber: Color,
        macroIceBlue: Color,
        glassTint: Color,
        glassBorder: Color,
        glassOpaqueFallback: Color,
        chart: ConfluenceChartPalette
    ) {
        self.canvas = canvas
        self.surface = surface
        self.elevatedSurface = elevatedSurface
        self.modalSurface = modalSurface
        self.border = border
        self.hairlineDivider = hairlineDivider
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
        self.glassOpaqueFallback = glassOpaqueFallback
        self.bullBadge = ConfluenceBadgeToken(
            foreground: longEmerald,
            background: longEmerald.opacity(0.16),
            border: longEmerald.opacity(0.36)
        )
        self.bearBadge = ConfluenceBadgeToken(
            foreground: shortCrimson,
            background: shortCrimson.opacity(0.16),
            border: shortCrimson.opacity(0.36)
        )
        self.neutralBadge = ConfluenceBadgeToken(
            foreground: secondaryInk,
            background: elevatedSurface,
            border: border
        )
        self.accentBadge = ConfluenceBadgeToken(
            foreground: champagneGold,
            background: champagneGold.opacity(0.18),
            border: champagneGold.opacity(0.40)
        )
        self.trapBadge = ConfluenceBadgeToken(
            foreground: trapAmber,
            background: trapAmber.opacity(0.16),
            border: trapAmber.opacity(0.36)
        )
        self.chart = chart
    }

    public static func resolve(
        useColorBlindSafe: Bool = false,
        increaseContrast: Bool = false
    ) -> ConfluencePalette {
        let longHex = useColorBlindSafe ? ObsidianSapphireHex.positiveColorBlind : ObsidianSapphireHex.positive
        let shortHex = useColorBlindSafe ? ObsidianSapphireHex.negativeColorBlind : ObsidianSapphireHex.negative
        let amberHex = useColorBlindSafe ? ObsidianSapphireHex.warningColorBlind : ObsidianSapphireHex.warning
        let tp2Hex = useColorBlindSafe ? ObsidianSapphireHex.icySpecular : ObsidianSapphireHex.positiveTP2
        let accentHex = ObsidianSapphireHex.sapphireGlow

        let secondaryHex = increaseContrast
            ? ObsidianSapphireHex.textSecondaryHighContrast
            : ObsidianSapphireHex.textSecondary
        let tertiaryHex = increaseContrast
            ? ObsidianSapphireHex.textTertiaryHighContrast
            : ObsidianSapphireHex.textTertiary

        let borderColor = Color.white.opacity(increaseContrast ? 0.30 : 0.16)
        let hairlineColor = Color(hex: ObsidianSapphireHex.icySpecular, opacity: increaseContrast ? 0.28 : 0.14)

        let chartPalette = ConfluenceChartPalette(
            background: ConfluenceRGB(hex: ObsidianSapphireHex.baseCanvas),
            surface: ConfluenceRGB(hex: ObsidianSapphireHex.cardOpaque),
            grid: ConfluenceRGB(hex: 0x263B63, alpha: 0.38),
            axisText: ConfluenceRGB(hex: secondaryHex),
            border: ConfluenceRGB(hex: 0x3B5990, alpha: 0.42),
            bullCandle: ConfluenceRGB(hex: longHex),
            bearCandle: ConfluenceRGB(hex: shortHex),
            entry: ConfluenceRGB(hex: accentHex),
            stopLoss: ConfluenceRGB(hex: shortHex),
            tp1: ConfluenceRGB(hex: longHex),
            tp2: ConfluenceRGB(hex: tp2Hex),
            trap: ConfluenceRGB(hex: amberHex),
            ema20: ConfluenceRGB(hex: ObsidianSapphireHex.icySpecular, alpha: 0.78),
            ema50: ConfluenceRGB(hex: ObsidianSapphireHex.sapphireAccent, alpha: 0.72),
            ema200: ConfluenceRGB(hex: secondaryHex, alpha: 0.55),
            equilibrium: ConfluenceRGB(hex: tertiaryHex, alpha: 0.75)
        )

        return ConfluencePalette(
            canvas: Color(hex: ObsidianSapphireHex.baseCanvas),
            surface: Color(hex: ObsidianSapphireHex.cardOpaque, opacity: 0.76),
            elevatedSurface: Color(hex: ObsidianSapphireHex.elevatedSurface, opacity: 0.80),
            modalSurface: Color(hex: ObsidianSapphireHex.modalSurface),
            border: borderColor,
            hairlineDivider: hairlineColor,
            cardShadow: .clear,
            primaryInk: Color(hex: ObsidianSapphireHex.textPrimary),
            secondaryInk: Color(hex: secondaryHex),
            tertiaryInk: Color(hex: tertiaryHex),
            onAccentInk: .white,
            onDestructiveInk: .white,
            longEmerald: Color(hex: longHex),
            shortCrimson: Color(hex: shortHex),
            champagneGold: Color(hex: accentHex),
            trapAmber: Color(hex: amberHex),
            macroIceBlue: Color(hex: ObsidianSapphireHex.icySpecular),
            glassTint: Color(hex: ObsidianSapphireHex.cardOpaque, opacity: 0.56),
            glassBorder: Color.white.opacity(increaseContrast ? 0.36 : 0.24),
            glassOpaqueFallback: Color(hex: ObsidianSapphireHex.cardOpaque),
            chart: chartPalette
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
    static let defaultValue: ConfluencePalette = .resolve()
}

public extension EnvironmentValues {
    var confluencePalette: ConfluencePalette {
        get { self[ConfluencePaletteEnvironmentKey.self] }
        set { self[ConfluencePaletteEnvironmentKey.self] = newValue }
    }
}

// MARK: - Color & Card Helpers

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
            .sapphireGlassCard(
                cornerRadius: DesignTokens.Radius.card,
                accentBorder: accentBorder
            )
    }
}

/// Zero-dependency SwiftUI skeleton shimmer that respects `@Environment(\.accessibilityReduceMotion)`.
public struct NativeShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var phase: CGFloat = -0.6

    public func body(content: Content) -> some View {
        if reduceMotion {
            content.opacity(0.65)
        } else {
            let highlightColor = Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.18)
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
