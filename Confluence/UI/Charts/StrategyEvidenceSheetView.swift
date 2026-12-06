import SwiftUI
import SignalEngine

/// Half-height (~42%) plain-English breakdown sheet shown when tapping the on-chart `(i)` button
/// or the drawn strategy arrow/indicator on the native Levels chart.
/// Keeps the highlighted candles visible above the sheet so the user can match each candle 1:1.
public struct StrategyEvidenceSheetView: View {
    let evidence: StrategyChartEvidence
    let precision: ChartPricePrecision
    let palette: ConfluencePalette
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let onDismiss: () -> Void

    public init(
        evidence: StrategyChartEvidence,
        precision: ChartPricePrecision,
        palette: ConfluencePalette,
        use24HourTime: Bool,
        useUTCTimeZone: Bool,
        onDismiss: @escaping () -> Void
    ) {
        self.evidence = evidence
        self.precision = precision
        self.palette = palette
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.onDismiss = onDismiss
    }

    private var accentColor: Color {
        switch evidence.chip.direction {
        case .long: return palette.longEmerald
        case .short: return palette.shortCrimson
        case .neutral: return palette.champagneGold
        }
    }

    private var directionBadgeLabel: String {
        switch evidence.chip.direction {
        case .long: return "BUY"
        case .short: return "SELL"
        case .neutral: return "CONTEXT"
        }
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Compact Header
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(evidence.chip.fullTitle)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)

                        Text(directionBadgeLabel)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accentColor.opacity(0.15), in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    HStack(spacing: 5) {
                        Text("\(evidence.symbol) · \(evidence.signalTimeframe.displayLabel)")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                        if evidence.isDifferentChartTimeframe {
                            Text("Formed on \(evidence.signalTimeframe.displayLabel)")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(palette.trapAmber)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(palette.trapAmber.opacity(0.14), in: Capsule())
                        }
                    }
                }

                Spacer(minLength: 6)

                Button {
                    onDismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(palette.tertiaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close breakdown")
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 10)

            Divider().overlay(palette.border)

            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 12) {
                    // 1. How it formed on THIS chart
                    sectionCard(
                        icon: "sparkles",
                        iconColor: accentColor,
                        title: "1. What Happened Here"
                    ) {
                        Text(evidence.formationExplanation)
                            .font(.caption)
                            .foregroundStyle(palette.primaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    // 2. Which exact candles caused it
                    if !evidence.causalCandles.isEmpty {
                        sectionCard(
                            icon: "chart.bar.xaxis",
                            iconColor: palette.champagneGold,
                            title: "2. Candles That Caused It"
                        ) {
                            VStack(alignment: .leading, spacing: 7) {
                                ForEach(evidence.causalCandles) { item in
                                    candleRow(item)
                                }
                            }
                        }
                    }

                    // 3. What exact price proves it wrong
                    sectionCard(
                        icon: "xmark.shield.fill",
                        iconColor: palette.shortCrimson,
                        title: "3. What Proves It Wrong"
                    ) {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(evidence.invalidationHeadline)
                                    .font(.caption.weight(.bold).monospacedDigit())
                                    .foregroundStyle(palette.shortCrimson)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(palette.shortCrimson.opacity(0.14), in: Capsule())
                                Spacer()
                            }
                            Text(evidence.invalidationExplanation)
                                .font(.caption)
                                .foregroundStyle(palette.primaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
            }
        }
        .background(palette.modalSurface)
    }

    @ViewBuilder
    private func sectionCard<Content: View>(
        icon: String,
        iconColor: Color,
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(iconColor)
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.secondaryInk)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 0.75)
        )
    }

    private func candleRow(_ item: StrategyCandleEvidence) -> some View {
        let stamp = formatCandleTime(item.barEpochSeconds)
        return HStack(alignment: .top, spacing: 8) {
            Text("\(item.badgeNumber)")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.onAccentInk)
                .frame(width: 18, height: 18)
                .background(accentColor, in: Circle())
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(stamp)
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                    Text("·")
                        .foregroundStyle(palette.tertiaryInk)
                    Text(precision.format(item.highlightPrice))
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text("O \(precision.format(item.open))  C \(precision.format(item.close))")
                        .font(.system(size: 9.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Text(item.role)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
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
