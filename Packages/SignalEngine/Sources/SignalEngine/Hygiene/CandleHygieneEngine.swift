import Foundation

public enum SessionCalendar {
    /// DST-correct ICT / Institutional Killzones anchored to `Europe/London` and `America/New_York`:
    /// - London: `07:00..<10:00` `Europe/London` (06:00–09:00 UTC in BST, 07:00–10:00 UTC in GMT)
    /// - New York: `07:00..<10:00` `America/New_York` (11:00–14:00 UTC in EDT, 12:00–15:00 UTC in EST)
    /// - London Close: `10:00..<12:00` `America/New_York` (14:00–16:00 UTC in EDT, 15:00–17:00 UTC in EST)
    /// - Asian: `00:00..<07:00` `UTC` (evaluated after London so `06:00 UTC` during UK BST resolves to `.london`)
    public static func killzone(at epochSeconds: TimeInterval) -> KillzoneSession {
        let date = Date(timeIntervalSince1970: epochSeconds)
        let londonHour = MarketHolidayCalendar.londonCalendar.component(.hour, from: date)
        if (7..<10).contains(londonHour) {
            return .london
        }
        let nyHour = MarketHolidayCalendar.newYorkCalendar.component(.hour, from: date)
        if (7..<10).contains(nyHour) {
            return .newYork
        }
        if (10..<12).contains(nyHour) {
            return .londonClose
        }
        let utcHour = MarketHolidayCalendar.utcCalendar.component(.hour, from: date)
        if (0..<7).contains(utcHour) {
            return .asian
        }
        return .offSession
    }

    /// Market-class-aware DST-correct killzone classifier:
    /// - `.stocks`: `America/New_York` `nyOpen` (`09:30–11:30 ET`), `usLunch` (`11:30–13:30 ET`), `usRTH` (`13:30–16:00 ET`), else `.offSession`.
    /// - `.indices`: includes NY Macro KZ (`08:00–09:30 ET` -> `.newYork`), plus `nyOpen`, `usLunch`, `usRTH`.
    /// - `.forex` / `.metals`: London, NY, London Close, Asian.
    /// - `.crypto`: NY overlap, Asia open, and 8h funding windows (`00:00`, `08:00`, `16:00 UTC` ±1h).
    public static func killzone(for marketClass: MarketClass, at epochSeconds: TimeInterval) -> KillzoneSession {
        let date = Date(timeIntervalSince1970: epochSeconds)
        switch marketClass {
        case .forex, .metals:
            return killzone(at: epochSeconds)

        case .stocks:
            let nyCal = MarketHolidayCalendar.newYorkCalendar
            let hour = nyCal.component(.hour, from: date)
            let minute = nyCal.component(.minute, from: date)
            let minsOfDay = hour * 60 + minute
            if (570..<690).contains(minsOfDay) {        // 09:30..<11:30 ET
                return .nyOpen
            }
            if (690..<810).contains(minsOfDay) {        // 11:30..<13:30 ET
                return .usLunch
            }
            if (810..<960).contains(minsOfDay) {        // 13:30..<16:00 ET
                return .usRTH
            }
            return .offSession

        case .indices:
            let nyCal = MarketHolidayCalendar.newYorkCalendar
            let hour = nyCal.component(.hour, from: date)
            let minute = nyCal.component(.minute, from: date)
            let minsOfDay = hour * 60 + minute
            if (480..<570).contains(minsOfDay) {        // 08:00..<09:30 ET (NY Macro KZ for 23/5 futures/CFDs)
                return .newYork
            }
            if (570..<690).contains(minsOfDay) {        // 09:30..<11:30 ET
                return .nyOpen
            }
            if (690..<810).contains(minsOfDay) {        // 11:30..<13:30 ET
                return .usLunch
            }
            if (810..<960).contains(minsOfDay) {        // 13:30..<16:00 ET
                return .usRTH
            }
            return .offSession

        case .crypto:
            let utcCal = MarketHolidayCalendar.utcCalendar
            let utcHour = utcCal.component(.hour, from: date)
            let utcMinute = utcCal.component(.minute, from: date)
            let utcMins = utcHour * 60 + utcMinute

            // 8h perpetual funding windows: 00:00, 08:00, 16:00 UTC ±60m
            let fundingCenters = [0, 480, 960, 1_440]
            if fundingCenters.contains(where: { abs(utcMins - $0) <= 60 }) {
                return .cryptoFunding
            }
            // NY overlap (07:00..<12:00 America/New_York)
            let nyHour = MarketHolidayCalendar.newYorkCalendar.component(.hour, from: date)
            if (7..<12).contains(nyHour) {
                return .newYork
            }
            // Asia open (01:00..<05:00 UTC outside funding window)
            if (1..<5).contains(utcHour) {
                return .asian
            }
            return .offSession
        }
    }

