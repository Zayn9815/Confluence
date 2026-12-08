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

// MARK: - Optional Multi-Timeframe Grouping Pill Option (Phase 5 Group by Pair Ready)

public struct SignalTimeframeOption: Identifiable {
    public let id: String
    public let timeframe: Timeframe
    public let isSelected: Bool
    public let onSelect: () -> Void

    public init(
        id: String,
        timeframe: Timeframe,
        isSelected: Bool,
        onSelect: @escaping () -> Void
    ) {
        self.id = id
        self.timeframe = timeframe
        self.isSelected = isSelected
        self.onSelect = onSelect
    }
}

// MARK: - Isolated Live Price & Validity Leaf Views (Zero Parent Card Invalidation on Ticks)

private struct SignalLivePriceLeafView: View {
    let symbol: String
    let marketClass: MarketClass
    let referencePrice: Double?
    let priceOffset: Double
    let livePriceService: LivePriceService
    let palette: ConfluencePalette

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            let now = Date().timeIntervalSince1970
            let isFresh = slot.isTracked && (now - quote.asOfEpochSeconds) <= 60.0
            let displayPrice = quote.price + priceOffset
            let prec = PriceFormatHelper.precision(
                for: symbol,
                marketClass: marketClass,
                referencePrice: referencePrice ?? displayPrice
            )
            let isUp = (referencePrice.map { displayPrice >= $0 } ?? true)
            let dotColor: Color = isFresh
                ? (quote.isStreaming ? palette.longEmerald : palette.champagneGold)
                : palette.tertiaryInk
            let inkColor: Color = isFresh
                ? (isUp ? palette.longEmerald : palette.shortCrimson)
                : palette.tertiaryInk

            HStack(spacing: 4) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
                Text(prec.format(displayPrice))
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .foregroundStyle(inkColor)
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(palette.elevatedSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(palette.border.opacity(0.6), lineWidth: 0.5))
        }
    }
}

private struct SignalMiniChartLeafView: View {
    let symbol: String
    let candles: [Candle]
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let priceOffset: Double
    let palette: ConfluencePalette
    let height: CGFloat
    let livePriceService: LivePriceService

    @State private var throttledLivePrice: Double? = nil
    @State private var miniThrottle = LiveChartThrottle(minimumIntervalSeconds: 1.0)

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        let latestPrice = slot.isTracked ? slot.quote?.price : nil
        MiniCandlestickCanvas(
            candles: candles,
            levels: levels,
            overlays: overlays,
            palette: palette,
            height: height,
            livePrice: throttledLivePrice,
            priceOffset: priceOffset
        )
        .equatable()
        .onAppear {
            if throttledLivePrice == nil, let latestPrice {
                throttledLivePrice = latestPrice
            }
        }
        .onChange(of: latestPrice) { _, newPrice in
            guard let newPrice else {
                if throttledLivePrice != nil {
                    throttledLivePrice = nil
                }
                return
            }
            let now = Date().timeIntervalSince1970
            if throttledLivePrice == nil || miniThrottle.shouldEmit(at: now) {
                throttledLivePrice = newPrice
            }
        }
    }
}

/// Leaf-only live validity header anchored strictly to `signal.barCloseEpochSeconds` and per-symbol `LiveQuoteSlot`.
/// Uses a coarse 30s `TimelineView` (zero per-card 1s timers) and stays at 100% WCAG AA contrast even when
/// the card body dims for `Invalid · Do Not Trade`.
private struct SignalValidityHeaderLeafView: View {
    let signal: TradeSignal
    let outcome: SignalOutcomeRecord?
    let calendarEvents: [EconomicEvent]
    let linkedJournalStatus: JournalTradeStatus?
    let configuredMinimumRiskReward: Double
    let preNewsBlackoutMinutes: Int
    let postNewsWhipsawMinutes: Int
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let livePriceService: LivePriceService
    let palette: ConfluencePalette
    let onToggleSelect: (() -> Void)?
    let referenceNowEpochSeconds: TimeInterval?
    @Binding var isCardInvalid: Bool

