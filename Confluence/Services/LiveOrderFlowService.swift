import Foundation
import Observation
import os
import SignalEngine

internal enum OKXParsedWebSocketEvent: Sendable, Equatable {
    case pong
    case subscriptionError(code: String?, message: String?)
    case books5(bids: [OrderBookLevel], asks: [OrderBookLevel])
    case trades([OrderFlowTrade])
    case liquidations([OrderFlowLiquidation])
}

internal enum BybitParsedBookLevelChange: Sendable, Equatable {
    case upsert(price: Double, quantity: Double)
    case remove(price: Double)
}

internal enum BybitParsedWebSocketEvent: Sendable, Equatable {
    case subscriptionError(message: String?)
    case orderBook(
        isSnapshot: Bool,
        seq: Int64?,
        bids: [BybitParsedBookLevelChange],
        asks: [BybitParsedBookLevelChange]
    )
    case trades([OrderFlowTrade])
    case liquidations([OrderFlowLiquidation])
}

internal enum BinanceParsedWebSocketEvent: Sendable, Equatable {
    case depth(bids: [OrderBookLevel], asks: [OrderBookLevel])
    case trade(OrderFlowTrade)
    case liquidation(OrderFlowLiquidation)
}

internal struct BybitBookDeltaResult: Sendable, Equatable {
    let didUpdate: Bool
    let needsResync: Bool
    let didPruneCrossedLevels: Bool
}

/// Deterministic, testable Bybit orderbook delta manager that detects sequence gaps and
/// immediately prunes/flags crossed books (`bestBid >= bestAsk`) for clean resynchronization.
internal struct BybitOrderBookState: Sendable {
    var bids: [Double: Double] = [:]
    var asks: [Double: Double] = [:]
    var lastSeq: Int64?
    var lastUpdateId: Int64?

    mutating func reset() {
        bids.removeAll(keepingCapacity: true)
        asks.removeAll(keepingCapacity: true)
        lastSeq = nil
        lastUpdateId = nil
    }

    mutating func replaceDeepBook(bids newBids: [OrderBookLevel], asks newAsks: [OrderBookLevel]) {
        bids.removeAll(keepingCapacity: true)
        asks.removeAll(keepingCapacity: true)
        for b in newBids { bids[b.price] = b.quantity }
        for a in newAsks { asks[a.price] = a.quantity }
        lastSeq = nil
        lastUpdateId = nil
    }

    mutating func apply(
        isSnapshot: Bool,
        seq: Int64?,
        updateId: Int64? = nil,
        bidChanges: [BybitParsedBookLevelChange],
        askChanges: [BybitParsedBookLevelChange]
    ) -> BybitBookDeltaResult {
        var needsResync = false
        if isSnapshot {
            bids.removeAll(keepingCapacity: true)
            asks.removeAll(keepingCapacity: true)
            lastSeq = seq
            lastUpdateId = updateId
        } else {
            // Validate both updateId and seq before mutating state so rejected out-of-order frames
            // leave lastUpdateId and lastSeq completely untouched.
            if let prevU = lastUpdateId, let currU = updateId, currU != 1, currU <= prevU {
                return BybitBookDeltaResult(didUpdate: false, needsResync: false, didPruneCrossedLevels: false)
            }
            if let prev = lastSeq, let curr = seq, curr <= prev {
                return BybitBookDeltaResult(didUpdate: false, needsResync: false, didPruneCrossedLevels: false)
            }

            if let currU = updateId, currU == 1 {
                // Bybit emits u == 1 on service restart requiring a fresh snapshot
                needsResync = true
            } else if let prevU = lastUpdateId, let currU = updateId {
                if currU > prevU + 1 {
                    needsResync = true
                }
                lastUpdateId = currU
            } else if let currU = updateId {
                lastUpdateId = currU
            }

            if let prev = lastSeq, let curr = seq {
                if curr > prev + 100 {
                    needsResync = true
                }
                lastSeq = curr
            } else if let curr = seq {
                lastSeq = curr
            }
        }

        var maxTouchedBid: Double? = nil
        for change in bidChanges {
            switch change {
            case .upsert(let px, let qty):
                bids[px] = qty
                maxTouchedBid = maxTouchedBid.map { max($0, px) } ?? px
            case .remove(let px):
                bids.removeValue(forKey: px)
            }
        }
        var minTouchedAsk: Double? = nil
        for change in askChanges {
            switch change {
            case .upsert(let px, let qty):
                asks[px] = qty
                minTouchedAsk = minTouchedAsk.map { min($0, px) } ?? px
            case .remove(let px):
                asks.removeValue(forKey: px)
            }
        }

        var didPruneCrossed = false
        if let bestBid = bids.keys.max(), let bestAsk = asks.keys.min(), bestBid >= bestAsk {
            needsResync = true
            didPruneCrossed = true
            // Immediately prune stale resting levels that cross the latest updated side so
            // snapshots stay valid while resync is triggered.
            if let touchedBid = maxTouchedBid, minTouchedAsk == nil {
                asks = asks.filter { $0.key > touchedBid }
            } else if let touchedAsk = minTouchedAsk, maxTouchedBid == nil {
                bids = bids.filter { $0.key < touchedAsk }
            } else if let touchedBid = maxTouchedBid, let touchedAsk = minTouchedAsk, touchedBid < touchedAsk {
                bids = bids.filter { $0.key < touchedAsk }
                asks = asks.filter { $0.key > touchedBid }
            } else {
                // Ambiguous crossing: drop resting boundary overlap until resync completes
                bids = bids.filter { $0.key < bestAsk }
                asks = asks.filter { $0.key > bestBid }
            }
        }

        return BybitBookDeltaResult(
            didUpdate: true,
            needsResync: needsResync,
            didPruneCrossedLevels: didPruneCrossed
        )
    }
}

