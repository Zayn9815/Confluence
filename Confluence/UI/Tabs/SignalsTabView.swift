import SwiftUI
import SignalEngine

public enum SignalFeedFilter: String, CaseIterable, Identifiable {
    case strong = "Strong"
    case traps = "Traps"
    case weak = "Filtered"

    public var id: String { rawValue }

    public var chipLabel: String {
        switch self {
        case .strong: return "Strong 70%+"
        case .traps: return "Traps 50%+"
        case .weak: return "Filtered 50%+"
        }
    }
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
            guard sig.confidencePercent >= 50.0 else { return false }
            if let market = selectedMarket, sig.marketClass != market {
                return false
            }
            switch feedFilter {
            case .strong: return sig.category == .strongSignal && sig.confidencePercent >= 70.0
            case .traps: return sig.category == .trapAlert && sig.confidencePercent >= 50.0
            case .weak: return sig.category == .weakSignal && sig.confidencePercent >= 50.0
            }
        }
    }

    private var hasActiveCrisis: Bool {
        let now = Date().timeIntervalSince1970
        let activeTF = coordinator.settings.payload.entryTimeframe
        return coordinator.signals.contains { sig in
            sig.regime == .crisis
            && sig.timeframe == activeTF
            && (now - sig.generatedAtEpochSeconds) <= max(activeTF.seconds * 3.0, 7_200.0)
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

    /// Active watchlist instruments shown in the compact horizontal Liquid Glass ticker strip.
    private var heroAssets: [AssetDescriptor] {
        let preferred = ["BTC/USDT", "XAU/USD", "EUR/USD", "US500", "ETH/USDT", "NAS100", "NVDA"]
        let watchlist = coordinator.settings.payload.watchlistSymbols.compactMap { WatchlistDefaults.descriptor(for: $0) }
        let pool = watchlist.isEmpty ? WatchlistDefaults.assets : watchlist

        var chosen: [AssetDescriptor] = []
        for sym in preferred {
            if let found = pool.first(where: { $0.symbol == sym }) {
                chosen.append(found)
            }
        }
        for asset in pool where chosen.count < 8 {
            if !chosen.contains(where: { $0.symbol == asset.symbol }) {
                chosen.append(asset)
            }
        }
        return Array(chosen.prefix(8))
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

    public var body: some View {
        let _ = preNewsTick
        NavigationStack {
            ZStack {
                ObsidianSovereignBackdropView(palette: palette)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 13) {
                            // 1. Clean Minimalist Liquid Glass Header (Confluence + Scan pill + Bell + Menu)
                            if isSelecting {
                                selectionHeaderBar
                            } else {
                                editorialHeader
                            }

                            // 2. Horizontal Scrolling Liquid Glass Watchlist Ticker Chips
                            liquidWatchlistTickerStrip

                            // 3. Timeframe Capsule Bar (15m · 30m · 1H · 4H · 1D) + Category Tabs (Strong 70%+ / Traps 50%+ / Filtered 50%+)
                            timeframeAndFilterRibbon

                            // 4. Contextual Compact Alerts (only when genuinely active right now)
                            if let shield = coordinator.imminentPreNewsEvent, shield.isBlackoutActive {
                                compactAlertBanner(
                                    icon: "exclamationmark.shield.fill",
                                    text: "\(shield.badgeText) · Pre-News Shield ON",
                                    accent: palette.trapAmber
                                )
                            }
                            if hasActiveCrisis {
                                compactAlertBanner(
                                    icon: "bolt.trianglebadge.exclamationmark.fill",
                                    text: "Crisis volatility regime active — new strong entries paused.",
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
                                .sovereignGlassCard(palette: palette, accent: palette.trapAmber, cornerRadius: 14, glowIntensity: 0.12)
                            }

                            // 5. Signals Feed (LazyVStack)
                            LazyVStack(spacing: 14) {
                                if coordinator.isScanning && filteredSignals.isEmpty {
                                    ForEach(0..<2, id: \.self) { _ in
                                        skeletonCard
                                    }
                                } else if filteredSignals.isEmpty {
                                    emptyStateView
                                } else {
                                    let journalStatusByCanonical: [String: JournalTradeStatus] = Dictionary(
                                        coordinator.journalCoordinator.allEntries
                                            .filter { !$0.isLookaheadQuarantined }
                                            .map { ($0.effectiveCanonicalKey, $0.status) },
                                        uniquingKeysWith: { first, _ in first }
                                    )
                                    ForEach(filteredSignals) { sig in
                                        let isHighlighted = (coordinator.highlightedSignalFingerprint == sig.fingerprint)
                                        let isRowSelected = selectedFingerprints.contains(sig.fingerprint)
                                        let brokerOffset = coordinator.settings.brokerOffset(for: sig.symbol)
                                        let adjLevels = coordinator.settings.displayLevels(for: sig)
                                        let isBrokerAdj = coordinator.settings.payload.showBrokerAdjustedLevels && brokerOffset != nil
                                        let linkedJournalStatus = journalStatusByCanonical[CanonicalSignalKey.make(for: sig)]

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
                                            onOpenChart: { chartSignal = sig },
                                            calendarEvents: coordinator.calendarEvents,
                                            linkedJournalStatus: linkedJournalStatus,
                                            configuredMinimumRiskReward: coordinator.settings.payload.minimumRiskReward,
                                            preNewsBlackoutMinutes: 15,
                                            postNewsWhipsawMinutes: 5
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
                    .environment(\.confluencePalette, palette)
            }
            .sheet(item: $quickChartAsset) { asset in
                FullScreenChartSheet(
                    asset: asset,
                    timeframe: coordinator.settings.payload.entryTimeframe,
                    initialCandles: coordinator.cachedCandles(for: asset.symbol),
                    palette: palette,
                    coordinator: coordinator
                )
                .environment(\.confluencePalette, palette)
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

    // MARK: - 1. Minimalist Liquid Glass Header

    private var editorialHeader: some View {
        let isDarkActive = (coordinator.settings.payload.appearanceMode == .dark)
            || (coordinator.settings.payload.appearanceMode == .system && colorScheme == .dark)

        return HStack(spacing: 10) {
            Text("Confluence")
                .font(.system(size: 28, weight: .bold))
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                // Frosted Liquid Glass Pill Scan Button
                Button {
                    Task { await coordinator.scanAllMarkets() }
                } label: {
                    HStack(spacing: 6) {
                        if coordinator.isScanning {
                            ProgressView()
                                .controlSize(.small)
                                .tint(palette.champagneGold)
                        } else {
                            Image(systemName: "viewfinder")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.primaryInk)
                        }
                        Text(coordinator.isScanning ? "Scanning" : "Scan")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.primaryInk)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 36)
                    .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.10)
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScanning)
                .accessibilityLabel("Scan live markets")

                // Circular Liquid Glass Notification Bell
                Button {
                    coordinator.isNotificationInboxPresented = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "bell")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.primaryInk)
                            .frame(width: 36, height: 36)
                            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.10)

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

                // Clean Overflow Menu (Light/Dark + Select + Delete)
                Menu {
                    Button {
                        coordinator.settings.toggleDarkLightMode(currentlyDark: isDarkActive)
                    } label: {
                        Label(isDarkActive ? "Switch to Opal Light" : "Switch to Prism Dark", systemImage: isDarkActive ? "sun.max.fill" : "moon.stars.fill")
                    }

                    Divider()

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isSelecting = true
                            selectedFingerprints.removeAll()
                        }
                    } label: {
                        Label("Select Signals", systemImage: "checkmark.circle")
                    }
                    .disabled(filteredSignals.isEmpty)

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
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.primaryInk)
                        .frame(width: 36, height: 36)
                        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.10)
                }
                .accessibilityLabel("Manage signals")
            }
        }
        .padding(.top, 4)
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

    // MARK: - 2. Horizontal Scrolling Liquid Glass Watchlist Ticker Strip

    private var liquidWatchlistTickerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(heroAssets) { asset in
                    liquidTickerChip(for: asset)
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func liquidTickerChip(for asset: AssetDescriptor) -> some View {
        let liveQuote = coordinator.livePriceService.latest(for: asset.symbol)
        let candles = coordinator.cachedCandles(for: asset.symbol)
        let lastPrice = liveQuote?.price ?? candles.last?.close
        let changePct: Double? = {
            if let qPct = liveQuote?.changePercent, qPct.isFinite {
                return qPct
            }
            guard let first = candles.first?.open, first > 0, let last = lastPrice else { return nil }
            return ((last - first) / first) * 100.0
        }()
        let isPositive = (changePct ?? 0) >= 0
        let prefix = (asset.marketClass == .forex) ? "" : "$"
        let priceText: String = {
            guard let p = lastPrice else { return "—" }
            let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: p)
            return "\(prefix)\(prec.format(p))"
        }()

        return Button {
            quickChartAsset = asset
        } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(asset.symbol)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    Text(priceText)
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.primaryInk.opacity(0.90))
                        .lineLimit(1)
                    if let pct = changePct {
                        Text(String(format: "%+.1f%%", pct))
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(isPositive ? palette.longEmerald : palette.shortCrimson)
                            .lineLimit(1)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 15, glowIntensity: 0.08)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 3. Frosted Capsule Timeframe Bar & Category Tabs

    private var timeframeAndFilterRibbon: some View {
        VStack(spacing: 10) {
            // Frosted Glass Timeframe Capsule Bar (wired directly to handleEntryTimeframeChanged!)
            HStack(spacing: 3) {
                ForEach(Timeframe.allCases, id: \.self) { tf in
                    let isSelected = (coordinator.settings.payload.entryTimeframe == tf)
                    Button {
                        guard coordinator.settings.payload.entryTimeframe != tf else { return }
                        coordinator.handleEntryTimeframeChanged(to: tf)
                    } label: {
                        Text(tf.displayLabel)
                            .font(.subheadline.weight(isSelected ? .bold : .medium).monospacedDigit())
                            .foregroundStyle(isSelected ? palette.onAccentInk : palette.primaryInk.opacity(0.82))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(palette.champagneGold)
                                        .shadow(color: palette.champagneGold.opacity(0.32), radius: 8, y: 3)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 24, glowIntensity: 0.08)

            // Airy Category Tabs: Strong 70%+ | Traps 50%+ | Filtered 50%+ + Filter Sliders Menu
            HStack(spacing: 6) {
                ForEach(SignalFeedFilter.allCases) { f in
                    let isSelected = (feedFilter == f)
                    let count: Int = {
                        coordinator.displaySignals.filter { sig in
                            guard sig.confidencePercent >= 50.0 else { return false }
                            if let m = selectedMarket, sig.marketClass != m { return false }
                            switch f {
                            case .strong: return sig.category == .strongSignal && sig.confidencePercent >= 70.0
                            case .traps: return sig.category == .trapAlert && sig.confidencePercent >= 50.0
                            case .weak: return sig.category == .weakSignal && sig.confidencePercent >= 50.0
                            }
                        }.count
                    }()
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            feedFilter = f
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(f.chipLabel)
                                .font(.caption.weight(isSelected ? .bold : .medium))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(isSelected ? palette.champagneGold : palette.secondaryInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(palette.champagneGold.opacity(isSelected ? 0.14 : 0.08))
                                    )
                            }
                        }
                        .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.isLight ? Color.white.opacity(0.92) : palette.elevatedSurface.opacity(0.9))
                                    .overlay(Capsule().strokeBorder(Color.white.opacity(palette.isLight ? 0.95 : 0.22), lineWidth: 1))
                                    .shadow(color: Color.black.opacity(palette.isLight ? 0.06 : 0.25), radius: 8, y: 3)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 2)

                // Compact Market & Density Filter Menu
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
                    Image(systemName: "line.3.horizontal.decrease.circle")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(selectedMarket != nil ? palette.champagneGold : palette.secondaryInk)
                        .frame(width: 32, height: 32)
                        .sovereignGlassCard(palette: palette, accent: selectedMarket != nil ? palette.champagneGold : nil, cornerRadius: 16, glowIntensity: 0.08)
                }
                .accessibilityLabel("Filter markets and card density")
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