    /// Asset-aware killzone classifier routing US cash equity ETFs (`isCashEquityETF == true`) through `.stocks`
    /// while 23/5 index futures/CFDs (`US500`, `NAS100`) include the `08:00–09:30 ET` NY Macro KZ.
    public static func killzone(for asset: AssetDescriptor, at epochSeconds: TimeInterval) -> KillzoneSession {
        let effectiveClass: MarketClass = asset.isCashEquityETF ? .stocks : asset.marketClass
        return killzone(for: effectiveClass, at: epochSeconds)
    }

    /// Evaluates the killzone for a closed candle at `closeTime - 1s` (clamped to `>= openTime`)
    /// so session-closing bars (`15:00–16:00 ET`, `09:00–10:00 London`, `11:00–12:00 NY`) are never
    /// misclassified as `.offSession` on the exclusive right interval boundary.
    public static func killzone(for marketClass: MarketClass, candle: Candle) -> KillzoneSession {
        let probe = max(candle.openTimeEpochSeconds, candle.closeTimeEpochSeconds - 1.0)
        return killzone(for: marketClass, at: probe)
    }

    /// Asset-aware closed-candle killzone classifier evaluated at `closeTime - 1s`.
    public static func killzone(for asset: AssetDescriptor, candle: Candle) -> KillzoneSession {
        let probe = max(candle.openTimeEpochSeconds, candle.closeTimeEpochSeconds - 1.0)
        return killzone(for: asset, at: probe)
    }

    /// DST- and holiday-aware session status for a market class.
    public static func sessionStatus(marketClass: MarketClass, at epochSeconds: TimeInterval) -> MarketSessionStatus {
        MarketHolidayCalendar.sessionStatus(marketClass: marketClass, isUSCashEquityETF: false, at: epochSeconds)
    }

    /// Asset-aware DST + holiday session status distinguishing 23/5 futures/CFD indices (`US500`, `NAS100`)
    /// from US cash equity ETFs (`isCashEquityETF == true`, e.g. `SPY`, `QQQ`) and single stocks.
    public static func sessionStatus(asset: AssetDescriptor, at epochSeconds: TimeInterval) -> MarketSessionStatus {
        return MarketHolidayCalendar.sessionStatus(
            marketClass: asset.marketClass,
            isUSCashEquityETF: asset.isCashEquityETF,
            at: epochSeconds
        )
    }

    /// DST- and holiday-aware open/closed check by market class.
    public static func isMarketOpen(marketClass: MarketClass, at epochSeconds: TimeInterval) -> Bool {
        sessionStatus(marketClass: marketClass, at: epochSeconds).isOpen
    }

    /// Asset-aware DST + holiday open/closed check.
    public static func isMarketOpen(asset: AssetDescriptor, at epochSeconds: TimeInterval) -> Bool {
        sessionStatus(asset: asset, at: epochSeconds).isOpen
    }

    /// Exact UTC epoch of the next open session after `epochSeconds` when `asset` is currently closed (`nil` if open or 24/7 crypto).
    public static func nextSessionOpen(for asset: AssetDescriptor, after epochSeconds: TimeInterval) -> TimeInterval? {
        MarketHolidayCalendar.nextSessionOpen(
            marketClass: asset.marketClass,
            isUSCashEquityETF: asset.isCashEquityETF,
            after: epochSeconds
        )
    }

    /// Exact UTC epoch of the next open session after `epochSeconds` by market class (`nil` if open or 24/7 crypto).
    public static func nextSessionOpen(
        for marketClass: MarketClass,
        isUSCashEquityETF: Bool = false,
        after epochSeconds: TimeInterval
    ) -> TimeInterval? {
        MarketHolidayCalendar.nextSessionOpen(
            marketClass: marketClass,
            isUSCashEquityETF: isUSCashEquityETF,
            after: epochSeconds
        )
    }
}

public enum CandleHygieneEngine {
    public static let maxAllowedClockSkewSeconds: TimeInterval = 180.0
    public static let minimumRequiredBars: Int = 35

