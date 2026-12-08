import Foundation
import XCTest
@testable import Confluence
import SignalEngine

final class V15M3ChartTests: XCTestCase {
    func testLiveChartThrottleEnforcesOneHzLimit() {
        var throttle = LiveChartThrottle(minimumIntervalSeconds: 1.0)
        XCTAssertTrue(throttle.shouldEmit(at: 100.0))
        XCTAssertFalse(throttle.shouldEmit(at: 100.2))
        XCTAssertFalse(throttle.shouldEmit(at: 100.99))
        XCTAssertTrue(throttle.shouldEmit(at: 101.0))
        XCTAssertFalse(throttle.shouldEmit(at: 101.5))
        XCTAssertTrue(throttle.shouldEmit(at: 102.1))
    }

    @MainActor
    func testChartSessionControllerLiveUpdatePreservesFitToken() {
        let base: TimeInterval = 1_760_000_400
        let step: TimeInterval = 3_600
        let initial = (10..<30).map { i in
            Candle(
                openTimeEpochSeconds: base + Double(i) * step,
                closeTimeEpochSeconds: base + Double(i + 1) * step,
                open: 59_000, high: 59_500, low: 58_800, close: 59_200,
                volume: 100, isClosed: true
            )
        }

        let ctrl = ChartSessionController(
            symbol: "BTC/USDT",
            marketClass: .crypto,
            timeframe: .h1,
            initialCandles: initial
        )
        let initialFitToken = ctrl.fitRequestToken

        // Live tick updates forming candle WITHOUT bumping fitRequestToken
        let q = LivePriceQuote(
            symbol: "BTC/USDT",
            price: 59_450,
            asOfEpochSeconds: base + 30 * step + 120,
            sourceLabel: "Binance Live",
            isStreaming: true
        )
        let forming = ctrl.ingestLiveQuote(q)
        XCTAssertNotNil(forming)
        XCTAssertEqual(forming?.isClosed, false)
        XCTAssertEqual(ctrl.fitRequestToken, initialFitToken)
        XCTAssertEqual(ctrl.formingCandle?.close, 59_450)

        // Reset explicitly bumps fitRequestToken
        ctrl.requestResetView()
        XCTAssertEqual(ctrl.fitRequestToken, initialFitToken + 1)
    }

