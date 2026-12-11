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
                        colors: [
                            tint.opacity(0.42),
                            Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.48)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            shape
                .fill(
                    LinearGradient(
                        stops: [
                            .init(color: Color.white.opacity(0.32), location: 0.0),
                            .init(color: Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.12), location: 0.30),
                            .init(color: Color.clear, location: 0.62)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            Image(systemName: systemImage)
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(
                    LinearGradient(
                        colors: [.white, Color(hex: ObsidianSapphireHex.icySpecular)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        }
        .frame(width: size, height: size)
        .overlay(
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.74),
                            Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.54),
                            tint.opacity(0.36),
                            Color.white.opacity(0.24)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.25
                )
        )
        .shadow(color: tint.opacity(0.36), radius: 10, x: 0, y: 2)
        .accessibilityHidden(true)
    }
}

/// Visual style for selected segmented capsules and active filter pills.
public enum SapphireActivePillStyle: Sendable {
    /// Illuminated frosty ice-blue glass with bright top/bottom specular highlights (e.g. `Strong (4)`).
    case icyGlass
    /// Vibrant glowing electric-blue to cyan capsule (`#0070FF -> #00C6FF`, e.g. `Signals`, `15m`, `Scan Now`).
    case sapphireGlow
}

/// Glowing active pill chrome for segmented controls, timeframe strips, and filter chips.
/// Keeps the glow strictly on the active/selected element (never stacked on every scrolling card).
public struct SapphireActivePillModifier: ViewModifier {
    let isSelected: Bool
    let accent: Color
    let style: SapphireActivePillStyle

    public init(
        isSelected: Bool,
        accent: Color = Color(hex: ObsidianSapphireHex.sapphireAccent),
        style: SapphireActivePillStyle = .icyGlass
    ) {
        self.isSelected = isSelected
        self.accent = accent
        self.style = style
    }

    public func body(content: Content) -> some View {
        if isSelected {
            switch style {
            case .icyGlass:
                content
                    .background(
                        ZStack {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        stops: [
                                            .init(color: Color.white.opacity(0.54), location: 0.0),
                                            .init(color: Color(hex: ObsidianSapphireHex.sapphireGlow, opacity: 0.42), location: 0.25),
                                            .init(color: Color(hex: 0x0C2A6B, opacity: 0.50), location: 0.55),
                                            .init(color: Color(hex: ObsidianSapphireHex.sapphireGlow, opacity: 0.40), location: 0.82),
                                            .init(color: Color.white.opacity(0.46), location: 1.0)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.90),
                                        Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.65),
                                        Color.white.opacity(0.72)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.3
                            )
                            .allowsHitTesting(false)
                    )
                    .shadow(color: Color(hex: ObsidianSapphireHex.sapphireGlow, opacity: 0.45), radius: 12, x: 0, y: 0)

            case .sapphireGlow:
                content
                    .background(
                        ZStack {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [
                                            Color(hex: 0x00C6FF, opacity: 0.92),
                                            Color(hex: 0x0070FF, opacity: 0.94),
                                            Color(hex: 0x0052CC, opacity: 0.95)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                            // Specular top-edge highlight band
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        stops: [
                                            .init(color: Color.white.opacity(0.42), location: 0.0),
                                            .init(color: Color.clear, location: 0.45)
                                        ],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    )
                                )
                        }
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [
                                        Color.white.opacity(0.92),
                                        Color(hex: ObsidianSapphireHex.icySpecular, opacity: 0.72),
                                        Color.white.opacity(0.45)
                                    ],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1.3
                            )
                            .allowsHitTesting(false)
                    )
                    .shadow(color: Color(hex: 0x00A8FF, opacity: 0.62), radius: 12, x: 0, y: 1)
            }
        } else {
            content
        }
    }
}

/// Consistent screen header block matching the reference mockups (Sapphire icon tile + bold title + subtitle + optional trailing glass controls).
public struct SapphireScreenHeader<Trailing: View>: View {
    public let systemImage: String
    public let title: String
    public let subtitle: String?
    public let tint: Color
    @ViewBuilder public let trailing: () -> Trailing

    @Environment(\.designTheme) private var theme

    public init(
        systemImage: String,
        title: String,
        subtitle: String? = nil,
        tint: Color = Color(hex: ObsidianSapphireHex.sapphireAccent),
        @ViewBuilder trailing: @escaping () -> Trailing
    ) {
        self.systemImage = systemImage
        self.title = title
        self.subtitle = subtitle
        self.tint = tint
        self.trailing = trailing
    }

    public var body: some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            SapphireIconTile(systemImage: systemImage, tint: tint, size: 44, cornerRadius: DesignTokens.Radius.inner)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.Typography.screenTitle)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: DesignTokens.Spacing.xs)
            trailing()
        }
    }
}

public extension SapphireScreenHeader where Trailing == EmptyView {
    init(
        systemImage: String,
        title: String,
        subtitle: String? = nil,
        tint: Color = Color(hex: ObsidianSapphireHex.sapphireAccent)
    ) {
        self.init(systemImage: systemImage, title: title, subtitle: subtitle, tint: tint) {
            EmptyView()
        }
    }
}

/// Circular Liquid Glass header action button (40pt visual circle inside a 44pt minimum tap target).
public struct SapphireHeaderCircleButton: View {
    public let systemImage: String
    public let isLoading: Bool
    public let isActive: Bool
    public let accessibilityLabel: String
    public let action: () -> Void

    @Environment(\.designTheme) private var theme

    public init(
        systemImage: String,
        isLoading: Bool = false,
        isActive: Bool = false,
        accessibilityLabel: String,
        action: @escaping () -> Void
    ) {
        self.systemImage = systemImage
        self.isLoading = isLoading
        self.isActive = isActive
        self.accessibilityLabel = accessibilityLabel
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: systemImage)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? theme.accentGlow : .white)
                }
            }
            .frame(width: 40, height: 40)
            .background(
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                Color.white.opacity(0.16),
                                Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: isActive ? 0.28 : 0.14),
                                Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.34)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            )
            .liquidGlassControl(.regular, in: Circle(), interactive: true, tint: isActive ? theme.accent.opacity(0.32) : nil)
            .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(isLoading)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Compact toggleable frosted-glass search bar shown only when the user taps the Search header icon.
public struct SapphireInlineSearchBar: View {
    @Binding public var text: String
    public let prompt: String
    public let onDismiss: () -> Void

    @Environment(\.designTheme) private var theme

    public init(text: Binding<String>, prompt: String, onDismiss: @escaping () -> Void) {
        self._text = text
        self.prompt = prompt
        self.onDismiss = onDismiss
    }

    public var body: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(theme.textSecondary)
            TextField(prompt, text: $text)
                .font(.subheadline)
                .foregroundStyle(theme.textPrimary)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled(true)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
            Button("Done") {
                text = ""
                onDismiss()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(theme.accentGlow)
            .buttonStyle(.plain)
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .frame(minHeight: 40)
        .liquidGlassControl(.regular, in: Capsule(), interactive: true)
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
            .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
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
        accent: Color = Color(hex: ObsidianSapphireHex.sapphireAccent),
        style: SapphireActivePillStyle = .icyGlass
    ) -> some View {
        modifier(SapphireActivePillModifier(isSelected: isSelected, accent: accent, style: style))
    }
}
