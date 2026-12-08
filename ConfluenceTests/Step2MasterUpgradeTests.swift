import XCTest
import Foundation
@testable import Confluence
import SignalEngine

final class Step2MasterUpgradeTests: XCTestCase {

    // MARK: - ChartEngineOption Resilient Decoding

    func testChartEngineOptionDecodesTradingViewWebAndFallsBackOnUnknown() throws {
        let validJSON = Data("\"tradingViewWeb\"".utf8)
        let decoded = try JSONDecoder().decode(ChartEngineOption.self, from: validJSON)
        XCTAssertEqual(decoded, .tradingViewWeb)

        let nativeJSON = Data("\"nativeLevels\"".utf8)
        let nativeDecoded = try JSONDecoder().decode(ChartEngineOption.self, from: nativeJSON)
        XCTAssertEqual(nativeDecoded, .nativeLevels)

        for removed in ["\"candleKit\"", "\"dgCharts\"", "\"swiftTradingView\"", "\"lightweightCharts\"", "\"removed_future_engine_v9\""] {
            let migrated = try JSONDecoder().decode(ChartEngineOption.self, from: Data(removed.utf8))
            XCTAssertEqual(migrated, .tradingViewWeb, "Expected removed engine \(removed) to migrate to .tradingViewWeb")
        }
    }

    // MARK: - CryptoOrderFlowVenueSymbols & Hard Non-Crypto Gate

    func testCryptoOrderFlowVenueSymbolsNormalizesMajorsAnd1000MultiplierMemes() {
        let btc = CryptoOrderFlowVenueSymbols.resolve(symbol: "BTC/USDT")
        XCTAssertEqual(btc.base, "BTC")
        XCTAssertEqual(btc.okxSwapInstId, "BTC-USDT-SWAP")
        XCTAssertEqual(btc.bybitLinearSymbol, "BTCUSDT")
        XCTAssertEqual(btc.binanceFuturesSymbol, "BTCUSDT")

        let pepe = CryptoOrderFlowVenueSymbols.resolve(symbol: "PEPE/USDT")
        XCTAssertEqual(pepe.base, "PEPE")
        XCTAssertEqual(pepe.okxSwapInstId, "PEPE-USDT-SWAP")
        XCTAssertEqual(pepe.bybitLinearSymbol, "1000PEPEUSDT")
        XCTAssertEqual(pepe.binanceFuturesSymbol, "1000PEPEUSDT")
        XCTAssertEqual(pepe.bybitSpotSymbol, "PEPEUSDT")
    }

    func testCryptoOrderFlowAdapterEnforcesHardNonCryptoGateWithZeroNetworkCalls() async {
        struct FailingHTTP: HTTPTransport {
            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                XCTFail("Network request must NEVER be issued for non-crypto markets")
                throw URLError(.cancelled)
            }

            func estimatedClockSkewSeconds() async -> TimeInterval {
                0
            }
        }

        let adapter = CryptoOrderFlowAdapter(http: FailingHTTP())
        let forexSnap = await adapter.fetchSnapshot(symbol: "EUR/USD", assetClass: .forex)
        let metalSnap = await adapter.fetchSnapshot(symbol: "XAU/USD", assetClass: .metals)
        let stockSnap = await adapter.fetchSnapshot(symbol: "AAPL", assetClass: .stocks)
        let indexSnap = await adapter.fetchSnapshot(symbol: "US500", assetClass: .indices)

