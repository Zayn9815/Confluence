import SwiftUI
import SignalEngine

public enum SignalFeedFilter: String, CaseIterable, Identifiable, Sendable {
    case strong = "Strong"
    case traps = "Traps"
    case weak = "Filtered"

    public var id: String { rawValue }

    /// Concise 390pt-safe label (no misleading `%` on raw confluence scores).
    public var chipLabel: String {
        switch self {
        case .strong: return "Strong"
        case .traps: return "Traps"
        case .weak: return "Filtered"
        }
    }
}

public enum SignalFeedSortOrder: String, CaseIterable, Identifiable, Sendable {
    case latest = "latest"
    case validity = "validity"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .latest: return "Latest First"
        case .validity: return "Valid First"
        }
    }

    public var shortChipLabel: String {
        switch self {
        case .latest: return "Latest"
        case .validity: return "Valid First"
        }
    }

    public var iconName: String {
        switch self {
        case .latest: return "clock.arrow.circlepath"
        case .validity: return "checkmark.shield"
        }
    }
}

// MARK: - Pure, Deterministic Feed Organizer (Latest/Validity Sorting, Search, Active Only, Group by Pair, Macro Ticker & Deep-Link)

public struct SignalFeedEntry: Identifiable, Sendable {
    public let id: String
    public let primarySignal: TradeSignal
    public let validityStatus: TradeValidityStatus
    public let groupedSignals: [TradeSignal]

    public init(
        id: String,
        primarySignal: TradeSignal,
        validityStatus: TradeValidityStatus,
        groupedSignals: [TradeSignal]
    ) {
        self.id = id
        self.primarySignal = primarySignal
        self.validityStatus = validityStatus
        self.groupedSignals = groupedSignals
    }
}

public struct SignalFeedOrganizedResult: Sendable {
    public let entries: [SignalFeedEntry]
    public let hiddenInvalidCount: Int
    public let activeCount: Int
    public let invalidCount: Int
}

public struct SignalFeedDeepLinkResolution: Sendable, Equatable {
    public let feedFilter: SignalFeedFilter
    public let shouldDisableActiveOnly: Bool
    public let selectedSymbol: String?
    public let selectedTimeframe: Timeframe?
}

public struct MacroCatalystTickerItem: Identifiable, Sendable, Equatable {
    public let id: String
    public let text: String
    public let isUrgent: Bool
}