/// Anti-spoofing liquidity wall persistence tracker with 1.5s missing-tick hysteresis so
/// single-tick size flickers around the 3x median threshold do not wipe a wall's 6s timer,
/// while spoof walls disappearing > 1.5s are evicted cleanly.
internal struct WallPersistenceTracker: Sendable {
    struct WallBucketKey: Hashable, Sendable {
        let isBid: Bool
        let logBucket: Int64

        init(isBid: Bool, price: Double) {
            self.isBid = isBid
            // 2 bps log-scale buckets so sub-cent coins (e.g. PEPE) and BTC never collide or overflow
            guard price.isFinite, price > 0 else {
                self.logBucket = Int64.min
                return
            }
            let safePrice = max(price, 1e-12)
            let rawBucket = (log(safePrice) / log(1.0002)).rounded()
            if rawBucket.isFinite,
               rawBucket >= Double(Int64.min / 2),
               rawBucket <= Double(Int64.max / 2) {
                self.logBucket = Int64(rawBucket)
            } else {
                self.logBucket = Int64.min
            }
        }
    }

    private struct WallEntry: Sendable {
        let firstSeen: TimeInterval
        var lastSeen: TimeInterval
        var lastPrice: Double
        var missingSince: TimeInterval?
    }

    static let wallConfirmationSeconds: TimeInterval = 6.0
    static let wallMissingHysteresisSeconds: TimeInterval = 1.5

    private var entries: [WallBucketKey: WallEntry] = [:]

    mutating func reset() {
        entries.removeAll(keepingCapacity: true)
    }

    mutating func update(
        bids: [OrderBookLevel],
        asks: [OrderBookLevel],
        now: TimeInterval
    ) -> [Double] {
        var currentWallBuckets: [WallBucketKey: Double] = [:]

        func scanSide(_ levels: [OrderBookLevel], isBid: Bool) {
            guard levels.count >= 3 else { return }
            let sizes = levels.map(\.quantity).sorted()
            let midIdx = sizes.count / 2
            let median = (sizes.count % 2 == 0) ? ((sizes[midIdx - 1] + sizes[midIdx]) * 0.5) : sizes[midIdx]
            guard median > 0 else { return }
            let threshold = median * OrderFlowAnalyzer.wallMedianMultipleThreshold
            for lv in levels where lv.quantity >= threshold && lv.price.isFinite && lv.price > 0 {
                let bucket = WallBucketKey(isBid: isBid, price: lv.price)
                currentWallBuckets[bucket] = lv.price
            }
        }

        scanSide(bids, isBid: true)
        scanSide(asks, isBid: false)

        // Hysteresis eviction: stamp missingSince on first absent update, retain for <= 1.5s,
        // and purge spoof walls absent > 1.5s (independent of quiet book intervals while resting).
        var updatedEntries: [WallBucketKey: WallEntry] = [:]
        updatedEntries.reserveCapacity(entries.count + currentWallBuckets.count)
        for (key, var entry) in entries {
            if currentWallBuckets[key] != nil {
                updatedEntries[key] = entry
            } else if let missingStart = entry.missingSince {
                if (now - missingStart) <= Self.wallMissingHysteresisSeconds {
                    updatedEntries[key] = entry
                }
            } else {
                entry.missingSince = now
                updatedEntries[key] = entry
            }
        }
        entries = updatedEntries

        var confirmed: [Double] = []
        for (bucket, price) in currentWallBuckets {
            if var existing = entries[bucket] {
                if let missingStart = existing.missingSince,
                   (now - missingStart) > Self.wallMissingHysteresisSeconds {
                    entries[bucket] = WallEntry(firstSeen: now, lastSeen: now, lastPrice: price, missingSince: nil)
                } else {
                    existing.lastSeen = now
                    existing.lastPrice = price
                    existing.missingSince = nil
                    entries[bucket] = existing
                    if (now - existing.firstSeen) >= Self.wallConfirmationSeconds {
                        confirmed.append(price)
                    }
                }
            } else {
                entries[bucket] = WallEntry(firstSeen: now, lastSeen: now, lastPrice: price, missingSince: nil)
            }
        }
        return confirmed
    }
}

internal enum LiveOrderFlowParser {
    static func binanceStreamURL(for binanceFuturesSymbol: String) -> URL? {
        let lowerSym = binanceFuturesSymbol.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lowerSym.isEmpty else { return nil }
        return URL(string: "wss://fstream.binance.com/stream?streams=\(lowerSym)@depth20@500ms/\(lowerSym)@aggTrade/\(lowerSym)@forceOrder")
    }