    /// Sanitizes raw candles with strict closed-candle anti-repainting, deduplication,
    /// OTC nil-volume honesty, clock-skew guard, and session-aware staleness checks.
    public static func sanitize(
        rawCandles: [Candle],
        symbol: String,
        marketClass: MarketClass,
        timeframe: Timeframe,
        providerName: String,
        serverNowEpochSeconds: TimeInterval,
        clockSkewSeconds: TimeInterval = 0.0,
        enforceMinimumBars: Bool = true,
        asset: AssetDescriptor? = nil
    ) -> SanitizedCandleSeries {
        var droppedOpen = 0
        var droppedMalformed = 0
        var byOpenTime: [TimeInterval: Candle] = [:]
        var duplicates = 0

        for bar in rawCandles {
            guard bar.openTimeEpochSeconds.isFinite, bar.closeTimeEpochSeconds.isFinite,
                  bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                  bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                  bar.high >= max(bar.open, bar.close),
                  bar.low <= min(bar.open, bar.close),
                  bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            else {
                droppedMalformed += 1
                continue
            }

            // Strictly causal closed-candle gate: drop forming or future-closing bars.
            if !bar.isClosed || bar.closeTimeEpochSeconds > serverNowEpochSeconds {
                droppedOpen += 1
                continue
            }

            // Enforce honest nil volume on OTC feeds unconditionally (matching LiveCandleAggregator).
            let cleanVolume: Double?
            if marketClass.isOTCVolumeUnavailable {
                cleanVolume = nil
            } else if let v = bar.volume, v.isFinite {
                cleanVolume = max(v, 0.0)
            } else {
                cleanVolume = nil
            }

            let sanitized = Candle(
                openTimeEpochSeconds: bar.openTimeEpochSeconds,
                closeTimeEpochSeconds: bar.closeTimeEpochSeconds,
                open: bar.open,
                high: bar.high,
                low: bar.low,
                close: bar.close,
                volume: cleanVolume,
                isClosed: true
            )

            if byOpenTime[sanitized.openTimeEpochSeconds] != nil {
                duplicates += 1
            }
            byOpenTime[sanitized.openTimeEpochSeconds] = sanitized
        }

        let sorted = byOpenTime.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        let resolvedAsset = asset ?? WatchlistDefaults.descriptor(for: symbol)
        let isCashEquityETF = resolvedAsset?.isCashEquityETF ?? false
        let isCashEquity = isCashEquityETF || (marketClass == .stocks)

        var gapCount = 0
        let expectedStep = timeframe.seconds
        if sorted.count >= 2 {
            for idx in 1..<sorted.count {
                let delta = sorted[idx].openTimeEpochSeconds - sorted[idx - 1].openTimeEpochSeconds
                if marketClass.is24x7 && delta > expectedStep * 1.5 {
                    gapCount += 1
                } else if !marketClass.is24x7 && delta > expectedStep * 4.0 && delta < 48 * 3_600 {
                    // Exclude scheduled overnight/holiday closures from open-session gap counts
                    let openGap = MarketHolidayCalendar.openSessionElapsedSeconds(
                        marketClass: marketClass,
                        isUSCashEquityETF: isCashEquityETF,
                        from: sorted[idx - 1].closeTimeEpochSeconds,
                        to: sorted[idx].openTimeEpochSeconds
                    )
                    if openGap > expectedStep * 1.5 {
                        gapCount += 1
                    }
                }
            }
        }

        let sessionStatus: MarketSessionStatus
        if let resolvedAsset {
            sessionStatus = SessionCalendar.sessionStatus(asset: resolvedAsset, at: serverNowEpochSeconds)
        } else {
            sessionStatus = SessionCalendar.sessionStatus(marketClass: marketClass, at: serverNowEpochSeconds)
        }
        let isOpenNow = sessionStatus.isOpen
        let lastClose = sorted.last?.closeTimeEpochSeconds

        // Cumulative open-session staleness threshold (fixes dead 4H/1D US stock staleness checks)
        let openStaleThreshold: TimeInterval
        if timeframe == .d1 {
            if isCashEquity {
                // 1.5 NYSE RTH trading sessions (1.5 * 6.5h = 9.75 open hours)
                openStaleThreshold = 23_400.0 * 1.5
            } else if marketClass == .indices || marketClass == .metals {
                // 2.5 CME Globex 23h sessions
                openStaleThreshold = 82_800.0 * 2.5
            } else {
                openStaleThreshold = timeframe.seconds * 2.5
            }
        } else {
            openStaleThreshold = max(timeframe.seconds * 2.5, 3_600.0)
        }
        let hardStaleCap = max(timeframe.seconds * 2.5, 5.0 * 86_400.0)
        let isStale: Bool
        if !isOpenNow {
            isStale = false
        } else if let lastClose {
            let wallAge = serverNowEpochSeconds - lastClose
            if !wallAge.isFinite || wallAge > hardStaleCap {
                isStale = true
            } else if wallAge > openStaleThreshold {
                let openElapsed = MarketHolidayCalendar.openSessionElapsedSeconds(
                    marketClass: marketClass,
                    isUSCashEquityETF: isCashEquityETF,
                    from: lastClose,
                    to: serverNowEpochSeconds
                )
                isStale = openElapsed > openStaleThreshold
            } else {
                isStale = false
            }
        } else {
            isStale = true
        }

        var rejection: HygieneRejectionReason? = nil
        if abs(clockSkewSeconds) > maxAllowedClockSkewSeconds {
            rejection = .excessiveClockSkew
        } else if enforceMinimumBars && sorted.count < minimumRequiredBars {
            rejection = .insufficientBars
        } else if isStale {
            rejection = .staleFeedDuringOpenSession
        }

        let report = HygieneReport(
            originalCount: rawCandles.count,
            closedCount: sorted.count,
            droppedOpenBars: droppedOpen,
            droppedMalformedBars: droppedMalformed,
            duplicateBarsRemoved: duplicates,
            gapCount: gapCount,
            clockSkewSeconds: clockSkewSeconds,
            isMarketClosed: !isOpenNow,
            marketClosedReason: sessionStatus.closedReason,
            isStale: isStale,
            rejectionReason: rejection,
            lastClosedBarEpochSeconds: lastClose
        )

        return SanitizedCandleSeries(
            symbol: symbol,
            marketClass: marketClass,
            timeframe: timeframe,
            providerName: providerName,
            candles: sorted,
            report: report
        )
    }

