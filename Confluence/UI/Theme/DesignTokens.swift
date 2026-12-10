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

        /// 32 pt — slim visible height for pills, filter chips, and compact action buttons.
        public static let controlVisualHeight: CGFloat = 32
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

    /// Strict 3-level typographic hierarchy stepped down one semantic notch for crisp terminal density.
    /// Never hardcode pixel sizes; apply `.monospacedDigit()` on all live numbers.
    public enum Typography {
        // Level 1: Hero / Title
        public static let heroTitle: Font = .title3.weight(.semibold)
        public static let sectionTitle: Font = .headline.weight(.semibold)

        // Level 2: Primary Body / Value
        public static let body: Font = .subheadline
        public static let primaryLabel: Font = .subheadline.weight(.semibold)
        public static let primaryValue: Font = .subheadline.weight(.semibold).monospacedDigit()

        // Level 3: Secondary Caption / Label
        public static let secondary: Font = .footnote
        public static let caption: Font = .caption
        public static let compactValue: Font = .caption.weight(.medium).monospacedDigit()
    }

    // MARK: - Motion

    public enum Motion {
        /// Brisk 0.22s spring for state transitions (always bypassed when Reduce Motion is enabled).
        public static let standard: Animation = .snappy(duration: 0.22)
        /// Crisp 0.18s easeOut for micro-feedback and disclosure toggles.
        public static let quick: Animation = .easeOut(duration: 0.18)
    }
}

// MARK: - DesignTheme (Semantic Dark-First Surfaces + Single Accent)

/// Resolved, immutable color tokens for Confluence's Content Layer and functional semantics.
/// Adapts automatically to Dark Mode (default institutional dark), OLED Pure Black,
/// Light Mode, Increase Contrast, and Okabe-Ito Color-Blind Safe mode.
public struct DesignTheme: Sendable, Equatable {

    // Content-Layer Semantic Surfaces (solid, zero fake blur)
    public let canvas: Color
    public let surface: Color
    public let surfaceElevated: Color
    public let hairline: Color

    // Semantic Inks (legible across Dark/Light, Increase Contrast, and Liquid Glass slider)
    public let textPrimary: Color
    public let textSecondary: Color
    public let textTertiary: Color

    // Single Brand Accent (Champagne Gold)
    public let accent: Color
    public let accentSubtle: Color
    public let onAccent: Color

    // Functional Market Status (always pair with SF Symbols or explicit text)
    public let positive: Color
    public let negative: Color
    public let warning: Color
    public let onStatusFill: Color

    // Metadata
    public let isLight: Bool
    public let isPureBlackOLED: Bool
    public let increaseContrast: Bool

    public static func resolve(
        colorScheme: ColorScheme,
        pureBlackOLED: Bool = false,
        colorBlindSafe: Bool = false,
        increaseContrast: Bool = false
    ) -> DesignTheme {
        let isLight = (colorScheme == .light)
        let isOLED = (!isLight && pureBlackOLED)

        // 1. Semantic Surfaces (calm tonal steps, zero neon borders)
        let canvas: Color
        let surface: Color
        let surfaceElevated: Color
        let hairline: Color

        if isLight {
            canvas = Color(.systemGroupedBackground)
            surface = Color(.secondarySystemGroupedBackground)
            surfaceElevated = Color(.tertiarySystemGroupedBackground)
            hairline = Color(.separator).opacity(increaseContrast ? 0.65 : 0.35)
        } else if isOLED {
            canvas = Color(hex: 0x000000)
            surface = Color(hex: 0x0D1015)
            surfaceElevated = Color(hex: 0x161B24)
            hairline = Color.white.opacity(increaseContrast ? 0.28 : 0.10)
        } else {
            canvas = Color(hex: 0x090B0F)
            surface = Color(hex: 0x12161E)
            surfaceElevated = Color(hex: 0x1B212D)
            hairline = Color.white.opacity(increaseContrast ? 0.26 : 0.09)
        }

        // 2. Semantic Inks (WCAG AA >= 4.5:1 verified against surfaces)
        let textPrimary: Color = .primary
        let textSecondary: Color = increaseContrast ? .primary.opacity(0.85) : .secondary
        let textTertiary: Color = isLight
            ? Color(hex: increaseContrast ? 0x374151 : 0x526075)
            : Color(hex: increaseContrast ? 0xA8B5C9 : 0x8490A4)

        // 3. Single Brand Accent: Champagne Gold (WCAG AA dark & light)
        let accent = isLight ? Color(hex: 0x8A6310) : Color(hex: 0xE6BE68)
        let accentSubtle = accent.opacity(isLight ? 0.12 : 0.16)
        let onAccent: Color = isLight ? .white : Color(hex: 0x090B0F)

        // 4. Functional Status Colors (Okabe-Ito color-blind safe option)
        let positive: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0x00669E) : Color(hex: 0x56B4E9))
            : (isLight ? Color(hex: 0x15803D) : Color(hex: 0x10B981))
        let negative: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0xB84B00) : Color(hex: 0xFB923C))
            : (isLight ? Color(hex: 0xB91C1C) : Color(hex: 0xF43F5E))
        let warning: Color = colorBlindSafe
            ? (isLight ? Color(hex: 0x9A6700) : Color(hex: 0xE69F00))
            : (isLight ? Color(hex: 0xA14B08) : Color(hex: 0xF5B942))
        let onStatusFill: Color = isLight ? .white : Color(hex: 0x090B0F)

        return DesignTheme(
            canvas: canvas,
            surface: surface,
            surfaceElevated: surfaceElevated,
            hairline: hairline,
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

// MARK: - Layer 1: Content-Layer Surface Modifiers (Solid / Semantic, Zero Glass)

public struct ContentCardSurfaceModifier: ViewModifier {
    @Environment(\.designTheme) private var theme

    let elevated: Bool
    let cornerRadius: CGFloat

    public init(elevated: Bool = false, cornerRadius: CGFloat = DesignTokens.Radius.card) {
        self.elevated = elevated
        self.cornerRadius = cornerRadius
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(elevated ? theme.surfaceElevated : theme.surface, in: shape)
            .overlay {
                if theme.increaseContrast || theme.isPureBlackOLED {
                    shape.strokeBorder(theme.hairline, lineWidth: 0.75)
                }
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
    /// Solid semantic Content-Layer card surface (zero glass, concentric corners).
    func contentCardSurface(
        elevated: Bool = false,
        cornerRadius: CGFloat = DesignTokens.Radius.card
    ) -> some View {
        modifier(ContentCardSurfaceModifier(elevated: elevated, cornerRadius: cornerRadius))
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
}
