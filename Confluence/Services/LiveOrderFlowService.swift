import Foundation
import Observation
import os
import SignalEngine

/// Pure, deterministic anti-spoofing wall persistence tracker:
/// - Keeps the largest-size level's price inside each 2 bps log bucket (never overwritten by a smaller far level).
/// - Checks adjacent buckets (`±1`) so a 1-tick price oscillation across a bucket edge never resets confirmation.
/// - Applies a 1.5s flicker grace TTL so single-tick median flickers do not wipe 6s wall confirmation.
public struct OrderFlowWallTracker: Sendable {
    public struct WallBucketKey: Hashable, Sendable {
        public let isBid: Bool
        public let logBucket: Int64

        public init(isBid: Bool, price: Double) {
            self.isBid = isBid
            // 2 bps log-scale buckets so sub-cent coins (e.g. PEPE) and BTC never collide or overflow
            let safePrice = max(price, 1e-12)
            self.logBucket = Int64((log(safePrice) / log(1.0002)).rounded())
        }

        public init(isBid: Bool, logBucket: Int64) {
            self.isBid = isBid
            self.logBucket = logBucket
        }
    }

    private struct TrackedWall: Sendable {
        var firstSeen: TimeInterval
        var lastSeen: TimeInterval
        var bestPrice: Double
    }

    public static let wallConfirmationSeconds: TimeInterval = 6.0
    public static let wallFlickerGraceSeconds: TimeInterval = 1.5

    private var tracked: [WallBucketKey: TrackedWall] = [:]

    public init() {}

    public mutating func reset() {
        tracked.removeAll(keepingCapacity: true)
    }

    public mutating func update(
        bids: [OrderBookLevel],
        asks: [OrderBookLevel],
        now: TimeInterval
    ) -> [Double] {
        // bucket -> (price of largest level in bucket, largest quantity)
        var currentWalls: [WallBucketKey: (price: Double, quantity: Double)] = [:]

        func scanSide(_ levels: [OrderBookLevel], isBid: Bool) {
            guard levels.count >= 3 else { return }
            let sizes = levels.map(\.quantity).sorted()
            let midIdx = sizes.count / 2
            let median = (sizes.count % 2 == 0) ? ((sizes[midIdx - 1] + sizes[midIdx]) * 0.5) : sizes[midIdx]
            guard median > 0 else { return }
            let threshold = median * OrderFlowAnalyzer.wallMedianMultipleThreshold
            for lv in levels where lv.quantity >= threshold {
                let bucket = WallBucketKey(isBid: isBid, price: lv.price)
                if let existing = currentWalls[bucket] {
                    if lv.quantity > existing.quantity {
                        currentWalls[bucket] = (lv.price, lv.quantity)
                    }
                } else {
                    currentWalls[bucket] = (lv.price, lv.quantity)
                }
            }
        }

        scanSide(bids, isBid: true)
        scanSide(asks, isBid: false)

        // Retain recently-absent walls within the flicker grace TTL
        let priorTracked = tracked
        var nextTracked: [WallBucketKey: TrackedWall] = [:]
        for (bucket, entry) in priorTracked where currentWalls[bucket] == nil {
            if (now - entry.lastSeen) <= Self.wallFlickerGraceSeconds {
                nextTracked[bucket] = entry
            }
        }

        var confirmed: [Double] = []
        for (bucket, wall) in currentWalls {
            // Check exact bucket first, then adjacent ±1 buckets so 1-tick edge drift never resets 6s persistence
            let exactPrior = priorTracked[bucket]
            let leftPrior = priorTracked[WallBucketKey(isBid: bucket.isBid, logBucket: bucket.logBucket - 1)]
            let rightPrior = priorTracked[WallBucketKey(isBid: bucket.isBid, logBucket: bucket.logBucket + 1)]
            let inheritedFirstSeen: TimeInterval = {
                if let e = exactPrior { return e.firstSeen }
                switch (leftPrior, rightPrior) {
                case let (l?, r?): return min(l.firstSeen, r.firstSeen)
                case let (l?, nil): return l.firstSeen
                case let (nil, r?): return r.firstSeen
                case (nil, nil): return now
                }
            }()

            nextTracked[bucket] = TrackedWall(
                firstSeen: inheritedFirstSeen,
                lastSeen: now,
                bestPrice: wall.price
            )
            if (now - inheritedFirstSeen) >= Self.wallConfirmationSeconds {
                confirmed.append(wall.price)
            }
        }

        tracked = nextTracked
        return confirmed
    }
}

