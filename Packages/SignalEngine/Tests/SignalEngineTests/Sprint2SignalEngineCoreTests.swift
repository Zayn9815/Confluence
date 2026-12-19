import Foundation
import XCTest
@testable import SignalEngine

final class Sprint2SignalEngineCoreTests: XCTestCase {

    // MARK: - Helpers

    private func nyEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        return MarketHolidayCalendar.newYorkCalendar.date(from: c)!.timeIntervalSince1970
    }

    private func londonEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        return MarketHolidayCalendar.londonCalendar.date(from: c)!.timeIntervalSince1970
    }

    private func utcEpoch(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int = 0) -> TimeInterval {
        var c = DateComponents()
        c.year = year
        c.month = month
        c.day = day
        c.hour = hour
        c.minute = minute
        return MarketHolidayCalendar.utcCalendar.date(from: c)!.timeIntervalSince1970
    }

    private func makeBar(
        openTime: TimeInterval,
        step: TimeInterval = 3_600,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        volume: Double? = 1_000,
        isClosed: Bool = true
    ) -> Candle {
        Candle(
            openTimeEpochSeconds: openTime,
            closeTimeEpochSeconds: openTime + step,
            open: open,
            high: high,
            low: low,
            close: close,
            volume: volume,
            isClosed: isClosed
        )
    }

    private func makeSimpleSignal(
        fp: String,
        symbol: String,
        market: MarketClass,
        timeframe: Timeframe = .h1,
        category: SignalCategory = .strongSignal,
        direction: TradeDirection,
        score: Double = 78.0,
        now: TimeInterval = 1_760_000_000
    ) -> TradeSignal {
        let psych = PsychologyReport(
            signalCategory: category,
            proDirection: direction,
            retailCrowdDirection: direction.opposite,
            provenanceBadge: "Structure",
            whatHappened: "Test setup",
            beginnerPsychology: "B",
            proPsychology: "P",
            behavioralBadges: [],
            evidence: []
        )
        let levels = TradeLevels(
            entryLow: 100, entryHigh: 101, entryMid: 100.5,
            stopLoss: direction == .long ? 99.0 : 102.0,
            tp1: direction == .long ? 103.5 : 97.5,
            tp2: direction == .long ? 105.5 : 95.5,
            riskPercent: 1.5, reward1Percent: 3.0, reward2Percent: 5.0,
            riskRewardRatio: 2.0, tp2RiskRewardRatio: 3.3, isTP2Enabled: true
        )
        return TradeSignal(
            id: fp,
            fingerprint: fp,
            symbol: symbol,
            displayName: symbol,
            marketClass: market,
            timeframe: timeframe,
            htfTimeframe: .h4,
            category: category,
            direction: direction,
            tier: category == .strongSignal ? .highConviction : .weakFiltered,
            confidencePercent: score,
            regime: .trending,
            riskState: .safe,
            killzone: .newYork,
            htfBias: direction,
            generatedAtEpochSeconds: now,
            barCloseEpochSeconds: now,
            levels: levels,
            alignedStrategies: [],
            rejectionReasons: [],
            psychologyReport: psych,
            dataProvider: "Test"
        )
    }

    // MARK: - 1. Staleness, Open-Session Elapsed Time & Overnight Stock Gaps

    func testStalenessCumulativeOpenSessionElapsedSecondsCatchesDead4HAnd1DUSStocksAndSurvivesWeekend() {
        let aapl = WatchlistDefaults.descriptor(for: "AAPL")!

        // Mon Jul 13, 2026 16:00 ET -> Thu Jul 16, 2026 12:00 ET:
        // Open elapsed = Tue 6.5h + Wed 6.5h + Thu 2.5h = 15.5h = 55,800s > 10h (4H) & > 9.75h (1D) -> STALE!
        let monClose = nyEpoch(2026, 7, 13, 16, 0)
        let thuMidday = nyEpoch(2026, 7, 16, 12, 0)
        let stale4HBar = makeBar(openTime: monClose - 14_400, step: 14_400, open: 210, high: 212, low: 209, close: 211)
        let stale4H = CandleHygieneEngine.sanitize(
            rawCandles: [stale4HBar],
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .h4,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: thuMidday,
            enforceMinimumBars: false,
            asset: aapl
        )
        XCTAssertTrue(stale4H.report.isStale, "3-day-old 4H AAPL feed during NYSE RTH MUST be flagged stale")
        XCTAssertEqual(stale4H.report.rejectionReason, .staleFeedDuringOpenSession)

        let stale1DBar = makeBar(openTime: monClose - 86_400, step: 86_400, open: 210, high: 212, low: 209, close: 211)
        let stale1D = CandleHygieneEngine.sanitize(
            rawCandles: [stale1DBar],
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .d1,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: thuMidday,
            enforceMinimumBars: false,
            asset: aapl
        )
        XCTAssertTrue(stale1D.report.isStale, "3-day-old 1D AAPL feed during NYSE RTH MUST be flagged stale")
        XCTAssertEqual(stale1D.report.rejectionReason, .staleFeedDuringOpenSession)

        // Healthy weekend survivor: Fri Jul 10 16:00 ET close queried Mon Jul 13 10:30 ET (1h open elapsed)
        let friClose = nyEpoch(2026, 7, 10, 16, 0)
        let monOpenPlus1h = nyEpoch(2026, 7, 13, 10, 30)
        let healthyFri4H = makeBar(openTime: friClose - 14_400, step: 14_400, open: 210, high: 212, low: 209, close: 211)
        let healthyMon = CandleHygieneEngine.sanitize(
            rawCandles: [healthyFri4H],
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .h4,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: monOpenPlus1h,
            enforceMinimumBars: false,
            asset: aapl
        )
        XCTAssertFalse(healthyMon.report.isStale, "Healthy Friday-close bar on Monday morning must NOT false-stale")
        XCTAssertTrue(healthyMon.report.isUsable)

        // Early-morning 1H staleness: last bar Fri 13:00 ET (missed 3h of Fri RTH), queried Mon 10:00 ET (3.5h open elapsed > 2.5h)
        let fri1300 = nyEpoch(2026, 7, 10, 13, 0)
        let mon1000 = nyEpoch(2026, 7, 13, 10, 0)
        let missedFri1H = makeBar(openTime: fri1300 - 3_600, step: 3_600, open: 210, high: 212, low: 209, close: 211)
        let staleEarlyMon = CandleHygieneEngine.sanitize(
            rawCandles: [missedFri1H],
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .h1,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: mon1000,
            enforceMinimumBars: false,
            asset: aapl
        )
        XCTAssertTrue(staleEarlyMon.report.isStale, "Cumulative 3.5h open-session gap across Fri afternoon + Mon open MUST trigger 1H staleness")

        // Normal overnight stock closure (Tue 15:00-16:00 ET -> Wed 09:30-10:30 ET) must NOT increment gapCount
        let tueLast = makeBar(openTime: nyEpoch(2026, 7, 14, 15, 0), step: 3_600, open: 210, high: 211, low: 209, close: 210.5)
        let wedFirst = makeBar(openTime: nyEpoch(2026, 7, 15, 9, 30), step: 3_600, open: 210.5, high: 212, low: 210, close: 211.5)
        let overnightSanitized = CandleHygieneEngine.sanitize(
            rawCandles: [tueLast, wedFirst],
            symbol: "AAPL",
            marketClass: .stocks,
            timeframe: .h1,
            providerName: "Yahoo Finance",
            serverNowEpochSeconds: nyEpoch(2026, 7, 15, 10, 35),
            enforceMinimumBars: false,
            asset: aapl
        )
        XCTAssertEqual(overnightSanitized.report.gapCount, 0, "Normal 17.5h overnight NYSE closure must not be counted as a missing-data gap")
    }

    // MARK: - 2. WatchlistDefaults Metadata (Yahoo Futures, Cash ETFs, ETH COT)

    func testWatchlistDefaultsYahooFuturesSymbolsCashETFsAndETHCOT() throws {
        let us500 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "US500"))
        let nas100 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "NAS100"))
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))
        let qqq = try XCTUnwrap(WatchlistDefaults.descriptor(for: "QQQ"))
        let eth = try XCTUnwrap(WatchlistDefaults.descriptor(for: "ETH/USDT"))

        XCTAssertEqual(us500.yahooSymbol, "ES=F")
        XCTAssertEqual(nas100.yahooSymbol, "NQ=F")
        XCTAssertFalse(us500.isCashEquityETF)
        XCTAssertFalse(nas100.isCashEquityETF)
        XCTAssertTrue(spy.isCashEquityETF)
        XCTAssertTrue(qqq.isCashEquityETF)
        XCTAssertEqual(eth.cftcContractCode, "146021")
        XCTAssertEqual(eth.cftcDataset, "gpe5-46if")

        // Legacy JSON missing `isCashEquityETF` must decode cleanly as `false`
        let legacyJSON = """
        {
          "symbol": "IWM",
          "displayName": "Russell 2000 ETF",
          "marketClass": "indices",
          "baseCurrency": "IWM",
          "quoteCurrency": "USD",
          "roundNumberStep": 5.0,
          "priceDecimals": 2
        }
        """
        let decoded = try JSONDecoder().decode(AssetDescriptor.self, from: Data(legacyJSON.utf8))
        XCTAssertFalse(decoded.isCashEquityETF)
    }

    // MARK: - 3. MarketHolidayCalendar CME/COMEX Early Closes & Sunday Dec 24 / Dec 31

    func testMarketHolidayCalendarCMEEarlyClosesAndSundayDec24Dec31Closed() throws {
        let us500 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "US500"))
        let gold = try XCTUnwrap(WatchlistDefaults.descriptor(for: "XAU/USD"))
        let eur = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))

        // MLK Day 2026 (Mon Jan 19): US500 early close 13:00 ET, Gold early close 14:30 ET, both reopen 18:00 ET
        let mlk1230 = nyEpoch(2026, 1, 19, 12, 30)
        let mlk1330 = nyEpoch(2026, 1, 19, 13, 30)
        let mlk1445 = nyEpoch(2026, 1, 19, 14, 45)
        let mlk1830 = nyEpoch(2026, 1, 19, 18, 30)
        XCTAssertTrue(SessionCalendar.isMarketOpen(asset: us500, at: mlk1230))
        XCTAssertFalse(SessionCalendar.isMarketOpen(asset: us500, at: mlk1330))
        XCTAssertTrue(SessionCalendar.sessionStatus(asset: us500, at: mlk1330).closedReason?.contains("13:00 ET") == true)
        XCTAssertTrue(SessionCalendar.isMarketOpen(asset: gold, at: mlk1330), "COMEX Gold stays open until 14:30 ET on MLK Day")
        XCTAssertFalse(SessionCalendar.isMarketOpen(asset: gold, at: mlk1445))
        XCTAssertTrue(SessionCalendar.sessionStatus(asset: gold, at: mlk1445).closedReason?.contains("14:30 ET") == true)
        XCTAssertTrue(SessionCalendar.isMarketOpen(asset: us500, at: mlk1830), "CME Globex reopens at 18:00 ET Mon evening")
        XCTAssertTrue(SessionCalendar.isMarketOpen(asset: gold, at: mlk1830))

        // Thanksgiving Day 2026 (Thu Nov 26): both US500 and Gold halt at 13:00 ET
        let tg1330 = nyEpoch(2026, 11, 26, 13, 30)
        XCTAssertFalse(SessionCalendar.isMarketOpen(asset: us500, at: tg1330))
        XCTAssertFalse(SessionCalendar.isMarketOpen(asset: gold, at: tg1330))

        // Sunday Dec 24, 2028 & Sunday Dec 31, 2028 at 19:00 ET -> MUST stay closed (no Sunday evening reopen)
        let sunXmasEve = nyEpoch(2028, 12, 24, 19, 0)
        let sunNYE = nyEpoch(2028, 12, 31, 19, 0)
        for asset in [us500, gold, eur] {
            XCTAssertFalse(SessionCalendar.isMarketOpen(asset: asset, at: sunXmasEve), "\(asset.symbol) must not reopen on Sunday Christmas Eve")
            XCTAssertFalse(SessionCalendar.isMarketOpen(asset: asset, at: sunNYE), "\(asset.symbol) must not reopen on Sunday NYE")
        }

        // Exact open-session elapsed seconds over a full regular NYSE day = 6.5h = 23,400s
        let openSecs = MarketHolidayCalendar.openSessionElapsedSeconds(
            marketClass: .stocks,
            isUSCashEquityETF: false,
            from: nyEpoch(2026, 7, 14, 0, 0),
            to: nyEpoch(2026, 7, 15, 0, 0)
        )
        XCTAssertEqual(openSecs, 23_400.0, accuracy: 1.0)
    }

    // MARK: - 4. SessionCalendar Closing-Bar Killzone & Indices NY Macro KZ

    func testSessionCalendarClosingBarKillzoneAndIndicesNYMacroKZ() throws {
        let aapl = try XCTUnwrap(WatchlistDefaults.descriptor(for: "AAPL"))
        let eur = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let us500 = try XCTUnwrap(WatchlistDefaults.descriptor(for: "US500"))
        let spy = try XCTUnwrap(WatchlistDefaults.descriptor(for: "SPY"))

        // US Stock closing 1H bar 15:00-16:00 ET (closeTime == 16:00 ET) -> .usRTH (NOT .offSession!)
        let stockCloseBar = makeBar(openTime: nyEpoch(2026, 7, 15, 15, 0), step: 3_600, open: 210, high: 211, low: 209, close: 210.5)
        XCTAssertEqual(SessionCalendar.killzone(for: aapl, candle: stockCloseBar), .usRTH)

        // London KZ final 1H bar 09:00-10:00 London -> .london (NOT .offSession!)
        let londonFinalBar = makeBar(openTime: londonEpoch(2026, 7, 15, 9, 0), step: 3_600, open: 1.10, high: 1.11, low: 1.09, close: 1.105, volume: nil)
        XCTAssertEqual(SessionCalendar.killzone(for: eur, candle: londonFinalBar), .london)

        // Pre-London 06:00-07:00 London bar (closeTime == 07:00 London) -> .asian (must NOT steal .london!)
        let preLondonBar = makeBar(openTime: londonEpoch(2026, 7, 15, 6, 0), step: 3_600, open: 1.10, high: 1.11, low: 1.09, close: 1.105, volume: nil)
        XCTAssertEqual(SessionCalendar.killzone(for: eur, candle: preLondonBar), .asian)

        // NY Macro KZ 08:00-09:00 ET -> .newYork (prime liquidity) for 23/5 US500, .offSession for cash ETF SPY
        let macroBar = makeBar(openTime: nyEpoch(2026, 7, 15, 8, 0), step: 3_600, open: 5500, high: 5520, low: 5490, close: 5510)
        XCTAssertEqual(SessionCalendar.killzone(for: us500, candle: macroBar), .newYork)
        XCTAssertTrue(SessionCalendar.killzone(for: us500, candle: macroBar).isPrimeLiquidity)
        XCTAssertEqual(SessionCalendar.killzone(for: spy, candle: macroBar), .offSession)
    }

    // MARK: - 5. Resampler Complete Constituent Buckets & Duration Validation

    func testResamplersEnforceCompleteConstituentBucketsAndDurationValidation() {
        let boundary: TimeInterval = 1_759_996_800 // exact 4H UTC boundary
        // 15m -> 30m: single 15m bar is incomplete (dropped); mislabeled 1H bar is rejected
        let single15m = makeBar(openTime: boundary, step: 900, open: 100, high: 101, low: 99, close: 100.5)
        let fake1HAs15m = makeBar(openTime: boundary + 1_800, step: 3_600, open: 100, high: 102, low: 98, close: 101)
        let res30 = CandleHygieneEngine.resample15MTo30M(
            m15Candles: [single15m, fake1HAs15m],
            serverNowEpochSeconds: boundary + 7_200
        )
        XCTAssertTrue(res30.isEmpty, "Incomplete 1-bar 30m bucket and wrong-duration 1H bar must be dropped")

        // 1H -> 4H: 3-bar continuous bucket is dropped; wrong-duration 4H bar passed in is rejected; 4-bar bucket passes
        let incomplete3Bars = (0..<3).map { i in
            makeBar(openTime: boundary + Double(i) * 3_600, step: 3_600, open: 100, high: 102, low: 99, close: 101)
        }
        let wrongDur4H = makeBar(openTime: boundary + 14_400, step: 14_400, open: 100, high: 105, low: 98, close: 104)
        let complete4Bars: [Candle] = (0..<4).map { i in
            let offset = Double(i)
            return makeBar(
                openTime: boundary + 28_800 + offset * 3_600,
                step: 3_600,
                open: 100 + offset,
                high: 102 + offset,
                low: 99 + offset,
                close: 101 + offset
            )
        }
        let res4H = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: incomplete3Bars + [wrongDur4H] + complete4Bars,
            serverNowEpochSeconds: boundary + 50_000
        )
        XCTAssertEqual(res4H.count, 1)
        XCTAssertEqual(res4H[0].openTimeEpochSeconds, boundary + 28_800)
        XCTAssertEqual(res4H[0].closeTimeEpochSeconds, boundary + 43_200)
    }

    // MARK: - 6. WilderATRHelper Parity & Exact-Doji Symmetry

    func testWilderATRHelperConsistencyAndExactDojiSymmetry() {
        let base: TimeInterval = 1_760_000_000
        var bars = (0..<22).map { i in
            let p = 100.0 + Double(i) * 0.4
            return makeBar(openTime: base + Double(i) * 3_600, open: p, high: p + 1.5, low: p - 1.5, close: p + 0.5, volume: 500)
        }

        // WilderATRHelper matches TrendMomentumDetector.computeATR bit-for-bit and is prefix-invariant
        let seriesFull = WilderATRHelper.atrSeries(candles: bars, period: 14)
        let compactFull = seriesFull.compactMap { $0 }
        XCTAssertEqual(seriesFull.count, bars.count)
        XCTAssertEqual(compactFull, TrendMomentumDetector.computeATR(candles: bars, period: 14))
        for t in [14, 18, 21] {
            let sliced = Array(bars[0...t])
            XCTAssertEqual(WilderATRHelper.latestATR(candles: sliced, period: 14), seriesFull[t])
        }

        // Candle exact-doji helpers preserve legacy isBullish/isBearish while providing strict direction
        let doji = makeBar(openTime: base + 22 * 3_600, open: 108.0, high: 109.5, low: 106.5, close: 108.0, volume: 3_000)
        XCTAssertTrue(doji.isDoji)
        XCTAssertFalse(doji.isStrictlyBullish)
        XCTAssertFalse(doji.isStrictlyBearish)
        XCTAssertTrue(doji.isBullish) // legacy invariant preserved
        XCTAssertFalse(doji.isBearish)

        // Exact doji followed by bearish candle MUST NOT trigger Bearish Engulfing
        bars.append(doji)
        let bearishAfterDoji = makeBar(openTime: base + 23 * 3_600, open: 108.2, high: 108.5, low: 105.0, close: 105.5, volume: 1_000)
        bars.append(bearishAfterDoji)
        let patterns = CandlestickPatternDetector.detect(candles: bars)
        XCTAssertFalse(patterns.contains { $0.id == "candle_bearish_engulfing" }, "Exact doji prev bar must NEVER trigger Bearish Engulfing")

        // High-volume exact doji MUST NOT emit directional RVOL Confirmation
        var rvolBars = Array(bars.prefix(22))
        rvolBars.append(makeBar(openTime: base + 22 * 3_600, open: 108.0, high: 109.5, low: 106.5, close: 108.0, volume: 5_000))
        let momDoji = TrendMomentumDetector.analyze(candles: rvolBars)
        XCTAssertNotNil(momDoji.rvol)
        XCTAssertFalse(momDoji.contributions.contains { $0.id == "momentum_rvol" }, "Exact doji must never fire directional RVOL")

        // Exact-doji c1 MUST NOT create a Bullish FVG in CausalICTDetector
        var fvgBars = (0..<12).map { i in
            makeBar(openTime: base + Double(i) * 3_600, open: 100, high: 101, low: 99, close: 100.2)
        }
        fvgBars.append(makeBar(openTime: base + 12 * 3_600, open: 100, high: 101, low: 99, close: 100.5))
        // low = 100.5 overlaps bar 11's high (101) so no unrelated FVG forms at bar 13, while bar 12's high (101) < bar 14's low (103)
        fvgBars.append(makeBar(openTime: base + 13 * 3_600, open: 102, high: 104, low: 100.5, close: 102)) // exact doji c1
        fvgBars.append(makeBar(openTime: base + 14 * 3_600, open: 103.5, high: 105, low: 103, close: 104.5)) // c0.high 101 < c2.low 103
        let ictDoji = CausalICTDetector.analyze(candles: fvgBars)
        XCTAssertTrue(ictDoji.fvgs.isEmpty, "Exact-doji middle candle must not create asymmetric Bullish FVG")

        // Control: replacing exact-doji c1 with a strictly bullish bar DOES create the bar-14 Bullish FVG
        fvgBars[13] = makeBar(openTime: base + 13 * 3_600, open: 101.5, high: 104, low: 100.5, close: 102.5)
        let ictBullishC1 = CausalICTDetector.analyze(candles: fvgBars)
        XCTAssertEqual(ictBullishC1.fvgs.count, 1)
        XCTAssertEqual(ictBullishC1.fvgs.first?.formedAtIndex, 14)

        // Standalone EMA-20 exact equality yields .neutral trend bias
        let flatBars = (0..<25).map { i in
            makeBar(openTime: base + Double(i) * 3_600, open: 100, high: 101, low: 99, close: 100)
        }
        let flatMom = TrendMomentumDetector.analyze(candles: flatBars)
        XCTAssertEqual(flatMom.htfTrendDirection, .neutral)
    }

    // MARK: - 7. Candlestick Local-Extreme Context & Inside Bar ATR Filter

    func testCandlestickLocalExtremeContextAndInsideBarATRFilter() {
        let base: TimeInterval = 1_760_000_000
        // Build uptrend peaking well above prior 5 lows, then put a hammer-shaped Hanging Man at the top
        var upBars = (0..<18).map { i in
            let p = 100.0 + Double(i) * 2.0
            return makeBar(openTime: base + Double(i) * 3_600, open: p, high: p + 1.0, low: p - 1.0, close: p + 0.8)
        }
        // Prior 5 lows are roughly 125..133; place Hanging Man with low = 136 (way above min prev 5 lows 125!)
        upBars.append(makeBar(openTime: base + 18 * 3_600, open: 139.0, high: 139.3, low: 136.0, close: 139.1))
        let atPeak = CandlestickPatternDetector.detect(candles: upBars)
        XCTAssertFalse(atPeak.contains { $0.id == "candle_hammer_pinbar" }, "Hanging Man at uptrend peak must NOT fire bullish Hammer")

        // Micro-range Inside Bar (< 0.50 * ATR mother bar) must NOT trigger Inside Bar Breakout
        var microBars = (0..<16).map { i in
            makeBar(openTime: base + Double(i) * 3_600, open: 100, high: 102, low: 98, close: 100.2) // ATR ≈ 4.0
        }
        microBars.append(makeBar(openTime: base + 16 * 3_600, open: 100.0, high: 100.5, low: 99.8, close: 100.1)) // range 0.7 < 0.5*4
        microBars.append(makeBar(openTime: base + 17 * 3_600, open: 100.1, high: 100.4, low: 99.9, close: 100.2)) // inside bar
        microBars.append(makeBar(openTime: base + 18 * 3_600, open: 100.2, high: 100.8, low: 100.1, close: 100.7)) // tiny breakout body 0.5 < 0.35*4
        let microRes = CandlestickPatternDetector.detect(candles: microBars)
        XCTAssertFalse(microRes.contains { $0.id == "candle_inside_breakout" })
    }

    // MARK: - 8. Mutually Exclusive RSI Div, Multi-Bar Squeeze & DST-Safe ToD RVOL

    func testTrendMomentumMutuallyExclusiveRSIDivergenceMultiBarSqueezeAndDSTSafeToDRVOL() throws {
        // 1. Outside bar must NEVER emit duplicate momentum_rsi_divergence in both directions
        let base: TimeInterval = 1_760_000_000
        var divBars: [Candle] = []
        let pattern: [Double] = [
            100, 99, 98, 96, 94, 92, 90, 88, 86, 84, 82, 80, 78, 76, 75, // deep oversold RSI
            74, // local low pivot (RSI < 30)
            78, 84, 90, 96, 102, 108, 112, // rally -> overbought high pivot (RSI > 65)
            106, 100, 95
        ]
        for (i, c) in pattern.enumerated() {
            let o = i == 0 ? c : pattern[i - 1]
            divBars.append(makeBar(openTime: base + Double(i) * 3_600, open: o, high: max(o, c) + 1.0, low: min(o, c) - 1.0, close: c))
        }
        // Huge outside bar sweeping BOTH prior low (73) and prior high (113) closing near middle
        divBars.append(makeBar(openTime: base + Double(pattern.count) * 3_600, open: 95, high: 118, low: 70, close: 96))
        let divMom = TrendMomentumDetector.analyze(candles: divBars)
        let rsiDivs = divMom.contributions.filter { $0.id == "momentum_rsi_divergence" }
        XCTAssertLessThanOrEqual(rsiDivs.count, 1, "RSI divergence must NEVER emit both bullish and bearish on an outside bar")

        // 2. DST-Safe Time-of-Day RVOL across US Spring-Forward (Mar 2–9, 2026; DST starts Sun Mar 8, 2026)
        // Build 5 prior trading days (Mon Mar 2..Fri Mar 6, EST = UTC-5) + target day (Mon Mar 9, EDT = UTC-4).
        // Each day has 09:30 ET open bar (vol 10,000) and 4 midday bars (vol 1,000).
        // On Mon Mar 9 at 09:30 EDT, volume is 10,000 (completely normal for market open!):
        // - Naive 20-bar RVOL sees ~10,000 / ~2,800 = 3.57x (FALSE SPIKE!)
        // - DST-safe NY Time-of-Day RVOL compares 09:30 EDT to prior 5 days' 09:30 EST -> exact 1.00x!
        let tradingDays: [(Int, Int, Int)] = [
            (2026, 3, 2), (2026, 3, 3), (2026, 3, 4), (2026, 3, 5), (2026, 3, 6), (2026, 3, 9)
        ]
        var equityBars: [Candle] = []
        var price = 200.0
        for (dIdx, (y, m, d)) in tradingDays.enumerated() {
            let hours: [(Int, Int, Double)] = [
                (9, 30, 10_000.0), (10, 30, 1_000.0), (11, 30, 1_000.0), (12, 30, 1_000.0), (13, 30, 1_000.0)
            ]
            for (h, min, vol) in hours {
                // Stop on Mon Mar 9 right after the 09:30 EDT open bar
                if dIdx == tradingDays.count - 1 && h > 9 { break }
                let t = nyEpoch(y, m, d, h, min)
                equityBars.append(makeBar(openTime: t, step: 3_600, open: price, high: price + 1.0, low: price - 0.5, close: price + 0.5, volume: vol))
                price += 0.2
            }
        }
        let targetIdx = equityBars.count - 1
        let naiveRVOL = try XCTUnwrap(TrendMomentumDetector.computeRVOL(candles: equityBars, lastIdx: targetIdx, lookback: 20, useUSEquityTimeOfDayNormalization: false))
        let todRVOL = try XCTUnwrap(TrendMomentumDetector.computeRVOL(candles: equityBars, lastIdx: targetIdx, lookback: 20, useUSEquityTimeOfDayNormalization: true))
        XCTAssertGreaterThan(naiveRVOL, 3.0, "Naive trailing RVOL false-spikes at NYSE open")
        XCTAssertEqual(todRVOL, 1.0, accuracy: 1e-6, "DST-safe America/New_York ToD RVOL must align 09:30 EDT with 09:30 EST -> 1.0x")

        // Prefix invariance check: appending future bars must not change ToD RVOL at targetIdx
        var extended = equityBars
        extended.append(makeBar(openTime: nyEpoch(2026, 3, 9, 10, 30), step: 3_600, open: price, high: price + 1, low: price - 1, close: price + 0.5, volume: 99_999))
        let todRVOLWithFuture = try XCTUnwrap(TrendMomentumDetector.computeRVOL(candles: extended, lastIdx: targetIdx, lookback: 20, useUSEquityTimeOfDayNormalization: true))
        XCTAssertEqual(todRVOL, todRVOLWithFuture, accuracy: 1e-12)
    }

    // MARK: - 9. CausalICTDetector Intact Swings, Impulse EQ, Independent FVG/OB & JPY 3-Decimal Precision

    func testCausalICTIntactSwingsImpulseDealingRangeIndependentFVGOBAndJPYPrecision() {
        let base: TimeInterval = 1_760_000_000
        // Series with an outer swing high (~160.0), an inner broken swing high (~156.0), and JPY-scale prices
        var bars: [Candle] = []
        let closes: [Double] = [
            150.0, 152.0, 155.0, 158.0, 160.0, 158.0, 155.0, 153.0, // outer high at idx 4 (~160.5)
            152.0, 154.0, 155.5, 154.0, 152.5, 151.0, 152.0,        // inner high at idx 10 (~156.0), low at idx 13 (~150.5)
            153.5, 155.0, 156.8, 157.2, 157.5, 157.8                // breaks inner high 156.0, stays below outer high 160.5
        ]
        for (i, c) in closes.enumerated() {
            let o = i == 0 ? c : closes[i - 1]
            let h = max(o, c) + 0.5
            let l = min(o, c) - 0.5
            bars.append(makeBar(openTime: base + Double(i) * 3_600, open: o, high: h, low: l, close: c, volume: nil))
        }

        let ict = CausalICTDetector.analyze(
            candles: bars,
            swingWing: 2,
            symbol: "USD/JPY",
            marketClass: .forex
        )

        // Inner swing high (~156.0) was broken -> excluded from intactSwingHighs; outer swing high (~160.5) remains intact!
        XCTAssertTrue(ict.intactSwingHighs.contains { $0.price >= 160.0 }, "Unbroken outer swing high must remain in intactSwingHighs")
        XCTAssertFalse(ict.intactSwingHighs.contains { $0.price < 157.5 }, "Broken inner swing high must be removed from intactSwingHighs")
        XCTAssertNotNil(ict.equilibriumPrice, "Impulse-leg Dealing Range must maintain valid equilibriumPrice after BOS")

        // Verify USD/JPY detail strings format to 3 decimal places (e.g. `156.000`, never truncated to 2 decimals)
        if let bos = ict.contributions.first(where: { $0.id == "ict_bos" || $0.id == "ict_mss" }) {
            let hasThreeDecimalNumber = bos.detail.range(of: #"\d+\.\d{3}"#, options: .regularExpression) != nil
            XCTAssertTrue(hasThreeDecimalNumber, "USD/JPY detail string must preserve 3-decimal precision: \(bos.detail)")
        } else {
            XCTFail("Expected fresh BOS/MSS contribution on USD/JPY breakout")
        }
    }

    // MARK: - 10. TradeLevelCalculator Bounded SL, Intact 0.50R Blocker & Pullback-to-Zone Entry

    func testTradeLevelCalculatorBoundedSLIntactBlockingSwing050RAndPullbackToZoneMode() throws {
        let base: TimeInterval = 1_760_000_000
        let atr = 10.0

        // 1. Unbounded lastBar.low wick (4x ATR below close) MUST be bounded to <= 2.0 * ATR + atrBuffer
        let hugeWickBar = makeBar(openTime: base, open: 100.0, high: 102.0, low: 60.0, close: 100.0)
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: [],
            intactSwingHighs: [], intactSwingLows: []
        )
        let boundedLv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [hugeWickBar], ict: emptyICT, htfICT: nil,
            atr: atr, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        // maxAnchorDist = 20.0, atrBuffer (1H) = 2.8 -> riskDistance <= 22.8 (NOT 42.8!)
        XCTAssertLessThanOrEqual(boundedLv.entryMid - boundedLv.stopLoss, atr * 2.35, "4x ATR spike wick must be bounded at 2.0*ATR + buffer")

        // 2. Intact 0.8R HTF resistance blocks TP1 (anchors TP1 below 2.0R), whereas already-broken historical swing does NOT block
        let cleanBar = makeBar(openTime: base, open: 100.0, high: 101.0, low: 95.0, close: 100.0)
        let brokenOnlyICT = ICTAnalysis(
            swings: [SwingPivot(index: 2, confirmedAtIndex: 5, price: 106.0, isHigh: true)], // broken historical swing at ~0.8R
            structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: [],
            intactSwingHighs: [], // explicitly broken!
            intactSwingLows: []
        )
        let unblocked = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [cleanBar], ict: brokenOnlyICT, htfICT: nil,
            atr: atr, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        XCTAssertGreaterThanOrEqual(unblocked.riskRewardRatio, 2.0, "Broken historical swing must NOT block TP1")

        let htfBlocker = ICTAnalysis(
            swings: [SwingPivot(index: 2, confirmedAtIndex: 5, price: 106.0, isHigh: true)],
            structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .neutral, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: [],
            intactSwingHighs: [SwingPivot(index: 2, confirmedAtIndex: 5, price: 106.0, isHigh: true)],
            intactSwingLows: []
        )
        let blocked = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [cleanBar], ict: brokenOnlyICT, htfICT: htfBlocker,
            atr: atr, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        XCTAssertEqual(blocked.tp1, 106.0, accuracy: 1e-6, "Intact HTF swing at ~0.8R (>= 0.50R) MUST anchor TP1 as blocking resistance")
        XCTAssertLessThan(blocked.riskRewardRatio, 2.0)

        // 3. Pullback-to-Zone mode anchors strictly to FVG 0.25-1.25 ATR behind close (entryHigh < close)
        let fvgICT = ICTAnalysis(
            swings: [], structureBreaks: [],
            fvgs: [FairValueGap(direction: .long, top: 94.0, bottom: 91.0, formedAtIndex: 0, mitigatedAtIndex: nil)], // 0.6 ATR behind close=100
            orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: [],
            intactSwingHighs: [], intactSwingLows: []
        )
        let pullbackLv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [cleanBar], ict: fvgICT, htfICT: nil,
            atr: atr, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks,
            entryMode: .pullbackToZone
        ))
        XCTAssertEqual(pullbackLv.entryHigh, 94.0, accuracy: 1e-6)
        XCTAssertLessThan(pullbackLv.entryHigh, cleanBar.close, "Pullback-to-Zone must NOT stretch entry up to market close")
        XCTAssertEqual(pullbackLv.entryLow, 91.0, accuracy: 1e-6)
    }

    // MARK: - 11. MarketRegimeClassifier Scale Invariance, Flat-Vol Guard & 96-Bar 15m Shock Window

    func testMarketRegimeClassifierScaleInvariantRallyFlatVolGuardAnd96Bar15mShockWindow() {
        let base: TimeInterval = 1_760_000_000

        // 1. 75-bar orderly +1.2%/bar rally + normal 1.8x TR bar MUST stay .trending / .safe (never false .highVol/.crisis!)
        var rally: [Candle] = []
        var p = 100.0
        for i in 0..<75 {
            let o = p
            let c = o * 1.012
            let h = c * 1.004
            let l = o * 0.996
            rally.append(makeBar(openTime: base + Double(i) * 3_600, open: o, high: h, low: l, close: c))
            p = c
        }
        // Final bar with 1.8x relative TR (~3.6% range vs ~2.0% avg ATR%)
        rally.append(makeBar(openTime: base + 75 * 3_600, open: p, high: p * 1.024, low: p * 0.988, close: p * 1.018))
        let rallyRegime = MarketRegimeClassifier.classify(candles: rally, marketClass: .crypto, timeframe: .h1)
        XCTAssertEqual(rallyRegime.regime, .trending, "Orderly exponential rally + normal 1.8x bar must stay .trending")
        XCTAssertEqual(rallyRegime.riskState, .safe)

        // 2. Ultra-flat vol + benign 1.10x ATR bump (huge z-score, tiny ratio 1.10 < 1.25) -> MUST stay .safe
        var quiet: [Candle] = []
        for i in 0..<40 {
            let eps = (i % 2 == 0) ? 0.0005 : -0.0005
            quiet.append(makeBar(openTime: base + Double(i) * 3_600, open: 100.0, high: 100.25 + eps, low: 99.75 - eps, close: 100.0))
        }
        // Gentle 1.10x TR bar (0.55 range vs 0.50 mean)
        quiet.append(makeBar(openTime: base + 40 * 3_600, open: 100.0, high: 100.275, low: 99.725, close: 100.0))
        let quietRegime = MarketRegimeClassifier.classify(candles: quiet, marketClass: .forex, timeframe: .h1)
        XCTAssertEqual(quietRegime.riskState, .safe, "Benign 1.1x ATR bump in flat vol must not false-trigger .highVol/.crisis")

        // 3. 15m timeframe: -15% flash crash 10 hours ago (40 bars ago, well inside 96-bar/24h window!) MUST remain .crisis
        var crash15m: [Candle] = []
        for i in 0..<80 {
            let t = base + Double(i) * 900
            if i == 39 {
                crash15m.append(makeBar(openTime: t, step: 900, open: 100.0, high: 100.2, low: 83.0, close: 84.0))
            } else if i > 39 {
                crash15m.append(makeBar(openTime: t, step: 900, open: 84.0, high: 84.5, low: 83.5, close: 84.0))
            } else {
                crash15m.append(makeBar(openTime: t, step: 900, open: 100.0, high: 100.5, low: 99.5, close: 100.0))
            }
        }
        let crashRegime = MarketRegimeClassifier.classify(candles: crash15m, marketClass: .crypto, timeframe: .m15)
        XCTAssertEqual(crashRegime.regime, .crisis, "-15% crash 10h ago on 15m (40 bars <= 96 bars) MUST remain .crisis")
        XCTAssertEqual(crashRegime.riskState, .reduce)
    }

    // MARK: - 12. ConfluenceScorer: Pair Collapse, Pillar 2-3 Scaling, Strength/Regime & Cooldown Scoping

    func testConfluenceScorerExclusivePairCollapsePillar23PropagationStrengthRegimeAndCooldownScope() throws {
        let base: TimeInterval = 1_760_000_000
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        let bar = makeBar(openTime: base - 3_600, step: 3_600, open: 60_000, high: 60_500, low: 59_800, close: 60_300)

        // 1. Continuous strength (1.0 vs 0.5) strictly separates strong vs borderline setups
        func scoreWith(strength: Double, regime: MarketRegime, er: Double, htfBias: TradeDirection) -> Double {
            let ict = ICTAnalysis(
                swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
                currentStructureBias: .long, equilibriumPrice: nil, dealingRangeHigh: nil,
                dealingRangeLow: nil, dealingZone: nil,
                contributions: [
                    StrategyContribution(id: "ict_bos", name: "ICT BOS", group: .ictSmc, direction: .long, weight: 1.2, historicalWinRate: 0.58, detail: "BOS", strength: strength)
                ]
            )
            let mom = TrendMomentumSnapshot(
                ema20: 60_100, ema50: 59_800, ema200: 59_000, rsi14: 58, atr14: 350, rvol: 1.8, htfTrendDirection: htfBias,
                contributions: [
                    StrategyContribution(id: "momentum_ema_pullback", name: "EMA Pullback", group: .trendMomentum, direction: .long, weight: 1.0, historicalWinRate: 0.58, detail: "EMA", strength: strength)
                ]
            )
            let reg = RegimeAssessment(regime: regime, riskState: .safe, atrPercent: 0.5, atrZScore: 0.1, efficiencyRatio: er, rollingDrawdownPercent: 0.5, summary: "Regime")
            let sig = ConfluenceScorer.score(
                asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: [bar], htfBias: htfBias,
                ict: ict, htfICT: nil, candlestickContributions: [], momentum: mom, regimeAssessment: reg,
                traps: [], positioning: nil, preNewsShield: nil, macroImpulse: nil,
                config: EngineConfig(minimumConfidencePercent: 50.0, minimumRiskReward: 1.2, minimumAlignedStrategies: 2),
                dataProvider: "Test", isMarketClosed: false, nowEpochSeconds: base, isLiveEvaluation: false
            )
            return sig?.confidencePercent ?? 0.0
        }

        let highStrength = scoreWith(strength: 1.0, regime: .trending, er: 0.65, htfBias: .long)
        let lowStrength = scoreWith(strength: 0.5, regime: .trending, er: 0.65, htfBias: .long)
        XCTAssertGreaterThan(highStrength, lowStrength, "Continuous strength 1.0 must score strictly above 0.5")

        // Trend strategies score higher in aligned .trending than in choppy .meanReverting
        let inMeanRev = scoreWith(strength: 1.0, regime: .meanReverting, er: 0.20, htfBias: .long)
        XCTAssertGreaterThan(highStrength, inMeanRev)

        // 2. Non-technical profile (Positioning + Macro only) receives propagated Pillar 2/3 dynamic scaling
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .neutral, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let emptyMom = TrendMomentumSnapshot(ema20: 60_000, ema50: 59_800, ema200: 59_000, rsi14: 55, atr14: 350, rvol: 1.2, htfTrendDirection: .long, contributions: [])
        let pos = PositioningAssessment(
            provenance: .okxFundingOI,
            proDirection: .long,
            retailCrowdDirection: .short,
            priceOIDivergence: .freshLongs,
            fundingRate: -0.0005,
            oiChangePercent: 6.5,
            summary: "OKX Pro Long",
            badges: ["OKX Pro Long"]
        )
        let reg = RegimeAssessment(regime: .trending, riskState: .safe, atrPercent: 0.5, atrZScore: 0.1, efficiencyRatio: 0.65, rollingDrawdownPercent: 0.5, summary: "Trending")
        let fullCfg = EngineConfig(minimumConfidencePercent: 50.0, minimumRiskReward: 1.2, minimumAlignedStrategies: 1, enabledStrategies: StrategyID.allSet)
        let p2OnlyCfg = EngineConfig(minimumConfidencePercent: 50.0, minimumRiskReward: 1.2, minimumAlignedStrategies: 1, enabledStrategies: [.positioningOkx])
        let fullP2Sig = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: [bar], htfBias: .long,
            ict: emptyICT, htfICT: nil, candlestickContributions: [], momentum: emptyMom, regimeAssessment: reg,
            traps: [], positioning: pos, preNewsShield: nil, macroImpulse: nil,
            config: fullCfg, dataProvider: "Test", isMarketClosed: false, nowEpochSeconds: base, isLiveEvaluation: false
        )
        let focusedP2Sig = ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4, candles: [bar], htfBias: .long,
            ict: emptyICT, htfICT: nil, candlestickContributions: [], momentum: emptyMom, regimeAssessment: reg,
            traps: [], positioning: pos, preNewsShield: nil, macroImpulse: nil,
            config: p2OnlyCfg, dataProvider: "Test", isMarketClosed: false, nowEpochSeconds: base, isLiveEvaluation: false
        )
        XCTAssertGreaterThan(
            focusedP2Sig?.strengthBreakdown?.psychologyScore ?? 0,
            fullP2Sig?.strengthBreakdown?.psychologyScore ?? 0,
            "Dynamic normalized weights must propagate into Pillar 2 when technical strategies are disabled"
        )

        // 3. shouldSuppressDuplicate scoped by (symbol, timeframe, direction) & allows weak -> strong upgrade
        let fp15mWeak = ConfluenceScorer.makeFingerprint(symbol: "BTC/USDT", timeframe: .m15, category: .weakSignal, direction: .long, barCloseEpochSeconds: base)
        let fp4HStrong = ConfluenceScorer.makeFingerprint(symbol: "BTC/USDT", timeframe: .h4, category: .strongSignal, direction: .long, barCloseEpochSeconds: base)
        let fp15mStrong = ConfluenceScorer.makeFingerprint(symbol: "BTC/USDT", timeframe: .m15, category: .strongSignal, direction: .long, barCloseEpochSeconds: base + 900)
        let legacyHist = [(fingerprint: fp15mWeak, symbol: "BTC/USDT", direction: TradeDirection.long, epochSeconds: base - 300)]

        XCTAssertFalse(
            ConfluenceScorer.shouldSuppressDuplicate(
                fingerprint: fp4HStrong, symbol: "BTC/USDT", direction: .long,
                nowEpochSeconds: base, recentHistory: legacyHist, cooldownSeconds: 3_600
            ),
            "15m weak signal must NEVER suppress 4H strong signal on the same symbol/direction"
        )
        XCTAssertFalse(
            ConfluenceScorer.shouldSuppressDuplicate(
                fingerprint: fp15mStrong, symbol: "BTC/USDT", direction: .long,
                nowEpochSeconds: base, recentHistory: legacyHist, cooldownSeconds: 3_600
            ),
            "Prior weak signal must not suppress strong signal upgrade"
        )

        // 4. scoreTrap honors disabled .macroSurpriseCatalyst
        let trap = BehavioralTrap(
            id: "t-macro-gate", symbol: "BTC/USDT", direction: .bearTrap, triggerKind: .liquiditySwingSweep,
            level: 60_000, extremePrice: 59_500, triggerBarIndex: 10, triggerEpochSeconds: base,
            state: .trigger, expiresAtEpochSeconds: base + 36_000, pierceATRMultiple: 0.6, detail: "Sweep"
        )
        let dovishMacro = MacroClusterImpulse(
            currency: "USD", clusterEpochSeconds: base - 600, results: [], netStance: .dovish,
            impacts: [], headlineStrip: "Dovish CPI", isWhipsawCautionActive: false
        )
        let withMacro = ConfluenceScorer.scoreTrap(
            trap: trap, asset: btc, htfBias: .long, ict: emptyICT, candlestickContributions: [],
            momentum: emptyMom, regimeAssessment: reg, positioning: nil, macroImpulse: dovishMacro,
            killzone: .newYork, isMarketClosed: false, timeframe: .h1,
            enabledStrategies: [.trapLiquiditySwingSweep, .macroSurpriseCatalyst]
        )
        let withoutMacro = ConfluenceScorer.scoreTrap(
            trap: trap, asset: btc, htfBias: .long, ict: emptyICT, candlestickContributions: [],
            momentum: emptyMom, regimeAssessment: reg, positioning: nil, macroImpulse: dovishMacro,
            killzone: .newYork, isMarketClosed: false, timeframe: .h1,
            enabledStrategies: [.trapLiquiditySwingSweep]
        )
        XCTAssertGreaterThan(withMacro.score, withoutMacro.score)
        XCTAssertEqual(withMacro.alignedPillarCount, withoutMacro.alignedPillarCount + 1)
    }

    // MARK: - 13. Sprint 1 Carry-Forward Note 1: Non-Flipping Live Crypto Trap Order Flow Re-Evaluation

    func testNonFlippingLiveCryptoTrapReevaluatesOrderFlowWithSynthesizedLevels() throws {
        let base: TimeInterval = 1_760_004_000
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        // Inverted last bar forces TradeLevelCalculator.calculate() -> nil, triggering synthesizeTrapLevels()
        let invertedBar = Candle(
            openTimeEpochSeconds: base - 3_600,
            closeTimeEpochSeconds: base,
            open: 60_000, high: 59_900, low: 60_100, close: 60_000,
            volume: 500, isClosed: true
        )
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .neutral, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let mom = TrendMomentumSnapshot(ema20: 60_000, ema50: 59_900, ema200: 59_500, rsi14: 50, atr14: 300, rvol: 1.5, htfTrendDirection: .long, contributions: [])
        let reg = RegimeAssessment(regime: .trending, riskState: .safe, atrPercent: 0.5, atrZScore: 0.1, efficiencyRatio: 0.6, rollingDrawdownPercent: 0.5, summary: "Trending")

        let bearTrap = BehavioralTrap(
            id: "nonflip-crypto-trap",
            symbol: "BTC/USDT",
            direction: .bearTrap, // institutionalDirection = .long
            triggerKind: .liquiditySwingSweep,
            level: 59_950,
            extremePrice: 59_650,
            triggerBarIndex: 0,
            triggerEpochSeconds: base,
            state: .trigger,
            expiresAtEpochSeconds: base + 36_000,
            pierceATRMultiple: 0.8,
            detail: "Bear trap sweep",
            computedScore: 76.0,
            alignedPillarCount: 2
        )

        // Synthesized levels for bearTrap (.long) have entryMid ≈ 59_967.5 and tp1 ≈ 60_860+.
        // Place a confirmed Ask Wall strictly inside (entryMid, tp1) at 60_500 (~82.5 bps away, > 45 bps near-wall radius)
        // with balanced neutral top-of-book & balanced trades (`cvdRatio == 0.0`, `compositeScore ≈ +0.09`):
        // - BEFORE synthesizeTrapLevels (`entryPrice == nil, tp1 == nil`): alignment == .neutral, isStrongConflict == false!
        // - AFTER synthesizeTrapLevels re-evaluates Order Flow with real `(entryMid, tp1)`:
        //   confirmedWallBlocksTP1 == true -> alignment == .conflicting, isStrongConflict == true -> downgrades .trapAlert!
        let balancedTrades = (0..<20).map { i in
            OrderFlowTrade(
                price: 60_000.0,
                quantity: 10.0,
                isBuyerMaker: (i % 2 == 0),
                timestampEpochSeconds: base - Double(20 - i)
            )
        }
        let blockingWallSnapshot = OrderFlowSnapshot(
            timestampEpochSeconds: base,
            venue: "OKX",
            isLiveWebSocket: true,
            midPrice: 60_000,
            bestBid: 59_995,
            bestAsk: 60_005,
            spreadBps: 1.67,
            bids: [
                OrderBookLevel(price: 59_995, quantity: 30),
                OrderBookLevel(price: 59_950, quantity: 30),
                OrderBookLevel(price: 59_900, quantity: 30)
            ],
            asks: [
                OrderBookLevel(price: 60_005, quantity: 25),
                OrderBookLevel(price: 60_150, quantity: 25),
                OrderBookLevel(price: 60_250, quantity: 25),
                OrderBookLevel(price: 60_500, quantity: 150) // confirmed Ask Wall strictly inside (entryMid, tp1)
            ],
            recentTrades: balancedTrades,
            recentLiquidations: [],
            confirmedWallPrices: [60_500]
        )

        // Confirm pre-synthesis evaluation with nil entry/tp1 is strictly neutral (NOT a pre-existing strong conflict)
        let preSynthEval = OrderFlowAnalyzer.evaluate(
            snapshot: blockingWallSnapshot,
            marketClass: .crypto,
            isOrderFlowEnabled: true,
            isLiveEvaluation: true,
            candidateDirection: .long,
            entryPrice: nil,
            takeProfit1: nil,
            nowEpochSeconds: base,
            symbol: btc.symbol
        )
        XCTAssertEqual(preSynthEval.alignment, .neutral)
        XCTAssertFalse(preSynthEval.isStrongConflict)

        let cfg = EngineConfig(
            minimumConfidencePercent: 70.0,
            minimumRiskReward: 1.5,
            enabledStrategies: StrategyID.allSet,
            isOrderFlowEnabled: true
        )
        let res = try XCTUnwrap(ConfluenceScorer.score(
            asset: btc, timeframe: .h1, htfTimeframe: .h4,
            candles: [invertedBar], htfBias: .long, ict: emptyICT, htfICT: nil,
            candlestickContributions: [], momentum: mom, regimeAssessment: reg,
            traps: [bearTrap], positioning: nil, preNewsShield: nil, macroImpulse: nil,
            config: cfg, dataProvider: "OKX", isMarketClosed: false,
            nowEpochSeconds: base, orderFlowSnapshot: blockingWallSnapshot, isLiveEvaluation: true
        ))
        // Re-evaluated Order Flow with synthesized (entry, tp1) detects confirmedWallBlocksTP1 -> downgrades .trapAlert to .weakSignal!
        XCTAssertEqual(res.category, .weakSignal, "Live Crypto non-flipping trap must re-evaluate Order Flow blocking walls against synthesized levels")
        XCTAssertEqual(res.orderFlowSummary?.confirmedWallBlocksTP1, true)
        XCTAssertTrue(res.rejectionReasons.contains { $0.contains("Confirmed Ask Wall blocks TP1") })
    }

    // MARK: - 14. SignalModels: Empty Strategies Round-Trip, NaN AI Guard & Copy Text Score Honesty

    func testSignalModelsEmptyStrategiesRoundTripInvalidAIRejectionAndCopyTextNoPercent() throws {
        // 1. Explicit empty enabledStrategies: [] round-trips as [] (never silently reset to allSet)
        let emptyCfg = EngineConfig(enabledStrategies: [])
        let encoded = try JSONEncoder().encode(emptyCfg)
        let decoded = try JSONDecoder().decode(EngineConfig.self, from: encoded)
        XCTAssertTrue(decoded.enabledStrategies.isEmpty, "Explicit empty enabledStrategies [] must round-trip intact")

        // Unknown legacy strings still fall back safely to defaults
        let legacyOnlyJSON = #"{"enabledStrategies": ["legacy_deleted_id"]}"#
        let decodedLegacy = try JSONDecoder().decode(EngineConfig.self, from: Data(legacyOnlyJSON.utf8))
        XCTAssertEqual(decodedLegacy.enabledStrategies, StrategyID.allSet)

        // EntryMode round-trip
        let pbCfg = EngineConfig(entryMode: .pullbackToZone)
        let pbDecoded = try JSONDecoder().decode(EngineConfig.self, from: try JSONEncoder().encode(pbCfg))
        XCTAssertEqual(pbDecoded.entryMode, .pullbackToZone)

        // 2. TradeSignal.withAIJudgment rejects NaN / schema-invalid judgment without attaching it
        let sig = makeSimpleSignal(fp: "ai-nan-test", symbol: "BTC/USDT", market: .crypto, direction: .long, score: 78.4)
        let nanJudgment = ReflexJudgment(
            regime: "trending", direction: .long, setupQuality: 3, confidence: .nan,
            riskState: .safe, agree: true, catalystBias: "bullish", invalidationCheck: "Below OB."
        )
        let afterNan = sig.withAIJudgment(nanJudgment, threshold: 0.80)
        XCTAssertNil(afterNan.aiJudgment, "Invalid NaN ReflexJudgment must never be attached to TradeSignal")
        XCTAssertFalse(afterNan.aiConfirmed)
        XCTAssertNoThrow(try JSONEncoder().encode(afterNan), "Signal must remain JSON-encodable after rejecting NaN judgment")

        // 3. formattedCopyText strips % from raw score (`Score 78/100`)
        let copyText = sig.formattedCopyText(decimals: 2)
        XCTAssertTrue(copyText.contains("Score 78/100"), "Raw score must display as Score XX/100 without %: \(copyText)")
        XCTAssertFalse(copyText.contains("Confidence:"), "Raw score copy must not label raw score as Confidence %")
    }

    // MARK: - 15. CorrelationAnalyzer :30 vs :00 Alignment & Signed USD Factor Clustering

    func testCorrelationAnalyzerHalfStepAlignmentAndSignedUSDFactorClustering() throws {
        let base: TimeInterval = 1_760_000_400 // aligned :00 UTC (actually 1760000400 % 3600 == 0!)
        let aligned00 = floor(base / 3_600) * 3_600
        let returns: [Double] = [
            0.011, -0.009, 0.014, 0.005, -0.012, 0.018, -0.007, 0.008, -0.015, 0.010,
            0.006, -0.008, 0.015, -0.004, 0.009, -0.011, 0.013, 0.004, -0.006, 0.012,
            -0.009, 0.007, 0.010, -0.005, 0.008
        ]
        var crypto00: [Candle] = []
        var stock30: [Candle] = []
        var pA = 60_000.0
        var pB = 550.0
        for i in 0...returns.count {
            if i > 0 {
                pA *= exp(returns[i - 1])
                pB *= exp(returns[i - 1] * 0.9)
            }
            let t00 = aligned00 + Double(i) * 3_600
            let t30 = t00 + 1_800 // :30 offset (exact 0.5 * step like Yahoo US Equity 1H bars!)
            crypto00.append(makeBar(openTime: t00, step: 3_600, open: pA, high: pA * 1.002, low: pA * 0.998, close: pA))
            stock30.append(makeBar(openTime: t30, step: 3_600, open: pB, high: pB * 1.002, low: pB * 0.998, close: pB))
        }

        let rho = try XCTUnwrap(CorrelationAnalyzer.rollingPearsonCorrelation(seriesA: crypto00, seriesB: stock30))
        XCTAssertGreaterThan(rho, 0.95, ":30-offset stock 1H bars must align with :00-offset crypto 1H bars via <= 0.5*step tolerance")

        // Signed USD factor clustering: LONG EUR/USD (-USD) + SHORT USD/JPY (-USD) = stacked -USD cluster!
        let eurLong = makeSimpleSignal(fp: "eur-l", symbol: "EUR/USD", market: .forex, direction: .long, score: 82)
        let jpyShort = makeSimpleSignal(fp: "jpy-s", symbol: "USD/JPY", market: .forex, direction: .short, score: 78)
        let exposure = CorrelationAnalyzer.netExposureSummary(signals: [eurLong, jpyShort])
        XCTAssertTrue(exposure.hasConcentratedRisk, "LONG EUR/USD + SHORT USD/JPY must be detected as concentrated -USD risk")
        XCTAssertEqual(exposure.concentratedClusters.first?.clusterName, "USD")
        XCTAssertEqual(exposure.concentratedClusters.first?.shortCount, 2)
        XCTAssertEqual(exposure.concentratedClusters.first?.summaryBadge, "-USD: 2")

        let warnings = CorrelationAnalyzer.analyzeActiveSignals(signals: [eurLong, jpyShort], candlesBySymbol: [:])
        XCTAssertEqual(warnings["eur-l"]?.first?.otherSymbol, "USD/JPY")
        XCTAssertEqual(warnings["eur-l"]?.first?.clusterName, "-USD")

        // Hedged USD pair (LONG EUR/USD = -USD, LONG USD/JPY = +USD) must NOT flag concentrated
        let jpyLong = makeSimpleSignal(fp: "jpy-l", symbol: "USD/JPY", market: .forex, direction: .long, score: 78)
        let hedged = CorrelationAnalyzer.netExposureSummary(signals: [eurLong, jpyLong])
        XCTAssertFalse(hedged.hasConcentratedRisk, "LONG EUR/USD + LONG USD/JPY offset USD exposure")
    }

    // MARK: - 16. PositionSizeCalculator FX Cross Warning, Crypto Quote Rate & Cash ETF Finite Guard

    func testPositionSizeCalculatorFXCrossWarningCryptoQuoteRateAndETFFiniteGuard() throws {
        // 1. FX cross EUR/GBP without quoteToUSDRate flags explicit requiresQuoteToUSDRate warning
        let crossNoRate = try XCTUnwrap(PositionSizeCalculator.calculate(PositionSizeInput(
            symbol: "EUR/GBP", marketClass: .forex, entryPrice: 0.8500, stopLossPrice: 0.8450,
            accountBalance: 10_000, riskPercent: 1.0
        )))
        XCTAssertTrue(crossNoRate.requiresQuoteToUSDRate)
        XCTAssertNotNil(crossNoRate.quoteRateWarning)

        // With live GBP/USD = 1.25: 50 pips, pipValue = $12.50/lot -> $100 / (50 * 12.50) = 0.16 lots, no warning!
        let crossExact = try XCTUnwrap(PositionSizeCalculator.calculate(PositionSizeInput(
            symbol: "EUR/GBP", marketClass: .forex, entryPrice: 0.8500, stopLossPrice: 0.8450,
            accountBalance: 10_000, riskPercent: 1.0, quoteToUSDRate: 1.25
        )))
        XCTAssertFalse(crossExact.requiresQuoteToUSDRate)
        XCTAssertNil(crossExact.quoteRateWarning)
        XCTAssertEqual(crossExact.primaryQuantity, 0.16, accuracy: 1e-4)

        // 2. Non-USD crypto pair ETH/BTC honors quoteToUSDRate (BTC = $50,000 -> stopDist 0.002 BTC = $100 -> 1.0 ETH)
        let ethBtc = try XCTUnwrap(PositionSizeCalculator.calculate(PositionSizeInput(
            symbol: "ETH/BTC", marketClass: .crypto, entryPrice: 0.050, stopLossPrice: 0.048,
            accountBalance: 10_000, riskPercent: 1.0, quoteToUSDRate: 50_000.0
        )))
        XCTAssertFalse(ethBtc.requiresQuoteToUSDRate)
        XCTAssertEqual(ethBtc.primaryQuantity, 1.0, accuracy: 1e-6)

        // 3. Custom cash equity ETF (IWM with isCashEquityETF: true) sizes in Shares and guards non-finite overflow
        let iwm = try XCTUnwrap(PositionSizeCalculator.calculate(PositionSizeInput(
            symbol: "IWM", marketClass: .indices, entryPrice: 200.0, stopLossPrice: 196.0,
            accountBalance: 10_000, riskPercent: 1.0, isCashEquityETF: true
        )))
        XCTAssertEqual(iwm.primaryUnitLabel, "Shares")
        XCTAssertEqual(iwm.primaryQuantity, 25.0, accuracy: 1e-6)

        let overflowETF = PositionSizeCalculator.calculate(PositionSizeInput(
            symbol: "SPY", marketClass: .indices, entryPrice: 500.0, stopLossPrice: 500.0 - 1e-11,
            accountBalance: Double.greatestFiniteMagnitude, riskPercent: 100.0, isCashEquityETF: true
        ))
        XCTAssertNil(overflowETF, "Overflowing equity ETF calculation must safely return nil via isFinite guard")
    }

    // MARK: - 17. End-to-End Prefix Invariance & Decoupled 48h Trap Macro History

    func testEndToEndPrefixInvarianceAcrossAllCoreDetectorsAnd48hTrapMacroHistory() throws {
        let base: TimeInterval = 1_760_000_400
        let btc = try XCTUnwrap(WatchlistDefaults.descriptor(for: "BTC/USDT"))
        var bars: [Candle] = []
        for i in 0..<70 {
            let wave = sin(Double(i) * 0.42) * 800.0 + Double(i) * 45.0
            let o = 60_000.0 + wave
            let c = o + ((i % 3 == 0) ? 260.0 : -140.0)
            let h = max(o, c) + 180.0
            let l = min(o, c) - 180.0
            bars.append(makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: o, high: h, low: l, close: c, volume: 1_000 + Double((i % 5) * 300)))
        }

        // Strict prefix invariance across ICT (ALL fields), Candlesticks, Momentum, Regime & SignalEngine
        for t in [36, 48, 60] {
            let prefix = Array(bars[0...t])
            let ictFull = CausalICTDetector.analyze(candles: bars, upTo: t, symbol: btc.symbol, marketClass: btc.marketClass)
            let ictPrefix = CausalICTDetector.analyze(candles: prefix, symbol: btc.symbol, marketClass: btc.marketClass)
            XCTAssertEqual(ictFull, ictPrefix, "CausalICTDetector full struct (incl. intact swings, EQ, contributions) must be prefix-invariant at bar \(t)")

            XCTAssertEqual(
                CandlestickPatternDetector.detect(candles: bars, upTo: t),
                CandlestickPatternDetector.detect(candles: prefix),
                "CandlestickPatternDetector must be prefix-invariant at bar \(t)"
            )
            XCTAssertEqual(
                TrendMomentumDetector.analyze(candles: bars, upTo: t, marketClass: btc.marketClass, timeframe: .h1),
                TrendMomentumDetector.analyze(candles: prefix, marketClass: btc.marketClass, timeframe: .h1),
                "TrendMomentumDetector must be prefix-invariant at bar \(t)"
            )
            XCTAssertEqual(
                MarketRegimeClassifier.classify(candles: bars, upTo: t, marketClass: btc.marketClass, timeframe: .h1),
                MarketRegimeClassifier.classify(candles: prefix, marketClass: btc.marketClass, timeframe: .h1),
                "MarketRegimeClassifier must be prefix-invariant at bar \(t)"
            )
        }

        // Group 3 #1: Decoupled 48h trap macro history preserves Post-News Whipsaw Trap AFTER CPI's 2h catalyst TTL expires
        var newsBars = (0..<36).map { i in
            makeBar(openTime: base + Double(i) * 3_600, step: 3_600, open: 60_000, high: 60_200, low: 59_800, close: 60_020, volume: 1_000)
        }
        // Bar 36 spans CPI release at bar36.open + 600s and prints a huge upper-wick bull trap whipsaw
        let cpiBarOpen = base + 36 * 3_600
        let cpiRelease = cpiBarOpen + 600
        newsBars.append(makeBar(openTime: cpiBarOpen, step: 3_600, open: 60_000, high: 61_500, low: 59_800, close: 59_900, volume: 3_000))
        // Add 3 subsequent quiet bars (t = +3.5h after CPI release -> CPI 2h catalyst TTL has EXPIRED!)
        for offset in 1...3 {
            newsBars.append(makeBar(openTime: cpiBarOpen + Double(offset) * 3_600, step: 3_600, open: 59_900, high: 60_050, low: 59_750, close: 59_850, volume: 1_000))
        }
        let cpiEvent = EconomicEvent(
            semanticKey: "US|cpi|trap_48h",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: cpiRelease,
            actual: 3.5,
            forecast: 3.1,
            previous: 3.0
        )
        let nowAfter3h5 = newsBars.last!.closeTimeEpochSeconds
        let out = SignalEngine.analyze(
            asset: btc,
            rawEntryCandles: newsBars,
            rawHTFCandles: [],
            timeframe: .h1,
            calendarEvents: [cpiEvent],
            config: EngineConfig(enabledStrategies: StrategyID.allSet),
            dataProvider: "Test",
            serverNowEpochSeconds: nowAfter3h5,
            isLiveEvaluation: false
        )
        XCTAssertNil(out.macroImpulse, "CPI 2h catalyst TTL must still expire at +3.5h")
        XCTAssertTrue(
            out.activeTraps.contains(where: { $0.triggerKind == .postNewsWhipsawTrap }) ||
            out.signal?.overlays.traps.contains(where: { $0.triggerKind == .postNewsWhipsawTrap }) == true,
            "Post-news whipsaw trap must remain causally active via 48h decoupled trap macro history even after 2h catalyst TTL expires"
        )
    }

    // MARK: - 18. Iteration 2: US Stock 4H Non-Repainting / EST Close / Early Close & CME Rollover Preservation

    func testResample1HTo4HUSStockNonRepaintingESTCloseEarlyCloseAndCMERollover() {
        // (a) US Stock :30-offset EDT bars (Mon 2026-06-15): MUST NOT emit premature [12:00, 16:00) bucket or repaint between 16:05 and 16:35 UTC
        let edtBars: [Candle] = [
            makeBar(openTime: utcEpoch(2026, 6, 15, 13, 30), step: 3_600, open: 200.0, high: 201.0, low: 199.5, close: 200.5, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 6, 15, 14, 30), step: 3_600, open: 200.5, high: 202.0, low: 200.0, close: 201.0, volume: 1_100),
            makeBar(openTime: utcEpoch(2026, 6, 15, 15, 30), step: 3_600, open: 201.0, high: 208.0, low: 200.8, close: 207.5, volume: 1_200),
            makeBar(openTime: utcEpoch(2026, 6, 15, 16, 30), step: 3_600, open: 207.5, high: 209.0, low: 207.0, close: 208.5, volume: 1_300),
            makeBar(openTime: utcEpoch(2026, 6, 15, 17, 30), step: 3_600, open: 208.5, high: 210.0, low: 208.0, close: 209.5, volume: 1_400),
            makeBar(openTime: utcEpoch(2026, 6, 15, 18, 30), step: 3_600, open: 209.5, high: 210.5, low: 209.0, close: 210.0, volume: 1_500),
            makeBar(openTime: utcEpoch(2026, 6, 15, 19, 30), step: 1_800, open: 210.0, high: 211.5, low: 209.8, close: 211.0, volume: 900)
        ]

        let at1605 = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: edtBars,
            serverNowEpochSeconds: utcEpoch(2026, 6, 15, 16, 5),
            marketClass: .stocks
        )
        let at1635 = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: edtBars,
            serverNowEpochSeconds: utcEpoch(2026, 6, 15, 16, 35),
            marketClass: .stocks
        )
        XCTAssertTrue(at1605.isEmpty, "Unclosed morning RTH half must NOT emit a premature bucket at 16:05 UTC")
        XCTAssertTrue(at1635.isEmpty, "Unclosed morning RTH half must NOT emit or repaint at 16:35 UTC")

        let at1735 = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: edtBars,
            serverNowEpochSeconds: utcEpoch(2026, 6, 15, 17, 35),
            marketClass: .stocks
        )
        XCTAssertEqual(at1735.count, 1)
        XCTAssertEqual(at1735[0].openTimeEpochSeconds, nyEpoch(2026, 6, 15, 9, 30))
        XCTAssertEqual(at1735[0].closeTimeEpochSeconds, nyEpoch(2026, 6, 15, 13, 30))
        XCTAssertEqual(at1735[0].high, 209.0, accuracy: 1e-9)
        XCTAssertEqual(at1735[0].close, 208.5, accuracy: 1e-9)
        XCTAssertEqual(at1735[0].volume ?? 0, 4_600.0, accuracy: 1e-6)

        let at2005 = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: edtBars,
            serverNowEpochSeconds: utcEpoch(2026, 6, 15, 20, 5),
            marketClass: .stocks
        )
        XCTAssertEqual(at2005.count, 2)
        XCTAssertEqual(at2005[0], at1735[0], "Closed morning RTH 4H bar must be 100% immutable (zero repainting)")
        XCTAssertEqual(at2005[1].openTimeEpochSeconds, nyEpoch(2026, 6, 15, 13, 30))
        XCTAssertEqual(at2005[1].closeTimeEpochSeconds, nyEpoch(2026, 6, 15, 16, 0))
        XCTAssertEqual(at2005[1].close, 211.0, accuracy: 1e-9)

        // (b) US Stock Winter EST (Thu 2026-01-15): final 15:30-16:00 EST (20:30-21:00 UTC) 30m closing bar MUST be preserved
        let estBars: [Candle] = [
            makeBar(openTime: utcEpoch(2026, 1, 15, 14, 30), step: 3_600, open: 210.0, high: 211.0, low: 209.5, close: 210.5, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 15, 30), step: 3_600, open: 210.5, high: 212.0, low: 210.0, close: 211.0, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 16, 30), step: 3_600, open: 211.0, high: 212.5, low: 210.5, close: 212.0, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 17, 30), step: 3_600, open: 212.0, high: 213.0, low: 211.5, close: 212.5, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 18, 30), step: 3_600, open: 212.5, high: 213.5, low: 212.0, close: 213.0, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 19, 30), step: 3_600, open: 213.0, high: 214.5, low: 212.8, close: 214.0, volume: 1_000),
            makeBar(openTime: utcEpoch(2026, 1, 15, 20, 30), step: 1_800, open: 214.0, high: 215.5, low: 213.8, close: 215.0, volume: 800)
        ]
        let est4H = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: estBars,
            serverNowEpochSeconds: utcEpoch(2026, 1, 15, 21, 5),
            marketClass: .stocks
        )
        XCTAssertEqual(est4H.count, 2, "Winter EST session must emit both morning and afternoon RTH halves")
        XCTAssertEqual(est4H[1].openTimeEpochSeconds, nyEpoch(2026, 1, 15, 13, 30))
        XCTAssertEqual(est4H[1].closeTimeEpochSeconds, nyEpoch(2026, 1, 15, 16, 0))
        XCTAssertEqual(est4H[1].close, 215.0, accuracy: 1e-9, "Winter EST final 15:30-16:00 closing bar must be preserved")

        // (c) NYSE Early Close (Black Friday 2026-11-27 09:30-13:00 EST) -> 4 bars closing cleanly at 13:00 EST
        let earlyCloseBars: [Candle] = [
            makeBar(openTime: nyEpoch(2026, 11, 27, 9, 30), step: 3_600, open: 218.0, high: 219.5, low: 217.5, close: 219.0, volume: 900),
            makeBar(openTime: nyEpoch(2026, 11, 27, 10, 30), step: 3_600, open: 219.0, high: 220.5, low: 218.5, close: 220.0, volume: 900),
            makeBar(openTime: nyEpoch(2026, 11, 27, 11, 30), step: 3_600, open: 220.0, high: 221.5, low: 219.5, close: 221.0, volume: 900),
            makeBar(openTime: nyEpoch(2026, 11, 27, 12, 30), step: 1_800, open: 221.0, high: 222.5, low: 220.8, close: 222.0, volume: 600)
        ]
        let early4H = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: earlyCloseBars,
            serverNowEpochSeconds: nyEpoch(2026, 11, 27, 13, 5),
            marketClass: .stocks
        )
        XCTAssertEqual(early4H.count, 1)
        XCTAssertEqual(early4H[0].openTimeEpochSeconds, nyEpoch(2026, 11, 27, 9, 30))
        XCTAssertEqual(early4H[0].closeTimeEpochSeconds, nyEpoch(2026, 11, 27, 13, 0))
        XCTAssertEqual(early4H[0].close, 222.0, accuracy: 1e-9)

        // (d) CME Globex/COMEX (ES=F .indices & GC=F .metals) Mon-Thu 3-bar [20:00, 24:00) UTC rollover buckets preserved
        var cmeEDTBars: [Candle] = []
        for day in 15...18 { // Mon-Thu 2026-06-15..18 EDT (daily rollover 17:00-18:00 EDT = 21:00-22:00 UTC)
            for hour in 0..<24 where hour != 21 {
                let openTs = utcEpoch(2026, 6, day, hour, 0)
                cmeEDTBars.append(makeBar(openTime: openTs, step: 3_600, open: 5_500, high: 5_510, low: 5_495, close: 5_505, volume: 2_000))
            }
        }
        let serverAfterThu = utcEpoch(2026, 6, 19, 1, 0)
        let indices4H = CandleHygieneEngine.resample1HTo4H(hourlyCandles: cmeEDTBars, serverNowEpochSeconds: serverAfterThu, marketClass: .indices)
        let metals4H = CandleHygieneEngine.resample1HTo4H(hourlyCandles: cmeEDTBars, serverNowEpochSeconds: serverAfterThu, marketClass: .metals)
        XCTAssertEqual(indices4H.count, 24, "All 24 Mon-Thu CME ES=F 4H buckets (including all 4 daily rollover buckets) must be preserved")
        XCTAssertEqual(metals4H.count, 24, "All 24 Mon-Thu COMEX GC=F 4H buckets (including all 4 daily rollover buckets) must be preserved")

        // Verify Winter EST rollover (22:00-23:00 UTC closed) is also preserved, while incomplete 2-bar rollover & 3-bar normal buckets are rejected
        var estCME: [Candle] = []
        for hour in 0..<24 where hour != 22 {
            estCME.append(makeBar(openTime: utcEpoch(2026, 1, 15, hour, 0), step: 3_600, open: 2_700, high: 2_708, low: 2_695, close: 2_704, volume: 1_500))
        }
        let estMetals4H = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: estCME,
            serverNowEpochSeconds: utcEpoch(2026, 1, 16, 1, 0),
            marketClass: .metals
        )
        XCTAssertEqual(estMetals4H.count, 6, "Winter EST COMEX 23-bar day must preserve all 6 4H buckets including [20:00, 24:00) UTC rollover")

        let incompleteRollover = [
            makeBar(openTime: utcEpoch(2026, 6, 15, 20, 0), step: 3_600, open: 5_500, high: 5_510, low: 5_495, close: 5_505),
            makeBar(openTime: utcEpoch(2026, 6, 15, 22, 0), step: 3_600, open: 5_505, high: 5_515, low: 5_500, close: 5_510)
        ]
        let incompleteNormal3 = [
            makeBar(openTime: utcEpoch(2026, 6, 15, 12, 0), step: 3_600, open: 5_500, high: 5_510, low: 5_495, close: 5_505),
            makeBar(openTime: utcEpoch(2026, 6, 15, 13, 0), step: 3_600, open: 5_505, high: 5_515, low: 5_500, close: 5_510),
            makeBar(openTime: utcEpoch(2026, 6, 15, 14, 0), step: 3_600, open: 5_510, high: 5_520, low: 5_505, close: 5_515)
        ]
        let rejectedIncomplete = CandleHygieneEngine.resample1HTo4H(
            hourlyCandles: incompleteRollover + incompleteNormal3,
            serverNowEpochSeconds: utcEpoch(2026, 6, 16, 1, 0),
            marketClass: .indices
        )
        XCTAssertTrue(rejectedIncomplete.isEmpty, "Incomplete 2-bar rollover and 3-bar normal CME buckets must still be rejected")
    }

    // MARK: - 19. Iteration 2: TradeLevelCalculator Blocking Swing & Minimum Fixed % Geometry Invariants

    func testTradeLevelCalculatorBlockingSwingAndMinFixedPercentGeometryInvariants() throws {
        let base: TimeInterval = 1_760_000_000
        let bar = makeBar(openTime: base, open: 99.8, high: 100.2, low: 99.5, close: 100.0)

        // (a) LONG .structureATR + unmitigated bullish FVG [99.0, 100.15] + intact swing high at 100.12 (inside entry zone!)
        let longFVGWithInnerSwing = ICTAnalysis(
            swings: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 100.12, isHigh: true)],
            structureBreaks: [],
            fvgs: [FairValueGap(direction: .long, top: 100.15, bottom: 99.0, formedAtIndex: 0, mitigatedAtIndex: nil)],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .long,
            equilibriumPrice: nil, dealingRangeHigh: nil, dealingRangeLow: nil, dealingZone: nil,
            contributions: [],
            intactSwingHighs: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 100.12, isHigh: true)],
            intactSwingLows: []
        )
        let longLv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [bar], ict: longFVGWithInnerSwing, htfICT: nil,
            atr: 1.0, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        XCTAssertLessThan(longLv.stopLoss, longLv.entryLow, "Long SL must remain strictly below entryLow")
        XCTAssertLessThan(longLv.entryHigh, longLv.tp1, "Long TP1 must remain strictly above entryHigh even with 0.50R swing inside FVG entry zone")
        XCTAssertLessThanOrEqual(longLv.tp1, longLv.tp2)

        // Control: intact swing strictly OUTSIDE entry zone (100.25 > 100.15) STILL anchors TP1 as blocking resistance
        let longFVGWithOuterSwing = ICTAnalysis(
            swings: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 100.25, isHigh: true)],
            structureBreaks: [],
            fvgs: [FairValueGap(direction: .long, top: 100.15, bottom: 99.0, formedAtIndex: 0, mitigatedAtIndex: nil)],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .long,
            equilibriumPrice: nil, dealingRangeHigh: nil, dealingRangeLow: nil, dealingZone: nil,
            contributions: [],
            intactSwingHighs: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 100.25, isHigh: true)],
            intactSwingLows: []
        )
        let longBlockedLv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [bar], ict: longFVGWithOuterSwing, htfICT: nil,
            atr: 1.0, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        XCTAssertEqual(longBlockedLv.tp1, 100.25, accuracy: 1e-9)
        XCTAssertLessThan(longBlockedLv.entryHigh, longBlockedLv.tp1)

        // (b) SHORT .structureATR + bearish FVG [99.85, 101.0] + intact swing low at 99.88 (inside entry zone!)
        let shortFVGWithInnerSwing = ICTAnalysis(
            swings: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 99.88, isHigh: false)],
            structureBreaks: [],
            fvgs: [FairValueGap(direction: .short, top: 101.0, bottom: 99.85, formedAtIndex: 0, mitigatedAtIndex: nil)],
            orderBlocks: [],
            liquiditySweeps: [],
            currentStructureBias: .short,
            equilibriumPrice: nil, dealingRangeHigh: nil, dealingRangeLow: nil, dealingZone: nil,
            contributions: [],
            intactSwingHighs: [],
            intactSwingLows: [SwingPivot(index: 1, confirmedAtIndex: 3, price: 99.88, isHigh: false)]
        )
        let shortLv = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .short, candles: [bar], ict: shortFVGWithInnerSwing, htfICT: nil,
            atr: 1.0, minimumRiskReward: 2.0, timeframe: .h1, marketClass: .stocks
        ))
        XCTAssertLessThan(shortLv.tp1, shortLv.entryLow, "Short TP1 must remain strictly below entryLow even with 0.50R swing inside FVG entry zone")
        XCTAssertLessThan(shortLv.entryHigh, shortLv.stopLoss, "Short SL must remain strictly above entryHigh")
        XCTAssertLessThanOrEqual(shortLv.tp2, shortLv.tp1)

        // (c) .fixedPercent at minimum fixedStopLossPercent = 0.05 (Long & Short): SL strictly outside entry zone!
        let emptyICT = ICTAnalysis(
            swings: [], structureBreaks: [], fvgs: [], orderBlocks: [], liquiditySweeps: [],
            currentStructureBias: .neutral, equilibriumPrice: nil, dealingRangeHigh: nil,
            dealingRangeLow: nil, dealingZone: nil, contributions: []
        )
        let fixedLong = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .long, candles: [bar], ict: emptyICT, htfICT: nil,
            atr: 1.0, minimumRiskReward: 2.0, mode: .fixedPercent,
            fixedStopLossPercent: 0.05, fixedTP1Percent: 0.10, fixedTP2Percent: 0.20
        ))
        XCTAssertLessThan(fixedLong.stopLoss, fixedLong.entryLow, "0.05% Fixed Long SL must remain strictly below entryLow")
        XCTAssertLessThan(fixedLong.entryHigh, fixedLong.tp1, "0.05% Fixed Long TP1 must remain strictly above entryHigh")

        let fixedShort = try XCTUnwrap(TradeLevelCalculator.calculate(
            direction: .short, candles: [bar], ict: emptyICT, htfICT: nil,
            atr: 1.0, minimumRiskReward: 2.0, mode: .fixedPercent,
            fixedStopLossPercent: 0.05, fixedTP1Percent: 0.10, fixedTP2Percent: 0.20
        ))
        XCTAssertLessThan(fixedShort.tp1, fixedShort.entryLow, "0.05% Fixed Short TP1 must remain strictly below entryLow")
        XCTAssertLessThan(fixedShort.entryHigh, fixedShort.stopLoss, "0.05% Fixed Short SL must remain strictly above entryHigh")
    }

    // MARK: - 20. Iteration 2: CorrelationAnalyzer 1D US Stock vs Crypto Same-Day Close Alignment

    func testCorrelationAnalyzer1DUSStockVsCryptoSameDayCloseAlignment() throws {
        var aaplDaily: [Candle] = []
        var btcDaily: [Candle] = []
        var pStock = 200.0
        var pBTC = 60_000.0
        let utcCal = MarketHolidayCalendar.utcCalendar

        var dayDate = Date(timeIntervalSince1970: utcEpoch(2026, 6, 1, 0, 0)) // Mon 2026-06-01
        var tradingDayCount = 0
        for calendarStep in 0..<95 {
            let comps = utcCal.dateComponents([.year, .month, .day, .weekday], from: dayDate)
            let weekday = comps.weekday ?? 2
            let dayStart = dayDate.timeIntervalSince1970
            // Deterministic varied returns so 1-day phase shift gives ~0 correlation while same-day gives +1.0
            let ret = sin(Double(calendarStep) * 1.37) * 0.018 + cos(Double(calendarStep) * 2.41) * 0.009
            if calendarStep > 0 {
                pBTC *= exp(ret)
            }
            btcDaily.append(Candle(
                openTimeEpochSeconds: dayStart,
                closeTimeEpochSeconds: dayStart + 86_400.0,
                open: pBTC * 0.995, high: pBTC * 1.005, low: pBTC * 0.992, close: pBTC,
                volume: 10_000, isClosed: true
            ))
            if weekday >= 2 && weekday <= 6 && tradingDayCount < 60 {
                // Match AAPL close return to the exact same trading day's BTC close!
                pStock = 200.0 * (pBTC / 60_000.0)
                aaplDaily.append(Candle(
                    openTimeEpochSeconds: dayStart + 13.5 * 3_600.0, // 09:30 EDT = 13:30 UTC
                    closeTimeEpochSeconds: dayStart + 20.0 * 3_600.0, // 16:00 EDT = 20:00 UTC
                    open: pStock * 0.996, high: pStock * 1.004, low: pStock * 0.994, close: pStock,
                    volume: 50_000, isClosed: true
                ))
                tradingDayCount += 1
            }
            dayDate = utcCal.date(byAdding: .day, value: 1, to: dayDate)!
        }

        let rho = try XCTUnwrap(CorrelationAnalyzer.rollingPearsonCorrelation(seriesA: aaplDaily, seriesB: btcDaily))
        XCTAssertGreaterThanOrEqual(rho, 0.999, "1D US stock (20:00 UTC close) vs 1D Crypto (24:00 UTC close) must align same-day and recover rho >= 0.999")
    }

    // MARK: - 21. Iteration 2: Friday Post-News Whipsaw Trap Survives Weekend to Monday (58h > 48h, 9 <= 16 Bars)

    func testFridayPostNewsWhipsawTrapSurvivesWeekendToMondayInSignalEngine() throws {
        let eurusd = try XCTUnwrap(WatchlistDefaults.descriptor(for: "EUR/USD"))
        let friCPIOpen = utcEpoch(2026, 6, 12, 14, 0) // Fri 2026-06-12 14:00 UTC (10:00 EDT)

        // 36 quiet 1H bars leading into Friday 14:00 UTC (gentle downward drift so htfBias aligns .short)
        var bars: [Candle] = []
        for idx in 0..<36 {
            let openTs = friCPIOpen - Double(36 - idx) * 3_600.0
            let basePrice = 1.1036 - Double(idx) * 0.0001
            bars.append(makeBar(
                openTime: openTs, step: 3_600,
                open: basePrice, high: basePrice + 0.0010, low: basePrice - 0.0010, close: basePrice - 0.0001,
                volume: nil
            ))
        }

        // Bar 36 [Fri 14:00, 15:00 UTC]: USD CPI release at 14:05 UTC triggers sharp upper-wick bull trap whipsaw
        let cpiRelease = friCPIOpen + 300.0
        bars.append(makeBar(
            openTime: friCPIOpen, step: 3_600,
            open: 1.1000, high: 1.1055, low: 1.0994, close: 1.0996,
            volume: nil
        ))

        // 6 Friday post-release bars: Fri 15:00-21:00 UTC (staying cleanly below trap level ~1.1015)
        for h in 1...6 {
            let openTs = friCPIOpen + Double(h) * 3_600.0
            let p = 1.0996 - Double(h) * 0.00005
            bars.append(makeBar(
                openTime: openTs, step: 3_600,
                open: p, high: p + 0.0006, low: p - 0.0008, close: p - 0.0001,
                volume: nil
            ))
        }

        let fridayPrefix = bars // Ends at Fri 21:00 UTC (6 bars after trigger)

        // FX Weekend closure: Fri 21:00 UTC -> Sun 21:00 UTC (48h gap), then 3 Sunday evening bars ending Mon 00:00 UTC
        let sunOpen = utcEpoch(2026, 6, 14, 21, 0)
        for h in 0..<3 {
            let openTs = sunOpen + Double(h) * 3_600.0
            let p = 1.0992 - Double(h) * 0.00005
            bars.append(makeBar(
                openTime: openTs, step: 3_600,
                open: p, high: p + 0.0006, low: p - 0.0008, close: p - 0.0001,
                volume: nil
            ))
        }

        let cpiEvent = EconomicEvent(
            semanticKey: "US|cpi|fri_weekend_trap",
            source: .biquote,
            countryCode: "US",
            currency: "USD",
            name: "US CPI y/y",
            canonicalIndicator: .cpi,
            importance: .high,
            timeMode: .exact,
            scheduledEpochSeconds: cpiRelease,
            actual: 3.6,
            forecast: 3.1,
            previous: 3.0
        )

        let friOut = SignalEngine.analyze(
            asset: eurusd,
            rawEntryCandles: Array(fridayPrefix.prefix(40)), // Fri 18:00 UTC (open FX session)
            rawHTFCandles: [],
            timeframe: .h1,
            calendarEvents: [cpiEvent],
            config: EngineConfig(enabledStrategies: StrategyID.allSet),
            dataProvider: "Test",
            serverNowEpochSeconds: utcEpoch(2026, 6, 12, 18, 0),
            isLiveEvaluation: false
        )
        let monNow = utcEpoch(2026, 6, 15, 0, 0) // 58h > 48h wall-clock after Fri 14:00, only 9 <= 16 closed bars!
        let monOut = SignalEngine.analyze(
            asset: eurusd,
            rawEntryCandles: bars,
            rawHTFCandles: [],
            timeframe: .h1,
            calendarEvents: [cpiEvent],
            config: EngineConfig(enabledStrategies: StrategyID.allSet),
            dataProvider: "Test",
            serverNowEpochSeconds: monNow,
            isLiveEvaluation: false
        )

        let friTrap = try XCTUnwrap(friOut.activeTraps.first(where: { $0.triggerKind == .postNewsWhipsawTrap }))
        let monTrap = try XCTUnwrap(monOut.activeTraps.first(where: { $0.triggerKind == .postNewsWhipsawTrap }),
                                    "Friday post-news whipsaw trap (9 <= 16 bars, 58h > 48h wall-clock) must survive FX weekend to Monday 00:00 UTC")
        XCTAssertEqual(monTrap.id, friTrap.id)
        XCTAssertEqual(monTrap.level, friTrap.level, accuracy: 1e-9)
    }
}
