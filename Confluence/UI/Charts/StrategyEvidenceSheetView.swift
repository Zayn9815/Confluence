import SwiftUI
import SignalEngine

/// Half-height (~42%) plain-English breakdown sheet shown when tapping the on-chart `(i)` button
/// or the drawn strategy arrow/indicator on the native Levels chart.
/// Keeps the highlighted candles visible above the sheet so the user can match each candle 1:1.
public struct StrategyEvidenceSheetView: View {
    let evidence: StrategyChartEvidence
    let precision: ChartPricePrecision
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let onDismiss: () -> Void

    @Environment(\.designTheme) private var theme
    @ScaledMetric(relativeTo: .caption2) private var badgeDiameter: CGFloat = 20

    public init(
        evidence: StrategyChartEvidence,
        precision: ChartPricePrecision,
        use24HourTime: Bool,
        useUTCTimeZone: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.evidence = evidence
        self.precision = precision
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.onDismiss = onDismiss
    }

    private var accentColor: Color {
        theme.color(for: evidence.chip.direction)
    }

    private var badgeInkColor: Color {
        evidence.chip.direction == .neutral ? theme.onAccent : theme.onStatusFill
    }

    private var directionBadgeLabel: String {
        switch evidence.chip.direction {
        case .long: return "BUY"
        case .short: return "SELL"
        case .neutral: return "CONTEXT"
        }
    }

    private var directionIcon: String {
        switch evidence.chip.direction {
        case .long: return "arrow.up.right"
        case .short: return "arrow.down.right"
        case .neutral: return "sparkles"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Compact Header
            HStack(spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(evidence.chip.fullTitle)
                            .font(theme.sectionTitleFont)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)

                        HStack(spacing: 3) {
                            Image(systemName: directionIcon)
                                .font(.caption2.weight(.bold))
                            Text(directionBadgeLabel)
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(accentColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(accentColor.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                    }

                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text("\(evidence.symbol) · \(evidence.signalTimeframe.displayLabel)")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.textSecondary)
                        if evidence.isDifferentChartTimeframe {
                            Text("Formed on \(evidence.signalTimeframe.displayLabel)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(theme.warning)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(theme.warning.opacity(0.14), in: Capsule())
                        }
                    }
                }

                Spacer(minLength: DesignTokens.Spacing.xxs)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(theme.textTertiary)
                        .minimumHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close breakdown")
            }
            .padding(.horizontal, DesignTokens.Spacing.lg)
            .padding(.top, DesignTokens.Spacing.sm)
            .padding(.bottom, DesignTokens.Spacing.xs)

            Divider().overlay(theme.hairline)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // 1. How it formed on THIS chart
                    sectionCard(
                        icon: "sparkles",
                        iconColor: accentColor,
                        title: "1. What Happened Here"
                    ) {
                        Text(evidence.formationExplanation)
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 2. Which exact candles caused it
                    if !evidence.causalCandles.isEmpty {
                        sectionCard(
                            icon: "chart.bar.xaxis",
                            iconColor: theme.accent,
                            title: "2. Candles That Caused It"
                        ) {
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                                ForEach(evidence.causalCandles) { item in
                                    candleRow(item)
                                }
                            }
                        }
                    }

                    // 3. What exact price proves it wrong
                    sectionCard(
                        icon: "xmark.shield.fill",
                        iconColor: theme.negative,
                        title: "3. What Proves It Wrong"
                    ) {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Text(evidence.invalidationHeadline)
                                    .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                                    .foregroundStyle(theme.negative)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, 3)
                                    .background(theme.negative.opacity(0.14), in: Capsule())
                                Spacer(minLength: 0)
                            }
                            Text(evidence.invalidationExplanation)
                                .font(DesignTokens.Typography.body)
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.md)
            }
        }
        .background(theme.modalSurface)
    }

    @ViewBuilder
    private func sectionCard<Content: View>(
        icon: String,
        iconColor: Color,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(iconColor)
                    .accessibilityHidden(true)
                Text(title)
                    .font(DesignTokens.Typography.secondary.weight(.bold))
                    .foregroundStyle(theme.textSecondary)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    private func candleRow(_ item: StrategyCandleEvidence) -> some View {
        let stamp = formatCandleTime(item.barEpochSeconds)
        let highlightText = precision.format(item.highlightPrice)
        let openText = precision.format(item.open)
        let closeText = precision.format(item.close)

        return HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Text("\(item.badgeNumber)")
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(badgeInkColor)
                .frame(minWidth: badgeDiameter, minHeight: badgeDiameter)
                .background(accentColor, in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(stamp)
                        .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                    Text(highlightText)
                        .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                }

                Text("O \(openText) · C \(closeText)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Text(item.role)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Candle \(item.badgeNumber), \(stamp), key price \(highlightText), open \(openText), close \(closeText). \(item.role)")
    }

    private func formatCandleTime(_ epoch: TimeInterval) -> String {
        if evidence.signalTimeframe == .d1 {
            return TimeDisplayFormatter.formatDateTime(
                epochSeconds: epoch,
                use24Hour: use24HourTime,
                useUTC: useUTCTimeZone
            )
        }
        return TimeDisplayFormatter.formatCompactStamp(
            epochSeconds: epoch,
            use24Hour: use24HourTime,
            useUTC: useUTCTimeZone
        )
    }
}
