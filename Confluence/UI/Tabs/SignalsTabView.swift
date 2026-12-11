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

public enum SignalsDeskMode: String, CaseIterable, Identifiable, Sendable {
    case mainSignals = "Signals"
    case scalpDesk = "Scalp Desk"

    public var id: String { rawValue }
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
    let onTap: () -> Void

    @Environment(\.designTheme) private var theme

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
        let changeColor = isPositive ? theme.positive : theme.negative
        let prefix = (asset.marketClass == .forex) ? "" : "$"
        let priceText: String = {
            guard let p = lastPrice else { return "—" }
            let prec = PriceFormatHelper.precision(for: asset.symbol, marketClass: asset.marketClass, referencePrice: p)
            return "\(prefix)\(prec.format(p))"
        }()
        let sparkValues: [Double] = {
            var pts = cachedCandles.suffix(20).map(\.close).filter { $0.isFinite && $0 > 0 }
            if let q = liveQuote?.price, q.isFinite, q > 0 {
                pts.append(q)
            }
            return pts
        }()

        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                Text(asset.symbol)
                    .font(DesignTokens.Typography.caption.weight(.bold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)

                HStack(alignment: .bottom, spacing: 4) {
                    Text(priceText)
                        .font(DesignTokens.Typography.compactValue.weight(.medium))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)

                    Spacer(minLength: 2)

                    VStack(alignment: .trailing, spacing: 1) {
                        MiniGlowingSparkline(values: sparkValues, accent: changePct != nil ? changeColor : theme.accentGlow)
                            .frame(width: 34, height: 18)
                        if let pct = changePct {
                            Text(String(format: "%+.1f%%", pct))
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .foregroundStyle(changeColor)
                                .lineLimit(1)
                                .minimumScaleFactor(0.8)
                        } else {
                            Text("—")
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(theme.textTertiary)
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, DesignTokens.Spacing.sm)
            .frame(maxWidth: .infinity, minHeight: 62, alignment: .leading)
            .sapphireGlassCard(cornerRadius: DesignTokens.Radius.inner)
            .containerRelativeFrame(.horizontal, count: 3, spacing: DesignTokens.Spacing.xs)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(asset.symbol), \(priceText)")
    }
}

private struct SignalsOverviewRowLeaf: View {
    let asset: AssetDescriptor
    let cachedCandles: [Candle]
    let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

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

        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(shortName)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: DesignTokens.Spacing.xxs)
            Text(price.map { prec.format($0) } ?? "—")
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let pct = changePct {
                let isUp = pct >= 0
                Text(String(format: "%+.1f%%", pct))
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(isUp ? theme.positive : theme.negative)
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

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var deskMode: SignalsDeskMode = .mainSignals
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
    @State private var searchQuery: String = ""
    @State private var isSearchVisible: Bool = false

    @State private var expandedSignalIDs: Set<String> = []
    @State private var chartSignal: TradeSignal?
    @State private var quickChartAsset: AssetDescriptor?
    @State private var sizerSignal: TradeSignal?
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

    private var visibleFilterCases: [SignalFeedFilter] {
        SignalFeedFilter.allCases.filter { $0 != .weak || coordinator.settings.payload.showWeakFilteredSignals }
    }

    public var body: some View {
        let now = feedValidityTick.timeIntervalSince1970
        let activeSearchQuery = trimmedSearchQuery
        let isScalpMode = (deskMode == .scalpDesk)

        // Skip Main feed sorting/filtering when viewing the isolated Scalp Desk
        let snapshot = isScalpMode
            ? (strongCount: 0, trapCount: 0, weakCount: 0, baseFiltered: [TradeSignal]())
            : computeFilteredSnapshot(from: coordinator.displaySignals, query: activeSearchQuery)
        let strongCount = snapshot.strongCount
        let trapCount = snapshot.trapCount
        let weakCount = snapshot.weakCount
        let baseFiltered = snapshot.baseFiltered

        let engineCfg = coordinator.settings.buildEngineConfig()
        let preNewsMins = engineCfg.pauseSignalsDuringPreNewsWindow ? engineCfg.preNewsBlackoutMinutesBefore : 0
        let postNewsMins = engineCfg.postNewsWhipsawMinutesAfter

        let journalStatusByCanonical = coordinator.journalCoordinator.statusByCanonicalKey
        let organized = isScalpMode
            ? SignalFeedOrganizedResult(entries: [], hiddenInvalidCount: 0, activeCount: 0, invalidCount: 0)
            : SignalFeedOrganizer.organize(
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
        let macroItems = isScalpMode
            ? [MacroCatalystTickerItem]()
            : SignalFeedOrganizer.buildMacroCatalystItems(
                signals: baseFiltered,
                imminentPreNews: coordinator.imminentPreNewsEvent,
                calendarEvents: coordinator.calendarEvents,
                nowEpochSeconds: now,
                postNewsWhipsawMinutes: postNewsMins
            )
        let visibleEntries = organized.entries

        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: DesignTokens.Spacing.md) {
                        // Hero Header matching signals.PNG (single unified header, zero duplicate nav bar)
                        SapphireScreenHeader(
                            systemImage: isScalpMode ? "bolt.fill" : "chart.line.uptrend.xyaxis",
                            title: isSelecting ? "Select (\(selectedFingerprints.count))" : (isScalpMode ? "Scalp Desk" : "Confluence"),
                            subtitle: isScalpMode ? "Aggressive Execution · 1m–5m" : "Confluence Terminal"
                        ) {
                            if isSelecting {
                                Button("Done") {
                                    exitSelectionMode()
                                }
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, DesignTokens.Spacing.md)
                                .frame(minHeight: 36)
                                .liquidGlassControl(.regular, in: Capsule(), interactive: true)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .buttonStyle(.plain)
                            } else {
                                HStack(spacing: DesignTokens.Spacing.xxs) {
                                    SapphireHeaderCircleButton(
                                        systemImage: "magnifyingglass",
                                        isActive: isSearchVisible || !searchQuery.isEmpty,
                                        accessibilityLabel: "Search pairs"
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

                                    overflowOptionsMenu(visibleCount: visibleEntries.count)
                                }
                            }
                        }

                        if isSearchVisible || !searchQuery.isEmpty {
                            SapphireInlineSearchBar(
                                text: $searchQuery,
                                prompt: "Search pair (BTC, XAU, EUR/USD)"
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

                        // 0. Top Mode Switcher (Signals | Scalp Desk — keeps 5-tab layout intact)
                        deskModeSwitcher

                        if isScalpMode {
                            ScalpDeskView(
                                coordinator: coordinator,
                                palette: palette,
                                onOpenScalpJournal: {
                                    coordinator.requestedStatsSubTab = 2
                                    onSelectTab(3)
                                }
                            )
                        } else {
                            // 1. Live Watchlist Ticker Strip (isolated per-symbol leaves)
                            watchlistTickerStrip

                            // 2. Timeframe + Category Picker + Filter Controls
                            feedControlStack(
                                strongCount: strongCount,
                                trapCount: trapCount,
                                weakCount: weakCount,
                                hiddenInvalidCount: organized.hiddenInvalidCount
                            )

                        // 3. Scan Error + Retry State
                        if let scanError = coordinator.lastScanError, !coordinator.isScanning {
                            scanErrorBanner(message: scanError)
                        }

                        // 4. Contextual Warnings (Macro Catalysts, Crisis Regime, Net Exposure)
                        if !macroItems.isEmpty {
                            macroCatalystStrip(items: macroItems)
                        }

                        if hasActiveCrisis {
                            statusAlertCard(
                                icon: "bolt.trianglebadge.exclamationmark.fill",
                                text: "Crisis volatility regime active — new strong entries paused.",
                                accent: theme.negative
                            )
                        }

                        if feedFilter == .strong && coordinator.netExposureSummary.hasConcentratedRisk {
                            netExposureBanner
                        }

                        // 5. Signals Feed (LazyVStack)
                        LazyVStack(spacing: DesignTokens.Spacing.sm) {
                            if coordinator.isScanning && baseFiltered.isEmpty {
                                ForEach(0..<3, id: \.self) { _ in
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
                                                        withAnimation(DesignTokens.Motion.quick) {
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
                                                withAnimation(DesignTokens.Motion.quick) { deleteAction() }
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
                                        preNewsBlackoutMinutes: preNewsMins,
                                        postNewsWhipsawMinutes: postNewsMins,
                                        groupedTimeframeOptions: tfOptions,
                                        referenceNowEpochSeconds: now,
                                        initialIsInvalid: entry.validityStatus.isInvalid
                                    )
                                    .id(sig.fingerprint)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: DesignTokens.Radius.card, style: .continuous)
                                            .strokeBorder(isHighlighted ? theme.accentGlow : Color.clear, lineWidth: isHighlighted ? 2.0 : 0)
                                    )
                                }
                            }
                        }

                            // 6. Bottom Dual Summary Cards (Market Overview + Active Alerts)
                            bottomDualSummaryCards
                        }
                    }
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .padding(.top, DesignTokens.Spacing.xs)
                    .padding(.bottom, DesignTokens.Spacing.xxl)
                }
                .themedCanvasBackground(isTabRoot: true)
                .refreshable {
                    if isScalpMode {
                        await coordinator.scanScalpMarkets()
                    } else {
                        await coordinator.scanAllMarkets()
                    }
                }
                .onAppear {
                    feedValidityTick = Date()
                    handlePendingDeepLink(coordinator.pendingDeepLink, proxy: proxy)
                }
                .onChange(of: coordinator.pendingDeepLink) { _, link in
                    if link != nil {
                        deskMode = .mainSignals
                    }
                    handlePendingDeepLink(link, proxy: proxy)
                }
                .onChange(of: coordinator.settings.payload.showWeakFilteredSignals) { _, showWeak in
                    if !showWeak && feedFilter == .weak {
                        feedFilter = .strong
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) {
                if isSelecting {
                    multiSelectActionBar(visibleFingerprints: Set(visibleEntries.map(\.primarySignal.fingerprint)))
                }
            }
            .confirmationDialog(
                "Delete \(selectedFingerprints.count) Selected Signal\(selectedFingerprints.count == 1 ? "" : "s")?",
                isPresented: $confirmDeleteSelected,
                titleVisibility: .visible
            ) {
                Button("Delete Selected (\(selectedFingerprints.count))", role: .destructive) {
                    withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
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
                    withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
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
                    withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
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
                    .environment(\.designTheme, theme)
                    .environment(\.confluencePalette, palette)
                    .preferredColorScheme(.dark)
            }
            .sheet(item: $quickChartAsset) { asset in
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
            .sheet(item: $sizerSignal) { sig in
                if let lv = coordinator.settings.displayLevels(for: sig) ?? sig.levels {
                    PositionSizeCalculatorSheet(
                        signal: sig,
                        activeLevels: lv,
                        coordinator: coordinator,
                        palette: palette
                    )
                    .environment(\.designTheme, theme)
                    .sapphireSheetBackdrop()
                }
            }
            .sheet(item: $orderFlowPayload) { payload in
                OrderFlowInsightSheet(
                    payload: payload,
                    palette: palette,
                    use24HourTime: coordinator.settings.payload.use24HourTime,
                    useUTCTimeZone: coordinator.settings.payload.useUTCTimeZone
                )
                .environment(\.designTheme, theme)
                .sapphireSheetBackdrop()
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
                .environment(\.designTheme, theme)
                .sapphireSheetBackdrop()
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

    // MARK: - Native Overflow Toolbar Menu

    private func overflowOptionsMenu(visibleCount: Int) -> some View {
        Menu {
            Button {
                Task {
                    if deskMode == .scalpDesk {
                        await coordinator.scanScalpMarkets()
                    } else {
                        await coordinator.scanAllMarkets()
                    }
                }
            } label: {
                Label(
                    deskMode == .scalpDesk ? "Scan Scalp Desk" : "Scan Live Markets",
                    systemImage: deskMode == .scalpDesk ? "bolt.fill" : "arrow.clockwise"
                )
            }
            .disabled(deskMode == .scalpDesk ? coordinator.isScalpScanning : coordinator.isScanning)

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

            Section("Card Density") {
                ForEach(CardDensity.allCases, id: \.self) { density in
                    Button {
                        coordinator.settings.payload.cardDensity = density
                    } label: {
                        if coordinator.settings.payload.cardDensity == density {
                            Label(density.rawValue, systemImage: "checkmark")
                        } else {
                            Text(density.rawValue)
                        }
                    }
                }
            }

            Divider()

            Button {
                activeOnly.toggle()
            } label: {
                Label(
                    activeOnly ? "Show Invalid Signals" : "Active Only (Hide Invalid)",
                    systemImage: activeOnly ? "eye" : "line.3.horizontal.decrease.circle"
                )
            }

            Button {
                groupByPair.toggle()
            } label: {
                Label(
                    groupByPair ? "Ungroup Timeframes" : "Group by Pair",
                    systemImage: groupByPair ? "rectangle.stack.badge.minus" : "rectangle.stack"
                )
            }

            Divider()

            Button {
                withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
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
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.16),
                                    Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.14),
                                    Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.34)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                )
                .liquidGlassControl(.regular, in: Circle(), interactive: true)
                .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Signal feed options")
    }

    // MARK: - 0. Signals | Scalp Desk Switcher (5-Tab Layout Intact)

    private var deskModeSwitcher: some View {
        SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                ForEach(SignalsDeskMode.allCases) { mode in
                    let isSelected = (deskMode == mode)
                    let iconName = (mode == .scalpDesk) ? "bolt.fill" : "dot.radiowaves.left.and.right"
                    Button {
                        guard deskMode != mode else { return }
                        let apply = {
                            if mode == .scalpDesk && isSelecting {
                                exitSelectionMode()
                            }
                            deskMode = mode
                        }
                        if reduceMotion {
                            apply()
                        } else {
                            withAnimation(DesignTokens.Motion.standard) { apply() }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: iconName)
                                .font(DesignTokens.Typography.caption.weight(.bold))
                            Text(mode.rawValue)
                                .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                .lineLimit(1)
                            if mode == .scalpDesk {
                                let activeScalps = coordinator.scalpJournalCoordinator.openTrackedSymbols.count
                                if activeScalps > 0 {
                                    Text("\(activeScalps)")
                                        .font(DesignTokens.Typography.caption.weight(.bold).monospacedDigit())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(
                                            Color.white.opacity(isSelected ? 0.24 : 0.14),
                                            in: Capsule()
                                        )
                                }
                            }
                        }
                        .foregroundStyle(isSelected ? .white : theme.textSecondary)
                        .frame(maxWidth: .infinity, minHeight: 38)
                        .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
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
    }

    // MARK: - 1. Watchlist Ticker Strip

    private var watchlistTickerStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(heroAssets) { asset in
                    SignalsWatchlistTickerChipLeaf(
                        asset: asset,
                        cachedCandles: coordinator.cachedCandles(for: asset.symbol),
                        livePriceService: coordinator.livePriceService
                    ) {
                        quickChartAsset = asset
                    }
                }
            }
        }
    }

    // MARK: - 2. Timeframe + Category + Filter Strip

    private func feedControlStack(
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

        return VStack(spacing: DesignTokens.Spacing.sm) {
            // Timeframe Selector Bar (Floating Glass Capsule + Glowing Sapphire Active Pill)
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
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
                .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            }

            // Strong / Traps (+ optional Weak) Toggle Capsule matching signals.PNG
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(visibleFilterCases) { f in
                        let isSelected = (feedFilter == f)
                        let count = countFor(f)
                        Button {
                            guard feedFilter != f else { return }
                            if reduceMotion {
                                feedFilter = f
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    feedFilter = f
                                }
                            }
                        } label: {
                            Text(count > 0 ? "\(f.chipLabel) (\(count))" : f.chipLabel)
                                .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium).monospacedDigit())
                                .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity, minHeight: 36)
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

