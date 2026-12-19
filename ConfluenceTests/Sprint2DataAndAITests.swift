import Foundation
import os
import Security
import XCTest
@testable import Confluence
import SignalEngine

// MARK: - Deterministic Mock Helpers (Swift 6 Strict Concurrency Clean)

private actor Sprint2MockHTTPTransport: HTTPTransport {
    private let responder: @Sendable (URLRequest) async throws -> HTTPResponseData
    private let skewSeconds: TimeInterval
    private(set) var recordedRequests: [URLRequest] = []

    init(
        skewSeconds: TimeInterval = 0.0,
        responder: @escaping @Sendable (URLRequest) async throws -> HTTPResponseData
    ) {
        self.skewSeconds = skewSeconds
        self.responder = responder
    }

    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
        recordedRequests.append(request)
        return try await responder(request)
    }

    func estimatedClockSkewSeconds() async -> TimeInterval {
        skewSeconds
    }

    func requestCount() -> Int {
        recordedRequests.count
    }

    func requestURLStrings() -> [String] {
        recordedRequests.compactMap { $0.url?.absoluteString }
    }
}

private final class Sprint2MutableClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<Date>

    init(_ initial: Date) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: Date {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }

    func advance(by seconds: TimeInterval) {
        lock.withLock { $0 = $0.addingTimeInterval(seconds) }
    }
}

private struct MockURLProtocolState: Sendable {
    var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    var requestCount: Int = 0
}

private final class Sprint2MockURLProtocol: URLProtocol {
    private static let stateLock = OSAllocatedUnfairLock<MockURLProtocolState>(initialState: MockURLProtocolState())

    static func configure(
        handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
    ) {
        stateLock.withLock { state in
            state.handler = handler
            state.requestCount = 0
        }
    }

    static func recordedRequestCount() -> Int {
        stateLock.withLock { $0.requestCount }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let handler = Self.stateLock.withLock { state -> (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))? in
            state.requestCount += 1
            return state.handler
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

// MARK: - Sprint 2 Track 2D Test Suite

final class Sprint2DataAndAITests: XCTestCase {

    private func makeTestSignal() -> TradeSignal {
        TradeSignal(
            id: "sig-s2-1",
            fingerprint: "fp-s2-1",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .highConviction,
            confidencePercent: 83,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: 1_776_175_200,
            barCloseEpochSeconds: 1_776_175_200,
            levels: TradeLevels(
                entryLow: 59_900,
                entryHigh: 60_100,
                entryMid: 60_000,
                stopLoss: 59_000,
                tp1: 62_000,
                tp2: 64_000,
                riskPercent: 1.67,
                reward1Percent: 3.33,
                reward2Percent: 6.67,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 4.0,
                isTP2Enabled: true
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: PsychologyReport(
                signalCategory: .strongSignal,
                proDirection: .long,
                retailCrowdDirection: .short,
                provenanceBadge: "Price Action Only",
                whatHappened: "Sweep reclaimed.",
                beginnerPsychology: "Sellers trapped.",
                proPsychology: "Absorption confirmed.",
                behavioralBadges: [],
                evidence: []
            ),
            dataProvider: "Binance Vision"
        )
    }

    private func makeNYEpoch(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> TimeInterval {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        comps.timeZone = MarketHolidayCalendar.newYorkCalendar.timeZone
        return MarketHolidayCalendar.newYorkCalendar.date(from: comps)!.timeIntervalSince1970
    }

    private func makeUTCEpoch(year: Int, month: Int, day: Int, hour: Int, minute: Int = 0) -> TimeInterval {
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        comps.timeZone = TimeZone(secondsFromGMT: 0)
        return MarketHolidayCalendar.utcCalendar.date(from: comps)!.timeIntervalSince1970
    }

    // MARK: - 1. TradFi OHLCV Adapters (Yahoo Regular Close, .m30 429 & Clock Skew Reuse, Biquote TTL)

    func testYahooDailyAndFinal1HCloseTimestampsForNormalEarlyCloseFuturesAndCashIndex() throws {
        // A. Normal Tuesday US Equity (AAPL, Oct 14, 2025 EDT): 09:30 ET open -> exact 16:00 ET close
        let openTue = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 9, minute: 30)
        let closeTue = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 16, minute: 0)
        let serverNowAfterClose = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 16, minute: 5)

        let aaplDailyJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "AAPL",
                  "instrumentType": "EQUITY",
                  "exchangeTimezoneName": "America/New_York",
                  "currentTradingPeriod": {
                    "regular": { "start": \(Int64(openTue)), "end": \(Int64(closeTue)) }
                  }
                },
                "timestamp": [\(Int64(openTue))],
                "indicators": {
                  "quote": [
                    { "open": [220.0], "high": [225.0], "low": [219.0], "close": [224.0], "volume": [50000000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let aaplDaily = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: aaplDailyJSON,
            timeframe: .d1,
            marketClass: .stocks,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "AAPL"
        )
        XCTAssertEqual(aaplDaily.count, 1)
        XCTAssertEqual(aaplDaily[0].closeTimeEpochSeconds, closeTue, accuracy: 1.0)
        XCTAssertTrue(aaplDaily[0].isClosed, "AAPL 1D bar must be closed immediately at 16:05 ET (no 17.5h delay)")

        // B. NYSE Early Close (Black Friday, Nov 28, 2025 EST): SPY 1D and 12:30 ET 1H bar close at 13:00 ET
        let openBF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 9, minute: 30)
        let bar1230BF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 12, minute: 30)
        let close1300BF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 13, minute: 0)
        let serverNowBF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 13, minute: 5)

