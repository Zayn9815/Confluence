import SwiftUI

// MARK: - SDK-Safe GlassEffectContainer Wrapper (Control Layer Only)

/// Groups adjacent floating Liquid Glass chrome inside `GlassEffectContainer(spacing:)` on iOS 26+,
/// falling back cleanly to plain content on iOS 17–25 so CI on Xcode 16 / macos-15 builds cleanly.
public struct SapphireGlassContainer<Content: View>: View {
    let spacing: CGFloat
    @ViewBuilder let content: () -> Content

    public init(spacing: CGFloat = DesignTokens.Spacing.xs, @ViewBuilder content: @escaping () -> Content) {
        self.spacing = spacing
        self.content = content
    }

    public var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

// MARK: - Control-Layer Liquid Glass Surface Modifier

/// SDK-safe iOS 26+ Liquid Glass modifier for floating chrome controls (overlays, HUDs, toolbars),
/// with Reduce Transparency opaque fallback and `.ultraThinMaterial` fallback on iOS 17–25.
public struct ConfluenceLiquidGlassSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.designTheme) private var theme

    let cornerRadius: CGFloat
    let borderColorOverride: Color?

    public init(cornerRadius: CGFloat = DesignTokens.Radius.control, borderColor: Color? = nil) {
        self.cornerRadius = cornerRadius
        self.borderColorOverride = borderColor
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if reduceTransparency {
            content
                .background(theme.opaqueCardFallback, in: shape)
                .overlay(shape.strokeBorder(borderColorOverride ?? theme.hairline, lineWidth: 0.75))
        } else {
            content.liquidGlassControl(
                .regular,
                in: shape,
                interactive: false,
                tint: borderColorOverride
            )
        }
    }
}

// MARK: - Shared Obsidian-Sapphire Chrome Components (Mockup-Matched)

/// Flat tinted rounded-square SF Symbol icon tile used in tab headers, Settings rows, and Notifications cards.
public struct SapphireIconTile: View {
    public let systemImage: String
    public let tint: Color
    public let size: CGFloat
    public let cornerRadius: CGFloat

    public init(
        systemImage: String,
        tint: Color = Color(hex: ObsidianSapphireHex.sapphireAccent),
        size: CGFloat = 40,
        cornerRadius: CGFloat = DesignTokens.Radius.control
    ) {
        self.systemImage = systemImage
        self.tint = tint
        self.size = size
        self.cornerRadius = cornerRadius
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [tint.opacity(0.38), tint.opacity(0.16)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: systemImage)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .overlay(
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.42), tint.opacity(0.45), Color.white.opacity(0.14)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
        )
        .accessibilityHidden(true)
    }
}

/// Glowing sapphire active pill chrome for segmented controls, timeframe strips, and filter chips.
/// Keeps the glow strictly on the active/selected element (never stacked on every scrolling card).
public struct SapphireActivePillModifier: ViewModifier {
    let isSelected: Bool
    let accent: Color

    public init(isSelected: Bool, accent: Color = Color(hex: ObsidianSapphireHex.sapphireAccent)) {
        self.isSelected = isSelected
        self.accent = accent
    }

    public func body(content: Content) -> some View {
        if isSelected {
            content
                .background(
                    Capsule()
                        .fill(
                            LinearGradient(
                                colors: [
                                    accent.opacity(0.95),
                                    Color(hex: ObsidianSapphireHex.sapphireDeep, opacity: 0.92)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.70),
                                    Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.55),
                                    accent.opacity(0.35)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1.0
                        )
                        .allowsHitTesting(false)
                )
                .shadow(color: accent.opacity(0.45), radius: 8, x: 0, y: 0)
        } else {
            content
        }
    }
}

/// Consistent screen header block matching the reference mockups (Sapphire icon tile + bold title + subtitle).
public struct SapphireScreenHeader: View {
    public let systemImage: String
    public let title: String
    public let subtitle: String?
    public let tint: Color

    @Environment(\.designTheme) private var theme

    public init(
        systemImage: String,
        title: String,
        subtitle: String? = nil,
        tint: Color = Color(hex: ObsidianSapphireHex.sapphireAccent)
    ) {
        self.systemImage = systemImage
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
    }

    public var body: some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            SapphireIconTile(systemImage: systemImage, tint: tint, size: 44, cornerRadius: DesignTokens.Radius.inner)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.Typography.screenTitle)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Interactive pill filter button with Control-Layer Liquid Glass and 44pt minimum hit target.
public struct SapphireFilterPillButton: View {
    public let title: String
    public let systemImage: String?
    public let isSelected: Bool
    public let action: () -> Void

    @Environment(\.designTheme) private var theme

    public init(
        title: String,
        systemImage: String? = nil,
        isSelected: Bool,
        action: @escaping () -> Void
    ) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.caption.weight(.semibold))
                }
                Text(title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(isSelected ? .white : theme.textSecondary)
            .padding(.horizontal, DesignTokens.Spacing.md)
            .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
            .sapphireActivePill(isSelected: isSelected)
            .modifier(UnselectedPillGlassModifier(isSelected: isSelected))
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct UnselectedPillGlassModifier: ViewModifier {
    let isSelected: Bool

    func body(content: Content) -> some View {
        if isSelected {
            content
        } else {
            content.liquidGlassControl(.regular, interactive: true)
        }
    }
}

public extension View {
    func confluenceLiquidGlass(
        cornerRadius: CGFloat = DesignTokens.Radius.control,
        borderColor: Color? = nil
    ) -> some View {
        modifier(ConfluenceLiquidGlassSurface(cornerRadius: cornerRadius, borderColor: borderColor))
    }

    func sapphireActivePill(
        isSelected: Bool,
        accent: Color = Color(hex: ObsidianSapphireHex.sapphireAccent)
    ) -> some View {
        modifier(SapphireActivePillModifier(isSelected: isSelected, accent: accent))
    }
}
