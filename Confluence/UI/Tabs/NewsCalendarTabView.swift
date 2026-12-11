import SwiftUI
import SignalEngine

public enum NewsSubTab: String, CaseIterable, Identifiable {
    case calendar = "Economic Calendar"
    case radar = "Breaking Radar"
    public var id: String { rawValue }
}

public struct NewsCalendarTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var subTab: NewsSubTab = .calendar
    @State private var impactFilter: MacroImportance = .medium
    @State private var selectedCurrency: String = "ALL"
    @State private var searchQuery: String = ""
    @State private var isSearchVisible: Bool = false
    @State private var selectedAnalysisTarget: NewsAnalysisTarget?
    @State private var highlightScrollTask: Task<Void, Never>?

    private let currencies = ["ALL", "USD", "EUR", "GBP", "JPY"]

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private var filteredCalendar: [EconomicEvent] {
        let q = trimmedQuery
        return coordinator.calendarEvents.filter { ev in
            guard ev.importance >= impactFilter else { return false }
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
                    LazyVStack(spacing: DesignTokens.Spacing.md) {
                        SapphireScreenHeader(
                            systemImage: "newspaper.fill",
                            title: "News & Macro",
                            subtitle: "Economic Calendar & Breaking Radar"
                        ) {
                            SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                                HStack(spacing: DesignTokens.Spacing.xxs) {
                                    SapphireHeaderCircleButton(
                                        systemImage: "magnifyingglass",
                                        isActive: isSearchVisible || !searchQuery.isEmpty,
                                        accessibilityLabel: "Search news and events"
                                    ) {
                                        if reduceMotion {
                                            isSearchVisible.toggle()
                                        } else {
                                            withAnimation(DesignTokens.Motion.quick) {
                                                isSearchVisible.toggle()
                                            }
                                        }
                                    }

                                    SapphireHeaderCircleButton(
                                        systemImage: "arrow.clockwise",
                                        isLoading: coordinator.isScanning,
                                        accessibilityLabel: coordinator.isScanning ? "Refreshing news and macro feed" : "Refresh news and macro feed"
                                    ) {
                                        Task { await coordinator.scanAllMarkets() }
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
                                prompt: "Search events, currencies, or headlines"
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

                        // Floating Glass Section Switcher (Economic Calendar | Breaking Radar)
                        SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                ForEach(NewsSubTab.allCases) { tab in
                                    let isSelected = (subTab == tab)
                                    let icon = (tab == .calendar) ? "calendar" : "dot.radiowaves.left.and.right"
                                    Button {
                                        guard subTab != tab else { return }
                                        if reduceMotion {
                                            subTab = tab
                                        } else {
                                            withAnimation(DesignTokens.Motion.quick) { subTab = tab }
                                        }
                                    } label: {
                                        HStack(spacing: 6) {
                                            Image(systemName: icon)
                                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                            Text(tab.rawValue)
                                                .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.85)
                                        }
                                        .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                        .frame(maxWidth: .infinity, minHeight: 38)
                                        .sapphireActivePill(isSelected: isSelected)
                                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                }
                            }
                            .padding(DesignTokens.Spacing.xxs)
                            .liquidGlassControl(.regular, in: Capsule(), interactive: false)
                        }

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
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .padding(.top, DesignTokens.Spacing.xs)
                    .padding(.bottom, DesignTokens.Spacing.xxl)
                }
                .themedCanvasBackground(isTabRoot: true)
                .refreshable {
                    await coordinator.scanAllMarkets()
                }
                .onAppear {
                    scrollToHighlightedEvent(coordinator.highlightedNewsEventID, proxy: proxy)
                }
                .onChange(of: coordinator.highlightedNewsEventID, initial: true) { _, eventID in
                    scrollToHighlightedEvent(eventID, proxy: proxy)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $selectedAnalysisTarget) { target in
                NewsTradeAnalysisSheet(target: target, coordinator: coordinator, palette: palette)
                    .environment(\.designTheme, theme)
                    .environment(\.confluencePalette, palette)
                    .sapphireSheetBackdrop()
            }
        }
    }

    // MARK: - Deep-Link Highlight Helper

    private func scrollToHighlightedEvent(_ eventID: String?, proxy: ScrollViewProxy) {
        guard let eventID, !eventID.isEmpty else { return }
        subTab = .calendar
        selectedCurrency = "ALL"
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
        VStack(spacing: DesignTokens.Spacing.sm) {
            // Impact Menu + Currency Filter Chips (Floating Liquid Glass Capsules, all ≥ 44pt height)
            ScrollView(.horizontal, showsIndicators: false) {
                SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Menu {
                            Button("High Only") { impactFilter = .high }
                            Button("Medium + High") { impactFilter = .medium }
                            Button("All Impact") { impactFilter = .low }
                        } label: {
                            Label(
                                impactFilter == .high ? "High Impact" : (impactFilter == .medium ? "Med + High" : "All Impact"),
                                systemImage: "globe"
                            )
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .frame(minHeight: 34)
                            .liquidGlassControl(.regular, interactive: true)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Filter by event impact")

                        ForEach(currencies, id: \.self) { ccy in
                            let isActive = (selectedCurrency == ccy)
                            SapphireFilterPillButton(
                                title: ccy == "ALL" ? "All" : ccy,
                                isSelected: isActive
                            ) {
                                if reduceMotion {
                                    selectedCurrency = ccy
                                } else {
                                    withAnimation(DesignTokens.Motion.quick) {
                                        selectedCurrency = ccy
                                    }
                                }
                            }
                            .accessibilityAddTraits(isActive ? .isSelected : [])
                        }
                    }
                }
            }

            // Source & Pre-News Queue Metadata Strip
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Feed: \(coordinator.calendarSourceLabel)")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: DesignTokens.Spacing.xs)
                HStack(spacing: 5) {
                    Circle()
                        .fill(theme.accentGlow)
                        .frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                    Text("\(coordinator.scheduledPreNewsCount) pre-news alerts")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.accentGlow)
                        .lineLimit(1)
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
                            message: "Adjust your impact, currency, or search filter to view scheduled releases.",
                            actionTitle: "Reset Filters"
                        ) {
                            impactFilter = .low
                            selectedCurrency = "ALL"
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
                    let nowEpoch = Date().timeIntervalSince1970
                    ForEach(filteredCalendar) { ev in
                        calendarEventCard(ev, nowEpoch: nowEpoch)
                            .id(ev.id)
                    }
                }
            }
        }
    }

    /// Decluttered Calendar Event Card (≤ 3 data points: Event + Impact, Time/Countdown, Actual/Forecast/Previous).
    /// Full surprise analysis, pair direction, and trade setup open in `NewsTradeAnalysisSheet`.
    private func calendarEventCard(_ ev: EconomicEvent, nowEpoch: TimeInterval) -> some View {
        let surprise = MacroSurpriseEngine.evaluateSurprise(event: ev, nowEpochSeconds: nowEpoch)
        let isHighlighted = (coordinator.highlightedNewsEventID == ev.id)
        let impactVisual: (icon: String, color: Color) = {
            switch ev.importance {
            case .high: return ("exclamationmark.circle.fill", theme.negative)
            case .medium: return ("minus.circle.fill", theme.warning)
            case .low: return ("circle.fill", theme.accentGlow)
            }
        }()

        return Button {
            selectedAnalysisTarget = .event(ev)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                // Data Point 1 (Identity + Impact) & Data Point 2 (Exact Time / Countdown)
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(impactVisual.color)
                        .frame(width: 3, height: 38)
                        .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Label("\(ev.currency) · \(ev.importance.rawValue.uppercased())", systemImage: impactVisual.icon)
                                .font(DesignTokens.Typography.caption.weight(.bold))
                                .foregroundStyle(impactVisual.color)
                                .lineLimit(1)

                            if ev.hasRevision {
                                Text("Revised")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.accentGlow)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, 2)
                                    .background(theme.accentSubtle, in: Capsule())
                            }
                        }

                        Text(ev.name)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    VStack(alignment: .trailing, spacing: 2) {
                        if ev.isExactClock {
                            HStack(spacing: 4) {
                                Image(systemName: "clock")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.accentGlow)
                                    .accessibilityHidden(true)
                                Text(
                                    TimeDisplayFormatter.formatDateTime(
                                        epochSeconds: ev.scheduledEpochSeconds,
                                        use24Hour: coordinator.settings.payload.use24HourTime,
                                        useUTC: coordinator.settings.payload.useUTCTimeZone
                                    )
                                )
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                            }

                            if !ev.isPublished && ev.scheduledEpochSeconds > nowEpoch {
                                let mins = Int(ceil((ev.scheduledEpochSeconds - nowEpoch) / 60.0))
                                Text(mins < 120 ? "in \(mins)m" : "in \(mins / 60)h \(mins % 60)m")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.accentGlow)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, 2)
                                    .background(theme.accentSubtle, in: Capsule())
                                    .lineLimit(1)
                            }
                        } else {
                            // Strict invariant: non-exact timeMode shows date only & suppresses countdown
                            Text(ev.scheduledDate.formatted(date: .abbreviated, time: .omitted))
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .lineLimit(1)
                            Text(ev.timeMode.rawValue.uppercased())
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                                .lineLimit(1)
                        }
                    }
                }

                // Data Point 3: Actual / Forecast / Previous Numeric Strip (nil stays "—", NEVER 0)
                let stripShape = RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    macroValueColumn(
                        title: "ACTUAL",
                        value: formatMacroNumber(ev.actual, unit: ev.unit, multiplier: ev.multiplier),
                        color: ev.isPublished ? theme.textPrimary : theme.textTertiary
                    )
                    Divider()
                        .frame(height: 28)
                        .overlay(theme.hairline)
                    macroValueColumn(
                        title: "FORECAST",
                        value: formatMacroNumber(ev.forecast, unit: ev.unit, multiplier: ev.multiplier),
                        color: theme.textPrimary
                    )
                    Divider()
                        .frame(height: 28)
                        .overlay(theme.hairline)
                    macroValueColumn(
                        title: "PREVIOUS",
                        value: formatMacroNumber(ev.revisedPrevious ?? ev.previous, unit: ev.unit, multiplier: ev.multiplier),
                        color: theme.textSecondary
                    )
                    Image(systemName: "chevron.right")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.sm)
                .background(theme.traySurface, in: stripShape)
                .overlay(stripShape.strokeBorder(theme.hairline, lineWidth: 0.75))

                // Active 5-minute post-news whipsaw safety warning (only when live)
                if let surp = surprise, surp.isInPostNewsWhipsawWindow {
                    Label("Whipsaw window active — wait for closed confirmation bar", systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.warning)
                        .lineLimit(2)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card, isHighlighted: isHighlighted)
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
                .font(DesignTokens.Typography.primaryValue.weight(.bold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - 2. Breaking Radar Section

    private var breakingRadarSection: some View {
        LazyVStack(spacing: DesignTokens.Spacing.sm) {
            // Crypto Fear & Greed Card (strictly Crypto-only)
            if coordinator.settings.payload.enabledMarkets.contains(.crypto),
               let fg = coordinator.fearGreed {
                fearGreedCard(fg)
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
                    newsCard(item)
                }
            }
        }
    }

    private func fearGreedCard(_ fg: FearGreedSnapshot) -> some View {
        let gaugeColor: Color = fg.value >= 60 ? theme.positive : (fg.value <= 40 ? theme.negative : theme.accent)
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
        .accessibilityLabel("Crypto Fear and Greed Index, \(fg.value), \(fg.classification)")
    }

    /// Decluttered Breaking News Card (≤ 3 data points: Sentiment + Source, Headline, Time + Primary Asset).
    /// Full affected assets, AI impact note, and News+Math setup open in `NewsTradeAnalysisSheet`.
    private func newsCard(_ item: BreakingNewsItem) -> some View {
        let sentimentVisual: (icon: String, color: Color) = {
            switch item.sentiment {
            case .bullish: return ("arrow.up.right", theme.positive)
            case .bearish: return ("arrow.down.right", theme.negative)
            case .volatileNeutral: return ("bolt.fill", theme.warning)
            }
        }()
        let timeText = TimeDisplayFormatter.formatShortTime(
            epochSeconds: item.publishedEpochSeconds,
            use24Hour: coordinator.settings.payload.use24HourTime,
            useUTC: coordinator.settings.payload.useUTCTimeZone
        )

        return Button {
            selectedAnalysisTarget = .article(item)
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                // Data Point 1: Sentiment + Source | Time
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
