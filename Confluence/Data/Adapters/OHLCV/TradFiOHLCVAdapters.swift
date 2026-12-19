import Foundation
import os
import SignalEngine

public enum TradFiProviderPreference: String, Codable, Sendable, CaseIterable, Identifiable {
    case auto = "Auto (Recommended)"
    case biquote = "biquote.io"
    case yahooFinance = "Yahoo Finance"

    public var id: String { rawValue }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        // Any legacy "Twelve Data" or unknown provider preference silently migrates to .auto
        if let exact = Self(rawValue: raw) {
            self = exact
        } else {
            self = .auto
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .biquote: return "biquote.io"
        case .yahooFinance: return "Yahoo Finance"
        }
    }
}

private actor BiquoteAvailabilityCache {
    static let notFoundTTLSeconds: TimeInterval = 24 * 3_600
    static let emptyPayloadTTLSeconds: TimeInterval = 15 * 60

    private var blockedUntilByKey: [String: Date] = [:]

    private func cacheKey(symbol: String, timeframe: Timeframe) -> String {
        "\(symbol.uppercased())|\(timeframe.rawValue)"
    }

    func isUnsupported(_ symbol: String, timeframe: Timeframe, now: Date) -> Bool {
        let key = cacheKey(symbol: symbol, timeframe: timeframe)
        guard let expiresAt = blockedUntilByKey[key] else { return false }
        if now >= expiresAt {
            blockedUntilByKey.removeValue(forKey: key)
            return false
        }
        return true
    }

    func markUnsupported(_ symbol: String, timeframe: Timeframe, ttlSeconds: TimeInterval, now: Date) {
        let key = cacheKey(symbol: symbol, timeframe: timeframe)
        blockedUntilByKey[key] = now.addingTimeInterval(ttlSeconds)
    }

    func markSupported(_ symbol: String, timeframe: Timeframe) {
        blockedUntilByKey.removeValue(forKey: cacheKey(symbol: symbol, timeframe: timeframe))
    }
}

private final class TradFiISO8601ParserPool: @unchecked Sendable {
    static let shared = TradFiISO8601ParserPool()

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

public struct TradFiOHLCVRouter: Sendable {
    private let http: any HTTPTransport
    private let biquoteCache = BiquoteAvailabilityCache()
    private let nowProvider: @Sendable () -> Date

    public init(
        http: any HTTPTransport,
        nowProvider: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.http = http
        self.nowProvider = nowProvider
    }

