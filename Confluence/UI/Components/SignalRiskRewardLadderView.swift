import SwiftUI
import SignalEngine

/// Isolated live price marker leaf so live WebSocket ticks redraw ONLY this tiny dot on the ladder
/// with zero parent `SignalCardView` re-renders, while a 15s `TimelineView` ages freshness cleanly
/// and highlights SL/TP breaches beyond the rail bounds.
private struct LadderLiveMarkerLeaf: View {
    let symbol: String
    let direction: TradeDirection
    let minPrice: Double
    let maxPrice: Double
    let priceOffset: Double
    let barWidth: CGFloat
    let livePriceService: LivePriceService
    let theme: DesignTheme

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                markerDot(quote: quote, isTracked: slot.isTracked, nowEpoch: context.date.timeIntervalSince1970)
            }
        }
    }

    private func markerDot(quote: LivePriceQuote, isTracked: Bool, nowEpoch: TimeInterval) -> some View {
        let isFresh = isTracked && (nowEpoch - quote.asOfEpochSeconds) <= 60.0
        let adjusted = quote.price + priceOffset
        let span = max(maxPrice - minPrice, 1e-9)
        let raw = (direction == .short)
            ? (maxPrice - adjusted) / span
            : (adjusted - minPrice) / span
        let frac = min(1.0, max(0.0, raw))
        let isBreachedSL = raw < 0.0
        let isBreachedTP = raw > 1.0
        let ringColor: Color = {
            if !isFresh { return theme.textTertiary }
            if isBreachedSL { return theme.negative }
            if isBreachedTP { return theme.positive }
            return theme.accent
        }()
        let ringWidth: CGFloat = (isBreachedSL || isBreachedTP) ? 2.0 : 1.6

        return Circle()
            .fill(isFresh ? theme.textPrimary : theme.surfaceElevated)
            .frame(width: 9, height: 9)
            .overlay(
                Circle().strokeBorder(ringColor, lineWidth: ringWidth)
            )
            .offset(x: max(0, min(barWidth - 9, CGFloat(frac) * barWidth - 4.5)))
            .allowsHitTesting(false)
    }
}

/// Proportional SL -> Entry Zone (accent band) -> TP1 -> TP2 visual price ladder bar with
/// isolated live price marker, breach highlighting, broker-offset alignment, and 390pt-safe Dynamic Type layout.
public struct SignalRiskRewardLadderView: View {
    public let symbol: String
    public let marketClass: MarketClass
    public let direction: TradeDirection
    public let levels: TradeLevels
    public let livePriceService: LivePriceService
    public let showFullAnchors: Bool
    public let priceOffset: Double

    @Environment(\.designTheme) private var theme

