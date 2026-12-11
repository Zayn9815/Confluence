import Foundation
import Observation
import SignalEngine

// MARK: - User-Selectable Live Feed & Chart Mode Settings

public enum TradFiLiveFeedMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case autoStreamWithBackup = "auto_stream_with_backup"
    case liveStreamOnly = "live_stream_only"
    case poll10s = "poll_10s"
    case off = "off"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .autoStreamWithBackup: return "Auto — live stream with backup"
        case .liveStreamOnly: return "Live stream only"
        case .poll10s: return "Every 10 seconds (Battery saver)"
        case .off: return "Off (manual refresh only)"
        }
    }
}

public enum CryptoLiveFeedMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case liveStream = "live_stream"
    case poll3s = "poll_3s"
    case off = "off"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .liveStream: return "Live stream"
        case .poll3s: return "Every 3 seconds (Battery saver)"
        case .off: return "Off"
        }
    }
}

public enum DefaultChartViewMode: String, Codable, Sendable, CaseIterable, Identifiable {
    case confluence = "confluence"
    case tradingView = "tradingview"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .confluence: return "Confluence chart"
        case .tradingView: return "TradingView chart"
        }
    }
}

public enum LivePriceFreshness: String, Codable, Sendable, Equatable {
    case live = "LIVE"
    case delayed = "DELAYED"
    case offline = "OFFLINE"
}

public struct LivePriceQuote: Codable, Sendable, Equatable {
    public let symbol: String
    public let price: Double
    public let asOfEpochSeconds: TimeInterval
    public let sourceLabel: String
    public let isStreaming: Bool
    public let changePercent: Double?

    public init(
        symbol: String,
        price: Double,
        asOfEpochSeconds: TimeInterval,
        sourceLabel: String,
        isStreaming: Bool,
        changePercent: Double? = nil
    ) {
        self.symbol = symbol
        self.price = price
        self.asOfEpochSeconds = asOfEpochSeconds
        self.sourceLabel = sourceLabel
        self.isStreaming = isStreaming
        self.changePercent = changePercent
    }

    public func freshness(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) -> LivePriceFreshness {
        let age = max(0, nowEpochSeconds - asOfEpochSeconds)
        let liveWindow: TimeInterval = isStreaming ? 15.0 : 20.0
        if age <= liveWindow { return .live }
        if age <= 60.0 { return .delayed }
        return .offline
    }

    public func statusBadgeText(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) -> String {
        switch freshness(nowEpochSeconds: nowEpochSeconds) {
        case .live:
            return isStreaming ? "Live" : "Updates every ~10s"
        case .delayed:
            return "Delayed"
        case .offline:
            return "OFFLINE"
        }
    }

    /// Tightened live quote staleness limits for the Dedicated Scalping Desk (`1m: 5s`, `3m: 10s`, `5m: 15s`).
    public static func scalpMaxQuoteAgeSeconds(for timeframe: Timeframe) -> TimeInterval {
        switch timeframe {
        case .m1: return 5.0
        case .m3: return 10.0
        case .m5: return 15.0
        default: return 15.0
        }
    }

