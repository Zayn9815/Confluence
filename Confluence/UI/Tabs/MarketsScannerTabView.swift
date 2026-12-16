import SwiftUI
import SignalEngine

// MARK: - Isolated Watchlist Instrument Row (Zero Parent Redraws on Live Ticks)

private struct MarketsWatchlistRowLeaf: View {
    let asset: AssetDescriptor
    let cachedCandles: [Candle]
    let livePriceService: LivePriceService
    let isSelected: Bool
    let isMarketEnabled: Bool
    let onOpenChart: () -> Void
    let onToggleWatchlist: () -> Void

    @Environment(\.designTheme) private var theme

    var body: some View {
        let liveQuote = livePriceService.slot(for: asset.symbol).quote
        let price = liveQuote?.price ?? cachedCandles.last?.close
        let changePct: Double? = {
            if let qPct = liveQuote?.changePercent, qPct.isFinite {
                return qPct
            }
            guard let p = price, p.isFinite, p > 0, let lastBar = cachedCandles.last else { return nil }
            let targetEpoch = lastBar.closeTimeEpochSeconds - 86_400.0
            let anchorBar = cachedCandles.first(where: { $0.closeTimeEpochSeconds >= targetEpoch }) ?? cachedCandles.first
            guard let anchor = anchorBar?.open, anchor.isFinite, anchor > 0 else { return nil }
            let pct = ((p - anchor) / anchor) * 100.0
            return pct.isFinite ? pct : nil
        }()
        let priceText: String = {
            guard let p = price else { return "—" }
            let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: p)
            return prec.format(p)
        }()

        HStack(spacing: DesignTokens.Spacing.sm) {
            // Data Points 1 & 2: Instrument Identity + Live Price / % Change
            Button(action: onOpenChart) {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(asset.symbol)
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(isMarketEnabled ? theme.textPrimary : theme.textTertiary)
                            .lineLimit(1)
                        Text(asset.displayName)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(priceText)
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        if let pct = changePct {
                            let isUp = pct >= 0
                            Text(String(format: "%+.2f%%", pct))
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(isUp ? theme.positive : theme.negative)
                                .lineLimit(1)
                        } else {
                            Text("—")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textTertiary)
                        }
                    }
                }
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(asset.symbol), \(asset.displayName), price \(priceText)")
            .accessibilityHint("Opens interactive chart")
            .accessibilityIdentifier("markets.watchlist.row.\(asset.symbol)")

            // Data Point 3: Watchlist Toggle (44x44pt hit target)
            Button(action: onToggleWatchlist) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? theme.positive : theme.textTertiary)
                    .minimumHitTarget()
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isSelected ? "Remove \(asset.symbol) from watchlist" : "Add \(asset.symbol) to watchlist")
            .accessibilityAddTraits(isSelected ? .isSelected : [])
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
    }
}

// MARK: - Markets & Scanner Tab View (iOS 27 Native Liquid Glass Chrome + Solid Semantic Content)