    public init(
        symbol: String,
        marketClass: MarketClass,
        direction: TradeDirection,
        levels: TradeLevels,
        livePriceService: LivePriceService,
        showFullAnchors: Bool = true,
        priceOffset: Double = 0.0
    ) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.direction = direction
        self.levels = levels
        self.livePriceService = livePriceService
        self.showFullAnchors = showFullAnchors
        self.priceOffset = priceOffset.isFinite ? priceOffset : 0.0
    }

    private func normalizedPosition(_ price: Double, minP: Double, maxP: Double) -> Double {
        let span = max(maxP - minP, 1e-9)
        let raw = (direction == .short)
            ? (maxP - price) / span
            : (price - minP) / span
        return min(1.0, max(0.0, raw))
    }

    public var body: some View {
        let farTarget = levels.isTP2Enabled ? levels.tp2 : levels.tp1
        let minP = min(levels.stopLoss, levels.entryLow, levels.entryHigh, levels.tp1, farTarget)
        let maxP = max(levels.stopLoss, levels.entryLow, levels.entryHigh, levels.tp1, farTarget)

        let slFrac = normalizedPosition(levels.stopLoss, minP: minP, maxP: maxP)
        let entryStart = min(
            normalizedPosition(levels.entryLow, minP: minP, maxP: maxP),
            normalizedPosition(levels.entryHigh, minP: minP, maxP: maxP)
        )
        let entryEnd = max(
            normalizedPosition(levels.entryLow, minP: minP, maxP: maxP),
            normalizedPosition(levels.entryHigh, minP: minP, maxP: maxP)
        )
        let tp1Frac = normalizedPosition(levels.tp1, minP: minP, maxP: maxP)
        let tp2Frac = normalizedPosition(farTarget, minP: minP, maxP: maxP)
        let prec = PriceFormatHelper.precision(for: symbol, marketClass: marketClass, referencePrice: levels.entryMid)

        VStack(alignment: .leading, spacing: showFullAnchors ? DesignTokens.Spacing.xs : DesignTokens.Spacing.xxs) {
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                let riskStart = min(slFrac, entryStart) * w
                let riskWidth = max(2, abs(entryStart - slFrac) * w)
                let rewardStart = entryEnd * w
                let rewardWidth = max(2, abs(tp2Frac - entryEnd) * w)
                let entryX = entryStart * w
                let entryW = max(6, (entryEnd - entryStart) * w)

                ZStack(alignment: .leading) {
                    // Base rail
                    Capsule()
                        .fill(theme.hairline.opacity(0.85))
                        .frame(height: 5)

                    // Risk segment (SL -> Entry)
                    Capsule()
                        .fill(theme.negative.opacity(0.68))
                        .frame(width: riskWidth, height: 5)
                        .offset(x: riskStart)

                    // Reward segment (Entry -> TP1/TP2)
                    Capsule()
                        .fill(theme.positive.opacity(0.72))
                        .frame(width: rewardWidth, height: 5)
                        .offset(x: rewardStart)

                    // Entry Zone Band
                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(theme.accent)
                        .frame(width: entryW, height: 9)
                        .offset(x: max(0, min(w - entryW, entryX)))

                    // TP1 notch when TP2 is enabled
                    if levels.isTP2Enabled {
                        Rectangle()
                            .fill(theme.positive)
                            .frame(width: 2.5, height: 11)
                            .offset(x: max(0, min(w - 2.5, CGFloat(tp1Frac) * w - 1.25)))
                    }

                    // Isolated live price marker leaf
                    LadderLiveMarkerLeaf(
                        symbol: symbol,
                        direction: direction,
                        minPrice: minP,
                        maxPrice: maxP,
                        priceOffset: priceOffset,
                        barWidth: w,
                        livePriceService: livePriceService,
                        theme: theme
                    )
                }
                .frame(height: 11)
            }
            .frame(height: 11)

            if showFullAnchors {
                // Collision-free 2x2 stacked anchor grid on 390pt iPhones (even for 6-digit BTC & 5-decimal FX)
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .trailing)
                    ],
                    spacing: DesignTokens.Spacing.xs
                ) {
                    anchorCell(
                        tag: "SL",
                        price: prec.format(levels.stopLoss),
                        detail: "-\(String(format: "%.2f", levels.riskPercent))%",
                        color: theme.negative,
                        alignment: .leading
                    )
                    anchorCell(
                        tag: "ENTRY",
                        price: "\(prec.format(levels.entryLow))–\(prec.format(levels.entryHigh))",
                        detail: "1:\(String(format: "%.1f", levels.riskRewardRatio))",
                        color: theme.accent,
                        alignment: .trailing
                    )
                    anchorCell(
                        tag: "TP1",
                        price: prec.format(levels.tp1),
                        detail: "+\(String(format: "%.2f", levels.reward1Percent))%",
                        color: theme.positive,
                        alignment: .leading
                    )
                    if levels.isTP2Enabled {
                        anchorCell(
                            tag: "TP2",
                            price: prec.format(levels.tp2),
                            detail: "+\(String(format: "%.2f", levels.reward2Percent))%",
                            color: theme.positive,
                            alignment: .trailing
                        )
                    } else {
                        anchorCell(
                            tag: "TP2",
                            price: "Off",
                            detail: "TP1 Only",
                            color: theme.textTertiary,
                            alignment: .trailing
                        )
                    }
                }
            } else {
                // Slim collapsed rail legend (SL -> Entry -> T1 -> T2)
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Text("SL")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(theme.negative)
                    Spacer()
                    Text("Entry")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(theme.accent)
                    Spacer()
                    Text(levels.isTP2Enabled ? "T1 → T2" : "T1")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(theme.positive)
                }
            }
        }
        .padding(.horizontal, showFullAnchors ? DesignTokens.Spacing.md : DesignTokens.Spacing.xs)
        .padding(.vertical, showFullAnchors ? DesignTokens.Spacing.xs : DesignTokens.Spacing.xxs + 2)
        .background(theme.surfaceElevated.opacity(0.75), in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 0.5)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(buildAccessibilityLabel(prec: prec, minP: minP, maxP: maxP))
    }

    private func buildAccessibilityLabel(prec: ChartPricePrecision, minP: Double, maxP: Double) -> String {
        var parts: [String] = [
            "Risk reward ladder, ratio 1 to \(String(format: "%.1f", levels.riskRewardRatio))",
            "Stop loss \(prec.format(levels.stopLoss))",
            "Entry \(prec.format(levels.entryLow)) to \(prec.format(levels.entryHigh))",
            "Target 1 \(prec.format(levels.tp1))"
        ]
        if levels.isTP2Enabled {
            parts.append("Target 2 \(prec.format(levels.tp2))")
        }
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            let adjusted = quote.price + priceOffset
            if adjusted.isFinite && adjusted > 0 {
                let span = max(maxP - minP, 1e-9)
                let raw = (direction == .short) ? (maxP - adjusted) / span : (adjusted - minP) / span
                if raw < 0 {
                    parts.append("Live price \(prec.format(adjusted)), beyond stop loss")
                } else if raw > 1 {
                    parts.append("Live price \(prec.format(adjusted)), beyond target")
                } else {
                    parts.append("Live price \(prec.format(adjusted))")
                }
            }
        }
        return parts.joined(separator: ", ")
    }

    private func anchorCell(
        tag: String,
        price: String,
        detail: String,
        color: Color,
        alignment: HorizontalAlignment
    ) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Text(tag)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(color)
                Text(detail)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            Text(price)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
    }
}
