import Foundation
import Observation
import os
import SignalEngine

private final class LivePriceISO8601ParserPool: @unchecked Sendable {
    static let shared = LivePriceISO8601ParserPool()

    private let lock = OSAllocatedUnfairLock()
    private let isoFrac: ISO8601DateFormatter
    private let isoPlain: ISO8601DateFormatter

    private init() {
        let frac = ISO8601DateFormatter()
        frac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        self.isoFrac = frac
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        self.isoPlain = plain
    }

    func parse(_ raw: String) -> Date? {
        lock.withLock {
            isoFrac.date(from: raw) ?? isoPlain.date(from: raw)
        }
    }
}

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
    public let pollIntervalSeconds: Int?

    public init(
        symbol: String,
        price: Double,
        asOfEpochSeconds: TimeInterval,
        sourceLabel: String,
        isStreaming: Bool,
        changePercent: Double? = nil,
        pollIntervalSeconds: Int? = nil
    ) {
        self.symbol = symbol
        self.price = price
        self.asOfEpochSeconds = asOfEpochSeconds
        self.sourceLabel = sourceLabel
        self.isStreaming = isStreaming
        self.changePercent = changePercent
        self.pollIntervalSeconds = pollIntervalSeconds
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
            if isStreaming { return "Live" }
            let interval = pollIntervalSeconds ?? (sourceLabel.localizedCaseInsensitiveContains("Binance") ? 3 : 10)
            return "Updates every ~\(interval)s"
        case .delayed:
            return "Delayed"
        case .offline:
            return "OFFLINE"
        }
    }
}

// MARK: - Pure Binance Vision WS Message Parser (Testable)

public struct BinanceKlineStreamTick: Sendable, Equatable {
    public let binanceSymbol: String
    public let price: Double
    public let epochSeconds: TimeInterval
    public let volume: Double?
    public let isCandleClosed: Bool
}

public enum BinanceLiveStreamParser {
    /// Parses a Binance combined stream `/stream?streams=...` or raw `/ws/...` kline JSON frame.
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

        let eventTimeMs = (payload["E"] as? Double) ?? (k["T"] as? Double)
        let epochSec = eventTimeMs.map { $0 / 1000.0 } ?? Date().timeIntervalSince1970
        let vol = (k["v"] as? String).flatMap(Double.init)
        let isClosed = (k["x"] as? Bool) ?? false

        return BinanceKlineStreamTick(
            binanceSymbol: sym.uppercased(),
            price: closePrice,
            epochSeconds: epochSec,
            volume: vol,
            isCandleClosed: isClosed
        )
    }
}

// MARK: - Pure OKX Public WS Ticker Parser (Testable Failover)

public struct OKXTickerStreamTick: Sendable, Equatable {
    public let instId: String
    public let price: Double
    public let epochSeconds: TimeInterval
    public let changePercent: Double?

    public init(
        instId: String,
        price: Double,
        epochSeconds: TimeInterval,
        changePercent: Double? = nil
    ) {
        self.instId = instId
        self.price = price
        self.epochSeconds = epochSeconds
        self.changePercent = changePercent
    }
}

public enum OKXLiveStreamParser {
    /// Parses an OKX public v5 WebSocket `tickers` channel frame (`wss://ws.okx.com:8443/ws/v5/public`).
    public static func parseTickerFrame(_ text: String) -> OKXTickerStreamTick? {
        if text == "pong" { return nil }
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let arg = root["arg"] as? [String: Any],
              (arg["channel"] as? String) == "tickers",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first,
              let instId = (first["instId"] as? String) ?? (arg["instId"] as? String),
              let lastStr = first["last"] as? String,
              let lastPrice = Double(lastStr),
              lastPrice.isFinite, lastPrice > 0
        else { return nil }

        let tsMs: Double? = (first["ts"] as? String).flatMap(Double.init) ?? (first["ts"] as? Double)
        let epochSec = tsMs.flatMap { $0.isFinite && $0 > 0 ? $0 / 1000.0 : nil } ?? Date().timeIntervalSince1970

        let changePct: Double? = {
            guard let openStr = first["open24h"] as? String,
                  let openPx = Double(openStr),
                  openPx.isFinite, openPx > 0
            else { return nil }
            let pct = ((lastPrice - openPx) / openPx) * 100.0
            return pct.isFinite ? pct : nil
        }()

        return OKXTickerStreamTick(
            instId: instId.uppercased(),
            price: lastPrice,
            epochSeconds: epochSec,
            changePercent: changePct
        )
    }
}

// MARK: - Live Price Diagnostics Telemetry Snapshot

public struct LivePriceTelemetrySnapshot: Sendable, Equatable {
    public let isForegroundActive: Bool
    public let activeSymbols: [String]
    public let activeCryptoVenueLabel: String
    public let activeTradFiVenueLabel: String
    public let cryptoFailoverCount: Int
    public let cryptoReconnectCount: Int
    public let tradFiReconnectCount: Int
    public let forcedPollTradFiSymbols: [String]
    public let streamingQuoteCount: Int
    public let polledQuoteCount: Int
    public let staleOrOfflineQuoteCount: Int
    public let cryptoMode: CryptoLiveFeedMode
    public let tradFiMode: TradFiLiveFeedMode

    public init(
        isForegroundActive: Bool,
        activeSymbols: [String],
        activeCryptoVenueLabel: String,
        activeTradFiVenueLabel: String,
        cryptoFailoverCount: Int,
        cryptoReconnectCount: Int,
        tradFiReconnectCount: Int,
        forcedPollTradFiSymbols: [String],
        streamingQuoteCount: Int,
        polledQuoteCount: Int,
        staleOrOfflineQuoteCount: Int,
        cryptoMode: CryptoLiveFeedMode,
        tradFiMode: TradFiLiveFeedMode
    ) {
        self.isForegroundActive = isForegroundActive
        self.activeSymbols = activeSymbols
        self.activeCryptoVenueLabel = activeCryptoVenueLabel
        self.activeTradFiVenueLabel = activeTradFiVenueLabel
        self.cryptoFailoverCount = cryptoFailoverCount
        self.cryptoReconnectCount = cryptoReconnectCount
        self.tradFiReconnectCount = tradFiReconnectCount
        self.forcedPollTradFiSymbols = forcedPollTradFiSymbols
        self.streamingQuoteCount = streamingQuoteCount
        self.polledQuoteCount = polledQuoteCount
        self.staleOrOfflineQuoteCount = staleOrOfflineQuoteCount
        self.cryptoMode = cryptoMode
        self.tradFiMode = tradFiMode
    }
}

