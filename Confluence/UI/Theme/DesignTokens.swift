import SwiftUI
import UIKit

// MARK: - DesignTokens (Obsidian-Sapphire iOS 26/27 Design System)

/// Single source of truth for Confluence's locked Obsidian-Sapphire dark theme.
///
/// Layer separation rules:
/// - **Backdrop Layer:** One static `SapphireRootBackdropView` pinned behind the root `TabView`
///   (and modal sheet presentation backgrounds). Zero Metal shaders, zero per-card backdrops.
/// - **Content Layer:** Static translucent dark-navy `SapphireGlassCard` with thin icy-white/cyan
///   specular hairline border. Zero `.glassEffect`, zero `Material`, zero live blur inside
///   `LazyVStack` / `List` scrolling rows to maintain 60fps on iPhone 12.
/// - **Control Layer:** Native iOS 26+ `.glassEffect` + `GlassEffectContainer` strictly on floating
///   chrome (top bar clusters, segmented pills, filter bars, tab bar), with `.ultraThinMaterial`
///   fallback on iOS 17–25 and solid fallback for Reduce Transparency.
public enum DesignTokens {

    // MARK: - 4/8pt Spacing Grid

    public enum Spacing {
        /// 4 pt — tight inline icon/label gap.
        public static let xxs: CGFloat = 4
        /// 8 pt — compact stack spacing and chip horizontal padding.
        public static let xs: CGFloat = 8
        /// 8 pt — nested element spacing and compact inner padding.
        public static let sm: CGFloat = 8
        /// 12 pt — standard card padding and section gutter.
        public static let md: CGFloat = 12
        /// 16 pt — screen horizontal margin and comfortable section rhythm.
        public static let lg: CGFloat = 16
        /// 20 pt — major group separation.
        public static let xl: CGFloat = 20
        /// 24 pt — empty-state and hero breathing room.
        public static let xxl: CGFloat = 24
        /// 32 pt — large section clearance.
        public static let xxxl: CGFloat = 32

        /// 32 pt — sleek visible height for pills, filter chips, and compact action buttons.
        public static let controlVisualHeight: CGFloat = 32
        /// 44 pt — minimum Apple HIG invisible interactive hit target.
        public static let minHitTarget: CGFloat = 44
    }

    // MARK: - Continuous Concentric Corner Radii

    public enum Radius {
        /// 8 pt — compact inline badges and micro-pills.
        public static let micro: CGFloat = 8
        /// 12 pt — inner controls, icon tiles, and buttons nested inside a card.
        public static let control: CGFloat = 12
        /// 14 pt — nested sub-containers, metric trays, and bucket rows.
        public static let inner: CGFloat = 14
        /// 20 pt — primary content-layer `SapphireGlassCard` containers.
        public static let card: CGFloat = 20
        /// 24 pt — modal sheets and prominent floating bars.
        public static let sheet: CGFloat = 24

        /// Computes a concentric inner radius (`max(micro, outer - padding)`).
        public static func concentricInner(outer: CGFloat, padding: CGFloat) -> CGFloat {
            max(micro, outer - padding)
        }
    }

    // MARK: - Single Font Family, Dynamic-Type-Safe Typography

    public enum Typography {
        // Level 1: Hero / Title
        public static let screenTitle: Font = .title2.weight(.bold)
        public static let heroTitle: Font = .headline.weight(.semibold)
        public static let sectionTitle: Font = .subheadline.weight(.semibold)

        // Level 2: Primary Body / Value
        public static let body: Font = .footnote
        public static let primaryLabel: Font = .subheadline.weight(.semibold)
        public static let primaryValue: Font = .subheadline.weight(.semibold).monospacedDigit()
        public static let metricHero: Font = .title2.weight(.bold).monospacedDigit()

        // Level 3: Secondary Caption / Label
        public static let secondary: Font = .caption
        public static let caption: Font = .caption2
        public static let compactValue: Font = .caption2.weight(.semibold).monospacedDigit()
    }

