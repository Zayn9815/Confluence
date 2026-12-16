import SwiftUI
import SignalEngine

// MARK: - WinRateBadgeView (Score Honesty + Sample Size + Exact Wilson 95% CI)

/// Shared Content-Layer component guaranteeing every Win Rate readout across Confluence
/// surfaces its sample size (`n=...`) and exact Wilson 95% confidence interval (`95% CI ...`),
/// and provides `rawScoreLabel(_:)` so raw confluence scores never masquerade as probabilities.
public struct WinRateBadgeView: View {
    @Environment(\.designTheme) private var theme

    public let winRatePercent: Double
    public let resolvedCount: Int
    public let confidenceInterval: WilsonInterval?
    public let compact: Bool

    public init(
        winRatePercent: Double,
        resolvedCount: Int,
        confidenceInterval: WilsonInterval?,
        compact: Bool = false
    ) {
        let safeCount = max(0, resolvedCount)
        let clampedRate = winRatePercent.isFinite ? max(0.0, min(100.0, winRatePercent)) : 0.0
        self.winRatePercent = clampedRate
        self.resolvedCount = safeCount
        if safeCount > 0 {
            if let confidenceInterval {
                self.confidenceInterval = confidenceInterval
            } else {
                let estimatedWins = Int((clampedRate / 100.0 * Double(safeCount)).rounded())
                self.confidenceInterval = WilsonInterval.compute(wins: estimatedWins, total: safeCount)
            }
        } else {
            self.confidenceInterval = nil
        }
        self.compact = compact
    }

    public init(
        wins: Int,
        totalResolved: Int,
        compact: Bool = false
    ) {
        let safeTotal = max(0, totalResolved)
        let safeWins = max(0, min(wins, safeTotal))
        let rate = safeTotal > 0 ? (Double(safeWins) / Double(safeTotal)) * 100.0 : 0.0
        self.winRatePercent = rate
        self.resolvedCount = safeTotal
        self.confidenceInterval = WilsonInterval.compute(wins: safeWins, total: safeTotal)
        self.compact = compact
    }

    /// Formats a raw confluence score strictly as `"Score XX/100"` (NEVER appends `%`).
    public nonisolated static func rawScoreLabel(_ scorePercent: Double) -> String {
        guard scorePercent.isFinite else { return "Score 0/100" }
        let clamped = max(0.0, min(100.0, scorePercent))
        return "Score \(Int(clamped.rounded()))/100"
    }

    public var hasResolvedTrades: Bool {
        resolvedCount > 0
    }

    public var formattedWinRateText: String {
        guard hasResolvedTrades else { return "No resolved trades" }
        return String(format: "%.1f%%", winRatePercent)
    }

    public var formattedIntervalText: String? {
        guard hasResolvedTrades, let ci = confidenceInterval else { return nil }
        return "95% CI \(ci.percentRangeLabel)"
    }

    public var formattedSampleText: String {
        "n=\(resolvedCount)"
    }

    public var accessibilitySummary: String {
        guard hasResolvedTrades else {
            return "No resolved trades, sample size 0"
        }
        let rateText = String(format: "%.1f percent win rate", winRatePercent)
        let ciText: String
        if let ci = confidenceInterval {
            let lo = Int((ci.lower * 100.0).rounded())
            let hi = Int((ci.upper * 100.0).rounded())
            ciText = ", 95 percent confidence interval \(lo) to \(hi) percent"
        } else {
            ciText = ""
        }
        let tradesWord = resolvedCount == 1 ? "resolved trade" : "resolved trades"
        return "\(rateText)\(ciText), \(resolvedCount) \(tradesWord)"
    }

    private var statusColor: Color {
        guard hasResolvedTrades else { return theme.textSecondary }
        if winRatePercent >= 55.0 { return theme.positive }
        if winRatePercent >= 45.0 { return theme.warning }
        return theme.negative
    }

    private var statusSymbolName: String {
        guard hasResolvedTrades else { return "clock" }
        if winRatePercent >= 55.0 { return "arrow.up.right.circle.fill" }
        if winRatePercent >= 45.0 { return "minus.circle.fill" }
        return "arrow.down.right.circle.fill"
    }

    public var body: some View {
        Group {
            if compact {
                compactBody
            } else {
                standardBody
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilitySummary)
    }

    private var compactBody: some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: statusSymbolName)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(statusColor)
                .accessibilityHidden(true)

            if hasResolvedTrades {
                Text(formattedWinRateText)
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .monospacedDigit()

                if let ciText = formattedIntervalText {
                    Text("·")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                    Text(ciText)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                }

                Text("·")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textTertiary)
                    .accessibilityHidden(true)

                Text(formattedSampleText)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .monospacedDigit()
            } else {
                Text("No resolved trades · \(formattedSampleText)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .background {
            if hasResolvedTrades {
                Capsule()
                    .fill(theme.surface)
                    .overlay(Capsule().fill(statusColor.opacity(0.14)))
            } else {
                Capsule().fill(theme.surfaceElevated)
            }
        }
        .overlay(
            Capsule()
                .strokeBorder(
                    hasResolvedTrades ? statusColor.opacity(0.28) : theme.hairline,
                    lineWidth: 0.75
                )
        )
    }

    private var standardBody: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: statusSymbolName)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(statusColor)
                    .accessibilityHidden(true)

                Text(formattedWinRateText)
                    .font(hasResolvedTrades ? DesignTokens.Typography.heroTitle.monospacedDigit() : DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(hasResolvedTrades ? statusColor : theme.textSecondary)
                    .monospacedDigit()
            }

            HStack(spacing: DesignTokens.Spacing.xxs) {
                if let ciText = formattedIntervalText {
                    Text(ciText)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                    Text("·")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                }

                Text(formattedSampleText)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .monospacedDigit()
            }
        }
    }
}

#Preview("WinRateBadgeView — Dark & Light States") {
    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
        WinRateBadgeView(wins: 34, totalResolved: 52)
        WinRateBadgeView(wins: 2, totalResolved: 4, compact: true)
        WinRateBadgeView(wins: 0, totalResolved: 0)
        WinRateBadgeView(wins: 0, totalResolved: 0, compact: true)
        Text(WinRateBadgeView.rawScoreLabel(78.4))
            .font(DesignTokens.Typography.primaryValue)
    }
    .padding(DesignTokens.Spacing.lg)
    .themedCanvasBackground()
    .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))
}
