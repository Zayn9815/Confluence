import SwiftUI
import SignalEngine

/// Displays the 3-Bucket Comparison (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`)
/// with Win Rate %, 95% Wilson CI, W / L, Live / Pending, and Avg R, plus the raw score strength
/// bucket breakdown (`50–59`, `60–69`, `70–79`, `80+`).
public struct WinRateBreakdownView: View {
    public let journalSectionStats: [JournalSectionStat]
    public let originStats: [OriginWinRateStat]
    public let strengthBuckets: [StrengthBucketStat]

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(
        journalSectionStats: [JournalSectionStat] = [],
        originStats: [OriginWinRateStat],
        strengthBuckets: [StrengthBucketStat]
    ) {
        self.journalSectionStats = journalSectionStats
        self.originStats = originStats
        self.strengthBuckets = strengthBuckets
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            // 1. 3-Bucket Comparison (Strong Signals / Weak & Filtered / Trap Alerts)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("3-Bucket Performance")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("95% Wilson CI")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }
                    Text(
                        !journalSectionStats.isEmpty
                            ? "Automatic Live-Tracked Journal · Last 500 Closed"
                            : "Closed-Bar Passive Audit · Net of Cost"
                    )
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                }

                if !journalSectionStats.isEmpty {
                    ForEach(journalSectionStats) { stat in
                        journalBucketCard(stat)
                    }
                } else {
                    ForEach(originStats) { stat in
                        originFallbackCard(stat)
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

            // 2. Score Strength Bucket Breakdown
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack {
                        Text("Win Rate by Score")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("95% Wilson CI")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }
                    Text("Closed-Bar Passive Audit · Filled v1.4+")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }

                ForEach(strengthBuckets) { bucket in
                    Group {
                        if dynamicTypeSize.isAccessibilitySize {
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                Text("Score \(bucket.label)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                WinRateBadgeView(
                                    wins: bucket.wins,
                                    totalResolved: bucket.totalResolved,
                                    compact: true
                                )
                            }
                        } else {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Text("Score \(bucket.label)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Spacer()
                                WinRateBadgeView(
                                    wins: bucket.wins,
                                    totalResolved: bucket.totalResolved,
                                    compact: true
                                )
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
    }

    private func journalBucketCard(_ stat: JournalSectionStat) -> some View {
        let visual: (icon: String, color: Color) = {
            switch stat.section {
            case .strongSignals:
                let col = stat.totalResolved > 0 ? (stat.winRate >= 0.5 ? theme.positive : theme.negative) : theme.accent
                return ("checkmark.seal.fill", col)
            case .weakAndFiltered:
                return ("line.3.horizontal.decrease.circle.fill", theme.textSecondary)
            case .trapAlerts:
                return ("exclamationmark.triangle.fill", theme.warning)
            }
        }()

        let metricsContent = Group {
            bucketMiniMetric("W / L", "\(stat.wins)W / \(stat.losses)L", theme.textPrimary)
            bucketMiniMetric("Live / Pend", "\(stat.liveCount) / \(stat.pendingCount)", stat.liveCount > 0 ? theme.accent : theme.textSecondary)
            bucketMiniMetric(
                "Avg R",
                stat.totalResolved > 0 ? String(format: "%+.2fR", stat.averageR) : "—",
                stat.totalResolved > 0 ? (stat.averageR >= 0 ? theme.positive : theme.negative) : theme.textTertiary
            )
        }

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: visual.icon)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(visual.color)
                            .accessibilityHidden(true)
                        Text(stat.title)
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: true)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Label(stat.title, systemImage: visual.icon)
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    metricsContent
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    metricsContent
                }
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private func originFallbackCard(_ stat: OriginWinRateStat) -> some View {
        let icon: String = {
            switch stat.group {
            case .strongSignals: return "checkmark.seal.fill"
            case .weakAndFiltered: return "line.3.horizontal.decrease.circle.fill"
            case .trapAlerts: return "exclamationmark.triangle.fill"
            }
        }()

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Label(stat.title, systemImage: icon)
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("\(stat.wins)W / \(stat.losses)L · n=\(stat.totalResolved)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
                WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: true)
                    .fixedSize(horizontal: true, vertical: false)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Label(stat.title, systemImage: icon)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("\(stat.wins)W / \(stat.losses)L · n=\(stat.totalResolved)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private func bucketMiniMetric(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