    // MARK: - Motion

    public enum Motion {
        /// Brisk 0.22s spring for state transitions (bypassed when Reduce Motion is enabled).
        public static let standard: Animation = .snappy(duration: 0.22)
        /// Crisp 0.18s easeOut for micro-feedback and filter toggles.
        public static let quick: Animation = .easeOut(duration: 0.18)
    }
}

// MARK: - DesignTheme (Locked Obsidian-Sapphire Dark Theme)

public struct DesignTheme: Sendable, Equatable {

    // Content-Layer Surfaces
    public let canvas: Color
    public let surface: Color
    public let surfaceElevated: Color
    public let traySurface: Color
    public let opaqueCardFallback: Color
    public let hairline: Color

    // Subtle static sapphire accents
    public let canvasWashPrimary: Color
    public let canvasWashSecondary: Color

    // Card Specular Border Tokens
    public let cardBorder: Color
    public let cardBorderWidth: CGFloat
    public let cardShadow: Color
    public let cardShadowRadius: CGFloat

    // Concentric Curvature & Single Font Design
    public let cardRadius: CGFloat
    public let innerRadius: CGFloat
    public let controlRadius: CGFloat
    public let headerFontDesign: Font.Design

    // Semantic Inks (WCAG AA >= 4.5:1 on dark obsidian-navy)
    public let textPrimary: Color
    public let textSecondary: Color
    public let textTertiary: Color

    // Brand Sapphire Accent
    public let accent: Color
    public let accentGlow: Color
    public let accentDeep: Color
    public let accentSubtle: Color
    public let onAccent: Color

    // Functional Market Status (always paired with SF Symbols or text)
    public let positive: Color
    public let negative: Color
    public let warning: Color
    public let onStatusFill: Color

    // Metadata (locked dark)
    public let isLight: Bool = false
    public let isPureBlackOLED: Bool = false
    public let increaseContrast: Bool

    public var heroTitleFont: Font {
        .system(.headline, design: .default, weight: .semibold)
    }

    public var sectionTitleFont: Font {
        .system(.subheadline, design: .default, weight: .semibold)
    }

    public static func resolve(
        colorBlindSafe: Bool = false,
        increaseContrast: Bool = false
    ) -> DesignTheme {
        let positiveHex = colorBlindSafe ? ObsidianSapphireHex.positiveColorBlind : ObsidianSapphireHex.positive
        let negativeHex = colorBlindSafe ? ObsidianSapphireHex.negativeColorBlind : ObsidianSapphireHex.negative
        let warningHex = colorBlindSafe ? ObsidianSapphireHex.warningColorBlind : ObsidianSapphireHex.warning

        let textSecondaryHex = increaseContrast
            ? ObsidianSapphireHex.textSecondaryHighContrast
            : ObsidianSapphireHex.textSecondary
        let textTertiaryHex = increaseContrast
            ? ObsidianSapphireHex.textTertiaryHighContrast
            : ObsidianSapphireHex.textTertiary

        let accent = Color(hex: ObsidianSapphireHex.sapphireAccent)

        return DesignTheme(
            canvas: Color(hex: ObsidianSapphireHex.baseCanvas),
            surface: Color(hex: ObsidianSapphireHex.cardOpaque, opacity: 0.34),
            surfaceElevated: Color(hex: ObsidianSapphireHex.elevatedSurface, opacity: 0.42),
            traySurface: Color(hex: ObsidianSapphireHex.traySurface, opacity: 0.40),
            opaqueCardFallback: Color(hex: ObsidianSapphireHex.cardOpaque),
            hairline: Color(hex: ObsidianSapphireHex.icySpecular, opacity: increaseContrast ? 0.36 : 0.22),
            canvasWashPrimary: Color(hex: ObsidianSapphireHex.sapphireDeep, opacity: 0.22),
            canvasWashSecondary: Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.08),
            cardBorder: Color(hex: ObsidianSapphireHex.icySpecular, opacity: increaseContrast ? 0.50 : 0.36),
            cardBorderWidth: increaseContrast ? 1.25 : 1.0,
            cardShadow: .clear,
            cardShadowRadius: 0,
            cardRadius: DesignTokens.Radius.card,
            innerRadius: DesignTokens.Radius.inner,
            controlRadius: DesignTokens.Radius.control,
            headerFontDesign: .default,
            textPrimary: Color(hex: ObsidianSapphireHex.textPrimary),
            textSecondary: Color(hex: textSecondaryHex),
            textTertiary: Color(hex: textTertiaryHex),
            accent: accent,
            accentGlow: Color(hex: ObsidianSapphireHex.sapphireGlow),
            accentDeep: Color(hex: ObsidianSapphireHex.sapphireDeep),
            accentSubtle: accent.opacity(0.20),
            onAccent: .white,
            positive: Color(hex: positiveHex),
            negative: Color(hex: negativeHex),
            warning: Color(hex: warningHex),
            onStatusFill: .white,
            increaseContrast: increaseContrast
        )
    }
}