    static func parseOKXMessage(
        _ text: String,
        underlying: String,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> OKXParsedWebSocketEvent? {
        if text == "pong" { return .pong }
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        if (root["event"] as? String)?.lowercased() == "error" {
            let code = (root["code"] as? String) ?? (root["code"] as? Int).map(String.init)
            let msg = root["msg"] as? String
            return .subscriptionError(code: code, message: msg)
        }

        guard let arg = root["arg"] as? [String: Any],
              let channel = arg["channel"] as? String,
              let rows = root["data"] as? [[String: Any]],
              !rows.isEmpty
        else { return nil }

        switch channel {
        case "books5":
            guard let first = rows.first else { return nil }
            let bids = CryptoOrderFlowAdapter.parseStringTupleLevels(first["bids"] as? [[Any]])
            let asks = CryptoOrderFlowAdapter.parseStringTupleLevels(first["asks"] as? [[Any]])
            return .books5(bids: bids, asks: asks)

        case "trades":
            var trades: [OrderFlowTrade] = []
            trades.reserveCapacity(rows.count)
            for row in rows {
                guard let px = CryptoOrderFlowAdapter.parsePositiveDouble(row["px"]),
                      let sz = CryptoOrderFlowAdapter.parsePositiveDouble(row["sz"]),
                      let side = (row["side"] as? String)?.lowercased()
                else { continue }
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["ts"]) ?? (nowEpochSeconds * 1_000.0)
                trades.append(OrderFlowTrade(
                    price: px,
                    quantity: sz,
                    isBuyerMaker: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1_000.0
                ))
            }
            return trades.isEmpty ? nil : .trades(trades)

        case "liquidation-orders":
            var liqs: [OrderFlowLiquidation] = []
            for row in rows {
                guard (row["uly"] as? String) == underlying,
                      let details = row["details"] as? [[String: Any]]
                else { continue }
                for d in details {
                    guard let px = CryptoOrderFlowAdapter.parsePositiveDouble(d["bkPx"]),
                          let sz = CryptoOrderFlowAdapter.parsePositiveDouble(d["sz"])
                    else { continue }
                    let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(d["ts"]) ?? (nowEpochSeconds * 1_000.0)
                    let posSide = (d["posSide"] as? String)?.lowercased() ?? ""
                    let side = (d["side"] as? String)?.lowercased() ?? ""
                    let isLongLiq = (posSide == "long") || ((posSide.isEmpty || posSide == "net") && side == "sell")
                    liqs.append(OrderFlowLiquidation(
                        price: px,
                        sizeInSameUnits: sz,
                        isLongLiquidation: isLongLiq,
                        timestampEpochSeconds: tsMs / 1_000.0
                    ))
                }
            }
            return liqs.isEmpty ? nil : .liquidations(liqs)

        default:
            return nil
        }
    }

