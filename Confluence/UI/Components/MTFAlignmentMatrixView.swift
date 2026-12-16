import SwiftUI
import SignalEngine

// MARK: - MTFAlignmentMatrixView (iOS 27 Content-Layer Multi-Timeframe Alignment Matrix)

/// Displays multi-timeframe directional alignment (`15m / 1H / 4H / 1D`) in either a compact
/// single-row footer matrix (Signal Cards / Chart Header) or a full breakdown card (Signal Detail Sheet).
/// Strictly Content-Layer (solid semantic surfaces, zero glass/blur) and never uses color-only cues.
public struct MTFAlignmentMatrixView: View {
    public let snapshot: MTFConfluenceSnapshot?
    public let compact: Bool

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(snapshot: MTFConfluenceSnapshot?, compact: Bool = true) {
        self.snapshot = snapshot
        self.compact = compact
    }

    public var body: some View {
        if let snapshot, !snapshot.timeframes.isEmpty {
            if compact {
                compactRow(snapshot: snapshot)
            } else {
                detailCard(snapshot: snapshot)
            }
        }
    }

    // MARK: - Compact Single-Row Matrix

    private func compactRow(snapshot: MTFConfluenceSnapshot) -> some View {
        let alignmentColor = alignmentAccent(for: snapshot)
        return HStack(spacing: DesignTokens.Spacing.xxs) {
            ForEach(snapshot.timeframes) { tf in
                let style = biasVisuals(for: tf)
                HStack(spacing: 2) {
                    Text(tf.timeframe.displayLabel)
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(tf.isAvailable ? style.color : theme.textTertiary)
                        .lineLimit(1)
                    Image(systemName: style.icon)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(style.color)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, DesignTokens.Spacing.xs)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background(
                    tf.isAvailable && tf.direction != .neutral
                        ? style.color.opacity(0.14)
                        : theme.surfaceElevated,
                    in: Capsule()
                )
                .fixedSize(horizontal: true, vertical: false)
            }

            if snapshot.availableCount > 0 {
                Text("\(snapshot.alignedCount)/\(snapshot.availableCount)")
                    .font(DesignTokens.Typography.compactValue.weight(.bold))
                    .foregroundStyle(alignmentColor)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(alignmentColor.opacity(0.14), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(compactAccessibilitySummary(snapshot: snapshot))
    }

    // MARK: - Expanded Detail Breakdown Card

    private func detailCard(snapshot: MTFConfluenceSnapshot) -> some View {
        let alignmentColor = alignmentAccent(for: snapshot)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Label("MTF Alignment", systemImage: "square.stack.3d.up.fill")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)

                Spacer(minLength: DesignTokens.Spacing.xs)

                if snapshot.availableCount > 0 {
                    Text("\(snapshot.alignedCount)/\(snapshot.availableCount) Aligned")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(alignmentColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(alignmentColor.opacity(0.14), in: Capsule())
                }
            }

            VStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(snapshot.timeframes) { tf in
                    timeframeDetailRow(tf)
                }
            }

            if !snapshot.summaryText.isEmpty {
                Text(snapshot.summaryText)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if snapshot.usedHTFFallback {
                Label("Some higher-timeframe bars unavailable; aligned on active frames", systemImage: "info.circle")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func timeframeDetailRow(_ tf: TimeframeBiasSnapshot) -> some View {
        let style = biasVisuals(for: tf)
        let biasText = tf.isAvailable ? tf.direction.rawValue.uppercased() : "N/A"
        let zoneText = tf.dealingZone.map { $0.rawValue.capitalized }

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(tf.timeframe.displayLabel)
                            .font(DesignTokens.Typography.compactValue.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                        Label(biasText, systemImage: style.icon)
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(style.color)
                    }
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if let regime = tf.regime {
                            Text(regime.badgeLabel)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.color(for: regime))
                        }
                        if let zoneText {
                            Text(tf.regime != nil ? "· \(zoneText)" : zoneText)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(tf.timeframe.displayLabel)
                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 34, alignment: .leading)

                    Label(biasText, systemImage: style.icon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(style.color)
                        .lineLimit(1)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(
                            tf.isAvailable && tf.direction != .neutral
                                ? style.color.opacity(0.14)
                                : theme.surface,
                            in: Capsule()
                        )

                    Spacer(minLength: DesignTokens.Spacing.xxs)

                    if let zoneText {
                        Text(zoneText)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }

                    if let regime = tf.regime {
                        let regimeColor = theme.color(for: regime)
                        Text(regime.badgeLabel)
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(regimeColor)
                            .lineLimit(1)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, 2)
                            .background(regimeColor.opacity(0.14), in: Capsule())
                    }
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel(tf))
    }

    // MARK: - Visual & Accessibility Helpers

    private func biasVisuals(for tf: TimeframeBiasSnapshot) -> (icon: String, color: Color) {
        guard tf.isAvailable else {
            return ("minus", theme.textTertiary)
        }
        switch tf.direction {
        case .long:
            return ("arrow.up.right", theme.positive)
        case .short:
            return ("arrow.down.right", theme.negative)
        case .neutral:
            return ("minus", theme.textTertiary)
        }
    }

    private func alignmentAccent(for snapshot: MTFConfluenceSnapshot) -> Color {
        guard snapshot.availableCount > 0 else { return theme.textTertiary }
        if snapshot.alignedCount >= snapshot.availableCount {
            return theme.positive
        }
        if snapshot.opposingCount > snapshot.alignedCount {
            return theme.warning
        }
        return theme.accent
    }

    private func compactAccessibilitySummary(snapshot: MTFConfluenceSnapshot) -> String {
        let tfSummary = snapshot.timeframes.map { tf in
            let dir = tf.isAvailable ? tf.direction.rawValue : "unavailable"
            return "\(tf.timeframe.displayLabel) \(dir)"
        }.joined(separator: ", ")
        return "Multi-timeframe alignment \(snapshot.alignedCount) of \(snapshot.availableCount) aligned: \(tfSummary)"
    }

    private func rowAccessibilityLabel(_ tf: TimeframeBiasSnapshot) -> String {
        var parts = [tf.timeframe.displayLabel]
        parts.append(tf.isAvailable ? tf.direction.rawValue : "unavailable")
        if let regime = tf.regime {
            parts.append(regime.badgeLabel)
        }
        if let zone = tf.dealingZone {
            parts.append("\(zone.rawValue) zone")
        }
        return parts.joined(separator: ", ")
    }
}

#Preview("MTFAlignmentMatrixView — Compact & Detail") {
    let sample = MTFConfluenceSnapshot(
        symbol: "BTC/USDT",
        referenceDirection: .long,
        timeframes: [
            TimeframeBiasSnapshot(
                timeframe: .m15,
                direction: .long,
                structureBias: .long,
                emaTrendDirection: .long,
                dealingZone: .discount,
                regime: .trending,
                rsi14: 58.2,
                barCount: 180,
                lastBarCloseEpochSeconds: 1_765_900_000,
                isAvailable: true
            ),
            TimeframeBiasSnapshot(
                timeframe: .h1,
                direction: .long,
                structureBias: .long,
                emaTrendDirection: .long,
                dealingZone: .discount,
                regime: .trending,
                rsi14: 61.4,
                barCount: 180,
                lastBarCloseEpochSeconds: 1_765_900_000,
                isAvailable: true
            ),
            TimeframeBiasSnapshot(
                timeframe: .h4,
                direction: .long,
                structureBias: .neutral,
                emaTrendDirection: .long,
                dealingZone: .equilibrium,
                regime: .meanReverting,
                rsi14: 52.0,
                barCount: 120,
                lastBarCloseEpochSeconds: 1_765_900_000,
                isAvailable: true
            ),
            TimeframeBiasSnapshot(
                timeframe: .d1,
                direction: .short,
                structureBias: .short,
                emaTrendDirection: .short,
                dealingZone: .premium,
                regime: .highVol,
                rsi14: 41.5,
                barCount: 90,
                lastBarCloseEpochSeconds: 1_765_900_000,
                isAvailable: true
            )
        ],
        alignedCount: 3,
        opposingCount: 1,
        availableCount: 4,
        alignmentScore: 75.0,
        consensusDirection: .long,
        usedHTFFallback: false,
        summaryText: "3 of 4 timeframes aligned bullish (15m, 1H, 4H) against a bearish 1D backdrop."
    )

    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
        MTFAlignmentMatrixView(snapshot: sample, compact: true)
        MTFAlignmentMatrixView(snapshot: sample, compact: false)
    }
    .padding(DesignTokens.Spacing.md)
    .themedCanvasBackground()
    .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))
}