    /// Causally resamples closed 1H candles into 4H candles:
    /// - Continuous & 23/5 markets (`.crypto`, `.forex`, `.indices`, `.metals`, `nil`): UTC-aligned 4H buckets
    ///   (`00:00, 04:00, 08:00, 12:00, 16:00, 20:00 UTC`), using `MarketHolidayCalendar.openSessionElapsedSeconds`
    ///   for `.indices`/`.metals` so scheduled 3-hour CME Globex/COMEX daily rollover buckets (`17:00–18:00 ET`)
    ///   require 3 constituent bars while normal 4-hour buckets still require all 4.
    /// - US Cash Equities / ETFs (`.stocks`) with `:30`-offset NYSE RTH bars: exact `America/New_York` RTH halves
    ///   (`09:30–13:30 ET` = 4 bars, `13:30–16:00 ET` = 3 bars incl. final 30m close; or `09:30–13:00 ET` = 4 bars
    ///   on NYSE `earlyClose1300ET` days), guaranteeing zero closed-bar repainting, zero 30m lookahead, and
    ///   preservation of Winter EST closing bars.
    public static func resample1HTo4H(
        hourlyCandles: [Candle],
        serverNowEpochSeconds: TimeInterval,
        marketClass: MarketClass? = nil,
        minimumConstituentBars: Int? = nil
    ) -> [Candle] {
        guard serverNowEpochSeconds.isFinite else { return [] }
        let bucketSeconds: TimeInterval = Timeframe.h4.seconds
        let expectedSourceStep: TimeInterval = Timeframe.h1.seconds
        let allowStockHalfHourBar = (marketClass == .stocks)

        var dedupedByOpen: [TimeInterval: Candle] = [:]
        for bar in hourlyCandles where bar.isClosed
            && bar.openTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds.isFinite
            && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            && bar.closeTimeEpochSeconds <= serverNowEpochSeconds
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
            let dur = bar.closeTimeEpochSeconds - bar.openTimeEpochSeconds
            let isValid1H = abs(dur - expectedSourceStep) <= 60.0
            let isValidStockFinalHalfHour = allowStockHalfHourBar && abs(dur - Timeframe.m30.seconds) <= 60.0
            guard isValid1H || isValidStockFinalHalfHour else { continue }
            dedupedByOpen[bar.openTimeEpochSeconds] = bar
        }

        let nyCal = MarketHolidayCalendar.newYorkCalendar
        let hasHalfHourStockBars = allowStockHalfHourBar && dedupedByOpen.values.contains { bar in
            nyCal.component(.minute, from: Date(timeIntervalSince1970: bar.openTimeEpochSeconds)) == 30
        }