// MARK: - SwiftUI Environment Integration

private struct DesignThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: DesignTheme = .resolve()
}

public extension EnvironmentValues {
    var designTheme: DesignTheme {
        get { self[DesignThemeEnvironmentKey.self] }
        set { self[DesignThemeEnvironmentKey.self] = newValue }
    }
}

// MARK: - Layer 1: Content-Layer Static SapphireGlassCard (Zero Live Blur, Zero Per-Row Shadows)

/// Reusable Obsidian-Sapphire glass-look card for Content-Layer rows and cards.
/// Uses a static translucent dark-navy fill and thin icy-white/cyan specular border.
/// Zero `.glassEffect`, zero `Material`, zero live blur, zero per-row drop shadows (60fps on iPhone 12).
public struct SapphireGlassCardModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.designTheme) private var theme

    let cornerRadius: CGFloat
    let accentBorder: Color?
    let isHighlighted: Bool

    public init(
        cornerRadius: CGFloat = DesignTokens.Radius.card,
        accentBorder: Color? = nil,
        isHighlighted: Bool = false
    ) {
        self.cornerRadius = cornerRadius
        self.accentBorder = accentBorder
        self.isHighlighted = isHighlighted
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let borderWidth = isHighlighted ? max(1.5, theme.cardBorderWidth + 0.35) : max(1.25, theme.cardBorderWidth)

        content
            .background {
                if reduceTransparency {
                    shape.fill(theme.opaqueCardFallback)
                } else {
                    ZStack {
                        shape.fill(
                            LinearGradient(
                                colors: [
                                    Color(hex: ObsidianSapphireHex.cardTop, opacity: 0.24),
                                    Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.36)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        // Subtle top-edge inner specular glass sheen
                        shape.fill(
                            LinearGradient(
                                stops: [
                                    .init(color: Color.white.opacity(0.20), location: 0.0),
                                    .init(color: Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.07), location: 0.20),
                                    .init(color: Color.clear, location: 0.48)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                    }
                }
            }
            .overlay {
                if let accentBorder {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.68),
                                    accentBorder.opacity(0.78),
                                    accentBorder.opacity(0.36),
                                    Color.white.opacity(0.22)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: borderWidth
                        )
                        .allowsHitTesting(false)
                } else {
                    shape
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(theme.increaseContrast ? 0.78 : 0.66),
                                    Color(hex: ObsidianSapphireHex.icySpecular, opacity: theme.increaseContrast ? 0.54 : 0.42),
                                    Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.22),
                                    Color.white.opacity(theme.increaseContrast ? 0.32 : 0.18)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            lineWidth: borderWidth
                        )
                        .allowsHitTesting(false)
                }
            }
            .shadow(
                color: isHighlighted ? Color(hex: ObsidianSapphireHex.sapphireGlow, opacity: 0.44) : .clear,
                radius: isHighlighted ? 12 : 0,
                x: 0,
                y: 0
            )
    }
}

