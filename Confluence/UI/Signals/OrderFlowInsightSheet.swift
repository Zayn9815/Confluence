import SwiftUI
import SignalEngine

/// Identifiable sheet payload used by both `SignalsTabView` and `TradeJournalView`
/// to present the plain-English `OrderFlowInsightSheet`.
/// Always carries raw unadjusted exchange levels so wall-vs-level distances are exact.
public struct OrderFlowSheetPayload: Identifiable, Sendable {
    public let id: String
    public let symbol: String
    public let timeframe: Timeframe
    public let direction: TradeDirection
    public let summary: ChartOrderFlowSummary
    public let entry: Double?
    public let stopLoss: Double?
    public let target1: Double?
    public let target2: Double?
    public let isHistoricalSnapshot: Bool
    public let isBrokerOffsetActive: Bool

    public init(
        id: String = UUID().uuidString,
        symbol: String,
        timeframe: Timeframe,
        direction: TradeDirection,
        summary: ChartOrderFlowSummary,
        entry: Double?,
        stopLoss: Double?,
        target1: Double?,
        target2: Double?,
        isHistoricalSnapshot: Bool = false,
        isBrokerOffsetActive: Bool = false
    ) {
        self.id = id
        self.symbol = symbol
        self.timeframe = timeframe
        self.direction = direction
        self.summary = summary
        self.entry = entry
        self.stopLoss = stopLoss
        self.target1 = target1
        self.target2 = target2
        self.isHistoricalSnapshot = isHistoricalSnapshot
        self.isBrokerOffsetActive = isBrokerOffsetActive
    }
}

/// Compact tappable Order Flow sign capsule shared by Signal cards and Journal cards.
/// Displays `OF · Aligned` / `OF · Mixed` / `OF · Conflict` with semantic SF Symbol + 44pt hit target.
public struct OrderFlowSignPill: View {
    public let summary: ChartOrderFlowSummary
    public let onTap: () -> Void

    @Environment(\.designTheme) private var theme

    public init(
        summary: ChartOrderFlowSummary,
        onTap: @escaping () -> Void
    ) {
        self.summary = summary
        self.onTap = onTap
    }

    private var descriptor: (label: String, icon: String, color: Color) {
        switch summary.alignment {
        case OrderFlowAlignment.aligned.rawValue:
            return ("OF · Aligned", "checkmark.circle.fill", theme.positive)
        case OrderFlowAlignment.conflicting.rawValue:
            return ("OF · Conflict", "exclamationmark.triangle.fill", theme.negative)
        case OrderFlowAlignment.unavailable.rawValue:
            return ("OF · Thin", "minus.circle.fill", theme.textSecondary)
        default:
            return ("OF · Mixed", "waveform.path.ecg", theme.accent)
        }
    }

    public var body: some View {
        let desc = descriptor
        Button(action: onTap) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: desc.icon)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(desc.color)
                    .accessibilityHidden(true)
                Text(desc.label)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(desc.color)
                    .lineLimit(1)
                Image(systemName: "chevron.right")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(desc.color.opacity(0.85))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
            .background(desc.color.opacity(0.14), in: Capsule())
            .overlay(Capsule().strokeBorder(desc.color.opacity(0.35), lineWidth: 0.75))
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(desc.label). Tap for plain-English order flow details.")
    }
}

/// Tappable plain-English Order Flow Detail Sheet driven by `OrderFlowNarrativeBuilder`.
/// Works identically for live `TradeSignal` cards and captured `TrackedJournalTrade` records.
public struct OrderFlowInsightSheet: View {
    public let payload: OrderFlowSheetPayload
    public let use24HourTime: Bool
    public let useUTCTimeZone: Bool

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    public init(
        payload: OrderFlowSheetPayload,
        use24HourTime: Bool = true,
        useUTCTimeZone: Bool = true
    ) {
        self.payload = payload
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
    }

