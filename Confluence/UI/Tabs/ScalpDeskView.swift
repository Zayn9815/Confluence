import SwiftUI
import SignalEngine

// MARK: - Dedicated Next-Candle Scalping Desk View (iOS 27 Screen Contract)

/// Isolated Next-Candle Close Predictor & Safety-Margin Entry Desk (`1m | 3m | 5m`).
///
/// Layer separation guarantees:
/// - **Control Layer (Liquid Glass):** Pair picker, `1m | 3m | 5m` segmented control, `ScalpPayoffMode`
///   menu, and compact UTC candle countdown / Feed Freshness pill wrapped in `SapphireGlassContainer`
///   with layout/padding modifiers placed strictly BEFORE `.liquidGlassControl(...)`.
/// - **Content Layer (Solid Semantic Surfaces):** `ScalpVerdictCardView`, `ScalpMarginWatcherStrip`,
///   and state cards use `contentCardSurface` — zero `.glassEffect()` and zero glass-on-glass.
/// - **Scoped Haptics:** `.sensoryFeedback(...)` fires ONLY on `ARMED PREVIEW`, `MARGIN REJECTED — EXECUTE`,
///   and `INVALIDATED`.
public struct ScalpDeskView: View {
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette
    public let onOpenScalpJournal: () -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var detailVerdict: NextCandleScalpVerdict? = nil
    @State private var clockNow: Date = Date()

    public init(
        coordinator: MarketScannerCoordinator,
        palette: ConfluencePalette,
        onOpenScalpJournal: @escaping () -> Void
    ) {
        self.coordinator = coordinator
        self.palette = palette
        self.onOpenScalpJournal = onOpenScalpJournal
    }

    private var activeWatchlist: [AssetDescriptor] {
        let active = coordinator.settings.activeWatchlistAssets
        return active.isEmpty ? WatchlistDefaults.assets : active
    }

    private var selectedAsset: AssetDescriptor {
        if let found = WatchlistDefaults.descriptor(for: coordinator.settings.payload.scalpSelectedSymbol) {
            return found
        }
        return activeWatchlist.first ?? WatchlistDefaults.assets[0]
    }

    private var entryTF: Timeframe {
        let tf = coordinator.settings.payload.scalpEntryTimeframe
        return tf.isScalpingTimeframe ? tf : .m1
    }

    private var payoffMode: ScalpPayoffMode {
        coordinator.settings.payload.scalpPayoffMode
    }

    private var liveClock: CandleClockSnapshot {
        CandleClockStateMachine.evaluate(
            timeframe: entryTF,
            serverNowEpochSeconds: clockNow.timeIntervalSince1970
        )
    }

    private var primaryVerdict: NextCandleScalpVerdict? {
        coordinator.activeScalpVerdict
            ?? coordinator.scalpVerdicts.first { $0.symbol == selectedAsset.symbol }
            ?? coordinator.scalpVerdicts.first
    }

