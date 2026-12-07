import Foundation
import SignalEngine

/// Normalizes canonical Confluence crypto symbols (e.g. `BTC/USDT`, `PEPE/USDT`, `SHIB-USD`, `10000SATS/USDT`)
/// into exact venue-specific perpetual swap and spot symbols, and parses contract price multipliers
/// (`1000`, `10000`, `1000000`, `1M`) directly from resolved venue symbols with spot-mid sanity checking.
public struct CryptoOrderFlowVenueSymbols: Sendable, Equatable {
    public let base: String
    public let okxSwapInstId: String
    public let okxSpotInstId: String
    public let okxUnderlying: String
    public let bybitLinearSymbol: String
    public let bybitSpotSymbol: String
    public let binanceFuturesSymbol: String

    private static let knownThousandPerpBases: Set<String> = [
        "PEPE", "SHIB", "FLOKI", "BONK", "LUNC", "XEC", "SATS", "RATS", "CAT", "WHY"
    ]

    public static func resolve(symbol: String) -> CryptoOrderFlowVenueSymbols {
        let upper = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let cleaned = upper
            .replacingOccurrences(of: "-SWAP", with: "")
            .replacingOccurrences(of: "PERP", with: "")

        let rawBase: String
        if let slashIdx = cleaned.firstIndex(of: "/") {
            rawBase = String(cleaned[..<slashIdx])
        } else if let dashIdx = cleaned.firstIndex(of: "-") {
            rawBase = String(cleaned[..<dashIdx])
        } else if cleaned.hasSuffix("USDT") && cleaned.count > 4 {
            rawBase = String(cleaned.dropLast(4))
        } else if cleaned.hasSuffix("USD") && cleaned.count > 3 {
            rawBase = String(cleaned.dropLast(3))
        } else {
            rawBase = cleaned
        }

        let (strippedBase, explicitPrefix) = stripLeadingOrTrailingMultiplier(rawBase)
        let normalizedBase = strippedBase.isEmpty ? rawBase : strippedBase

        let binancePerpBase: String
        let bybitLinearBase: String
        if let explicitPrefix {
            binancePerpBase = "\(explicitPrefix)\(normalizedBase)"
            bybitLinearBase = (normalizedBase == "SHIB" && explicitPrefix == "1000")
                ? "SHIB1000"
                : "\(explicitPrefix)\(normalizedBase)"
        } else if knownThousandPerpBases.contains(normalizedBase) {
            binancePerpBase = "1000\(normalizedBase)"
            bybitLinearBase = (normalizedBase == "SHIB") ? "SHIB1000" : binancePerpBase
        } else {
            binancePerpBase = normalizedBase
            bybitLinearBase = normalizedBase
        }

        return CryptoOrderFlowVenueSymbols(
            base: normalizedBase,
            okxSwapInstId: "\(normalizedBase)-USDT-SWAP",
            okxSpotInstId: "\(normalizedBase)-USDT",
            okxUnderlying: "\(normalizedBase)-USDT",
            bybitLinearSymbol: "\(bybitLinearBase)USDT",
            bybitSpotSymbol: "\(normalizedBase)USDT",
            binanceFuturesSymbol: "\(binancePerpBase)USDT"
        )
    }

