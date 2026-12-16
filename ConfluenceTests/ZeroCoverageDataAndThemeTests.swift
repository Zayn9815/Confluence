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
}