public enum SignalFeedOrganizer {
    /// Matches pair symbol, display name, or market class with slash/hyphen-insensitive matching (`eurusd` -> `EUR/USD`).
    public static func matchesPairQuery(_ query: String, signal: TradeSignal) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        let qRaw = trimmed.lowercased()
        if signal.symbol.lowercased().contains(qRaw)
            || signal.displayName.lowercased().contains(qRaw)
            || signal.marketClass.displayName.lowercased().contains(qRaw) {
            return true
        }
        let qNorm = normalizeSearchToken(qRaw)
        guard !qNorm.isEmpty else { return false }
        return normalizeSearchToken(signal.symbol).contains(qNorm)
            || normalizeSearchToken(signal.displayName).contains(qNorm)
    }

    private static func normalizeSearchToken(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text.lowercased() {
            if ch != "/" && ch != "-" && ch != "_" && !ch.isWhitespace {
                out.append(ch)
            }
        }
        return out
    }

    /// Canonical chronological anchor matching the card's `Given ...` generation timestamp,
    /// falling back to `barCloseEpochSeconds` ONLY when `generatedAtEpochSeconds` is non-finite or `<= 0`.
    private static func effectiveSignalTimestamp(for signal: TradeSignal) -> TimeInterval {
        if signal.generatedAtEpochSeconds.isFinite && signal.generatedAtEpochSeconds > 0 {
            return signal.generatedAtEpochSeconds
        }
        return signal.barCloseEpochSeconds
    }

    /// Organizes signals by user-selected order (`latest` generated timestamp first vs. live `validity` ranking),
    /// optionally hides invalid setups (`activeOnly`), and optionally collapses multi-timeframe duplicates
    /// for the same symbol into a single grouped card (`groupByPair`).
    /// Strictly read-only & non-mutating: reads non-observed quote snapshots so live ticks never trigger full-feed redraws.
    public static func organize(
        signals: [TradeSignal],
        quotesBySymbol: [String: LivePriceQuote],
        trackedSymbols: Set<String>,
        calendarEvents: [EconomicEvent],
        journalStatusByCanonical: [String: JournalTradeStatus],
        outcomeByFingerprint: [String: SignalOutcomeRecord],
        configuredMinimumRiskReward: Double,
        preNewsBlackoutMinutes: Int = 15,
        postNewsWhipsawMinutes: Int = 5,
        activeOnly: Bool,
        groupByPair: Bool,
        selectedTimeframeBySymbol: [String: Timeframe],
        nowEpochSeconds: TimeInterval,
        sortOrder: SignalFeedSortOrder = .validity
    ) -> SignalFeedOrganizedResult {
        var assessed: [(signal: TradeSignal, status: TradeValidityStatus)] = []
        assessed.reserveCapacity(signals.count)

        var sessionStatusBySymbol: [String: MarketSessionStatus] = [:]
        var activeCount = 0
        var invalidCount = 0

        for sig in signals {
            let quote = quotesBySymbol[sig.symbol]
            let isTracked = trackedSymbols.contains(sig.symbol)
            let sessionStatus: MarketSessionStatus
            if let cached = sessionStatusBySymbol[sig.symbol] {
                sessionStatus = cached
            } else {
                let computed: MarketSessionStatus
                if let desc = WatchlistDefaults.descriptor(for: sig.symbol) {
                    computed = SessionCalendar.sessionStatus(asset: desc, at: nowEpochSeconds)
                } else {
                    computed = SessionCalendar.sessionStatus(marketClass: sig.marketClass, at: nowEpochSeconds)
                }
                sessionStatusBySymbol[sig.symbol] = computed
                sessionStatus = computed
            }

            let context = TradeValidityContext(
                nowEpochSeconds: nowEpochSeconds,
                liveQuotePrice: quote?.price,
                liveQuoteEpochSeconds: quote?.asOfEpochSeconds,
                isLiveFeedTracked: isTracked,
                isMarketOpen: sessionStatus.isOpen,
                marketClosedReason: sessionStatus.closedReason,
                calendarEvents: calendarEvents,
                linkedJournalStatus: journalStatusByCanonical[CanonicalSignalKey.make(for: sig)],
                linkedOutcomeStatus: outcomeByFingerprint[sig.fingerprint]?.status,
                configuredMinimumRiskReward: configuredMinimumRiskReward,
                maxQuoteStalenessSeconds: 60.0,
                preNewsBlackoutMinutes: preNewsBlackoutMinutes,
                postNewsWhipsawMinutes: postNewsWhipsawMinutes
            )
            let verdict = TradeValidityEvaluator.evaluate(signal: sig, context: context).status
            if verdict.isInvalid {
                invalidCount += 1
            } else {
                activeCount += 1
            }
            assessed.append((sig, verdict))
        }

        assessed.sort { lhs, rhs in
            switch sortOrder {
            case .latest:
                let lhsAnchor = Self.effectiveSignalTimestamp(for: lhs.signal)
                let rhsAnchor = Self.effectiveSignalTimestamp(for: rhs.signal)
                if abs(lhsAnchor - rhsAnchor) > 1e-6 {
                    return lhsAnchor > rhsAnchor
                }
                if abs(lhs.signal.barCloseEpochSeconds - rhs.signal.barCloseEpochSeconds) > 1e-6 {
                    return lhs.signal.barCloseEpochSeconds > rhs.signal.barCloseEpochSeconds
                }
                if lhs.status.sortRank != rhs.status.sortRank {
                    return lhs.status.sortRank < rhs.status.sortRank
                }
                if abs(lhs.signal.confidencePercent - rhs.signal.confidencePercent) > 1e-6 {
                    return lhs.signal.confidencePercent > rhs.signal.confidencePercent
                }
                if lhs.signal.timeframe.seconds != rhs.signal.timeframe.seconds {
                    return lhs.signal.timeframe.seconds < rhs.signal.timeframe.seconds
                }
                return lhs.signal.fingerprint < rhs.signal.fingerprint

            case .validity:
                if lhs.status.sortRank != rhs.status.sortRank {
                    return lhs.status.sortRank < rhs.status.sortRank
                }
                if abs(lhs.signal.confidencePercent - rhs.signal.confidencePercent) > 1e-6 {
                    return lhs.signal.confidencePercent > rhs.signal.confidencePercent
                }
                let lhsAnchor = Self.effectiveSignalTimestamp(for: lhs.signal)
                let rhsAnchor = Self.effectiveSignalTimestamp(for: rhs.signal)
                if abs(lhsAnchor - rhsAnchor) > 1e-6 {
                    return lhsAnchor > rhsAnchor
                }
                if lhs.signal.timeframe.seconds != rhs.signal.timeframe.seconds {
                    return lhs.signal.timeframe.seconds < rhs.signal.timeframe.seconds
                }
                return lhs.signal.fingerprint < rhs.signal.fingerprint
            }
        }

        let visible: [(signal: TradeSignal, status: TradeValidityStatus)]
        let hiddenInvalidCount: Int
        if activeOnly {
            visible = assessed.filter { !$0.status.isInvalid }
            hiddenInvalidCount = invalidCount
        } else {
            visible = assessed
            hiddenInvalidCount = 0
        }

        if !groupByPair {
            let entries = visible.map { item in
                SignalFeedEntry(
                    id: item.signal.fingerprint,
                    primarySignal: item.signal,
                    validityStatus: item.status,
                    groupedSignals: [item.signal]
                )
            }
            return SignalFeedOrganizedResult(
                entries: entries,
                hiddenInvalidCount: hiddenInvalidCount,
                activeCount: activeCount,
                invalidCount: invalidCount
            )
        }

        // Collapse multi-timeframe duplicates by symbol while preserving user-selected ordering.
        var pairOrder: [String] = []
        var itemsBySymbol: [String: [(signal: TradeSignal, status: TradeValidityStatus)]] = [:]
        for item in visible {
            if itemsBySymbol[item.signal.symbol] == nil {
                pairOrder.append(item.signal.symbol)
            }
            itemsBySymbol[item.signal.symbol, default: []].append(item)
        }

        var entries: [SignalFeedEntry] = []
        entries.reserveCapacity(pairOrder.count)

        for symbol in pairOrder {
            guard let group = itemsBySymbol[symbol], let best = group.first else { continue }

            // Deduplicate by timeframe keeping the highest-ranked signal per timeframe.
            var bestByTF: [Timeframe: (signal: TradeSignal, status: TradeValidityStatus)] = [:]
            for item in group {
                if bestByTF[item.signal.timeframe] == nil {
                    bestByTF[item.signal.timeframe] = item
                }
            }
            let sortedByTF = bestByTF.values.sorted { $0.signal.timeframe.seconds < $1.signal.timeframe.seconds }
            let preferredTF = selectedTimeframeBySymbol[symbol]
            let chosen = preferredTF.flatMap { tf in bestByTF[tf] } ?? best

            entries.append(SignalFeedEntry(
                id: chosen.signal.fingerprint,
                primarySignal: chosen.signal,
                validityStatus: chosen.status,
                groupedSignals: sortedByTF.map(\.signal)
            ))
        }

        return SignalFeedOrganizedResult(
            entries: entries,
            hiddenInvalidCount: hiddenInvalidCount,
            activeCount: activeCount,
            invalidCount: invalidCount
        )
    }

    /// Consolidates repeating macro catalyst banners across signals and active calendar windows into one
    /// deduplicated list for the collapsible top ticker.
    public static func buildMacroCatalystItems(
        signals: [TradeSignal],
        imminentPreNews: PreNewsShieldStatus?,
        calendarEvents: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        postNewsWhipsawMinutes: Int = 5
    ) -> [MacroCatalystTickerItem] {
        var out: [MacroCatalystTickerItem] = []
        var seenNormalized: Set<String> = []

        func appendUnique(id: String, text: String, isUrgent: Bool) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let key = trimmed.lowercased()
            guard !seenNormalized.contains(key) else { return }
            seenNormalized.insert(key)
            out.append(MacroCatalystTickerItem(id: id, text: trimmed, isUrgent: isUrgent))
        }

        if let shield = imminentPreNews {
            let label = shield.isBlackoutActive
                ? "\(shield.badgeText) · Pre-News Shield ON"
                : shield.badgeText
            appendUnique(id: "shield-\(shield.event.id)", text: label, isUrgent: shield.isBlackoutActive)
        }

        var exposedCurrencies: Set<String> = ["USD"]
        for sig in signals {
            exposedCurrencies.formUnion(TradeValidityEvaluator.resolvedExposedCurrencies(for: sig))
        }
        if let whipsaw = MacroSurpriseEngine.postNewsWhipsaw(
            for: exposedCurrencies,
            events: calendarEvents,
            nowEpochSeconds: nowEpochSeconds,
            whipsawMinutesAfter: postNewsWhipsawMinutes,
            minimumImportance: .high
        ) {
            appendUnique(id: "whipsaw-\(whipsaw.event.id)", text: whipsaw.badgeText, isUrgent: true)
        }

        for sig in signals {
            if let pre = sig.preNewsBadge {
                appendUnique(id: "pre-\(pre.lowercased())", text: pre, isUrgent: true)
            }
            if let post = sig.postNewsCatalystBadge {
                appendUnique(id: "post-\(post.lowercased())", text: post, isUrgent: false)
            }
        }

        return out
    }

    /// Resolves tab filter, `Active Only` override, and grouped-pair timeframe selection so notification
    /// deep-links always reveal and scroll to the target signal card.
    public static func resolveDeepLink(
        fingerprint: String,
        category: SignalCategory?,
        allSignals: [TradeSignal],
        currentActiveOnly: Bool
    ) -> SignalFeedDeepLinkResolution {
        let target = allSignals.first { $0.fingerprint == fingerprint }
        let effectiveCategory = target?.category ?? category

        let resolvedFilter: SignalFeedFilter
        switch effectiveCategory {
        case .trapAlert:
            resolvedFilter = .traps
        case .weakSignal:
            resolvedFilter = .weak
        case .strongSignal, .none:
            resolvedFilter = .strong
        }

        return SignalFeedDeepLinkResolution(
            feedFilter: resolvedFilter,
            shouldDisableActiveOnly: currentActiveOnly,
            selectedSymbol: target?.symbol,
            selectedTimeframe: target?.timeframe
        )
    }
}