/// Pure, testable orderbook deep-merge & crossed-book helpers.
public enum OrderFlowBookMerge {
    /// Merges a slower deep REST snapshot strictly OUTSIDE the fresher WebSocket top-of-book band,
    /// pruning stale deep levels not present in the latest REST snapshot.
    /// If the current WS book is empty or crossed, replaces cleanly with the deep snapshot.
    public static func mergeDeepBookPreservingTopOfBook(
        liveBids: inout [Double: Double],
        liveAsks: inout [Double: Double],
        deepBids: [OrderBookLevel],
        deepAsks: [OrderBookLevel]
    ) {
        let bestLiveBid = liveBids.keys.max()
        let deepestLiveBid = liveBids.keys.min()
        let bestLiveAsk = liveAsks.keys.min()
        let deepestLiveAsk = liveAsks.keys.max()

        guard let bBid = bestLiveBid, let minLiveBid = deepestLiveBid,
              let bAsk = bestLiveAsk, let maxLiveAsk = deepestLiveAsk,
              bBid < bAsk
        else {
            liveBids.removeAll(keepingCapacity: true)
            liveAsks.removeAll(keepingCapacity: true)
            for b in deepBids where b.price.isFinite && b.price > 0 && b.quantity.isFinite && b.quantity > 0 {
                liveBids[b.price] = b.quantity
            }
            for a in deepAsks where a.price.isFinite && a.price > 0 && a.quantity.isFinite && a.quantity > 0 {
                liveAsks[a.price] = a.quantity
            }
            return
        }

        // Preserve fresher WS inner band [minLiveBid ... bBid] and [bAsk ... maxLiveAsk]
        // and replace everything outside that band strictly with the fresh deep REST levels.
        let innerBids = liveBids.filter { $0.key >= minLiveBid && $0.key <= bBid && $0.key < bAsk }
        let innerAsks = liveAsks.filter { $0.key >= bAsk && $0.key <= maxLiveAsk && $0.key > bBid }

        var mergedBids = innerBids
        for b in deepBids where b.price.isFinite && b.price > 0 && b.quantity.isFinite && b.quantity > 0 {
            if b.price < minLiveBid && b.price < bAsk {
                mergedBids[b.price] = b.quantity
            }
        }
        var mergedAsks = innerAsks
        for a in deepAsks where a.price.isFinite && a.price > 0 && a.quantity.isFinite && a.quantity > 0 {
            if a.price > maxLiveAsk && a.price > bBid {
                mergedAsks[a.price] = a.quantity
            }
        }
        liveBids = mergedBids
        liveAsks = mergedAsks
    }

    public static func isCrossedBook(bids: [Double: Double], asks: [Double: Double]) -> Bool {
        guard let bestBid = bids.keys.max(), let bestAsk = asks.keys.min() else { return false }
        return bestBid >= bestAsk
    }
}

private struct OrderFlowFocusConfig: Sendable, Equatable {
    var isEnabled: Bool
    var assetClass: MarketClass
    var direction: TradeDirection
    var entryPrice: Double?
    var takeProfit1: Double?
    var isLowPowerMode: Bool
}

