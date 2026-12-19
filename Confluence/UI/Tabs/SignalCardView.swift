import SwiftUI
import UIKit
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
        let childProposal = ProposedViewSize(width: maxWidth.isFinite ? maxWidth : nil, height: nil)
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            let clampedWidth = min(size.width, maxWidth)
            if currentX > 0 && currentX + clampedWidth > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            totalWidth = max(totalWidth, currentX + clampedWidth)
            currentX += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: proposal.width ?? totalWidth, height: currentY + rowHeight)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(childProposal)
            let clampedWidth = min(size.width, bounds.width)
            if currentX > bounds.minX && currentX + clampedWidth > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                proposal: ProposedViewSize(width: clampedWidth, height: size.height)
            )
            currentX += clampedWidth + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

// MARK: - Optional Multi-Timeframe Grouping Pill Option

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
    let referenceNowEpochSeconds: TimeInterval?
    let livePriceService: LivePriceService
    @Environment(\.designTheme) private var theme

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            let refNow = referenceNowEpochSeconds ?? Date().timeIntervalSince1970
            let effectiveNow = max(refNow, quote.asOfEpochSeconds)
            let isFresh = slot.isTracked && (effectiveNow - quote.asOfEpochSeconds) <= 60.0
            let displayPrice = quote.price + priceOffset
            let prec = PriceFormatHelper.precision(
                for: symbol,
                marketClass: marketClass,
                referencePrice: referencePrice ?? displayPrice
            )
            let isUp = (referencePrice.map { displayPrice >= $0 } ?? true)
            let dotColor: Color = isFresh
                ? (quote.isStreaming ? theme.positive : theme.accent)
                : theme.textTertiary
            let inkColor: Color = isFresh
                ? (isUp ? theme.positive : theme.negative)
                : theme.textTertiary

            HStack(spacing: DesignTokens.Spacing.xxs) {
                Circle()
                    .fill(dotColor)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(prec.format(displayPrice))
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(inkColor)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel(isFresh ? "Live price \(prec.format(displayPrice))" : "Stale price \(prec.format(displayPrice))")
        }
    }
}

private struct SignalMiniChartLeafView: View {
    let symbol: String
    let marketClass: MarketClass
    let candles: [Candle]
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let priceOffset: Double
    let height: CGFloat
    let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme
    @State private var throttledLivePrice: Double? = nil
    @State private var miniThrottle = LiveChartThrottle(minimumIntervalSeconds: 1.0)

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        let latestPrice = slot.isTracked ? slot.quote?.price : nil
        MiniCandlestickCanvas(
            candles: candles,
            levels: levels,
            overlays: overlays,
            theme: theme,
            height: height,
            livePrice: throttledLivePrice,
            priceOffset: priceOffset,
            symbol: symbol,
            marketClass: marketClass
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

/// Compact leaf-only live validity strip anchored to `signal.barCloseEpochSeconds` and `LiveQuoteSlot`.
/// Uses parent coarse 30s ticker (or fallback 30s `TimelineView`) and stays 100% legible even when
/// the card body dims for `Invalid · Do Not Trade`.
private struct SignalValidityHeaderLeafView: View {
    let signal: TradeSignal
    let outcome: SignalOutcomeRecord?
    let calendarEvents: [EconomicEvent]
    let linkedJournalStatus: JournalTradeStatus?
    let configuredMinimumRiskReward: Double
    let preNewsBlackoutMinutes: Int
    let postNewsWhipsawMinutes: Int
    let isSelecting: Bool
    let isSelected: Bool
    let livePriceService: LivePriceService
    let onToggleSelect: (() -> Void)?
    let referenceNowEpochSeconds: TimeInterval?
    @Binding var isCardInvalid: Bool

    @Environment(\.designTheme) private var theme

    var body: some View {
        let slot = livePriceService.slot(for: signal.symbol)
        let rawQuote = slot.quote
        let isTracked = slot.isTracked

        if let refNow = referenceNowEpochSeconds {
            let effectiveNow = max(refNow, rawQuote?.asOfEpochSeconds ?? refNow)
            let assessment = evaluateValidity(quote: rawQuote, isTracked: isTracked, now: effectiveNow)
            headerBody(assessment: assessment)
                .onAppear { syncInvalidState(assessment.status.isInvalid) }
                .onChange(of: assessment.status.isInvalid) { _, newInvalid in syncInvalidState(newInvalid) }
        } else {
            TimelineView(.periodic(from: .now, by: 30)) { timeline in
                let now = max(timeline.date.timeIntervalSince1970, rawQuote?.asOfEpochSeconds ?? timeline.date.timeIntervalSince1970)
                let assessment = evaluateValidity(quote: rawQuote, isTracked: isTracked, now: now)
                headerBody(assessment: assessment)
                    .onAppear { syncInvalidState(assessment.status.isInvalid) }
                    .onChange(of: assessment.status.isInvalid) { _, newInvalid in syncInvalidState(newInvalid) }
            }
        }
    }

    private func syncInvalidState(_ newInvalid: Bool) {
        if isCardInvalid != newInvalid {
            isCardInvalid = newInvalid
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

    private func statusVisuals(for status: TradeValidityStatus) -> (icon: String, accent: Color, foreground: Color, fill: Color) {
        switch status {
        case .validTakeNow:
            return ("checkmark.circle.fill", theme.positive, theme.positive, theme.positive.opacity(0.14))
        case .waitPullback:
            return ("arrow.uturn.backward.circle.fill", theme.accent, theme.accent, theme.accentSubtle)
        case .cautionRisk:
            return ("exclamationmark.triangle.fill", theme.warning, theme.warning, theme.warning.opacity(0.14))
        case .priceStale:
            return ("antenna.radiowaves.left.and.right.slash", theme.textSecondary, theme.textSecondary, theme.surfaceElevated)
        case .invalidDoNotTrade:
            return ("xmark.octagon.fill", theme.negative, theme.onStatusFill, theme.negative)
        }
    }

    @ViewBuilder
    private func headerBody(assessment: TradeValidityAssessment) -> some View {
        let style = statusVisuals(for: assessment.status)
        let countdownText = TimeDisplayFormatter.formatValidityCountdown(remainingSeconds: assessment.remainingSeconds)
        let isInvalid = assessment.status.isInvalid

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                if isSelecting {
                    Button {
                        onToggleSelect?()
                    } label: {
                        Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(.title3)
                            .foregroundStyle(isSelected ? theme.negative : theme.textTertiary)
                            .minimumHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSelected ? "Deselect \(signal.symbol)" : "Select \(signal.symbol)")
                }

                Label(assessment.status.displayTitle, systemImage: style.icon)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(style.foreground)
                    .lineLimit(1)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(style.fill, in: Capsule())

                Spacer(minLength: DesignTokens.Spacing.xs)

                if assessment.isTimerPausedForMarketClose {
                    let pausedText = assessment.sessionCountdownLabel ?? "Paused — Market Closed"
                    Label(pausedText, systemImage: "pause.circle.fill")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.warning)
                        .lineLimit(1)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(theme.warning.opacity(0.14), in: Capsule())
                        .accessibilityLabel(pausedText)
                } else {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: assessment.isExpired ? "clock.badge.xmark" : "timer")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(assessment.isExpired ? theme.negative : style.accent)
                            .accessibilityHidden(true)
                        Text(countdownText)
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(assessment.isExpired ? theme.negative : theme.textSecondary)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("Validity remaining \(countdownText)")
                }
            }

            if isInvalid {
                Text(assessment.primaryReason)
                    .font(DesignTokens.Typography.caption.weight(.medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        theme.negative.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
            }
        }
    }
}

// MARK: - Detail Sheet Tab Enum

private enum SignalDetailTab: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case score = "Score"
    case context = "Context"

    var id: String { rawValue }
}

// MARK: - Signal Card View (iOS 27 Solid Content Surface · <= 3 Data Points · Sheet Progressive Disclosure)

public struct SignalCardView: View {
    let signal: TradeSignal
    let outcome: SignalOutcomeRecord?
    let displayLevelsOverride: TradeLevels?
    let brokerOffsetInfo: BrokerPriceOffset?
    let isBrokerAdjusted: Bool
    let correlationWarnings: [CorrelationPairWarning]
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let density: CardDensity
    let showMiniChart: Bool
    let hapticsEnabled: Bool
    let isSelecting: Bool
    let isSelected: Bool
    let livePriceService: LivePriceService
    let onToggleSelect: (() -> Void)?
    let onDelete: (() -> Void)?
    let onToggleBrokerAdjusted: (() -> Void)?
    let onOpenPositionSizer: (() -> Void)?
    let onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)?
    let onOpenGlossaryTerm: ((String) -> Void)?
    let onOpenChart: () -> Void

