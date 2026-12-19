import Foundation

/// Institutional liquidity pool category detected strictly causally from completed sessions
/// and unbroken equal-swing clusters.
public enum LiquidityPoolKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case pdh
    case pdl
    case asiaHigh
    case asiaLow
    case londonHigh
    case londonLow
    case equalHighs
    case equalLows

    /// `true` for buy-side resting liquidity above highs (`PDH`, `Asia H`, `London H`, `EQH`);
    /// `false` for sell-side resting liquidity below lows (`PDL`, `Asia L`, `London L`, `EQL`).
    public var isBuySide: Bool {
        switch self {
        case .pdh, .asiaHigh, .londonHigh, .equalHighs:
            return true
        case .pdl, .asiaLow, .londonLow, .equalLows:
            return false
        }
    }

    public var shortLabel: String {
        switch self {
        case .pdh: return "PDH"
        case .pdl: return "PDL"
        case .asiaHigh: return "Asia H"
        case .asiaLow: return "Asia L"
        case .londonHigh: return "London H"
        case .londonLow: return "London L"
        case .equalHighs: return "EQH"
        case .equalLows: return "EQL"
        }
    }

    public var displayName: String {
        switch self {
        case .pdh: return "Previous Day High"
        case .pdl: return "Previous Day Low"
        case .asiaHigh: return "Asia Session High"
        case .asiaLow: return "Asia Session Low"
        case .londonHigh: return "London Session High"
        case .londonLow: return "London Session Low"
        case .equalHighs: return "Equal Highs (BSL)"
        case .equalLows: return "Equal Lows (SSL)"
        }
    }
}

/// Strictly causal resting institutional liquidity pool level anchored to a completed prior day,
/// completed Asia/London session, or equal-swing (`EQH`/`EQL`) cluster.
public struct LiquidityPoolLevel: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let kind: LiquidityPoolKind
    public let price: Double
    public let bandLow: Double
    public let bandHigh: Double
    public let formedAtBarIndex: Int
    public let formedAtEpochSeconds: TimeInterval
    public let touchCount: Int
    public let isSwept: Bool
    public let sweptAtBarIndex: Int?

    public var isIntact: Bool { !isSwept }

    /// Overlay direction aligned with `ConfluenceScorer` BSL/SSL conventions:
    /// buy-side resistance pools (`PDH`, `Asia H`, `London H`, `EQH`) -> `.short`,
    /// sell-side support pools (`PDL`, `Asia L`, `London L`, `EQL`) -> `.long`.
    public var direction: TradeDirection {
        kind.isBuySide ? .short : .long
    }

    public init(
        id: String,
        kind: LiquidityPoolKind,
        price: Double,
        bandLow: Double,
        bandHigh: Double,
        formedAtBarIndex: Int,
        formedAtEpochSeconds: TimeInterval,
        touchCount: Int = 1,
        isSwept: Bool = false,
        sweptAtBarIndex: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.price = price
        self.bandLow = min(bandLow, bandHigh)
        self.bandHigh = max(bandLow, bandHigh)
        self.formedAtBarIndex = formedAtBarIndex
        self.formedAtEpochSeconds = formedAtEpochSeconds
        self.touchCount = max(1, touchCount)
        self.isSwept = isSwept
        self.sweptAtBarIndex = sweptAtBarIndex
    }
}