    var body: some View {
        let slot = livePriceService.slot(for: signal.symbol)
        let rawQuote = slot.quote
        let isTracked = slot.isTracked

        if let refNow = referenceNowEpochSeconds {
            let assessment = evaluateValidity(quote: rawQuote, isTracked: isTracked, now: refNow)
            headerBody(assessment: assessment, now: refNow)
                .onAppear {
                    if isCardInvalid != assessment.status.isInvalid {
                        isCardInvalid = assessment.status.isInvalid
                    }
                }
                .onChange(of: assessment.status.isInvalid) { _, newInvalid in
                    if isCardInvalid != newInvalid {
                        isCardInvalid = newInvalid
                    }
                }
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                let now = timeline.date.timeIntervalSince1970
                let assessment = evaluateValidity(quote: rawQuote, isTracked: isTracked, now: now)
                headerBody(assessment: assessment, now: now)
                    .onAppear {
                        if isCardInvalid != assessment.status.isInvalid {
                            isCardInvalid = assessment.status.isInvalid
                        }
                    }
                    .onChange(of: assessment.status.isInvalid) { _, newInvalid in
                        if isCardInvalid != newInvalid {
                            isCardInvalid = newInvalid
                        }
                    }
            }
        }
    }

    private func evaluateValidity(
        quote: LivePriceQuote?,
        isTracked: Bool,
        now: TimeInterval
    ) -> TradeValidityAssessment {
        let sessionStatus: MarketSessionStatus = {
            if let desc = WatchlistDefaults.descriptor(for: signal.symbol) {
                return SessionCalendar.sessionStatus(asset: desc, at: now)
            }
            return SessionCalendar.sessionStatus(marketClass: signal.marketClass, at: now)
        }()

        let context = TradeValidityContext(
            nowEpochSeconds: now,
            liveQuotePrice: quote?.price,
            liveQuoteEpochSeconds: quote?.asOfEpochSeconds,
            isLiveFeedTracked: isTracked,
            isMarketOpen: sessionStatus.isOpen,
            marketClosedReason: sessionStatus.closedReason,
            calendarEvents: calendarEvents,
            linkedJournalStatus: linkedJournalStatus,
            linkedOutcomeStatus: outcome?.status,
            configuredMinimumRiskReward: configuredMinimumRiskReward,
            maxQuoteStalenessSeconds: 60.0,
            preNewsBlackoutMinutes: preNewsBlackoutMinutes,
            postNewsWhipsawMinutes: postNewsWhipsawMinutes
        )
        return TradeValidityEvaluator.evaluate(signal: signal, context: context)
    }

    private func statusVisuals(for status: TradeValidityStatus) -> (icon: String, accent: Color, pillForeground: Color, pillFill: Color, pillBorder: Color) {
        switch status {
        case .validTakeNow:
            return (
                "checkmark.circle.fill",
                palette.longEmerald,
                palette.longEmerald,
                palette.longEmerald.opacity(palette.isLight ? 0.14 : 0.17),
                palette.longEmerald.opacity(0.45)
            )
        case .waitPullback:
            return (
                "arrow.uturn.backward.circle.fill",
                palette.champagneGold,
                palette.champagneGold,
                palette.champagneGold.opacity(palette.isLight ? 0.14 : 0.17),
                palette.champagneGold.opacity(0.45)
            )
        case .cautionRisk:
            return (
                "exclamationmark.triangle.fill",
                palette.trapAmber,
                palette.trapAmber,
                palette.trapAmber.opacity(palette.isLight ? 0.14 : 0.17),
                palette.trapAmber.opacity(0.45)
            )
        case .priceStale:
            return (
                "antenna.radiowaves.left.and.right.slash",
                palette.secondaryInk,
                palette.primaryInk,
                palette.elevatedSurface,
                palette.border
            )
        case .invalidDoNotTrade:
            return (
                "xmark.octagon.fill",
                palette.shortCrimson,
                palette.onDestructiveInk,
                palette.shortCrimson,
                palette.shortCrimson
            )
        }
    }

    private var compactMacroTag: (label: String, color: Color)? {
        if signal.preNewsBadge != nil {
            return ("Pre-News", palette.trapAmber)
        }
        if signal.postNewsCatalystBadge != nil {
            return ("Macro", palette.champagneGold)
        }
        return nil
    }

    @ViewBuilder
    private func headerBody(assessment: TradeValidityAssessment, now: TimeInterval) -> some View {
        let style = statusVisuals(for: assessment.status)
        let countdownText = TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: assessment.remainingSeconds)
        let givenText = TimeDisplayFormatter.formatSignalGivenTime(
            generatedAtEpochSeconds: signal.generatedAtEpochSeconds,
            barCloseEpochSeconds: signal.barCloseEpochSeconds,
            nowEpochSeconds: now,
            use24Hour: use24HourTime,
            useUTC: useUTCTimeZone
        )
        let isInvalid = assessment.status.isInvalid

        VStack(alignment: .leading, spacing: 6) {
            // Row 1: Checkbox (selecting) + 5-State Validity Pill + Right-Aligned Countdown
            HStack(alignment: .center, spacing: 6) {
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

                HStack(spacing: 4) {
                    Image(systemName: style.icon)
                        .font(.system(size: 10, weight: .bold))
                    Text(assessment.status.displayTitle)
                        .font(.system(size: 11, weight: .bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
                .foregroundStyle(style.pillForeground)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(style.pillFill, in: Capsule())
                .overlay(Capsule().strokeBorder(style.pillBorder, lineWidth: isInvalid ? 1.1 : 0.75))

                Spacer(minLength: 4)

                HStack(spacing: 4) {
                    Image(systemName: assessment.isExpired ? "clock.badge.xmark" : "timer")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(assessment.isExpired ? palette.shortCrimson : style.accent)
                    Text(countdownText)
                        .font(.system(size: 11, weight: .bold).monospacedDigit())
                        .foregroundStyle(assessment.isExpired ? palette.shortCrimson : palette.primaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }
            }

            // Row 2: High-Contrast Exact Validity Reason (+ Live R:R if active & degraded)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(assessment.primaryReason)
                    .font(.caption2.weight(isInvalid ? .bold : .medium))
                    .foregroundStyle(isInvalid ? palette.primaryInk : palette.secondaryInk)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)

                if !isInvalid,
                   let liveRR = assessment.liveRiskReward,
                   liveRR.isFinite,
                   assessment.status == .waitPullback || assessment.status == .cautionRisk {
                    Spacer(minLength: 2)
                    Text("Live 1:\(String(format: "%.1f", max(0, liveRR)))")
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(style.accent)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }

            // Row 3: Exact Closed-Bar Signal Time + Compact Macro Tag + AI Confirmed Tag
            HStack(spacing: 6) {
                givenTimestampLabel(givenText)
                Spacer(minLength: 4)
                compactHeaderTags
            }

            // Row 4: Thin Decaying Validity Progress Bar
            GeometryReader { geo in
                let width = max(1, geo.size.width)
                let fillWidth = max(0, min(width, width * CGFloat(assessment.remainingFraction)))
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.border.opacity(0.45))
                        .frame(height: 3)
                    if fillWidth > 0 {
                        Capsule()
                            .fill(style.accent)
                            .frame(width: fillWidth, height: 3)
                    }
                }
            }
            .frame(height: 3)
        }
        .padding(.horizontal, isInvalid ? 10 : 0)
        .padding(.vertical, isInvalid ? 8 : 0)
        .background {
            if isInvalid {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.shortCrimson.opacity(palette.isLight ? 0.09 : 0.14))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(palette.shortCrimson.opacity(0.55), lineWidth: 0.9)
                    )
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func givenTimestampLabel(_ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "clock")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)
            Text(text)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
    }

    @ViewBuilder
    private var compactHeaderTags: some View {
        HStack(spacing: 5) {
            if let macro = compactMacroTag {
                HStack(spacing: 3) {
                    Image(systemName: "calendar.badge.exclamationmark")
                        .font(.system(size: 8.5, weight: .bold))
                    Text(macro.label)
                        .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(macro.color)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(macro.color.opacity(0.14), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            if signal.aiConfirmed {
                HStack(spacing: 2) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("AI")
                        .font(.system(size: 9.5, weight: .bold))
                }
                .foregroundStyle(palette.longEmerald)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(palette.longEmerald.opacity(0.14), in: Capsule())
                .fixedSize(horizontal: true, vertical: false)
            }
            if signal.category == .trapAlert {
                Text("Trap")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(palette.trapAmber)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.trapAmber.opacity(0.14), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            } else if signal.category == .weakSignal {
                Text("Filtered")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(palette.secondaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.elevatedSurface, in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
            }
        }
    }
}

// MARK: - Expanded Card Segmented Tab Enum

private enum SignalCardDetailTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case score = "Score"
    case context = "Context"

    var id: String { rawValue }
}

// MARK: - Signal Card View (390pt Instant 3-Second Read + 3-Tab Segmented Drawer)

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
    let onOpenRiskTicket: (() -> Void)?
    let onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)?
    let onOpenGlossaryTerm: ((String) -> Void)?
    let onOpenChart: () -> Void

    // Phase 4 live validity & pair-grouping context (defaulted for full backward compatibility)
    let calendarEvents: [EconomicEvent]
    let linkedJournalStatus: JournalTradeStatus?
    let configuredMinimumRiskReward: Double
    let preNewsBlackoutMinutes: Int
    let postNewsWhipsawMinutes: Int
    let groupedTimeframeOptions: [SignalTimeframeOption]
    let referenceNowEpochSeconds: TimeInterval?
    let isTakenByUser: Bool
    let onToggleTaken: (() -> Void)?
    let backfireAICritiqueText: String?
    let canRequestAICritique: Bool
    let onRequestAICritique: (() async -> String?)?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var expandedTab: SignalCardDetailTab = .overview
    @State private var showStrategyDetails = false
    @State private var showScoreExplanation = false
    @State private var isBackfireExpanded = false
    @State private var isLoadingAICritique = false
    @State private var localAICritiqueText: String? = nil
    @State private var arrivalTriggerCount = 0
    @State private var didCopy = false
    @State private var isCardInvalid: Bool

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
        onOpenRiskTicket: (() -> Void)? = nil,
        onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)? = nil,
        onOpenGlossaryTerm: ((String) -> Void)? = nil,
        onOpenChart: @escaping () -> Void,
        calendarEvents: [EconomicEvent] = [],
        linkedJournalStatus: JournalTradeStatus? = nil,
        configuredMinimumRiskReward: Double = 2.0,
        preNewsBlackoutMinutes: Int = 15,
        postNewsWhipsawMinutes: Int = 5,
        groupedTimeframeOptions: [SignalTimeframeOption] = [],
        referenceNowEpochSeconds: TimeInterval? = nil,
        initialIsInvalid: Bool? = nil,
        isTakenByUser: Bool = false,
        onToggleTaken: (() -> Void)? = nil,
        backfireAICritiqueText: String? = nil,
        canRequestAICritique: Bool = false,
        onRequestAICritique: (() async -> String?)? = nil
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
        self.onOpenRiskTicket = onOpenRiskTicket
        self.onOpenOrderFlow = onOpenOrderFlow
        self.onOpenGlossaryTerm = onOpenGlossaryTerm
        self.onOpenChart = onOpenChart
        self.calendarEvents = calendarEvents
        self.linkedJournalStatus = linkedJournalStatus
        self.configuredMinimumRiskReward = configuredMinimumRiskReward
        self.preNewsBlackoutMinutes = preNewsBlackoutMinutes
        self.postNewsWhipsawMinutes = postNewsWhipsawMinutes
        self.groupedTimeframeOptions = groupedTimeframeOptions
        self.referenceNowEpochSeconds = referenceNowEpochSeconds
        self.isTakenByUser = isTakenByUser
        self.onToggleTaken = onToggleTaken
        self.backfireAICritiqueText = backfireAICritiqueText
        self.canRequestAICritique = canRequestAICritique
        self.onRequestAICritique = onRequestAICritique
        _isCardInvalid = State(initialValue: initialIsInvalid ?? false)
    }

    private var activeLevels: TradeLevels? {
        displayLevelsOverride ?? signal.levels
    }

    /// Display-only broker price offset applied consistently to live price pill, price rail, and mini-chart.
    /// `TradeValidityEvaluator` always evaluates strictly on raw un-offset levels and raw live quotes.
    private var effectivePriceOffset: Double {
        guard isBrokerAdjusted, let offset = brokerOffsetInfo?.offset, offset.isFinite else {
            return 0.0
        }
        return offset
    }

    public var body: some View {
        let dec = PriceFormatHelper.decimals(
            for: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: activeLevels?.entryMid ?? signal.recentCandles.last?.close
        )
        let accentBorder: Color? = {
            if isSelecting && isSelected { return palette.shortCrimson }
            if isCardInvalid { return palette.shortCrimson.opacity(0.65) }
            if palette.themePreset.isLiquidGlassModern { return nil }
            if signal.category == .strongSignal { return palette.champagneGold }
            if signal.category == .trapAlert { return palette.trapAmber }
            return palette.border
        }()

        VStack(alignment: .leading, spacing: density == .compact ? 9 : 11) {
            // 1. Live Validity Header — ALWAYS 100% Opacity & High-Contrast WCAG AA
            SignalValidityHeaderLeafView(
                signal: signal,
                outcome: outcome,
                calendarEvents: calendarEvents,
                linkedJournalStatus: linkedJournalStatus,
                configuredMinimumRiskReward: configuredMinimumRiskReward,
                preNewsBlackoutMinutes: preNewsBlackoutMinutes,
                postNewsWhipsawMinutes: postNewsWhipsawMinutes,
                use24HourTime: use24HourTime,
                useUTCTimeZone: useUTCTimeZone,
                isSelecting: isSelecting,
                isSelected: isSelected,
                livePriceService: livePriceService,
                palette: palette,
                onToggleSelect: onToggleSelect,
                referenceNowEpochSeconds: referenceNowEpochSeconds,
                isCardInvalid: $isCardInvalid
            )

            // 2. Setup Body — Dimmed when Invalid · Do Not Trade while header stays 100% crisp
            VStack(alignment: .leading, spacing: density == .compact ? 9 : 11) {
                setupHeaderRow

                if let lv = activeLevels {
                    let levelDec = PriceFormatHelper.decimals(
                        for: signal.symbol,
                        marketClass: signal.marketClass,
                        referencePrice: lv.entryMid
                    )
                    compactLevelsGrid(levels: lv, decimals: levelDec)

                    // Slim Live Price Rail (SL -> Entry -> T1 -> T2) directly on collapsed card
                    SignalRiskRewardLadderView(
                        symbol: signal.symbol,
                        marketClass: signal.marketClass,
                        direction: signal.direction,
                        levels: lv,
                        livePriceService: livePriceService,
                        palette: palette,
                        showFullAnchors: false,
                        priceOffset: effectivePriceOffset
                    )
                }

                // Optional Mini Candlestick Preview
                if showMiniChart && !signal.recentCandles.isEmpty {
                    Button {
                        if isSelecting {
                            onToggleSelect?()
                        } else {
                            onOpenChart()
                        }
                    } label: {
                        SignalMiniChartLeafView(
                            symbol: signal.symbol,
                            candles: signal.recentCandles,
                            levels: activeLevels,
                            overlays: signal.overlays,
                            priceOffset: effectivePriceOffset,
                            palette: palette,
                            height: density == .compact ? 82 : 104,
                            livePriceService: livePriceService
                        )
                    }
                    .buttonStyle(.plain)
                }

                // Pinned Quick Action Row (Chart, Size, Copy, Crypto Order Flow, Details toggle)
                pinnedQuickActionRow(decimals: dec)

                // Collapsed-by-default Display-Only "Why This Could Backfire" Critique (passing signals only; never touches gates)
                if signal.category == .strongSignal {
                    backfireCritiqueDisclosure
                }

                // Expanded 3-Tab Segmented Drawer (Overview | Score | Context)
                if isExpanded {
                    expandedSegmentedDrawer
                        .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                }
            }
            .opacity(isCardInvalid ? 0.58 : 1.0)
        }
        .padding(density == .compact ? 12 : 15)
        .frame(maxWidth: .infinity, alignment: .leading)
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
        .changeEffect(.shine(duration: 0.9), value: arrivalTriggerCount, isEnabled: animateArrival && !reduceMotion && !isCardInvalid)
        .onAppear {
            if animateArrival && !reduceMotion && arrivalTriggerCount == 0 {
                arrivalTriggerCount = 1
            }
        }
    }

    // MARK: - Setup Header Row (Pair + Timeframe(s) + Direction + Live Quote + Score Gauge)

    private var setupHeaderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 8) {
                    symbolIdentityCluster
                    HStack(spacing: 8) {
                        livePriceBadgeLeaf
                        Spacer(minLength: 4)
                        scoreBadgeButton
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 5) {
                        symbolIdentityCluster
                        livePriceBadgeLeaf
                    }
                    Spacer(minLength: 4)
                    scoreBadgeButton
                }
            }

            if groupedTimeframeOptions.count > 1 {
                HStack(spacing: 5) {
                    Text("TF")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.tertiaryInk)
                    ForEach(groupedTimeframeOptions) { option in
                        Button {
                            option.onSelect()
                        } label: {
                            Text(option.timeframe.displayLabel)
                                .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                                .foregroundStyle(option.isSelected ? palette.onAccentInk : palette.secondaryInk)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    option.isSelected ? palette.champagneGold : palette.elevatedSurface,
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule().strokeBorder(
                                        option.isSelected ? palette.champagneGold : palette.border,
                                        lineWidth: 0.65
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private var livePriceBadgeLeaf: some View {
        SignalLivePriceLeafView(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: activeLevels?.entryMid ?? signal.recentCandles.last.map { $0.close + effectivePriceOffset },
            priceOffset: effectivePriceOffset,
            livePriceService: livePriceService,
            palette: palette
        )
    }

    private var symbolIdentityCluster: some View {
        HStack(alignment: .center, spacing: 6) {
            AssetBadgeIcon(
                symbol: signal.symbol,
                marketClass: signal.marketClass,
                palette: palette,
                size: 24
            )
            Text(signal.symbol)
                .font(.headline.weight(.bold))
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.76)

            if groupedTimeframeOptions.count <= 1 {
                Text(signal.timeframe.displayLabel)
                    .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2.5)
                    .background(palette.elevatedSurface, in: Capsule())
                    .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.6))
                    .fixedSize(horizontal: true, vertical: false)
            }

            directionCapsule
        }
    }

    private var directionCapsule: some View {
        let dirColor = palette.color(for: signal.direction)
        let label = signal.direction == .neutral ? "NEUTRAL" : signal.direction.rawValue.uppercased()
        let icon = signal.direction == .long ? "arrow.up.right" : (signal.direction == .short ? "arrow.down.right" : "minus")

        return HStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 9, weight: .bold))
            Text(label)
                .font(.system(size: 10, weight: .bold))
        }
        .foregroundStyle(dirColor)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(dirColor.opacity(palette.isLight ? 0.14 : 0.17), in: Capsule())
        .overlay(Capsule().strokeBorder(dirColor.opacity(0.42), lineWidth: 0.7))
        .fixedSize(horizontal: true, vertical: false)
    }

    private var scoreBadgeButton: some View {
        let rawScore = max(0, min(99, Int(signal.confidencePercent.rounded())))
        let scoreTint: Color = {
            if rawScore >= 82 { return palette.longEmerald }
            if rawScore >= 70 { return palette.champagneGold }
            if rawScore >= 50 { return palette.trapAmber }
            return palette.secondaryInk
        }()
        let calPct: Int? = signal.calibratedProbability.map { max(1, min(99, Int(($0 * 100.0).rounded()))) }
        let sampleN = signal.calibrationSampleCount ?? 0
        let a11yText = calPct.map { "Signal score \(rawScore) percent, calibrated win probability \($0) percent" } ?? "Signal score \(rawScore) percent"
        let barTotalWidth: CGFloat = 58
        let barFillWidth = max(4, barTotalWidth * CGFloat(rawScore) / 100.0)

        return Button {
            showScoreExplanation = true
        } label: {
            VStack(alignment: .trailing, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text("\(rawScore)%")
                        .font(.system(size: 15, weight: .heavy).monospacedDigit())
                        .foregroundStyle(palette.primaryInk)
                    Text("SCORE")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.5)
                        .foregroundStyle(scoreTint)
                }

                if let calPct {
                    Text("Win \(calPct)%")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                }

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(palette.border.opacity(0.45))
                        .frame(width: barTotalWidth, height: 3.5)
                    Capsule()
                        .fill(scoreTint)
                        .frame(width: barFillWidth, height: 3.5)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6.5)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(palette.elevatedSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(scoreTint.opacity(palette.isLight ? 0.10 : 0.14))
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(scoreTint.opacity(0.50), lineWidth: 1.0)
            )
            .fixedSize(horizontal: true, vertical: false)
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

    // MARK: - 390pt Numeric Levels Strip (Entry | SL | TP1 | TP2 + Exact Zone & R:R)

    private func compactLevelsGrid(levels lv: TradeLevels, decimals dec: Int) -> some View {
        let entryLowText = PriceFormatHelper.format(lv.entryLow, decimals: dec)
        let entryHighText = PriceFormatHelper.format(lv.entryHigh, decimals: dec)
        let entryMidText = PriceFormatHelper.format(lv.entryMid, decimals: dec)
        let slText = PriceFormatHelper.format(lv.stopLoss, decimals: dec)
        let tp1Text = PriceFormatHelper.format(lv.tp1, decimals: dec)
        let tp2Text = PriceFormatHelper.format(lv.tp2, decimals: dec)

        return VStack(alignment: .leading, spacing: 6) {
            if dynamicTypeSize.isAccessibilitySize {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), alignment: .leading),
                        GridItem(.flexible(), alignment: .leading)
                    ],
                    spacing: 8
                ) {
                    levelColumn(title: "Entry", value: entryMidText, sub: "1:\(String(format: "%.1f", lv.riskRewardRatio)) R:R", titleColor: palette.champagneGold, subColor: palette.secondaryInk)
                    levelColumn(title: "SL", value: slText, sub: "-\(String(format: "%.2f", lv.riskPercent))%", titleColor: palette.shortCrimson, subColor: palette.shortCrimson)
                    levelColumn(title: "TP1", value: tp1Text, sub: "+\(String(format: "%.2f", lv.reward1Percent))%", titleColor: palette.longEmerald, subColor: palette.longEmerald)
                    levelColumn(
                        title: "TP2",
                        value: lv.isTP2Enabled ? tp2Text : "Off",
                        sub: lv.isTP2Enabled ? "+\(String(format: "%.2f", lv.reward2Percent))%" : "TP1 Only",
                        titleColor: lv.isTP2Enabled ? palette.longEmerald : palette.tertiaryInk,
                        subColor: lv.isTP2Enabled ? palette.longEmerald : palette.tertiaryInk
                    )
                }
            } else {
                HStack(alignment: .top, spacing: 0) {
                    levelColumn(
                        title: "Entry",
                        value: entryMidText,
                        sub: "1:\(String(format: "%.1f", lv.riskRewardRatio)) R:R",
                        titleColor: palette.champagneGold,
                        subColor: palette.secondaryInk
                    )
                    levelVerticalDivider
                    levelColumn(
                        title: "SL",
                        value: slText,
                        sub: "-\(String(format: "%.2f", lv.riskPercent))%",
                        titleColor: palette.shortCrimson,
                        subColor: palette.shortCrimson
                    )
                    levelVerticalDivider
                    levelColumn(
                        title: "TP1",
                        value: tp1Text,
                        sub: "+\(String(format: "%.2f", lv.reward1Percent))%",
                        titleColor: palette.longEmerald,
                        subColor: palette.longEmerald
                    )
                    if lv.isTP2Enabled {
                        levelVerticalDivider
                        levelColumn(
                            title: "TP2",
                            value: tp2Text,
                            sub: "+\(String(format: "%.2f", lv.reward2Percent))%",
                            titleColor: palette.longEmerald,
                            subColor: palette.longEmerald
                        )
                    }
                }
            }

            // Compact full-width Entry Zone range + Broker-Adjusted indicator
            HStack(spacing: 6) {
                Text("Zone \(entryLowText) – \(entryHighText)")
                    .font(.system(size: 10, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)

                Spacer(minLength: 4)

                if !lv.isTP2Enabled {
                    Text("TP1 Only")
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                }
                if isBrokerAdjusted {
                    Text("Broker")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.champagneGold)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(palette.champagneGold.opacity(0.14), in: Capsule())
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.isLight ? palette.elevatedSurface.opacity(0.76) : palette.elevatedSurface.opacity(0.65))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.hairlineDivider, lineWidth: 0.65)
                )
        )
    }

    private func levelColumn(
        title: String,
        value: String,
        sub: String,
        titleColor: Color,
        subColor: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(titleColor)
            Text(value)
                .font(.system(size: 12, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.72)
            Text(sub)
                .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(subColor)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private var levelVerticalDivider: some View {
        Rectangle()
            .fill(palette.hairlineDivider)
            .frame(width: 0.75, height: 34)
            .padding(.top, 2)
    }

    // MARK: - Pinned Quick Action Row (Chart, Size, Copy, Order Flow, Details)

    private func pinnedQuickActionRow(decimals dec: Int) -> some View {
        ConfluenceFlowLayout(horizontalSpacing: 5, verticalSpacing: 6) {
            quickActionButtons(decimals: dec)
            expandDetailsButton
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func quickActionButtons(decimals dec: Int) -> some View {
        Button {
            if isSelecting {
                onToggleSelect?()
            } else {
                onOpenChart()
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "chart.xyaxis.line")
                    .font(.system(size: 10.5, weight: .bold))
                Text("Chart")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(palette.champagneGold)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.champagneGold.opacity(palette.isLight ? 0.12 : 0.15), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.45), lineWidth: 0.75))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)

        if let onToggleTaken, activeLevels != nil {
            Button {
                onToggleTaken()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: isTakenByUser ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 10.5, weight: .bold))
                    Text(isTakenByUser ? "Took" : "I took")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(isTakenByUser ? palette.onAccentInk : palette.primaryInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(isTakenByUser ? palette.longEmerald : palette.elevatedSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(isTakenByUser ? Color.clear : palette.border, lineWidth: 0.7))
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isTakenByUser ? "Marked as trade taken. Tap to unmark." : "Mark that I took this trade.")
        }

        if let onOpenRiskTicket, activeLevels != nil {
            Button {
                onOpenRiskTicket()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "ticket")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("MT5")
                        .font(.system(size: 11, weight: .bold))
                }
                .foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.elevatedSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
        }

        if let onOpenPositionSizer, activeLevels != nil {
            Button {
                onOpenPositionSizer()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "function")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Size")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.elevatedSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
        }

        Button {
            UIPasteboard.general.string = formattedSetupCopyText(decimals: dec)
            SignalSoundEngine.shared.playCopyConfirmationHaptic(enabled: hapticsEnabled)
            if reduceMotion {
                didCopy = true
            } else {
                withAnimation { didCopy = true }
            }
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                if reduceMotion {
                    didCopy = false
                } else {
                    withAnimation { didCopy = false }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .semibold))
                Text(didCopy ? "Copied" : "Copy")
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(didCopy ? palette.longEmerald : palette.primaryInk)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.elevatedSurface, in: Capsule())
            .overlay(Capsule().strokeBorder(didCopy ? palette.longEmerald.opacity(0.5) : palette.border, lineWidth: 0.7))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)

        if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
            Button {
                onOpenOrderFlow?(ofSummary)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 10.5, weight: .semibold))
                    Text("Flow")
                        .font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(palette.elevatedSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.4), lineWidth: 0.7))
                .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Order Flow Breakdown")
        }
    }

    private var expandDetailsButton: some View {
        Button {
            onToggleExpand()
        } label: {
            HStack(spacing: 4) {
                Text(isExpanded ? "Hide" : "Details")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(palette.secondaryInk)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(palette.champagneGold)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isExpanded)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(palette.elevatedSurface.opacity(0.85), in: Capsule())
            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.7))
            .fixedSize(horizontal: true, vertical: false)
        }
        .buttonStyle(.plain)
    }

    // MARK: - Expanded 3-Tab Segmented Drawer (Overview | Score | Context)

    private var expandedSegmentedDrawer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider().overlay(palette.hairlineDivider)

            // Institutional 3-Tab Segmented Picker
            HStack(spacing: 4) {
                ForEach(SignalCardDetailTab.allCases) { tab in
                    let active = (expandedTab == tab)
                    Button {
                        if reduceMotion {
                            expandedTab = tab
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                expandedTab = tab
                            }
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.caption.weight(active ? .bold : .medium))
                            .foregroundStyle(active ? palette.onAccentInk : palette.secondaryInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                active ? palette.champagneGold : Color.clear,
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(palette.border, lineWidth: 0.65)
            )

            switch expandedTab {
            case .overview:
                overviewTabContent
            case .score:
                scoreTabContent
            case .context:
                contextTabContent
            }
        }
    }

    // MARK: - Tab 1: Overview (Narrative + Psychology + AI Judge)

    private var overviewTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            SignalNarrativeBox(
                narrative: signal.narrative ?? SignalNarrativeBuilder.build(for: signal),
                category: signal.category,
                palette: palette
            )

            psychologyModule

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
        }
    }

    // MARK: - Tab 2: Score (4-Pillar Breakdown + Matched Strategies + Weights + Glossary)

    private var scoreTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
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
                        let clampedCal = max(1, min(99, Int((calProb * 100.0).rounded())))
                        let sampleLabel = signal.calibrationSampleCount.map { " (n=\($0))" } ?? ""
                        HStack {
                            Text("Calibrated Win Prob.\(sampleLabel)")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(palette.secondaryInk)
                            Spacer()
                            Text("\(clampedCal)%")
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
            } else {
                HStack {
                    Text("Raw Confluence Score")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                    Spacer()
                    Text("\(Int(signal.confidencePercent.rounded()))/100 · \(signal.tier.displayName)")
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(palette.color(for: signal.tier))
                }
                .padding(10)
                .background(palette.elevatedSurface.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            if !signal.alignedStrategies.isEmpty || !signal.matchedStrategyIDs.isEmpty {
                let matchedCount = !signal.matchedStrategyIDs.isEmpty ? signal.matchedStrategyIDs.count : signal.alignedStrategies.count
                VStack(alignment: .leading, spacing: 7) {
                    HStack {
                        Text("Matched Strategies (\(matchedCount))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                        if !signal.alignedStrategies.isEmpty {
                            Button {
                                if reduceMotion {
                                    showStrategyDetails.toggle()
                                } else {
                                    withAnimation(.snappy(duration: 0.22, extraBounce: 0.0)) {
                                        showStrategyDetails.toggle()
                                    }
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
                                let label = StrategyID.displayName(forRawKey: strat.name)
                                Button {
                                    onOpenGlossaryTerm?(label)
                                } label: {
                                    badgePill(label, color: palette.primaryInk, fill: palette.elevatedSurface)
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
        }
    }

    // MARK: - Tab 3: Context (Session, HTF, Regime, Lifecycle, Correlation, Broker Offset, Macro, Delete)

    private var contextTabContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            ConfluenceFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                badgePill(signal.killzone.displayName, color: palette.secondaryInk, fill: palette.elevatedSurface)
                badgePill("HTF \(signal.htfTimeframe.displayLabel): \(signal.htfBias.rawValue.uppercased())", color: palette.color(for: signal.htfBias), fill: palette.elevatedSurface)
                badgePill(signal.regime.badgeLabel, color: palette.color(for: signal.regime), fill: palette.color(for: signal.regime).opacity(0.14))

                if let lifecycle = lifecycleBadge {
                    badgePill(lifecycle.text, color: lifecycle.color, fill: lifecycle.color.opacity(0.14))
                }
                if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
                    OrderFlowSignPill(summary: ofSummary, palette: palette) {
                        onOpenOrderFlow?(ofSummary)
                    }
                }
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
                if signal.isMarketClosedSnapshot {
                    let reasonText = signal.marketClosedReason ?? "Last Bar"
                    badgePill("Market Closed · \(reasonText)", color: palette.trapAmber, fill: palette.trapAmber.opacity(0.14))
                }
            }

            if signal.preNewsBadge != nil || signal.postNewsCatalystBadge != nil {
                VStack(alignment: .leading, spacing: 5) {
                    Text("MACRO CATALYSTS")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(palette.tertiaryInk)
                    if let pre = signal.preNewsBadge {
                        Text(pre)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.trapAmber)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let post = signal.postNewsCatalystBadge {
                        Text(post)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.champagneGold)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevatedSurface.opacity(0.72), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(alignment: .center, spacing: 8) {
                Text("Closed Bar \(TimeDisplayFormatter.formatDateTime(epochSeconds: signal.barCloseEpochSeconds, use24Hour: use24HourTime, useUTC: useUTCTimeZone))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                Spacer(minLength: 4)

                if !isSelecting, let onDelete {
                    Button(role: .destructive) {
                        onDelete()
                    } label: {
                        Label("Delete", systemImage: "trash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.shortCrimson)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(palette.shortCrimson.opacity(0.12), in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.shortCrimson.opacity(0.35), lineWidth: 0.7))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Delete signal")
                }
            }
        }
    }

    // MARK: - Helpers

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

            // Wrapping FlowLayout so long badges never clip mid-word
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

    private func badgePill(_ text: String, color: Color, fill: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .semibold).monospacedDigit())
            .foregroundStyle(color)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(fill, in: Capsule())
    }

    // MARK: - Display-Only "Why This Could Backfire" Critique (Collapsed by Default, Never Touches Gates)

    private var backfireCritiqueDisclosure: some View {
        let report = SignalBackfireAnalyzer.build(
            for: signal,
            correlationWarnings: correlationWarnings,
            aiCounterCaseOverride: localAICritiqueText ?? backfireAICritiqueText
        )
        let riskCount = report.warnings.count
        let headerAccent: Color = riskCount > 0 ? palette.trapAmber : palette.secondaryInk

        return VStack(alignment: .leading, spacing: 6) {
            Button {
                if reduceMotion {
                    isBackfireExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        isBackfireExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.shield")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(headerAccent)
                    Text("Why This Could Backfire")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    Text(riskCount > 0 ? "\(riskCount) risk\(riskCount == 1 ? "" : "s")" : "Clean check")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(headerAccent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(headerAccent.opacity(0.14), in: Capsule())
                    Image(systemName: isBackfireExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(palette.elevatedSurface.opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.border.opacity(0.7), lineWidth: 0.6)
                )
            }
            .buttonStyle(.plain)

            if isBackfireExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    if report.warnings.isEmpty {
                        Text("No elevated deterministic risk flags detected on this bar. Standard stop-loss discipline still applies.")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryInk)
                    } else {
                        ForEach(report.warnings) { w in
                            let tone: Color = {
                                switch w.severity {
                                case .high: return palette.shortCrimson
                                case .medium: return palette.trapAmber
                                case .info: return palette.secondaryInk
                                }
                            }()
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(tone)
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(w.title)
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(palette.primaryInk)
                                    Text(w.detail)
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(palette.secondaryInk)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }

                    if let aiText = report.aiCounterCase, !aiText.isEmpty {
                        Divider().overlay(palette.border.opacity(0.4))
                        HStack(alignment: .top, spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.champagneGold)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("AI Counter-Case (Display-Only)")
                                    .font(.system(size: 9.5, weight: .bold))
                                    .foregroundStyle(palette.champagneGold)
                                Text(aiText)
                                    .font(.system(size: 10.5))
                                    .foregroundStyle(palette.primaryInk)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else if canRequestAICritique, let onRequestAICritique {
                        Divider().overlay(palette.border.opacity(0.4))
                        Button {
                            guard !isLoadingAICritique else { return }
                            isLoadingAICritique = true
                            Task { @MainActor in
                                let fetched = await onRequestAICritique()
                                if let fetched, !fetched.isEmpty {
                                    localAICritiqueText = fetched
                                }
                                isLoadingAICritique = false
                            }
                        } label: {
                            HStack(spacing: 5) {
                                if isLoadingAICritique {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .tint(palette.champagneGold)
                                } else {
                                    Image(systemName: "sparkles")
                                        .font(.system(size: 10, weight: .bold))
                                }
                                Text(isLoadingAICritique ? "Asking AI Counter-Case..." : "Ask AI Counter-Case (within daily cap)")
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(palette.champagneGold)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.elevatedSurface.opacity(0.55), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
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