    // Live validity & pair-grouping context (defaulted for full backward compatibility)
    let calendarEvents: [EconomicEvent]
    let linkedJournalStatus: JournalTradeStatus?
    let configuredMinimumRiskReward: Double
    let preNewsBlackoutMinutes: Int
    let postNewsWhipsawMinutes: Int
    let groupedTimeframeOptions: [SignalTimeframeOption]
    let referenceNowEpochSeconds: TimeInterval?
    let mtfSnapshot: MTFConfluenceSnapshot?
    let minimumConfidenceThreshold: Double

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var isDetailSheetPresented = false
    @State private var pendingSheetAction: (() -> Void)? = nil
    @State private var confirmDeleteSingleSignal = false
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
        density: CardDensity,
        showMiniChart: Bool,
        hapticsEnabled: Bool,
        isSelecting: Bool = false,
        isSelected: Bool = false,
        livePriceService: LivePriceService,
        onToggleSelect: (() -> Void)? = nil,
        onDelete: (() -> Void)? = nil,
        onToggleBrokerAdjusted: (() -> Void)? = nil,
        onOpenPositionSizer: (() -> Void)? = nil,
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
        mtfSnapshot: MTFConfluenceSnapshot? = nil,
        minimumConfidenceThreshold: Double = 70.0
    ) {
        self.signal = signal
        self.outcome = outcome
        self.displayLevelsOverride = displayLevelsOverride
        self.brokerOffsetInfo = brokerOffsetInfo
        self.isBrokerAdjusted = isBrokerAdjusted
        self.correlationWarnings = correlationWarnings
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.density = density
        self.showMiniChart = showMiniChart
        self.hapticsEnabled = hapticsEnabled
        self.isSelecting = isSelecting
        self.isSelected = isSelected
        self.livePriceService = livePriceService
        self.onToggleSelect = onToggleSelect
        self.onDelete = onDelete
        self.onToggleBrokerAdjusted = onToggleBrokerAdjusted
        self.onOpenPositionSizer = onOpenPositionSizer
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
        self.mtfSnapshot = mtfSnapshot
        self.minimumConfidenceThreshold = max(70.0, minimumConfidenceThreshold)
        _isCardInvalid = State(initialValue: initialIsInvalid ?? false)
    }

    private var activeLevels: TradeLevels? {
        displayLevelsOverride ?? signal.levels
    }

    private var effectivePriceOffset: Double {
        guard isBrokerAdjusted, let offset = brokerOffsetInfo?.offset, offset.isFinite else {
            return 0.0
        }
        return offset
    }

    private var directionColor: Color {
        theme.color(for: signal.direction)
    }

    private var directionIcon: String {
        switch signal.direction {
        case .long: return "arrow.up.right"
        case .short: return "arrow.down.right"
        case .neutral: return "minus"
        }
    }

    private var scoreColor: Color {
        theme.color(for: signal.tier)
    }

    public var body: some View {
        let dec = PriceFormatHelper.decimals(
            for: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: activeLevels?.entryMid ?? signal.recentCandles.last?.close
        )
        let cardPadding: CGFloat = density == .compact ? DesignTokens.Spacing.sm : DesignTokens.Spacing.md
        let stackSpacing: CGFloat = density == .compact ? DesignTokens.Spacing.xs : DesignTokens.Spacing.md

        VStack(alignment: .leading, spacing: stackSpacing) {
            // 1. Live Validity Strip (100% contrast even when setup is invalid)
            SignalValidityHeaderLeafView(
                signal: signal,
                outcome: outcome,
                calendarEvents: calendarEvents,
                linkedJournalStatus: linkedJournalStatus,
                configuredMinimumRiskReward: configuredMinimumRiskReward,
                preNewsBlackoutMinutes: preNewsBlackoutMinutes,
                postNewsWhipsawMinutes: postNewsWhipsawMinutes,
                isSelecting: isSelecting,
                isSelected: isSelected,
                livePriceService: livePriceService,
                onToggleSelect: onToggleSelect,
                referenceNowEpochSeconds: referenceNowEpochSeconds,
                isCardInvalid: $isCardInvalid
            )

            // 2. Core Setup Body (<= 3 data points: Live Price, Score, Entry/SL/TP1)
            VStack(alignment: .leading, spacing: stackSpacing) {
                heroIdentityRow

                if isBrokerAdjusted {
                    brokerOffsetBadge
                }

                if groupedTimeframeOptions.count > 1 {
                    groupedTimeframeStrip
                }

                if let lv = activeLevels {
                    let levelDec = PriceFormatHelper.decimals(
                        for: signal.symbol,
                        marketClass: signal.marketClass,
                        referencePrice: lv.entryMid
                    )
                    coreLevelsStrip(levels: lv, decimals: levelDec)
                }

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
                            marketClass: signal.marketClass,
                            candles: signal.recentCandles,
                            levels: activeLevels,
                            overlays: signal.overlays,
                            priceOffset: effectivePriceOffset,
                            height: density == .compact ? 76 : 100,
                            livePriceService: livePriceService
                        )
                        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Open \(signal.symbol) interactive chart")
                }

                if hasMTFOrGateFooter {
                    compactMTFAndGateFooter
                }

                cardActionRow
            }
            .opacity(isCardInvalid ? 0.58 : 1.0)
        }
        .padding(cardPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .overlay {
            if isSelecting && isSelected {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                    .strokeBorder(theme.negative, lineWidth: 1.5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isSelecting {
                onToggleSelect?()
            } else {
                isDetailSheetPresented = true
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
                SignalSoundEngine.shared.playCopyConfirmationHaptic(enabled: hapticsEnabled)
            } label: {
                Label("Copy Setup", systemImage: "doc.on.doc")
            }
            if onDelete != nil {
                Divider()
                Button(role: .destructive) {
                    confirmDeleteSingleSignal = true
                } label: {
                    Label("Delete Signal", systemImage: "trash")
                }
            }
        }
        .confirmationDialog(
            "Delete \(signal.symbol) (\(signal.timeframe.displayLabel)) Signal?",
            isPresented: $confirmDeleteSingleSignal,
            titleVisibility: .visible
        ) {
            Button("Delete Signal", role: .destructive) {
                onDelete?()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes this card from the feed permanently. Your automatic Journal and Calibration history remain preserved.")
        }
        .sheet(
            isPresented: $isDetailSheetPresented,
            onDismiss: {
                let action = pendingSheetAction
                pendingSheetAction = nil
                action?()
            }
        ) {
            SignalDetailSheet(
                signal: signal,
                outcome: outcome,
                linkedJournalStatus: linkedJournalStatus,
                activeLevels: activeLevels,
                effectivePriceOffset: effectivePriceOffset,
                brokerOffsetInfo: brokerOffsetInfo,
                isBrokerAdjusted: isBrokerAdjusted,
                correlationWarnings: correlationWarnings,
                use24HourTime: use24HourTime,
                useUTCTimeZone: useUTCTimeZone,
                hapticsEnabled: hapticsEnabled,
                livePriceService: livePriceService,
                formattedCopyText: formattedSetupCopyText(decimals: dec),
                mtfSnapshot: mtfSnapshot,
                onToggleBrokerAdjusted: onToggleBrokerAdjusted,
                onOpenChart: {
                    dismissThen { onOpenChart() }
                },
                onOpenPositionSizer: onOpenPositionSizer.map { action in
                    { dismissThen { action() } }
                },
                onOpenOrderFlow: onOpenOrderFlow.map { action in
                    { summary in dismissThen { action(summary) } }
                },
                onOpenGlossaryTerm: onOpenGlossaryTerm.map { action in
                    { term in dismissThen { action(term) } }
                },
                onDelete: onDelete.map { action in
                    { dismissThen { action() } }
                }
            )
            .environment(\.designTheme, theme)
            .presentationDetents([.large])
            .presentationDragIndicator(.visible)
        }
    }

    /// Cleanly dismisses the detail sheet and runs the follow-up modal action strictly inside `onDismiss`.
    private func dismissThen(_ action: @escaping () -> Void) {
        pendingSheetAction = action
        isDetailSheetPresented = false
    }

    private var brokerOffsetBadge: some View {
        let isStale = brokerOffsetInfo?.isStale() == true
        let accent = isStale ? theme.warning : theme.accent
        return Label(
            isStale ? "Offset Stale >24h" : "Broker Offset",
            systemImage: isStale ? "exclamationmark.triangle.fill" : "arrow.left.arrow.right"
        )
        .font(DesignTokens.Typography.caption.weight(.semibold))
        .foregroundStyle(accent)
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .background(accent.opacity(0.14), in: Capsule())
    }

    // MARK: - Hero Row (Pair Identity + Data Point 1: Live Price + Data Point 2: Score)

    private var heroIdentityRow: some View {
        let content = Group {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    Text(signal.symbol)
                        .font(theme.sectionTitleFont)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)

                    Label(signal.direction.rawValue.uppercased(), systemImage: directionIcon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(directionColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(directionColor.opacity(0.14), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)

                    if groupedTimeframeOptions.count <= 1 {
                        Text(signal.timeframe.displayLabel)
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(theme.surfaceElevated, in: Capsule())
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }

                // Data Point 1: Live Price (isolated leaf view with coarse 30s staleness re-check)
                SignalLivePriceLeafView(
                    symbol: signal.symbol,
                    marketClass: signal.marketClass,
                    referencePrice: activeLevels?.entryMid ?? signal.recentCandles.last.map { $0.close + effectivePriceOffset },
                    priceOffset: effectivePriceOffset,
                    referenceNowEpochSeconds: referenceNowEpochSeconds,
                    livePriceService: livePriceService
                )
            }

            Spacer(minLength: DesignTokens.Spacing.xs)

            // Data Point 2: Confluence Score
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Int(signal.confidencePercent.rounded()))")
                    .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                    .foregroundStyle(scoreColor)
                    .lineLimit(1)
                Text(signal.tier.displayName)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Confluence score \(Int(signal.confidencePercent.rounded())) out of 100, \(signal.tier.displayName)")
        }

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    content
                }
            } else {
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    content
                }
            }
        }
    }

    // MARK: - Grouped Timeframe Strip

    private var groupedTimeframeStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(groupedTimeframeOptions) { option in
                    Button {
                        if isSelecting {
                            onToggleSelect?()
                        } else {
                            option.onSelect()
                        }
                    } label: {
                        Text(option.timeframe.displayLabel)
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(option.isSelected ? theme.onAccent : theme.textSecondary)
                            .compactPillChrome(fill: option.isSelected ? theme.accent : theme.surfaceElevated)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(option.isSelected ? .isSelected : [])
                }
            }
        }
    }

    // MARK: - Data Point 3: Core Trade Plan Strip (Entry · SL · TP1 + R:R)

    private func coreLevelsStrip(levels: TradeLevels, decimals: Int) -> some View {
        let entryText = PriceFormatHelper.format(levels.entryMid, decimals: decimals)
        let slText = PriceFormatHelper.format(levels.stopLoss, decimals: decimals)
        let tp1Text = PriceFormatHelper.format(levels.tp1, decimals: decimals)
        let rrText = "1:\(String(format: "%.1f", levels.riskRewardRatio))"
        let plannedRRText = "1:\(String(format: "%.2f", levels.riskRewardRatio))"
        let netRR = meaningfulNetRiskReward(for: levels)
        let netRRText = netRR.map { "Net 1:\(String(format: "%.2f", $0))" }
        let a11yRR = netRRText.map { "planned risk reward \(plannedRRText), \($0) after trading costs" }
            ?? "risk reward \(rrText)"

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                levelMetricColumn(label: "Entry", value: entryText, valueColor: theme.textPrimary)
                Divider()
                    .frame(height: 24)
                    .overlay(theme.hairline)
                levelMetricColumn(label: "Stop", value: slText, valueColor: theme.negative)
                Divider()
                    .frame(height: 24)
                    .overlay(theme.hairline)
                levelMetricColumn(
                    label: netRRText == nil ? "TP1 · \(rrText)" : "TP1",
                    value: tp1Text,
                    valueColor: theme.positive
                )
            }

            if let netRR, let netRRText {
                let meetsMinRR = netRR >= configuredMinimumRiskReward - 1e-6
                let netColor = meetsMinRR ? theme.accent : theme.warning

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text("R:R \(plannedRRText)")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                        Text("·")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                        netRiskRewardLabel(text: netRRText, meetsMinRR: meetsMinRR, color: netColor)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("R:R \(plannedRRText)")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                        netRiskRewardLabel(text: netRRText, meetsMinRR: meetsMinRR, color: netColor)
                    }
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, density == .compact ? DesignTokens.Spacing.xxs : DesignTokens.Spacing.sm)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Entry \(entryText), Stop loss \(slText), Target 1 \(tp1Text), \(a11yRR)")
    }

    @ViewBuilder
    private func netRiskRewardLabel(text: String, meetsMinRR: Bool, color: Color) -> some View {
        if meetsMinRR {
            Text(text)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
        } else {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(DesignTokens.Typography.caption)
                    .accessibilityHidden(true)
                Text(text)
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
            }
            .foregroundStyle(color)
        }
    }

    private func levelMetricColumn(label: String, value: String, valueColor: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(valueColor)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Compact Single-Row Footer (MTF Matrix + Pre-Trade Gate Margin Pill)

    private var hasMTFOrGateFooter: Bool {
        let hasMTF = (mtfSnapshot?.timeframes.isEmpty == false)
        return hasMTF || gateMarginFooterPill != nil
    }

    private var gateMarginFooterPill: (text: String, icon: String, color: Color, a11y: String)? {
        if let failedSummary = signal.strengthBreakdown?.failedGateMarginSummary, !failedSummary.isEmpty {
            return (
                text: failedSummary,
                icon: "exclamationmark.circle.fill",
                color: theme.warning,
                a11y: "Failed gate margin: \(failedSummary), \(WinRateBadgeView.rawScoreLabel(signal.confidencePercent))"
            )
        }
        if signal.category == .strongSignal {
            let delta = Int((signal.confidencePercent - minimumConfidenceThreshold).rounded())
            let sign = delta >= 0 ? "+" : ""
            return (
                text: "\(sign)\(delta) pts",
                icon: "checkmark.circle.fill",
                color: theme.positive,
                a11y: "\(sign)\(delta) points above gate, \(WinRateBadgeView.rawScoreLabel(signal.confidencePercent))"
            )
        }
        return nil
    }

    @ViewBuilder
    private var compactMTFAndGateFooter: some View {
        let hasMTF = (mtfSnapshot?.timeframes.isEmpty == false)
        let pill = gateMarginFooterPill

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                if hasMTF {
                    MTFAlignmentMatrixView(snapshot: mtfSnapshot, compact: true)
                }
                Spacer(minLength: DesignTokens.Spacing.xxs)
                if let pill {
                    compactGatePillView(pill, allowWrap: false)
                }
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                if hasMTF {
                    MTFAlignmentMatrixView(snapshot: mtfSnapshot, compact: true)
                }
                if let pill {
                    compactGatePillView(pill, allowWrap: true)
                }
            }
        }
    }

    @ViewBuilder
    private func compactGatePillView(
        _ pill: (text: String, icon: String, color: Color, a11y: String),
        allowWrap: Bool
    ) -> some View {
        if allowWrap {
            ViewThatFits(in: .horizontal) {
                Label(pill.text, systemImage: pill.icon)
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(pill.color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(pill.color.opacity(0.14), in: Capsule())

                Label(pill.text, systemImage: pill.icon)
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(pill.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(
                        pill.color.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    )
            }
            .accessibilityLabel(pill.a11y)
        } else {
            Label(pill.text, systemImage: pill.icon)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(pill.color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, DesignTokens.Spacing.xs)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background(pill.color.opacity(0.14), in: Capsule())
                .accessibilityLabel(pill.a11y)
        }
    }

    // MARK: - Clean 2-Button Action Row (32pt Visible · 44pt Invisible Hit Target)

    private var cardActionRow: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Button {
                if isSelecting {
                    onToggleSelect?()
                } else {
                    onOpenChart()
                }
            } label: {
                Label("Chart", systemImage: "chart.xyaxis.line")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .compactButtonChrome(fill: theme.accentSubtle, expandWidth: true)
            }
            .buttonStyle(.plain)

            Button {
                if isSelecting {
                    onToggleSelect?()
                } else {
                    isDetailSheetPresented = true
                }
            } label: {
                Label("Details", systemImage: "doc.text.magnifyingglass")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .compactButtonChrome(fill: theme.surfaceElevated, expandWidth: true)
            }
            .buttonStyle(.plain)
        }
        .opacity(isSelecting ? 0.65 : 1.0)
    }

    private func formattedSetupCopyText(decimals: Int) -> String {
        guard isBrokerAdjusted, let lv = activeLevels else {
            return signal.formattedCopyText(decimals: decimals)
        }
        let fmt = "%.\(decimals)f"
        let netSuffix = meaningfulNetRiskReward(for: lv).map {
            " (Net 1:\(String(format: "%.2f", $0)))"
        } ?? ""
        var lines = [
            "CONFLUENCE \(signal.direction.rawValue.uppercased()) | \(signal.symbol) (\(signal.timeframe.displayLabel)) [Broker-Adjusted]",
            "Score: \(Int(signal.confidencePercent.rounded()))/100 (\(signal.tier.displayName)) | Regime: \(signal.regime.badgeLabel) | \(signal.killzone.displayName)",
            "Entry Zone: \(String(format: fmt, lv.entryLow)) - \(String(format: fmt, lv.entryHigh))",
            "Stop Loss: \(String(format: fmt, lv.stopLoss)) (-\(String(format: "%.2f", lv.riskPercent))%)",
            "TP1: \(String(format: fmt, lv.tp1)) (+\(String(format: "%.2f", lv.reward1Percent))%) | R:R 1:\(String(format: "%.2f", lv.riskRewardRatio))\(netSuffix)"
        ]
        if lv.isTP2Enabled {
            lines.append("TP2: \(String(format: fmt, lv.tp2)) (+\(String(format: "%.2f", lv.reward2Percent))%)")
        }
        return lines.joined(separator: "\n")
    }
}

