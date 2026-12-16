import Foundation

// MARK: - Chart Strategy Highlight & Evidence Models

public struct StrategyChipItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let strategyID: StrategyID?
    public let shortTitle: String
    public let fullTitle: String
    public let direction: TradeDirection

    public init(
        id: String,
        strategyID: StrategyID?,
        shortTitle: String,
        fullTitle: String,
        direction: TradeDirection
    ) {
        self.id = id
        self.strategyID = strategyID
        self.shortTitle = shortTitle
        self.fullTitle = fullTitle
        self.direction = direction
    }
}

public struct StrategyCandleEvidence: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let barEpochSeconds: TimeInterval
    public let open: Double
    public let high: Double
    public let low: Double
    public let close: Double
    public let highlightPrice: Double
    public let badgeNumber: Int
    public let role: String

    public init(
        id: String,
        barEpochSeconds: TimeInterval,
        open: Double,
        high: Double,
        low: Double,
        close: Double,
        highlightPrice: Double,
        badgeNumber: Int,
        role: String
    ) {
        self.id = id
        self.barEpochSeconds = barEpochSeconds
        self.open = open
        self.high = high
        self.low = low
        self.close = close
        self.highlightPrice = highlightPrice
        self.badgeNumber = badgeNumber
        self.role = role
    }
}

public struct StrategyZoneGeometry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let top: Double
    public let bottom: Double
    public let startEpochSeconds: TimeInterval
    public let endEpochSeconds: TimeInterval?
    public let midpoint: Double?
    public let direction: TradeDirection

    public init(
        id: String,
        label: String,
        top: Double,
        bottom: Double,
        startEpochSeconds: TimeInterval,
        endEpochSeconds: TimeInterval? = nil,
        midpoint: Double? = nil,
        direction: TradeDirection
    ) {
        self.id = id
        self.label = label
        self.top = max(top, bottom)
        self.bottom = min(top, bottom)
        self.startEpochSeconds = startEpochSeconds
        self.endEpochSeconds = endEpochSeconds
        self.midpoint = midpoint
        self.direction = direction
    }
}

public struct StrategyLineGeometry: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let startEpochSeconds: TimeInterval
    public let startPrice: Double
    public let endEpochSeconds: TimeInterval
    public let endPrice: Double
    public let isDashed: Bool
    public let direction: TradeDirection

    public init(
        id: String,
        label: String,
        startEpochSeconds: TimeInterval,
        startPrice: Double,
        endEpochSeconds: TimeInterval,
        endPrice: Double,
        isDashed: Bool = false,
        direction: TradeDirection
    ) {
        self.id = id
        self.label = label
        self.startEpochSeconds = startEpochSeconds
        self.startPrice = startPrice
        self.endEpochSeconds = endEpochSeconds
        self.endPrice = endPrice
        self.isDashed = isDashed
        self.direction = direction
    }
}

public struct StrategyIndicatorAnchor: Codable, Sendable, Equatable, Hashable {
    public let label: String
    public let epochSeconds: TimeInterval
    public let price: Double
    public let direction: TradeDirection
    public let placeAboveBar: Bool

    public init(
        label: String,
        epochSeconds: TimeInterval,
        price: Double,
        direction: TradeDirection,
        placeAboveBar: Bool
    ) {
        self.label = label
        self.epochSeconds = epochSeconds
        self.price = price
        self.direction = direction
        self.placeAboveBar = placeAboveBar
    }
}

public struct StrategyChartEvidence: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { chip.id }
    public let chip: StrategyChipItem
    public let symbol: String
    public let signalTimeframe: Timeframe
    public let chartTimeframe: Timeframe
    public let formationExplanation: String
    public let causalCandles: [StrategyCandleEvidence]
    public let invalidationPrice: Double?
    public let invalidationHeadline: String
    public let invalidationExplanation: String
    public let zones: [StrategyZoneGeometry]
    public let lines: [StrategyLineGeometry]
    public let indicatorAnchor: StrategyIndicatorAnchor
    public let emphasizeEMA: Bool
    public let emphasizeVolumeBarEpoch: TimeInterval?

    public var isDifferentChartTimeframe: Bool {
        signalTimeframe != chartTimeframe
    }

    /// Price envelope of the strategy's primary zone/line (or causal candle high/low fallback)
    /// for anti-squash vertical framing checks.
    public var focusPriceRange: StrategyFocusPriceRange? {
        var lo = Double.infinity
        var hi = -Double.infinity
        for z in zones {
            if z.bottom.isFinite && z.bottom > 0 { lo = min(lo, z.bottom) }
            if z.top.isFinite && z.top > 0 { hi = max(hi, z.top) }
        }
        for l in lines {
            if l.startPrice.isFinite && l.startPrice > 0 {
                lo = min(lo, l.startPrice)
                hi = max(hi, l.startPrice)
            }
            if l.endPrice.isFinite && l.endPrice > 0 {
                lo = min(lo, l.endPrice)
                hi = max(hi, l.endPrice)
            }
        }
        if !lo.isFinite || !hi.isFinite || lo > hi {
            lo = Double.infinity
            hi = -Double.infinity
            for c in causalCandles {
                if c.low.isFinite && c.low > 0 { lo = min(lo, c.low) }
                if c.high.isFinite && c.high > 0 { hi = max(hi, c.high) }
            }
        }
        if !lo.isFinite || !hi.isFinite || lo > hi {
            if indicatorAnchor.price.isFinite && indicatorAnchor.price > 0 {
                lo = indicatorAnchor.price
                hi = indicatorAnchor.price
            } else {
                return nil
            }
        }
        guard lo.isFinite, hi.isFinite, lo > 0, hi > 0, lo <= hi else {
            return nil
        }
        return StrategyFocusPriceRange(
            strategyID: chip.id,
            label: chip.shortTitle,
            low: lo,
            high: hi
        )
    }

    public init(
        chip: StrategyChipItem,
        symbol: String,
        signalTimeframe: Timeframe,
        chartTimeframe: Timeframe,
        formationExplanation: String,
        causalCandles: [StrategyCandleEvidence],
        invalidationPrice: Double?,
        invalidationHeadline: String,
        invalidationExplanation: String,
        zones: [StrategyZoneGeometry],
        lines: [StrategyLineGeometry],
        indicatorAnchor: StrategyIndicatorAnchor,
        emphasizeEMA: Bool = false,
        emphasizeVolumeBarEpoch: TimeInterval? = nil
    ) {
        self.chip = chip
        self.symbol = symbol
        self.signalTimeframe = signalTimeframe
        self.chartTimeframe = chartTimeframe
        self.formationExplanation = formationExplanation
        self.causalCandles = causalCandles
        self.invalidationPrice = invalidationPrice
        self.invalidationHeadline = invalidationHeadline
        self.invalidationExplanation = invalidationExplanation
        self.zones = zones
        self.lines = lines
        self.indicatorAnchor = indicatorAnchor
        self.emphasizeEMA = emphasizeEMA
        self.emphasizeVolumeBarEpoch = emphasizeVolumeBarEpoch
    }
}

/// Pre-computed, timestamp-anchored snapshot of all strategy chart evidence for a signal,
/// enabling instant replay/sheet inspection with zero re-run drift across paged candle frames.
public struct StrategyChartEvidenceBundle: Codable, Sendable, Equatable, Hashable {
    public let signalID: String
    public let signalFingerprint: String
    public let symbol: String
    public let signalTimeframe: Timeframe
    public let chartTimeframe: Timeframe
    public let barCloseEpochSeconds: TimeInterval
    public let chips: [StrategyChipItem]
    public let evidenceByChipID: [String: StrategyChartEvidence]

    public init(
        signalID: String,
        signalFingerprint: String,
        symbol: String,
        signalTimeframe: Timeframe,
        chartTimeframe: Timeframe,
        barCloseEpochSeconds: TimeInterval,
        chips: [StrategyChipItem],
        evidenceByChipID: [String: StrategyChartEvidence]
    ) {
        self.signalID = signalID
        self.signalFingerprint = signalFingerprint
        self.symbol = symbol
        self.signalTimeframe = signalTimeframe
        self.chartTimeframe = chartTimeframe
        self.barCloseEpochSeconds = barCloseEpochSeconds
        self.chips = chips
        self.evidenceByChipID = evidenceByChipID
    }

    public func evidence(for chipID: String) -> StrategyChartEvidence? {
        evidenceByChipID[chipID]
    }
}

// MARK: - Deterministic On-The-Fly Evidence Builder (Works For New & Legacy Saved Signals)

private struct StrategyICTCacheKey: Hashable, Sendable {
    let signalID: String
    let count: Int
    let firstOpen: TimeInterval
    let lastClose: TimeInterval
    let lastPrice: Double
}

private final class BoundedStrategyICTCache: @unchecked Sendable {
    private let lock = NSLock()
    private let maxEntries = 16
    private var storage: [StrategyICTCacheKey: ICTAnalysis] = [:]
    private var order: [StrategyICTCacheKey] = []

    func analysis(for key: StrategyICTCacheKey, compute: () -> ICTAnalysis) -> ICTAnalysis {
        lock.lock()
        if let existing = storage[key] {
            lock.unlock()
            return existing
        }
        lock.unlock()

        let computed = compute()

        lock.lock()
        if storage[key] == nil {
            if order.count >= maxEntries, let oldest = order.first {
                order.removeFirst()
                storage.removeValue(forKey: oldest)
            }
            order.append(key)
        }
        storage[key] = computed
        lock.unlock()
        return computed
    }
}

public enum StrategyChartEvidenceBuilder {
    private static let ictCache = BoundedStrategyICTCache()

