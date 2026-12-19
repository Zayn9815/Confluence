import Foundation
import SignalEngine

public enum CryptoExchangePreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "Auto (Binance -> OKX -> Bybit -> Kraken)"
    case binanceVision = "Binance Vision"
    case okx = "OKX"
    case bybit = "Bybit"
    case kraken = "Kraken"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        if let exact = Self(rawValue: raw) {
            self = exact
        } else {
            // Legacy "Twelve Data" or older auto label silently migrates to .auto
            self = .auto
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .binanceVision: return "Binance"
        case .okx: return "OKX"
        case .bybit: return "Bybit"
        case .kraken: return "Kraken"
        }
    }
}

public struct OHLCVFetchResult: Sendable {
    public let candles: [Candle]
    public let providerName: String
    public let latencyMs: Double
    public let proxySymbolUsed: String?
    public let serverDateEpochSeconds: TimeInterval?
    public let didFallback: Bool
    public let verifiedClockSkewSeconds: TimeInterval?

    public init(
        candles: [Candle],
        providerName: String,
        latencyMs: Double,
        proxySymbolUsed: String? = nil,
        serverDateEpochSeconds: TimeInterval? = nil,
        didFallback: Bool = false,
        verifiedClockSkewSeconds: TimeInterval? = nil
    ) {
        self.candles = candles
        self.providerName = providerName
        self.latencyMs = latencyMs
        self.proxySymbolUsed = proxySymbolUsed
        self.serverDateEpochSeconds = serverDateEpochSeconds
        self.didFallback = didFallback
        self.verifiedClockSkewSeconds = verifiedClockSkewSeconds
    }
}

public typealias ProviderLogHook = @Sendable (_ severity: String, _ category: String, _ message: String) -> Void

public struct CryptoOHLCVRouter: Sendable {
    private let http: any HTTPTransport

    public init(http: any HTTPTransport) {
        self.http = http
    }

    private enum CryptoVenue: Sendable {
        case binanceVision
        case okx
        case kraken
        case bybit

        var shortLabel: String {
            switch self {
            case .binanceVision: return "Binance"
            case .okx: return "OKX"
            case .kraken: return "Kraken"
            case .bybit: return "Bybit"
            }
        }
    }

    public func fetchCandles(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        limit: Int = 220,
        endTimeEpochSeconds: TimeInterval? = nil,
        primary: CryptoExchangePreference = .auto,
        onLog: ProviderLogHook? = nil
    ) async throws -> OHLCVFetchResult {
        let order: [CryptoVenue]
        switch primary {
        case .auto, .binanceVision:
            order = [.binanceVision, .okx, .bybit, .kraken]
        case .okx:
            order = [.okx, .binanceVision, .bybit, .kraken]
        case .bybit:
            order = [.bybit, .binanceVision, .okx, .kraken]
        case .kraken:
            order = [.kraken, .binanceVision, .okx, .bybit]
        }

        let validEndSec: TimeInterval? = endTimeEpochSeconds.flatMap {
            ($0.isFinite && $0 > 0 && ($0 * 1000.0) < Double(Int64.max / 2)) ? $0 : nil
        }

        var errors: [String] = []
        var attemptedFailureCount = 0
        var allOffline = true
        for venue in order {
            try Task.checkCancellation()
            do {
                let result: OHLCVFetchResult
                switch venue {
                case .binanceVision:
                    result = try await fetchBinanceVision(asset: asset, timeframe: timeframe, limit: limit, endTimeEpochSeconds: validEndSec)
                case .okx:
                    result = try await fetchOKX(asset: asset, timeframe: timeframe, limit: limit, endTimeEpochSeconds: validEndSec)
                case .kraken:
                    if validEndSec != nil {
                        // Kraken OHLC endpoint does not support end-time paging; skip cleanly without counting as a failure
                        continue
                    }
                    result = try await fetchKraken(asset: asset, timeframe: timeframe)
                case .bybit:
                    result = try await fetchBybit(asset: asset, timeframe: timeframe, limit: limit, endTimeEpochSeconds: validEndSec)
                }
                let fellBack = (attemptedFailureCount > 0)
                if fellBack {
                    onLog?("WARN", "Fallback", "\(asset.symbol) \(timeframe.displayLabel): fell back to \(result.providerName)")
                }
                return OHLCVFetchResult(
                    candles: result.candles,
                    providerName: result.providerName,
                    latencyMs: result.latencyMs,
                    proxySymbolUsed: result.proxySymbolUsed,
                    serverDateEpochSeconds: result.serverDateEpochSeconds,
                    didFallback: fellBack,
                    verifiedClockSkewSeconds: result.verifiedClockSkewSeconds
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    throw error
                }
                allOffline = false
                attemptedFailureCount += 1
                let reason = "\(venue.shortLabel): \(error.localizedDescription)"
                errors.append(reason)
                onLog?("WARN", "Feed", "\(asset.symbol) \(timeframe.displayLabel) \(reason)")
            }
        }
        throw NetworkAdapterError.allProvidersFailed(errors, isOffline: !errors.isEmpty && allOffline)
    }