        if hasHalfHourStockBars {
            struct StockHalfBucketKey: Hashable, Comparable {
                let bucketStart: TimeInterval
                let bucketClose: TimeInterval
                let expectedCount: Int

                static func < (lhs: StockHalfBucketKey, rhs: StockHalfBucketKey) -> Bool {
                    if lhs.bucketStart != rhs.bucketStart {
                        return lhs.bucketStart < rhs.bucketStart
                    }
                    return lhs.bucketClose < rhs.bucketClose
                }
            }

            var stockBuckets: [StockHalfBucketKey: [Candle]] = [:]
            for bar in dedupedByOpen.values {
                let openDate = Date(timeIntervalSince1970: bar.openTimeEpochSeconds)
                let comps = nyCal.dateComponents([.year, .month, .day, .weekday], from: openDate)
                guard let year = comps.year,
                      let month = comps.month,
                      let day = comps.day,
                      let weekday = comps.weekday,
                      weekday >= 2 && weekday <= 6
                else { continue }

                let holiday = MarketHolidayCalendar.nyseHoliday(year: year, month: month, day: day)
                if holiday?.kind == .fullClose { continue }
                let isEarlyClose = (holiday?.kind == .earlyClose1300ET)

                let dayStart = nyCal.startOfDay(for: openDate)
                guard let rthOpen = nyCal.date(bySettingHour: 9, minute: 30, second: 0, of: dayStart)?.timeIntervalSince1970,
                      let morningClose = nyCal.date(
                        bySettingHour: 13,
                        minute: isEarlyClose ? 0 : 30,
                        second: 0,
                        of: dayStart
                      )?.timeIntervalSince1970,
                      let afternoonClose = nyCal.date(bySettingHour: 16, minute: 0, second: 0, of: dayStart)?.timeIntervalSince1970
                else { continue }

                if bar.openTimeEpochSeconds >= rthOpen &&
                   bar.openTimeEpochSeconds < morningClose &&
                   bar.closeTimeEpochSeconds <= morningClose {
                    let key = StockHalfBucketKey(
                        bucketStart: rthOpen,
                        bucketClose: morningClose,
                        expectedCount: 4
                    )
                    stockBuckets[key, default: []].append(bar)
                } else if !isEarlyClose &&
                          bar.openTimeEpochSeconds >= morningClose &&
                          bar.openTimeEpochSeconds < afternoonClose &&
                          bar.closeTimeEpochSeconds <= afternoonClose {
                    let key = StockHalfBucketKey(
                        bucketStart: morningClose,
                        bucketClose: afternoonClose,
                        expectedCount: 3
                    )
                    stockBuckets[key, default: []].append(bar)
                }
            }

            var result: [Candle] = []
            for key in stockBuckets.keys.sorted() {
                guard key.bucketClose <= serverNowEpochSeconds else { continue }
                let requiredConstituents = max(1, minimumConstituentBars ?? key.expectedCount)
                guard let group = stockBuckets[key]?.sorted(by: { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }),
                      group.count >= requiredConstituents,
                      group.allSatisfy({ $0.closeTimeEpochSeconds <= key.bucketClose }),
                      let first = group.first,
                      let last = group.last
                else { continue }

                let high = group.map(\.high).max() ?? first.high
                let low = group.map(\.low).min() ?? first.low
                let volumes = group.compactMap { v -> Double? in
                    guard let vol = v.volume, vol.isFinite, vol >= 0 else { return nil }
                    return vol
                }
                let totalVolume: Double? = (volumes.count == group.count && !volumes.isEmpty) ? volumes.reduce(0, +) : nil

                result.append(
                    Candle(
                        openTimeEpochSeconds: key.bucketStart,
                        closeTimeEpochSeconds: key.bucketClose,
                        open: first.open,
                        high: high,
                        low: low,
                        close: last.close,
                        volume: totalVolume,
                        isClosed: true
                    )
                )
            }
            return result
        }

        var buckets: [TimeInterval: [Candle]] = [:]
        for bar in dedupedByOpen.values {
            let bucketStart = floor(bar.openTimeEpochSeconds / bucketSeconds) * bucketSeconds
            buckets[bucketStart, default: []].append(bar)
        }