    static func parseBybitUpdateId(_ text: String) -> Int64? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = root["data"] as? [String: Any]
        else { return nil }
        return (payload["u"] as? Int64) ?? (payload["u"] as? Int).map(Int64.init)
    }

    static func parseBybitMessage(
        _ text: String,
        priceDivisor: Double = 1.0,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> BybitParsedWebSocketEvent? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        if let success = root["success"] as? Bool, success == false {
            let msg = (root["ret_msg"] as? String) ?? (root["retMsg"] as? String)
            return .subscriptionError(message: msg)
        }

        guard let topic = root["topic"] as? String else { return nil }

        let safeDivisor = (priceDivisor.isFinite && priceDivisor > 0) ? priceDivisor : 1.0

        if topic.hasPrefix("orderbook."), let payload = root["data"] as? [String: Any] {
            let msgType = (root["type"] as? String)?.lowercased() ?? "delta"
            let seq = (payload["seq"] as? Int64) ?? (payload["seq"] as? Int).map(Int64.init)
            var bidChanges: [BybitParsedBookLevelChange] = []
            if let bRows = payload["b"] as? [[Any]] {
                bidChanges.reserveCapacity(bRows.count)
                for row in bRows where row.count >= 2 {
                    guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row[0]) else { continue }
                    let px = rawPx / safeDivisor
                    guard px.isFinite, px > 0 else { continue }
                    if let rawQty = CryptoOrderFlowAdapter.parsePositiveDouble(row[1]) {
                        let qty = rawQty * safeDivisor
                        if qty.isFinite && qty > 0 {
                            bidChanges.append(.upsert(price: px, quantity: qty))
                        }
                    } else {
                        bidChanges.append(.remove(price: px))
                    }
                }
            }
            var askChanges: [BybitParsedBookLevelChange] = []
            if let aRows = payload["a"] as? [[Any]] {
                askChanges.reserveCapacity(aRows.count)
                for row in aRows where row.count >= 2 {
                    guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row[0]) else { continue }
                    let px = rawPx / safeDivisor
                    guard px.isFinite, px > 0 else { continue }
                    if let rawQty = CryptoOrderFlowAdapter.parsePositiveDouble(row[1]) {
                        let qty = rawQty * safeDivisor
                        if qty.isFinite && qty > 0 {
                            askChanges.append(.upsert(price: px, quantity: qty))
                        }
                    } else {
                        askChanges.append(.remove(price: px))
                    }
                }
            }
            return .orderBook(
                isSnapshot: msgType == "snapshot",
                seq: seq,
                bids: bidChanges,
                asks: askChanges
            )
        }

        if topic.hasPrefix("publicTrade."), let rows = root["data"] as? [[String: Any]] {
            var trades: [OrderFlowTrade] = []
            trades.reserveCapacity(rows.count)
            for row in rows {
                guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row["p"]),
                      let rawSz = CryptoOrderFlowAdapter.parsePositiveDouble(row["v"]),
                      let side = (row["S"] as? String)?.lowercased()
                else { continue }
                let px = rawPx / safeDivisor
                let sz = rawSz * safeDivisor
                guard px.isFinite, px > 0, sz.isFinite, sz > 0 else { continue }
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["T"]) ?? (nowEpochSeconds * 1_000.0)
                trades.append(OrderFlowTrade(
                    price: px,
                    quantity: sz,
                    isBuyerMaker: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1_000.0
                ))
            }
            return .trades(trades)
        }

        if topic.hasPrefix("allLiquidation."), let rows = root["data"] as? [[String: Any]] {
            var liqs: [OrderFlowLiquidation] = []
            liqs.reserveCapacity(rows.count)
            for row in rows {
                guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(row["p"]),
                      let rawSz = CryptoOrderFlowAdapter.parsePositiveDouble(row["v"]),
                      let side = (row["S"] as? String)?.lowercased()
                else { continue }
                let px = rawPx / safeDivisor
                let sz = rawSz * safeDivisor
                guard px.isFinite, px > 0, sz.isFinite, sz > 0 else { continue }
                let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(row["T"]) ?? (nowEpochSeconds * 1_000.0)
                liqs.append(OrderFlowLiquidation(
                    price: px,
                    sizeInSameUnits: sz,
                    isLongLiquidation: (side == "sell"),
                    timestampEpochSeconds: tsMs / 1_000.0
                ))
            }
            return .liquidations(liqs)
        }

        return nil
    }

    static func parseBinanceMessage(
        _ text: String,
        expectedSymbol: String,
        priceDivisor: Double = 1.0,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> BinanceParsedWebSocketEvent? {
        guard let data = text.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let stream = root["stream"] as? String,
              let payload = root["data"] as? [String: Any]
        else { return nil }

        let safeDivisor = (priceDivisor.isFinite && priceDivisor > 0) ? priceDivisor : 1.0

        if stream.contains("@depth") {
            let bids = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["b"] as? [[Any]], priceDivisor: safeDivisor)
            let asks = CryptoOrderFlowAdapter.parseStringTupleLevels(payload["a"] as? [[Any]], priceDivisor: safeDivisor)
            return .depth(bids: bids, asks: asks)
        }

        if stream.contains("@aggTrade") {
            guard let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(payload["p"]),
                  let rawQty = CryptoOrderFlowAdapter.parsePositiveDouble(payload["q"]),
                  let isBuyerMaker = payload["m"] as? Bool
            else { return nil }
            let px = rawPx / safeDivisor
            let qty = rawQty * safeDivisor
            guard px.isFinite, px > 0, qty.isFinite, qty > 0 else { return nil }
            let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(payload["T"]) ?? (nowEpochSeconds * 1_000.0)
            return .trade(OrderFlowTrade(
                price: px,
                quantity: qty,
                isBuyerMaker: isBuyerMaker,
                timestampEpochSeconds: tsMs / 1_000.0
            ))
        }

        if stream.contains("forceOrder"), let o = payload["o"] as? [String: Any] {
            guard (o["s"] as? String)?.uppercased() == expectedSymbol.uppercased(),
                  let rawPx = CryptoOrderFlowAdapter.parsePositiveDouble(o["ap"])
                      ?? CryptoOrderFlowAdapter.parsePositiveDouble(o["p"]),
                  let rawQty = CryptoOrderFlowAdapter.parsePositiveDouble(o["q"]),
                  let side = (o["S"] as? String)?.uppercased()
            else { return nil }
            let px = rawPx / safeDivisor
            let qty = rawQty * safeDivisor
            guard px.isFinite, px > 0, qty.isFinite, qty > 0 else { return nil }
            let tsMs = CryptoOrderFlowAdapter.parsePositiveDouble(o["T"]) ?? (nowEpochSeconds * 1_000.0)
            return .liquidation(OrderFlowLiquidation(
                price: px,
                sizeInSameUnits: qty,
                isLongLiquidation: (side == "SELL"),
                timestampEpochSeconds: tsMs / 1_000.0
            ))
        }

        return nil
    }
}

internal struct OrderFlowFocusConfig: Sendable, Equatable {
    var isEnabled: Bool
    var assetClass: MarketClass
    var direction: TradeDirection
    var entryPrice: Double?
    var takeProfit1: Double?
    var isLowPowerMode: Bool
}

