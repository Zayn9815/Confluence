import SwiftUI
import SignalEngine

// MARK: - Deferred Scalp Engine Breakdown Sheet (Clean Progressive Disclosure)

public struct ScalpDetailSheet: View {
    public let verdict: NextCandleScalpVerdict

    @Environment(\.dismiss) private var dismiss
    @Environment(\.designTheme) private var theme

    public init(verdict: NextCandleScalpVerdict) {
        self.verdict = verdict
    }

    private var precision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: verdict.symbol,
            marketClass: verdict.marketClass,
            referencePrice: verdict.referenceOpenPrice > 0 ? verdict.referenceOpenPrice : nil
        )
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // 1. Score, Hit Rate (or Warmup n/40), Pullback Risk & Spread
                    summaryMetricsCard

                    // 2. Price Geometry & Optional Spot/CFD Protective SL/TP
                    if verdict.invalidationPrice != nil || verdict.spotProtectiveLevels != nil {
                        levelsCard
                    }

                    // 3. 4-Cluster Orthogonal Breakdown
                    if let features = verdict.features {
                        clustersCard(features: features)
                        microRegimeCard(features: features)
                    }

                    // 4. Hard Vetoes / Trap Defense Notes
                    if !verdict.vetoResult.reasons.isEmpty || verdict.trapResult.action != .clear {
                        vetoAndTrapCard
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .padding(.vertical, DesignTokens.Spacing.md)
            }
            .themedCanvasBackground()
            .navigationTitle("\(verdict.symbol) · \(verdict.timeframe.displayLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private var summaryMetricsCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("Quant Telemetry")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: DesignTokens.Spacing.sm), GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)],
                spacing: DesignTokens.Spacing.sm
            ) {
                metricTile(
                    title: "Conviction Score",
                    value: String(format: "%.0f / 100", verdict.convictionScore),
                    subtitle: String(format: "%.0f%% pillar agreement", verdict.pillarAgreementPercent)
                )
                metricTile(
                    title: "Walk-Forward Hit Rate",
                    value: verdict.hitRate.displayLabel,
                    subtitle: verdict.hitRate.isWarmedUp ? "Wilson 95% CI" : "Needs 40 resolved bars"
                )
                metricTile(
                    title: "Pullback Risk (P_wick)",
                    value: String(format: "%.0f%%", verdict.pWick * 100.0),
                    subtitle: verdict.pWick < 0.42 ? "Low counter-wick risk" : (verdict.pWick < 0.75 ? "Margin dip preferred" : "Blocked (>= 75%)")
                )
                metricTile(
                    title: "Effective Spread",
                    value: String(format: "%.1f bps", verdict.spread.effectiveSpreadBps),
                    subtitle: verdict.spread.isSpreadEstimated ? "Estimated Fallback" : verdict.spread.sourceDescription
                )
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private var levelsCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text(verdict.payoffMode == .spotCFD ? "Execution & Protective Levels (Spot / CFD)" : "Margin & Invalidation Geometry")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            if let lo = verdict.marginBandLow, let hi = verdict.marginBandHigh {
                levelRow(label: "Margin Band", value: "\(precision.format(lo)) – \(precision.format(hi))", tint: theme.accent)
            }
            if let inv = verdict.invalidationPrice {
                levelRow(label: "Invalidation", value: precision.format(inv), tint: theme.negative)
            }
            if let spot = verdict.spotProtectiveLevels {
                Divider().overlay(theme.hairline)
                levelRow(label: "Protective Stop Loss", value: precision.format(spot.stopLoss), tint: theme.negative)
                levelRow(label: "Protective Target", value: precision.format(spot.takeProfit), tint: theme.positive)
                levelRow(label: "Risk : Reward", value: String(format: "1 : %.2f", spot.riskRewardRatio), tint: theme.textPrimary)
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func clustersCard(features: NextCandleFeatureSet) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("4-Cluster Feature Breakdown")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            ForEach(features.clusters, id: \.name) { cluster in
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack {
                        Text(cluster.name)
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text(cluster.isAvailable
                             ? String(format: "%+.2f (%.0f%%)", cluster.signedScore, cluster.weight * 100.0)
                             : "OTC · 0%")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(cluster.isAvailable ? (cluster.signedScore >= 0 ? theme.positive : theme.negative) : theme.textTertiary)
                            .monospacedDigit()
                    }
                    Text(cluster.summary)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(DesignTokens.Spacing.sm)
                .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
                .accessibilityElement(children: .combine)
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func microRegimeCard(features: NextCandleFeatureSet) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("60-Bar Micro-Regime & Hygiene")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            levelRow(label: "Micro-Regime", value: features.microRegime.kind.rawValue, tint: theme.textPrimary)
            levelRow(label: "Autocorrelation (ρ₁, 60-bar)", value: String(format: "%+.2f", features.microRegime.lag1Autocorrelation60), tint: theme.textSecondary)
            levelRow(label: "Efficiency Ratio ER(10)", value: String(format: "%.2f", verdict.vetoResult.efficiencyRatio10), tint: theme.textSecondary)
            levelRow(label: "Choppiness CHOP(10)", value: String(format: "%.1f", verdict.vetoResult.chop10), tint: theme.textSecondary)
            levelRow(label: "ATR(10) Volatility", value: String(format: "%.1f bps", verdict.vetoResult.atr10Bps), tint: theme.textSecondary)
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private var vetoAndTrapCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("Vetoes & Anti-Fakeout Defense")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.warning)

            ForEach(verdict.vetoResult.reasons, id: \.code) { reason in
                VStack(alignment: .leading, spacing: 2) {
                    Text(reason.title)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text(reason.detail)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
            }

            if let trapReason = verdict.trapResult.reason {
                Text(trapReason)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .padding(DesignTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func metricTile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(theme.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(subtitle)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
    }

    private func levelRow(label: String, value: String, tint: Color) -> some View {
        HStack {
            Text(label)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.textSecondary)
            Spacer()
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(tint)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}
