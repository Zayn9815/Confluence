import SwiftUI
import SignalEngine

public enum NewsSubTab: String, CaseIterable, Identifiable {
    case calendar = "Economic Calendar"
    case radar = "Breaking Radar"
    public var id: String { rawValue }
}

public struct NewsCalendarTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    @State private var subTab: NewsSubTab = .calendar
    @State private var impactFilter: MacroImportance = .medium
    @State private var selectedCurrency: String = "ALL"
    @State private var watchlistCurrenciesOnly: Bool = false
    @State private var searchQuery: String = ""
    @State private var selectedAnalysisTarget: NewsAnalysisTarget?
    @State private var pendingChartSignal: TradeSignal?
    @State private var chartSignal: TradeSignal?
    @State private var highlightScrollTask: Task<Void, Never>?
    /// Single coarse 30s ticker keeping calendar countdowns, post-news whipsaw banners, and headline ages fresh.
    @State private var clockTick: Date = Date()

    private static let defaultCurrencies = ["ALL", "USD", "EUR", "GBP", "JPY"]

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var watchlistMacroCurrencies: Set<String> {
        Set(
            coordinator.settings.activeWatchlistAssets
                .flatMap(\.exposedMacroCurrencies)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
        )
    }

    private var availableCurrencies: [String] {
        var result = Self.defaultCurrencies
        var seen = Set(result)
        let extras = coordinator.calendarEvents
            .map { $0.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty && !seen.contains($0) }
        for ccy in Set(extras).sorted() {
            seen.insert(ccy)
            result.append(ccy)
        }
        if selectedCurrency != "ALL" && !seen.contains(selectedCurrency) {
            result.append(selectedCurrency)
        }
        return result
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredCalendar: [EconomicEvent] {
        let q = trimmedQuery
        let watchlistCCYs = watchlistCurrenciesOnly ? watchlistMacroCurrencies : []
        return coordinator.calendarEvents.filter { ev in
            guard ev.importance >= impactFilter else { return false }
            if watchlistCurrenciesOnly {
                guard watchlistCCYs.contains(ev.currency.uppercased()) else { return false }
            }
            guard selectedCurrency == "ALL" || ev.currency == selectedCurrency else { return false }
            guard !q.isEmpty else { return true }
            return ev.name.lowercased().contains(q)
                || ev.currency.lowercased().contains(q)
                || ev.countryCode.lowercased().contains(q)
        }
    }

    private var filteredNews: [BreakingNewsItem] {
        let q = trimmedQuery
        guard !q.isEmpty else { return coordinator.breakingNews }
        return coordinator.breakingNews.filter { item in
            item.title.lowercased().contains(q)
                || item.source.lowercased().contains(q)
                || item.affectedAssets.contains(where: { $0.lowercased().contains(q) })
        }
    }

    public var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: DesignTokens.Spacing.md) {
                        // Native Segmented Section Switcher
                        Picker("News Section", selection: $subTab) {
                            ForEach(NewsSubTab.allCases) { tab in
                                Text(tab.rawValue).tag(tab)
                            }
                        }
                        .pickerStyle(.segmented)

                        // Scan Error + Retry Banner
                        if let err = coordinator.lastScanError, !coordinator.isScanning {
                            scanErrorBanner(message: err)
                        }

                        if subTab == .calendar {
                            calendarSection
                        } else {
                            breakingRadarSection
                        }
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.top, DesignTokens.Spacing.xs)
                    .padding(.bottom, DesignTokens.Spacing.lg)
                }
                .themedCanvasBackground()
                .refreshable {
                    await coordinator.scanAllMarkets()
                }
                .onAppear {
                    clockTick = Date()
                }
                .onDisappear {
                    highlightScrollTask?.cancel()
                    highlightScrollTask = nil
                }
                .onChange(of: coordinator.highlightedNewsEventID, initial: true) { _, eventID in
                    scrollToHighlightedEvent(eventID, proxy: proxy)
                }
            }
            .navigationTitle("News & Macro")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $searchQuery,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Search events, currencies, or headlines"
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
                    .accessibilityLabel(coordinator.isScanning ? "Refreshing news and macro feed" : "Refresh news and macro feed")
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
                item: $selectedAnalysisTarget,
                onDismiss: {
                    if let sig = pendingChartSignal {
                        pendingChartSignal = nil
                        chartSignal = sig
                    }
                }
            ) { target in
                NewsTradeAnalysisSheet(
                    target: target,
                    coordinator: coordinator,
                    onOpenChart: { sig in
                        pendingChartSignal = sig
                        selectedAnalysisTarget = nil
                    }
                )
                .environment(\.designTheme, theme)
            }
            .sheet(item: $chartSignal) { sig in
                FullScreenChartSheet(
                    signal: sig,
                    coordinator: coordinator
                )
                .environment(\.designTheme, theme)
            }
            .task(id: scenePhase == .active) {
                guard scenePhase == .active else { return }
                clockTick = Date()
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    if !Task.isCancelled {
                        clockTick = Date()
                    }
                }
            }
        }
    }

    // MARK: - Deep-Link Highlight Helper

    private func scrollToHighlightedEvent(_ eventID: String?, proxy: ScrollViewProxy) {
        guard let eventID, !eventID.isEmpty else { return }
        subTab = .calendar
        selectedCurrency = "ALL"
        watchlistCurrenciesOnly = false
        impactFilter = .low
        searchQuery = ""
        highlightScrollTask?.cancel()
        highlightScrollTask = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                proxy.scrollTo(eventID, anchor: .top)
            }
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            if coordinator.highlightedNewsEventID == eventID {
                coordinator.highlightedNewsEventID = nil
            }
        }
    }

    // MARK: - 1. Economic Calendar Section

    private var calendarSection: some View {
        let nowEpoch = clockTick.timeIntervalSince1970
        let currencies = availableCurrencies

        return VStack(spacing: DesignTokens.Spacing.sm) {
            // Impact Menu + Dynamic Currency Filter Chips (all >= 44pt height)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Menu {
                        Button("High Only") { impactFilter = .high }
                        Button("Medium + High") { impactFilter = .medium }
                        Button("All Impact") { impactFilter = .low }
                    } label: {
                        Label(
                            impactFilter == .high ? "High Impact" : (impactFilter == .medium ? "Med + High" : "All Impact"),
                            systemImage: "line.3.horizontal.decrease.circle"
                        )
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(impactFilter != .low ? theme.accent : theme.textSecondary)
                        .lineLimit(1)
                        .compactPillChrome(fill: theme.surface)
                    }
                    .accessibilityLabel("Filter by event impact")

                    Button {
                        let toggleAction = {
                            watchlistCurrenciesOnly.toggle()
                            if watchlistCurrenciesOnly && selectedCurrency != "ALL" && !watchlistMacroCurrencies.contains(selectedCurrency) {
                                selectedCurrency = "ALL"
                            }
                        }
                        if reduceMotion {
                            toggleAction()
                        } else {
                            withAnimation(DesignTokens.Motion.quick) {
                                toggleAction()
                            }
                        }
                    } label: {
                        Label("My Watchlist", systemImage: watchlistCurrenciesOnly ? "star.fill" : "star")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(watchlistCurrenciesOnly ? theme.onAccent : theme.textSecondary)
                            .lineLimit(1)
                            .compactPillChrome(fill: watchlistCurrenciesOnly ? theme.accent : theme.surface)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(watchlistCurrenciesOnly ? .isSelected : [])
                    .accessibilityLabel("Filter by my watchlist currencies")

                    ForEach(currencies, id: \.self) { ccy in
                        let isActive = (selectedCurrency == ccy)
                        Button {
                            let selectAction = {
                                selectedCurrency = ccy
                                if ccy != "ALL" && watchlistCurrenciesOnly && !watchlistMacroCurrencies.contains(ccy) {
                                    watchlistCurrenciesOnly = false
                                }
                            }
                            if reduceMotion {
                                selectAction()
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    selectAction()
                                }
                            }
                        } label: {
                            Text(ccy == "ALL" ? "All" : ccy)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(isActive ? theme.onAccent : theme.textSecondary)
                                .lineLimit(1)
                                .compactPillChrome(fill: isActive ? theme.accent : theme.surface)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isActive ? .isSelected : [])
                    }
                }
            }

            // Source, Release Boost & Pre-News Queue Metadata Strip
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Feed: \(coordinator.calendarSourceLabel)")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Text("\(coordinator.scheduledPreNewsCount) pre-news alerts")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                }

                if coordinator.isReleasePollingBoostActive {
                    Label("30s Release Boost (biquote.io)", systemImage: "bolt.horizontal.circle.fill")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(theme.accentSubtle, in: Capsule())
                        .accessibilityLabel("30-second high-impact release polling boost active via biquote.io")
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.xxs)

            // Calendar List / Loading / Empty
            LazyVStack(spacing: DesignTokens.Spacing.sm) {
                if coordinator.isScanning && coordinator.calendarEvents.isEmpty {
                    ForEach(0..<3, id: \.self) { _ in
                        skeletonCard
                    }
                } else if filteredCalendar.isEmpty {
                    if !coordinator.calendarEvents.isEmpty {
                        emptyStateCard(
                            icon: "line.3.horizontal.decrease.circle",
                            title: "No Matching Macro Events",
                            message: "Adjust your impact, currency, watchlist, or search filter to view scheduled releases.",
                            actionTitle: "Reset Filters"
                        ) {
                            impactFilter = .low
                            selectedCurrency = "ALL"
                            watchlistCurrenciesOnly = false
                            searchQuery = ""
                        }
                    } else {
                        emptyStateCard(
                            icon: "calendar.badge.clock",
                            title: "No Macro Events Loaded",
                            message: "Run a live scan to fetch scheduled economic releases from biquote.io with cached Forex Factory fallback.",
                            actionTitle: "Run Live Scan"
                        ) {
                            Task { await coordinator.scanAllMarkets() }
                        }
                    }
                } else {
                    ForEach(filteredCalendar) { ev in
                        calendarEventCard(ev, nowEpoch: nowEpoch)
                            .id(ev.id)
                    }
                }
            }
        }
    }

    /// Decluttered Calendar Event Card (<= 3 data points: Event + Impact, Time/Countdown, Actual/Forecast/Previous).
    /// Full surprise analysis, pair direction, and trade setup open in `NewsTradeAnalysisSheet`.
    private func calendarEventCard(_ ev: EconomicEvent, nowEpoch: TimeInterval) -> some View {
        let surprise = MacroSurpriseEngine.evaluateSurprise(event: ev, nowEpochSeconds: nowEpoch)
        let isHighlighted = (coordinator.highlightedNewsEventID == ev.id)
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        let impactVisual: (icon: String, color: Color) = {
            switch ev.importance {
            case .high: return ("exclamationmark.circle.fill", theme.negative)
            case .medium: return ("minus.circle.fill", theme.warning)
            case .low: return ("circle.fill", theme.textTertiary)
            }
        }()

        return Button {
            selectedAnalysisTarget = .event(ev)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                // Data Point 1 (Identity + Impact) & Data Point 2 (Exact Time / Countdown)
                HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Label("\(ev.currency) · \(ev.importance.rawValue.uppercased())", systemImage: impactVisual.icon)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(impactVisual.color)
                                .lineLimit(1)

                            if ev.hasRevision {
                                Text("Revised")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, 2)
                                    .background(theme.accentSubtle, in: Capsule())
                            }
                        }

                        Text(ev.name)
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    VStack(alignment: .trailing, spacing: 2) {
                        if ev.isExactClock {
                            Text(
                                TimeDisplayFormatter.formatDateTime(
                                    epochSeconds: ev.scheduledEpochSeconds,
                                    use24Hour: use24h,
                                    useUTC: useUTC
                                )
                            )
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)

                            if !ev.isPublished && ev.scheduledEpochSeconds > nowEpoch {
                                let mins = Int(ceil((ev.scheduledEpochSeconds - nowEpoch) / 60.0))
                                Text(mins < 120 ? "in \(mins)m" : "in \(mins / 60)h \(mins % 60)m")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.accent)
                                    .lineLimit(1)
                            }
                        } else {
                            // Strict invariant: non-exact timeMode shows UTC-respecting date only & suppresses countdown
                            Text(TimeDisplayFormatter.formatDate(ev.scheduledEpochSeconds, useUTCTimeZone: useUTC))
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                            Text(ev.timeMode.rawValue.uppercased())
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                // Data Point 3: Actual / Forecast / Previous Numeric Strip (nil stays "—", NEVER 0; adapts at AX3+)
                Group {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            macroValueColumn(
                                title: "Actual",
                                value: formatMacroNumber(ev.actual, unit: ev.unit, multiplier: ev.multiplier),
                                color: ev.isPublished ? theme.textPrimary : theme.textTertiary
                            )
                            Divider().overlay(theme.hairline)
                            macroValueColumn(
                                title: "Forecast",
                                value: formatMacroNumber(ev.forecast, unit: ev.unit, multiplier: ev.multiplier),
                                color: theme.textSecondary
                            )
                            Divider().overlay(theme.hairline)
                            macroValueColumn(
                                title: "Previous",
                                value: formatMacroNumber(ev.revisedPrevious ?? ev.previous, unit: ev.unit, multiplier: ev.multiplier),
                                color: theme.textTertiary
                            )
                        }
                    } else {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            macroValueColumn(
                                title: "Actual",
                                value: formatMacroNumber(ev.actual, unit: ev.unit, multiplier: ev.multiplier),
                                color: ev.isPublished ? theme.textPrimary : theme.textTertiary
                            )
                            Divider()
                                .frame(height: 28)
                                .overlay(theme.hairline)
                            macroValueColumn(
                                title: "Forecast",
                                value: formatMacroNumber(ev.forecast, unit: ev.unit, multiplier: ev.multiplier),
                                color: theme.textSecondary
                            )
                            Divider()
                                .frame(height: 28)
                                .overlay(theme.hairline)
                            macroValueColumn(
                                title: "Previous",
                                value: formatMacroNumber(ev.revisedPrevious ?? ev.previous, unit: ev.unit, multiplier: ev.multiplier),
                                color: theme.textTertiary
                            )
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.sm)
                .padding(.vertical, DesignTokens.Spacing.sm)
                .background(
                    theme.surfaceElevated,
                    in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                )

                // Published Revision Z-Score & Macro Regime Tag Pills (strictly gated on ev.actual != nil)
                if ev.actual != nil, let surp = surprise,
                   (surp.revisionZScore?.isFinite == true) || surp.regimeTag != nil {
                    ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xxs) {
                        if let revZ = surp.revisionZScore, revZ.isFinite {
                            let isSignificant = abs(revZ) >= 1.5
                            let revColor = isSignificant ? theme.warning : theme.accent
                            Label(
                                String(format: "Rev Z %+.1fσ", revZ),
                                systemImage: "arrow.triangle.2.circlepath"
                            )
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(revColor)
                            .lineLimit(1)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(revColor.opacity(0.14), in: Capsule())
                        }

                        if let tag = surp.regimeTag {
                            Label(tag.displayName, systemImage: "tag.fill")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.accent)
                                .lineLimit(1)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                                .background(theme.accentSubtle, in: Capsule())
                        }
                    }
                }

                // Active 5-minute post-news whipsaw safety warning (only when live & exact clock)
                if ev.isExactClock, let surp = surprise, surp.isInPostNewsWhipsawWindow {
                    Label("Whipsaw window active — wait for closed confirmation bar", systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.warning)
                        .lineLimit(2)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            .overlay {
                if isHighlighted {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                        .strokeBorder(theme.accent, lineWidth: 2.0)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens macro direction and trade analysis")
    }

    private func macroValueColumn(title: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 2. Breaking Radar Section

    private var breakingRadarSection: some View {
        let nowEpoch = clockTick.timeIntervalSince1970

        return LazyVStack(spacing: DesignTokens.Spacing.sm) {
            // Crypto Fear & Greed Card (strictly Crypto-only)
            if coordinator.settings.payload.enabledMarkets.contains(.crypto),
               let fg = coordinator.fearGreed {
                fearGreedCard(fg, nowEpoch: nowEpoch)
            }

            if coordinator.isScanning && coordinator.breakingNews.isEmpty {
                ForEach(0..<3, id: \.self) { _ in
                    skeletonCard
                }
            } else if filteredNews.isEmpty {
                if !coordinator.breakingNews.isEmpty {
                    emptyStateCard(
                        icon: "magnifyingglass",
                        title: "No Matching Headlines",
                        message: "No headlines matched \"\(searchQuery)\". Clear search to view all live news.",
                        actionTitle: "Clear Search"
                    ) {
                        searchQuery = ""
                    }
                } else {
                    emptyStateCard(
                        icon: "newspaper",
                        title: "No Breaking Headlines Loaded",
                        message: "Run a live scan or pull to refresh to load headlines from live market wires.",
                        actionTitle: "Run Live Scan"
                    ) {
                        Task { await coordinator.scanAllMarkets() }
                    }
                }
            } else {
                ForEach(filteredNews) { item in
                    newsCard(item, nowEpoch: nowEpoch)
                }
            }
        }
    }

    private func fearGreedCard(_ fg: FearGreedSnapshot, nowEpoch: TimeInterval) -> some View {
        let gaugeColor: Color = fg.value >= 60 ? theme.positive : (fg.value <= 40 ? theme.negative : theme.accent)
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        let asOfLabel: String = {
            guard fg.updatedEpochSeconds.isFinite, fg.updatedEpochSeconds > 0 else {
                return fg.source
            }
            let stamp = TimeDisplayFormatter.formatDateTime(
                epochSeconds: fg.updatedEpochSeconds,
                use24Hour: use24h,
                useUTC: useUTC
            )
            let age = max(0.0, nowEpoch - fg.updatedEpochSeconds)
            let ageText = age < 60 ? "just now" : "\(TradeValidityEvaluator.formatCompactDuration(age)) ago"
            return "\(fg.source) · As of \(stamp) (\(ageText))"
        }()

        return HStack(spacing: DesignTokens.Spacing.sm) {
            ZStack {
                Circle()
                    .stroke(theme.hairline, lineWidth: 4)
                Circle()
                    .trim(from: 0, to: CGFloat(max(0, min(100, fg.value))) / 100.0)
                    .stroke(gaugeColor, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(fg.value)")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
            }
            .frame(width: 44, height: 44)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Crypto Fear & Greed")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                Text(fg.classification)
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Text(asOfLabel)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: DesignTokens.Spacing.xs)

            Text("Crypto Only")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, DesignTokens.Spacing.xs)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background(theme.accentSubtle, in: Capsule())
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Crypto Fear and Greed Index, \(fg.value), \(fg.classification), \(asOfLabel)")
    }

    private func formatNewsTimestamp(_ epochSeconds: TimeInterval, nowEpoch: TimeInterval) -> String {
        guard epochSeconds.isFinite, epochSeconds > 0 else { return "—" }
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        let age = max(0.0, nowEpoch - epochSeconds)
        if age < 86_400.0 {
            let shortTime = TimeDisplayFormatter.formatShortTime(
                epochSeconds: epochSeconds,
                use24Hour: use24h,
                useUTC: useUTC
            )
            let rel = age < 60.0 ? "just now" : "\(TradeValidityEvaluator.formatCompactDuration(age)) ago"
            return "\(shortTime) · \(rel)"
        }
        return TimeDisplayFormatter.formatDateTime(
            epochSeconds: epochSeconds,
            use24Hour: use24h,
            useUTC: useUTC
        )
    }

    /// Decluttered Breaking News Card (<= 3 data points: Sentiment + Source, Headline, Date/Age + Primary Asset).
    /// Full affected assets, AI impact note, and News+Math setup open in `NewsTradeAnalysisSheet`.
    private func newsCard(_ item: BreakingNewsItem, nowEpoch: TimeInterval) -> some View {
        let sentimentVisual: (icon: String, color: Color) = {
            switch item.sentiment {
            case .bullish: return ("arrow.up.right", theme.positive)
            case .bearish: return ("arrow.down.right", theme.negative)
            case .volatileNeutral: return ("bolt.fill", theme.warning)
            }
        }()
        let timeText = formatNewsTimestamp(item.publishedEpochSeconds, nowEpoch: nowEpoch)

        return Button {
            selectedAnalysisTarget = .article(item)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                // Data Point 1: Sentiment + Source | Date & Age
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Label(item.sentiment.rawValue.uppercased(), systemImage: sentimentVisual.icon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(sentimentVisual.color)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(sentimentVisual.color.opacity(0.14), in: Capsule())
                        .lineLimit(1)

                    Text(item.source)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Text(timeText)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }

                // Data Point 2: Headline
                Text(item.title)
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)

                // Data Point 3: Compact Affected Asset Tag(s) + Disclosure Chevron
                HStack(spacing: DesignTokens.Spacing.xs) {
                    if !item.affectedAssets.isEmpty {
                        ForEach(item.affectedAssets.prefix(2), id: \.self) { sym in
                            Text(sym)
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                                .background(theme.surfaceElevated, in: Capsule())
                        }
                        if item.affectedAssets.count > 2 {
                            Text("+\(item.affectedAssets.count - 2)")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textTertiary)
                        }
                    } else {
                        Text("Tap for trade impact analysis")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Image(systemName: "chevron.right")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .accessibilityHidden(true)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens breaking news trade analysis")
    }

    // MARK: - Shared States (Error, Loading Skeleton, Empty)

    private func scanErrorBanner(message: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.negative)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text("Last Feed Refresh Failed")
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

    private var skeletonCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(width: 110, height: 16)
                Spacer()
                RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(width: 64, height: 16)
            }
            RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                .fill(theme.surfaceElevated)
                .frame(height: 20)
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .fill(theme.surfaceElevated)
                .frame(height: 48)
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .nativeShimmer()
    }

    private func emptyStateCard(
        icon: String,
        title: String,
        message: String,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: icon)
                .font(.title)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text(title)
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)
            Text(message)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
            Button(action: action) {
                Text(actionTitle)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, DesignTokens.Spacing.xxs)
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    // MARK: - Null-Safe Macro Number Formatter (nil -> "—", NEVER 0)

    private func formatMacroNumber(_ val: Double?, unit: String?, multiplier: String?) -> String {
        guard let val else { return "—" }
        let suffix: String
        switch multiplier?.lowercased() {
        case "thousands": suffix = "K"
        case "millions": suffix = "M"
        case "billions": suffix = "B"
        default: suffix = (unit?.lowercased() == "percent") ? "%" : ""
        }
        if abs(val) >= 1000 {
            return String(format: "%.0f%@", val, suffix)
        }
        return String(format: "%.2f%@", val, suffix)
    }
}