private func meaningfulNetRiskReward(for levels: TradeLevels) -> Double? {
    guard let net = levels.netRiskRewardRatio,
          net.isFinite,
          levels.riskRewardRatio.isFinite,
          abs(levels.riskRewardRatio - net) > 0.02 else {
        return nil
    }
    return net
}

// MARK: - Progressive Disclosure Detail Sheet (Full Breakdown, Levels, Psychology, Score, Context & Actions)

private struct SignalDetailSheet: View {
    let signal: TradeSignal
    let outcome: SignalOutcomeRecord?
    let linkedJournalStatus: JournalTradeStatus?
    let activeLevels: TradeLevels?
    let effectivePriceOffset: Double
    let brokerOffsetInfo: BrokerPriceOffset?
    let isBrokerAdjusted: Bool
    let correlationWarnings: [CorrelationPairWarning]
    let use24HourTime: Bool
    let useUTCTimeZone: Bool
    let hapticsEnabled: Bool
    let livePriceService: LivePriceService
    let formattedCopyText: String
    let mtfSnapshot: MTFConfluenceSnapshot?
    let onToggleBrokerAdjusted: (() -> Void)?
    let onOpenChart: () -> Void
    let onOpenPositionSizer: (() -> Void)?
    let onOpenOrderFlow: ((ChartOrderFlowSummary) -> Void)?
    let onOpenGlossaryTerm: ((String) -> Void)?
    let onDelete: (() -> Void)?

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedTab: SignalDetailTab = .overview
    @State private var showStrategyWeights = false
    @State private var didCopy = false
    @State private var copyResetTask: Task<Void, Never>? = nil
    @State private var confirmDeleteSignal = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // Quick Action Strip (44pt targets)
                    quickActionsStrip

