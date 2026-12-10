import SwiftUI

// MARK: - Faceted Geometric Diamond-"C" Brand Emblem

/// Custom geometric faceted gold diamond-"C" monogram matching the Obsidian Sovereign identity.
public struct ConfluenceEmblemShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let cx = rect.midX
        let cy = rect.midY
        let r = min(w, h) * 0.47
        let stroke = r * 0.24

        var path = Path()

        // Outer faceted open diamond ("C" silhouette rotated 45 degrees with right-side aperture)
        let outerTop = CGPoint(x: cx, y: cy - r)
        let outerLeft = CGPoint(x: cx - r, y: cy)
        let outerBot = CGPoint(x: cx, y: cy + r)
        let outerUpperRight = CGPoint(x: cx + r * 0.64, y: cy - r * 0.36)
        let outerLowerRight = CGPoint(x: cx + r * 0.64, y: cy + r * 0.36)

        let innerR = r - stroke
        let innerTop = CGPoint(x: cx, y: cy - innerR)
        let innerLeft = CGPoint(x: cx - innerR, y: cy)
        let innerBot = CGPoint(x: cx, y: cy + innerR)
        let innerUpperRight = CGPoint(x: cx + innerR * 0.56, y: cy - innerR * 0.44)
        let innerLowerRight = CGPoint(x: cx + innerR * 0.56, y: cy + innerR * 0.44)

        path.move(to: outerUpperRight)
        path.addLine(to: outerTop)
        path.addLine(to: outerLeft)
        path.addLine(to: outerBot)
        path.addLine(to: outerLowerRight)
        path.addLine(to: innerLowerRight)
        path.addLine(to: innerBot)
        path.addLine(to: innerLeft)
        path.addLine(to: innerTop)
        path.addLine(to: innerUpperRight)
        path.closeSubpath()

        // Inner nested faceted chevron / diamond core
        let coreR = r * 0.44
        let coreStroke = r * 0.17
        let cOutTop = CGPoint(x: cx + r * 0.04, y: cy - coreR)
        let cOutLeft = CGPoint(x: cx - coreR + r * 0.04, y: cy)
        let cOutBot = CGPoint(x: cx + r * 0.04, y: cy + coreR)
        let cOutUR = CGPoint(x: cx + coreR * 0.72, y: cy - coreR * 0.28)
        let cOutLR = CGPoint(x: cx + coreR * 0.72, y: cy + coreR * 0.28)

        let cInR = max(coreR - coreStroke, r * 0.10)
        let cInTop = CGPoint(x: cx + r * 0.04, y: cy - cInR)
        let cInLeft = CGPoint(x: cx - cInR + r * 0.04, y: cy)
        let cInBot = CGPoint(x: cx + r * 0.04, y: cy + cInR)
        let cInUR = CGPoint(x: cx + cInR * 0.65, y: cy - cInR * 0.35)
        let cInLR = CGPoint(x: cx + cInR * 0.65, y: cy + cInR * 0.35)

        path.move(to: cOutUR)
        path.addLine(to: cOutTop)
        path.addLine(to: cOutLeft)
        path.addLine(to: cOutBot)
        path.addLine(to: cOutLR)
        path.addLine(to: cInLR)
        path.addLine(to: cInBot)
        path.addLine(to: cInLeft)
        path.addLine(to: cInTop)
        path.addLine(to: cInUR)
        path.closeSubpath()

        // Center golden keystone facet
        let dotR = r * 0.13
        path.move(to: CGPoint(x: cx + r * 0.12, y: cy - dotR))
        path.addLine(to: CGPoint(x: cx + r * 0.12 + dotR, y: cy))
        path.addLine(to: CGPoint(x: cx + r * 0.12, y: cy + dotR))
        path.addLine(to: CGPoint(x: cx + r * 0.12 - dotR, y: cy))
        path.closeSubpath()

        return path
    }
}