    public func fetchCandles(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        preference: TradFiProviderPreference = .auto,
        limit: Int = 200,
        endTimeEpochSeconds: TimeInterval? = nil,
        onLog: ProviderLogHook? = nil
    ) async throws -> OHLCVFetchResult {
        // Route assets with `biquoteSymbol == nil` (e.g. SPY, QQQ) directly to Yahoo Finance (zero fallback WARN spam)
        let validEndSec: TimeInterval? = endTimeEpochSeconds.flatMap {
            ($0.isFinite && $0 > 0 && $0 <= Double(Int64.max / 2)) ? $0 : nil
        }
        let hasBiquoteSymbol = (asset.biquoteSymbol != nil)
        let order: [TradFiProviderPreference]
        if !hasBiquoteSymbol || validEndSec != nil {
            order = [.yahooFinance]
        } else {
            switch preference {
            case .auto, .biquote:
                order = [.biquote, .yahooFinance]
            case .yahooFinance:
                order = [.yahooFinance, .biquote]
            }
        }

        var errors: [String] = []
        var allOffline = true
        var firstFailedProvider: String?

        for provider in order {
            do {
                switch provider {
                case .auto:
                    continue

                case .biquote:
                    guard let bqSym = asset.biquoteSymbol else { continue }
                    let now = nowProvider()
                    if preference != .biquote,
                       await biquoteCache.isUnsupported(bqSym, timeframe: timeframe, now: now) {
                        continue
                    }
                    do {
                        let res = try await fetchBiquoteOHLC(asset: asset, timeframe: timeframe, limit: limit)
                        if res.candles.isEmpty {
                            await biquoteCache.markUnsupported(
                                bqSym,
                                timeframe: timeframe,
                                ttlSeconds: BiquoteAvailabilityCache.emptyPayloadTTLSeconds,
                                now: nowProvider()
                            )
                            throw NetworkAdapterError.decodingFailed("biquote.io returned 0 bars for \(bqSym)")
                        }
                        await biquoteCache.markSupported(bqSym, timeframe: timeframe)
                        let fellBack = (firstFailedProvider != nil)
                        if let prior = firstFailedProvider {
                            onLog?("WARN", "Fallback", "\(asset.symbol) \(timeframe.displayLabel): \(prior) -> biquote.io")
                        }
                        return OHLCVFetchResult(
                            candles: res.candles,
                            providerName: res.providerName,
                            latencyMs: res.latencyMs,
                            proxySymbolUsed: res.proxySymbolUsed,
                            serverDateEpochSeconds: res.serverDateEpochSeconds,
                            didFallback: fellBack,
                            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
                        )
                    } catch NetworkAdapterError.httpStatus(let code, _) where code == 404 {
                        await biquoteCache.markUnsupported(
                            bqSym,
                            timeframe: timeframe,
                            ttlSeconds: BiquoteAvailabilityCache.notFoundTTLSeconds,
                            now: nowProvider()
                        )
                        throw NetworkAdapterError.httpStatus(404, "biquote.io unsupported symbol \(bqSym)")
                    }

                case .yahooFinance:
                    let (res, _) = try await fetchYahooFinanceWithServerNow(
                        asset: asset,
                        timeframe: timeframe,
                        endTimeEpochSeconds: validEndSec
                    )
                    let fellBack = (firstFailedProvider != nil)
                    if let prior = firstFailedProvider {
                        onLog?("WARN", "Fallback", "\(asset.symbol) \(timeframe.displayLabel): \(prior) -> Yahoo Finance")
                    }
                    return OHLCVFetchResult(
                        candles: res.candles,
                        providerName: res.providerName,
                        latencyMs: res.latencyMs,
                        proxySymbolUsed: res.proxySymbolUsed,
                        serverDateEpochSeconds: res.serverDateEpochSeconds,
                        didFallback: fellBack,
                        verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
                    )
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    throw error
                }
                allOffline = false
                if firstFailedProvider == nil {
                    firstFailedProvider = provider.shortLabel
                }
                let reason = "\(provider.shortLabel): \(error.localizedDescription)"
                errors.append(reason)
                onLog?("WARN", "Feed", "\(asset.symbol) \(timeframe.displayLabel) \(reason)")
            }
        }

        throw NetworkAdapterError.allProvidersFailed(errors, isOffline: !errors.isEmpty && allOffline)
    }