                    // Full Trade Levels + Live Risk/Reward Ladder
                    if let lv = activeLevels {
                        fullLevelsCard(levels: lv)
                    }

                    // Native Segmented Control (Overview | Score | Context)
                    Picker("Breakdown Section", selection: $selectedTab) {
                        ForEach(SignalDetailTab.allCases) { tab in
                            Text(tab.rawValue).tag(tab)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch selectedTab {
                    case .overview:
                        overviewSection
                    case .score:
                        scoreSection
                    case .context:
                        contextSection
                    }
                }
                .padding(DesignTokens.Spacing.md)
            }
            .themedCanvasBackground()
            .navigationTitle("\(signal.symbol) · \(signal.timeframe.displayLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onDisappear {
                copyResetTask?.cancel()
                copyResetTask = nil
            }
            .confirmationDialog(
                "Delete \(signal.symbol) (\(signal.timeframe.displayLabel)) Signal?",
                isPresented: $confirmDeleteSignal,
                titleVisibility: .visible
            ) {
                Button("Delete Signal", role: .destructive) {
                    onDelete?()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes this card from the feed permanently. Your automatic Journal and Calibration history remain preserved.")
            }
        }
    }

    // MARK: - Sheet Quick Actions

    private var quickActionsStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Button(action: onOpenChart) {
                    Label("Interactive Chart", systemImage: "chart.xyaxis.line")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)

                if let onOpenPositionSizer, activeLevels != nil {
                    Button(action: onOpenPositionSizer) {
                        Label("Position Size", systemImage: "function")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(theme.surfaceElevated, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    UIPasteboard.general.string = formattedCopyText
                    SignalSoundEngine.shared.playCopyConfirmationHaptic(enabled: hapticsEnabled)
                    didCopy = true
                    copyResetTask?.cancel()
                    copyResetTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(1.5))
                        guard !Task.isCancelled else { return }
                        didCopy = false
                    }
                } label: {
                    Label(didCopy ? "Copied" : "Copy Setup", systemImage: didCopy ? "checkmark" : "doc.on.doc")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(didCopy ? theme.positive : theme.textPrimary)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(theme.surfaceElevated, in: Capsule())
                }
                .buttonStyle(.plain)

                if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary, let onOpenOrderFlow {
                    Button {
                        onOpenOrderFlow(ofSummary)
                    } label: {
                        Label("Order Flow", systemImage: "waveform.path.ecg")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(theme.surfaceElevated, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Full Levels & Live Risk/Reward Ladder

    private func fullLevelsCard(levels: TradeLevels) -> some View {
        let dec = PriceFormatHelper.decimals(
            for: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: levels.entryMid
        )
        let isStaleOffset = brokerOffsetInfo?.isStale() == true

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Trade Levels")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                if isBrokerAdjusted {
                    let accent = isStaleOffset ? theme.warning : theme.accent
                    Label(
                        isStaleOffset ? "Offset Stale >24h" : "Broker Offset",
                        systemImage: isStaleOffset ? "exclamationmark.triangle.fill" : "arrow.left.arrow.right"
                    )
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, 2)
                    .background(accent.opacity(0.14), in: Capsule())
                    .lineLimit(1)
                }
                Spacer(minLength: DesignTokens.Spacing.xxs)
                Text("R:R 1:\(String(format: "%.2f", levels.riskRewardRatio))")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(theme.accent)
            }

            VStack(spacing: DesignTokens.Spacing.xs) {
                levelDetailRow(
                    label: "Entry Zone",
                    value: "\(PriceFormatHelper.format(levels.entryLow, decimals: dec)) – \(PriceFormatHelper.format(levels.entryHigh, decimals: dec))",
                    color: theme.textPrimary
                )
                levelDetailRow(
                    label: "Stop Loss",
                    value: "\(PriceFormatHelper.format(levels.stopLoss, decimals: dec)) (-\(String(format: "%.2f", levels.riskPercent))%)",
                    color: theme.negative
                )
                levelDetailRow(
                    label: "Target 1",
                    value: "\(PriceFormatHelper.format(levels.tp1, decimals: dec)) (+\(String(format: "%.2f", levels.reward1Percent))%)",
                    color: theme.positive
                )
                if levels.isTP2Enabled {
                    levelDetailRow(
                        label: "Target 2",
                        value: "\(PriceFormatHelper.format(levels.tp2, decimals: dec)) (+\(String(format: "%.2f", levels.reward2Percent))%)",
                        color: theme.positive
                    )
                }
                if let netRR = meaningfulNetRiskReward(for: levels) {
                    levelDetailRow(
                        label: "Net R:R (After Costs)",
                        value: "1:\(String(format: "%.2f", netRR))",
                        color: theme.accent
                    )
                }
            }

            // Visual proportion ladder only (`showFullAnchors: false` avoids duplicating the 4 rows above)
            SignalRiskRewardLadderView(
                symbol: signal.symbol,
                marketClass: signal.marketClass,
                direction: signal.direction,
                levels: levels,
                livePriceService: livePriceService,
                showFullAnchors: false,
                priceOffset: effectivePriceOffset
            )
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func levelDetailRow(label: String, value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: DesignTokens.Spacing.xs)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .multilineTextAlignment(.trailing)
        }
    }

    // MARK: - Tab 1: Overview (Narrative + Psychology + AI Judge)

    private var overviewSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            SignalNarrativeBox(
                narrative: signal.narrative ?? SignalNarrativeBuilder.build(for: signal),
                category: signal.category
            )

            psychologyCard

            if let ai = signal.aiJudgment {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    Label(
                        signal.aiConfirmed
                            ? "AI Judge Confirmed (Q\(ai.setupQuality)/3 · \(Int((ai.confidence * 100).rounded()))%)"
                            : "AI Judge Caution (Q\(ai.setupQuality)/3 · \(ai.riskState.rawValue))",
                        systemImage: signal.aiConfirmed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(DesignTokens.Typography.secondary.weight(.semibold).monospacedDigit())
                    .foregroundStyle(signal.aiConfirmed ? theme.accent : theme.warning)

                    Text(ai.invalidationCheck)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DesignTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            }
        }
    }

    private var psychologyCard: some View {
        let psych = signal.psychologyReport
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Label("Market Psychology", systemImage: "brain.head.profile")
                .font(DesignTokens.Typography.primaryLabel)
                .foregroundStyle(theme.textPrimary)

            HStack(spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Intraday Pro Flow")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                    Text(psych.proDirection.rawValue.uppercased())
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.color(for: psych.proDirection))
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                Divider()
                    .frame(height: 28)
                    .overlay(theme.hairline)

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Retail Crowd")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                    Text(psych.retailCrowdDirection.rawValue.uppercased())
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.color(for: psych.retailCrowdDirection))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(DesignTokens.Spacing.sm)
            .background(
                theme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
            )

            if let macroDir = psych.macroPositioningDirection, macroDir != .neutral {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(psych.macroPositioningLabel ?? "Macro COT Bias")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                    Text(macroDir.rawValue.uppercased())
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.color(for: macroDir))
                    Spacer()
                    if let aligns = psych.macroAlignsWithSetup {
                        badgePill(
                            aligns ? "Aligned" : "Counter-Trend",
                            color: aligns ? theme.positive : theme.warning,
                            fill: (aligns ? theme.positive : theme.warning).opacity(0.14)
                        )
                    }
                }
            }

            ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xs) {
                badgePill(psych.provenanceBadge, color: theme.textSecondary, fill: theme.surfaceElevated)
                ForEach(psych.behavioralBadges, id: \.self) { badge in
                    badgePill(badge, color: theme.warning, fill: theme.warning.opacity(0.14))
                }
            }

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                psychLine(label: "What Happened", text: psych.whatHappened, accent: theme.textPrimary)
                psychLine(label: "Beginner Mistake / Trap", text: psych.beginnerPsychology, accent: theme.warning)
                psychLine(label: "Institutional Play", text: psych.proPsychology, accent: theme.positive)

                if signal.category == .weakSignal && !signal.rejectionReasons.isEmpty {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text("Why Filtered Out")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.negative)
                        ForEach(signal.rejectionReasons, id: \.self) { reason in
                            Text("• \(reason)")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.top, DesignTokens.Spacing.xxs)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - Tab 2: Score (4-Pillar Breakdown + Matched Strategies)

    private var scoreSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                if let bd = signal.strengthBreakdown {
                    Text("Signal Strength · \(bd.strengthLabel)")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)

                    breakdownRow("Technical Math (ICT / Trend / HTF)", score: bd.technicalScore)
                    breakdownRow("Psychology & Positioning", score: bd.psychologyScore)
                    breakdownRow("News & Macro Catalyst", score: bd.newsMacroScore)
                    breakdownRow("Regime & Session Risk Adj.", score: bd.regimeRiskAdjustment)

                    Divider().overlay(theme.hairline)

                    HStack {
                        Text("Raw Confluence Score")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text(WinRateBadgeView.rawScoreLabel(bd.finalConfidencePercent))
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.accent)
                    }

                    if let calProb = signal.calibratedProbability {
                        let clampedCal = max(1, min(99, Int((calProb * 100.0).rounded())))
                        let sampleLabel = signal.calibrationSampleCount.map { " (n=\($0))" } ?? ""
                        HStack {
                            Text("Calibrated Win Prob.\(sampleLabel)")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textSecondary)
                            Spacer()
                            Text("\(clampedCal)%")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.accent)
                        }
                    }

                    if !bd.notes.isEmpty {
                        Text(bd.notes.joined(separator: " · "))
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    HStack {
                        Text("Raw Confluence Score")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("\(WinRateBadgeView.rawScoreLabel(signal.confidencePercent)) · \(signal.tier.displayName)")
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.accent)
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

            if let margins = signal.strengthBreakdown?.gateMargins, !margins.isEmpty {
                gateMarginsTableCard(margins: margins)
            }

            MTFAlignmentMatrixView(snapshot: mtfSnapshot, compact: false)

            if !signal.alignedStrategies.isEmpty || !signal.matchedStrategyIDs.isEmpty {
                let matchedCount = !signal.matchedStrategyIDs.isEmpty ? signal.matchedStrategyIDs.count : signal.alignedStrategies.count
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    HStack {
                        Text("Matched Strategies (\(matchedCount))")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        if !signal.alignedStrategies.isEmpty {
                            Button {
                                if reduceMotion {
                                    showStrategyWeights.toggle()
                                } else {
                                    withAnimation(DesignTokens.Motion.quick) {
                                        showStrategyWeights.toggle()
                                    }
                                }
                            } label: {
                                Text(showStrategyWeights ? "Hide Weights" : "Show Weights")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    // 44pt invisible hit targets on every interactive strategy glossary pill
                    ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xxs) {
                        if !signal.matchedStrategyIDs.isEmpty {
                            ForEach(signal.matchedStrategyIDs) { sid in
                                Button {
                                    onOpenGlossaryTerm?(sid.displayName)
                                } label: {
                                    Text(sid.displayName)
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                        .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.sm)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens glossary definition for \(sid.displayName)")
                            }
                        } else {
                            ForEach(signal.alignedStrategies) { strat in
                                let label = StrategyID.displayName(forRawKey: strat.name)
                                Button {
                                    onOpenGlossaryTerm?(label)
                                } label: {
                                    Text(label)
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textPrimary)
                                        .lineLimit(1)
                                        .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.sm)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint("Opens glossary definition for \(label)")
                            }
                        }
                    }

                    if showStrategyWeights {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            ForEach(signal.alignedStrategies) { strat in
                                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                                    Circle()
                                        .fill(theme.color(for: strat.direction))
                                        .frame(width: 6, height: 6)
                                        .padding(.top, 6)
                                        .accessibilityHidden(true)
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack {
                                            Text(StrategyID.displayName(forRawKey: strat.name))
                                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                                .foregroundStyle(theme.textPrimary)
                                            Spacer()
                                            Text("W \(String(format: "%.2f", strat.weight)) · Prior WR \(Int((strat.historicalWinRate * 100).rounded()))%")
                                                .font(DesignTokens.Typography.compactValue)
                                                .foregroundStyle(theme.textTertiary)
                                        }
                                        Text(strat.detail)
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.textSecondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                            Text("Prior WR reflects engine model priors (not live sample outcomes). See Calibration Stats for observed n & 95% Wilson CI.")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, DesignTokens.Spacing.xxs)
                        }
                        .padding(DesignTokens.Spacing.sm)
                        .background(
                            theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        )
                    }
                }
                .padding(DesignTokens.Spacing.md)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            }
        }
    }

    // MARK: - Tab 3: Context (Session, HTF, Regime, Lifecycle, Broker Offset, Macro, Delete)

    private var contextSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                Text("Market & Session Context")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)

                ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xs) {
                    badgePill(signal.killzone.displayName, color: theme.textSecondary, fill: theme.surfaceElevated)
                    badgePill("HTF \(signal.htfTimeframe.displayLabel): \(signal.htfBias.rawValue.uppercased())", color: theme.color(for: signal.htfBias), fill: theme.surfaceElevated)
                    let regimeColor = theme.color(for: signal.regime)
                    badgePill(signal.regime.badgeLabel, color: regimeColor, fill: regimeColor.opacity(0.14))

                    if let lifecycle = lifecycleBadge {
                        badgePill(lifecycle.text, color: lifecycle.color, fill: lifecycle.color.opacity(0.14))
                    }
                    if signal.marketClass == .crypto, let ofSummary = signal.orderFlowSummary {
                        OrderFlowSignPill(summary: ofSummary) {
                            onOpenOrderFlow?(ofSummary)
                        }
                    }
                    ForEach(correlationWarnings.prefix(3)) { warn in
                        badgePill(warn.badgeText, color: theme.warning, fill: theme.warning.opacity(0.14))
                    }
                    if signal.isMarketClosedSnapshot {
                        let reasonText = signal.marketClosedReason ?? "Last Bar"
                        badgePill("Market Closed · \(reasonText)", color: theme.warning, fill: theme.warning.opacity(0.14))
                    }
                }

                if let offsetInfo = brokerOffsetInfo, let onToggleBrokerAdjusted {
                    Button(action: onToggleBrokerAdjusted) {
                        let staleSuffix = offsetInfo.isStale() ? " · Stale >24h" : ""
                        let label = isBrokerAdjusted ? "Broker-Adjusted Prices\(staleSuffix)" : "Feed Prices (Tap for Broker Offset)"
                        HStack {
                            Label(label, systemImage: "arrow.left.arrow.right")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(isBrokerAdjusted ? theme.accent : theme.textSecondary)
                            Spacer()
                        }
                        .padding(.horizontal, DesignTokens.Spacing.sm)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(
                            isBrokerAdjusted ? theme.accentSubtle : theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }

                if signal.preNewsBadge != nil || signal.postNewsCatalystBadge != nil {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text("Macro Catalysts")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary)
                        if let pre = signal.preNewsBadge {
                            Text(pre)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let post = signal.postNewsCatalystBadge {
                            Text(post)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.accent)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                }

                Divider().overlay(theme.hairline)

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Closed Bar: \(TimeDisplayFormatter.formatDateTime(epochSeconds: signal.barCloseEpochSeconds, use24Hour: use24HourTime, useUTC: useUTCTimeZone))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                    Text("Generated: \(TimeDisplayFormatter.formatDateTime(epochSeconds: signal.generatedAtEpochSeconds, use24Hour: use24HourTime, useUTC: useUTCTimeZone))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

            if onDelete != nil {
                Button(role: .destructive) {
                    confirmDeleteSignal = true
                } label: {
                    Label("Delete Signal", systemImage: "trash")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.negative)
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(
                            theme.negative.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Sheet Helpers

    private var lifecycleBadge: (text: String, color: Color)? {
        guard signal.category == .strongSignal || signal.category == .trapAlert else { return nil }
        // Prioritize live automatic Journal status when present so sheet & card header never conflict
        if let journalStatus = linkedJournalStatus {
            switch journalStatus {
            case .pending: return ("Pending Fill", theme.textSecondary)
            case .live: return ("Open · Filled", theme.accent)
            case .winTrackingTP2: return ("TP1 Hit · Runner", theme.positive)
            case .winTP1: return ("TP1 Win", theme.positive)
            case .winTP2: return ("TP2 Win", theme.positive)
            case .loss: return ("SL Hit", theme.negative)
            case .expired: return ("Not Filled", theme.textTertiary)
            }
        }
        guard let rec = outcome else { return ("Pending Fill", theme.textSecondary) }
        switch rec.status {
        case .pending: return ("Pending Fill", theme.textSecondary)
        case .open: return ("Open · Filled", theme.accent)
        case .hitTP2: return ("TP2 Win", theme.positive)
        case .hitTP1: return ("TP1 Win", theme.positive)
        case .hitSL: return ("SL Hit", theme.negative)
        case .notFilled: return ("Not Filled", theme.textSecondary)
        case .invalidated: return ("Invalidated", theme.warning)
        case .expired: return ("Expired", theme.textTertiary)
        }
    }

    private func gateMarginsTableCard(margins: [GateMarginItem]) -> some View {
        let passedCount = margins.filter(\.passed).count
        let allPassed = (passedCount == margins.count)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Label("Pre-Trade Hard Gates", systemImage: "checklist")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(passedCount)/\(margins.count) Passed")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(allPassed ? theme.positive : theme.warning)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background((allPassed ? theme.positive : theme.warning).opacity(0.14), in: Capsule())
            }

            VStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(margins) { item in
                    let statusColor = item.passed ? theme.positive : theme.negative
                    let fillFraction = item.passed ? 1.0 : min(0.95, max(0.0, item.marginRatio))

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(statusColor)
                                    .accessibilityHidden(true)

                                Text(item.label)
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)

                                Spacer(minLength: DesignTokens.Spacing.xs)

                                Text("\(item.actualDisplay) / \(item.requiredDisplay)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(statusColor)
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            }

                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                HStack(spacing: DesignTokens.Spacing.xs) {
                                    Image(systemName: item.passed ? "checkmark.circle.fill" : "xmark.circle.fill")
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(statusColor)
                                        .accessibilityHidden(true)

                                    Text(item.label)
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Text("\(item.actualDisplay) / \(item.requiredDisplay)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(statusColor)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        ProgressView(value: fillFraction, total: 1.0)
                            .progressViewStyle(.linear)
                            .tint(statusColor)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                    .accessibilityElement(children: .combine)
                    .accessibilityLabel("\(item.label), \(item.passed ? "passed" : "failed"), actual \(item.actualDisplay), required \(item.requiredDisplay)")
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func breakdownRow(_ title: String, score: Double) -> some View {
        let color: Color = score > 0.05 ? theme.positive : (score < -0.05 ? theme.negative : theme.textSecondary)
        return HStack {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
            Spacer()
            Text(String(format: "%+.1f pts", score))
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
        }
    }

    private func psychLine(label: String, text: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(accent)
            Text(text)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func badgePill(_ text: String, color: Color, fill: Color) -> some View {
        Text(text)
            .font(DesignTokens.Typography.compactValue)
            .foregroundStyle(color)
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(fill, in: Capsule())
    }
}

// MARK: - Plain-English Trade Narrative Box (Strong, Trap & Weak/Filtered Cards)

public struct SignalNarrativeBox: View {
    public let narrative: SignalNarrative
    public let category: SignalCategory

    @Environment(\.designTheme) private var theme

    public init(
        narrative: SignalNarrative,
        category: SignalCategory
    ) {
        self.narrative = narrative
        self.category = category
    }

    private var accentColor: Color {
        switch category {
        case .strongSignal:
            return theme.positive
        case .trapAlert:
            return theme.warning
        case .weakSignal:
            return theme.negative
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
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Label(narrative.title, systemImage: iconName)
                .font(DesignTokens.Typography.secondary.weight(.semibold))
                .foregroundStyle(accentColor)
                .lineLimit(1)

            Text(narrative.summary)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if let hint = narrative.actionHint, !hint.isEmpty {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "arrow.turn.down.right")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(accentColor)
                        .padding(.top, 2)
                        .accessibilityHidden(true)
                    Text(hint)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }
}
