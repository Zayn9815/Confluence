import SwiftUI
import SignalEngine

// MARK: - Isolated Live Price Leaf (Zero Parent Card Invalidation on Ticks)

/// Reads ONLY `livePriceService.slot(for: symbol)` so live price ticks never redraw parent verdict cards.
public struct ScalpIsolatedPriceLeafView: View {
    public let symbol: String
    public let marketClass: MarketClass
    public let referencePrice: Double?
    public let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

    public init(
        symbol: String,
        marketClass: MarketClass,
        referencePrice: Double?,
        livePriceService: LivePriceService
    ) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.referencePrice = referencePrice
        self.livePriceService = livePriceService
    }

    public var body: some View {
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            let prec = ChartPricePrecision.resolve(
                symbol: symbol,
                marketClass: marketClass,
                referencePrice: referencePrice ?? quote.price
            )
            let isUp = referencePrice.map { quote.price >= $0 } ?? true
            let ink = slot.isTracked ? (isUp ? theme.positive : theme.negative) : theme.textTertiary

            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: quote.isStreaming ? "dot.radiowaves.left.and.right" : "clock")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(slot.isTracked ? (quote.isStreaming ? theme.positive : theme.accent) : theme.textTertiary)
                    .accessibilityHidden(true)
                Text(prec.format(quote.price))
                    .font(DesignTokens.Typography.primaryValue)
                    .foregroundStyle(ink)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Live price \(prec.format(quote.price))")
        } else {
            Text("Awaiting tick")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
        }
    }
}

// MARK: - Live 2-Stage Margin Watcher Strip (Content-Layer Inset Surface — Zero Glass-on-Glass)

public struct ScalpMarginWatcherStrip: View {
    public let verdict: NextCandleScalpVerdict
    public let antiFlipGuard: ScalpAntiFlipGuard?
    public let feedEvaluation: ScalpLiveFeedEvaluation?
    public let clock: CandleClockSnapshot
    public let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

    public init(
        verdict: NextCandleScalpVerdict,
        antiFlipGuard: ScalpAntiFlipGuard?,
        feedEvaluation: ScalpLiveFeedEvaluation?,
        clock: CandleClockSnapshot,
        livePriceService: LivePriceService
    ) {
        self.verdict = verdict
        self.antiFlipGuard = antiFlipGuard
        self.feedEvaluation = feedEvaluation
        self.clock = clock
        self.livePriceService = livePriceService
    }

    private var isStaticOnly1m: Bool {
        verdict.timeframe == .m1 && (feedEvaluation?.isStaticLevelOnly == true)
    }

    private var statusInfo: (icon: String, label: String, tint: Color) {
        if isStaticOnly1m {
            return ("pause.circle.fill", "Static Level Only · Try 3m/5m", theme.warning)
        }
        if verdict.verdict.isImmediate {
            let icon = verdict.direction == .long ? "arrow.up.right.circle.fill" : "arrow.down.right.circle.fill"
            let tint = verdict.direction == .long ? theme.positive : theme.negative
            return (icon, verdict.isArmedPreview ? "Armed for :00 Open" : "Immediate Window Active", tint)
        }
        guard let state = antiFlipGuard?.state else {
            return ("clock.badge.exclamationmark", verdict.isArmedPreview ? "Preview Armed · Waiting for :00" : "Waiting for Margin", theme.accent)
        }
        switch state {
        case .waitingForZone:
            return ("scope", "Waiting for Margin Band", theme.accent)
        case .inMarginZone:
            return ("waveform.path.ecg", "In Margin Zone · Hold for Bounce", theme.warning)
        case .marginRejectedTrigger:
            let tint = verdict.direction == .long ? theme.positive : theme.negative
            return ("checkmark.seal.fill", "Margin Rejected · EXECUTE", tint)
        case .invalidatedTooDeep:
            return ("xmark.octagon.fill", "Invalidated · Too Deep", theme.negative)
        case .missedRunaway:
            return ("arrow.up.forward.app", "Missed · Runaway", theme.textSecondary)
        case .missedCutoff:
            return ("timer", "Missed · Cutoff Reached", theme.textSecondary)
        }
    }

    private var cutoffProgress: Double {
        if verdict.isArmedPreview { return 0.0 }
        return min(1.0, max(0.0, clock.cutoffProgress))
    }

    public var body: some View {
        let info = statusInfo
        let cutoffSecs = Int(clock.cutoffSeconds.rounded())
        let elapsedSecs = Int(min(clock.elapsedSeconds, clock.cutoffSeconds).rounded())

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: info.icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(info.tint)
                    .accessibilityHidden(true)

                Text(info.label)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(info.tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                Spacer(minLength: DesignTokens.Spacing.xs)

                ScalpIsolatedPriceLeafView(
                    symbol: verdict.symbol,
                    marketClass: verdict.marketClass,
                    referencePrice: verdict.referenceOpenPrice,
                    livePriceService: livePriceService
                )
            }

            // Cutoff progress bar
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                ProgressView(value: cutoffProgress, total: 1.0)
                    .tint(info.tint)
                    .accessibilityHidden(true)

                HStack {
                    Text(verdict.isArmedPreview ? "Arms at :00 UTC" : "Cutoff \(elapsedSecs)s / \(cutoffSecs)s")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                    Spacer()
                    Text("\(Int(ceil(clock.remainingSeconds)))s to close")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                        .monospacedDigit()
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(info.label). Cutoff \(elapsedSecs) of \(cutoffSecs) seconds.")
    }
}