/// Metallic champagne-gold Confluence diamond emblem with inner specular sheen & ambient glow.
public struct ConfluenceBrandMark: View {
    public let size: CGFloat
    public let isLight: Bool
    public let showGlow: Bool

    public init(size: CGFloat = 34, isLight: Bool = false, showGlow: Bool = true) {
        self.size = size
        self.isLight = isLight
        self.showGlow = showGlow
    }

    public var body: some View {
        let goldGradient = LinearGradient(
            colors: isLight
                ? [Color(hex: 0xC69A32), Color(hex: 0x85600E), Color(hex: 0xB88924)]
                : [Color(hex: 0xFFF0BE), Color(hex: 0xE6BE68), Color(hex: 0x9F7326)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let highlightGradient = LinearGradient(
            colors: [Color.white.opacity(isLight ? 0.45 : 0.65), .clear],
            startPoint: .topLeading,
            endPoint: .center
        )

        ConfluenceEmblemShape()
            .fill(goldGradient)
            .overlay(
                ConfluenceEmblemShape()
                    .stroke(highlightGradient, lineWidth: max(0.6, size * 0.025))
            )
            .frame(width: size, height: size)
            .shadow(
                color: showGlow ? Color(hex: 0xE6BE68, opacity: isLight ? 0.20 : 0.55) : .clear,
                radius: showGlow ? size * 0.28 : 0,
                x: 0,
                y: 0
            )
    }
}

/// Crisp 4-point luminous champagne star matching the Market Insight & Premium Signal emblems.
public struct SovereignFourPointStarShape: Shape {
    public init() {}

    public func path(in rect: CGRect) -> Path {
        let cx = rect.midX
        let cy = rect.midY
        let rx = rect.width * 0.5
        let ry = rect.height * 0.5
        let inset = 0.22

        var path = Path()
        path.move(to: CGPoint(x: cx, y: cy - ry))
        path.addQuadCurve(to: CGPoint(x: cx + rx, y: cy), control: CGPoint(x: cx + rx * inset, y: cy - ry * inset))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy + ry), control: CGPoint(x: cx + rx * inset, y: cy + ry * inset))
        path.addQuadCurve(to: CGPoint(x: cx - rx, y: cy), control: CGPoint(x: cx - rx * inset, y: cy + ry * inset))
        path.addQuadCurve(to: CGPoint(x: cx, y: cy - ry), control: CGPoint(x: cx - rx * inset, y: cy - ry * inset))
        path.closeSubpath()
        return path
    }
}

public struct SovereignStarEmblem: View {
    public let size: CGFloat
    public let color: Color

    public init(size: CGFloat = 18, color: Color = Color(hex: 0xF5D68E)) {
        self.size = size
        self.color = color
    }

    public var body: some View {
        ZStack {
            SovereignFourPointStarShape()
                .fill(
                    RadialGradient(
                        colors: [Color.white, color, color.opacity(0.65)],
                        center: .center,
                        startRadius: 0,
                        endRadius: size * 0.55
                    )
                )
                .frame(width: size, height: size)
                .shadow(color: color.opacity(0.65), radius: size * 0.35)
        }
    }
}

// MARK: - Obsidian Sovereign Atmospheric Backdrop (Metal Shader + Cached Canvas Overlay)

/// Full-bleed Obsidian Sovereign atmospheric backdrop combining the `sovereignAurora` Metal shader
/// with a subtle vector cosmic stardust & planetary horizon silhouette (cached via `.drawingGroup()`).
public struct ObsidianSovereignBackdropView: View {
    public let palette: ConfluencePalette
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    public init(palette: ConfluencePalette) {
        self.palette = palette
    }