    /// Parses the contract price multiplier (`1000`, `10000`, `1000000`, `1M`) directly from a resolved
    /// futures venue symbol (prefix or suffix, e.g. `1000PEPEUSDT`, `SHIB1000USDT`, `10000SATSUSDT`,
    /// `1000000BABYDOGEUSDT`, `1MBABYDOGEUSDT`) instead of relying on a hardcoded coin list.
    public static func contractPriceMultiplier(forVenueSymbol venueSymbol: String) -> Double {
        var token = venueSymbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        for quoteSuffix in ["-USDT-SWAP", "-USD-SWAP", "-USDT", "-USD", "USDT", "USDC", "BUSD", "USD", "PERP"] {
            if token.hasSuffix(quoteSuffix), token.count > quoteSuffix.count {
                token = String(token.dropLast(quoteSuffix.count))
                break
            }
        }
        let prefixTokens: [(String, Double)] = [
            ("1000000", 1_000_000.0),
            ("1M", 1_000_000.0),
            ("10000", 10_000.0),
            ("1000", 1_000.0)
        ]
        for (prefix, mult) in prefixTokens {
            if token.hasPrefix(prefix), token.count > prefix.count {
                let remainder = token.dropFirst(prefix.count)
                if remainder.first?.isLetter == true {
                    return mult
                }
            }
        }
        let suffixTokens: [(String, Double)] = [
            ("1000000", 1_000_000.0),
            ("1M", 1_000_000.0),
            ("10000", 10_000.0),
            ("1000", 1_000.0)
        ]
        for (suffix, mult) in suffixTokens {
            if token.hasSuffix(suffix), token.count > suffix.count {
                let remainder = token.dropLast(suffix.count)
                if remainder.last?.isLetter == true {
                    return mult
                }
            }
        }
        return 1.0
    }

    /// Sanity-checks the symbol-parsed contract multiplier against a reference spot mid price.
    /// If `futuresMid / spotMid` agrees with `parsedScale` within 25%, keeps `parsedScale`; otherwise
    /// snaps to the closest power-of-10 contract scale (`1`, `100`, `1000`, `10000`, `100000`, `1000000`)
    /// that reconciles futures prices into spot chart units.
    public static func reconcilePriceScale(
        parsedScale: Double,
        futuresMid: Double,
        spotMid: Double?
    ) -> Double {
        let safeParsed = (parsedScale.isFinite && parsedScale > 0) ? parsedScale : 1.0
        guard let spot = spotMid, spot.isFinite, spot > 0,
              futuresMid.isFinite, futuresMid > 0
        else {
            return safeParsed
        }
        let ratio = futuresMid / spot
        guard ratio.isFinite, ratio > 0 else { return safeParsed }
        if abs(ratio - safeParsed) / safeParsed <= 0.25 {
            return safeParsed
        }
        let candidates: [Double] = [1.0, 100.0, 1_000.0, 10_000.0, 100_000.0, 1_000_000.0]
        if let matched = candidates.first(where: { abs(ratio - $0) / $0 <= 0.25 }) {
            return matched
        }
        return safeParsed
    }

    private static func stripLeadingOrTrailingMultiplier(_ raw: String) -> (base: String, prefix: String?) {
        let prefixes = ["1000000", "1M", "10000", "1000"]
        for p in prefixes {
            if raw.hasPrefix(p), raw.count > p.count {
                let rest = String(raw.dropFirst(p.count))
                if rest.first?.isLetter == true {
                    return (rest, p)
                }
            }
        }
        for s in prefixes {
            if raw.hasSuffix(s), raw.count > s.count {
                let rest = String(raw.dropLast(s.count))
                if rest.last?.isLetter == true {
                    return (rest, s)
                }
            }
        }
        return (raw, nil)
    }
}

