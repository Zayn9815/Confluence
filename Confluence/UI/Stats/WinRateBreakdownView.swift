import SwiftUI
import SignalEngine

/// Displays the 3-Bucket Comparison (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`)
/// with Win Rate %, 95% Wilson CI, W / L, Live / Pending, and Avg R, plus the raw score strength
/// bucket breakdown (`50–59`, `60–69`, `70–79`, `80+`).
public struct WinRateBreakdownView: View {
    public let journalSectionStats: [JournalSectionStat]
    public let originStats: [OriginWinRateStat]
    public let strengthBuckets: [StrengthBucketStat]
    public let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme

    public init(
        journalSectionStats: [JournalSectionStat] = [],
        originStats: [OriginWinRateStat],
        strengthBuckets: [StrengthBucketStat],
        palette: ConfluencePalette
    ) {
        self.journalSectionStats = journalSectionStats
        self.originStats = originStats
        self.strengthBuckets = strengthBuckets
        self.palette = palette
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            // 1. 3-Bucket Comparison (Strong Signals / Weak & Filtered / Trap Alerts)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                HStack {
                    Text("3-Bucket Performance")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("95% Wilson CI")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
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
                HStack {
                    Text("Win Rate by Score")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("95% Wilson CI")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                }

                ForEach(strengthBuckets) { bucket in
                    let bucketShape = RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack {
                            Text("Score \(bucket.label)")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            if bucket.totalResolved == 0 {
                                Text("No trades yet")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textTertiary)
                            } else {
                                let color = bucket.winRate >= 0.5 ? theme.positive : theme.negative
                                let pct = String(format: "%.1f%%", bucket.winRate * 100.0)
                                let ciText = bucket.winRateCI.map { " \($0.percentRangeLabel)" } ?? ""
                                Text("\(pct)\(ciText) · n=\(bucket.totalResolved)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(color)
                            }
                        }
                        if bucket.totalResolved > 0 {
                            ProgressView(value: min(max(bucket.winRate, 0), 1))
                                .progressViewStyle(.linear)
                                .tint(bucket.winRate >= 0.5 ? theme.positive : theme.negative)
                                .scaleEffect(x: 1, y: 0.65, anchor: .center)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .background(theme.surfaceElevated, in: bucketShape)
                    .overlay(bucketShape.strokeBorder(theme.hairline, lineWidth: 0.5))
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
    }

    private func journalBucketCard(_ stat: JournalSectionStat) -> some View {
        let accent: Color = {
            switch stat.section {
            case .strongSignals:
                return stat.totalResolved > 0 ? (stat.winRate >= 0.5 ? theme.positive : theme.negative) : theme.accent
            case .weakAndFiltered:
                return theme.textSecondary
            case .trapAlerts:
                return theme.warning
            }
        }()

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(alignment: .firstTextBaseline) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Circle()
                        .fill(accent)
                        .frame(width: 7, height: 7)
                        .accessibilityHidden(true)
                    Text(stat.title)
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                }
                Spacer()
                Text(stat.totalResolved > 0 ? String(format: "%.1f%%", stat.winRate * 100.0) : "—")
                    .font(DesignTokens.Typography.primaryValue)
                    .foregroundStyle(stat.totalResolved > 0 ? accent : theme.textTertiary)
            }

            HStack(spacing: DesignTokens.Spacing.xs) {
                bucketMiniMetric("W / L", "\(stat.wins)W / \(stat.losses)L", theme.textPrimary)
                bucketMiniMetric("Live / Pend", "\(stat.liveCount) / \(stat.pendingCount)", stat.liveCount > 0 ? theme.accent : theme.textSecondary)
                bucketMiniMetric(
                    "Avg R",
                    stat.totalResolved > 0 ? String(format: "%+.2fR", stat.averageR) : "—",
                    stat.totalResolved > 0 ? (stat.averageR >= 0 ? theme.positive : theme.negative) : theme.textTertiary
                )
                bucketMiniMetric(
                    "95% CI",
                    stat.winRateCI?.percentRangeLabel ?? "n=\(stat.totalResolved)",
                    theme.textSecondary
                )
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
    }

    private func originFallbackCard(_ stat: OriginWinRateStat) -> some View {
        let accent: Color = {
            if stat.totalResolved == 0 { return theme.textSecondary }
            switch stat.group {
            case .strongSignals: return stat.winRate >= 0.5 ? theme.positive : theme.negative
            case .weakAndFiltered: return theme.textSecondary
            case .trapAlerts: return theme.warning
            }
        }()

        return HStack(spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text(stat.title)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text("\(stat.wins)W / \(stat.losses)L · n=\(stat.totalResolved)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(stat.totalResolved > 0 ? String(format: "%.1f%%", stat.winRate * 100.0) : "—")
                    .font(DesignTokens.Typography.primaryValue)
                    .foregroundStyle(accent)
                if let ci = stat.winRateCI {
                    Text(ci.percentRangeLabel)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                }
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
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
