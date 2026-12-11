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
    /// - `.stocks` / `.indices`: `America/New_York` `nyOpen` (`09:30–11:30 ET`), `usLunch` (`11:30–13:30 ET`), `usRTH` (`13:30–16:00 ET`), else `.offSession`.
    /// - `.forex` / `.metals`: London, NY, London Close, Asian.
    /// - `.crypto`: NY overlap, Asia open, and 8h funding windows (`00:00`, `08:00`, `16:00 UTC` ±1h).
    public static func killzone(for marketClass: MarketClass, at epochSeconds: TimeInterval) -> KillzoneSession {
        let date = Date(timeIntervalSince1970: epochSeconds)
        switch marketClass {
        case .forex, .metals:
            return killzone(at: epochSeconds)

        case .stocks, .indices:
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

    /// DST- and holiday-aware session status for a market class.
    public static func sessionStatus(marketClass: MarketClass, at epochSeconds: TimeInterval) -> MarketSessionStatus {
        MarketHolidayCalendar.sessionStatus(marketClass: marketClass, isUSCashEquityETF: false, at: epochSeconds)
    }

    /// Asset-aware DST + holiday session status distinguishing 23/5 futures/CFD indices (`US500`, `NAS100`)
    /// from US cash equity ETFs (`SPY`, `QQQ`) and single stocks (`AAPL`, `NVDA`, `MSFT`).
    public static func sessionStatus(asset: AssetDescriptor, at epochSeconds: TimeInterval) -> MarketSessionStatus {
        let upper = asset.symbol.uppercased()
        let isETF = asset.marketClass == .indices && (upper == "SPY" || upper == "QQQ")
        return MarketHolidayCalendar.sessionStatus(
            marketClass: asset.marketClass,
            isUSCashEquityETF: isETF,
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
        var activeFormingCandle: Candle? = nil

        let tfSeconds = max(timeframe.seconds, 60.0)
        let activeBucketOpen = floor(serverNowEpochSeconds / tfSeconds) * tfSeconds
        let activeBucketClose = activeBucketOpen + tfSeconds

        for bar in rawCandles {
            guard bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                  bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                  bar.high >= max(bar.open, bar.close),
                  bar.low <= min(bar.open, bar.close),
                  bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            else {
                droppedMalformed += 1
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

            // Strictly causal closed-candle gate: open/forming bars NEVER enter `candles`.
            // Preserve the latest valid open bar for the active UTC bucket separately in `formingCandle`.
            if !bar.isClosed || bar.closeTimeEpochSeconds > serverNowEpochSeconds {
                droppedOpen += 1
                let belongsToActiveBucket =
                    bar.openTimeEpochSeconds <= serverNowEpochSeconds &&
                    serverNowEpochSeconds < bar.closeTimeEpochSeconds &&
                    abs(bar.openTimeEpochSeconds - activeBucketOpen) <= 1.0 &&
                    abs(bar.closeTimeEpochSeconds - activeBucketClose) <= 1.0
                if belongsToActiveBucket {
                    activeFormingCandle = Candle(
                        openTimeEpochSeconds: activeBucketOpen,
                        closeTimeEpochSeconds: activeBucketClose,
                        open: bar.open,
                        high: bar.high,
                        low: bar.low,
                        close: bar.close,
                        volume: cleanVolume,
                        isClosed: false
                    )
                }
                continue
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

        var gapCount = 0
        let expectedStep = timeframe.seconds
        if sorted.count >= 2 {
            for idx in 1..<sorted.count {
                let delta = sorted[idx].openTimeEpochSeconds - sorted[idx - 1].openTimeEpochSeconds
                if marketClass.is24x7 && delta > expectedStep * 1.5 {
                    gapCount += 1
                } else if !marketClass.is24x7 && delta > expectedStep * 4.0 && delta < 48 * 3_600 {
                    gapCount += 1
                }
            }
        }

        let resolvedAsset = asset ?? WatchlistDefaults.descriptor(for: symbol)
        let sessionStatus: MarketSessionStatus
        if let resolvedAsset {
            sessionStatus = SessionCalendar.sessionStatus(asset: resolvedAsset, at: serverNowEpochSeconds)
        } else {
            sessionStatus = SessionCalendar.sessionStatus(marketClass: marketClass, at: serverNowEpochSeconds)
        }
        let isOpenNow = sessionStatus.isOpen
        let lastClose = sorted.last?.closeTimeEpochSeconds
        let staleThreshold: TimeInterval = timeframe.isScalpingTimeframe
            ? max(timeframe.seconds * 2.0, 150.0)
            : max(timeframe.seconds * 2.5, 3_600.0)
        let age = lastClose.map { serverNowEpochSeconds - $0 } ?? .infinity
        let wasOpenAtThresholdStart: Bool = {
            let probeEpoch = serverNowEpochSeconds - staleThreshold
            if let resolvedAsset {
                return SessionCalendar.isMarketOpen(asset: resolvedAsset, at: probeEpoch)
            }
            return SessionCalendar.isMarketOpen(marketClass: marketClass, at: probeEpoch)
        }()
        let hardStaleCap = max(staleThreshold, 5.0 * 86_400.0)
        let isStale = isOpenNow && ((wasOpenAtThresholdStart && age > staleThreshold) || age > hardStaleCap)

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
            report: report,
            formingCandle: activeFormingCandle
        )
    }

    /// Causally resamples closed 1H candles into UTC-aligned 4H candles (00:00, 04:00, 08:00, 12:00, 16:00, 20:00 UTC).
    /// Drops any incomplete 4H bucket whose closeTime exceeds `serverNowEpochSeconds`.
    public static func resample1HTo4H(
        hourlyCandles: [Candle],
        serverNowEpochSeconds: TimeInterval
    ) -> [Candle] {
        let bucketSeconds: TimeInterval = Timeframe.h4.seconds
        var dedupedByOpen: [TimeInterval: Candle] = [:]
        for bar in hourlyCandles where bar.isClosed
            && bar.openTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds.isFinite
            && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            && bar.closeTimeEpochSeconds <= serverNowEpochSeconds
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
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
            guard bucketClose <= serverNowEpochSeconds else { continue }
            guard let group = buckets[bucketStart]?.sorted(by: { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }),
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
                    openTimeEpochSeconds: bucketStart,
                    closeTimeEpochSeconds: bucketClose,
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
    /// Drops any incomplete forming bucket whose `bucketClose > serverNowEpochSeconds` so forming bars
    /// are never falsely marked closed. Preserves `nil` volume for OTC feeds when constituent bars lack volume.
    public static func resample15MTo30M(
        m15Candles: [Candle],
        serverNowEpochSeconds: TimeInterval
    ) -> [Candle] {
        let bucketSeconds: TimeInterval = Timeframe.m30.seconds // 1_800
        var dedupedByOpen: [TimeInterval: Candle] = [:]
        for bar in m15Candles where bar.isClosed
            && bar.openTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds.isFinite
            && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            && bar.closeTimeEpochSeconds <= serverNowEpochSeconds
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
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

    /// Causally aggregates closed 1m candles into exact UTC-aligned 3m candles (`:00, :03, :06, ...`).
    /// Enforces strict constituent-bar completeness (all 3 constituent 1m bars present) and drops any
    /// incomplete or forming bucket whose `bucketClose > serverNowEpochSeconds`.
    /// Preserves `nil` volume for OTC feeds when constituent bars lack volume.
    public static func resample1MTo3M(
        m1Candles: [Candle],
        serverNowEpochSeconds: TimeInterval
    ) -> [Candle] {
        resample1MStrict(
            m1Candles: m1Candles,
            expectedConstituentCount: 3,
            bucketSeconds: Timeframe.m3.seconds,
            serverNowEpochSeconds: serverNowEpochSeconds
        )
    }

    /// Causally aggregates closed 1m candles into exact UTC-aligned 5m candles (`:00, :05, :10, ...`).
    /// Enforces strict constituent-bar completeness (all 5 constituent 1m bars present) and drops any
    /// incomplete or forming bucket whose `bucketClose > serverNowEpochSeconds`.
    /// Preserves `nil` volume for OTC feeds when constituent bars lack volume.
    public static func resample1MTo5M(
        m1Candles: [Candle],
        serverNowEpochSeconds: TimeInterval
    ) -> [Candle] {
        resample1MStrict(
            m1Candles: m1Candles,
            expectedConstituentCount: 5,
            bucketSeconds: Timeframe.m5.seconds,
            serverNowEpochSeconds: serverNowEpochSeconds
        )
    }

    /// Derives a valid native forming candle for the active `3m` or `5m` UTC bucket from contiguous
    /// closed `1m` bars starting at `bucketStart` plus an optional active `1m` forming bar.
    /// Returns `nil` if the bucket's opening `1m` bar (`bucketStart`) is missing (zero mid-bucket fabrication).
    public static func resampleActiveFormingBucket(
        m1Candles: [Candle],
        formingM1Candle: Candle? = nil,
        targetTimeframe: Timeframe,
        marketClass: MarketClass,
        serverNowEpochSeconds: TimeInterval
    ) -> Candle? {
        guard targetTimeframe == .m3 || targetTimeframe == .m5 else { return nil }
        let bucketSeconds = targetTimeframe.seconds
        let bucketStart = floor(serverNowEpochSeconds / bucketSeconds) * bucketSeconds
        let bucketClose = bucketStart + bucketSeconds
        guard bucketStart <= serverNowEpochSeconds, serverNowEpochSeconds < bucketClose else { return nil }

        var byMinute: [Int: Candle] = [:]
        let expectedSlots = Int((bucketSeconds / 60.0).rounded())

        for bar in m1Candles where bar.isClosed
            && bar.openTimeEpochSeconds >= bucketStart - 1.0
            && bar.closeTimeEpochSeconds <= min(serverNowEpochSeconds, bucketClose) + 1.0
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
            let slot = Int(((bar.openTimeEpochSeconds - bucketStart) / 60.0).rounded())
            if slot >= 0 && slot < expectedSlots {
                byMinute[slot] = bar
            }
        }

        if let f = formingM1Candle,
           f.open.isFinite && f.high.isFinite && f.low.isFinite && f.close.isFinite,
           f.open > 0 && f.high > 0 && f.low > 0 && f.close > 0,
           f.high >= max(f.open, f.close) && f.low <= min(f.open, f.close),
           f.openTimeEpochSeconds >= bucketStart - 1.0 && f.openTimeEpochSeconds < bucketClose {
            let slot = Int(((f.openTimeEpochSeconds - bucketStart) / 60.0).rounded())
            if slot >= 0 && slot < expectedSlots, byMinute[slot] == nil {
                byMinute[slot] = f
            }
        }

        // Must have contiguous bars starting from slot 0 (bucketStart) so `open` is genuine
        guard let first = byMinute[0] else { return nil }
        let orderedSlots = byMinute.keys.sorted()
        guard let maxSlot = orderedSlots.last else { return nil }
        for s in 0...maxSlot {
            guard byMinute[s] != nil else { return nil }
        }

        let ordered = (0...maxSlot).compactMap { byMinute[$0] }
        guard let last = ordered.last else { return nil }
        let high = ordered.map(\.high).max() ?? first.high
        let low = ordered.map(\.low).min() ?? first.low
        let totalVolume: Double?
        if marketClass.isOTCVolumeUnavailable {
            totalVolume = nil
        } else {
            let vols = ordered.compactMap { v -> Double? in
                guard let vol = v.volume, vol.isFinite, vol >= 0 else { return nil }
                return vol
            }
            totalVolume = (vols.count == ordered.count && !vols.isEmpty) ? vols.reduce(0, +) : nil
        }

        return Candle(
            openTimeEpochSeconds: bucketStart,
            closeTimeEpochSeconds: bucketClose,
            open: first.open,
            high: high,
            low: low,
            close: last.close,
            volume: totalVolume,
            isClosed: false
        )
    }

    /// Enriches a native `formingCandle`'s `high / low / close` with a live tick ONLY when the
    /// forming candle already belongs to the active UTC bucket (`openTime <= serverNow < closeTime`).
    /// Never stitches or fabricates a mid-bar candle from raw ticks.
    public static func enrichFormingCandle(
        _ formingCandle: Candle?,
        withQuotePrice price: Double,
        quoteEpochSeconds: TimeInterval,
        timeframe: Timeframe,
        serverNowEpochSeconds: TimeInterval
    ) -> Candle? {
        guard let bar = formingCandle,
              price.isFinite, price > 0,
              quoteEpochSeconds.isFinite, serverNowEpochSeconds.isFinite
        else { return nil }

        let tfSeconds = max(timeframe.seconds, 60.0)
        let activeBucketOpen = floor(serverNowEpochSeconds / tfSeconds) * tfSeconds
        let activeBucketClose = activeBucketOpen + tfSeconds

        guard abs(bar.openTimeEpochSeconds - activeBucketOpen) <= 1.0,
              abs(bar.closeTimeEpochSeconds - activeBucketClose) <= 1.0,
              quoteEpochSeconds >= activeBucketOpen - 1.0,
              quoteEpochSeconds < activeBucketClose + 1.0
        else { return nil }

        return Candle(
            openTimeEpochSeconds: bar.openTimeEpochSeconds,
            closeTimeEpochSeconds: bar.closeTimeEpochSeconds,
            open: bar.open,
            high: max(bar.high, price),
            low: min(bar.low, price),
            close: price,
            volume: bar.volume,
            isClosed: false
        )
    }

    /// Computes causal intrabar HTF directional progress in `[-1.0, +1.0]` strictly from closed
    /// LTF bars inside the active HTF UTC bucket (`htfBucketStart <= bar.openTime` and `bar.closeTime <= serverNow`).
    public static func computeIntrabarHTFProgress(
        closedLTFCandles: [Candle],
        htfTimeframe: Timeframe,
        serverNowEpochSeconds: TimeInterval
    ) -> Double {
        NextCandleFeatureExtractor.computeCausalIntrabarHTFProgress(
            closedLTFCandles: closedLTFCandles,
            htfTimeframe: htfTimeframe,
            serverNowEpochSeconds: serverNowEpochSeconds
        )
    }

    private static func resample1MStrict(
        m1Candles: [Candle],
        expectedConstituentCount: Int,
        bucketSeconds: TimeInterval,
        serverNowEpochSeconds: TimeInterval
    ) -> [Candle] {
        var dedupedByOpen: [TimeInterval: Candle] = [:]
        for bar in m1Candles where bar.isClosed
            && bar.openTimeEpochSeconds.isFinite && bar.closeTimeEpochSeconds.isFinite
            && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
            && bar.closeTimeEpochSeconds <= serverNowEpochSeconds
            && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
            && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
            && bar.high >= max(bar.open, bar.close) && bar.low <= min(bar.open, bar.close) {
            let alignedOpen = (bar.openTimeEpochSeconds / 60.0).rounded() * 60.0
            if abs(bar.openTimeEpochSeconds - alignedOpen) <= 1.0 {
                dedupedByOpen[alignedOpen] = bar
            }
        }

        var buckets: [TimeInterval: [Int: Candle]] = [:]
        for (alignedOpen, bar) in dedupedByOpen {
            let bucketStart = floor(alignedOpen / bucketSeconds) * bucketSeconds
            let slot = Int(((alignedOpen - bucketStart) / 60.0).rounded())
            if slot >= 0 && slot < expectedConstituentCount {
                buckets[bucketStart, default: [:]][slot] = bar
            }
        }

        var result: [Candle] = []
        result.reserveCapacity(buckets.count)
        for bucketStart in buckets.keys.sorted() {
            let bucketClose = bucketStart + bucketSeconds
            guard bucketClose <= serverNowEpochSeconds else { continue }
            guard let slotMap = buckets[bucketStart],
                  slotMap.count == expectedConstituentCount
            else { continue }

            // Strict constituent completeness: every 1m slot 0 ..< expectedConstituentCount must exist
            var group: [Candle] = []
            group.reserveCapacity(expectedConstituentCount)
            var isComplete = true
            for slot in 0..<expectedConstituentCount {
                if let b = slotMap[slot] {
                    group.append(b)
                } else {
                    isComplete = false
                    break
                }
            }
            guard isComplete, let first = group.first, let last = group.last else { continue }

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
                    isClosed: true
                )
            )
        }
        return result
    }
}