/// Free public 3-venue Crypto-Only Order Flow REST adapter (OKX v5 -> Bybit v5 -> Binance USD-M Futures).
/// - **Hard Crypto-Only Gate:** Returns `nil` immediately for Forex, Metals, Indices, and Stocks (ZERO HTTP calls).
/// - Used for lightweight batch scans and periodic deep-book (`sz=100`) wall refreshes.
public actor CryptoOrderFlowAdapter {
    private let http: any HTTPTransport
    private let requestTimeout: TimeInterval = 5.0

    public init(http: any HTTPTransport) {
        self.http = http
    }

    /// Fetches a fresh Crypto-Only `OrderFlowSnapshot` across OKX -> Bybit -> Binance failover.
    /// Returns `nil` immediately on non-crypto markets or gracefully if all venues are unreachable.
    public func fetchSnapshot(
        symbol: String,
        assetClass: MarketClass,
        preferredVenue: String? = nil,
        referenceSpotPrice: Double? = nil
    ) async -> OrderFlowSnapshot? {
        // HARD CRYPTO-ONLY GATE: zero network traffic on Forex/Metals/Indices/Stocks
        guard assetClass == .crypto else { return nil }
        guard !Task.isCancelled else { return nil }

        let syms = CryptoOrderFlowVenueSymbols.resolve(symbol: symbol)
        var order: [String] = ["OKX", "Bybit", "Binance"]
        if let pref = preferredVenue, let idx = order.firstIndex(of: pref) {
            order.remove(at: idx)
            order.insert(pref, at: 0)
        }

        for venue in order {
            if Task.isCancelled { return nil }
            switch venue {
            case "OKX":
                if let snap = await fetchOKXSnapshot(symbols: syms, referenceSpotPrice: referenceSpotPrice) {
                    return snap
                }
            case "Bybit":
                if let snap = await fetchBybitSnapshot(symbols: syms, referenceSpotPrice: referenceSpotPrice) {
                    return snap
                }
            case "Binance":
                if let snap = await fetchBinanceSnapshot(symbols: syms, referenceSpotPrice: referenceSpotPrice) {
                    return snap
                }
            default:
                continue
            }
        }
        return nil
    }

    /// Deep-book only refresh (OKX `sz=100` / Bybit `limit=50` / Binance `limit=100`) used by `LiveOrderFlowService`
    /// every 12–15s to prevent narrow-range `books5` blindness and delta drift.
    /// When `requireDerivativeOnly == true` (used by live derivative WS sessions), never silently falls back to spot.
    public func fetchDeepBook(
        symbol: String,
        assetClass: MarketClass,
        venue: String,
        requireDerivativeOnly: Bool = false,
        referenceSpotPrice: Double? = nil
    ) async -> (bids: [OrderBookLevel], asks: [OrderBookLevel])? {
        guard assetClass == .crypto else { return nil }
        let syms = CryptoOrderFlowVenueSymbols.resolve(symbol: symbol)
        switch venue {
        case "OKX":
            if let swap = await fetchOKXOrderBook(instId: syms.okxSwapInstId) {
                let scale = await resolveVerifiedPriceScale(
                    venueSymbol: syms.okxSwapInstId,
                    rawBook: swap,
                    symbols: syms,
                    referenceSpotPrice: referenceSpotPrice
                )
                return Self.scaleBook(swap, divisor: scale)
            }
            guard !requireDerivativeOnly else { return nil }
            return await fetchOKXOrderBook(instId: syms.okxSpotInstId)
        case "Bybit":
            if let linear = await fetchBybitOrderBook(category: "linear", symbol: syms.bybitLinearSymbol) {
                let scale = await resolveVerifiedPriceScale(
                    venueSymbol: syms.bybitLinearSymbol,
                    rawBook: linear,
                    symbols: syms,
                    referenceSpotPrice: referenceSpotPrice
                )
                return Self.scaleBook(linear, divisor: scale)
            }
            guard !requireDerivativeOnly else { return nil }
            return await fetchBybitOrderBook(category: "spot", symbol: syms.bybitSpotSymbol)
        case "Binance":
            guard let raw = await fetchBinanceFuturesOrderBook(symbol: syms.binanceFuturesSymbol) else { return nil }
            let scale = await resolveVerifiedPriceScale(
                venueSymbol: syms.binanceFuturesSymbol,
                rawBook: raw,
                symbols: syms,
                referenceSpotPrice: referenceSpotPrice
            )
            return Self.scaleBook(raw, divisor: scale)
        default:
            return nil
        }
    }

    /// Fetches a lightweight spot mid-price for sanity-checking derivative contract multipliers.
    public func fetchSpotMidPrice(symbols: CryptoOrderFlowVenueSymbols) async -> Double? {
        if let spotBook = await fetchBybitOrderBook(category: "spot", symbol: symbols.bybitSpotSymbol, limit: 1),
           let b = spotBook.bids.first?.price, let a = spotBook.asks.first?.price, a > b {
            return (b + a) * 0.5
        }
        if let okxSpot = await fetchOKXOrderBook(instId: symbols.okxSpotInstId, size: 1),
           let b = okxSpot.bids.first?.price, let a = okxSpot.asks.first?.price, a > b {
            return (b + a) * 0.5
        }
        return nil
    }

    private func resolveVerifiedPriceScale(
        venueSymbol: String,
        rawBook: (bids: [OrderBookLevel], asks: [OrderBookLevel]),
        symbols: CryptoOrderFlowVenueSymbols,
        referenceSpotPrice: Double?
    ) async -> Double {
        let parsed = CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: venueSymbol)
        guard let bestBid = rawBook.bids.map(\.price).max(),
              let bestAsk = rawBook.asks.map(\.price).min(),
              bestAsk > bestBid
        else { return parsed }
        let futuresMid = (bestBid + bestAsk) * 0.5

        var spotMid = referenceSpotPrice
        if spotMid == nil && parsed > 1.0 {
            spotMid = await fetchSpotMidPrice(symbols: symbols)
        }
        return CryptoOrderFlowVenueSymbols.reconcilePriceScale(
            parsedScale: parsed,
            futuresMid: futuresMid,
            spotMid: spotMid
        )
    }

    public static func scaleBook(
        _ book: (bids: [OrderBookLevel], asks: [OrderBookLevel]),
        divisor: Double
    ) -> (bids: [OrderBookLevel], asks: [OrderBookLevel]) {
        guard divisor.isFinite, divisor > 0, abs(divisor - 1.0) > 1e-9 else { return book }
        return (
            bids: book.bids.map { OrderBookLevel(price: $0.price / divisor, quantity: $0.quantity) },
            asks: book.asks.map { OrderBookLevel(price: $0.price / divisor, quantity: $0.quantity) }
        )
    }

    public static func scaleTrades(_ trades: [OrderFlowTrade], divisor: Double) -> [OrderFlowTrade] {
        guard divisor.isFinite, divisor > 0, abs(divisor - 1.0) > 1e-9 else { return trades }
        return trades.map {
            OrderFlowTrade(
                price: $0.price / divisor,
                quantity: $0.quantity,
                isBuyerMaker: $0.isBuyerMaker,
                timestampEpochSeconds: $0.timestampEpochSeconds
            )
        }
    }

    public static func scaleLiquidations(_ liqs: [OrderFlowLiquidation], divisor: Double) -> [OrderFlowLiquidation] {
        guard divisor.isFinite, divisor > 0, abs(divisor - 1.0) > 1e-9 else { return liqs }
        return liqs.map {
            OrderFlowLiquidation(
                price: $0.price / divisor,
                sizeInSameUnits: $0.sizeInSameUnits,
                isLongLiquidation: $0.isLongLiquidation,
                timestampEpochSeconds: $0.timestampEpochSeconds
            )
        }
    }

    // MARK: - Venue 1: OKX v5 Public

    private func fetchOKXSnapshot(
        symbols: CryptoOrderFlowVenueSymbols,
        referenceSpotPrice: Double?
    ) async -> OrderFlowSnapshot? {
        var instId = symbols.okxSwapInstId
        var book = await fetchOKXOrderBook(instId: instId)
        var isSwap = true
        if book == nil {
            instId = symbols.okxSpotInstId
            book = await fetchOKXOrderBook(instId: instId)
            isSwap = false
        }
        guard let validBook = book else { return nil }

        async let tradesTask = fetchOKXTrades(instId: instId)
        async let liqsTask: [OrderFlowLiquidation] = isSwap
            ? fetchOKXLiquidations(underlying: symbols.okxUnderlying)
            : []

        let (trades, liqs) = await (tradesTask, liqsTask)
        let scale = isSwap
            ? await resolveVerifiedPriceScale(venueSymbol: instId, rawBook: validBook, symbols: symbols, referenceSpotPrice: referenceSpotPrice)
            : 1.0
        let scaledBook = Self.scaleBook(validBook, divisor: scale)
        return Self.buildValidatedSnapshot(
            venue: "OKX",
            isLiveWebSocket: false,
            bids: scaledBook.bids,
            asks: scaledBook.asks,
            trades: Self.scaleTrades(trades, divisor: scale),
            liquidations: Self.scaleLiquidations(liqs, divisor: scale)
        )
    }

    private func fetchOKXOrderBook(instId: String, size: Int = 100) async -> (bids: [OrderBookLevel], asks: [OrderBookLevel])? {
        guard let url = URL(string: "https://www.okx.com/api/v5/market/books?instId=\(instId)&sz=\(size)") else { return nil }
        guard let data = await sendFastGET(url: url) else { return nil }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]],
              let first = rows.first
        else { return nil }

        let bids = Self.parseStringTupleLevels(first["bids"] as? [[Any]])
        let asks = Self.parseStringTupleLevels(first["asks"] as? [[Any]])
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        return (bids, asks)
    }

    private func fetchOKXTrades(instId: String) async -> [OrderFlowTrade] {
        guard let url = URL(string: "https://www.okx.com/api/v5/market/trades?instId=\(instId)&limit=100") else { return [] }
        guard let data = await sendFastGET(url: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]]
        else { return [] }

        var out: [OrderFlowTrade] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let px = Self.parsePositiveDouble(row["px"]),
                  let sz = Self.parsePositiveDouble(row["sz"]),
                  let side = (row["side"] as? String)?.lowercased()
            else { continue }
            let tsMs = Self.parsePositiveDouble(row["ts"]) ?? (Date().timeIntervalSince1970 * 1000.0)
            out.append(OrderFlowTrade(
                price: px,
                quantity: sz,
                isBuyerMaker: (side == "sell"),
                timestampEpochSeconds: tsMs / 1000.0
            ))
        }
        return out
    }

    private func fetchOKXLiquidations(underlying: String) async -> [OrderFlowLiquidation] {
        guard let url = URL(string: "https://www.okx.com/api/v5/public/liquidation-orders?instType=SWAP&uly=\(underlying)&state=filled&limit=20") else { return [] }
        guard let data = await sendFastGET(url: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["code"] as? String) == "0",
              let rows = root["data"] as? [[String: Any]]
        else { return [] }

        let cutoff = Date().timeIntervalSince1970 - 300.0
        var out: [OrderFlowLiquidation] = []
        for row in rows {
            guard let details = row["details"] as? [[String: Any]] else { continue }
            for d in details {
                guard let px = Self.parsePositiveDouble(d["bkPx"]),
                      let sz = Self.parsePositiveDouble(d["sz"])
                else { continue }
                let tsMs = Self.parsePositiveDouble(d["ts"]) ?? (Date().timeIntervalSince1970 * 1000.0)
                let tsSec = tsMs / 1000.0
                guard tsSec >= cutoff else { continue }
                let posSide = (d["posSide"] as? String)?.lowercased() ?? ""
                let side = (d["side"] as? String)?.lowercased() ?? ""
                let isLongLiq = (posSide == "long") || (posSide.isEmpty && side == "sell")
                out.append(OrderFlowLiquidation(
                    price: px,
                    sizeInSameUnits: sz,
                    isLongLiquidation: isLongLiq,
                    timestampEpochSeconds: tsSec
                ))
            }
        }
        return out
    }

    // MARK: - Venue 2: Bybit v5 Public

    private func fetchBybitSnapshot(
        symbols: CryptoOrderFlowVenueSymbols,
        referenceSpotPrice: Double?
    ) async -> OrderFlowSnapshot? {
        var category = "linear"
        var sym = symbols.bybitLinearSymbol
        var book = await fetchBybitOrderBook(category: category, symbol: sym)
        if book == nil {
            category = "spot"
            sym = symbols.bybitSpotSymbol
            book = await fetchBybitOrderBook(category: category, symbol: sym)
        }
        guard let validBook = book else { return nil }

        let trades = await fetchBybitTrades(category: category, symbol: sym)
        let scale = (category == "linear")
            ? await resolveVerifiedPriceScale(venueSymbol: sym, rawBook: validBook, symbols: symbols, referenceSpotPrice: referenceSpotPrice)
            : 1.0
        let scaledBook = Self.scaleBook(validBook, divisor: scale)
        return Self.buildValidatedSnapshot(
            venue: "Bybit",
            isLiveWebSocket: false,
            bids: scaledBook.bids,
            asks: scaledBook.asks,
            trades: Self.scaleTrades(trades, divisor: scale),
            liquidations: []
        )
    }

    private func fetchBybitOrderBook(category: String, symbol: String, limit: Int = 50) async -> (bids: [OrderBookLevel], asks: [OrderBookLevel])? {
        guard let url = URL(string: "https://api.bybit.com/v5/market/orderbook?category=\(category)&symbol=\(symbol)&limit=\(limit)") else { return nil }
        guard let data = await sendFastGET(url: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["retCode"] as? Int) == 0,
              let result = root["result"] as? [String: Any]
        else { return nil }

        let bids = Self.parseStringTupleLevels(result["b"] as? [[Any]])
        let asks = Self.parseStringTupleLevels(result["a"] as? [[Any]])
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        return (bids, asks)
    }

    private func fetchBybitTrades(category: String, symbol: String) async -> [OrderFlowTrade] {
        guard let url = URL(string: "https://api.bybit.com/v5/market/recent-trade?category=\(category)&symbol=\(symbol)&limit=100") else { return [] }
        guard let data = await sendFastGET(url: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              (root["retCode"] as? Int) == 0,
              let result = root["result"] as? [String: Any],
              let list = result["list"] as? [[String: Any]]
        else { return [] }

        var out: [OrderFlowTrade] = []
        out.reserveCapacity(list.count)
        for row in list {
            guard let px = Self.parsePositiveDouble(row["price"]),
                  let sz = Self.parsePositiveDouble(row["size"]),
                  let side = (row["side"] as? String)?.lowercased()
            else { continue }
            let tsMs = Self.parsePositiveDouble(row["time"]) ?? (Date().timeIntervalSince1970 * 1000.0)
            out.append(OrderFlowTrade(
                price: px,
                quantity: sz,
                isBuyerMaker: (side == "sell"),
                timestampEpochSeconds: tsMs / 1000.0
            ))
        }
        return out
    }

    // MARK: - Venue 3: Binance USD-M Futures Public (Instant Failover on HTTP 451/403)

    private func fetchBinanceSnapshot(
        symbols: CryptoOrderFlowVenueSymbols,
        referenceSpotPrice: Double?
    ) async -> OrderFlowSnapshot? {
        guard let book = await fetchBinanceFuturesOrderBook(symbol: symbols.binanceFuturesSymbol) else {
            return nil
        }
        let trades = await fetchBinanceFuturesAggTrades(symbol: symbols.binanceFuturesSymbol)
        let scale = await resolveVerifiedPriceScale(
            venueSymbol: symbols.binanceFuturesSymbol,
            rawBook: book,
            symbols: symbols,
            referenceSpotPrice: referenceSpotPrice
        )
        let scaledBook = Self.scaleBook(book, divisor: scale)
        return Self.buildValidatedSnapshot(
            venue: "Binance",
            isLiveWebSocket: false,
            bids: scaledBook.bids,
            asks: scaledBook.asks,
            trades: Self.scaleTrades(trades, divisor: scale),
            liquidations: []
        )
    }

    private func fetchBinanceFuturesOrderBook(symbol: String) async -> (bids: [OrderBookLevel], asks: [OrderBookLevel])? {
        guard let url = URL(string: "https://fapi.binance.com/fapi/v1/depth?symbol=\(symbol)&limit=100") else { return nil }
        guard let data = await sendFastGET(url: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }

        let bids = Self.parseStringTupleLevels(root["bids"] as? [[Any]])
        let asks = Self.parseStringTupleLevels(root["asks"] as? [[Any]])
        guard !bids.isEmpty, !asks.isEmpty else { return nil }
        return (bids, asks)
    }

    private func fetchBinanceFuturesAggTrades(symbol: String) async -> [OrderFlowTrade] {
        guard let url = URL(string: "https://fapi.binance.com/fapi/v1/aggTrades?symbol=\(symbol)&limit=100") else { return [] }
        guard let data = await sendFastGET(url: url),
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [] }

        var out: [OrderFlowTrade] = []
        out.reserveCapacity(rows.count)
        for row in rows {
            guard let px = Self.parsePositiveDouble(row["p"]),
                  let qty = Self.parsePositiveDouble(row["q"]),
                  let isBuyerMaker = row["m"] as? Bool
            else { continue }
            let tsMs = Self.parsePositiveDouble(row["T"]) ?? (Date().timeIntervalSince1970 * 1000.0)
            out.append(OrderFlowTrade(
                price: px,
                quantity: qty,
                isBuyerMaker: isBuyerMaker,
                timestampEpochSeconds: tsMs / 1000.0
            ))
        }
        return out
    }

    // MARK: - Networking & Validation Helpers

    private func sendFastGET(url: URL) async -> Data? {
        var req = URLRequest(url: url)
        req.httpMethod = "GET"
        req.timeoutInterval = requestTimeout
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let res = try await http.send(req, maxRetries: 0)
            return res.data
        } catch {
            // Immediate failover on HTTP 451 / 403 / timeout / network error
            return nil
        }
    }

    public static func parsePositiveDouble(_ any: Any?) -> Double? {
        guard let any else { return nil }
        if CFGetTypeID(any as AnyObject) == CFBooleanGetTypeID() { return nil }
        let val: Double?
        if let d = any as? Double {
            val = d
        } else if let i = any as? Int {
            val = Double(i)
        } else if let s = any as? String {
            val = Double(s)
        } else {
            val = nil
        }
        guard let v = val, v.isFinite, v > 0 else { return nil }
        return v
    }

    public static func parseStringTupleLevels(_ raw: [[Any]]?) -> [OrderBookLevel] {
        guard let raw else { return [] }
        var out: [OrderBookLevel] = []
        out.reserveCapacity(raw.count)
        for entry in raw {
            guard entry.count >= 2,
                  let px = parsePositiveDouble(entry[0]),
                  let qty = parsePositiveDouble(entry[1])
            else { continue }
            out.append(OrderBookLevel(price: px, quantity: qty))
        }
        return out
    }

    public static func buildValidatedSnapshot(
        venue: String,
        isLiveWebSocket: Bool,
        bids: [OrderBookLevel],
        asks: [OrderBookLevel],
        trades: [OrderFlowTrade],
        liquidations: [OrderFlowLiquidation],
        confirmedWallPrices: [Double] = [],
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> OrderFlowSnapshot? {
        let sortedBids = bids
            .filter { $0.price.isFinite && $0.price > 0 && $0.quantity.isFinite && $0.quantity > 0 }
            .sorted { $0.price > $1.price }
        let sortedAsks = asks
            .filter { $0.price.isFinite && $0.price > 0 && $0.quantity.isFinite && $0.quantity > 0 }
            .sorted { $0.price < $1.price }

        guard let bestBid = sortedBids.first?.price,
              let bestAsk = sortedAsks.first?.price,
              bestAsk > bestBid
        else { return nil }

        let mid = (bestBid + bestAsk) * 0.5
        guard mid.isFinite, mid > 0 else { return nil }
        let spreadBps = ((bestAsk - bestBid) / mid) * 10_000.0
        guard spreadBps.isFinite, spreadBps >= 0 else { return nil }

        return OrderFlowSnapshot(
            timestampEpochSeconds: nowEpochSeconds,
            venue: venue,
            isLiveWebSocket: isLiveWebSocket,
            midPrice: mid,
            bestBid: bestBid,
            bestAsk: bestAsk,
            spreadBps: spreadBps,
            bids: sortedBids,
            asks: sortedAsks,
            recentTrades: trades,
            recentLiquidations: liquidations,
            confirmedWallPrices: confirmedWallPrices
        )
    }
}
