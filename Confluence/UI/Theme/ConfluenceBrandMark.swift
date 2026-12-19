import SwiftUI

// MARK: - Faceted Geometric Diamond-"C" Brand Emblem

/// Custom geometric faceted diamond-"C" monogram representing the Confluence terminal identity.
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

        // Center keystone facet
        let dotR = r * 0.13
        path.move(to: CGPoint(x: cx + r * 0.12, y: cy - dotR))
        path.addLine(to: CGPoint(x: cx + r * 0.12 + dotR, y: cy))
        path.addLine(to: CGPoint(x: cx + r * 0.12, y: cy + dotR))
        path.addLine(to: CGPoint(x: cx + r * 0.12 - dotR, y: cy))
        path.closeSubpath()

        return path
    }
}

/// Metallic champagne-gold Confluence diamond emblem adapting automatically to `@Environment(\.designTheme)`.
public struct ConfluenceBrandMark: View {
    @Environment(\.designTheme) private var theme

    public let size: CGFloat
    public let isLightOverride: Bool?
    public let showGlow: Bool

    public init(size: CGFloat = 34, isLight: Bool? = nil, showGlow: Bool = true) {
        self.size = size
        self.isLightOverride = isLight
        self.showGlow = showGlow
    }

    private var effectiveIsLight: Bool {
        isLightOverride ?? theme.isLight
    }

    public var body: some View {
        let lightMode = effectiveIsLight
        let goldGradient = LinearGradient(
            colors: lightMode
                ? [Color(hex: 0xC69A32), Color(hex: 0x6E4C08), Color(hex: 0xB88924)]
                : [Color(hex: 0xFFF0BE), Color(hex: 0xE6BE68), Color(hex: 0x9F7326)],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
        let highlightGradient = LinearGradient(
            colors: [Color.white.opacity(lightMode ? 0.45 : 0.65), .clear],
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
                color: showGlow ? Color(hex: 0xE6BE68, opacity: lightMode ? 0.20 : 0.50) : .clear,
                radius: showGlow ? size * 0.25 : 0,
                x: 0,
                y: 0
            )
    }
}

#Preview("Brand Mark — Dark & Light") {
    HStack(spacing: DesignTokens.Spacing.xl) {
        ConfluenceBrandMark(size: 44, showGlow: true)
            .padding(DesignTokens.Spacing.lg)
            .background(Color(hex: 0x070605), in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous))
            .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))

        ConfluenceBrandMark(size: 44, showGlow: true)
            .padding(DesignTokens.Spacing.lg)
            .background(Color(hex: 0xEFE8DC), in: RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous))
            .environment(\.designTheme, .resolve(colorScheme: .light, themePreset: .champagneObsidian))
    }
    .padding(DesignTokens.Spacing.lg)
}
