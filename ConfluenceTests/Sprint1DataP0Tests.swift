import Foundation
import XCTest
@testable import Confluence
import SignalEngine

final class Sprint1DataP0Tests: XCTestCase {

    // MARK: - P0-08: Macro Calendar Semantic Key & Forex Factory Deduplication

    func testBiquoteSimultaneousMacroPrintsSurviveWithUniqueSemanticKeysAndDedupExactDuplicates() throws {
        let json = """
        [
          {
            "id": "bq:1",
            "eventId": "ev:1",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "CPI m/m",
            "importance": "high",
            "actual": 0.4,
            "forecast": 0.3,
            "previous": 0.2,
            "timeMode": "exact"
          },
          {
            "id": "bq:2",
            "eventId": "ev:2",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "CPI y/y",
            "importance": "high",
            "actual": 2.9,
            "forecast": 2.8,
            "previous": 2.7,
            "timeMode": "exact"
          },
          {
            "id": "bq:3",
            "eventId": "ev:3",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Core CPI m/m",
            "importance": "high",
            "actual": 0.3,
            "forecast": 0.3,
            "previous": 0.3,
            "timeMode": "exact"
          },
          {
            "id": "bq:4",
            "eventId": "ev:4",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Core CPI y/y",
            "importance": "high",
            "actual": 3.3,
            "forecast": 3.2,
            "previous": 3.2,
            "timeMode": "exact"
          },
          {
            "id": "bq:5",
            "eventId": "ev:5",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Initial Jobless Claims",
            "importance": "high",
            "actual": 215,
            "forecast": 220,
            "previous": 222,
            "timeMode": "exact"
          },
          {
            "id": "bq:6",
            "eventId": "ev:6",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Continuing Claims",
            "importance": "medium",
            "actual": 1870,
            "forecast": 1850,
            "previous": 1845,
            "timeMode": "exact"
          },
          {
            "id": "bq:7",
            "eventId": "ev:7",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Retail Sales m/m",
            "importance": "high",
            "actual": 0.5,
            "forecast": 0.4,
            "previous": 0.3,
            "timeMode": "exact"
          },
          {
            "id": "bq:8",
            "eventId": "ev:8",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "Core Retail Sales m/m",
            "importance": "high",
            "actual": 0.4,
            "forecast": 0.3,
            "previous": 0.2,
            "timeMode": "exact"
          },
          {
            "id": "bq:9",
            "eventId": "ev:9",
            "time": "2026-11-12T14:45:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "ISM Manufacturing PMI",
            "importance": "high",
            "actual": 51.2,
            "forecast": 50.5,
            "previous": 50.1,
            "timeMode": "exact"
          },
          {
            "id": "bq:10",
            "eventId": "ev:10",
            "time": "2026-11-12T14:45:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "S&P Global Manufacturing PMI",
            "importance": "medium",
            "actual": 50.8,
            "forecast": 50.2,
            "previous": 49.9,
            "timeMode": "exact"
          },
          {
            "id": "bq:1-dup",
            "eventId": "ev:1-dup",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "CPI m/m",
            "importance": "high",
            "actual": null,
            "forecast": 0.3,
            "previous": 0.2,
            "timeMode": "exact"
          }
        ]
        """.data(using: .utf8)!

        let events = try EconomicCalendarService.parseBiquoteCalendarJSON(data: json)
        XCTAssertEqual(events.count, 10, "All 10 distinct same-day simultaneous releases must survive while exact duplicate collapses")
        XCTAssertEqual(Set(events.map(\.id)).count, 10, "Every event must have a unique SwiftUI ForEach ID")

        let cpiMoM = try XCTUnwrap(events.first { $0.name == "CPI m/m" })
        let cpiYoY = try XCTUnwrap(events.first { $0.name == "CPI y/y" })
        XCTAssertEqual(cpiMoM.canonicalIndicator, .cpi)
        XCTAssertEqual(cpiYoY.canonicalIndicator, .cpi)
        XCTAssertNotEqual(cpiMoM.semanticKey, cpiYoY.semanticKey)
        XCTAssertTrue(cpiMoM.semanticKey.hasPrefix("US|cpi|cpi_m_m|"))
        XCTAssertTrue(cpiYoY.semanticKey.hasPrefix("US|cpi|cpi_y_y|"))
        XCTAssertEqual(cpiMoM.actual, 0.4, "Published actual must not be overwritten by a duplicate nil-actual row")

        let coreMoM = try XCTUnwrap(events.first { $0.name == "Core CPI m/m" })
        let coreYoY = try XCTUnwrap(events.first { $0.name == "Core CPI y/y" })
        XCTAssertEqual(coreMoM.canonicalIndicator, .coreCpi)
        XCTAssertEqual(coreYoY.canonicalIndicator, .coreCpi)
        XCTAssertNotEqual(coreMoM.semanticKey, coreYoY.semanticKey)

        let initialClaims = try XCTUnwrap(events.first { $0.name == "Initial Jobless Claims" })
        let contClaims = try XCTUnwrap(events.first { $0.name == "Continuing Claims" })
        XCTAssertEqual(initialClaims.canonicalIndicator, .initialJoblessClaims)
        XCTAssertEqual(contClaims.canonicalIndicator, .initialJoblessClaims)
        XCTAssertNotEqual(initialClaims.semanticKey, contClaims.semanticKey)

        let retail = try XCTUnwrap(events.first { $0.name == "Retail Sales m/m" })
        let coreRetail = try XCTUnwrap(events.first { $0.name == "Core Retail Sales m/m" })
        XCTAssertEqual(retail.canonicalIndicator, .retailSales)
        XCTAssertEqual(coreRetail.canonicalIndicator, .retailSales)
        XCTAssertNotEqual(retail.semanticKey, coreRetail.semanticKey)

        let ismPmi = try XCTUnwrap(events.first { $0.name == "ISM Manufacturing PMI" })
        let spPmi = try XCTUnwrap(events.first { $0.name == "S&P Global Manufacturing PMI" })
        XCTAssertEqual(ismPmi.canonicalIndicator, .ismPmi)
        XCTAssertEqual(spPmi.canonicalIndicator, .ismPmi)
        XCTAssertNotEqual(ismPmi.semanticKey, spPmi.semanticKey)
    }

