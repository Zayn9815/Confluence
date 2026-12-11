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
    @State private var isSearchVisible: Bool = false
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
                    SapphireScreenHeader(
                        systemImage: "chart.bar.fill",
                        title: "Markets"
                    ) {
                        SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                SapphireHeaderCircleButton(
                                    systemImage: "magnifyingglass",
                                    isActive: isSearchVisible || !searchQuery.isEmpty,
                                    accessibilityLabel: "Search instruments"
                                ) {
                                    if reduceMotion {
                                        isSearchVisible.toggle()
                                    } else {
                                        withAnimation(DesignTokens.Motion.quick) {
                                            isSearchVisible.toggle()
                                        }
                                    }
                                }

                                NotificationBellButton(
                                    unreadCount: coordinator.unreadNotificationCount,
                                    palette: palette
                                ) {
                                    coordinator.isNotificationInboxPresented = true
                                }
                            }
                        }
                    }

                    if isSearchVisible || !searchQuery.isEmpty {
                        SapphireInlineSearchBar(
                            text: $searchQuery,
                            prompt: "Search instruments (BTC, XAU, EUR/USD)"
                        ) {
                            if reduceMotion {
                                isSearchVisible = false
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    isSearchVisible = false
                                }
                            }
                        }
                    }

                    // 1. Multi-Market Scanner Hero Card
                    scannerHeroCard

                    // 2. Higher-Timeframe Bias Card
                    htfBiasCard

                    // 3. Entry Timeframe Card
                    entryTimeframeCard

                    // 4. Market Categories Status Card (crisp flat SF Symbols)
                    marketCategoriesCard

                    // 5. Background App Refresh Toggle Card
                    backgroundRefreshCard

                    // 6. Scan Error + Retry State
                    if let err = coordinator.lastScanError, !coordinator.isScanning {
                        scanErrorCard(message: err)
                    }

                    // 7. Behavioral Traps Summary Card (Progressive Disclosure Sheet)
                    behavioralTrapsCard

                    // 8. Multi-Market Watchlist Section (Filter Chips + Searchable Rows)
                    watchlistSection
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .padding(.top, DesignTokens.Spacing.xs)
                .padding(.bottom, DesignTokens.Spacing.xxl)
            }
            .themedCanvasBackground(isTabRoot: true)
            .refreshable {
                await coordinator.scanAllMarkets()
            }
            .toolbar(.hidden, for: .navigationBar)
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
                .sapphireSheetBackdrop()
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
                .preferredColorScheme(.dark)
            }
        }
    }

    // MARK: - 1. Multi-Market Scanner Hero Card

    private var scannerHeroCard: some View {
        let activeCount = coordinator.settings.activeWatchlistAssets.count

        return HStack(alignment: .center, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text("Multi-Market Scanner")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(theme.textPrimary)
                Text("\(activeCount) active · HTF \(coordinator.settings.payload.htfTimeframe.displayLabel) / Entry \(coordinator.settings.payload.entryTimeframe.displayLabel)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
            }

            Spacer(minLength: DesignTokens.Spacing.xs)

            Button {
                Task { await coordinator.scanAllMarkets() }
            } label: {
                HStack(spacing: 6) {
                    if coordinator.isScanning {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white)
                    } else {
                        Image(systemName: "bolt.fill")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                    }
                    Text(coordinator.isScanning ? "Scanning" : "Scan Now")
                        .font(DesignTokens.Typography.secondary.weight(.bold))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .frame(minWidth: 108, minHeight: 38)
                .sapphireActivePill(isSelected: true, style: .sapphireGlow)
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(coordinator.isScanning || activeCount == 0)
        }
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 2. Higher-Timeframe Bias Card

    private var htfBiasCard: some View {
        let entryTF = coordinator.settings.payload.entryTimeframe
        let effectiveHTF = AppSettingsStore.effectiveHTFTimeframe(
            for: entryTF,
            configured: coordinator.settings.payload.htfTimeframe
        )

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "waveform.path.ecg")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.accentGlow)
                    .accessibilityHidden(true)
                Text("Higher-Timeframe Bias")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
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
                            .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(
                                isSelected
                                    ? .white
                                    : (isAllowed ? theme.textSecondary : theme.textTertiary.opacity(0.45))
                            )
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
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
            .background(theme.traySurface, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 0.75))
        }
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 3. Entry Timeframe Card

    private var entryTimeframeCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: "clock")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.accentGlow)
                    .accessibilityHidden(true)
                Text("Entry Timeframe")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
            }

            HStack(spacing: DesignTokens.Spacing.xxs) {
                ForEach(Timeframe.allCases, id: \.self) { tf in
                    let isSelected = (coordinator.settings.payload.entryTimeframe == tf)
                    Button {
                        guard coordinator.settings.payload.entryTimeframe != tf else { return }
                        coordinator.handleEntryTimeframeChanged(to: tf)
                    } label: {
                        Text(tf.displayLabel)
                            .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? .white : theme.textSecondary)
                            .frame(maxWidth: .infinity, minHeight: 36)
                            .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
            .padding(DesignTokens.Spacing.xxs)
            .background(theme.traySurface, in: Capsule())
            .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 0.75))
        }
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 4. Market Categories Status Card (Crisp Flat SF Symbols)

    private var marketCategoriesCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            if coordinator.isScanning && coordinator.scanProgressByMarket.isEmpty {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Evaluating closed candles across active markets…")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            ForEach(MarketClass.allCases, id: \.self) { market in
                let spec = marketCategoryIcon(for: market)
                let marketAssets = WatchlistDefaults.assets.filter { $0.marketClass == market }
                let selectedCount = marketAssets.filter { coordinator.settings.payload.watchlistSymbols.contains($0.symbol) }.count
                let isEnabled = coordinator.settings.payload.enabledMarkets.contains(market)
                let statusText: String = {
                    if let progress = coordinator.scanProgressByMarket[market] {
                        return progress
                    }
                    return isEnabled ? "\(selectedCount)/\(marketAssets.count) active" : "Disabled"
                }()

                HStack(spacing: DesignTokens.Spacing.md) {
                    Image(systemName: spec.icon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(isEnabled ? spec.color : theme.textTertiary)
                        .frame(width: 24, alignment: .center)
                        .accessibilityHidden(true)

                    Text(market.displayName)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(isEnabled ? theme.textPrimary : theme.textTertiary)

                    Spacer()

                    Text(statusText)
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(isEnabled ? theme.positive : theme.textTertiary)
                }
                .padding(.vertical, 2)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    private func marketCategoryIcon(for market: MarketClass) -> (icon: String, color: Color) {
        switch market {
        case .crypto: return ("bitcoinsign.circle", theme.warning)
        case .forex: return ("arrow.left.arrow.right.circle", theme.accentGlow)
        case .metals: return ("diamond", theme.warning)
        case .indices: return ("chart.bar.fill", theme.accent)
        case .stocks: return ("building.columns", theme.textSecondary)
        }
    }

    // MARK: - 5. Background App Refresh Card

    private var backgroundRefreshCard: some View {
        Toggle(isOn: Binding(
            get: { coordinator.settings.payload.backgroundRefreshEnabled },
            set: { newVal in
                coordinator.settings.payload.backgroundRefreshEnabled = newVal
                coordinator.scheduleNextBackgroundRefresh()
            }
        )) {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                Image(systemName: "iphone")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(theme.accentGlow)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Background App Refresh")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text("Uses iOS BGAppRefreshTask with zero persistent WebSockets.")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
        .tint(theme.accent)
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 6. Scan Error Banner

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
                    .foregroundStyle(.white)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .sapphireActivePill(isSelected: true, style: .sapphireGlow)
            }
            .buttonStyle(.plain)
        }
        .padding(DesignTokens.Spacing.sm)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.inner)
    }

    // MARK: - 7. Behavioral Traps Summary Card (≤ 3 Data Points per Row + Sheet Detail)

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
                        let rowShape = RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                        Button {
                            selectedTrap = trap
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                // Data Point 1: Symbol
                                Text(trap.symbol)
                                    .font(DesignTokens.Typography.primaryLabel)
                                    .foregroundStyle(theme.textPrimary)
                                    .lineLimit(1)

                                // Data Point 2: Trap Direction
                                Text(trap.direction.rawValue)
                                    .font(DesignTokens.Typography.caption.weight(.bold))
                                    .foregroundStyle(theme.warning)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, DesignTokens.Spacing.xxs)
                                    .background(theme.warning.opacity(0.16), in: Capsule())

                                Spacer(minLength: DesignTokens.Spacing.xs)

                                // Data Point 3: Lifecycle State
                                Text(trap.state.rawValue.uppercased())
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.textSecondary)

                                Image(systemName: "chevron.right")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .accessibilityHidden(true)
                            }
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(theme.traySurface, in: rowShape)
                            .overlay(rowShape.strokeBorder(theme.hairline, lineWidth: 0.75))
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
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - 8. Watchlist Instruments Section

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

            // Market Class Filter Chips (Floating Liquid Glass Capsules, 44pt targets)
            ScrollView(.horizontal, showsIndicators: false) {
                SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        SapphireFilterPillButton(title: "All", isSelected: selectedMarketFilter == nil) {
                            selectMarketFilter(nil)
                        }
                        ForEach(MarketClass.allCases, id: \.self) { market in
                            SapphireFilterPillButton(
                                title: market.displayName,
                                isSelected: selectedMarketFilter == market
                            ) {
                                selectMarketFilter(market)
                            }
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
                                .background(theme.traySurface, in: Capsule())
                        }

                        Text(trap.detail)
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(DesignTokens.Spacing.md)
                    .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)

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
                    .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)

                    if WatchlistDefaults.descriptor(for: trap.symbol) != nil {
                        Button(action: onOpenChart) {
                            Label("Open Interactive Chart", systemImage: "chart.xyaxis.line")
                                .font(DesignTokens.Typography.secondary.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .sapphireActivePill(isSelected: true, style: .sapphireGlow)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(DesignTokens.Spacing.lg)
            }
            .themedCanvasBackground(isTabRoot: true)
            .navigationTitle(trap.symbol)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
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