// MARK: - Isolated Live Quote Leaf Views (Zero Full-Feed Redraws on Ticks)

private struct SignalsWatchlistTickerChipLeaf: View {
    let asset: AssetDescriptor
    let cachedCandles: [Candle]
    let livePriceService: LivePriceService
    let palette: ConfluencePalette
    let onTap: () -> Void

    var body: some View {
        let liveQuote = livePriceService.slot(for: asset.symbol).quote
        let lastPrice = liveQuote?.price ?? cachedCandles.last?.close
        let changePct: Double? = {
            if let qPct = liveQuote?.changePercent, qPct.isFinite {
                return qPct
            }
            guard let first = cachedCandles.first?.open, first > 0, let last = lastPrice else { return nil }
            return ((last - first) / first) * 100.0
        }()
        let isPositive = (changePct ?? 0) >= 0
        let prefix = (asset.marketClass == .forex) ? "" : "$"
        let priceText: String = {
            guard let p = lastPrice else { return "—" }
            let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: p)
            return "\(prefix)\(prec.format(p))"
        }()

        Button(action: onTap) {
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
}

private struct SignalsOverviewRowLeaf: View {
    let asset: AssetDescriptor
    let cachedCandles: [Candle]
    let livePriceService: LivePriceService
    let palette: ConfluencePalette

    var body: some View {
        let price = livePriceService.slot(for: asset.symbol).quote?.price ?? cachedCandles.last?.close
        let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: price)
        let changePct: Double? = {
            guard let p = price, p > 0, let anchor = cachedCandles.suffix(24).first?.open, anchor > 0 else { return nil }
            let pct = ((p - anchor) / anchor) * 100.0
            return pct.isFinite ? pct : nil
        }()
        let shortName: String = {
            if asset.symbol.hasSuffix("/USDT") { return String(asset.symbol.dropLast(5)) }
            if asset.symbol == "US500" { return "S&P 500" }
            if asset.symbol == "NAS100" { return "Nasdaq" }
            return asset.symbol
        }()

        HStack(spacing: 5) {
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
}

// MARK: - Signals Feed Tab View

public struct SignalsTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette
    let isTabActive: Bool
    let onSelectTab: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedMarket: MarketClass? = nil // nil == All
    @State private var feedFilter: SignalFeedFilter = .strong
    /// Keeps `Invalid · Do Not Trade` cards visible & sunk by default (`false`).
    @State private var activeOnly: Bool = false
    /// Default `.latest` puts the newest generated signals first; switchable anytime to `.validity`.
    @AppStorage("confluence.signals.sortOrder") private var sortOrderRawValue: String = SignalFeedSortOrder.latest.rawValue
    /// Optional multi-timeframe pair grouping collapsing duplicate timeframes into one card.
    @AppStorage("confluence.signals.groupByPair") private var groupByPair: Bool = false
    @State private var selectedGroupedTimeframeByPair: [String: Timeframe] = [:]
    @State private var isMacroTickerExpanded: Bool = false
    @State private var isSearchPresented: Bool = false
    @State private var searchQuery: String = ""
    @FocusState private var isSearchFieldFocused: Bool

    @State private var expandedSignalIDs: Set<String> = []
    @State private var chartSignal: TradeSignal?
    @State private var quickChartAsset: AssetDescriptor?
    @State private var sizerSignal: TradeSignal?
    @State private var riskTicketSignal: TradeSignal?
    @State private var orderFlowPayload: OrderFlowSheetPayload?
    @State private var glossaryQuery: GlossarySheetQuery?
    /// Single coarse 30s tick for feed validity ordering & macro ticker freshness (zero per-card 1s timers).
    @State private var feedValidityTick: Date = Date()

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