    public var body: some View {
        ZStack {
            if reduceTransparency || palette.isPureBlackAMOLED {
                palette.canvas
            } else if palette.themePreset.isLiquidGlassModern {
                // Futuristic iOS 26/27 Liquid Glass pastel/aurora mesh canvas (static cached GPU layer -> zero battery drain)
                liquidGlassAuroraBackdrop
            } else {
                // Metal stitchable colorEffect shader (zero idle animation timer -> zero battery drain)
                GeometryReader { geo in
                    Rectangle()
                        .fill(palette.canvas)
                        .colorEffect(
                            ShaderLibrary.sovereignAurora(
                                .float2(max(geo.size.width, 1), max(geo.size.height, 1)),
                                .float(0.0),
                                .float(palette.isLight ? 1.0 : 0.0)
                            )
                        )
                }

                if !palette.isLight {
                    // Subtle upper-right planetary limb & micro gold starfield (static cached GPU layer)
                    Canvas { context, size in
                        let arcCenter = CGPoint(x: size.width * 0.86, y: size.height * 0.14)
                        let arcRadius = size.width * 0.48
                        var arcPath = Path()
                        arcPath.addArc(
                            center: arcCenter,
                            radius: arcRadius,
                            startAngle: .degrees(145),
                            endAngle: .degrees(268),
                            clockwise: false
                        )
                        context.stroke(
                            arcPath,
                            with: .linearGradient(
                                Gradient(colors: [
                                    Color(hex: 0xF5D68E, opacity: 0.0),
                                    Color(hex: 0xF5D68E, opacity: 0.38),
                                    Color(hex: 0xE6BE68, opacity: 0.08)
                                ]),
                                startPoint: CGPoint(x: size.width * 0.38, y: size.height * 0.18),
                                endPoint: CGPoint(x: size.width * 0.96, y: 0)
                            ),
                            lineWidth: 1.25
                        )

                        let stars: [(CGFloat, CGFloat, CGFloat, Double)] = [
                            (0.09, 0.06, 1.3, 0.35), (0.24, 0.11, 1.0, 0.25), (0.42, 0.04, 1.4, 0.30),
                            (0.61, 0.09, 1.1, 0.42), (0.76, 0.05, 1.6, 0.50), (0.91, 0.13, 1.2, 0.40),
                            (0.15, 0.22, 1.1, 0.28), (0.88, 0.24, 1.3, 0.32), (0.06, 0.39, 1.2, 0.22),
                            (0.94, 0.41, 1.4, 0.26), (0.18, 0.58, 1.0, 0.18), (0.83, 0.62, 1.2, 0.22),
                            (0.12, 0.84, 1.3, 0.28), (0.89, 0.88, 1.5, 0.32), (0.50, 0.16, 1.1, 0.36)
                        ]
                        for (nx, ny, r, alpha) in stars {
                            let pt = CGPoint(x: nx * size.width, y: ny * size.height)
                            let rect = CGRect(x: pt.x - r, y: pt.y - r, width: r * 2, height: r * 2)
                            context.fill(Path(ellipseIn: rect), with: .color(Color(hex: 0xF5D68E, opacity: alpha)))
                        }
                    }
                    .drawingGroup()
                }
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private var liquidGlassAuroraBackdrop: some View {
        ZStack {
            palette.canvas
            LiquidGlassAuroraMeshCanvas(isLight: palette.isLight)
                .equatable()
        }
    }
}

private struct LiquidGlassAuroraMeshCanvas: View, Equatable {
    let isLight: Bool

    nonisolated static func == (lhs: LiquidGlassAuroraMeshCanvas, rhs: LiquidGlassAuroraMeshCanvas) -> Bool {
        lhs.isLight == rhs.isLight
    }

    var body: some View {
        Canvas { context, size in
            if isLight {
                // Opal Daylight pastel liquid-color mesh aura (sky-cyan, lavender, mint, warm peach)
                Self.drawBloom(in: context, size: size, hex: 0x6CE4FF, opacity: 0.34, cxFrac: 0.22, cyFrac: 0.16, radiusFrac: 0.56)
                Self.drawBloom(in: context, size: size, hex: 0xC6B2FF, opacity: 0.30, cxFrac: 0.82, cyFrac: 0.18, radiusFrac: 0.54)
                Self.drawBloom(in: context, size: size, hex: 0x7CF2D0, opacity: 0.28, cxFrac: 0.18, cyFrac: 0.56, radiusFrac: 0.53)
                Self.drawBloom(in: context, size: size, hex: 0xFFCFB3, opacity: 0.30, cxFrac: 0.88, cyFrac: 0.62, radiusFrac: 0.50)
                Self.drawBloom(in: context, size: size, hex: 0x7CE3FF, opacity: 0.24, cxFrac: 0.50, cyFrac: 0.92, radiusFrac: 0.55)
            } else {
                // Prism Aurora cosmic dark liquid-color mesh aura (electric cyan, royal violet, emerald, magenta)
                Self.drawBloom(in: context, size: size, hex: 0x06B6D4, opacity: 0.26, cxFrac: 0.20, cyFrac: 0.24, radiusFrac: 0.56)
                Self.drawBloom(in: context, size: size, hex: 0x8B5CF6, opacity: 0.24, cxFrac: 0.84, cyFrac: 0.28, radiusFrac: 0.55)
                Self.drawBloom(in: context, size: size, hex: 0x10B981, opacity: 0.18, cxFrac: 0.16, cyFrac: 0.68, radiusFrac: 0.52)
                Self.drawBloom(in: context, size: size, hex: 0xEC4899, opacity: 0.18, cxFrac: 0.86, cyFrac: 0.72, radiusFrac: 0.50)
            }
        }
        .drawingGroup()
    }

    nonisolated private static func drawBloom(
        in context: GraphicsContext,
        size: CGSize,
        hex: UInt32,
        opacity: Double,
        cxFrac: CGFloat,
        cyFrac: CGFloat,
        radiusFrac: CGFloat
    ) {
        let w = max(size.width, 1)
        let h = max(size.height, 1)
        let color = Color(hex: hex, opacity: opacity)
        let center = CGPoint(x: w * cxFrac, y: h * cyFrac)
        let radius = w * radiusFrac
        let rect = CGRect(
            x: center.x - radius,
            y: center.y - radius,
            width: radius * 2,
            height: radius * 2
        )
        context.fill(
            Path(ellipseIn: rect),
            with: .radialGradient(
                Gradient(colors: [color, Color(hex: hex, opacity: 0.0)]),
                center: center,
                startRadius: 0,
                endRadius: radius
            )
        )
    }
}

// MARK: - Sovereign & Liquid Glass Card Modifier

/// Luminous Liquid Glass card surface (Opal Daylight / Prism Aurora) with glossy top specular rim,
/// soft frosted translucency, ambient depth shadow, and legacy Obsidian Sovereign compatibility.
public struct SovereignGlassCardModifier: ViewModifier {
    public let palette: ConfluencePalette
    public let accent: Color?
    public let cornerRadius: CGFloat
    public let glowIntensity: Double

    public init(
        palette: ConfluencePalette,
        accent: Color? = nil,
        cornerRadius: CGFloat = 20,
        glowIntensity: Double = 0.22
    ) {
        self.palette = palette
        self.accent = accent
        self.cornerRadius = cornerRadius
        self.glowIntensity = glowIntensity
    }

    public func body(content: Content) -> some View {
        let resolvedCorner: CGFloat = cornerRadius <= DesignTokens.Radius.control
            ? DesignTokens.Radius.control
            : (cornerRadius <= DesignTokens.Radius.inner ? DesignTokens.Radius.inner : DesignTokens.Radius.card)
        content
            .contentCardSurface(
                elevated: false,
                cornerRadius: resolvedCorner,
                accentBorder: accent?.opacity(0.35)
            )
    }
}

public extension View {
    func sovereignGlassCard(
        palette: ConfluencePalette,
        accent: Color? = nil,
        cornerRadius: CGFloat = 20,
        glowIntensity: Double = 0.22
    ) -> some View {
        modifier(
            SovereignGlassCardModifier(
                palette: palette,
                accent: accent,
                cornerRadius: cornerRadius,
                glowIntensity: glowIntensity
            )
        )
    }
}