    public var body: some View {
        LazyVStack(spacing: DesignTokens.Spacing.md) {
            // 1. Control-Layer Top Chrome (Liquid Glass inside SapphireGlassContainer)
            topControlChrome

            // 2. Primary CTA (Preserved Geometry + Inline ProgressView + Duplicate-Tap Lock)
            searchForSignalCTA

            // 3. Offline / Stale Banner (Explicit State)
            if coordinator.isScalpFeedStale || coordinator.activeScalpFeedEvaluation?.isFreshForScalp == false {
                offlineOrStaleBanner
            }

            // 4. Error + Retry Banner (Explicit State)
            if let err = coordinator.lastScalpScanError, !coordinator.isScalpScanning {
                errorRetryCard(message: err)
            }

            // 5. Hero Verdict Card or Explicit Loading / Empty State
            if coordinator.isScalpScanning && primaryVerdict == nil {
                loadingStateCard
            } else if let verdict = primaryVerdict {
                ScalpVerdictCardView(
                    verdict: verdict,
                    antiFlipGuard: coordinator.activeScalpAntiFlipGuard,
                    feedEvaluation: coordinator.activeScalpFeedEvaluation,
                    clock: liveClock,
                    livePriceService: coordinator.livePriceService,
                    onInspectDetails: { detailVerdict = verdict }
                )
            } else {
                emptyStateCard
            }

            // 6. Isolated Scalp Journal Summary Strip (1-tap jump to Dual-Mode Scalp Journal)
            scalpJournalStrip
        }
        .sheet(item: $detailVerdict) { verdict in
            ScalpDetailSheet(verdict: verdict)
        }
        .task(id: entryTF) {
            // Lightweight 1 Hz UTC candle countdown tick (zero continuous idle animations)
            while !Task.isCancelled {
                clockNow = Date()
                coordinator.refreshActiveScalpFeedEvaluation(nowEpochSeconds: clockNow.timeIntervalSince1970)
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .sensoryFeedback(trigger: coordinator.scalpHapticToken) { _, _ in
            guard coordinator.settings.payload.hapticsEnabled,
                  let event = coordinator.scalpHapticEvent else { return nil }
            switch event {
            case .armedPreview:
                return .impact(weight: .medium, intensity: 0.8)
            case .marginRejectedExecute:
                return .success
            case .invalidated:
                return .warning
            }
        }
    }

    // MARK: - 1. Control-Layer Top Chrome (Liquid Glass)

    private var topControlChrome: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    // Pair Picker Menu (>= 44pt hit area)
                    Menu {
                        ForEach(activeWatchlist, id: \.symbol) { asset in
                            Button {
                                coordinator.settings.payload.scalpSelectedSymbol = asset.symbol
                                let matched = coordinator.scalpVerdicts.first { $0.symbol == asset.symbol }
                                coordinator.applyActiveScalpVerdict(matched)
                            } label: {
                                if asset.symbol == selectedAsset.symbol {
                                    Label(asset.symbol, systemImage: "checkmark")
                                } else {
                                    Text(asset.symbol)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Text(selectedAsset.symbol)
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .liquidGlassControl(.regular, in: Capsule(), interactive: true)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Select scalping pair, currently \(selectedAsset.symbol)")

                    Spacer(minLength: DesignTokens.Spacing.xxs)

                    // ScalpPayoffMode Menu (Fixed Expiry vs Spot / CFD, >= 44pt hit area)
                    Menu {
                        ForEach(ScalpPayoffMode.allCases) { mode in
                            Button {
                                coordinator.settings.payload.scalpPayoffMode = mode
                            } label: {
                                if mode == payoffMode {
                                    Label(mode.displayLabel, systemImage: "checkmark")
                                } else {
                                    Text(mode.displayLabel)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: payoffMode == .fixedExpiry ? "timer" : "chart.line.uptrend.xyaxis")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .accessibilityHidden(true)
                            Text(payoffMode.displayLabel)
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .liquidGlassControl(.regular, in: Capsule(), interactive: true)
                        .contentShape(Rectangle())
                    }
                    .accessibilityLabel("Select payoff mode, currently \(payoffMode.displayLabel)")
                }
            }

            // 1m | 3m | 5m Segmented Control + Compact UTC Countdown & Feed Freshness Pill
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        ForEach(Timeframe.scalpEntryTimeframes, id: \.self) { tf in
                            let isSelected = (entryTF == tf)
                            Button {
                                let apply = {
                                    coordinator.handleScalpEntryTimeframeChanged(to: tf)
                                }
                                if reduceMotion {
                                    apply()
                                } else {
                                    withAnimation(DesignTokens.Motion.quick) { apply() }
                                }
                            } label: {
                                Text(tf.displayLabel)
                                    .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                    .padding(.horizontal, DesignTokens.Spacing.md)
                                    .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                                    .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(DesignTokens.Spacing.xxs)
                    .liquidGlassControl(.regular, in: Capsule(), interactive: false)

                    Spacer(minLength: DesignTokens.Spacing.xxs)

                    // UTC Candle Countdown & Feed Freshness / Static Level Only Pill
                    utcCountdownAndFeedPill
                }
            }
        }
    }

    private var utcCountdownAndFeedPill: some View {
        let secs = Int(ceil(liveClock.remainingSeconds))
        let mins = secs / 60
        let rem = secs % 60
        let timerText = String(format: "%d:%02d", mins, rem)
        let feedEval = coordinator.activeScalpFeedEvaluation
        let isStatic = (feedEval?.isStaticLevelOnly == true)
        let isStale = coordinator.isScalpFeedStale || (feedEval?.isFreshForScalp == false)
        let pillTint: Color = isStale ? theme.negative : (isStatic ? theme.warning : theme.positive)
        let badgeText = isStale ? "Stale" : (isStatic ? "Static Level Only" : liveClock.phase.displayLabel)

        return HStack(spacing: DesignTokens.Spacing.xs) {
            Circle()
                .fill(pillTint)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)
            VStack(alignment: .trailing, spacing: 1) {
                Text(timerText)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                Text(badgeText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(pillTint)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
        .liquidGlassControl(.regular, in: Capsule(), interactive: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Candle closes in \(timerText). Status: \(badgeText).")
    }

    // MARK: - 2. Primary CTA (Preserved Geometry + Inline ProgressView)

    private var searchForSignalCTA: some View {
        Button {
            coordinator.triggerScalpScan()
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                if coordinator.isScalpScanning {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "bolt.fill")
                        .font(.subheadline.weight(.bold))
                        .accessibilityHidden(true)
                }
                Text(coordinator.isScalpScanning ? "Scanning Next Candle…" : "Search for Signal")
                    .font(DesignTokens.Typography.primaryLabel)
                    .lineLimit(1)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
            .sapphireActivePill(isSelected: true, style: .sapphireGlow)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(coordinator.isScalpScanning)
        .accessibilityLabel(coordinator.isScalpScanning ? "Scanning next candle" : "Search for Signal")
    }

    // MARK: - 3. Required Screen States (Empty, Loading, Error + Retry, Offline / Stale)

    private var offlineOrStaleBanner: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: "wifi.exclamationmark")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.warning)
                .accessibilityHidden(true)
            Text("Feed stale or offline — live 1m micro-bounce triggering paused.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DesignTokens.Spacing.xs)
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner, accentBorder: theme.warning)
        .accessibilityElement(children: .combine)
    }

    private func errorRetryCard(message: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(theme.negative)
                .accessibilityHidden(true)
            Text(message)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: DesignTokens.Spacing.xs)
            Button("Retry") {
                coordinator.triggerScalpScan()
            }
            .font(DesignTokens.Typography.secondary.weight(.semibold))
            .foregroundStyle(theme.accent)
            .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner, accentBorder: theme.negative)
    }

    private var loadingStateCard: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            ProgressView()
                .tint(theme.accent)
            Text(coordinator.scalpScanProgress ?? "Evaluating next-candle structure & pullback risk…")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(DesignTokens.Spacing.xxl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private var emptyStateCard: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "scope")
                .font(.title2.weight(.semibold))
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("Ready for Next-Candle Scan")
                .font(DesignTokens.Typography.heroTitle)
                .foregroundStyle(theme.textPrimary)
            Text("Tap Search for Signal to evaluate \(selectedAsset.symbol) on \(entryTF.displayLabel) with regime vetoes, pullback risk, and 2-stage margin rejection.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(DesignTokens.Spacing.xxl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 6. Isolated Scalp Journal Summary Strip

    private var scalpJournalStrip: some View {
        let grading: ScalpJournalGradingMode = (payoffMode == .fixedExpiry) ? .pureClose : .spreadAdjusted
        let stats = coordinator.scalpJournalCoordinator.dualModeStats(for: grading)

        return Button(action: onOpenScalpJournal) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scalp Journal · \(grading.displayLabel)")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("Immediate: \(stats.immediateHitRate.displayLabel) · Margin: \(stats.marginFilledHitRate.displayLabel)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(theme.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open isolated Scalp Journal")
    }
}

// MARK: - NextCandleScalpVerdict Identifiable Conformance for Sheet Presentation

extension NextCandleScalpVerdict: Identifiable {
    public var id: String {
        "\(symbol)_\(timeframe.rawValue)_\(Int(targetBarOpenEpochSeconds))_\(verdict.rawValue)"
    }
}

// MARK: - Phase 3 Previews (IMMEDIATE, WAIT FOR MARGIN, NO TRADE & Warmup n/40 in Light & Dark Mode)

#if DEBUG
private enum ScalpPreviewFixtures {
    static let anchor: TimeInterval = 1_781_096_400

    static func sampleVerdict(
        action: ScalpActionVerdict,
        resolvedCount: Int = 14,
        wins: Int = 9,
        reason: String = "High conviction · Low pullback risk"
    ) -> NextCandleScalpVerdict {
        let clock = CandleClockStateMachine.evaluate(
            timeframe: .m1,
            serverNowEpochSeconds: anchor + 8.0,
            didReceiveBarCloseEvent: true
        )
        let spread = ScalpSpreadEstimate(
            effectiveSpreadBps: 2.8,
            effectiveSpreadPrice: 28.0,
            isSpreadEstimated: false,
            sourceDescription: "OKX Book"
        )
        let veto = ScalpRegimeVetoResult(
            isVetoed: action == .noTrade,
            reasons: action == .noTrade ? [ScalpVetoReason(code: .microChop, title: reason, detail: "CHOP(10) 64.2 · ER(10) 0.14")] : [],
            atr10: 110.0,
            atr10Bps: 11.0,
            chop10: action == .noTrade ? 64.2 : 42.0,
            efficiencyRatio10: action == .noTrade ? 0.14 : 0.58,
            dojiCountLast6: 1,
            meanAdjacentOverlapLast6: 0.35,
            medianTrueRange40: 95.0,
            medianBody40Bps: 6.2,
            spread: spread
        )
        let dir = action.direction
        return NextCandleScalpVerdict(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .m1,
            payoffMode: .fixedExpiry,
            verdict: action,
            direction: dir,
            confirmationStamp: action == .noTrade ? .lockedOut : .confirmed,
            isArmedPreview: false,
            clock: clock,
            targetBarOpenEpochSeconds: anchor,
            targetBarCloseEpochSeconds: anchor + 60.0,
            referenceOpenPrice: 100_000.0,
            immediateEntryPrice: action.isImmediate ? 100_000.0 : nil,
            marginTargetPrice: action.isWaitForMargin ? 99_965.0 : nil,
            marginBandLow: action.isWaitForMargin ? 99_955.0 : nil,
            marginBandHigh: action.isWaitForMargin ? 99_975.0 : nil,
            invalidationPrice: 99_938.0,
            deltaFromOpenPrice: action.isWaitForMargin ? -35.0 : 0.0,
            convictionScore: action == .noTrade ? 34.0 : 78.0,
            pillarAgreementPercent: action == .noTrade ? 40.0 : 82.0,
            pWick: action.isWaitForMargin ? 0.56 : 0.28,
            hitRate: ScalpHitRateSummary(resolvedCount: resolvedCount, wins: wins),
            fixedExpiryBreakevenWinRate: 0.5405,
            spread: spread,
            primaryReason: reason,
            vetoResult: veto,
            trapResult: .clear,
            features: nil,
            wickMargin: nil,
            spotProtectiveLevels: nil,
            antiFlipGuard: action.isWaitForMargin ? ScalpAntiFlipGuard(
                symbol: "BTC/USDT",
                timeframe: .m1,
                lockedDirection: .long,
                barOpenEpochSeconds: anchor,
                barOpenPrice: 100_000.0,
                atr7: 110.0,
                marginBandLow: 99_955.0,
                marginBandHigh: 99_975.0
            ) : nil
        )
    }
}

#Preview("Scalp Verdict · IMMEDIATE (Dark)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .immediateBuy, resolvedCount: 52, wins: 33)
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: nil,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color.black)
    .preferredColorScheme(.dark)
}

#Preview("Scalp Verdict · IMMEDIATE (Light)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .immediateBuy, resolvedCount: 52, wins: 33)
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: nil,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color(.systemGroupedBackground))
    .preferredColorScheme(.light)
}