    private var precision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: payload.symbol,
            marketClass: .crypto,
            referencePrice: payload.entry ?? payload.summary.bidWallPrice ?? payload.summary.askWallPrice
        )
    }

    private func buildNarrative() -> OrderFlowNarrative {
        OrderFlowNarrativeBuilder.build(
            summary: payload.summary,
            direction: payload.direction,
            entry: payload.entry,
            stopLoss: payload.stopLoss,
            target1: payload.target1,
            target2: payload.target2,
            precision: precision
        )
    }

    private func alignmentVisual(for info: OrderFlowNarrative) -> (title: String, icon: String, color: Color) {
        switch info.alignment {
        case OrderFlowAlignment.aligned.rawValue:
            return ("ALIGNED", "checkmark.circle.fill", theme.positive)
        case OrderFlowAlignment.conflicting.rawValue:
            return ("CONFLICT", "exclamationmark.triangle.fill", theme.negative)
        case OrderFlowAlignment.unavailable.rawValue:
            return ("THIN BOOK", "minus.circle.fill", theme.textSecondary)
        default:
            return ("MIXED", "waveform.path.ecg", theme.accent)
        }
    }

    private func capturedStampLabel(for info: OrderFlowNarrative) -> String {
        if let ts = info.capturedAtEpochSeconds {
            let formatted = TimeDisplayFormatter.formatDateTime(
                epochSeconds: ts,
                use24Hour: use24HourTime,
                useUTC: useUTCTimeZone
            )
            if payload.isHistoricalSnapshot {
                return "Captured at Signal Time · \(formatted)"
            }
            let ageSec = max(0, Int(Date().timeIntervalSince1970 - ts))
            let ageText: String
            if ageSec < 60 {
                ageText = "\(ageSec)s ago"
            } else if ageSec < 3_600 {
                ageText = "\(ageSec / 60)m ago"
            } else {
                ageText = "\(ageSec / 3_600)h ago"
            }
            return "\(formatted) · \(ageText)"
        }
        return payload.isHistoricalSnapshot ? "Captured at Signal Time" : "Live Scan Snapshot"
    }

    private func isUnavailableOrThin(for info: OrderFlowNarrative) -> Bool {
        (payload.summary.isLowLiquidity == true) || (info.alignment == OrderFlowAlignment.unavailable.rawValue)
    }

    private func isCVDEvaluated(for info: OrderFlowNarrative) -> Bool {
        guard !isUnavailableOrThin(for: info), info.isLiveStream else { return false }
        if let sampleCount = payload.summary.tradeSampleCount {
            return sampleCount >= OrderFlowAnalyzer.minTradesForCVDAndAbsorption
        }
        return abs(info.cvdRatio) >= 0.001
    }

    private func cvdUnavailableLabel(for info: OrderFlowNarrative) -> String {
        if isUnavailableOrThin(for: info) {
            return "Unavailable (Thin Book)"
        }
        if !info.isLiveStream {
            return "Not Evaluated (REST)"
        }
        if let sampleCount = payload.summary.tradeSampleCount {
            if sampleCount == 0 {
                return "Not Evaluated (0 Trades)"
            }
            if sampleCount < OrderFlowAnalyzer.minTradesForCVDAndAbsorption {
                return "Warming Up (\(sampleCount)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption))"
            }
        }
        return "Not Evaluated (0 Trades)"
    }

    private func cvdUnavailableExplanation(for info: OrderFlowNarrative) -> String {
        if isUnavailableOrThin(for: info) {
            return "Aggressive buy/sell split stays hidden while the order book is thin or unavailable."
        }
        if !info.isLiveStream {
            return "Not Evaluated (REST): Batch REST snapshots observe resting book depth only, with zero live trade tape."
        }
        if let sampleCount = payload.summary.tradeSampleCount,
           sampleCount > 0,
           sampleCount < OrderFlowAnalyzer.minTradesForCVDAndAbsorption {
            return "Live trade tape is warming up (\(sampleCount)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption) trades) — aggressive buy/sell split stays hidden until a full sample arrives."
        }
        return "Live trade tape is warming up — aggressive buy/sell split stays hidden until real executions arrive."
    }

    public var body: some View {
        // Build narrative exactly ONCE per render pass (never 6x via computed properties)
        let info = buildNarrative()
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    heroVerdictCard(info)
                    bookAndFlowCard(info)
                    eventsSection(info)
                    wallsSection(info)
                    takeawayCallout(info)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.md)
            }
            .themedCanvasBackground()
            .navigationTitle("Order Flow · \(payload.symbol)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    // MARK: - Section 1: Hero Directional Verdict

    private func heroVerdictCard(_ info: OrderFlowNarrative) -> some View {
        let visual = alignmentVisual(for: info)
        let stampLabel = capturedStampLabel(for: info)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xs) {
                Label(visual.title, systemImage: visual.icon)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(visual.color)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(visual.color.opacity(0.14), in: Capsule())

                Text("\(info.venue) · \(info.isLiveStream ? "Live Stream" : "REST Snapshot")")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(theme.surfaceElevated, in: Capsule())

                if let spread = info.spreadBps, spread.isFinite {
                    Text(String(format: "%.1f bps spread", spread))
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                }
            }

            Text(info.heroVerdict)
                .font(DesignTokens.Typography.heroTitle)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: payload.isHistoricalSnapshot ? "camera.aperture" : "clock")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textTertiary)
                    .accessibilityHidden(true)
                Text(stampLabel)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - Section 2: Resting Book Pressure & Aggressive Flow (CVD)

    private func bookAndFlowCard(_ info: OrderFlowNarrative) -> some View {
        let unavailableOrThin = isUnavailableOrThin(for: info)
        let bidPct = Int((info.bidPressureFraction * 100.0).rounded())
        let askPct = 100 - bidPct
        let cvdEvaluated = isCVDEvaluated(for: info)
        let buyPct = Int((info.aggressiveBuyFraction * 100.0).rounded())
        let sellPct = 100 - buyPct

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            Text("BOOK PRESSURE & AGGRESSIVE TAPE")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)

            // Resting Order Book Bar — strictly honest when book is thin or unavailable
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Resting Book Pressure")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    if unavailableOrThin {
                        Label("Unavailable (Thin Book)", systemImage: "minus.circle")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(theme.surfaceElevated, in: Capsule())
                    } else {
                        Text(String(format: "OBI %+.0f%%", info.obiWeighted * 100.0))
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(info.obiWeighted >= 0 ? theme.positive : theme.negative)
                    }
                }

                if unavailableOrThin {
                    Capsule()
                        .fill(theme.hairline)
                        .frame(height: 8)
                        .accessibilityHidden(true)
                } else {
                    pressureSplitBar(leftFraction: info.bidPressureFraction)

                    HStack {
                        Text("Bids \(bidPct)%")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.positive)
                        Spacer()
                        Text("Asks \(askPct)%")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.negative)
                    }
                }

                Text(info.restingBookSummary)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(unavailableOrThin ? theme.textTertiary : theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider().overlay(theme.hairline)

            // Aggressive Flow (CVD) — strictly honest on thin-book, REST-only, 0-trade, and <20-trade warm-up snapshots
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Aggressive Flow (CVD)")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    if cvdEvaluated {
                        Text(String(format: "CVD %+.0f%%", info.cvdRatio * 100.0))
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(info.cvdRatio >= 0 ? theme.positive : theme.negative)
                    } else {
                        Label(
                            cvdUnavailableLabel(for: info),
                            systemImage: "minus.circle"
                        )
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(theme.surfaceElevated, in: Capsule())
                    }
                }

                if cvdEvaluated {
                    pressureSplitBar(leftFraction: info.aggressiveBuyFraction)

                    HStack {
                        Text("Market Buys \(buyPct)%")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.positive)
                        Spacer()
                        Text("Market Sells \(sellPct)%")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.negative)
                    }
                } else {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Capsule()
                            .fill(theme.hairline)
                            .frame(height: 8)
                            .accessibilityHidden(true)
                    }
                    Text(cvdUnavailableExplanation(for: info))
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Text(info.aggressiveFlowSummary)
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(cvdEvaluated ? theme.textSecondary : theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func pressureSplitBar(leftFraction: Double) -> some View {
        let clamped = min(0.96, max(0.04, leftFraction))
        return GeometryReader { geo in
            let totalW = max(1, geo.size.width)
            let leftW = totalW * CGFloat(clamped)
            HStack(spacing: 2) {
                Rectangle()
                    .fill(theme.positive)
                    .frame(width: max(4, leftW - 1))
                Rectangle()
                    .fill(theme.negative)
                    .frame(maxWidth: .infinity)
            }
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .accessibilityHidden(true)
    }

    // MARK: - Section 3: What Happened & How

    private func eventsSection(_ info: OrderFlowNarrative) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("WHAT HAPPENED & HOW")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)

            ForEach(info.eventCards) { card in
                let toneColor = color(for: card.tone)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(card.title)
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text(card.statusLabel)
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(toneColor)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(toneColor.opacity(0.14), in: Capsule())
                    }
                    Text(card.detail)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(card.isEvaluated ? theme.textSecondary : theme.textTertiary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DesignTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                )
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - Section 4: Liquidity Walls vs. Your Levels

    private func wallsSection(_ info: OrderFlowNarrative) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("LIQUIDITY WALLS VS. YOUR LEVELS")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)

            if payload.isBrokerOffsetActive {
                Label("Exchange Prices (Broker Offset Excluded)", systemImage: "info.circle")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(theme.surfaceElevated, in: Capsule())
                    .accessibilityLabel("Wall comparisons use raw exchange prices with your display broker offset excluded.")
            }

            if info.wallLevelComparisons.isEmpty {
                Text("No oversized resting bid or ask walls detected near your planned levels.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
            } else {
                ForEach(info.wallLevelComparisons) { wall in
                    let isBid = wall.side.lowercased().contains("bid")
                    let sideColor = wall.isBlockingTarget
                        ? theme.warning
                        : (isBid ? theme.positive : theme.negative)
                    let sideIcon = wall.isBlockingTarget
                        ? "exclamationmark.triangle.fill"
                        : (isBid ? "arrow.up.right" : "arrow.down.right")

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Label(wall.side.uppercased(), systemImage: sideIcon)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(sideColor)
                            Text(wall.formattedPrice)
                                .font(DesignTokens.Typography.primaryValue)
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: DesignTokens.Spacing.xxs)
                            Text(wall.statusBadge)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(wall.isConfirmed ? sideColor : theme.textSecondary)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                                .background((wall.isConfirmed ? sideColor : theme.textSecondary).opacity(0.14), in: Capsule())
                                .lineLimit(1)
                        }

                        if (wall.distanceBps?.isFinite == true) || ((wall.sizeMultiple ?? 0).isFinite && (wall.sizeMultiple ?? 0) > 0) {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                if let bps = wall.distanceBps, bps.isFinite {
                                    Text(String(format: "%.0f bps away", bps))
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textTertiary)
                                }
                                if let mult = wall.sizeMultiple, mult.isFinite, mult > 0 {
                                    Text(String(format: "%.1fx depth", mult))
                                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                        .foregroundStyle(theme.textSecondary)
                                }
                            }
                        }

                        Text(wall.levelRelation)
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(wall.isBlockingTarget ? theme.textPrimary : theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(DesignTokens.Spacing.md)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                            .fill(wall.isBlockingTarget ? theme.warning.opacity(0.12) : theme.surfaceElevated)
                    )
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - Section 5: 2-Line Actionable Takeaway

    private func takeawayCallout(_ info: OrderFlowNarrative) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "lightbulb.max.fill")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text("DIRECTIONAL TAKEAWAY")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.accent)
            }
            Text(info.actionableTakeaway)
                .font(DesignTokens.Typography.body.weight(.medium))
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                .fill(theme.accentSubtle)
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                        .strokeBorder(theme.accent.opacity(0.35), lineWidth: 1.0)
                )
        )
    }

    private func color(for tone: OrderFlowEventTone) -> Color {
        switch tone {
        case .bullish: return theme.positive
        case .bearish: return theme.negative
        case .warning: return theme.warning
        case .neutral: return theme.textSecondary
        case .unavailable: return theme.textTertiary
        }
    }
}
