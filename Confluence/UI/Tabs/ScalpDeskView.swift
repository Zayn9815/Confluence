import SwiftUI
import SignalEngine

// MARK: - Isolated Scalp Live Price Leaf (Zero Parent Card Invalidation on Ticks)

private struct ScalpLivePriceLeafView: View {
    let symbol: String
    let marketClass: MarketClass
    let referencePrice: Double?
    let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

    var body: some View {
        let slot = livePriceService.slot(for: symbol)
        if let quote = slot.quote, quote.price.isFinite, quote.price > 0 {
            let prec = PriceFormatHelper.precision(
                for: symbol,
                marketClass: marketClass,
                referencePrice: referencePrice ?? quote.price
            )
            let isUp = referencePrice.map { quote.price >= $0 } ?? true
            let ink = slot.isTracked ? (isUp ? theme.positive : theme.negative) : theme.textTertiary

            HStack(spacing: 4) {
                Circle()
                    .fill(slot.isTracked ? (quote.isStreaming ? theme.positive : theme.accent) : theme.textTertiary)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                Text(prec.format(quote.price))
                    .font(DesignTokens.Typography.primaryValue)
                    .foregroundStyle(ink)
                    .contentTransition(.numericText())
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Live price \(prec.format(quote.price))")
        }
    }
}

// MARK: - Active-Only Scanning Radar Pulse (Zero Idle Animation Cost)

private struct ScalpActivePulseIndicator: View {
    let isActive: Bool
    let accent: Color

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseExpanded: Bool = false