#Preview("Scalp Verdict · WAIT FOR MARGIN + Warmup (Dark)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .waitForMarginBuy, resolvedCount: 14, wins: 9)
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: verdict.antiFlipGuard,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color.black)
    .preferredColorScheme(.dark)
}

#Preview("Scalp Verdict · WAIT FOR MARGIN + Warmup (Light)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .waitForMarginBuy, resolvedCount: 14, wins: 9)
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: verdict.antiFlipGuard,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color(.systemGroupedBackground))
    .preferredColorScheme(.light)
}

#Preview("Scalp Verdict · NO TRADE (Dark)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .noTrade, resolvedCount: 8, wins: 5, reason: "Micro-Chop")
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: nil,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color.black)
    .preferredColorScheme(.dark)
}

#Preview("Scalp Verdict · NO TRADE (Light)") {
    let verdict = ScalpPreviewFixtures.sampleVerdict(action: .noTrade, resolvedCount: 8, wins: 5, reason: "Micro-Chop")
    ScalpVerdictCardView(
        verdict: verdict,
        antiFlipGuard: nil,
        feedEvaluation: nil,
        clock: verdict.clock,
        livePriceService: LivePriceService(),
        onInspectDetails: {}
    )
    .padding()
    .background(Color(.systemGroupedBackground))
    .preferredColorScheme(.light)
}
#endif
