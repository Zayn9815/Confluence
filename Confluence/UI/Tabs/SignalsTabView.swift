import SwiftUI
import SignalEngine

public enum SignalFeedFilter: String, CaseIterable, Identifiable {
    case strong = "Strong"
    case traps = "Traps"
    case weak = "Filtered"

    public var id: String { rawValue }
}

public struct SignalsTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette
    let isTabActive: Bool
    let onSelectTab: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMarket: MarketClass? = nil // nil == All
    @State private var feedFilter: SignalFeedFilter = .strong
    @State private var expandedSignalIDs: Set<String> = []
    @State private var chartSignal: TradeSignal?
    @State private var quickChartAsset: AssetDescriptor?
    @State private var sizerSignal: TradeSignal?
    @State private var orderFlowPayload: OrderFlowSheetPayload?
    @State private var glossaryQuery: GlossarySheetQuery?
    @State private var preNewsTick: Date = Date()

    // Signal Deletion & Multi-Select State
    @State private var isSelecting: Bool = false
    @State private var selectedFingerprints: Set<String> = []
    @State private var confirmDeleteSelected: Bool = false
    @State private var confirmDeleteCurrentTab: Bool = false
    @State private var confirmDeleteAll: Bool = false

    public init(
        coordinator: MarketScannerCoordinator,
        palette: ConfluencePalette,
        isTabActive: Bool = true,
        onSelectTab: @escaping (Int) -> Void = { _ in }
    ) {
        self.coordinator = coordinator
        self.palette = palette
        self.isTabActive = isTabActive
        self.onSelectTab = onSelectTab
    }

    private var currentSignalCategory: SignalCategory {
        switch feedFilter {
        case .strong: return .strongSignal
        case .traps: return .trapAlert
        case .weak: return .weakSignal
        }
    }

    private var filteredSignals: [TradeSignal] {
        coordinator.displaySignals.filter { sig in
            if let market = selectedMarket, sig.marketClass != market {
                return false
            }
            switch feedFilter {
            case .strong: return sig.category == .strongSignal
            case .traps: return sig.category == .trapAlert
            case .weak: return sig.category == .weakSignal && coordinator.settings.payload.showWeakFilteredSignals
            }
        }
    }

    private var isAnySheetPresented: Bool {
        chartSignal != nil
            || quickChartAsset != nil
            || sizerSignal != nil
            || orderFlowPayload != nil
            || glossaryQuery != nil
            || coordinator.isNotificationInboxPresented
    }

    private var liveSentiment: MarketSentimentSnapshot {
        MarketSentimentSnapshot.compute(from: coordinator.signals)
    }

    /// Picks 4 live watchlist assets for the 3D flanking hero cards (USD/JPY, XAU/USD on left; BTC/USDT, NVDA on right),
    /// falling back gracefully to active watchlist entries if customized.
    private var heroAssets: [AssetDescriptor] {
        let preferred = ["USD/JPY", "XAU/USD", "BTC/USDT", "NVDA"]
        let watchlist = coordinator.settings.payload.watchlistSymbols.compactMap { WatchlistDefaults.descriptor(for: $0) }
        let pool = watchlist.isEmpty ? WatchlistDefaults.assets : watchlist

        var chosen: [AssetDescriptor] = []
        for sym in preferred {
            if let found = pool.first(where: { $0.symbol == sym }) {
                chosen.append(found)
            }
        }
        for asset in pool where chosen.count < 4 {
            if !chosen.contains(where: { $0.symbol == asset.symbol }) {
                chosen.append(asset)
            }
        }
        return Array(chosen.prefix(4))
    }

    /// Picks 4 live instruments for the bottom `Market Overview` summary card.
    private var overviewAssets: [AssetDescriptor] {
        let preferred = ["US500", "NAS100", "BTC/USDT", "ETH/USDT"]
        let pool = WatchlistDefaults.assets
        var chosen: [AssetDescriptor] = []
        for sym in preferred {
            if let found = pool.first(where: { $0.symbol == sym }) {
                chosen.append(found)
            }
        }
        for asset in pool where chosen.count < 4 {
            if !chosen.contains(where: { $0.symbol == asset.symbol }) {
                chosen.append(asset)
            }
        }
        return Array(chosen.prefix(4))
    }

    private var marketInsightText: String {
        if coordinator.signals.contains(where: { $0.regime == .crisis }) {
            return "Crisis volatility detected — defensive risk filter active."
        }
        if let shield = coordinator.imminentPreNewsEvent {
            return shield.isBlackoutActive
                ? "Pre-News Shield active: \(shield.badgeText)."
                : "Upcoming high-impact event: \(shield.badgeText)."
        }
        let highVolCount = coordinator.signals.filter { $0.regime == .highVol }.count
        if highVolCount > 0 {
            return "Volatility is elevated across \(highVolCount) market\(highVolCount == 1 ? "" : "s"). Exercise caution."
        }
        let strongCount = coordinator.displaySignals.filter { $0.category == .strongSignal }.count
        if strongCount > 0 {
            return "\(strongCount) institutional setup\(strongCount == 1 ? "" : "s") aligned on closed candles."
        }
        if coordinator.isScanning {
            return "Scanning live closed candles across active watchlists…"
        }
        return "Run a live scan to synthesize multi-market regime & flow."
    }

    public var body: some View {
        let _ = preNewsTick // lightweight 30s refresh trigger only when an imminent pre-news event is visible
        NavigationStack {
            ZStack {
                ObsidianSovereignBackdropView(palette: palette)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 12) {
                            // 1. Editorial Obsidian Sovereign Header
                            if isSelecting {
                                selectionHeaderBar
                            } else {
                                editorialHeader
                            }

                            // 2. Market Insight Glass Pill
                            marketInsightBar

                            // 3. Crisis / Pre-News / Net Exposure Compact Alerts (when active)
                            if let shield = coordinator.imminentPreNewsEvent, shield.isBlackoutActive {
                                compactAlertBanner(
                                    icon: "exclamationmark.shield.fill",
                                    text: "\(shield.badgeText) · Pre-News Shield ON",
                                    accent: palette.trapAmber
                                )
                            }
                            if coordinator.signals.contains(where: { $0.regime == .crisis }) {
                                compactAlertBanner(
                                    icon: "bolt.trianglebadge.exclamationmark.fill",
                                    text: "Crisis volatility regime active — new strong entries blocked.",
                                    accent: palette.shortCrimson
                                )
                            }
                            if feedFilter == .strong && coordinator.netExposureSummary.hasConcentratedRisk {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    HStack(spacing: 7) {
                                        Label("Net Exposure", systemImage: "point.3.connected.trianglepath.dotted")
                                            .font(.caption2.weight(.bold))
                                            .foregroundStyle(palette.trapAmber)
                                        ForEach(coordinator.netExposureSummary.concentratedClusters) { cluster in
                                            Text(cluster.summaryBadge)
                                                .font(.caption2.weight(.semibold).monospacedDigit())
                                                .foregroundStyle(palette.primaryInk)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(palette.trapAmber.opacity(0.16), in: Capsule())
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 7)
                                }
                                .sovereignGlassCard(palette: palette, accent: palette.trapAmber, cornerRadius: 12, glowIntensity: 0.14)
                            }

                            // 4. Hero Centerpiece: 3D Holographic Globe + 4 Flanking 3D-Tilted Live Watchlist Cards
                            heroGlobeAndQuotesSection

                            // 5. Timeframe & Filter Ribbon + Category Pills
                            timeframeAndFilterRibbon

                            // 6. Signals Feed (LazyVStack)
                            LazyVStack(spacing: 13) {
                                if coordinator.isScanning && filteredSignals.isEmpty {
                                    ForEach(0..<2, id: \.self) { _ in
                                        skeletonCard
                                    }
                                } else if filteredSignals.isEmpty {
                                    emptyStateView
                                } else {
                                    ForEach(filteredSignals) { sig in
                                        let isHighlighted = (coordinator.highlightedSignalFingerprint == sig.fingerprint)
                                        let isRowSelected = selectedFingerprints.contains(sig.fingerprint)
                                        let brokerOffset = coordinator.settings.brokerOffset(for: sig.symbol)
                                        let adjLevels = coordinator.settings.displayLevels(for: sig)
                                        let isBrokerAdj = coordinator.settings.payload.showBrokerAdjustedLevels && brokerOffset != nil

                                        SignalCardView(
                                            signal: sig,
                                            outcome: coordinator.outcomeBySignalId[sig.fingerprint],
                                            displayLevelsOverride: adjLevels,
                                            brokerOffsetInfo: brokerOffset,
                                            isBrokerAdjusted: isBrokerAdj,
                                            correlationWarnings: coordinator.correlationWarningsByFingerprint[sig.fingerprint] ?? [],
                                            use24HourTime: coordinator.settings.payload.use24HourTime,
                                            useUTCTimeZone: coordinator.settings.payload.useUTCTimeZone,
                                            palette: palette,
                                            density: coordinator.settings.payload.cardDensity,
                                            showMiniChart: coordinator.settings.payload.showMiniCharts,
                                            animateArrival: coordinator.settings.payload.arrivalAnimationsEnabled && coordinator.newlyArrivedSignalIds.contains(sig.id),
                                            hapticsEnabled: coordinator.settings.payload.hapticsEnabled,
                                            isSelecting: isSelecting,
                                            isSelected: isRowSelected,
                                            isExpanded: expandedSignalIDs.contains(sig.fingerprint),
                                            livePriceService: coordinator.livePriceService,
                                            onToggleExpand: {
                                                toggleExpanded(sig.fingerprint)
                                            },
                                            onToggleSelect: {
                                                toggleSelection(for: sig.fingerprint)
                                            },
                                            onDelete: {
                                                let deleteAction = {
                                                    coordinator.deleteSignal(fingerprint: sig.fingerprint)
                                                    selectedFingerprints.remove(sig.fingerprint)
                                                    expandedSignalIDs.remove(sig.fingerprint)
                                                }
                                                if reduceMotion {
                                                    deleteAction()
                                                } else {
                                                    withAnimation(.easeInOut(duration: 0.2)) { deleteAction() }
                                                }
                                            },
                                            onToggleBrokerAdjusted: {
                                                coordinator.settings.payload.showBrokerAdjustedLevels.toggle()
                                            },
                                            onOpenPositionSizer: {
                                                sizerSignal = sig
                                            },
                                            onOpenOrderFlow: { summary in
                                                let lv = adjLevels ?? sig.levels
                                                orderFlowPayload = OrderFlowSheetPayload(
                                                    id: "sig_\(sig.fingerprint)",
                                                    symbol: sig.symbol,
                                                    timeframe: sig.timeframe,
                                                    direction: sig.direction,
                                                    summary: summary,
                                                    entry: lv?.entryMid,
                                                    stopLoss: lv?.stopLoss,
                                                    target1: lv?.tp1,
                                                    target2: (lv?.isTP2Enabled == true) ? lv?.tp2 : nil,
                                                    isHistoricalSnapshot: false
                                                )
                                            },
                                            onOpenGlossaryTerm: { term in
                                                glossaryQuery = GlossarySheetQuery(query: term)
                                            },
                                            onOpenChart: { chartSignal = sig }
                                        )
                                        .id(sig.fingerprint)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .strokeBorder(isHighlighted ? palette.champagneGold : Color.clear, lineWidth: isHighlighted ? 2.0 : 0)
                                        )
                                    }
                                }
                            }

                            // 7. Bottom Dual Summary Cards (Market Overview + Active Alerts)
                            bottomDualSummaryCards
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .padding(.bottom, isSelecting ? 86 : 12)
                    }
                    .contentMargins(.bottom, 108, for: .scrollContent)
                    .refreshable {
                        await coordinator.scanAllMarkets()
                    }
                    .onAppear {
                        handlePendingDeepLink(coordinator.pendingDeepLink, proxy: proxy)
                    }
                    .onChange(of: coordinator.pendingDeepLink) { _, link in
                        handlePendingDeepLink(link, proxy: proxy)
                    }
                    .onChange(of: coordinator.settings.payload.showWeakFilteredSignals) { _, showWeak in
                        if !showWeak && feedFilter == .weak {
                            feedFilter = .strong
                        }
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    multiSelectActionBar
                        .padding(.bottom, 92)
                }
            }
            .confirmationDialog(
                "Delete \(selectedFingerprints.count) Selected Signal\(selectedFingerprints.count == 1 ? "" : "s")?",
                isPresented: $confirmDeleteSelected,
                titleVisibility: .visible
            ) {
                Button("Delete Selected (\(selectedFingerprints.count))", role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.deleteSignals(fingerprints: selectedFingerprints)
                        expandedSignalIDs.subtract(selectedFingerprints)
                        exitSelectionMode()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Deleted signal cards are permanently removed from the feed. Your automatic Journal and Calibration history remain preserved.")
            }
            .confirmationDialog(
                "Delete All \(feedFilter.rawValue)?",
                isPresented: $confirmDeleteCurrentTab,
                titleVisibility: .visible
            ) {
                Button("Delete \(feedFilter.rawValue)", role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        if selectedMarket != nil {
                            let fps = Set(filteredSignals.map(\.fingerprint))
                            coordinator.deleteSignals(fingerprints: fps)
                            expandedSignalIDs.subtract(fps)
                        } else {
                            coordinator.deleteSignals(in: currentSignalCategory)
                        }
                        exitSelectionMode()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes all cards from \(feedFilter.rawValue) permanently. Your automatic Journal and Calibration history remain preserved.")
            }
            .confirmationDialog(
                "Delete All Signals Across All Tabs?",
                isPresented: $confirmDeleteAll,
                titleVisibility: .visible
            ) {
                Button("Delete All Signals", role: .destructive) {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        coordinator.deleteAllSignals()
                        expandedSignalIDs.removeAll()
                        exitSelectionMode()
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Clears Strong Signals, Trap Alerts, and Weak / Filtered cards permanently. Your automatic Journal and Calibration history remain preserved.")
            }
            .sheet(item: $chartSignal) { sig in
                FullScreenChartSheet(signal: sig, palette: palette, coordinator: coordinator)
            }
            .sheet(item: $quickChartAsset) { asset in
                FullScreenChartSheet(
                    asset: asset,
                    timeframe: coordinator.settings.payload.entryTimeframe,
                    initialCandles: coordinator.cachedCandles(for: asset.symbol),
                    palette: palette,
                    coordinator: coordinator
                )
            }
            .sheet(item: $sizerSignal) { sig in
                if let lv = coordinator.settings.displayLevels(for: sig) ?? sig.levels {
                    PositionSizeCalculatorSheet(
                        signal: sig,
                        activeLevels: lv,
                        coordinator: coordinator,
                        palette: palette
                    )
                }
            }
            .sheet(item: $orderFlowPayload) { payload in
                OrderFlowInsightSheet(
                    payload: payload,
                    palette: palette,
                    use24HourTime: coordinator.settings.payload.use24HourTime,
                    useUTCTimeZone: coordinator.settings.payload.useUTCTimeZone
                )
            }
            .sheet(item: $glossaryQuery) { q in
                NavigationStack {
                    GlossaryView(palette: palette, initialQuery: q.query)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { glossaryQuery = nil }
                            }
                        }
                }
            }
            .task(id: coordinator.imminentPreNewsEvent?.event.id) {
                guard coordinator.imminentPreNewsEvent != nil else { return }
                while !Task.isCancelled && coordinator.imminentPreNewsEvent != nil {
                    try? await Task.sleep(for: .seconds(30))
                    preNewsTick = Date()
                }
            }
        }
    }

    // MARK: - 1. Editorial Obsidian Sovereign Header

    private var editorialHeader: some View {
        let isDarkActive = (coordinator.settings.payload.appearanceMode == .dark)
            || (coordinator.settings.payload.appearanceMode == .system && colorScheme == .dark)

        return HStack(spacing: 10) {
            HStack(spacing: 10) {
                ConfluenceBrandMark(size: 32, isLight: palette.isLight, showGlow: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Confluence")
                        .font(.system(size: 22, weight: .semibold, design: .serif))
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                    Text("Trade Smarter. Stay Ahead.")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            HStack(spacing: 7) {
                // Dark / Light Theme Toggle Pill
                Button {
                    coordinator.settings.toggleDarkLightMode(currentlyDark: isDarkActive)
                } label: {
                    Image(systemName: isDarkActive ? "sun.max.fill" : "moon.stars.fill")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.champagneGold)
                        .frame(width: 34, height: 34)
                        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 17, glowIntensity: 0.14)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isDarkActive ? "Switch to Light Mode" : "Switch to Dark Mode")

                // Live Scan Button
                Button {
                    Task { await coordinator.scanAllMarkets() }
                } label: {
                    Group {
                        if coordinator.isScanning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.champagneGold)
                        } else {
                            Image(systemName: "waveform.path.ecg")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.champagneGold)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 17, glowIntensity: 0.16)
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScanning)
                .accessibilityLabel("Scan live markets")

                // Notification Bell with Crimson Unread Badge
                Button {
                    coordinator.isNotificationInboxPresented = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bell")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(palette.primaryInk)
                            .frame(width: 34, height: 34)
                            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 17, glowIntensity: 0.10)

                        if coordinator.unreadNotificationCount > 0 {
                            Text(coordinator.unreadNotificationCount > 99 ? "99+" : "\(coordinator.unreadNotificationCount)")
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(palette.shortCrimson, in: Capsule())
                                .offset(x: 4, y: -3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Notifications, \(coordinator.unreadNotificationCount) unread")

                // Manage Signals Menu
                Menu {
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSelecting = true
                            selectedFingerprints.removeAll()
                        }
                    } label: {
                        Label("Select Signals", systemImage: "checkmark.circle")
                    }
                    .disabled(filteredSignals.isEmpty)

                    Divider()

                    Button(role: .destructive) {
                        confirmDeleteCurrentTab = true
                    } label: {
                        Label("Delete \(feedFilter.rawValue) (\(filteredSignals.count))", systemImage: "trash")
                    }
                    .disabled(filteredSignals.isEmpty)

                    Button(role: .destructive) {
                        confirmDeleteAll = true
                    } label: {
                        Label("Delete All Signals (\(coordinator.signals.count))", systemImage: "trash.slash")
                    }
                    .disabled(coordinator.signals.isEmpty)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.primaryInk)
                        .frame(width: 34, height: 34)
                        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 17, glowIntensity: 0.10)
                }
                .accessibilityLabel("Manage signals")
            }
        }
        .padding(.vertical, 2)
    }

    private var selectionHeaderBar: some View {
        HStack {
            Text("Select (\(selectedFingerprints.count))")
                .font(.headline.weight(.bold))
                .foregroundStyle(palette.primaryInk)
            Spacer()
            Button("Done") {
                exitSelectionMode()
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(palette.champagneGold)
        }
        .padding(.vertical, 6)
    }

    // MARK: - 2. Market Insight Glass Pill

    private var marketInsightBar: some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.champagneGold.opacity(palette.isLight ? 0.14 : 0.12))
                    .frame(width: 34, height: 34)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.champagneGold.opacity(0.35), lineWidth: 0.75)
                    )
                SovereignStarEmblem(size: 18, color: palette.champagneGold)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Market Insight")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.champagneGold)
                Text(marketInsightText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(palette.primaryInk.opacity(0.92))
                    .lineLimit(2)
            }

            Spacer(minLength: 4)

            Button {
                onSelectTab(coordinator.imminentPreNewsEvent != nil ? 1 : 3)
            } label: {
                HStack(spacing: 3) {
                    Text("View Analysis")
                        .font(.system(size: 10, weight: .bold))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                }
                .foregroundStyle(palette.champagneGold)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Capsule().fill(palette.isLight ? palette.elevatedSurface : Color(hex: 0x10141D, opacity: 0.92))
                )
                .overlay(
                    Capsule().strokeBorder(palette.champagneGold.opacity(0.55), lineWidth: 0.85)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 15, glowIntensity: 0.18)
    }

    // MARK: - 4. 3D Holographic Globe & Flanking 3D-Tilted Quote Cards

    private var heroGlobeAndQuotesSection: some View {
        let assets = heroAssets
        let leftAssets = Array(assets.prefix(2))
        let rightAssets = Array(assets.dropFirst(2).prefix(2))

        return ZStack {
            // Center Real 3D SceneKit Holographic Sentiment Globe
            HolographicSentimentGlobeView(
                sentiment: liveSentiment,
                palette: palette,
                isExternallyPaused: !isTabActive || isAnySheetPresented,
                diameter: 162
            )

            // Flanking 3D-Tilted Live Watchlist Cards
            HStack(alignment: .center, spacing: 0) {
                VStack(spacing: 10) {
                    ForEach(leftAssets) { asset in
                        TiltedQuoteMiniCard(
                            asset: asset,
                            candles: coordinator.cachedCandles(for: asset.symbol),
                            livePriceService: coordinator.livePriceService,
                            palette: palette,
                            tiltDegrees: 14
                        ) {
                            quickChartAsset = asset
                        }
                    }
                }
                .frame(width: 104)

                Spacer(minLength: 112)

                VStack(spacing: 10) {
                    ForEach(rightAssets) { asset in
                        TiltedQuoteMiniCard(
                            asset: asset,
                            candles: coordinator.cachedCandles(for: asset.symbol),
                            livePriceService: coordinator.livePriceService,
                            palette: palette,
                            tiltDegrees: -14
                        ) {
                            quickChartAsset = asset
                        }
                    }
                }
                .frame(width: 104)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 196)
        .padding(.vertical, 2)
    }

    // MARK: - 5. Timeframe & Filter Ribbon + Category Pills

    private var timeframeAndFilterRibbon: some View {
        VStack(spacing: 8) {
            // Smoked-glass Timeframe Capsule Bar + Filter Sliders Menu
            HStack(spacing: 4) {
                ForEach(Timeframe.allCases, id: \.self) { tf in
                    let isSelected = (coordinator.settings.payload.entryTimeframe == tf)
                    Button {
                        guard coordinator.settings.payload.entryTimeframe != tf else { return }
                        coordinator.settings.payload.entryTimeframe = tf
                    } label: {
                        HStack(spacing: 3) {
                            if isSelected {
                                Image(systemName: "diamond.fill")
                                    .font(.system(size: 6, weight: .bold))
                                    .foregroundStyle(palette.champagneGold)
                            }
                            Text(tf.displayLabel)
                                .font(.caption2.weight(isSelected ? .bold : .semibold).monospacedDigit())
                                .foregroundStyle(isSelected ? palette.champagneGold : palette.secondaryInk)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.champagneGold.opacity(palette.isLight ? 0.16 : 0.14))
                                    .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.65), lineWidth: 0.9))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                // Filter & Density Sliders Menu
                Menu {
                    Section("Market Class") {
                        Button {
                            selectedMarket = nil
                        } label: {
                            if selectedMarket == nil {
                                Label("All Markets", systemImage: "checkmark")
                            } else {
                                Text("All Markets")
                            }
                        }
                        ForEach(MarketClass.allCases, id: \.self) { market in
                            Button {
                                selectedMarket = market
                            } label: {
                                if selectedMarket == market {
                                    Label(market.displayName, systemImage: "checkmark")
                                } else {
                                    Text(market.displayName)
                                }
                            }
                        }
                    }
                    Section("Card Density") {
                        ForEach(CardDensity.allCases, id: \.self) { d in
                            Button {
                                coordinator.settings.payload.cardDensity = d
                            } label: {
                                if coordinator.settings.payload.cardDensity == d {
                                    Label(d.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(d.rawValue)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(selectedMarket != nil ? palette.longEmerald : palette.champagneGold)
                        .frame(width: 34, height: 28)
                        .background(
                            Capsule().fill(palette.isLight ? palette.elevatedSurface : Color(hex: 0x11151E, opacity: 0.9))
                        )
                        .overlay(
                            Capsule().strokeBorder(palette.champagneGold.opacity(0.35), lineWidth: 0.75)
                        )
                }
                .accessibilityLabel("Filter markets and card density")
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 22, glowIntensity: 0.10)

            // Compact Category Selector + Active Market Filter Tag
            HStack(spacing: 6) {
                ForEach(SignalFeedFilter.allCases) { f in
                    if f != .weak || coordinator.settings.payload.showWeakFilteredSignals {
                        let isSelected = (feedFilter == f)
                        let count: Int = {
                            coordinator.displaySignals.filter { sig in
                                if let m = selectedMarket, sig.marketClass != m { return false }
                                switch f {
                                case .strong: return sig.category == .strongSignal
                                case .traps: return sig.category == .trapAlert
                                case .weak: return sig.category == .weakSignal
                                }
                            }.count
                        }()
                        Button {
                            feedFilter = f
                        } label: {
                            HStack(spacing: 4) {
                                Text(f.rawValue)
                                    .font(.caption2.weight(.bold))
                                if count > 0 {
                                    Text("\(count)")
                                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(
                                            Capsule().fill(isSelected ? palette.onAccentInk.opacity(0.22) : palette.elevatedSurface)
                                        )
                                }
                            }
                            .foregroundStyle(isSelected ? palette.onAccentInk : palette.secondaryInk)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(
                                Capsule().fill(isSelected ? palette.champagneGold : palette.surface.opacity(0.85))
                            )
                            .overlay(
                                Capsule().strokeBorder(isSelected ? Color.clear : palette.border, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }

                Spacer(minLength: 4)

                if let market = selectedMarket {
                    Button {
                        selectedMarket = nil
                    } label: {
                        HStack(spacing: 3) {
                            Text(market.displayName)
                                .font(.system(size: 10, weight: .bold))
                            Image(systemName: "xmark")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(palette.longEmerald)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.longEmerald.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.longEmerald.opacity(0.35), lineWidth: 0.75))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 7. Bottom Dual Summary Cards (Market Overview + Active Alerts)

    private var bottomDualSummaryCards: some View {
        let alerts = liveActiveAlerts

        return HStack(alignment: .top, spacing: 10) {
            // Left: Market Overview
            Button {
                onSelectTab(2)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "chart.bar.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.champagneGold)
                        Text("Market Overview")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                    }

                    VStack(spacing: 6) {
                        ForEach(overviewAssets) { asset in
                            overviewRow(for: asset)
                        }
                    }

                    // Subtle golden wave footer silhouette
                    MiniGlowingSparkline(
                        values: coordinator.cachedCandles(for: overviewAssets.first?.symbol ?? "BTC/USDT").suffix(16).map(\.close),
                        accent: palette.champagneGold
                    )
                    .frame(height: 16)
                    .opacity(0.85)
                }
                .padding(11)
                .frame(maxWidth: .infinity, alignment: .leading)
                .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 16, glowIntensity: 0.14)
            }
            .buttonStyle(.plain)

            // Right: Active Alerts
            Button {
                onSelectTab(coordinator.imminentPreNewsEvent != nil ? 1 : 3)
            } label: {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 5) {
                        Image(systemName: "bell.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.champagneGold)
                        Text("Active Alerts")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                        if !alerts.isEmpty {
                            Text("\(alerts.count)")
                                .font(.system(size: 9, weight: .bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(palette.shortCrimson, in: Capsule())
                        }
                        Spacer(minLength: 2)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                    }

                    if alerts.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("All Clear")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(palette.longEmerald)
                            Text("No active traps, imminent news, or journal updates yet. Run a scan to monitor live events.")
                                .font(.system(size: 10))
                                .foregroundStyle(palette.secondaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 10)
                    } else {
                        VStack(alignment: .leading, spacing: 7) {
                            ForEach(alerts.prefix(3)) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(item.accent)
                                        .frame(width: 2.5, height: 26)
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title)
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(palette.primaryInk)
                                            .lineLimit(1)
                                        Text(item.subtitle)
                                            .font(.system(size: 9))
                                            .foregroundStyle(palette.secondaryInk)
                                            .lineLimit(1)
                                    }
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(11)
                .frame(maxWidth: .infinity, minHeight: 146, alignment: .topLeading)
                .sovereignGlassCard(palette: palette, accent: alerts.isEmpty ? nil : palette.champagneGold, cornerRadius: 16, glowIntensity: 0.14)
            }
            .buttonStyle(.plain)
        }
    }

    private func overviewRow(for asset: AssetDescriptor) -> some View {
        let candles = coordinator.cachedCandles(for: asset.symbol)
        let price = coordinator.livePriceService.latest(for: asset.symbol)?.price ?? candles.last?.close
        let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: price)
        let changePct: Double? = {
            guard let p = price, p > 0, let anchor = candles.suffix(24).first?.open, anchor > 0 else { return nil }
            let pct = ((p - anchor) / anchor) * 100.0
            return pct.isFinite ? pct : nil
        }()
        let shortName: String = {
            if asset.symbol.hasSuffix("/USDT") { return String(asset.symbol.dropLast(5)) }
            if asset.symbol == "US500" { return "S&P 500" }
            if asset.symbol == "NAS100" { return "Nasdaq" }
            return asset.symbol
        }()

        return HStack(spacing: 5) {
            AssetBadgeIcon(symbol: asset.symbol, marketClass: asset.marketClass, palette: palette, size: 14)
            Text(shortName)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(price.map { prec.format($0) } ?? "—")
                .font(.system(size: 10, weight: .bold).monospacedDigit())
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            if let pct = changePct {
                let isUp = pct >= 0
                Text("\(isUp ? "+" : "")\(String(format: "%.2f", pct))%")
                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                    .foregroundStyle(isUp ? palette.longEmerald : palette.shortCrimson)
                    .lineLimit(1)
            }
        }
    }

    private struct ActiveAlertRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let accent: Color
    }

    private var liveActiveAlerts: [ActiveAlertRow] {
        var out: [ActiveAlertRow] = []

        if coordinator.signals.contains(where: { $0.regime == .crisis || $0.regime == .highVol }) {
            let isCrisis = coordinator.signals.contains(where: { $0.regime == .crisis })
            out.append(ActiveAlertRow(
                id: "vol-regime",
                title: isCrisis ? "Crisis Volatility Alert" : "High Volatility Alert",
                subtitle: isCrisis ? "Risk forced to reduce" : "Markets may see sharp moves",
                accent: isCrisis ? palette.shortCrimson : palette.trapAmber
            ))
        }

        if let shield = coordinator.imminentPreNewsEvent {
            out.append(ActiveAlertRow(
                id: "prenews-\(shield.event.id)",
                title: "Key Economic Event",
                subtitle: shield.badgeText,
                accent: palette.champagneGold
            ))
        }

        if let trap = coordinator.activeTraps.first(where: \.isActionable) {
            out.append(ActiveAlertRow(
                id: "trap-\(trap.id)",
                title: "\(trap.symbol) · \(trap.direction.rawValue)",
                subtitle: trap.triggerKind.rawValue,
                accent: palette.trapAmber
            ))
        }

        if let latestJournal = coordinator.journalCoordinator.allEntries.first {
            let accent: Color = latestJournal.status.isCountedWin
                ? palette.longEmerald
                : (latestJournal.status == .loss ? palette.shortCrimson : palette.champagneGold)
            out.append(ActiveAlertRow(
                id: "journal-\(latestJournal.id)",
                title: "Journal · \(latestJournal.status.badgeLabel)",
                subtitle: "\(latestJournal.symbol) (\(latestJournal.timeframe.displayLabel))",
                accent: accent
            ))
        }

        return out
    }

    // MARK: - Helpers

    private func compactAlertBanner(icon: String, text: String, accent: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.caption.weight(.bold))
                .foregroundStyle(accent)
            Text(text)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.primaryInk)
                .lineLimit(2)
            Spacer()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .sovereignGlassCard(palette: palette, accent: accent, cornerRadius: 12, glowIntensity: 0.16)
    }

    private func toggleExpanded(_ fingerprint: String) {
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.24, extraBounce: 0.0)) {
            if expandedSignalIDs.contains(fingerprint) {
                expandedSignalIDs.remove(fingerprint)
            } else {
                expandedSignalIDs.insert(fingerprint)
            }
        }
    }

    private func toggleSelection(for fingerprint: String) {
        if selectedFingerprints.contains(fingerprint) {
            selectedFingerprints.remove(fingerprint)
        } else {
            selectedFingerprints.insert(fingerprint)
        }
    }

    private func exitSelectionMode() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            isSelecting = false
            selectedFingerprints.removeAll()
        }
    }

    private var multiSelectActionBar: some View {
        let visibleFPs = Set(filteredSignals.map(\.fingerprint))
        let allVisibleSelected = !visibleFPs.isEmpty && visibleFPs.isSubset(of: selectedFingerprints)
        return HStack(spacing: 10) {
            Button {
                if allVisibleSelected {
                    selectedFingerprints.subtract(visibleFPs)
                } else {
                    selectedFingerprints.formUnion(visibleFPs)
                }
            } label: {
                Text(allVisibleSelected ? "Deselect All" : "Select All")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.primaryInk)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(palette.elevatedSurface, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(visibleFPs.isEmpty)

            Spacer()

            Button(role: .destructive) {
                confirmDeleteSelected = true
            } label: {
                Label("Delete (\(selectedFingerprints.count))", systemImage: "trash.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.onDestructiveInk)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(
                        Capsule().fill(selectedFingerprints.isEmpty ? palette.tertiaryInk.opacity(0.4) : palette.shortCrimson)
                    )
            }
            .buttonStyle(.plain)
            .disabled(selectedFingerprints.isEmpty)

            Button("Cancel") {
                exitSelectionMode()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.secondaryInk)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 16, glowIntensity: 0.14)
        .padding(.horizontal, 14)
    }

    private func handlePendingDeepLink(_ link: NavigationDeepLink?, proxy: ScrollViewProxy) {
        guard case let .signal(fp, category, _, _) = link else { return }
        selectedMarket = nil
        if category == .trapAlert {
            feedFilter = .traps
        } else {
            feedFilter = .strong
        }
        coordinator.highlightedSignalFingerprint = fp
        coordinator.pendingDeepLink = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                proxy.scrollTo(fp, anchor: .top)
            }
            try? await Task.sleep(for: .seconds(2.2))
            if coordinator.highlightedSignalFingerprint == fp {
                coordinator.highlightedSignalFingerprint = nil
            }
        }
    }

    private var skeletonCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            RoundedRectangle(cornerRadius: 6).fill(palette.elevatedSurface).frame(width: 140, height: 18)
            RoundedRectangle(cornerRadius: 10).fill(palette.elevatedSurface).frame(height: 92)
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 8).fill(palette.elevatedSurface).frame(height: 44)
                RoundedRectangle(cornerRadius: 8).fill(palette.elevatedSurface).frame(height: 44)
                RoundedRectangle(cornerRadius: 8).fill(palette.elevatedSurface).frame(height: 44)
            }
        }
        .padding(14)
        .institutionalCard(palette: palette)
        .nativeShimmer()
    }

    private var emptyStateView: some View {
        VStack(spacing: 12) {
            SovereignStarEmblem(size: 32, color: palette.champagneGold)
            Text("No \(feedFilter.rawValue) Signals Yet")
                .font(.headline)
                .foregroundStyle(palette.primaryInk)
            Text("Confluence displays strictly live, closed-candle multi-strategy analysis — never placeholder signals. Run a live market scan to evaluate your watchlist.")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)
            Button {
                Task { await coordinator.scanAllMarkets() }
            } label: {
                Label("Run Live Scan", systemImage: "play.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.onAccentInk)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(palette.champagneGold, in: Capsule())
            }
            .padding(.top, 2)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 18, glowIntensity: 0.16)
    }
}

private struct GlossarySheetQuery: Identifiable {
    let id = UUID()
    let query: String
}
