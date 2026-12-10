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
            guard let p = price, p > 0, let anchor = cachedCandles.suffix(24).first?.open, anchor > 0 else { return nil }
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
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        if let pct = changePct {
                            let isUp = pct >= 0
                            let pctColor = isUp ? theme.positive : theme.negative
                            Text(String(format: "%+.2f%%", pct))
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(pctColor)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(pctColor.opacity(0.12), in: Capsule())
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
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(asset.symbol), \(asset.displayName), price \(priceText)")
            .accessibilityHint("Opens interactive chart")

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
            in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                .strokeBorder(theme.hairline, lineWidth: 0.5)
        )
    }
}

// MARK: - Markets & Scanner Tab View (iOS 27 Native Liquid Glass Chrome + Solid Semantic Content)

public struct MarketsScannerTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMarketFilter: MarketClass? = nil // nil == All
    @State private var searchQuery: String = ""
    @State private var selectedTrap: BehavioralTrap?
    @State private var chartAsset: AssetDescriptor?

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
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

    private func filteredAssets(for market: MarketClass) -> [AssetDescriptor] {
        let base = WatchlistDefaults.assets.filter { $0.marketClass == market }
        let q = trimmedQuery.lowercased()
        guard !q.isEmpty else { return base }
        let qCompact = q.replacingOccurrences(of: "/", with: "").replacingOccurrences(of: "-", with: "")
        return base.filter { asset in
            asset.symbol.lowercased().contains(q)
                || asset.displayName.lowercased().contains(q)
                || asset.symbol.lowercased().replacingOccurrences(of: "/", with: "").contains(qCompact)
                || asset.marketClass.displayName.lowercased().contains(q)
        }
    }

    private var hasAnyFilteredAssets: Bool {
        visibleMarkets.contains { !filteredAssets(for: $0).isEmpty }
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(spacing: DesignTokens.Spacing.md) {
                    // 1. Live Multi-Market Scanner Control Card
                    scannerControlCard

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
                        unreadCount: coordinator.unreadNotificationCount,
                        palette: palette
                    ) {
                        coordinator.isNotificationInboxPresented = true
                    }
                }
            }
            .sheet(item: $selectedTrap) { trap in
                TrapDetailSheet(
                    trap: trap,
                    onOpenChart: {
                        let sym = trap.symbol
                        selectedTrap = nil
                        if let desc = WatchlistDefaults.descriptor(for: sym) {
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(220))
                                chartAsset = desc
                            }
                        }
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
                    palette: palette,
                    coordinator: coordinator
                )
                .environment(\.designTheme, theme)
                .environment(\.confluencePalette, palette)
            }
        }
    }

    // MARK: - 1. Scanner Control Card

    private var scannerControlCard: some View {
        let activeCount = coordinator.settings.activeWatchlistAssets.count

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Multi-Market Scanner")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text("\(activeCount) active · HTF \(coordinator.settings.payload.htfTimeframe.displayLabel) / Entry \(coordinator.settings.payload.entryTimeframe.displayLabel)")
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
                            Image(systemName: "radar")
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

            // HTF Bias Selector (1H | 4H | 1D — prevents picking HTF <= Entry)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                let entryTF = coordinator.settings.payload.entryTimeframe
                let effectiveHTF = AppSettingsStore.effectiveHTFTimeframe(
                    for: entryTF,
                    configured: coordinator.settings.payload.htfTimeframe
                )
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Higher-Timeframe Bias")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    if entryTF.seconds >= Timeframe.h1.seconds {
                        Text("Must exceed \(entryTF.displayLabel)")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(Timeframe.mainHTFTimeframes, id: \.self) { htf in
                        let isAllowed = htf.seconds > entryTF.seconds
                        let isSelected = (effectiveHTF == htf) && isAllowed
                        Button {
                            guard isAllowed else { return }
                            coordinator.handleHTFTimeframeChanged(to: htf)
                        } label: {
                            Text(htf.displayLabel)
                                .font(DesignTokens.Typography.compactValue.weight(isSelected ? .semibold : .medium))
                                .foregroundStyle(
                                    isSelected
                                        ? theme.onAccent
                                        : (isAllowed ? theme.textSecondary : theme.textTertiary.opacity(0.45))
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
                        .accessibilityHint(isAllowed ? "Uses \(htf.displayLabel) candles for higher-timeframe bias" : "Requires an entry timeframe smaller than \(htf.displayLabel)")
                    }
                }
                .padding(DesignTokens.Spacing.xxs)
                .background(
                    theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                )
            }

            // Entry Timeframe Selector (32pt visible · 44pt invisible hit target)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                Text("Entry Timeframe")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(Timeframe.allCases, id: \.self) { tf in
                        let isSelected = (coordinator.settings.payload.entryTimeframe == tf)
                        Button {
                            guard coordinator.settings.payload.entryTimeframe != tf else { return }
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
                                        .foregroundStyle(theme.positive)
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

    // MARK: - 3. Behavioral Traps Summary Card (≤ 3 Data Points per Row + Sheet Detail)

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

    // MARK: - 4. Watchlist Instruments Section

    private var watchlistSection: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                Text("Watchlist Instruments")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                Text("\(coordinator.settings.payload.watchlistSymbols.count) selected")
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

            if !hasAnyFilteredAssets {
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
                LazyVStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    ForEach(visibleMarkets, id: \.self) { market in
                        let items = filteredAssets(for: market)
                        if !items.isEmpty {
                            let marketEnabled = coordinator.settings.payload.enabledMarkets.contains(market)
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                                HStack {
                                    Text(market.displayName)
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(theme.accent)
                                    Spacer()
                                    if !marketEnabled {
                                        Text("Market Disabled")
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.textTertiary)
                                    }
                                }

                                ForEach(items) { asset in
                                    let isSelected = coordinator.settings.payload.watchlistSymbols.contains(asset.symbol)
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
                            }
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
        let dec = PriceFormatHelper.decimals(for: trap.symbol, marketClass: nil, referencePrice: trap.level)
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
            .background(theme.canvas.ignoresSafeArea())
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
