import Foundation
import os
import Security
import SwiftData
import SwiftUI
import XCTest
@testable import Confluence
import SignalEngine

/// Shared isolated `AppSettingsStore` factory backed by a fresh unique `UserDefaults` suite.
/// Prevents any test in `ConfluenceTests` from reading or mutating `UserDefaults.standard`.
@MainActor
internal func makeIsolatedSettingsStore() -> (store: AppSettingsStore, defaults: UserDefaults, suiteName: String) {
    let suiteName = "com.bilal.confluence.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    return (AppSettingsStore(defaults: defaults), defaults, suiteName)
}

// MARK: - Swift 6 Concurrency-Safe Test Doubles

private final class StubHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> HTTPResponseData

    private let lock = OSAllocatedUnfairLock(initialState: [URLRequest]())
    private let handler: Handler
    private let skew: TimeInterval

    init(clockSkew: TimeInterval = 0.0, handler: @escaping Handler) {
        self.skew = clockSkew
        self.handler = handler
    }

    var recordedRequests: [URLRequest] {
        lock.withLock { $0 }
    }

    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
        lock.withLock { $0.append(request) }
        return try handler(request)
    }

    func estimatedClockSkewSeconds() async -> TimeInterval {
        skew
    }
}

private final class AsyncStubHTTPTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) async throws -> HTTPResponseData

    private let handler: Handler

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
        try await handler(request)
    }

    func estimatedClockSkewSeconds() async -> TimeInterval {
        0.0
    }
}