    private func fetchBinanceVision(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        limit: Int,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> OHLCVFetchResult {
        guard let sym = asset.binanceSymbol else {
            throw NetworkAdapterError.invalidURL("Missing Binance symbol for \(asset.symbol)")
        }
        let interval = timeframe.rawValue
        var urlStr = "https://data-api.binance.vision/api/v3/klines?symbol=\(sym)&interval=\(interval)&limit=\(min(max(limit, 1), 500))"
        if let endSec = endTimeEpochSeconds,
           endSec.isFinite, endSec > 0, (endSec * 1000.0) < Double(Int64.max / 2) {
            let endMs = Int64(endSec * 1000.0)
            urlStr += "&endTime=\(endMs)"
        }
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let res = try await http.send(req, maxRetries: 2)

        guard let rawRows = try JSONSerialization.jsonObject(with: res.data) as? [[Any]] else {
            throw NetworkAdapterError.decodingFailed("Binance klines root is not array")
        }

        let rawFallbackSkew = await http.estimatedClockSkewSeconds()
        let fallbackSkew = rawFallbackSkew.isFinite ? rawFallbackSkew : 0.0
        let nowSec = res.effectiveServerNowEpochSeconds(fallbackSkewSeconds: fallbackSkew)
        var out: [Candle] = []
        out.reserveCapacity(rawRows.count)

        for row in rawRows where row.count >= 7 {
            guard let openMs = asDouble(row[0]),
                  let o = asDouble(row[1]),
                  let h = asDouble(row[2]),
                  let l = asDouble(row[3]),
                  let c = asDouble(row[4]),
                  let v = asDouble(row[5]),
                  let closeMs = asDouble(row[6])
            else { continue }

            guard o > 0, h > 0, l > 0, c > 0, h >= max(o, c), l <= min(o, c), v >= 0 else { continue }
            let openSec = openMs / 1000.0
            let closeSec = (closeMs + 1.0) / 1000.0
            let isClosed = closeSec <= nowSec
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: closeSec,
                open: o, high: h, low: l, close: c,
                volume: v, isClosed: isClosed
            ))
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !out.isEmpty else {
            throw NetworkAdapterError.decodingFailed("Binance Vision returned 0 valid candles")
        }
        return OHLCVFetchResult(
            candles: out,
            providerName: "Binance Vision",
            latencyMs: res.latencyMs,
            serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
    }

    private func fetchOKX(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        limit: Int,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> OHLCVFetchResult {
        let instId = "\(asset.baseCurrency)-\(asset.quoteCurrency)"
        let bar: String
        switch timeframe {
        case .m15: bar = "15m"
        case .m30: bar = "30m"
        case .h1: bar = "1H"
        case .h4: bar = "4H"
        case .d1: bar = "1Dutc"
        }
        // OKX `/api/v5/market/candles` caps at the latest ~1,440 bars; deep historical paging
        // (`endTimeEpochSeconds != nil`) MUST use `/api/v5/market/history-candles` (max limit=100).
        let validEndSec: TimeInterval? = endTimeEpochSeconds.flatMap {
            ($0.isFinite && $0 > 0 && ($0 * 1000.0) < Double(Int64.max / 2)) ? $0 : nil
        }
        let isDeepPaging = (validEndSec != nil)
        let endpointPath = isDeepPaging ? "/api/v5/market/history-candles" : "/api/v5/market/candles"
        let clampedLimit = isDeepPaging ? min(max(limit, 1), 100) : min(max(limit, 1), 300)
        var urlStr = "https://www.okx.com\(endpointPath)?instId=\(instId)&bar=\(bar)&limit=\(clampedLimit)"
        if let endSec = validEndSec {
            let afterMs = Int64(endSec * 1000.0)
            urlStr += "&after=\(afterMs)"
        }
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        let res = try await http.send(URLRequest(url: url), maxRetries: 2)
        struct OKXResponse: Decodable {
            let code: String
            let data: [[String]]?
        }
        let decoded = try JSONDecoder().decode(OKXResponse.self, from: res.data)
        guard decoded.code == "0", let rows = decoded.data else {
            throw NetworkAdapterError.decodingFailed("OKX code=\(decoded.code)")
        }

        // OKX returns newest-first; normalize to ascending UTC and honor confirm=="1"
        var out: [Candle] = []
        for row in rows.reversed() where row.count >= 9 {
            guard let tsMs = Double(row[0]),
                  let o = Double(row[1]),
                  let h = Double(row[2]),
                  let l = Double(row[3]),
                  let c = Double(row[4]),
                  let v = Double(row[5])
            else { continue }
            guard tsMs.isFinite, o.isFinite, h.isFinite, l.isFinite, c.isFinite, v.isFinite,
                  o > 0, h > 0, l > 0, c > 0, h >= max(o, c), l <= min(o, c), v >= 0 else { continue }
            let confirmed = (row[8] == "1")
            let openSec = tsMs / 1000.0
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: openSec + timeframe.seconds,
                open: o, high: h, low: l, close: c,
                volume: v, isClosed: confirmed
            ))
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !out.isEmpty else {
            throw NetworkAdapterError.decodingFailed("OKX returned 0 valid candles")
        }
        return OHLCVFetchResult(
            candles: out,
            providerName: "OKX",
            latencyMs: res.latencyMs,
            serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
    }

    private func fetchKraken(asset: AssetDescriptor, timeframe: Timeframe) async throws -> OHLCVFetchResult {
        guard let pair = asset.krakenPair else {
            throw NetworkAdapterError.invalidURL("Missing Kraken pair for \(asset.symbol)")
        }
        let intervalMins: Int
        switch timeframe {
        case .m15: intervalMins = 15
        case .m30: intervalMins = 30
        case .h1: intervalMins = 60
        case .h4: intervalMins = 240
        case .d1: intervalMins = 1440
        }
        let urlStr = "https://api.kraken.com/0/public/OHLC?pair=\(pair)&interval=\(intervalMins)"
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        guard let root = try JSONSerialization.jsonObject(with: res.data) as? [String: Any] else {
            throw NetworkAdapterError.decodingFailed("Kraken invalid payload")
        }
        if let errArr = root["error"] as? [String], !errArr.isEmpty {
            throw NetworkAdapterError.decodingFailed("Kraken error: \(errArr.joined(separator: ", "))")
        }
        guard let resultObj = root["result"] as? [String: Any] else {
            throw NetworkAdapterError.decodingFailed("Kraken missing result")
        }

        let rawFallbackSkew = await http.estimatedClockSkewSeconds()
        let fallbackSkew = rawFallbackSkew.isFinite ? rawFallbackSkew : 0.0
        let nowSec = res.effectiveServerNowEpochSeconds(fallbackSkewSeconds: fallbackSkew)
        var out: [Candle] = []
        for (key, val) in resultObj where key != "last" {
            guard let rows = val as? [[Any]] else { continue }
            for row in rows where row.count >= 7 {
                guard let openSec = asDouble(row[0]),
                      let o = asDouble(row[1]),
                      let h = asDouble(row[2]),
                      let l = asDouble(row[3]),
                      let c = asDouble(row[4]),
                      let v = asDouble(row[6])
                else { continue }
                guard o > 0, h > 0, l > 0, c > 0, h >= max(o, c), l <= min(o, c), v >= 0 else { continue }
                let closeSec = openSec + timeframe.seconds
                out.append(Candle(
                    openTimeEpochSeconds: openSec,
                    closeTimeEpochSeconds: closeSec,
                    open: o, high: h, low: l, close: c,
                    volume: v, isClosed: closeSec <= nowSec
                ))
            }
            break
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !out.isEmpty else {
            throw NetworkAdapterError.decodingFailed("Kraken returned 0 valid candles")
        }
        return OHLCVFetchResult(
            candles: out,
            providerName: "Kraken",
            latencyMs: res.latencyMs,
            serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
    }

    private func fetchBybit(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        limit: Int,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> OHLCVFetchResult {
        let sym = asset.binanceSymbol ?? "\(asset.baseCurrency)\(asset.quoteCurrency)"
        let bybitInterval: String
        switch timeframe {
        case .m15: bybitInterval = "15"
        case .m30: bybitInterval = "30"
        case .h1: bybitInterval = "60"
        case .h4: bybitInterval = "240"
        case .d1: bybitInterval = "D"
        }
        var urlStr = "https://api.bybit.com/v5/market/kline?category=spot&symbol=\(sym)&interval=\(bybitInterval)&limit=\(min(max(limit, 1), 500))"
        if let endSec = endTimeEpochSeconds,
           endSec.isFinite, endSec > 0, (endSec * 1000.0) < Double(Int64.max / 2) {
            let endMs = Int64(endSec * 1000.0)
            urlStr += "&end=\(endMs)"
        }
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let res = try await http.send(req, maxRetries: 1)

        struct BybitResponse: Decodable {
            struct ResultObj: Decodable {
                let list: [[String]]?
            }
            let retCode: Int
            let result: ResultObj?
        }
        let decoded = try JSONDecoder().decode(BybitResponse.self, from: res.data)
        guard decoded.retCode == 0, let rows = decoded.result?.list else {
            throw NetworkAdapterError.decodingFailed("Bybit retCode=\(decoded.retCode)")
        }

        let rawFallbackSkew = await http.estimatedClockSkewSeconds()
        let fallbackSkew = rawFallbackSkew.isFinite ? rawFallbackSkew : 0.0
        let nowSec = res.effectiveServerNowEpochSeconds(fallbackSkewSeconds: fallbackSkew)
        var out: [Candle] = []
        out.reserveCapacity(rows.count)
        // Bybit returns newest-first; normalize to ascending UTC
        for row in rows.reversed() where row.count >= 6 {
            guard let tsMs = Double(row[0]),
                  let o = Double(row[1]),
                  let h = Double(row[2]),
                  let l = Double(row[3]),
                  let c = Double(row[4]),
                  let v = Double(row[5])
            else { continue }
            guard tsMs.isFinite, o.isFinite, h.isFinite, l.isFinite, c.isFinite, v.isFinite,
                  o > 0, h > 0, l > 0, c > 0, h >= max(o, c), l <= min(o, c), v >= 0 else { continue }
            let openSec = tsMs / 1000.0
            let closeSec = openSec + timeframe.seconds
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: closeSec,
                open: o, high: h, low: l, close: c,
                volume: v, isClosed: closeSec <= nowSec
            ))
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !out.isEmpty else {
            throw NetworkAdapterError.decodingFailed("Bybit returned 0 valid candles")
        }
        return OHLCVFetchResult(
            candles: out,
            providerName: "Bybit",
            latencyMs: res.latencyMs,
            serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
    }

    private func asDouble(_ any: Any) -> Double? {
        if CFGetTypeID(any as AnyObject) == CFBooleanGetTypeID() { return nil }
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String, let v = Double(s), v.isFinite { return v }
        return nil
    }
}
