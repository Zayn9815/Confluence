import Foundation

public struct SwingPivot: Codable, Sendable, Equatable, Hashable {
    public let index: Int
    /// First bar index where this pivot is causally known (index + wingLength).
    public let confirmedAtIndex: Int
    public let price: Double
    public let isHigh: Bool

    public init(index: Int, confirmedAtIndex: Int, price: Double, isHigh: Bool) {
        self.index = index
        self.confirmedAtIndex = confirmedAtIndex
        self.price = price
        self.isHigh = isHigh
    }
}

public struct FairValueGap: Codable, Sendable, Equatable, Hashable {
    public let direction: TradeDirection
    public let top: Double
    public let bottom: Double
    /// Bar index of the 3rd candle completing the gap (causally observable at this index).
    public let formedAtIndex: Int
    public let mitigatedAtIndex: Int?

    public init(direction: TradeDirection, top: Double, bottom: Double, formedAtIndex: Int, mitigatedAtIndex: Int?) {
        self.direction = direction
        self.top = top
        self.bottom = bottom
        self.formedAtIndex = formedAtIndex
        self.mitigatedAtIndex = mitigatedAtIndex
    }

    public var isUnmitigated: Bool { mitigatedAtIndex == nil }
    public var midpoint: Double { (top + bottom) * 0.5 }
}

public enum StructureBreakKind: String, Codable, Sendable, Equatable {
    case bos = "BOS"
    case mss = "MSS/CHoCH"
}

public struct StructureBreak: Codable, Sendable, Equatable, Hashable {
    public let kind: StructureBreakKind
    public let direction: TradeDirection
    public let brokenLevel: Double
    public let breakBarIndex: Int
    public let brokenSwingIndex: Int

    public init(
        kind: StructureBreakKind,
        direction: TradeDirection,
        brokenLevel: Double,
        breakBarIndex: Int,
        brokenSwingIndex: Int
    ) {
        self.kind = kind
        self.direction = direction
        self.brokenLevel = brokenLevel
        self.breakBarIndex = breakBarIndex
        self.brokenSwingIndex = brokenSwingIndex
    }
}

public struct OrderBlock: Codable, Sendable, Equatable, Hashable {
    public let direction: TradeDirection
    public let top: Double
    public let bottom: Double
    public let originBarIndex: Int
    /// Causally valid only starting from the BOS/MSS break candle index.
    public let validFromIndex: Int
    public let mitigatedAtIndex: Int?

    public init(
        direction: TradeDirection,
        top: Double,
        bottom: Double,
        originBarIndex: Int,
        validFromIndex: Int,
        mitigatedAtIndex: Int?
    ) {
        self.direction = direction
        self.top = top
        self.bottom = bottom
        self.originBarIndex = originBarIndex
        self.validFromIndex = validFromIndex
        self.mitigatedAtIndex = mitigatedAtIndex
    }

    public var isUnmitigated: Bool { mitigatedAtIndex == nil }
}

public struct LiquiditySweep: Codable, Sendable, Equatable, Hashable {
    /// Trade direction AFTER the sweep (swept low -> long; swept high -> short).
    public let reversalDirection: TradeDirection
    public let sweptLevel: Double
    public let sweepBarIndex: Int
    public let extremePrice: Double
    public let pierceDepth: Double

    public init(
        reversalDirection: TradeDirection,
        sweptLevel: Double,
        sweepBarIndex: Int,
        extremePrice: Double,
        pierceDepth: Double
    ) {
        self.reversalDirection = reversalDirection
        self.sweptLevel = sweptLevel
        self.sweepBarIndex = sweepBarIndex
        self.extremePrice = extremePrice
        self.pierceDepth = pierceDepth
    }
}

public enum DealingRangeZone: String, Codable, Sendable, Equatable {
    case discount
    case equilibrium
    case premium
}

