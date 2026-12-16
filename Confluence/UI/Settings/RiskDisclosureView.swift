import SwiftUI

/// Permanent Risk Disclosure & Methodology screen accessible in Settings -> Data, Diagnostics & About.
public struct RiskDisclosureView: View {
    @Environment(\.designTheme) private var theme

    public init() {}

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                disclosureCard(
                    icon: "exclamationmark.shield.fill",
                    accent: theme.warning,
                    title: "Read-Only Analytical Tool — Not Financial Advice",
                    body: "Confluence is strictly a read-only market analysis and educational terminal. It never connects to brokerage execution APIs, never holds trading private keys, and never places orders. Nothing shown in this app constitutes investment, trading, tax, or legal advice."
                )

                disclosureCard(
                    icon: "chart.line.downtrend.xyaxis",
                    accent: theme.negative,
                    title: "Substantial Risk of Loss",
                    body: "Trading cryptocurrencies, forex, metals, equity indices, CFDs, and stocks involves substantial risk of loss and is not suitable for every investor. Leverage magnifies both gains and losses. Past passive outcomes, backtests, or calibrated probabilities never guarantee future performance."
                )

                disclosureCard(
                    icon: "ruler.fill",
                    accent: theme.neutralAccent,
                    title: "Estimates, Feed Delays & Broker Differences",
                    body: "Market data comes from third-party public or user-keyed APIs and may differ from your broker's bid/ask spread, rollover swaps, or CFD contract specifications. Position sizing outputs and broker price offsets are estimates only — always verify exact prices, lot sizes, and margin requirements directly in your broker platform."
                )

                disclosureCard(
                    icon: "checkmark.seal.fill",
                    accent: theme.positive,
                    title: "Statistical & Calibration Honesty",
                    body: "Raw Confluence Scores (0–100) are weighted multi-strategy scores, not win probabilities, until at least 100 resolved filled signals activate walk-forward Platt scaling. Passive outcomes enforce closed-candle anti-repainting, entry-zone fill windows, fill-bar SL-only checks, and pessimistic same-bar SL-first resolution."
                )
            }
            .padding(DesignTokens.Spacing.md)
        }
        .themedCanvasBackground()
        .navigationTitle("Risk Disclosure")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func disclosureCard(icon: String, accent: Color, title: String, body: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                Image(systemName: icon)
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(body)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        RiskDisclosureView()
    }
    .environment(\.designTheme, .resolve(colorScheme: .light))
}