    var body: some View {
        ZStack {
            if isActive && !reduceMotion {
                Circle()
                    .stroke(accent.opacity(pulseExpanded ? 0.0 : 0.65), lineWidth: 2)
                    .frame(width: pulseExpanded ? 24 : 10, height: pulseExpanded ? 24 : 10)
                    .animation(.easeOut(duration: 0.9).repeatForever(autoreverses: false), value: pulseExpanded)
            }
            Circle()
                .fill(isActive ? accent : accent.opacity(0.45))
                .frame(width: 8, height: 8)
        }
        .frame(width: 24, height: 24)
        .onAppear {
            if isActive && !reduceMotion {
                pulseExpanded = true
            }
        }
        .onChange(of: isActive) { _, active in
            pulseExpanded = active && !reduceMotion
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Scalp Feed Category Filter

private enum ScalpFeedFilter: String, CaseIterable, Identifiable {
    case actionable = "Actionable"
    case strong = "Strong"
    case traps = "Traps"
    case filtered = "Filtered"

    var id: String { rawValue }
}

// MARK: - Dedicated Aggressive Execution Scalping Desk View

/// Dedicated high-tempo Scalping Desk (`1m | 3m | 5m` entries, `5m | 15m | 30m | 1H` HTF bias,
/// Single Pair vs All Active scanner, and isolated Scalp Journal / Scalp Psychology telemetry).
///
/// Architecture guarantees:
/// - 100% isolated from Main Scanner signals, Main Journal, and Main Calibration.
/// - Adapts cleanly across all 9 Light/Dark `DesignTheme` presets using solid semantic surfaces
///   on the Content Layer (zero `.glassEffect()` on cards or rows).
/// - Respects `@Environment(\.accessibilityReduceMotion)` and runs zero continuous idle animations.
public struct ScalpDeskView: View {
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette
    public let onOpenScalpJournal: () -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedFilter: ScalpFeedFilter = .actionable
    @State private var chartSignal: TradeSignal? = nil
    @State private var quickChartAsset: AssetDescriptor? = nil
    @State private var orderFlowPayload: OrderFlowSheetPayload? = nil
    @State private var expandedSignalIDs: Set<String> = []
    @State private var scanTriggerCount: Int = 0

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

    private var effectiveHTF: Timeframe {
        Timeframe.effectiveScalpHTF(for: entryTF, configured: coordinator.settings.payload.scalpHTFTimeframe)
    }

    private var filteredSignals: [TradeSignal] {
        coordinator.scalpSignals.filter { sig in
            switch selectedFilter {
            case .actionable:
                return sig.category == .strongSignal || sig.category == .trapAlert
            case .strong:
                return sig.category == .strongSignal
            case .traps:
                return sig.category == .trapAlert
            case .filtered:
                return sig.category == .weakSignal
            }
        }
    }

    public var body: some View {
        LazyVStack(spacing: DesignTokens.Spacing.md) {
            // 1. Aggressive Execution Command Deck
            executionCommandDeck

            // 2. Isolated Scalp Telemetry & Tilt Strip (1-tap jump to Scalp Journal)
            scalpTelemetryStrip

            // 3. Error + Retry Banner
            if let err = coordinator.lastScalpScanError, !coordinator.isScalpScanning {
                scalpErrorBanner(err)
            }

            // 4. Category Filter Strip
            scalpFilterStrip

            // 5. Kinetic Scalp Signal Feed
            if coordinator.isScalpScanning && coordinator.scalpSignals.isEmpty {
                scalpScanningSkeleton
            } else if filteredSignals.isEmpty {
                scalpEmptyState
            } else {
                LazyVStack(spacing: DesignTokens.Spacing.sm) {
                    ForEach(filteredSignals) { sig in
                        scalpSignalCard(sig)
                            .id(sig.fingerprint)
                    }
                }
            }
        }
        .onAppear {
            acquireSinglePairLiveQuoteIfNeeded()
        }
        .onChange(of: coordinator.settings.payload.scalpSelectedSymbol) { _, _ in
            acquireSinglePairLiveQuoteIfNeeded()
        }
        .onChange(of: coordinator.settings.payload.scalpScanMode) { _, _ in
            acquireSinglePairLiveQuoteIfNeeded()
        }
        .onDisappear {
            coordinator.livePriceService.release(owner: "scalp_desk")
        }
        .sheet(item: $chartSignal) { sig in
            FullScreenChartSheet(signal: sig, palette: palette, coordinator: coordinator)
                .environment(\.designTheme, theme)
                .environment(\.confluencePalette, palette)
        }
        .sheet(item: $quickChartAsset) { asset in
            FullScreenChartSheet(
                asset: asset,
                timeframe: entryTF,
                initialCandles: coordinator.cachedScalpCandles(for: asset.symbol),
                palette: palette,
                coordinator: coordinator
            )
            .environment(\.designTheme, theme)
            .environment(\.confluencePalette, palette)
        }
        .sheet(item: $orderFlowPayload) { payload in
            OrderFlowInsightSheet(
                payload: payload,
                palette: palette,
                use24HourTime: coordinator.settings.payload.use24HourTime,
                useUTCTimeZone: coordinator.settings.payload.useUTCTimeZone
            )
            .environment(\.designTheme, theme)
        }
    }

    private func acquireSinglePairLiveQuoteIfNeeded() {
        if coordinator.settings.payload.scalpScanMode == .singlePair {
            coordinator.livePriceService.acquire(owner: "scalp_desk", symbols: [selectedAsset.symbol])
        } else {
            let topSymbols = Array(activeWatchlist.prefix(6).map(\.symbol))
            coordinator.livePriceService.acquire(owner: "scalp_desk", symbols: topSymbols)
        }
    }

    // MARK: - 1. Execution Command Deck

    private var executionCommandDeck: some View {
        let scanMode = coordinator.settings.payload.scalpScanMode
        let recHTF = entryTF.recommendedScalpHTF
        let isUsingRecHTF = (effectiveHTF == recHTF)
        let activeCount = coordinator.settings.activeWatchlistAssets.count

        return HStack(spacing: 0) {
            // Kinetic left execution accent bar
            LinearGradient(
                colors: [theme.accent, theme.accent.opacity(0.45)],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(width: 4)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                // Header Row: Armed Identity + Live Price / Active Pulse
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    ScalpActivePulseIndicator(isActive: coordinator.isScalpScanning, accent: theme.accent)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text("SCALP DESK")
                                .font(DesignTokens.Typography.caption.weight(.heavy))
                                .tracking(1.1)
                                .foregroundStyle(theme.accent)

                            Text("\(entryTF.displayLabel) → \(effectiveHTF.displayLabel)")
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(theme.textPrimary)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(theme.surfaceElevated, in: Capsule())
                        }

                        Text(
                            scanMode == .singlePair
                                ? "Focused single-pair execution · \(selectedAsset.symbol)"
                                : "Rapid multi-pair sweep · \(activeCount) active pairs"
                        )
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    if scanMode == .singlePair {
                        Button {
                            quickChartAsset = selectedAsset
                        } label: {
                            ScalpLivePriceLeafView(
                                symbol: selectedAsset.symbol,
                                marketClass: selectedAsset.marketClass,
                                referencePrice: coordinator.cachedScalpCandles(for: selectedAsset.symbol).last?.close,
                                livePriceService: coordinator.livePriceService
                            )
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open \(selectedAsset.symbol) \(entryTF.displayLabel) chart")
                    }
                }

                // Pair Scope Selector (Single Pair vs All Active) + Pair Picker Menu
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            ForEach(ScalpScanMode.allCases) { mode in
                                let isSelected = (scanMode == mode)
                                Button {
                                    let apply = { coordinator.settings.payload.scalpScanMode = mode }
                                    if reduceMotion { apply() } else { withAnimation(DesignTokens.Motion.standard) { apply() } }
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: mode == .singlePair ? "scope" : "square.grid.2x2")
                                            .font(DesignTokens.Typography.caption.weight(.semibold))
                                        Text(mode.displayLabel)
                                            .font(DesignTokens.Typography.caption.weight(isSelected ? .bold : .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isSelected ? theme.onAccent : theme.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.controlVisualHeight)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                                .fill(theme.accent)
                                        }
                                    }
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                        .padding(DesignTokens.Spacing.xxs)
                        .background(
                            theme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                        )
                    }

                    if scanMode == .singlePair {
                        Menu {
                            ForEach(MarketClass.allCases, id: \.self) { market in
                                let marketAssets = activeWatchlist.filter { $0.marketClass == market }
                                if !marketAssets.isEmpty {
                                    Section(market.displayName) {
                                        ForEach(marketAssets) { asset in
                                            Button {
                                                coordinator.settings.payload.scalpSelectedSymbol = asset.symbol
                                            } label: {
                                                if asset.symbol == selectedAsset.symbol {
                                                    Label("\(asset.symbol) · \(asset.displayName)", systemImage: "checkmark")
                                                } else {
                                                    Text("\(asset.symbol) · \(asset.displayName)")
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                Image(systemName: "bolt.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(theme.accent)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(selectedAsset.symbol)
                                        .font(DesignTokens.Typography.primaryLabel)
                                        .foregroundStyle(theme.textPrimary)
                                    Text("\(selectedAsset.displayName) · \(selectedAsset.marketClass.displayName)")
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.textSecondary)
                                        .lineLimit(1)
                                }
                                Spacer(minLength: DesignTokens.Spacing.xs)
                                Text("Change")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                            }
                            .padding(.horizontal, DesignTokens.Spacing.sm)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(
                                theme.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                                    .strokeBorder(theme.accent.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .accessibilityLabel("Select scalp pair, currently \(selectedAsset.symbol)")
                    }
                }

                // Scalp Entry Timeframe Bar (1m | 3m | 5m)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack {
                        Text("SCALP ENTRY")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(theme.textSecondary)
                        Spacer()
                        if entryTF == .m3 {
                            Text("1m→3m causal bar sync for FX/Gold/Stocks")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                        }
                    }

                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        ForEach(Timeframe.scalpEntryTimeframes, id: \.self) { tf in
                            let isSelected = (entryTF == tf)
                            Button {
                                let apply = { coordinator.handleScalpEntryTimeframeChanged(to: tf) }
                                if reduceMotion { apply() } else { withAnimation(DesignTokens.Motion.standard) { apply() } }
                            } label: {
                                Text(tf.displayLabel)
                                    .font(DesignTokens.Typography.primaryValue.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? theme.onAccent : theme.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.controlVisualHeight)
                                    .background {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                                .fill(theme.accent)
                                        }
                                    }
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(DesignTokens.Spacing.xxs)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                    )
                }

                // Scalp HTF Bias Bar (5m | 15m | 30m | 1H) with strict HTF > Entry + Recommended Hint
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text("SCALP HTF BIAS")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .tracking(0.6)
                            .foregroundStyle(theme.textSecondary)
                        Spacer()
                        Button {
                            let apply = { coordinator.handleScalpHTFTimeframeChanged(to: recHTF) }
                            if reduceMotion { apply() } else { withAnimation(DesignTokens.Motion.quick) { apply() } }
                        } label: {
                            Label(
                                isUsingRecHTF ? "Rec: \(entryTF.displayLabel) → \(recHTF.displayLabel)" : "Use Rec: \(recHTF.displayLabel)",
                                systemImage: isUsingRecHTF ? "checkmark.circle.fill" : "sparkles"
                            )
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(isUsingRecHTF ? theme.positive : theme.accent)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, 2)
                            .background((isUsingRecHTF ? theme.positive : theme.accent).opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(isUsingRecHTF)
                    }

                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        ForEach(Timeframe.scalpHTFTimeframes, id: \.self) { htf in
                            let isAllowed = htf.seconds > entryTF.seconds
                            let isSelected = (effectiveHTF == htf) && isAllowed
                            let isRecommended = (htf == recHTF)
                            Button {
                                guard isAllowed else { return }
                                let apply = { coordinator.handleScalpHTFTimeframeChanged(to: htf) }
                                if reduceMotion { apply() } else { withAnimation(DesignTokens.Motion.standard) { apply() } }
                            } label: {
                                HStack(spacing: 3) {
                                    Text(htf.displayLabel)
                                        .font(DesignTokens.Typography.compactValue.weight(isSelected ? .bold : .medium))
                                    if isRecommended && !isSelected && isAllowed {
                                        Circle()
                                            .fill(theme.accent)
                                            .frame(width: 4, height: 4)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .foregroundStyle(
                                    isSelected
                                        ? theme.onAccent
                                        : (isAllowed ? theme.textSecondary : theme.textTertiary.opacity(0.42))
                                )
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.controlVisualHeight)
                                .background {
                                    if isSelected {
                                        RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                                            .fill(theme.accent)
                                    }
                                }
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(!isAllowed)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(DesignTokens.Spacing.xxs)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                    )
                }

                // Dominant Primary Execution Action
                Button {
                    scanTriggerCount += 1
                    coordinator.triggerScalpScan()
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if coordinator.isScalpScanning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(theme.onAccent)
                            Text(coordinator.scalpScanProgress ?? "Scanning Scalp Tape…")
                                .font(DesignTokens.Typography.primaryLabel.monospacedDigit())
                                .lineLimit(1)
                        } else {
                            Image(systemName: "bolt.fill")
                                .font(DesignTokens.Typography.secondary.weight(.bold))
                            Text(
                                scanMode == .singlePair
                                    ? "Scan \(selectedAsset.symbol) · \(entryTF.displayLabel)"
                                    : "Scan All Active (\(activeCount)) · \(entryTF.displayLabel)"
                            )
                            .font(DesignTokens.Typography.primaryLabel.monospacedDigit())
                            .lineLimit(1)
                        }
                    }
                    .foregroundStyle(theme.onAccent)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(
                        theme.accent,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScalpScanning)
                .sensoryFeedback(.impact(flexibility: .solid), trigger: scanTriggerCount) { _, _ in
                    coordinator.settings.payload.hapticsEnabled
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card, accentBorder: theme.accent.opacity(0.32))
    }

    // MARK: - 2. Isolated Scalp Telemetry & Tilt Strip

    private var scalpTelemetryStrip: some View {
        let journal = coordinator.scalpJournalCoordinator
        let strongStat = journal.stat(for: .strongSignals)
        let totalWins = journal.sectionStats.reduce(0) { $0 + $1.wins }
        let totalLosses = journal.sectionStats.reduce(0) { $0 + $1.losses }
        let resolved = strongStat.totalResolved > 0 ? strongStat.totalResolved : (totalWins + totalLosses)
        let winPct = strongStat.totalResolved > 0
            ? strongStat.winRate * 100.0
            : (resolved > 0 ? (Double(totalWins) / Double(resolved)) * 100.0 : 0.0)
        let avgR = strongStat.averageR
        let openCount = journal.sectionStats.reduce(0) { $0 + $1.liveCount + $1.pendingCount }
        let psych = journal.scalpPsychology
        let tiltColor: Color = {
            switch psych.tiltState {
            case .calm: return theme.positive
            case .elevated: return theme.warning
            case .tiltWarning: return theme.negative
            }
        }()

        return Button(action: onOpenScalpJournal) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("SCALP WIN %")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.textTertiary)
                    Text(resolved > 0 ? String(format: "%.1f%%", winPct) : "—")
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(resolved > 0 ? (winPct >= 50 ? theme.positive : theme.negative) : theme.textSecondary)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text("AVG R")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.textTertiary)
                    Text(resolved > 0 ? String(format: "%+.2fR", avgR) : "—")
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(resolved > 0 ? (avgR >= 0 ? theme.positive : theme.negative) : theme.textSecondary)
                        .contentTransition(.numericText())
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 2) {
                    Text("ACTIVE")
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(theme.textTertiary)
                    Text("\(openCount)")
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(openCount > 0 ? theme.accent : theme.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(psych.tiltState.badgeLabel)
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(tiltColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(tiltColor.opacity(0.14), in: Capsule())
                    HStack(spacing: 2) {
                        Text("Journal")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(theme.accent)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Open isolated Scalp Journal")
    }

    // MARK: - 3. Filter Strip & States

    private var scalpFilterStrip: some View {
        let actionableCount = coordinator.scalpSignals.filter { $0.category == .strongSignal || $0.category == .trapAlert }.count
        let strongCount = coordinator.scalpSignals.filter { $0.category == .strongSignal }.count
        let trapCount = coordinator.scalpSignals.filter { $0.category == .trapAlert }.count
        let weakCount = coordinator.scalpSignals.filter { $0.category == .weakSignal }.count

        func count(for f: ScalpFeedFilter) -> Int {
            switch f {
            case .actionable: return actionableCount
            case .strong: return strongCount
            case .traps: return trapCount
            case .filtered: return weakCount
            }
        }

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(ScalpFeedFilter.allCases) { f in
                    let isSelected = (selectedFilter == f)
                    let c = count(for: f)
                    Button {
                        if reduceMotion {
                            selectedFilter = f
                        } else {
                            withAnimation(DesignTokens.Motion.quick) { selectedFilter = f }
                        }
                    } label: {
                        Text(c > 0 ? "\(f.rawValue) (\(c))" : f.rawValue)
                            .font(DesignTokens.Typography.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(isSelected ? theme.onAccent : theme.textSecondary)
                            .compactPillChrome(fill: isSelected ? theme.accent : theme.surface)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private func scalpErrorBanner(_ message: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(theme.negative)
            Text(message)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: DesignTokens.Spacing.xs)
            Button("Retry") {
                coordinator.triggerScalpScan()
            }
            .font(DesignTokens.Typography.caption.weight(.bold))
            .foregroundStyle(theme.accent)
            .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner, accentBorder: theme.negative.opacity(0.35))
    }

    private var scalpScanningSkeleton: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            ForEach(0..<2, id: \.self) { _ in
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(theme.surfaceElevated)
                        .frame(width: 160, height: 14)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(theme.surfaceElevated)
                        .frame(height: 44)
                }
                .padding(DesignTokens.Spacing.md)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                .nativeShimmer()
            }
        }
    }

    private var scalpEmptyState: some View {
        let hasAny = !coordinator.scalpSignals.isEmpty
        return VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: hasAny ? "line.3.horizontal.decrease.circle" : "bolt.horizontal.circle")
                .font(.title)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text(hasAny ? "No \(selectedFilter.rawValue) Scalp Triggers" : "Scalp Desk Armed & Ready")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)
            Text(
                hasAny
                    ? "Dead chop, wide-spread micro-stops, and low-confluence setups are automatically moved to Filtered. Switch to Filtered to inspect skipped setups."
                    : "Pick 1m, 3m, or 5m with your HTF bias and run a rapid scan. Dead choppy tape and spread-eaten stops are automatically filtered out."
            )
            .font(DesignTokens.Typography.secondary)
            .foregroundStyle(theme.textSecondary)
            .multilineTextAlignment(.center)

            if hasAny && selectedFilter != .filtered {
                Button {
                    selectedFilter = .filtered
                } label: {
                    Text("Inspect Filtered Setups")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, DesignTokens.Spacing.lg)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(theme.accent, in: Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 4. Kinetic Scalp Signal Card (Max 3 Core Data Clusters, Solid Semantic Surface)

    private func scalpSignalCard(_ sig: TradeSignal) -> some View {
        let dirColor: Color = {
            if sig.category == .trapAlert { return theme.warning }
            switch sig.direction {
            case .long: return theme.positive
            case .short: return theme.negative
            case .neutral: return theme.textSecondary
            }
        }()
        let dirIcon: String = {
            switch sig.direction {
            case .long: return "arrow.up.right"
            case .short: return "arrow.down.right"
            case .neutral: return "minus"
            }
        }()
        let isExpanded = expandedSignalIDs.contains(sig.fingerprint)
        let refPrice = sig.levels?.entryMid ?? sig.recentCandles.last?.close ?? 1.0
        let prec = PriceFormatHelper.precision(for: sig.symbol, marketClass: sig.marketClass, referencePrice: refPrice)
        let scoreInt = Int(sig.confidencePercent.rounded())

        return HStack(spacing: 0) {
            // Kinetic leading directional execution rail
            Rectangle()
                .fill(dirColor)
                .frame(width: 4)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                // Cluster 1: Identity + Direction + TF/HTF + Live Price + Score
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(sig.symbol)
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)

                            Label(sig.direction.rawValue.uppercased(), systemImage: dirIcon)
                                .font(DesignTokens.Typography.caption.weight(.heavy))
                                .foregroundStyle(dirColor)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(dirColor.opacity(0.15), in: Capsule())

                            Text("\(sig.timeframe.displayLabel)/\(sig.htfTimeframe.displayLabel)")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.textSecondary)
                        }

                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(sig.tier.displayName)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(sig.category == .strongSignal ? theme.accent : theme.textTertiary)
                            Text("·")
                                .foregroundStyle(theme.textTertiary)
                            Text("HTF \(sig.htfBias.rawValue.uppercased())")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(sig.htfBias == sig.direction ? theme.positive : theme.warning)
                        }
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    VStack(alignment: .trailing, spacing: 2) {
                        ScalpLivePriceLeafView(
                            symbol: sig.symbol,
                            marketClass: sig.marketClass,
                            referencePrice: refPrice,
                            livePriceService: coordinator.livePriceService
                        )
                        Text("SCORE \(scoreInt)")
                            .font(DesignTokens.Typography.compactValue.weight(.heavy))
                            .foregroundStyle(scoreInt >= 75 ? theme.accent : theme.textSecondary)
                            .contentTransition(.numericText())
                    }
                }

                // Cluster 2: Bold Tabular Execution Levels (Entry / Stop / TP1 / R:R)
                if let lv = sig.levels {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        levelCell("ENTRY", prec.format(lv.entryMid), theme.textPrimary)
                        levelCell("STOP", prec.format(lv.stopLoss), theme.negative)
                        levelCell("TP1", prec.format(lv.tp1), theme.positive)
                        levelCell("R:R", String(format: "1:%.2f", lv.riskRewardRatio), theme.accent)
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .background(
                        theme.surfaceElevated,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                }

                // Cluster 3: Progressive Disclosure + Fast Actions
                if isExpanded {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        if !sig.alignedStrategies.isEmpty {
                            Text("Aligned: " + sig.alignedStrategies.map(\.name).joined(separator: " · "))
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                        if !sig.rejectionReasons.isEmpty {
                            Text("Scalp Gate: " + sig.rejectionReasons.joined(separator: " · "))
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.warning)
                        }
                        Text("Feed: \(sig.dataProvider) · \(sig.killzone.displayName)")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        theme.surfaceElevated.opacity(0.65),
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    Button {
                        chartSignal = sig
                    } label: {
                        Label("Chart", systemImage: "chart.xyaxis.line")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(theme.onAccent)
                            .compactPillChrome(fill: theme.accent)
                    }
                    .buttonStyle(.plain)

                    if sig.marketClass == .crypto, let ofSummary = sig.orderFlowSummary {
                        Button {
                            let lv = sig.levels
                            orderFlowPayload = OrderFlowSheetPayload(
                                id: "scalp_\(sig.fingerprint)",
                                symbol: sig.symbol,
                                timeframe: sig.timeframe,
                                direction: sig.direction,
                                summary: ofSummary,
                                entry: lv?.entryMid,
                                stopLoss: lv?.stopLoss,
                                target1: lv?.tp1,
                                target2: (lv?.isTP2Enabled == true) ? lv?.tp2 : nil,
                                isHistoricalSnapshot: false
                            )
                        } label: {
                            Label("Flow", systemImage: "waveform.path.ecg")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .compactPillChrome(fill: theme.surfaceElevated)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Button {
                        let toggle = {
                            if isExpanded {
                                expandedSignalIDs.remove(sig.fingerprint)
                            } else {
                                expandedSignalIDs.insert(sig.fingerprint)
                            }
                        }
                        if reduceMotion { toggle() } else { withAnimation(DesignTokens.Motion.quick) { toggle() } }
                    } label: {
                        Label(isExpanded ? "Less" : "Why", systemImage: isExpanded ? "chevron.up" : "chevron.down")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textSecondary)
                            .compactPillChrome(fill: theme.surfaceElevated)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [dirColor.opacity(theme.isLight ? 0.05 : 0.09), .clear],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card, accentBorder: dirColor.opacity(0.32))
    }

    private func levelCell(_ label: String, _ value: String, _ ink: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption.weight(.bold))
                .tracking(0.4)
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.bold))
                .foregroundStyle(ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
