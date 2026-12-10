import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import SignalEngine

public struct CloudOHLCVResult: Sendable {
    public let candles: [Candle]
    public let providerName: String
    public let serverNowEpochSeconds: TimeInterval
}

/// Cloud-safe OHLCV router avoiding Binance US/cloud IP geo-blocks:
/// - Crypto: OKX -> Bybit -> Kraken (with causal 1m -> 3m aggregation on Kraken)
/// - Forex / Gold / Indices / Stocks: Yahoo Finance (with causal 1m -> 3m, 15m -> 30m fallback, and 1H -> 4H)
public struct CloudMarketFeeds: Sendable {
    private let http: CloudHTTPClient

    public init(http: CloudHTTPClient) {
        self.http = http
    }

    public func fetchCandles(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        limit: Int = 200
    ) async throws -> CloudOHLCVResult {
        if asset.marketClass == .crypto {
            return try await fetchCrypto(asset: asset, timeframe: timeframe, limit: limit)
        } else {
            return try await fetchYahooFinance(asset: asset, timeframe: timeframe)
        }
    }

    // MARK: - Crypto (OKX -> Bybit -> Kraken)

    private func fetchCrypto(asset: AssetDescriptor, timeframe: Timeframe, limit: Int) async throws -> CloudOHLCVResult {
        var errors: [String] = []
        do {
            return try await fetchOKX(asset: asset, timeframe: timeframe, limit: limit)
        } catch {
            errors.append("OKX: \(error.localizedDescription)")
        }
        do {
            return try await fetchBybit(asset: asset, timeframe: timeframe, limit: limit)
        } catch {
            errors.append("Bybit: \(error.localizedDescription)")
        }
        do {
            return try await fetchKraken(asset: asset, timeframe: timeframe)
        } catch {
            errors.append("Kraken: \(error.localizedDescription)")
        }
        throw CloudHTTPError.decodingFailed("All crypto feeds failed for \(asset.symbol): \(errors.joined(separator: " | "))")
    }