public struct ICTAnalysis: Codable, Sendable, Equatable {
    public let swings: [SwingPivot]
    public let structureBreaks: [StructureBreak]
    public let fvgs: [FairValueGap]
    public let orderBlocks: [OrderBlock]
    public let liquiditySweeps: [LiquiditySweep]
    public let currentStructureBias: TradeDirection
    public let equilibriumPrice: Double?
    public let dealingRangeHigh: Double?
    public let dealingRangeLow: Double?
    public let dealingZone: DealingRangeZone?
    public let contributions: [StrategyContribution]
    /// Strictly causal stack of unbroken/intact swing highs (no bar in `(p+1)...lastIdx` exceeded `swing.price`).
    public let intactSwingHighs: [SwingPivot]
    /// Strictly causal stack of unbroken/intact swing lows (no bar in `(p+1)...lastIdx` breached below `swing.price`).
    public let intactSwingLows: [SwingPivot]
    /// Strictly causal resting/swept institutional liquidity pools (`PDH`/`PDL`, Asia/London H/L, `EQH`/`EQL`).
    public let liquidityPools: [LiquidityPoolLevel]

    public init(
        swings: [SwingPivot],
        structureBreaks: [StructureBreak],
        fvgs: [FairValueGap],
        orderBlocks: [OrderBlock],
        liquiditySweeps: [LiquiditySweep],
        currentStructureBias: TradeDirection,
        equilibriumPrice: Double?,
        dealingRangeHigh: Double?,
        dealingRangeLow: Double?,
        dealingZone: DealingRangeZone?,
        contributions: [StrategyContribution],
        intactSwingHighs: [SwingPivot]? = nil,
        intactSwingLows: [SwingPivot]? = nil,
        liquidityPools: [LiquidityPoolLevel] = []
    ) {
        self.swings = swings
        self.structureBreaks = structureBreaks
        self.fvgs = fvgs
        self.orderBlocks = orderBlocks
        self.liquiditySweeps = liquiditySweeps
        self.currentStructureBias = currentStructureBias
        self.equilibriumPrice = equilibriumPrice
        self.dealingRangeHigh = dealingRangeHigh
        self.dealingRangeLow = dealingRangeLow
        self.dealingZone = dealingZone
        self.contributions = contributions
        self.intactSwingHighs = intactSwingHighs ?? swings.filter(\.isHigh)
        self.intactSwingLows = intactSwingLows ?? swings.filter { !$0.isHigh }
        self.liquidityPools = liquidityPools
    }

    enum CodingKeys: String, CodingKey {
        case swings, structureBreaks, fvgs, orderBlocks, liquiditySweeps
        case currentStructureBias, equilibriumPrice, dealingRangeHigh, dealingRangeLow
        case dealingZone, contributions, intactSwingHighs, intactSwingLows, liquidityPools
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedSwings = try c.decode([SwingPivot].self, forKey: .swings)
        swings = decodedSwings
        structureBreaks = try c.decode([StructureBreak].self, forKey: .structureBreaks)
        fvgs = try c.decode([FairValueGap].self, forKey: .fvgs)
        orderBlocks = try c.decode([OrderBlock].self, forKey: .orderBlocks)
        liquiditySweeps = try c.decode([LiquiditySweep].self, forKey: .liquiditySweeps)
        currentStructureBias = try c.decode(TradeDirection.self, forKey: .currentStructureBias)
        equilibriumPrice = try c.decodeIfPresent(Double.self, forKey: .equilibriumPrice)
        dealingRangeHigh = try c.decodeIfPresent(Double.self, forKey: .dealingRangeHigh)
        dealingRangeLow = try c.decodeIfPresent(Double.self, forKey: .dealingRangeLow)
        dealingZone = try c.decodeIfPresent(DealingRangeZone.self, forKey: .dealingZone)
        contributions = try c.decode([StrategyContribution].self, forKey: .contributions)
        intactSwingHighs = (try? c.decodeIfPresent([SwingPivot].self, forKey: .intactSwingHighs)) ?? decodedSwings.filter(\.isHigh)
        intactSwingLows = (try? c.decodeIfPresent([SwingPivot].self, forKey: .intactSwingLows)) ?? decodedSwings.filter { !$0.isHigh }
        liquidityPools = (try? c.decodeIfPresent([LiquidityPoolLevel].self, forKey: .liquidityPools)) ?? []
    }
}