/// Background actor executing WebSocket receives, JSON parsing, orderbook merging/sorting,
/// anti-spoofing wall persistence, and `OrderFlowAnalyzer.evaluate` strictly OFF `@MainActor`.
internal actor OrderFlowStreamProcessor {
    private let adapter: CryptoOrderFlowAdapter
    private let onPublish: @Sendable (UInt64, OrderFlowSnapshot, OrderFlowAssessment) async -> Void
    private let onVenueState: @Sendable (UInt64, String?, Bool) async -> Void

    private var config: OrderFlowFocusConfig
    private var generation: UInt64 = 0
    private var isPermanentlyStopped: Bool = false
    private var streamTask: Task<Void, Never>?

    private var bybitBook = BybitOrderBookState()
    private var liveTrades: [OrderFlowTrade] = []
    private var liveLiquidations: [OrderFlowLiquidation] = []
    private var wallTracker = WallPersistenceTracker()
    private var lastPublishTime: TimeInterval = 0
    private var lastSnapshot: OrderFlowSnapshot?

    private static let firstDataWatchdogSeconds: TimeInterval = 10.0
    private static let minimumHealthySessionSeconds: TimeInterval = 15.0
    private static let maxRollingTrades = 120
    private static let maxRollingLiquidations = 40

    internal var isStoppedPermanentlyForTesting: Bool {
        isPermanentlyStopped
    }

    internal var hasActiveStreamTaskForTesting: Bool {
        streamTask != nil
    }

    internal var currentConfigForTesting: OrderFlowFocusConfig {
        config
    }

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

    func updateConfig(_ newConfig: OrderFlowFocusConfig, generation expectedGen: UInt64, reevaluateNow: Bool) async {
        guard !isPermanentlyStopped, expectedGen == self.generation else { return }
        self.config = newConfig
        if reevaluateNow, let snap = lastSnapshot {
            await publishEvaluation(from: snap, generation: generation, force: true)
        }
    }

    func stop(generation newGen: UInt64, clearBuffers: Bool) {
        guard !isPermanentlyStopped, newGen >= self.generation else { return }
        self.generation = newGen
        streamTask?.cancel()
        streamTask = nil
        if clearBuffers {
            resetBookBuffers()
            lastSnapshot = nil
        }
    }

    func stopImmediately() {
        self.isPermanentlyStopped = true
        self.generation &+= 1
        streamTask?.cancel()
        streamTask = nil
        resetBookBuffers()
        lastSnapshot = nil
    }

    func start(symbol: String, config newConfig: OrderFlowFocusConfig, generation myGen: UInt64) {
        guard !isPermanentlyStopped, myGen >= self.generation else { return }
        stop(generation: myGen, clearBuffers: true)
        self.config = newConfig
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
        guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { return }

        // 1. Seed immediately with a fast REST snapshot so HUD appears within < 1s
        if let initial = await adapter.fetchSnapshot(symbol: symbol, assetClass: .crypto) {
            guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { return }
            seedBuffers(from: initial)
            await publishEvaluation(from: initial, generation: myGen, force: true)
        }

        // 2. Live WebSocket loop with bounded exponential backoff + 3-venue failover
        let venues = ["OKX", "Bybit", "Binance"]
        var venueIndex = 0
        var backoffSeconds: Double = 1.5

        while !Task.isCancelled && !isPermanentlyStopped && generation == myGen {
            let venue = venues[venueIndex % venues.count]
            let sessionStart = Date().timeIntervalSince1970
            await onVenueState(myGen, venue, false)
            let didReceiveMessages = await runVenueWebSocketSession(
                venue: venue,
                symbol: symbol,
                venueSymbols: venueSymbols,
                generation: myGen
            )
            if Task.isCancelled || isPermanentlyStopped || generation != myGen { break }
            await onVenueState(myGen, venue, false)

            let sessionUptime = Date().timeIntervalSince1970 - sessionStart
            if didReceiveMessages && sessionUptime >= Self.minimumHealthySessionSeconds {
                backoffSeconds = 1.5
            } else {
                // Rotate venue when no data arrived OR session dropped immediately (< 15s flaky loop)
                venueIndex += 1
                backoffSeconds = min(20.0, backoffSeconds * 1.8)
            }
            try? await Task.sleep(for: .seconds(backoffSeconds))
        }
    }

    private func resetBookBuffers() {
        bybitBook.reset()
        liveTrades.removeAll(keepingCapacity: true)
        liveLiquidations.removeAll(keepingCapacity: true)
        wallTracker.reset()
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

    private func makeFirstDataWatchdog(ws: URLSessionWebSocketTask) -> Task<Void, Never> {
        let timeout = Self.firstDataWatchdogSeconds
        return Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(timeout))
            if !Task.isCancelled {
                ws.cancel(with: .goingAway, reason: nil)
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
        guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { return false }
        guard let url = URL(string: "wss://ws.okx.com:8443/ws/v5/public") else { return false }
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

        // 10s first-data watchdog ensures zombie sockets / silently ignored subscriptions fail over immediately
        let firstDataWatchdog = makeFirstDataWatchdog(ws: ws)

        // CRITICAL: OKX literal "ping" text heartbeat every 20 seconds so connection never silently drops at 30s
        let heartbeatTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { break }
                do {
                    try await ws.send(.string("ping"))
                } catch {
                    ws.cancel(with: .goingAway, reason: nil)
                    break
                }
            }
        }

        // Periodic 14s sz=100 REST deep-book refresh (prevents books5 narrow-range blindness & delta drift)
        let deepBookTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(14))
                if Task.isCancelled { break }
                guard let self else { break }
                let stillActive = await self.isCurrentGeneration(myGen)
                guard stillActive else { break }
                if let deep = await self.adapter.fetchDeepBook(symbol: symbol, assetClass: .crypto, venue: "OKX") {
                    guard !Task.isCancelled else { break }
                    await self.replaceDeepBookIfCurrent(bids: deep.bids, asks: deep.asks, generation: myGen)
                }
            }
        }
        defer {
            firstDataWatchdog.cancel()
            heartbeatTask.cancel()
            deepBookTask.cancel()
        }

        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && !isPermanentlyStopped && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard !isPermanentlyStopped, generation == myGen else { break }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                guard let event = LiveOrderFlowParser.parseOKXMessage(text, underlying: venueSymbols.okxUnderlying) else {
                    continue
                }
                switch event {
                case .pong:
                    continue
                case .subscriptionError:
                    // Immediate failover on OKX subscription rejection (never hang in zombie ping/pong loop)
                    return receivedAny
                case .books5(let bids, let asks):
                    mergeTopOfBook(bids: bids, asks: asks)
                case .trades(let trades):
                    for trade in trades { appendTrade(trade) }
                case .liquidations(let liqs):
                    for liq in liqs { appendLiquidation(liq) }
                }

                receivedAny = true
                if !markedStreaming {
                    markedStreaming = true
                    firstDataWatchdog.cancel()
                    await onVenueState(myGen, "OKX", true)
                }
                await emitLiveSnapshotIfDue(venue: "OKX", generation: myGen)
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
        guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { return false }
        guard let url = URL(string: "wss://stream.bybit.com/v5/public/linear") else { return false }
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

        let firstDataWatchdog = makeFirstDataWatchdog(ws: ws)

        let heartbeatTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                if Task.isCancelled { break }
                do {
                    try await ws.send(.string("{\"op\":\"ping\"}"))
                } catch {
                    ws.cancel(with: .goingAway, reason: nil)
                    break
                }
            }
        }
        defer {
            firstDataWatchdog.cancel()
            heartbeatTask.cancel()
        }

        bybitBook.lastSeq = nil
        bybitBook.lastUpdateId = nil
        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && !isPermanentlyStopped && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard !isPermanentlyStopped, generation == myGen else { break }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                guard let event = LiveOrderFlowParser.parseBybitMessage(
                    text,
                    priceDivisor: venueSymbols.bybitLinearPriceDivisor
                ) else {
                    continue
                }
                if case .subscriptionError = event {
                    // Immediate failover on Bybit subscription rejection (`success == false`)
                    return receivedAny
                }
                let updateId = LiveOrderFlowParser.parseBybitUpdateId(text)
                let result = applyBybitEvent(event, updateId: updateId)
                if result.needsResync {
                    if let deep = await adapter.fetchDeepBook(
                        symbol: symbol,
                        assetClass: .crypto,
                        venue: "Bybit",
                        allowSpotFallback: false
                    ) {
                        guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { break }
                        bybitBook.replaceDeepBook(bids: deep.bids, asks: deep.asks)
                    } else {
                        bybitBook.lastSeq = nil
                        bybitBook.lastUpdateId = nil
                    }
                }
                if result.didUpdate {
                    receivedAny = true
                    if !markedStreaming {
                        markedStreaming = true
                        firstDataWatchdog.cancel()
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
        guard !Task.isCancelled, !isPermanentlyStopped, generation == myGen else { return false }
        guard let url = LiveOrderFlowParser.binanceStreamURL(for: venueSymbols.binanceFuturesSymbol) else {
            return false
        }
        let session = URLSession(configuration: .ephemeral)
        let ws = session.webSocketTask(with: url)
        ws.resume()
        defer {
            ws.cancel(with: .normalClosure, reason: nil)
            session.invalidateAndCancel()
        }

        let firstDataWatchdog = makeFirstDataWatchdog(ws: ws)

        // 25s client ping keepalive cancels dead/half-open NAT sockets cleanly
        let pingTask = Task(priority: .utility) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(25))
                if Task.isCancelled { break }
                ws.sendPing { error in
                    if error != nil {
                        ws.cancel(with: .goingAway, reason: nil)
                    }
                }
            }
        }

        let deepBookTask = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(14))
                if Task.isCancelled { break }
                guard let self else { break }
                let stillActive = await self.isCurrentGeneration(myGen)
                guard stillActive else { break }
                // Refresh limit=100 if top-20 span < 25 bps
                let spanBps = await self.currentBookSpanBps()
                if spanBps < 25.0,
                   let deep = await self.adapter.fetchDeepBook(symbol: symbol, assetClass: .crypto, venue: "Binance") {
                    guard !Task.isCancelled else { break }
                    await self.replaceDeepBookIfCurrent(bids: deep.bids, asks: deep.asks, generation: myGen)
                }
            }
        }
        defer {
            firstDataWatchdog.cancel()
            pingTask.cancel()
            deepBookTask.cancel()
        }

        var receivedAny = false
        var markedStreaming = false
        while !Task.isCancelled && !isPermanentlyStopped && generation == myGen {
            do {
                let message = try await receiveMessage(from: ws, session: session)
                guard !isPermanentlyStopped, generation == myGen else { break }
                let text: String
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8) ?? ""
                @unknown default: continue
                }
                if handleBinanceMessage(
                    text,
                    expectedSymbol: venueSymbols.binanceFuturesSymbol,
                    priceDivisor: venueSymbols.binanceFuturesPriceDivisor
                ) {
                    receivedAny = true
                    if !markedStreaming {
                        markedStreaming = true
                        firstDataWatchdog.cancel()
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
        !isPermanentlyStopped && generation == gen
    }

    private func replaceDeepBookIfCurrent(bids: [OrderBookLevel], asks: [OrderBookLevel], generation gen: UInt64) {
        guard !isPermanentlyStopped, generation == gen else { return }
        replaceDeepBook(bids: bids, asks: asks)
    }

    // MARK: - Message Application (Strictly Off @MainActor)

    private func applyBybitEvent(
        _ event: BybitParsedWebSocketEvent,
        updateId: Int64?
    ) -> BybitBookDeltaResult {
        switch event {
        case .subscriptionError:
            return BybitBookDeltaResult(didUpdate: false, needsResync: false, didPruneCrossedLevels: false)
        case .orderBook(let isSnapshot, let seq, let bids, let asks):
            return bybitBook.apply(
                isSnapshot: isSnapshot,
                seq: seq,
                updateId: updateId,
                bidChanges: bids,
                askChanges: asks
            )
        case .trades(let trades):
            for trade in trades {
                appendTrade(trade)
            }
            return BybitBookDeltaResult(didUpdate: !trades.isEmpty, needsResync: false, didPruneCrossedLevels: false)
        case .liquidations(let liqs):
            for liq in liqs {
                appendLiquidation(liq)
            }
            return BybitBookDeltaResult(didUpdate: !liqs.isEmpty, needsResync: false, didPruneCrossedLevels: false)
        }
    }

    private func handleBinanceMessage(_ text: String, expectedSymbol: String, priceDivisor: Double) -> Bool {
        guard let event = LiveOrderFlowParser.parseBinanceMessage(
            text,
            expectedSymbol: expectedSymbol,
            priceDivisor: priceDivisor
        ) else {
            return false
        }

        switch event {
        case .depth(let bids, let asks):
            mergeTopOfBook(bids: bids, asks: asks)
            return true
        case .trade(let trade):
            appendTrade(trade)
            return true
        case .liquidation(let liq):
            appendLiquidation(liq)
            return true
        }
    }

    // MARK: - Buffer, Wall Persistence & Battery-Safe Coalescing

    private func seedBuffers(from snapshot: OrderFlowSnapshot) {
        replaceDeepBook(bids: snapshot.bids, asks: snapshot.asks)
        liveTrades = Array(snapshot.recentTrades.suffix(Self.maxRollingTrades))
        liveLiquidations = Array(snapshot.recentLiquidations.suffix(Self.maxRollingLiquidations))
    }

    private func replaceDeepBook(bids: [OrderBookLevel], asks: [OrderBookLevel]) {
        bybitBook.replaceDeepBook(bids: bids, asks: asks)
    }

    private func mergeTopOfBook(bids: [OrderBookLevel], asks: [OrderBookLevel]) {
        guard let minNewBid = bids.map(\.price).min(),
              let maxNewBid = bids.map(\.price).max(),
              let minNewAsk = asks.map(\.price).min(),
              let maxNewAsk = asks.map(\.price).max(),
              maxNewBid < minNewAsk
        else { return }
        bybitBook.bids = bybitBook.bids.filter { $0.key < minNewBid && $0.key < minNewAsk }
        for b in bids { bybitBook.bids[b.price] = b.quantity }
        bybitBook.asks = bybitBook.asks.filter { $0.key > maxNewAsk && $0.key > maxNewBid }
        for a in asks { bybitBook.asks[a.price] = a.quantity }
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
        let sortedBids = bybitBook.bids.keys.sorted(by: >)
        let sortedAsks = bybitBook.asks.keys.sorted(by: <)
        guard let bestBid = sortedBids.first, let deepestBid = sortedBids.last,
              let bestAsk = sortedAsks.first, let deepestAsk = sortedAsks.last,
              bestBid > 0, bestAsk > 0
        else { return 0 }
        let bidSpan = ((bestBid - deepestBid) / bestBid) * 10_000.0
        let askSpan = ((deepestAsk - bestAsk) / bestAsk) * 10_000.0
        return min(bidSpan, askSpan)
    }

    private func emitLiveSnapshotIfDue(venue: String, generation myGen: UInt64) async {
        guard !isPermanentlyStopped, generation == myGen else { return }
        let now = Date().timeIntervalSince1970
        let minInterval: TimeInterval = config.isLowPowerMode ? (1.0 / 1.5) : 0.25
        guard (now - lastPublishTime) >= minInterval else { return }

        let bidLevels = bybitBook.bids.map { OrderBookLevel(price: $0.key, quantity: $0.value) }.sorted { $0.price > $1.price }
        let askLevels = bybitBook.asks.map { OrderBookLevel(price: $0.key, quantity: $0.value) }.sorted { $0.price < $1.price }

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
        guard !isPermanentlyStopped, generation == myGen else { return }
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

private struct OrderFlowPendingCommandRegistry: Sendable {
    var isStopped: Bool = false
    var tasks: [UUID: Task<Void, Never>] = [:]
    var earlyCompletedIDs: Set<UUID> = []
}

/// Foreground-only, focused single-symbol Crypto-Only live Order Flow WebSocket service.
/// - **Hard Crypto-Only Gate:** Never opens sockets or network requests for non-crypto markets or when OFF.
public struct LiveOrderFlowTelemetrySnapshot: Sendable, Equatable {
    public let isEnabled: Bool
    public let isForegroundActive: Bool
    public let isStreaming: Bool
    public let activeSymbol: String?
    public let activeVenue: String?
    public let isLowPowerMode: Bool
    public let hasLatestSnapshot: Bool
    public let lastSnapshotAgeSeconds: TimeInterval?

    public init(
        isEnabled: Bool,
        isForegroundActive: Bool,
        isStreaming: Bool,
        activeSymbol: String?,
        activeVenue: String?,
        isLowPowerMode: Bool,
        hasLatestSnapshot: Bool,
        lastSnapshotAgeSeconds: TimeInterval?
    ) {
        self.isEnabled = isEnabled
        self.isForegroundActive = isForegroundActive
        self.isStreaming = isStreaming
        self.activeSymbol = activeSymbol
        self.activeVenue = activeVenue
        self.isLowPowerMode = isLowPowerMode
        self.hasLatestSnapshot = hasLatestSnapshot
        self.lastSnapshotAgeSeconds = lastSnapshotAgeSeconds
    }
}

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
    @ObservationIgnored private nonisolated(unsafe) var commandQueueTail: Task<Void, Never>?
    @ObservationIgnored private let pendingCommandRegistry = OSAllocatedUnfairLock<OrderFlowPendingCommandRegistry>(
        initialState: OrderFlowPendingCommandRegistry()
    )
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

    internal var processorForTesting: OrderFlowStreamProcessor? {
        processor
    }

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
        let tasksToCancel = pendingCommandRegistry.withLock { state -> [Task<Void, Never>] in
            state.isStopped = true
            let tasks = Array(state.tasks.values)
            state.tasks.removeAll()
            state.earlyCompletedIDs.removeAll()
            return tasks
        }
        for task in tasksToCancel {
            task.cancel()
        }
        commandQueueTail?.cancel()
        if let proc = processor {
            Task(priority: .userInitiated) {
                await proc.stopImmediately()
            }
        }
    }

    private func enqueueProcessorCommand(_ operation: @escaping @Sendable () async -> Void) {
        let id = UUID()
        let previous = commandQueueTail
        let registry = pendingCommandRegistry
        let task = Task(priority: .utility) {
            defer {
                registry.withLock { state in
                    if state.tasks.removeValue(forKey: id) == nil && !state.isStopped {
                        state.earlyCompletedIDs.insert(id)
                    }
                }
            }
            await previous?.value
            if Task.isCancelled { return }
            await operation()
        }
        let shouldCancel = registry.withLock { state -> Bool in
            if state.isStopped {
                return true
            }
            if state.earlyCompletedIDs.remove(id) == nil {
                state.tasks[id] = task
            }
            return false
        }
        if shouldCancel {
            task.cancel()
        }
        commandQueueTail = task
    }

    /// Awaits completion of queued processor lifecycle/config commands (for deterministic tests).
    internal func flushPendingCommands() async {
        await commandQueueTail?.value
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
        if let proc = processor {
            enqueueProcessorCommand {
                await proc.stop(generation: gen, clearBuffers: clearState)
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
        guard let proc = processor else { return }
        let cfg = currentFocusConfig()
        let gen = sessionGeneration
        enqueueProcessorCommand {
            await proc.updateConfig(cfg, generation: gen, reevaluateNow: reevaluateNow)
        }
    }

    private func restartStreamIfEligible() {
        stopStream(clearState: false)
        guard isEnabled,
              isForegroundActive,
              focusedAssetClass == .crypto,
              let symbol = focusedSymbol,
              let proc = processor
        else {
            return
        }

        sessionGeneration &+= 1
        let myGen = sessionGeneration
        isSessionActive = true
        activeSymbol = symbol
        let cfg = currentFocusConfig()

        enqueueProcessorCommand {
            await proc.start(symbol: symbol, config: cfg, generation: myGen)
        }
    }

    public func telemetrySnapshot(
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> LiveOrderFlowTelemetrySnapshot {
        let age: TimeInterval? = latestSnapshot.flatMap { snap in
            guard snap.timestampEpochSeconds.isFinite, nowEpochSeconds.isFinite else { return nil }
            return max(0.0, nowEpochSeconds - snap.timestampEpochSeconds)
        }
        return LiveOrderFlowTelemetrySnapshot(
            isEnabled: isEnabled,
            isForegroundActive: isForegroundActive,
            isStreaming: isStreaming,
            activeSymbol: activeSymbol,
            activeVenue: activeVenue,
            isLowPowerMode: isLowPowerMode,
            hasLatestSnapshot: latestSnapshot != nil,
            lastSnapshotAgeSeconds: age
        )
    }
}