    private func fetchOKX(asset: AssetDescriptor, timeframe: Timeframe, limit: Int) async throws -> CloudOHLCVResult {
        let instId = "\(asset.baseCurrency)-\(asset.quoteCurrency)"
        let bar: String
        switch timeframe {
        case .m1: bar = "1m"
        case .m3: bar = "3m"
        case .m5: bar = "5m"
        case .m15: bar = "15m"
        case .m30: bar = "30m"
        case .h1: bar = "1H"
        case .h4: bar = "4H"
        case .d1: bar = "1Dutc"
        }
        let urlStr = "https://www.okx.com/api/v5/market/candles?instId=\(instId)&bar=\(bar)&limit=\(min(max(limit, 1), 300))"
        guard let url = URL(string: urlStr) else { throw CloudHTTPError.invalidURL(urlStr) }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let res = try await http.send(req, maxRetries: 1)

        struct OKXResponse: Decodable {
            let code: String
            let data: [[String]]?
        }
        let decoded = try JSONDecoder().decode(OKXResponse.self, from: res.data)
        guard decoded.code == "0", let rows = decoded.data else {
            throw CloudHTTPError.decodingFailed("OKX code=\(decoded.code)")
        }
        let nowSec = (res.serverDate ?? Date()).timeIntervalSince1970
        var out: [Candle] = []
        out.reserveCapacity(rows.count)
        for row in rows.reversed() where row.count >= 9 {
            guard let tsMs = Double(row[0]),
                  let o = Double(row[1]),
                  let h = Double(row[2]),
                  let l = Double(row[3]),
                  let c = Double(row[4]),
                  let v = Double(row[5]),
                  o > 0, h > 0, l > 0, c > 0, h >= l, v >= 0
            else { continue }
            let openSec = tsMs / 1000.0
            let confirmed = (row[8] == "1")
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: openSec + timeframe.seconds,
                open: o, high: h, low: l, close: c,
                volume: v, isClosed: confirmed
            ))
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !out.isEmpty else { throw CloudHTTPError.decodingFailed("OKX 0 bars") }
        return CloudOHLCVResult(candles: out, providerName: "OKX", serverNowEpochSeconds: nowSec)
    }

    private func fetchBybit(asset: AssetDescriptor, timeframe: Timeframe, limit: Int) async throws -> CloudOHLCVResult {
        let sym = asset.binanceSymbol ?? "\(asset.baseCurrency)\(asset.quoteCurrency)"
        let interval: String
        switch timeframe {
        case .m1: interval = "1"
        case .m3: interval = "3"
        case .m5: interval = "5"
        case .m15: interval = "15"
        case .m30: interval = "30"
        case .h1: interval = "60"
        case .h4: interval = "240"
        case .d1: interval = "D"
        }
        let urlStr = "https://api.bybit.com/v5/market/kline?category=spot&symbol=\(sym)&interval=\(interval)&limit=\(min(max(limit, 1), 500))"
        guard let url = URL(string: urlStr) else { throw CloudHTTPError.invalidURL(urlStr) }
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let res = try await http.send(req, maxRetries: 1)

        struct BybitResponse: Decodable {
            struct ResultObj: Decodable { let list: [[String]]? }
            let retCode: Int
            let result: ResultObj?
        }
        let decoded = try JSONDecoder().decode(BybitResponse.self, from: res.data)
        guard decoded.retCode == 0, let rows = decoded.result?.list else {
            throw CloudHTTPError.decodingFailed("Bybit retCode=\(decoded.retCode)")
        }
        let nowSec = (res.serverDate ?? Date()).timeIntervalSince1970
        var out: [Candle] = []
        out.reserveCapacity(rows.count)
        for row in rows.reversed() where row.count >= 6 {
            guard let tsMs = Double(row[0]),
                  let o = Double(row[1]),
                  let h = Double(row[2]),
                  let l = Double(row[3]),
                  let c = Double(row[4]),
                  let v = Double(row[5]),
                  o > 0, h > 0, l > 0, c > 0, h >= l, v >= 0
            else { continue }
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
        guard !out.isEmpty else { throw CloudHTTPError.decodingFailed("Bybit 0 bars") }
        return CloudOHLCVResult(candles: out, providerName: "Bybit", serverNowEpochSeconds: nowSec)
    }

    private func fetchKraken(asset: AssetDescriptor, timeframe: Timeframe) async throws -> CloudOHLCVResult {
        guard let pair = asset.krakenPair else {
            throw CloudHTTPError.invalidURL("Missing Kraken pair for \(asset.symbol)")
        }
        let needs3M = (timeframe == .m3)
        let intervalMins: Int
        switch timeframe {
        case .m1, .m3: intervalMins = 1
        case .m5: intervalMins = 5
        case .m15: intervalMins = 15
        case .m30: intervalMins = 30
        case .h1: intervalMins = 60
        case .h4: intervalMins = 240
        case .d1: intervalMins = 1440
        }
        let stepSec: TimeInterval = needs3M ? Timeframe.m1.seconds : timeframe.seconds
        let urlStr = "https://api.kraken.com/0/public/OHLC?pair=\(pair)&interval=\(intervalMins)"
        guard let url = URL(string: urlStr) else { throw CloudHTTPError.invalidURL(urlStr) }
        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        guard let root = try JSONSerialization.jsonObject(with: res.data) as? [String: Any],
              let resultObj = root["result"] as? [String: Any]
        else { throw CloudHTTPError.decodingFailed("Kraken invalid JSON") }

        let nowSec = (res.serverDate ?? Date()).timeIntervalSince1970
        var out: [Candle] = []
        for (key, val) in resultObj where key != "last" {
            guard let rows = val as? [[Any]] else { continue }
            for row in rows where row.count >= 7 {
                guard let openSec = asDouble(row[0]),
                      let o = asDouble(row[1]),
                      let h = asDouble(row[2]),
                      let l = asDouble(row[3]),
                      let c = asDouble(row[4]),
                      let v = asDouble(row[6]),
                      o > 0, h > 0, l > 0, c > 0, h >= l, v >= 0
                else { continue }
                let closeSec = openSec + stepSec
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
        let finalBars = needs3M
            ? CandleHygieneEngine.resample1MTo3M(m1Candles: out, serverNowEpochSeconds: nowSec)
            : out
        guard !finalBars.isEmpty else { throw CloudHTTPError.decodingFailed("Kraken 0 bars") }
        return CloudOHLCVResult(
            candles: finalBars,
            providerName: needs3M ? "Kraken (1m→3m)" : "Kraken",
            serverNowEpochSeconds: nowSec
        )
    }

    // MARK: - TradFi (Yahoo Finance + causal 1m -> 3m, 15m -> 30m, 1H -> 4H)

    private func fetchYahooFinance(asset: AssetDescriptor, timeframe: Timeframe) async throws -> CloudOHLCVResult {
        guard let rawSym = asset.yahooSymbol,
              let encoded = rawSym.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else { throw CloudHTTPError.invalidURL("Missing Yahoo symbol for \(asset.symbol)") }

        let yahooInterval: String
        let yahooRange: String
        let needs3M: Bool
        let needs4H: Bool
        switch timeframe {
        case .m1: yahooInterval = "1m"; yahooRange = "5d"; needs3M = false; needs4H = false
        case .m3: yahooInterval = "1m"; yahooRange = "5d"; needs3M = true; needs4H = false
        case .m5: yahooInterval = "5m"; yahooRange = "5d"; needs3M = false; needs4H = false
        case .m15: yahooInterval = "15m"; yahooRange = "30d"; needs3M = false; needs4H = false
        case .m30: yahooInterval = "30m"; yahooRange = "30d"; needs3M = false; needs4H = false
        case .h1: yahooInterval = "1h"; yahooRange = "60d"; needs3M = false; needs4H = false
        case .h4: yahooInterval = "1h"; yahooRange = "60d"; needs3M = false; needs4H = true
        case .d1: yahooInterval = "1d"; yahooRange = "2y"; needs3M = false; needs4H = false
        }

        let hosts = ["query1.finance.yahoo.com", "query2.finance.yahoo.com"]
        var lastError: Error = CloudHTTPError.invalidResponse
        for host in hosts {
            let urlStr = "https://\(host)/v8/finance/chart/\(encoded)?interval=\(yahooInterval)&range=\(yahooRange)&includePrePost=false"
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let res = try await http.send(req, maxRetries: 1)
                let serverNow = (res.serverDate ?? Date()).timeIntervalSince1970
                let parseTF: Timeframe = needs4H ? .h1 : (needs3M ? .m1 : timeframe)
                let parsed = try parseYahooChartJSON(
                    data: res.data,
                    timeframe: parseTF,
                    marketClass: asset.marketClass,
                    serverNow: serverNow
                )
                let finalBars: [Candle]
                let label: String
                if needs4H {
                    finalBars = CandleHygieneEngine.resample1HTo4H(hourlyCandles: parsed, serverNowEpochSeconds: serverNow)
                    label = "Yahoo Finance"
                } else if needs3M {
                    finalBars = CandleHygieneEngine.resample1MTo3M(m1Candles: parsed, serverNowEpochSeconds: serverNow)
                    label = "Yahoo Finance (1m→3m)"
                } else {
                    finalBars = parsed
                    label = "Yahoo Finance"
                }
                guard !finalBars.isEmpty else {
                    throw CloudHTTPError.decodingFailed("Yahoo 0 bars")
                }
                return CloudOHLCVResult(candles: finalBars, providerName: label, serverNowEpochSeconds: serverNow)
            } catch {
                lastError = error
            }
        }

        // Automatic 15m -> 30m causal resampling fallback
        if timeframe == .m30 {
            let m15 = try await fetchYahooFinance(asset: asset, timeframe: .m15)
            let resampled = CandleHygieneEngine.resample15MTo30M(
                m15Candles: m15.candles,
                serverNowEpochSeconds: m15.serverNowEpochSeconds
            )
            if !resampled.isEmpty {
                return CloudOHLCVResult(
                    candles: resampled,
                    providerName: "Yahoo Finance (15m→30m)",
                    serverNowEpochSeconds: m15.serverNowEpochSeconds
                )
            }
        }
        throw lastError
    }

    private func parseYahooChartJSON(
        data: Data,
        timeframe: Timeframe,
        marketClass: MarketClass,
        serverNow: TimeInterval
    ) throws -> [Candle] {
        struct YahooRoot: Decodable {
            struct Chart: Decodable {
                struct Result: Decodable {
                    struct Indicators: Decodable {
                        struct Quote: Decodable {
                            let open: [Double?]?
                            let high: [Double?]?
                            let low: [Double?]?
                            let close: [Double?]?
                            let volume: [Double?]?
                        }
                        let quote: [Quote]?
                    }
                    let timestamp: [TimeInterval]?
                    let indicators: Indicators?
                }
                let result: [Result]?
            }
            let chart: Chart
        }

        let decoded = try JSONDecoder().decode(YahooRoot.self, from: data)
        guard let first = decoded.chart.result?.first,
              let timestamps = first.timestamp,
              let quote = first.indicators?.quote?.first,
              let opens = quote.open,
              let highs = quote.high,
              let lows = quote.low,
              let closes = quote.close
        else { throw CloudHTTPError.decodingFailed("Yahoo missing OHLC arrays") }

        let volumes = quote.volume
        let count = min(timestamps.count, opens.count, highs.count, lows.count, closes.count)
        let step = timeframe.seconds
        var out: [Candle] = []
        out.reserveCapacity(count)

        for i in 0..<count {
            guard let o = opens[i], let h = highs[i], let l = lows[i], let c = closes[i],
                  o.isFinite, h.isFinite, l.isFinite, c.isFinite,
                  o > 0, h > 0, l > 0, c > 0, h >= l
            else { continue }
            let openSec = timestamps[i]
            guard openSec.isFinite, openSec > 0 else { continue }
            let rawVol: Double? = (volumes != nil && i < volumes!.count) ? volumes![i] : nil
            let validVol: Double? = rawVol.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let cleanVol: Double? = marketClass.isOTCVolumeUnavailable ? nil : validVol
            let closeSec = openSec + step
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: closeSec,
                open: o, high: h, low: l, close: c,
                volume: cleanVol,
                isClosed: closeSec <= serverNow
            ))
        }
        out.sort { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        return out
    }

    private func asDouble(_ any: Any) -> Double? {
        if any is Bool { return nil }
        if let d = any as? Double { return d.isFinite ? d : nil }
        if let i = any as? Int { return Double(i) }
        if let s = any as? String, let v = Double(s), v.isFinite { return v }
        return nil
    }
}