/// Background actor executing WebSocket receives, JSON parsing, orderbook merging/sorting,
/// anti-spoofing wall persistence, and `OrderFlowAnalyzer.evaluate` strictly OFF `@MainActor`.
private actor OrderFlowStreamProcessor {
    private enum OKXMessageOutcome {
        case ignored
        case updated
        case subscriptionError
    }

    private struct BybitMessageOutcome {
        let didUpdate: Bool
        let needsReconnect: Bool
        let subscriptionError: Bool
    }

    private let adapter: CryptoOrderFlowAdapter
    private let onPublish: @Sendable (UInt64, OrderFlowSnapshot, OrderFlowAssessment) async -> Void
    private let onVenueState: @Sendable (UInt64, String?, Bool) async -> Void

    private var config: OrderFlowFocusConfig
    private var generation: UInt64 = 0
    private var streamTask: Task<Void, Never>?

    private var liveBids: [Double: Double] = [:]
    private var liveAsks: [Double: Double] = [:]
    private var liveTrades: [OrderFlowTrade] = []
    private var liveLiquidations: [OrderFlowLiquidation] = []
    private var wallTracker = OrderFlowWallTracker()
    private var bybitLastSeq: Int64?
    private var bybitHasSnapshot: Bool = false
    private var referenceSpotMid: Double?
    private var lastPublishTime: TimeInterval = 0
    private var lastSnapshot: OrderFlowSnapshot?

    private static let maxRollingTrades = 120
    private static let maxRollingLiquidations = 40
    private static let wsStaleTimeoutSeconds: TimeInterval = 15.0

    init(
        adapter: CryptoOrderFlowAdapter,
        initialConfig: OrderFlowFocusConfig,
        onPublish: @escaping @Sendable (UInt64, OrderFlowSnapshot, OrderFlowAssessment) async -> Void,
        onVenueState: @escaping @Sendable (UInt64, String?, Bool) async -> Void
    ) {
        self.adapter = adapter
        self.config = initialConfig
        self.onPublish = onPublish
        self.onVenueState = onVenueState
    }

    func updateConfig(_ newConfig: OrderFlowFocusConfig, generation myGen: UInt64, reevaluateNow: Bool) async {
        guard myGen == self.generation else { return }
        self.config = newConfig
        if let ep = newConfig.entryPrice, ep.isFinite, ep > 0 {
            self.referenceSpotMid = ep
        }
        if reevaluateNow, let snap = lastSnapshot {
            await publishEvaluation(from: snap, generation: myGen, force: true)
        }
    }

    func stop(generation newGen: UInt64, clearBuffers: Bool) {
        guard newGen >= self.generation else { return }
        self.generation = newGen
        streamTask?.cancel()
        streamTask = nil
        if clearBuffers {
            resetBookBuffers()
            referenceSpotMid = nil
            lastSnapshot = nil
        }
    }

    func start(symbol: String, config newConfig: OrderFlowFocusConfig, generation myGen: UInt64) {
        guard myGen >= self.generation else { return }
        stop(generation: myGen, clearBuffers: true)
        self.config = newConfig
        if let ep = newConfig.entryPrice, ep.isFinite, ep > 0 {
            self.referenceSpotMid = ep
        }
        let syms = CryptoOrderFlowVenueSymbols.resolve(symbol: symbol)

        streamTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            await self.runMainLoop(symbol: symbol, venueSymbols: syms, generation: myGen)
        }
    }

    private func runMainLoop(
        symbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols,
        generation myGen: UInt64
    ) async {
        // 1. Seed immediately with a fast REST snapshot so HUD appears within < 1s
        if let initial = await adapter.fetchSnapshot(
            symbol: symbol,
            assetClass: .crypto,
            referenceSpotPrice: referenceSpotMid
        ) {
            guard !Task.isCancelled, generation == myGen else { return }
            if referenceSpotMid == nil && initial.midPrice.isFinite && initial.midPrice > 0 {
                referenceSpotMid = initial.midPrice
            }
            seedBuffers(from: initial)
            await publishEvaluation(from: initial, generation: myGen, force: true)
        }

        // 2. Live WebSocket loop with bounded exponential backoff + 3-venue failover
        let venues = ["OKX", "Bybit", "Binance"]
        var venueIndex = 0
        var backoffSeconds: Double = 1.5

        while !Task.isCancelled && generation == myGen {
            let venue = venues[venueIndex % venues.count]
            // Always clear buffers before switching / reconnecting venues to prevent cross-venue book contamination
            resetBookBuffers()
            await onVenueState(myGen, venue, false)
            let didReceiveMessages = await runVenueWebSocketSession(
                venue: venue,
                symbol: symbol,
                venueSymbols: venueSymbols,
                generation: myGen
            )
            if Task.isCancelled || generation != myGen { break }
            await onVenueState(myGen, venue, false)

            if didReceiveMessages {
                backoffSeconds = 1.5
            } else {
                venueIndex += 1
                backoffSeconds = min(20.0, backoffSeconds * 1.8)
            }
            try? await Task.sleep(for: .seconds(backoffSeconds))
        }
    }

    private func resetBookBuffers() {
        liveBids.removeAll(keepingCapacity: true)
        liveAsks.removeAll(keepingCapacity: true)
        liveTrades.removeAll(keepingCapacity: true)
        liveLiquidations.removeAll(keepingCapacity: true)
        wallTracker.reset()
        bybitLastSeq = nil
        bybitHasSnapshot = false
    }

    private func resolveSessionPriceScale(
        venueSymbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols
    ) async -> Double {
        let parsed = CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: venueSymbol)
        if referenceSpotMid == nil && parsed > 1.0 {
            referenceSpotMid = await adapter.fetchSpotMidPrice(symbols: venueSymbols)
        }
        return parsed
    }

    private func verifiedScale(parsedScale: Double, rawBid: Double?, rawAsk: Double?) -> Double {
        guard let b = rawBid, let a = rawAsk, a > b else { return parsedScale }
        let rawMid = (b + a) * 0.5
        return CryptoOrderFlowVenueSymbols.reconcilePriceScale(
            parsedScale: parsedScale,
            futuresMid: rawMid,
            spotMid: referenceSpotMid
        )
    }

    // MARK: - 3-Venue Live WebSocket Runners

    private func receiveMessage(
        from ws: URLSessionWebSocketTask,
        session: URLSession
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withTaskCancellationHandler {
            try await ws.receive()
        } onCancel: {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }
    }

    /// Starts a 15-second idle/staleness watchdog that closes half-open WebSocket connections cleanly.
    private func makeStaleWatchdog(
        ws: URLSessionWebSocketTask,
        session: URLSession,
        lastActivityLock: OSAllocatedUnfairLock<TimeInterval>
    ) -> Task<Void, Never> {
        let timeout = Self.wsStaleTimeoutSeconds
        return Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if Task.isCancelled { break }
                let lastTs = lastActivityLock.withLock { $0 }
                if (Date().timeIntervalSince1970 - lastTs) >= timeout {
                    ws.cancel(with: .goingAway, reason: nil)
                    session.invalidateAndCancel()
                    break
                }
            }
        }
    }

    private func runVenueWebSocketSession(
        venue: String,
        symbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols,
        generation myGen: UInt64
    ) async -> Bool {
        switch venue {
        case "OKX":
            return await runOKXSession(symbol: symbol, venueSymbols: venueSymbols, generation: myGen)
        case "Bybit":
            return await runBybitSession(symbol: symbol, venueSymbols: venueSymbols, generation: myGen)
        case "Binance":
            return await runBinanceSession(symbol: symbol, venueSymbols: venueSymbols, generation: myGen)
        default:
            return false
        }
    }

    private func runOKXSession(
        symbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols,
        generation myGen: UInt64
    ) async -> Bool {
        guard let url = URL(string: "wss://ws.okx.com:8443/ws/v5/public") else { return false }
        let parsedScale = await resolveSessionPriceScale(venueSymbol: venueSymbols.okxSwapInstId, venueSymbols: venueSymbols)
        guard !Task.isCancelled, generation == myGen else { return false }

        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: url)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let subPayload: [String: Any] = [
            "op": "subscribe",
            "args": [
                ["channel": "books5", "instId": venueSymbols.okxSwapInstId],
                ["channel": "trades", "instId": venueSymbols.okxSwapInstId],
                ["channel": "liquidation-orders", "instType": "SWAP"]
            ]
        ]
        guard let subData = try? JSONSerialization.data(withJSONObject: subPayload),
              let subText = String(data: subData, encoding: .utf8)
        else { return false }

        do {
            try await ws.send(.string(subText))
        } catch {
            return false
        }

        let lastActivityLock = OSAllocatedUnfairLock<TimeInterval>(initialState: Date().timeIntervalSince1970)
        let watchdogTask = makeStaleWatchdog(ws: ws, session: session, lastActivityLock: lastActivityLock)

        // CRITICAL: OKX literal "ping" text heartbeat every 20 seconds so connection never silently drops at 30s
        let heartbeatTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { break }
                do {
                    try await ws.send(.string("ping"))
                } catch {
                    break
                }
            }
        }

        // Periodic 14s sz=100 REST deep-book refresh (derivative-only; preserves fresher WS top-of-book)
        let spotRef = referenceSpotMid
        let deepBookTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(14))
                if Task.isCancelled { break }
                guard let self else { break }
                let stillActive = await self.isCurrentGeneration(myGen)
                guard stillActive else { break }
                if let deep = await self.adapter.fetchDeepBook(
                    symbol: symbol,
                    assetClass: .crypto,
                    venue: "OKX",
                    requireDerivativeOnly: true,
                    referenceSpotPrice: spotRef
                ) {
                    guard !Task.isCancelled else { break }
                    await self.mergeDeepBookIfCurrent(bids: deep.bids, asks: deep.asks, generation: myGen)
                }
            }
        }
        defer {
            watchdogTask.cancel()
            heartbeatTask.cancel()
            deepBookTask.cancel()
        }

        var activeScale = parsedScale
        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard generation == myGen else { break }
                lastActivityLock.withLock { $0 = Date().timeIntervalSince1970 }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                if text == "pong" { continue }
                switch handleOKXMessage(text, underlying: venueSymbols.okxUnderlying, priceScale: &activeScale) {
                case .subscriptionError:
                    return false
                case .updated:
                    receivedAny = true
                    if !markedStreaming {
                        markedStreaming = true
                        await onVenueState(myGen, "OKX", true)
                    }
                    await emitLiveSnapshotIfDue(venue: "OKX", generation: myGen)
                case .ignored:
                    continue
                }
            } catch {
                break
            }
        }
        return receivedAny
    }

    private func runBybitSession(
        symbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols,
        generation myGen: UInt64
    ) async -> Bool {
        guard let url = URL(string: "wss://stream.bybit.com/v5/public/linear") else { return false }
        let parsedScale = await resolveSessionPriceScale(venueSymbol: venueSymbols.bybitLinearSymbol, venueSymbols: venueSymbols)
        guard !Task.isCancelled, generation == myGen else { return false }

        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: url)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let sym = venueSymbols.bybitLinearSymbol
        let subPayload: [String: Any] = [
            "op": "subscribe",
            "args": [
                "orderbook.50.\(sym)",
                "publicTrade.\(sym)",
                "allLiquidation.\(sym)"
            ]
        ]
        guard let subData = try? JSONSerialization.data(withJSONObject: subPayload),
              let subText = String(data: subData, encoding: .utf8)
        else { return false }

        do {
            try await ws.send(.string(subText))
        } catch {
            return false
        }

        let lastActivityLock = OSAllocatedUnfairLock<TimeInterval>(initialState: Date().timeIntervalSince1970)
        let watchdogTask = makeStaleWatchdog(ws: ws, session: session, lastActivityLock: lastActivityLock)

        let heartbeatTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { break }
                do {
                    try await ws.send(.string("{\"op\":\"ping\"}"))
                } catch {
                    break
                }
            }
        }
        defer {
            watchdogTask.cancel()
            heartbeatTask.cancel()
        }

        bybitLastSeq = nil
        bybitHasSnapshot = false
        var activeScale = parsedScale
        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard generation == myGen else { break }
                lastActivityLock.withLock { $0 = Date().timeIntervalSince1970 }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                let result = handleBybitMessage(text, priceScale: &activeScale)
                if result.subscriptionError {
                    return false
                }
                if result.needsReconnect {
                    // Cleanly reconnect so Bybit sends a fresh aligned `"snapshot"` frame (never splice spot REST)
                    break
                }
                if result.didUpdate {
                    receivedAny = true
                    if !markedStreaming {
                        markedStreaming = true
                        await onVenueState(myGen, "Bybit", true)
                    }
                    await emitLiveSnapshotIfDue(venue: "Bybit", generation: myGen)
                }
            } catch {
                break
            }
        }
        return receivedAny
    }

    private func runBinanceSession(
        symbol: String,
        venueSymbols: CryptoOrderFlowVenueSymbols,
        generation myGen: UInt64
    ) async -> Bool {
        let lowerSym = venueSymbols.binanceFuturesSymbol.lowercased()
        guard let url = URL(string: "wss://fstream.binance.com/stream?streams=\(lowerSym)@depth20@500ms/\(lowerSym)@aggTrade/!forceOrder@arr") else {
            return false
        }
        let parsedScale = await resolveSessionPriceScale(venueSymbol: venueSymbols.binanceFuturesSymbol, venueSymbols: venueSymbols)
        guard !Task.isCancelled, generation == myGen else { return false }

        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: url)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let lastActivityLock = OSAllocatedUnfairLock<TimeInterval>(initialState: Date().timeIntervalSince1970)
        let watchdogTask = makeStaleWatchdog(ws: ws, session: session, lastActivityLock: lastActivityLock)

        let spotRef = referenceSpotMid
        let deepBookTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(14))
                if Task.isCancelled { break }
                guard let self else { break }
                let stillActive = await self.isCurrentGeneration(myGen)
                guard stillActive else { break }
                // Refresh limit=100 if top-20 span < 25 bps (preserving fresher WS top-of-book)
                let spanBps = await self.currentBookSpanBps()
                if spanBps < 25.0,
                   let deep = await self.adapter.fetchDeepBook(
                       symbol: symbol,
                       assetClass: .crypto,
                       venue: "Binance",
                       requireDerivativeOnly: true,
                       referenceSpotPrice: spotRef
                   ) {
                    guard !Task.isCancelled else { break }
                    await self.mergeDeepBookIfCurrent(bids: deep.bids, asks: deep.asks, generation: myGen)
                }
            }
        }
        defer {
            watchdogTask.cancel()
            deepBookTask.cancel()
        }

        var activeScale = parsedScale
        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard generation == myGen else { break }
                lastActivityLock.withLock { $0 = Date().timeIntervalSince1970 }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                if handleBinanceMessage(text, expectedSymbol: venueSymbols.binanceFuturesSymbol, priceScale: &activeScale) {
                    receivedAny = true
                    if !markedStreaming {
                        markedStreaming = true
                        await onVenueState(myGen, "Binance", true)
                    }
                    await emitLiveSnapshotIfDue(venue: "Binance", generation: myGen)
                }
            } catch {
                break
            }
        }
        return receivedAny
    }

    private func isCurrentGeneration(_ gen: UInt64) -> Bool {
        generation == gen
    }

    private func mergeDeepBookIfCurrent(bids: [OrderBookLevel], asks: [OrderBookLevel], generation gen: UInt64) {
        guard generation == gen else { return }
        OrderFlowBookMerge.mergeDeepBookPreservingTopOfBook(
            liveBids: &liveBids,
            liveAsks: &liveAsks,
            deepBids: bids,
            deepAsks: asks
        )
    }

    // MARK: - Message Parsers (Strictly Off @MainActor)

    private func handleOKXMessage(_ text: String, underlying: String, priceScale: inout Double) -> OKXMessageOutcome {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return .ignored }

        if let event = (root["event"] as? String)?.lowercased(), event == "error" {
            return .subscriptionError
        }

        guard let arg = root["arg"] as? [String: Any],
              let channel = arg["channel"] as? String,
              let rows = root["data"] as? [[String: Any]],
              !rows.isEmpty
        else { return .ignored }

        switch channel {
        case "books5":
            guard let first = rows.first else { return .ignored }
            let rawBids = CryptoOrderFlowAdapter.parseStringTupleLevels(first["bids"] as? [[Any]])
            let rawAsks = CryptoOrderFlowAdapter.parseStringTupleLevels(first["asks"] as? [[Any]])
            priceScale = verifiedScale(parsedScale: priceScale, rawBid: rawBids.map(\.price).max(), rawAsk: rawAsks.map(\.price).min())
            let scaled = CryptoOrderFlowAdapter.scaleBook((rawBids, rawAsks), divisor: priceScale)
            mergeTopOfBook(bids: scaled.bids, asks: scaled.asks)
            return .updated
        case "trades":
            for row in rows {
                guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row["px"]),
                      let sz = CryptoOrderFlowAdapter.parsePositiveDouble(row["sz"]),
                      let side = (row["side"] as? String)?.lowercased()
                else { continue }
                let px = rawPx / priceScale
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["ts"]) ?? (Date().timeIntervalSince1970 * 1000.0)
                appendTrade(OrderFlowTrade(
                    price: px,
                    quantity: sz,
                    isBuyerMaker: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1000.0
                ))
            }
            return .updated
        case "liquidation-orders":
            var matched = false
            for row in rows {
                guard (row["uly"] as? String) == underlying,
                      let details = row["details"] as? [[String: Any]]
                else { continue }
                for d in details {
                    guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(d["bkPx"]),
                          let sz = CryptoOrderFlowAdapter.parsePositiveDouble(d["sz"])
                    else { continue }
                    let px = rawPx / priceScale
                    let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(d["ts"]) ?? (Date().timeIntervalSince1970 * 1000.0)
                    let posSide = (d["posSide"] as? String)?.lowercased() ?? ""
                    let side = (d["side"] as? String)?.lowercased() ?? ""
                    let isLongLiq = (posSide == "long") || (posSide.isEmpty && side == "sell")
                    appendLiquidation(OrderFlowLiquidation(
                        price: px,
                        sizeInSameUnits: sz,
                        isLongLiquidation: isLongLiq,
                        timestampEpochSeconds: tsMs / 1000.0
                    ))
                    matched = true
                }
            }
            return matched ? .updated : .ignored
        default:
            return .ignored
        }
    }

    private func handleBybitMessage(_ text: String, priceScale: inout Double) -> BybitMessageOutcome {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: false) }

        if let op = (root["op"] as? String)?.lowercased(), op == "subscribe",
           let success = root["success"] as? Bool, !success {
            return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: true)
        }

        guard let topic = root["topic"] as? String else {
            return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: false)
        }

        if topic.hasPrefix("orderbook."), let payload = root["data"] as? [String: Any] {
            let msgType = (root["type"] as? String)?.lowercased() ?? "delta"
            let seq = (payload["seq"] as? Int64) ?? (payload["seq"] as? Int).map(Int64.init)
            if msgType == "snapshot" {
                liveBids.removeAll(keepingCapacity: true)
                liveAsks.removeAll(keepingCapacity: true)
                bybitLastSeq = seq
                bybitHasSnapshot = true
            } else {
                // Reject deltas arriving prior to the initial `"snapshot"` frame
                guard bybitHasSnapshot else {
                    return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: false)
                }
                if let prev = bybitLastSeq, let curr = seq {
                    if curr <= prev {
                        return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: false)
                    }
                    if curr > prev + 100 {
                        return BybitMessageOutcome(didUpdate: false, needsReconnect: true, subscriptionError: false)
                    }
                    bybitLastSeq = curr
                } else if let curr = seq {
                    bybitLastSeq = curr
                }
            }

            if msgType == "snapshot" {
                let rawBids = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["b"] as? [[Any]])
                let rawAsks = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["a"] as? [[Any]])
                priceScale = verifiedScale(parsedScale: priceScale, rawBid: rawBids.map(\.price).max(), rawAsk: rawAsks.map(\.price).min())
            }

            if let bRows = payload["b"] as? [[Any]] {
                for row in bRows where row.count >= 2 {
                    guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row[0]) else { continue }
                    let px = rawPx / priceScale
                    let qty = (row[1] as? String).flatMap(Double.init) ?? (row[1] as? Double) ?? 0
                    if qty > 0 && qty.isFinite { liveBids[px] = qty } else { liveBids.removeValue(forKey: px) }
                }
            }
            if let aRows = payload["a"] as? [[Any]] {
                for row in aRows where row.count >= 2 {
                    guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row[0]) else { continue }
                    let px = rawPx / priceScale
                    let qty = (row[1] as? String).flatMap(Double.init) ?? (row[1] as? Double) ?? 0
                    if qty > 0 && qty.isFinite { liveAsks[px] = qty } else { liveAsks.removeValue(forKey: px) }
                }
            }
            if OrderFlowBookMerge.isCrossedBook(bids: liveBids, asks: liveAsks) {
                return BybitMessageOutcome(didUpdate: false, needsReconnect: true, subscriptionError: false)
            }
            return BybitMessageOutcome(didUpdate: true, needsReconnect: false, subscriptionError: false)
        }

        if topic.hasPrefix("publicTrade."), let rows = root["data"] as? [[String: Any]] {
            for row in rows {
                guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row["p"]),
                      let sz = CryptoOrderFlowAdapter.parsePositiveDouble(row["v"]),
                      let side = (row["S"] as? String)?.lowercased()
                else { continue }
                let px = rawPx / priceScale
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["T"]) ?? (Date().timeIntervalSince1970 * 1000.0)
                appendTrade(OrderFlowTrade(
                    price: px,
                    quantity: sz,
                    isBuyerMaker: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1000.0
                ))
            }
            return BybitMessageOutcome(didUpdate: true, needsReconnect: false, subscriptionError: false)
        }

        if topic.hasPrefix("allLiquidation."), let rows = root["data"] as? [[String: Any]] {
            for row in rows {
                guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row["p"]),
                      let sz = CryptoOrderFlowAdapter.parsePositiveDouble(row["v"]),
                      let side = (row["S"] as? String)?.lowercased()
                else { continue }
                let px = rawPx / priceScale
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["T"]) ?? (Date().timeIntervalSince1970 * 1000.0)
                appendLiquidation(OrderFlowLiquidation(
                    price: px,
                    sizeInSameUnits: sz,
                    isLongLiquidation: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1000.0
                ))
            }
            return BybitMessageOutcome(didUpdate: true, needsReconnect: false, subscriptionError: false)
        }

        return BybitMessageOutcome(didUpdate: false, needsReconnect: false, subscriptionError: false)
    }

    private func handleBinanceMessage(_ text: String, expectedSymbol: String, priceScale: inout Double) -> Bool {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stream = root["stream"] as? String,
              let payload = root["data"] as? [String: Any]
        else { return false }

        if stream.contains("@depth") {
            let rawBids = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["b"] as? [[Any]])
            let rawAsks = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["a"] as? [[Any]])
            priceScale = verifiedScale(parsedScale: priceScale, rawBid: rawBids.map(\.price).max(), rawAsk: rawAsks.map(\.price).min())
            let scaled = CryptoOrderFlowAdapter.scaleBook((rawBids, rawAsks), divisor: priceScale)
            mergeTopOfBook(bids: scaled.bids, asks: scaled.asks)
            return true
        }
        if stream.contains("@aggTrade") {
            guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(payload["p"]),
                  let qty = CryptoOrderFlowAdapter.parsePositiveDouble(payload["q"]),
                  let isBuyerMaker = payload["m"] as? Bool
            else { return false }
            let px = rawPx / priceScale
            let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(payload["T"]) ?? (Date().timeIntervalSince1970 * 1000.0)
            appendTrade(OrderFlowTrade(
                price: px,
                quantity: qty,
                isBuyerMaker: isBuyerMaker,
                timestampEpochSeconds: tsMs / 1000.0
            ))
            return true
        }
        if stream.contains("forceOrder"), let o = payload["o"] as? [String: Any] {
            guard (o["s"] as? String)?.uppercased() == expectedSymbol.uppercased(),
                  let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(o["p"]),
                  let qty = CryptoOrderFlowAdapter.parsePositiveDouble(o["q"]),
                  let side = (o["S"] as? String)?.uppercased()
            else { return false }
            let px = rawPx / priceScale
            let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(o["T"]) ?? (Date().timeIntervalSince1970 * 1000.0)
            appendLiquidation(OrderFlowLiquidation(
                price: px,
                sizeInSameUnits: qty,
                isLongLiquidation: (side == "SELL"),
                timestampEpochSeconds: tsMs / 1000.0
            ))
            return true
        }
        return false
    }

    // MARK: - Buffer, Wall Persistence & Battery-Safe Coalescing

    private func seedBuffers(from snapshot: OrderFlowSnapshot) {
        liveBids.removeAll(keepingCapacity: true)
        liveAsks.removeAll(keepingCapacity: true)
        for b in snapshot.bids { liveBids[b.price] = b.quantity }
        for a in snapshot.asks { liveAsks[a.price] = a.quantity }
        liveTrades = Array(snapshot.recentTrades.suffix(Self.maxRollingTrades))
        liveLiquidations = Array(snapshot.recentLiquidations.suffix(Self.maxRollingLiquidations))
    }

    private func mergeTopOfBook(bids: [OrderBookLevel], asks: [OrderBookLevel]) {
        guard let minNewBid = bids.map(\.price).min(),
              let maxNewBid = bids.map(\.price).max(),
              let minNewAsk = asks.map(\.price).min(),
              let maxNewAsk = asks.map(\.price).max(),
              maxNewBid < minNewAsk
        else { return }
        liveBids = liveBids.filter { $0.key < minNewBid && $0.key < minNewAsk }
        for b in bids { liveBids[b.price] = b.quantity }
        liveAsks = liveAsks.filter { $0.key > maxNewAsk && $0.key > maxNewBid }
        for a in asks { liveAsks[a.price] = a.quantity }
    }

    private func appendTrade(_ trade: OrderFlowTrade) {
        liveTrades.append(trade)
        if liveTrades.count > Self.maxRollingTrades {
            liveTrades.removeFirst(liveTrades.count - Self.maxRollingTrades)
        }
    }

    private func appendLiquidation(_ liq: OrderFlowLiquidation) {
        liveLiquidations.append(liq)
        if liveLiquidations.count > Self.maxRollingLiquidations {
            liveLiquidations.removeFirst(liveLiquidations.count - Self.maxRollingLiquidations)
        }
    }

    private func currentBookSpanBps() -> Double {
        let sortedBids = liveBids.keys.sorted(by: >)
        let sortedAsks = liveAsks.keys.sorted(by: <)
        guard let bestBid = sortedBids.first, let deepestBid = sortedBids.last,
              let bestAsk = sortedAsks.first, let deepestAsk = sortedAsks.last,
              bestBid > 0, bestAsk > 0
        else { return 0 }
        let bidSpan = ((bestBid - deepestBid) / bestBid) * 10_000.0
        let askSpan = ((deepestAsk - bestAsk) / bestAsk) * 10_000.0
        return min(bidSpan, askSpan)
    }

    private func emitLiveSnapshotIfDue(venue: String, generation myGen: UInt64) async {
        let now = Date().timeIntervalSince1970
        let minInterval: TimeInterval = config.isLowPowerMode ? (1.0 / 1.5) : 0.25
        guard (now - lastPublishTime) >= minInterval else { return }

        let bidLevels = liveBids.map { OrderBookLevel(price: $0.key, quantity: $0.value) }.sorted { $0.price > $1.price }
        let askLevels = liveAsks.map { OrderBookLevel(price: $0.key, quantity: $0.value) }.sorted { $0.price < $1.price }

        let confirmedWalls = wallTracker.update(bids: bidLevels, asks: askLevels, now: now)
        let recentLiqCutoff = now - 300.0
        let activeLiqs = liveLiquidations.filter { $0.timestampEpochSeconds >= recentLiqCutoff }

        guard let snapshot = CryptoOrderFlowAdapter.buildValidatedSnapshot(
            venue: venue,
            isLiveWebSocket: true,
            bids: bidLevels,
            asks: askLevels,
            trades: liveTrades,
            liquidations: activeLiqs,
            confirmedWallPrices: confirmedWalls,
            nowEpochSeconds: now
        ) else { return }

        await publishEvaluation(from: snapshot, generation: myGen, force: false)
    }

    private func publishEvaluation(
        from snapshot: OrderFlowSnapshot,
        generation myGen: UInt64,
        force: Bool
    ) async {
        guard generation == myGen else { return }
        let now = Date().timeIntervalSince1970
        let minInterval: TimeInterval = config.isLowPowerMode ? (1.0 / 1.5) : 0.25
        if !force && (now - lastPublishTime) < minInterval { return }
        lastPublishTime = now
        lastSnapshot = snapshot

        let assessment = OrderFlowAnalyzer.evaluate(
            snapshot: snapshot,
            marketClass: config.assetClass,
            isOrderFlowEnabled: config.isEnabled,
            isLiveEvaluation: true,
            candidateDirection: config.direction,
            entryPrice: config.entryPrice,
            takeProfit1: config.takeProfit1,
            nowEpochSeconds: now
        )
        await onPublish(myGen, snapshot, assessment)
    }
}

