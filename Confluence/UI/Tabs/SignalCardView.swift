import SwiftUI
@preconcurrency import Pow
import SignalEngine

// MARK: - Native SwiftUI Wrapping Flow Layout (Zero Mid-Word Pill Clipping)

public struct ConfluenceFlowLayout: Layout {
    public var horizontalSpacing: CGFloat
    public var verticalSpacing: CGFloat

    public init(horizontalSpacing: CGFloat = 6, verticalSpacing: CGFloat = 6) {
        self.horizontalSpacing = horizontalSpacing
        self.verticalSpacing = verticalSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + size.width)
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? totalWidth, height: currentY + rowHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: min(size.width, bounds.width), height: size.height)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Isolated Live Price Leaf Views (Zero Parent Card Invalidation on Ticks)

private struct SignalLivePriceLeafView: View {
    let symbol: String
    let marketClass: MarketClass
    let referencePrice: Double?
    let livePriceService: LivePriceService
    let palette: ConfluencePalette

    var body: some View {
        if let quote = livePriceService.latest(for: symbol) {
            let prec = PriceFormatHelper.precision(
                for: symbol,
                marketClass: marketClass,
                referencePrice: referencePrice ?? quote.price
            )
            let isUp = (referencePrice.map { quote.price >= $0 } ?? true)
            HStack(spacing: 4) {
                Circle()
                    .fill(quote.isStreaming ? palette.longEmerald : palette.secondaryInk)
                    .frame(width: 5, height: 5)
                Text(prec.format(quote.price))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(isUp ? palette.longEmerald : palette.shortCrimson)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(palette.elevatedSurface, in: Capsule())
        }
    }
}

private struct SignalMiniChartLeafView: View {
    let symbol: String
    let candles: [Candle]
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let palette: ConfluencePalette
    let height: CGFloat
    let livePriceService: LivePriceService

    @State private var throttledLivePrice: Double? = nil
    @State private var miniThrottle = LiveChartThrottle(minimumIntervalSeconds: 1.0)

    var body: some View {
        let latestPrice = livePriceService.latest(for: symbol)?.price
        MiniCandlestickCanvas(
            candles: candles,
            levels: levels,
            overlays: overlays,
            palette: palette,
            height: height,
            livePrice: throttledLivePrice
        )
        .equatable()
        .onAppear {
            if throttledLivePrice == nil, let latestPrice {
                throttledLivePrice = latestPrice
            }
        }
        .onChange(of: latestPrice) { _, newPrice in
            guard let newPrice else { return }
            let now = Date().timeIntervalSince1970
            if throttledLivePrice == nil || miniThrottle.shouldEmit(at: now) {
                throttledLivePrice = newPrice
            }
        }
    }
}

// MARK: - Signal Card View (Clean Collapsed Face + In-Place Smooth Expansion)

public struct SignalCardView: View {
    let signal: TradeSignal
    let outcome: SignalOutcomeRecord?
    let displayLevelsOverride: TradeLevels?
    let brokerOffsetInfo: BrokerPriceOffset?
    let isBrokerAdjusted: Bool
    let correlationWarnings: [CorrelationPairWarning]
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let palette: ConfluencePalette
    let density: CardDensity
    let showMiniChart: Bool
    let animateArrival: Bool
    let hapticsEnabled: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let isExpanded: Bool
    let livePriceService: LivePriceService
    let onToggleExpand: () -> Void
    let onToggleSelect: (() -> Void)?
    let onDelete: (() -> Void)?
    let onToggleBrokerAdjusted: (() -> Void)?
    let onOpenPositionSizer: (() -> Void)?
    let onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)?
    let onOpenGlossaryTerm: ((String) -> Void)?
    let onOpenChart: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var showStrategyDetails = false
    @State private var showScoreExplanation = false
    @State private var arrivalTriggerCount = 0
    @State private var didCopy = false

