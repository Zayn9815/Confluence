import SwiftUI
import UIKit
import SignalEngine

// MARK: - Multi-Theme Presets & Liquid Glass Intensity

public enum TerminalThemePreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case opalLiquidGlass = "opalLiquidGlass"
    case prismAurora = "prismAurora"
    case champagneObsidian = "champagneObsidian"
    case emeraldDesk = "emeraldDesk"
    case midnightCobalt = "midnightCobalt"
    case ivoryInstitutional = "ivoryInstitutional"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .opalLiquidGlass: return "Opal Liquid Glass"
        case .prismAurora: return "Prism Aurora"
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
        case .champagneObsidian: return 0x070605
        case .emeraldDesk: return 0x04100C
        case .midnightCobalt: return 0x050C1B
        case .ivoryInstitutional: return 0xEFE9DC
        }
    }

    public var swatchAccentHex: UInt32 {
        switch self {
        case .opalLiquidGlass: return 0x3A45CC
        case .prismAurora: return 0x38BDF8
        case .champagneObsidian: return 0xE6BE68
        case .emeraldDesk: return 0x34D399
        case .midnightCobalt: return 0x60A5FA
        case .ivoryInstitutional: return 0x6F4A0B
        }
    }

    public var swatchSecondaryHex: UInt32 {
        switch self {
        case .opalLiquidGlass: return 0xDCE6FB
        case .prismAurora: return 0x1E2140
        case .champagneObsidian: return 0x211D17
        case .emeraldDesk: return 0x0C1F18
        case .midnightCobalt: return 0x0E1C36
        case .ivoryInstitutional: return 0xE5DCCB
        }
    }

    /// True for modern luminous Liquid Glass presets (Opal Daylight / Prism Aurora).
    public var isLiquidGlassModern: Bool {
        self == .opalLiquidGlass || self == .prismAurora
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

// MARK: - Portable Color Tokens & WCAG 2.1 Contrast Math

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

    public init?(uiColor: UIColor) {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard uiColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
        self.r = max(0.0, min(1.0, Double(red)))
        self.g = max(0.0, min(1.0, Double(green)))
        self.b = max(0.0, min(1.0, Double(blue)))
        self.a = max(0.0, min(1.0, Double(alpha)))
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

    /// Returns a copy with an adjusted alpha channel clamped to `[0, 1]`.
    public func withAlpha(_ alpha: Double) -> ConfluenceRGB {
        ConfluenceRGB(r: r, g: g, b: b, a: max(0.0, min(1.0, alpha)))
    }

    /// Alpha-composites this color (`self`) over an opaque `background` color in sRGB.
    public func composited(over background: ConfluenceRGB) -> ConfluenceRGB {
        let alpha = max(0.0, min(1.0, a))
        let inv = 1.0 - alpha
        return ConfluenceRGB(
            r: r * alpha + background.r * inv,
            g: g * alpha + background.g * inv,
            b: b * alpha + background.b * inv,
            a: 1.0
        )
    }

    /// W3C WCAG 2.1 relative luminance `L` in `[0, 1]` using exact sRGB linearization.
    public var relativeLuminance: Double {
        @inline(__always)
        func linearize(_ channel: Double) -> Double {
            let c = max(0.0, min(1.0, channel))
            return c <= 0.04045 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    /// W3C WCAG 2.1 contrast ratio `(L1 + 0.05) / (L2 + 0.05)` in `[1.0, 21.0]`.
    public func contrastRatio(against background: ConfluenceRGB) -> Double {
        let fg = (a < 1.0) ? composited(over: background) : self
        let l1 = fg.relativeLuminance
        let l2 = background.relativeLuminance
        let lighter = max(l1, l2)
        let darker = min(l1, l2)
        return (lighter + 0.05) / (darker + 0.05)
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

// MARK: - Helpers & Modifiers

public extension Color {
    init(hex: UInt32, opacity: Double = 1.0) {
        let r = Double((hex & 0xFF0000) >> 16) / 255.0
        let g = Double((hex & 0x00FF00) >> 8) / 255.0
        let b = Double(hex & 0x0000FF) / 255.0
        self.init(.sRGB, red: r, green: g, blue: b, opacity: opacity)
    }
}

/// Zero-dependency SwiftUI skeleton shimmer that respects `@Environment(\.accessibilityReduceMotion)`,
/// adapts highlight contrast cleanly across Light and Dark modes, and resets animation phase on disappear.
public struct NativeShimmerModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var phase: CGFloat = -0.6

    public init() {}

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
                    var resetTransaction = Transaction()
                    resetTransaction.disablesAnimations = true
                    withTransaction(resetTransaction) {
                        phase = -0.6
                    }
                    withAnimation(.linear(duration: 1.35).repeatForever(autoreverses: false)) {
                        phase = 1.4
                    }
                }
                .onDisappear {
                    var resetTransaction = Transaction()
                    resetTransaction.disablesAnimations = true
                    withTransaction(resetTransaction) {
                        phase = -0.6
                    }
                }
        }
    }
}

public extension View {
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