/// Foreground-only, focused single-symbol Crypto-Only live Order Flow WebSocket service.
/// - **Hard Crypto-Only Gate:** Never opens sockets or network requests for non-crypto markets or when OFF.
/// - **Off-MainActor Processing:** All WebSocket JSON parsing, orderbook sorting, wall persistence, and
///   `OrderFlowAnalyzer` computations run inside background actor `OrderFlowStreamProcessor`; `@MainActor`
///   receives only coalesced `(OrderFlowSnapshot, OrderFlowAssessment)` results (`<= 4 Hz` / `<= 1.5 Hz` LPM).
/// - **Battery Discipline:** Disconnects immediately on background (`scenePhase != .active`), screen exit,
///   non-crypto switch, or toggle OFF.
@MainActor
@Observable
public final class LiveOrderFlowService {
    public private(set) var latestSnapshot: OrderFlowSnapshot?
    public private(set) var latestAssessment: OrderFlowAssessment?
    public private(set) var activeSymbol: String?
    public private(set) var activeVenue: String?
    public private(set) var isStreaming: Bool = false

    @ObservationIgnored private nonisolated(unsafe) var processor: OrderFlowStreamProcessor?
    @ObservationIgnored private var isForegroundActive: Bool = false
    @ObservationIgnored private var isEnabled: Bool = false
    @ObservationIgnored private var focusedSymbol: String?
    @ObservationIgnored private var focusedAssetClass: MarketClass?
    @ObservationIgnored private var focusedDirection: TradeDirection = .neutral
    @ObservationIgnored private var focusedEntryPrice: Double?
    @ObservationIgnored private var focusedTP1: Double?
    @ObservationIgnored private var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    @ObservationIgnored private var sessionGeneration: UInt64 = 0
    @ObservationIgnored private var isSessionActive: Bool = false
    @ObservationIgnored private nonisolated(unsafe) var powerModeObserver: NSObjectProtocol?