/// Pure-Swift strictly causal, prefix-invariant institutional liquidity pool detector
/// (`PDH`/`PDL`, completed Asia/London session H/L, and `EQH`/`EQL` intact swing clusters).
public enum CausalLiquidityPoolDetector {
    /// Detects resting and recently swept institutional liquidity pools strictly over `candles[0...lastIdx]`.
    /// Zero lookahead: prior days and Asia/London sessions are emitted ONLY once completed by `lastBar.closeTimeEpochSeconds`.
    public static func detect(
        candles: [Candle],
        upTo endIndex: Int? = nil,
        intactSwingHighs: [SwingPivot],
        intactSwingLows: [SwingPivot],
        atr: Double,
        marketClass: MarketClass? = nil,
        equalToleranceATRMultiple: Double = 0.15
    ) -> [LiquidityPoolLevel] {
        guard !candles.isEmpty else { return [] }
        let lastIdx = max(0, min(endIndex ?? (candles.count - 1), candles.count - 1))
        let lastBar = candles[lastIdx]
        guard lastBar.close.isFinite, lastBar.close > 0,
              lastBar.openTimeEpochSeconds.isFinite,
              lastBar.closeTimeEpochSeconds.isFinite
        else { return [] }

        let lastCloseEpoch = lastBar.closeTimeEpochSeconds
        let validATR = (atr.isFinite && atr > 0) ? atr : lastBar.rangeSize
        let safeATR = max(validATR, lastBar.close * 0.0005, Double.leastNormalMagnitude)
        let bandHalf = max(safeATR * 0.04, lastBar.close * 0.0001)
        let tolMult = (equalToleranceATRMultiple.isFinite && equalToleranceATRMultiple > 0)
            ? equalToleranceATRMultiple
            : 0.15
        let eqTolerance = max(safeATR * tolMult, lastBar.close * 1e-5)

        func makeBand(around price: Double) -> (low: Double, high: Double) {
            let lo = max(price - bandHalf, price * 0.9999, Double.leastNormalMagnitude)
            let hi = max(lo, price + bandHalf)
            return (lo, hi)
        }

        func firstSweepIndex(
            price: Double,
            isBuySide: Bool,
            fromBar startIdx: Int
        ) -> Int? {
            guard startIdx <= lastIdx else { return nil }
            for j in startIdx...lastIdx {
                let c = candles[j]
                if isBuySide {
                    if c.high.isFinite && c.high > price { return j }
                } else {
                    if c.low.isFinite && c.low < price { return j }
                }
            }
            return nil
        }

        func dayKey(for epochSeconds: TimeInterval, calendar: Calendar) -> Int {
            let comps = calendar.dateComponents([.year, .month, .day], from: Date(timeIntervalSince1970: epochSeconds))
            return (comps.year ?? 0) * 10_000 + (comps.month ?? 0) * 100 + (comps.day ?? 0)
        }

        var pools: [LiquidityPoolLevel] = []

        // 1. Previous Day High / Low (PDH / PDL) — strictly from the most recent completed prior day (< currentDayKey)
        let dayCalendar: Calendar = (marketClass == nil || marketClass == .crypto)
            ? MarketHolidayCalendar.utcCalendar
            : MarketHolidayCalendar.newYorkCalendar
        let lastProbeEpoch = max(lastBar.openTimeEpochSeconds, lastBar.closeTimeEpochSeconds - 1.0)
        let currentDayKey = dayKey(for: lastProbeEpoch, calendar: dayCalendar)

        var barsByDay: [Int: [(idx: Int, bar: Candle)]] = [:]
        for i in 0...lastIdx {
            let bar = candles[i]
            guard bar.openTimeEpochSeconds.isFinite, bar.closeTimeEpochSeconds.isFinite,
                  bar.high.isFinite, bar.low.isFinite, bar.high > 0, bar.low > 0
            else { continue }
            let probe = max(bar.openTimeEpochSeconds, bar.closeTimeEpochSeconds - 1.0)
            let key = dayKey(for: probe, calendar: dayCalendar)
            if key < currentDayKey {
                barsByDay[key, default: []].append((i, bar))
            }
        }

        if let priorDayKey = barsByDay.keys.max(),
           let priorBars = barsByDay[priorDayKey],
           !priorBars.isEmpty,
           let lastPriorIdx = priorBars.last?.idx {
            if let pdhEntry = priorBars.max(by: { lhs, rhs in
                if lhs.bar.high != rhs.bar.high { return lhs.bar.high < rhs.bar.high }
                return lhs.idx > rhs.idx
            }) {
                let sweptIdx = firstSweepIndex(price: pdhEntry.bar.high, isBuySide: true, fromBar: lastPriorIdx + 1)
                let band = makeBand(around: pdhEntry.bar.high)
                pools.append(LiquidityPoolLevel(
                    id: "liq-pdh-\(priorDayKey)",
                    kind: .pdh,
                    price: pdhEntry.bar.high,
                    bandLow: band.low,
                    bandHigh: band.high,
                    formedAtBarIndex: pdhEntry.idx,
                    formedAtEpochSeconds: pdhEntry.bar.openTimeEpochSeconds,
                    touchCount: 1,
                    isSwept: sweptIdx != nil,
                    sweptAtBarIndex: sweptIdx
                ))
            }
            if let pdlEntry = priorBars.min(by: { lhs, rhs in
                if lhs.bar.low != rhs.bar.low { return lhs.bar.low < rhs.bar.low }
                return lhs.idx < rhs.idx
            }) {
                let sweptIdx = firstSweepIndex(price: pdlEntry.bar.low, isBuySide: false, fromBar: lastPriorIdx + 1)
                let band = makeBand(around: pdlEntry.bar.low)
                pools.append(LiquidityPoolLevel(
                    id: "liq-pdl-\(priorDayKey)",
                    kind: .pdl,
                    price: pdlEntry.bar.low,
                    bandLow: band.low,
                    bandHigh: band.high,
                    formedAtBarIndex: pdlEntry.idx,
                    formedAtEpochSeconds: pdlEntry.bar.openTimeEpochSeconds,
                    touchCount: 1,
                    isSwept: sweptIdx != nil,
                    sweptAtBarIndex: sweptIdx
                ))
            }
        }

        // 2. Completed Intraday Sessions: Asia (00:00..<07:00 UTC) & London (07:00..<10:00 Europe/London DST-safe)
        let barDuration = max(0.0, lastBar.closeTimeEpochSeconds - lastBar.openTimeEpochSeconds)
        let isIntradaySeries = barDuration > 0.0 && barDuration < 12.0 * 3_600.0
        if isIntradaySeries {
            let utcCal = MarketHolidayCalendar.utcCalendar
            let londonCal = MarketHolidayCalendar.londonCalendar

            var asiaSessions: [Int: (sessionEnd: TimeInterval, bars: [(idx: Int, bar: Candle)])] = [:]
            var londonSessions: [Int: (sessionEnd: TimeInterval, bars: [(idx: Int, bar: Candle)])] = [:]

            for i in 0...lastIdx {
                let bar = candles[i]
                guard bar.openTimeEpochSeconds.isFinite, bar.closeTimeEpochSeconds.isFinite,
                      bar.high.isFinite, bar.low.isFinite, bar.high > 0, bar.low > 0
                else { continue }
                let openDate = Date(timeIntervalSince1970: bar.openTimeEpochSeconds)

                // Asia: 00:00..<07:00 UTC
                let utcHour = utcCal.component(.hour, from: openDate)
                if (0..<7).contains(utcHour) {
                    let dayStart = utcCal.startOfDay(for: openDate)
                    let sessionEnd = dayStart.timeIntervalSince1970 + 7.0 * 3_600.0
                    if lastCloseEpoch >= sessionEnd {
                        let key = dayKey(for: bar.openTimeEpochSeconds, calendar: utcCal)
                        var entry = asiaSessions[key] ?? (sessionEnd, [])
                        entry.bars.append((i, bar))
                        asiaSessions[key] = entry
                    }
                }

                // London: 07:00..<10:00 Europe/London (DST-aware GMT/BST)
                let londonHour = londonCal.component(.hour, from: openDate)
                if (7..<10).contains(londonHour) {
                    let dayStart = londonCal.startOfDay(for: openDate)
                    let sessionEnd = londonCal.date(bySettingHour: 10, minute: 0, second: 0, of: dayStart)?.timeIntervalSince1970
                        ?? (dayStart.timeIntervalSince1970 + 10.0 * 3_600.0)
                    if lastCloseEpoch >= sessionEnd {
                        let key = dayKey(for: bar.openTimeEpochSeconds, calendar: londonCal)
                        var entry = londonSessions[key] ?? (sessionEnd, [])
                        entry.bars.append((i, bar))
                        londonSessions[key] = entry
                    }
                }
            }

            func firstSweepAfterSessionEnd(price: Double, isBuySide: Bool, sessionEnd: TimeInterval, fallbackStartIdx: Int) -> Int? {
                guard fallbackStartIdx <= lastIdx else { return nil }
                for j in fallbackStartIdx...lastIdx {
                    let c = candles[j]
                    guard c.openTimeEpochSeconds >= sessionEnd - 1.0 else { continue }
                    if isBuySide {
                        if c.high.isFinite && c.high > price { return j }
                    } else {
                        if c.low.isFinite && c.low < price { return j }
                    }
                }
                return nil
            }

            if let latestAsiaKey = asiaSessions.keys.max(),
               let asia = asiaSessions[latestAsiaKey],
               let lastAsiaIdx = asia.bars.last?.idx {
                if let hi = asia.bars.max(by: { lhs, rhs in
                    if lhs.bar.high != rhs.bar.high { return lhs.bar.high < rhs.bar.high }
                    return lhs.idx > rhs.idx
                }) {
                    let sweptIdx = firstSweepAfterSessionEnd(
                        price: hi.bar.high, isBuySide: true, sessionEnd: asia.sessionEnd, fallbackStartIdx: lastAsiaIdx + 1
                    )
                    let band = makeBand(around: hi.bar.high)
                    pools.append(LiquidityPoolLevel(
                        id: "liq-asia-h-\(latestAsiaKey)",
                        kind: .asiaHigh,
                        price: hi.bar.high,
                        bandLow: band.low,
                        bandHigh: band.high,
                        formedAtBarIndex: hi.idx,
                        formedAtEpochSeconds: hi.bar.openTimeEpochSeconds,
                        touchCount: 1,
                        isSwept: sweptIdx != nil,
                        sweptAtBarIndex: sweptIdx
                    ))
                }
                if let lo = asia.bars.min(by: { lhs, rhs in
                    if lhs.bar.low != rhs.bar.low { return lhs.bar.low < rhs.bar.low }
                    return lhs.idx < rhs.idx
                }) {
                    let sweptIdx = firstSweepAfterSessionEnd(
                        price: lo.bar.low, isBuySide: false, sessionEnd: asia.sessionEnd, fallbackStartIdx: lastAsiaIdx + 1
                    )
                    let band = makeBand(around: lo.bar.low)
                    pools.append(LiquidityPoolLevel(
                        id: "liq-asia-l-\(latestAsiaKey)",
                        kind: .asiaLow,
                        price: lo.bar.low,
                        bandLow: band.low,
                        bandHigh: band.high,
                        formedAtBarIndex: lo.idx,
                        formedAtEpochSeconds: lo.bar.openTimeEpochSeconds,
                        touchCount: 1,
                        isSwept: sweptIdx != nil,
                        sweptAtBarIndex: sweptIdx
                    ))
                }
            }

            if let latestLondonKey = londonSessions.keys.max(),
               let london = londonSessions[latestLondonKey],
               let lastLondonIdx = london.bars.last?.idx {
                if let hi = london.bars.max(by: { lhs, rhs in
                    if lhs.bar.high != rhs.bar.high { return lhs.bar.high < rhs.bar.high }
                    return lhs.idx > rhs.idx
                }) {
                    let sweptIdx = firstSweepAfterSessionEnd(
                        price: hi.bar.high, isBuySide: true, sessionEnd: london.sessionEnd, fallbackStartIdx: lastLondonIdx + 1
                    )
                    let band = makeBand(around: hi.bar.high)
                    pools.append(LiquidityPoolLevel(
                        id: "liq-london-h-\(latestLondonKey)",
                        kind: .londonHigh,
                        price: hi.bar.high,
                        bandLow: band.low,
                        bandHigh: band.high,
                        formedAtBarIndex: hi.idx,
                        formedAtEpochSeconds: hi.bar.openTimeEpochSeconds,
                        touchCount: 1,
                        isSwept: sweptIdx != nil,
                        sweptAtBarIndex: sweptIdx
                    ))
                }
                if let lo = london.bars.min(by: { lhs, rhs in
                    if lhs.bar.low != rhs.bar.low { return lhs.bar.low < rhs.bar.low }
                    return lhs.idx < rhs.idx
                }) {
                    let sweptIdx = firstSweepAfterSessionEnd(
                        price: lo.bar.low, isBuySide: false, sessionEnd: london.sessionEnd, fallbackStartIdx: lastLondonIdx + 1
                    )
                    let band = makeBand(around: lo.bar.low)
                    pools.append(LiquidityPoolLevel(
                        id: "liq-london-l-\(latestLondonKey)",
                        kind: .londonLow,
                        price: lo.bar.low,
                        bandLow: band.low,
                        bandHigh: band.high,
                        formedAtBarIndex: lo.idx,
                        formedAtEpochSeconds: lo.bar.openTimeEpochSeconds,
                        touchCount: 1,
                        isSwept: sweptIdx != nil,
                        sweptAtBarIndex: sweptIdx
                    ))
                }
            }
        }

        // 3. Equal Highs (EQH) & Equal Lows (EQL) — >= 2 confirmed intact swings separated by >= 2 bars within eqTolerance
        func detectEqualClusters(pivots: [SwingPivot], isBuySide: Bool) -> [LiquidityPoolLevel] {
            let eligible = pivots
                .filter { $0.isHigh == isBuySide && $0.confirmedAtIndex <= lastIdx && $0.index >= 0 && $0.index <= lastIdx && $0.price.isFinite && $0.price > 0 }
                .sorted { $0.index < $1.index }
            guard eligible.count >= 2 else { return [] }

            var used = Set<Int>()
            var clusters: [LiquidityPoolLevel] = []

            for i in 0..<eligible.count {
                let anchor = eligible[i]
                guard !used.contains(anchor.index) else { continue }

                var group: [SwingPivot] = [anchor]
                var minP = anchor.price
                var maxP = anchor.price

                for j in (i + 1)..<eligible.count {
                    let candidate = eligible[j]
                    guard !used.contains(candidate.index) else { continue }
                    guard candidate.index - group.last!.index >= 2 else { continue }
                    let nextMin = min(minP, candidate.price)
                    let nextMax = max(maxP, candidate.price)
                    if (nextMax - nextMin) <= eqTolerance {
                        group.append(candidate)
                        minP = nextMin
                        maxP = nextMax
                    }
                }

                guard group.count >= 2, let firstPivot = group.first, let latestPivot = group.last else { continue }
                for p in group { used.insert(p.index) }

                let meanPrice = group.reduce(0.0) { $0 + $1.price } / Double(group.count)
                let sweepThreshold = isBuySide ? maxP : minP
                let sweptIdx = firstSweepIndex(
                    price: sweepThreshold,
                    isBuySide: isBuySide,
                    fromBar: latestPivot.confirmedAtIndex + 1
                )
                let band = makeBand(around: meanPrice)
                let kind: LiquidityPoolKind = isBuySide ? .equalHighs : .equalLows
                let prefix = isBuySide ? "eqh" : "eql"
                clusters.append(LiquidityPoolLevel(
                    id: "liq-\(prefix)-\(firstPivot.index)-\(latestPivot.index)",
                    kind: kind,
                    price: meanPrice,
                    bandLow: min(minP, band.low),
                    bandHigh: max(maxP, band.high),
                    formedAtBarIndex: latestPivot.index,
                    formedAtEpochSeconds: candles[latestPivot.index].openTimeEpochSeconds,
                    touchCount: group.count,
                    isSwept: sweptIdx != nil,
                    sweptAtBarIndex: sweptIdx
                ))
            }

            return clusters
        }

        pools.append(contentsOf: detectEqualClusters(pivots: intactSwingHighs, isBuySide: true))
        pools.append(contentsOf: detectEqualClusters(pivots: intactSwingLows, isBuySide: false))

        return pools.sorted { lhs, rhs in
            if lhs.formedAtBarIndex != rhs.formedAtBarIndex {
                return lhs.formedAtBarIndex < rhs.formedAtBarIndex
            }
            if lhs.kind.rawValue != rhs.kind.rawValue {
                return lhs.kind.rawValue < rhs.kind.rawValue
            }
            return lhs.id < rhs.id
        }
    }
}