    func testForexFactorySimultaneousMacroPrintsSurviveAndExactDuplicatesCollapse() throws {
        let bomPrefix = Data([0xEF, 0xBB, 0xBF])
        let body = """
        [
          {
            "title": "CPI m/m",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "0.3%",
            "previous": "0.2%"
          },
          {
            "title": "CPI y/y",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "2.8%",
            "previous": "2.7%"
          },
          {
            "title": "Core CPI m/m",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "0.3%",
            "previous": "0.3%"
          },
          {
            "title": "Core CPI y/y",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "3.2%",
            "previous": "3.2%"
          },
          {
            "title": "Initial Jobless Claims",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "220K",
            "previous": "222K"
          },
          {
            "title": "Continuing Claims",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "Medium",
            "forecast": "1850K",
            "previous": "1845K"
          },
          {
            "title": "CPI m/m",
            "country": "USD",
            "date": "2026-11-12T08:30:00-05:00",
            "impact": "High",
            "forecast": "0.3%",
            "previous": "0.2%"
          }
        ]
        """.data(using: .utf8)!

        let events = try EconomicCalendarService.parseForexFactoryPayload(
            data: bomPrefix + body,
            contentType: "application/json"
        )
        XCTAssertEqual(events.count, 6, "All 6 distinct Forex Factory prints must survive and exact duplicate must collapse")
        XCTAssertEqual(Set(events.map(\.id)).count, 6, "Forex Factory output must never emit duplicate SwiftUI ForEach IDs")
        XCTAssertTrue(events.allSatisfy { $0.actual == nil && !$0.supportsActualRelease })

        let cpiMoM = try XCTUnwrap(events.first { $0.name == "CPI m/m" })
        let cpiYoY = try XCTUnwrap(events.first { $0.name == "CPI y/y" })
        XCTAssertEqual(cpiMoM.canonicalIndicator, .cpi)
        XCTAssertEqual(cpiYoY.canonicalIndicator, .cpi)
        XCTAssertNotEqual(cpiMoM.semanticKey, cpiYoY.semanticKey)
        XCTAssertTrue(cpiMoM.semanticKey.hasPrefix("US|cpi|cpi_m_m|"))
        XCTAssertTrue(cpiYoY.semanticKey.hasPrefix("US|cpi|cpi_y_y|"))
    }

    // MARK: - P0-09: 1,000x Meme-Perp Order Flow Scaling (REST & WebSocket)

    func testCryptoOrderFlowVenueSymbolsDivisorsForAllMemeTokensAndMajors() {
        let thousandTokens = ["PEPE", "SHIB", "FLOKI", "BONK", "LUNC", "XEC", "SATS", "RATS", "CAT", "WHY"]
        for base in thousandTokens {
            let resolved = CryptoOrderFlowVenueSymbols.resolve(symbol: "\(base)/USDT")
            XCTAssertEqual(resolved.base, base)
            XCTAssertEqual(resolved.bybitLinearPriceDivisor, 1_000.0, "\(base) Bybit linear divisor must be 1000.0")
            XCTAssertEqual(resolved.binanceFuturesPriceDivisor, 1_000.0, "\(base) Binance futures divisor must be 1000.0")
            XCTAssertEqual(resolved.binanceFuturesSymbol, "1000\(base)USDT")
            let expectedBybit = (base == "SHIB") ? "SHIB1000USDT" : "1000\(base)USDT"
            XCTAssertEqual(resolved.bybitLinearSymbol, expectedBybit)
            XCTAssertEqual(resolved.bybitSpotSymbol, "\(base)USDT")
        }

        let prefixedPepe = CryptoOrderFlowVenueSymbols.resolve(symbol: "1000PEPE/USDT")
        XCTAssertEqual(prefixedPepe.base, "PEPE")
        XCTAssertEqual(prefixedPepe.bybitLinearPriceDivisor, 1_000.0)
        XCTAssertEqual(prefixedPepe.binanceFuturesPriceDivisor, 1_000.0)

        let suffixedShib = CryptoOrderFlowVenueSymbols.resolve(symbol: "SHIB1000/USDT")
        XCTAssertEqual(suffixedShib.base, "SHIB")
        XCTAssertEqual(suffixedShib.bybitLinearSymbol, "SHIB1000USDT")
        XCTAssertEqual(suffixedShib.bybitLinearPriceDivisor, 1_000.0)
        XCTAssertEqual(suffixedShib.binanceFuturesPriceDivisor, 1_000.0)

        for major in ["BTC/USDT", "ETH/USDT", "SOL/USDT", "DOGE/USDT"] {
            let resolved = CryptoOrderFlowVenueSymbols.resolve(symbol: major)
            XCTAssertEqual(resolved.bybitLinearPriceDivisor, 1.0, "\(major) Bybit linear divisor must be 1.0")
            XCTAssertEqual(resolved.binanceFuturesPriceDivisor, 1.0, "\(major) Binance futures divisor must be 1.0")
        }
    }