private final class ZeroCoverageURLProtocolStub: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private struct State {
        var handler: Handler?
        var requestCount: Int = 0
    }

    private static let stateLock = OSAllocatedUnfairLock(initialState: State())

    static func install(_ handler: @escaping Handler) {
        stateLock.withLock {
            $0.handler = handler
            $0.requestCount = 0
        }
    }

    static func reset() {
        stateLock.withLock {
            $0.handler = nil
            $0.requestCount = 0
        }
    }

    static var requestCount: Int {
        stateLock.withLock { $0.requestCount }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let handler = Self.stateLock.withLock { state -> Handler? in
            state.requestCount += 1
            return state.handler
        }
        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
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

/// Direct unit coverage for zero-coverage Data/Networking/Live adapters, theme tokens,
/// Track 4A background `@ModelActor` persistence & corruption recovery, and Track 4B extracted collaborators.
final class ZeroCoverageDataAndThemeTests: XCTestCase {

    // MARK: - 1. URLSessionHTTPClient (429 Fast-Fail, Clock Skew, Offline, Secret Redaction)

    func testURLSessionHTTPClientRetryAfterFastFailClockSkewOfflineAndRedaction() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ZeroCoverageURLProtocolStub.self]
        let session = URLSession(configuration: cfg)
        let client = URLSessionHTTPClient(session: session)
        defer { ZeroCoverageURLProtocolStub.reset() }

        // 1a. 429 with Retry-After: 60 (> maxInlineRetryWaitSeconds) MUST fast-fail in 1 attempt without sleeping
        ZeroCoverageURLProtocolStub.install { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: "HTTP/1.1",
                headerFields: ["Retry-After": "60"]
            )!
            return (resp, Data("rate limited".utf8))
        }
        let rateReq = URLRequest(url: URL(string: "https://data-api.binance.vision/api/v3/ping")!)
        do {
            _ = try await client.send(rateReq, maxRetries: 2)
            XCTFail("Expected rateLimited error")
        } catch let NetworkAdapterError.rateLimited(retryAfterSeconds: wait) {
            XCTAssertEqual(wait ?? 0, 60.0, accuracy: 0.1)
            XCTAssertEqual(ZeroCoverageURLProtocolStub.requestCount, 1, "Long Retry-After > 8s must fast-fail without retry hammering")
        }

        // 1b. 400 body containing API key MUST be scrubbed by SecretRedactor
        ZeroCoverageURLProtocolStub.install { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (resp, Data("Bad request with key sk-1234567890abcdefghijklmnop".utf8))
        }
        do {
            _ = try await client.send(rateReq, maxRetries: 2)
            XCTFail("Expected httpStatus(400)")
        } catch let NetworkAdapterError.httpStatus(code, detail) {
            XCTAssertEqual(code, 400)
            XCTAssertFalse(detail.contains("sk-1234567890"))
            XCTAssertTrue(detail.contains("[REDACTED_API_KEY]"))
            XCTAssertEqual(ZeroCoverageURLProtocolStub.requestCount, 1, "Non-retryable 400 must not retry")
        }

        // 1c. URLError(.notConnectedToInternet) surfaces structured .transportOffline
        ZeroCoverageURLProtocolStub.install { _ in
            throw URLError(.notConnectedToInternet)
        }
        do {
            _ = try await client.send(rateReq, maxRetries: 2)
            XCTFail("Expected transportOffline")
        } catch let err as NetworkAdapterError {
            XCTAssertTrue(err.isOfflineTransportError)
        }

        // 1d. Authoritative host updates clock skew; stale CDN Age and non-authoritative host are rejected
        let serverNow = Date().addingTimeInterval(4.0)
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let dateHeader = df.string(from: serverNow)

        ZeroCoverageURLProtocolStub.install { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Date": dateHeader, "Age": "0"]
            )!
            return (resp, Data("{}".utf8))
        }
        let okRes = try await client.send(rateReq, maxRetries: 0)
        XCTAssertNotNil(okRes.verifiedClockSkewSeconds)
        let skew = await client.estimatedClockSkewSeconds()
        XCTAssertGreaterThan(skew, 1.0)

        // Stale CDN Age: 90 rejected
        ZeroCoverageURLProtocolStub.install { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Date": dateHeader, "Age": "90"]
            )!
            return (resp, Data("{}".utf8))
        }
        let staleRes = try await client.send(rateReq, maxRetries: 0)
        XCTAssertNil(staleRes.verifiedClockSkewSeconds, "Stale CDN Age > 10s must not produce verifiedClockSkewSeconds")

        // RFC-1035 hostname & Retry-After parser guards
        XCTAssertTrue(URLSessionHTTPClient.isAuthoritativeClockHost("data-api.binance.vision"))
        XCTAssertTrue(URLSessionHTTPClient.isAuthoritativeClockHost("www.okx.com."))
        XCTAssertFalse(URLSessionHTTPClient.isAuthoritativeClockHost("evil-okx.com"))
        XCTAssertFalse(URLSessionHTTPClient.isAuthoritativeClockHost("..okx.com"))
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds(""))
        XCTAssertEqual(URLSessionHTTPClient.parseAgeHeaderSeconds(nil), 0.0)
        XCTAssertEqual(URLSessionHTTPClient.parseRetryAfterSeconds("45"), 45.0)
        let futureRetry = URLSessionHTTPClient.parseRetryAfterSeconds(dateHeader, now: serverNow.addingTimeInterval(-30))
        XCTAssertEqual(futureRetry ?? 0, 30.0, accuracy: 2.0)
    }

    // MARK: - 2. KeychainStore Read/Strict/Symmetric-Key Preservation & Error Surfacing

    func testKeychainStoreRoundTripSymmetricKeyAndErrorSurfacing() async throws {
        let isolatedService = "com.bilal.confluence.test.keychain.\(UUID().uuidString)"

        // 2a. All SecretKey cases have unique non-empty reverse-DNS identifiers
        let rawKeys = SecretKey.allCases.map(\.rawValue)
        XCTAssertEqual(Set(rawKeys).count, SecretKey.allCases.count)
        XCTAssertTrue(rawKeys.allSatisfy { $0.hasPrefix("com.bilal.confluence.secret.") })

        // 2b. Missing item (errSecItemNotFound) -> nil without unexpected error
        let missingKC = KeychainStore(service: isolatedService) { _, _ in
            (status: errSecItemNotFound, data: nil)
        }
        let empty = try await missingKC.readStrict(.geminiAPIKey)
        XCTAssertNil(empty)
        let missingHasVal = await missingKC.hasValue(for: .geminiAPIKey)
        XCTAssertFalse(missingHasVal)
        let missingErr = await missingKC.lastUnexpectedReadStatus
        XCTAssertNil(missingErr)

        // 2c. Valid secret & 32-byte symmetric key read via deterministic rawReader (unsigned Simulator safe)
        let fixedAESKey = Data(repeating: 0xAB, count: 32)
        let populatedKC = KeychainStore(service: isolatedService) { _, account in
            if account == SecretKey.geminiAPIKey.rawValue {
                return (status: errSecSuccess, data: Data("test-secret-value-123".utf8))
            }
            if account == KeychainStore.tvCookieVaultAESKeyAccount {
                return (status: errSecSuccess, data: fixedAESKey)
            }
            if account == SecretKey.openrouterAPIKey.rawValue {
                return (status: errSecSuccess, data: Data([0xFF, 0xFE]))
            }
            return (status: errSecItemNotFound, data: nil)
        }
        let readVal = await populatedKC.read(.geminiAPIKey)
        let strictVal = try await populatedKC.readStrict(.geminiAPIKey)
        let hasVal = await populatedKC.hasValue(for: .geminiAPIKey)
        XCTAssertEqual(readVal, "test-secret-value-123")
        XCTAssertEqual(strictVal, "test-secret-value-123")
        XCTAssertTrue(hasVal)

        let existingKey = try await populatedKC.readOrCreateSymmetricKeyData()
        XCTAssertEqual(existingKey, fixedAESKey, "readOrCreateSymmetricKeyData must return existing 32-byte key untouched")

        do {
            _ = try await populatedKC.readStrict(.openrouterAPIKey)
            XCTFail("Expected KeychainError.invalidUTF8 for non-UTF8 payload")
        } catch let err as KeychainError {
            XCTAssertEqual(err, .invalidUTF8)
            XCTAssertNotNil(err.errorDescription)
        }

        // 2d. Unexpected OSStatus (errSecInteractionNotAllowed) propagates in readStrict & readOrCreateSymmetricKeyData
        //     (proving transient lock errors NEVER overwrite an existing symmetric key) and records lastUnexpectedReadStatus
        let lockedKC = KeychainStore(service: isolatedService) { _, _ in
            (status: errSecInteractionNotAllowed, data: nil)
        }
        do {
            _ = try await lockedKC.readStrict(.deepseekAPIKey)
            XCTFail("Expected KeychainError.osStatus(errSecInteractionNotAllowed)")
        } catch let KeychainError.osStatus(code) {
            XCTAssertEqual(code, errSecInteractionNotAllowed)
        }
        do {
            _ = try await lockedKC.readOrCreateSymmetricKeyData()
            XCTFail("readOrCreateSymmetricKeyData must propagate lock errors instead of overwriting existing keys")
        } catch let KeychainError.osStatus(code) {
            XCTAssertEqual(code, errSecInteractionNotAllowed)
        }

        let nonThrowing = await lockedKC.read(.deepseekAPIKey)
        XCTAssertNil(nonThrowing)
        let recordedStatus = await lockedKC.lastUnexpectedReadStatus
        XCTAssertEqual(recordedStatus, errSecInteractionNotAllowed)
        await lockedKC.clearLastUnexpectedReadStatus()
        let clearedStatus = await lockedKC.lastUnexpectedReadStatus
        XCTAssertNil(clearedStatus)

        // 2e. Live Keychain round-trip when signed entitlements are available; unsigned CI Simulator returns -34018 cleanly
        let liveKC = KeychainStore(service: isolatedService)
        do {
            try await liveKC.save("  live-roundtrip-token  ", for: .finnhubAPIKey)
            let liveRead = try await liveKC.readStrict(.finnhubAPIKey)
            XCTAssertEqual(liveRead, "live-roundtrip-token")
            try await liveKC.save("   ", for: .finnhubAPIKey)
            let afterBlankClear = try await liveKC.readStrict(.finnhubAPIKey)
            XCTAssertNil(afterBlankClear)
            try await liveKC.delete(.finnhubAPIKey)
        } catch let KeychainError.osStatus(code) where code == errSecMissingEntitlement {
            // Expected on unsigned Simulator (`CODE_SIGNING_ALLOWED=NO`)
            XCTAssertEqual(code, errSecMissingEntitlement)
        }
    }

    // MARK: - 3. CryptoOHLCVRouter Failover, Offline Short-Circuit & Kraken Paging Skip

    func testCryptoOHLCVRouterFailoverOfflineShortCircuitAndPagingSkip() async throws {
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let baseMs: Int64 = 1_783_296_000_000 // Mon 2026-07-06T00:00:00Z
        let serverNowDate = Date(timeIntervalSince1970: 1_783_320_000)

        let okxBody = """
        {
          "code": "0",
          "msg": "",
          "data": [
            ["\(baseMs + 3_600_000)", "60100", "60500", "60000", "60400", "120", "0", "0", "1"],
            ["\(baseMs)", "60000", "60200", "59900", "60100", "100", "0", "0", "1"]
          ]
        }
        """

        // 3a. Binance 500 -> OKX 200 fallback
        let fallbackHTTP = StubHTTPTransport { req in
            let host = req.url?.host ?? ""
            if host.contains("binance") {
                throw NetworkAdapterError.httpStatus(500, "Upstream error")
            }
            return HTTPResponseData(
                data: Data(okxBody.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: serverNowDate,
                latencyMs: 25.0
            )
        }
        let router = CryptoOHLCVRouter(http: fallbackHTTP)
        let res = try await router.fetchCandles(asset: btc, timeframe: .h1, limit: 2, primary: .binanceVision)
        XCTAssertEqual(res.providerName, "OKX")
        XCTAssertTrue(res.didFallback)
        XCTAssertEqual(res.candles.count, 2)
        XCTAssertLessThan(res.candles[0].openTimeEpochSeconds, res.candles[1].openTimeEpochSeconds)

        // 3b. Offline error short-circuits immediately (only 1 attempt, zero futile cascade)
        let offlineHTTP = StubHTTPTransport { _ in
            throw NetworkAdapterError.transportOffline(urlErrorCode: NSURLErrorNotConnectedToInternet, detail: "Offline")
        }
        let offlineRouter = CryptoOHLCVRouter(http: offlineHTTP)
        do {
            _ = try await offlineRouter.fetchCandles(asset: btc, timeframe: .h1, primary: .auto)
            XCTFail("Expected offline error")
        } catch let err as NetworkAdapterError {
            XCTAssertTrue(err.isOfflineTransportError)
            XCTAssertEqual(offlineHTTP.recordedRequests.count, 1, "Offline error must short-circuit before trying fallback venues")
        }

        // 3c. Kraken skipped cleanly when endTimeEpochSeconds != nil (paging), falling directly to Binance without didFallback
        let binanceBody = """
        [
          [\(baseMs), "60000", "60200", "59900", "60100", "100", \(baseMs + 3_599_999)]
        ]
        """
        let pagingHTTP = StubHTTPTransport { req in
            XCTAssertFalse((req.url?.host ?? "").contains("kraken"), "Kraken must be skipped for endTime paging")
            return HTTPResponseData(
                data: Data(binanceBody.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: serverNowDate,
                latencyMs: 20.0
            )
        }
        let pagingRouter = CryptoOHLCVRouter(http: pagingHTTP)
        let paged = try await pagingRouter.fetchCandles(
            asset: btc,
            timeframe: .h1,
            limit: 1,
            endTimeEpochSeconds: 1_783_310_000,
            primary: .kraken
        )
        XCTAssertEqual(paged.providerName, "Binance Vision")
        XCTAssertFalse(paged.didFallback, "Skipping Kraken for paging must not flag didFallback")
    }

    // MARK: - 4. OKXPositioningAdapter 1Dutc Normalization, Partial Degradation & Cache

    func testOKXPositioningAdapterPeriodNormalizationPartialDegradationAndCaching() async throws {
        let stub = StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("funding-rate-history") {
                throw NetworkAdapterError.httpStatus(503, "Temp unavailable")
            }
            if url.contains("public/open-interest") {
                throw NetworkAdapterError.httpStatus(503, "Temp unavailable")
            }
            if url.contains("funding-rate") {
                let body = #"{"code":"0","data":[{"fundingRate":"0.00025","nextFundingTime":"1783324800000"}]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 15)
            }
            if url.contains("open-interest-history") {
                XCTAssertTrue(url.contains("period=1Dutc"), "OKX daily OI MUST normalize 1D -> 1Dutc, got \(url)")
                let body = #"{"code":"0","data":[["1783296000000","50000","500","3000000000"],["1783209600000","52000","520","3120000000"]]}"#
                return HTTPResponseData(data: Data(body.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 15)
            }
            throw NetworkAdapterError.invalidURL(url)
        }

        let adapter = OKXPositioningAdapter(http: stub)
        let snap = try await adapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1D")
        XCTAssertEqual(snap.currentFundingRate, 0.00025, accuracy: 1e-9)
        XCTAssertEqual(snap.openInterestHistory.count, 2)
        XCTAssertEqual(snap.openInterestHistory.first?.period, "1Dutc")
        let countAfterFirst = stub.recordedRequests.count
        XCTAssertEqual(countAfterFirst, 4)

        // Second call within TTL hits cache (zero new HTTP requests)
        let cached = try await adapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1D", forceRefresh: false)
        XCTAssertEqual(cached.currentFundingRate, snap.currentFundingRate)
        XCTAssertEqual(stub.recordedRequests.count, countAfterFirst)

        // Forced refresh bypasses cache
        _ = try await adapter.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1D", forceRefresh: true)
        XCTAssertEqual(stub.recordedRequests.count, countAfterFirst + 4)
    }

    // MARK: - 5. BreakingNewsService & SimpleRSSParser

    func testBreakingNewsServiceRSSHTMLStrippingHackerNewsFilterAndFearGreedFallback() async {
        let nowSec = Date().timeIntervalSince1970
        let iso = ISO8601DateFormatter()
        let recentISO = iso.string(from: Date(timeIntervalSince1970: nowSec - 600))
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.timeZone = TimeZone(secondsFromGMT: 0)
        df.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        let recentRFC = df.string(from: Date(timeIntervalSince1970: nowSec - 300))

        // 5a. Direct SimpleRSSParser HTML/script stripping, entity decoding & bad-date dropping
        let rssXML = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel>
          <item>
            <title><![CDATA[Bitcoin &amp; Gold rally &#39;sharply&#39; &mdash; ETF inflows]]></title>
            <link>https://example.com/news/1</link>
            <description><![CDATA[<script>alert(1)</script><p>Institutional <b>buying</b> surges.</p>]]></description>
            <pubDate>\(recentRFC)</pubDate>
          </item>
          <item>
            <title>Undated stale rumor</title>
            <link>https://example.com/news/2</link>
            <pubDate>not-a-valid-date</pubDate>
          </item>
        </channel></rss>
        """
        let rssParser = SimpleRSSParser(sourceName: "CoinDesk", nowEpochSeconds: nowSec)
        let rssItems = rssParser.parse(data: Data(rssXML.utf8))
        XCTAssertEqual(rssItems.count, 1, "Unparseable pubDate item must be dropped rather than fabricating Date()")
        XCTAssertEqual(rssItems[0].title, "Bitcoin & Gold rally 'sharply' — ETF inflows")
        XCTAssertFalse((rssItems[0].summary ?? "").contains("alert(1)"))
        XCTAssertFalse((rssItems[0].summary ?? "").contains("<b>"))
        XCTAssertTrue((rssItems[0].summary ?? "").contains("Institutional buying surges."))

        // 5b. BreakingNewsService filters out Hacker News & falls back to Alternative.me Fear & Greed
        let biquoteNewsJSON = """
        [
          {
            "title": "Show HN: My side project compiler",
            "description": "Unrelated tech link",
            "url": "https://news.ycombinator.com/1",
            "publisher": "Hacker News",
            "publishedDate": "\(recentISO)"
          },
          {
            "title": "Federal Reserve signals rate cut path as inflation cools",
            "description": "Treasury yields fall",
            "url": "https://example.com/fed",
            "publisher": "Reuters",
            "publishedDate": "\(recentISO)"
          }
        ]
        """
        let altFGJSON = """
        {"data":[{"value":"72","value_classification":"Greed","timestamp":"\(Int(nowSec - 120))"}]}
        """

        let stub = StubHTTPTransport { req in
            let url = req.url?.absoluteString ?? ""
            if url.contains("biquote.io/api/news/market") {
                return HTTPResponseData(data: Data(biquoteNewsJSON.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            }
            if url.contains("cryptocurrency.cv/api/fear-greed") {
                throw NetworkAdapterError.httpStatus(502, "Gateway error")
            }
            if url.contains("api.alternative.me/fng") {
                return HTTPResponseData(data: Data(altFGJSON.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            }
            if url.contains("coindesk") {
                return HTTPResponseData(data: Data(rssXML.utf8), statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
            }
            throw NetworkAdapterError.httpStatus(404, "Not mocked")
        }

        let newsService = BreakingNewsService(http: stub)
        let result = await newsService.fetchNewsAndSentiment(finnhubAPIKey: nil)
        XCTAssertFalse(result.items.contains { $0.source == "Hacker News" }, "Hacker News items must be filtered out")
        XCTAssertTrue(result.items.contains { $0.title.contains("Federal Reserve") })
        XCTAssertTrue(result.items.contains { $0.title.contains("Bitcoin & Gold") })
        XCTAssertEqual(result.fearGreed?.source, "Alternative.me")
        XCTAssertEqual(result.fearGreed?.value, 72)
    }

    // MARK: - 6. LiveOrderFlowService Parsers, Bybit State, Wall Hysteresis & Crypto-Only Lifecycle

    @MainActor
    func testLiveOrderFlowParsersBybitDeltaWallPersistenceAndLifecycle() async {
        // 6a. OKX & Binance WebSocket parsers
        XCTAssertEqual(LiveOrderFlowParser.parseOKXMessage("pong", underlying: "BTC-USDT"), .pong)
        let okxErr = LiveOrderFlowParser.parseOKXMessage(#"{"event":"error","code":"60012","msg":"Invalid"}"#, underlying: "BTC-USDT")
        XCTAssertEqual(okxErr, .subscriptionError(code: "60012", message: "Invalid"))

        let okxBooks = LiveOrderFlowParser.parseOKXMessage(
            #"{"arg":{"channel":"books5"},"data":[{"bids":[["60000","2.5"]],"asks":[["60010","1.5"]]}]}"#,
            underlying: "BTC-USDT"
        )
        if case .books5(let bids, let asks) = okxBooks {
            XCTAssertEqual(bids.first?.price, 60_000)
            XCTAssertEqual(asks.first?.price, 60_010)
        } else {
            XCTFail("Expected OKX books5 event")
        }

        let binanceAgg = LiveOrderFlowParser.parseBinanceMessage(
            #"{"stream":"1000pepeusdt@aggTrade","data":{"p":"10.0","q":"2.0","m":false,"T":1783296000000}}"#,
            expectedSymbol: "1000PEPEUSDT",
            priceDivisor: 1_000.0
        )
        if case .trade(let trade) = binanceAgg {
            XCTAssertEqual(trade.price, 0.01, accuracy: 1e-9)
            XCTAssertEqual(trade.quantity, 2_000.0, accuracy: 1e-6)
            XCTAssertTrue(trade.isAggressiveBuy)
        } else {
            XCTFail("Expected scaled Binance aggTrade")
        }

        // 6b. BybitOrderBookState: snapshot -> delta -> out-of-order rejection -> gap resync -> crossed book prune
        var book = BybitOrderBookState()
        let snapRes = book.apply(
            isSnapshot: true,
            seq: 100,
            updateId: 10,
            bidChanges: [.upsert(price: 100.0, quantity: 5.0)],
            askChanges: [.upsert(price: 101.0, quantity: 4.0)]
        )
        XCTAssertTrue(snapRes.didUpdate)
        XCTAssertFalse(snapRes.needsResync)

        // Out-of-order rejected without mutating lastSeq/lastUpdateId
        let staleDelta = book.apply(
            isSnapshot: false,
            seq: 99,
            updateId: 9,
            bidChanges: [.upsert(price: 99.0, quantity: 10.0)],
            askChanges: []
        )
        XCTAssertFalse(staleDelta.didUpdate)
        XCTAssertEqual(book.lastSeq, 100)
        XCTAssertEqual(book.lastUpdateId, 10)

        // Crossed book (new bid 102.0 >= resting ask 101.0) immediately prunes crossed ask & flags resync
        let crossed = book.apply(
            isSnapshot: false,
            seq: 101,
            updateId: 11,
            bidChanges: [.upsert(price: 102.0, quantity: 6.0)],
            askChanges: []
        )
        XCTAssertTrue(crossed.didUpdate)
        XCTAssertTrue(crossed.needsResync)
        XCTAssertTrue(crossed.didPruneCrossedLevels)
        XCTAssertNil(book.asks[101.0], "Resting ask crossed by new bid must be pruned immediately")

        // 6c. WallPersistenceTracker: 6.0s confirmation + 1.5s flicker hysteresis + >1.5s spoof eviction
        var tracker = WallPersistenceTracker()
        let bidsWithWall = [
            OrderBookLevel(price: 60_000, quantity: 10.0),
            OrderBookLevel(price: 59_990, quantity: 10.0),
            OrderBookLevel(price: 59_980, quantity: 50.0) // 5x median (10.0) >= 3x threshold
        ]
        let bidsNoWall = [
            OrderBookLevel(price: 60_000, quantity: 10.0),
            OrderBookLevel(price: 59_990, quantity: 10.0),
            OrderBookLevel(price: 59_980, quantity: 10.0)
        ]
        let t0: TimeInterval = 1_783_296_000
        XCTAssertTrue(tracker.update(bids: bidsWithWall, asks: [], now: t0).isEmpty)
        // Brief 1.0s flicker absence (<= 1.5s hysteresis) preserves firstSeen timer!
        XCTAssertTrue(tracker.update(bids: bidsNoWall, asks: [], now: t0 + 3.0).isEmpty)
        XCTAssertTrue(tracker.update(bids: bidsWithWall, asks: [], now: t0 + 4.0).isEmpty)
        // At t0 + 6.1s, resting wall confirms cleanly!
        let confirmed = tracker.update(bids: bidsWithWall, asks: [], now: t0 + 6.1)
        XCTAssertEqual(confirmed, [59_980.0])
        // Spoof disappearing > 1.5s (at t0+7.0 absent, t0+9.0 still absent) is evicted and must re-earn 6s
        _ = tracker.update(bids: bidsNoWall, asks: [], now: t0 + 7.0)
        _ = tracker.update(bids: bidsNoWall, asks: [], now: t0 + 9.0)
        XCTAssertTrue(tracker.update(bids: bidsWithWall, asks: [], now: t0 + 9.5).isEmpty, "Evicted spoof wall must restart 6s confirmation timer")

        // 6d. LiveOrderFlowService hard Crypto-Only & foreground/enabled lifecycle gates
        let stubAdapter = CryptoOrderFlowAdapter(http: StubHTTPTransport { _ in
            throw NetworkAdapterError.httpStatus(503, "Stubbed offline")
        })
        let ofService = LiveOrderFlowService(adapter: stubAdapter)
        ofService.setEnabled(false)
        ofService.setForegroundActive(true)
        ofService.focus(symbol: "BTC/USDT", assetClass: .crypto, direction: .long)
        await ofService.flushPendingCommands()
        XCTAssertNil(ofService.activeSymbol, "Disabled order flow service must never activate a symbol")
        let hasTaskDisabled = await ofService.processorForTesting?.hasActiveStreamTaskForTesting ?? false
        XCTAssertFalse(hasTaskDisabled, "Disabled order flow service must never start a stream task")

        ofService.setForegroundActive(false)
        ofService.setEnabled(true)
        ofService.focus(symbol: "BTC/USDT", assetClass: .crypto, direction: .long)
        await ofService.flushPendingCommands()
        XCTAssertNil(ofService.activeSymbol, "Backgrounded order flow service must never activate a symbol")
        let hasTaskBg = await ofService.processorForTesting?.hasActiveStreamTaskForTesting ?? false
        XCTAssertFalse(hasTaskBg, "Backgrounded order flow service must never start a stream task")

        // Non-crypto asset is hard-rejected and clears focus state
        ofService.setForegroundActive(true)
        ofService.focus(symbol: "EUR/USD", assetClass: .forex, direction: .long)
        await ofService.flushPendingCommands()
        XCTAssertNil(ofService.activeSymbol)
        let hasTaskForex = await ofService.processorForTesting?.hasActiveStreamTaskForTesting ?? false
        XCTAssertFalse(hasTaskForex, "Non-crypto asset must never start an order flow stream task")
    }

    // MARK: - 7. DesignTheme & DesignTokens Invariants Across All LiquidGlassIntensity Levels

    func testDesignThemeGlassIntensityAndDesignTokensInvariants() {
        XCTAssertGreaterThanOrEqual(DesignTokens.Spacing.minHitTarget, 44.0)
        for preset in [TerminalThemePreset.champagneObsidian, .emeraldDesk, .opalLiquidGlass] {
            for scheme in [ColorScheme.light, .dark] {
                for glass in LiquidGlassIntensity.allCases {
                    let theme = DesignTheme.resolve(
                        colorScheme: scheme,
                        pureBlackOLED: false,
                        colorBlindSafe: false,
                        increaseContrast: false,
                        themePreset: preset,
                        glassIntensity: glass
                    )
                    XCTAssertEqual(theme.glassIntensity, glass)
                    XCTAssertEqual(theme.isLight, scheme == .light)
                    XCTAssertGreaterThanOrEqual(
                        theme.rgb.textPrimary.contrastRatio(against: theme.rgb.canvas),
                        4.5,
                        "Primary text must meet WCAG AA on canvas for \(preset.rawValue)/\(scheme)/\(glass.rawValue)"
                    )
                }
            }
        }
    }

    // MARK: - 8. Track 4A: VersionedSchema v2.3, Corruption Quarantine, @ModelActor Async, Strict TV URL & Settings Clamps

    @MainActor
    func testTrack4APersistenceActorSchemaQuarantineAndSettingsBounds() async throws {
        // 8a. Frozen 13-table VersionedSchema v2.3 baseline & empty staged migration plan
        XCTAssertEqual(ConfluenceSchemaV2_3.versionIdentifier, Schema.Version(2, 3, 0))
        XCTAssertEqual(ConfluenceSchemaV2_3.models.count, 13)
        XCTAssertEqual(ConfluenceMigrationPlan.schemas.count, 1)
        XCTAssertTrue(ConfluenceMigrationPlan.stages.isEmpty)

        // 8b. Error-chain classifier: corruption/migration vs transient lock/permission
        let sqliteCorrupt = NSError(domain: "NSSQLiteErrorDomain", code: 11, userInfo: nil)
        let cocoaMigration = NSError(domain: NSCocoaErrorDomain, code: 134504, userInfo: nil)
        let nestedCorrupt = NSError(domain: "Wrapper", code: 1, userInfo: [NSUnderlyingErrorKey: sqliteCorrupt])
        let transientBusy = NSError(domain: NSPOSIXErrorDomain, code: 16 /* EBUSY */, userInfo: [NSLocalizedDescriptionKey: "Resource temporarily busy"])
        XCTAssertTrue(ConfluenceDataStore.isLikelySchemaOrCorruptionError(sqliteCorrupt))
        XCTAssertTrue(ConfluenceDataStore.isLikelySchemaOrCorruptionError(cocoaMigration))
        XCTAssertTrue(ConfluenceDataStore.isLikelySchemaOrCorruptionError(nestedCorrupt))
        XCTAssertFalse(ConfluenceDataStore.isLikelySchemaOrCorruptionError(transientBusy), "Transient lock error must NEVER trigger store quarantine")

        // 8c. Corrupt on-disk SQLite store triggers quarantine trio rename & clean recovery
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_corrupt_test_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let storeURL = tmpDir.appendingPathComponent("corrupt.store")
        try Data("NOT A VALID SQLITE DATABASE HEADER CORRUPT GARBAGE".utf8).write(to: storeURL)

        let (_, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let recoveredStore = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL, defaults: isolatedDefaults)
        XCTAssertTrue(recoveredStore.didQuarantineCorruptStore, "Corrupt SQLite file must be quarantined and recovered")
        let filesAfterRecovery = try FileManager.default.contentsOfDirectory(atPath: tmpDir.path)
        XCTAssertTrue(filesAfterRecovery.contains { $0.contains(".quarantine.") }, "Quarantined backup file must remain on disk")

        // 8d. Background @ModelActor async round-trip + coalesced diagnostic log flush + health snapshot
        let health = await recoveredStore.persistenceHealthSnapshot()
        XCTAssertEqual(health.schemaVersion, "2.3.0")
        XCTAssertTrue(health.didQuarantineCorruptStore)
        XCTAssertEqual(health.failedSaveCount, 0)

        let diagEntry = DiagnosticLogSnapshot(
            id: "diag-async-1",
            severity: .info,
            category: .engine,
            message: "Coalesced background log"
        )
        recoveredStore.appendDiagnosticLog(diagEntry)
        await recoveredStore.flushDiagnosticLogsAsync()
        let fetchedLogs = await recoveredStore.fetchDiagnosticLogsAsync(limit: 20)
        XCTAssertTrue(fetchedLogs.contains { $0.id == "diag-async-1" })

        let dashboardSnap = await recoveredStore.loadDashboardSnapshotAsync()
        XCTAssertTrue(dashboardSnap.feedSignals.isEmpty)
        XCTAssertTrue(dashboardSnap.allSignalsByFingerprint.isEmpty)

        // 8e. Strict TradingView URL validator in BackupArchiveService
        XCTAssertTrue(BackupArchiveService.isStrictTradingViewChartURL("https://www.tradingview.com/chart/AbCd1234/?symbol=BINANCE:BTCUSDT"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("http://www.tradingview.com/chart/AbCd1234/"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://user:pass@www.tradingview.com/chart/AbCd1234/"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://www.tradingview.com/chart/../evil"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://www.tradingview.com/symbols/BTCUSDT/"))
        XCTAssertFalse(BackupArchiveService.isStrictTradingViewChartURL("https://evil.com/chart/AbCd1234/"))

        // 8f. PersistedSettingsPayload.sanitizeBounds() clamps NaN / out-of-bounds fields safely
        var dirty = PersistedSettingsPayload()
        dirty.minimumConfidencePercent = .nan
        dirty.minimumRiskReward = 999.0
        dirty.fixedTP1Percent = 5.0
        dirty.fixedTP2Percent = 3.0 // <= TP1 when TP2 enabled -> bumped above TP1
        dirty.defaultAccountBalance = -500.0
        dirty.defaultRiskPercent = .infinity
        dirty.geminiDailyCallLimit = 99_999
        dirty.alertRules.quietHours.startHour = 40
        dirty.alertRules.quietHours.activeWeekdays = [0, 2, 8]
        dirty.sanitizeBounds()

        XCTAssertEqual(dirty.minimumConfidencePercent, 70.0)
        XCTAssertEqual(dirty.minimumRiskReward, 5.0)
        XCTAssertGreaterThan(dirty.fixedTP2Percent, dirty.fixedTP1Percent)
        XCTAssertEqual(dirty.defaultAccountBalance, 10_000.0)
        XCTAssertEqual(dirty.defaultRiskPercent, 1.0)
        XCTAssertEqual(dirty.geminiDailyCallLimit, 500)
        XCTAssertEqual(dirty.alertRules.quietHours.startHour, 23)
        XCTAssertEqual(dirty.alertRules.quietHours.activeWeekdays, [2])
    }

    // MARK: - 9. Track 4B: Extracted Collaborators & Single-Source Version Metadata

    @MainActor
    func testTrack4BExtractedCollaboratorsAndVersionMetadata() async {
        // 9a. AppVersionMetadata single source of truth
        XCTAssertEqual(AppVersionMetadata.bundleIdentifier, "com.bilal.confluence")
        XCTAssertFalse(AppVersionMetadata.currentShortVersion.isEmpty)
        XCTAssertFalse(AppVersionMetadata.currentBuildNumber.isEmpty)

        // 9b. CalibrationAnalyticsStore.buildReliabilityWeights Empirical Bayes shrinkage
        let lowSampleStat = StrategyAccuracyStat(
            strategyId: "low_n", totalResolved: 10, wins: 10, winRate: 1.0, expectancyR: 2.0
        )
        let strongStat = StrategyAccuracyStat(
            strategyId: "strong_edge", totalResolved: 20, wins: 14, winRate: 0.70, expectancyR: 0.80
        )
        let weakStat = StrategyAccuracyStat(
            strategyId: "weak_edge", totalResolved: 40, wins: 8, winRate: 0.20, expectancyR: -0.90
        )
        let summary = CalibrationSummary(
            totalSignals: 70,
            resolvedSignals: 70,
            tp1Hits: 32,
            tp2Hits: 0,
            slHits: 38,
            winRate: 32.0 / 70.0,
            expectancyR: 0.1,
            brierScore: 0.22,
            trapAccuracy: nil,
            macroCatalystHitRate: nil,
            strategyRankings: [lowSampleStat, strongStat, weakStat],
            marketBreakdown: [:]
        )
        let weights = CalibrationAnalyticsStore.buildReliabilityWeights(from: summary)
        XCTAssertNil(weights["low_n"], "Strategies below minimumSamples (15) must receive no reliability override")
        // strong_edge: shrunk = (0.80 * 20) / (20 + 20) = 0.40 -> weight = 1.0 + 0.5*0.40 = 1.20
        XCTAssertEqual(weights["strong_edge"] ?? 0, 1.20, accuracy: 1e-6)
        // weak_edge: shrunk = (-0.90 * 40) / (40 + 20) = -0.60 -> raw 0.70 clamped to 0.80
        XCTAssertEqual(weights["weak_edge"] ?? 0, 0.80, accuracy: 1e-6)

        // 9c. MarketDataCacheAndReplayService multi-timeframe isolation, memory trim & entry-anchored replay window
        let http = URLSessionHTTPClient()
        let cacheSvc = MarketDataCacheAndReplayService(
            http: http,
            cryptoRouter: CryptoOHLCVRouter(http: http),
            tradFiRouter: TradFiOHLCVRouter(http: http)
        )
        let base: TimeInterval = 1_783_296_000
        let bars200: [Candle] = (0..<200).map { i in
            let ts = base + Double(i) * 3_600
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 100, high: 102, low: 99, close: 101, volume: 100, isClosed: true)
        }
        let bars15m: [Candle] = (0..<50).map { i in
            let ts = base + Double(i) * 900
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 900, open: 100, high: 101, low: 99.5, close: 100.5, volume: 50, isClosed: true)
        }
        await cacheSvc.storeCandles(bars200, for: "BTC/USDT", timeframe: .h1, providerName: "Binance Vision")
        await cacheSvc.storeCandles(bars15m, for: "BTC/USDT", timeframe: .m15, providerName: "OKX")
        await cacheSvc.storeCandles(bars200, for: "ETH/USDT", timeframe: .h1, providerName: "OKX")

        let cachedH1 = await cacheSvc.candles(for: "BTC/USDT", timeframe: .h1)
        let cached15m = await cacheSvc.candles(for: "BTC/USDT", timeframe: .m15)
        XCTAssertEqual(cachedH1.count, 200)
        XCTAssertEqual(cached15m.count, 50, "Distinct timeframes for same symbol must remain isolated")

        await cacheSvc.trimNonVisibleCaches(keepSymbols: ["BTC/USDT"])
        let trimmedBTC = await cacheSvc.candles(for: "BTC/USDT", timeframe: .h1)
        let trimmedETH = await cacheSvc.candles(for: "ETH/USDT", timeframe: .h1)
        XCTAssertEqual(trimmedBTC.count, MarketDataCacheAndReplayService.trimmedBarsPerKey)
        XCTAssertTrue(trimmedETH.isEmpty, "Non-visible symbols must be dropped on memory warning trim")

        // Entry-anchored replay window preserves entry bar even on long 220-bar trades
        let entryEpoch = bars200[30].closeTimeEpochSeconds
        let exitEpoch = bars200[195].closeTimeEpochSeconds
        let window = MarketDataCacheAndReplayService.buildReplayWindow(
            preEntryCandles: Array(bars200[0...30]),
            subsequentCandles: Array(bars200[31..<200]),
            entryEpochSeconds: entryEpoch,
            exitEpochSeconds: exitEpoch,
            timeframe: .h1,
            maxPreEntryBars: 20,
            postExitPaddingBars: 4,
            maxTotalBars: 180
        )
        XCTAssertTrue(window.contains { $0.closeTimeEpochSeconds == entryEpoch }, "Entry-anchored replay window must preserve entry bar without sliding-tail truncation")
        XCTAssertLessThanOrEqual(window.count, 180)

        // 9d. NotificationInboxStore canonical pre-news ID, batch dedup & tap deep-link
        let dataStore = ConfluenceDataStore(inMemory: true)
        let diagStore = DiagnosticLogStore(store: dataStore)
        let inbox = NotificationInboxStore(store: dataStore, diagnosticLog: diagStore)
        let cpiEvent = EconomicEvent(
            semanticKey: "US|cpi|2026-07-06",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: base + 3_600
        )
        XCTAssertEqual(NotificationInboxStore.canonicalPreNewsID(for: cpiEvent, leadMinutes: 15), "confluence.prenews.US|cpi|2026-07-06.15m")

        let notif = NotificationItemSnapshot(
            id: "notif-1",
            type: .strongSignal,
            title: "BTC/USDT Long",
            subtitle: "Score 82",
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            direction: .long,
            confidence: 82.0,
            signalFingerprint: "fp-btc-1"
        )
        let insertedFirst = await inbox.recordNotificationsAsync([notif, notif])
        XCTAssertEqual(insertedFirst, ["notif-1"], "Duplicate IDs in same batch must deduplicate")
        XCTAssertEqual(inbox.unreadNotificationCount, 1)

        inbox.handleNotificationTap(notif)
        XCTAssertEqual(inbox.unreadNotificationCount, 0)
        if case .signal(let fp, _, _, _) = inbox.pendingDeepLink {
            XCTAssertEqual(fp, "fp-btc-1")
        } else {
            XCTFail("Tapping signal notification must route to .signal deep link")
        }

        // 9e. BackgroundScanScheduler debounce & scan-on-open 2-minute gap
        let scheduler = BackgroundScanScheduler()
        let tNow = Date(timeIntervalSince1970: base)
        XCTAssertTrue(scheduler.canStartManualScan(now: tNow))
        scheduler.markManualScanStarted(at: tNow)
        XCTAssertFalse(scheduler.canStartManualScan(now: tNow.addingTimeInterval(2.0)))
        XCTAssertTrue(scheduler.canStartManualScan(now: tNow.addingTimeInterval(6.0)))

        scheduler.recordCleanScanCompletion(at: tNow)
        var settingsPayload = PersistedSettingsPayload()
        settingsPayload.scanOnOpenEnabled = true
        var didTriggerEarly = false
        scheduler.scanOnOpenIfDue(settings: settingsPayload, isScanning: false, nowEpochSeconds: base + 60.0) {
            didTriggerEarly = true
        }
        XCTAssertFalse(didTriggerEarly, "Scan-on-open must respect 2-minute gap")
        var didTriggerLater = false
        scheduler.scanOnOpenIfDue(settings: settingsPayload, isScanning: false, nowEpochSeconds: base + 180.0) {
            didTriggerLater = true
        }
        XCTAssertTrue(didTriggerLater)
    }

    // MARK: - 10. MacroNewsCoordinator Bounded Wait & Guaranteed undeliveredResult Delivery

    func testMacroNewsCoordinatorBoundedTimeoutNonBlockingAndUndeliveredResultDelivery() async throws {
        let biquoteBody = """
        [
          {
            "id": "ev-cpi-1",
            "time": "2026-07-06T12:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "US CPI y/y",
            "importance": "high",
            "actual": null,
            "forecast": 2.9,
            "previous": 3.0,
            "timeMode": "exact"
          }
        ]
        """

        func makeCoordinator(transport: any HTTPTransport, cacheDir: URL) -> MacroNewsCoordinator {
            let dummyHTTP = URLSessionHTTPClient()
            let calSvc = EconomicCalendarService(http: transport, cacheDirectory: cacheDir)
            let newsSvc = BreakingNewsService(http: transport)
            return MacroNewsCoordinator(
                http: dummyHTTP,
                calendarService: calSvc,
                newsService: newsSvc,
                cryptoRouter: CryptoOHLCVRouter(http: dummyHTTP),
                tradFiRouter: TradFiOHLCVRouter(http: dummyHTTP),
                okxPositioning: OKXPositioningAdapter(http: dummyHTTP),
                cftcCOT: CFTCCOTAdapter(http: dummyHTTP),
                orderFlowAdapter: CryptoOrderFlowAdapter(http: dummyHTTP),
                geminiClient: GeminiJudgeClient(http: dummyHTTP),
                deepseekClient: OpenAICompatibleJudgeClient(provider: .deepseek, http: dummyHTTP),
                openRouterClient: OpenAICompatibleJudgeClient(provider: .openrouter, http: dummyHTTP)
            )
        }

        // 10a. Slow stub (600ms) + maxWaitSeconds: 0.08s MUST return nil promptly (< 0.45s) and deliver via awaitActiveRefresh()
        let slowDir = FileManager.default.temporaryDirectory.appendingPathComponent("macro_slow_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: slowDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: slowDir) }

        let slowStub = AsyncStubHTTPTransport { _ in
            try? await Task.sleep(for: .milliseconds(600))
            return HTTPResponseData(
                data: Data(biquoteBody.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: Date(),
                latencyMs: 600.0
            )
        }
        let slowCoordinator = makeCoordinator(transport: slowStub, cacheDir: slowDir)
        let startSlow = Date()
        let timedOutResult = await slowCoordinator.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: true,
            maxWaitSeconds: 0.08
        )
        let elapsedSlow = Date().timeIntervalSince(startSlow)
        XCTAssertNil(timedOutResult, "Slow refresh exceeding maxWaitSeconds must return nil on timeout")
        XCTAssertLessThan(elapsedSlow, 0.45, "Bounded timeout must return promptly without blocking until the 600ms network call finishes")

        let lateResult = await slowCoordinator.awaitActiveRefresh()
        XCTAssertNotNil(lateResult, "awaitActiveRefresh() must deliver the completed snapshot after a bounded timeout")
        XCTAssertEqual(lateResult?.calendarEvents?.count, 1)
        let secondDrain = await slowCoordinator.awaitActiveRefresh()
        XCTAssertNil(secondDrain, "undeliveredResult must be consumed atomically once")

        // 10b. Instant stub + maxWaitSeconds: 0.0 finishing BEFORE awaitActiveRefresh() must still deliver via undeliveredResult
        let fastDir = FileManager.default.temporaryDirectory.appendingPathComponent("macro_fast_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: fastDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: fastDir) }

        let fastStub = AsyncStubHTTPTransport { _ in
            HTTPResponseData(
                data: Data(biquoteBody.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: Date(),
                latencyMs: 2.0
            )
        }
        let fastCoordinator = makeCoordinator(transport: fastStub, cacheDir: fastDir)
        let immediateNil = await fastCoordinator.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: true,
            maxWaitSeconds: 0.0
        )
        XCTAssertNil(immediateNil, "maxWaitSeconds == 0.0 must return nil immediately")
        // Allow background refresh task to finish and clear activeRefreshTask before observer hops onto actor
        try? await Task.sleep(for: .milliseconds(150))
        let bufferedResult = await fastCoordinator.awaitActiveRefresh()
        XCTAssertNotNil(bufferedResult, "Fast-completing warm refresh must still be delivered via undeliveredResult")
        XCTAssertEqual(bufferedResult?.calendarEvents?.count, 1)
        let afterConsume = await fastCoordinator.awaitActiveRefresh()
        XCTAssertNil(afterConsume)
    }

    // MARK: - 11. upsertTrapLogs Decoupled Invalidation Monotonicity

    @MainActor
    func testUpsertTrapLogsDecoupledInvalidationMonotonicity() {
        let store = ConfluenceDataStore(inMemory: true)
        let base: TimeInterval = 1_783_296_000
        let candles: [Candle] = (0..<5).map { i in
            let ts = base + Double(i) * 3_600
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 100, high: 103, low: 98, close: 101, volume: 100, isClosed: true)
        }

        // 11a. Wick invalidation before close invalidation: (active, invalidated) -> blocks (returned, respected) & returnedAt,
        //      then ALLOWS advancing to (invalid, invalidated), and blocks subsequent regression to (active, respected).
        let activeTrap = BehavioralTrap(
            id: "trap-asym-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 100.0,
            extremePrice: 102.0,
            triggerBarIndex: 1,
            triggerEpochSeconds: candles[1].closeTimeEpochSeconds,
            state: .active,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Bull trap",
            computedScore: 72,
            alignedPillarCount: 2
        )
        let key1 = "\(activeTrap.symbol)|\(Timeframe.h1.rawValue)|\(activeTrap.direction.rawValue)|\(Int(activeTrap.triggerEpochSeconds))"
        store.upsertTrapLog(trap: activeTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .invalidated)

        let returnedAttempt = BehavioralTrap(
            id: "trap-asym-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 100.0,
            extremePrice: 102.0,
            triggerBarIndex: 1,
            triggerEpochSeconds: candles[1].closeTimeEpochSeconds,
            state: .returned,
            returnedAtBarIndex: 2,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Bull trap",
            computedScore: 72,
            alignedPillarCount: 2
        )
        store.upsertTrapLog(trap: returnedAttempt, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .respected)
        let afterBlockedReturn = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key1 }
        XCTAssertEqual(afterBlockedReturn?.currentState, .active, "Outcome-invalidated trap must not advance to .returned")
        XCTAssertEqual(afterBlockedReturn?.postTrapOutcome, .invalidated, "Invalidated outcome must never regress to .respected")
        XCTAssertNil(afterBlockedReturn?.returnedAt, "returnedAt must not be stamped once outcome is invalidated")

        let closeInvalidTrap = BehavioralTrap(
            id: "trap-asym-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 100.0,
            extremePrice: 102.0,
            triggerBarIndex: 1,
            triggerEpochSeconds: candles[1].closeTimeEpochSeconds,
            state: .invalid,
            invalidatedAtBarIndex: 3,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Bull trap",
            computedScore: 72,
            alignedPillarCount: 2
        )
        store.upsertTrapLog(trap: closeInvalidTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .invalidated)
        let afterCloseInvalid = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key1 }
        XCTAssertEqual(afterCloseInvalid?.currentState, .invalid, "(active, invalidated) MUST advance to (invalid, invalidated)")
        XCTAssertEqual(afterCloseInvalid?.postTrapOutcome, .invalidated)
        XCTAssertNotNil(afterCloseInvalid?.invalidatedAt)
        XCTAssertNil(afterCloseInvalid?.returnedAt)

        // Regression back to (active, respected) remains strictly blocked
        store.upsertTrapLog(trap: activeTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .respected)
        let afterRegressionAttempt = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key1 }
        XCTAssertEqual(afterRegressionAttempt?.currentState, .invalid)
        XCTAssertEqual(afterRegressionAttempt?.postTrapOutcome, .invalidated)

        // 11b. Existing legacy (invalid, pending) row blocks .respected but ALLOWS advancing to (invalid, invalidated)
        let key2 = "ETH/USDT|\(Timeframe.h1.rawValue)|\(TrapDirection.bearTrap.rawValue)|\(Int(candles[2].closeTimeEpochSeconds))"
        let legacyInvalidPending = TrapLogSnapshot(
            trapKey: key2,
            symbol: "ETH/USDT",
            timeframe: .h1,
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            priceLevel: 3_000,
            positioningContext: "OKX",
            triggeredAt: Date(timeIntervalSince1970: candles[2].closeTimeEpochSeconds),
            currentState: .invalid,
            postTrapOutcome: .pending
        )
        XCTAssertTrue(store.upsertTrapLogSnapshot(legacyInvalidPending))

        let ethInvalidTrap = BehavioralTrap(
            id: "trap-asym-2",
            symbol: "ETH/USDT",
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            level: 3_000,
            extremePrice: 2_970,
            triggerBarIndex: 2,
            triggerEpochSeconds: candles[2].closeTimeEpochSeconds,
            state: .invalid,
            invalidatedAtBarIndex: 3,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Bear trap"
        )
        store.upsertTrapLog(trap: ethInvalidTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .respected)
        let afterBlockedRespected = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key2 }
        XCTAssertEqual(afterBlockedRespected?.postTrapOutcome, .pending, "Already .invalid trap must block .respected outcome")

        store.upsertTrapLog(trap: ethInvalidTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: .invalidated)
        let afterAllowedInvalidated = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key2 }
        XCTAssertEqual(afterAllowedInvalidated?.currentState, .invalid)
        XCTAssertEqual(afterAllowedInvalidated?.postTrapOutcome, .invalidated, "(invalid, pending) MUST advance to (invalid, invalidated)")

        // 11c. Fresh insert of .invalid trap with postTrapOutcome == nil defaults to .invalidated (never .pending)
        let freshInvalidTrap = BehavioralTrap(
            id: "trap-asym-3",
            symbol: "SOL/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 150,
            extremePrice: 154,
            triggerBarIndex: 1,
            triggerEpochSeconds: candles[1].closeTimeEpochSeconds,
            state: .invalid,
            invalidatedAtBarIndex: 2,
            expiresAtEpochSeconds: base + 86_400,
            pierceATRMultiple: 0.9,
            detail: "Fresh invalid bull trap"
        )
        let key3 = "SOL/USDT|\(Timeframe.h1.rawValue)|\(TrapDirection.bullTrap.rawValue)|\(Int(candles[1].closeTimeEpochSeconds))"
        store.upsertTrapLog(trap: freshInvalidTrap, timeframe: .h1, positioningContext: "OKX", candles: candles, postTrapOutcome: nil)
        let freshRow = store.fetchTrapLogs(limit: 10).first { $0.trapKey == key3 }
        XCTAssertEqual(freshRow?.currentState, .invalid)
        XCTAssertEqual(freshRow?.postTrapOutcome, .invalidated, "Fresh insert of .invalid trap with nil outcome must store .invalidated")
    }

    // MARK: - 12. Diagnostic Clear-Epoch Anti-Resurrection & Single-Actor Sync/Async Coherence

    @MainActor
    func testDiagnosticLogClearEpochAntiResurrectionAndSingleActorCoherence() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_diag_epoch_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (_, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let storeURL = tmpDir.appendingPathComponent("diag_coherence.store")
        let store = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL, defaults: isolatedDefaults)

        // 12a. Single long-lived background actor survives synchronous writes and sees fresh SQLite rows via syncWriteGeneration
        let actor1 = await store.persistenceActor()
        let syncEntry = DiagnosticLogSnapshot(
            id: "sync-coherence-1",
            severity: .info,
            category: .engine,
            message: "Written synchronously on MainActor"
        )
        store.appendDiagnosticLogs([syncEntry])

        let actor2 = await store.persistenceActor()
        XCTAssertTrue(actor1 === actor2, "withSyncWrite must preserve single long-lived background ConfluencePersistenceActor")

        let asyncVisible = await store.fetchDiagnosticLogsAsync(limit: 50)
        XCTAssertTrue(
            asyncVisible.contains { $0.id == "sync-coherence-1" },
            "Single background actor must immediately observe synchronous MainActor writes via syncWriteGeneration rollback"
        )

        // 12b. clearDiagnosticLogsAsync drains in-flight flushes & rejects stale-epoch resurrection
        for i in 0..<5 {
            store.appendDiagnosticLog(DiagnosticLogSnapshot(
                id: "pre-clear-err-\(i)",
                severity: .error,
                category: .feed,
                message: "Error log \(i)"
            ))
        }
        let clearedAsync = await store.clearDiagnosticLogsAsync()
        XCTAssertTrue(clearedAsync)
        let afterAsyncClear = await store.fetchDiagnosticLogsAsync(limit: 50)
        XCTAssertTrue(afterAsyncClear.isEmpty, "clearDiagnosticLogsAsync must drain in-flight flush and leave 0 logs")

        let staleBatchEntry = DiagnosticLogSnapshot(
            id: "stale-resurrection-attempt",
            severity: .error,
            category: .engine,
            message: "Stale pre-clear batch"
        )
        let staleCommitted = await actor1.appendDiagnosticLogs([staleBatchEntry], epoch: 0)
        XCTAssertFalse(staleCommitted, "Stale epoch < active clear epoch must be rejected without committing")
        let afterStaleAttempt = await store.fetchDiagnosticLogsAsync(limit: 50)
        XCTAssertTrue(afterStaleAttempt.isEmpty, "Rejected stale batch must not resurrect cleared diagnostic logs")

        // 12c. Synchronous clearDiagnosticLogs serializes via diagnosticCommitLock and bumps clear epoch
        store.appendDiagnosticLog(DiagnosticLogSnapshot(
            id: "pre-sync-clear-err",
            severity: .error,
            category: .feed,
            message: "Triggered background flush right before sync clear"
        ))
        store.clearDiagnosticLogs()
        await store.flushDiagnosticLogsAsync()
        XCTAssertTrue(store.fetchDiagnosticLogs(limit: 50).isEmpty, "Sync clearDiagnosticLogs must not allow in-flight background flush to resurrect rows")
        let afterSyncClearAsync = await store.fetchDiagnosticLogsAsync(limit: 50)
        XCTAssertTrue(afterSyncClearAsync.isEmpty)
    }

    // MARK: - 13. BackupArchiveService Strict TV URL Hardening, Failed-Save Settings Preservation & Disabled TP2 Guard

    @MainActor
    func testBackupArchiveStrictTVURLHardeningAndFailedSavePreservesSettings() {
        // 13a. Bypass payloads MUST be rejected
        let rejectedURLs = [
            "https://www.tradingview.com/chart/%252e%252e/accounts/",
            "https://www.tradingview.com/chart/%252e./accounts/",
            "https://www.tradingview.com/chart/%5c%2e.%5caccounts/",
            "https://www.tradingview.com/chart/\\%2e.\\accounts/",
            "https://www.tradingview.com/chart/.%2e%5caccounts/",
            "https://www.tradingview.com/chart/%2e.;/accounts/",
            "https://www.tradingview.com:8443/chart/",
            "https://www.tradingview.com/chart-evil/",
            "https://www.tradingview.com/chart/foo.bar/"
        ]
        for bad in rejectedURLs {
            XCTAssertFalse(
                BackupArchiveService.isStrictTradingViewChartURL(bad),
                "isStrictTradingViewChartURL must reject traversal/encoding/port bypass: \(bad)"
            )
        }

        // Valid chart URLs & query parameters MUST be accepted
        let acceptedURLs = [
            "https://www.tradingview.com/chart/",
            "https://www.tradingview.com/chart/Ab12_Cd-34/",
            "https://www.tradingview.com/chart/Ab12_Cd-34/?symbol=BINANCE%3ABTCUSDT&interval=60",
            "https://www.tradingview.com:443/chart/Ab12_Cd-34/"
        ]
        for good in acceptedURLs {
            XCTAssertTrue(
                BackupArchiveService.isStrictTradingViewChartURL(good),
                "isStrictTradingViewChartURL must accept valid chart URL: \(good)"
            )
        }

        // 13b. Failed DB restore (didSave == false) must NOT mutate AppSettingsStore or tv_last_chart_url
        let (settingsStore, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        settingsStore.payload.minimumConfidencePercent = 83.0
        let originalTVURL = "https://www.tradingview.com/chart/OrigLayout/"
        isolatedDefaults.set(originalTVURL, forKey: BackupArchiveService.tvLastChartURLDefaultsKey)

        var incomingSettings = PersistedSettingsPayload()
        incomingSettings.minimumConfidencePercent = 71.0
        let archive = ConfluenceBackupArchive(
            appVersion: AppVersionMetadata.currentShortVersion,
            settings: incomingSettings,
            signals: [],
            outcomes: [],
            tradeLedger: [],
            journalEntries: [],
            tvLastChartURL: "https://www.tradingview.com/chart/NewLayout/"
        )

        let failedPersist = BackupRestorePersistenceResult(
            signalsImported: 0,
            outcomesImported: 0,
            journalImported: 0,
            trapLogsImported: 0,
            didSave: false
        )
        let failedSummary = BackupArchiveService.finalizeRestore(
            archive: archive,
            mode: .replace,
            persisted: failedPersist,
            settingsStore: settingsStore,
            restoreSettingsInMerge: true,
            defaults: isolatedDefaults
        )
        XCTAssertFalse(failedSummary.settingsRestored, "Failed DB save must report settingsRestored == false")
        XCTAssertEqual(settingsStore.payload.minimumConfidencePercent, 83.0, "Failed DB save must leave AppSettingsStore untouched")
        XCTAssertEqual(
            isolatedDefaults.string(forKey: BackupArchiveService.tvLastChartURLDefaultsKey),
            originalTVURL,
            "Failed DB save must leave tv_last_chart_url untouched"
        )

        // 13c. AppSettingsStore.displayLevels guards shifted disabled tp2 when negative broker offset pushes tp2 <= 0
        settingsStore.payload.showBrokerAdjustedLevels = true
        settingsStore.setBrokerOffset(-15.0, for: "BTC/USDT")
        let dummyPsych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .short,
            retailCrowdDirection: .long,
            provenanceBadge: "Test",
            whatHappened: "Test",
            beginnerPsychology: "Test",
            proPsychology: "Test",
            behavioralBadges: [],
            evidence: []
        )
        let disabledTP2Signal = TradeSignal(
            id: "sig-tp2-guard",
            fingerprint: "fp-tp2-guard",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .short,
            tier: .aPlusInstitutional,
            confidencePercent: 80.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .short,
            generatedAtEpochSeconds: 1_783_296_000,
            barCloseEpochSeconds: 1_783_296_000,
            levels: TradeLevels(
                entryLow: 49.0,
                entryHigh: 51.0,
                entryMid: 50.0,
                stopLoss: 60.0,
                tp1: 30.0,
                tp2: 10.0, // shifted by -15.0 -> -5.0 (non-positive!) while disabled
                riskPercent: 20.0,
                reward1Percent: 40.0,
                reward2Percent: 80.0,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 4.0,
                isTP2Enabled: false
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: dummyPsych,
            dataProvider: "Binance Vision"
        )
        let adjustedLevels = settingsStore.displayLevels(for: disabledTP2Signal)
        XCTAssertNotNil(adjustedLevels)
        XCTAssertEqual(adjustedLevels?.entryMid ?? 0, 35.0, accuracy: 1e-6)
        XCTAssertEqual(adjustedLevels?.tp2 ?? 0, 10.0, accuracy: 1e-6, "Disabled tp2 pushed <= 0 by negative offset must safely fall back to unshifted lv.tp2")
    }

    // MARK: - 14. SignalJournalCoordinator Step-2 Trap Dedup (No Chop-Demoted or Weak-Filtered Resurrection)

    @MainActor
    func testSignalJournalCoordinatorStep2DoesNotResurrectChopDemotedOrWeakFilteredTraps() {
        let (_, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let base: TimeInterval = 1_783_296_000
        let btcCandles: [Candle] = (0..<30).map { i in
            let ts = base + Double(i) * 3_600
            if i == 29 {
                return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 60_000, high: 60_500, low: 59_900, close: 59_980, volume: 120, isClosed: true)
            }
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 60_000, high: 60_350, low: 59_750, close: 60_020, volume: 100, isClosed: true)
        }
        let barClose = btcCandles[29].closeTimeEpochSeconds
        let scanNow = barClose + 60.0

        let bullTrap = BehavioralTrap(
            id: "chop-bull-trap-1",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 60_100,
            extremePrice: 60_500,
            triggerBarIndex: 29,
            triggerEpochSeconds: barClose,
            state: .active,
            expiresAtEpochSeconds: barClose + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Swept 60100 swing high",
            computedScore: 72.0,
            alignedPillarCount: 2
        )

        // Control check: verify this exact trap genuinely qualifies for `.trapAlerts` when NOT demoted by Step 1
        let controlStore = ConfluenceDataStore(inMemory: true)
        let controlCoord = SignalJournalCoordinator(store: controlStore, defaults: isolatedDefaults, runInitialLoad: false)
        _ = controlCoord.captureFromScan(
            signals: [],
            traps: [bullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )
        XCTAssertEqual(controlCoord.entries(for: .trapAlerts).count, 1, "Control trap must qualify for .trapAlerts on its own")

        let psych = PsychologyReport(
            signalCategory: .strongSignal,
            proDirection: .long,
            retailCrowdDirection: .short,
            provenanceBadge: "Test",
            whatHappened: "Test",
            beginnerPsychology: "Test",
            proPsychology: "Test",
            behavioralBadges: [],
            evidence: []
        )
        let strongLong = TradeSignal(
            id: "sig-chop-long",
            fingerprint: "fp-chop-long",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .aPlusInstitutional,
            confidencePercent: 75.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 59_900,
                entryHigh: 60_050,
                entryMid: 59_975,
                stopLoss: 59_500,
                tp1: 60_925,
                tp2: 61_400,
                riskPercent: 0.79,
                reward1Percent: 1.58,
                reward2Percent: 2.37,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            recentCandles: btcCandles,
            dataProvider: "Binance Vision"
        )
        let trapAlertShort = TradeSignal(
            id: "sig-chop-trap-short",
            fingerprint: "fp-chop-trap-short",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            tier: .trapWarning,
            confidencePercent: 72.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .short,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 59_950,
                entryHigh: 60_150,
                entryMid: 60_050,
                stopLoss: 60_550,
                tp1: 59_050,
                tp2: 58_550,
                riskPercent: 0.83,
                reward1Percent: 1.66,
                reward2Percent: 2.50,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: [bullTrap]),
            recentCandles: btcCandles,
            dataProvider: "Binance Vision"
        )

        // 14a. Chop demotion (spread 75 vs 72 = 3 < 15) must NOT resurrect into .trapAlerts on same scan OR subsequent scan
        let store = ConfluenceDataStore(inMemory: true)
        let coord = SignalJournalCoordinator(store: store, defaults: isolatedDefaults, runInitialLoad: false)
        _ = coord.captureFromScan(
            signals: [strongLong, trapAlertShort],
            traps: [bullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )
        XCTAssertTrue(coord.entries(for: .trapAlerts).isEmpty, "Chop-demoted trap must NEVER be resurrected into .trapAlerts by Step 2")
        XCTAssertEqual(coord.entries(for: .weakAndFiltered).count, 2, "Both chop-demoted sides should be logged once in .weakAndFiltered")
        let shortWeak = coord.entries(for: .weakAndFiltered).first { $0.direction == .short }
        XCTAssertNotNil(shortWeak?.trapKey, "Step-1 weak/chop-demoted trap must persist canonical trapKey")

        // Subsequent scan with empty signals and same actionable trap must STILL not resurrect into .trapAlerts
        _ = coord.captureFromScan(
            signals: [],
            traps: [bullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow + 30.0
        )
        XCTAssertTrue(coord.entries(for: .trapAlerts).isEmpty, "Across-scan Step-2 capture must still respect persisted weak/chop trapKey")

        // 14b. Live weak-filtered trap signal (`category == .weakSignal`, `trapDirection == .bearTrap`) must NOT be promoted by Step 2
        let ethCandles: [Candle] = (0..<30).map { i in
            let ts = base + Double(i) * 3_600
            if i == 29 {
                return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 3_000, high: 3_020, low: 2_950, close: 3_005, volume: 120, isClosed: true)
            }
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 3_000, high: 3_025, low: 2_980, close: 3_002, volume: 100, isClosed: true)
        }
        let bearTrap = BehavioralTrap(
            id: "weak-bear-trap-1",
            symbol: "ETH/USDT",
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            level: 2_990,
            extremePrice: 2_950,
            triggerBarIndex: 29,
            triggerEpochSeconds: barClose,
            state: .active,
            expiresAtEpochSeconds: barClose + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Swept 2990 swing low",
            computedScore: 74.0,
            alignedPillarCount: 2
        )
        let weakTrapLong = TradeSignal(
            id: "sig-weak-trap-eth",
            fingerprint: "fp-weak-trap-eth",
            symbol: "ETH/USDT",
            displayName: "Ethereum",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .weakSignal,
            direction: .long,
            trapDirection: .bearTrap,
            tier: .weakFiltered,
            confidencePercent: 74.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 2_990,
                entryHigh: 3_010,
                entryMid: 3_000,
                stopLoss: 2_945,
                tp1: 3_110,
                tp2: 3_165,
                riskPercent: 1.83,
                reward1Percent: 3.66,
                reward2Percent: 5.50,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: ["Pre-news blackout"],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: [bearTrap]),
            recentCandles: ethCandles,
            dataProvider: "Binance Vision"
        )
        _ = coord.captureFromScan(
            signals: [weakTrapLong],
            traps: [bearTrap],
            candlesBySymbol: ["ETH/USDT": ethCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )
        XCTAssertTrue(
            coord.entries(for: .trapAlerts).filter { $0.symbol == "ETH/USDT" }.isEmpty,
            "Weak-filtered Step-1 trap signal must NOT be double-logged/promoted into .trapAlerts by Step 2"
        )
        XCTAssertEqual(coord.entries(for: .weakAndFiltered).filter { $0.symbol == "ETH/USDT" }.count, 1)
    }

    // MARK: - 15. BackgroundScanScheduler Failure Backoff & Honest lastScanDate

    @MainActor
    func testBackgroundScanSchedulerFailureBackoffPrevents15sRetryStormWhileKeepingLastScanDateHonest() {
        let scheduler = BackgroundScanScheduler()
        let base: TimeInterval = 1_783_296_000
        let t0 = Date(timeIntervalSince1970: base)
        var settingsPayload = PersistedSettingsPayload()
        settingsPayload.scanOnOpenEnabled = true

        // 1st failed auto-scan attempt (lastScanDate remains nil so scanOnOpenIfDue stays honest)
        scheduler.recordAutoScanAttempt(at: t0)
        XCTAssertNil(scheduler.lastScanDate, "Failed auto-scan attempt must NOT fabricate lastScanDate")

        var scanOnOpenFired = false
        scheduler.scanOnOpenIfDue(settings: settingsPayload, isScanning: false, nowEpochSeconds: base + 10.0) {
            scanOnOpenFired = true
        }
        XCTAssertTrue(scanOnOpenFired, "scanOnOpenIfDue must remain due when lastScanDate == nil")

        let next1 = scheduler.nextAutoScanEpochSeconds(configuredMinutes: 30, isLowPowerMode: false, nowEpochSeconds: base + 1.0)
        XCTAssertEqual(next1 ?? 0, base + 120.0, accuracy: 0.5, "1st failed auto-scan must back off to 120s instead of 15s storm")

        // 2nd failure -> 240s backoff
        let t1 = Date(timeIntervalSince1970: base + 120.0)
        scheduler.recordAutoScanAttempt(at: t1)
        let next2 = scheduler.nextAutoScanEpochSeconds(configuredMinutes: 30, isLowPowerMode: false, nowEpochSeconds: base + 121.0)
        XCTAssertEqual(next2 ?? 0, base + 120.0 + 240.0, accuracy: 0.5, "2nd consecutive failure must double backoff to 240s")

        // Repeated failures cap cleanly at configured interval (30m = 1800s)
        for step in 3...6 {
            scheduler.recordAutoScanAttempt(at: Date(timeIntervalSince1970: base + Double(step) * 300.0))
        }
        let lastAttemptEpoch = base + 6.0 * 300.0
        let cappedNext = scheduler.nextAutoScanEpochSeconds(configuredMinutes: 30, isLowPowerMode: false, nowEpochSeconds: lastAttemptEpoch + 1.0)
        XCTAssertEqual(cappedNext ?? 0, lastAttemptEpoch + 1_800.0, accuracy: 0.5, "Exponential failure backoff must cap at configured interval")
        XCTAssertNil(scheduler.lastScanDate, "Repeated failed auto-scans must keep lastScanDate nil")

        // Clean completion resets backoff and restores exact configured cadence
        let tClean = Date(timeIntervalSince1970: lastAttemptEpoch + 50.0)
        scheduler.recordCleanScanCompletion(at: tClean)
        XCTAssertEqual(scheduler.lastScanDate, tClean)
        let cleanNext = scheduler.nextAutoScanEpochSeconds(configuredMinutes: 30, isLowPowerMode: false, nowEpochSeconds: lastAttemptEpoch + 51.0)
        XCTAssertEqual(cleanNext ?? 0, lastAttemptEpoch + 50.0 + 1_800.0, accuracy: 0.5)
    }

    // MARK: - 16. SecretRedactor JSON-Escape Preservation, OAuth Query & Quoted Header Redaction

    func testSecretRedactorPreservesValidJSONOnEscapedQuotesAndRedactsOAuthAndQuotedSecrets() throws {
        // 16a. Escaped quote inside JSON-serialized Cookie header preserves valid JSON without leaking secret
        let escapedCookieJSON = #"{"detail": "Header Cookie: a=\"mysecret\""}"#
        let redactedEscaped = SecretRedactor.redact(escapedCookieJSON)
        XCTAssertFalse(redactedEscaped.contains("mysecret"))
        let parsedObj = try XCTUnwrap(
            try JSONSerialization.jsonObject(with: Data(redactedEscaped.utf8)) as? [String: String],
            "Redacted escaped-quote Cookie JSON must remain valid JSON: \(redactedEscaped)"
        )
        XCTAssertEqual(parsedObj["detail"], "Header Cookie: [REDACTED]")

        // Trailing escaped backslash before closing JSON quote also preserves valid JSON
        let trailingSlashJSON = #"{"detail": "Cookie: a=secret\\"}"#
        let redactedSlash = SecretRedactor.redact(trailingSlashJSON)
        XCTAssertFalse(redactedSlash.contains("secret"))
        let parsedSlash = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(redactedSlash.utf8)) as? [String: String])
        XCTAssertEqual(parsedSlash["detail"], "Cookie: [REDACTED]")

        // 16b. OAuth query parameters redacted
        let oauthURL = "GET https://api.example.com/oauth?access_token=live_acc_secret99&refresh_token=live_ref_secret88&client_secret=live_cs_secret77&id_token=id_tok_66"
        let redactedOAuth = SecretRedactor.redact(oauthURL)
        XCTAssertFalse(redactedOAuth.contains("live_acc_secret99"))
        XCTAssertFalse(redactedOAuth.contains("live_ref_secret88"))
        XCTAssertFalse(redactedOAuth.contains("live_cs_secret77"))
        XCTAssertFalse(redactedOAuth.contains("id_tok_66"))

        // 16c. JSON-value-leading & quoted headers / cookies / KV secrets redacted while preserving valid JSON
        let jsonLeadingCases: [(String, String)] = [
            (#"{"detail": "X-Finnhub-Token: c9finnhubsecret99"}"#, "c9finnhubsecret99"),
            (#"{"detail": "Cookie: custom_sid=secret_val_42"}"#, "secret_val_42"),
            (#"{"detail": "token=mysecret"}"#, "mysecret")
        ]
        for (input, secret) in jsonLeadingCases {
            let out = SecretRedactor.redact(input)
            XCTAssertFalse(out.contains(secret), "Secret \(secret) leaked in \(out)")
            _ = try JSONSerialization.jsonObject(with: Data(out.utf8))
        }

        let quotedError = #"Error parsing header "X-Finnhub-Token: c9finnhubsecret99" and 'Cookie: tv_custom=secret_tv_cookie'"#
        let redactedQuoted = SecretRedactor.redact(quotedError)
        XCTAssertFalse(redactedQuoted.contains("c9finnhubsecret99"))
        XCTAssertFalse(redactedQuoted.contains("secret_tv_cookie"))

        // 16d. Benign Confluence identifiers remain untouched
        let benign = #"{"note": "profileKey=default_all trapKey=BTC/USDT|1H|Bull Trap|1700000000 semanticKey=US|cpi|2026-07-06"}"#
        XCTAssertEqual(SecretRedactor.redact(benign), benign, "Benign profileKey=/trapKey=/semanticKey= must be preserved verbatim")
    }

    // MARK: - 17. Concurrent 500-Row Diagnostic Append, Sync Flush & Sync Clear (Zero Failed Saves / Zero Resurrection)

    @MainActor
    func testDiagnosticLogConcurrent500RowAppendSyncFlushAndSyncClearHasZeroFailedSaves() async throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("confluence_diag_500_race_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let (_, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let storeURL = tmpDir.appendingPathComponent("diag_500_race.store")
        let store = ConfluenceDataStore(inMemory: false, customStoreURL: storeURL, defaults: isolatedDefaults)
        let base: TimeInterval = 1_783_296_000

        // Seed steady-state 500-row ring buffer so every subsequent append triggers oldest-row pruning
        let initial500: [DiagnosticLogSnapshot] = (0..<ConfluenceDataStore.maxStoredLogs).map { i in
            DiagnosticLogSnapshot(
                id: String(format: "init-%04d", i),
                timestamp: Date(timeIntervalSince1970: base + Double(i)),
                severity: .info,
                category: .engine,
                message: "Initial diagnostic row \(i)"
            )
        }
        store.appendDiagnosticLogs(initial500)
        XCTAssertEqual(store.fetchDiagnosticLogs(limit: 600).count, ConfluenceDataStore.maxStoredLogs)

        let actor = await store.persistenceActor()

        // 17a. Concurrent background actor append + MainActor sync flush + overlapping duplicate ID at 500-row cap
        let bgAppendTask = Task.detached(priority: .userInitiated) { () -> [Bool] in
            var results: [Bool] = []
            results.reserveCapacity(25)
            for i in 0..<25 {
                let bgEntry = DiagnosticLogSnapshot(
                    id: "bg-cap-\(i)",
                    timestamp: Date(timeIntervalSince1970: base + 1_000.0 + Double(i)),
                    severity: .error,
                    category: .feed,
                    message: "Background 500-cap error \(i)"
                )
                let sharedDup = DiagnosticLogSnapshot(
                    id: "dup-shared-\(i)",
                    timestamp: Date(timeIntervalSince1970: base + 1_500.0 + Double(i)),
                    severity: .warn,
                    category: .engine,
                    message: "Duplicate race entry \(i)"
                )
                let ok = await actor.appendDiagnosticLogs([bgEntry, sharedDup], epoch: 0)
                results.append(ok)
            }
            return results
        }

        for i in 0..<25 {
            let mainEntry = DiagnosticLogSnapshot(
                id: "main-cap-\(i)",
                timestamp: Date(timeIntervalSince1970: base + 2_000.0 + Double(i)),
                severity: .info,
                category: .engine,
                message: "MainActor sync flush row \(i)"
            )
            let sharedDup = DiagnosticLogSnapshot(
                id: "dup-shared-\(i)",
                timestamp: Date(timeIntervalSince1970: base + 1_500.0 + Double(i)),
                severity: .warn,
                category: .engine,
                message: "Duplicate race entry \(i)"
            )
            store.appendDiagnosticLog(mainEntry)
            store.flushDiagnosticLogs()
            store.appendDiagnosticLogs([sharedDup])
            if i % 3 == 0 {
                await Task.yield()
            }
        }

        let bgResults = await bgAppendTask.value
        XCTAssertEqual(bgResults.count, 25)
        XCTAssertTrue(
            bgResults.allSatisfy { $0 },
            "Every concurrent background append at 500-row cap must succeed without NSMergeConflict"
        )

        let healthAfterAppend = await store.persistenceHealthSnapshot()
        XCTAssertEqual(
            healthAfterAppend.failedSaveCount,
            0,
            "Concurrent 500-row append + sync flush must produce 0 failed saves (last error: \(healthAfterAppend.lastSaveErrorDescription ?? "none"))"
        )
        let rowsAfterAppend = await store.fetchDiagnosticLogsAsync(limit: 600)
        XCTAssertLessThanOrEqual(rowsAfterAppend.count, ConfluenceDataStore.maxStoredLogs)
        XCTAssertEqual(rowsAfterAppend.count, ConfluenceDataStore.maxStoredLogs, "Ring buffer must stay exactly at 500 rows without overflow or silent loss")
        XCTAssertTrue(rowsAfterAppend.contains { $0.id == "bg-cap-24" })
        XCTAssertTrue(rowsAfterAppend.contains { $0.id == "main-cap-24" })
        XCTAssertTrue(rowsAfterAppend.contains { $0.id == "dup-shared-24" })

        // 17b. Concurrent stale-epoch background appends at 500-row cap + sync clearDiagnosticLogs() + post-clear sync flush
        let bgClearRace = Task.detached(priority: .userInitiated) {
            for i in 0..<25 {
                let stale = DiagnosticLogSnapshot(
                    id: "pre-clear-race-\(i)",
                    timestamp: Date(timeIntervalSince1970: base + 3_000.0 + Double(i)),
                    severity: .error,
                    category: .feed,
                    message: "Pre-clear concurrent append \(i)"
                )
                _ = await actor.appendDiagnosticLogs([stale], epoch: 0)
            }
        }

        try? await Task.sleep(for: .milliseconds(5))
        store.clearDiagnosticLogs()
        let postClearSurvivor = DiagnosticLogSnapshot(
            id: "post-clear-survivor",
            timestamp: Date(timeIntervalSince1970: base + 5_000.0),
            severity: .info,
            category: .engine,
            message: "Post-clear survivor"
        )
        store.appendDiagnosticLog(postClearSurvivor)
        store.flushDiagnosticLogs()

        await bgClearRace.value
        await store.flushDiagnosticLogsAsync()

        let healthAfterSyncClear = await store.persistenceHealthSnapshot()
        XCTAssertEqual(
            healthAfterSyncClear.failedSaveCount,
            0,
            "Concurrent 500-row append + sync clear must produce 0 failed saves (last error: \(healthAfterSyncClear.lastSaveErrorDescription ?? "none"))"
        )
        let rowsAfterSyncClear = await store.fetchDiagnosticLogsAsync(limit: 600)
        XCTAssertLessThanOrEqual(rowsAfterSyncClear.count, ConfluenceDataStore.maxStoredLogs)
        XCTAssertTrue(rowsAfterSyncClear.contains { $0.id == "post-clear-survivor" }, "Post-clear log must be preserved cleanly")
        XCTAssertFalse(
            rowsAfterSyncClear.contains {
                $0.id.hasPrefix("pre-clear-race-")
                    || $0.id.hasPrefix("init-")
                    || $0.id.hasPrefix("bg-cap-")
                    || $0.id.hasPrefix("main-cap-")
            },
            "Zero pre-clear diagnostic rows may resurrect after sync clearDiagnosticLogs()"
        )

        // 17c. Concurrent clearDiagnosticLogsAsync() + MainActor sync flushDiagnosticLogs() at 500-row cap
        let reseed500: [DiagnosticLogSnapshot] = (0..<ConfluenceDataStore.maxStoredLogs).map { i in
            DiagnosticLogSnapshot(
                id: String(format: "reseed-%04d", i),
                timestamp: Date(timeIntervalSince1970: base + 6_000.0 + Double(i)),
                severity: .info,
                category: .engine,
                message: "Reseeded row \(i)"
            )
        }
        store.appendDiagnosticLogs(reseed500)
        XCTAssertEqual(store.fetchDiagnosticLogs(limit: 600).count, ConfluenceDataStore.maxStoredLogs)

        let asyncClearTask = Task { @MainActor in
            await store.clearDiagnosticLogsAsync()
        }
        for i in 0..<6 {
            store.appendDiagnosticLog(DiagnosticLogSnapshot(
                id: "during-async-clear-\(i)",
                timestamp: Date(timeIntervalSince1970: base + 7_000.0 + Double(i)),
                severity: .info,
                category: .engine,
                message: "Sync flush overlapping async clear \(i)"
            ))
            store.flushDiagnosticLogs()
            await Task.yield()
        }
        let asyncClearOK = await asyncClearTask.value
        XCTAssertTrue(asyncClearOK)

        let finalHealth = await store.persistenceHealthSnapshot()
        XCTAssertEqual(
            finalHealth.failedSaveCount,
            0,
            "Concurrent clearDiagnosticLogsAsync + sync flushDiagnosticLogs at 500-row cap must produce 0 failed saves (last error: \(finalHealth.lastSaveErrorDescription ?? "none"))"
        )
        let finalRows = await store.fetchDiagnosticLogsAsync(limit: 600)
        XCTAssertLessThanOrEqual(finalRows.count, ConfluenceDataStore.maxStoredLogs)
        XCTAssertFalse(finalRows.contains { $0.id.hasPrefix("reseed-") }, "Zero pre-clear reseed rows may survive async clear")
    }

    // MARK: - 18. Opposing trapDirection Veto Safety & Single-Sided Chop Dedup Across Scans

    @MainActor
    func testSignalJournalCoordinatorOpposingTrapVetoDoesNotSuppressStep2AndSingleSidedChopBlocksAcrossScans() throws {
        let (_, isolatedDefaults, suiteName) = makeIsolatedSettingsStore()
        defer { isolatedDefaults.removePersistentDomain(forName: suiteName) }

        let base: TimeInterval = 1_783_296_000
        let btcCandles: [Candle] = (0..<30).map { i in
            let ts = base + Double(i) * 3_600
            if i == 29 {
                return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 60_000, high: 60_500, low: 59_900, close: 59_980, volume: 120, isClosed: true)
            }
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 60_000, high: 60_350, low: 59_750, close: 60_020, volume: 100, isClosed: true)
        }
        let ethCandles: [Candle] = (0..<30).map { i in
            let ts = base + Double(i) * 3_600
            if i == 29 {
                return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 3_000, high: 3_020, low: 2_950, close: 3_005, volume: 120, isClosed: true)
            }
            return Candle(openTimeEpochSeconds: ts, closeTimeEpochSeconds: ts + 3_600, open: 3_000, high: 3_025, low: 2_980, close: 3_002, volume: 100, isClosed: true)
        }
        let barClose = btcCandles[29].closeTimeEpochSeconds
        let scanNow = barClose + 60.0

        let psych = PsychologyReport(
            signalCategory: .weakSignal,
            proDirection: .short,
            retailCrowdDirection: .long,
            provenanceBadge: "Test",
            whatHappened: "Test",
            beginnerPsychology: "Test",
            proPsychology: "Test",
            behavioralBadges: [],
            evidence: []
        )

        let btcBullTrap = BehavioralTrap(
            id: "opposing-bull-trap-btc",
            symbol: "BTC/USDT",
            direction: .bullTrap,
            triggerKind: .liquiditySwingSweep,
            level: 60_100,
            extremePrice: 60_500,
            triggerBarIndex: 29,
            triggerEpochSeconds: barClose,
            state: .active,
            expiresAtEpochSeconds: barClose + 86_400,
            pierceATRMultiple: 0.7,
            detail: "Swept 60100 swing high",
            computedScore: 72.0,
            alignedPillarCount: 2
        )
        let opposingVetoedLongWeakBTC = TradeSignal(
            id: "sig-opposing-veto-long-btc",
            fingerprint: "fp-opposing-veto-long-btc",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .weakSignal,
            direction: .long,
            trapDirection: .bullTrap, // Opposing trap veto (.short institutionalDirection vs .long signal)
            tier: .weakFiltered,
            confidencePercent: 62.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 59_900,
                entryHigh: 60_050,
                entryMid: 59_975,
                stopLoss: 59_500,
                tp1: 60_925,
                tp2: 61_400,
                riskPercent: 0.79,
                reward1Percent: 1.58,
                reward2Percent: 2.37,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: ["Opposing active Bull Trap veto"],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: [btcBullTrap]),
            recentCandles: btcCandles,
            dataProvider: "Binance Vision"
        )

        // 18a. Opposing trapDirection (.bullTrap) on Step-1 LONG .weakAndFiltered MUST leave trapKey == nil
        //      and MUST NOT suppress the qualifying SHORT Bull Trap in Step 2.
        let store = ConfluenceDataStore(inMemory: true)
        let coord = SignalJournalCoordinator(store: store, defaults: isolatedDefaults, runInitialLoad: false)
        _ = coord.captureFromScan(
            signals: [opposingVetoedLongWeakBTC],
            traps: [btcBullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )

        let btcLongWeak = try XCTUnwrap(
            coord.entries(for: .weakAndFiltered).first { $0.symbol == "BTC/USDT" && $0.direction == .long },
            "Step-1 opposing-vetoed LONG weak signal must still be journaled in .weakAndFiltered"
        )
        XCTAssertNil(btcLongWeak.trapKey, "Opposing .bullTrap veto on a LONG .weakAndFiltered row must NEVER stamp SHORT trapKey")
        XCTAssertNil(btcLongWeak.forensics?.trapKey, "Persisted forensics.trapKey must also stay nil for opposing-direction trap veto")

        let btcCapturedTraps = coord.entries(for: .trapAlerts).filter { $0.symbol == "BTC/USDT" && $0.direction == .short }
        XCTAssertEqual(btcCapturedTraps.count, 1, "Qualifying SHORT Bull Trap MUST be captured in .trapAlerts despite opposing LONG weak signal")
        XCTAssertEqual(
            btcCapturedTraps.first?.trapKey,
            "BTC/USDT|\(Timeframe.h1.rawValue)|\(TrapDirection.bullTrap.rawValue)|\(Int(barClose))"
        )

        // 18b. Same opposing-vetoed LONG weak signal (.bullTrap) must ALSO not suppress a co-occurring LONG Bear Trap
        let ethBearTrap = BehavioralTrap(
            id: "cooccurring-bear-trap-eth",
            symbol: "ETH/USDT",
            direction: .bearTrap,
            triggerKind: .liquiditySwingSweep,
            level: 2_990,
            extremePrice: 2_950,
            triggerBarIndex: 29,
            triggerEpochSeconds: barClose,
            state: .active,
            expiresAtEpochSeconds: barClose + 86_400,
            pierceATRMultiple: 0.8,
            detail: "Swept 2990 swing low",
            computedScore: 74.0,
            alignedPillarCount: 2
        )
        let opposingVetoedLongWeakETH = TradeSignal(
            id: "sig-opposing-veto-long-eth",
            fingerprint: "fp-opposing-veto-long-eth",
            symbol: "ETH/USDT",
            displayName: "Ethereum",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .weakSignal,
            direction: .long,
            trapDirection: .bullTrap, // Opposing trap veto
            tier: .weakFiltered,
            confidencePercent: 60.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 2_990,
                entryHigh: 3_010,
                entryMid: 3_000,
                stopLoss: 2_945,
                tp1: 3_110,
                tp2: 3_165,
                riskPercent: 1.83,
                reward1Percent: 3.66,
                reward2Percent: 5.50,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: ["Opposing active Bull Trap veto"],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: [ethBearTrap]),
            recentCandles: ethCandles,
            dataProvider: "Binance Vision"
        )
        _ = coord.captureFromScan(
            signals: [opposingVetoedLongWeakETH],
            traps: [ethBearTrap],
            candlesBySymbol: ["ETH/USDT": ethCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )

        let ethLongWeak = try XCTUnwrap(
            coord.entries(for: .weakAndFiltered).first { $0.symbol == "ETH/USDT" && $0.direction == .long }
        )
        XCTAssertNil(ethLongWeak.trapKey)
        let ethCapturedTraps = coord.entries(for: .trapAlerts).filter { $0.symbol == "ETH/USDT" && $0.direction == .long }
        XCTAssertEqual(ethCapturedTraps.count, 1, "Co-occurring LONG Bear Trap must NOT be suppressed by an opposing .bullTrap veto on a LONG weak signal")
        XCTAssertEqual(
            ethCapturedTraps.first?.trapKey,
            "ETH/USDT|\(Timeframe.h1.rawValue)|\(TrapDirection.bearTrap.rawValue)|\(Int(barClose))"
        )

        // 18c. Single-sided persisted "Direction conflict chop" row (ONLY LONG persisted because SHORT failed createEntry)
        //      MUST still block opposing SHORT Bull Trap resurrection across subsequent scans.
        let chopStore = ConfluenceDataStore(inMemory: true)
        let chopCoord = SignalJournalCoordinator(store: chopStore, defaults: isolatedDefaults, runInitialLoad: false)
        let strongLong = TradeSignal(
            id: "sig-single-chop-long",
            fingerprint: "fp-single-chop-long",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .strongSignal,
            direction: .long,
            tier: .aPlusInstitutional,
            confidencePercent: 75.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .long,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 59_900,
                entryHigh: 60_050,
                entryMid: 59_975,
                stopLoss: 59_500,
                tp1: 60_925,
                tp2: 61_400,
                riskPercent: 0.79,
                reward1Percent: 1.58,
                reward2Percent: 2.37,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            recentCandles: btcCandles,
            dataProvider: "Binance Vision"
        )
        // Pre-entry invalidated SHORT (close 59_980 > stopLoss 59_800) fails createEntry while chop-demoting strongLong
        let preInvalidatedTrapAlertShort = TradeSignal(
            id: "sig-single-chop-short-invalid",
            fingerprint: "fp-single-chop-short-invalid",
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            timeframe: .h1,
            htfTimeframe: .h4,
            category: .trapAlert,
            direction: .short,
            trapDirection: .bullTrap,
            tier: .trapWarning,
            confidencePercent: 72.0,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: .short,
            generatedAtEpochSeconds: scanNow,
            barCloseEpochSeconds: barClose,
            levels: TradeLevels(
                entryLow: 59_500,
                entryHigh: 59_600,
                entryMid: 59_550,
                stopLoss: 59_800,
                tp1: 59_050,
                tp2: 58_800,
                riskPercent: 0.42,
                reward1Percent: 0.84,
                reward2Percent: 1.26,
                riskRewardRatio: 2.0,
                tp2RiskRewardRatio: 3.0
            ),
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            overlays: ChartOverlayData(traps: [btcBullTrap]),
            recentCandles: btcCandles,
            dataProvider: "Binance Vision"
        )

        _ = chopCoord.captureFromScan(
            signals: [strongLong, preInvalidatedTrapAlertShort],
            traps: [btcBullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow
        )
        XCTAssertEqual(chopCoord.entries(for: .weakAndFiltered).count, 1, "Only the valid LONG chop-demoted side should persist")
        XCTAssertEqual(chopCoord.entries(for: .weakAndFiltered).first?.direction, .long)
        XCTAssertTrue(
            chopCoord.entries(for: .weakAndFiltered).first?.filterReason?.localizedCaseInsensitiveContains("Direction conflict chop") == true
        )
        XCTAssertTrue(chopCoord.entries(for: .trapAlerts).isEmpty, "Scan 1 must not resurrect chop-demoted Bull Trap")

        // Scan 2 on a freshly reloaded coordinator (empty in-memory step1HandledTrapBarKeys, signals: [])
        let scan2Coord = SignalJournalCoordinator(store: chopStore, defaults: isolatedDefaults, runInitialLoad: true)
        _ = scan2Coord.captureFromScan(
            signals: [],
            traps: [btcBullTrap],
            candlesBySymbol: ["BTC/USDT": btcCandles],
            livePrices: [:],
            timeframe: .h1,
            now: scanNow + 30.0
        )
        XCTAssertTrue(
            scan2Coord.entries(for: .trapAlerts).isEmpty,
            "Single-sided persisted LONG 'Direction conflict chop' row MUST block opposing SHORT Bull Trap resurrection on Scan 2"
        )
    }

    // MARK: - 19. MacroNewsCoordinator !isStale Buffered Delivery & Generation-Safe awaitActiveRefresh

    func testMacroNewsCoordinatorNotStaleDeliversBufferedResultAndSupersededWaiterDoesNotStealNewerGeneration() async throws {
        let gen1Body = """
        [
          {
            "id": "ev-cpi-gen1",
            "time": "2026-07-06T12:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "US CPI y/y",
            "importance": "high",
            "actual": null,
            "forecast": 2.9,
            "previous": 3.0,
            "timeMode": "exact"
          }
        ]
        """
        let gen2Body = """
        [
          {
            "id": "ev-nfp-gen2",
            "time": "2026-07-06T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "US Non-Farm Payrolls",
            "importance": "high",
            "actual": null,
            "forecast": 180.0,
            "previous": 175.0,
            "timeMode": "exact"
          }
        ]
        """

        func makeCoordinator(transport: any HTTPTransport, cacheDir: URL) -> MacroNewsCoordinator {
            let dummyHTTP = URLSessionHTTPClient()
            let calSvc = EconomicCalendarService(http: transport, cacheDirectory: cacheDir)
            let newsSvc = BreakingNewsService(http: transport)
            return MacroNewsCoordinator(
                http: dummyHTTP,
                calendarService: calSvc,
                newsService: newsSvc,
                cryptoRouter: CryptoOHLCVRouter(http: dummyHTTP),
                tradFiRouter: TradFiOHLCVRouter(http: dummyHTTP),
                okxPositioning: OKXPositioningAdapter(http: dummyHTTP),
                cftcCOT: CFTCCOTAdapter(http: dummyHTTP),
                orderFlowAdapter: CryptoOrderFlowAdapter(http: dummyHTTP),
                geminiClient: GeminiJudgeClient(http: dummyHTTP),
                deepseekClient: OpenAICompatibleJudgeClient(provider: .deepseek, http: dummyHTTP),
                openRouterClient: OpenAICompatibleJudgeClient(provider: .openrouter, http: dummyHTTP)
            )
        }

        actor CompletionLatch {
            private var done = false
            private var waiters: [CheckedContinuation<Void, Never>] = []

            func markDone() {
                done = true
                for w in waiters { w.resume() }
                waiters.removeAll()
            }

            func waitDone() async {
                guard !done else { return }
                await withCheckedContinuation { cont in
                    waiters.append(cont)
                }
            }
        }

        // 19a. Timed-out background refresh completes -> subsequent !isStale refreshIfStale MUST deliver buffered undeliveredResult immediately
        let dir1 = FileManager.default.temporaryDirectory.appendingPathComponent("macro_notstale_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir1, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir1) }

        let callCounter = OSAllocatedUnfairLock(initialState: 0)
        let latch1 = CompletionLatch()
        let stub1 = AsyncStubHTTPTransport { _ in
            callCounter.withLock { $0 += 1 }
            try? await Task.sleep(for: .milliseconds(220))
            await latch1.markDone()
            return HTTPResponseData(
                data: Data(gen1Body.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: Date(),
                latencyMs: 220.0
            )
        }
        let coord1 = makeCoordinator(transport: stub1, cacheDir: dir1)

        // Simulate background scan hitting timeout without spawning a foreground macroObserverTask
        let bgTimedOut = await coord1.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: true,
            maxWaitSeconds: 0.05
        )
        XCTAssertNil(bgTimedOut, "Initial call exceeding maxWaitSeconds must time out with nil")

        await latch1.waitDone()
        // Allow background refresh task to finish completeRefreshTask() and populate undeliveredResult + lastRefreshAt
        try? await Task.sleep(for: .milliseconds(120))

        // Next warm non-stale scan (calendarCurrentlyEmpty: false, within 15m TTL) MUST immediately receive buffered gen1 snapshot
        let immediateDelivered = await coord1.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: false,
            force: false,
            maxWaitSeconds: 0.0
        )
        XCTAssertNotNil(immediateDelivered, "!isStale refreshIfStale must immediately deliver buffered undeliveredResult after timeout")
        XCTAssertEqual(immediateDelivered?.calendarEvents?.first?.upstreamEventId, "ev-cpi-gen1")
        XCTAssertEqual(immediateDelivered?.calendarEvents?.first?.name, "US CPI y/y")
        XCTAssertEqual(callCounter.withLock { $0 }, 1, "Buffered delivery must not trigger a redundant network fetch")

        let secondNotStale = await coord1.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: false,
            force: false,
            maxWaitSeconds: 0.0
        )
        XCTAssertNil(secondNotStale, "Buffered undeliveredResult must be consumed atomically once")

        // 19b. Superseded awaitActiveRefresh() (gen 1 cancelled by force: true gen 2) and cancelled observers
        //      MUST NOT steal gen 2's undeliveredResult.
        actor SupersededGate {
            private var callIndex = 0
            private var gen1Started = false
            private var gen1Released = false
            private var gen2Returned = false
            private var startWaiters: [CheckedContinuation<Void, Never>] = []
            private var releaseWaiters: [CheckedContinuation<Void, Never>] = []
            private var gen2Waiters: [CheckedContinuation<Void, Never>] = []

            func nextCall() -> Int {
                callIndex += 1
                return callIndex
            }

            func blockGen1UntilReleased() async {
                gen1Started = true
                for w in startWaiters { w.resume() }
                startWaiters.removeAll()
                guard !gen1Released else { return }
                await withCheckedContinuation { cont in
                    releaseWaiters.append(cont)
                }
            }

            func waitUntilGen1Started() async {
                guard !gen1Started else { return }
                await withCheckedContinuation { cont in
                    startWaiters.append(cont)
                }
            }

            func releaseGen1() {
                gen1Released = true
                for w in releaseWaiters { w.resume() }
                releaseWaiters.removeAll()
            }

            func markGen2Returned() {
                gen2Returned = true
                for w in gen2Waiters { w.resume() }
                gen2Waiters.removeAll()
            }

            func waitUntilGen2Returned() async {
                guard !gen2Returned else { return }
                await withCheckedContinuation { cont in
                    gen2Waiters.append(cont)
                }
            }
        }

        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("macro_superseded_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir2, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir2) }

        let gate = SupersededGate()
        let stub2 = AsyncStubHTTPTransport { _ in
            let idx = await gate.nextCall()
            if idx == 1 {
                await gate.blockGen1UntilReleased()
                return HTTPResponseData(
                    data: Data(gen1Body.utf8),
                    statusCode: 200,
                    headers: [:],
                    serverDate: Date(),
                    latencyMs: 50.0
                )
            } else {
                await gate.markGen2Returned()
                return HTTPResponseData(
                    data: Data(gen2Body.utf8),
                    statusCode: 200,
                    headers: [:],
                    serverDate: Date(),
                    latencyMs: 5.0
                )
            }
        }
        let coord2 = makeCoordinator(transport: stub2, cacheDir: dir2)

        // Start gen 1 refresh and attach observer1 awaiting gen 1
        let gen1Start = await coord2.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: true,
            maxWaitSeconds: 0.0
        )
        XCTAssertNil(gen1Start)
        await gate.waitUntilGen1Started()

        let observer1 = Task {
            await coord2.awaitActiveRefresh()
        }
        // Allow observer1 to enter awaitActiveRefresh() and suspend on gen 1 task.value
        try? await Task.sleep(for: .milliseconds(120))

        // Caller 2 triggers force: true (cancels gen 1, starts gen 2 which completes quickly into undeliveredResult)
        let forceStart = await coord2.refreshIfStale(
            calendarEnabled: true,
            breakingNewsEnabled: false,
            calendarCurrentlyEmpty: true,
            force: true,
            maxWaitSeconds: 0.0
        )
        XCTAssertNil(forceStart)
        await gate.waitUntilGen2Returned()
        // Allow gen 2 task to store undeliveredResult = (2, gen2) and clear activeRefreshTask
        try? await Task.sleep(for: .milliseconds(150))

        // Now let cancelled gen 1 finish and unwind observer1
        await gate.releaseGen1()
        let obs1Result = await observer1.value
        XCTAssertNil(obs1Result, "Superseded gen-1 awaitActiveRefresh() MUST return nil and MUST NOT steal gen-2 undeliveredResult")

        // A cancelled observer task must also return nil without consuming gen-2 undeliveredResult
        let cancelledObserver = Task<MacroNewsRefreshResult?, Never> {
            try? await Task.sleep(for: .milliseconds(25))
            return await coord2.awaitActiveRefresh()
        }
        cancelledObserver.cancel()
        let cancelledResult = await cancelledObserver.value
        XCTAssertNil(cancelledResult, "Cancelled awaitActiveRefresh() must return nil without consuming undeliveredResult")

        // Caller 2's observer must still receive gen-2's intact undeliveredResult
        let gen2Delivered = await coord2.awaitActiveRefresh()
        XCTAssertNotNil(gen2Delivered, "Gen-2 undeliveredResult must remain intact after gen-1 unwind and cancelled observer")
        XCTAssertEqual(gen2Delivered?.calendarEvents?.first?.upstreamEventId, "ev-nfp-gen2")
        XCTAssertEqual(gen2Delivered?.calendarEvents?.first?.name, "US Non-Farm Payrolls")
        let afterGen2Consume = await coord2.awaitActiveRefresh()
        XCTAssertNil(afterGen2Consume)
    }
}