    public func isFreshForScalp(
        timeframe: Timeframe,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> Bool {
        let age = max(0.0, nowEpochSeconds - asOfEpochSeconds)
        return age <= Self.scalpMaxQuoteAgeSeconds(for: timeframe)
    }

    /// Evaluates scalp live-feed eligibility and enforces the TradFi polling-lag `Static Level Only` guard:
    /// if `quote.isStreaming == false` or quote lag `> 2.5s`, disables `1m` micro-bounce live triggering,
    /// badges `Static Level Only`, and recommends `3m` or `5m`.
    public func evaluateScalpFeed(
        marketClass: MarketClass,
        timeframe: Timeframe,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> ScalpLiveFeedEvaluation {
        let lag = max(0.0, nowEpochSeconds - asOfEpochSeconds)
        let fresh = lag <= Self.scalpMaxQuoteAgeSeconds(for: timeframe)
        let exceedsBounceLag = (!isStreaming || lag > 2.5)
        let isStaticLevelOnly = (marketClass != .crypto && exceedsBounceLag) || (timeframe == .m1 && exceedsBounceLag)
        let allowsMicroBounceLiveTrigger = fresh && !isStaticLevelOnly

        let recommended: [Timeframe] = (isStaticLevelOnly && timeframe == .m1) ? [.m3, .m5] : []
        let badge: String
        if !fresh {
            badge = "Stale Quote"
        } else if isStaticLevelOnly {
            badge = "Static Level Only"
        } else {
            badge = "Live"
        }

        return ScalpLiveFeedEvaluation(
            isFreshForScalp: fresh,
            quoteLagSeconds: lag,
            isStaticLevelOnly: isStaticLevelOnly,
            allowsMicroBounceLiveTrigger: allowsMicroBounceLiveTrigger,
            recommendedTimeframes: recommended,
            badgeLabel: badge
        )
    }
}

public struct ScalpLiveFeedEvaluation: Sendable, Equatable {
    public let isFreshForScalp: Bool
    public let quoteLagSeconds: TimeInterval
    public let isStaticLevelOnly: Bool
    public let allowsMicroBounceLiveTrigger: Bool
    public let recommendedTimeframes: [Timeframe]
    public let badgeLabel: String

    public init(
        isFreshForScalp: Bool,
        quoteLagSeconds: TimeInterval,
        isStaticLevelOnly: Bool,
        allowsMicroBounceLiveTrigger: Bool,
        recommendedTimeframes: [Timeframe],
        badgeLabel: String
    ) {
        self.isFreshForScalp = isFreshForScalp
        self.quoteLagSeconds = quoteLagSeconds
        self.isStaticLevelOnly = isStaticLevelOnly
        self.allowsMicroBounceLiveTrigger = allowsMicroBounceLiveTrigger
        self.recommendedTimeframes = recommendedTimeframes
        self.badgeLabel = badgeLabel
    }
}

// MARK: - Pure Binance Vision WS Message Parser (Testable)

public struct BinanceKlineStreamTick: Sendable, Equatable {
    public let binanceSymbol: String
    public let open: Double?
    public let high: Double?
    public let low: Double?
    public let price: Double
    public let openTimeEpochSeconds: TimeInterval?
    public let closeTimeEpochSeconds: TimeInterval?
    public let epochSeconds: TimeInterval
    public let volume: Double?
    public let isCandleClosed: Bool

    public init(
        binanceSymbol: String,
        open: Double? = nil,
        high: Double? = nil,
        low: Double? = nil,
        price: Double,
        openTimeEpochSeconds: TimeInterval? = nil,
        closeTimeEpochSeconds: TimeInterval? = nil,
        epochSeconds: TimeInterval,
        volume: Double?,
        isCandleClosed: Bool
    ) {
        self.binanceSymbol = binanceSymbol
        self.open = open
        self.high = high
        self.low = low
        self.price = price
        self.openTimeEpochSeconds = openTimeEpochSeconds
        self.closeTimeEpochSeconds = closeTimeEpochSeconds
        self.epochSeconds = epochSeconds
        self.volume = volume
        self.isCandleClosed = isCandleClosed
    }

    /// Converts a complete OHLC kline stream tick into a native `Candle` (forming when `!isCandleClosed`).
    public func toCandle() -> Candle? {
        guard let o = open, let h = high, let l = low,
              let openSec = openTimeEpochSeconds, let closeSec = closeTimeEpochSeconds,
              o.isFinite, h.isFinite, l.isFinite, price.isFinite,
              o > 0, h > 0, l > 0, price > 0,
              h >= max(o, price), l <= min(o, price),
              closeSec > openSec
        else { return nil }
        return Candle(
            openTimeEpochSeconds: openSec,
            closeTimeEpochSeconds: closeSec,
            open: o,
            high: h,
            low: l,
            close: price,
            volume: volume,
            isClosed: isCandleClosed
        )
    }
}

public enum BinanceLiveStreamParser {
    /// Parses a Binance combined stream `/stream?streams=...` or raw `/ws/...` kline JSON frame,
    /// preserving full OHLC (`open`, `high`, `low`, `close`), UTC bucket times, and `isCandleClosed`.
    public static func parseKlineFrame(_ text: String) -> BinanceKlineStreamTick? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let payload = (root["data"] as? [String: Any]) ?? root
        guard let k = payload["k"] as? [String: Any],
              let sym = (k["s"] as? String) ?? (payload["s"] as? String),
              let closeStr = k["c"] as? String,
              let closePrice = Double(closeStr),
              closePrice.isFinite, closePrice > 0
        else { return nil }

        let openPrice = (k["o"] as? String).flatMap(Double.init).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let highPrice = (k["h"] as? String).flatMap(Double.init).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let lowPrice = (k["l"] as? String).flatMap(Double.init).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let openTimeMs = (k["t"] as? Double) ?? (k["t"] as? Int).map(Double.init)
        let closeTimeMs = (k["T"] as? Double) ?? (k["T"] as? Int).map(Double.init)
        let eventTimeMs = (payload["E"] as? Double) ?? (payload["E"] as? Int).map(Double.init) ?? closeTimeMs
        let epochSec = eventTimeMs.map { $0 / 1000.0 } ?? Date().timeIntervalSince1970
        let openSec = openTimeMs.map { $0 / 1000.0 }
        let closeSec = closeTimeMs.map { ($0 + 1.0) / 1000.0 }
        let vol = (k["v"] as? String).flatMap(Double.init)
        let isClosed = (k["x"] as? Bool) ?? false

        return BinanceKlineStreamTick(
            binanceSymbol: sym.uppercased(),
            open: openPrice,
            high: highPrice,
            low: lowPrice,
            price: closePrice,
            openTimeEpochSeconds: openSec,
            closeTimeEpochSeconds: closeSec,
            epochSeconds: epochSec,
            volume: vol,
            isCandleClosed: isClosed
        )
    }
}

// MARK: - LivePriceEngine (Actor)

/// Foreground-only, owner-scoped live price engine enforcing an 8-symbol LRU cap.
/// - Crypto: Binance Vision WebSocket (`wss://data-stream.binance.vision`), 3s REST fallback.
/// - TradFi: Yahoo Live WebSocket (`wss://streamer.finance.yahoo.com/`) with seamless fallback
///   to `biquote.io` -> Yahoo REST (~10s polling, or `2.75s / interval=1m` strictly while a scalp margin zone is armed).
///   Twelve Data is NEVER used for live prices.
public actor LivePriceEngine {
    public static let maxActiveSymbols: Int = 8
    public static let scalpMarginWatchOwner: String = "scalp_margin_watch"
    public static let armedTradFiPollIntervalSeconds: TimeInterval = 2.75
    public static let defaultTradFiPollIntervalSeconds: TimeInterval = 10.0
    private static let binanceReconnectMaxAgeSeconds: TimeInterval = 23 * 3_600

    private let http: any HTTPTransport
    private let session: URLSession
    private let yahooStream: YahooLiveStreamAdapter
    private let onQuote: @Sendable (LivePriceQuote) async -> Void
    private let onScalpMarginTick: (@Sendable (LivePriceQuote) async -> Void)?
    private let onBinanceBarClosed: (@Sendable (String, BinanceKlineStreamTick) async -> Void)?

    private var owners: [String: [String]] = [:]
    private var ownerOrder: [String] = []
    private var activeSymbols: [String] = []
    private var armedScalpMarginSymbol: String? = nil
    private var referenceCloseBySymbol: [String: Double] = [:]
    private var lastQuoteBySymbol: [String: LivePriceQuote] = [:]
    private var lastDispatchedAtBySymbol: [String: TimeInterval] = [:]
    private static let minStreamDispatchIntervalSeconds: TimeInterval = 0.35
    /// Symbols whose Yahoo WS stream repeatedly failed scale/bad-tick check -> force biquote poll.
    private var forcePollTradFiSymbols: Set<String> = []
    private var yahooBadTickCountBySymbol: [String: Int] = [:]
    private var pollGapConfirmBySymbol: [String: Double] = [:]

    private var tradFiMode: TradFiLiveFeedMode = .autoStreamWithBackup
    private var cryptoMode: CryptoLiveFeedMode = .liveStream
    private var isForegroundActive: Bool = false
    private var streamsRunning: Bool = false

    private var binanceWS: URLSessionWebSocketTask?
    private var binanceWSTask: Task<Void, Never>?
    private var binancePingTask: Task<Void, Never>?
    private var cryptoPollTask: Task<Void, Never>?
    private var tradFiPollTask: Task<Void, Never>?
    private var yahooReconnectTask: Task<Void, Never>?
    private var yahooReconnectBackoffSeconds: Double = 3.0

    public init(
        http: any HTTPTransport = URLSessionHTTPClient(),
        session: URLSession = .shared,
        onQuote: @escaping @Sendable (LivePriceQuote) async -> Void,
        onScalpMarginTick: (@Sendable (LivePriceQuote) async -> Void)? = nil,
        onBinanceBarClosed: (@Sendable (String, BinanceKlineStreamTick) async -> Void)? = nil
    ) {
        self.http = http
        self.session = session
        self.yahooStream = YahooLiveStreamAdapter(session: session)
        self.onQuote = onQuote
        self.onScalpMarginTick = onScalpMarginTick
        self.onBinanceBarClosed = onBinanceBarClosed
    }

    public func currentActiveSymbols() -> [String] {
        activeSymbols
    }

    public func seedReferenceClose(_ price: Double, for symbol: String) {
        guard price.isFinite, price > 0 else { return }
        referenceCloseBySymbol[symbol] = price
        yahooBadTickCountBySymbol.removeValue(forKey: symbol)
        pollGapConfirmBySymbol.removeValue(forKey: symbol)
    }

    public func updateModes(tradFi: TradFiLiveFeedMode, crypto: CryptoLiveFeedMode) async {
        guard tradFi != tradFiMode || crypto != cryptoMode else { return }
        tradFiMode = tradFi
        cryptoMode = crypto
        await restartStreamsIfActive()
    }

    public func setForegroundActive(_ active: Bool) async {
        guard active != isForegroundActive else { return }
        isForegroundActive = active
        if active {
            await restartStreamsIfActive()
        } else {
            await stopAllConnections()
        }
    }

    public func acquire(owner: String, symbols: [String]) async -> [String] {
        let cleaned = symbols.filter { !$0.isEmpty }
        let previousActive = activeSymbols
        owners[owner] = cleaned
        ownerOrder.removeAll { $0 == owner }
        ownerOrder.append(owner)
        recomputeActiveSymbols()
        if activeSymbols.isEmpty {
            if streamsRunning {
                await stopAllConnections()
            }
        } else if isForegroundActive && (!streamsRunning || activeSymbols != previousActive) {
            await restartStreamsIfActive()
        }
        return activeSymbols
    }

    public func release(owner: String) async -> [String] {
        let previousActive = activeSymbols
        owners.removeValue(forKey: owner)
        ownerOrder.removeAll { $0 == owner }
        recomputeActiveSymbols()
        if activeSymbols.isEmpty {
            await stopAllConnections()
        } else if isForegroundActive && (!streamsRunning || activeSymbols != previousActive) {
            await restartStreamsIfActive()
        }
        return activeSymbols
    }

    /// Arms or disarms fast unthrottled margin watching for a single scalp symbol.
    /// Only while armed in foreground does TradFi fallback polling accelerate to `2.75s / interval=1m`.
    public func setScalpMarginArmed(_ armed: Bool, symbol: String?) async {
        let nextSymbol: String? = armed ? symbol.flatMap { $0.isEmpty ? nil : $0 } : nil
        let previous = armedScalpMarginSymbol
        guard nextSymbol != previous else { return }
        armedScalpMarginSymbol = nextSymbol
        if isForegroundActive && streamsRunning {
            let affectedSymbol = nextSymbol ?? previous
            if let affected = affectedSymbol,
               let desc = WatchlistDefaults.descriptor(for: affected),
               desc.marketClass != .crypto {
                await restartStreamsIfActive()
            }
        }
    }

    public func currentArmedScalpMarginSymbol() -> String? {
        armedScalpMarginSymbol
    }

    public func currentTradFiPollIntervalSeconds() -> TimeInterval {
        if let sym = armedScalpMarginSymbol,
           let desc = WatchlistDefaults.descriptor(for: sym),
           desc.marketClass != .crypto {
            return Self.armedTradFiPollIntervalSeconds
        }
        return Self.defaultTradFiPollIntervalSeconds
    }

    /// Computes up to `maxActiveSymbols` (8) symbols, always pinning `scalp_margin_watch` at highest priority
    /// before prioritizing the most recently acquired owners (LRU drop).
    private func recomputeActiveSymbols() {
        var seen: Set<String> = []
        var prioritized: [String] = []

        if let pinned = owners[Self.scalpMarginWatchOwner] {
            for sym in pinned where !seen.contains(sym) {
                seen.insert(sym)
                prioritized.append(sym)
                if prioritized.count >= Self.maxActiveSymbols { break }
            }
        }

        for owner in ownerOrder.reversed() where owner != Self.scalpMarginWatchOwner {
            for sym in owners[owner] ?? [] where !seen.contains(sym) {
                seen.insert(sym)
                prioritized.append(sym)
                if prioritized.count >= Self.maxActiveSymbols {
                    break
                }
            }
            if prioritized.count >= Self.maxActiveSymbols { break }
        }
        activeSymbols = prioritized
    }

    private func stopAllConnections() async {
        streamsRunning = false
        binanceWSTask?.cancel()
        binanceWSTask = nil
        binancePingTask?.cancel()
        binancePingTask = nil
        binanceWS?.cancel(with: .normalClosure, reason: nil)
        binanceWS = nil

        cryptoPollTask?.cancel()
        cryptoPollTask = nil
        tradFiPollTask?.cancel()
        tradFiPollTask = nil
        yahooReconnectTask?.cancel()
        yahooReconnectTask = nil

        await yahooStream.disconnect()
    }

    private var streamGeneration: UInt64 = 0

    private func restartStreamsIfActive() async {
        streamGeneration &+= 1
        let myGen = streamGeneration
        await stopAllConnections()
        guard myGen == streamGeneration, isForegroundActive, !activeSymbols.isEmpty else { return }

        streamsRunning = true
        yahooReconnectBackoffSeconds = 3.0
        let descriptors = activeSymbols.compactMap { WatchlistDefaults.descriptor(for: $0) }
        let cryptoAssets = descriptors.filter { $0.marketClass == .crypto }
        let tradFiAssets = descriptors.filter { $0.marketClass != .crypto }

        if !cryptoAssets.isEmpty {
            switch cryptoMode {
            case .liveStream:
                startBinanceWebSocket(assets: cryptoAssets, generation: myGen)
            case .poll3s:
                startCryptoPolling(assets: cryptoAssets, intervalSeconds: 3.0)
            case .off:
                break
            }
        }

        if !tradFiAssets.isEmpty {
            switch tradFiMode {
            case .autoStreamWithBackup:
                await startYahooStream(assets: tradFiAssets, allowPollBackup: true, generation: myGen)
                if !isForegroundActive || !streamsRunning {
                    await yahooStream.disconnect()
                    return
                }
                if myGen != streamGeneration { return }
                startTradFiPolling(assets: tradFiAssets, backupOnly: true)
            case .liveStreamOnly:
                await startYahooStream(assets: tradFiAssets, allowPollBackup: false, generation: myGen)
                if !isForegroundActive || !streamsRunning {
                    await yahooStream.disconnect()
                    return
                }
                if myGen != streamGeneration { return }
            case .poll10s:
                startTradFiPolling(assets: tradFiAssets, backupOnly: false)
            case .off:
                break
            }
        }
    }

    // MARK: - Crypto Binance Vision WebSocket & 3s REST Fallback

    private func startBinanceWebSocket(assets: [AssetDescriptor], generation myGen: UInt64) {
        let streams = assets.compactMap { $0.binanceSymbol?.lowercased() }.map { "\($0)@kline_1m" }
        guard !streams.isEmpty,
              let url = URL(string: "wss://data-stream.binance.vision/stream?streams=\(streams.joined(separator: "/"))")
        else { return }

        let binanceToCanonical: [String: AssetDescriptor] = Dictionary(
            uniqueKeysWithValues: assets.compactMap { asset in
                guard let b = asset.binanceSymbol?.uppercased() else { return nil }
                return (b, asset)
            }
        )

        binanceWSTask?.cancel()
        binanceWSTask = Task { [weak self] in
            var backoff: Double = 2.0
            while !Task.isCancelled {
                guard let self else { return }
                let connectedAt = Date().timeIntervalSince1970
                guard let ws = await self.openBinanceSocket(url: url, generation: myGen) else { return }
                await self.startBinancePingLoop(ws: ws, generation: myGen)

                var failed = false
                while !Task.isCancelled {
                    if Date().timeIntervalSince1970 - connectedAt >= Self.binanceReconnectMaxAgeSeconds {
                        break
                    }
                    do {
                        let msg = try await ws.receive()
                        backoff = 2.0
                        if case .string(let text) = msg,
                           let tick = BinanceLiveStreamParser.parseKlineFrame(text),
                           let asset = binanceToCanonical[tick.binanceSymbol] {
                            await self.handleCandidateQuote(
                                asset: asset,
                                price: tick.price,
                                epochSeconds: tick.epochSeconds,
                                sourceLabel: "Binance Live",
                                isStreaming: true,
                                changePercent: nil
                            )
                            if tick.isCandleClosed {
                                await self.notifyBinanceBarClosed(symbol: asset.symbol, tick: tick)
                            }
                        }
                    } catch {
                        failed = true
                        break
                    }
                }

                await self.stopBinancePingLoop(generation: myGen)
                ws.cancel(with: .goingAway, reason: nil)
                if Task.isCancelled { return }
                if failed {
                    // Brief REST fallback poll during socket outage
                    await self.pollCryptoOnce(assets: assets)
                }
                try? await Task.sleep(for: .seconds(backoff))
                backoff = min(backoff * 2.0, 30.0)
            }
        }
    }

    private func openBinanceSocket(url: URL, generation myGen: UInt64) -> URLSessionWebSocketTask? {
        guard isForegroundActive, streamsRunning, streamGeneration == myGen else { return nil }
        binanceWS?.cancel(with: .normalClosure, reason: nil)
        let ws = session.webSocketTask(with: url)
        binanceWS = ws
        ws.resume()
        return ws
    }

    private func startBinancePingLoop(ws: URLSessionWebSocketTask, generation myGen: UInt64) {
        guard isForegroundActive, streamsRunning, streamGeneration == myGen else { return }
        binancePingTask?.cancel()
        binancePingTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { return }
                ws.sendPing { _ in }
            }
        }
    }

    private func stopBinancePingLoop(generation myGen: UInt64) {
        guard streamGeneration == myGen else { return }
        binancePingTask?.cancel()
        binancePingTask = nil
    }

    private func startCryptoPolling(assets: [AssetDescriptor], intervalSeconds: TimeInterval) {
        cryptoPollTask?.cancel()
        cryptoPollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollCryptoOnce(assets: assets)
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    private func pollCryptoOnce(assets: [AssetDescriptor]) async {
        for asset in assets {
            if Task.isCancelled { return }
            guard let sym = asset.binanceSymbol,
                  let url = URL(string: "https://data-api.binance.vision/api/v3/ticker/price?symbol=\(sym)")
            else { continue }
            do {
                let res = try await http.send(URLRequest(url: url), maxRetries: 0)
                struct TickerResp: Decodable { let price: String }
                let decoded = try JSONDecoder().decode(TickerResp.self, from: res.data)
                if let p = Double(decoded.price), p.isFinite, p > 0 {
                    await handleCandidateQuote(
                        asset: asset,
                        price: p,
                        epochSeconds: Date().timeIntervalSince1970,
                        sourceLabel: "Binance Poll",
                        isStreaming: false,
                        changePercent: nil
                    )
                }
            } catch {
                continue
            }
        }
    }

    // MARK: - TradFi Yahoo Live WebSocket + biquote.io / Yahoo REST Fallback (Zero Twelve Data)

    /// Preserves genuine upstream quote timestamps (so weekend/holiday/stale feeds remain honestly stale)
    /// while guarding against nil, non-finite, pre-2020, or future-skewed (`> now + 15s`) clocks.
    public static func sanitizeUpstreamTimestamp(
        _ candidate: TimeInterval?,
        now: TimeInterval
    ) -> TimeInterval {
        let minPlausibleEpoch: TimeInterval = 1_577_836_800 // 2020-01-01T00:00:00Z
        if let ts = candidate, ts.isFinite, ts >= minPlausibleEpoch, ts <= now + 15.0 {
            return ts
        }
        return now
    }

    private func startYahooStream(
        assets: [AssetDescriptor],
        allowPollBackup: Bool,
        generation: UInt64
    ) async {
        let yahooToCanonical: [String: AssetDescriptor] = Dictionary(
            uniqueKeysWithValues: assets.compactMap { asset in
                guard let y = asset.yahooSymbol, !y.isEmpty else { return nil }
                return (y.uppercased(), asset)
            }
        )
        let yahooSymbols = assets.compactMap(\.yahooSymbol)
        guard !yahooSymbols.isEmpty else { return }

        await yahooStream.connect(
            yahooSymbols: yahooSymbols,
            onTick: { [weak self] tick in
                guard let self, let asset = yahooToCanonical[tick.id.uppercased()] else { return }
                await self.handleYahooTick(asset: asset, tick: tick, allowPollBackup: allowPollBackup)
            },
            onDisconnect: { [weak self] _ in
                await self?.scheduleYahooReconnect(
                    assets: assets,
                    allowPollBackup: allowPollBackup,
                    generation: generation
                )
            }
        )
    }

    private func scheduleYahooReconnect(
        assets: [AssetDescriptor],
        allowPollBackup: Bool,
        generation: UInt64
    ) {
        guard generation == streamGeneration,
              isForegroundActive,
              tradFiMode == .autoStreamWithBackup || tradFiMode == .liveStreamOnly
        else { return }

        let delay = yahooReconnectBackoffSeconds
        yahooReconnectBackoffSeconds = min(yahooReconnectBackoffSeconds * 2.0, 30.0)
        yahooReconnectTask?.cancel()
        yahooReconnectTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            await self.performYahooReconnectIfCurrent(
                assets: assets,
                allowPollBackup: allowPollBackup,
                generation: generation
            )
        }
    }

    private func performYahooReconnectIfCurrent(
        assets: [AssetDescriptor],
        allowPollBackup: Bool,
        generation: UInt64
    ) async {
        guard generation == streamGeneration,
              isForegroundActive,
              tradFiMode == .autoStreamWithBackup || tradFiMode == .liveStreamOnly
        else { return }
        await startYahooStream(assets: assets, allowPollBackup: allowPollBackup, generation: generation)
    }

    private func handleYahooTick(asset: AssetDescriptor, tick: YahooPricingTick, allowPollBackup: Bool) async {
        let ref = referenceCloseBySymbol[asset.symbol]
        guard YahooPricingProtobufDecoder.isAcceptableTick(
            marketClass: asset.marketClass,
            price: tick.price,
            referenceClose: ref
        ) else {
            // Require 2 consecutive bad/scale-mismatched ticks before forcing biquote fallback
            // so a single transient glitch tick never permanently banishes Yahoo WS.
            let badCount = (yahooBadTickCountBySymbol[asset.symbol] ?? 0) + 1
            yahooBadTickCountBySymbol[asset.symbol] = badCount
            if allowPollBackup && badCount >= 2 {
                forcePollTradFiSymbols.insert(asset.symbol)
            }
            return
        }
        yahooBadTickCountBySymbol[asset.symbol] = 0
        forcePollTradFiSymbols.remove(asset.symbol)
        yahooReconnectBackoffSeconds = 3.0
        let now = Date().timeIntervalSince1970
        let honestEpoch = Self.sanitizeUpstreamTimestamp(tick.timestampEpochSeconds, now: now)
        await handleCandidateQuote(
            asset: asset,
            price: tick.price,
            epochSeconds: honestEpoch,
            sourceLabel: "Yahoo Live",
            isStreaming: true,
            changePercent: tick.changePercent
        )
    }

    private func notifyBinanceBarClosed(symbol: String, tick: BinanceKlineStreamTick) async {
        await onBinanceBarClosed?(symbol, tick)
    }

    private func startTradFiPolling(assets: [AssetDescriptor], backupOnly: Bool) {
        tradFiPollTask?.cancel()
        let pollInterval = currentTradFiPollIntervalSeconds()
        let isFastArmed = (pollInterval < Self.defaultTradFiPollIntervalSeconds)
        tradFiPollTask = Task { [weak self] in
            if backupOnly && !isFastArmed {
                // Give Yahoo WS a 6-second head start before polling symbols without a live stream tick
                try? await Task.sleep(for: .seconds(6))
            }
            while !Task.isCancelled {
                await self?.pollTradFiOnce(assets: assets, backupOnly: backupOnly)
                let nextInterval = await self?.currentTradFiPollIntervalSeconds() ?? Self.defaultTradFiPollIntervalSeconds
                try? await Task.sleep(for: .seconds(nextInterval))
            }
        }
    }

    private func pollTradFiOnce(assets: [AssetDescriptor], backupOnly: Bool) async {
        let now = Date().timeIntervalSince1970
        for asset in assets {
            if Task.isCancelled { return }
            let isArmedSymbol = (armedScalpMarginSymbol == asset.symbol)
            if backupOnly {
                let forced = forcePollTradFiSymbols.contains(asset.symbol)
                let streamFreshWindow: TimeInterval = isArmedSymbol ? 3.5 : 12.0
                if !forced, let existing = lastQuoteBySymbol[asset.symbol],
                   existing.isStreaming, (now - existing.asOfEpochSeconds) < streamFreshWindow {
                    continue
                }
            }
            // Strictly biquote.io first, then Yahoo REST — NEVER Twelve Data for live polling.
            // Switch biquote interval from 15m -> 1m ONLY while this symbol's scalp margin zone is armed.
            if let sampled = await fetchBiquoteLatestPrice(asset: asset, useFastOneMinuteInterval: isArmedSymbol) {
                await handleCandidateQuote(
                    asset: asset,
                    price: sampled.price,
                    epochSeconds: sampled.asOfEpochSeconds,
                    sourceLabel: "biquote.io",
                    isStreaming: false,
                    changePercent: nil
                )
            } else if let sampled = await fetchYahooRestLatestPrice(asset: asset) {
                await handleCandidateQuote(
                    asset: asset,
                    price: sampled.price,
                    epochSeconds: sampled.asOfEpochSeconds,
                    sourceLabel: "Yahoo Poll",
                    isStreaming: false,
                    changePercent: nil
                )
            }
        }
    }

    private func fetchBiquoteLatestPrice(
        asset: AssetDescriptor,
        useFastOneMinuteInterval: Bool = false
    ) async -> (price: Double, asOfEpochSeconds: TimeInterval)? {
        let interval = useFastOneMinuteInterval ? "1m" : "15m"
        let barSeconds: TimeInterval = useFastOneMinuteInterval ? 60.0 : 900.0
        guard let sym = asset.biquoteSymbol,
              let url = URL(string: "https://biquote.io/api/\(sym)/ohlc?interval=\(interval)&limit=2")
        else { return nil }
        do {
            let res = try await http.send(URLRequest(url: url), maxRetries: 0)
            let serverNow = (res.serverDate ?? Date()).timeIntervalSince1970
            struct BqResp: Decodable {
                struct Bar: Decodable {
                    let openTime: String?
                    let close: Double
                    let isOpen: Bool?
                }
                let bars: [Bar]
            }
            let decoded = try JSONDecoder().decode(BqResp.self, from: res.data)
            if let bar = decoded.bars.last, bar.close.isFinite, bar.close > 0 {
                let asOf: TimeInterval
                if let openTime = bar.openTime {
                    let isoFrac = ISO8601DateFormatter()
                    isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
                    let isoPlain = ISO8601DateFormatter()
                    if let openDate = isoFrac.date(from: openTime) ?? isoPlain.date(from: openTime) {
                        let openSec = openDate.timeIntervalSince1970
                        if bar.isOpen == true && (serverNow - openSec) <= (barSeconds * 2.0) {
                            asOf = serverNow
                        } else {
                            asOf = Self.sanitizeUpstreamTimestamp(min(serverNow, openSec + barSeconds), now: serverNow)
                        }
                    } else {
                        asOf = serverNow
                    }
                } else {
                    asOf = serverNow
                }
                return (bar.close, asOf)
            }
        } catch {
            return nil
        }
        return nil
    }

    private func fetchYahooRestLatestPrice(asset: AssetDescriptor) async -> (price: Double, asOfEpochSeconds: TimeInterval)? {
        guard let rawSym = asset.yahooSymbol,
              let encoded = rawSym.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(encoded)?interval=1m&range=1d")
        else { return nil }
        var req = URLRequest(url: url)
        req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
        do {
            let res = try await http.send(req, maxRetries: 0)
            let serverNow = (res.serverDate ?? Date()).timeIntervalSince1970
            struct MetaResp: Decodable {
                struct Chart: Decodable {
                    struct Res: Decodable {
                        struct Meta: Decodable {
                            let regularMarketPrice: Double?
                            let regularMarketTime: Double?
                        }
                        let meta: Meta?
                    }
                    let result: [Res]?
                }
                let chart: Chart
            }
            let decoded = try JSONDecoder().decode(MetaResp.self, from: res.data)
            if let meta = decoded.chart.result?.first?.meta,
               let p = meta.regularMarketPrice, p.isFinite, p > 0 {
                let asOf = Self.sanitizeUpstreamTimestamp(meta.regularMarketTime, now: serverNow)
                return (p, asOf)
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Guarded Dispatch

    private func handleCandidateQuote(
        asset: AssetDescriptor,
        price: Double,
        epochSeconds: TimeInterval,
        sourceLabel: String,
        isStreaming: Bool,
        changePercent: Double?
    ) async {
        let ref = referenceCloseBySymbol[asset.symbol] ?? lastQuoteBySymbol[asset.symbol]?.price
        if let ref, ref > 0 {
            let deviation = abs(price - ref) / ref
            let maxDev = LiveCandleAggregator.defaultMaxTickDeviation(for: asset.marketClass)
            if deviation > maxDev {
                // Prevent permanent weekend/earnings gap lockout on REST polls while still rejecting
                // single outlier spikes and >15% scale mismatches (e.g. SPY vs US500).
                if !isStreaming && deviation <= 0.15 {
                    if let prevGapPrice = pollGapConfirmBySymbol[asset.symbol],
                       abs(price - prevGapPrice) / max(prevGapPrice, 1e-9) <= 0.005 {
                        referenceCloseBySymbol[asset.symbol] = price
                        pollGapConfirmBySymbol.removeValue(forKey: asset.symbol)
                    } else {
                        pollGapConfirmBySymbol[asset.symbol] = price
                        return
                    }
                } else {
                    return
                }
            }
        }
        pollGapConfirmBySymbol.removeValue(forKey: asset.symbol)
        let quote = LivePriceQuote(
            symbol: asset.symbol,
            price: price,
            asOfEpochSeconds: epochSeconds,
            sourceLabel: sourceLabel,
            isStreaming: isStreaming,
            changePercent: changePercent
        )
        let prevQuote = lastQuoteBySymbol[asset.symbol]
        lastQuoteBySymbol[asset.symbol] = quote

        // High-priority unthrottled tick dispatch strictly for armed "scalp_margin_watch" symbols
        let isMarginWatched = (owners[Self.scalpMarginWatchOwner]?.contains(asset.symbol) == true)
            || (armedScalpMarginSymbol == asset.symbol)
        if isMarginWatched {
            await onScalpMarginTick?(quote)
        }

        let nowDispatch = Date().timeIntervalSince1970
        let lastDispatched = lastDispatchedAtBySymbol[asset.symbol] ?? 0
        let significantMove: Bool = {
            guard let prevPrice = prevQuote?.price, prevPrice > 0 else { return true }
            return abs(price - prevPrice) / prevPrice >= 0.0025
        }()
        if !isStreaming || prevQuote == nil || significantMove || (nowDispatch - lastDispatched) >= Self.minStreamDispatchIntervalSeconds {
            lastDispatchedAtBySymbol[asset.symbol] = nowDispatch
            await onQuote(quote)
        }
    }
}

// MARK: - Per-Symbol Isolated Observation Slot

/// Per-symbol `@Observable` live quote & tracking state.
/// Reading `livePriceService.slot(for: symbol)` or `livePriceService.latest(for: symbol)` inside
/// a SwiftUI view body subscribes ONLY to that single symbol — zero cross-symbol feed redraw storms.
@MainActor
@Observable
public final class LiveQuoteSlot {
    public let symbol: String
    public fileprivate(set) var quote: LivePriceQuote?
    public fileprivate(set) var isTracked: Bool

    public init(symbol: String, quote: LivePriceQuote? = nil, isTracked: Bool = false) {
        self.symbol = symbol
        self.quote = quote
        self.isTracked = isTracked
    }
}

// MARK: - MainActor Observable Facade

@MainActor
@Observable
public final class LivePriceService {
    public private(set) var activeSymbols: [String] = []
    public private(set) var isForegroundActive: Bool = false
    public var onQuoteReceived: ((LivePriceQuote) -> Void)?
    /// Unthrottled callback strictly for armed `"scalp_margin_watch"` symbols (zero parent card redraws).
    public var onScalpMarginTick: ((LivePriceQuote) -> Void)?
    /// Immediate bar-seal callback when Binance WS delivers `isCandleClosed == true`.
    public var onBinanceBarClosed: ((String, BinanceKlineStreamTick) -> Void)?

    /// Non-observed slot registry so reading/creating a per-symbol `LiveQuoteSlot` inside SwiftUI `View.body`
    /// never triggers state-mutation warnings and never couples unrelated symbols.
    @ObservationIgnored private var slotsBySymbol: [String: LiveQuoteSlot] = [:]
    @ObservationIgnored private var latestQuotesCache: [String: LivePriceQuote] = [:]
    @ObservationIgnored private var engine: LivePriceEngine?
    @ObservationIgnored private var lastPublishTimeBySymbol: [String: TimeInterval] = [:]
    @ObservationIgnored private let minimumUIQuoteIntervalSeconds: TimeInterval = 0.50
    @ObservationIgnored private var commandQueueTail: Task<Void, Never>?
    @ObservationIgnored private var currentTradFiMode: TradFiLiveFeedMode = .autoStreamWithBackup
    @ObservationIgnored private var currentCryptoMode: CryptoLiveFeedMode = .liveStream
    @ObservationIgnored private var currentActiveSymbolsSet: Set<String> = []
    @ObservationIgnored private var currentForegroundActive: Bool = false

    public init(http: any HTTPTransport = URLSessionHTTPClient()) {
        for asset in WatchlistDefaults.assets {
            slotsBySymbol[asset.symbol] = LiveQuoteSlot(symbol: asset.symbol)
        }
        self.engine = LivePriceEngine(
            http: http,
            onQuote: { [weak self] quote in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    let now = Date().timeIntervalSince1970
                    let prev = self.latestQuotesCache[quote.symbol]
                    let lastPub = self.lastPublishTimeBySymbol[quote.symbol] ?? 0
                    self.latestQuotesCache[quote.symbol] = quote
                    // Always run trade monitor callback; throttle per-symbol @Observable slot writes to <= 4 Hz
                    self.onQuoteReceived?(quote)
                    if prev == nil || (now - lastPub) >= self.minimumUIQuoteIntervalSeconds {
                        self.lastPublishTimeBySymbol[quote.symbol] = now
                        let targetSlot = self.slot(for: quote.symbol)
                        if targetSlot.quote != quote {
                            targetSlot.quote = quote
                        }
                    }
                }
            },
            onScalpMarginTick: { [weak self] quote in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.latestQuotesCache[quote.symbol] = quote
                    self.onScalpMarginTick?(quote)
                }
            },
            onBinanceBarClosed: { [weak self] symbol, tick in
                await MainActor.run { [weak self] in
                    self?.onBinanceBarClosed?(symbol, tick)
                }
            }
        )
    }

    private func enqueueCommand(_ operation: @escaping @MainActor () async -> Void) {
        let previous = commandQueueTail
        commandQueueTail = Task { @MainActor in
            await previous?.value
            await operation()
        }
    }

    /// Returns the isolated per-symbol `LiveQuoteSlot`. Safe to read inside SwiftUI `View.body`.
    public func slot(for symbol: String) -> LiveQuoteSlot {
        if let existing = slotsBySymbol[symbol] {
            return existing
        }
        let created = LiveQuoteSlot(
            symbol: symbol,
            quote: latestQuotesCache[symbol],
            isTracked: computeIsTracked(symbol: symbol)
        )
        slotsBySymbol[symbol] = created
        return created
    }

    /// Non-observed snapshot of latest quotes for non-UI callers.
    public var quotes: [String: LivePriceQuote] {
        latestQuotesCache
    }

    /// Reads ONLY the per-symbol `LiveQuoteSlot.quote`, isolating SwiftUI observation per symbol.
    public func latest(for symbol: String) -> LivePriceQuote? {
        slot(for: symbol).quote
    }

    /// Reads ONLY the per-symbol `LiveQuoteSlot.isTracked`, reflecting 8-symbol LRU cap & feed mode honesty.
    public func isSymbolTracked(_ symbol: String) -> Bool {
        slot(for: symbol).isTracked
    }

    public func livePriceMap() -> [String: Double] {
        var map: [String: Double] = [:]
        map.reserveCapacity(latestQuotesCache.count)
        for (sym, q) in latestQuotesCache {
            map[sym] = q.price
        }
        return map
    }

    public func acquire(owner: String, symbols: [String]) {
        guard let engine else { return }
        enqueueCommand { [weak self] in
            let active = await engine.acquire(owner: owner, symbols: symbols)
            guard let self else { return }
            self.currentActiveSymbolsSet = Set(active)
            if self.activeSymbols != active {
                self.activeSymbols = active
            }
            self.syncTrackedSlots()
        }
    }

    public func release(owner: String) {
        guard let engine else { return }
        enqueueCommand { [weak self] in
            let active = await engine.release(owner: owner)
            guard let self else { return }
            self.currentActiveSymbolsSet = Set(active)
            if self.activeSymbols != active {
                self.activeSymbols = active
            }
            self.syncTrackedSlots()
        }
    }

    /// Arms or disarms the high-priority unthrottled `"scalp_margin_watch"` owner for a single symbol.
    /// Accelerates TradFi fallback polling to `2.75s / interval=1m` ONLY while armed in foreground.
    public func setScalpMarginArmed(_ armed: Bool, symbol: String?) {
        guard let engine else { return }
        let target = armed ? symbol.flatMap { $0.isEmpty ? nil : $0 } : nil
        enqueueCommand { [weak self] in
            await engine.setScalpMarginArmed(armed, symbol: target)
            let active: [String]
            if let target {
                active = await engine.acquire(owner: LivePriceEngine.scalpMarginWatchOwner, symbols: [target])
            } else {
                active = await engine.release(owner: LivePriceEngine.scalpMarginWatchOwner)
            }
            guard let self else { return }
            self.currentActiveSymbolsSet = Set(active)
            if self.activeSymbols != active {
                self.activeSymbols = active
            }
            self.syncTrackedSlots()
        }
    }

    public func setForegroundActive(_ active: Bool) {
        currentForegroundActive = active
        if isForegroundActive != active {
            isForegroundActive = active
        }
        syncTrackedSlots()
        guard let engine else { return }
        enqueueCommand {
            await engine.setForegroundActive(active)
        }
    }

    public func updateModes(tradFi: TradFiLiveFeedMode, crypto: CryptoLiveFeedMode) {
        currentTradFiMode = tradFi
        currentCryptoMode = crypto
        syncTrackedSlots()
        guard let engine else { return }
        enqueueCommand {
            await engine.updateModes(tradFi: tradFi, crypto: crypto)
        }
    }

    public func seedReferenceClose(_ price: Double, for symbol: String) {
        guard let engine else { return }
        enqueueCommand {
            await engine.seedReferenceClose(price, for: symbol)
        }
    }

    /// Direct injection helper for deterministic unit tests and manual quote refresh.
    public func ingestExternalQuote(_ quote: LivePriceQuote) {
        latestQuotesCache[quote.symbol] = quote
        let targetSlot = slot(for: quote.symbol)
        if targetSlot.quote != quote {
            targetSlot.quote = quote
        }
        onQuoteReceived?(quote)
        onScalpMarginTick?(quote)
    }

    /// Awaits completion of all queued `acquire`/`release`/`updateModes` commands (for deterministic tests).
    public func flushPendingCommands() async {
        await commandQueueTail?.value
    }

    private func computeIsTracked(symbol: String) -> Bool {
        guard currentForegroundActive, currentActiveSymbolsSet.contains(symbol) else { return false }
        let isCrypto = WatchlistDefaults.descriptor(for: symbol)?.marketClass == .crypto
        return isCrypto ? (currentCryptoMode != .off) : (currentTradFiMode != .off)
    }

    private func syncTrackedSlots() {
        var trackedSet: Set<String> = []
        if currentForegroundActive {
            for sym in currentActiveSymbolsSet where computeIsTracked(symbol: sym) {
                trackedSet.insert(sym)
                _ = slot(for: sym)
            }
        }
        for (sym, existingSlot) in slotsBySymbol {
            let shouldTrack = trackedSet.contains(sym)
            if existingSlot.isTracked != shouldTrack {
                existingSlot.isTracked = shouldTrack
            }
        }
    }
}