    public init(adapter: CryptoOrderFlowAdapter) {
        let initialConfig = OrderFlowFocusConfig(
            isEnabled: false,
            assetClass: .crypto,
            direction: .neutral,
            entryPrice: nil,
            takeProfit1: nil,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        self.processor = OrderFlowStreamProcessor(
            adapter: adapter,
            initialConfig: initialConfig,
            onPublish: { [weak self] gen, snapshot, assessment in
                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    self.latestSnapshot = snapshot
                    self.latestAssessment = assessment
                }
            },
            onVenueState: { [weak self] gen, venue, streaming in
                await MainActor.run { [weak self] in
                    guard let self, self.sessionGeneration == gen else { return }
                    if self.activeVenue != venue {
                        self.activeVenue = venue
                    }
                    if self.isStreaming != streaming {
                        self.isStreaming = streaming
                    }
                }
            }
        )
        self.powerModeObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
                self.syncConfigToProcessor(reevaluateNow: false)
            }
        }
    }

    deinit {
        if let observer = powerModeObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let proc = processor {
            Task(priority: .utility) {
                await proc.stop(generation: UInt64.max, clearBuffers: true)
            }
        }
    }

    public func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        if !enabled {
            stopStream(clearState: true)
        } else {
            restartStreamIfEligible()
        }
    }

    public func setForegroundActive(_ active: Bool) {
        guard isForegroundActive != active else { return }
        isForegroundActive = active
        if active {
            restartStreamIfEligible()
        } else {
            stopStream(clearState: false)
        }
    }

    /// Focuses the single live WebSocket session on a crypto symbol (e.g. while `FullScreenChartSheet` is open).
    /// Immediately disconnects if `assetClass != .crypto` or `isEnabled == false`.
    public func focus(
        symbol: String,
        assetClass: MarketClass,
        direction: TradeDirection = .neutral,
        entryPrice: Double? = nil,
        takeProfit1: Double? = nil
    ) {
        self.focusedDirection = direction
        self.focusedEntryPrice = entryPrice
        self.focusedTP1 = takeProfit1

        // Hard Crypto-Only gate
        guard assetClass == .crypto else {
            self.focusedSymbol = nil
            self.focusedAssetClass = nil
            stopStream(clearState: true)
            return
        }

        let symbolChanged = (focusedSymbol != symbol)
        self.focusedSymbol = symbol
        self.focusedAssetClass = assetClass

        if symbolChanged {
            stopStream(clearState: true)
            restartStreamIfEligible()
        } else if !isSessionActive {
            restartStreamIfEligible()
        } else {
            syncConfigToProcessor(reevaluateNow: true)
        }
    }

    public func unfocus(symbol: String? = nil) {
        if let symbol, focusedSymbol != symbol { return }
        focusedSymbol = nil
        focusedAssetClass = nil
        stopStream(clearState: true)
    }

    public func stopStream(clearState: Bool) {
        sessionGeneration &+= 1
        let gen = sessionGeneration
        isSessionActive = false
        isStreaming = false
        if clearState {
            activeSymbol = nil
            activeVenue = nil
            latestSnapshot = nil
            latestAssessment = nil
        }
        if let processor {
            Task(priority: .utility) {
                await processor.stop(generation: gen, clearBuffers: clearState)
            }
        }
    }

    private func currentFocusConfig() -> OrderFlowFocusConfig {
        OrderFlowFocusConfig(
            isEnabled: isEnabled,
            assetClass: focusedAssetClass ?? .crypto,
            direction: focusedDirection,
            entryPrice: focusedEntryPrice,
            takeProfit1: focusedTP1,
            isLowPowerMode: isLowPowerMode
        )
    }

    private func syncConfigToProcessor(reevaluateNow: Bool) {
        guard let processor else { return }
        let gen = sessionGeneration
        let cfg = currentFocusConfig()
        Task(priority: .utility) {
            await processor.updateConfig(cfg, generation: gen, reevaluateNow: reevaluateNow)
        }
    }

    private func restartStreamIfEligible() {
        stopStream(clearState: false)
        guard isEnabled,
              isForegroundActive,
              focusedAssetClass == .crypto,
              let symbol = focusedSymbol,
              let processor
        else {
            return
        }

        sessionGeneration &+= 1
        let myGen = sessionGeneration
        isSessionActive = true
        activeSymbol = symbol
        let cfg = currentFocusConfig()

        Task(priority: .utility) {
            await processor.start(symbol: symbol, config: cfg, generation: myGen)
        }
    }
}