    func testChartEngineOptionDefaultsToTradingViewWebAndMigratesRemovedEngines() {
        XCTAssertEqual(ChartEngineOption.allCases, [.tradingViewWeb, .nativeLevels])
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("candleKit"), .tradingViewWeb)
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("dgCharts"), .tradingViewWeb)
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("swiftTradingView"), .tradingViewWeb)
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("lightweightCharts"), .tradingViewWeb)
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("unknown_engine"), .tradingViewWeb)
        XCTAssertEqual(ChartEngineOption.fromStoredRawValue("nativeLevels"), .nativeLevels)
    }

    func testCrosshairHUDIdleReadoutSkipsFlatSingleTickFormingStubAndShowsRealPercent() throws {
        let prevClosed = Candle(
            openTimeEpochSeconds: 1_760_000_000,
            closeTimeEpochSeconds: 1_760_003_600,
            open: 1.08000, high: 1.08400, low: 1.07900, close: 1.08200,
            volume: nil, isClosed: true
        )
        let latestClosed = Candle(
            openTimeEpochSeconds: 1_760_003_600,
            closeTimeEpochSeconds: 1_760_007_200,
            open: 1.08200, high: 1.08850, low: 1.08150, close: 1.08741,
            volume: nil, isClosed: true
        )
        let flatSingleTickForming = Candle(
            openTimeEpochSeconds: 1_760_007_200,
            closeTimeEpochSeconds: 1_760_010_800,
            open: 1.08741, high: 1.08741, low: 1.08741, close: 1.08741,
            volume: nil, isClosed: false
        )

        let readout = try XCTUnwrap(
            ChartCrosshairOHLCVHUD.resolveIdleReadout(
                formingCandle: flatSingleTickForming,
                latestClosedCandle: latestClosed,
                previousClosedCandle: prevClosed
            )
        )
        XCTAssertEqual(readout.open, latestClosed.open, accuracy: 1e-8)
        XCTAssertEqual(readout.close, latestClosed.close, accuracy: 1e-8)
        let pct = try XCTUnwrap(readout.changePercent)
        XCTAssertGreaterThan(abs(pct), 0.1, "Idle HUD must display real candle % change instead of 0.00% flat stub")
    }

    @MainActor
    func testVolumePaneHiddenWhenNoVolumeDataPresentAndShownForCryptoVolume() {
        let otcBars = [
            Candle(
                openTimeEpochSeconds: 1_760_000_000,
                closeTimeEpochSeconds: 1_760_003_600,
                open: 1.08, high: 1.09, low: 1.07, close: 1.085,
                volume: nil, isClosed: true
            )
        ]
        XCTAssertFalse(SwiftTradingViewAdapterView.hasVolumeData(bars: otcBars, marketClass: .forex))
        XCTAssertFalse(SwiftTradingViewAdapterView.hasVolumeData(bars: otcBars, marketClass: .metals))
        XCTAssertFalse(SwiftTradingViewAdapterView.hasVolumeData(bars: otcBars, marketClass: .indices))

        let cryptoBars = [
            Candle(
                openTimeEpochSeconds: 1_760_000_000,
                closeTimeEpochSeconds: 1_760_003_600,
                open: 60_000, high: 60_500, low: 59_800, close: 60_400,
                volume: 420.5, isClosed: true
            )
        ]
        XCTAssertTrue(SwiftTradingViewAdapterView.hasVolumeData(bars: cryptoBars, marketClass: .crypto))
    }

    @MainActor
    func testNativeChartSeriesCacheComputesEMA2050200AndBrokerOffsetDisplayLevels() throws {
        let base: TimeInterval = 1_760_000_000
        let step: TimeInterval = 3_600
        // 220 bars in reverse order to verify deterministic sorting + EMA 20/50/200 alignment
        let bars: [Candle] = (0..<220).reversed().map { i in
            let close = 100.0 + Double(i) * 0.5
            return Candle(
                openTimeEpochSeconds: base + Double(i) * step,
                closeTimeEpochSeconds: base + Double(i + 1) * step,
                open: close - 0.2,
                high: close + 0.4,
                low: close - 0.4,
                close: close,
                volume: 100.0,
                isClosed: true
            )
        }
        let forming = Candle(
            openTimeEpochSeconds: base + 220 * step,
            closeTimeEpochSeconds: base + 221 * step,
            open: 210.0, high: 212.0, low: 209.5, close: 211.5,
            volume: 20.0, isClosed: false
        )
        let cache = NativeChartSeriesCache.build(candles: bars, formingCandle: forming)
        XCTAssertEqual(cache.bars.count, 221)
        XCTAssertEqual(cache.bars.first?.openTimeEpochSeconds, base)
        XCTAssertEqual(cache.bars.last?.close, 211.5)
        XCTAssertNil(cache.ema20[18])
        XCTAssertNotNil(cache.ema20[19])
        XCTAssertNil(cache.ema50[48])
        XCTAssertNotNil(cache.ema50[49])
        XCTAssertNil(cache.ema200[198])
        XCTAssertNotNil(cache.ema200[199])
        // In a steady uptrend, EMA20 > EMA50 > EMA200 on the latest bar
        let last20 = try XCTUnwrap(cache.ema20.last ?? nil)
        let last50 = try XCTUnwrap(cache.ema50.last ?? nil)
        let last200 = try XCTUnwrap(cache.ema200.last ?? nil)
        XCTAssertGreaterThan(last20, last50)
        XCTAssertGreaterThan(last50, last200)

        // Broker offset display levels applied cleanly when enabled and bypassed when disabled
        let suiteName = "com.bilal.confluence.test.commit10.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.setBrokerOffset(-2.5, for: "XAU/USD")
        let rawLevels = TradeLevels(
            entryLow: 2500, entryHigh: 2504, entryMid: 2502,
            stopLoss: 2490, tp1: 2526, tp2: 2540,
            riskPercent: 0.48, reward1Percent: 0.96, reward2Percent: 1.52,
            riskRewardRatio: 2.0, tp2RiskRewardRatio: 3.16, isTP2Enabled: false
        )
        settings.payload.showBrokerAdjustedLevels = true
        let adj = try XCTUnwrap(settings.displayLevels(for: rawLevels, symbol: "XAU/USD"))
        XCTAssertEqual(adj.entryMid, 2499.5, accuracy: 1e-6)
        XCTAssertEqual(adj.stopLoss, 2487.5, accuracy: 1e-6)
        XCTAssertEqual(adj.tp1, 2523.5, accuracy: 1e-6)

        settings.payload.showBrokerAdjustedLevels = false
        let unadj = try XCTUnwrap(settings.displayLevels(for: rawLevels, symbol: "XAU/USD"))
        XCTAssertEqual(unadj.entryMid, 2502.0, accuracy: 1e-6)
    }
}