    func testCryptoOrderFlowAdapterRESTScales1000xMemePerpsWhilePreservingUSDNotional() async throws {
        struct MockOrderFlowTransport: HTTPTransport {
            let responder: @Sendable (URLRequest) throws -> HTTPResponseData

            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                try responder(request)
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
        }

        let transport = MockOrderFlowTransport { request in
            let urlStr = request.url?.absoluteString ?? ""
            let body: String
            if urlStr.contains("api.bybit.com/v5/market/orderbook?category=linear&symbol=1000PEPEUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "b": [["0.01240", "5000"], ["0.01230", "3000"]],
                    "a": [["0.01260", "4000"], ["0.01270", "6000"]]
                  }
                }
                """
            } else if urlStr.contains("api.bybit.com/v5/market/recent-trade?category=linear&symbol=1000PEPEUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "list": [
                      {"price": "0.01250", "size": "8000", "side": "Buy", "time": "1760000000000"}
                    ]
                  }
                }
                """
            } else if urlStr.contains("api.bybit.com/v5/market/orderbook?category=linear&symbol=SHIB1000USDT") {
                // Force spot fallback on SHIB to verify Bybit spot stays 1x (never double-divided)
                throw NetworkAdapterError.httpStatus(404, "linear unavailable")
            } else if urlStr.contains("api.bybit.com/v5/market/orderbook?category=spot&symbol=SHIBUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "b": [["0.00002500", "2000000"]],
                    "a": [["0.00002520", "3000000"]]
                  }
                }
                """
            } else if urlStr.contains("api.bybit.com/v5/market/recent-trade?category=spot&symbol=SHIBUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "list": [
                      {"price": "0.00002510", "size": "1000000", "side": "Sell", "time": "1760000001000"}
                    ]
                  }
                }
                """
            } else if urlStr.contains("fapi.binance.com/fapi/v1/depth?symbol=1000PEPEUSDT") {
                body = """
                {
                  "bids": [["0.01240", "5000"], ["0.01230", "3000"]],
                  "asks": [["0.01260", "4000"], ["0.01270", "6000"]]
                }
                """
            } else if urlStr.contains("fapi.binance.com/fapi/v1/aggTrades?symbol=1000PEPEUSDT") {
                body = """
                [
                  {"p": "0.01250", "q": "8000", "m": false, "T": 1760000000000}
                ]
                """
            } else if urlStr.contains("api.bybit.com/v5/market/orderbook?category=linear&symbol=BTCUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "b": [["95000.0", "2.0"]],
                    "a": [["95010.0", "1.5"]]
                  }
                }
                """
            } else if urlStr.contains("api.bybit.com/v5/market/recent-trade?category=linear&symbol=BTCUSDT") {
                body = """
                {
                  "retCode": 0,
                  "result": {
                    "list": [
                      {"price": "95005.0", "size": "0.5", "side": "Buy", "time": "1760000002000"}
                    ]
                  }
                }
                """
            } else {
                throw NetworkAdapterError.httpStatus(404, "not mocked")
            }

            return HTTPResponseData(
                data: Data(body.utf8),
                statusCode: 200,
                headers: [:],
                serverDate: nil,
                latencyMs: 25.0
            )
        }

        let adapter = CryptoOrderFlowAdapter(http: transport)

        // 1. Bybit Linear 1000PEPEUSDT -> 1x normalized price, 1000x qty, exact USD notional preserved
        let rawBybitSnap = await adapter.fetchSnapshot(symbol: "PEPE/USDT", assetClass: .crypto, preferredVenue: "Bybit")
        let bybitSnap = try XCTUnwrap(rawBybitSnap)
        XCTAssertEqual(bybitSnap.venue, "Bybit")
        XCTAssertEqual(bybitSnap.bestBid, 0.00001240, accuracy: 1e-12)
        XCTAssertEqual(bybitSnap.bestAsk, 0.00001260, accuracy: 1e-12)
        XCTAssertEqual(bybitSnap.midPrice, 0.00001250, accuracy: 1e-12)
        let bybitTopBid = try XCTUnwrap(bybitSnap.bids.first)
        XCTAssertEqual(bybitTopBid.quantity, 5_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(bybitTopBid.price * bybitTopBid.quantity, 0.01240 * 5_000.0, accuracy: 1e-9)
        let bybitTrade = try XCTUnwrap(bybitSnap.recentTrades.first)
        XCTAssertEqual(bybitTrade.price, 0.00001250, accuracy: 1e-12)
        XCTAssertEqual(bybitTrade.quantity, 8_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(bybitTrade.price * bybitTrade.quantity, 100.0, accuracy: 1e-9)

        // 2. Binance USD-M Futures 1000PEPEUSDT -> 1x normalized price, 1000x qty, exact USD notional preserved
        let rawBinanceSnap = await adapter.fetchSnapshot(symbol: "PEPE/USDT", assetClass: .crypto, preferredVenue: "Binance")
        let binanceSnap = try XCTUnwrap(rawBinanceSnap)
        XCTAssertEqual(binanceSnap.venue, "Binance")
        XCTAssertEqual(binanceSnap.bestBid, 0.00001240, accuracy: 1e-12)
        XCTAssertEqual(binanceSnap.bestAsk, 0.00001260, accuracy: 1e-12)
        XCTAssertEqual(binanceSnap.midPrice, 0.00001250, accuracy: 1e-12)
        let binanceTopAsk = try XCTUnwrap(binanceSnap.asks.first)
        XCTAssertEqual(binanceTopAsk.quantity, 4_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binanceTopAsk.price * binanceTopAsk.quantity, 0.01260 * 4_000.0, accuracy: 1e-9)
        let binanceTrade = try XCTUnwrap(binanceSnap.recentTrades.first)
        XCTAssertEqual(binanceTrade.price, 0.00001250, accuracy: 1e-12)
        XCTAssertEqual(binanceTrade.quantity, 8_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binanceTrade.price * binanceTrade.quantity, 100.0, accuracy: 1e-9)

        // 3. Deep book refresh paths normalize identically
        let rawBybitDeep = await adapter.fetchDeepBook(symbol: "PEPE/USDT", assetClass: .crypto, venue: "Bybit")
        let bybitDeep = try XCTUnwrap(rawBybitDeep)
        let bybitDeepBid = try XCTUnwrap(bybitDeep.bids.first)
        XCTAssertEqual(bybitDeepBid.price, 0.00001240, accuracy: 1e-12)
        XCTAssertEqual(bybitDeepBid.quantity, 5_000_000.0, accuracy: 1e-6)
        let rawBinanceDeep = await adapter.fetchDeepBook(symbol: "PEPE/USDT", assetClass: .crypto, venue: "Binance")
        let binanceDeep = try XCTUnwrap(rawBinanceDeep)
        let binanceDeepAsk = try XCTUnwrap(binanceDeep.asks.first)
        XCTAssertEqual(binanceDeepAsk.price, 0.00001260, accuracy: 1e-12)
        XCTAssertEqual(binanceDeepAsk.quantity, 4_000_000.0, accuracy: 1e-6)

        // 4. Bybit Spot fallback (SHIBUSDT) stays 1x without dividing by 1000
        let rawShibSpotSnap = await adapter.fetchSnapshot(symbol: "SHIB/USDT", assetClass: .crypto, preferredVenue: "Bybit")
        let shibSpotSnap = try XCTUnwrap(rawShibSpotSnap)
        let shibTopBid = try XCTUnwrap(shibSpotSnap.bids.first)
        let shibTrade = try XCTUnwrap(shibSpotSnap.recentTrades.first)
        XCTAssertEqual(shibSpotSnap.bestBid, 0.00002500, accuracy: 1e-12)
        XCTAssertEqual(shibTopBid.quantity, 2_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(shibTrade.price, 0.00002510, accuracy: 1e-12)

        // 5. Major asset (BTC/USDT) remains completely unscaled (divisor = 1.0)
        let rawBtcSnap = await adapter.fetchSnapshot(symbol: "BTC/USDT", assetClass: .crypto, preferredVenue: "Bybit")
        let btcSnap = try XCTUnwrap(rawBtcSnap)
        let btcTopBid = try XCTUnwrap(btcSnap.bids.first)
        let btcTrade = try XCTUnwrap(btcSnap.recentTrades.first)
        XCTAssertEqual(btcSnap.bestBid, 95_000.0, accuracy: 1e-9)
        XCTAssertEqual(btcTopBid.quantity, 2.0, accuracy: 1e-9)
        XCTAssertEqual(btcTrade.price, 95_005.0, accuracy: 1e-9)
    }

    func testLiveOrderFlowWebSocketParsersScaleBybitLinearAndBinanceFutures1000xPreservingNotional() throws {
        let pepeSyms = CryptoOrderFlowVenueSymbols.resolve(symbol: "PEPE/USDT")
        let btcSyms = CryptoOrderFlowVenueSymbols.resolve(symbol: "BTC/USDT")

        // Bybit Linear Orderbook Snapshot + Zero-Qty Delta Removal
        let bybitBookJSON = """
        {
          "topic": "orderbook.50.1000PEPEUSDT",
          "type": "snapshot",
          "data": {
            "seq": 42,
            "b": [["0.01240", "5000"], ["0.01220", "0"]],
            "a": [["0.01260", "4000"]]
          }
        }
        """
        let bybitBookEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBybitMessage(bybitBookJSON, priceDivisor: pepeSyms.bybitLinearPriceDivisor)
        )
        guard case .orderBook(let isSnapshot, let seq, let bidChanges, let askChanges) = bybitBookEvent else {
            XCTFail("Expected Bybit orderBook event")
            return
        }
        XCTAssertTrue(isSnapshot)
        XCTAssertEqual(seq, 42)
        XCTAssertEqual(bidChanges.count, 2)
        if case .upsert(let bidPx, let bidQty) = bidChanges[0] {
            XCTAssertEqual(bidPx, 0.00001240, accuracy: 1e-12)
            XCTAssertEqual(bidQty, 5_000_000.0, accuracy: 1e-6)
            XCTAssertEqual(bidPx * bidQty, 0.01240 * 5_000.0, accuracy: 1e-9)
        } else {
            XCTFail("Expected upsert for positive Bybit bid")
        }
        if case .remove(let removedPx) = bidChanges[1] {
            XCTAssertEqual(removedPx, 0.00001220, accuracy: 1e-12)
        } else {
            XCTFail("Expected remove for zero-qty Bybit bid")
        }
        let firstAskChange = try XCTUnwrap(askChanges.first)
        if case .upsert(let askPx, let askQty) = firstAskChange {
            XCTAssertEqual(askPx, 0.00001260, accuracy: 1e-12)
            XCTAssertEqual(askQty, 4_000_000.0, accuracy: 1e-6)
            XCTAssertEqual(askPx * askQty, 0.01260 * 4_000.0, accuracy: 1e-9)
        } else {
            XCTFail("Expected upsert for positive Bybit ask")
        }

        // Bybit Linear Public Trade
        let bybitTradeJSON = """
        {
          "topic": "publicTrade.1000PEPEUSDT",
          "data": [
            {"p": "0.01250", "v": "8000", "S": "Buy", "T": 1760000000000}
          ]
        }
        """
        let bybitTradeEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBybitMessage(bybitTradeJSON, priceDivisor: pepeSyms.bybitLinearPriceDivisor)
        )
        guard case .trades(let bybitTrades) = bybitTradeEvent, let bTrade = bybitTrades.first else {
            XCTFail("Expected Bybit trades event")
            return
        }
        XCTAssertEqual(bTrade.price, 0.00001250, accuracy: 1e-12)
        XCTAssertEqual(bTrade.quantity, 8_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(bTrade.price * bTrade.quantity, 100.0, accuracy: 1e-9)

        // Bybit Linear Liquidation
        let bybitLiqJSON = """
        {
          "topic": "allLiquidation.1000PEPEUSDT",
          "data": [
            {"p": "0.01230", "v": "10000", "S": "Sell", "T": 1760000001000}
          ]
        }
        """
        let bybitLiqEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBybitMessage(bybitLiqJSON, priceDivisor: pepeSyms.bybitLinearPriceDivisor)
        )
        guard case .liquidations(let bybitLiqs) = bybitLiqEvent, let bLiq = bybitLiqs.first else {
            XCTFail("Expected Bybit liquidations event")
            return
        }
        XCTAssertEqual(bLiq.price, 0.00001230, accuracy: 1e-12)
        XCTAssertEqual(bLiq.sizeInSameUnits, 10_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(bLiq.price * bLiq.sizeInSameUnits, 123.0, accuracy: 1e-9)
        XCTAssertTrue(bLiq.isLongLiquidation)

        // Binance Futures Depth
        let binanceDepthJSON = """
        {
          "stream": "1000pepeusdt@depth20@500ms",
          "data": {
            "b": [["0.01240", "5000"]],
            "a": [["0.01260", "4000"]]
          }
        }
        """
        let binanceDepthEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBinanceMessage(
                binanceDepthJSON,
                expectedSymbol: pepeSyms.binanceFuturesSymbol,
                priceDivisor: pepeSyms.binanceFuturesPriceDivisor
            )
        )
        guard case .depth(let binBids, let binAsks) = binanceDepthEvent else {
            XCTFail("Expected Binance depth event")
            return
        }
        let binTopBid = try XCTUnwrap(binBids.first)
        let binTopAsk = try XCTUnwrap(binAsks.first)
        XCTAssertEqual(binTopBid.price, 0.00001240, accuracy: 1e-12)
        XCTAssertEqual(binTopBid.quantity, 5_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binTopBid.price * binTopBid.quantity, 62.0, accuracy: 1e-9)
        XCTAssertEqual(binTopAsk.price, 0.00001260, accuracy: 1e-12)
        XCTAssertEqual(binTopAsk.quantity, 4_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binTopAsk.price * binTopAsk.quantity, 50.4, accuracy: 1e-9)

        // Binance Futures AggTrade
        let binanceTradeJSON = """
        {
          "stream": "1000pepeusdt@aggTrade",
          "data": {"p": "0.01250", "q": "8000", "m": false, "T": 1760000000000}
        }
        """
        let binanceTradeEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBinanceMessage(
                binanceTradeJSON,
                expectedSymbol: pepeSyms.binanceFuturesSymbol,
                priceDivisor: pepeSyms.binanceFuturesPriceDivisor
            )
        )
        guard case .trade(let binTrade) = binanceTradeEvent else {
            XCTFail("Expected Binance aggTrade event")
            return
        }
        XCTAssertEqual(binTrade.price, 0.00001250, accuracy: 1e-12)
        XCTAssertEqual(binTrade.quantity, 8_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binTrade.price * binTrade.quantity, 100.0, accuracy: 1e-9)

        // Binance Futures Liquidation (forceOrder)
        let binanceLiqJSON = """
        {
          "stream": "!forceOrder@arr",
          "data": {
            "o": {"s": "1000PEPEUSDT", "p": "0.01230", "q": "10000", "S": "SELL", "T": 1760000001000}
          }
        }
        """
        let binanceLiqEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBinanceMessage(
                binanceLiqJSON,
                expectedSymbol: pepeSyms.binanceFuturesSymbol,
                priceDivisor: pepeSyms.binanceFuturesPriceDivisor
            )
        )
        guard case .liquidation(let binLiq) = binanceLiqEvent else {
            XCTFail("Expected Binance forceOrder liquidation event")
            return
        }
        XCTAssertEqual(binLiq.price, 0.00001230, accuracy: 1e-12)
        XCTAssertEqual(binLiq.sizeInSameUnits, 10_000_000.0, accuracy: 1e-6)
        XCTAssertEqual(binLiq.price * binLiq.sizeInSameUnits, 123.0, accuracy: 1e-9)
        XCTAssertTrue(binLiq.isLongLiquidation)

        // BTC/USDT stays 1x on WebSocket
        let btcTradeJSON = """
        {
          "stream": "btcusdt@aggTrade",
          "data": {"p": "95000.0", "q": "0.25", "m": true, "T": 1760000002000}
        }
        """
        let btcTradeEvent = try XCTUnwrap(
            LiveOrderFlowParser.parseBinanceMessage(
                btcTradeJSON,
                expectedSymbol: btcSyms.binanceFuturesSymbol,
                priceDivisor: btcSyms.binanceFuturesPriceDivisor
            )
        )
        guard case .trade(let btcTrade) = btcTradeEvent else {
            XCTFail("Expected BTC trade event")
            return
        }
        XCTAssertEqual(btcTrade.price, 95_000.0, accuracy: 1e-9)
        XCTAssertEqual(btcTrade.quantity, 0.25, accuracy: 1e-9)
    }

    // MARK: - P0-10: Authoritative Market-Data Clock Skew Allowlist & Rolling 5-Sample Median

    func testAuthoritativeClockHostAllowlistAcceptsMarketDataHostsAndRejectsUntrustedHosts() {
        let allowed = [
            "okx.com",
            "www.okx.com",
            "WWW.OKX.COM.",
            "bybit.com",
            "api.bybit.com",
            "binance.com",
            "fapi.binance.com",
            "binance.vision",
            "data-api.binance.vision",
            "api.binance.vision",
            "kraken.com",
            "api.kraken.com",
            "query1.finance.yahoo.com",
            "query2.finance.yahoo.com",
            "biquote.io"
        ]
        for host in allowed {
            XCTAssertTrue(URLSessionHTTPClient.isAuthoritativeClockHost(host), "Expected \(host) to be authoritative")
        }

        let rejected: [String?] = [
            nil,
            "",
            "forexfactory.com",
            "nfs.faireconomy.media",
            "rss.example.com",
            "www.fxstreet.com",
            "www.coindesk.com",
            "evilokx.com",
            "fakebinance.vision",
            "finance.yahoo.com",
            "github.com",
            "generativelanguage.googleapis.com",
            "api.deepseek.com",
            "openrouter.ai"
        ]
        for host in rejected {
            XCTAssertFalse(
                URLSessionHTTPClient.isAuthoritativeClockHost(host),
                "Expected \(host ?? "nil") to be rejected from clock skew allowlist"
            )
        }
    }

    func testHTTPClientClockSkewRejectsCDNErrorSlowAndNonAuthoritativeResponses() async {
        let client = URLSessionHTTPClient()
        let baseReceive = Date(timeIntervalSince1970: 1_760_000_000)

        // Seed valid baseline: serverDate = receive + 2.0s, latency = 200ms -> adjusted skew = 2.0 + 0.1 = 2.1s
        let acceptedBaseline = await client.recordClockSkewSampleIfEligible(
            host: "api.binance.vision",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(2.0),
            receiveDate: baseReceive,
            latencyMs: 200.0
        )
        XCTAssertTrue(acceptedBaseline)
        let baselineSkew = await client.estimatedClockSkewSeconds()
        XCTAssertEqual(baselineSkew, 2.1, accuracy: 1e-6)

        // 1. CDN-cached Age: 600 must NEVER poison skew
        let cdnAged600 = await client.recordClockSkewSampleIfEligible(
            host: "www.okx.com",
            statusCode: 200,
            headers: ["Age": "600"],
            serverDate: baseReceive.addingTimeInterval(-600.0),
            receiveDate: baseReceive,
            latencyMs: 80.0
        )
        XCTAssertFalse(cdnAged600)

        // 2. Boundary Age: 11 (> 10s limit) rejected
        let cdnAged11 = await client.recordClockSkewSampleIfEligible(
            host: "www.okx.com",
            statusCode: 200,
            headers: ["age": "11"],
            serverDate: baseReceive.addingTimeInterval(-300.0),
            receiveDate: baseReceive,
            latencyMs: 80.0
        )
        XCTAssertFalse(cdnAged11)

        // 3. HTTP 404 and HTTP 500 error responses rejected
        let err404 = await client.recordClockSkewSampleIfEligible(
            host: "api.bybit.com",
            statusCode: 404,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(-500.0),
            receiveDate: baseReceive,
            latencyMs: 50.0
        )
        let err500 = await client.recordClockSkewSampleIfEligible(
            host: "fapi.binance.com",
            statusCode: 500,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(500.0),
            receiveDate: baseReceive,
            latencyMs: 50.0
        )
        XCTAssertFalse(err404)
        XCTAssertFalse(err500)

        // 4. Slow latency >= 5000ms rejected
        let slow5000 = await client.recordClockSkewSampleIfEligible(
            host: "api.kraken.com",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(-400.0),
            receiveDate: baseReceive,
            latencyMs: 5_000.0
        )
        let slow7500 = await client.recordClockSkewSampleIfEligible(
            host: "api.kraken.com",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(-400.0),
            receiveDate: baseReceive,
            latencyMs: 7_500.0
        )
        XCTAssertFalse(slow5000)
        XCTAssertFalse(slow7500)

        // 5. Non-authoritative hosts (Forex Factory / RSS) rejected
        let ffHost = await client.recordClockSkewSampleIfEligible(
            host: "forexfactory.com",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(-900.0),
            receiveDate: baseReceive,
            latencyMs: 120.0
        )
        let rssHost = await client.recordClockSkewSampleIfEligible(
            host: "rss.example.com",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(900.0),
            receiveDate: baseReceive,
            latencyMs: 120.0
        )
        XCTAssertFalse(ffHost)
        XCTAssertFalse(rssHost)

        // Baseline skew must remain 100% unpoisoned
        let afterPoisonAttempts = await client.estimatedClockSkewSeconds()
        XCTAssertEqual(afterPoisonAttempts, 2.1, accuracy: 1e-6)

        // Boundary Age == 10 on authoritative host IS allowed
        let age10Accepted = await client.recordClockSkewSampleIfEligible(
            host: "query1.finance.yahoo.com",
            statusCode: 200,
            headers: ["age": "10"],
            serverDate: baseReceive.addingTimeInterval(2.3),
            receiveDate: baseReceive,
            latencyMs: 0.0
        )
        XCTAssertTrue(age10Accepted)
        let twoSampleMedian = await client.estimatedClockSkewSeconds()
        XCTAssertEqual(twoSampleMedian, 2.2, accuracy: 1e-6)
    }

    func testHTTPClientClockSkewRolling5SampleMedianFiltersOutlierSpikeAndAdjustsRTTMidpoint() async {
        let client = URLSessionHTTPClient()
        let baseReceive = Date(timeIntervalSince1970: 1_760_000_000)

        // Verify exact RTT midpoint sign convention:
        // If server clock is +3.5s ahead of device and RTT is 1000ms, server Date is stamped at midpoint (+3.0s vs receive).
        // Adjusted skew = (serverDate - receiveDate) + (1000ms / 2000.0) = 3.0 + 0.5 = +3.5s.
        let rttSample = URLSessionHTTPClient.computeClockSkewSample(
            host: "www.okx.com",
            statusCode: 200,
            headers: [:],
            serverDate: baseReceive.addingTimeInterval(3.0),
            receiveDate: baseReceive,
            latencyMs: 1_000.0
        )
        XCTAssertEqual(rttSample ?? .nan, 3.5, accuracy: 1e-6)

        // Feed 5 authoritative samples including one massive +450s outlier spike
        let samples: [(host: String, skew: Double)] = [
            ("api.binance.vision", 1.0),
            ("www.okx.com", 1.2),
            ("api.bybit.com", 0.9),
            ("biquote.io", 450.0),
            ("query2.finance.yahoo.com", 1.1)
        ]
        for entry in samples {
            let ok = await client.recordClockSkewSampleIfEligible(
                host: entry.host,
                statusCode: 200,
                headers: [:],
                serverDate: baseReceive.addingTimeInterval(entry.skew),
                receiveDate: baseReceive,
                latencyMs: 0.0
            )
            XCTAssertTrue(ok)
        }

        // Sorted window: [0.9, 1.0, 1.1, 1.2, 450.0] -> median MUST be 1.1 (outlier ignored)
        let medianWithSpike = await client.estimatedClockSkewSeconds()
        XCTAssertEqual(medianWithSpike, 1.1, accuracy: 1e-6)

        // Feed 4 additional clean samples so the rolling 5-sample window completely evicts the +450s spike
        for skew in [1.05, 1.15, 1.0, 1.2] {
            let ok = await client.recordClockSkewSampleIfEligible(
                host: "data-api.binance.vision",
                statusCode: 200,
                headers: [:],
                serverDate: baseReceive.addingTimeInterval(skew),
                receiveDate: baseReceive,
                latencyMs: 0.0
            )
            XCTAssertTrue(ok)
        }

        // Window is now [1.1, 1.05, 1.15, 1.0, 1.2] -> sorted [1.0, 1.05, 1.1, 1.15, 1.2] -> median 1.1
        let medianAfterEviction = await client.estimatedClockSkewSeconds()
        XCTAssertEqual(medianAfterEviction, 1.1, accuracy: 1e-6)
    }

    // MARK: - Iteration 2 Challenger Regression Tests (P0-08, P0-09, P0-10)

    func testP008SemanticKeyTrimsCountryFoldsDiacriticsHashesNonASCIIAndPreservesBiquoteForecast() throws {
        let releaseDate = Date(timeIntervalSince1970: 1_794_490_200) // 2026-11-12T13:30:00Z

        // 1. Country code whitespace trimming produces identical keys
        let trimmedCountry = EconomicCalendarService.makeSemanticKey(
            countryCode: "US",
            name: "CPI m/m",
            canonical: .cpi,
            date: releaseDate
        )
        let paddedCountry = EconomicCalendarService.makeSemanticKey(
            countryCode: " us ",
            name: "CPI m/m",
            canonical: .cpi,
            date: releaseDate
        )
        XCTAssertEqual(trimmedCountry, paddedCountry)

        // 2. Diacritic folding differentiates accented names instead of stripping leading accented letters
        let frenchKey = EconomicCalendarService.makeSemanticKey(
            countryCode: "EU",
            name: "Économie Index",
            canonical: nil,
            date: releaseDate
        )
        let germanKey = EconomicCalendarService.makeSemanticKey(
            countryCode: "EU",
            name: "Äconomie Index",
            canonical: nil,
            date: releaseDate
        )
        XCTAssertNotEqual(frenchKey, germanKey)
        XCTAssertTrue(frenchKey.contains("|economie_index|"))
        XCTAssertTrue(germanKey.contains("|aconomie_index|"))

        // 3. CJK and symbol-only titles fall back to deterministic FNV-1a 64-bit hex hash (zero empty-slug collision)
        let cjk1 = EconomicCalendarService.makeSemanticKey(countryCode: "JP", name: "消費者物価指数", canonical: nil, date: releaseDate)
        let cjk2 = EconomicCalendarService.makeSemanticKey(countryCode: "JP", name: "鉱工業生産", canonical: nil, date: releaseDate)
        XCTAssertNotEqual(cjk1, cjk2)
        XCTAssertFalse(cjk1.contains("||"), "Non-ASCII titles must never collapse to empty slug")
        XCTAssertTrue(cjk1.contains("|h_"))
        XCTAssertEqual(
            cjk1,
            EconomicCalendarService.makeSemanticKey(countryCode: "JP", name: "  消費者物価指数  ", canonical: nil, date: releaseDate)
        )

        let sym1 = EconomicCalendarService.makeSemanticKey(countryCode: "US", name: "—", canonical: nil, date: releaseDate)
        let sym2 = EconomicCalendarService.makeSemanticKey(countryCode: "US", name: "...", canonical: nil, date: releaseDate)
        XCTAssertNotEqual(sym1, sym2)

        // 4. Biquote duplicate nil-actual row with missing forecast/previous MUST NOT clobber populated forecast/previous
        let json = """
        [
          {
            "id": "bq:rich",
            "eventId": "ev:100",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": " US ",
            "currency": " usd ",
            "name": "CPI m/m",
            "importance": "high",
            "actual": null,
            "forecast": 0.3,
            "previous": 0.2,
            "timeMode": "exact"
          },
          {
            "id": "bq:sparse-dup",
            "eventId": "ev:100-dup",
            "time": "2026-11-12T13:30:00Z",
            "countryCode": "US",
            "currency": "USD",
            "name": "CPI m/m",
            "importance": "high",
            "actual": null,
            "forecast": null,
            "previous": null,
            "timeMode": "exact"
          }
        ]
        """.data(using: .utf8)!

        let events = try EconomicCalendarService.parseBiquoteCalendarJSON(data: json)
        XCTAssertEqual(events.count, 1)
        let event = try XCTUnwrap(events.first)
        XCTAssertEqual(event.countryCode, "US")
        XCTAssertEqual(event.currency, "USD")
        XCTAssertNil(event.actual)
        XCTAssertEqual(event.forecast, 0.3, "Sparse nil-actual duplicate must not overwrite populated forecast")
        XCTAssertEqual(event.previous, 0.2, "Sparse nil-actual duplicate must not overwrite populated previous")
    }

    func testP009BybitLinearResyncDisablesSpotFallbackAnd10000PrefixIsNotMangled() async throws {
        // 1. 10000-prefixed tokens must NOT have leading "1000" stripped into "0SATS" / "0WHY"
        let sats10k = CryptoOrderFlowVenueSymbols.resolve(symbol: "10000SATS/USDT")
        XCTAssertEqual(sats10k.base, "10000SATS")
        XCTAssertEqual(sats10k.bybitLinearPriceDivisor, 1.0)
        XCTAssertEqual(sats10k.binanceFuturesPriceDivisor, 1.0)

        let why10k = CryptoOrderFlowVenueSymbols.resolve(symbol: "10000WHY/USDT")
        XCTAssertEqual(why10k.base, "10000WHY")
        XCTAssertEqual(why10k.bybitLinearPriceDivisor, 1.0)

        // 2. When Bybit linear REST fails while spot REST succeeds:
        //    - allowSpotFallback: true returns spot book
        //    - allowSpotFallback: false (used during Bybit Linear WS resync) returns nil so spot keys never mix into 1000x linear WS deltas
        struct LinearFailSpotOkTransport: HTTPTransport {
            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                let urlStr = request.url?.absoluteString ?? ""
                if urlStr.contains("category=linear") {
                    throw NetworkAdapterError.httpStatus(404, "linear unavailable")
                }
                if urlStr.contains("category=spot&symbol=PEPEUSDT") {
                    let body = """
                    {
                      "retCode": 0,
                      "result": {
                        "b": [["0.00001001", "5000000"]],
                        "a": [["0.00001005", "4000000"]]
                      }
                    }
                    """
                    return HTTPResponseData(
                        data: Data(body.utf8),
                        statusCode: 200,
                        headers: [:],
                        serverDate: nil,
                        latencyMs: 20.0
                    )
                }
                throw NetworkAdapterError.httpStatus(404, "not mocked")
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
        }

        let adapter = CryptoOrderFlowAdapter(http: LinearFailSpotOkTransport())

        let withFallback = await adapter.fetchDeepBook(
            symbol: "PEPE/USDT",
            assetClass: .crypto,
            venue: "Bybit",
            allowSpotFallback: true
        )
        let spotBook = try XCTUnwrap(withFallback)
        XCTAssertEqual(spotBook.bids.first?.price ?? 0, 0.00001001, accuracy: 1e-12)

        let withoutFallback = await adapter.fetchDeepBook(
            symbol: "PEPE/USDT",
            assetClass: .crypto,
            venue: "Bybit",
            allowSpotFallback: false
        )
        XCTAssertNil(withoutFallback, "Bybit linear WS resync must never fall back to spot REST orderbook keys")
    }

    func testP010HostAllowlistRFC1035ValidationAndEmptyAgeHeaderRejection() {
        let malformedHosts: [String] = [
            ".okx.com",
            "..okx.com",
            "okx.com..",
            "evil..okx.com",
            "evil .okx.com",
            " okx.com",
            "okx.com ",
            "evil@attacker.okx.com",
            "evil.com/.okx.com",
            "evil:80.okx.com",
            "-bad.okx.com",
            "bad-.okx.com",
            "evil\n.okx.com",
            "okx.com\n"
        ]
        for host in malformedHosts {
            XCTAssertFalse(
                URLSessionHTTPClient.isAuthoritativeClockHost(host),
                "Malformed host '\(host)' must be rejected by RFC-1035 validator"
            )
        }

        // Absent Age header -> 0.0; empty/whitespace/malformed present Age header -> nil (rejected)
        XCTAssertEqual(URLSessionHTTPClient.parseAgeHeaderSeconds(nil), 0.0)
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds(""))
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds("   "))
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds("-1"))
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds("NaN"))
        XCTAssertNil(URLSessionHTTPClient.parseAgeHeaderSeconds("11, 0"))
        XCTAssertEqual(URLSessionHTTPClient.parseAgeHeaderSeconds("10"), 10.0)

        let now = Date(timeIntervalSince1970: 1_760_000_000)
        let emptyAgeSample = URLSessionHTTPClient.computeClockSkewSample(
            host: "www.okx.com",
            statusCode: 200,
            headers: ["Age": ""],
            serverDate: now,
            receiveDate: now,
            latencyMs: 50.0
        )
        XCTAssertNil(emptyAgeSample, "Present empty Age header must be rejected rather than treated as Age: 0")

        let whitespaceAgeSample = URLSessionHTTPClient.computeClockSkewSample(
            host: "www.okx.com",
            statusCode: 200,
            headers: ["age": "   "],
            serverDate: now,
            receiveDate: now,
            latencyMs: 50.0
        )
        XCTAssertNil(whitespaceAgeSample)
    }

    func testP010EndToEndCDNAge600AndMissingDateHeaderPreserveClockSkewSafety() async throws {
        // Case A: CDN-cached biquote.io OHLCV response with Age: 600 and stale Date (T - 600s)
        // must produce verifiedClockSkewSeconds == nil so resolveServerClock falls back cleanly
        // to HTTPClient's 0.0s skew instead of aborting CandleHygieneEngine with .excessiveClockSkew!
        struct CDNAge600Transport: HTTPTransport {
            let body: Data
            let staleServerDate: Date

            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                let headers = ["age": "600"]
                let receiveDate = Date()
                let verified = URLSessionHTTPClient.computeClockSkewSample(
                    host: request.url?.host,
                    statusCode: 200,
                    headers: headers,
                    serverDate: staleServerDate,
                    receiveDate: receiveDate,
                    latencyMs: 40.0
                )
                return HTTPResponseData(
                    data: body,
                    statusCode: 200,
                    headers: headers,
                    serverDate: staleServerDate,
                    latencyMs: 40.0,
                    verifiedClockSkewSeconds: verified
                )
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
        }

        let eur = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let localNow = Date().timeIntervalSince1970
        let barOpen = floor((localNow - 7_200.0) / 3_600.0) * 3_600.0
        let iso = ISO8601DateFormatter()
        let barTimeStr = iso.string(from: Date(timeIntervalSince1970: barOpen))
        let biquoteBody = """
        {
          "bars": [
            {"openTime": "\(barTimeStr)", "open": 1.0800, "high": 1.0820, "low": 1.0790, "close": 1.0815, "volume": 0, "isOpen": false}
          ]
        }
        """.data(using: .utf8)!

        let cdnTransport = CDNAge600Transport(
            body: biquoteBody,
            staleServerDate: Date(timeIntervalSince1970: localNow - 600.0)
        )
        let tradFiRouter = TradFiOHLCVRouter(http: cdnTransport)
        let bqRes = try await tradFiRouter.fetchCandles(asset: eur, timeframe: .h1, preference: .biquote)
        XCTAssertNil(bqRes.verifiedClockSkewSeconds, "Age: 600 response must not emit verifiedClockSkewSeconds")

        let cdnFallbackSkew = await cdnTransport.estimatedClockSkewSeconds()
        let cdnClock = MarketScannerCoordinator.resolveServerClock(
            verifiedClockSkewSeconds: bqRes.verifiedClockSkewSeconds,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: cdnFallbackSkew
        )
        XCTAssertEqual(cdnClock.clockSkew, 0.0, accuracy: 1e-6)
        let cdnSanitized = CandleHygieneEngine.sanitize(
            rawCandles: bqRes.candles,
            symbol: eur.symbol,
            marketClass: eur.marketClass,
            timeframe: .h1,
            providerName: bqRes.providerName,
            serverNowEpochSeconds: cdnClock.serverNow,
            clockSkewSeconds: cdnClock.clockSkew,
            enforceMinimumBars: false,
            asset: eur
        )
        XCTAssertNotEqual(
            cdnSanitized.report.rejectionReason,
            .excessiveClockSkew,
            "CDN Age: 600 response must NEVER trigger .excessiveClockSkew scan abort"
        )

        // Case B: Missing HTTP Date header (serverDate == nil) while global device skew is +240s
        // must keep serverDateEpochSeconds == nil & verifiedClockSkewSeconds == nil so resolveServerClock
        // preserves the +240s skew and CandleHygieneEngine catches .excessiveClockSkew!
        struct MissingDateSkewedTransport: HTTPTransport {
            let body: Data

            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                HTTPResponseData(
                    data: body,
                    statusCode: 200,
                    headers: [:],
                    serverDate: nil,
                    latencyMs: 30.0,
                    verifiedClockSkewSeconds: nil
                )
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 240.0 }
        }

        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let openMs = Int64(barOpen * 1_000.0)
        let closeMs = Int64((barOpen + 3_600.0) * 1_000.0 - 1.0)
        let binanceBody = """
        [
          [\(openMs), "64000.0", "64500.0", "63800.0", "64200.0", "120.5", \(closeMs)]
        ]
        """.data(using: .utf8)!

        let missingDateTransport = MissingDateSkewedTransport(body: binanceBody)
        let cryptoRouter = CryptoOHLCVRouter(http: missingDateTransport)
        let btcRes = try await cryptoRouter.fetchCandles(asset: btc, timeframe: .h1, primary: .binanceVision)
        XCTAssertNil(btcRes.serverDateEpochSeconds, "Adapter must NEVER coalesce nil Date header into local Date()")
        XCTAssertNil(btcRes.verifiedClockSkewSeconds)

        let globalSkew = await missingDateTransport.estimatedClockSkewSeconds()
        let missingDateClock = MarketScannerCoordinator.resolveServerClock(
            verifiedClockSkewSeconds: btcRes.verifiedClockSkewSeconds,
            nowLocalEpochSeconds: localNow,
            fallbackClockSkewSeconds: globalSkew
        )
        XCTAssertEqual(missingDateClock.clockSkew, 240.0, accuracy: 1e-6)
        let skewedSanitized = CandleHygieneEngine.sanitize(
            rawCandles: btcRes.candles,
            symbol: btc.symbol,
            marketClass: btc.marketClass,
            timeframe: .h1,
            providerName: btcRes.providerName,
            serverNowEpochSeconds: missingDateClock.serverNow,
            clockSkewSeconds: missingDateClock.clockSkew,
            enforceMinimumBars: false,
            asset: btc
        )
        XCTAssertEqual(
            skewedSanitized.report.rejectionReason,
            .excessiveClockSkew,
            "Missing Date header must fall back to +240s global skew and trigger .excessiveClockSkew"
        )
    }

    // MARK: - Iteration 3 Challenger Regression Tests (P0-10 Yahoo 30m Resample & Slow-Latency Fallback)

    func testP010Yahoo30mTo15mResampleFallbackIgnoresStaleCDNAge600DateAndRetainsLatestClosedBucket() async throws {
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))
        XCTAssertNil(spy.biquoteSymbol, "SPY must route directly to Yahoo Finance")

        let now = Date().timeIntervalSince1970
        let latestClosed30mClose = floor(now / 1_800.0) * 1_800.0
        // Guarantee Age >= 600s AND staleServerDate <= latestClosed30mClose - 300s regardless of
        // wall-clock minute at test execution time.
        let staleOffset = max(600.0, (now - latestClosed30mClose) + 300.0)
        let staleAgeHeader = "\(Int(ceil(staleOffset)))"
        let staleServerDate = Date(timeIntervalSince1970: now - staleOffset)

        // 4 closed 15m bars forming 2 complete UTC 30m buckets ending at:
        //   Bucket 1: [latestClosed30mClose - 3600, latestClosed30mClose - 1800]
        //   Bucket 2: [latestClosed30mClose - 1800, latestClosed30mClose]
        let t0 = Int64(latestClosed30mClose - 3_600.0)
        let t1 = Int64(latestClosed30mClose - 2_700.0)
        let t2 = Int64(latestClosed30mClose - 1_800.0)
        let t3 = Int64(latestClosed30mClose - 900.0)
        let yahoo15mBody = """
        {
          "chart": {
            "result": [
              {
                "timestamp": [\(t0), \(t1), \(t2), \(t3)],
                "indicators": {
                  "quote": [
                    {
                      "open": [550.0, 550.8, 551.2, 552.0],
                      "high": [551.2, 551.6, 552.4, 553.0],
                      "low": [549.6, 550.4, 551.0, 551.8],
                      "close": [550.8, 551.2, 552.0, 552.6],
                      "volume": [100000, 120000, 110000, 130000]
                    }
                  ]
                }
              }
            ]
          }
        }
        """.data(using: .utf8)!

        struct Yahoo30mFallbackCDNTransport: HTTPTransport {
            let m15Body: Data
            let staleServerDate: Date
            let staleAgeHeader: String

            func send(_ request: URLRequest, maxRetries: Int) async throws -> HTTPResponseData {
                let urlStr = request.url?.absoluteString ?? ""
                if urlStr.contains("interval=30m") {
                    throw NetworkAdapterError.httpStatus(500, "30m unavailable")
                }
                if urlStr.contains("interval=15m") {
                    let headers = ["Age": staleAgeHeader]
                    let verified = URLSessionHTTPClient.computeClockSkewSample(
                        host: request.url?.host,
                        statusCode: 200,
                        headers: headers,
                        serverDate: staleServerDate,
                        receiveDate: Date(),
                        latencyMs: 35.0
                    )
                    return HTTPResponseData(
                        data: m15Body,
                        statusCode: 200,
                        headers: headers,
                        serverDate: staleServerDate,
                        latencyMs: 35.0,
                        verifiedClockSkewSeconds: verified
                    )
                }
                throw NetworkAdapterError.httpStatus(404, "Unexpected URL \(urlStr)")
            }

            func estimatedClockSkewSeconds() async -> TimeInterval { 0.0 }
        }

        let transport = Yahoo30mFallbackCDNTransport(
            m15Body: yahoo15mBody,
            staleServerDate: staleServerDate,
            staleAgeHeader: staleAgeHeader
        )
        let router = TradFiOHLCVRouter(http: transport)
        let res = try await router.fetchCandles(asset: spy, timeframe: .m30, preference: .yahooFinance)

        XCTAssertEqual(res.providerName, "Yahoo Finance (15m→30m)")
        XCTAssertNil(res.verifiedClockSkewSeconds, "Stale CDN Age >= 600 response must emit nil verifiedClockSkewSeconds")
        XCTAssertLessThan(
            res.serverDateEpochSeconds ?? .infinity,
            latestClosed30mClose,
            "Test fixture must verify stale CDN Date precedes the latest closed 30m boundary"
        )
        XCTAssertEqual(res.candles.count, 2, "Resampled 30m series must retain BOTH closed 30m buckets instead of dropping the latest under stale CDN Date")
        XCTAssertEqual(res.candles.last?.closeTimeEpochSeconds ?? 0, latestClosed30mClose, accuracy: 1e-6)
        XCTAssertEqual(res.candles.last?.open ?? 0, 551.2, accuracy: 1e-6)
        XCTAssertEqual(res.candles.last?.high ?? 0, 553.0, accuracy: 1e-6)
        XCTAssertEqual(res.candles.last?.low ?? 0, 551.0, accuracy: 1e-6)
        XCTAssertEqual(res.candles.last?.close ?? 0, 552.6, accuracy: 1e-6)
    }

    func testP010EffectiveServerNowRejectsSlowLatencyFallbackAndPreservesFastFallback() {
        let localNow: TimeInterval = 1_760_000_100.0
        let staleServerDate = Date(timeIntervalSince1970: localNow - 4.0)

        // 1. Slow 8s response (>= 5000ms) with no Age header and nil verified skew must reject raw serverDate
        //    and fall back to localNow + fallbackSkewSeconds instead of drifting -4.0s.
        let slow8s = HTTPResponseData(
            data: Data(),
            statusCode: 200,
            headers: [:],
            serverDate: staleServerDate,
            latencyMs: 8_000.0,
            verifiedClockSkewSeconds: nil
        )
        XCTAssertEqual(
            slow8s.effectiveServerNowEpochSeconds(localNowEpochSeconds: localNow, fallbackSkewSeconds: 0.0),
            localNow,
            accuracy: 1e-6
        )
        XCTAssertEqual(
            slow8s.effectiveServerNowEpochSeconds(localNowEpochSeconds: localNow, fallbackSkewSeconds: 1.5),
            localNow + 1.5,
            accuracy: 1e-6
        )

        // 2. Boundary / invalid latencies (5000ms, -1ms, NaN, +Inf) must also reject raw serverDate fallback
        for invalidLatency in [URLSessionHTTPClient.maxClockSkewLatencyMs, -1.0, Double.nan, Double.infinity] {
            let resp = HTTPResponseData(
                data: Data(),
                statusCode: 200,
                headers: [:],
                serverDate: staleServerDate,
                latencyMs: invalidLatency,
                verifiedClockSkewSeconds: nil
            )
            XCTAssertEqual(
                resp.effectiveServerNowEpochSeconds(localNowEpochSeconds: localNow, fallbackSkewSeconds: 0.0),
                localNow,
                accuracy: 1e-6,
                "Latency \(invalidLatency) must reject raw serverDate fallback"
            )
            XCTAssertEqual(
                resp.effectiveServerNowEpochSeconds(localNowEpochSeconds: localNow, fallbackSkewSeconds: 1.5),
                localNow + 1.5,
                accuracy: 1e-6,
                "Latency \(invalidLatency) must fall back to localNow + fallbackSkewSeconds"
            )
        }

        // 3. Fast response (15ms, matching Phase1PersistenceAndFeedsTests.swift:434) with valid/absent Age
        //    preserves raw serverDate fallback cleanly.
        let fast15ms = HTTPResponseData(
            data: Data(),
            statusCode: 200,
            headers: [:],
            serverDate: staleServerDate,
            latencyMs: 15.0,
            verifiedClockSkewSeconds: nil
        )
        XCTAssertEqual(
            fast15ms.effectiveServerNowEpochSeconds(localNowEpochSeconds: localNow, fallbackSkewSeconds: 1.5),
            staleServerDate.timeIntervalSince1970,
            accuracy: 1e-6
        )
    }
}
