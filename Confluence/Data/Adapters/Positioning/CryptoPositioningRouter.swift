import Foundation
import SignalEngine

public enum CryptoPositioningVenue: String, Codable, Sendable, CaseIterable, Identifiable {
    case okx = "OKX"
    case bybit = "Bybit"
    case binanceFutures = "Binance Futures"

    public var id: String { rawValue }
    public var displayName: String { rawValue }
}

public struct CryptoPositioningFetchResult: Sendable, Equatable {
    public let snapshot: OKXDerivativesSnapshot
    public let venue: CryptoPositioningVenue
    public let didFallback: Bool
    public let latencyMs: Double

    public init(
        snapshot: OKXDerivativesSnapshot,
        venue: CryptoPositioningVenue,
        didFallback: Bool = false,
        latencyMs: Double = 0.0
    ) {
        self.snapshot = snapshot
        self.venue = venue
        self.didFallback = didFallback
        self.latencyMs = latencyMs
    }
}

/// Keyless public Bybit v5 linear perpetual derivatives positioning adapter
/// (tickers, funding history, open-interest history, and optional account long/short ratio).
public actor BybitPositioningAdapter {
    private let http: any HTTPTransport
    private var cache: [String: (fetchedAt: Date, ttlSeconds: TimeInterval, snapshot: OKXDerivativesSnapshot)] = [:]
    private let cacheTTLSeconds: TimeInterval = 300.0
    private let partialCacheTTLSeconds: TimeInterval = 60.0

    public init(http: any HTTPTransport) {
        self.http = http
    }

    private nonisolated static func bybitOIInterval(for period: String) -> String {
        switch period.uppercased() {
        case "15M": return "15min"
        case "30M": return "30min"
        case "1H": return "1h"
        case "4H": return "4h"
        case "1D", "1DUTC": return "1d"
        default: return "1h"
        }
    }

    private nonisolated static func bybitRatioPeriod(for period: String) -> String {
        switch period.uppercased() {
        case "15M": return "15min"
        case "30M": return "30min"
        case "1H": return "1h"
        case "4H": return "4h"
        case "1D", "1DUTC": return "1d"
        default: return "1h"
        }
    }

    private struct TickerPayload: Sendable {
        let fundingRate: Double
        let nextFundingTime: TimeInterval?
        let openInterestValueUSD: Double?
        let markPrice: Double?
    }

    public func fetchSnapshot(
        symbol: String,
        period: String = "1H",
        forceRefresh: Bool = false
    ) async throws -> OKXDerivativesSnapshot {
        let venueSymbols = CryptoOrderFlowVenueSymbols.resolve(symbol: symbol)
        let linearSymbol = venueSymbols.bybitLinearSymbol
        let oiInterval = Self.bybitOIInterval(for: period)
        let ratioPeriod = Self.bybitRatioPeriod(for: period)
        let cacheKey = "\(linearSymbol)|\(oiInterval)"
        let now = Date()
        if !forceRefresh,
           let entry = cache[cacheKey],
           now.timeIntervalSince(entry.fetchedAt) < entry.ttlSeconds {
            return entry.snapshot
        }

        async let tickerRes = fetchTickerResult(linearSymbol: linearSymbol)
        async let fundingHistRes = fetchFundingHistoryResult(linearSymbol: linearSymbol)
        async let oiHistRes = fetchOIHistoryResult(linearSymbol: linearSymbol, intervalTime: oiInterval, normalizedPeriod: period)
        async let accountRatioRes = fetchAccountRatioOptional(linearSymbol: linearSymbol, period: ratioPeriod)

        let (rTicker, rFunding, rOI, topRatio) = await (tickerRes, fundingHistRes, oiHistRes, accountRatioRes)

        try rethrowIfCancelled(rTicker)
        try rethrowIfCancelled(rFunding)
        try rethrowIfCancelled(rOI)
        if Task.isCancelled { throw CancellationError() }

        var succeededCount = 0
        var firstError: Error? = nil

        let ticker: TickerPayload?
        switch rTicker {
        case .success(let v):
            ticker = v
            succeededCount += 1
        case .failure(let err):
            ticker = nil
            firstError = firstError ?? err
        }

        let fundingHistory: [OKXFundingPoint]
        switch rFunding {
        case .success(let v):
            fundingHistory = v
            succeededCount += 1
        case .failure(let err):
            fundingHistory = []
            firstError = firstError ?? err
        }

        let rawOIHistory: [OKXOpenInterestPoint]
        switch rOI {
        case .success(let v):
            rawOIHistory = v
            succeededCount += 1
        case .failure(let err):
            rawOIHistory = []
            firstError = firstError ?? err
        }

        let hasAnyData = (ticker != nil) || !fundingHistory.isEmpty || !rawOIHistory.isEmpty
        guard succeededCount > 0, hasAnyData else {
            throw firstError ?? NetworkAdapterError.decodingFailed("Bybit positioning returned no usable data for \(linearSymbol)")
        }

        // Convert Bybit coin-denominated OI history into USD notional using ticker mark price when available.
        let refPrice = ticker?.markPrice
        let oiHistory: [OKXOpenInterestPoint] = rawOIHistory.map { pt in
            let usd: Double
            if let px = refPrice, px.isFinite, px > 0 {
                usd = pt.openInterestCoin * px
            } else {
                usd = pt.openInterestUSD
            }
            return OKXOpenInterestPoint(
                timestampEpochSeconds: pt.timestampEpochSeconds,
                openInterestContracts: pt.openInterestContracts,
                openInterestCoin: pt.openInterestCoin,
                openInterestUSD: usd,
                period: pt.period
            )
        }

        let resolvedFunding = ticker?.fundingRate ?? fundingHistory.last?.fundingRate ?? 0.0
        let snap = OKXDerivativesSnapshot(
            instId: linearSymbol,
            currentFundingRate: resolvedFunding,
            nextFundingTimeEpochSeconds: ticker?.nextFundingTime,
            liveOpenInterestUSD: ticker?.openInterestValueUSD ?? oiHistory.last?.openInterestUSD,
            fundingHistory: fundingHistory,
            openInterestHistory: oiHistory,
            fetchedAtEpochSeconds: Date().timeIntervalSince1970,
            venueName: CryptoPositioningVenue.bybit.rawValue,
            topTraderLongShortRatio: topRatio
        )
        let ttl = (succeededCount == 3) ? cacheTTLSeconds : partialCacheTTLSeconds
        cache[cacheKey] = (Date(), ttl, snap)
        return snap
    }

    private func rethrowIfCancelled<T>(_ result: Result<T, Error>) throws {
        if case .failure(let err) = result {
            if err is CancellationError { throw CancellationError() }
            if let urlErr = err as? URLError, urlErr.code == .cancelled { throw urlErr }
        }
    }

    private func makeBybitURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "api.bybit.com"
        comps.path = path
        comps.queryItems = queryItems
        guard let url = comps.url else {
            throw NetworkAdapterError.invalidURL("Bybit \(path)")
        }
        return url
    }

    private func fetchTickerResult(linearSymbol: String) async -> Result<TickerPayload, Error> {
        do {
            let url = try makeBybitURL(path: "/v5/market/tickers", queryItems: [
                URLQueryItem(name: "category", value: "linear"),
                URLQueryItem(name: "symbol", value: linearSymbol)
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Resp: Decodable {
                struct ResultBody: Decodable {
                    struct Item: Decodable {
                        let fundingRate: String?
                        let nextFundingTime: String?
                        let openInterestValue: String?
                        let markPrice: String?
                        let lastPrice: String?
                    }
                    let list: [Item]?
                }
                let retCode: Int?
                let retMsg: String?
                let result: ResultBody?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            if let code = decoded.retCode, code != 0 {
                throw NetworkAdapterError.decodingFailed("Bybit tickers retCode=\(code) \(decoded.retMsg ?? "")")
            }
            guard let item = decoded.result?.list?.first,
                  let rateStr = item.fundingRate,
                  let rate = Double(rateStr), rate.isFinite
            else {
                throw NetworkAdapterError.decodingFailed("Bybit tickers missing fundingRate")
            }
            let nextSec = item.nextFundingTime.flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 / 1000.0 : nil }
            let oiUsd = item.openInterestValue.flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            let markPx = (item.markPrice ?? item.lastPrice).flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return .success(TickerPayload(
                fundingRate: rate,
                nextFundingTime: nextSec,
                openInterestValueUSD: oiUsd,
                markPrice: markPx
            ))
        } catch {
            return .failure(error)
        }
    }

    private func fetchFundingHistoryResult(linearSymbol: String) async -> Result<[OKXFundingPoint], Error> {
        do {
            let url = try makeBybitURL(path: "/v5/market/funding/history", queryItems: [
                URLQueryItem(name: "category", value: "linear"),
                URLQueryItem(name: "symbol", value: linearSymbol),
                URLQueryItem(name: "limit", value: "100")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Resp: Decodable {
                struct ResultBody: Decodable {
                    struct Item: Decodable {
                        let fundingRate: String?
                        let fundingRateTimestamp: String?
                    }
                    let list: [Item]?
                }
                let retCode: Int?
                let retMsg: String?
                let result: ResultBody?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            if let code = decoded.retCode, code != 0 {
                throw NetworkAdapterError.decodingFailed("Bybit funding/history retCode=\(code) \(decoded.retMsg ?? "")")
            }
            let points: [OKXFundingPoint] = (decoded.result?.list ?? []).compactMap { item in
                guard let tsStr = item.fundingRateTimestamp, let ms = Double(tsStr), ms.isFinite,
                      let rateStr = item.fundingRate, let rate = Double(rateStr), rate.isFinite
                else { return nil }
                return OKXFundingPoint(
                    fundingTimeEpochSeconds: ms / 1000.0,
                    fundingRate: rate,
                    realizedRate: rate
                )
            }.sorted { $0.fundingTimeEpochSeconds < $1.fundingTimeEpochSeconds }
            return .success(points)
        } catch {
            return .failure(error)
        }
    }

    private func fetchOIHistoryResult(
        linearSymbol: String,
        intervalTime: String,
        normalizedPeriod: String
    ) async -> Result<[OKXOpenInterestPoint], Error> {
        do {
            let url = try makeBybitURL(path: "/v5/market/open-interest", queryItems: [
                URLQueryItem(name: "category", value: "linear"),
                URLQueryItem(name: "symbol", value: linearSymbol),
                URLQueryItem(name: "intervalTime", value: intervalTime),
                URLQueryItem(name: "limit", value: "100")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Resp: Decodable {
                struct ResultBody: Decodable {
                    struct Item: Decodable {
                        let openInterest: String?
                        let timestamp: String?
                    }
                    let list: [Item]?
                }
                let retCode: Int?
                let retMsg: String?
                let result: ResultBody?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            if let code = decoded.retCode, code != 0 {
                throw NetworkAdapterError.decodingFailed("Bybit open-interest retCode=\(code) \(decoded.retMsg ?? "")")
            }
            let points: [OKXOpenInterestPoint] = (decoded.result?.list ?? []).compactMap { item in
                guard let tsStr = item.timestamp, let ms = Double(tsStr), ms.isFinite,
                      let oiStr = item.openInterest, let oi = Double(oiStr), oi.isFinite, oi >= 0
                else { return nil }
                return OKXOpenInterestPoint(
                    timestampEpochSeconds: ms / 1000.0,
                    openInterestContracts: oi,
                    openInterestCoin: oi,
                    openInterestUSD: oi,
                    period: normalizedPeriod
                )
            }.sorted { $0.timestampEpochSeconds < $1.timestampEpochSeconds }
            return .success(points)
        } catch {
            return .failure(error)
        }
    }

    private func fetchAccountRatioOptional(linearSymbol: String, period: String) async -> Double? {
        guard !Task.isCancelled else { return nil }
        do {
            let url = try makeBybitURL(path: "/v5/market/account-ratio", queryItems: [
                URLQueryItem(name: "category", value: "linear"),
                URLQueryItem(name: "symbol", value: linearSymbol),
                URLQueryItem(name: "period", value: period),
                URLQueryItem(name: "limit", value: "10")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 0)
            struct Resp: Decodable {
                struct ResultBody: Decodable {
                    struct Item: Decodable {
                        let buyRatio: String?
                        let sellRatio: String?
                        let timestamp: String?
                    }
                    let list: [Item]?
                }
                let retCode: Int?
                let result: ResultBody?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            guard decoded.retCode == nil || decoded.retCode == 0 else { return nil }
            let rows: [(ts: Double, ratio: Double)] = (decoded.result?.list ?? []).compactMap { item in
                guard let bStr = item.buyRatio, let buy = Double(bStr), buy.isFinite, buy > 0,
                      let sStr = item.sellRatio, let sell = Double(sStr), sell.isFinite, sell > 0
                else { return nil }
                let ratio = buy / sell
                guard ratio.isFinite, ratio > 0 else { return nil }
                let ts = item.timestamp.flatMap(Double.init) ?? 0
                return (ts, ratio)
            }.sorted { $0.ts < $1.ts }
            return rows.last?.ratio
        } catch {
            return nil
        }
    }
}

/// Keyless public Binance USD-M Futures positioning adapter
/// (`premiumIndex`, `fundingRate`, `openInterest`, `openInterestHist`, and optional `topLongShortPositionRatio`).
public actor BinanceFuturesPositioningAdapter {
    private let http: any HTTPTransport
    private var cache: [String: (fetchedAt: Date, ttlSeconds: TimeInterval, snapshot: OKXDerivativesSnapshot)] = [:]
    private let cacheTTLSeconds: TimeInterval = 300.0
    private let partialCacheTTLSeconds: TimeInterval = 60.0

    public init(http: any HTTPTransport) {
        self.http = http
    }

    private nonisolated static func binancePeriod(for period: String) -> String {
        switch period.uppercased() {
        case "15M": return "15m"
        case "30M": return "30m"
        case "1H": return "1h"
        case "4H": return "4h"
        case "1D", "1DUTC": return "1d"
        default: return "1h"
        }
    }

    private struct PremiumPayload: Sendable {
        let fundingRate: Double
        let nextFundingTime: TimeInterval?
        let markPrice: Double?
    }

    public func fetchSnapshot(
        symbol: String,
        period: String = "1H",
        forceRefresh: Bool = false
    ) async throws -> OKXDerivativesSnapshot {
        let venueSymbols = CryptoOrderFlowVenueSymbols.resolve(symbol: symbol)
        let futSymbol = venueSymbols.binanceFuturesSymbol
        let binPeriod = Self.binancePeriod(for: period)
        let cacheKey = "\(futSymbol)|\(binPeriod)"
        let now = Date()
        if !forceRefresh,
           let entry = cache[cacheKey],
           now.timeIntervalSince(entry.fetchedAt) < entry.ttlSeconds {
            return entry.snapshot
        }

        async let premRes = fetchPremiumIndexResult(futSymbol: futSymbol)
        async let fundingRes = fetchFundingHistoryResult(futSymbol: futSymbol)
        async let liveOIRes = fetchLiveOIResult(futSymbol: futSymbol)
        async let oiHistRes = fetchOIHistoryResult(futSymbol: futSymbol, period: binPeriod, normalizedPeriod: period)
        async let topRatioRes = fetchTopTraderRatioOptional(futSymbol: futSymbol, period: binPeriod)

        let (rPrem, rFunding, rLiveOI, rOIHist, topRatio) = await (
            premRes, fundingRes, liveOIRes, oiHistRes, topRatioRes
        )

        try rethrowIfCancelled(rPrem)
        try rethrowIfCancelled(rFunding)
        try rethrowIfCancelled(rLiveOI)
        try rethrowIfCancelled(rOIHist)
        if Task.isCancelled { throw CancellationError() }

        var succeededCount = 0
        var firstError: Error? = nil

        let prem: PremiumPayload?
        switch rPrem {
        case .success(let v):
            prem = v
            succeededCount += 1
        case .failure(let err):
            prem = nil
            firstError = firstError ?? err
        }

        let fundingHistory: [OKXFundingPoint]
        switch rFunding {
        case .success(let v):
            fundingHistory = v
            succeededCount += 1
        case .failure(let err):
            fundingHistory = []
            firstError = firstError ?? err
        }

        let liveOICoins: Double?
        switch rLiveOI {
        case .success(let v):
            liveOICoins = v
            succeededCount += 1
        case .failure(let err):
            liveOICoins = nil
            firstError = firstError ?? err
        }

        let oiHistory: [OKXOpenInterestPoint]
        switch rOIHist {
        case .success(let v):
            oiHistory = v
            succeededCount += 1
        case .failure(let err):
            oiHistory = []
            firstError = firstError ?? err
        }

        let hasAnyData = (prem != nil) || !fundingHistory.isEmpty || (liveOICoins != nil) || !oiHistory.isEmpty
        guard succeededCount > 0, hasAnyData else {
            throw firstError ?? NetworkAdapterError.decodingFailed("Binance Futures positioning returned no usable data for \(futSymbol)")
        }

        let liveOIUSD: Double? = {
            if let coins = liveOICoins, let px = prem?.markPrice, px.isFinite, px > 0 {
                return coins * px
            }
            return oiHistory.last?.openInterestUSD
        }()
        let resolvedFunding = prem?.fundingRate ?? fundingHistory.last?.fundingRate ?? 0.0
        let snap = OKXDerivativesSnapshot(
            instId: futSymbol,
            currentFundingRate: resolvedFunding,
            nextFundingTimeEpochSeconds: prem?.nextFundingTime,
            liveOpenInterestUSD: liveOIUSD,
            fundingHistory: fundingHistory,
            openInterestHistory: oiHistory,
            fetchedAtEpochSeconds: Date().timeIntervalSince1970,
            venueName: CryptoPositioningVenue.binanceFutures.rawValue,
            topTraderLongShortRatio: topRatio
        )
        let ttl = (succeededCount == 4) ? cacheTTLSeconds : partialCacheTTLSeconds
        cache[cacheKey] = (Date(), ttl, snap)
        return snap
    }

    private func rethrowIfCancelled<T>(_ result: Result<T, Error>) throws {
        if case .failure(let err) = result {
            if err is CancellationError { throw CancellationError() }
            if let urlErr = err as? URLError, urlErr.code == .cancelled { throw urlErr }
        }
    }

    private func makeFapiURL(path: String, queryItems: [URLQueryItem]) throws -> URL {
        var comps = URLComponents()
        comps.scheme = "https"
        comps.host = "fapi.binance.com"
        comps.path = path
        comps.queryItems = queryItems
        guard let url = comps.url else {
            throw NetworkAdapterError.invalidURL("Binance Futures \(path)")
        }
        return url
    }

    private func fetchPremiumIndexResult(futSymbol: String) async -> Result<PremiumPayload, Error> {
        do {
            let url = try makeFapiURL(path: "/fapi/v1/premiumIndex", queryItems: [
                URLQueryItem(name: "symbol", value: futSymbol)
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Resp: Decodable {
                let lastFundingRate: String?
                let nextFundingTime: Double?
                let markPrice: String?
            }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            guard let rateStr = decoded.lastFundingRate, let rate = Double(rateStr), rate.isFinite else {
                throw NetworkAdapterError.decodingFailed("Binance premiumIndex missing lastFundingRate")
            }
            let nextSec = decoded.nextFundingTime.flatMap { $0.isFinite && $0 > 0 ? $0 / 1000.0 : nil }
            let markPx = decoded.markPrice.flatMap(Double.init).flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            return .success(PremiumPayload(fundingRate: rate, nextFundingTime: nextSec, markPrice: markPx))
        } catch {
            return .failure(error)
        }
    }

    private func fetchFundingHistoryResult(futSymbol: String) async -> Result<[OKXFundingPoint], Error> {
        do {
            let url = try makeFapiURL(path: "/fapi/v1/fundingRate", queryItems: [
                URLQueryItem(name: "symbol", value: futSymbol),
                URLQueryItem(name: "limit", value: "100")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Row: Decodable {
                let fundingTime: Double
                let fundingRate: String
            }
            let rows = try JSONDecoder().decode([Row].self, from: res.data)
            let points: [OKXFundingPoint] = rows.compactMap { row in
                guard row.fundingTime.isFinite, let rate = Double(row.fundingRate), rate.isFinite else { return nil }
                return OKXFundingPoint(
                    fundingTimeEpochSeconds: row.fundingTime / 1000.0,
                    fundingRate: rate,
                    realizedRate: rate
                )
            }.sorted { $0.fundingTimeEpochSeconds < $1.fundingTimeEpochSeconds }
            return .success(points)
        } catch {
            return .failure(error)
        }
    }

    private func fetchLiveOIResult(futSymbol: String) async -> Result<Double?, Error> {
        do {
            let url = try makeFapiURL(path: "/fapi/v1/openInterest", queryItems: [
                URLQueryItem(name: "symbol", value: futSymbol)
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Resp: Decodable { let openInterest: String? }
            let decoded = try JSONDecoder().decode(Resp.self, from: res.data)
            let val = decoded.openInterest.flatMap(Double.init).flatMap { $0.isFinite && $0 >= 0 ? $0 : nil }
            return .success(val)
        } catch {
            return .failure(error)
        }
    }

    private func fetchOIHistoryResult(
        futSymbol: String,
        period: String,
        normalizedPeriod: String
    ) async -> Result<[OKXOpenInterestPoint], Error> {
        do {
            let url = try makeFapiURL(path: "/futures/data/openInterestHist", queryItems: [
                URLQueryItem(name: "symbol", value: futSymbol),
                URLQueryItem(name: "period", value: period),
                URLQueryItem(name: "limit", value: "100")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 1)
            struct Row: Decodable {
                let sumOpenInterest: String
                let sumOpenInterestValue: String
                let timestamp: Double
            }
            let rows = try JSONDecoder().decode([Row].self, from: res.data)
            let points: [OKXOpenInterestPoint] = rows.compactMap { row in
                guard row.timestamp.isFinite,
                      let oiCoin = Double(row.sumOpenInterest), oiCoin.isFinite, oiCoin >= 0,
                      let oiUsd = Double(row.sumOpenInterestValue), oiUsd.isFinite, oiUsd >= 0
                else { return nil }
                return OKXOpenInterestPoint(
                    timestampEpochSeconds: row.timestamp / 1000.0,
                    openInterestContracts: oiCoin,
                    openInterestCoin: oiCoin,
                    openInterestUSD: oiUsd,
                    period: normalizedPeriod
                )
            }.sorted { $0.timestampEpochSeconds < $1.timestampEpochSeconds }
            return .success(points)
        } catch {
            return .failure(error)
        }
    }

    private func fetchTopTraderRatioOptional(futSymbol: String, period: String) async -> Double? {
        guard !Task.isCancelled else { return nil }
        do {
            let url = try makeFapiURL(path: "/futures/data/topLongShortPositionRatio", queryItems: [
                URLQueryItem(name: "symbol", value: futSymbol),
                URLQueryItem(name: "period", value: period),
                URLQueryItem(name: "limit", value: "10")
            ])
            let res = try await http.send(URLRequest(url: url), maxRetries: 0)
            struct Row: Decodable {
                let longShortRatio: String
                let timestamp: Double?
            }
            let rows = try JSONDecoder().decode([Row].self, from: res.data)
            let parsed: [(ts: Double, ratio: Double)] = rows.compactMap { row in
                guard let ratio = Double(row.longShortRatio), ratio.isFinite, ratio > 0 else { return nil }
                return (row.timestamp ?? 0, ratio)
            }.sorted { $0.ts < $1.ts }
            return parsed.last?.ratio
        } catch {
            return nil
        }
    }
}

/// Multi-venue keyless Crypto positioning failover router (`OKX -> Bybit -> Binance Futures` or preference-ordered)
/// with 30-minute HTTP 403/451 geoblock cooldown, 429 cooldown, immediate offline/cancellation short-circuit,
/// and normalized `OKXDerivativesSnapshot` output carrying `venueName` & `topTraderLongShortRatio`.
public actor CryptoPositioningRouter {
    public static let geoblockCooldownSeconds: TimeInterval = 1_800.0
    public static let rateLimitDefaultCooldownSeconds: TimeInterval = 60.0

    private let okxAdapter: OKXPositioningAdapter
    private let bybitAdapter: BybitPositioningAdapter
    private let binanceFuturesAdapter: BinanceFuturesPositioningAdapter
    private let nowProvider: @Sendable () -> Date

    private var venueCooldownUntil: [CryptoPositioningVenue: Date] = [:]

    public init(
        okxAdapter: OKXPositioningAdapter,
        bybitAdapter: BybitPositioningAdapter,
        binanceFuturesAdapter: BinanceFuturesPositioningAdapter,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.okxAdapter = okxAdapter
        self.bybitAdapter = bybitAdapter
        self.binanceFuturesAdapter = binanceFuturesAdapter
        self.nowProvider = nowProvider
    }

    public init(
        http: any HTTPTransport,
        okxAdapter: OKXPositioningAdapter? = nil,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.okxAdapter = okxAdapter ?? OKXPositioningAdapter(http: http)
        self.bybitAdapter = BybitPositioningAdapter(http: http)
        self.binanceFuturesAdapter = BinanceFuturesPositioningAdapter(http: http)
        self.nowProvider = nowProvider
    }

    public nonisolated static func venueOrder(for preference: CryptoExchangePreference) -> [CryptoPositioningVenue] {
        switch preference {
        case .auto, .okx, .kraken:
            return [.okx, .bybit, .binanceFutures]
        case .bybit:
            return [.bybit, .okx, .binanceFutures]
        case .binanceVision:
            return [.binanceFutures, .okx, .bybit]
        }
    }

    public func isVenueInCooldown(_ venue: CryptoPositioningVenue) -> Bool {
        guard let until = venueCooldownUntil[venue] else { return false }
        return nowProvider() < until
    }

    public func clearCooldowns() {
        venueCooldownUntil.removeAll(keepingCapacity: false)
    }

    public func fetchSnapshot(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        preference: CryptoExchangePreference = .auto,
        forceRefresh: Bool = false
    ) async throws -> CryptoPositioningFetchResult {
        guard asset.marketClass == .crypto else {
            throw NetworkAdapterError.invalidURL("Crypto positioning requested for non-crypto symbol \(asset.symbol)")
        }

        let oiPeriod = (timeframe == .d1) ? "1Dutc" : (timeframe == .h4 ? "4H" : "1H")
        let order = Self.venueOrder(for: preference)
        let now = nowProvider()

        var errors: [String] = []
        var skippedOrFailedCount = 0

        for venue in order {
            try Task.checkCancellation()
            if !forceRefresh, let until = venueCooldownUntil[venue], now < until {
                skippedOrFailedCount += 1
                errors.append("\(venue.rawValue): cooldown active")
                continue
            }

            let start = Date()
            do {
                let snap: OKXDerivativesSnapshot
                switch venue {
                case .okx:
                    let swapId = asset.okxSwapInstId ?? CryptoOrderFlowVenueSymbols.resolve(symbol: asset.symbol).okxSwapInstId
                    let base = try await okxAdapter.fetchSnapshot(
                        instId: swapId,
                        period: oiPeriod,
                        forceRefresh: forceRefresh
                    )
                    let topRatio = await okxAdapter.fetchTopTraderLongShortRatio(
                        instId: swapId,
                        period: oiPeriod,
                        forceRefresh: forceRefresh
                    )
                    snap = OKXDerivativesSnapshot(
                        instId: base.instId,
                        currentFundingRate: base.currentFundingRate,
                        nextFundingTimeEpochSeconds: base.nextFundingTimeEpochSeconds,
                        liveOpenInterestUSD: base.liveOpenInterestUSD,
                        fundingHistory: base.fundingHistory,
                        openInterestHistory: base.openInterestHistory,
                        fetchedAtEpochSeconds: base.fetchedAtEpochSeconds,
                        venueName: CryptoPositioningVenue.okx.rawValue,
                        topTraderLongShortRatio: topRatio
                    )
                case .bybit:
                    snap = try await bybitAdapter.fetchSnapshot(
                        symbol: asset.symbol,
                        period: oiPeriod,
                        forceRefresh: forceRefresh
                    )
                case .binanceFutures:
                    snap = try await binanceFuturesAdapter.fetchSnapshot(
                        symbol: asset.symbol,
                        period: oiPeriod,
                        forceRefresh: forceRefresh
                    )
                }

                let elapsedMs = Date().timeIntervalSince(start) * 1000.0
                return CryptoPositioningFetchResult(
                    snapshot: snap,
                    venue: venue,
                    didFallback: skippedOrFailedCount > 0,
                    latencyMs: elapsedMs
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    throw error
                }
                applyCooldownIfNeeded(for: venue, error: error, now: nowProvider())
                skippedOrFailedCount += 1
                errors.append("\(venue.rawValue): \(error.localizedDescription)")
            }
        }

        throw NetworkAdapterError.allProvidersFailed(errors, isOffline: false)
    }

    private func applyCooldownIfNeeded(for venue: CryptoPositioningVenue, error: Error, now: Date) {
        if let netErr = error as? NetworkAdapterError {
            switch netErr {
            case .httpStatus(let code, _) where code == 403 || code == 451:
                venueCooldownUntil[venue] = now.addingTimeInterval(Self.geoblockCooldownSeconds)
            case .httpStatus(429, _):
                venueCooldownUntil[venue] = now.addingTimeInterval(Self.rateLimitDefaultCooldownSeconds)
            case .rateLimited(let retryAfter):
                let wait = max(15.0, min(600.0, retryAfter ?? Self.rateLimitDefaultCooldownSeconds))
                venueCooldownUntil[venue] = now.addingTimeInterval(wait)
            default:
                break
            }
        }
    }
}