    private static func cachedICT(for signal: TradeSignal, candles: [Candle]) -> ICTAnalysis {
        guard let first = candles.first, let last = candles.last else {
            return CausalICTDetector.analyze(candles: candles)
        }
        let key = StrategyICTCacheKey(
            signalID: signal.id,
            count: candles.count,
            firstOpen: first.openTimeEpochSeconds,
            lastClose: last.closeTimeEpochSeconds,
            lastPrice: last.close
        )
        return ictCache.analysis(for: key) {
            CausalICTDetector.analyze(candles: candles)
        }
    }
    /// Returns the compact deduplicated list of strategies that generated `signal`.
    public static func availableChips(for signal: TradeSignal) -> [StrategyChipItem] {
        var seen = Set<String>()
        var chips: [StrategyChipItem] = []

        for contrib in signal.alignedStrategies {
            let sid = contrib.strategyID
            let key = sid?.rawValue ?? contrib.id.lowercased()
            guard seen.insert(key).inserted else { continue }
            chips.append(
                StrategyChipItem(
                    id: key,
                    strategyID: sid,
                    shortTitle: sid.map(shortChipTitle(for:)) ?? compactLabel(from: contrib.name),
                    fullTitle: sid?.displayName ?? StrategyID.displayName(forRawKey: contrib.id),
                    direction: contrib.direction == .neutral ? signal.direction : contrib.direction
                )
            )
        }

        for sid in signal.matchedStrategyIDs {
            guard seen.insert(sid.rawValue).inserted else { continue }
            chips.append(
                StrategyChipItem(
                    id: sid.rawValue,
                    strategyID: sid,
                    shortTitle: shortChipTitle(for: sid),
                    fullTitle: sid.displayName,
                    direction: signal.direction
                )
            )
        }

        return chips
    }

    /// Compact chip label for the horizontal strategy row under Entry / SL / T1 / T2.
    public static func shortChipTitle(for sid: StrategyID) -> String {
        switch sid {
        case .ictBos: return "BOS"
        case .ictMss: return "MSS"
        case .ictOrderBlock: return "Order Block"
        case .ictFvg: return "FVG"
        case .ictLiquiditySweep: return "Liq. Sweep"
        case .ictPremiumEq: return "Premium EQ"
        case .ictDiscountEq: return "Discount EQ"
        case .trapOslerRoundNumber: return "Round-Num Trap"
        case .trapNewsWhipsaw: return "News Trap"
        case .trapLiquiditySwingSweep: return "Swing Trap"
        case .trapAttentionFomo: return "FOMO Spike"
        case .candleShootingStar: return "Shooting Star"
        case .candleBearishEngulfing: return "Bear Engulf"
        case .candleBullishEngulfing: return "Bull Engulf"
        case .candleInsideBreakout: return "Inside Break"
        case .candleDisplacement: return "Displacement"
        case .candleHammerPinbar: return "Hammer"
        case .momentumAtrSqueeze: return "ATR Squeeze"
        case .momentumEmaPullback: return "EMA Pullback"
        case .momentumRvol: return "RVOL"
        case .momentumRsiDivergence: return "RSI Div"
        case .positioningOkx: return "OKX Flow"
        case .positioningCot: return "COT Flow"
        case .macroSurpriseCatalyst: return "Macro News"
        }
    }

    /// Pre-computes a complete timestamp-anchored `StrategyChartEvidenceBundle` for all available chips
    /// on `signal` using strictly causal closed candles up to `signal.barCloseEpochSeconds`.
    public static func buildBundle(
        for signal: TradeSignal,
        chartCandles: [Candle],
        chartTimeframe: Timeframe
    ) -> StrategyChartEvidenceBundle {
        let chips = availableChips(for: signal)
        var byID: [String: StrategyChartEvidence] = [:]
        byID.reserveCapacity(chips.count)
        for chip in chips {
            if let ev = build(
                chip: chip,
                signal: signal,
                chartCandles: chartCandles,
                chartTimeframe: chartTimeframe
            ) {
                byID[chip.id] = ev
            }
        }
        return StrategyChartEvidenceBundle(
            signalID: signal.id,
            signalFingerprint: signal.fingerprint,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            barCloseEpochSeconds: signal.barCloseEpochSeconds,
            chips: chips,
            evidenceByChipID: byID
        )
    }