public enum CausalICTDetector {
    /// Strictly causal ICT/SMC analysis evaluated exclusively over `candles[0...endIndex]`.
    /// Zero future leakage: pivots at `p` are only confirmed at `p + swingWing`, FVGs at bar `t`,
    /// BOS/MSS on closed break bar `t`, and Order Blocks from `validFromIndex = breakBarIndex`.
    public static func analyze(
        candles: [Candle],
        upTo endIndex: Int? = nil,
        swingWing: Int = 3,
        weights: [String: Double] = [:],
        enabled: Set<StrategyID> = StrategyID.allSet,
        symbol: String = "",
        marketClass: MarketClass? = nil
    ) -> ICTAnalysis {
        // NOTE: structural primitives (swings, FVG/OB zones, sweeps, EQ) are always computed because
        // Stop loss / Target anchoring, trap detection and chart overlays depend on them. Only the
        // scored StrategyContributions below are hard-gated per `StrategyID`.
        let safeWing = max(1, swingWing)
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= max(safeWing * 2 + 2, 10) else {
            return ICTAnalysis(
                swings: [],
                structureBreaks: [],
                fvgs: [],
                orderBlocks: [],
                liquiditySweeps: [],
                currentStructureBias: .neutral,
                equilibriumPrice: nil,
                dealingRangeHigh: nil,
                dealingRangeLow: nil,
                dealingZone: nil,
                contributions: [],
                intactSwingHighs: [],
                intactSwingLows: []
            )
        }

        // 1. Causal Swing Highs & Lows (confirmed strictly at p + safeWing <= lastIdx)
        var swings: [SwingPivot] = []
        let maxPivotIdx = lastIdx - safeWing
        if maxPivotIdx >= safeWing {
            for p in safeWing...maxPivotIdx {
                let candidateHigh = candles[p].high
                let candidateLow = candles[p].low
                var isHigh = true
                var isLow = true
                for k in (p - safeWing)...(p + safeWing) where k != p {
                    if k < p {
                        // Allow equal prior highs/lows (EQH/EQL liquidity pools) to register on the rightmost plateau bar
                        if candles[k].high > candidateHigh { isHigh = false }
                        if candles[k].low < candidateLow { isLow = false }
                    } else {
                        if candles[k].high >= candidateHigh { isHigh = false }
                        if candles[k].low <= candidateLow { isLow = false }
                    }
                    if !isHigh && !isLow { break }
                }
                let confirmedAt = p + safeWing
                if isHigh {
                    swings.append(SwingPivot(index: p, confirmedAtIndex: confirmedAt, price: candidateHigh, isHigh: true))
                }
                if isLow {
                    swings.append(SwingPivot(index: p, confirmedAtIndex: confirmedAt, price: candidateLow, isHigh: false))
                }
            }
        }

        // 2. Causal Fair Value Gaps (3-bar pattern completed at bar i; strict non-doji displacement candle c1)
        var fvgs: [FairValueGap] = []
        for i in 2...lastIdx {
            let c0 = candles[i - 2]
            let c1 = candles[i - 1]
            let c2 = candles[i]
            if c0.high < c2.low && c1.isStrictlyBullish {
                let top = c2.low
                let bottom = c0.high
                let ceMidpoint = (top + bottom) * 0.5
                var mitigated: Int? = nil
                if i + 1 <= lastIdx {
                    for j in (i + 1)...lastIdx {
                        if candles[j].low <= ceMidpoint {
                            mitigated = j
                            break
                        }
                    }
                }
                fvgs.append(FairValueGap(direction: .long, top: top, bottom: bottom, formedAtIndex: i, mitigatedAtIndex: mitigated))
            } else if c0.low > c2.high && c1.isStrictlyBearish {
                let top = c0.low
                let bottom = c2.high
                let ceMidpoint = (top + bottom) * 0.5
                var mitigated: Int? = nil
                if i + 1 <= lastIdx {
                    for j in (i + 1)...lastIdx {
                        if candles[j].high >= ceMidpoint {
                            mitigated = j
                            break
                        }
                    }
                }
                fvgs.append(FairValueGap(direction: .short, top: top, bottom: bottom, formedAtIndex: i, mitigatedAtIndex: mitigated))
            }
        }

        // 3. Causal BOS / MSS, Order Blocks, Liquidity Sweeps & Intact-Swing Stacks
        // (step bar-by-bar using ONLY already-confirmed swings; strictly prefix-invariant)
        var structureBreaks: [StructureBreak] = []
        var orderBlocks: [OrderBlock] = []
        var sweeps: [LiquiditySweep] = []
        var trendBias: TradeDirection = .neutral
        var intactHighStack: [SwingPivot] = []
        var intactLowStack: [SwingPivot] = []
        var unbrokenCloseHighs: [SwingPivot] = []
        var unbrokenCloseLows: [SwingPivot] = []
        var brokenHighSwingIndices = Set<Int>()
        var brokenLowSwingIndices = Set<Int>()
        var sweptHighSwingIndices = Set<Int>()
        var sweptLowSwingIndices = Set<Int>()
        var swingCursor = 0

        for i in 0...lastIdx {
            while swingCursor < swings.count && swings[swingCursor].confirmedAtIndex <= i {
                let piv = swings[swingCursor]
                if piv.isHigh {
                    intactHighStack.append(piv)
                    unbrokenCloseHighs.append(piv)
                } else {
                    intactLowStack.append(piv)
                    unbrokenCloseLows.append(piv)
                }
                swingCursor += 1
            }

            let bar = candles[i]
            var didEmitBreakOnBar = false

            // Check Liquidity Sweep & bullish BOS/MSS across unbroken confirmed swing highs
            let eligibleCloseHighs = unbrokenCloseHighs.filter { $0.confirmedAtIndex < i && !brokenHighSwingIndices.contains($0.index) }
            if let sweptHigh = eligibleCloseHighs.reversed().first(where: {
                bar.high > $0.price && bar.close < $0.price && !sweptHighSwingIndices.contains($0.index)
            }) {
                sweptHighSwingIndices.insert(sweptHigh.index)
                sweeps.append(
                    LiquiditySweep(
                        reversalDirection: .short,
                        sweptLevel: sweptHigh.price,
                        sweepBarIndex: i,
                        extremePrice: bar.high,
                        pierceDepth: bar.high - sweptHigh.price
                    )
                )
            }
            let newlyBrokenHighs = eligibleCloseHighs.filter { bar.close > $0.price }
            if let primaryBrokenHigh = newlyBrokenHighs.max(by: { $0.price < $1.price }) {
                for bh in newlyBrokenHighs {
                    brokenHighSwingIndices.insert(bh.index)
                }
                unbrokenCloseHighs.removeAll { brokenHighSwingIndices.contains($0.index) }
                didEmitBreakOnBar = true
                let kind: StructureBreakKind = (trendBias == .short) ? .mss : .bos
                structureBreaks.append(
                    StructureBreak(
                        kind: kind,
                        direction: .long,
                        brokenLevel: primaryBrokenHigh.price,
                        breakBarIndex: i,
                        brokenSwingIndex: primaryBrokenHigh.index
                    )
                )
                trendBias = .long

                // Locate causal bullish Order Block: last bearish candle between broken swing and i-1
                if let ob = findOrderBlock(candles: candles, direction: .long, searchStart: max(primaryBrokenHigh.index, i - 10), breakIndex: i, endIndex: lastIdx) {
                    orderBlocks.append(ob)
                }
            }

            // Check Liquidity Sweep & bearish BOS/MSS across unbroken confirmed swing lows
            let eligibleCloseLows = unbrokenCloseLows.filter { $0.confirmedAtIndex < i && !brokenLowSwingIndices.contains($0.index) }
            if let sweptLow = eligibleCloseLows.reversed().first(where: {
                bar.low < $0.price && bar.close > $0.price && !sweptLowSwingIndices.contains($0.index)
            }) {
                sweptLowSwingIndices.insert(sweptLow.index)
                sweeps.append(
                    LiquiditySweep(
                        reversalDirection: .long,
                        sweptLevel: sweptLow.price,
                        sweepBarIndex: i,
                        extremePrice: bar.low,
                        pierceDepth: sweptLow.price - bar.low
                    )
                )
            }
            if !didEmitBreakOnBar {
                let newlyBrokenLows = eligibleCloseLows.filter { bar.close < $0.price }
                if let primaryBrokenLow = newlyBrokenLows.min(by: { $0.price < $1.price }) {
                    for bl in newlyBrokenLows {
                        brokenLowSwingIndices.insert(bl.index)
                    }
                    unbrokenCloseLows.removeAll { brokenLowSwingIndices.contains($0.index) }
                    let kind: StructureBreakKind = (trendBias == .long) ? .mss : .bos
                    structureBreaks.append(
                        StructureBreak(
                            kind: kind,
                            direction: .short,
                            brokenLevel: primaryBrokenLow.price,
                            breakBarIndex: i,
                            brokenSwingIndex: primaryBrokenLow.index
                        )
                    )
                    trendBias = .short

                    if let ob = findOrderBlock(candles: candles, direction: .short, searchStart: max(primaryBrokenLow.index, i - 10), breakIndex: i, endIndex: lastIdx) {
                        orderBlocks.append(ob)
                    }
                }
            }

            // Maintain causal intact-liquidity stacks: once any subsequent bar wicks or closes past a swing, it is broken
            intactHighStack.removeAll { $0.confirmedAtIndex < i && bar.high > $0.price }
            intactLowStack.removeAll { $0.confirmedAtIndex < i && bar.low < $0.price }
        }

        // 4. Premium / Discount 50% Equilibrium anchored to the latest BOS/MSS impulse leg
        // (prevents equilibriumPrice from vanishing in strong trends when latest swing low >= latest swing high)
        var eqPrice: Double? = nil
        var drHigh: Double? = nil
        var drLow: Double? = nil
        var dealingZone: DealingRangeZone? = nil

        var candidateHigh: Double? = nil
        var candidateLow: Double? = nil
        if let latestBreak = structureBreaks.last {
            let legSearchStart = max(0, min(latestBreak.brokenSwingIndex, latestBreak.breakBarIndex - 20))
            if latestBreak.direction == .long {
                let legSwingLow = swings
                    .filter { !$0.isHigh && $0.index >= legSearchStart && $0.index <= latestBreak.breakBarIndex }
                    .map(\.price)
                    .min()
                let legBarLow = candles[legSearchStart...latestBreak.breakBarIndex].map(\.low).min()
                candidateLow = legSwingLow ?? legBarLow
                candidateHigh = candles[latestBreak.breakBarIndex...lastIdx].map(\.high).max()
            } else if latestBreak.direction == .short {
                let legSwingHigh = swings
                    .filter { $0.isHigh && $0.index >= legSearchStart && $0.index <= latestBreak.breakBarIndex }
                    .map(\.price)
                    .max()
                let legBarHigh = candles[legSearchStart...latestBreak.breakBarIndex].map(\.high).max()
                candidateHigh = legSwingHigh ?? legBarHigh
                candidateLow = candles[latestBreak.breakBarIndex...lastIdx].map(\.low).min()
            }
        }
        if candidateHigh == nil || candidateLow == nil || !(candidateHigh! > candidateLow!) {
            let latestHigh = swings.last(where: { $0.isHigh })
            let latestLow = swings.last(where: { !$0.isHigh })
            if let h = latestHigh?.price, let l = latestLow?.price, h > l {
                candidateHigh = h
                candidateLow = l
            } else {
                let recentH = swings.filter(\.isHigh).suffix(3).map(\.price).max()
                let recentL = swings.filter { !$0.isHigh }.suffix(3).map(\.price).min()
                if let h = recentH, let l = recentL, h > l {
                    candidateHigh = h
                    candidateLow = l
                }
            }
        }

        if let h = candidateHigh, let l = candidateLow, h.isFinite, l.isFinite, h > l {
            drHigh = h
            drLow = l
            let eq = (h + l) * 0.5
            eqPrice = eq
            let lastClose = candles[lastIdx].close
            let band = (h - l) * 0.04
            if lastClose < eq - band {
                dealingZone = .discount
            } else if lastClose > eq + band {
                dealingZone = .premium
            } else {
                dealingZone = .equilibrium
            }
        }

        // 5. Build causal StrategyContributions for the current closed bar `lastIdx`
        var contributions: [StrategyContribution] = []
        let lastBar = candles[lastIdx]
        let priceFmt = ChartPricePrecision.resolve(symbol: symbol, marketClass: marketClass, referencePrice: lastBar.close)

        // Canonical 14-bar Wilder RMA ATR computed strictly over 0...lastIdx (exact prefix invariance)
        let rawWilderATR = WilderATRHelper.latestATR(candles: Array(candles[0...lastIdx]), period: 14)
        let resolvedATR = (rawWilderATR != nil && rawWilderATR!.isFinite && rawWilderATR! > 0) ? rawWilderATR! : lastBar.rangeSize
        let causalATR = max(resolvedATR, lastBar.close * 0.0005)
        let proximityLimit = causalATR * 1.25
        let freshDistanceCap = causalATR * 2.50

        // Recent BOS / MSS within last 6 bars
        let freshStructureBreak: StructureBreak?
        if let recentBreak = structureBreaks.last, lastIdx - recentBreak.breakBarIndex <= 6 {
            freshStructureBreak = recentBreak
            let sid: StrategyID = (recentBreak.kind == .mss) ? .ictMss : .ictBos
            if enabled.contains(sid) {
                let age = max(0, lastIdx - recentBreak.breakBarIndex)
                let strength = min(1.0, max(0.55, 1.0 - Double(age) * 0.075))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "ICT \(recentBreak.kind.rawValue)",
                        group: .ictSmc,
                        direction: recentBreak.direction,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "\(recentBreak.kind.rawValue) \(recentBreak.direction.rawValue.uppercased()) closed past swing level \(priceFmt.format(recentBreak.brokenLevel)).",
                        strength: strength
                    )
                )
            }
        } else {
            freshStructureBreak = nil
        }

        // Recent Liquidity Sweep within last 3 bars
        let freshSweep: LiquiditySweep?
        if let recentSweep = sweeps.last, lastIdx - recentSweep.sweepBarIndex <= 3 {
            freshSweep = recentSweep
            let sid: StrategyID = .ictLiquiditySweep
            if enabled.contains(sid) {
                let pierceATR = recentSweep.pierceDepth / max(causalATR, 1e-12)
                let strength = min(1.0, max(0.55, 0.55 + min(1.0, pierceATR / 0.75) * 0.45))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Liquidity Sweep",
                        group: .ictSmc,
                        direction: recentSweep.reversalDirection,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Swept liquidity at \(priceFmt.format(recentSweep.sweptLevel)) and reclaimed inside range.",
                        strength: strength
                    )
                )
            }
        } else {
            freshSweep = nil
        }

        // Independent Bullish & Bearish Active FVG selection (prevents micro opposing FVG shadowing + caps fresh distance at 2.5x ATR)
        if enabled.contains(.ictFvg) {
            func findActiveFVG(direction: TradeDirection) -> (fvg: FairValueGap, distance: Double)? {
                for fvg in fvgs.reversed() where fvg.direction == direction {
                    let age = lastIdx - fvg.formedAtIndex
                    guard age >= 0 && age <= 18 else { continue }
                    let distanceToZone: Double
                    if lastBar.close > fvg.top {
                        distanceToZone = lastBar.close - fvg.top
                    } else if lastBar.close < fvg.bottom {
                        distanceToZone = fvg.bottom - lastBar.close
                    } else {
                        distanceToZone = 0.0
                    }
                    if fvg.isUnmitigated {
                        let isFresh = age <= 4 && distanceToZone <= freshDistanceCap
                        let isNear = distanceToZone <= proximityLimit
                        if isFresh || isNear {
                            return (fvg, distanceToZone)
                        }
                    } else if let mit = fvg.mitigatedAtIndex, lastIdx - mit <= 2 {
                        let rejecting = (fvg.direction == .long && lastBar.close >= fvg.bottom && distanceToZone <= proximityLimit) ||
                            (fvg.direction == .short && lastBar.close <= fvg.top && distanceToZone <= proximityLimit)
                        if rejecting {
                            return (fvg, distanceToZone)
                        }
                    }
                }
                return nil
            }

            let sid: StrategyID = .ictFvg
            for dir in [TradeDirection.long, TradeDirection.short] {
                if let hit = findActiveFVG(direction: dir) {
                    let distRatio = hit.distance / max(freshDistanceCap, 1e-12)
                    let strength = min(1.0, max(0.5, 1.0 - distRatio * 0.5))
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: hit.fvg.direction == .long ? "Bullish FVG" : "Bearish FVG",
                            group: .ictSmc,
                            direction: hit.fvg.direction,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Active \(hit.fvg.direction.rawValue) Fair Value Gap [\(priceFmt.format(hit.fvg.bottom)) - \(priceFmt.format(hit.fvg.top))].",
                            strength: strength
                        )
                    )
                }
            }
        }

        // Independent Bullish & Bearish Active Order Block selection (prevents opposing OB shadowing + caps fresh distance at 2.5x ATR)
        if enabled.contains(.ictOrderBlock) {
            func findActiveOB(direction: TradeDirection) -> (ob: OrderBlock, distance: Double)? {
                for ob in orderBlocks.reversed() where ob.direction == direction {
                    let age = lastIdx - ob.validFromIndex
                    guard age >= 0 && age <= 25, ob.isUnmitigated else { continue }
                    let distanceToZone: Double
                    if lastBar.close > ob.top {
                        distanceToZone = lastBar.close - ob.top
                    } else if lastBar.close < ob.bottom {
                        distanceToZone = ob.bottom - lastBar.close
                    } else {
                        distanceToZone = 0.0
                    }
                    let nearZone: Bool
                    if ob.direction == .long {
                        nearZone = lastBar.close >= ob.bottom &&
                            (lastBar.low <= ob.top + causalATR * 0.25 || distanceToZone <= proximityLimit)
                    } else {
                        nearZone = lastBar.close <= ob.top &&
                            (lastBar.high >= ob.bottom - causalATR * 0.25 || distanceToZone <= proximityLimit)
                    }
                    let isFresh = age <= 4 && distanceToZone <= freshDistanceCap
                    if isFresh || nearZone {
                        return (ob, distanceToZone)
                    }
                }
                return nil
            }

            let sid: StrategyID = .ictOrderBlock
            for dir in [TradeDirection.long, TradeDirection.short] {
                if let hit = findActiveOB(direction: dir) {
                    let distRatio = hit.distance / max(freshDistanceCap, 1e-12)
                    let strength = min(1.0, max(0.5, 1.0 - distRatio * 0.5))
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: hit.ob.direction == .long ? "Bullish Order Block" : "Bearish Order Block",
                            group: .ictSmc,
                            direction: hit.ob.direction,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Institutional \(hit.ob.direction.rawValue) OB [\(priceFmt.format(hit.ob.bottom)) - \(priceFmt.format(hit.ob.top))].",
                            strength: strength
                        )
                    )
                }
            }
        }

        // Premium / Discount Equilibrium — avoid emitting standalone EQ against an opposing fresh BOS/MSS without a sweep
        if let zone = dealingZone, let eq = eqPrice, let h = drHigh, let l = drLow, h > l {
            let halfRange = (h - l) * 0.5
            let depthRatio = min(1.0, max(0.0, abs(lastBar.close - eq) / max(halfRange, 1e-12)))
            let eqStrength = min(1.0, max(0.55, 0.55 + depthRatio * 0.45))

            if zone == .discount {
                let opposesFreshBreak = (freshStructureBreak?.direction == .short) && (freshSweep?.reversalDirection != .long)
                if !opposesFreshBreak && enabled.contains(.ictDiscountEq) {
                    let sid: StrategyID = .ictDiscountEq
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: "Discount (<50% EQ)",
                            group: .ictSmc,
                            direction: .long,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Price trading in discount below 50% equilibrium (\(priceFmt.format(eq))).",
                            strength: eqStrength
                        )
                    )
                }
            } else if zone == .premium {
                let opposesFreshBreak = (freshStructureBreak?.direction == .long) && (freshSweep?.reversalDirection != .short)
                if !opposesFreshBreak && enabled.contains(.ictPremiumEq) {
                    let sid: StrategyID = .ictPremiumEq
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: "Premium (>50% EQ)",
                            group: .ictSmc,
                            direction: .short,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Price trading in premium above 50% equilibrium (\(priceFmt.format(eq))).",
                            strength: eqStrength
                        )
                    )
                }
            }
        }

        let liquidityPools = CausalLiquidityPoolDetector.detect(
            candles: candles,
            upTo: lastIdx,
            intactSwingHighs: intactHighStack,
            intactSwingLows: intactLowStack,
            atr: causalATR,
            marketClass: marketClass
        )

        return ICTAnalysis(
            swings: swings,
            structureBreaks: structureBreaks,
            fvgs: fvgs,
            orderBlocks: orderBlocks,
            liquiditySweeps: sweeps,
            currentStructureBias: trendBias,
            equilibriumPrice: eqPrice,
            dealingRangeHigh: drHigh,
            dealingRangeLow: drLow,
            dealingZone: dealingZone,
            contributions: contributions,
            intactSwingHighs: intactHighStack,
            intactSwingLows: intactLowStack,
            liquidityPools: liquidityPools
        )
    }

    private static func findOrderBlock(
        candles: [Candle],
        direction: TradeDirection,
        searchStart: Int,
        breakIndex: Int,
        endIndex: Int
    ) -> OrderBlock? {
        guard breakIndex > 1, searchStart < breakIndex else { return nil }
        var originIdx: Int? = nil
        for idx in stride(from: breakIndex - 1, through: max(0, searchStart), by: -1) {
            if direction == .long && candles[idx].isStrictlyBearish {
                originIdx = idx
                break
            }
            if direction == .short && candles[idx].isStrictlyBullish {
                originIdx = idx
                break
            }
        }
        guard let origin = originIdx else { return nil }
        let obBar = candles[origin]

        // Check mitigation strictly AFTER breakIndex up to endIndex
        var mitigated: Int? = nil
        if breakIndex + 1 <= endIndex {
            for j in (breakIndex + 1)...endIndex {
                if direction == .long && candles[j].close < obBar.low {
                    mitigated = j
                    break
                }
                if direction == .short && candles[j].close > obBar.high {
                    mitigated = j
                    break
                }
            }
        }

        return OrderBlock(
            direction: direction,
            top: obBar.high,
            bottom: obBar.low,
            originBarIndex: origin,
            validFromIndex: breakIndex,
            mitigatedAtIndex: mitigated
        )
    }
}