        let spyEarly1HJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": { "symbol": "SPY", "instrumentType": "ETF", "exchangeTimezoneName": "America/New_York" },
                "timestamp": [\(Int64(openBF)), \(Int64(bar1230BF))],
                "indicators": {
                  "quote": [
                    { "open": [590.0, 592.0], "high": [593.0, 594.0], "low": [589.5, 591.5], "close": [592.0, 593.5], "volume": [1000000, 900000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let spyEarly1H = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: spyEarly1HJSON,
            timeframe: .h1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowBF,
            yahooSymbol: "SPY",
            isCashEquityETF: true
        )
        XCTAssertEqual(spyEarly1H.count, 2)
        XCTAssertEqual(spyEarly1H[0].closeTimeEpochSeconds, openBF + 3_600, accuracy: 1.0)
        XCTAssertEqual(spyEarly1H[1].closeTimeEpochSeconds, close1300BF, accuracy: 1.0)
        XCTAssertTrue(spyEarly1H[1].isClosed, "Final early-close 1H bar must stamp 13:00 ET and close immediately")

        // C. CME Futures (ES=F) must NOT be clamped to 16:00 ET cash RTH close
        let futuresJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": { "symbol": "ES=F", "instrumentType": "FUTURE", "exchangeTimezoneName": "America/New_York" },
                "timestamp": [\(Int64(openTue))],
                "indicators": {
                  "quote": [
                    { "open": [5800.0], "high": [5830.0], "low": [5790.0], "close": [5820.0], "volume": [1200000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let esBars = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: futuresJSON,
            timeframe: .d1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "ES=F"
        )
        XCTAssertEqual(esBars.count, 1)
        XCTAssertEqual(esBars[0].closeTimeEpochSeconds, openTue + 86_400, accuracy: 1.0)

        // D. Cash index (^GSPC) still gets exact 16:00 ET RTH close if passed directly
        let spxCashJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": { "symbol": "^GSPC", "instrumentType": "INDEX", "exchangeTimezoneName": "America/New_York" },
                "timestamp": [\(Int64(openTue))],
                "indicators": {
                  "quote": [
                    { "open": [5800.0], "high": [5830.0], "low": [5790.0], "close": [5820.0], "volume": [1200000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!
        let spxCash = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: spxCashJSON,
            timeframe: .d1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "^GSPC"
        )
        XCTAssertEqual(spxCash[0].closeTimeEpochSeconds, closeTue, accuracy: 1.0)
        XCTAssertTrue(spxCash[0].isClosed)
    }

    func testYahooM30Curbs429AmplificationAndReusesExactM15ServerNowWithNaNSkewGuard() async throws {
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))

        // Part 1: HTTP 429 on 30m must break immediately — zero query2 call, zero 15m resample call
        let rateLimitTransport = Sprint2MockHTTPTransport { _ in
            throw NetworkAdapterError.rateLimited(retryAfterSeconds: 60)
        }
        let rlRouter = TradFiOHLCVRouter(http: rateLimitTransport)
        do {
            _ = try await rlRouter.fetchCandles(asset: spy, timeframe: .m30, preference: .yahooFinance)
            XCTFail("Expected rate-limit failure")
        } catch {
            let urls = await rateLimitTransport.requestURLStrings()
            XCTAssertEqual(urls.count, 1, "HTTP 429 on Yahoo .m30 must NOT amplify to query2 or .m15 resample")
            XCTAssertTrue(urls[0].contains("interval=30m"))
        }

        // Part 2: Non-429 30m error falls back to 15m, guards NaN estimatedClockSkewSeconds, and reuses exact m15 serverNow
        let fixedNow: TimeInterval = 1_760_020_200 // 30m boundary aligned + 30m
        let clock = Sprint2MutableClock(Date(timeIntervalSince1970: fixedNow))
        let latestClosed30m = floor(fixedNow / 1_800.0) * 1_800.0
        let t0 = Int64(latestClosed30m - 3_600)
        let t1 = Int64(latestClosed30m - 2_700)
        let t2 = Int64(latestClosed30m - 1_800)
        let t3 = Int64(latestClosed30m - 900)
        let m15JSON = """
        {
          "chart": {
            "result": [
              {
                "timestamp": [\(t0), \(t1), \(t2), \(t3)],
                "indicators": {
                  "quote": [
                    {
                      "open": [550.0, 551.0, 552.0, 553.0],
                      "high": [551.5, 552.5, 553.5, 554.5],
                      "low": [549.5, 550.5, 551.5, 552.5],
                      "close": [551.0, 552.0, 553.0, 554.0],
                      "volume": [1000, 1000, 1000, 1000]
                    }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let nanSkewTransport = Sprint2MockHTTPTransport(skewSeconds: .nan) { req in
            let urlStr = req.url?.absoluteString ?? ""
            if urlStr.contains("interval=30m") {
                throw NetworkAdapterError.httpStatus(500, "30m empty")
            }
            return HTTPResponseData(
                data: m15JSON,
                statusCode: 200,
                headers: [:],
                serverDate: Date(timeIntervalSince1970: fixedNow),
                latencyMs: 20.0,
                verifiedClockSkewSeconds: nil
            )
        }
        let router = TradFiOHLCVRouter(http: nanSkewTransport, nowProvider: { clock.now })
        let res = try await router.fetchCandles(asset: spy, timeframe: .m30, preference: .yahooFinance)
        XCTAssertEqual(res.providerName, "Yahoo Finance (15m→30m)")
        XCTAssertEqual(res.candles.count, 2, "NaN clock skew must be guarded to 0.0 and reuse exact m15 serverNow")
    }

    func testBiquoteAvailabilityCachePerTimeframeTTLAndExplicitPreferenceBypass() async throws {
        let eur = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let baseNow = Date(timeIntervalSince1970: 1_760_020_000)
        let clock = Sprint2MutableClock(baseNow)

        let validBiquoteBar = """
        {"bars":[{"openTime":"2025-10-09T12:00:00Z","open":1.0800,"high":1.0850,"low":1.0790,"close":1.0840,"isOpen":false}]}
        """.data(using: .utf8)!
        let emptyBiquote = #"{"bars":[]}"#.data(using: .utf8)!
        let validYahoo = """
        {"chart":{"result":[{"timestamp":[1760011200],"indicators":{"quote":[{"open":[1.08],"high":[1.085],"low":[1.079],"close":[1.084],"volume":[0]}]}}]}}
        """.data(using: .utf8)!

        let modeLock = OSAllocatedUnfairLock<Bool>(initialState: false)
        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("biquote.io") {
                if url.contains("interval=30m") {
                    if modeLock.withLock({ $0 }) {
                        return HTTPResponseData(data: validBiquoteBar, statusCode: 200, headers: [:], serverDate: clock.now, latencyMs: 10)
                    }
                    throw NetworkAdapterError.httpStatus(404, "Not supported")
                }
                if url.contains("interval=15m") {
                    let allow = modeLock.withLock { $0 }
                    return HTTPResponseData(data: allow ? validBiquoteBar : emptyBiquote, statusCode: 200, headers: [:], serverDate: clock.now, latencyMs: 10)
                }
                return HTTPResponseData(data: validBiquoteBar, statusCode: 200, headers: [:], serverDate: clock.now, latencyMs: 10)
            }
            return HTTPResponseData(data: validYahoo, statusCode: 200, headers: [:], serverDate: clock.now, latencyMs: 10)
        }

        let router = TradFiOHLCVRouter(http: transport, nowProvider: { clock.now })

        // 1. 404 on EURUSD|30m marks 30m unsupported for 24h, falls back to Yahoo
        let r30 = try await router.fetchCandles(asset: eur, timeframe: .m30, preference: .auto)
        XCTAssertEqual(r30.providerName, "Yahoo Finance")

        // 2. EURUSD|1h MUST NOT be blacklisted by EURUSD|30m 404!
        let r1h = try await router.fetchCandles(asset: eur, timeframe: .h1, preference: .auto)
        XCTAssertEqual(r1h.providerName, "biquote.io")

        // 3. Explicit preference == .biquote MUST bypass the 24h negative cache on 30m
        modeLock.withLock { $0 = true }
        let r30Explicit = try await router.fetchCandles(asset: eur, timeframe: .m30, preference: .biquote)
        XCTAssertEqual(r30Explicit.providerName, "biquote.io")

        // 4. Empty 200 on EURUSD|15m caches for 15m only -> recovers after advancing 16m
        modeLock.withLock { $0 = false }
        let r15Fallback = try await router.fetchCandles(asset: eur, timeframe: .m15, preference: .auto)
        XCTAssertEqual(r15Fallback.providerName, "Yahoo Finance")

        modeLock.withLock { $0 = true }
        // Still inside 15m TTL -> skips biquote
        let r15StillCached = try await router.fetchCandles(asset: eur, timeframe: .m15, preference: .auto)
        XCTAssertEqual(r15StillCached.providerName, "Yahoo Finance")

        // Advance 16m past 15m empty-payload TTL -> biquote retried and succeeds!
        clock.advance(by: 16 * 60)
        let r15Recovered = try await router.fetchCandles(asset: eur, timeframe: .m15, preference: .auto)
        XCTAssertEqual(r15Recovered.providerName, "biquote.io")
    }

    // MARK: - 2. Crypto OHLCV Adapters (OKX /history-candles & Kraken didFallback)

    func testOKXDeepPagingUsesHistoryCandlesAndKrakenDoesNotSetFalseDidFallback() async throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let now: TimeInterval = 1_760_020_000
        let okxBody = """
        {"code":"0","data":[["1760011200000","60000","60500","59800","60400","120.5","0","0","1"]]}
        """.data(using: .utf8)!
        let krakenBody = """
        {"error":[],"result":{"XXBTZUSD":[[1760011200,"60000","60500","59800","60400","60200","120.5",40]],"last":1760011200}}
        """.data(using: .utf8)!
        let binanceBody = """
        [[1760011200000,"60000","60500","59800","60400","120.5",1760014799999]]
        """.data(using: .utf8)!

        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("okx.com") {
                return HTTPResponseData(data: okxBody, statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: now), latencyMs: 12)
            }
            if url.contains("kraken.com") {
                return HTTPResponseData(data: krakenBody, statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: now), latencyMs: 12)
            }
            return HTTPResponseData(data: binanceBody, statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: now), latencyMs: 12)
        }
        let router = CryptoOHLCVRouter(http: transport)

        // 1. OKX deep paging (endTimeEpochSeconds != nil) MUST hit /history-candles with limit <= 100
        let pagedOKX = try await router.fetchCandles(
            asset: btc, timeframe: .d1, limit: 250, endTimeEpochSeconds: now - 10 * 86_400, primary: .okx
        )
        XCTAssertEqual(pagedOKX.providerName, "OKX")
        XCTAssertFalse(pagedOKX.didFallback)

        // 2. OKX recent (endTimeEpochSeconds == nil) hits /candles
        _ = try await router.fetchCandles(asset: btc, timeframe: .d1, limit: 200, endTimeEpochSeconds: nil, primary: .okx)

        let urls = await transport.requestURLStrings()
        XCTAssertTrue(urls[0].contains("/api/v5/market/history-candles"))
        XCTAssertTrue(urls[0].contains("limit=100"))
        XCTAssertTrue(urls[0].contains("bar=1Dutc"))
        XCTAssertTrue(urls[1].contains("/api/v5/market/candles?"))

        // 3. Kraken primary (no paging) -> didFallback == false
        let krakenPrimary = try await router.fetchCandles(asset: btc, timeframe: .h1, primary: .kraken)
        XCTAssertEqual(krakenPrimary.providerName, "Kraken")
        XCTAssertFalse(krakenPrimary.didFallback)

        // 4. Kraken primary WITH endTimeEpochSeconds skips Kraken cleanly -> Binance Vision succeeds with didFallback == false!
        let krakenPaged = try await router.fetchCandles(
            asset: btc, timeframe: .h1, endTimeEpochSeconds: now - 86_400, primary: .kraken
        )
        XCTAssertEqual(krakenPaged.providerName, "Binance Vision")
        XCTAssertFalse(krakenPaged.didFallback, "Skipping unsupported Kraken paging must NOT mark Binance Vision as a failure fallback")
    }

    // MARK: - 3. Positioning Adapters (OKX Partial Degradation & CFTC Dynamic Codes + Holiday Boundary)

    func testOKXPositioningDegradesPartialEndpointFailureGracefullyAndPreserves1Dutc() async throws {
        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("open-interest-history") {
                throw NetworkAdapterError.rateLimited(retryAfterSeconds: 30)
            }
            if url.contains("funding-rate-history") {
                let body = #"{"code":"0","data":[{"fundingTime":"1760000000000","fundingRate":"0.00012","realizedRate":"0.00010"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            }
            if url.contains("funding-rate") {
                let body = #"{"code":"0","data":[{"fundingRate":"0.00015","nextFundingTime":"1760028800000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            }
            let oiBody = #"{"code":"0","data":[{"oiUsd":"4200000000"}]}"#
            return HTTPResponseData(data: Data(oiBody.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
        }

        let adapter = OKXPositioningAdapter(http: transport)
        let snap = try await adapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1D", forceRefresh: true)
        XCTAssertEqual(snap.currentFundingRate, 0.00015, accuracy: 1e-8)
        XCTAssertEqual(snap.liveOpenInterestUSD ?? 0, 4_200_000_000, accuracy: 1.0)
        XCTAssertEqual(snap.fundingHistory.count, 1)
        XCTAssertTrue(snap.openInterestHistory.isEmpty, "Failed OI history endpoint must degrade to empty instead of failing entire snapshot")

        let urls = await transport.requestURLStrings()
        XCTAssertTrue(urls.contains(where: { $0.contains("period=1Dutc") }), "OKX daily OI must strictly request period=1Dutc")
    }

    func testCFTCCOTDynamicCodesAndFriday2030UTCHolidayReleaseBoundary() async throws {
        // 1. Dynamic contract code derivation automatically includes BTC (133741), ETH (146021), and Gold (088691)
        let tracked = CFTCCOTAdapter.trackedContractCodes()
        XCTAssertTrue(tracked.disaggregated.contains("088691"))
        XCTAssertTrue(tracked.tff.contains("133741"))
        XCTAssertTrue(tracked.tff.contains("146021"))

        // 2. Veterans Day Friday (Nov 11, 2022) is recognized as a US Federal Holiday -> release deferred to Mon Nov 14 20:30 UTC
        XCTAssertTrue(CFTCCOTAdapter.isUSFederalOrMarketHoliday(year: 2022, month: 11, day: 11))
        let friVetEvening = Date(timeIntervalSince1970: makeUTCEpoch(year: 2022, month: 11, day: 11, hour: 21, minute: 0))
        let boundaryOnVetFri = CFTCCOTAdapter.latestReleaseBoundary(asOf: friVetEvening)
        let expectedPriorFri = Date(timeIntervalSince1970: makeUTCEpoch(year: 2022, month: 11, day: 4, hour: 20, minute: 30))
        XCTAssertEqual(boundaryOnVetFri.timeIntervalSince1970, expectedPriorFri.timeIntervalSince1970, accuracy: 1.0)

        let monAfterVet = Date(timeIntervalSince1970: makeUTCEpoch(year: 2022, month: 11, day: 14, hour: 21, minute: 0))
        let boundaryOnMon = CFTCCOTAdapter.latestReleaseBoundary(asOf: monAfterVet)
        let expectedMonRelease = Date(timeIntervalSince1970: makeUTCEpoch(year: 2022, month: 11, day: 14, hour: 20, minute: 30))
        XCTAssertEqual(boundaryOnMon.timeIntervalSince1970, expectedMonRelease.timeIntervalSince1970, accuracy: 1.0)

        // 3. Normal week: cached on Thu 18:00 UTC -> immediately refreshes on Fri 20:35 UTC (not 6 days later!)
        let thu = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 19, hour: 18, minute: 0))
        let friAfterRelease = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 20, hour: 20, minute: 35))
        let sat = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 21, hour: 12, minute: 0))
        let clock = Sprint2MutableClock(thu)

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_s2_cot_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let socrataTFF = """
        [
          {
            "cftc_contract_market_code": "146021",
            "market_and_exchange_names": "ETHER - CHICAGO MERCANTILE EXCHANGE",
            "report_date_as_yyyy_mm_dd": "2026-11-17T00:00:00.000",
            "open_interest_all": "18000",
            "asset_mgr_positions_long": "8000",
            "asset_mgr_positions_short": "2000",
            "lev_money_positions_long": "4000",
            "lev_money_positions_short": "1500",
            "nonrept_positions_long_all": "1000",
            "nonrept_positions_short_all": "1500"
          }
        ]
        """.data(using: .utf8)!

        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            let body = url.contains("gpe5-46if") ? socrataTFF : Data("[]".utf8)
            return HTTPResponseData(data: body, statusCode: 200, headers: [:], serverDate: clock.now, latencyMs: 10)
        }
        let adapter = CFTCCOTAdapter(http: transport, cacheDirectory: dir, nowProvider: { clock.now })

        let r1 = try await adapter.records(for: "146021")
        XCTAssertEqual(r1.count, 1)
        let callsAfterThu = await transport.requestCount()

        // Advance past Friday 20:30 UTC release -> MUST refresh immediately
        clock.now = friAfterRelease
        _ = try await adapter.records(for: "146021")
        let callsAfterFri = await transport.requestCount()
        XCTAssertGreaterThan(callsAfterFri, callsAfterThu, "CFTC cache must refresh immediately after Friday 20:30 UTC boundary")

        // Advance to Saturday -> already fetched after Friday 20:30 UTC, zero extra network calls
        clock.now = sat
        _ = try await adapter.records(for: "146021")
        let callsAfterSat = await transport.requestCount()
        XCTAssertEqual(callsAfterSat, callsAfterFri)
    }

    // MARK: - 4. Live Price Streams & Yahoo Protobuf

    func testLivePriceEngine3TickStreamingGapConfirmationAndCeilings() async throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let aapl = try XCTUnwrap(WatchlistDefaults.descriptor(for: "AAPL"))

        let emittedLock = OSAllocatedUnfairLock<[LivePriceQuote]>(initialState: [])
        let engine = LivePriceEngine(onQuote: { quote in
            emittedLock.withLock { $0.append(quote) }
        })

        // Seed BTC at 60,000 -> +12% move (67,200) exceeds 8% crypto guard but is <= 25% ceiling
        await engine.seedReferenceClose(60_000.0, for: btc.symbol)
        let t0: TimeInterval = 1_760_050_000

        // Tick 1 & Tick 2 held
        await engine.handleCandidateQuote(asset: btc, price: 67_200, epochSeconds: t0 + 1, sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        await engine.handleCandidateQuote(asset: btc, price: 67_300, epochSeconds: t0 + 2, sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        // Duplicate timestamp must NOT confirm
        await engine.handleCandidateQuote(asset: btc, price: 67_250, epochSeconds: t0 + 2, sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        XCTAssertEqual(emittedLock.withLock { $0.count }, 0)

        // Tick 3 with strictly advancing epoch confirms 3-tick clustered gap!
        await engine.handleCandidateQuote(asset: btc, price: 67_250, epochSeconds: t0 + 3, sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        XCTAssertEqual(emittedLock.withLock { $0.count }, 1)
        XCTAssertEqual(emittedLock.withLock { $0.last?.price ?? 0 }, 67_250, accuracy: 1e-6)

        // Subsequent in-band tick dispatches immediately
        await engine.handleCandidateQuote(asset: btc, price: 67_500, epochSeconds: t0 + 4, sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        XCTAssertEqual(emittedLock.withLock { $0.count }, 2)

        // > 25% crypto glitch (+40%) must NEVER confirm even across 4 ticks
        for step in 1...4 {
            await engine.handleCandidateQuote(asset: btc, price: 95_000, epochSeconds: t0 + 10 + Double(step), sourceLabel: "Binance Live", isStreaming: true, changePercent: nil)
        }
        XCTAssertEqual(emittedLock.withLock { $0.count }, 2)

        // TradFi AAPL +10% (<= 15% ceiling) confirms on 3 clustered streaming ticks; +25% (> 15%) stays blocked
        await engine.seedReferenceClose(200.0, for: aapl.symbol)
        await engine.handleCandidateQuote(asset: aapl, price: 220.0, epochSeconds: t0 + 20, sourceLabel: "Yahoo Live", isStreaming: true, changePercent: nil)
        await engine.handleCandidateQuote(asset: aapl, price: 220.5, epochSeconds: t0 + 21, sourceLabel: "Yahoo Live", isStreaming: true, changePercent: nil)
        XCTAssertEqual(emittedLock.withLock { $0.count }, 2)
        await engine.handleCandidateQuote(asset: aapl, price: 220.2, epochSeconds: t0 + 22, sourceLabel: "Yahoo Live", isStreaming: true, changePercent: nil)
        XCTAssertEqual(emittedLock.withLock { $0.count }, 3)
        XCTAssertEqual(emittedLock.withLock { $0.last?.symbol }, "AAPL")
    }

    @MainActor
    func testLivePriceServiceTrailingEdgeFlushAndCrypto3sBadge() async {
        let now = Date().timeIntervalSince1970
        let cryptoPollQuote = LivePriceQuote(
            symbol: "BTC/USDT", price: 65_000, asOfEpochSeconds: now,
            sourceLabel: "Binance Poll", isStreaming: false, pollIntervalSeconds: 3
        )
        XCTAssertEqual(cryptoPollQuote.statusBadgeText(nowEpochSeconds: now), "Updates every ~3s")

        let tradFiPollQuote = LivePriceQuote(
            symbol: "EUR/USD", price: 1.085, asOfEpochSeconds: now,
            sourceLabel: "biquote.io", isStreaming: false, pollIntervalSeconds: 10
        )
        XCTAssertEqual(tradFiPollQuote.statusBadgeText(nowEpochSeconds: now), "Updates every ~10s")

        let service = LivePriceService(
            http: Sprint2MockHTTPTransport { _ in throw URLError(.notConnectedToInternet) },
            minimumUIQuoteIntervalSeconds: 0.08
        )
        let slot = service.slot(for: "BTC/USDT")

        // Burst of 3 quotes within 80ms: quote 1 publishes immediately, quote 3 MUST flush on trailing edge!
        service.receiveEngineQuote(LivePriceQuote(symbol: "BTC/USDT", price: 65_000, asOfEpochSeconds: now, sourceLabel: "Binance Live", isStreaming: true))
        XCTAssertEqual(slot.quote?.price, 65_000)

        service.receiveEngineQuote(LivePriceQuote(symbol: "BTC/USDT", price: 65_100, asOfEpochSeconds: now + 0.01, sourceLabel: "Binance Live", isStreaming: true))
        service.receiveEngineQuote(LivePriceQuote(symbol: "BTC/USDT", price: 65_250, asOfEpochSeconds: now + 0.02, sourceLabel: "Binance Live", isStreaming: true))
        // Immediately after burst, throttled slot still shows 65_000
        XCTAssertEqual(slot.quote?.price, 65_000)

        try? await Task.sleep(for: .milliseconds(160))
        XCTAssertEqual(slot.quote?.price, 65_250, "Trailing-edge coalescer must never drop the final tick")
    }

    func testLivePriceEngineParallelTradFiPollingWithPerSymbolTimeout() async throws {
        let eur = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let gbp = try XCTUnwrap(WatchlistDefaults.descriptor(for: "GBP/USD"))
        let xau = try XCTUnwrap(WatchlistDefaults.descriptor(for: "XAU/USD"))

        let now = Date()
        let emittedLock = OSAllocatedUnfairLock<[LivePriceQuote]>(initialState: [])

        // EUR/USD stalls for 10s (far beyond 0.25s test timeout), while GBP/USD & XAU/USD return fast in parallel
        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("EURUSD") {
                try await Task.sleep(for: .seconds(10))
                throw URLError(.timedOut)
            }
            if url.contains("GBPUSD") {
                let body = #"{"bars":[{"openTime":"2025-10-09T12:00:00Z","close":1.2750,"isOpen":true}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: now, latencyMs: 10)
            }
            let body = #"{"bars":[{"openTime":"2025-10-09T12:00:00Z","close":2650.5,"isOpen":true}]}"#
            return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: now, latencyMs: 10)
        }

        let engine = LivePriceEngine(http: transport, onQuote: { q in
            emittedLock.withLock { $0.append(q) }
        })
        let start = Date()
        await engine.pollTradFiOnce(assets: [eur, gbp, xau], backupOnly: false, perSymbolTimeoutSeconds: 0.25)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertLessThan(elapsed, 2.0, "Parallel TradFi polling with per-symbol timeout must not stall behind a hung symbol")
        let emittedSymbols = Set(emittedLock.withLock { $0.map(\.symbol) })
        XCTAssertTrue(emittedSymbols.contains("GBP/USD"))
        XCTAssertTrue(emittedSymbols.contains("XAU/USD"))
        XCTAssertFalse(emittedSymbols.contains("EUR/USD"))
    }

    func testYahooProtobufDecoderRejectsZeroAndNegativeEpochs() {
        func encodeVarint(_ value: UInt64) -> [UInt8] {
            var v = value
            var out: [UInt8] = []
            while v >= 0x80 {
                out.append(UInt8((v & 0x7F) | 0x80))
                v >>= 7
            }
            out.append(UInt8(v))
            return out
        }
        func encodeZigZag(_ value: Int64) -> UInt64 {
            UInt64(bitPattern: (value << 1) ^ (value >> 63))
        }
        func encodeFloat32(_ value: Float) -> [UInt8] {
            let bits = value.bitPattern
            return [UInt8(bits & 0xFF), UInt8((bits >> 8) & 0xFF), UInt8((bits >> 16) & 0xFF), UInt8((bits >> 24) & 0xFF)]
        }

        for bogusEpoch in [Int64(0), Int64(-5_000)] {
            var bytes: [UInt8] = []
            let sym = Array("AAPL".utf8)
            bytes += encodeVarint((1 << 3) | 2)
            bytes += encodeVarint(UInt64(sym.count))
            bytes += sym
            bytes += encodeVarint((2 << 3) | 5)
            bytes += encodeFloat32(225.5)
            bytes += encodeVarint((3 << 3) | 0)
            bytes += encodeVarint(encodeZigZag(bogusEpoch))

            let tick = YahooPricingProtobufDecoder.decode(Data(bytes))
            XCTAssertNotNil(tick)
            XCTAssertGreaterThan(tick?.timestampEpochSeconds ?? 0, 1_577_836_800, "Zero/negative ZigZag epochs must never emit 1970 timestamps")
        }
    }

    // MARK: - 5. Live Order Flow (OKX net liquidations, WS errors, Bybit crossed book, Binance per-symbol, 1.5s wall hysteresis)

    func testOKXNetModeLongLiquidationsRESTAndWebSocket() async throws {
        let nowMs = Int64(Date().timeIntervalSince1970 * 1_000)

        // 1. WebSocket OKX parser: posSide=="net" & side=="sell" -> long liq; side=="buy" -> short liq
        let wsLiqJSON = """
        {
          "arg": {"channel": "liquidation-orders", "instType": "SWAP"},
          "data": [{
            "uly": "BTC-USDT",
            "details": [
              {"bkPx": "60000", "sz": "10", "posSide": "net", "side": "sell", "ts": "\(nowMs)"},
              {"bkPx": "60100", "sz": "8", "posSide": "net", "side": "buy", "ts": "\(nowMs)"}
            ]
          }]
        }
        """
        let wsEvent = try XCTUnwrap(LiveOrderFlowParser.parseOKXMessage(wsLiqJSON, underlying: "BTC-USDT"))
        guard case .liquidations(let wsLiqs) = wsEvent else {
            return XCTFail("Expected OKX liquidation event")
        }
        XCTAssertEqual(wsLiqs.count, 2)
        XCTAssertTrue(wsLiqs[0].isLongLiquidation, "OKX net-mode sell liquidation MUST classify as long liquidation")
        XCTAssertFalse(wsLiqs[1].isLongLiquidation, "OKX net-mode buy liquidation MUST classify as short liquidation")

        // 2. REST CryptoOrderFlowAdapter OKX liquidations
        let booksJSON = #"{"code":"0","data":[{"bids":[["60000","5"]],"asks":[["60010","5"]]}]}"#
        let tradesJSON = #"{"code":"0","data":[{"px":"60005","sz":"1","side":"buy","ts":"\#(nowMs)"}]}"#
        let restLiqJSON = """
        {"code":"0","data":[{"details":[{"bkPx":"59950","sz":"12","posSide":"net","side":"sell","ts":"\(nowMs)"}]}]}
        """
        let transport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            let body: String
            if url.contains("/books") { body = booksJSON }
            else if url.contains("/trades") { body = tradesJSON }
            else { body = restLiqJSON }
            return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 8)
        }
        let adapter = CryptoOrderFlowAdapter(http: transport)
        let fetchedSnap = await adapter.fetchSnapshot(symbol: "BTC/USDT", assetClass: .crypto, preferredVenue: "OKX")
        let snap = try XCTUnwrap(fetchedSnap)
        XCTAssertEqual(snap.recentLiquidations.count, 1)
        XCTAssertTrue(snap.recentLiquidations[0].isLongLiquidation)
    }

    func testOKXBybitSubscriptionErrorsBybitCrossedBookPruningBinanceURLAndWallHysteresis() throws {
        // 1. OKX & Bybit subscription error frames
        let okxErr = LiveOrderFlowParser.parseOKXMessage(#"{"event":"error","code":"60018","msg":"Invalid channel"}"#, underlying: "BTC-USDT")
        XCTAssertEqual(okxErr, .subscriptionError(code: "60018", message: "Invalid channel"))

        let bybitErr = LiveOrderFlowParser.parseBybitMessage(#"{"success":false,"ret_msg":"handler not found"}"#)
        XCTAssertEqual(bybitErr, .subscriptionError(message: "handler not found"))

        // 2. Binance uses per-symbol <sym>@forceOrder (NEVER !forceOrder@arr)
        let binanceURL = try XCTUnwrap(LiveOrderFlowParser.binanceStreamURL(for: "BTCUSDT"))
        XCTAssertTrue(binanceURL.absoluteString.contains("btcusdt@forceOrder"))
        XCTAssertFalse(binanceURL.absoluteString.contains("!forceOrder@arr"))

        // 3. Bybit crossed-book pruning & resync + sequence gap detection
        var book = BybitOrderBookState()
        let snapRes = book.apply(
            isSnapshot: true,
            seq: 100,
            updateId: 10,
            bidChanges: [.upsert(price: 100.0, quantity: 5.0), .upsert(price: 99.0, quantity: 4.0)],
            askChanges: [.upsert(price: 101.0, quantity: 5.0), .upsert(price: 103.0, quantity: 6.0)]
        )
        XCTAssertTrue(snapRes.didUpdate)
        XCTAssertFalse(snapRes.needsResync)

        // Delta raises bid to 102.0 -> crosses stale ask at 101.0!
        let crossRes = book.apply(
            isSnapshot: false,
            seq: 101,
            updateId: 11,
            bidChanges: [.upsert(price: 102.0, quantity: 3.0)],
            askChanges: []
        )
        XCTAssertTrue(crossRes.didPruneCrossedLevels)
        XCTAssertTrue(crossRes.needsResync)
        let bestBid = try XCTUnwrap(book.bids.keys.max())
        let bestAsk = try XCTUnwrap(book.asks.keys.min())
        XCTAssertLessThan(bestBid, bestAsk, "Crossed resting ask (101.0) must be pruned immediately")
        XCTAssertEqual(bestAsk, 103.0, accuracy: 1e-9)

        // Sequence gap on updateId triggers resync
        let gapRes = book.apply(isSnapshot: false, seq: 102, updateId: 15, bidChanges: [.upsert(price: 102.1, quantity: 2.0)], askChanges: [])
        XCTAssertTrue(gapRes.needsResync)

        // 4. 1.5s anti-spoofing wall hysteresis
        var tracker = WallPersistenceTracker()
        let bidsWithWall = [
            OrderBookLevel(price: 100.0, quantity: 10.0),
            OrderBookLevel(price: 99.5, quantity: 10.0),
            OrderBookLevel(price: 99.0, quantity: 50.0) // 5x median -> wall!
        ]
        let bidsWithoutWall = [
            OrderBookLevel(price: 100.0, quantity: 10.0),
            OrderBookLevel(price: 99.5, quantity: 10.0),
            OrderBookLevel(price: 99.0, quantity: 10.0)
        ]
        let asks = [
            OrderBookLevel(price: 101.0, quantity: 10.0),
            OrderBookLevel(price: 101.5, quantity: 10.0),
            OrderBookLevel(price: 102.0, quantity: 10.0)
        ]

        XCTAssertTrue(tracker.update(bids: bidsWithWall, asks: asks, now: 1000.0).isEmpty)
        // Brief 1.0s flicker below threshold (<= 1.5s hysteresis) must NOT wipe firstSeen
        XCTAssertTrue(tracker.update(bids: bidsWithoutWall, asks: asks, now: 1003.0).isEmpty)
        XCTAssertTrue(tracker.update(bids: bidsWithWall, asks: asks, now: 1004.0).isEmpty)
        let confirmedAt6s = tracker.update(bids: bidsWithWall, asks: asks, now: 1006.1)
        XCTAssertEqual(confirmedAt6s, [99.0], "Wall must confirm at 6s across transient <=1.5s flicker")

        // Disappearing > 1.5s evicts spoof wall and resets timer
        _ = tracker.update(bids: bidsWithoutWall, asks: asks, now: 1008.0)
        _ = tracker.update(bids: bidsWithoutWall, asks: asks, now: 1010.0) // >1.5s since lastSeen (1006.1)
        let afterSpoofReturn = tracker.update(bids: bidsWithWall, asks: asks, now: 1011.0)
        XCTAssertTrue(afterSpoofReturn.isEmpty, "Wall absent > 1.5s must reset its 6s anti-spoofing timer")
    }

    // MARK: - 6. Macro/News, HTTPClient, Reachability & Keychain

    func testForexFactoryFractionalSecondsAndForcedDateFallbackPlusCurrencyNumericParsing() throws {
        let json = """
        [
          {
            "title": "CPI m/m",
            "country": "USD",
            "date": "2026-11-25T08:30:00.000-05:00",
            "impact": "High",
            "forecast": "$1.2B",
            "previous": "-$450M"
          },
          {
            "title": "Retail Sales m/m",
            "country": "USD",
            "date": "2026-11-25Tnot-a-clock",
            "impact": "High",
            "forecast": "0.4%",
            "previous": "0.2%"
          }
        ]
        """.data(using: .utf8)!

        let events = try EconomicCalendarService.parseForexFactoryPayload(data: json, contentType: "application/json")
        XCTAssertEqual(events.count, 2)

        let cpi = try XCTUnwrap(events.first { $0.name == "CPI m/m" })
        XCTAssertEqual(cpi.timeMode, .exact)
        XCTAssertTrue(cpi.isExactClock)
        XCTAssertEqual(cpi.forecast ?? 0, 1_200_000_000, accuracy: 1.0)
        XCTAssertEqual(cpi.previous ?? 0, -450_000_000, accuracy: 1.0)

        let retail = try XCTUnwrap(events.first { $0.name == "Retail Sales m/m" })
        XCTAssertEqual(retail.timeMode, .date, "Unparseable time component fallback MUST force timeMode == .date")
        XCTAssertFalse(retail.isExactClock)

        // Malformed internal currency symbol must return nil rather than silently concatenating digits
        XCTAssertNil(EconomicCalendarService.parseNumericString("1$2"))
        XCTAssertNil(EconomicCalendarService.parseNumericString("$"))
    }

    func testEconomicCalendarBiquote24hDiskCacheAndQuietWeekendNoFFHammering() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_s2_cal_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let now = Date(timeIntervalSince1970: 1_760_020_000)
        let biquoteEventJSON = """
        [
          {
            "id": "bq-1",
            "time": "2025-10-09T12:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "CPI y/y",
            "importance": "high",
            "actual": null,
            "forecast": 2.9,
            "previous": 2.8,
            "timeMode": "exact"
          }
        ]
        """.data(using: .utf8)!

        // 1. Quiet weekend empty [] from biquote must return cleanly with ZERO Forex Factory hits
        let weekendTransport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            XCTAssertFalse(url.contains("faireconomy.media"), "Empty weekend biquote 200 must NOT hammer Forex Factory")
            return HTTPResponseData(data: Data("[]".utf8), statusCode: 200, headers: [:], serverDate: now, latencyMs: 10)
        }
        let weekendSvc = EconomicCalendarService(http: weekendTransport, cacheDirectory: dir, nowProvider: { now })
        let weekendRes = await weekendSvc.fetchCalendarEvents()
        XCTAssertEqual(weekendRes.sourceLabel, "biquote.io")
        XCTAssertTrue(weekendRes.events.isEmpty)

        // 2. Live biquote payload caches to disk -> offline relaunch serves biquote 24h cache
        let onlineTransport = Sprint2MockHTTPTransport { _ in
            HTTPResponseData(data: biquoteEventJSON, statusCode: 200, headers: [:], serverDate: now, latencyMs: 10)
        }
        let onlineSvc = EconomicCalendarService(http: onlineTransport, cacheDirectory: dir, nowProvider: { now })
        let liveRes = await onlineSvc.fetchCalendarEvents()
        XCTAssertEqual(liveRes.events.count, 1)

        let offlineTransport = Sprint2MockHTTPTransport { _ in
            throw NetworkAdapterError.transportOffline(urlErrorCode: NSURLErrorNotConnectedToInternet, detail: "Sin conexión")
        }
        let relaunchedSvc = EconomicCalendarService(http: offlineTransport, cacheDirectory: dir, nowProvider: { now.addingTimeInterval(3_600) })
        let offlineRes = await relaunchedSvc.fetchCalendarEvents()
        XCTAssertEqual(offlineRes.sourceLabel, "biquote.io (Offline Cache)")
        XCTAssertEqual(offlineRes.events.count, 1)
    }

    func testRSSSingleDigitDayUnparseableDateDropAndNestedHTMLStripping() {
        let referenceNow = makeUTCEpoch(year: 2026, month: 5, day: 6, hour: 12, minute: 0)
        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <item>
            <title>Fed &amp; ECB &lt;b&gt;Rate&lt;/b&gt; Outlook</title>
            <link>https://example.com/1</link>
            <description><p>Fed <b>hikes</b> rates</p> by 25 bps &amp; markets react</description>
            <pubDate>Tue, 5 May 2026 14:30:00 GMT</pubDate>
          </item>
          <item>
            <title>Stale Article With Broken Date</title>
            <link>https://example.com/2</link>
            <description>Should be dropped rather than stamped now</description>
            <pubDate>not-a-valid-timestamp</pubDate>
          </item>
        </channel></rss>
        """.data(using: .utf8)!

        let parser = SimpleRSSParser(sourceName: "FXStreet", nowEpochSeconds: referenceNow)
        let parsed = parser.parse(data: rssXML)
        XCTAssertEqual(parsed.count, 1, "Unparseable-date article MUST be dropped instead of fabricating now")
        XCTAssertEqual(parsed[0].title, "Fed & ECB Rate Outlook")
        XCTAssertEqual(parsed[0].summary, "Fed hikes rates by 25 bps & markets react")
        XCTAssertEqual(parsed[0].publishedEpochSeconds, makeUTCEpoch(year: 2026, month: 5, day: 5, hour: 14, minute: 30), accuracy: 1.0)

        // CryptoCV article with missing/invalid timestamp must also be dropped
        let cvJSON = """
        [
          {"title":"Valid BTC headline","pubDate":"2025-05-05T14:30:00Z"},
          {"title":"Missing date headline"}
        ]
        """.data(using: .utf8)!
        let cvItems = BreakingNewsService.parseCryptoCVArticles(data: cvJSON)
        XCTAssertEqual(cvItems.count, 1)
        XCTAssertEqual(cvItems[0].title, "Valid BTC headline")
    }

    func testHTTPClientHTTPDateRetryAfterLongBanImmediateSurfacingAndLocaleIndependentOffline() async throws {
        // 1. parseRetryAfterSeconds handles both delta-seconds and HTTP-date
        let baseDate = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 10, day: 21, hour: 7, minute: 27, minuteOffset: 0))
        let deltaSec = URLSessionHTTPClient.parseRetryAfterSeconds("60", now: baseDate)
        XCTAssertEqual(deltaSec ?? -1, 60.0, accuracy: 0.01)

        let httpDateSec = URLSessionHTTPClient.parseRetryAfterSeconds("Wed, 21 Oct 2026 07:28:00 GMT", now: baseDate)
        XCTAssertEqual(httpDateSec ?? -1, 60.0, accuracy: 0.5)

        // 2. Live URLSessionHTTPClient with MockURLProtocol: HTTP 429 + HTTP-date 60s ahead fails fast (1 request, NOT clamped to 8s & retried)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Sprint2MockURLProtocol.self]
        let session = URLSession(configuration: cfg)
        defer { session.invalidateAndCancel() }
        let client = URLSessionHTTPClient(session: session)
        defer { Sprint2MockURLProtocol.configure(handler: nil) }

        Sprint2MockURLProtocol.configure { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Date": "Wed, 21 Oct 2026 07:27:00 GMT",
                    "Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"
                ]
            )!
            return (resp, Data("Rate limited".utf8))
        }

        let start = Date()
        do {
            _ = try await client.send(URLRequest(url: URL(string: "https://api.bybit.com/v5/market/kline")!), maxRetries: 2)
            XCTFail("Expected rateLimited error")
        } catch NetworkAdapterError.rateLimited(let after) {
            XCTAssertEqual(after ?? 0, 60.0, accuracy: 1.0)
            XCTAssertEqual(Sprint2MockURLProtocol.recordedRequestCount(), 1, "60s Retry-After ban must fail fast without retrying after 8s")
            XCTAssertLessThan(Date().timeIntervalSince(start), 3.0)
        }

        // 3. Locale-independent NetworkReachabilityMonitor.isOfflineError
        let frenchOffline = NetworkAdapterError.allProvidersFailed(
            ["Binance: La connexion Internet semble interrompue."],
            isOffline: true
        )
        XCTAssertTrue(NetworkReachabilityMonitor.isOfflineError(frenchOffline))

        let structuredTransportOffline = NetworkAdapterError.transportOffline(
            urlErrorCode: NSURLErrorNotConnectedToInternet,
            detail: "Nicht mit dem Internet verbunden"
        )
        XCTAssertTrue(NetworkReachabilityMonitor.isOfflineError(structuredTransportOffline))

        // English prose containing "offline" WITHOUT structured offline metadata must NOT false-positive
        let englishMaintenance = NetworkAdapterError.allProvidersFailed(
            ["Yahoo: Upstream server offline for scheduled maintenance"],
            isOffline: false
        )
        XCTAssertFalse(NetworkReachabilityMonitor.isOfflineError(englishMaintenance))
    }

    private func makeUTCEpoch(year: Int, month: Int, day: Int, hour: Int, minute: Int, minuteOffset: Int) -> TimeInterval {
        makeUTCEpoch(year: year, month: month, day: day, hour: hour, minute: minute) + TimeInterval(minuteOffset * 60)
    }

    @MainActor
    func testLiveOrderFlowServiceHardCryptoOnlyGateAndSerializedStop() async {
        let transport = Sprint2MockHTTPTransport { _ in
            throw NetworkAdapterError.httpStatus(500, "Should never hit network for non-crypto")
        }
        let adapter = CryptoOrderFlowAdapter(http: transport)
        let service = LiveOrderFlowService(adapter: adapter)
        service.setForegroundActive(true)
        service.setEnabled(true)

        // Focusing Forex/Metals/Indices/Stocks must NEVER open sockets or hit HTTP
        service.focus(symbol: "XAU/USD", assetClass: .metals, direction: .long, entryPrice: 2650, takeProfit1: 2700)
        await service.flushPendingCommands()
        XCTAssertNil(service.activeSymbol)
        XCTAssertFalse(service.isStreaming)
        let calls = await transport.requestCount()
        XCTAssertEqual(calls, 0, "Non-crypto focus must trigger ZERO network calls")
    }

    func testKeychainStoreDailyAIQuotaPruningAndReadStrictMissingReturnsNil() async throws {
        let suiteName = "confluence.test.s2.quota.prune.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let refDate = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 5, day: 15, hour: 12))
        defaults.set(4, forKey: "confluence.ai.calls.2026-05-01") // 14 days old -> prune
        defaults.set(2, forKey: "confluence.ai.calls.2026-05-12") // 3 days old -> keep
        defaults.set("keep-me", forKey: "unrelated.user.key")     // unrelated -> keep

        let pruned = KeychainStore.pruneStaleDailyAIQuotaKeys(retentionDays: 7, referenceDate: refDate, suiteName: suiteName)
        XCTAssertEqual(pruned, 1)
        XCTAssertNil(defaults.object(forKey: "confluence.ai.calls.2026-05-01"))
        XCTAssertEqual(defaults.integer(forKey: "confluence.ai.calls.2026-05-12"), 2)
        XCTAssertEqual(defaults.string(forKey: "unrelated.user.key"), "keep-me")

        // Verify readStrict(account:) and read(account:) semantics deterministically (unsigned Simulator lacks Keychain entitlements)
        let missingStore = KeychainStore(service: "com.bilal.confluence.test.missing") { _, _ in
            (status: errSecItemNotFound, data: nil)
        }
        let missingAccount = "missing_account_\(UUID().uuidString)"
        let strictMissing = try await missingStore.readStrict(account: missingAccount)
        XCTAssertNil(strictMissing)
        let softMissing = await missingStore.read(account: missingAccount)
        XCTAssertNil(softMissing)
        let unexpectedAfterMissing = await missingStore.lastUnexpectedReadStatus
        XCTAssertNil(unexpectedAfterMissing, "errSecItemNotFound must NOT be recorded as an unexpected Keychain error")

        // Verify unexpected OSStatus (e.g. errSecInteractionNotAllowed) throws in readStrict and is recorded by read(account:)
        let lockedStore = KeychainStore(service: "com.bilal.confluence.test.locked") { _, _ in
            (status: errSecInteractionNotAllowed, data: nil)
        }
        do {
            _ = try await lockedStore.readStrict(account: "locked_account")
            XCTFail("Expected KeychainError.osStatus(errSecInteractionNotAllowed)")
        } catch KeychainError.osStatus(let code) {
            XCTAssertEqual(code, errSecInteractionNotAllowed)
        }
        let softLocked = await lockedStore.read(account: "locked_account")
        XCTAssertNil(softLocked)
        let recordedLockedStatus = await lockedStore.lastUnexpectedReadStatus
        XCTAssertEqual(recordedLockedStatus, errSecInteractionNotAllowed)

        // Verify valid UTF-8 read and invalid UTF-8 throw in readStrict
        let utf8Store = KeychainStore(service: "com.bilal.confluence.test.utf8") { _, account in
            if account == "valid" {
                return (status: errSecSuccess, data: Data("ok-token".utf8))
            }
            return (status: errSecSuccess, data: Data([0xFF, 0xFE]))
        }
        let decodedValue = try await utf8Store.readStrict(account: "valid")
        XCTAssertEqual(decodedValue, "ok-token")
        do {
            _ = try await utf8Store.readStrict(account: "corrupt")
            XCTFail("Expected KeychainError.invalidUTF8")
        } catch let err as KeychainError {
            XCTAssertEqual(err, .invalidUTF8)
        }
    }

    // MARK: - 7. Multi-Provider AI Judge (Quota Refunds, Gemini 400, DeepSeek Retry, Prompt Separation, JSON Extractor, OpenRouter 0.0)

    func testAIQuotaRefundedOnDecodeEmptyCandidateAndSchemaBoundsFailure() async {
        let suiteName = "confluence.test.s2.ai.refund.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }
        let sig = makeTestSignal()

        // 1. Gemini out-of-bounds schema (confidence == 85.0 > 1.0) MUST refund quota to 0
        let geminiBadSchema = #"{"candidates":[{"content":{"parts":[{"text":"{\"regime\":\"trending\",\"direction\":\"long\",\"setup_quality\":2,\"confidence\":85.0,\"risk_state\":\"safe\",\"agree\":true,\"catalyst_bias\":\"neutral\",\"invalidation_check\":\"Breaks below 59k.\"}"}]}}]}"#
        let geminiClient = GeminiJudgeClient(
            http: Sprint2MockHTTPTransport { _ in
                HTTPResponseData(data: Data(geminiBadSchema.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            },
            suiteName: suiteName
        )
        do {
            _ = try await geminiClient.judgeSignal(sig, apiKey: "AIzaTestKey123", dailyLimit: 5)
            XCTFail("Expected bounds validation error")
        } catch {}
        XCTAssertEqual(AIDailyUsageTracker.currentCount(suiteName: suiteName), 0, "Gemini schema failure must refund daily quota")

        // 2. Gemini empty candidate MUST refund quota to 0
        let geminiEmptyClient = GeminiJudgeClient(
            http: Sprint2MockHTTPTransport { _ in
                HTTPResponseData(data: Data(#"{"candidates":[]}"#.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            },
            suiteName: suiteName
        )
        do {
            _ = try await geminiEmptyClient.summarizeBreakingImpact(headline: "CPI", affectedAssets: ["US500"], apiKey: "AIzaTestKey123", dailyLimit: 5)
            XCTFail("Expected empty candidate decoding failure")
        } catch {}
        XCTAssertEqual(AIDailyUsageTracker.currentCount(suiteName: suiteName), 0, "Gemini empty candidate must refund daily quota")

        // 3. OpenAI-compatible (DeepSeek) malformed JSON decode error MUST refund quota to 0
        let badJSONClient = OpenAICompatibleJudgeClient(
            provider: .deepseek,
            http: Sprint2MockHTTPTransport { _ in
                HTTPResponseData(data: Data(#"{"choices":[{"message":{"content":"Not JSON at all"}}]}"#.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            },
            suiteName: suiteName
        )
        do {
            _ = try await badJSONClient.judgeSignal(sig, apiKey: "sk-test-123", dailyLimit: 5, modelID: "deepseek-flash")
            XCTFail("Expected JSON decode error")
        } catch {}
        XCTAssertEqual(AIDailyUsageTracker.currentCount(suiteName: suiteName), 0, "OpenAI-compatible decode failure must refund daily quota")
    }

    func testGemini400DropsSchemaAndMimeTypeAndSeparatesSystemInstruction() async throws {
        let suiteName = "confluence.test.s2.gemini400.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        let counter = OSAllocatedUnfairLock<Int>(initialState: 0)
        let validResp = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"internal scratch"},{"text":"{\"regime\":\"trending\",\"direction\":\"long\",\"setup_quality\":3,\"confidence\":0.84,\"risk_state\":\"safe\",\"agree\":true,\"catalyst_bias\":\"bullish\",\"invalidation_check\":\"Invalid below 59000.\"}"}]}}]}"#
        let transport = Sprint2MockHTTPTransport { _ in
            let n = counter.withLock { c -> Int in c += 1; return c }
            if n == 1 {
                throw NetworkAdapterError.httpStatus(400, "responseJsonSchema not supported")
            }
            return HTTPResponseData(data: Data(validResp.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 12)
        }

        let client = GeminiJudgeClient(http: transport, suiteName: suiteName)
        let res = try await client.judgeSignal(makeTestSignal(), apiKey: "AIzaTestKey123", dailyLimit: 5, modelID: "gemma-3-27b-it")
        XCTAssertEqual(res.setupQuality, 3)

        let reqs = await transport.recordedRequests
        XCTAssertEqual(reqs.count, 2)

        let body1 = try XCTUnwrap(JSONSerialization.jsonObject(with: reqs[0].httpBody ?? Data()) as? [String: Any])
        let gen1 = try XCTUnwrap(body1["generationConfig"] as? [String: Any])
        XCTAssertNotNil(gen1["responseJsonSchema"])
        XCTAssertNotNil(gen1["responseMimeType"])
        XCTAssertNotNil(gen1["thinkingConfig"])
        XCTAssertNotNil(body1["systemInstruction"], "Gemini must place trusted instructions in systemInstruction")

        let body2 = try XCTUnwrap(JSONSerialization.jsonObject(with: reqs[1].httpBody ?? Data()) as? [String: Any])
        let gen2 = try XCTUnwrap(body2["generationConfig"] as? [String: Any])
        XCTAssertNil(gen2["responseJsonSchema"], "Gemini HTTP 400 fallback MUST drop responseJsonSchema")
        XCTAssertNil(gen2["responseMimeType"], "Gemini HTTP 400 fallback MUST drop responseMimeType")
        XCTAssertNil(gen2["thinkingConfig"], "Gemini HTTP 400 fallback MUST drop thinkingConfig")
    }

    func testDeepSeekBlankRetryKeepsThinkingDisabledReasoningUses2048AndNoDuplicate400Retry() async throws {
        let suiteName = "confluence.test.s2.deepseek.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName) }

        // 1. DeepSeek blank content retry MUST keep thinking: {type: "disabled"} while dropping only response_format
        let validJSON = #"{"choices":[{"message":{"content":"{\"regime\":\"trending\",\"direction\":\"long\",\"setup_quality\":2,\"confidence\":0.81,\"risk_state\":\"safe\",\"agree\":true,\"catalyst_bias\":\"neutral\",\"invalidation_check\":\"Breaks 59000.\"}"}}]}"#
        let blankJSON = #"{"choices":[{"message":{"content":"   "}}]}"#

        let dsCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let dsTransport = Sprint2MockHTTPTransport { _ in
            let n = dsCall.withLock { c -> Int in c += 1; return c }
            return HTTPResponseData(
                data: Data((n == 1 ? blankJSON : validJSON).utf8),
                statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10
            )
        }
        let dsClient = OpenAICompatibleJudgeClient(provider: .deepseek, http: dsTransport, suiteName: suiteName)
        let judgment = try await dsClient.judgeSignal(makeTestSignal(), apiKey: "sk-ds-test", dailyLimit: 5, modelID: "deepseek-flash")
        XCTAssertTrue(judgment.agree)

        let dsReqs = await dsTransport.recordedRequests
        XCTAssertEqual(dsReqs.count, 2)
        let retryBody = try XCTUnwrap(JSONSerialization.jsonObject(with: dsReqs[1].httpBody ?? Data()) as? [String: Any])
        XCTAssertNotNil(retryBody["thinking"], "DeepSeek blank-content retry MUST keep thinking: disabled")
        XCTAssertNil(retryBody["response_format"], "DeepSeek blank-content retry must drop response_format")

        // Verify system/user role separation and exact schema bounds in system prompt
        let messages = try XCTUnwrap(retryBody["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        XCTAssertEqual(messages[1]["role"] as? String, "user")
        let sysText = (messages[0]["content"] as? String) ?? ""
        XCTAssertTrue(sysText.contains("0..3"))
        XCTAssertTrue(sysText.contains("0.0..1.0"))
        XCTAssertTrue(sysText.contains("220"))

        // 2. OpenRouter reasoning model (deepseek-r1) uses max_tokens == 2048 and does NOT send duplicate retry after 400 -> blank
        let orCall = OSAllocatedUnfairLock<Int>(initialState: 0)
        let orTransport = Sprint2MockHTTPTransport { _ in
            let n = orCall.withLock { c -> Int in c += 1; return c }
            if n == 1 { throw NetworkAdapterError.httpStatus(400, "json_object unsupported") }
            return HTTPResponseData(data: Data(blankJSON.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
        }
        let orClient = OpenAICompatibleJudgeClient(provider: .openrouter, http: orTransport, suiteName: suiteName)
        do {
            _ = try await orClient.judgeSignal(makeTestSignal(), apiKey: "sk-or-test", dailyLimit: 5, modelID: "deepseek/deepseek-r1:free")
            XCTFail("Expected blankResponse error")
        } catch AIProviderError.blankResponse {}
        let orReqs = await orTransport.recordedRequests
        XCTAssertEqual(orReqs.count, 2, "Must NOT issue a duplicate relaxed retry after HTTP 400 already ran relaxed")
        let orBody0 = try XCTUnwrap(JSONSerialization.jsonObject(with: orReqs[0].httpBody ?? Data()) as? [String: Any])
        XCTAssertEqual(orBody0["max_tokens"] as? Int, 2048, "Reasoning models (deepseek-r1) must use max_tokens >= 2048")
    }

    func testExtractJSONObjectStringMultiBraceScanAndOpenRouterZeroDecimalPricing() throws {
        // 1. Multi-brace scan skips leading prose braces `{BTC/USDT}` and extracts actual JSON object
        let prosePrefixed = """
        Reviewing setup {BTC/USDT} with note {"meta":"ignore"}:
        {"regime":"trending","direction":"long","setup_quality":3,"confidence":0.85,"risk_state":"safe","agree":true,"catalyst_bias":"bullish","invalidation_check":"Close below 59000."}
        """
        let extracted = OpenAICompatibleJudgeClient.extractJSONObjectString(from: prosePrefixed)
        let decoded = try JSONDecoder().decode(ReflexJudgment.self, from: Data(extracted.utf8))
        XCTAssertTrue(decoded.isSchemaValid())
        XCTAssertEqual(decoded.setupQuality, 3)

        // 2. OpenRouter free pricing detects "0", "0.0", "0.00" accurately while rejecting paid and -1 sentinel
        let modelsJSON = """
        {
          "data": [
            {"id":"vendor/model-a","name":"Model A","pricing":{"prompt":"0.0","completion":"0.00"}},
            {"id":"vendor/model-b","name":"Model B","pricing":{"prompt":"0","completion":"0"}},
            {"id":"vendor/model-paid","name":"Model Paid","pricing":{"prompt":"0.000005","completion":"0.000015"}},
            {"id":"vendor/model-dynamic","name":"Model Dynamic","pricing":{"prompt":"-1","completion":"-1"}}
          ]
        }
        """.data(using: .utf8)!
        let parsed = try OpenAICompatibleJudgeClient.parseModelsJSON(data: modelsJSON, provider: .openrouter)
        let byID = Dictionary(uniqueKeysWithValues: parsed.map { ($0.id, $0) })
        XCTAssertEqual(byID["vendor/model-a"]?.isFree, true)
        XCTAssertEqual(byID["vendor/model-b"]?.isFree, true)
        XCTAssertEqual(byID["vendor/model-paid"]?.isFree, false)
        XCTAssertEqual(byID["vendor/model-dynamic"]?.isFree, false)
    }

    // MARK: - 8. Sprint 2 Iteration 2 Regression Tests (HIGH-1, MED-1, MED-3 & Polishes)

    @MainActor
    func testOrderFlowStreamProcessorPermanentShutdownAndServiceDeallocCleanup() async throws {
        // 1. Direct OrderFlowStreamProcessor permanent shutdown rejects subsequent start() & updateConfig()
        let transport = Sprint2MockHTTPTransport { _ in
            throw URLError(.notConnectedToInternet)
        }
        let adapter = CryptoOrderFlowAdapter(http: transport)
        let initialConfig = OrderFlowFocusConfig(
            isEnabled: true,
            assetClass: .crypto,
            direction: .neutral,
            entryPrice: nil,
            takeProfit1: nil,
            isLowPowerMode: false
        )
        let directProcessor = OrderFlowStreamProcessor(
            adapter: adapter,
            initialConfig: initialConfig,
            onPublish: { _, _, _ in },
            onVenueState: { _, _, _ in }
        )

        await directProcessor.stopImmediately()
        let isStoppedDirect = await directProcessor.isStoppedPermanentlyForTesting
        XCTAssertTrue(isStoppedDirect)

        // Late-arriving start() with a higher generation MUST be rejected permanently
        let updatedConfig = OrderFlowFocusConfig(
            isEnabled: true,
            assetClass: .crypto,
            direction: .long,
            entryPrice: 60_000,
            takeProfit1: 62_000,
            isLowPowerMode: false
        )
        await directProcessor.start(symbol: "BTC/USDT", config: updatedConfig, generation: 99)
        await directProcessor.updateConfig(updatedConfig, generation: 1, reevaluateNow: true)

        let hasStreamAfterStop = await directProcessor.hasActiveStreamTaskForTesting
        let cfgAfterStop = await directProcessor.currentConfigForTesting
        XCTAssertFalse(hasStreamAfterStop, "stopImmediately() must reject any subsequent start() call")
        XCTAssertEqual(cfgAfterStop, initialConfig, "stopImmediately() must reject any subsequent updateConfig() call")

        // 2. LiveOrderFlowService focus + queued updateConfig + immediate dealloc tears down with zero zombie stream
        let slowTransport = Sprint2MockHTTPTransport { _ in
            try await Task.sleep(for: .milliseconds(40))
            throw URLError(.notConnectedToInternet)
        }
        let slowAdapter = CryptoOrderFlowAdapter(http: slowTransport)
        let serviceProcessor: OrderFlowStreamProcessor
        weak var weakService: LiveOrderFlowService?
        do {
            let service = LiveOrderFlowService(adapter: slowAdapter)
            weakService = service
            serviceProcessor = try XCTUnwrap(service.processorForTesting)

            service.setForegroundActive(true)
            service.setEnabled(true)
            // Enqueues [stop(1), stop(2), start(3)] followed by updateConfig(3) as commandQueueTail
            service.focus(symbol: "BTC/USDT", assetClass: .crypto)
            service.focus(
                symbol: "BTC/USDT",
                assetClass: .crypto,
                direction: .long,
                entryPrice: 60_000,
                takeProfit1: 62_000
            )
        }
        XCTAssertNil(weakService, "LiveOrderFlowService must deallocate cleanly with zero retain cycle")

        for _ in 0..<100 {
            if await serviceProcessor.isStoppedPermanentlyForTesting {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let stoppedAfterDealloc = await serviceProcessor.isStoppedPermanentlyForTesting
        let hasTaskAfterDealloc = await serviceProcessor.hasActiveStreamTaskForTesting
        XCTAssertTrue(stoppedAfterDealloc, "LiveOrderFlowService.deinit must permanently stop OrderFlowStreamProcessor")
        XCTAssertFalse(hasTaskAfterDealloc, "LiveOrderFlowService.deinit must leave zero active zombie streamTask")

        // Even a late post-dealloc start() with high generation cannot resurrect the stream
        await serviceProcessor.start(symbol: "BTC/USDT", config: updatedConfig, generation: 500)
        let hasTaskAfterLateStart = await serviceProcessor.hasActiveStreamTaskForTesting
        XCTAssertFalse(hasTaskAfterLateStart)
    }

    func testCFTCCOTPartialDataset503DoesNotNegativeCacheOrFreezeWarmCacheFor7Days() async throws {
        // Helper fixtures for Disaggregated (Gold 088691) and TFF (BTC 133741, ETH 146021)
        let disaggPayload: @Sendable (String) -> Data = { reportDate in
            """
            [
              {
                "cftc_contract_market_code": "088691",
                "market_and_exchange_names": "GOLD - COMMODITY EXCHANGE INC.",
                "report_date_as_yyyy_mm_dd": "\(reportDate)T00:00:00.000",
                "open_interest_all": "520000",
                "m_money_positions_long_all": "210000",
                "m_money_positions_short_all": "40000",
                "nonrept_positions_long_all": "50000",
                "nonrept_positions_short_all": "30000"
              }
            ]
            """.data(using: .utf8)!
        }
        let tffPayload: @Sendable (String) -> Data = { reportDate in
            """
            [
              {
                "cftc_contract_market_code": "133741",
                "market_and_exchange_names": "BITCOIN - CHICAGO MERCANTILE EXCHANGE",
                "report_date_as_yyyy_mm_dd": "\(reportDate)T00:00:00.000",
                "open_interest_all": "32000",
                "asset_mgr_positions_long": "14000",
                "asset_mgr_positions_short": "3000",
                "lev_money_positions_long": "6000",
                "lev_money_positions_short": "12000",
                "nonrept_positions_long_all": "2000",
                "nonrept_positions_short_all": "1500"
              },
              {
                "cftc_contract_market_code": "146021",
                "market_and_exchange_names": "ETHER - CHICAGO MERCANTILE EXCHANGE",
                "report_date_as_yyyy_mm_dd": "\(reportDate)T00:00:00.000",
                "open_interest_all": "18000",
                "asset_mgr_positions_long": "8000",
                "asset_mgr_positions_short": "2000",
                "lev_money_positions_long": "4000",
                "lev_money_positions_short": "1500",
                "nonrept_positions_long_all": "1000",
                "nonrept_positions_short_all": "1500"
              }
            ]
            """.data(using: .utf8)!
        }

        // Part A: Cold cache — Disagg 200 + TFF 503 MUST NOT negative-cache BTC ("133741"), and retry recovers cleanly
        let coldDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_s2_cot_cold_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: coldDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: coldDir) }

        let friAfterRelease = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 20, hour: 20, minute: 35))
        let coldClock = Sprint2MutableClock(friAfterRelease)
        let tffFailLock = OSAllocatedUnfairLock<Bool>(initialState: true)

        let coldTransport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("gpe5-46if") {
                if tffFailLock.withLock({ $0 }) {
                    throw NetworkAdapterError.httpStatus(503, "Socrata TFF transient 503")
                }
                return HTTPResponseData(data: tffPayload("2026-11-17"), statusCode: 200, headers: [:], serverDate: coldClock.now, latencyMs: 10)
            }
            return HTTPResponseData(data: disaggPayload("2026-11-17"), statusCode: 200, headers: [:], serverDate: coldClock.now, latencyMs: 10)
        }
        let coldAdapter = CFTCCOTAdapter(http: coldTransport, cacheDirectory: coldDir, nowProvider: { coldClock.now })

        let btcDuring503 = try await coldAdapter.records(for: "133741")
        XCTAssertTrue(btcDuring503.isEmpty)
        let isNegCached = await coldAdapter.isNegativelyCachedForTesting("133741")
        XCTAssertFalse(isNegCached, "Transient TFF 503 must NEVER insert valid BTC contract 133741 into unknownCodeExpiresAt")
        let coldTimestamps = await coldAdapter.lastFetchedTimestampsForTesting
        XCTAssertNotNil(coldTimestamps.disagg)
        XCTAssertNil(coldTimestamps.tff)

        // TFF recovers 1 minute later -> retry returns real BTC COT records!
        tffFailLock.withLock { $0 = false }
        coldClock.advance(by: 60)
        let btcRecovered = try await coldAdapter.records(for: "133741")
        XCTAssertEqual(btcRecovered.count, 1)
        XCTAssertEqual(btcRecovered[0].contractCode, "133741")

        // A genuinely unknown contract code IS negatively cached when TFF succeeds cleanly
        let unknownRes = try await coldAdapter.records(for: "999999")
        XCTAssertTrue(unknownRes.isEmpty)
        let unknownNegCached = await coldAdapter.isNegativelyCachedForTesting("999999")
        XCTAssertTrue(unknownNegCached)

        // Part B: Warm cache past Friday 20:30 UTC — Disagg 200 + TFF 503 updates Gold while keeping TFF stale (even across disk reload!)
        let warmDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_s2_cot_warm_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: warmDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: warmDir) }

        let thuWarm = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 19, hour: 18, minute: 0))
        let satAfterRecovery = Date(timeIntervalSince1970: makeUTCEpoch(year: 2026, month: 11, day: 21, hour: 12, minute: 0))
        let warmClock = Sprint2MutableClock(thuWarm)

        struct WarmServerMode: Sendable {
            var weekDate: String
            var failTFF: Bool
        }
        let modeLock = OSAllocatedUnfairLock<WarmServerMode>(initialState: WarmServerMode(weekDate: "2026-11-10", failTFF: false))

        let warmTransport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            let mode = modeLock.withLock { $0 }
            if url.contains("gpe5-46if") {
                if mode.failTFF {
                    throw NetworkAdapterError.httpStatus(503, "TFF outage at Friday release")
                }
                return HTTPResponseData(data: tffPayload(mode.weekDate), statusCode: 200, headers: [:], serverDate: warmClock.now, latencyMs: 10)
            }
            return HTTPResponseData(data: disaggPayload(mode.weekDate), statusCode: 200, headers: [:], serverDate: warmClock.now, latencyMs: 10)
        }
        let warmAdapter = CFTCCOTAdapter(http: warmTransport, cacheDirectory: warmDir, nowProvider: { warmClock.now })

        // Warm both datasets on Thursday with Week 1 (2026-11-10)
        let thuBTC = try await warmAdapter.records(for: "133741")
        XCTAssertEqual(thuBTC.count, 1)

        // Friday 20:35 UTC: Week 2 (2026-11-17) publishes; Disagg succeeds (Gold updates) while TFF returns 503
        warmClock.now = friAfterRelease
        modeLock.withLock { $0 = WarmServerMode(weekDate: "2026-11-17", failTFF: true) }
        let friGold = try await warmAdapter.records(for: "088691")
        XCTAssertEqual(friGold.count, 2, "Gold must receive the new Week 2 record")
        let warmTimestamps = await warmAdapter.lastFetchedTimestampsForTesting
        XCTAssertEqual(warmTimestamps.disagg?.timeIntervalSince1970 ?? 0, friAfterRelease.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(warmTimestamps.tff?.timeIntervalSince1970 ?? 0, thuWarm.timeIntervalSince1970, accuracy: 1.0, "Failed TFF must keep Thursday timestamp and stay stale")

        // Relaunch from persisted DiskCache on Saturday after TFF recovers
        warmClock.now = satAfterRecovery
        modeLock.withLock { $0 = WarmServerMode(weekDate: "2026-11-17", failTFF: false) }
        let relaunchedAdapter = CFTCCOTAdapter(http: warmTransport, cacheDirectory: warmDir, nowProvider: { warmClock.now })

        let callsBeforeSatGold = await warmTransport.requestCount()
        let satGold = try await relaunchedAdapter.records(for: "088691")
        XCTAssertEqual(satGold.count, 2)
        let callsAfterSatGold = await warmTransport.requestCount()
        XCTAssertEqual(callsAfterSatGold, callsBeforeSatGold, "Gold was already fetched after Friday 20:30 UTC and must serve from disk cache")

        // BTC (TFF) must recognize its persisted Thursday timestamp < Friday 20:30 UTC and refresh all TFF contracts!
        let satBTC = try await relaunchedAdapter.records(for: "133741")
        XCTAssertEqual(satBTC.count, 2, "TFF must NOT freeze for 7 days after a Friday partial outage")
        let callsAfterSatBTC = await warmTransport.requestCount()
        XCTAssertGreaterThan(callsAfterSatBTC, callsAfterSatGold)

        // ETH (also TFF) is now fresh and serves from cache with zero extra HTTP calls
        let satETH = try await relaunchedAdapter.records(for: "146021")
        XCTAssertEqual(satETH.count, 2)
        let callsAfterSatETH = await warmTransport.requestCount()
        XCTAssertEqual(callsAfterSatETH, callsAfterSatBTC)

        // Part C: Backward-compatible decode of legacy DiskCache JSON lacking per-dataset timestamp keys
        let legacyDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_s2_cot_legacy_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: legacyDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: legacyDir) }

        struct LegacyDiskCachePayload: Encodable {
            let fetchedAt: Date
            let recordsByContract: [String: [CFTCCOTRecord]]
        }
        let parsedLegacyBTC = try CFTCCOTAdapter.parseSocrataJSON(data: tffPayload("2026-11-17"), dataset: .tradersInFinancialFutures)
            .filter { $0.contractCode == "133741" }
        let legacyBlob = try JSONEncoder().encode(
            LegacyDiskCachePayload(fetchedAt: friAfterRelease, recordsByContract: ["133741": parsedLegacyBTC])
        )
        try legacyBlob.write(to: legacyDir.appendingPathComponent("confluence_cftc_cot_cache.json"))

        let neverCalledTransport = Sprint2MockHTTPTransport { _ in
            throw NetworkAdapterError.httpStatus(500, "Legacy cache must serve cleanly without hitting network")
        }
        let legacyAdapter = CFTCCOTAdapter(http: neverCalledTransport, cacheDirectory: legacyDir, nowProvider: { satAfterRecovery })
        let legacyBTC = try await legacyAdapter.records(for: "133741")
        XCTAssertEqual(legacyBTC.count, 1)
        let legacyCalls = await neverCalledTransport.requestCount()
        XCTAssertEqual(legacyCalls, 0)
        let legacyTimestamps = await legacyAdapter.lastFetchedTimestampsForTesting
        XCTAssertEqual(legacyTimestamps.disagg?.timeIntervalSince1970 ?? 0, friAfterRelease.timeIntervalSince1970, accuracy: 1.0)
        XCTAssertEqual(legacyTimestamps.tff?.timeIntervalSince1970 ?? 0, friAfterRelease.timeIntervalSince1970, accuracy: 1.0)
    }