        var result: [Candle] = []
        for bucketStart in buckets.keys.sorted() {
            let bucketClose = bucketStart + bucketSeconds
            guard let group = buckets[bucketStart]?.sorted(by: { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }),
                  let first = group.first,
                  let last = group.last
            else { continue }

            let effectiveBucketClose = max(bucketClose, last.closeTimeEpochSeconds)
            guard effectiveBucketClose <= serverNowEpochSeconds else { continue }

            let requiredConstituents: Int
            if let explicitMin = minimumConstituentBars {
                requiredConstituents = max(1, explicitMin)
            } else if let mc = marketClass, mc == .indices || mc == .metals {
                let openSec = MarketHolidayCalendar.openSessionElapsedSeconds(
                    marketClass: mc,
                    isUSCashEquityETF: false,
                    from: bucketStart,
                    to: bucketClose
                )
                if openSec >= 4.0 * expectedSourceStep - 60.0 {
                    requiredConstituents = 4
                } else if openSec >= 3.0 * expectedSourceStep - 60.0 {
                    // Scheduled 1-hour CME Globex / COMEX daily rollover (17:00-18:00 ET)
                    requiredConstituents = 3
                } else {
                    requiredConstituents = 4
                }
            } else if allowStockHalfHourBar {
                requiredConstituents = 2
            } else {
                requiredConstituents = 4
            }

            guard group.count >= requiredConstituents else { continue }

            let high = group.map(\.high).max() ?? first.high
            let low = group.map(\.low).min() ?? first.low
            let volumes = group.compactMap { v -> Double? in
                guard let vol = v.volume, vol.isFinite, vol >= 0 else { return nil }
                return vol
            }
            let totalVolume: Double? = (volumes.count == group.count && !volumes.isEmpty) ? volumes.reduce(0, +) : nil

            result.append(
                Candle(
                    openTimeEpochSeconds: bucketStart,
                    closeTimeEpochSeconds: effectiveBucketClose,
                    open: first.open,
                    high: high,
                    low: low,
                    close: last.close,
                    volume: totalVolume,
                    isClosed: true
                )
            )
        }
        return result
    }

    /// Causally resamples closed 15m candles into exact UTC-aligned 30m candles (:00 / :30 UTC boundaries).
    /// Validates 15m source bar durations, requires complete constituent buckets (2 valid 15m bars by default),
    /// drops forming buckets whose `bucketClose > serverNowEpochSeconds`, and preserves `nil` volume for OTC feeds.
    public static func resample15MTo30M(
        m15Candles: [Candle],
        serverNowEpochSeconds: TimeInterval,
        minimumConstituentBars: Int = 2
    ) -> [Candle] {
        let bucketSeconds: TimeInterval = Timeframe.m30.seconds // 1_800
        let expectedSourceStep: TimeInterval = Timeframe.m15.seconds // 900
        let requiredConstituents = max(1, minimumConstituentBars)

        var dedupedByOpen: [TimeInterval: Candle] = [:]
        for bar in m15Candles where bar.isClosed
            && bar.openTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds.isFinite
            && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            && bar.closeTimeEpochSeconds <= serverNowEpochSeconds
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
            let dur = bar.closeTimeEpochSeconds - bar.openTimeEpochSeconds
            guard abs(dur - expectedSourceStep) <= 60.0 else { continue }
            dedupedByOpen[bar.openTimeEpochSeconds] = bar
        }

        var buckets: [TimeInterval: [Candle]] = [:]
        for bar in dedupedByOpen.values {
            let bucketStart = floor(bar.openTimeEpochSeconds / bucketSeconds) * bucketSeconds
            buckets[bucketStart, default: []].append(bar)
        }

        var result: [Candle] = []
        for bucketStart in buckets.keys.sorted() {
            let bucketClose = bucketStart + bucketSeconds
            let isClosed = bucketClose <= serverNowEpochSeconds
            guard let group = buckets[bucketStart]?.sorted(by: { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }),
                  group.count >= requiredConstituents,
                  let first = group.first,
                  let last = group.last
            else { continue }

            // Require bucket close elapsed (never mark forming 30m bars as closed).
            guard isClosed else { continue }

            let high = group.map(\.high).max() ?? first.high
            let low = group.map(\.low).min() ?? first.low
            let volumes = group.compactMap { v -> Double? in
                guard let vol = v.volume, vol.isFinite, vol >= 0 else { return nil }
                return vol
            }
            let totalVolume: Double? = (volumes.count == group.count && !volumes.isEmpty) ? volumes.reduce(0, +) : nil

            result.append(
                Candle(
                    openTimeEpochSeconds: bucketStart,
                    closeTimeEpochSeconds: bucketClose,
                    open: first.open,
                    high: high,
                    low: low,
                    close: last.close,
                    volume: totalVolume,
                    isClosed: isClosed
                )
            )
        }
        return result
    }
}