public struct MarketsScannerTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMarketFilter: MarketClass? = nil // nil == All
    @State private var searchQuery: String = ""
    @State private var selectedTrap: BehavioralTrap?
    @State private var pendingChartAsset: AssetDescriptor?
    @State private var chartAsset: AssetDescriptor?

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var visibleMarkets: [MarketClass] {
        if let filter = selectedMarketFilter {
            return [filter]
        }
        return MarketClass.allCases
    }

    private struct MarketWatchlistGroup: Identifiable {
        var id: MarketClass { market }
        let market: MarketClass
        let assets: [AssetDescriptor]
    }

    private func computeGroupedWatchlist() -> [MarketWatchlistGroup] {
        let q = trimmedQuery.lowercased()
        let qCompact = q.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "-", with: "")
        return visibleMarkets.compactMap { market in
            let matching = WatchlistDefaults.assets.filter { asset in
                guard asset.marketClass == market else { return false }
                guard !q.isEmpty else { return true }
                return asset.symbol.lowercased().contains(q)
                    || asset.displayName.lowercased().contains(q)
                    || asset.symbol.lowercased().replacingOccurrences(of: "/", with: "").contains(qCompact)
                    || asset.marketClass.displayName.lowercased().contains(q)
            }
            return matching.isEmpty ? nil : MarketWatchlistGroup(market: market, assets: matching)
        }
    }

    private func handleHTFTimeframeChanged(to newHTF: Timeframe) {
        let entryTF = coordinator.settings.payload.entryTimeframe
        let safeHTF = AppSettingsStore.effectiveHTFTimeframe(for: entryTF, configured: newHTF)
        guard coordinator.settings.payload.htfTimeframe != safeHTF else { return }
        coordinator.settings.payload.htfTimeframe = safeHTF
        if !coordinator.isScanning {
            coordinator.handleEntryTimeframeChanged(to: entryTF)
        }
    }

    private func scanProgressColor(for status: String) -> Color {
        let lower = status.lowercased()
        if lower.contains("error") || lower.contains("fail") {
            return theme.negative
        }
        if lower.contains("skip") || lower.contains("empty") || lower.contains("stale")
            || lower.contains("offline") || lower.contains("warn") || lower.contains("paused") {
            return theme.warning
        }
        if lower.contains("scanning") || lower.contains("...") {
            return theme.accent
        }
        return theme.positive
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: DesignTokens.Spacing.md) {
                    // 1. Live Session/Killzone + Scanner Control + Compact Inline Feed Health Strip
                    VStack(spacing: DesignTokens.Spacing.xs) {
                        SessionStatusStripView(
                            isScanning: coordinator.isScanning,
                            completedAssets: coordinator.scanProgressCompletedCount,
                            totalAssets: coordinator.scanProgressTotalCount,
                            currentSymbol: coordinator.scanProgressCurrentSymbol,
                            useUTCTimeZone: coordinator.settings.payload.useUTCTimeZone
                        )

                        scannerControlCard

                        inlineFeedHealthStrip
                    }

                    // 2. Scan Error + Retry State
                    if let err = coordinator.lastScanError, !coordinator.isScanning {
                        scanErrorCard(message: err)
                    }

                    // 3. Behavioral Traps Summary Card (Progressive Disclosure Sheet)
                    behavioralTrapsCard

                    // 4. Multi-Market Watchlist Section (Filter Chips + Searchable Rows)
                    watchlistSection
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.top, DesignTokens.Spacing.xs)
                .padding(.bottom, DesignTokens.Spacing.lg)
            }
            .themedCanvasBackground()
            .refreshable {
                await coordinator.scanAllMarkets()
            }
            .navigationTitle("Markets")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search instruments (BTC, XAU, EUR/USD)"
            )
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await coordinator.scanAllMarkets() }
                    } label: {
                        if coordinator.isScanning {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .disabled(coordinator.isScanning)
                    .accessibilityLabel(coordinator.isScanning ? "Scanning markets" : "Scan live markets")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    NotificationBellButton(
                        unreadCount: coordinator.unreadNotificationCount
                    ) {
                        coordinator.isNotificationInboxPresented = true
                    }
                }
            }
            .sheet(
                item: $selectedTrap,
                onDismiss: {
                    if let asset = pendingChartAsset {
                        pendingChartAsset = nil
                        chartAsset = asset
                    }
                }
            ) { trap in
                TrapDetailSheet(
                    trap: trap,
                    onOpenChart: {
                        if let desc = WatchlistDefaults.descriptor(for: trap.symbol) {
                            pendingChartAsset = desc
                        }
                        selectedTrap = nil
                    }
                )
                .environment(\.designTheme, theme)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            }
            .sheet(item: $chartAsset) { asset in
                FullScreenChartSheet(
                    asset: asset,
                    timeframe: coordinator.settings.payload.entryTimeframe,
                    initialCandles: coordinator.cachedCandles(for: asset.symbol),
                    coordinator: coordinator
                )
                .environment(\.designTheme, theme)
            }
        }
    }

    // MARK: - 1. Scanner Control Card

    private var scannerControlCard: some View {
        let activeCount = coordinator.settings.activeWatchlistAssets.count
        let entryTF = coordinator.settings.payload.entryTimeframe
        let effectiveHTF = AppSettingsStore.effectiveHTFTimeframe(
            for: entryTF,
            configured: coordinator.settings.payload.htfTimeframe
        )
        let isH4Disabled = entryTF.seconds >= Timeframe.h4.seconds

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Multi-Market Scanner")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text("\(activeCount) active · HTF \(effectiveHTF.displayLabel) / Entry \(entryTF.displayLabel)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }

                Spacer(minLength: DesignTokens.Spacing.xs)

                Button {
                    Task { await coordinator.scanAllMarkets() }
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if coordinator.isScanning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(theme.onAccent)
                        } else {
                            Image(systemName: "dot.radiowaves.left.and.right")
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                        }
                        Text(coordinator.isScanning ? "Scanning" : "Scan Now")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.onAccent)
                    .frame(minWidth: 96)
                    .compactPillChrome(fill: theme.accent)
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScanning || activeCount == 0)
            }

            // HTF Bias Selector (strictly enforces HTF > Entry; disables 4H when Entry >= 4H)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack {
                    Text("Higher-Timeframe Bias")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    if isH4Disabled {
                        Text("Effective HTF: 1D")
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach([Timeframe.h4, Timeframe.d1], id: \.self) { htfOption in
                        let isDisabledOption = (htfOption == .h4 && isH4Disabled)
                        let isSelected = (effectiveHTF == htfOption)
                        Button {
                            handleHTFTimeframeChanged(to: htfOption)
                        } label: {
                            Text(htfOption.displayLabel)
                                .font(DesignTokens.Typography.compactValue.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(
                                    isSelected
                                        ? theme.onAccent
                                        : (isDisabledOption ? theme.textTertiary : theme.textSecondary)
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
                        .disabled(isDisabledOption)
                        .opacity(isDisabledOption ? 0.45 : 1.0)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .accessibilityHint(isDisabledOption ? "Unavailable when entry timeframe is 4H or 1D" : "Sets higher-timeframe bias to \(htfOption.displayLabel)")
                    }
                }
                .padding(DesignTokens.Spacing.xxs)
                .background(
                    theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                )

                if isH4Disabled {
                    Text("4H bias is unavailable on \(entryTF.displayLabel) entries — Confluence locks HTF bias to 1D.")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                }
            }

            // Entry Timeframe Selector (32pt visible · 44pt invisible hit target)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("Entry Timeframe")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(Timeframe.allCases, id: \.self) { tf in
                        let isSelected = (entryTF == tf)
                        Button {
                            guard entryTF != tf else { return }
                            coordinator.handleEntryTimeframeChanged(to: tf)
                        } label: {
                            Text(tf.displayLabel)
                                .font(DesignTokens.Typography.compactValue.weight(isSelected ? .semibold : .medium))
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

            // Loading / Per-Market Scan Progress
            if coordinator.isScanning || !coordinator.scanProgressByMarket.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    if coordinator.isScanning && coordinator.scanProgressByMarket.isEmpty {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Evaluating closed candles across active markets…")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textSecondary)
                        }
                    } else {
                        ForEach(MarketClass.allCases, id: \.self) { m in
                            if let status = coordinator.scanProgressByMarket[m] {
                                HStack {
                                    Text(m.displayName)
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(theme.textSecondary)
                                    Spacer()
                                    Text(status)
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(scanProgressColor(for: status))
                                }
                            }
                        }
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

            // Background Refresh Toggle
            Toggle(isOn: Binding(
                get: { coordinator.settings.payload.backgroundRefreshEnabled },
                set: { newVal in
                    coordinator.settings.payload.backgroundRefreshEnabled = newVal
                    coordinator.scheduleNextBackgroundRefresh()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Background App Refresh")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                    Text("Uses iOS BGAppRefreshTask with zero persistent WebSockets.")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }
            .tint(theme.accent)
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 1b. Compact Inline Feed Health Strip (<= 44pt Height, Zero Glass)

    private var inlineFeedHealthStrip: some View {
        let liveFeedsEnabled = (coordinator.settings.payload.cryptoLiveFeedMode != .off)
            || (coordinator.settings.payload.tradFiLiveFeedMode != .off)
        let wsActiveCount = coordinator.livePriceService.activeSymbols.count
        let ofEnabled = coordinator.settings.payload.isOrderFlowEnabled
        let ofStreaming = coordinator.liveOrderFlowService.isStreaming

        return HStack(spacing: DesignTokens.Spacing.xs) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    feedStatusPill(
                        label: liveFeedsEnabled ? "WS \(wsActiveCount)/8" : "WS Off",
                        icon: liveFeedsEnabled ? "antenna.radiowaves.left.and.right" : "antenna.radiowaves.left.and.right.slash",
                        color: liveFeedsEnabled ? (wsActiveCount > 0 ? theme.positive : theme.accent) : theme.textTertiary
                    )

                    feedStatusPill(
                        label: !ofEnabled
                            ? "OF Off"
                            : (ofStreaming ? "OF \(coordinator.liveOrderFlowService.activeVenue ?? "Live")" : "OF Ready"),
                        icon: "waveform.path.ecg",
                        color: !ofEnabled ? theme.textTertiary : (ofStreaming ? theme.positive : theme.accent)
                    )

                    if coordinator.feedHealthResults.isEmpty {
                        feedStatusPill(
                            label: "Feeds · Probe",
                            icon: "heart.text.square",
                            color: theme.textSecondary
                        )
                    } else {
                        ForEach(coordinator.feedHealthResults) { entry in
                            let msLabel = entry.latencyMs.isFinite && entry.latencyMs > 0
                                ? " \(Int(entry.latencyMs.rounded()))ms"
                                : ""
                            feedStatusPill(
                                label: "\(compactFeedProviderLabel(entry.name))\(msLabel)",
                                icon: entry.healthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                color: entry.healthy ? theme.positive : theme.negative
                            )
                        }
                    }
                }
            }

            Button {
                Task { await coordinator.runFeedHealthCheck() }
            } label: {
                Group {
                    if coordinator.isCheckingHealth {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    }
                }
                .minimumHitTarget()
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isCheckingHealth)
            .accessibilityLabel(coordinator.isCheckingHealth ? "Checking feed health" : "Refresh feed health")
        }
        .padding(.leading, DesignTokens.Spacing.sm)
        .padding(.trailing, DesignTokens.Spacing.xxs)
        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    private func feedStatusPill(label: String, icon: String, color: Color) -> some View {
        Label(label, systemImage: icon)
            .font(DesignTokens.Typography.compactValue.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func compactFeedProviderLabel(_ raw: String) -> String {
        let trimmed = raw
            .replacingOccurrences(of: "OHLCV · ", with: "")
            .replacingOccurrences(of: "Economic Calendar", with: "Calendar")
            .replacingOccurrences(of: "Breaking News & Sentiment", with: "News")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count <= 16 { return trimmed }
        return String(trimmed.prefix(15)) + "…"
    }

    // MARK: - 2. Scan Error Banner

    private func scanErrorCard(message: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.negative)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Last Scan Failed")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                Text(message)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: DesignTokens.Spacing.xs)

            Button {
                Task { await coordinator.scanAllMarkets() }
            } label: {
                Text("Retry Scan")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(DesignTokens.Spacing.sm)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    // MARK: - 3. Behavioral Traps Summary Card (<= 3 Data Points per Row + Sheet Detail)

    private var behavioralTrapsCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                if coordinator.activeTraps.isEmpty {
                    Label("Behavioral Traps Clear (0)", systemImage: "checkmark.shield.fill")
                        .font(DesignTokens.Typography.primaryLabel.monospacedDigit())
                        .foregroundStyle(theme.positive)
                } else {
                    Label("Active Traps (\(coordinator.activeTraps.count))", systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.primaryLabel.monospacedDigit())
                        .foregroundStyle(theme.warning)
                }
                Spacer()
            }

            if coordinator.activeTraps.isEmpty {
                Text("No active Trigger, Active, or Returned traps on the latest closed scan.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
            } else {
                VStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(coordinator.activeTraps) { trap in
                        Button {
                            selectedTrap = trap
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                // Data Point 1: Symbol
                                Text(trap.symbol)
                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)

                                // Data Point 2: Trap Direction
                                Text(trap.direction.rawValue)
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.warning)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, DesignTokens.Spacing.xxs)
                                    .background(theme.warning.opacity(0.14), in: Capsule())

                                Spacer(minLength: DesignTokens.Spacing.xs)

                                // Data Point 3: Lifecycle State
                                Text(trap.state.rawValue.uppercased())
                                    .font(DesignTokens.Typography.compactValue)
                                    .foregroundStyle(theme.textSecondary)

                                Image(systemName: "chevron.right")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textTertiary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, DesignTokens.Spacing.sm)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(
                                theme.surfaceElevated,
                                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityLabel("\(trap.symbol), \(trap.direction.rawValue), \(trap.state.rawValue)")
                        .accessibilityHint("Shows trap breakdown")
                    }
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 4. Watchlist Instruments Section (Single-Pass Grouping + Flattened LazyVStack)

    private var watchlistSection: some View {
        let grouped = computeGroupedWatchlist()
        let selectedSymbols = coordinator.settings.payload.watchlistSymbols
        let enabledMarkets = coordinator.settings.payload.enabledMarkets

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                Text("Watchlist Instruments")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(selectedSymbols.count) selected")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
            }

            // Market Class Filter Chips (44pt targets)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    marketFilterChip(title: "All", isActive: selectedMarketFilter == nil) {
                        selectMarketFilter(nil)
                    }
                    ForEach(MarketClass.allCases, id: \.self) { market in
                        marketFilterChip(
                            title: market.displayName,
                            isActive: selectedMarketFilter == market
                        ) {
                            selectMarketFilter(market)
                        }
                    }
                }
            }

            if grouped.isEmpty {
                VStack(spacing: DesignTokens.Spacing.sm) {
                    Image(systemName: "magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                    Text("No Matching Instruments")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text("Try searching by ticker (BTC, XAU, EUR/USD) or clear your filter.")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                    Button {
                        searchQuery = ""
                        selectedMarketFilter = nil
                    } label: {
                        Text("Clear Filters")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.onAccent)
                            .padding(.horizontal, DesignTokens.Spacing.lg)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(DesignTokens.Spacing.lg)
                .frame(maxWidth: .infinity)
                .background(
                    theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                )
            } else {
                LazyVStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    ForEach(grouped) { group in
                        let marketEnabled = enabledMarkets.contains(group.market)
                        Section {
                            ForEach(group.assets) { asset in
                                let isSelected = selectedSymbols.contains(asset.symbol)
                                MarketsWatchlistRowLeaf(
                                    asset: asset,
                                    cachedCandles: coordinator.cachedCandles(for: asset.symbol),
                                    livePriceService: coordinator.livePriceService,
                                    isSelected: isSelected,
                                    isMarketEnabled: marketEnabled,
                                    onOpenChart: {
                                        chartAsset = asset
                                    },
                                    onToggleWatchlist: {
                                        coordinator.settings.toggleWatchlistSymbol(asset.symbol)
                                    }
                                )
                            }
                        } header: {
                            HStack {
                                Text(group.market.displayName)
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                Spacer()
                                if !marketEnabled {
                                    Text("Market Disabled")
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.textTertiary)
                                }
                            }
                            .padding(.top, DesignTokens.Spacing.xs)
                        }
                    }
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func selectMarketFilter(_ market: MarketClass?) {
        if reduceMotion {
            selectedMarketFilter = market
        } else {
            withAnimation(DesignTokens.Motion.quick) {
                selectedMarketFilter = market
            }
        }
    }

    private func marketFilterChip(title: String, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(isActive ? theme.onAccent : theme.textSecondary)
                .lineLimit(1)
                .compactPillChrome(fill: isActive ? theme.accent : theme.surfaceElevated)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Progressive Disclosure Trap Detail Sheet

private struct TrapDetailSheet: View {
    let trap: BehavioralTrap
    let onOpenChart: () -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let resolvedMarketClass = WatchlistDefaults.descriptor(for: trap.symbol)?.marketClass
        let dec = PriceFormatHelper.decimals(for: trap.symbol, marketClass: resolvedMarketClass, referencePrice: trap.level)
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Label(trap.direction.rawValue, systemImage: "exclamationmark.triangle.fill")
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                .foregroundStyle(theme.warning)
                            Spacer()
                            Text(trap.state.rawValue.uppercased())
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                                .background(theme.surfaceElevated, in: Capsule())
                        }

                        Text(trap.detail)
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(DesignTokens.Spacing.md)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        Text("Trap Telemetry")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)

                        telemetryRow("Trigger", value: trap.triggerKind.rawValue)
                        telemetryRow("Key Level", value: PriceFormatHelper.format(trap.level, decimals: dec))
                        telemetryRow("Sweep Extreme", value: PriceFormatHelper.format(trap.extremePrice, decimals: dec))
                        telemetryRow("Pierce Depth", value: String(format: "%.2fx ATR", trap.pierceATRMultiple))
                        if let rvol = trap.rvolMultiple {
                            telemetryRow("Relative Volume", value: String(format: "%.2fx", rvol))
                        } else {
                            telemetryRow("Relative Volume", value: "N/A")
                        }
                    }
                    .padding(DesignTokens.Spacing.md)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                    if WatchlistDefaults.descriptor(for: trap.symbol) != nil {
                        Button(action: onOpenChart) {
                            Label("Open Interactive Chart", systemImage: "chart.xyaxis.line")
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                .foregroundStyle(theme.onAccent)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(DesignTokens.Spacing.md)
            }
            .themedCanvasBackground()
            .navigationTitle(trap.symbol)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func telemetryRow(_ label: String, value: String) -> some View {
        HStack {
            Text(label)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
            Spacer()
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
        }
    }
}
