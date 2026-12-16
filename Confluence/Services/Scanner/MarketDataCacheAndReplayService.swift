import Foundation
import SignalEngine

/// Composite cache key uniquely identifying a symbol's closed candle series on a specific timeframe.
public struct SymbolTimeframeKey: Hashable, Sendable {
    public let symbol: String
    public let timeframe: Timeframe

    public init(symbol: String, timeframe: Timeframe) {
        self.symbol = symbol
        self.timeframe = timeframe
    }
}

/// Actor owning per-`(symbol, timeframe)` closed candle caches, provider provenance, order-flow caches,
/// chart OHLCV fetching, and anchored Trade Outcome Chart Replay window construction.
public actor MarketDataCacheAndReplayService {
    public static let maxCachedBarsPerKey: Int = 300
    public static let trimmedBarsPerKey: Int = 120

    private let http: URLSessionHTTPClient
    private let cryptoRouter: CryptoOHLCVRouter
    private let tradFiRouter: TradFiOHLCVRouter

    private var closedCandlesByKey: [SymbolTimeframeKey: [Candle]] = [:]
    private var providerByKey: [SymbolTimeframeKey: String] = [:]
    private var orderFlowBySymbol: [String: OrderFlowSnapshot] = [:]

    public init(
        http: URLSessionHTTPClient,
        cryptoRouter: CryptoOHLCVRouter,
        tradFiRouter: TradFiOHLCVRouter
    ) {
        self.http = http
        self.cryptoRouter = cryptoRouter
        self.tradFiRouter = tradFiRouter
    }

    // MARK: - Multi-Timeframe Candle & Order Flow Caches

    public func storeCandles(
        _ candles: [Candle],
        for symbol: String,
        timeframe: Timeframe,
        providerName: String? = nil
    ) {
        let key = SymbolTimeframeKey(symbol: symbol, timeframe: timeframe)
        closedCandlesByKey[key] = Array(candles.suffix(Self.maxCachedBarsPerKey))
        if let providerName, !providerName.isEmpty {
            providerByKey[key] = providerName
        }
    }

    public func storeBatch(
        closedBySymbol: [String: [Candle]],
        timeframe: Timeframe,
        providerBySymbol: [String: String] = [:]
    ) {
        for (symbol, bars) in closedBySymbol where !bars.isEmpty {
            let key = SymbolTimeframeKey(symbol: symbol, timeframe: timeframe)
            closedCandlesByKey[key] = Array(bars.suffix(Self.maxCachedBarsPerKey))
            if let prov = providerBySymbol[symbol], !prov.isEmpty {
                providerByKey[key] = prov
            }
        }
    }

    public func candles(for symbol: String, timeframe: Timeframe) -> [Candle] {
        closedCandlesByKey[SymbolTimeframeKey(symbol: symbol, timeframe: timeframe)] ?? []
    }

    public func candlesBySymbol(for timeframe: Timeframe) -> [String: [Candle]] {
        var result: [String: [Candle]] = [:]
        for (key, bars) in closedCandlesByKey where key.timeframe == timeframe && !bars.isEmpty {
            result[key.symbol] = bars
        }
        return result
    }

    public func allCandlesByTimeframe() -> [Timeframe: [String: [Candle]]] {
        var result: [Timeframe: [String: [Candle]]] = [:]
        for (key, bars) in closedCandlesByKey where !bars.isEmpty {
            result[key.timeframe, default: [:]][key.symbol] = bars
        }
        return result
    }

    public func provider(for symbol: String, timeframe: Timeframe) -> String? {
        providerByKey[SymbolTimeframeKey(symbol: symbol, timeframe: timeframe)]
    }

    public func providersBySymbol(for timeframe: Timeframe) -> [String: String] {
        var result: [String: String] = [:]
        for (key, prov) in providerByKey where key.timeframe == timeframe {
            result[key.symbol] = prov
        }
        return result
    }

    public func clearAllCandles() {
        closedCandlesByKey.removeAll(keepingCapacity: true)
    }

    public func storeOrderFlow(_ snapshot: OrderFlowSnapshot, for symbol: String) {
        orderFlowBySymbol[symbol] = snapshot
    }

    public func storeOrderFlowBatch(_ snapshots: [String: OrderFlowSnapshot]) {
        for (sym, snap) in snapshots {
            orderFlowBySymbol[sym] = snap
        }
    }

    public func orderFlow(for symbol: String) -> OrderFlowSnapshot? {
        orderFlowBySymbol[symbol]
    }

    public func allOrderFlow() -> [String: OrderFlowSnapshot] {
        orderFlowBySymbol
    }

    /// Trims non-visible in-memory candle and order-flow caches under iOS memory pressure.
    public func trimNonVisibleCaches(keepSymbols: Set<String>) {
        closedCandlesByKey = closedCandlesByKey.reduce(into: [:]) { acc, pair in
            if keepSymbols.contains(pair.key.symbol) {
                acc[pair.key] = Array(pair.value.suffix(Self.trimmedBarsPerKey))
            }
        }
        providerByKey = providerByKey.filter { keepSymbols.contains($0.key.symbol) }
        orderFlowBySymbol.removeAll(keepingCapacity: false)
    }

    // MARK: - Anchored Trade Replay Window Construction

    /// Builds an entry-anchored replay window `[entry - maxPreEntryBars, exit + postExitPaddingBars]`
    /// that preserves the entry & fill-window bars even on long-duration trades (> 160 bars),
    /// eliminating sliding-tail truncation.
    public nonisolated static func buildReplayWindow(
        preEntryCandles: [Candle],
        subsequentCandles: [Candle],
        entryEpochSeconds: TimeInterval? = nil,
        exitEpochSeconds: TimeInterval?,
        timeframe: Timeframe,
        maxPreEntryBars: Int = 40,
        postExitPaddingBars: Int = 12,
        maxTotalBars: Int = 320
    ) -> [Candle] {
        var byOpen: [Int: Candle] = [:]
        for bar in preEntryCandles where bar.isClosed && bar.openTimeEpochSeconds.isFinite {
            byOpen[Int(bar.openTimeEpochSeconds.rounded())] = bar
        }
        let maxClose: TimeInterval? = exitEpochSeconds.map { $0 + (timeframe.seconds * Double(postExitPaddingBars)) }
        for bar in subsequentCandles where bar.isClosed && bar.openTimeEpochSeconds.isFinite {
            if let cap = maxClose, bar.closeTimeEpochSeconds > cap {
                continue
            }
            byOpen[Int(bar.openTimeEpochSeconds.rounded())] = bar
        }
        let sorted = byOpen.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !sorted.isEmpty else { return [] }

        let anchorEntry = entryEpochSeconds
            ?? preEntryCandles.filter(\.isClosed).map(\.closeTimeEpochSeconds).max()
        guard let anchorEntry, anchorEntry.isFinite else {
            return Array(sorted.suffix(maxTotalBars))
        }

        let preBars = sorted.filter { $0.closeTimeEpochSeconds <= anchorEntry + 1.0 }
        let postBars = sorted.filter { $0.closeTimeEpochSeconds > anchorEntry + 1.0 }
        let keptPre = Array(preBars.suffix(max(0, maxPreEntryBars)))
        let maxPostBars = max(1, maxTotalBars - keptPre.count)
        let keptPost = postBars.count <= maxPostBars ? postBars : Array(postBars.prefix(maxPostBars))
        return keptPre + keptPost
    }

    // MARK: - Live Chart OHLCV Fetching & Historical Replay Context

    public func fetchChartCandles(
        symbol: String,
        timeframe: Timeframe,
        limit: Int = 500,
        endTimeEpochSeconds: TimeInterval? = nil,
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference,
        onLog: ProviderLogHook? = nil
    ) async throws -> (result: OHLCVFetchResult, droppedFormingBars: Int) {
        guard let asset = WatchlistDefaults.descriptor(for: symbol) else {
            throw NetworkAdapterError.decodingFailed("Unknown symbol \(symbol)")
        }

        let res: OHLCVFetchResult
        if asset.marketClass == .crypto {
            res = try await cryptoRouter.fetchCandles(
                asset: asset,
                timeframe: timeframe,
                limit: limit,
                endTimeEpochSeconds: endTimeEpochSeconds,
                primary: cryptoPrimary,
                onLog: onLog
            )
        } else {
            res = try await tradFiRouter.fetchCandles(
                asset: asset,
                timeframe: timeframe,
                preference: tradFiPref,
                limit: limit,
                endTimeEpochSeconds: endTimeEpochSeconds,
                onLog: onLog
            )
        }

        try Task.checkCancellation()
        let fallbackSkew = await http.estimatedClockSkewSeconds()
        let resolvedClock = ScanExecutionEngine.resolveServerClock(
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds,
            nowLocalEpochSeconds: Date().timeIntervalSince1970,
            fallbackClockSkewSeconds: fallbackSkew
        )
        let rawChartCandles = res.candles
        let chartProvider = res.providerName
        let sanitized = await Task.detached(priority: .userInitiated) {
            CandleHygieneEngine.sanitize(
                rawCandles: rawChartCandles,
                symbol: asset.symbol,
                marketClass: asset.marketClass,
                timeframe: timeframe,
                providerName: chartProvider,
                serverNowEpochSeconds: resolvedClock.serverNow,
                clockSkewSeconds: resolvedClock.clockSkew,
                enforceMinimumBars: false,
                asset: asset
            )
        }.value
        try Task.checkCancellation()

        if endTimeEpochSeconds == nil && !sanitized.candles.isEmpty {
            storeCandles(sanitized.candles, for: asset.symbol, timeframe: timeframe, providerName: res.providerName)
        }

        let cleanResult = OHLCVFetchResult(
            candles: sanitized.candles,
            providerName: res.providerName,
            latencyMs: res.latencyMs,
            proxySymbolUsed: res.proxySymbolUsed,
            serverDateEpochSeconds: res.serverDateEpochSeconds,
            didFallback: res.didFallback,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
        return (cleanResult, sanitized.report.droppedOpenBars)
    }

    /// Loads cached replay candles (`Entry -> Exit`) or fetches a live / historical `[entry - 40, exit + 14]` window.
    /// - Enforces recency validation on open trades so stale caches never freeze open replay charts.
    /// - Passes `endTimeEpochSeconds` for closed trades older than the latest window so trades > 500 bars ago replay accurately.
    public func loadTradeReplayContext(
        for trade: StrategyTradeItem,
        cachedReplay: ReplayCandlesSnapshot?,
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference,
        now: TimeInterval = Date().timeIntervalSince1970,
        onLog: ProviderLogHook? = nil
    ) async -> (context: TradeReplayContext, candlesToPersist: [Candle]?, providerToPersist: String?) {
        if let cached = cachedReplay {
            let hasCoverage: Bool
            if let exitTS = trade.exitEpochSeconds {
                hasCoverage = cached.candles.contains { $0.closeTimeEpochSeconds >= exitTS - trade.timeframe.seconds }
            } else {
                let latestCachedClose = cached.candles.last?.closeTimeEpochSeconds ?? 0
                let maxAllowedStaleSec = max(2.0 * trade.timeframe.seconds, 3_600.0)
                let sessionOpen: Bool = if let desc = WatchlistDefaults.descriptor(for: trade.symbol) {
                    SessionCalendar.sessionStatus(asset: desc, at: now).isOpen
                } else {
                    SessionCalendar.sessionStatus(marketClass: trade.marketClass, at: now).isOpen
                }
                hasCoverage = sessionOpen
                    ? ((now - latestCachedClose) <= maxAllowedStaleSec)
                    : (latestCachedClose >= trade.entryEpochSeconds)
            }
            if hasCoverage && cached.candles.count >= 10 {
                return (
                    TradeReplayContext(trade: trade, initialCandles: cached.candles, providerName: cached.providerName),
                    nil,
                    nil
                )
            }
        }

        let targetEndEpoch: TimeInterval? = {
            guard let exitTS = trade.exitEpochSeconds, exitTS.isFinite, exitTS > 0 else { return nil }
            let paddedExit = min(now, exitTS + (trade.timeframe.seconds * 14.0))
            return (paddedExit < now - (trade.timeframe.seconds * 2.0)) ? paddedExit : nil
        }()

        let preEntry = (trade.sourceSignal?.recentCandles ?? []) + (cachedReplay?.candles ?? [])
        if let fetched = try? await fetchChartCandles(
            symbol: trade.symbol,
            timeframe: trade.timeframe,
            limit: 500,
            endTimeEpochSeconds: targetEndEpoch,
            cryptoPrimary: cryptoPrimary,
            tradFiPref: tradFiPref,
            onLog: onLog
        ) {
            let merged = Self.buildReplayWindow(
                preEntryCandles: preEntry,
                subsequentCandles: fetched.result.candles,
                entryEpochSeconds: trade.entryEpochSeconds,
                exitEpochSeconds: trade.exitEpochSeconds,
                timeframe: trade.timeframe
            )
            if !merged.isEmpty {
                return (
                    TradeReplayContext(trade: trade, initialCandles: merged, providerName: fetched.result.providerName),
                    merged,
                    fetched.result.providerName
                )
            }
        }

        let fallbackCandles = Self.deduplicateAndSort(preEntry)
        return (
            TradeReplayContext(trade: trade, initialCandles: fallbackCandles, providerName: cachedReplay?.providerName ?? trade.dataProvider),
            nil,
            nil
        )
    }

    private nonisolated static func deduplicateAndSort(_ candles: [Candle]) -> [Candle] {
        var byOpen: [Int: Candle] = [:]
        for bar in candles where bar.openTimeEpochSeconds.isFinite {
            byOpen[Int(bar.openTimeEpochSeconds.rounded())] = bar
        }
        return byOpen.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
    }
}