    private func fetchYahooFinanceWithServerNow(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> (result: OHLCVFetchResult, serverNow: TimeInterval) {
        guard let rawSym = asset.yahooSymbol,
              let encoded = rawSym.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else {
            throw NetworkAdapterError.invalidURL("Missing Yahoo symbol for \(asset.symbol)")
        }

        let validEndSec: TimeInterval? = endTimeEpochSeconds.flatMap {
            ($0.isFinite && $0 > 0 && $0 <= Double(Int64.max / 2)) ? $0 : nil
        }

        // Fast-fail 15m/30m historical pagination past Yahoo's 60-day intraday cap to avoid wasted calls
        if let endSec = validEndSec,
           (timeframe == .m15 || timeframe == .m30),
           endSec < (nowProvider().timeIntervalSince1970 - 59.0 * 86_400.0) {
            throw NetworkAdapterError.httpStatus(422, "Yahoo intraday history limited to 60 days")
        }

        // Yahoo has no native 4h interval; fetch 1h over 60d and causally resample to UTC 4h.
        // For 30m, try native 30m first; if empty/failed (non-429), automatically fetch 15m and resample via CandleHygieneEngine.resample15MTo30M.
        let yahooInterval: String
        let yahooRange: String
        let windowSeconds: TimeInterval
        let needs4HResample: Bool
        switch timeframe {
        case .m15:
            yahooInterval = "15m"; yahooRange = "30d"; windowSeconds = 25 * 86_400; needs4HResample = false
        case .m30:
            yahooInterval = "30m"; yahooRange = "30d"; windowSeconds = 25 * 86_400; needs4HResample = false
        case .h1:
            yahooInterval = "1h"; yahooRange = "60d"; windowSeconds = 55 * 86_400; needs4HResample = false
        case .h4:
            yahooInterval = "1h"; yahooRange = "60d"; windowSeconds = 55 * 86_400; needs4HResample = true
        case .d1:
            yahooInterval = "1d"; yahooRange = "2y"; windowSeconds = 500 * 86_400; needs4HResample = false
        }

        let hosts = ["query1.finance.yahoo.com", "query2.finance.yahoo.com"]
        // Curb .m30 retry amplification across hosts + 15m resample path
        let hostMaxRetries = (timeframe == .m30) ? 0 : 1
        var lastErr: Error = NetworkAdapterError.httpStatus(0, "Yahoo failed")
        var sawRateLimit = false

        for host in hosts {
            let querySuffix: String
            if let endSec = validEndSec {
                let p2 = Int64(endSec)
                let p1 = max(0, Int64(max(0.0, endSec - windowSeconds)))
                querySuffix = "interval=\(yahooInterval)&period1=\(p1)&period2=\(p2)&includePrePost=false"
            } else {
                querySuffix = "interval=\(yahooInterval)&range=\(yahooRange)&includePrePost=false"
            }
            let urlStr = "https://\(host)/v8/finance/chart/\(encoded)?\(querySuffix)"
            guard let url = URL(string: urlStr) else { continue }
            var req = URLRequest(url: url)
            req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
            req.setValue("application/json", forHTTPHeaderField: "Accept")

            do {
                let res = try await http.send(req, maxRetries: hostMaxRetries)
                let rawFallbackSkew = await http.estimatedClockSkewSeconds()
                let safeFallbackSkew = rawFallbackSkew.isFinite ? rawFallbackSkew : 0.0
                let serverNow = res.effectiveServerNowEpochSeconds(
                    localNowEpochSeconds: nowProvider().timeIntervalSince1970,
                    fallbackSkewSeconds: safeFallbackSkew
                )
                let candles = try Self.parseYahooChartJSON(
                    data: res.data,
                    timeframe: needs4HResample ? .h1 : timeframe,
                    marketClass: asset.marketClass,
                    serverNowEpochSeconds: serverNow,
                    yahooSymbol: rawSym,
                    isCashEquityETF: asset.isCashEquityETF
                )
                let effectiveResampleClass: MarketClass = asset.isCashEquityETF ? .stocks : asset.marketClass
                let finalBars = needs4HResample
                    ? CandleHygieneEngine.resample1HTo4H(
                        hourlyCandles: candles,
                        serverNowEpochSeconds: serverNow,
                        marketClass: effectiveResampleClass
                    )
                    : candles
                guard !finalBars.isEmpty else {
                    throw NetworkAdapterError.decodingFailed("Yahoo Finance returned 0 valid candles")
                }
                let result = OHLCVFetchResult(
                    candles: finalBars,
                    providerName: "Yahoo Finance",
                    latencyMs: res.latencyMs,
                    serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
                    verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
                )
                return (result, serverNow)
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch NetworkAdapterError.rateLimited(let after) {
                sawRateLimit = true
                lastErr = NetworkAdapterError.rateLimited(retryAfterSeconds: after)
                break
            } catch NetworkAdapterError.httpStatus(let code, let msg) where code == 429 {
                sawRateLimit = true
                lastErr = NetworkAdapterError.httpStatus(code, msg)
                break
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    throw error
                }
                lastErr = error
            }
        }

        // Automatic 15m -> 30m causal resampling fallback when Yahoo native 30m fails or returns empty.
        // Never compound retries on HTTP 429 rate limits, and reuse m15's exact verified serverNow.
        if timeframe == .m30 && !sawRateLimit {
            let (m15Res, m15ServerNow) = try await fetchYahooFinanceWithServerNow(
                asset: asset,
                timeframe: .m15,
                endTimeEpochSeconds: validEndSec
            )
            let resampled = CandleHygieneEngine.resample15MTo30M(
                m15Candles: m15Res.candles,
                serverNowEpochSeconds: m15ServerNow
            )
            if !resampled.isEmpty {
                let result = OHLCVFetchResult(
                    candles: resampled,
                    providerName: "Yahoo Finance (15m→30m)",
                    latencyMs: m15Res.latencyMs,
                    serverDateEpochSeconds: m15Res.serverDateEpochSeconds,
                    verifiedClockSkewSeconds: m15Res.verifiedClockSkewSeconds
                )
                return (result, m15ServerNow)
            }
        }
        throw lastErr
    }

    internal static func usCashSessionBounds(forEpoch epochSec: TimeInterval) -> (open: TimeInterval, close: TimeInterval)? {
        let nyCal = MarketHolidayCalendar.newYorkCalendar
        let date = Date(timeIntervalSince1970: epochSec)
        let comps = nyCal.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else { return nil }
        let hol = MarketHolidayCalendar.nyseHoliday(year: y, month: m, day: d)
        let closeHour = (hol?.kind == .earlyClose1300ET) ? 13 : 16

        var openComps = DateComponents()
        openComps.year = y
        openComps.month = m
        openComps.day = d
        openComps.hour = 9
        openComps.minute = 30
        openComps.second = 0
        openComps.timeZone = nyCal.timeZone

        var closeComps = DateComponents()
        closeComps.year = y
        closeComps.month = m
        closeComps.day = d
        closeComps.hour = closeHour
        closeComps.minute = 0
        closeComps.second = 0
        closeComps.timeZone = nyCal.timeZone

        guard let openDate = nyCal.date(from: openComps),
              let closeDate = nyCal.date(from: closeComps),
              closeDate > openDate
        else { return nil }
        return (openDate.timeIntervalSince1970, closeDate.timeIntervalSince1970)
    }

    internal static func usCashSessionCloseEpoch(forBarOpenEpoch openSec: TimeInterval) -> TimeInterval? {
        usCashSessionBounds(forEpoch: openSec)?.close
    }

    public static func parseYahooChartJSON(
        data: Data,
        timeframe: Timeframe,
        marketClass: MarketClass,
        serverNowEpochSeconds: TimeInterval,
        yahooSymbol: String? = nil,
        isCashEquityETF: Bool = false
    ) throws -> [Candle] {
        struct YahooRoot: Decodable {
            struct Chart: Decodable {
                struct Result: Decodable {
                    struct Meta: Decodable {
                        struct TradingPeriod: Decodable {
                            let timezone: String?
                            let start: TimeInterval?
                            let end: TimeInterval?
                            let gmtoffset: Int?
                        }
                        struct CurrentTradingPeriod: Decodable {
                            let pre: TradingPeriod?
                            let regular: TradingPeriod?
                            let post: TradingPeriod?
                        }
                        let symbol: String?
                        let instrumentType: String?
                        let exchangeTimezoneName: String?
                        let currentTradingPeriod: CurrentTradingPeriod?
                    }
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
                    let meta: Meta?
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
        else {
            throw NetworkAdapterError.decodingFailed("Yahoo chart missing OHLC arrays")
        }

        let meta = first.meta
        let resolvedSym = (meta?.symbol ?? yahooSymbol ?? "").uppercased()
        let instrumentType = meta?.instrumentType?.uppercased()
        let isFutures = (instrumentType == "FUTURE") || resolvedSym.hasSuffix("=F")
        let isFX = (instrumentType == "CURRENCY") || resolvedSym.hasSuffix("=X") || marketClass == .forex
        let isCrypto = (instrumentType == "CRYPTOCURRENCY") || marketClass == .crypto
        let isNYTimezone = (meta?.exchangeTimezoneName == nil || meta?.exchangeTimezoneName == "America/New_York")
        let isUSCashSession: Bool = !isFutures && !isFX && !isCrypto && (
            marketClass == .stocks
            || isCashEquityETF
            || instrumentType == "EQUITY"
            || instrumentType == "ETF"
            || resolvedSym == "SPY"
            || resolvedSym == "QQQ"
            || (resolvedSym.hasPrefix("^") && isNYTimezone)
            || (marketClass == .indices && meta?.exchangeTimezoneName == "America/New_York")
        )
        // Gate cash-RTH regularPeriod clamping strictly on US cash sessions (never clamp Futures/FX/Crypto)
        let regularPeriod: (start: TimeInterval, end: TimeInterval)? = {
            guard isUSCashSession,
                  let reg = meta?.currentTradingPeriod?.regular,
                  let start = reg.start, let end = reg.end,
                  start.isFinite, end.isFinite, end > start
            else { return nil }
            return (start, end)
        }()

        let volumes = quote.volume
        let count = min(timestamps.count, opens.count, highs.count, lows.count, closes.count)
        let step = timeframe.seconds
        var rawEntries: [(openSec: TimeInterval, o: Double, h: Double, l: Double, c: Double, vol: Double?)] = []
        rawEntries.reserveCapacity(count)

        for i in 0..<count {
            guard let o = opens[i], let h = highs[i], let l = lows[i], let c = closes[i],
                  o.isFinite, h.isFinite, l.isFinite, c.isFinite,
                  o > 0, h > 0, l > 0, c > 0,
                  h >= max(o, c), l <= min(o, c)
            else {
                continue
            }
            let openSec = timestamps[i]
            guard openSec.isFinite, openSec > 0 else { continue }
            let rawVol: Double? = (volumes != nil && i < volumes!.count) ? volumes![i] : nil
            let validVol: Double? = rawVol.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let cleanVol: Double? = marketClass.isOTCVolumeUnavailable ? nil : validVol
            rawEntries.append((openSec, o, h, l, c, cleanVol))
        }

        rawEntries.sort { $0.openSec < $1.openSec }

        // Strip Yahoo's unaligned / duplicate trailing live-quote tick before applying the forming-bar filter
        // so 30m SPY/QQQ series drop strictly 1 forming bar (not 2).
        if timeframe != .d1 && rawEntries.count >= 2 {
            while rawEntries.count >= 2 {
                let last = rawEntries[rawEntries.count - 1]
                let prev = rawEntries[rawEntries.count - 2]
                let lastBucket = floor(last.openSec / step)
                let prevBucket = floor(prev.openSec / step)
                let isSameBucketDuplicate = (lastBucket == prevBucket)
                let isUnalignedTrailingQuote = ((last.openSec - prev.openSec) < step) && ((last.openSec + step) > serverNowEpochSeconds)
                if isSameBucketDuplicate || isUnalignedTrailingQuote {
                    rawEntries.removeLast()
                } else {
                    break
                }
            }
        }

        var out: [Candle] = []
        out.reserveCapacity(rawEntries.count)
        for item in rawEntries {
            let openSec: TimeInterval
            let closeSec: TimeInterval
            if timeframe == .d1 {
                if isUSCashSession {
                    // Normalize normal 09:30 ET, intraday live, AND post-close regularMarketTime (16:00:00/16:00:01 ET
                    // or 13:00:00 ET early-close) timestamps to the trading day's exact (rthOpen, rthClose).
                    if let reg = regularPeriod,
                       item.openSec >= reg.start && item.openSec <= reg.end + 600 {
                        openSec = reg.start
                        closeSec = reg.end
                    } else if let bounds = Self.usCashSessionBounds(forEpoch: item.openSec) {
                        if item.openSec >= bounds.open && item.openSec <= bounds.close + 600 {
                            openSec = bounds.open
                            closeSec = bounds.close
                        } else if bounds.close > item.openSec {
                            openSec = item.openSec
                            closeSec = bounds.close
                        } else {
                            openSec = item.openSec
                            closeSec = item.openSec + step
                        }
                    } else {
                        openSec = item.openSec
                        closeSec = item.openSec + step
                    }
                } else {
                    openSec = item.openSec
                    closeSec = item.openSec + step
                }
            } else if timeframe == .h1 {
                openSec = item.openSec
                if isUSCashSession {
                    if let reg = regularPeriod, item.openSec >= reg.start && item.openSec < reg.end {
                        closeSec = min(item.openSec + step, reg.end)
                    } else if let rthClose = Self.usCashSessionCloseEpoch(forBarOpenEpoch: item.openSec),
                              item.openSec < rthClose && (item.openSec + step) > rthClose {
                        closeSec = rthClose
                    } else {
                        closeSec = item.openSec + step
                    }
                } else {
                    closeSec = item.openSec + step
                }
            } else {
                openSec = item.openSec
                closeSec = item.openSec + step
            }

            let candle = Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: closeSec,
                open: item.o, high: item.h, low: item.l, close: item.c,
                volume: item.vol,
                isClosed: closeSec <= serverNowEpochSeconds
            )
            if timeframe == .d1, let last = out.last, last.openTimeEpochSeconds == openSec {
                out[out.count - 1] = candle
            } else {
                out.append(candle)
            }
        }
        return out
    }

    private func fetchBiquoteOHLC(asset: AssetDescriptor, timeframe: Timeframe, limit: Int = 200) async throws -> OHLCVFetchResult {
        guard let sym = asset.biquoteSymbol else {
            throw NetworkAdapterError.invalidURL("Missing biquote symbol")
        }
        let clampedLimit = min(max(limit, 1), 500)
        let urlStr = "https://biquote.io/api/\(sym)/ohlc?interval=\(timeframe.rawValue)&limit=\(clampedLimit)"
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        let rawFallbackSkew = await http.estimatedClockSkewSeconds()
        let safeFallbackSkew = rawFallbackSkew.isFinite ? rawFallbackSkew : 0.0
        let serverNow = res.effectiveServerNowEpochSeconds(
            localNowEpochSeconds: nowProvider().timeIntervalSince1970,
            fallbackSkewSeconds: safeFallbackSkew
        )
        struct BiquoteOHLCRoot: Decodable {
            struct Bar: Decodable {
                let openTime: String
                let open: Double
                let high: Double
                let low: Double
                let close: Double
                let volume: Double?
                let isOpen: Bool?
            }
            let bars: [Bar]
        }

        let decoded = try JSONDecoder().decode(BiquoteOHLCRoot.self, from: res.data)

        var out: [Candle] = []
        for b in decoded.bars {
            guard let date = TradFiISO8601ParserPool.shared.parse(b.openTime),
                  b.open.isFinite, b.high.isFinite, b.low.isFinite, b.close.isFinite,
                  b.open > 0, b.high > 0, b.low > 0, b.close > 0,
                  b.high >= max(b.open, b.close), b.low <= min(b.open, b.close)
            else { continue }
            let openSec = date.timeIntervalSince1970
            let closeSec = openSec + timeframe.seconds
            let isClosed = (b.isOpen != true) && (closeSec <= serverNow)
            let validVol: Double? = b.volume.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
            let vol: Double? = asset.marketClass.isOTCVolumeUnavailable ? nil : validVol
            out.append(Candle(
                openTimeEpochSeconds: openSec,
                closeTimeEpochSeconds: closeSec,
                open: b.open, high: b.high, low: b.low, close: b.close,
                volume: vol,
                isClosed: isClosed
            ))
        }
        return OHLCVFetchResult(
            candles: out.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds },
            providerName: "biquote.io",
            latencyMs: res.latencyMs,
            serverDateEpochSeconds: res.serverDate?.timeIntervalSince1970,
            verifiedClockSkewSeconds: res.verifiedClockSkewSeconds
        )
    }
}