    public init(
        signal: TradeSignal,
        outcome: SignalOutcomeRecord? = nil,
        displayLevelsOverride: TradeLevels? = nil,
        brokerOffsetInfo: BrokerPriceOffset? = nil,
        isBrokerAdjusted: Bool = false,
        correlationWarnings: [CorrelationPairWarning] = [],
        use24HourTime: Bool = false,
        useUTCTimeZone: Bool = false,
        palette: ConfluencePalette,
        density: CardDensity,
        showMiniChart: Bool,
        animateArrival: Bool,
        hapticsEnabled: Bool,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        isExpanded: Bool = false,
        livePriceService: LivePriceService,
        onToggleExpand: @escaping () -> Void = {},
        onToggleSelect: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onToggleBrokerAdjusted: (() -> Void)? = nil,
        onOpenPositionSizer: (() -> Void)? = nil,
        onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)? = nil,
        onOpenGlossaryTerm: ((String) -> Void)? = nil,
        onOpenChart: @escaping () -> Void
    ) {
        self.signal = signal
        self.outcome = outcome
        self.displayLevelsOverride = displayLevelsOverride
        self.brokerOffsetInfo = brokerOffsetInfo
        self.isBrokerAdjusted = isBrokerAdjusted
        self.correlationWarnings = correlationWarnings
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.palette = palette
        self.density = density
        self.showMiniChart = showMiniChart
        self.animateArrival = animateArrival
        self.hapticsEnabled = hapticsEnabled
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.isExpanded = isExpanded
        self.livePriceService = livePriceService
        self.onToggleExpand = onToggleExpand
        self.onToggleSelect = onToggleSelect
        self.onDelete = onDelete
        self.onToggleBrokerAdjusted = onToggleBrokerAdjusted
        self.onOpenPositionSizer = onOpenPositionSizer
        self.onOpenOrderFlow = onOpenOrderFlow
        self.onOpenGlossaryTerm = onOpenGlossaryTerm
        self.onOpenChart = onOpenChart
    }

    private var activeLevels: TradeLevels? {
        displayLevelsOverride ?? signal.levels
    }

    private var compactPreviewLine: String {
        let stratCount = max(signal.matchedStrategyIDs.count, signal.alignedStrategies.count)
        let proDir = signal.psychologyReport.proDirection.rawValue.capitalized
        var parts: [String] = []
        if stratCount > 0 {
            parts.append("\(stratCount) \(stratCount == 1 ? "strategy" : "strategies")")
        }
        parts.append("Pro: \(proDir)")
        parts.append(signal.killzone.displayName)
        return parts.joined(separator: " · ")
    }

    public var body: some View {
        let dec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: activeLevels?.entryMid)
        let accentBorder: Color? = {
            if isSelecting && isSelected { return palette.shortCrimson }
            if palette.themePreset.isLiquidGlassModern { return nil }
            if signal.category == .strongSignal { return palette.champagneGold }
            if signal.category == .trapAlert { return palette.trapAmber }
            return palette.border
        }()

        VStack(alignment: .leading, spacing: density == .compact ? 10 : 12) {
            if palette.themePreset.isLiquidGlassModern {
                liquidGlassCardFace(decimals: dec)
            } else {
                // Classic Obsidian Sovereign Card Face
                HStack(spacing: 8) {
                    if isSelecting {
                        Button {
                            onToggleSelect?()
                        } label: {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.title3)
                                .foregroundStyle(isSelected ? palette.shortCrimson : palette.tertiaryInk)
                        }
                        .buttonStyle(.plain)
                    }

                    SovereignStarEmblem(
                        size: 16,
                        color: signal.category == .trapAlert ? palette.trapAmber : (signal.category == .weakSignal ? palette.secondaryInk : palette.champagneGold)
                    )

                    Text(cardRibbonTitle)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(signal.category == .weakSignal ? palette.secondaryInk : palette.champagneGold)
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    topStatusBadge
                }

                HStack(alignment: .center, spacing: 10) {
                    VStack(alignment: .leading, spacing: 5) {
                        HStack(alignment: .center, spacing: 7) {
                            AssetBadgeIcon(
                                symbol: signal.symbol,
                                marketClass: signal.marketClass,
                                palette: palette,
                                size: 24
                            )
                            Text(signal.symbol)
                                .font(.title3.weight(.bold))
                                .foregroundStyle(palette.primaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)

                            directionArrowChip

                            SignalLivePriceLeafView(
                                symbol: signal.symbol,
                                marketClass: signal.marketClass,
                                referencePrice: activeLevels?.entryMid ?? signal.recentCandles.last?.close,
                                livePriceService: livePriceService,
                                palette: palette
                            )
                        }

                        HStack(spacing: 5) {
                            Image(systemName: signal.category == .trapAlert ? "exclamationmark.triangle.fill" : "crown.fill")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.color(for: signal.tier))
                            Text(signal.strengthBreakdown?.strengthLabel ?? signal.tier.displayName)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(palette.color(for: signal.tier))
                                .lineLimit(1)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryInk)
                            Text(signal.timeframe.displayLabel)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(palette.primaryInk)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(palette.tertiaryInk)
                            Text(formattedGeneratedStamp(epochSeconds: signal.generatedAtEpochSeconds))
                                .font(.caption2.weight(.medium).monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        }

                        ConfluenceFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                            if let lifecycle = lifecycleBadge {
                                badgePill(lifecycle.text, color: lifecycle.color, fill: lifecycle.color.opacity(0.14))
                            }
                            if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
                                OrderFlowSignPill(summary: ofSummary, palette: palette) {
                                    onOpenOrderFlow?(ofSummary)
                                }
                            } else if signal.isMarketClosedSnapshot {
                                let reasonText = signal.marketClosedReason ?? "Closed"
                                badgePill("Closed · \(reasonText)", color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                            }
                        }
                    }

                    Spacer(minLength: 4)

                    VStack(spacing: 7) {
                        confidenceGauge

                        Button {
                            if isSelecting {
                                onToggleSelect?()
                            } else {
                                onOpenChart()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text("View Chart")
                                    .font(.system(size: 10, weight: .bold))
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(palette.champagneGold)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(
                                Capsule().fill(palette.isLight ? palette.elevatedSurface : Color(hex: 0x11151E, opacity: 0.9))
                            )
                            .overlay(
                                Capsule().strokeBorder(palette.champagneGold.opacity(0.55), lineWidth: 0.85)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                if let lv = activeLevels {
                    let levelDec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: lv.entryMid)
                    if density != .compact {
                        sovereignLevelsStrip(levels: lv, decimals: levelDec)
                    } else {
                        SignalRiskRewardLadderView(
                            symbol: signal.symbol,
                            marketClass: signal.marketClass,
                            direction: signal.direction,
                            levels: lv,
                            livePriceService: livePriceService,
                            palette: palette,
                            showFullAnchors: true
                        )
                    }
                }

                if showMiniChart && !signal.recentCandles.isEmpty {
                    Button {
                        if isSelecting {
                            onToggleSelect?()
                        } else {
                            onOpenChart()
                        }
                    } label: {
                        ZStack(alignment: .topTrailing) {
                            SignalMiniChartLeafView(
                                symbol: signal.symbol,
                                candles: signal.recentCandles,
                                levels: activeLevels,
                                overlays: signal.overlays,
                                palette: palette,
                                height: density == .compact ? 84 : 114,
                                livePriceService: livePriceService
                            )
                            if let lv = activeLevels {
                                let tagDec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: lv.tp1)
                                Text(PriceFormatHelper.format(lv.tp1, decimals: tagDec))
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .foregroundStyle(palette.onAccentInk)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(palette.longEmerald, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                    .padding(6)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                SignalNarrativeBox(
                    narrative: signal.narrative ?? SignalNarrativeBuilder.build(for: signal),
                    category: signal.category,
                    palette: palette
                )

                Button {
                    onToggleExpand()
                } label: {
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(isExpanded ? "Hide info" : "Show more info")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                            if !isExpanded {
                                Text(compactPreviewLine)
                                    .font(.caption2)
                                    .foregroundStyle(palette.secondaryInk)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.champagneGold)
                            .rotationEffect(.degrees(isExpanded ? 180 : 0))
                            .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: isExpanded)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(palette.border, lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
            }

            // Expanded In-Place Institutional Details (Narrative + Psychology + Strategies + Sizer + Chart)
            if isExpanded {
                if palette.themePreset.isLiquidGlassModern {
                    SignalNarrativeBox(
                        narrative: signal.narrative ?? SignalNarrativeBuilder.build(for: signal),
                        category: signal.category,
                        palette: palette
                    )
                }
                expandedDetailContent(decimals: dec)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(density == .compact ? 14 : 17)
        .institutionalCard(palette: palette, accentBorder: accentBorder)
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggleSelect?()
            }
        }
        .contextMenu {
            Button {
                onOpenChart()
            } label: {
                Label("Open Interactive Chart", systemImage: "chart.xyaxis.line")
            }
            if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
                Button {
                    onOpenOrderFlow?(ofSummary)
                } label: {
                    Label("Order Flow Breakdown", systemImage: "waveform.path.ecg")
                }
            }
            if let onOpenPositionSizer, activeLevels != nil {
                Button {
                    onOpenPositionSizer()
                } label: {
                    Label("Position Size Calculator", systemImage: "function")
                }
            }
            Button {
                UIPasteboard.general.string = formattedSetupCopyText(decimals: dec)
            } label: {
                Label("Copy Setup", systemImage: "doc.on.doc")
            }
            if let onDelete {
                Divider()
                Button(role: .destructive) {
                    onDelete()
                } label: {
                    Label("Delete Signal", systemImage: "trash")
                }
            }
        }
        .changeEffect(.shine(duration: 0.9), value: arrivalTriggerCount, isEnabled: animateArrival && !reduceMotion)
        .onAppear {
            if animateArrival && !reduceMotion && arrivalTriggerCount == 0 {
                arrivalTriggerCount = 1
            }
        }
    }

    // MARK: - Expanded In-Place Content

    @ViewBuilder
    private func expandedDetailContent(decimals dec: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Wrapping context pills (zero mid-word clipping)
            ConfluenceFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                badgePill(signal.killzone.displayName, color: palette.secondaryInk, fill: palette.elevatedSurface)
                badgePill("HTF \(signal.htfTimeframe.displayLabel): \(signal.htfBias.rawValue.uppercased())", color: palette.color(for: signal.htfBias), fill: palette.elevatedSurface)

                ForEach(correlationWarnings.prefix(3)) { warn in
                    badgePill(warn.badgeText, color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                }
                if let offsetInfo = brokerOffsetInfo {
                    Button {
                        onToggleBrokerAdjusted?()
                    } label: {
                        let staleSuffix = offsetInfo.isStale() ? " · Stale >24h" : ""
                        let label = isBrokerAdjusted ? "Broker-Adjusted\(staleSuffix)" : "Feed Prices (Tap for Broker)"
                        badgePill(
                            label,
                            color: isBrokerAdjusted ? palette.champagneGold : palette.secondaryInk,
                            fill: (isBrokerAdjusted ? palette.champagneGold : palette.elevatedSurface).opacity(isBrokerAdjusted ? 0.16 : 1.0)
                        )
                    }
                    .buttonStyle(.plain)
                }
                if signal.isMarketClosedSnapshot, signal.marketClass == .crypto, signal.orderFlowSummary != nil {
                    let reasonText = signal.marketClosedReason ?? "Last Bar"
                    badgePill("Market Closed · \(reasonText)", color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                }
                if let pre = signal.preNewsBadge {
                    badgePill(pre, color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                }
                if let post = signal.postNewsCatalystBadge {
                    badgePill(post, color: palette.champagneGold, fill: palette.champagneGold.opacity(0.14))
                }
            }

            // Signal Strength Breakdown (4 transparent quantitative pillars)
            if let bd = signal.strengthBreakdown {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.caption2)
                            .foregroundStyle(palette.champagneGold)
                        Text("Signal Strength Breakdown · \(bd.strengthLabel)")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                    }
                    breakdownRow("Technical Math (ICT / Trend / HTF)", score: bd.technicalScore)
                    breakdownRow("Psychology & Positioning", score: bd.psychologyScore)
                    breakdownRow("News & Macro Catalyst", score: bd.newsMacroScore)
                    breakdownRow("Regime & Session Risk Adj.", score: bd.regimeRiskAdjustment)
                    Divider().overlay(palette.border)
                    HStack {
                        Text("Raw Confluence Score")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        Text("\(Int(bd.finalConfidencePercent.rounded()))/100 · \(bd.strengthLabel)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(palette.color(for: signal.tier))
                    }
                    if let calProb = signal.calibratedProbability {
                        HStack {
                            Text("Calibrated Win Prob. (n=\(signal.calibrationSampleCount ?? 100))")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondaryInk)
                            Spacer()
                            Text("\(Int((calProb * 100.0).rounded()))%")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(palette.champagneGold)
                        }
                    }
                    if !bd.notes.isEmpty {
                        Text(bd.notes.joined(separator: " · "))
                            .font(.system(size: 10))
                            .foregroundStyle(palette.tertiaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .background(palette.elevatedSurface.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Matched Strategies Provenance (Wrapping FlowLayout + Glossary (i) deep-link)
            if !signal.alignedStrategies.isEmpty || !signal.matchedStrategyIDs.isEmpty {
                let matchedCount = max(signal.matchedStrategyIDs.count, signal.alignedStrategies.count)
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Matched Strategies (\(matchedCount))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        if !signal.alignedStrategies.isEmpty {
                            Button {
                                withAnimation(.snappy(duration: 0.22, extraBounce: 0.0)) {
                                    showStrategyDetails.toggle()
                                }
                            } label: {
                                Text(showStrategyDetails ? "Hide weights" : "Show weights")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(palette.champagneGold)
                            }
                            .buttonStyle(.plain)
                        }
                        if let onOpenGlossaryTerm {
                            Button {
                                onOpenGlossaryTerm("")
                            } label: {
                                Image(systemName: "info.circle")
                                    .font(.caption)
                                    .foregroundStyle(palette.secondaryInk)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Open strategy glossary")
                        }
                    }

                    ConfluenceFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        if !signal.matchedStrategyIDs.isEmpty {
                            ForEach(signal.matchedStrategyIDs) { sid in
                                Button {
                                    onOpenGlossaryTerm?(sid.displayName)
                                } label: {
                                    badgePill(sid.displayName, color: palette.primaryInk, fill: palette.elevatedSurface)
                                }
                                .buttonStyle(.plain)
                            }
                        } else {
                            ForEach(signal.alignedStrategies) { strat in
                                Button {
                                    onOpenGlossaryTerm?(strat.name)
                                } label: {
                                    badgePill(StrategyID.displayName(forRawKey: strat.name), color: palette.primaryInk, fill: palette.elevatedSurface)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }

                    if showStrategyDetails {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(signal.alignedStrategies) { strat in
                                HStack(alignment: .top, spacing: 8) {
                                    Circle()
                                        .fill(palette.color(for: strat.direction))
                                        .frame(width: 6, height: 6)
                                        .padding(.top, 5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(StrategyID.displayName(forRawKey: strat.name))
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(palette.primaryInk)
                                            Spacer()
                                            Text("W \(String(format: "%.2f", strat.weight)) · WR \(Int((strat.historicalWinRate * 100).rounded()))%")
                                                .font(.caption2.monospacedDigit())
                                                .foregroundStyle(palette.tertiaryInk)
                                        }
                                        Text(strat.detail)
                                            .font(.caption2)
                                            .foregroundStyle(palette.secondaryInk)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                        .padding(10)
                        .background(palette.elevatedSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }

            // Market Psychology & Pro-vs-Beginner Module
            psychologyModule

            // Optional AI Judge 1-line Caution / Confirmation Badge
            if let ai = signal.aiJudgment {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: signal.aiConfirmed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(signal.aiConfirmed ? palette.champagneGold : palette.trapAmber)
                        .font(.caption)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(signal.aiConfirmed ? "AI Judge Confirmed (Q\(ai.setupQuality)/3 · \(Int((ai.confidence * 100).rounded()))%)" : "AI Judge Caution (Q\(ai.setupQuality)/3 · \(ai.riskState.rawValue))")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(signal.aiConfirmed ? palette.champagneGold : palette.trapAmber)
                        Text(ai.invalidationCheck)
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevatedSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            // Footer Actions: Bar Timestamp + Position Sizer + Order Flow + Delete + Copy Setup
            VStack(alignment: .leading, spacing: 8) {
                Text("Bar \(TimeDisplayFormatter.formatDateTime(epochSeconds: signal.barCloseEpochSeconds, use24Hour: use24HourTime, useUTC: useUTCTimeZone))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                ConfluenceFlowLayout(horizontalSpacing: 7, verticalSpacing: 7) {
                    if let onOpenPositionSizer, activeLevels != nil {
                        Button {
                            onOpenPositionSizer()
                        } label: {
                            Label("Size", systemImage: "function")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.elevatedSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }

                    if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
                        Button {
                            onOpenOrderFlow?(ofSummary)
                        } label: {
                            Label("Order Flow", systemImage: "waveform.path.ecg")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.champagneGold)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(palette.elevatedSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.4), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }

                    if !isSelecting, let onDelete {
                        Button(role: .destructive) {
                            onDelete()
                        } label: {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(palette.shortCrimson.opacity(0.85))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(palette.elevatedSurface, in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Delete signal")
                    }

                    Button {
                        UIPasteboard.general.string = formattedSetupCopyText(decimals: dec)
                        SignalSoundEngine.shared.playCopyConfirmationHaptic(enabled: hapticsEnabled)
                        withAnimation { didCopy = true }
                        Task {
                            try? await Task.sleep(nanoseconds: 1_400_000_000)
                            withAnimation { didCopy = false }
                        }
                    } label: {
                        Label(didCopy ? "Copied" : "Copy", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(didCopy ? palette.longEmerald : palette.primaryInk)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(palette.elevatedSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func formattedSetupCopyText(decimals: Int) -> String {
        guard isBrokerAdjusted, let lv = activeLevels else {
            return signal.formattedCopyText(decimals: decimals)
        }
        let fmt = "%.\(decimals)f"
        var lines = [
            "CONFLUENCE \(signal.direction.rawValue.uppercased()) | \(signal.symbol) (\(signal.timeframe.displayLabel)) [Broker-Adjusted]",
            "Score: \(Int(signal.confidencePercent.rounded()))/100 (\(signal.tier.displayName)) | Regime: \(signal.regime.badgeLabel) | \(signal.killzone.displayName)",
            "Entry Zone: \(String(format: fmt, lv.entryLow)) - \(String(format: fmt, lv.entryHigh))",
            "Stop Loss: \(String(format: fmt, lv.stopLoss)) (-\(String(format: "%.2f", lv.riskPercent))%)",
            "TP1: \(String(format: fmt, lv.tp1)) (+\(String(format: "%.2f", lv.reward1Percent))%) | R:R 1:\(String(format: "%.2f", lv.riskRewardRatio))"
        ]
        if lv.isTP2Enabled {
            lines.append("TP2: \(String(format: fmt, lv.tp2)) (+\(String(format: "%.2f", lv.reward2Percent))%)")
        }
        return lines.joined(separator: "\n")
    }

    private func formattedGeneratedStamp(epochSeconds: TimeInterval) -> String {
        let dateTime = TimeDisplayFormatter.formatDateTime(epochSeconds: epochSeconds, use24Hour: use24HourTime, useUTC: useUTCTimeZone)
        let ageSeconds = max(0, Date().timeIntervalSince1970 - epochSeconds)
        let ageText: String
        if ageSeconds < 60 {
            ageText = "just now"
        } else if ageSeconds < 3_600 {
            ageText = "\(Int(ageSeconds / 60))m ago"
        } else if ageSeconds < 86_400 {
            ageText = "\(Int(ageSeconds / 3_600))h ago"
        } else {
            ageText = "\(Int(ageSeconds / 86_400))d ago"
        }
        return "\(dateTime) · \(ageText)"
    }

    private func entryZoneCell(low: String, high: String, mid: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("ENTRY ZONE")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.tertiaryInk)
            Text(low)
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.champagneGold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("to \(high)")
                .font(.system(size: 11, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.champagneGold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text("Mid \(mid)")
                .font(.system(size: 9).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(palette.elevatedSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func breakdownRow(_ title: String, score: Double) -> some View {
        let color: Color = score > 0.05 ? palette.longEmerald : (score < -0.05 ? palette.shortCrimson : palette.secondaryInk)
        return HStack {
            Text(title)
                .font(.caption2)
                .foregroundStyle(palette.secondaryInk)
            Spacer()
            Text(String(format: "%+.1f pts", score))
                .font(.caption2.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
        }
    }

    private var cardRibbonTitle: String {
        switch signal.category {
        case .strongSignal:
            return signal.tier == .aPlusInstitutional ? "Premium Signal" : "Strong Signal"
        case .trapAlert:
            return signal.trapDirection?.rawValue ?? "Trap Alert"
        case .weakSignal:
            return "Filtered Setup"
        }
    }

    @ViewBuilder
    private var topStatusBadge: some View {
        if signal.aiConfirmed {
            iconBadgePill(
                "AI Confirmed",
                systemImage: "checkmark.circle.fill",
                color: palette.longEmerald,
                fill: palette.longEmerald.opacity(0.16)
            )
            .overlay(Capsule().strokeBorder(palette.longEmerald.opacity(0.45), lineWidth: 0.7))
        } else if signal.category == .strongSignal {
            let label = signal.confidencePercent >= 80 ? "High Confidence" : signal.regime.badgeLabel
            let color = signal.confidencePercent >= 80 ? palette.longEmerald : palette.color(for: signal.regime)
            iconBadgePill(
                label,
                systemImage: "checkmark.circle.fill",
                color: color,
                fill: color.opacity(0.15)
            )
            .overlay(Capsule().strokeBorder(color.opacity(0.42), lineWidth: 0.7))
        } else {
            let color = palette.color(for: signal.regime)
            badgePill(signal.regime.badgeLabel, color: color, fill: color.opacity(0.14))
                .overlay(Capsule().strokeBorder(color.opacity(0.35), lineWidth: 0.7))
        }
    }

    private var directionArrowChip: some View {
        let dirColor = palette.color(for: signal.direction)
        let arrowIcon = signal.direction == .long ? "arrow.up.right" : (signal.direction == .short ? "arrow.down.right" : "minus")
        return Image(systemName: arrowIcon)
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(dirColor)
            .frame(width: 22, height: 22)
            .background(dirColor.opacity(0.18), in: Circle())
            .overlay(Circle().strokeBorder(dirColor.opacity(0.45), lineWidth: 0.75))
            .accessibilityLabel(signal.direction.rawValue)
    }

    private func sovereignLevelsStrip(levels lv: TradeLevels, decimals dec: Int) -> some View {
        let entryLow = PriceFormatHelper.format(lv.entryLow, decimals: dec)
        let entryHigh = PriceFormatHelper.format(lv.entryHigh, decimals: dec)
        let slText = PriceFormatHelper.format(lv.stopLoss, decimals: dec)
        let tp1Text = PriceFormatHelper.format(lv.tp1, decimals: dec)
        let tp2Text = PriceFormatHelper.format(lv.tp2, decimals: dec)

        return HStack(alignment: .top, spacing: 0) {
            // Column 1: Entry Zone
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "scope")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Entry")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.secondaryInk)
                }
                Text("\(entryLow) – \(entryHigh)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.70)
                Text("R:R 1:\(String(format: "%.2f", lv.riskRewardRatio))")
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.trailing, 6)

            Rectangle()
                .fill(palette.hairlineDivider)
                .frame(width: 0.75)
                .padding(.vertical, 2)

            // Column 2: Stop Loss
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "shield.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.shortCrimson)
                    Text("SL")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.shortCrimson)
                }
                Text(slText)
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                Text("(-\(String(format: "%.2f", lv.riskPercent))%)")
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.shortCrimson.opacity(0.9))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)

            Rectangle()
                .fill(palette.hairlineDivider)
                .frame(width: 0.75)
                .padding(.vertical, 2)

            // Column 3: TP1 / TP2
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Image(systemName: "flag.fill")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.longEmerald)
                    Text(lv.isTP2Enabled ? "TP1 / TP2" : "TP1")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(palette.longEmerald)
                }
                Text(lv.isTP2Enabled ? "\(tp1Text) / \(tp2Text)" : tp1Text)
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)
                Text(
                    lv.isTP2Enabled
                        ? "(+\(String(format: "%.2f", lv.reward1Percent))% / +\(String(format: "%.2f", lv.reward2Percent))%)"
                        : "(+\(String(format: "%.2f", lv.reward1Percent))%)"
                )
                .font(.system(size: 9, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.longEmerald)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 8)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 10)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.isLight ? palette.elevatedSurface.opacity(0.72) : Color(hex: 0x070A10, opacity: 0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.hairlineDivider, lineWidth: 0.6)
                )
        )
    }

    private var lifecycleBadge: (text: String, color: Color)? {
        guard signal.category == .strongSignal || signal.category == .trapAlert else { return nil }
        guard let rec = outcome else {
            return ("Pending Fill", palette.secondaryInk)
        }
        switch rec.status {
        case .pending:
            return ("Pending Fill", palette.secondaryInk)
        case .open:
            return ("Open · Filled", palette.champagneGold)
        case .hitTP2:
            return ("TP2 Win", palette.longEmerald)
        case .hitTP1:
            return ("TP1 Win", palette.longEmerald)
        case .hitSL:
            return ("SL Hit", palette.shortCrimson)
        case .notFilled:
            return ("Not Filled", palette.secondaryInk)
        case .invalidated:
            return ("Invalidated", palette.trapAmber)
        case .expired:
            return ("Expired", palette.tertiaryInk)
        }
    }

    private var confidenceGauge: some View {
        let rawScore = max(0, min(99, Int(signal.confidencePercent.rounded())))
        let ringColor: Color = (signal.category == .strongSignal) ? palette.champagneGold : palette.color(for: signal.tier)
        let calPct: Int? = signal.calibratedProbability.map { max(1, min(99, Int(($0 * 100.0).rounded()))) }
        let sampleN = signal.calibrationSampleCount ?? 0
        let a11yText = calPct.map { "Signal score \(rawScore), calibrated probability \($0) percent" } ?? "Signal score \(rawScore) out of 100"

        return Button {
            showScoreExplanation = true
        } label: {
            VStack(spacing: 2) {
                ZStack {
                    Circle()
                        .fill(palette.isLight ? palette.elevatedSurface : Color(hex: 0x070A10, opacity: 0.90))
                    Circle()
                        .stroke(palette.isLight ? palette.border : Color.white.opacity(0.10), lineWidth: 4.0)
                    Circle()
                        .trim(from: 0, to: CGFloat(rawScore) / 100.0)
                        .stroke(
                            AngularGradient(
                                colors: [ringColor.opacity(0.45), ringColor, Color(hex: 0xFFF2C6)],
                                center: .center
                            ),
                            style: StrokeStyle(lineWidth: 4.2, lineCap: .round)
                        )
                        .rotationEffect(.degrees(-90))
                        .shadow(color: ringColor.opacity(palette.isLight ? 0.25 : 0.65), radius: 7)
                    VStack(spacing: 0) {
                        Text("\(rawScore)")
                            .font(.system(size: 19, weight: .bold, design: .rounded).monospacedDigit())
                            .foregroundStyle(palette.primaryInk)
                        Text(calPct == nil ? "SCORE" : "RAW")
                            .font(.system(size: 7.5, weight: .bold))
                            .tracking(0.6)
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
                .frame(width: 60, height: 60)
                .changeEffect(
                    .pulse(shape: Circle(), style: ringColor.opacity(0.5), count: 1),
                    value: arrivalTriggerCount,
                    isEnabled: animateArrival && !reduceMotion
                )

                if let calPct {
                    Text("Cal \(calPct)%")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.champagneGold)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a11yText)
        .alert("Signal Score vs. Probability", isPresented: $showScoreExplanation) {
            Button("OK", role: .cancel) {}
        } message: {
            if let calPct {
                Text("Raw Confluence Score: \(rawScore)/100.\nCalibrated Win Probability: \(calPct)% (walk-forward Platt scaling fitted on n=\(sampleN) resolved filled trades).\n\nCalibrated probability is display-only; the minimum score gate always evaluates the raw score.")
            } else {
                Text("Score \(rawScore)/100 is a deterministic weighted confluence score — not a calibrated win probability yet.\n\nWalk-forward Platt calibration activates automatically once 100 resolved filled Strong signals are recorded. The minimum score gate always evaluates the raw score.")
            }
        }
    }

    private var psychologyModule: some View {
        let psych = signal.psychologyReport
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "brain.head.profile")
                    .font(.caption)
                    .foregroundStyle(palette.champagneGold)
                Text("Market Psychology & Pro vs. Beginner")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
            }

            VStack(spacing: 7) {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("INTRADAY PRO FLOW")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(psych.proDirection.rawValue.uppercased())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.color(for: psych.proDirection))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Divider().frame(height: 22).overlay(palette.border)

                    VStack(alignment: .leading, spacing: 2) {
                        Text("RETAIL / BEGINNER CROWD")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(psych.retailCrowdDirection.rawValue.uppercased())
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.color(for: psych.retailCrowdDirection))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                if let macroDir = psych.macroPositioningDirection, macroDir != .neutral {
                    Divider().overlay(palette.border)
                    HStack(spacing: 6) {
                        Text((psych.macroPositioningLabel ?? "MACRO COT BIAS").uppercased())
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                        Text(macroDir.rawValue.uppercased())
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.color(for: macroDir))
                        Spacer()
                        if let aligns = psych.macroAlignsWithSetup {
                            badgePill(
                                aligns ? "Aligned" : "Counter-Trend",
                                color: aligns ? palette.longEmerald : palette.trapAmber,
                                fill: (aligns ? palette.longEmerald : palette.trapAmber).opacity(0.14)
                            )
                        }
                    }
                }
            }
            .padding(9)
            .background(palette.elevatedSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            // Wrapping FlowLayout so long badges like "Osler Round-Number Sweep" never clip mid-word
            ConfluenceFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                badgePill(psych.provenanceBadge, color: palette.secondaryInk, fill: palette.elevatedSurface)
                ForEach(psych.behavioralBadges, id: \.self) { b in
                    badgePill(b, color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                }
            }

            VStack(alignment: .leading, spacing: 7) {
                psychLine(label: "What Happened", text: psych.whatHappened, accent: palette.primaryInk)
                psychLine(label: "Beginner Mistake / Trap", text: psych.beginnerPsychology, accent: palette.trapAmber)
                psychLine(label: "Institutional Play", text: psych.proPsychology, accent: palette.longEmerald)

                if signal.category == .weakSignal && !signal.rejectionReasons.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Why Filtered Out")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.shortCrimson)
                        ForEach(signal.rejectionReasons, id: \.self) { reason in
                            Text("• \(reason)")
                                .font(.caption2)
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, 2)
                }
            }
            .padding(10)
            .background(palette.canvas.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    private func psychLine(label: String, text: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(accent)
            Text(text)
                .font(.caption2)
                .foregroundStyle(palette.secondaryInk)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func metricCell(title: String, value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.76)
            Text(sub)
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .background(palette.elevatedSurface.opacity(0.65), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    private func badgePill(_ text: String, color: Color, fill: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
    }

    private func iconBadgePill(_ text: String, systemImage: String, color: Color, fill: Color) -> some View {
        HStack(spacing: 3) {
            Image(systemName: systemImage)
                .font(.system(size: 9, weight: .bold))
            Text(text)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
        }
        .foregroundStyle(color)
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(fill, in: Capsule())
    }
}

// MARK: - Plain-English Trade Narrative Box (Strong, Trap & Weak/Filtered Cards)

public struct SignalNarrativeBox: View {
    public let narrative: SignalNarrative
    public let category: SignalCategory
    public let palette: ConfluencePalette

    public init(
        narrative: SignalNarrative,
        category: SignalCategory,
        palette: ConfluencePalette
    ) {
        self.narrative = narrative
        self.category = category
        self.palette = palette
    }

    private var accentColor: Color {
        switch category {
        case .strongSignal:
            return palette.longEmerald
        case .trapAlert:
            return palette.trapAmber
        case .weakSignal:
            return palette.shortCrimson
        }
    }

    private var iconName: String {
        switch category {
        case .strongSignal:
            return "checkmark.seal.fill"
        case .trapAlert:
            return "exclamationmark.triangle.fill"
        case .weakSignal:
            return "hand.raised.fill"
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: iconName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(accentColor)
                Text(narrative.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            }

            Text(narrative.summary)
                .font(.caption)
                .foregroundStyle(palette.primaryInk)
                .fixedSize(horizontal: false, vertical: true)

            if let hint = narrative.actionHint, !hint.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accentColor.opacity(0.9))
                        .padding(.top, 2)
                    Text(hint)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(palette.secondaryInk)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(accentColor.opacity(0.28), lineWidth: 0.75)
        )
    }
}

// MARK: - Approved iOS 26/27 Opal Daylight & Prism Aurora Liquid Glass Card Face

private extension SignalCardView {
    @ViewBuilder
    func liquidGlassCardFace(decimals: Int) -> some View {
        let isLong = (signal.direction == .long)
        let dirColor: Color = (signal.direction == .neutral) ? palette.secondaryInk : (isLong ? palette.longEmerald : palette.shortCrimson)
        let scoreInt = Int(signal.confidencePercent.rounded())
        let scoreBadgeColor: Color = {
            if signal.category == .trapAlert { return palette.trapAmber }
            if signal.category == .weakSignal { return palette.secondaryInk }
            return palette.isLight ? Color(hex: 0x0EA5E9) : Color(hex: 0x38BDF8)
        }()

        // 1. Header Row: Symbol · TF + Direction Pill + Vibrant Score Capsule
        HStack(alignment: .center, spacing: 8) {
            if isSelecting {
                Button {
                    onToggleSelect?()
                } label: {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(isSelected ? palette.shortCrimson : palette.tertiaryInk)
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 5) {
                Text(signal.symbol)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text("·")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(palette.tertiaryInk)
                Text(signal.timeframe.displayLabel)
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk.opacity(0.85))
            }

            // Direction Pill (vibrant emerald LONG / soft coral SHORT)
            Text(signal.direction == .neutral ? "NEUTRAL" : signal.direction.rawValue.uppercased())
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(dirColor, in: Capsule())

            Spacer(minLength: 4)

            // Vibrant Score Pill (e.g. 79%)
            Text("\(scoreInt)%")
                .font(.system(size: 13, weight: .bold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(scoreBadgeColor, in: Capsule())
        }

        // 2. Clean 4-Column Tabular Price Ladder (Entry | SL | TP1 | TP2)
        if let lv = activeLevels {
            let levelDec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: lv.entryMid)
            HStack(spacing: 0) {
                liquidLevelCell(
                    label: "Entry",
                    value: PriceFormatHelper.format(lv.entryMid, decimals: levelDec),
                    accent: palette.primaryInk
                )
                liquidVerticalDivider
                liquidLevelCell(
                    label: "SL",
                    value: PriceFormatHelper.format(lv.stopLoss, decimals: levelDec),
                    accent: palette.primaryInk
                )
                liquidVerticalDivider
                liquidLevelCell(
                    label: "TP1",
                    value: PriceFormatHelper.format(lv.tp1, decimals: levelDec),
                    accent: palette.primaryInk
                )
                if lv.isTP2Enabled {
                    liquidVerticalDivider
                    liquidLevelCell(
                        label: "TP2",
                        value: PriceFormatHelper.format(lv.tp2, decimals: levelDec),
                        accent: palette.primaryInk
                    )
                }
            }
            .padding(.vertical, 2)
        }

        // 3. Pastel Frosted Glass Strategy & Context Pills (exact IMG_0919 palette)
        let chips = buildLiquidStrategyChips()
        if !chips.isEmpty {
            ConfluenceFlowLayout(horizontalSpacing: 7, verticalSpacing: 7) {
                ForEach(chips) { chip in
                    Text(chip.title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.isLight ? chip.lightInk : chip.darkInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 5)
                        .background(
                            Capsule().fill(palette.isLight ? chip.lightFill : chip.darkFill)
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                palette.isLight ? Color.white.opacity(0.65) : chip.darkInk.opacity(0.28),
                                lineWidth: 0.75
                            )
                        )
                }
            }
        }

        // 4. Smooth Luminous Gradient Sparkline (tap -> Full Interactive Chart)
        if showMiniChart && signal.recentCandles.count >= 4 {
            Button {
                if isSelecting {
                    onToggleSelect?()
                } else {
                    onOpenChart()
                }
            } label: {
                LiquidSparklineCanvas(
                    candles: Array(signal.recentCandles.suffix(40)),
                    lineColor: isLong ? Color(hex: 0x0EA87A) : palette.shortCrimson,
                    height: density == .compact ? 64 : 84
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }

        // 5. Minimalist Footer Row (Tap to Expand Full Analysis + Quick Chart Link)
        HStack(spacing: 10) {
            Button {
                onToggleExpand()
            } label: {
                HStack(spacing: 5) {
                    Text(isExpanded ? "Hide analysis" : "Why & details")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.secondaryInk)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.secondaryInk)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isExpanded)
                }
                .padding(.vertical, 3)
            }
            .buttonStyle(.plain)

            Spacer()

            if let lv = activeLevels {
                Text("1:\(String(format: "%.1f", lv.riskRewardRatio)) R:R")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
            }

            Button {
                if isSelecting {
                    onToggleSelect?()
                } else {
                    onOpenChart()
                }
            } label: {
                HStack(spacing: 3) {
                    Text("Chart")
                        .font(.caption.weight(.semibold))
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(palette.champagneGold)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(palette.champagneGold.opacity(palette.isLight ? 0.10 : 0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    var liquidVerticalDivider: some View {
        Rectangle()
            .fill(palette.hairlineDivider)
            .frame(width: 1, height: 32)
    }

    func liquidLevelCell(label: String, value: String, accent: Color) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(palette.secondaryInk)
            Text(value)
                .font(.system(size: 13.5, weight: .bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
        }
        .frame(maxWidth: .infinity)
    }

    struct LiquidChipModel: Identifiable {
        let id: String
        let title: String
        let lightFill: Color
        let lightInk: Color
        let darkFill: Color
        let darkInk: Color
    }

    func buildLiquidStrategyChips() -> [LiquidChipModel] {
        var result: [LiquidChipModel] = []
        var seen = Set<String>()

        func appendChip(_ title: String, style: Int) {
            guard !title.isEmpty, !seen.contains(title), result.count < 5 else { return }
            seen.insert(title)
            let colors: (Color, Color, Color, Color)
            switch style % 4 {
            case 0: // Soft Mint (ICT / Structure)
                colors = (Color(hex: 0xD2F4E8), Color(hex: 0x0B3B2E), Color(hex: 0x10B981, opacity: 0.22), Color(hex: 0x6EE7B7))
            case 1: // Soft Lavender (EQ / Psychology / Traps)
                colors = (Color(hex: 0xE9DFFB), Color(hex: 0x2E1A5C), Color(hex: 0x8B5CF6, opacity: 0.24), Color(hex: 0xC4B5FD))
            case 2: // Soft Sky-Periwinkle (Momentum / Order Flow)
                colors = (Color(hex: 0xD9E4FD), Color(hex: 0x172A5E), Color(hex: 0x3B82F6, opacity: 0.24), Color(hex: 0x93C5FD))
            default: // Warm Peach (Killzone / Macro)
                colors = (Color(hex: 0xFBE1C8), Color(hex: 0x5C2C0C), Color(hex: 0xF59E0B, opacity: 0.22), Color(hex: 0xFCD34D))
            }
            result.append(LiquidChipModel(
                id: "\(style)-\(title)",
                title: title,
                lightFill: colors.0,
                lightInk: colors.1,
                darkFill: colors.2,
                darkInk: colors.3
            ))
        }

        for strat in signal.alignedStrategies.prefix(3) {
            let style: Int
            switch strat.pillar {
            case .structureICT:
                style = (strat.id.contains("eq") ? 1 : 0)
            case .trap, .positioning:
                style = 1
            case .momentum, .priceAction:
                style = 2
            case .macro:
                style = 3
            }
            appendChip(strat.name, style: style)
        }

        if signal.killzone != .offSession {
            appendChip(signal.killzone.displayName, style: 3)
        }
        if let badge = signal.postNewsCatalystBadge ?? signal.preNewsBadge {
            appendChip(badge, style: 3)
        }
        return result
    }
}

private struct LiquidSparklineCanvas: View {
    let candles: [Candle]
    let lineColor: Color
    let height: CGFloat

    var body: some View {
        Canvas { context, size in
            let closes = candles.map(\.close).filter { $0.isFinite && $0 > 0 }
            guard closes.count >= 2,
                  let minVal = closes.min(),
                  let maxVal = closes.max()
            else { return }

            let span = max(maxVal - minVal, maxVal * 0.0005, 1e-9)
            let padTop: CGFloat = 8
            let padBottom: CGFloat = 10
            let usableH = max(1, size.height - padTop - padBottom)
            let stepX = size.width / CGFloat(max(1, closes.count - 1))

            let points: [CGPoint] = closes.enumerated().map { idx, val in
                let x = CGFloat(idx) * stepX
                let norm = CGFloat((val - minVal) / span)
                let y = padTop + (1.0 - norm) * usableH
                return CGPoint(x: x, y: y)
            }

            var linePath = Path()
            linePath.move(to: points[0])
            for i in 1..<points.count {
                let prev = points[i - 1]
                let cur = points[i]
                let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                linePath.addQuadCurve(to: mid, control: prev)
            }
            if let last = points.last {
                linePath.addLine(to: last)
            }

            var areaPath = linePath
            if let last = points.last, let first = points.first {
                areaPath.addLine(to: CGPoint(x: last.x, y: size.height))
                areaPath.addLine(to: CGPoint(x: first.x, y: size.height))
                areaPath.closeSubpath()
            }

            context.fill(
                areaPath,
                with: .linearGradient(
                    Gradient(colors: [
                        lineColor.opacity(0.32),
                        lineColor.opacity(0.08),
                        lineColor.opacity(0.0)
                    ]),
                    startPoint: CGPoint(x: size.width * 0.5, y: 0),
                    endPoint: CGPoint(x: size.width * 0.5, y: size.height)
                )
            )

            context.stroke(
                linePath,
                with: .color(lineColor),
                style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
            )
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
    }
}