            // Compact Horizontal Filter Chips (Floating Liquid Glass Capsules, all ≥ 44pt height)
            ScrollView(.horizontal, showsIndicators: false) {
                SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Menu {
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
                        } label: {
                            filterChipLabel(
                                title: sortOrder.shortChipLabel,
                                icon: sortOrder.iconName,
                                isActive: sortOrder == .validity
                            )
                        }
                        .accessibilityLabel("Sort signals: \(sortOrder.displayLabel)")

                        Button {
                            if reduceMotion {
                                activeOnly.toggle()
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    activeOnly.toggle()
                                }
                            }
                        } label: {
                            filterChipLabel(
                                title: activeOnly && hiddenInvalidCount > 0 ? "Active (\(hiddenInvalidCount) hidden)" : "Active Only",
                                icon: activeOnly ? "checkmark.circle.fill" : "circle",
                                isActive: activeOnly
                            )
                        }
                        .buttonStyle(.plain)

                        Button {
                            if reduceMotion {
                                groupByPair.toggle()
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    groupByPair.toggle()
                                }
                            }
                        } label: {
                            filterChipLabel(
                                title: "Group by Pair",
                                icon: groupByPair ? "rectangle.stack.fill" : "rectangle.stack",
                                isActive: groupByPair
                            )
                        }
                        .buttonStyle(.plain)

                        Menu {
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
                        } label: {
                            if let market = selectedMarket {
                                filterChipLabel(
                                    title: market.displayName,
                                    icon: "slider.horizontal.3",
                                    isActive: true
                                )
                            } else {
                                Image(systemName: "slider.horizontal.3")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.textSecondary)
                                    .frame(width: 34, height: 34)
                                    .liquidGlassControl(.regular, in: Circle(), interactive: true)
                                    .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                                    .contentShape(Rectangle())
                            }
                        }
                        .accessibilityLabel("Filter by market class")
                    }
                }
            }
        }
    }

    private func filterChipLabel(title: String, icon: String, isActive: Bool) -> some View {
        Label(title, systemImage: icon)
            .font(DesignTokens.Typography.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(isActive ? .white : theme.textSecondary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(minHeight: 34)
            .sapphireActivePill(isSelected: isActive, style: .sapphireGlow)
            .background {
                if !isActive {
                    Capsule().fill(Color.clear)
                }
            }
            .modifier(SignalsChipGlassModifier(isActive: isActive))
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .contentShape(Rectangle())
    }

    // MARK: - 3. Contextual Banners (Error, Macro, Crisis, Exposure)

    private func scanErrorBanner(message: String) -> some View {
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

    private func macroCatalystStrip(items: [MacroCatalystTickerItem]) -> some View {
        let hasUrgent = items.contains(where: \.isUrgent)
        let accent = hasUrgent ? theme.warning : theme.accent
        let headline = items.first?.text ?? ""

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Button {
                if reduceMotion {
                    isMacroTickerExpanded.toggle()
                } else {
                    withAnimation(DesignTokens.Motion.quick) {
                        isMacroTickerExpanded.toggle()
                    }
                }
            } label: {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: hasUrgent ? "exclamationmark.triangle.fill" : "calendar.badge.clock")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(accent)
                        .accessibilityHidden(true)

                    Text(headline)
                        .font(DesignTokens.Typography.caption.weight(.medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(isMacroTickerExpanded ? 3 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    if items.count > 1 {
                        Text("+\(items.count - 1)")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                    }

                    Image(systemName: "chevron.down")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .rotationEffect(.degrees(isMacroTickerExpanded ? 180 : 0))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            }
            .buttonStyle(.plain)

            if isMacroTickerExpanded {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    ForEach(items.dropFirst()) { item in
                        Text("• \(item.text)")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(item.isUrgent ? theme.warning : theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Button {
                        onSelectTab(1)
                    } label: {
                        Label("Open News & Calendar", systemImage: "arrow.right")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.accent)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    private func statusAlertCard(icon: String, text: String, accent: Color) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: icon)
                .font(DesignTokens.Typography.secondary.weight(.semibold))
                .foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(text)
                .font(DesignTokens.Typography.caption.weight(.medium))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(2)
            Spacer(minLength: 0)
        }
        .padding(DesignTokens.Spacing.sm)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    private var netExposureBanner: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Label("Net Exposure", systemImage: "point.3.connected.trianglepath.dotted")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.warning)
                ForEach(coordinator.netExposureSummary.concentratedClusters) { cluster in
                    Text(cluster.summaryBadge)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(theme.warning.opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.xs)
        }
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    // MARK: - 4. Bottom Dual Summary Cards

    private var bottomDualSummaryCards: some View {
        let alerts = liveActiveAlerts
        return HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Button {
                onSelectTab(2)
            } label: {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack {
                        Text("Markets")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }

                    ForEach(overviewAssets) { asset in
                        SignalsOverviewRowLeaf(
                            asset: asset,
                            cachedCandles: coordinator.cachedCandles(for: asset.symbol),
                            livePriceService: coordinator.livePriceService
                        )
                    }
                    Spacer(minLength: 0)
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            }
            .buttonStyle(.plain)

            Button {
                onSelectTab(coordinator.imminentPreNewsEvent != nil ? 1 : 3)
            } label: {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack {
                        Text("Active Alerts")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }

                    if alerts.isEmpty {
                        Text("No active volatility or pre-news warnings.")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(alerts.prefix(3)) { row in
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.title)
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(row.accent)
                                    .lineLimit(1)
                                Text(row.subtitle)
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(DesignTokens.Spacing.sm)
                .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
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
                title: isCrisis ? "Crisis Volatility" : "High Volatility",
                subtitle: isCrisis ? "Risk forced to reduce" : "Sharp price swings",
                accent: isCrisis ? theme.negative : theme.warning
            ))
        }
        if let shield = coordinator.imminentPreNewsEvent {
            out.append(ActiveAlertRow(
                id: "prenews-\(shield.event.id)",
                title: "Economic Event",
                subtitle: shield.badgeText,
                accent: theme.accent
            ))
        }
        if let trap = coordinator.activeTraps.first(where: \.isActionable) {
            out.append(ActiveAlertRow(
                id: "trap-\(trap.id)",
                title: "\(trap.symbol) · \(trap.direction.rawValue)",
                subtitle: trap.triggerKind.rawValue,
                accent: theme.warning
            ))
        }
        if let latestJournal = coordinator.journalCoordinator.allEntries.first {
            let accent: Color = latestJournal.status.isCountedWin
                ? theme.positive
                : (latestJournal.status == .loss ? theme.negative : theme.accent)
            out.append(ActiveAlertRow(
                id: "journal-\(latestJournal.id)",
                title: "Journal · \(latestJournal.status.badgeLabel)",
                subtitle: "\(latestJournal.symbol) (\(latestJournal.timeframe.displayLabel))",
                accent: accent
            ))
        }
        return out
    }

    // MARK: - 5. Control-Layer Floating Multi-Select Bar (Native Liquid Glass)

    private func multiSelectActionBar(visibleFingerprints visibleFPs: Set<String>) -> some View {
        let allVisibleSelected = !visibleFPs.isEmpty && visibleFPs.isSubset(of: selectedFingerprints)
        return HStack(spacing: DesignTokens.Spacing.xs) {
            Button {
                if allVisibleSelected {
                    selectedFingerprints.subtract(visibleFPs)
                } else {
                    selectedFingerprints.formUnion(visibleFPs)
                }
            } label: {
                Text(allVisibleSelected ? "Deselect All" : "Select All")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .padding(.horizontal, DesignTokens.Spacing.sm)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            }
            .buttonStyle(.plain)
            .disabled(visibleFPs.isEmpty)

            Spacer(minLength: DesignTokens.Spacing.xs)

            Button(role: .destructive) {
                confirmDeleteSelected = true
            } label: {
                Label("Delete (\(selectedFingerprints.count))", systemImage: "trash.fill")
                    .font(DesignTokens.Typography.secondary.weight(.semibold).monospacedDigit())
                    .foregroundStyle(theme.onStatusFill)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(
                        selectedFingerprints.isEmpty ? theme.textTertiary.opacity(0.4) : theme.negative,
                        in: Capsule()
                    )
            }
            .buttonStyle(.plain)
            .disabled(selectedFingerprints.isEmpty)
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .liquidGlassControl(
            .regular,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous),
            interactive: false
        )
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.bottom, DesignTokens.Spacing.xs)
    }

    // MARK: - 6. States (Loading, Active-Only Empty, Search Empty, Default Empty)

    private var skeletonCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(width: 120, height: 18)
                Spacer()
                RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(width: 56, height: 18)
            }
            RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                .fill(theme.surfaceElevated)
                .frame(height: 52)
            HStack(spacing: DesignTokens.Spacing.xs) {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(height: DesignTokens.Spacing.minHitTarget)
                RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    .fill(theme.surfaceElevated)
                    .frame(height: DesignTokens.Spacing.minHitTarget)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .nativeShimmer()
    }

    private func allHiddenByActiveOnlyView(hiddenCount: Int) -> some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .font(.title)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("No Active \(feedFilter.rawValue) Setups")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)
            Text("\(hiddenCount) \(hiddenCount == 1 ? "signal is" : "signals are") marked Invalid · Do Not Trade and hidden by Active Only.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                if reduceMotion {
                    activeOnly = false
                } else {
                    withAnimation(DesignTokens.Motion.quick) {
                        activeOnly = false
                    }
                }
            } label: {
                Text("Show Invalid Signals")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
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
        let otherMatches = visibleFilterCases.filter { $0 != feedFilter && matchCount(for: $0) > 0 }

        return VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "magnifyingglass")
                .font(.title)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("No \(feedFilter.rawValue) Matches for \"\(query)\"")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.center)

            if !otherMatches.isEmpty {
                let summary = otherMatches.map { "\(matchCount(for: $0)) in \($0.chipLabel)" }.joined(separator: " · ")
                Text("Matches available in \(summary).")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)

                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(otherMatches) { otherFilter in
                        Button {
                            feedFilter = otherFilter
                        } label: {
                            Text("\(otherFilter.chipLabel) (\(matchCount(for: otherFilter)))")
                                .font(DesignTokens.Typography.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(theme.accent)
                                .padding(.horizontal, DesignTokens.Spacing.sm)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(theme.accentSubtle, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text("Try searching by ticker (BTC, XAU, EURUSD) or clear the filter.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
            }

            Button {
                searchQuery = ""
            } label: {
                Text("Clear Search")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.onAccent)
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(theme.accent, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private var emptyStateView: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.largeTitle)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("No \(feedFilter.rawValue) Signals Yet")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
            Text("Confluence shows strictly live, closed-candle multi-strategy analysis — never placeholder signals. Run a live scan to evaluate your watchlist.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
            Button {
                Task { await coordinator.scanAllMarkets() }
            } label: {
                Label("Run Live Scan", systemImage: "play.fill")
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

    // MARK: - Helpers

    private func toggleExpanded(_ fingerprint: String) {
        withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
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
        withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
            isSelecting = false
            selectedFingerprints.removeAll()
        }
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
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.3)) {
                proxy.scrollTo(fp, anchor: .top)
            }
            try? await Task.sleep(for: .seconds(2.2))
            if coordinator.highlightedSignalFingerprint == fp {
                coordinator.highlightedSignalFingerprint = nil
            }
        }
    }
}

private struct SignalsChipGlassModifier: ViewModifier {
    let isActive: Bool

    func body(content: Content) -> some View {
        if isActive {
            content
        } else {
            content.liquidGlassControl(.regular, interactive: true)
        }
    }
}

private struct GlossarySheetQuery: Identifiable {
    let id = UUID()
    let query: String
}