    /// Builds exact on-chart geometry and everyday-language explanation for `chip` on `signal`.
    /// Uses closed chart candles up to `signal.barCloseEpochSeconds` when viewing the signal's timeframe,
    /// seamlessly falling back to `signal.recentCandles` for legacy saved signals or switched timeframes.
    public static func build(
        chip: StrategyChipItem,
        signal: TradeSignal,
        chartCandles: [Candle],
        chartTimeframe: Timeframe
    ) -> StrategyChartEvidence? {
        let evalCandles = resolveCausalEvaluationCandles(
            signal: signal,
            chartCandles: chartCandles,
            chartTimeframe: chartTimeframe
        )
        guard let lastBar = evalCandles.last else { return nil }
        let lastIdx = evalCandles.count - 1
        let prec = ChartPricePrecision.resolve(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: signal.levels?.entryMid ?? lastBar.close
        )
        let contrib = signal.alignedStrategies.first {
            ($0.strategyID?.rawValue ?? $0.id.lowercased()) == chip.id
        }
        let dir = chip.direction == .neutral ? signal.direction : chip.direction

        guard let sid = chip.strategyID else {
            return buildGenericFallback(
                chip: chip,
                signal: signal,
                chartTimeframe: chartTimeframe,
                lastBar: lastBar,
                detail: contrib?.detail,
                prec: prec,
                direction: dir
            )
        }

        switch sid {
        case .ictBos, .ictMss:
            return buildStructureBreak(
                sid: sid, chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .ictOrderBlock:
            return buildOrderBlock(
                chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .ictFvg:
            return buildFVG(
                chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .ictLiquiditySweep:
            return buildLiquiditySweep(
                chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .ictPremiumEq, .ictDiscountEq:
            return buildEquilibrium(
                sid: sid, chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .trapOslerRoundNumber, .trapNewsWhipsaw, .trapLiquiditySwingSweep, .trapAttentionFomo:
            return buildTrap(
                sid: sid, chip: chip, signal: signal, candles: evalCandles,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .candleBullishEngulfing, .candleBearishEngulfing:
            return buildEngulfing(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .candleHammerPinbar, .candleShootingStar:
            return buildRejectionPin(
                sid: sid, chip: chip, signal: signal, lastBar: lastBar,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir
            )
        case .candleDisplacement:
            return buildDisplacement(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir
            )
        case .candleInsideBreakout:
            return buildInsideBreakout(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .momentumEmaPullback:
            return buildEMAPullback(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir
            )
        case .momentumRsiDivergence:
            return buildRSIDivergence(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .momentumAtrSqueeze:
            return buildATRSqueeze(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        case .momentumRvol:
            return buildRVOL(
                chip: chip, signal: signal, candles: evalCandles, lastIdx: lastIdx,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir
            )
        case .positioningOkx, .positioningCot, .macroSurpriseCatalyst:
            return buildContextStrategy(
                sid: sid, chip: chip, signal: signal, lastBar: lastBar,
                chartTimeframe: chartTimeframe, prec: prec, direction: dir, contrib: contrib
            )
        }
    }

    // MARK: - Causal Candle Resolution

    private static func resolveCausalEvaluationCandles(
        signal: TradeSignal,
        chartCandles: [Candle],
        chartTimeframe: Timeframe
    ) -> [Candle] {
        let cutoff = signal.barCloseEpochSeconds + 1.0
        if chartTimeframe == signal.timeframe {
            let sliced = chartCandles
                .filter { $0.isClosed && $0.closeTimeEpochSeconds <= cutoff }
                .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
            if sliced.count >= max(15, signal.recentCandles.count) {
                return sliced
            }
        }
        let recent = signal.recentCandles
            .filter { $0.isClosed && $0.closeTimeEpochSeconds <= cutoff }
            .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        if !recent.isEmpty {
            return recent
        }
        // Strictly enforce `closeTimeEpochSeconds <= cutoff` even when `recentCandles` is empty so future bars never leak.
        return chartCandles
            .filter { $0.isClosed && $0.closeTimeEpochSeconds <= cutoff }
            .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
    }

    private static func makeCandleEvidence(
        _ bar: Candle,
        badge: Int,
        role: String,
        highlightPrice: Double
    ) -> StrategyCandleEvidence {
        StrategyCandleEvidence(
            id: "c-\(badge)-\(Int(bar.openTimeEpochSeconds))",
            barEpochSeconds: bar.openTimeEpochSeconds,
            open: bar.open,
            high: bar.high,
            low: bar.low,
            close: bar.close,
            highlightPrice: highlightPrice,
            badgeNumber: badge,
            role: role
        )
    }

    private static func arrowTag(_ short: String, direction: TradeDirection) -> String {
        switch direction {
        case .long: return "\(short) ↑"
        case .short: return "\(short) ↓"
        case .neutral: return short
        }
    }

    private static func compactLabel(from raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.count <= 16 { return cleaned }
        return String(cleaned.prefix(15)) + "…"
    }

    /// Canonical Wilder RMA ATR(14) matching `TrendMomentumDetector` & `WilderATRHelper` (falls back to true-range average on `< 15` bars).
    private static func causalATR14(candles: [Candle], upTo lastIdx: Int) -> Double {
        guard lastIdx >= 0, lastIdx < candles.count else { return 0 }
        let slice = Array(candles[0...lastIdx])
        let floorATR = max(candles[lastIdx].close * 0.0005, Double.leastNormalMagnitude)
        if let wilder = WilderATRHelper.latestATR(candles: slice, period: 14),
           wilder.isFinite, wilder > 0 {
            return max(wilder, floorATR)
        }
        let count = min(14, lastIdx + 1)
        var sum = 0.0
        for i in (lastIdx - count + 1)...lastIdx {
            let c = candles[i]
            if i == 0 {
                sum += c.rangeSize
            } else {
                let pc = candles[i - 1].close
                sum += max(c.high - c.low, max(abs(c.high - pc), abs(c.low - pc)))
            }
        }
        return max(sum / Double(count), floorATR)
    }

    // MARK: - 1. ICT BOS / MSS

    private static func buildStructureBreak(
        sid: StrategyID,
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let ict = cachedICT(for: signal, candles: candles)
        let lastBar = candles.last!
        let targetKind: StructureBreakKind = (sid == .ictMss) ? .mss : .bos

        // Strictly require direction match — never silently highlight an opposite-direction break
        let matchedBreak = ict.structureBreaks.reversed().first {
            $0.kind == targetKind && (direction == .neutral || $0.direction == direction)
        } ?? ict.structureBreaks.reversed().first {
            direction == .neutral || $0.direction == direction
        }

        if let brk = matchedBreak,
           brk.breakBarIndex >= 0, brk.breakBarIndex < candles.count {
            let breakBar = candles[brk.breakBarIndex]
            let isLong = brk.direction == .long
            var causal: [StrategyCandleEvidence] = []
            var lineStartEpoch = breakBar.openTimeEpochSeconds

            if brk.brokenSwingIndex >= 0 && brk.brokenSwingIndex < candles.count {
                let swingBar = candles[brk.brokenSwingIndex]
                lineStartEpoch = swingBar.openTimeEpochSeconds
                causal.append(makeCandleEvidence(
                    swingBar,
                    badge: 1,
                    role: isLong ? "Prior swing high ceiling that was broken" : "Prior swing low floor that was broken",
                    highlightPrice: brk.brokenLevel
                ))
            }
            causal.append(makeCandleEvidence(
                breakBar,
                badge: causal.count + 1,
                role: isLong
                    ? "Breakout candle that closed above \(prec.format(brk.brokenLevel))"
                    : "Breakdown candle that closed below \(prec.format(brk.brokenLevel))",
                highlightPrice: breakBar.close
            ))

            // Invalidation: most recent opposing swing pivot or signal stop loss
            let opposingSwing = ict.swings.last {
                $0.index <= brk.breakBarIndex && $0.isHigh == !isLong
            }
            let invalidPrice = opposingSwing?.price ?? signal.levels?.stopLoss ?? (isLong ? breakBar.low : breakBar.high)
            let invalidWord = isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))"
            let actionVerb = isLong ? "pushed above" : "dropped below"
            let sideNoun = isLong ? "buyers" : "sellers"
            let conceptNoun = (sid == .ictMss) ? "trend shift (MSS)" : "trend continuation break (BOS)"

            let explanation = "Price \(actionVerb) the prior \(isLong ? "swing high" : "swing low") at \(prec.format(brk.brokenLevel)) and closed firmly at \(prec.format(breakBar.close)). That confirms a \(conceptNoun), showing \(sideNoun) took real control instead of just wicking past the level."
            let invalidExplain = isLong
                ? "If a candle closes back below \(prec.format(invalidPrice)), buyers lost the swing low that launched this breakout and the structure break has failed."
                : "If a candle closes back above \(prec.format(invalidPrice)), sellers lost the swing high that started this drop and the structure break has failed."

            let line = StrategyLineGeometry(
                id: "line-\(chip.id)",
                label: "\(chip.shortTitle) \(prec.format(brk.brokenLevel))",
                startEpochSeconds: lineStartEpoch,
                startPrice: brk.brokenLevel,
                endEpochSeconds: breakBar.openTimeEpochSeconds,
                endPrice: brk.brokenLevel,
                isDashed: false,
                direction: brk.direction
            )
            let anchor = StrategyIndicatorAnchor(
                label: arrowTag(chip.shortTitle, direction: brk.direction),
                epochSeconds: breakBar.openTimeEpochSeconds,
                price: isLong ? breakBar.low : breakBar.high,
                direction: brk.direction,
                placeAboveBar: !isLong
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: invalidPrice,
                invalidationHeadline: invalidWord,
                invalidationExplanation: invalidExplain,
                zones: [],
                lines: [line],
                indicatorAnchor: anchor
            )
        }

        // Fallback to persisted StructureOverlayEvent on legacy saved signals (strict direction match + exact open-time match)
        let targetOverlayKind: StructureOverlayEvent.Kind = (sid == .ictMss) ? .choch : .bos
        if let ev = signal.overlays.structureEvents.last(where: { $0.kind == targetOverlayKind && (direction == .neutral || $0.direction == direction) }) {
            let isLong = ev.direction == .long
            let matched = barMatchingOpenTime(ev.timestampEpochSeconds, in: candles)
            let matchedIdx = matched?.index ?? (candles.count - 1)
            let matchedBar = matched?.bar ?? lastBar
            // Clamp start index strictly <= matchedIdx so line geometry never runs backwards in time
            let startIdx = max(0, min(matchedIdx, matchedIdx - 12))
            let invalidPrice = signal.levels?.stopLoss ?? (isLong ? matchedBar.low : matchedBar.high)
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: "Price closed past the key swing level at \(prec.format(ev.price)) (closing at \(prec.format(matchedBar.close))), confirming \(isLong ? "upward" : "downward") market structure.",
                causalCandles: [makeCandleEvidence(matchedBar, badge: 1, role: "Candle that closed through \(prec.format(ev.price))", highlightPrice: matchedBar.close)],
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: isLong
                    ? "A candle close below \(prec.format(invalidPrice)) breaks the supporting structure and proves this move wrong."
                    : "A candle close above \(prec.format(invalidPrice)) breaks the ceiling holding this drop and proves it wrong.",
                zones: [],
                lines: [
                    StrategyLineGeometry(
                        id: "line-\(chip.id)",
                        label: ev.label,
                        startEpochSeconds: candles[startIdx].openTimeEpochSeconds,
                        startPrice: ev.price,
                        endEpochSeconds: matchedBar.openTimeEpochSeconds,
                        endPrice: ev.price,
                        isDashed: false,
                        direction: ev.direction
                    )
                ],
                indicatorAnchor: StrategyIndicatorAnchor(
                    label: arrowTag(chip.shortTitle, direction: ev.direction),
                    epochSeconds: matchedBar.openTimeEpochSeconds,
                    price: isLong ? matchedBar.low : matchedBar.high,
                    direction: ev.direction,
                    placeAboveBar: !isLong
                )
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    // MARK: - 2. ICT Order Block

    private static func buildOrderBlock(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let ict = cachedICT(for: signal, candles: candles)
        let lastBar = candles.last!
        // Strict direction filter — never silently fall back to an opposite-direction Order Block
        let matchedOB = ict.orderBlocks.reversed().first { $0.isUnmitigated && (direction == .neutral || $0.direction == direction) }
            ?? ict.orderBlocks.reversed().first { direction == .neutral || $0.direction == direction }

        if let ob = matchedOB, ob.originBarIndex >= 0, ob.originBarIndex < candles.count {
            let originBar = candles[ob.originBarIndex]
            let isLong = ob.direction == .long
            var causal = [
                makeCandleEvidence(
                    originBar,
                    badge: 1,
                    role: isLong
                        ? "Last down candle before the rally — marks the buying zone (\(prec.format(ob.bottom))–\(prec.format(ob.top)))"
                        : "Last up candle before the drop — marks the selling zone (\(prec.format(ob.bottom))–\(prec.format(ob.top)))",
                    highlightPrice: isLong ? ob.bottom : ob.top
                )
            ]
            if ob.validFromIndex >= 0 && ob.validFromIndex < candles.count && ob.validFromIndex != ob.originBarIndex {
                let breakBar = candles[ob.validFromIndex]
                causal.append(makeCandleEvidence(
                    breakBar,
                    badge: 2,
                    role: isLong ? "Breakout candle that validated this buying zone" : "Breakdown candle that validated this selling zone",
                    highlightPrice: breakBar.close
                ))
            }

            let invalidPrice = isLong ? ob.bottom : ob.top
            let explanation = isLong
                ? "Right before price broke upward, the last red candle sat between \(prec.format(ob.bottom)) and \(prec.format(ob.top)). Large buyers often leave unfilled orders inside that pocket, so when price dips back near \(prec.format(ob.top)), it acts as a strong launch floor."
                : "Right before price broke downward, the last green candle sat between \(prec.format(ob.bottom)) and \(prec.format(ob.top)). Large sellers often leave unfilled orders inside that pocket, so when price bounces back near \(prec.format(ob.bottom)), it acts as a supply ceiling."

            let invalidExplain = isLong
                ? "If a candle closes completely below the bottom of this block at \(prec.format(invalidPrice)), buyers did not defend the zone and the Order Block is invalidated."
                : "If a candle closes completely above the top of this block at \(prec.format(invalidPrice)), sellers did not defend the zone and the Order Block is invalidated."

            let zone = StrategyZoneGeometry(
                id: "zone-ob-\(ob.originBarIndex)",
                label: isLong ? "Bull OB" : "Bear OB",
                top: ob.top,
                bottom: ob.bottom,
                startEpochSeconds: originBar.openTimeEpochSeconds,
                endEpochSeconds: nil,
                midpoint: (ob.top + ob.bottom) * 0.5,
                direction: ob.direction
            )
            let anchor = StrategyIndicatorAnchor(
                label: arrowTag("OB", direction: ob.direction),
                epochSeconds: originBar.openTimeEpochSeconds,
                price: isLong ? ob.bottom : ob.top,
                direction: ob.direction,
                placeAboveBar: !isLong
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: invalidExplain,
                zones: [zone],
                lines: [],
                indicatorAnchor: anchor
            )
        }

        // Fallback to persisted overlay OB zone (strict direction match + price-geometry bar lookup avoiding raw startBarIndex drift)
        if let z = signal.overlays.zones.last(where: { $0.kind == .orderBlock && (direction == .neutral || $0.direction == direction) }) {
            let isLong = z.direction == .long
            let bar = matchPersistedZoneOriginBar(zone: z, in: candles) ?? lastBar
            let invalidPrice = isLong ? z.bottom : z.top
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: "This \(isLong ? "buying" : "selling") Order Block spans \(prec.format(z.bottom)) to \(prec.format(z.top)) — the final opposing candle before price broke structure.",
                causalCandles: [makeCandleEvidence(bar, badge: 1, role: "Origin candle forming the Order Block zone", highlightPrice: isLong ? z.bottom : z.top)],
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: isLong
                    ? "A candle closing below \(prec.format(invalidPrice)) breaks through the bottom of the Order Block."
                    : "A candle closing above \(prec.format(invalidPrice)) breaks through the top of the Order Block.",
                zones: [StrategyZoneGeometry(id: z.id, label: z.label, top: z.top, bottom: z.bottom, startEpochSeconds: bar.openTimeEpochSeconds, direction: z.direction)],
                lines: [],
                indicatorAnchor: StrategyIndicatorAnchor(
                    label: arrowTag("OB", direction: z.direction),
                    epochSeconds: bar.openTimeEpochSeconds,
                    price: isLong ? z.bottom : z.top,
                    direction: z.direction,
                    placeAboveBar: !isLong
                )
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    // MARK: - 3. ICT Fair Value Gap (FVG)

    private static func buildFVG(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let ict = cachedICT(for: signal, candles: candles)
        let lastBar = candles.last!
        // Strict direction filter — never silently fall back to an opposite-direction FVG
        let matchedFVG = ict.fvgs.reversed().first { $0.isUnmitigated && (direction == .neutral || $0.direction == direction) }
            ?? ict.fvgs.reversed().first { direction == .neutral || $0.direction == direction }

        if let fvg = matchedFVG, fvg.formedAtIndex >= 2, fvg.formedAtIndex < candles.count {
            let c0 = candles[fvg.formedAtIndex - 2]
            let c1 = candles[fvg.formedAtIndex - 1]
            let c2 = candles[fvg.formedAtIndex]
            let isLong = fvg.direction == .long
            let mid = fvg.midpoint
            let invalidPrice = isLong ? fvg.bottom : fvg.top

            let causal = [
                makeCandleEvidence(
                    c0, badge: 1,
                    role: isLong ? "Candle 1 — its high (\(prec.format(c0.high))) forms the bottom edge of the gap" : "Candle 1 — its low (\(prec.format(c0.low))) forms the top edge of the gap",
                    highlightPrice: isLong ? c0.high : c0.low
                ),
                makeCandleEvidence(
                    c1, badge: 2,
                    role: isLong ? "Candle 2 — fast upward surge that left unfilled space behind" : "Candle 2 — fast downward drop that left unfilled space behind",
                    highlightPrice: mid
                ),
                makeCandleEvidence(
                    c2, badge: 3,
                    role: isLong ? "Candle 3 — its low (\(prec.format(c2.low))) stayed above Candle 1's high, sealing the gap" : "Candle 3 — its high (\(prec.format(c2.high))) stayed below Candle 1's low, sealing the gap",
                    highlightPrice: isLong ? c2.low : c2.high
                )
            ]

            let explanation = isLong
                ? "Price surged so quickly on Candle 2 that Candle 1's high (\(prec.format(c0.high))) and Candle 3's low (\(prec.format(c2.low))) never overlapped. That left an open buying imbalance between \(prec.format(fvg.bottom)) and \(prec.format(fvg.top)) (midpoint \(prec.format(mid))) that price often revisits before continuing higher."
                : "Price dropped so quickly on Candle 2 that Candle 1's low (\(prec.format(c0.low))) and Candle 3's high (\(prec.format(c2.high))) never overlapped. That left an open selling imbalance between \(prec.format(fvg.bottom)) and \(prec.format(fvg.top)) (midpoint \(prec.format(mid))) that price often taps before dropping further."

            let invalidExplain = isLong
                ? "If a candle closes completely below the bottom of the gap at \(prec.format(invalidPrice)), the imbalance is wiped out and no longer acts as support."
                : "If a candle closes completely above the top of the gap at \(prec.format(invalidPrice)), the imbalance is wiped out and no longer acts as resistance."

            let zone = StrategyZoneGeometry(
                id: "zone-fvg-\(fvg.formedAtIndex)",
                label: isLong ? "Bull FVG" : "Bear FVG",
                top: fvg.top,
                bottom: fvg.bottom,
                startEpochSeconds: c0.openTimeEpochSeconds,
                endEpochSeconds: nil,
                midpoint: mid,
                direction: fvg.direction
            )
            let anchor = StrategyIndicatorAnchor(
                label: arrowTag("FVG", direction: fvg.direction),
                epochSeconds: c1.openTimeEpochSeconds,
                price: isLong ? c1.low : c1.high,
                direction: fvg.direction,
                placeAboveBar: !isLong
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: invalidExplain,
                zones: [zone],
                lines: [],
                indicatorAnchor: anchor
            )
        }

        if let z = signal.overlays.zones.last(where: { $0.kind == .fvg && (direction == .neutral || $0.direction == direction) }) {
            let isLong = z.direction == .long
            let bar = matchPersistedZoneOriginBar(zone: z, in: candles) ?? lastBar
            let invalidPrice = isLong ? z.bottom : z.top
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: "A fast 3-candle move left an unfilled price gap between \(prec.format(z.bottom)) and \(prec.format(z.top)).",
                causalCandles: [makeCandleEvidence(bar, badge: 1, role: "Candle anchoring the Fair Value Gap", highlightPrice: (z.top + z.bottom) * 0.5)],
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: isLong
                    ? "Closing below \(prec.format(invalidPrice)) fills and breaks the gap."
                    : "Closing above \(prec.format(invalidPrice)) fills and breaks the gap.",
                zones: [StrategyZoneGeometry(id: z.id, label: z.label, top: z.top, bottom: z.bottom, startEpochSeconds: bar.openTimeEpochSeconds, midpoint: (z.top + z.bottom) * 0.5, direction: z.direction)],
                lines: [],
                indicatorAnchor: StrategyIndicatorAnchor(
                    label: arrowTag("FVG", direction: z.direction),
                    epochSeconds: bar.openTimeEpochSeconds,
                    price: isLong ? z.bottom : z.top,
                    direction: z.direction,
                    placeAboveBar: !isLong
                )
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    // MARK: - 4. ICT Liquidity Sweep

    private static func buildLiquiditySweep(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let ict = cachedICT(for: signal, candles: candles)
        let lastBar = candles.last!
        // Strict direction filter — never silently fall back to an opposite-direction liquidity sweep
        let matched = ict.liquiditySweeps.reversed().first { direction == .neutral || $0.reversalDirection == direction }

        if let sw = matched, sw.sweepBarIndex >= 0, sw.sweepBarIndex < candles.count {
            let sweepBar = candles[sw.sweepBarIndex]
            let isLong = sw.reversalDirection == .long
            let invalidPrice = sw.extremePrice

            var causal: [StrategyCandleEvidence] = []
            if let swing = ict.swings.last(where: { $0.index < sw.sweepBarIndex && $0.isHigh == !isLong && abs($0.price - sw.sweptLevel) <= max(sw.sweptLevel * 0.0005, 1e-6) }),
               swing.index >= 0, swing.index < candles.count {
                causal.append(makeCandleEvidence(
                    candles[swing.index],
                    badge: 1,
                    role: isLong ? "Prior swing low where stop-losses sat (\(prec.format(sw.sweptLevel)))" : "Prior swing high where stop-losses sat (\(prec.format(sw.sweptLevel)))",
                    highlightPrice: sw.sweptLevel
                ))
            }
            causal.append(makeCandleEvidence(
                sweepBar,
                badge: causal.count + 1,
                role: isLong
                    ? "Sweep candle — wicked down to \(prec.format(sw.extremePrice)) then closed back above \(prec.format(sw.sweptLevel))"
                    : "Sweep candle — wicked up to \(prec.format(sw.extremePrice)) then closed back below \(prec.format(sw.sweptLevel))",
                highlightPrice: sw.extremePrice
            ))

            let explanation = isLong
                ? "Price briefly poked below the old swing low at \(prec.format(sw.sweptLevel)) down to \(prec.format(sw.extremePrice))—triggering stop-losses—and then snapped back to close at \(prec.format(sweepBar.close)). That failed breakdown signals buyers absorbed the sell orders."
                : "Price briefly poked above the old swing high at \(prec.format(sw.sweptLevel)) up to \(prec.format(sw.extremePrice))—triggering breakout buyers and stops—and then snapped back to close at \(prec.format(sweepBar.close)). That failed breakout signals sellers absorbed the buying."

            let invalidExplain = isLong
                ? "If a candle closes below the bottom tip of that sweep wick at \(prec.format(invalidPrice)), price is genuinely breaking down instead of sweeping and reversing."
                : "If a candle closes above the top tip of that sweep wick at \(prec.format(invalidPrice)), price is genuinely breaking out instead of sweeping and reversing."

            let startEpoch = causal.first?.barEpochSeconds ?? candles[max(0, sw.sweepBarIndex - 8)].openTimeEpochSeconds
            let line = StrategyLineGeometry(
                id: "line-sweep-\(sw.sweepBarIndex)",
                label: "Swept \(prec.format(sw.sweptLevel))",
                startEpochSeconds: startEpoch,
                startPrice: sw.sweptLevel,
                endEpochSeconds: sweepBar.openTimeEpochSeconds,
                endPrice: sw.sweptLevel,
                isDashed: true,
                direction: sw.reversalDirection
            )
            let anchor = StrategyIndicatorAnchor(
                label: arrowTag("SWEEP", direction: sw.reversalDirection),
                epochSeconds: sweepBar.openTimeEpochSeconds,
                price: sw.extremePrice,
                direction: sw.reversalDirection,
                placeAboveBar: !isLong
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: invalidExplain,
                zones: [],
                lines: [line],
                indicatorAnchor: anchor
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    // MARK: - 5. ICT Premium / Discount Equilibrium

    private static func buildEquilibrium(
        sid: StrategyID,
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let ict = cachedICT(for: signal, candles: candles)
        let lastBar = candles.last!
        let isDiscount = (sid == .ictDiscountEq)
        let highSwing = ict.swings.last(where: \.isHigh)
        let lowSwing = ict.swings.last(where: { !$0.isHigh })
        var rangeHigh = ict.dealingRangeHigh ?? highSwing?.price ?? candles.map(\.high).max() ?? lastBar.high
        var rangeLow = ict.dealingRangeLow ?? lowSwing?.price ?? candles.map(\.low).min() ?? lastBar.low
        var eq = ict.equilibriumPrice ?? signal.overlays.equilibriumPrice ?? ((rangeHigh + rangeLow) * 0.5)

        // Verify dealing-range consistency so a truncated 48-bar slice NEVER prints ">50% discount" or "<50% premium"
        let isConsistent = rangeHigh > rangeLow
            && eq >= rangeLow && eq <= rangeHigh
            && (isDiscount ? (lastBar.close <= eq + 1e-9) : (lastBar.close >= eq - 1e-9))

        if !isConsistent {
            if let savedEq = signal.overlays.equilibriumPrice, savedEq.isFinite, savedEq > 0,
               (isDiscount ? (lastBar.close <= savedEq + 1e-9) : (lastBar.close >= savedEq - 1e-9)) {
                let halfSpan = max(abs(lastBar.close - savedEq) * 1.35, max(rangeHigh - rangeLow, lastBar.rangeSize) * 0.5)
                eq = savedEq
                rangeLow = max(Double.leastNormalMagnitude, savedEq - halfSpan)
                rangeHigh = savedEq + halfSpan
            } else {
                return buildGenericFallback(
                    chip: chip, signal: signal, chartTimeframe: chartTimeframe,
                    lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
                )
            }
        }

        let span = max(rangeHigh - rangeLow, 1e-9)
        let pctInRange = min(100.0, max(0.0, ((lastBar.close - rangeLow) / span) * 100.0))

        var causal: [StrategyCandleEvidence] = []
        if let h = highSwing, h.index >= 0, h.index < candles.count, abs(h.price - rangeHigh) <= max(rangeHigh * 0.01, 1e-6) {
            causal.append(makeCandleEvidence(candles[h.index], badge: 1, role: "Dealing range high (\(prec.format(h.price)))", highlightPrice: h.price))
        }
        if let l = lowSwing, l.index >= 0, l.index < candles.count, abs(l.price - rangeLow) <= max(rangeLow * 0.01, 1e-6) {
            causal.append(makeCandleEvidence(candles[l.index], badge: causal.count + 1, role: "Dealing range low (\(prec.format(l.price)))", highlightPrice: l.price))
        }
        causal.append(makeCandleEvidence(
            lastBar,
            badge: causal.count + 1,
            role: isDiscount
                ? "Signal candle closed in the cheaper lower half (\(Int(pctInRange.rounded()))% of range)"
                : "Signal candle closed in the expensive upper half (\(Int(pctInRange.rounded()))% of range)",
            highlightPrice: lastBar.close
        ))

        let invalidPrice = isDiscount ? rangeLow : rangeHigh
        let explanation = isDiscount
            ? "Between the recent swing low (\(prec.format(rangeLow))) and swing high (\(prec.format(rangeHigh))), the exact 50% halfway line sits at \(prec.format(eq)). Price closed at \(prec.format(lastBar.close)) (\(Int(pctInRange.rounded()))% of the range)—in the lower 'discount' half where buyers get better value."
            : "Between the recent swing low (\(prec.format(rangeLow))) and swing high (\(prec.format(rangeHigh))), the exact 50% halfway line sits at \(prec.format(eq)). Price closed at \(prec.format(lastBar.close)) (\(Int(pctInRange.rounded()))% of the range)—in the upper 'premium' half where sellers get better value."

        let invalidExplain = isDiscount
            ? "If a candle closes below the range floor at \(prec.format(invalidPrice)), price is making new lows rather than bouncing from a discount."
            : "If a candle closes above the range ceiling at \(prec.format(invalidPrice)), price is breaking out higher rather than rejecting from premium."

        let startEpoch = min(
            highSwing.map { candles[max(0, min(candles.count - 1, $0.index))].openTimeEpochSeconds } ?? candles[0].openTimeEpochSeconds,
            lowSwing.map { candles[max(0, min(candles.count - 1, $0.index))].openTimeEpochSeconds } ?? candles[0].openTimeEpochSeconds
        )
        let eqLine = StrategyLineGeometry(
            id: "line-eq",
            label: "50% EQ \(prec.format(eq))",
            startEpochSeconds: startEpoch,
            startPrice: eq,
            endEpochSeconds: lastBar.openTimeEpochSeconds,
            endPrice: eq,
            isDashed: true,
            direction: direction
        )
        let zone = StrategyZoneGeometry(
            id: "zone-eq",
            label: isDiscount ? "Discount Half" : "Premium Half",
            top: isDiscount ? eq : rangeHigh,
            bottom: isDiscount ? rangeLow : eq,
            startEpochSeconds: startEpoch,
            endEpochSeconds: nil,
            midpoint: nil,
            direction: direction
        )
        let anchor = StrategyIndicatorAnchor(
            label: arrowTag(isDiscount ? "DISCOUNT" : "PREMIUM", direction: direction),
            epochSeconds: lastBar.openTimeEpochSeconds,
            price: isDiscount ? lastBar.low : lastBar.high,
            direction: direction,
            placeAboveBar: !isDiscount
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: causal,
            invalidationPrice: invalidPrice,
            invalidationHeadline: isDiscount ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [zone],
            lines: [eqLine],
            indicatorAnchor: anchor
        )
    }

    // MARK: - 6. Behavioral Traps

    private static func buildTrap(
        sid: StrategyID,
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let lastBar = candles.last!
        let targetKind = sid.trapKind
        // Strict direction match: never highlight a Bull Trap (SHORT) when inspecting a LONG chip (or vice versa)
        let matchesDirection: (BehavioralTrap) -> Bool = { trap in
            direction == .neutral || trap.direction.institutionalDirection == direction
        }
        let trap = signal.overlays.traps.last(where: { $0.triggerKind == targetKind && $0.isActionable && matchesDirection($0) })
            ?? signal.overlays.traps.last(where: { $0.triggerKind == targetKind && matchesDirection($0) })
            ?? signal.overlays.traps.last(where: { $0.isActionable && matchesDirection($0) })
            ?? signal.overlays.traps.last(where: matchesDirection)

        if let t = trap {
            let isBullTrap = (t.direction == .bullTrap) // traps buyers -> play SHORT
            let tradeDir = t.direction.institutionalDirection
            let triggerMatch = barMatchingCloseTime(t.triggerEpochSeconds, in: candles)
            let triggerBar = triggerMatch?.bar ?? lastBar

            var causal = [
                makeCandleEvidence(
                    triggerBar,
                    badge: 1,
                    role: isBullTrap
                        ? "Trap candle — spiked above \(prec.format(t.level)) to \(prec.format(t.extremePrice)) then closed back below"
                        : "Trap candle — flushed below \(prec.format(t.level)) to \(prec.format(t.extremePrice)) then closed back above",
                    highlightPrice: t.extremePrice
                )
            ]
            // Anchor retest candle strictly via timestamp (`returnedAtEpochSeconds`) when present;
            // on legacy traps without `returnedAtEpochSeconds`, project relative offset from `triggerMatch.index`
            // so 48-bar vs 500-bar array frame shifts never index the wrong bar.
            let retestBar: Candle? = {
                if let retEpoch = t.returnedAtEpochSeconds, retEpoch.isFinite, retEpoch > 0,
                   let matched = barMatchingCloseTime(retEpoch, in: candles) {
                    return matched.bar
                }
                if let retIdx = t.returnedAtBarIndex,
                   let trigIdx = triggerMatch?.index {
                    let delta = retIdx - t.triggerBarIndex
                    let mappedIdx = trigIdx + delta
                    if delta > 0, mappedIdx >= 0, mappedIdx < candles.count {
                        return candles[mappedIdx]
                    }
                }
                return nil
            }()
            if let retBar = retestBar, abs(retBar.openTimeEpochSeconds - triggerBar.openTimeEpochSeconds) > 1.0 {
                causal.append(makeCandleEvidence(
                    retBar,
                    badge: 2,
                    role: "Retest candle — price touched \(prec.format(t.level)) again and rejected without closing through",
                    highlightPrice: t.level
                ))
            }

            let trapCause: String = {
                switch sid {
                case .trapOslerRoundNumber:
                    return "the psychological round level \(prec.format(t.level))"
                case .trapNewsWhipsaw:
                    return "a post-news whipsaw spike around \(prec.format(t.level))"
                case .trapLiquiditySwingSweep:
                    return "a prior swing liquidity pool at \(prec.format(t.level))"
                case .trapAttentionFomo:
                    return "an overextended crowd FOMO spike past \(prec.format(t.level))"
                default:
                    return "the key level \(prec.format(t.level))"
                }
            }()

            let pierceStr = String(format: "%.2fx ATR", t.pierceATRMultiple)
            let explanation = isBullTrap
                ? "Price pushed \(pierceStr) above \(trapCause) up to \(prec.format(t.extremePrice)), pulling in late buyers, and then closed back below \(prec.format(t.level)) at \(prec.format(triggerBar.close)). Those buyers are now stuck underwater and tend to sell into bounces near \(prec.format(t.level))."
                : "Price flushed \(pierceStr) below \(trapCause) down to \(prec.format(t.extremePrice)), shaking out panic sellers, and then closed back above \(prec.format(t.level)) at \(prec.format(triggerBar.close)). Those sellers are now trapped short and tend to buy back on dips near \(prec.format(t.level))."

            let invalidExplain = isBullTrap
                ? "This bull trap is proven wrong if a candle closes strictly above \(prec.format(t.level))—that frees the trapped buyers and turns the level back into support."
                : "This bear trap is proven wrong if a candle closes strictly below \(prec.format(t.level))—that frees the trapped sellers and turns the level back into resistance."

            let pocket = StrategyZoneGeometry(
                id: "zone-trap-\(t.id)",
                label: isBullTrap ? "Bull Trap Zone" : "Bear Trap Zone",
                top: max(t.level, t.extremePrice),
                bottom: min(t.level, t.extremePrice),
                startEpochSeconds: triggerBar.openTimeEpochSeconds,
                endEpochSeconds: nil,
                midpoint: nil,
                direction: tradeDir
            )
            let line = StrategyLineGeometry(
                id: "line-trap-\(t.id)",
                label: "Trap \(prec.format(t.level))",
                startEpochSeconds: triggerBar.openTimeEpochSeconds,
                startPrice: t.level,
                endEpochSeconds: lastBar.openTimeEpochSeconds,
                endPrice: t.level,
                isDashed: true,
                direction: tradeDir
            )
            let anchor = StrategyIndicatorAnchor(
                label: arrowTag(isBullTrap ? "BULL TRAP" : "BEAR TRAP", direction: tradeDir),
                epochSeconds: triggerBar.openTimeEpochSeconds,
                price: t.extremePrice,
                direction: tradeDir,
                placeAboveBar: isBullTrap
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: t.level,
                invalidationHeadline: isBullTrap ? "Close above \(prec.format(t.level))" : "Close below \(prec.format(t.level))",
                invalidationExplanation: invalidExplain,
                zones: [pocket],
                lines: [line],
                indicatorAnchor: anchor
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    // MARK: - 7. Candlestick Patterns

    private static func buildEngulfing(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let current = candles[lastIdx]
        guard lastIdx >= 1 else {
            return buildGenericFallback(
                chip: chip, signal: signal, chartTimeframe: chartTimeframe,
                lastBar: current, detail: contrib?.detail, prec: prec, direction: direction
            )
        }
        let prev = candles[lastIdx - 1]
        let isLong = (direction == .long)
        let atr = causalATR14(candles: candles, upTo: lastIdx)
        let atrMult = atr > 0 ? current.bodySize / atr : 1.0
        let invalidPrice = isLong ? min(current.low, prev.low) : max(current.high, prev.high)

        let causal = [
            makeCandleEvidence(
                prev, badge: 1,
                role: isLong
                    ? "Prior red candle (open \(prec.format(prev.open)) → close \(prec.format(prev.close)))"
                    : "Prior green candle (open \(prec.format(prev.open)) → close \(prec.format(prev.close)))",
                highlightPrice: prev.close
            ),
            makeCandleEvidence(
                current, badge: 2,
                role: isLong
                    ? "Big green candle that completely swallowed Candle 1's body (close \(prec.format(current.close)))"
                    : "Big red candle that completely swallowed Candle 1's body (close \(prec.format(current.close)))",
                highlightPrice: current.close
            )
        ]

        let explanation = isLong
            ? "After Candle 1 fell to \(prec.format(prev.close)), Candle 2 opened at \(prec.format(current.open)) and surged all the way to \(prec.format(current.close)) (\(String(format: "%.2fx", atrMult)) normal candle size)—completely erasing the prior drop and showing aggressive buying."
            : "After Candle 1 climbed to \(prec.format(prev.close)), Candle 2 opened at \(prec.format(current.open)) and dropped all the way to \(prec.format(current.close)) (\(String(format: "%.2fx", atrMult)) normal candle size)—completely erasing the prior rally and showing aggressive selling."

        let invalidExplain = isLong
            ? "If price closes below the lowest point of this 2-candle pattern at \(prec.format(invalidPrice)), sellers wiped out the reversal."
            : "If price closes above the highest point of this 2-candle pattern at \(prec.format(invalidPrice)), buyers wiped out the reversal."

        let anchor = StrategyIndicatorAnchor(
            label: arrowTag(isLong ? "BULL ENGULF" : "BEAR ENGULF", direction: direction),
            epochSeconds: current.openTimeEpochSeconds,
            price: isLong ? current.low : current.high,
            direction: direction,
            placeAboveBar: !isLong
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: causal,
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [],
            indicatorAnchor: anchor
        )
    }

    private static func buildRejectionPin(
        sid: StrategyID,
        chip: StrategyChipItem,
        signal: TradeSignal,
        lastBar: Candle,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection
    ) -> StrategyChartEvidence {
        let isLong = (sid == .candleHammerPinbar)
        let range = max(lastBar.rangeSize, 1e-9)
        let wickPct = Int((((isLong ? lastBar.lowerWick : lastBar.upperWick) / range) * 100.0).rounded())
        let invalidPrice = isLong ? lastBar.low : lastBar.high

        let explanation = isLong
            ? "Sellers drove price down to \(prec.format(lastBar.low)), but buyers stepped in hard and pushed the close back up to \(prec.format(lastBar.close)), leaving a long bottom wick (\(wickPct)% of the entire candle). That shows strong demand rejecting lower prices."
            : "Buyers pushed price up to \(prec.format(lastBar.high)), but sellers stepped in hard and forced the close back down to \(prec.format(lastBar.close)), leaving a long top wick (\(wickPct)% of the entire candle). That shows strong supply rejecting higher prices."

        let invalidExplain = isLong
            ? "If a candle closes below the tip of this rejection wick at \(prec.format(invalidPrice)), buyers failed to hold the floor."
            : "If a candle closes above the tip of this rejection wick at \(prec.format(invalidPrice)), sellers failed to hold the ceiling."

        let causal = [
            makeCandleEvidence(
                lastBar, badge: 1,
                role: isLong
                    ? "Hammer candle — \(wickPct)% lower rejection wick down to \(prec.format(lastBar.low))"
                    : "Shooting Star — \(wickPct)% upper rejection wick up to \(prec.format(lastBar.high))",
                highlightPrice: invalidPrice
            )
        ]
        let anchor = StrategyIndicatorAnchor(
            label: arrowTag(isLong ? "HAMMER" : "SHOOTING STAR", direction: direction),
            epochSeconds: lastBar.openTimeEpochSeconds,
            price: invalidPrice,
            direction: direction,
            placeAboveBar: !isLong
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: causal,
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [],
            indicatorAnchor: anchor
        )
    }

    private static func buildDisplacement(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection
    ) -> StrategyChartEvidence {
        let bar = candles[lastIdx]
        let isLong = (direction == .long)
        let atr = causalATR14(candles: candles, upTo: lastIdx)
        let atrMult = atr > 0 ? bar.rangeSize / atr : 1.3
        let bodyPct = Int(((bar.bodySize / max(bar.rangeSize, 1e-9)) * 100.0).rounded())
        let invalidPrice = isLong ? bar.low : bar.high

        let explanation = isLong
            ? "This candle expanded \(String(format: "%.2fx", atrMult)) larger than an average candle (\(prec.format(bar.open)) → \(prec.format(bar.close))), with \(bodyPct)% solid body and almost no pushback. That kind of clean burst usually reflects urgent institutional buying."
            : "This candle expanded \(String(format: "%.2fx", atrMult)) larger than an average candle (\(prec.format(bar.open)) → \(prec.format(bar.close))), with \(bodyPct)% solid body and almost no pushback. That kind of clean drop usually reflects urgent institutional selling."

        let invalidExplain = isLong
            ? "If price closes back below where this burst started at \(prec.format(invalidPrice)), the entire momentum move was erased."
            : "If price closes back above where this drop started at \(prec.format(invalidPrice)), the entire momentum move was erased."

        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: [
                makeCandleEvidence(
                    bar, badge: 1,
                    role: "Displacement candle (\(String(format: "%.2fx", atrMult)) ATR, \(bodyPct)% solid body)",
                    highlightPrice: bar.close
                )
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag("DISPLACEMENT", direction: direction),
                epochSeconds: bar.openTimeEpochSeconds,
                price: isLong ? bar.low : bar.high,
                direction: direction,
                placeAboveBar: !isLong
            )
        )
    }

    private static func buildInsideBreakout(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let current = candles[lastIdx]
        guard lastIdx >= 2 else {
            return buildGenericFallback(
                chip: chip, signal: signal, chartTimeframe: chartTimeframe,
                lastBar: current, detail: contrib?.detail, prec: prec, direction: direction
            )
        }
        let inside = candles[lastIdx - 1]
        let mother = candles[lastIdx - 2]
        let isLong = (direction == .long)
        let invalidPrice = isLong ? mother.low : mother.high

        let causal = [
            makeCandleEvidence(mother, badge: 1, role: "Mother candle defining the tight box (\(prec.format(mother.low))–\(prec.format(mother.high)))", highlightPrice: isLong ? mother.high : mother.low),
            makeCandleEvidence(inside, badge: 2, role: "Inside pause candle tucked completely inside Candle 1's range", highlightPrice: inside.midpoint),
            makeCandleEvidence(current, badge: 3, role: isLong ? "Breakout candle closing above \(prec.format(mother.high)) at \(prec.format(current.close))" : "Breakdown candle closing below \(prec.format(mother.low)) at \(prec.format(current.close))", highlightPrice: current.close)
        ]

        let explanation = isLong
            ? "After Candle 1 set a range from \(prec.format(mother.low)) to \(prec.format(mother.high)), Candle 2 paused tightly inside it (energy building). Candle 3 then broke and closed above the top at \(prec.format(current.close)), releasing that coiled move upward."
            : "After Candle 1 set a range from \(prec.format(mother.low)) to \(prec.format(mother.high)), Candle 2 paused tightly inside it (energy building). Candle 3 then broke and closed below the bottom at \(prec.format(current.close)), releasing that coiled move downward."

        let invalidExplain = isLong
            ? "If a candle closes below the bottom of the mother candle at \(prec.format(invalidPrice)), the breakout failed and flipped downward."
            : "If a candle closes above the top of the mother candle at \(prec.format(invalidPrice)), the breakdown failed and flipped upward."

        let box = StrategyZoneGeometry(
            id: "zone-inside-\(lastIdx)",
            label: "Mother Box",
            top: mother.high,
            bottom: mother.low,
            startEpochSeconds: mother.openTimeEpochSeconds,
            endEpochSeconds: current.openTimeEpochSeconds,
            direction: direction
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: causal,
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [box],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag("INSIDE BREAK", direction: direction),
                epochSeconds: current.openTimeEpochSeconds,
                price: isLong ? current.low : current.high,
                direction: direction,
                placeAboveBar: !isLong
            )
        )
    }

    // MARK: - 8. Momentum & Volume

    private static func buildEMAPullback(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection
    ) -> StrategyChartEvidence {
        let bar = candles[lastIdx]
        let mom = TrendMomentumDetector.analyze(candles: candles)
        let isLong = (direction == .long)
        let e20 = mom.ema20 ?? signal.overlays.ema20 ?? bar.close
        let e50 = mom.ema50 ?? signal.overlays.ema50
        let invalidPrice: Double = {
            if let v50 = e50 {
                return isLong ? min(v50, bar.low) : max(v50, bar.high)
            }
            return isLong ? bar.low : bar.high
        }()

        let stackPhrase = e50.map { "EMA-20 (\(prec.format(e20))) is cleanly \(isLong ? "above" : "below") EMA-50 (\(prec.format($0)))" }
            ?? "EMA-20 sits at \(prec.format(e20))"

        let explanation = isLong
            ? "The trend is stacked upward—\(stackPhrase). This candle dipped down to \(prec.format(bar.low)) to test the EMA-20 line, then bounced and closed back above it at \(prec.format(bar.close)), showing trend buyers stepping in on the pullback."
            : "The trend is stacked downward—\(stackPhrase). This candle rallied up to \(prec.format(bar.high)) to test the EMA-20 line, then rejected and closed back below it at \(prec.format(bar.close)), showing trend sellers defending the downtrend."

        let invalidExplain = isLong
            ? "If a candle closes below \(prec.format(invalidPrice)), price has lost both the pullback low and trend moving-average support."
            : "If a candle closes above \(prec.format(invalidPrice)), price has broken above both the pullback high and trend moving-average resistance."

        let line = StrategyLineGeometry(
            id: "line-ema20",
            label: "EMA-20 \(prec.format(e20))",
            startEpochSeconds: candles[max(0, lastIdx - 5)].openTimeEpochSeconds,
            startPrice: e20,
            endEpochSeconds: bar.openTimeEpochSeconds,
            endPrice: e20,
            isDashed: true,
            direction: direction
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: [
                makeCandleEvidence(
                    bar, badge: 1,
                    role: isLong
                        ? "Pullback candle — tapped EMA-20 (\(prec.format(e20))) and closed higher at \(prec.format(bar.close))"
                        : "Pullback candle — tapped EMA-20 (\(prec.format(e20))) and closed lower at \(prec.format(bar.close))",
                    highlightPrice: isLong ? bar.low : bar.high
                )
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [line],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag("EMA PULLBACK", direction: direction),
                epochSeconds: bar.openTimeEpochSeconds,
                price: isLong ? bar.low : bar.high,
                direction: direction,
                placeAboveBar: !isLong
            ),
            emphasizeEMA: true
        )
    }

    private static func buildRSIDivergence(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let lastBar = candles[lastIdx]
        let isLong = (direction == .long)
        let closes = candles.map(\.close)
        let rsiSeries = TrendMomentumDetector.computeRSI(closes: closes, period: 14)

        var priorIdx: Int? = nil
        var priorRSIVal: Double? = nil
        let currentRSIVal = rsiSeries.last

        if rsiSeries.count >= 16, lastIdx >= 14, let cR = currentRSIVal, cR.isFinite {
            let windowStart = max(1, lastIdx - 12)
            let windowEnd = lastIdx - 2
            let rsiOffset = lastIdx - (rsiSeries.count - 1)
            if windowStart <= windowEnd {
                for i in windowStart...windowEnd {
                    let isPivot = isLong
                        ? (candles[i].low <= candles[i - 1].low && candles[i].low <= candles[i + 1].low)
                        : (candles[i].high >= candles[i - 1].high && candles[i].high >= candles[i + 1].high)
                    guard isPivot else { continue }
                    let rIdx = i - rsiOffset
                    guard rIdx >= 0, rIdx < rsiSeries.count else { continue }
                    let pR = rsiSeries[rIdx]
                    guard pR.isFinite else { continue }
                    // Strictly enforce the true divergence inequality before accepting any pivot
                    let qualifiesDivergence = isLong
                        ? (lastBar.low < candles[i].low && cR > pR)
                        : (lastBar.high > candles[i].high && cR < pR)
                    guard qualifiesDivergence else { continue }

                    if let best = priorIdx {
                        if (isLong && candles[i].low < candles[best].low) || (!isLong && candles[i].high > candles[best].high) {
                            priorIdx = i
                            priorRSIVal = pR
                        }
                    } else {
                        priorIdx = i
                        priorRSIVal = pR
                    }
                }
            }
        }

        let invalidPrice = isLong ? lastBar.low : lastBar.high
        if let pIdx = priorIdx, pIdx < candles.count, let pR = priorRSIVal, let cR = currentRSIVal {
            let priorBar = candles[pIdx]
            let pPrice = isLong ? priorBar.low : priorBar.high
            let cPrice = isLong ? lastBar.low : lastBar.high
            let rsiSnippet = "RSI(14) moved from \(String(format: "%.1f", pR)) to \(String(format: "%.1f", cR))"

            let explanation = isLong
                ? "Price pushed to a lower low (\(prec.format(pPrice)) → \(prec.format(cPrice))), but selling strength actually weakened: \(rsiSnippet). When price makes a new low with less downside force, sellers are running out of steam."
                : "Price pushed to a higher high (\(prec.format(pPrice)) → \(prec.format(cPrice))), but buying strength actually weakened: \(rsiSnippet). When price makes a new high with less upside force, buyers are running out of steam."

            let invalidExplain = isLong
                ? "If a candle closes below this latest low at \(prec.format(invalidPrice)), sellers found fresh momentum and the divergence failed."
                : "If a candle closes above this latest high at \(prec.format(invalidPrice)), buyers found fresh momentum and the divergence failed."

            let causal = [
                makeCandleEvidence(
                    priorBar, badge: 1,
                    role: isLong
                        ? "First swing low at \(prec.format(pPrice))\(priorRSIVal.map { " (RSI \(String(format: "%.1f", $0)))" } ?? "")"
                        : "First swing high at \(prec.format(pPrice))\(priorRSIVal.map { " (RSI \(String(format: "%.1f", $0)))" } ?? "")",
                    highlightPrice: pPrice
                ),
                makeCandleEvidence(
                    lastBar, badge: 2,
                    role: isLong
                        ? "Lower price low at \(prec.format(cPrice)) with higher momentum\(currentRSIVal.map { " (RSI \(String(format: "%.1f", $0)))" } ?? "")"
                        : "Higher price high at \(prec.format(cPrice)) with weaker momentum\(currentRSIVal.map { " (RSI \(String(format: "%.1f", $0)))" } ?? "")",
                    highlightPrice: cPrice
                )
            ]
            let line = StrategyLineGeometry(
                id: "line-rsidiv",
                label: "RSI Div",
                startEpochSeconds: priorBar.openTimeEpochSeconds,
                startPrice: pPrice,
                endEpochSeconds: lastBar.openTimeEpochSeconds,
                endPrice: cPrice,
                isDashed: false,
                direction: direction
            )
            return StrategyChartEvidence(
                chip: chip,
                symbol: signal.symbol,
                signalTimeframe: signal.timeframe,
                chartTimeframe: chartTimeframe,
                formationExplanation: explanation,
                causalCandles: causal,
                invalidationPrice: invalidPrice,
                invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
                invalidationExplanation: invalidExplain,
                zones: [],
                lines: [line],
                indicatorAnchor: StrategyIndicatorAnchor(
                    label: arrowTag("RSI DIV", direction: direction),
                    epochSeconds: lastBar.openTimeEpochSeconds,
                    price: cPrice,
                    direction: direction,
                    placeAboveBar: !isLong
                )
            )
        }

        return buildGenericFallback(
            chip: chip, signal: signal, chartTimeframe: chartTimeframe,
            lastBar: lastBar, detail: contrib?.detail, prec: prec, direction: direction
        )
    }

    private static func buildATRSqueeze(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let bar = candles[lastIdx]
        guard lastIdx >= 1 else {
            return buildGenericFallback(
                chip: chip, signal: signal, chartTimeframe: chartTimeframe,
                lastBar: bar, detail: contrib?.detail, prec: prec, direction: direction
            )
        }
        let isLong = (direction == .long)
        let boxStart = max(0, lastIdx - 8)
        let squeezeBars = Array(candles[boxStart..<lastIdx])
        let rangeHigh = squeezeBars.map(\.high).max() ?? bar.high
        let rangeLow = squeezeBars.map(\.low).min() ?? bar.low
        let atr = causalATR14(candles: candles, upTo: lastIdx)
        let atrMult = atr > 0 ? bar.rangeSize / atr : 1.3
        let invalidPrice = isLong ? rangeLow : rangeHigh

        let explanation = isLong
            ? "Over the prior \(squeezeBars.count) candles, volatility shrank into a quiet sideways box (\(prec.format(rangeLow))–\(prec.format(rangeHigh))). This candle broke out \(String(format: "%.2fx", atrMult)) average size and closed above the box at \(prec.format(bar.close))."
            : "Over the prior \(squeezeBars.count) candles, volatility shrank into a quiet sideways box (\(prec.format(rangeLow))–\(prec.format(rangeHigh))). This candle broke down \(String(format: "%.2fx", atrMult)) average size and closed below the box at \(prec.format(bar.close))."

        let invalidExplain = isLong
            ? "If price falls back through the squeeze and closes below the box floor at \(prec.format(invalidPrice)), the breakout was a fakeout."
            : "If price snaps back through the squeeze and closes above the box ceiling at \(prec.format(invalidPrice)), the breakdown was a fakeout."

        let startBar = candles[boxStart]
        let box = StrategyZoneGeometry(
            id: "zone-squeeze",
            label: "Squeeze Box",
            top: rangeHigh,
            bottom: rangeLow,
            startEpochSeconds: startBar.openTimeEpochSeconds,
            endEpochSeconds: bar.openTimeEpochSeconds,
            direction: direction
        )
        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: [
                makeCandleEvidence(startBar, badge: 1, role: "Start of \(squeezeBars.count)-bar tight volatility squeeze", highlightPrice: (rangeHigh + rangeLow) * 0.5),
                makeCandleEvidence(bar, badge: 2, role: isLong ? "Expansion candle breaking above \(prec.format(rangeHigh))" : "Expansion candle breaking below \(prec.format(rangeLow))", highlightPrice: bar.close)
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [box],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag("SQUEEZE", direction: direction),
                epochSeconds: bar.openTimeEpochSeconds,
                price: isLong ? bar.low : bar.high,
                direction: direction,
                placeAboveBar: !isLong
            )
        )
    }

    private static func buildRVOL(
        chip: StrategyChipItem,
        signal: TradeSignal,
        candles: [Candle],
        lastIdx: Int,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection
    ) -> StrategyChartEvidence {
        let bar = candles[lastIdx]
        let isLong = (direction == .long)
        let rvol = TrendMomentumDetector.computeRVOL(candles: candles, lastIdx: lastIdx, lookback: 20)
        let rvolPhrase = rvol.map { String(format: "%.2fx the 20-bar average", $0) } ?? "well above the 20-bar average"
        let roleSnippet = rvol.map { String(format: "%.2fx 20-bar average volume", $0) } ?? "elevated volume above 20-bar average"
        let anchorLabel = rvol.map { String(format: "RVOL %.2fx", $0) } ?? "RVOL HIGH"
        let invalidPrice = isLong ? bar.low : bar.high

        let explanation = isLong
            ? "Trading volume on this green candle surged to \(rvolPhrase) as price closed at \(prec.format(bar.close)). Heavy volume behind an up-candle means real participation is backing the move, not thin drift."
            : "Trading volume on this red candle surged to \(rvolPhrase) as price closed at \(prec.format(bar.close)). Heavy volume behind a down-candle means real selling pressure is backing the move."

        let invalidExplain = isLong
            ? "If a candle closes below this high-volume bar's low at \(prec.format(invalidPrice)), sellers overwhelmed the heavy buying."
            : "If a candle closes above this high-volume bar's high at \(prec.format(invalidPrice)), buyers absorbed the heavy selling."

        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: [
                makeCandleEvidence(
                    bar, badge: 1,
                    role: "Volume surge bar (\(roleSnippet), close \(prec.format(bar.close)))",
                    highlightPrice: bar.close
                )
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag(anchorLabel, direction: direction),
                epochSeconds: bar.openTimeEpochSeconds,
                price: isLong ? bar.low : bar.high,
                direction: direction,
                placeAboveBar: !isLong
            ),
            emphasizeVolumeBarEpoch: bar.openTimeEpochSeconds
        )
    }

    // MARK: - 9. Positioning & Macro Catalyst

    private static func buildContextStrategy(
        sid: StrategyID,
        chip: StrategyChipItem,
        signal: TradeSignal,
        lastBar: Candle,
        chartTimeframe: Timeframe,
        prec: ChartPricePrecision,
        direction: TradeDirection,
        contrib: StrategyContribution?
    ) -> StrategyChartEvidence {
        let isLong = (direction == .long)
        let invalidPrice = signal.levels?.stopLoss ?? (isLong ? lastBar.low : lastBar.high)
        let factDetail = contrib?.detail ?? signal.psychologyReport.evidence.first?.fact ?? signal.psychologyReport.whatHappened

        let explanation: String
        switch sid {
        case .positioningOkx:
            explanation = "Crypto derivatives positioning lined up with this \(isLong ? "buy" : "sell") setup at \(prec.format(lastBar.close)): \(factDetail)"
        case .positioningCot:
            explanation = "Weekly institutional futures positioning (COT) supported this \(isLong ? "buy" : "sell") direction near \(prec.format(lastBar.close)): \(factDetail)"
        case .macroSurpriseCatalyst:
            let badge = signal.postNewsCatalystBadge.map { " (\($0))" } ?? ""
            explanation = "A recent economic release\(badge) surprised in favor of a \(isLong ? "higher" : "lower") move around \(prec.format(lastBar.close)): \(factDetail)"
        default:
            explanation = factDetail
        }

        let invalidExplain = isLong
            ? "Even with \(chip.fullTitle) backing the bias, a candle close below \(prec.format(invalidPrice)) means the chart is rejecting the thesis."
            : "Even with \(chip.fullTitle) backing the bias, a candle close above \(prec.format(invalidPrice)) means the chart is rejecting the thesis."

        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: explanation,
            causalCandles: [
                makeCandleEvidence(
                    lastBar, badge: 1,
                    role: "Signal bar where \(chip.shortTitle) aligned at \(prec.format(lastBar.close))",
                    highlightPrice: lastBar.close
                )
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: invalidExplain,
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag(chip.shortTitle, direction: direction),
                epochSeconds: lastBar.openTimeEpochSeconds,
                price: isLong ? lastBar.low : lastBar.high,
                direction: direction,
                placeAboveBar: !isLong
            )
        )
    }

    // MARK: - Generic Safe Fallback (Legacy / Unknown Contribution IDs)

    private static func buildGenericFallback(
        chip: StrategyChipItem,
        signal: TradeSignal,
        chartTimeframe: Timeframe,
        lastBar: Candle,
        detail: String?,
        prec: ChartPricePrecision,
        direction: TradeDirection
    ) -> StrategyChartEvidence {
        let isLong = (direction == .long)
        let invalidPrice = signal.levels?.stopLoss ?? (isLong ? lastBar.low : lastBar.high)
        let body = (detail?.isEmpty == false)
            ? detail!
            : "\(chip.fullTitle) triggered on the \(signal.timeframe.displayLabel) candle closing at \(prec.format(lastBar.close))."

        return StrategyChartEvidence(
            chip: chip,
            symbol: signal.symbol,
            signalTimeframe: signal.timeframe,
            chartTimeframe: chartTimeframe,
            formationExplanation: body,
            causalCandles: [
                makeCandleEvidence(
                    lastBar, badge: 1,
                    role: "Signal candle closing at \(prec.format(lastBar.close))",
                    highlightPrice: lastBar.close
                )
            ],
            invalidationPrice: invalidPrice,
            invalidationHeadline: isLong ? "Close below \(prec.format(invalidPrice))" : "Close above \(prec.format(invalidPrice))",
            invalidationExplanation: isLong
                ? "If a candle closes below \(prec.format(invalidPrice)), this setup's protection level is broken."
                : "If a candle closes above \(prec.format(invalidPrice)), this setup's protection level is broken.",
            zones: [],
            lines: [],
            indicatorAnchor: StrategyIndicatorAnchor(
                label: arrowTag(chip.shortTitle, direction: direction),
                epochSeconds: lastBar.openTimeEpochSeconds,
                price: isLong ? lastBar.low : lastBar.high,
                direction: direction,
                placeAboveBar: !isLong
            )
        )
    }

    /// Matches a candle OPEN timestamp (`StructureOverlayEvent.timestampEpochSeconds`) using exact open match first,
    /// then half-open `[open, close)` containment so contiguous bars NEVER suffer `-1` bar off-by-one drift.
    private static func barMatchingOpenTime(_ epochSeconds: TimeInterval, in candles: [Candle]) -> (index: Int, bar: Candle)? {
        guard !candles.isEmpty, epochSeconds.isFinite else { return nil }
        if let exactIdx = candles.firstIndex(where: { abs($0.openTimeEpochSeconds - epochSeconds) <= 1.0 }) {
            return (exactIdx, candles[exactIdx])
        }
        if let containingIdx = candles.firstIndex(where: { $0.openTimeEpochSeconds <= epochSeconds && epochSeconds < $0.closeTimeEpochSeconds }) {
            return (containingIdx, candles[containingIdx])
        }
        guard let nearest = candles.enumerated().min(by: {
            abs($0.element.openTimeEpochSeconds - epochSeconds) < abs($1.element.openTimeEpochSeconds - epochSeconds)
        }) else { return nil }
        return (nearest.offset, nearest.element)
    }

    /// Matches a candle CLOSE timestamp (`BehavioralTrap.triggerEpochSeconds`, `returnedAtEpochSeconds`)
    /// using exact close match first, then half-open `(open, close]` containment.
    private static func barMatchingCloseTime(_ epochSeconds: TimeInterval, in candles: [Candle]) -> (index: Int, bar: Candle)? {
        guard !candles.isEmpty, epochSeconds.isFinite else { return nil }
        if let exactIdx = candles.firstIndex(where: { abs($0.closeTimeEpochSeconds - epochSeconds) <= 1.0 }) {
            return (exactIdx, candles[exactIdx])
        }
        if let containingIdx = candles.firstIndex(where: { $0.openTimeEpochSeconds < epochSeconds && epochSeconds <= $0.closeTimeEpochSeconds }) {
            return (containingIdx, candles[containingIdx])
        }
        guard let nearest = candles.enumerated().min(by: {
            abs($0.element.closeTimeEpochSeconds - epochSeconds) < abs($1.element.closeTimeEpochSeconds - epochSeconds)
        }) else { return nil }
        return (nearest.offset, nearest.element)
    }

    /// Locates the true origin candle of a persisted `PriceZoneOverlay`, preferring its exact
    /// timestamp anchor (`startEpochSeconds`) when present and in-frame before falling back to
    /// price-geometry matching across arbitrary candle array frames (48-bar vs 5,000-bar charts).
    private static func matchPersistedZoneOriginBar(zone: PriceZoneOverlay, in candles: [Candle]) -> Candle? {
        guard !candles.isEmpty else { return nil }
        if let startEpoch = zone.startEpochSeconds,
           startEpoch.isFinite,
           startEpoch > 0,
           let matched = barMatchingOpenTime(startEpoch, in: candles) {
            let barStep = max(matched.bar.closeTimeEpochSeconds - matched.bar.openTimeEpochSeconds, 60.0)
            if abs(matched.bar.openTimeEpochSeconds - startEpoch) <= barStep {
                return matched.bar
            }
        }
        let tol = max((zone.top + zone.bottom) * 0.0005, Double.leastNormalMagnitude)
        switch zone.kind {
        case .orderBlock:
            if let exact = candles.last(where: { abs($0.high - zone.top) <= tol && abs($0.low - zone.bottom) <= tol }) {
                return exact
            }
            if let overlapping = candles.last(where: {
                let matchesOpposingBody = (zone.direction == .long) ? ($0.close <= $0.open) : ($0.close >= $0.open)
                return matchesOpposingBody && $0.low <= zone.top + tol && $0.high >= zone.bottom - tol
            }) {
                return overlapping
            }
        case .fvg:
            if candles.count >= 3 {
                for i in stride(from: candles.count - 1, through: 2, by: -1) {
                    let c0 = candles[i - 2]
                    let c2 = candles[i]
                    if zone.direction == .long {
                        if abs(c0.high - zone.bottom) <= tol && abs(c2.low - zone.top) <= tol {
                            return c0
                        }
                    } else if zone.direction == .short {
                        if abs(c2.high - zone.bottom) <= tol && abs(c0.low - zone.top) <= tol {
                            return c0
                        }
                    }
                }
            }
        case .liquidityLevel:
            if let touching = candles.last(where: { $0.low <= zone.top + tol && $0.high >= zone.bottom - tol }) {
                return touching
            }
        }
        // Only use raw startBarIndex if it safely lies within current array bounds and does not clamp off-frame
        if zone.startBarIndex >= 0 && zone.startBarIndex < candles.count {
            return candles[zone.startBarIndex]
        }
        return candles.first
    }
}
