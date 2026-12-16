import Foundation
import SignalEngine

public struct MacroNewsRefreshResult: Sendable {
    public let calendarEvents: [EconomicEvent]?
    public let calendarClusters: [MacroClusterImpulse]?
    public let calendarSourceLabel: String?
    public let calendarHealthy: Bool?
    public let calendarLatencyMs: Double?
    public let breakingNews: [BreakingNewsItem]?
    public let fearGreed: FearGreedSnapshot?
    public let newsHealthy: Bool?
    public let newsLatencyMs: Double?
    public let refreshedAt: Date
}

public struct NewsTradeCoordinatorResult: Sendable {
    public let evaluation: NewsTradeEvaluation
    public let sanitizedEntryCandles: [Candle]
    public let providerName: String
    public let regime: MarketRegime?
    public let usedFallbackCache: Bool
    public let diagnosticWarning: String?
}

/// Actor owning token-guarded Economic Calendar & Breaking News refreshes, per-symbol positioning caches,
/// interactive News + Math trade evaluations, and AI breaking-news impact summaries.
public actor MacroNewsCoordinator {
    public static let refreshTTLSeconds: TimeInterval = 900.0
    public static let positioningCacheTTLSeconds: TimeInterval = 900.0

    private let http: URLSessionHTTPClient
    private let calendarService: EconomicCalendarService
    private let newsService: BreakingNewsService
    private let cryptoRouter: CryptoOHLCVRouter
    private let tradFiRouter: TradFiOHLCVRouter
    private let okxPositioning: OKXPositioningAdapter
    private let cftcCOT: CFTCCOTAdapter
    private let orderFlowAdapter: CryptoOrderFlowAdapter
    private let geminiClient: GeminiJudgeClient
    private let deepseekClient: OpenAICompatibleJudgeClient
    private let openRouterClient: OpenAICompatibleJudgeClient

    private var lastRefreshAt: Date?
    private var refreshGeneration: UInt64 = 0
    private var activeRefreshTask: Task<MacroNewsRefreshResult?, Never>?
    private var cachedPositioningBySymbol: [String: CachedPositioningSnapshot] = [:]

    public init(
        http: URLSessionHTTPClient,
        calendarService: EconomicCalendarService,
        newsService: BreakingNewsService,
        cryptoRouter: CryptoOHLCVRouter,
        tradFiRouter: TradFiOHLCVRouter,
        okxPositioning: OKXPositioningAdapter,
        cftcCOT: CFTCCOTAdapter,
        orderFlowAdapter: CryptoOrderFlowAdapter,
        geminiClient: GeminiJudgeClient,
        deepseekClient: OpenAICompatibleJudgeClient,
        openRouterClient: OpenAICompatibleJudgeClient
    ) {
        self.http = http
        self.calendarService = calendarService
        self.newsService = newsService
        self.cryptoRouter = cryptoRouter
        self.tradFiRouter = tradFiRouter
        self.okxPositioning = okxPositioning
        self.cftcCOT = cftcCOT
        self.orderFlowAdapter = orderFlowAdapter
        self.geminiClient = geminiClient
        self.deepseekClient = deepseekClient
        self.openRouterClient = openRouterClient
    }

    // MARK: - Token-Guarded Macro & Breaking News Refresh

    /// Refreshes Economic Calendar & Breaking News on a 15-minute TTL with monotonic generation tokens
    /// so overlapping/forced refreshes never clobber `activeRefreshTask` or poison `lastRefreshAt`.
    /// - Parameter maxWaitSeconds:
    ///   - `nil`: await the refresh in full.
    ///   - `<= 0`: start refresh if stale and return `nil` immediately (caller may observe via `awaitActiveRefresh()`).
    ///   - `> 0`: wait up to `maxWaitSeconds` for completion before returning `nil` while refresh finishes in background.
    public func refreshIfStale(
        calendarEnabled: Bool,
        breakingNewsEnabled: Bool,
        calendarCurrentlyEmpty: Bool,
        force: Bool = false,
        maxWaitSeconds: TimeInterval? = nil
    ) async -> MacroNewsRefreshResult? {
        guard calendarEnabled || breakingNewsEnabled else { return nil }

        let now = Date()
        let isStale: Bool = {
            if force { return true }
            if calendarEnabled && calendarCurrentlyEmpty { return true }
            guard let last = lastRefreshAt else { return true }
            return now.timeIntervalSince(last) >= Self.refreshTTLSeconds
        }()

        if !isStale && activeRefreshTask == nil {
            return nil
        }

        if activeRefreshTask == nil || force {
            refreshGeneration &+= 1
            let token = refreshGeneration
            activeRefreshTask?.cancel()

            let calSvc = self.calendarService
            let newsSvc = self.newsService

            let task = Task<MacroNewsRefreshResult?, Never> { [weak self] in
                guard !Task.isCancelled else {
                    await self?.completeRefreshTask(token: token, succeeded: false)
                    return nil
                }

                let finnhubKey = await KeychainStore.shared.read(.finnhubAPIKey)

                var calEvents: [EconomicEvent]?
                var calClusters: [MacroClusterImpulse]?
                var calSource: String?
                var calHealthy: Bool?
                var calLatency: Double?
                var didAnyFeedSucceed = false

                if calendarEnabled {
                    let calStart = Date()
                    let calResult = await calSvc.fetchCalendarEvents(minimumImportance: .medium)
                    let calMs = Date().timeIntervalSince(calStart) * 1000.0
                    guard !Task.isCancelled else {
                        await self?.completeRefreshTask(token: token, succeeded: false)
                        return nil
                    }
                    let nowEpoch = Date().timeIntervalSince1970
                    calEvents = calResult.events
                    calClusters = MacroSurpriseEngine.buildClusters(events: calResult.events, nowEpochSeconds: nowEpoch)
                    calSource = calResult.sourceLabel
                    calHealthy = !calResult.events.isEmpty
                    calLatency = calMs
                    if !calResult.events.isEmpty {
                        didAnyFeedSucceed = true
                    }
                }

                var newsItems: [BreakingNewsItem]?
                var fgSnap: FearGreedSnapshot?
                var newsHealthy: Bool?
                var newsLatency: Double?

                if breakingNewsEnabled {
                    let newsStart = Date()
                    let newsRes = await newsSvc.fetchNewsAndSentiment(finnhubAPIKey: finnhubKey)
                    let newsMs = Date().timeIntervalSince(newsStart) * 1000.0
                    guard !Task.isCancelled else {
                        await self?.completeRefreshTask(token: token, succeeded: false)
                        return nil
                    }
                    newsItems = newsRes.items
                    fgSnap = newsRes.fearGreed
                    newsHealthy = !newsRes.items.isEmpty
                    newsLatency = newsMs
                    if !newsRes.items.isEmpty || newsRes.fearGreed != nil {
                        didAnyFeedSucceed = true
                    }
                }

                let completedAt = Date()
                await self?.completeRefreshTask(token: token, succeeded: didAnyFeedSucceed)

                return MacroNewsRefreshResult(
                    calendarEvents: calEvents,
                    calendarClusters: calClusters,
                    calendarSourceLabel: calSource,
                    calendarHealthy: calHealthy,
                    calendarLatencyMs: calLatency,
                    breakingNews: newsItems,
                    fearGreed: fgSnap,
                    newsHealthy: newsHealthy,
                    newsLatencyMs: newsLatency,
                    refreshedAt: completedAt
                )
            }
            activeRefreshTask = task
        }

        guard let task = activeRefreshTask else { return nil }

        guard let limit = maxWaitSeconds else {
            return await task.value
        }
        guard limit > 0 else {
            return nil
        }

        return await withTaskGroup(of: MacroNewsRefreshResult?.self) { group in
            group.addTask {
                await task.value
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(limit))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    /// Awaits any currently running background macro/news refresh so callers that returned early
    /// on a foreground timeout can still apply the finished snapshot on `@MainActor`.
    public func awaitActiveRefresh() async -> MacroNewsRefreshResult? {
        guard let task = activeRefreshTask else { return nil }
        return await task.value
    }

    private func completeRefreshTask(token: UInt64, succeeded: Bool) {
        guard refreshGeneration == token else { return }
        activeRefreshTask = nil
        if succeeded {
            lastRefreshAt = Date()
        }
    }

    // MARK: - Per-Symbol Positioning Cache

    public func updatePositioningCache(_ map: [String: CachedPositioningSnapshot]) {
        for (sym, snap) in map {
            cachedPositioningBySymbol[sym] = snap
        }
    }

    public func updatePositioning(_ snapshot: CachedPositioningSnapshot, for symbol: String) {
        cachedPositioningBySymbol[symbol] = snapshot
    }

    public func cachedPositioning(for symbol: String) -> CachedPositioningSnapshot? {
        cachedPositioningBySymbol[symbol]
    }

    public func allCachedPositioning() -> [String: CachedPositioningSnapshot] {
        cachedPositioningBySymbol
    }

    public func clearPositioningCache() {
        cachedPositioningBySymbol.removeAll(keepingCapacity: false)
    }

    // MARK: - Interactive News + Math Trade Evaluation

    public func evaluateNewsTrade(
        summary: NewsMarketSummary,
        asset: AssetDescriptor,
        entryTF: Timeframe,
        htfTF: Timeframe,
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference,
        positioningOn: Bool,
        engineConfig: EngineConfig,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem],
        fearGreed: FearGreedSnapshot?,
        fallbackCandlesMatchingEntryTF: [Candle],
        fallbackProviderName: String?,
        cache: MarketDataCacheAndReplayService
    ) async -> NewsTradeCoordinatorResult {
        var entryCandles: [Candle] = []
        var htfCandles: [Candle] = []
        var providerName = "Cached Feed"
        var entryVerifiedClockSkewSeconds: TimeInterval? = nil
        var usedFallbackCache = false
        var diagnosticWarning: String? = nil

        do {
            if asset.marketClass == .crypto {
                if htfTF.seconds > entryTF.seconds {
                    async let eTask = cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        primary: cryptoPrimary
                    )
                    async let hTask = cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: htfTF,
                        primary: cryptoPrimary
                    )
                    let (eRes, hRes) = try await (eTask, hTask)
                    entryCandles = eRes.candles
                    htfCandles = hRes.candles
                    providerName = eRes.providerName
                    entryVerifiedClockSkewSeconds = eRes.verifiedClockSkewSeconds
                } else {
                    let eRes = try await cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        primary: cryptoPrimary
                    )
                    entryCandles = eRes.candles
                    htfCandles = []
                    providerName = eRes.providerName
                    entryVerifiedClockSkewSeconds = eRes.verifiedClockSkewSeconds
                }
            } else {
                if htfTF.seconds > entryTF.seconds {
                    async let eTask = tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        preference: tradFiPref
                    )
                    async let hTask = tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: htfTF,
                        preference: tradFiPref
                    )
                    let (eRes, hRes) = try await (eTask, hTask)
                    entryCandles = eRes.candles
                    htfCandles = hRes.candles
                    providerName = eRes.providerName
                    entryVerifiedClockSkewSeconds = eRes.verifiedClockSkewSeconds
                } else {
                    let eRes = try await tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        preference: tradFiPref
                    )
                    entryCandles = eRes.candles
                    htfCandles = []
                    providerName = eRes.providerName
                    entryVerifiedClockSkewSeconds = eRes.verifiedClockSkewSeconds
                }
            }
        } catch {
            // Honest fallback strictly to cached candles matching `entryTF`
            usedFallbackCache = true
            let cachedBars = await cache.candles(for: asset.symbol, timeframe: entryTF)
            if !cachedBars.isEmpty {
                entryCandles = cachedBars
                let cachedProv = await cache.provider(for: asset.symbol, timeframe: entryTF) ?? "Cached Feed"
                providerName = "\(cachedProv) (Cached)"
            } else if !fallbackCandlesMatchingEntryTF.isEmpty {
                entryCandles = fallbackCandlesMatchingEntryTF
                let baseProv = fallbackProviderName ?? "Cached Feed"
                providerName = "\(baseProv) (Cached)"
            }
            if htfTF.seconds > entryTF.seconds {
                htfCandles = await cache.candles(for: asset.symbol, timeframe: htfTF)
            }
            diagnosticWarning = "News analysis live candle fetch failed for \(asset.symbol): \(error.localizedDescription)"
        }

        let positioning = await ScanExecutionEngine.fetchPositioningFeeds(
            asset: asset,
            entryTF: entryTF,
            positioningOn: positioningOn,
            enabledStrategies: engineConfig.enabledStrategies,
            okxPositioning: okxPositioning,
            cftcCOT: cftcCOT
        )
        let okxSnap = positioning.okx
        let cotRecords = positioning.cot
        if okxSnap != nil || !cotRecords.isEmpty {
            cachedPositioningBySymbol[asset.symbol] = CachedPositioningSnapshot(
                okx: okxSnap,
                cot: cotRecords,
                fetchedAtEpochSeconds: Date().timeIntervalSince1970
            )
        }

        let fallbackSkew = await http.estimatedClockSkewSeconds()
        let resolvedClock = ScanExecutionEngine.resolveServerClock(
            verifiedClockSkewSeconds: entryVerifiedClockSkewSeconds,
            nowLocalEpochSeconds: Date().timeIntervalSince1970,
            fallbackClockSkewSeconds: fallbackSkew
        )
        let serverNow = resolvedClock.serverNow

        var cryptoOF: OrderFlowSnapshot? = nil
        if engineConfig.isOrderFlowEnabled && asset.marketClass == .crypto {
            if let existing = await cache.orderFlow(for: asset.symbol),
               (serverNow - existing.timestampEpochSeconds) <= 15.0 {
                cryptoOF = existing
            } else if let fresh = await orderFlowAdapter.fetchSnapshot(symbol: asset.symbol, assetClass: .crypto) {
                cryptoOF = fresh
                await cache.storeOrderFlow(fresh, for: asset.symbol)
            }
        }

        let sanitizedEntry = CandleHygieneEngine.sanitize(
            rawCandles: entryCandles,
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: entryTF,
            providerName: providerName,
            serverNowEpochSeconds: serverNow,
            clockSkewSeconds: resolvedClock.clockSkew,
            enforceMinimumBars: false,
            asset: asset
        )
        if !usedFallbackCache && !sanitizedEntry.candles.isEmpty {
            await cache.storeCandles(sanitizedEntry.candles, for: asset.symbol, timeframe: entryTF, providerName: providerName)
        }
        let regime = sanitizedEntry.candles.isEmpty
            ? nil
            : MarketRegimeClassifier.classify(
                candles: sanitizedEntry.candles,
                marketClass: asset.marketClass,
                timeframe: entryTF
            ).regime

        let eval = NewsTradeAnalyzer.evaluateTrade(
            summary: summary,
            asset: asset,
            rawEntryCandles: entryCandles,
            rawHTFCandles: htfCandles,
            timeframe: entryTF,
            htfTimeframe: htfTF,
            okxDerivatives: okxSnap,
            cftcCOTRecords: cotRecords,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: asset.marketClass == .crypto ? fearGreed : nil,
            config: engineConfig,
            dataProvider: providerName,
            serverNowEpochSeconds: serverNow,
            orderFlowSnapshot: cryptoOF
        )

        return NewsTradeCoordinatorResult(
            evaluation: eval,
            sanitizedEntryCandles: sanitizedEntry.candles,
            providerName: providerName,
            regime: regime,
            usedFallbackCache: usedFallbackCache,
            diagnosticWarning: diagnosticWarning
        )
    }

    // MARK: - AI Breaking News Summary

    public func summarizeBreakingNewsImpact(
        headline: String,
        affectedAssets: [String],
        provider: AIProviderOption,
        apiKey: String,
        dailyLimit: Int,
        modelID: String
    ) async throws -> String {
        let client = aiClient(for: provider)
        return try await client.summarizeBreakingImpact(
            headline: headline,
            affectedAssets: affectedAssets,
            apiKey: apiKey,
            dailyLimit: dailyLimit,
            modelID: modelID
        )
    }

    private func aiClient(for provider: AIProviderOption) -> any AIJudgeClient {
        switch provider {
        case .gemini: return geminiClient
        case .deepseek: return deepseekClient
        case .openrouter: return openRouterClient
        }
    }

    /// Nearest upcoming exact-clock high-impact event within 60 minutes across all active watchlist assets.
    public nonisolated static func imminentPreNewsEvent(
        for assets: [AssetDescriptor],
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> PreNewsShieldStatus? {
        var earliest: PreNewsShieldStatus? = nil
        for asset in assets {
            if let shield = MacroSurpriseEngine.preNewsShield(
                for: asset,
                events: events,
                nowEpochSeconds: nowEpochSeconds,
                blackoutMinutesBefore: 15,
                bannerHorizonMinutes: 60,
                minimumImportance: .high
            ) {
                if let current = earliest {
                    if shield.event.scheduledEpochSeconds < current.event.scheduledEpochSeconds {
                        earliest = shield
                    }
                } else {
                    earliest = shield
                }
            }
        }
        return earliest
    }
}