/// Content-layer surface modifier:
/// - `elevated: false` renders a full `SapphireGlassCard`
/// - `elevated: true` renders a quiet static dark-navy inset tray (prevents card-inside-card glass)
public struct ContentCardSurfaceModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.designTheme) private var theme

    let elevated: Bool
    let cornerRadius: CGFloat
    let accentBorder: Color?

    public init(elevated: Bool = false, cornerRadius: CGFloat = DesignTokens.Radius.card, accentBorder: Color? = nil) {
        self.elevated = elevated
        self.cornerRadius = cornerRadius
        self.accentBorder = accentBorder
    }

    public func body(content: Content) -> some View {
        if !elevated {
            content.sapphireGlassCard(
                cornerRadius: cornerRadius,
                accentBorder: accentBorder
            )
        } else {
            let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            let fill = reduceTransparency
                ? Color(hex: ObsidianSapphireHex.elevatedSurface)
                : theme.traySurface
            let border = accentBorder ?? theme.hairline
            content
                .background(shape.fill(fill))
                .overlay(
                    shape
                        .strokeBorder(border, lineWidth: 0.85)
                        .allowsHitTesting(false)
                )
        }
    }
}

/// Background modifier for tab roots and pushed detail screens / forms inside NavigationStack.
/// Renders `SapphireRootBackdropView()` directly behind the NavigationStack's content so iOS 26
/// `UITabBarController` / `UINavigationController` containers can never obscure the sapphire waves
/// with an opaque black systemBackground.
public struct ThemedCanvasBackgroundModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.designTheme) private var theme

    let isTabRoot: Bool

    public init(isTabRoot: Bool = false) {
        self.isTabRoot = isTabRoot
    }

    public func body(content: Content) -> some View {
        content
            .background {
                if reduceTransparency {
                    theme.canvas.ignoresSafeArea()
                } else if isTabRoot {
                    SapphireRootBackdropView()
                } else {
                    ZStack {
                        SapphireRootBackdropView()
                        Color(hex: ObsidianSapphireHex.baseCanvas, opacity: 0.36)
                            .ignoresSafeArea()
                    }
                }
            }
            .transparentNavigationSurface()
    }
}

// MARK: - Layer 2: Control-Layer Native Liquid Glass Modifier

/// Variant selector for bespoke floating controls when no system Liquid Glass component fits.
public enum LiquidGlassControlVariant: Sendable {
    /// Default Liquid Glass for floating pills, segmented tracks, and toolbar clusters.
    case regular
    /// Clear Liquid Glass — use ONLY over visually rich charts/media.
    case clear
}

/// Applies native iOS 26+ `.glassEffect(_:in:)` strictly to Control-Layer floating chrome,
/// honoring Reduce Transparency and falling back cleanly to `.ultraThinMaterial` on iOS 17–25.
///
/// Modifier order rule: apply typography, padding, and frame modifiers BEFORE calling
/// `.liquidGlassControl(...)`; apply outer spacing/position AFTER it.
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
                .background(theme.opaqueCardFallback, in: shape)
                .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.75))
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                nativeGlassBody(content)
                    .overlay {
                        specularRimOverlay
                    }
            } else {
                legacyMaterialBody(content)
            }
            #else
            legacyMaterialBody(content)
            #endif
        }
    }

    private var specularRimOverlay: some View {
        shape
            .strokeBorder(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.65),
                        Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.40),
                        Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.18),
                        Color.white.opacity(0.16)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                lineWidth: 1.2
            )
            .allowsHitTesting(false)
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
            .background(.ultraThinMaterial, in: shape)
            .overlay {
                shape
                    .fill((tint ?? Color(hex: ObsidianSapphireHex.cardOpaque)).opacity(tint != nil ? 0.24 : 0.22))
                    .allowsHitTesting(false)
            }
            .overlay {
                specularRimOverlay
            }
    }
}

