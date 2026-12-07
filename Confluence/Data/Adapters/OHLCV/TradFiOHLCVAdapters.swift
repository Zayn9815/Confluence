import Foundation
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
    private var unsupportedSymbols: Set<String> = []

    func isUnsupported(_ symbol: String) -> Bool {
        unsupportedSymbols.contains(symbol.uppercased())
    }

    func markUnsupported(_ symbol: String) {
        unsupportedSymbols.insert(symbol.uppercased())
    }
}

public struct TradFiOHLCVRouter: Sendable {
    private let http: any HTTPTransport
    private let biquoteCache = BiquoteAvailabilityCache()

    public init(http: any HTTPTransport) {
        self.http = http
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
        let hasBiquoteSymbol = (asset.biquoteSymbol != nil)
        let order: [TradFiProviderPreference]
        if !hasBiquoteSymbol || endTimeEpochSeconds != nil {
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
        var firstFailedProvider: String?

        for provider in order {
            do {
                switch provider {
                case .auto:
                    continue

                case .biquote:
                    guard let bqSym = asset.biquoteSymbol else { continue }
                    if await biquoteCache.isUnsupported(bqSym) {
                        continue
                    }
                    do {
                        let res = try await fetchBiquoteOHLC(asset: asset, timeframe: timeframe, limit: limit)
                        if res.candles.isEmpty {
                            await biquoteCache.markUnsupported(bqSym)
                            throw NetworkAdapterError.decodingFailed("biquote.io returned 0 bars for \(bqSym)")
                        }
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
                            didFallback: fellBack
                        )
                    } catch NetworkAdapterError.httpStatus(let code, _) where code == 404 {
                        await biquoteCache.markUnsupported(bqSym)
                        throw NetworkAdapterError.httpStatus(404, "biquote.io unsupported symbol \(bqSym)")
                    }

                case .yahooFinance:
                    let res = try await fetchYahooFinance(asset: asset, timeframe: timeframe, endTimeEpochSeconds: endTimeEpochSeconds)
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
                        didFallback: fellBack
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
                if firstFailedProvider == nil {
                    firstFailedProvider = provider.shortLabel
                }
                let reason = "\(provider.shortLabel): \(error.localizedDescription)"
                errors.append(reason)
                onLog?("WARN", "Feed", "\(asset.symbol) \(timeframe.displayLabel) \(reason)")
            }
        }

        throw NetworkAdapterError.allProvidersFailed(errors)
    }

    private func fetchYahooFinance(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> OHLCVFetchResult {
        guard let rawSym = asset.yahooSymbol,
              let encoded = rawSym.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed)
        else {
            throw NetworkAdapterError.invalidURL("Missing Yahoo symbol for \(asset.symbol)")
        }

        // Yahoo has no native 4h interval; fetch 1h over 60d and causally resample to UTC 4h.
        // For 30m, try native 30m first; if empty/failed, automatically fetch 15m and resample via CandleHygieneEngine.resample15MTo30M.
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
        var lastErr: Error = NetworkAdapterError.httpStatus(0, "Yahoo failed")

        for host in hosts {
            let querySuffix: String
            if let endSec = endTimeEpochSeconds {
                let p2 = Int64(endSec)
                let p1 = max(0, Int64(endSec - windowSeconds))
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
                let res = try await http.send(req, maxRetries: 1)
                let serverNow = (res.serverDate ?? Date()).timeIntervalSince1970
                let candles = try Self.parseYahooChartJSON(
                    data: res.data,
                    timeframe: needs4HResample ? .h1 : timeframe,
                    marketClass: asset.marketClass,
                    serverNowEpochSeconds: serverNow,
                    symbol: asset.yahooSymbol
                )
                let finalBars = needs4HResample
                    ? CandleHygieneEngine.resample1HTo4H(hourlyCandles: candles, serverNowEpochSeconds: serverNow)
                    : candles
                guard !finalBars.isEmpty else {
                    throw NetworkAdapterError.decodingFailed("Yahoo Finance returned 0 valid candles")
                }
                return OHLCVFetchResult(
                    candles: finalBars,
                    providerName: "Yahoo Finance",
                    latencyMs: res.latencyMs,
                    serverDateEpochSeconds: serverNow
                )
            } catch is CancellationError {
                throw CancellationError()
            } catch let urlErr as URLError where urlErr.code == .cancelled {
                throw urlErr
            } catch {
                if NetworkReachabilityMonitor.isOfflineError(error) {
                    throw error
                }
                lastErr = error
            }
        }

        // Automatic 15m -> 30m causal resampling fallback when Yahoo native 30m fails or returns empty
        if timeframe == .m30 {
            let m15Res = try await fetchYahooFinance(asset: asset, timeframe: .m15, endTimeEpochSeconds: endTimeEpochSeconds)
            let serverNow = m15Res.serverDateEpochSeconds ?? Date().timeIntervalSince1970
            let resampled = CandleHygieneEngine.resample15MTo30M(
                m15Candles: m15Res.candles,
                serverNowEpochSeconds: serverNow
            )
            if !resampled.isEmpty {
                return OHLCVFetchResult(
                    candles: resampled,
                    providerName: "Yahoo Finance (15m→30m)",
                    latencyMs: m15Res.latencyMs,
                    serverDateEpochSeconds: serverNow
                )
            }
        }
        throw lastErr
    }

    public static func parseYahooChartJSON(
        data: Data,
        timeframe: Timeframe,
        marketClass: MarketClass,
        serverNowEpochSeconds: TimeInterval,
        symbol: String? = nil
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
        else {
            throw NetworkAdapterError.decodingFailed("Yahoo chart missing OHLC arrays")
        }

        let volumes = quote.volume
        let count = min(timestamps.count, opens.count, highs.count, lows.count, closes.count)
        let step = timeframe.seconds
        var rawEntries: [(openSec: TimeInterval, o: Double, h: Double, l: Double, c: Double, vol: Double?)] = []
        rawEntries.reserveCapacity(count)

        for i in 0..<count {
            guard let o = opens[i], let h = highs[i], let l = lows[i], let c = closes[i],
                  o.isFinite, h.isFinite, l.isFinite, c.isFinite,
                  o > 0, h > 0, l > 0, c > 0, h >= l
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
            let closeSec: TimeInterval
            if timeframe == .d1 {
                closeSec = Self.yahooDailyCloseEpochSeconds(
                    openSec: item.openSec,
                    marketClass: marketClass,
                    symbol: symbol
                )
            } else {
                closeSec = item.openSec + step
            }
            out.append(Candle(
                openTimeEpochSeconds: item.openSec,
                closeTimeEpochSeconds: closeSec,
                open: item.o, high: item.h, low: item.l, close: item.c,
                volume: item.vol,
                isClosed: closeSec <= serverNowEpochSeconds
            ))
        }
        return out
    }

    /// Computes the true closing timestamp for Yahoo daily (`1D`) bars.
    /// For US stocks and US index ETFs (`SPY`, `QQQ`, etc.), Yahoo stamps daily bars at `09:30 ET`;
    /// adding `+86400s` would wrongly hold a completed session open until next morning `09:30 ET`.
    /// Instead, close at `16:00 ET` on regular NYSE sessions or `13:00 ET` on NYSE early-close holidays.
    public static func yahooDailyCloseEpochSeconds(
        openSec: TimeInterval,
        marketClass: MarketClass,
        symbol: String?
    ) -> TimeInterval {
        let upperSym = symbol?.uppercased() ?? ""
        let isUSEquityIndexETF = (marketClass == .indices) && (
            upperSym.isEmpty ||
            upperSym == "SPY" || upperSym == "QQQ" ||
            upperSym == "US500" || upperSym == "NAS100" ||
            upperSym == "^GSPC" || upperSym == "^NDX"
        )
        guard marketClass == .stocks || isUSEquityIndexETF else {
            return openSec + Timeframe.d1.seconds
        }
        let nyCal = MarketHolidayCalendar.newYorkCalendar
        let openDate = Date(timeIntervalSince1970: openSec)
        let comps = nyCal.dateComponents([.year, .month, .day], from: openDate)
        guard let year = comps.year, let month = comps.month, let day = comps.day else {
            return openSec + Timeframe.d1.seconds
        }
        let isEarlyClose = MarketHolidayCalendar.nyseHoliday(year: year, month: month, day: day)?.kind == .earlyClose1300ET
        var closeComps = DateComponents()
        closeComps.year = year
        closeComps.month = month
        closeComps.day = day
        closeComps.hour = isEarlyClose ? 13 : 16
        closeComps.minute = 0
        closeComps.second = 0
        if let closeDate = nyCal.date(from: closeComps) {
            let closeEpoch = closeDate.timeIntervalSince1970
            if closeEpoch > openSec {
                return closeEpoch
            }
        }
        return openSec + Timeframe.d1.seconds
    }

    private func fetchBiquoteOHLC(asset: AssetDescriptor, timeframe: Timeframe, limit: Int = 200) async throws -> OHLCVFetchResult {
        guard let sym = asset.biquoteSymbol else {
            throw NetworkAdapterError.invalidURL("Missing biquote symbol")
        }
        let clampedLimit = min(max(limit, 1), 500)
        let urlStr = "https://biquote.io/api/\(sym)/ohlc?interval=\(timeframe.rawValue)&limit=\(clampedLimit)"
        guard let url = URL(string: urlStr) else { throw NetworkAdapterError.invalidURL(urlStr) }

        let res = try await http.send(URLRequest(url: url), maxRetries: 1)
        let serverNow = (res.serverDate ?? Date()).timeIntervalSince1970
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
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let isoPlain = ISO8601DateFormatter()

        var out: [Candle] = []
        for b in decoded.bars {
            guard let date = iso.date(from: b.openTime) ?? isoPlain.date(from: b.openTime),
                  b.open.isFinite, b.high.isFinite, b.low.isFinite, b.close.isFinite,
                  b.open > 0, b.high > 0, b.low > 0, b.close > 0, b.high >= b.low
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
            serverDateEpochSeconds: serverNow
        )
    }
}