    func testYahoo1DPostCloseRegularMarketTimeNormalizationFuturesRegularPeriodGuardAndNonFiniteCursors() async throws {
        // 1. AAPL 1D bar stamped at 16:00:00 EDT (with regularPeriod) -> normalized to (09:30 EDT, 16:00 EDT), isClosed == true at 16:05 EDT
        let openTue = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 9, minute: 30)
        let closeTue = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 16, minute: 0)
        let serverNowAfterClose = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 16, minute: 5)

        let aaplPostCloseExactJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "AAPL",
                  "instrumentType": "EQUITY",
                  "exchangeTimezoneName": "America/New_York",
                  "currentTradingPeriod": {
                    "regular": { "start": \(Int64(openTue)), "end": \(Int64(closeTue)) }
                  }
                },
                "timestamp": [\(Int64(closeTue))],
                "indicators": {
                  "quote": [
                    { "open": [220.0], "high": [225.0], "low": [219.0], "close": [224.0], "volume": [50000000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let aaplExact = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: aaplPostCloseExactJSON,
            timeframe: .d1,
            marketClass: .stocks,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "AAPL"
        )
        XCTAssertEqual(aaplExact.count, 1)
        XCTAssertEqual(aaplExact[0].openTimeEpochSeconds, openTue, accuracy: 1.0)
        XCTAssertEqual(aaplExact[0].closeTimeEpochSeconds, closeTue, accuracy: 1.0)
        XCTAssertTrue(aaplExact[0].isClosed, "16:00:00 ET regularMarketTime must close immediately at 16:05 ET (not +24h)")

        // 2. AAPL 1D bar stamped at 16:00:01 EDT (without regularPeriod metadata) -> still normalizes to (09:30 EDT, 16:00 EDT), isClosed == true
        let aaplPostClosePlus1JSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "AAPL",
                  "instrumentType": "EQUITY",
                  "exchangeTimezoneName": "America/New_York"
                },
                "timestamp": [\(Int64(closeTue) + 1)],
                "indicators": {
                  "quote": [
                    { "open": [220.0], "high": [225.0], "low": [219.0], "close": [224.0], "volume": [50000000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let aaplPlus1 = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: aaplPostClosePlus1JSON,
            timeframe: .d1,
            marketClass: .stocks,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "AAPL"
        )
        XCTAssertEqual(aaplPlus1.count, 1)
        XCTAssertEqual(aaplPlus1[0].openTimeEpochSeconds, openTue, accuracy: 1.0)
        XCTAssertEqual(aaplPlus1[0].closeTimeEpochSeconds, closeTue, accuracy: 1.0)
        XCTAssertTrue(aaplPlus1[0].isClosed, "16:00:01 ET regularMarketTime must normalize to exact RTH bounds")

        // 3. Black Friday (Nov 28, 2025 EST) early-close 1D bar stamped at 13:00:00 EST -> (09:30 EST, 13:00 EST), isClosed == true at 13:05 EST
        let openBF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 9, minute: 30)
        let closeBF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 13, minute: 0)
        let serverNowBF = makeNYEpoch(year: 2025, month: 11, day: 28, hour: 13, minute: 5)

        let spyBFPostCloseJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "SPY",
                  "instrumentType": "ETF",
                  "exchangeTimezoneName": "America/New_York"
                },
                "timestamp": [\(Int64(closeBF))],
                "indicators": {
                  "quote": [
                    { "open": [590.0], "high": [594.0], "low": [589.5], "close": [593.5], "volume": [22000000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let spyBF = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: spyBFPostCloseJSON,
            timeframe: .d1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowBF,
            yahooSymbol: "SPY",
            isCashEquityETF: true
        )
        XCTAssertEqual(spyBF.count, 1)
        XCTAssertEqual(spyBF[0].openTimeEpochSeconds, openBF, accuracy: 1.0)
        XCTAssertEqual(spyBF[0].closeTimeEpochSeconds, closeBF, accuracy: 1.0)
        XCTAssertTrue(spyBF[0].isClosed, "Black Friday 13:00:00 EST regularMarketTime must close immediately at 13:05 EST")

        // 4. CME Futures (ES=F) WITH meta.currentTradingPeriod.regular populated MUST NOT be RTH-clamped on 1D or 1H
        let es1530 = makeNYEpoch(year: 2025, month: 10, day: 14, hour: 15, minute: 30)
        let esWithRegular1DJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "ES=F",
                  "instrumentType": "FUTURE",
                  "exchangeTimezoneName": "America/New_York",
                  "currentTradingPeriod": {
                    "regular": { "start": \(Int64(openTue)), "end": \(Int64(closeTue)) }
                  }
                },
                "timestamp": [\(Int64(openTue))],
                "indicators": {
                  "quote": [
                    { "open": [5800.0], "high": [5830.0], "low": [5790.0], "close": [5820.0], "volume": [1200000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let es1D = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: esWithRegular1DJSON,
            timeframe: .d1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "ES=F"
        )
        XCTAssertEqual(es1D.count, 1)
        XCTAssertEqual(es1D[0].closeTimeEpochSeconds, openTue + 86_400, accuracy: 1.0, "Futures 1D must NEVER be clamped to cash RTH regularPeriod")
        XCTAssertFalse(es1D[0].isClosed)

        let esWithRegular1HJSON = """
        {
          "chart": {
            "result": [
              {
                "meta": {
                  "symbol": "ES=F",
                  "instrumentType": "FUTURE",
                  "exchangeTimezoneName": "America/New_York",
                  "currentTradingPeriod": {
                    "regular": { "start": \(Int64(openTue)), "end": \(Int64(closeTue)) }
                  }
                },
                "timestamp": [\(Int64(es1530))],
                "indicators": {
                  "quote": [
                    { "open": [5810.0], "high": [5825.0], "low": [5805.0], "close": [5820.0], "volume": [150000] }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        let es1H = try TradFiOHLCVRouter.parseYahooChartJSON(
            data: esWithRegular1HJSON,
            timeframe: .h1,
            marketClass: .indices,
            serverNowEpochSeconds: serverNowAfterClose,
            yahooSymbol: "ES=F"
        )
        XCTAssertEqual(es1H.count, 1)
        XCTAssertEqual(es1H[0].closeTimeEpochSeconds, es1530 + 3_600, accuracy: 1.0, "Futures 1H must NEVER be clamped to cash RTH 16:00 ET")
        XCTAssertFalse(es1H[0].isClosed)

        // 5. Non-finite pagination cursors (.nan / .infinity) must never trap Int64 conversion in TradFi or Crypto routers
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let validBinance = #"[[1760011200000,"60000","60500","59800","60400","120.5",1760014799999]]"#
        let safeTransport = Sprint2MockHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("binance.vision") {
                return HTTPResponseData(data: Data(validBinance.utf8), statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: 1_760_020_000), latencyMs: 10)
            }
            return HTTPResponseData(data: aaplPostCloseExactJSON, statusCode: 200, headers: [:], serverDate: Date(timeIntervalSince1970: serverNowAfterClose), latencyMs: 10)
        }
        let tradFiRouter = TradFiOHLCVRouter(http: safeTransport)
        let cryptoRouter = CryptoOHLCVRouter(http: safeTransport)
        _ = try await tradFiRouter.fetchCandles(asset: spy, timeframe: .d1, preference: .yahooFinance, endTimeEpochSeconds: .nan)
        _ = try await cryptoRouter.fetchCandles(asset: btc, timeframe: .h1, endTimeEpochSeconds: .infinity, primary: .binanceVision)
    }

    func testSprint2Iter2PolishesJSONExtractorRSSInequalitiesAndBybitZeroMutationOnStaleSeq() throws {
        // 1. AIJudgeClient.extractJSONObjectString: partial prose fragment before real ReflexJudgment
        let partialProsePrefix = """
        Note: {"regime":"trending"} -> {"regime":"trending","direction":"long","setup_quality":3,"confidence":0.86,"risk_state":"safe","agree":true,"catalyst_bias":"bullish","invalidation_check":"Breaks below 59000."}
        """
        let extractedFromPartial = OpenAICompatibleJudgeClient.extractJSONObjectString(from: partialProsePrefix)
        let decodedPartial = try JSONDecoder().decode(ReflexJudgment.self, from: Data(extractedFromPartial.utf8))
        XCTAssertTrue(decodedPartial.isSchemaValid())
        XCTAssertEqual(decodedPartial.setupQuality, 3)

        // 2. AIJudgeClient.extractJSONObjectString: unmatched leading `{` in prose before real JSON
        let unmatchedBraceProse = """
        Setup {note
        {"regime":"mean_reverting","direction":"short","setup_quality":2,"confidence":0.82,"risk_state":"safe","agree":true,"catalyst_bias":"bearish","invalidation_check":"Close above 61500."}
        """
        let extractedFromUnmatched = OpenAICompatibleJudgeClient.extractJSONObjectString(from: unmatchedBraceProse)
        let decodedUnmatched = try JSONDecoder().decode(ReflexJudgment.self, from: Data(extractedFromUnmatched.utf8))
        XCTAssertTrue(decodedUnmatched.isSchemaValid())
        XCTAssertEqual(decodedUnmatched.direction, .short)
        XCTAssertEqual(decodedUnmatched.setupQuality, 2)

        // 3. SimpleRSSParser: preserves decoded mathematical inequalities (< / >) and excludes raw XHTML <script>/<style>
        let refNow = makeUTCEpoch(year: 2026, month: 5, day: 6, hour: 12, minute: 0)
        let rssInequalityXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <item>
            <title>CPI &lt; 3.0% and &gt; 2.5% today</title>
            <link>https://example.com/cpi</link>
            <description><p>Core CPI &lt; 3.0% and &gt; 2.5%.</p><script>window.evil=1;</script><style>.ad{display:none}</style><p>Bonds rally.</p></description>
            <pubDate>Tue, 5 May 2026 14:30:00 GMT</pubDate>
          </item>
        </channel></rss>
        """.data(using: .utf8)!

        let rssItems = SimpleRSSParser(sourceName: "MacroWire", nowEpochSeconds: refNow).parse(data: rssInequalityXML)
        XCTAssertEqual(rssItems.count, 1)
        XCTAssertEqual(rssItems[0].title, "CPI < 3.0% and > 2.5% today")
        XCTAssertEqual(rssItems[0].summary, "Core CPI < 3.0% and > 2.5%. Bonds rally.")
        XCTAssertEqual(
            SimpleRSSParser.stripHTMLAndDecodeEntities("CPI < 3.0% and > 2.5% <b>today</b> <!-- comment -->"),
            "CPI < 3.0% and > 2.5% today"
        )

        // 4. BybitOrderBookState: out-of-order seq <= lastSeq leaves lastUpdateId & book completely unmutated
        var book = BybitOrderBookState()
        _ = book.apply(
            isSnapshot: true,
            seq: 100,
            updateId: 10,
            bidChanges: [.upsert(price: 100.0, quantity: 5.0)],
            askChanges: [.upsert(price: 101.0, quantity: 5.0)]
        )
        let rejectedOutOfOrder = book.apply(
            isSnapshot: false,
            seq: 99,
            updateId: 12,
            bidChanges: [.upsert(price: 100.5, quantity: 9.0)],
            askChanges: []
        )
        XCTAssertFalse(rejectedOutOfOrder.didUpdate)
        XCTAssertFalse(rejectedOutOfOrder.needsResync)
        XCTAssertEqual(book.lastUpdateId, 10, "Rejected out-of-order seq frame must NOT mutate lastUpdateId")
        XCTAssertEqual(book.lastSeq, 100)
        XCTAssertNil(book.bids[100.5])

        // Subsequent in-order updateId=11, seq=101 must apply cleanly without false rejection!
        let nextValid = book.apply(
            isSnapshot: false,
            seq: 101,
            updateId: 11,
            bidChanges: [.upsert(price: 100.2, quantity: 4.0)],
            askChanges: []
        )
        XCTAssertTrue(nextValid.didUpdate)
        XCTAssertFalse(nextValid.needsResync)
        XCTAssertEqual(book.lastUpdateId, 11)
        XCTAssertEqual(book.lastSeq, 101)

        // 5. WallBucketKey guards non-finite and non-positive prices without trapping
        for badPrice in [Double.nan, Double.infinity, -Double.infinity, 0.0, -42.5] {
            let key = WallPersistenceTracker.WallBucketKey(isBid: true, price: badPrice)
            XCTAssertEqual(key.logBucket, Int64.min)
        }
    }
}
