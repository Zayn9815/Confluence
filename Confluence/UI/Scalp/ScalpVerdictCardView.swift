import SwiftUI
import UIKit
import SignalEngine

// MARK: - Hero Verdict Card (Strict 3-Focal-Point Cap for 3-Second Scanability on 390pt iPhone 12)

/// Solid-surface Content-Layer hero card (`contentCardSurface`, zero `.glassEffect` / zero glass-on-glass).
/// Enforces the 3-focal-point Screen Contract:
/// 1. Verdict + SF Symbol + `ARMED PREVIEW` / `CONFIRMED` stamp
/// 2. Primary Actionable Number (Margin Target + delta + `>= 44x44pt` 1-Tap Copy, or Immediate entry, or concise `NO TRADE` veto reason)
/// 3. Live 2-Stage `ScalpMarginWatcherStrip` with isolated `LivePriceService.slot(for:)` leaf
///
/// Secondary details (conviction, walk-forward hit rate / Warmup, invalidation, spread, 4-cluster breakdown,
/// micro-regime, optional Spot/CFD SL/TP) are deferred to `ScalpDetailSheet`.
public struct ScalpVerdictCardView: View {
    public let verdict: NextCandleScalpVerdict
    public let antiFlipGuard: ScalpAntiFlipGuard?
    public let feedEvaluation: ScalpLiveFeedEvaluation?
    public let clock: CandleClockSnapshot
    public let livePriceService: LivePriceService
    public let onInspectDetails: () -> Void

    @Environment(\.designTheme) private var theme
    @State private var didCopyPrice: Bool = false

    public init(
        verdict: NextCandleScalpVerdict,
        antiFlipGuard: ScalpAntiFlipGuard?,
        feedEvaluation: ScalpLiveFeedEvaluation?,
        clock: CandleClockSnapshot,
        livePriceService: LivePriceService,
        onInspectDetails: @escaping () -> Void
    ) {
        self.verdict = verdict
        self.antiFlipGuard = antiFlipGuard
        self.feedEvaluation = feedEvaluation
        self.clock = clock
        self.livePriceService = livePriceService
        self.onInspectDetails = onInspectDetails
    }

    private var precision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: verdict.symbol,
            marketClass: verdict.marketClass,
            referencePrice: verdict.referenceOpenPrice > 0 ? verdict.referenceOpenPrice : nil
        )
    }

    private var verdictVisual: (symbolName: String, tint: Color, title: String) {
        switch verdict.verdict {
        case .immediateBuy:
            return ("arrow.up.right", theme.positive, "IMMEDIATE BUY")
        case .immediateSell:
            return ("arrow.down.right", theme.negative, "IMMEDIATE SELL")
        case .waitForMarginBuy:
            return ("clock.badge.exclamationmark", theme.positive, "WAIT FOR MARGIN · BUY")
        case .waitForMarginSell:
            return ("clock.badge.exclamationmark", theme.negative, "WAIT FOR MARGIN · SELL")
        case .noTrade:
            return ("nosign", theme.textSecondary, "NO TRADE")
        }
    }

    private var primaryActionablePrice: Double? {
        if verdict.verdict.isWaitForMargin {
            return verdict.marginTargetPrice
        }
        if verdict.verdict.isImmediate {
            return verdict.immediateEntryPrice ?? verdict.referenceOpenPrice
        }
        return nil
    }

    private var stampBadgeText: String {
        if verdict.isArmedPreview {
            return "ARMED PREVIEW"
        }
        return verdict.confirmationStamp.rawValue
    }

    private var stampTint: Color {
        if verdict.isArmedPreview { return theme.warning }
        switch verdict.confirmationStamp {
        case .confirmed, .liveWindow: return theme.accent
        case .aborted: return theme.negative
        case .armedPreview: return theme.warning
        case .lockedOut: return theme.textTertiary
        }
    }

    public var body: some View {
        let visual = verdictVisual

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            // FOCAL POINT 1: Verdict + SF Symbol + ARMED PREVIEW / CONFIRMED tag
            HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                Image(systemName: visual.symbolName)
                    .font(.headline.weight(.bold))
                    .foregroundStyle(visual.tint)
                    .frame(width: 28, height: 28)
                    .background(visual.tint.opacity(0.16), in: RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(visual.title)
                        .font(DesignTokens.Typography.heroTitle)
                        .foregroundStyle(visual.tint)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text("\(verdict.symbol) · \(verdict.timeframe.displayLabel) · \(verdict.payoffMode.displayLabel)")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: DesignTokens.Spacing.xs)

                Text(stampBadgeText)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(stampTint)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(stampTint.opacity(0.16), in: Capsule())
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)

            // FOCAL POINT 2: Primary Actionable Number + 1-Tap Copy (or concise NO TRADE veto reason)
            if let price = primaryActionablePrice, price.isFinite, price > 0 {
                let formattedPrice = precision.format(price)
                HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        Text(verdict.verdict.isWaitForMargin ? "MARGIN TARGET" : "IMMEDIATE ENTRY")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textTertiary)
                        Text(formattedPrice)
                            .font(.title.weight(.bold).monospacedDigit())
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        if let delta = verdict.deltaFromOpenPrice, verdict.verdict.isWaitForMargin, delta.isFinite {
                            let sign = delta >= 0 ? "+" : "-"
                            Text("\(sign)\(precision.format(abs(delta))) vs open")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .monospacedDigit()
                        } else if verdict.payoffMode == .fixedExpiry {
                            Text(String(format: "Close %@ entry · BE %.1f%%", verdict.direction == .long ? ">" : "<", verdict.fixedExpiryBreakevenWinRate * 100.0))
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .monospacedDigit()
                        }
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Button {
                        UIPasteboard.general.string = formattedPrice
                        didCopyPrice = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            didCopyPrice = false
                        }
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: didCopyPrice ? "checkmark" : "doc.on.doc")
                                .font(.caption.weight(.semibold))
                            Text(didCopyPrice ? "Copied" : "Copy")
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                        }
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                .strokeBorder(theme.hairline, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy target price \(formattedPrice)")
                }
            } else {
                // Transparent NO TRADE veto reason (never hidden inside a Filtered tab)
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "shield.lefthalf.filled")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(theme.warning)
                        .accessibilityHidden(true)
                    Text(verdict.primaryReason)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(DesignTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
                .accessibilityElement(children: .combine)
            }

            // FOCAL POINT 3: Live 2-Stage Margin Watcher Strip (shown on actionable setups)
            if verdict.verdict.isActionable {
                ScalpMarginWatcherStrip(
                    verdict: verdict,
                    antiFlipGuard: antiFlipGuard,
                    feedEvaluation: feedEvaluation,
                    clock: clock,
                    livePriceService: livePriceService
                )
            }

            // Deferred details sheet trigger (>= 44pt height)
            Button(action: onInspectDetails) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(verdict.hitRate.displayLabel)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                    Spacer()
                    Text("Engine Breakdown")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.accent)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Inspect scalp engine breakdown and metrics")
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(
            elevated: false,
            cornerRadius: DesignTokens.Radius.card,
            accentBorder: verdict.verdict.isActionable ? visual.tint : nil
        )
    }
}
