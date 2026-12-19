import Foundation
import os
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

public struct MacroReleasePollWindow: Sendable, Equatable {
    public let targetEvent: EconomicEvent
    public let nextPollDelaySeconds: TimeInterval
    public let isActiveReleaseBoost: Bool
    public let clusterKey: String

    public init(
        targetEvent: EconomicEvent,
        nextPollDelaySeconds: TimeInterval,
        isActiveReleaseBoost: Bool,
        clusterKey: String
    ) {
        self.targetEvent = targetEvent
        self.nextPollDelaySeconds = nextPollDelaySeconds
        self.isActiveReleaseBoost = isActiveReleaseBoost
        self.clusterKey = clusterKey
    }
}

/// Actor owning token-guarded Economic Calendar & Breaking News refreshes, per-symbol positioning caches,
/// interactive News + Math trade evaluations, and AI breaking-news impact summaries.
public actor MacroNewsCoordinator {
    public static let refreshTTLSeconds: TimeInterval = 900.0
    public static let positioningCacheTTLSeconds: TimeInterval = 900.0
    public static let maxPollsPerCluster: Int = 8

    private struct CalendarFetchOutput: Sendable {
        let events: [EconomicEvent]
        let clusters: [MacroClusterImpulse]
        let sourceLabel: String
        let healthy: Bool
        let latencyMs: Double
    }

    private struct NewsFetchOutput: Sendable {
        let items: [BreakingNewsItem]
        let fearGreed: FearGreedSnapshot?
        let healthy: Bool
        let latencyMs: Double
    }

    private let http: URLSessionHTTPClient
    private let calendarService: EconomicCalendarService
    private let newsService: BreakingNewsService
    private let cryptoRouter: CryptoOHLCVRouter
    private let tradFiRouter: TradFiOHLCVRouter
    private let okxPositioning: OKXPositioningAdapter
    private let cryptoPositioningRouter: CryptoPositioningRouter?
    private let cftcCOT: CFTCCOTAdapter
    private let orderFlowAdapter: CryptoOrderFlowAdapter
    private let geminiClient: GeminiJudgeClient
    private let deepseekClient: OpenAICompatibleJudgeClient
    private let openRouterClient: OpenAICompatibleJudgeClient

    private var lastRefreshAt: Date?
    private var refreshGeneration: UInt64 = 0
    private var activeRefreshTask: Task<MacroNewsRefreshResult?, Never>?
    private var activeRefreshToken: UInt64 = 0
    private var undeliveredResult: (generation: UInt64, result: MacroNewsRefreshResult)?
    private var cachedPositioningBySymbol: [String: CachedPositioningSnapshot] = [:]
    private var releasePollsByCluster: [String: Int] = [:]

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
        openRouterClient: OpenAICompatibleJudgeClient,
        cryptoPositioningRouter: CryptoPositioningRouter? = nil
    ) {
        self.http = http
        self.calendarService = calendarService
        self.newsService = newsService
        self.cryptoRouter = cryptoRouter
        self.tradFiRouter = tradFiRouter
        self.okxPositioning = okxPositioning
        self.cryptoPositioningRouter = cryptoPositioningRouter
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
    ///   - `> 0`: wait up to `maxWaitSeconds` for completion before returning `nil` promptly while refresh finishes in background.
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
            guard !Task.isCancelled else { return nil }
            if let pending = undeliveredResult {
                undeliveredResult = nil
                return pending.result
            }
            return nil
        }

        if activeRefreshTask == nil || force {
            refreshGeneration &+= 1
            let token = refreshGeneration
            activeRefreshToken = token
            undeliveredResult = nil
            activeRefreshTask?.cancel()

            let calSvc = self.calendarService
            let newsSvc = self.newsService

            let task = Task<MacroNewsRefreshResult?, Never> { [weak self] in
                guard !Task.isCancelled else {
                    await self?.completeRefreshTask(token: token, succeeded: false, result: nil)
                    return nil
                }

                async let calFuture = Self.fetchCalendarSnapshotIfEnabled(calendarEnabled, using: calSvc)
                async let newsFuture = Self.fetchNewsSnapshotIfEnabled(breakingNewsEnabled, using: newsSvc)

                let calData = await calFuture
                let newsData = await newsFuture

                guard !Task.isCancelled else {
                    await self?.completeRefreshTask(token: token, succeeded: false, result: nil)
                    return nil
                }

                let didAnyFeedSucceed = (calData?.healthy == true)
                    || (newsData?.healthy == true)
                    || (newsData?.fearGreed != nil)

                let completedAt = Date()
                let result = MacroNewsRefreshResult(
                    calendarEvents: calData?.events,
                    calendarClusters: calData?.clusters,
                    calendarSourceLabel: calData?.sourceLabel,
                    calendarHealthy: calData?.healthy,
                    calendarLatencyMs: calData?.latencyMs,
                    breakingNews: newsData?.items,
                    fearGreed: newsData?.fearGreed,
                    newsHealthy: newsData?.healthy,
                    newsLatencyMs: newsData?.latencyMs,
                    refreshedAt: completedAt
                )
                await self?.completeRefreshTask(token: token, succeeded: didAnyFeedSucceed, result: result)
                return result
            }
            activeRefreshTask = task
        }

        guard let task = activeRefreshTask else { return nil }
        let token = activeRefreshToken

        let waitResult: MacroNewsRefreshResult?
        if let limit = maxWaitSeconds {
            guard !limit.isNaN, limit > 0 else {
                return nil
            }
            if limit.isFinite {
                waitResult = await Self.waitForTask(task, timeoutSeconds: min(limit, 86_400))
            } else {
                waitResult = await task.value
            }
        } else {
            waitResult = await task.value
        }

        guard !Task.isCancelled else { return nil }
        if waitResult != nil && undeliveredResult?.generation == token {
            undeliveredResult = nil
        }
        return refreshGeneration == token ? waitResult : nil
    }

    /// Awaits any currently running background macro/news refresh — or atomically consumes a completed
    /// `undeliveredResult` that finished after a timeout or before the observer task hopped onto this actor.
    public func awaitActiveRefresh() async -> MacroNewsRefreshResult? {
        guard !Task.isCancelled else { return nil }

        if let task = activeRefreshTask {
            let awaitedToken = activeRefreshToken
            let result = await task.value
            guard !Task.isCancelled else { return nil }
            if let result {
                if undeliveredResult?.generation == awaitedToken {
                    undeliveredResult = nil
                }
                return refreshGeneration == awaitedToken ? result : nil
            }
            if let pending = undeliveredResult, pending.generation == awaitedToken {
                undeliveredResult = nil
                return pending.result
            }
            return nil
        }

        if let pending = undeliveredResult {
            undeliveredResult = nil
            return pending.result
        }
        return nil
    }

    private func completeRefreshTask(token: UInt64, succeeded: Bool, result: MacroNewsRefreshResult?) {
        guard refreshGeneration == token else { return }
        activeRefreshTask = nil
        if succeeded {
            lastRefreshAt = Date()
        }
        if let result {
            undeliveredResult = (generation: token, result: result)
        }
    }

    private nonisolated static func fetchCalendarSnapshotIfEnabled(
        _ enabled: Bool,
        using service: EconomicCalendarService
    ) async -> CalendarFetchOutput? {
        guard enabled else { return nil }
        let calStart = Date()
        let calResult = await service.fetchCalendarEvents(minimumImportance: .medium)
        let calMs = Date().timeIntervalSince(calStart) * 1000.0
        let nowEpoch = Date().timeIntervalSince1970
        let clusters = MacroSurpriseEngine.buildClusters(events: calResult.events, nowEpochSeconds: nowEpoch)
        return CalendarFetchOutput(
            events: calResult.events,
            clusters: clusters,
            sourceLabel: calResult.sourceLabel,
            healthy: !calResult.events.isEmpty,
            latencyMs: calMs
        )
    }

    private nonisolated static func fetchNewsSnapshotIfEnabled(
        _ enabled: Bool,
        using service: BreakingNewsService
    ) async -> NewsFetchOutput? {
        guard enabled else { return nil }
        let finnhubKey = await KeychainStore.shared.read(.finnhubAPIKey)
        let newsStart = Date()
        let newsRes = await service.fetchNewsAndSentiment(finnhubAPIKey: finnhubKey)
        let newsMs = Date().timeIntervalSince(newsStart) * 1000.0
        return NewsFetchOutput(
            items: newsRes.items,
            fearGreed: newsRes.fearGreed,
            healthy: !newsRes.items.isEmpty,
            latencyMs: newsMs
        )
    }

    /// True non-blocking bounded waiter: returns `nil` immediately on timeout or parent cancellation
    /// without waiting for the shared unstructured background `task` to finish, while guaranteeing
    /// exact single-resume continuation safety under `OSAllocatedUnfairLock`.
    private nonisolated static func waitForTask(
        _ task: Task<MacroNewsRefreshResult?, Never>,
        timeoutSeconds: TimeInterval
    ) async -> MacroNewsRefreshResult? {
        struct WaitState: Sendable {
            var continuation: CheckedContinuation<MacroNewsRefreshResult?, Never>?
            var completed: Bool = false
            var hasEarlyResult: Bool = false
            var earlyResult: MacroNewsRefreshResult? = nil
            var timerTask: Task<Void, Never>?
        }
        struct WaitActions: Sendable {
            let continuation: CheckedContinuation<MacroNewsRefreshResult?, Never>?
            let timerTask: Task<Void, Never>?
        }
        enum ImmediateOutcome: Sendable {
            case pending
            case ready(MacroNewsRefreshResult?)
        }

        let state = OSAllocatedUnfairLock<WaitState>(initialState: WaitState())

        @Sendable func finishOnce(_ value: MacroNewsRefreshResult?) {
            let actions: WaitActions = state.withLock { s in
                guard !s.completed else { return WaitActions(continuation: nil, timerTask: nil) }
                s.completed = true
                let cont = s.continuation
                s.continuation = nil
                let timer = s.timerTask
                s.timerTask = nil
                if cont == nil {
                    s.hasEarlyResult = true
                    s.earlyResult = value
                }
                return WaitActions(continuation: cont, timerTask: timer)
            }
            actions.timerTask?.cancel()
            actions.continuation?.resume(returning: value)
        }

        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<MacroNewsRefreshResult?, Never>) in
                let outcome: ImmediateOutcome = state.withLock { s in
                    if s.completed {
                        let res = s.hasEarlyResult ? s.earlyResult : nil
                        s.hasEarlyResult = false
                        s.earlyResult = nil
                        return .ready(res)
                    }
                    s.continuation = continuation
                    return .pending
                }
                if case .ready(let immediate) = outcome {
                    continuation.resume(returning: immediate)
                    return
                }

                let timer = Task<Void, Never> {
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    finishOnce(nil)
                }
                let alreadyCompleted = state.withLock { s -> Bool in
                    if s.completed { return true }
                    s.timerTask = timer
                    return false
                }
                if alreadyCompleted {
                    timer.cancel()
                    return
                }

                Task<Void, Never> {
                    let value = await task.value
                    finishOnce(value)
                }
            }
        } onCancel: {
            finishOnce(nil)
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
            cftcCOT: cftcCOT,
            cryptoPositioningRouter: cryptoPositioningRouter,
            cryptoPreference: cryptoPrimary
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

    // MARK: - biquote.io-Only Post-Release Actuals Polling Booster (Zero Forex Factory Interaction)

    /// Computes the next strictly `biquote.io`-only actuals polling window:
    /// - `[T, T + 180s]`: 30s active release boost
    /// - `(T + 180s, T + 600s]`: 60s tail release boost
    /// - `(T - 3600s, T)`: silent sleep until `T + 5s` (`isActiveReleaseBoost == false`)
    /// - `nil` for Forex Factory fallback events, non-exact clocks, already-published prints, or outside `[-60m, +10m]`.
    public nonisolated static func nextReleasePollWindow(
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        minimumImportance: MacroImportance = .high,
        excludingClusterKeys: Set<String> = []
    ) -> MacroReleasePollWindow? {
        guard nowEpochSeconds.isFinite else { return nil }

        var bestActive: MacroReleasePollWindow? = nil
        var bestUpcoming: MacroReleasePollWindow? = nil

        for ev in events {
            guard ev.source == .biquote,
                  ev.supportsActualRelease,
                  ev.isExactClock,
                  !ev.isPublished,
                  ev.importance >= minimumImportance,
                  ev.scheduledEpochSeconds.isFinite
            else { continue }

            let clusterKey = "\(ev.currency)|\(Int(ev.scheduledEpochSeconds / 60.0))"
            guard !excludingClusterKeys.contains(clusterKey) else { continue }

            let elapsed = nowEpochSeconds - ev.scheduledEpochSeconds

            if elapsed >= 0.0 && elapsed <= 180.0 {
                let candidate = MacroReleasePollWindow(
                    targetEvent: ev,
                    nextPollDelaySeconds: 30.0,
                    isActiveReleaseBoost: true,
                    clusterKey: clusterKey
                )
                if let current = bestActive {
                    if candidate.nextPollDelaySeconds < current.nextPollDelaySeconds
                        || (candidate.nextPollDelaySeconds == current.nextPollDelaySeconds
                            && candidate.targetEvent.scheduledEpochSeconds < current.targetEvent.scheduledEpochSeconds) {
                        bestActive = candidate
                    }
                } else {
                    bestActive = candidate
                }
            } else if elapsed > 180.0 && elapsed <= 600.0 {
                let candidate = MacroReleasePollWindow(
                    targetEvent: ev,
                    nextPollDelaySeconds: 60.0,
                    isActiveReleaseBoost: true,
                    clusterKey: clusterKey
                )
                if let current = bestActive {
                    if candidate.nextPollDelaySeconds < current.nextPollDelaySeconds
                        || (candidate.nextPollDelaySeconds == current.nextPollDelaySeconds
                            && candidate.targetEvent.scheduledEpochSeconds < current.targetEvent.scheduledEpochSeconds) {
                        bestActive = candidate
                    }
                } else {
                    bestActive = candidate
                }
            } else if elapsed < 0.0 && (-elapsed) <= 3_600.0 {
                let wakeDelay = max(1.0, (ev.scheduledEpochSeconds + 5.0) - nowEpochSeconds)
                let candidate = MacroReleasePollWindow(
                    targetEvent: ev,
                    nextPollDelaySeconds: wakeDelay,
                    isActiveReleaseBoost: false,
                    clusterKey: clusterKey
                )
                if let current = bestUpcoming {
                    if candidate.targetEvent.scheduledEpochSeconds < current.targetEvent.scheduledEpochSeconds {
                        bestUpcoming = candidate
                    }
                } else {
                    bestUpcoming = candidate
                }
            }
        }

        return bestActive ?? bestUpcoming
    }

    public func remainingPolls(forClusterKey key: String) -> Int {
        max(0, Self.maxPollsPerCluster - releasePollsByCluster[key, default: 0])
    }

    /// Returns all release cluster keys that have reached or exceeded `maxPollsPerCluster` (8).
    public func exhaustedClusterKeys() -> Set<String> {
        Set(releasePollsByCluster.compactMap { key, count in
            count >= Self.maxPollsPerCluster ? key : nil
        })
    }

    public func resetReleasePollCounters() {
        releasePollsByCluster.removeAll(keepingCapacity: false)
    }

    /// Polls `biquote.io` ONLY when inside an active post-release window (`[T, T + 600s]`) and under
    /// `maxPollsPerCluster` (8). Never touches Forex Factory or its >= 60-minute cooldown.
    public func pollForReleaseActualsIfDue(
        currentEvents: [EconomicEvent],
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970,
        minimumImportance: MacroImportance = .high
    ) async -> (result: MacroNewsRefreshResult, didPublishNewActual: Bool, window: MacroReleasePollWindow)? {
        guard !Task.isCancelled else { return nil }
        let excluded = exhaustedClusterKeys()
        guard let window = Self.nextReleasePollWindow(
            events: currentEvents,
            nowEpochSeconds: nowEpochSeconds,
            minimumImportance: minimumImportance,
            excludingClusterKeys: excluded
        ), window.isActiveReleaseBoost else {
            return nil
        }

        let usedPolls = releasePollsByCluster[window.clusterKey, default: 0]
        guard usedPolls < Self.maxPollsPerCluster else {
            return nil
        }
        if releasePollsByCluster.count >= 64 {
            let cutoffMinute = Int((nowEpochSeconds - 3_600.0) / 60.0)
            releasePollsByCluster = releasePollsByCluster.filter { key, _ in
                guard let minutePart = key.split(separator: "|").last,
                      let minute = Int(minutePart)
                else { return false }
                return minute >= cutoffMinute
            }
            if releasePollsByCluster.count >= 64 {
                let activeKeys = Set(currentEvents.compactMap { ev -> String? in
                    guard ev.scheduledEpochSeconds.isFinite else { return nil }
                    return "\(ev.currency)|\(Int(ev.scheduledEpochSeconds / 60.0))"
                })
                releasePollsByCluster = releasePollsByCluster.filter { activeKeys.contains($0.key) }
            }
        }
        releasePollsByCluster[window.clusterKey] = usedPolls + 1

        let start = Date()
        guard let update = await calendarService.fetchBiquoteActualsUpdate(minimumImportance: .medium),
              !Task.isCancelled
        else {
            return nil
        }
        let latencyMs = Date().timeIntervalSince(start) * 1000.0
        let clusters = MacroSurpriseEngine.buildClusters(events: update.events, nowEpochSeconds: nowEpochSeconds)
        let refreshResult = MacroNewsRefreshResult(
            calendarEvents: update.events,
            calendarClusters: clusters,
            calendarSourceLabel: update.sourceLabel,
            calendarHealthy: !update.events.isEmpty,
            calendarLatencyMs: latencyMs,
            breakingNews: nil,
            fearGreed: nil,
            newsHealthy: nil,
            newsLatencyMs: nil,
            refreshedAt: Date(timeIntervalSince1970: nowEpochSeconds)
        )
        return (refreshResult, update.didPublishNewActual, window)
    }
}