// MARK: - View Conveniences

public extension View {
    /// Static Obsidian-Sapphire glass-look card surface for Content-Layer cards and rows.
    /// Zero live blur, zero `Material`, zero per-row drop shadows (60fps on iPhone 12).
    func sapphireGlassCard(
        cornerRadius: CGFloat = DesignTokens.Radius.card,
        accentBorder: Color? = nil,
        isHighlighted: Bool = false
    ) -> some View {
        modifier(
            SapphireGlassCardModifier(
                cornerRadius: cornerRadius,
                accentBorder: accentBorder,
                isHighlighted: isHighlighted
            )
        )
    }

    /// Content-layer surface: `elevated: false` uses `SapphireGlassCard`; `elevated: true` uses a
    /// static dark-navy inset tray so inner panels never stack glass-on-glass.
    func contentCardSurface(
        elevated: Bool = false,
        cornerRadius: CGFloat = DesignTokens.Radius.card,
        accentBorder: Color? = nil
    ) -> some View {
        modifier(ContentCardSurfaceModifier(elevated: elevated, cornerRadius: cornerRadius, accentBorder: accentBorder))
    }

    /// Transparent navigation container over the single pinned root `SapphireRootBackdropView`.
    /// Use `isTabRoot: true` on the 5 top-level tab screens and `false` on pushed detail views.
    func themedCanvasBackground(isTabRoot: Bool = false) -> some View {
        modifier(ThemedCanvasBackgroundModifier(isTabRoot: isTabRoot))
    }

    /// Applies the canonical Obsidian-Sapphire backdrop to modal sheets (`.sheet`).
    func sapphireSheetBackdrop() -> some View {
        self
            .presentationBackground {
                SapphireRootBackdropView()
            }
            .preferredColorScheme(.dark)
    }

    /// Native Liquid Glass surface strictly for Control-Layer floating pills and chrome.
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

    /// Enables iOS 26+ native tab bar minimization on scroll when available.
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
                .containerBackground(Color.clear, for: .navigation)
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
            Color(hex: ObsidianSapphireHex.baseCanvas)
            if !reduceTransparency {
                Image("SapphireBackdrop")
                    .resizable()
                    .scaledToFill()
                    .saturation(1.28)
                    .contrast(1.10)
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                    .clipped()

                // Vivid static electric-sapphire & cyan luminous ribbon blooms (#0066FF -> #00E5FF)
                RadialGradient(
                    colors: [
                        Color(hex: 0x00E5FF, opacity: 0.24),
                        Color(hex: 0x0066FF, opacity: 0.14),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.85, y: 0.16),
                    startRadius: 12,
                    endRadius: 320
                )
                .blendMode(.screen)

                RadialGradient(
                    colors: [
                        Color(hex: 0x00C6FF, opacity: 0.22),
                        Color(hex: 0x0066FF, opacity: 0.12),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.18, y: 0.54),
                    startRadius: 16,
                    endRadius: 340
                )
                .blendMode(.screen)

                RadialGradient(
                    colors: [
                        Color(hex: 0x00E5FF, opacity: 0.20),
                        Color(hex: 0x0070FF, opacity: 0.12),
                        Color.clear
                    ],
                    center: UnitPoint(x: 0.78, y: 0.84),
                    startRadius: 12,
                    endRadius: 300
                )
                .blendMode(.screen)

                LinearGradient(
                    stops: [
                        .init(color: Color(hex: ObsidianSapphireHex.baseCanvas, opacity: 0.12), location: 0.0),
                        .init(color: Color(hex: ObsidianSapphireHex.baseCanvas, opacity: 0.04), location: 0.45),
                        .init(color: Color(hex: ObsidianSapphireHex.baseCanvas, opacity: 0.18), location: 1.0)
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