// MARK: - LivePriceEngine (Actor)

/// Foreground-only, owner-scoped live price engine enforcing an 8-symbol LRU cap.
/// - Crypto: Binance Vision WebSocket (`wss://data-stream.binance.vision`), 3s REST fallback.
/// - TradFi: Yahoo Live WebSocket (`wss://streamer.finance.yahoo.com/`) with seamless fallback
///   to `biquote.io` -> Yahoo REST (~10s polling). Twelve Data is NEVER used for live prices.
public actor LivePriceEngine {
    public static let maxActiveSymbols: Int = 8
    private static let binanceReconnectMaxAgeSeconds: TimeInterval = 23 * 3_600

    private let http: any HTTPTransport
    private let session: URLSession
    private let yahooStream: YahooLiveStreamAdapter
    private let onQuote: @Sendable (LivePriceQuote) async -> Void
    private let onVenueStatus: (@Sendable (_ cryptoVenue: String, _ tradFiVenue: String, _ failoverCount: Int) async -> Void)?

    private struct StreamingGapState: Sendable {
        let initialReferencePrice: Double
        var confirmCount: Int
        var lastEpochSeconds: TimeInterval
    }

    private struct PolledTradFiSample: Sendable {
        let asset: AssetDescriptor
        let price: Double
        let asOfEpochSeconds: TimeInterval
        let sourceLabel: String
    }

    private struct PolledCryptoSample: Sendable {
        let asset: AssetDescriptor
        let price: Double
        let asOfEpochSeconds: TimeInterval
        let sourceLabel: String
        let changePercent: Double?
        let usedOKXFailover: Bool
    }

    private var owners: [String: [String]] = [:]
    private var ownerOrder: [String] = []
    private var activeSymbols: [String] = []
    private var referenceCloseBySymbol: [String: Double] = [:]
    private var lastQuoteBySymbol: [String: LivePriceQuote] = [:]
    /// Symbols whose Yahoo WS stream repeatedly failed scale/bad-tick check -> force biquote poll.
    private var forcePollTradFiSymbols: Set<String> = []
    private var yahooBadTickCountBySymbol: [String: Int] = [:]
    private var pollGapConfirmBySymbol: [String: Double] = [:]
    /// 3-tick clustered gap-confirmation state for streaming WebSocket moves (`<= 25%` crypto / `<= 15%` TradFi).
    private var streamingGapBySymbol: [String: StreamingGapState] = [:]

    private var tradFiMode: TradFiLiveFeedMode = .autoStreamWithBackup
    private var cryptoMode: CryptoLiveFeedMode = .liveStream
    private var isForegroundActive: Bool = false
    private var streamsRunning: Bool = false

    private var activeCryptoVenueLabel: String = "Idle"
    private var activeTradFiVenueLabel: String = "Idle"
    private var cryptoFailoverCount: Int = 0
    private var cryptoReconnectCount: Int = 0
    private var tradFiReconnectCount: Int = 0
    private var binanceConsecutiveFailures: Int = 0

    private var binanceWS: URLSessionWebSocketTask?
    private var okxWS: URLSessionWebSocketTask?
    private var binanceWSTask: Task<Void, Never>?
    private var binancePingTask: Task<Void, Never>?
    private var okxHeartbeatTask: Task<Void, Never>?
    private var cryptoPollTask: Task<Void, Never>?
    private var tradFiPollTask: Task<Void, Never>?
    private var yahooReconnectTask: Task<Void, Never>?
    private var yahooReconnectAttempt: Int = 0

    public init(
        http: any HTTPTransport = URLSessionHTTPClient(),
        session: URLSession = .shared,
        onQuote: @escaping @Sendable (LivePriceQuote) async -> Void,
        onVenueStatus: (@Sendable (_ cryptoVenue: String, _ tradFiVenue: String, _ failoverCount: Int) async -> Void)? = nil
    ) {
        self.http = http
        self.session = session
        self.yahooStream = YahooLiveStreamAdapter(session: session)
        self.onQuote = onQuote
        self.onVenueStatus = onVenueStatus
    }

    public nonisolated static func jitteredBackoff(
        baseSeconds: Double,
        attempt: Int,
        maxSeconds: Double = 30.0,
        jitterUnit: Double? = nil
    ) -> Double {
        let safeBase = (baseSeconds.isFinite && baseSeconds > 0) ? baseSeconds : 2.0
        let safeMax = (maxSeconds.isFinite && maxSeconds >= safeBase) ? maxSeconds : 30.0
        let exponent = Double(max(0, min(attempt, 8)))
        let raw = min(safeMax, safeBase * pow(2.0, exponent))
        let unit: Double = {
            if let u = jitterUnit, u.isFinite {
                return min(1.0, max(0.0, u))
            }
            return Double.random(in: 0.0...1.0)
        }()
        let multiplier = 0.8 + (0.4 * unit) // ±20% jitter
        return max(0.5, min(safeMax, raw * multiplier))
    }

    public func currentActiveSymbols() -> [String] {
        activeSymbols
    }

    internal func isTradFiForcedToPollForTesting(_ symbol: String) -> Bool {
        forcePollTradFiSymbols.contains(symbol)
    }

    public func seedReferenceClose(_ price: Double, for symbol: String) {
        guard price.isFinite, price > 0 else { return }
        referenceCloseBySymbol[symbol] = price
        yahooBadTickCountBySymbol.removeValue(forKey: symbol)
        forcePollTradFiSymbols.remove(symbol)
        pollGapConfirmBySymbol.removeValue(forKey: symbol)
        streamingGapBySymbol.removeValue(forKey: symbol)
    }

    public func notifyNetworkRestored() async {
        yahooReconnectAttempt = 0
        binanceConsecutiveFailures = 0
        guard isForegroundActive, !activeSymbols.isEmpty else { return }
        await restartStreamsIfActive()
    }

    public func telemetrySnapshot(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) -> LivePriceTelemetrySnapshot {
        var streamingCount = 0
        var polledCount = 0
        var staleOrOfflineCount = 0
        for sym in activeSymbols {
            guard let q = lastQuoteBySymbol[sym] else {
                staleOrOfflineCount += 1
                continue
            }
            if q.freshness(nowEpochSeconds: nowEpochSeconds) == .live {
                if q.isStreaming {
                    streamingCount += 1
                } else {
                    polledCount += 1
                }
            } else {
                staleOrOfflineCount += 1
            }
        }
        return LivePriceTelemetrySnapshot(
            isForegroundActive: isForegroundActive,
            activeSymbols: activeSymbols,
            activeCryptoVenueLabel: activeCryptoVenueLabel,
            activeTradFiVenueLabel: activeTradFiVenueLabel,
            cryptoFailoverCount: cryptoFailoverCount,
            cryptoReconnectCount: cryptoReconnectCount,
            tradFiReconnectCount: tradFiReconnectCount,
            forcedPollTradFiSymbols: forcePollTradFiSymbols.sorted(),
            streamingQuoteCount: streamingCount,
            polledQuoteCount: polledCount,
            staleOrOfflineQuoteCount: staleOrOfflineCount,
            cryptoMode: cryptoMode,
            tradFiMode: tradFiMode
        )
    }

    private func publishVenueStatus() async {
        await onVenueStatus?(activeCryptoVenueLabel, activeTradFiVenueLabel, cryptoFailoverCount)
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

    /// Computes up to `maxActiveSymbols` (8) symbols prioritizing the most recently acquired owners (LRU drop).
    private func recomputeActiveSymbols() {
        var seen: Set<String> = []
        var prioritized: [String] = []
        for owner in ownerOrder.reversed() {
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

        okxHeartbeatTask?.cancel()
        okxHeartbeatTask = nil
        okxWS?.cancel(with: .normalClosure, reason: nil)
        okxWS = nil

        cryptoPollTask?.cancel()
        cryptoPollTask = nil
        tradFiPollTask?.cancel()
        tradFiPollTask = nil
        yahooReconnectTask?.cancel()
        yahooReconnectTask = nil

        await yahooStream.disconnect()
        activeCryptoVenueLabel = "Idle"
        activeTradFiVenueLabel = "Idle"
        await publishVenueStatus()
    }

    private var streamGeneration: UInt64 = 0

    private func restartStreamsIfActive() async {
        streamGeneration &+= 1
        let myGen = streamGeneration
        await stopAllConnections()
        guard myGen == streamGeneration, isForegroundActive, !activeSymbols.isEmpty else { return }

        streamsRunning = true
        yahooReconnectAttempt = 0
        let descriptors = activeSymbols.compactMap { WatchlistDefaults.descriptor(for: $0) }
        let cryptoAssets = descriptors.filter { $0.marketClass == .crypto }
        let tradFiAssets = descriptors.filter { $0.marketClass != .crypto }

        if !cryptoAssets.isEmpty {
            switch cryptoMode {
            case .liveStream:
                activeCryptoVenueLabel = "Binance Vision"
                await publishVenueStatus()
                startCryptoWebSocketWithFailover(assets: cryptoAssets, generation: myGen)
            case .poll3s:
                activeCryptoVenueLabel = "REST Poll"
                await publishVenueStatus()
                startCryptoPolling(assets: cryptoAssets, intervalSeconds: 3.0)
            case .off:
                activeCryptoVenueLabel = "Off"
                await publishVenueStatus()
            }
        }

        if !tradFiAssets.isEmpty {
            switch tradFiMode {
            case .autoStreamWithBackup:
                activeTradFiVenueLabel = "Yahoo Live"
                await publishVenueStatus()
                await startYahooStream(assets: tradFiAssets, allowPollBackup: true, generation: myGen)
                if !isForegroundActive || !streamsRunning {
                    await yahooStream.disconnect()
                    return
                }
                if myGen != streamGeneration { return }
                startTradFiPolling(assets: tradFiAssets, backupOnly: true)
            case .liveStreamOnly:
                activeTradFiVenueLabel = "Yahoo Live"
                await publishVenueStatus()
                await startYahooStream(assets: tradFiAssets, allowPollBackup: false, generation: myGen)
                if !isForegroundActive || !streamsRunning {
                    await yahooStream.disconnect()
                    return
                }
                if myGen != streamGeneration { return }
            case .poll10s:
                activeTradFiVenueLabel = "biquote.io Poll"
                await publishVenueStatus()
                startTradFiPolling(assets: tradFiAssets, backupOnly: false)
            case .off:
                activeTradFiVenueLabel = "Off"
                await publishVenueStatus()
            }
        }
    }

    // MARK: - Crypto Binance Vision -> OKX Public WS Failover & Parallel REST Fallback

    private func startCryptoWebSocketWithFailover(assets: [AssetDescriptor], generation myGen: UInt64) {
        let binanceStreams = assets.compactMap { $0.binanceSymbol?.lowercased() }.map { "\($0)@kline_1m" }
        let binanceURL = binanceStreams.isEmpty
            ? nil
            : URL(string: "wss://data-stream.binance.vision/stream?streams=\(binanceStreams.joined(separator: "/"))")
        let okxURL = URL(string: "wss://ws.okx.com:8443/ws/v5/public")

        let binanceToCanonical: [String: AssetDescriptor] = Dictionary(
            assets.compactMap { asset -> (String, AssetDescriptor)? in
                guard let b = asset.binanceSymbol?.uppercased() else { return nil }
                return (b, asset)
            },
            uniquingKeysWith: { first, _ in first }
        )
        let okxToCanonical: [String: AssetDescriptor] = Dictionary(
            assets.map { asset in
                (CryptoOrderFlowVenueSymbols.resolve(symbol: asset.symbol).okxSpotInstId.uppercased(), asset)
            },
            uniquingKeysWith: { first, _ in first }
        )

        binanceWSTask?.cancel()
        binanceWSTask = Task { [weak self] in
            var reconnectAttempt = 0
            var preferOKXFailover = (binanceURL == nil)

            while !Task.isCancelled {
                guard let self else { return }
                if preferOKXFailover, let okxURL {
                    let receivedAny = await self.runOKXCryptoWebSocketSession(
                        url: okxURL,
                        okxToCanonical: okxToCanonical,
                        generation: myGen
                    )
                    if Task.isCancelled { return }
                    if receivedAny {
                        reconnectAttempt = 0
                    } else {
                        reconnectAttempt += 1
                    }
                    await self.recordCryptoReconnect(generation: myGen)
                    await self.pollCryptoOnce(assets: assets)
                    // After OKX drops, alternate back to Binance Vision on next attempt if available
                    if binanceURL != nil {
                        preferOKXFailover = false
                    }
                } else if let binanceURL {
                    let outcome = await self.runBinanceCryptoWebSocketSession(
                        url: binanceURL,
                        binanceToCanonical: binanceToCanonical,
                        generation: myGen
                    )
                    if Task.isCancelled { return }
                    if outcome.receivedAny {
                        reconnectAttempt = 0
                        await self.resetBinanceFailures(generation: myGen)
                    } else {
                        reconnectAttempt += 1
                        let consecutive = await self.incrementBinanceFailures(generation: myGen)
                        if consecutive >= 2 && okxURL != nil {
                            preferOKXFailover = true
                            await self.markCryptoOKXFailoverActivated(generation: myGen)
                        }
                    }
                    if outcome.failed {
                        await self.recordCryptoReconnect(generation: myGen)
                        await self.pollCryptoOnce(assets: assets)
                    }
                } else {
                    await self.pollCryptoOnce(assets: assets)
                }

                let sleepSec = Self.jitteredBackoff(baseSeconds: 2.0, attempt: reconnectAttempt, maxSeconds: 30.0)
                try? await Task.sleep(for: .seconds(sleepSec))
            }
        }
    }

    private func runBinanceCryptoWebSocketSession(
        url: URL,
        binanceToCanonical: [String: AssetDescriptor],
        generation myGen: UInt64
    ) async -> (receivedAny: Bool, failed: Bool) {
        let connectedAt = Date().timeIntervalSince1970
        guard let ws = openBinanceSocket(url: url, generation: myGen) else {
            return (false, false)
        }
        activeCryptoVenueLabel = "Binance Vision"
        await publishVenueStatus()
        startBinancePingLoop(ws: ws, generation: myGen)

        var receivedAny = false
        var failed = false
        while !Task.isCancelled {
            if Date().timeIntervalSince1970 - connectedAt >= Self.binanceReconnectMaxAgeSeconds {
                break
            }
            do {
                let msg = try await ws.receive()
                if case .string(let text) = msg,
                   let tick = BinanceLiveStreamParser.parseKlineFrame(text),
                   let asset = binanceToCanonical[tick.binanceSymbol] {
                    receivedAny = true
                    await handleCandidateQuote(
                        asset: asset,
                        price: tick.price,
                        epochSeconds: tick.epochSeconds,
                        sourceLabel: "Binance Live",
                        isStreaming: true,
                        changePercent: nil
                    )
                }
            } catch {
                failed = true
                break
            }
        }

        stopBinancePingLoop(generation: myGen)
        ws.cancel(with: .goingAway, reason: nil)
        return (receivedAny, failed)
    }

    private func runOKXCryptoWebSocketSession(
        url: URL,
        okxToCanonical: [String: AssetDescriptor],
        generation myGen: UInt64
    ) async -> Bool {
        guard let ws = openOKXSocket(url: url, generation: myGen) else { return false }
        activeCryptoVenueLabel = "OKX Failover"
        await publishVenueStatus()

        let subArgs: [[String: String]] = okxToCanonical.keys.sorted().map { instId in
            ["channel": "tickers", "instId": instId]
        }
        let subPayload: [String: Any] = ["op": "subscribe", "args": subArgs]
        if let subData = try? JSONSerialization.data(withJSONObject: subPayload),
           let subText = String(data: subData, encoding: .utf8) {
            do {
                try await ws.send(.string(subText))
            } catch {
                ws.cancel(with: .goingAway, reason: nil)
                return false
            }
        }

        startOKXHeartbeatLoop(ws: ws, generation: myGen)
        let connectedAt = Date().timeIntervalSince1970
        var receivedAny = false

        while !Task.isCancelled {
            if Date().timeIntervalSince1970 - connectedAt >= Self.binanceReconnectMaxAgeSeconds {
                break
            }
            do {
                let msg = try await ws.receive()
                let text: String
                switch msg {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                if let tick = OKXLiveStreamParser.parseTickerFrame(text),
                   let asset = okxToCanonical[tick.instId] {
                    receivedAny = true
                    await handleCandidateQuote(
                        asset: asset,
                        price: tick.price,
                        epochSeconds: tick.epochSeconds,
                        sourceLabel: "OKX Live",
                        isStreaming: true,
                        changePercent: tick.changePercent
                    )
                }
            } catch {
                break
            }
        }

        stopOKXHeartbeatLoop(generation: myGen)
        ws.cancel(with: .goingAway, reason: nil)
        return receivedAny
    }

    private func openBinanceSocket(url: URL, generation myGen: UInt64) -> URLSessionWebSocketTask? {
        guard isForegroundActive, streamsRunning, streamGeneration == myGen else { return nil }
        binanceWS?.cancel(with: .normalClosure, reason: nil)
        let ws = session.webSocketTask(with: url)
        binanceWS = ws
        ws.resume()
        return ws
    }

    private func openOKXSocket(url: URL, generation myGen: UInt64) -> URLSessionWebSocketTask? {
        guard isForegroundActive, streamsRunning, streamGeneration == myGen else { return nil }
        okxWS?.cancel(with: .normalClosure, reason: nil)
        let ws = session.webSocketTask(with: url)
        okxWS = ws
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
                ws.sendPing { error in
                    if error != nil {
                        // Cancel dead/half-open socket so ws.receive() fails and triggers backoff reconnect
                        ws.cancel(with: .goingAway, reason: nil)
                    }
                }
            }
        }
    }

    private func stopBinancePingLoop(generation myGen: UInt64) {
        guard streamGeneration == myGen else { return }
        binancePingTask?.cancel()
        binancePingTask = nil
    }

    private func startOKXHeartbeatLoop(ws: URLSessionWebSocketTask, generation myGen: UInt64) {
        guard isForegroundActive, streamsRunning, streamGeneration == myGen else { return }
        okxHeartbeatTask?.cancel()
        okxHeartbeatTask = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { return }
                do {
                    try await ws.send(.string("ping"))
                } catch {
                    ws.cancel(with: .goingAway, reason: nil)
                    return
                }
            }
        }
    }

    private func stopOKXHeartbeatLoop(generation myGen: UInt64) {
        guard streamGeneration == myGen else { return }
        okxHeartbeatTask?.cancel()
        okxHeartbeatTask = nil
    }

    private func incrementBinanceFailures(generation myGen: UInt64) -> Int {
        guard streamGeneration == myGen else { return 0 }
        binanceConsecutiveFailures += 1
        return binanceConsecutiveFailures
    }

    private func resetBinanceFailures(generation myGen: UInt64) {
        guard streamGeneration == myGen else { return }
        binanceConsecutiveFailures = 0
    }

    private func markCryptoOKXFailoverActivated(generation myGen: UInt64) async {
        guard streamGeneration == myGen else { return }
        cryptoFailoverCount += 1
        activeCryptoVenueLabel = "OKX Failover"
        await publishVenueStatus()
    }

    private func recordCryptoReconnect(generation myGen: UInt64) {
        guard streamGeneration == myGen else { return }
        cryptoReconnectCount += 1
    }

    private func startCryptoPolling(assets: [AssetDescriptor], intervalSeconds: TimeInterval) {
        cryptoPollTask?.cancel()
        let pollIntervalInt = max(1, Int(intervalSeconds.rounded()))
        cryptoPollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.pollCryptoOnce(assets: assets, pollIntervalSeconds: pollIntervalInt)
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    /// Parallel crypto REST ticker poll (`withTaskGroup`) with automatic keyless OKX spot ticker failover (`"OKX Poll"`).
    internal func pollCryptoOnce(assets: [AssetDescriptor], pollIntervalSeconds: Int = 3) async {
        guard !assets.isEmpty else { return }
        let transport = self.http
        let samples: [PolledCryptoSample] = await withTaskGroup(of: PolledCryptoSample?.self) { group in
            for asset in assets {
                group.addTask {
                    await Self.fetchCryptoTickerWithOKXFailover(http: transport, asset: asset)
                }
            }
            var collected: [PolledCryptoSample] = []
            collected.reserveCapacity(assets.count)
            for await sample in group {
                if let sample {
                    collected.append(sample)
                }
            }
            return collected
        }

        var usedAnyOKXFailover = false
        for sample in samples {
            if Task.isCancelled { return }
            if sample.usedOKXFailover {
                usedAnyOKXFailover = true
            }
            await handleCandidateQuote(
                asset: sample.asset,
                price: sample.price,
                epochSeconds: sample.asOfEpochSeconds,
                sourceLabel: sample.sourceLabel,
                isStreaming: false,
                changePercent: sample.changePercent,
                pollIntervalSeconds: pollIntervalSeconds
            )
        }
        if !samples.isEmpty {
            if usedAnyOKXFailover {
                cryptoFailoverCount += 1
                activeCryptoVenueLabel = "OKX Poll"
            } else if cryptoMode == .poll3s {
                activeCryptoVenueLabel = "REST Poll"
            }
            await publishVenueStatus()
        }
    }

    private static func fetchCryptoTickerWithOKXFailover(
        http: any HTTPTransport,
        asset: AssetDescriptor
    ) async -> PolledCryptoSample? {
        if Task.isCancelled { return nil }
        // 1. Primary: Binance Vision keyless spot ticker
        if let sym = asset.binanceSymbol,
           let url = URL(string: "https://data-api.binance.vision/api/v3/ticker/price?symbol=\(sym)") {
            do {
                var req = URLRequest(url: url)
                req.timeoutInterval = 5.0
                let res = try await http.send(req, maxRetries: 0)
                struct TickerResp: Decodable { let price: String }
                let decoded = try JSONDecoder().decode(TickerResp.self, from: res.data)
                if let p = Double(decoded.price), p.isFinite, p > 0 {
                    let rawSkew = await http.estimatedClockSkewSeconds()
                    let safeSkew = rawSkew.isFinite ? rawSkew : 0.0
                    let asOf = res.effectiveServerNowEpochSeconds(fallbackSkewSeconds: safeSkew)
                    return PolledCryptoSample(
                        asset: asset,
                        price: p,
                        asOfEpochSeconds: asOf,
                        sourceLabel: "Binance Poll",
                        changePercent: nil,
                        usedOKXFailover: false
                    )
                }
            } catch is CancellationError {
                return nil
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                return nil
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    return nil
                }
                // Fall through cleanly to keyless OKX spot ticker
            }
        }

        if Task.isCancelled { return nil }
        // 2. Failover: keyless OKX v5 spot ticker
        let okxSpot = CryptoOrderFlowVenueSymbols.resolve(symbol: asset.symbol).okxSpotInstId
        guard let okxURL = URL(string: "https://www.okx.com/api/v5/market/ticker?instId=\(okxSpot)") else {
            return nil
        }
        do {
            var req = URLRequest(url: okxURL)
            req.timeoutInterval = 5.0
            let res = try await http.send(req, maxRetries: 0)
            struct OKXTickerResp: Decodable {
                struct Item: Decodable {
                    let last: String?
                    let open24h: String?
                    let ts: String?
                }
                let code: String?
                let data: [Item]?
            }
            let decoded = try JSONDecoder().decode(OKXTickerResp.self, from: res.data)
            guard decoded.code == nil || decoded.code == "0",
                  let item = decoded.data?.first,
                  let lastStr = item.last,
                  let p = Double(lastStr), p.isFinite, p > 0
            else { return nil }
            let rawSkew = await http.estimatedClockSkewSeconds()
            let safeSkew = rawSkew.isFinite ? rawSkew : 0.0
            let serverNow = res.effectiveServerNowEpochSeconds(fallbackSkewSeconds: safeSkew)
            let tsSec = item.ts.flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 / 1000.0 : nil }
            let asOf = Self.sanitizeUpstreamTimestamp(tsSec, now: serverNow)
            let changePct: Double? = item.open24h.flatMap(Double.init).flatMap { openPx in
                guard openPx.isFinite, openPx > 0 else { return nil }
                let pct = ((p - openPx) / openPx) * 100.0
                return pct.isFinite ? pct : nil
            }
            return PolledCryptoSample(
                asset: asset,
                price: p,
                asOfEpochSeconds: asOf,
                sourceLabel: "OKX Poll",
                changePercent: changePct,
                usedOKXFailover: true
            )
        } catch {
            return nil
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
            assets.compactMap { asset -> (String, AssetDescriptor)? in
                guard let y = asset.yahooSymbol, !y.isEmpty else { return nil }
                return (y.uppercased(), asset)
            },
            uniquingKeysWith: { first, _ in first }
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

        let delay = Self.jitteredBackoff(baseSeconds: 3.0, attempt: yahooReconnectAttempt, maxSeconds: 30.0)
        yahooReconnectAttempt += 1
        tradFiReconnectCount += 1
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

    internal func handleYahooTick(asset: AssetDescriptor, tick: YahooPricingTick, allowPollBackup: Bool) async {
        let ref = referenceCloseBySymbol[asset.symbol]
        let now = Date().timeIntervalSince1970
        let honestEpoch = Self.sanitizeUpstreamTimestamp(tick.timestampEpochSeconds, now: now)
        if !YahooPricingProtobufDecoder.isAcceptableTick(
            marketClass: asset.marketClass,
            price: tick.price,
            referenceClose: ref
        ) {
            // Require 2 consecutive bad/scale-mismatched ticks before forcing biquote fallback
            // so a single transient glitch tick never permanently banishes Yahoo WS.
            let badCount = (yahooBadTickCountBySymbol[asset.symbol] ?? 0) + 1
            yahooBadTickCountBySymbol[asset.symbol] = badCount
            if allowPollBackup && badCount >= 2 {
                forcePollTradFiSymbols.insert(asset.symbol)
            }
            // In liveStreamOnly mode (or for Yahoo-only ETFs like SPY/QQQ with no biquote backup),
            // route through 3-tick clustered gap confirmation so genuine <=15% moves never freeze the stream.
            if !allowPollBackup || asset.biquoteSymbol == nil {
                await handleCandidateQuote(
                    asset: asset,
                    price: tick.price,
                    epochSeconds: honestEpoch,
                    sourceLabel: "Yahoo Live",
                    isStreaming: true,
                    changePercent: tick.changePercent
                )
            }
            return
        }
        yahooBadTickCountBySymbol[asset.symbol] = 0
        forcePollTradFiSymbols.remove(asset.symbol)
        yahooReconnectAttempt = 0
        if activeTradFiVenueLabel != "Yahoo Live" {
            activeTradFiVenueLabel = "Yahoo Live"
            await publishVenueStatus()
        }
        await handleCandidateQuote(
            asset: asset,
            price: tick.price,
            epochSeconds: honestEpoch,
            sourceLabel: "Yahoo Live",
            isStreaming: true,
            changePercent: tick.changePercent
        )
    }

    private func startTradFiPolling(assets: [AssetDescriptor], backupOnly: Bool) {
        tradFiPollTask?.cancel()
        tradFiPollTask = Task { [weak self] in
            if backupOnly {
                // Give Yahoo WS a 6-second head start before polling symbols without a live stream tick
                try? await Task.sleep(for: .seconds(6))
            }
            while !Task.isCancelled {
                await self?.pollTradFiOnce(assets: assets, backupOnly: backupOnly)
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }

    internal func pollTradFiOnce(
        assets: [AssetDescriptor],
        backupOnly: Bool,
        perSymbolTimeoutSeconds: TimeInterval = 5.0
    ) async {
        let now = Date().timeIntervalSince1970
        let eligibleAssets: [AssetDescriptor] = assets.filter { asset in
            if backupOnly {
                let forced = forcePollTradFiSymbols.contains(asset.symbol)
                if !forced, let existing = lastQuoteBySymbol[asset.symbol],
                   existing.isStreaming, (now - existing.asOfEpochSeconds) < 12.0 {
                    return false
                }
            }
            return true
        }
        guard !eligibleAssets.isEmpty else { return }

        let transport = self.http
        let samples: [PolledTradFiSample] = await withTaskGroup(of: PolledTradFiSample?.self) { group in
            for asset in eligibleAssets {
                group.addTask {
                    await Self.fetchTradFiSampleWithTimeout(
                        http: transport,
                        asset: asset,
                        timeoutSeconds: perSymbolTimeoutSeconds
                    )
                }
            }
            var collected: [PolledTradFiSample] = []
            collected.reserveCapacity(eligibleAssets.count)
            for await sample in group {
                if let sample {
                    collected.append(sample)
                }
            }
            return collected
        }

        for sample in samples {
            if Task.isCancelled { return }
            await handleCandidateQuote(
                asset: sample.asset,
                price: sample.price,
                epochSeconds: sample.asOfEpochSeconds,
                sourceLabel: sample.sourceLabel,
                isStreaming: false,
                changePercent: nil,
                pollIntervalSeconds: 10
            )
        }
        if let firstLabel = samples.first?.sourceLabel, (!backupOnly || !forcePollTradFiSymbols.isEmpty) {
            let venueLabel = (firstLabel == "biquote.io") ? "biquote.io Poll" : firstLabel
            if activeTradFiVenueLabel != venueLabel {
                activeTradFiVenueLabel = venueLabel
                await publishVenueStatus()
            }
        }
    }

    private static func fetchTradFiSampleWithTimeout(
        http: any HTTPTransport,
        asset: AssetDescriptor,
        timeoutSeconds: TimeInterval
    ) async -> PolledTradFiSample? {
        await withTaskGroup(of: PolledTradFiSample?.self) { group in
            group.addTask {
                // Strictly biquote.io first, then Yahoo REST — NEVER Twelve Data for live polling
                if let sampled = await fetchBiquoteLatestPrice(http: http, asset: asset, timeoutSeconds: timeoutSeconds) {
                    return PolledTradFiSample(
                        asset: asset,
                        price: sampled.price,
                        asOfEpochSeconds: sampled.asOfEpochSeconds,
                        sourceLabel: "biquote.io"
                    )
                }
                if Task.isCancelled { return nil }
                if let sampled = await fetchYahooRestLatestPrice(http: http, asset: asset, timeoutSeconds: timeoutSeconds) {
                    return PolledTradFiSample(
                        asset: asset,
                        price: sampled.price,
                        asOfEpochSeconds: sampled.asOfEpochSeconds,
                        sourceLabel: "Yahoo Poll"
                    )
                }
                return nil
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(max(0.1, timeoutSeconds)))
                return nil
            }
            let first: PolledTradFiSample? = (await group.next()).flatMap { $0 }
            group.cancelAll()
            return first
        }
    }

    private static func fetchBiquoteLatestPrice(
        http: any HTTPTransport,
        asset: AssetDescriptor,
        timeoutSeconds: TimeInterval
    ) async -> (price: Double, asOfEpochSeconds: TimeInterval)? {
        guard let sym = asset.biquoteSymbol,
              let url = URL(string: "https://biquote.io/api/\(sym)/ohlc?interval=15m&limit=2")
        else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
        do {
            let res = try await http.send(req, maxRetries: 0)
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
                if let openTime = bar.openTime,
                   let openDate = LivePriceISO8601ParserPool.shared.parse(openTime) {
                    let openSec = openDate.timeIntervalSince1970
                    if bar.isOpen == true && (serverNow - openSec) <= 1_800.0 {
                        asOf = serverNow
                    } else {
                        asOf = Self.sanitizeUpstreamTimestamp(min(serverNow, openSec + 900.0), now: serverNow)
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

    private static func fetchYahooRestLatestPrice(
        http: any HTTPTransport,
        asset: AssetDescriptor,
        timeoutSeconds: TimeInterval
    ) async -> (price: Double, asOfEpochSeconds: TimeInterval)? {
        guard let rawSym = asset.yahooSymbol,
              let encoded = rawSym.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://query1.finance.yahoo.com/v8/finance/chart/\(encoded)?interval=1m&range=1d")
        else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = timeoutSeconds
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

    internal func handleCandidateQuote(
        asset: AssetDescriptor,
        price: Double,
        epochSeconds: TimeInterval,
        sourceLabel: String,
        isStreaming: Bool,
        changePercent: Double?,
        pollIntervalSeconds: Int? = nil
    ) async {
        guard price.isFinite, price > 0, epochSeconds.isFinite, epochSeconds > 0 else { return }
        let ref = referenceCloseBySymbol[asset.symbol] ?? lastQuoteBySymbol[asset.symbol]?.price
        if let ref, ref > 0 {
            let deviation = abs(price - ref) / ref
            let maxDev = LiveCandleAggregator.defaultMaxTickDeviation(for: asset.marketClass)
            if deviation > maxDev {
                if isStreaming {
                    // 3-tick clustered gap-confirmation recovery for streaming WebSocket moves
                    // (bounded at <= 25% crypto / <= 15% TradFi so 10x scale mismatches remain blocked,
                    // while genuine high-volatility moves never permanently freeze live streams).
                    let streamingGapCeiling: Double = (asset.marketClass == .crypto) ? 0.25 : 0.15
                    let clusterTolerance: Double = (asset.marketClass == .crypto) ? 0.015 : 0.0075
                    if deviation <= streamingGapCeiling {
                        if var state = streamingGapBySymbol[asset.symbol] {
                            guard epochSeconds > state.lastEpochSeconds else { return }
                            let distFromInitial = abs(price - state.initialReferencePrice) / max(state.initialReferencePrice, 1e-9)
                            if distFromInitial <= clusterTolerance {
                                state.confirmCount += 1
                                state.lastEpochSeconds = epochSeconds
                                if state.confirmCount >= 3 {
                                    referenceCloseBySymbol[asset.symbol] = price
                                    streamingGapBySymbol.removeValue(forKey: asset.symbol)
                                    pollGapConfirmBySymbol.removeValue(forKey: asset.symbol)
                                    yahooBadTickCountBySymbol[asset.symbol] = 0
                                    forcePollTradFiSymbols.remove(asset.symbol)
                                } else {
                                    streamingGapBySymbol[asset.symbol] = state
                                    return
                                }
                            } else {
                                streamingGapBySymbol[asset.symbol] = StreamingGapState(
                                    initialReferencePrice: price,
                                    confirmCount: 1,
                                    lastEpochSeconds: epochSeconds
                                )
                                return
                            }
                        } else {
                            streamingGapBySymbol[asset.symbol] = StreamingGapState(
                                initialReferencePrice: price,
                                confirmCount: 1,
                                lastEpochSeconds: epochSeconds
                            )
                            return
                        }
                    } else {
                        streamingGapBySymbol.removeValue(forKey: asset.symbol)
                        return
                    }
                } else {
                    // Prevent permanent weekend/earnings gap lockout on REST polls while still rejecting
                    // single outlier spikes and >15% TradFi / >25% Crypto scale mismatches.
                    let pollCeiling: Double = (asset.marketClass == .crypto) ? 0.25 : 0.15
                    if deviation <= pollCeiling {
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
        }
        pollGapConfirmBySymbol.removeValue(forKey: asset.symbol)
        streamingGapBySymbol.removeValue(forKey: asset.symbol)
        let quote = LivePriceQuote(
            symbol: asset.symbol,
            price: price,
            asOfEpochSeconds: epochSeconds,
            sourceLabel: sourceLabel,
            isStreaming: isStreaming,
            changePercent: changePercent,
            pollIntervalSeconds: pollIntervalSeconds
        )
        lastQuoteBySymbol[asset.symbol] = quote
        await onQuote(quote)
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
    public private(set) var activeCryptoVenueLabel: String = "Idle"
    public private(set) var activeTradFiVenueLabel: String = "Idle"
    public private(set) var cryptoFailoverCount: Int = 0
    public var onQuoteReceived: ((LivePriceQuote) -> Void)?

    /// Non-observed slot registry so reading/creating a per-symbol `LiveQuoteSlot` inside SwiftUI `View.body`
    /// never triggers state-mutation warnings and never couples unrelated symbols.
    @ObservationIgnored private var slotsBySymbol: [String: LiveQuoteSlot] = [:]
    @ObservationIgnored private var latestQuotesCache: [String: LivePriceQuote] = [:]
    @ObservationIgnored private var engine: LivePriceEngine?
    @ObservationIgnored private var lastPublishTimeBySymbol: [String: TimeInterval] = [:]
    @ObservationIgnored private nonisolated(unsafe) var trailingFlushTasksBySymbol: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private let minimumUIQuoteIntervalSeconds: TimeInterval
    @ObservationIgnored private nonisolated(unsafe) var commandQueueTail: Task<Void, Never>?
    @ObservationIgnored private var currentTradFiMode: TradFiLiveFeedMode = .autoStreamWithBackup
    @ObservationIgnored private var currentCryptoMode: CryptoLiveFeedMode = .liveStream
    @ObservationIgnored private var currentActiveSymbolsSet: Set<String> = []
    @ObservationIgnored private var currentForegroundActive: Bool = false

    public init(
        http: any HTTPTransport = URLSessionHTTPClient(),
        minimumUIQuoteIntervalSeconds: TimeInterval = 0.50
    ) {
        self.minimumUIQuoteIntervalSeconds = max(0.01, minimumUIQuoteIntervalSeconds)
        for asset in WatchlistDefaults.assets {
            slotsBySymbol[asset.symbol] = LiveQuoteSlot(symbol: asset.symbol)
        }
        self.engine = LivePriceEngine(
            http: http,
            onQuote: { [weak self] quote in
                await MainActor.run { [weak self] in
                    self?.receiveEngineQuote(quote)
                }
            },
            onVenueStatus: { [weak self] cryptoVenue, tradFiVenue, failovers in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    if self.activeCryptoVenueLabel != cryptoVenue {
                        self.activeCryptoVenueLabel = cryptoVenue
                    }
                    if self.activeTradFiVenueLabel != tradFiVenue {
                        self.activeTradFiVenueLabel = tradFiVenue
                    }
                    if self.cryptoFailoverCount != failovers {
                        self.cryptoFailoverCount = failovers
                    }
                }
            }
        )
    }

    deinit {
        commandQueueTail?.cancel()
        for task in trailingFlushTasksBySymbol.values {
            task.cancel()
        }
    }

    /// Processes an incoming live quote with leading + trailing-edge UI slot coalescing so
    /// SwiftUI updates stay bounded (`<= 2 Hz` default) while NEVER dropping the final tick.
    internal func receiveEngineQuote(_ quote: LivePriceQuote) {
        let now = Date().timeIntervalSince1970
        let prev = latestQuotesCache[quote.symbol]
        let lastPub = lastPublishTimeBySymbol[quote.symbol] ?? 0
        latestQuotesCache[quote.symbol] = quote
        // Always run trade monitor callback immediately; coalesce per-symbol @Observable slot writes
        onQuoteReceived?(quote)

        let elapsed = now - lastPub
        if prev == nil || elapsed >= minimumUIQuoteIntervalSeconds {
            trailingFlushTasksBySymbol.removeValue(forKey: quote.symbol)?.cancel()
            lastPublishTimeBySymbol[quote.symbol] = now
            let targetSlot = slot(for: quote.symbol)
            if targetSlot.quote != quote {
                targetSlot.quote = quote
            }
        } else if trailingFlushTasksBySymbol[quote.symbol] == nil {
            let symbol = quote.symbol
            let remaining = max(0.01, minimumUIQuoteIntervalSeconds - elapsed)
            trailingFlushTasksBySymbol[symbol] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, let self else { return }
                self.trailingFlushTasksBySymbol.removeValue(forKey: symbol)
                guard let latest = self.latestQuotesCache[symbol] else { return }
                self.lastPublishTimeBySymbol[symbol] = Date().timeIntervalSince1970
                let targetSlot = self.slot(for: symbol)
                if targetSlot.quote != latest {
                    targetSlot.quote = latest
                }
            }
        }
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

    public func setForegroundActive(_ active: Bool) {
        currentForegroundActive = active
        if isForegroundActive != active {
            isForegroundActive = active
        }
        if !active {
            for task in trailingFlushTasksBySymbol.values {
                task.cancel()
            }
            trailingFlushTasksBySymbol.removeAll()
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

    public func notifyNetworkRestored() {
        guard let engine else { return }
        enqueueCommand {
            await engine.notifyNetworkRestored()
        }
    }

    public func telemetrySnapshot(
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) async -> LivePriceTelemetrySnapshot {
        if let engine {
            return await engine.telemetrySnapshot(nowEpochSeconds: nowEpochSeconds)
        }
        return LivePriceTelemetrySnapshot(
            isForegroundActive: isForegroundActive,
            activeSymbols: activeSymbols,
            activeCryptoVenueLabel: activeCryptoVenueLabel,
            activeTradFiVenueLabel: activeTradFiVenueLabel,
            cryptoFailoverCount: cryptoFailoverCount,
            cryptoReconnectCount: 0,
            tradFiReconnectCount: 0,
            forcedPollTradFiSymbols: [],
            streamingQuoteCount: 0,
            polledQuoteCount: 0,
            staleOrOfflineQuoteCount: activeSymbols.count,
            cryptoMode: currentCryptoMode,
            tradFiMode: currentTradFiMode
        )
    }

    /// Direct injection helper for deterministic unit tests and manual quote refresh.
    public func ingestExternalQuote(_ quote: LivePriceQuote) {
        latestQuotesCache[quote.symbol] = quote
        let targetSlot = slot(for: quote.symbol)
        if targetSlot.quote != quote {
            targetSlot.quote = quote
        }
        onQuoteReceived?(quote)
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