    private var sortOrder: SignalFeedSortOrder {
        SignalFeedSortOrder(rawValue: sortOrderRawValue) ?? .latest
    }

    private var trimmedSearchQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func categoryMatches(_ sig: TradeSignal, filter: SignalFeedFilter) -> Bool {
        guard sig.confidencePercent >= 50.0 else { return false }
        if let market = selectedMarket, sig.marketClass != market {
            return false
        }
        let query = trimmedSearchQuery
        if !query.isEmpty && !SignalFeedOrganizer.matchesPairQuery(query, signal: sig) {
            return false
        }
        let strongFloor = max(70.0, coordinator.settings.payload.minimumConfidencePercent)
        switch filter {
        case .strong: return sig.category == .strongSignal && sig.confidencePercent >= strongFloor
        case .traps: return sig.category == .trapAlert && sig.confidencePercent >= 50.0
        case .weak: return sig.category == .weakSignal && sig.confidencePercent >= 50.0
        }
    }

    private var filteredSignals: [TradeSignal] {
        coordinator.displaySignals.filter { categoryMatches($0, filter: feedFilter) }
    }

    private var hasActiveCrisis: Bool {
        let now = feedValidityTick.timeIntervalSince1970
        let activeTF = coordinator.settings.payload.entryTimeframe
        return coordinator.signals.contains { sig in
            sig.regime == .crisis
            && sig.timeframe == activeTF
            && (now - sig.barCloseEpochSeconds) <= max(activeTF.seconds * 3.0, 7_200.0)
        }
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

    private var trackedSymbolsSnapshot: Set<String> {
        guard coordinator.livePriceService.isForegroundActive else { return [] }
        let tradFiOn = coordinator.settings.payload.tradFiLiveFeedMode != .off
        let cryptoOn = coordinator.settings.payload.cryptoLiveFeedMode != .off
        return Set(coordinator.livePriceService.activeSymbols.filter { sym in
            let isCrypto = WatchlistDefaults.descriptor(for: sym)?.marketClass == .crypto
            return isCrypto ? cryptoOn : tradFiOn
        })
    }

    private func computeFilteredSnapshot(
        from allDisplaySignals: [TradeSignal],
        query activeSearchQuery: String
    ) -> (strongCount: Int, trapCount: Int, weakCount: Int, baseFiltered: [TradeSignal]) {
        var strongCount = 0
        var trapCount = 0
        var weakCount = 0
        var baseFiltered: [TradeSignal] = []
        baseFiltered.reserveCapacity(allDisplaySignals.count)

        let strongFloor = max(70.0, coordinator.settings.payload.minimumConfidencePercent)
        for sig in allDisplaySignals {
            guard sig.confidencePercent >= 50.0 else { continue }
            if let market = selectedMarket, sig.marketClass != market { continue }
            if !activeSearchQuery.isEmpty && !SignalFeedOrganizer.matchesPairQuery(activeSearchQuery, signal: sig) {
                continue
            }
            switch sig.category {
            case .strongSignal:
                guard sig.confidencePercent >= strongFloor else { continue }
                strongCount += 1
                if feedFilter == .strong { baseFiltered.append(sig) }
            case .trapAlert:
                trapCount += 1
                if feedFilter == .traps { baseFiltered.append(sig) }
            case .weakSignal:
                weakCount += 1
                if feedFilter == .weak { baseFiltered.append(sig) }
            }
        }

        return (strongCount, trapCount, weakCount, baseFiltered)
    }

    public var body: some View {
        let now = feedValidityTick.timeIntervalSince1970
        let activeSearchQuery = trimmedSearchQuery
        let snapshot = computeFilteredSnapshot(from: coordinator.displaySignals, query: activeSearchQuery)
        let strongCount = snapshot.strongCount
        let trapCount = snapshot.trapCount
        let weakCount = snapshot.weakCount
        let baseFiltered = snapshot.baseFiltered

        let engineCfg = coordinator.settings.buildEngineConfig()
        let preNewsMins = engineCfg.pauseSignalsDuringPreNewsWindow ? engineCfg.preNewsBlackoutMinutesBefore : 0
        let postNewsMins = engineCfg.postNewsWhipsawMinutesAfter

        let journalStatusByCanonical = coordinator.journalCoordinator.statusByCanonicalKey
        let organized = SignalFeedOrganizer.organize(
            signals: baseFiltered,
            quotesBySymbol: coordinator.livePriceService.quotes,
            trackedSymbols: trackedSymbolsSnapshot,
            calendarEvents: coordinator.calendarEvents,
            journalStatusByCanonical: journalStatusByCanonical,
            outcomeByFingerprint: coordinator.outcomeBySignalId,
            configuredMinimumRiskReward: coordinator.settings.payload.minimumRiskReward,
            preNewsBlackoutMinutes: preNewsMins,
            postNewsWhipsawMinutes: postNewsMins,
            activeOnly: activeOnly,
            groupByPair: groupByPair,
            selectedTimeframeBySymbol: selectedGroupedTimeframeByPair,
            nowEpochSeconds: now,
            sortOrder: sortOrder
        )
        let macroItems = SignalFeedOrganizer.buildMacroCatalystItems(
            signals: baseFiltered,
            imminentPreNews: coordinator.imminentPreNewsEvent,
            calendarEvents: coordinator.calendarEvents,
            nowEpochSeconds: now,
            postNewsWhipsawMinutes: postNewsMins
        )
        let visibleEntries = organized.entries

        NavigationStack {
            ZStack {
                ObsidianSovereignBackdropView(palette: palette)

                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 12) {
                            // 1. Zero-Clip 390pt Header (Confluence + Scan pill + Search + Bell + Menu)
                            if isSelecting {
                                selectionHeaderBar
                            } else {
                                editorialHeader(visibleCount: visibleEntries.count)
                            }

                            if !isSelecting && (isSearchPresented || !activeSearchQuery.isEmpty) {
                                inlinePairSearchBar
                                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }

                            // 2. Horizontal Scrolling Watchlist Ticker Chips (Isolated per-symbol live leaves)
                            liquidWatchlistTickerStrip

                            // 3. Timeframe Capsule Bar + Category Tabs + Sort / Active Only / Group by Pair Strip
                            timeframeAndFilterRibbon(
                                strongCount: strongCount,
                                trapCount: trapCount,
                                weakCount: weakCount,
                                hiddenInvalidCount: organized.hiddenInvalidCount
                            )

                            // 4. Consolidated Collapsible Macro Catalysts Ticker (zero repeating card banners)
                            if !macroItems.isEmpty {
                                macroCatalystTicker(items: macroItems)
                            }

                            if coordinator.didStoreFallbackToInMemory {
                                compactAlertBanner(
                                    icon: "externaldrive.badge.exclamationmark",
                                    text: "Temporary storage mode active — restart app to restore disk persistence.",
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

                            // 5. Signals Feed (LazyVStack, Latest First or Valid First)
                            LazyVStack(spacing: 14) {
                                if coordinator.isScanning && baseFiltered.isEmpty {
                                    ForEach(0..<2, id: \.self) { _ in
                                        skeletonCard
                                    }
                                } else if visibleEntries.isEmpty && organized.hiddenInvalidCount > 0 {
                                    allHiddenByActiveOnlyView(hiddenCount: organized.hiddenInvalidCount)
                                } else if visibleEntries.isEmpty && !activeSearchQuery.isEmpty {
                                    noSearchMatchesView(
                                        query: activeSearchQuery,
                                        strongCount: strongCount,
                                        trapCount: trapCount,
                                        weakCount: weakCount
                                    )
                                } else if visibleEntries.isEmpty {
                                    emptyStateView
                                } else {
                                    ForEach(visibleEntries) { entry in
                                        let sig = entry.primarySignal
                                        let isHighlighted = (coordinator.highlightedSignalFingerprint == sig.fingerprint)
                                        let isRowSelected = selectedFingerprints.contains(sig.fingerprint)
                                        let brokerOffset = coordinator.settings.brokerOffset(for: sig.symbol)
                                        let adjLevels = coordinator.settings.displayLevels(for: sig)
                                        let isBrokerAdj = coordinator.settings.payload.showBrokerAdjustedLevels && brokerOffset != nil
                                        let linkedJournalStatus = journalStatusByCanonical[CanonicalSignalKey.make(for: sig)]
                                        let tfOptions: [SignalTimeframeOption] = groupByPair && entry.groupedSignals.count > 1
                                            ? entry.groupedSignals.map { optionSig in
                                                SignalTimeframeOption(
                                                    id: optionSig.fingerprint,
                                                    timeframe: optionSig.timeframe,
                                                    isSelected: optionSig.timeframe == sig.timeframe,
                                                    onSelect: {
                                                        if reduceMotion {
                                                            selectedGroupedTimeframeByPair[sig.symbol] = optionSig.timeframe
                                                        } else {
                                                            withAnimation(.snappy(duration: 0.18)) {
                                                                selectedGroupedTimeframeByPair[sig.symbol] = optionSig.timeframe
                                                            }
                                                        }
                                                    }
                                                )
                                            }
                                            : []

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
                                            onOpenRiskTicket: {
                                                riskTicketSignal = sig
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
                                            preNewsBlackoutMinutes: preNewsMins,
                                            postNewsWhipsawMinutes: postNewsMins,
                                            groupedTimeframeOptions: tfOptions,
                                            referenceNowEpochSeconds: now,
                                            initialIsInvalid: entry.validityStatus.isInvalid,
                                            isTakenByUser: coordinator.isTradeTaken(for: sig),
                                            onToggleTaken: {
                                                coordinator.toggleTradeTaken(for: sig)
                                            },
                                            backfireAICritiqueText: coordinator.backfireAICritiqueByFingerprint[sig.fingerprint],
                                            canRequestAICritique: coordinator.canRequestBackfireAICritique,
                                            onRequestAICritique: {
                                                await coordinator.requestBackfireAICritique(for: sig)
                                            }
                                        )
                                        .id(sig.fingerprint)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                                .strokeBorder(isHighlighted ? palette.champagneGold : Color.clear, lineWidth: isHighlighted ? 2.0 : 0)
                                        )
                                    }
                                }
                            }

                            // 6. Bottom Dual Summary Cards (Market Overview + Active Alerts)
                            bottomDualSummaryCards
                                .padding(.top, 2)
                        }
                        .padding(.horizontal, 14)
                        .padding(.top, 6)
                        .padding(.bottom, isSelecting ? 86 : 16)
                    }
                    .contentMargins(.bottom, 112, for: .scrollContent)
                    .refreshable {
                        await coordinator.scanAllMarkets()
                    }
                    .onAppear {
                        feedValidityTick = Date()
                        coordinator.livePriceService.acquire(
                            owner: "signals_ticker",
                            symbols: heroAssets.map(\.symbol)
                        )
                        handlePendingDeepLink(coordinator.pendingDeepLink, proxy: proxy)
                    }
                    .onDisappear {
                        coordinator.livePriceService.release(owner: "signals_ticker")
                    }
                    .onChange(of: coordinator.settings.payload.watchlistSymbols) { _, _ in
                        coordinator.livePriceService.acquire(
                            owner: "signals_ticker",
                            symbols: heroAssets.map(\.symbol)
                        )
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
                    multiSelectActionBar(visibleFingerprints: Set(visibleEntries.map(\.primarySignal.fingerprint)))
                        .padding(.bottom, 92)
                }
            }
            .confirmationDialog(
                "Delete \(selectedFingerprints.count) Selected Signal\(selectedFingerprints.count == 1 ? "" : "s")?",
                isPresented: $confirmDeleteSelected,
                titleVisibility: .visible
            ) {
                Button("Delete Selected (\(selectedFingerprints.count))", role: .destructive) {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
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
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        let fps = Set(baseFiltered.map(\.fingerprint))
                        coordinator.deleteSignals(fingerprints: fps)
                        expandedSignalIDs.subtract(fps)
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
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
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
            .sheet(item: $riskTicketSignal) { sig in
                if let lv = coordinator.settings.displayLevels(for: sig) ?? sig.levels {
                    let isAdj = coordinator.settings.payload.showBrokerAdjustedLevels
                        && coordinator.settings.brokerOffset(for: sig.symbol) != nil
                    BrokerRiskTicketSheet(
                        signal: sig,
                        activeLevels: lv,
                        isBrokerAdjusted: isAdj,
                        coordinator: coordinator,
                        palette: palette,
                        onOpenFullSizer: {
                            sizerSignal = sig
                        }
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
            .task(id: isTabActive) {
                guard isTabActive else { return }
                while !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(30))
                    if !Task.isCancelled {
                        feedValidityTick = Date()
                    }
                }
            }
        }
    }

    // MARK: - 1. Zero-Clip 390pt Header

    private func editorialHeader(visibleCount: Int) -> some View {
        let isDarkActive = (coordinator.settings.payload.appearanceMode == .dark)
            || (coordinator.settings.payload.appearanceMode == .system && colorScheme == .dark)
        let isSearchActive = isSearchPresented || !trimmedSearchQuery.isEmpty

        return HStack(spacing: 8) {
            Text("Confluence")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.74)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                // Zero-clip Scan Pill Button (fixedSize prevents "S..." truncation on 390pt)
                Button {
                    Task { await coordinator.scanAllMarkets() }
                } label: {
                    HStack(spacing: 5) {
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
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .frame(height: 36)
                    .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.10)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .buttonStyle(.plain)
                .disabled(coordinator.isScanning)
                .accessibilityLabel("Scan live markets")

                // Pair Search Button
                Button {
                    if isSearchPresented && trimmedSearchQuery.isEmpty {
                        dismissPairSearch()
                    } else {
                        if reduceMotion {
                            isSearchPresented = true
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                isSearchPresented = true
                            }
                        }
                        isSearchFieldFocused = true
                    }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(isSearchActive ? palette.champagneGold : palette.primaryInk)
                        .frame(width: 36, height: 36)
                        .sovereignGlassCard(
                            palette: palette,
                            accent: isSearchActive ? palette.champagneGold : nil,
                            cornerRadius: 18,
                            glowIntensity: 0.10
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Search signals by pair")

                // Notification Bell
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
                                .foregroundStyle(palette.onDestructiveInk)
                                .padding(.horizontal, 4.5)
                                .padding(.vertical, 1.5)
                                .background(palette.shortCrimson, in: Capsule())
                                .offset(x: 4, y: -3)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Notifications, \(coordinator.unreadNotificationCount) unread")

                // Overflow Menu (Light/Dark + Sort Order + Feed Toggles + Select + Delete)
                Menu {
                    Button {
                        coordinator.settings.toggleDarkLightMode(currentlyDark: isDarkActive)
                    } label: {
                        Label(isDarkActive ? "Switch to Opal Light" : "Switch to Prism Dark", systemImage: isDarkActive ? "sun.max.fill" : "moon.stars.fill")
                    }

                    Divider()

                    Section("Sort Signals") {
                        ForEach(SignalFeedSortOrder.allCases) { option in
                            Button {
                                sortOrderRawValue = option.rawValue
                            } label: {
                                if sortOrder == option {
                                    Label(option.displayLabel, systemImage: "checkmark")
                                } else {
                                    Label(option.displayLabel, systemImage: option.iconName)
                                }
                            }
                        }
                    }

                    Divider()

                    Button {
                        activeOnly.toggle()
                    } label: {
                        Label(activeOnly ? "Show Invalid Signals" : "Active Only (Hide Invalid)", systemImage: activeOnly ? "eye" : "line.3.horizontal.decrease.circle")
                    }

                    Button {
                        groupByPair.toggle()
                    } label: {
                        Label(groupByPair ? "Ungroup Timeframes" : "Group by Pair", systemImage: groupByPair ? "rectangle.stack.badge.minus" : "rectangle.stack")
                    }

                    Divider()

                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                            isSelecting = true
                            selectedFingerprints.removeAll()
                        }
                    } label: {
                        Label("Select Signals", systemImage: "checkmark.circle")
                    }
                    .disabled(visibleCount == 0)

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

    private var inlinePairSearchBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(trimmedSearchQuery.isEmpty ? palette.secondaryInk : palette.champagneGold)

            TextField("Search pair (BTC, XAU, EUR/USD…)", text: $searchQuery)
                .font(.subheadline)
                .foregroundStyle(palette.primaryInk)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .focused($isSearchFieldFocused)

            if !searchQuery.isEmpty {
                Button {
                    searchQuery = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.tertiaryInk)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search query")
            }

            Button("Cancel") {
                dismissPairSearch()
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.champagneGold)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .sovereignGlassCard(
            palette: palette,
            accent: !trimmedSearchQuery.isEmpty ? palette.champagneGold : nil,
            cornerRadius: 16,
            glowIntensity: 0.12
        )
    }

    private func dismissPairSearch() {
        isSearchFieldFocused = false
        if reduceMotion {
            searchQuery = ""
            isSearchPresented = false
        } else {
            withAnimation(.snappy(duration: 0.2)) {
                searchQuery = ""
                isSearchPresented = false
            }
        }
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

    // MARK: - 2. Horizontal Scrolling Watchlist Ticker Strip (Isolated Leaf Views)

    private var liquidWatchlistTickerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(heroAssets) { asset in
                    SignalsWatchlistTickerChipLeaf(
                        asset: asset,
                        cachedCandles: coordinator.cachedCandles(for: asset.symbol),
                        livePriceService: coordinator.livePriceService,
                        palette: palette
                    ) {
                        quickChartAsset = asset
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 3. Timeframe Capsule Bar, Zero-Clip Category Tabs & Feed Toggles

    private func timeframeAndFilterRibbon(
        strongCount: Int,
        trapCount: Int,
        weakCount: Int,
        hiddenInvalidCount: Int
    ) -> some View {
        func countFor(_ filter: SignalFeedFilter) -> Int {
            switch filter {
            case .strong: return strongCount
            case .traps: return trapCount
            case .weak: return weakCount
            }
        }

        return VStack(spacing: 9) {
            // Row A: Frosted Glass Timeframe Capsule Bar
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

            // Row B: Zero-Clip Category Tabs (Strong | Traps | Filtered)
            HStack(spacing: 6) {
                ForEach(SignalFeedFilter.allCases.filter { $0 != .weak || coordinator.settings.payload.showWeakFilteredSignals }) { f in
                    let isSelected = (feedFilter == f)
                    let count = countFor(f)
                    Button {
                        if reduceMotion {
                            feedFilter = f
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                feedFilter = f
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(f.chipLabel)
                                .font(.caption.weight(isSelected ? .bold : .semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                                    .foregroundStyle(isSelected ? palette.champagneGold : palette.secondaryInk)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(
                                        Capsule().fill(palette.champagneGold.opacity(isSelected ? 0.16 : 0.08))
                                    )
                                    .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.isLight ? Color.white.opacity(0.92) : palette.elevatedSurface.opacity(0.95))
                                    .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.45), lineWidth: 0.9))
                                    .shadow(color: Color.black.opacity(palette.isLight ? 0.06 : 0.25), radius: 6, y: 2)
                            } else {
                                Capsule()
                                    .fill(palette.elevatedSurface.opacity(0.45))
                                    .overlay(Capsule().strokeBorder(palette.border.opacity(0.55), lineWidth: 0.6))
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }

            // Row C: Compact Feed Controls (Sort Order + Active Only + Group by Pair + Market/Density Filter)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    // Sort Order Menu Pill (Latest First default vs. Valid First)
                    Menu {
                        ForEach(SignalFeedSortOrder.allCases) { option in
                            Button {
                                if reduceMotion {
                                    sortOrderRawValue = option.rawValue
                                } else {
                                    withAnimation(.snappy(duration: 0.2)) {
                                        sortOrderRawValue = option.rawValue
                                    }
                                }
                            } label: {
                                if sortOrder == option {
                                    Label(option.displayLabel, systemImage: "checkmark")
                                } else {
                                    Label(option.displayLabel, systemImage: option.iconName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: sortOrder.iconName)
                                .font(.system(size: 10.5, weight: .bold))
                            Text(sortOrder.shortChipLabel)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                        }
                        .foregroundStyle(sortOrder == .validity ? palette.onAccentInk : palette.champagneGold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            sortOrder == .validity
                                ? palette.champagneGold
                                : palette.champagneGold.opacity(palette.isLight ? 0.12 : 0.14),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(
                                sortOrder == .validity ? palette.champagneGold : palette.champagneGold.opacity(0.45),
                                lineWidth: 0.75
                            )
                        )
                    }
                    .accessibilityLabel("Sort signals: \(sortOrder.displayLabel)")

                    // Active Only Toggle (default OFF so Invalid cards remain visible & sunk)
                    Button {
                        if reduceMotion {
                            activeOnly.toggle()
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                activeOnly.toggle()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: activeOnly ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 10.5, weight: .bold))
                            Text(activeOnly && hiddenInvalidCount > 0 ? "Active Only (\(hiddenInvalidCount) hidden)" : "Active Only")
                                .font(.caption2.weight(.semibold).monospacedDigit())
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(activeOnly ? palette.onAccentInk : palette.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            activeOnly ? palette.champagneGold : palette.elevatedSurface.opacity(0.78),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(activeOnly ? palette.champagneGold : palette.border, lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.plain)

                    // Group by Pair Toggle (multi-timeframe collapse)
                    Button {
                        if reduceMotion {
                            groupByPair.toggle()
                        } else {
                            withAnimation(.snappy(duration: 0.2)) {
                                groupByPair.toggle()
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: groupByPair ? "rectangle.stack.fill" : "rectangle.stack")
                                .font(.system(size: 10.5, weight: .bold))
                            Text("Group by Pair")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(groupByPair ? palette.onAccentInk : palette.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            groupByPair ? palette.champagneGold : palette.elevatedSurface.opacity(0.78),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().strokeBorder(groupByPair ? palette.champagneGold : palette.border, lineWidth: 0.7)
                        )
                    }
                    .buttonStyle(.plain)

                    // Market Class & Card Density Menu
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
                        HStack(spacing: 4) {
                            Image(systemName: "line.3.horizontal.decrease.circle")
                                .font(.system(size: 11, weight: .semibold))
                            Text(selectedMarket?.displayName ?? "All Markets")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(selectedMarket != nil ? palette.champagneGold : palette.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(palette.elevatedSurface.opacity(0.78), in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(selectedMarket != nil ? palette.champagneGold.opacity(0.6) : palette.border, lineWidth: 0.7)
                        )
                    }
                    .accessibilityLabel("Filter markets and card density")
                }
                .padding(.vertical, 1)
            }
        }
    }

    // MARK: - 4. Consolidated Collapsible Top Macro Catalysts Ticker

    private func macroCatalystTicker(items: [MacroCatalystTickerItem]) -> some View {
        let hasUrgent = items.contains(where: \.isUrgent)
        let accent = hasUrgent ? palette.trapAmber : palette.champagneGold
        let headline = items.first?.text ?? ""

        return VStack(alignment: .leading, spacing: 8) {
            Button {
                if reduceMotion {
                    isMacroTickerExpanded.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        isMacroTickerExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: hasUrgent ? "exclamationmark.shield.fill" : "calendar.badge.clock")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)

                    Text("Macro")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .fixedSize(horizontal: true, vertical: false)

                    Text("\(items.count)")
                        .font(.system(size: 9.5, weight: .bold).monospacedDigit())
                        .foregroundStyle(palette.onAccentInk)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(accent, in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)

                    if !isMacroTickerExpanded {
                        Text(headline)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.secondaryInk)
                        .rotationEffect(.degrees(isMacroTickerExpanded ? 180 : 0))
                        .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: isMacroTickerExpanded)
                }
            }
            .buttonStyle(.plain)

            if isMacroTickerExpanded {
                Divider().overlay(palette.hairlineDivider)
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(items) { item in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(item.isUrgent ? palette.trapAmber : palette.champagneGold)
                                .frame(width: 5, height: 5)
                                .padding(.top, 5)
                            Text(item.text)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.primaryInk)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    HStack {
                        Spacer()
                        Button {
                            onSelectTab(1)
                        } label: {
                            HStack(spacing: 4) {
                                Text("Open Economic Calendar")
                                    .font(.caption2.weight(.bold))
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .foregroundStyle(palette.champagneGold)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .sovereignGlassCard(palette: palette, accent: accent, cornerRadius: 13, glowIntensity: 0.14)
    }

    // MARK: - 6. Bottom Dual Summary Cards (Market Overview + Active Alerts)

    private var bottomDualSummaryCards: some View {
        let alerts = liveActiveAlerts

        return HStack(alignment: .top, spacing: 10) {
            // Left: Market Overview (Isolated per-symbol live leaves)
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
                            SignalsOverviewRowLeaf(
                                asset: asset,
                                cachedCandles: coordinator.cachedCandles(for: asset.symbol),
                                livePriceService: coordinator.livePriceService,
                                palette: palette
                            )
                        }
                    }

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
                                .foregroundStyle(palette.onDestructiveInk)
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

    private struct ActiveAlertRow: Identifiable {
        let id: String
        let title: String
        let subtitle: String
        let accent: Color
    }

    private var liveActiveAlerts: [ActiveAlertRow] {
        var out: [ActiveAlertRow] = []

        let now = feedValidityTick.timeIntervalSince1970
        let activeTF = coordinator.settings.payload.entryTimeframe
        let recentActiveSignals = coordinator.signals.filter { sig in
            sig.timeframe == activeTF && (now - sig.barCloseEpochSeconds) <= max(activeTF.seconds * 3.0, 7_200.0)
        }
        if recentActiveSignals.contains(where: { $0.regime == .crisis || $0.regime == .highVol }) {
            let isCrisis = recentActiveSignals.contains(where: { $0.regime == .crisis })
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

    private func multiSelectActionBar(visibleFingerprints visibleFPs: Set<String>) -> some View {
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
        let resolution = SignalFeedOrganizer.resolveDeepLink(
            fingerprint: fp,
            category: category,
            allSignals: coordinator.signals,
            currentActiveOnly: activeOnly
        )
        selectedMarket = nil
        searchQuery = ""
        isSearchPresented = false
        isSearchFieldFocused = false
        feedFilter = resolution.feedFilter
        if resolution.shouldDisableActiveOnly {
            activeOnly = false
        }
        if let sym = resolution.selectedSymbol, let tf = resolution.selectedTimeframe {
            selectedGroupedTimeframeByPair[sym] = tf
        }
        coordinator.highlightedSignalFingerprint = fp
        coordinator.pendingDeepLink = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) {
                proxy.scrollTo(fp, anchor: .top)
            }
            try? await Task.sleep(for: .seconds(2.2))
            if coordinator.highlightedSignalFingerprint == fp {
                coordinator.highlightedSignalFingerprint = nil
            }
        }
    }

    private func allHiddenByActiveOnlyView(hiddenCount: Int) -> some View {
        VStack(spacing: 11) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(palette.champagneGold)
            Text("No Active \(feedFilter.rawValue) Setups Right Now")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryInk)
                .multilineTextAlignment(.center)
            Text("\(hiddenCount) \(hiddenCount == 1 ? "signal is" : "signals are") currently marked Invalid · Do Not Trade and hidden by Active Only.")
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)
                .multilineTextAlignment(.center)
            Button {
                if reduceMotion {
                    activeOnly = false
                } else {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeOnly = false
                    }
                }
            } label: {
                Text("Show Invalid Signals")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.onAccentInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.champagneGold, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 18, glowIntensity: 0.14)
    }

    private func noSearchMatchesView(
        query: String,
        strongCount: Int,
        trapCount: Int,
        weakCount: Int
    ) -> some View {
        func matchCount(for filter: SignalFeedFilter) -> Int {
            switch filter {
            case .strong: return strongCount
            case .traps: return trapCount
            case .weak: return weakCount
            }
        }
        let showWeak = coordinator.settings.payload.showWeakFilteredSignals
        let otherMatches: [SignalFeedFilter] = SignalFeedFilter.allCases.filter { filter in
            if filter == .weak && !showWeak { return false }
            return filter != feedFilter && matchCount(for: filter) > 0
        }

        return VStack(spacing: 11) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(palette.champagneGold)
            Text("No \(feedFilter.rawValue) Matches for \"\(query)\"")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryInk)
                .multilineTextAlignment(.center)

            if !otherMatches.isEmpty {
                let summary = otherMatches
                    .map { "\(matchCount(for: $0)) in \($0.chipLabel)" }
                    .joined(separator: " · ")
                Text("Found matches in other tabs: \(summary).")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .multilineTextAlignment(.center)

                HStack(spacing: 8) {
                    ForEach(otherMatches) { otherFilter in
                        Button {
                            if reduceMotion {
                                feedFilter = otherFilter
                            } else {
                                withAnimation(.snappy(duration: 0.2)) {
                                    feedFilter = otherFilter
                                }
                            }
                        } label: {
                            Text("\(otherFilter.chipLabel) (\(matchCount(for: otherFilter)))")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(palette.champagneGold)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(palette.champagneGold.opacity(palette.isLight ? 0.12 : 0.16), in: Capsule())
                                .overlay(Capsule().strokeBorder(palette.champagneGold.opacity(0.45), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("Try searching by ticker (e.g. BTC, XAU, EURUSD) or clear the filter.")
                    .font(.caption)
                    .foregroundStyle(palette.secondaryInk)
                    .multilineTextAlignment(.center)
            }

            Button {
                dismissPairSearch()
            } label: {
                Text("Clear Search")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.onAccentInk)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(palette.champagneGold, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 2)
        }
        .padding(22)
        .frame(maxWidth: .infinity)
        .sovereignGlassCard(palette: palette, accent: palette.champagneGold, cornerRadius: 18, glowIntensity: 0.14)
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