        XCTAssertNil(forexSnap)
        XCTAssertNil(metalSnap)
        XCTAssertNil(stockSnap)
        XCTAssertNil(indexSnap)
    }

    // MARK: - TradingView Sync URL Layout Path Preservation

    @MainActor
    func testTradingViewSyncURLPreservesCustomLayoutPath() {
        let existing = URL(string: "https://www.tradingview.com/chart/AbCdEf12/?symbol=OANDA%3AEURUSD&interval=60")!
        let synced = TradingViewWebSessionManager.buildSyncURL(
            symbol: "BTC/USDT",
            timeframe: .h4,
            existingURL: existing,
            isDark: true
        )
        XCTAssertEqual(synced.host, "www.tradingview.com")
        XCTAssertEqual(synced.path, "/chart/AbCdEf12")
        XCTAssertTrue(synced.absoluteString.contains("BINANCE"))
        XCTAssertTrue(synced.absoluteString.contains("BTCUSDT"))
        XCTAssertTrue(synced.absoluteString.contains("interval=240"))
        XCTAssertTrue(synced.absoluteString.contains("theme=dark"))
    }

    // MARK: - SideStore Dynamic Bundle ID Backup Acceptance & tvLastChartURL Round-Trip

    func testBackupArchiveAcceptsSideStoreSuffixedBundleIDAndPreservesTVChartURL() throws {
        let payload = PersistedSettingsPayload()
        let archive = ConfluenceBackupArchive(
            schemaVersion: ConfluenceBackupArchive.currentSchemaVersion,
            appBundleId: "com.bilal.confluence.ABC123TEAM",
            appVersion: "1.5.0",
            settings: payload,
            signals: [],
            outcomes: [],
            tradeLedger: [],
            journalEntries: [],
            trackedJournalEntries: [],
            tvLastChartURL: "https://www.tradingview.com/chart/MyLayout1/?symbol=BINANCE:BTCUSDT&interval=60"
        )
        let encoded = try JSONEncoder().encode(archive)
        let decoded = try BackupArchiveService.decodeAndValidateArchive(from: encoded)
        XCTAssertEqual(decoded.appBundleId, "com.bilal.confluence.ABC123TEAM")
        XCTAssertEqual(
            decoded.tvLastChartURL,
            "https://www.tradingview.com/chart/MyLayout1/?symbol=BINANCE:BTCUSDT&interval=60"
        )
    }

    // MARK: - PersistedSettingsPayload Backwards Compatibility & Core Floor

    func testPersistedSettingsPayloadDecodesMissingOrderFlowAndDesktopWebFlagsSafely() throws {
        // Minimal legacy JSON omitting new Step 2+ fields and containing removed defaultChartViewMode must decode safely
        let legacyJSON = Data("{\"defaultChartViewMode\":\"confluence\"}".utf8)
        let decoded = try JSONDecoder().decode(PersistedSettingsPayload.self, from: legacyJSON)
        XCTAssertFalse(decoded.isOrderFlowEnabled)
        XCTAssertFalse(decoded.tradingViewPreferDesktop)
        XCTAssertEqual(decoded.chartEngine, .tradingViewWeb)
    }

    @MainActor
    func testAppSettingsCoreFloorBlocksDisablingLastCoreStrategy() {
        let store = AppSettingsStore()
        let original = store.payload
        defer { store.payload = original }

        store.payload.enabledStrategies = [.ictBos]
        let accepted = store.setStrategyEnforcingCoreFloor(.ictBos, enabled: false)
        XCTAssertFalse(accepted)
        XCTAssertTrue(store.payload.enabledStrategies.contains(.ictBos))

        let enabledAnother = store.setStrategyEnforcingCoreFloor(.momentumEmaPullback, enabled: true)
        XCTAssertTrue(enabledAnother)
        let disabledFirst = store.setStrategyEnforcingCoreFloor(.ictBos, enabled: false)
        XCTAssertTrue(disabledFirst)
        XCTAssertEqual(store.payload.enabledStrategies, [.momentumEmaPullback])
    }

    // MARK: - Wave 1 Commit 4: Order Flow Dynamic Scaling, Wall Tracker, Book Merge & News Wiring

    func testOrderFlowDynamicMultiplierParsingAndSpotMidSanityCheck() {
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "BTCUSDT"), 1.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "1000PEPEUSDT"), 1_000.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "SHIB1000USDT"), 1_000.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "10000SATSUSDT"), 10_000.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "1000000BABYDOGEUSDT"), 1_000_000.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "1MBABYDOGEUSDT"), 1_000_000.0)
        XCTAssertEqual(CryptoOrderFlowVenueSymbols.contractPriceMultiplier(forVenueSymbol: "PEPE-USDT-SWAP"), 1.0)

        // Spot-mid sanity check confirms matching parsed scale
        XCTAssertEqual(
            CryptoOrderFlowVenueSymbols.reconcilePriceScale(
                parsedScale: 1_000.0,
                futuresMid: 0.0105,
                spotMid: 0.0000105
            ),
            1_000.0
        )
        // Spot-mid sanity check rescues unlisted 10000x contract even if symbol didn't declare prefix
        XCTAssertEqual(
            CryptoOrderFlowVenueSymbols.reconcilePriceScale(
                parsedScale: 1.0,
                futuresMid: 0.25,
                spotMid: 0.000025
            ),
            10_000.0
        )
        // Spot-mid sanity check rescues false-positive multiplier if futures trades 1:1 with spot
        XCTAssertEqual(
            CryptoOrderFlowVenueSymbols.reconcilePriceScale(
                parsedScale: 1_000.0,
                futuresMid: 0.0000105,
                spotMid: 0.0000105
            ),
            1.0
        )
    }

    func testOrderFlowAdapterScalesMemeFuturesToSpotAndEnforcesDerivativeOnlyDeepBook() async {
        struct MockOrderFlowHTTP: HTTPTransport {
            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                let url = request.url?.absoluteString ?? ""
                if url.contains("api.bybit.com/v5/market/orderbook?category=linear&symbol=1000PEPEUSDT") {
                    let body = """
                    {"retCode":0,"result":{"b":[["0.01040","50000"],["0.01030","40000"]],"a":[["0.01060","45000"],["0.01070","35000"]]}}
                    """.data(using: .utf8)!
                    return HTTPResponseData(data: body, statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
                }
                if url.contains("api.bybit.com/v5/market/recent-trade?category=linear&symbol=1000PEPEUSDT") {
                    let body = """
                    {"retCode":0,"result":{"list":[{"price":"0.01050","size":"12000","side":"Buy","time":"1760000000000"}]}}
                    """.data(using: .utf8)!
                    return HTTPResponseData(data: body, statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
                }
                if url.contains("api.bybit.com/v5/market/orderbook?category=spot&symbol=DOGEUSDT") {
                    let body = """
                    {"retCode":0,"result":{"b":[["0.1500","1000"]],"a":[["0.1501","1000"]]}}
                    """.data(using: .utf8)!
                    return HTTPResponseData(data: body, statusCode: 200, headers: [:], serverDate: Date(), latencyMs: 10)
                }
                throw NetworkAdapterError.httpStatus(404, "Not found")
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 0 }
        }

        let adapter = CryptoOrderFlowAdapter(http: MockOrderFlowHTTP())
        let snap = await adapter.fetchSnapshot(
            symbol: "PEPE/USDT",
            assetClass: .crypto,
            preferredVenue: "Bybit",
            referenceSpotPrice: 0.0000105
        )
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.bestBid ?? 0, 0.0000104, accuracy: 1e-10)
        XCTAssertEqual(snap?.bestAsk ?? 0, 0.0000106, accuracy: 1e-10)
        XCTAssertEqual(snap?.recentTrades.first?.price ?? 0, 0.0000105, accuracy: 1e-10)

        // Derivative-only deep book must NOT fall back to spot when linear fails
        let derivOnly = await adapter.fetchDeepBook(
            symbol: "DOGE/USDT",
            assetClass: .crypto,
            venue: "Bybit",
            requireDerivativeOnly: true
        )
        XCTAssertNil(derivOnly, "Derivative WS sessions must never splice spot REST fallback into derivative orderbook")
        let allowSpot = await adapter.fetchDeepBook(
            symbol: "DOGE/USDT",
            assetClass: .crypto,
            venue: "Bybit",
            requireDerivativeOnly: false
        )
        XCTAssertNotNil(allowSpot)
    }

    func testOrderFlowWallTrackerFlickerGraceLargestSizeAndBookMergePreservesTopOfBook() {
        var tracker = OrderFlowWallTracker()
        let base: TimeInterval = 1_760_000_000
        let normalBids = [
            OrderBookLevel(price: 100.00, quantity: 10),
            OrderBookLevel(price: 99.90, quantity: 10),
            OrderBookLevel(price: 99.80, quantity: 10),
            // Two walls inside the same 2 bps bucket: larger wall at 99.700 (500) must beat smaller at 99.705 (100)
            OrderBookLevel(price: 99.705, quantity: 100),
            OrderBookLevel(price: 99.700, quantity: 500)
        ]
        let normalAsks = [
            OrderBookLevel(price: 100.10, quantity: 10),
            OrderBookLevel(price: 100.20, quantity: 10),
            OrderBookLevel(price: 100.30, quantity: 10)
        ]

        // t=0: first seen -> not yet confirmed
        XCTAssertTrue(tracker.update(bids: normalBids, asks: normalAsks, now: base).isEmpty)

        // t=3.5: still present -> refreshes lastSeen to 3.5 while keeping original t=0 firstSeen
        XCTAssertTrue(tracker.update(bids: normalBids, asks: normalAsks, now: base + 3.5).isEmpty)

        // t=4.0: brief 1-tick median flicker drops wall (0.5s since lastSeen <= 1.5s grace TTL)
        let flickeredBids = [
            OrderBookLevel(price: 100.00, quantity: 10),
            OrderBookLevel(price: 99.90, quantity: 10),
            OrderBookLevel(price: 99.80, quantity: 10)
        ]
        XCTAssertTrue(tracker.update(bids: flickeredBids, asks: normalAsks, now: base + 4.0).isEmpty)

        // t=4.8: wall reappears within 1.5s grace (4.8 - 3.5 = 1.3s <= 1.5s) -> keeps original t=0 firstSeen
        XCTAssertTrue(tracker.update(bids: normalBids, asks: normalAsks, now: base + 4.8).isEmpty)

        // t=6.2: wall confirmed at the LARGEST level's price (99.700, not 99.705)
        let confirmed = tracker.update(bids: normalBids, asks: normalAsks, now: base + 6.2)
        XCTAssertEqual(confirmed.count, 1)
        XCTAssertEqual(confirmed.first ?? 0, 99.700, accuracy: 1e-6)

        // Deep-book merge preserves fresher WS top-of-book and prunes stale deep levels
        var liveBids: [Double: Double] = [100.0: 25.0, 99.9: 15.0]
        var liveAsks: [Double: Double] = [100.1: 30.0, 100.2: 20.0]
        OrderFlowBookMerge.mergeDeepBookPreservingTopOfBook(
            liveBids: &liveBids,
            liveAsks: &liveAsks,
            deepBids: [
                OrderBookLevel(price: 100.0, quantity: 999.0), // inside WS band -> must NOT overwrite fresher 25.0
                OrderBookLevel(price: 99.5, quantity: 80.0)    // outside WS band -> merged
            ],
            deepAsks: [
                OrderBookLevel(price: 100.1, quantity: 999.0), // inside WS band -> must NOT overwrite fresher 30.0
                OrderBookLevel(price: 100.8, quantity: 90.0)   // outside WS band -> merged
            ]
        )
        XCTAssertEqual(liveBids[100.0], 25.0)
        XCTAssertEqual(liveBids[99.5], 80.0)
        XCTAssertEqual(liveAsks[100.1], 30.0)
        XCTAssertEqual(liveAsks[100.8], 90.0)
    }

    func testNewsTradeAnalyzerForwardsCryptoOrderFlowSnapshot() {
        let base: TimeInterval = 1_760_000_000
        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        var bars: [Candle] = []
        var price = 60_000.0
        let stepPrice = 80.0
        for i in 0..<90 {
            let mod = i % 10
            let delta = (mod == 4 || mod == 5) ? -stepPrice * 0.65 : stepPrice
            let o = price
            let c = max(1.0, price + delta)
            let h = max(o, c) + stepPrice * 0.45
            let l = min(o, c) - stepPrice * 0.35
            bars.append(
                Candle(
                    openTimeEpochSeconds: base + Double(i) * 3_600,
                    closeTimeEpochSeconds: base + Double(i + 1) * 3_600,
                    open: o,
                    high: h,
                    low: l,
                    close: c,
                    volume: 500.0 + Double(i % 7) * 40.0,
                    isClosed: true
                )
            )
            price = c
        }
        let lastClose = bars.last!.close
        let now = base + 90 * 3_600 + 30.0
        let summary = NewsMarketSummary(
            title: "Soft CPI Boosts Bitcoin",
            source: "Test",
            timestampEpochSeconds: now - 600,
            url: nil,
            severity: .high,
            headlineBias: .bullish,
            recap: "Dovish CPI",
            whyItMovesMarket: ["Lower yields support crypto"],
            assetImpacts: [
                NewsAssetImpactSummary(symbol: "BTC/USDT", displayName: "Bitcoin", direction: .bullish, rationale: "Dovish", severity: .high)
            ],
            isPreReleasePending: false,
            isWhipsawGuardActive: false
        )
        let buyTrades = (0..<20).map { i in
            OrderFlowTrade(
                price: lastClose + Double(i) * 0.5,
                quantity: 12.0,
                isBuyerMaker: false, // aggressive market BUY
                timestampEpochSeconds: now - Double(20 - i)
            )
        }
        let ofSnap = OrderFlowSnapshot(
            timestampEpochSeconds: now,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: lastClose,
            bestBid: lastClose - 2.0,
            bestAsk: lastClose + 2.0,
            spreadBps: 0.6,
            bids: [
                OrderBookLevel(price: lastClose - 2.0, quantity: 250),
                OrderBookLevel(price: lastClose - 10.0, quantity: 200),
                OrderBookLevel(price: lastClose - 25.0, quantity: 180)
            ],
            asks: [
                OrderBookLevel(price: lastClose + 2.0, quantity: 30),
                OrderBookLevel(price: lastClose + 10.0, quantity: 25),
                OrderBookLevel(price: lastClose + 25.0, quantity: 20)
            ],
            recentTrades: buyTrades,
            recentLiquidations: [],
            confirmedWallPrices: [lastClose - 2.0]
        )
        var config = EngineConfig()
        config.isOrderFlowEnabled = true
        let eval = NewsTradeAnalyzer.evaluateTrade(
            summary: summary,
            asset: btc,
            rawEntryCandles: bars,
            rawHTFCandles: [],
            timeframe: .h1,
            htfTimeframe: .h4,
            config: config,
            dataProvider: "Test",
            serverNowEpochSeconds: now,
            orderFlowSnapshot: ofSnap
        )
        XCTAssertNotNil(eval.signal)
        XCTAssertNotEqual(eval.signal?.orderFlowStatus, "off", "Crypto News-to-Trade evaluation must receive and score OrderFlowSnapshot when enabled")
        XCTAssertNotEqual(eval.signal?.orderFlowStatus, "unavailable", "Live OrderFlowSnapshot must be evaluated, not dropped as unavailable")
    }
}
