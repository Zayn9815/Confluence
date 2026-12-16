import Foundation

public enum TradeLevelCalculator {
    /// Code owns ALL numeric levels: Entry Zone, Stop Loss (either Structure/ATR or Fixed % Ratio),
    /// TP1, optional TP2, % risk, % gain, and exact R:R.
    public static func calculate(
        direction: TradeDirection,
        candles: [Candle],
        ict: ICTAnalysis,
        htfICT: ICTAnalysis?,
        atr: Double,
        minimumRiskReward: Double,
        mode: TradeLevelMode = .structureATR,
        fixedStopLossPercent: Double = 1.0,
        fixedTP1Percent: Double = 2.0,
        fixedTP2Percent: Double = 3.5,
        enableTP2Target: Bool = true,
        timeframe: Timeframe = .h1,
        marketClass: MarketClass = .forex,
        entryMode: EntryMode = .marketBracket
    ) -> TradeLevels? {
        guard direction == .long || direction == .short,
              let lastBar = candles.last,
              lastBar.close.isFinite,
              lastBar.close > 0,
              lastBar.low.isFinite, lastBar.low > 0,
              lastBar.high.isFinite, lastBar.high >= lastBar.low
        else { return nil }

        let validATR = (atr.isFinite && atr > 0) ? atr : 0.0
        let safeATR = max(validATR, lastBar.close * 0.0005, Double.leastNormalMagnitude)
        let close = lastBar.close

        let entryZoneScale: Double
        switch timeframe {
        case .m15: entryZoneScale = 0.90
        case .m30: entryZoneScale = 0.95
        case .h1: entryZoneScale = 1.00
        case .h4: entryZoneScale = 1.08
        case .d1: entryZoneScale = 1.15
        }

        let lastBarIndex = max(0, candles.count - 1)
        // Entry Zone anchored via `.marketBracket` (default) or `.pullbackToZone` (unmitigated FVG/OB 0.25–1.25 ATR behind close)
        let entryLow: Double
        let entryHigh: Double
        var pullbackZoneSLAnchor: Double? = nil

        if mode == .fixedPercent {
            let safeFixedSL = fixedStopLossPercent.isFinite ? fixedStopLossPercent : 1.0
            let slFrac = min(max(0.05, safeFixedSL), 95.0) / 100.0
            let spreadPad = min(safeATR * 0.12, close * min(0.0005, slFrac * 0.45))
            entryLow = close - spreadPad
            entryHigh = close + spreadPad
        } else if entryMode == .pullbackToZone {
            let minPullbackDist = safeATR * 0.25
            let maxPullbackDist = safeATR * 1.25
            if direction == .long {
                var candidates: [(bottom: Double, top: Double, dist: Double)] = []
                for fvg in ict.fvgs where fvg.direction == .long && fvg.isUnmitigated && (lastBarIndex - fvg.formedAtIndex) <= 24 {
                    guard fvg.bottom.isFinite, fvg.top.isFinite, fvg.bottom > 0, fvg.top > fvg.bottom else { continue }
                    let dist = close - fvg.top
                    if dist >= minPullbackDist && dist <= maxPullbackDist {
                        candidates.append((fvg.bottom, fvg.top, dist))
                    }
                }
                for ob in ict.orderBlocks where ob.direction == .long && ob.isUnmitigated && (lastBarIndex - ob.validFromIndex) <= 25 {
                    guard ob.bottom.isFinite, ob.top.isFinite, ob.bottom > 0, ob.top > ob.bottom else { continue }
                    let dist = close - ob.top
                    if dist >= minPullbackDist && dist <= maxPullbackDist {
                        candidates.append((ob.bottom, ob.top, dist))
                    }
                }
                if let nearest = candidates.min(by: { $0.dist < $1.dist }) {
                    entryHigh = nearest.top
                    entryLow = max(nearest.bottom, nearest.top - safeATR * 0.50 * entryZoneScale)
                    pullbackZoneSLAnchor = nearest.bottom
                } else {
                    entryLow = close - safeATR * 0.25 * entryZoneScale
                    entryHigh = close + safeATR * 0.10 * entryZoneScale
                }
            } else {
                var candidates: [(bottom: Double, top: Double, dist: Double)] = []
                for fvg in ict.fvgs where fvg.direction == .short && fvg.isUnmitigated && (lastBarIndex - fvg.formedAtIndex) <= 24 {
                    guard fvg.bottom.isFinite, fvg.top.isFinite, fvg.bottom > 0, fvg.top > fvg.bottom else { continue }
                    let dist = fvg.bottom - close
                    if dist >= minPullbackDist && dist <= maxPullbackDist {
                        candidates.append((fvg.bottom, fvg.top, dist))
                    }
                }
                for ob in ict.orderBlocks where ob.direction == .short && ob.isUnmitigated && (lastBarIndex - ob.validFromIndex) <= 25 {
                    guard ob.bottom.isFinite, ob.top.isFinite, ob.bottom > 0, ob.top > ob.bottom else { continue }
                    let dist = ob.bottom - close
                    if dist >= minPullbackDist && dist <= maxPullbackDist {
                        candidates.append((ob.bottom, ob.top, dist))
                    }
                }
                if let nearest = candidates.min(by: { $0.dist < $1.dist }) {
                    entryLow = nearest.bottom
                    entryHigh = min(nearest.top, nearest.bottom + safeATR * 0.50 * entryZoneScale)
                    pullbackZoneSLAnchor = nearest.top
                } else {
                    entryLow = close - safeATR * 0.10 * entryZoneScale
                    entryHigh = close + safeATR * 0.25 * entryZoneScale
                }
            }
        } else if direction == .long {
            if let fvg = ict.fvgs.last(where: {
                $0.direction == .long
                && $0.isUnmitigated
                && (lastBarIndex - $0.formedAtIndex) <= 24
                && $0.top <= close * 1.005
                && $0.bottom <= close + safeATR * 0.15 * entryZoneScale
                && (close - $0.top) <= safeATR * 1.5
            }) {
                entryLow = min(close, max(fvg.bottom, close - safeATR * 0.6 * entryZoneScale))
                entryHigh = min(max(fvg.top, close), close + safeATR * 0.15 * entryZoneScale)
            } else {
                entryLow = close - safeATR * 0.25 * entryZoneScale
                entryHigh = close + safeATR * 0.10 * entryZoneScale
            }
        } else {
            if let fvg = ict.fvgs.last(where: {
                $0.direction == .short
                && $0.isUnmitigated
                && (lastBarIndex - $0.formedAtIndex) <= 24
                && $0.bottom >= close * 0.995
                && $0.top >= close - safeATR * 0.15 * entryZoneScale
                && ($0.bottom - close) <= safeATR * 1.5
            }) {
                entryLow = max(min(fvg.bottom, close), close - safeATR * 0.15 * entryZoneScale)
                entryHigh = max(close, min(fvg.top, close + safeATR * 0.6 * entryZoneScale))
            } else {
                entryLow = close - safeATR * 0.10 * entryZoneScale
                entryHigh = close + safeATR * 0.25 * entryZoneScale
            }
        }
        let orderedLow = min(entryLow, entryHigh)
        let orderedHigh = max(entryLow, entryHigh)
        let entryMid = (orderedLow + orderedHigh) * 0.5
        guard entryMid.isFinite, entryMid > 0 else { return nil }
        let minStopEps = max(Double.leastNormalMagnitude, entryMid * 1e-12)

        // Fixed % Ratio Mode (exact SL%, TP1%, and optional TP2% around entryMid)
        if mode == .fixedPercent {
            let safeFixedSL = fixedStopLossPercent.isFinite ? fixedStopLossPercent : 1.0
            let safeFixedTP1 = fixedTP1Percent.isFinite ? fixedTP1Percent : 2.0
            let safeFixedTP2 = fixedTP2Percent.isFinite ? fixedTP2Percent : 3.5

            let slFrac = min(max(0.05, safeFixedSL), 95.0) / 100.0
            let tp1Frac = min(max(0.10, safeFixedTP1), 95.0) / 100.0
            let tp2Frac = min(max(tp1Frac, safeFixedTP2 / 100.0), 0.95)

            let stopLoss: Double
            let tp1: Double
            let tp2: Double
            if direction == .long {
                stopLoss = entryMid * (1.0 - slFrac)
                tp1 = entryMid * (1.0 + tp1Frac)
                tp2 = enableTP2Target ? entryMid * (1.0 + tp2Frac) : tp1
            } else {
                stopLoss = entryMid * (1.0 + slFrac)
                tp1 = entryMid * (1.0 - tp1Frac)
                tp2 = enableTP2Target ? entryMid * (1.0 - tp2Frac) : tp1
            }

            let riskDistance = abs(entryMid - stopLoss)
            guard riskDistance.isFinite, riskDistance > minStopEps else { return nil }
            let geometryValid = direction == .long
                ? (stopLoss > 0 && stopLoss < orderedLow && orderedHigh < tp1)
                : (tp1 > 0 && tp1 < orderedLow && orderedHigh < stopLoss)
            guard geometryValid else { return nil }
            let exactRR1 = tp1Frac / slFrac
            let exactRR2 = enableTP2Target ? (tp2Frac / slFrac) : exactRR1
            guard exactRR1.isFinite, exactRR2.isFinite else { return nil }

            return TradeLevels(
                entryLow: orderedLow,
                entryHigh: orderedHigh,
                entryMid: entryMid,
                stopLoss: stopLoss,
                tp1: tp1,
                tp2: tp2,
                riskPercent: slFrac * 100.0,
                reward1Percent: tp1Frac * 100.0,
                reward2Percent: (enableTP2Target ? tp2Frac : tp1Frac) * 100.0,
                riskRewardRatio: exactRR1,
                tp2RiskRewardRatio: exactRR2,
                isTP2Enabled: enableTP2Target
            )
        }

        // Structure / ATR Mode (Default) — exhaustive timeframe scaling + friction-aware SL floor
        let atrBufferMult: Double
        let atrTP2Multiplier: Double
        switch timeframe {
        case .m15:
            atrBufferMult = 0.22
            atrTP2Multiplier = 8.0
        case .m30:
            atrBufferMult = 0.25
            atrTP2Multiplier = 9.0
        case .h1:
            atrBufferMult = 0.28
            atrTP2Multiplier = 10.0
        case .h4:
            atrBufferMult = 0.32
            atrTP2Multiplier = 11.0
        case .d1:
            atrBufferMult = 0.35
            atrTP2Multiplier = 12.0
        }

        // Friction-aware micro-SL floor: guarantees round-trip friction never exceeds 0.125R
        let frictionStopFloor = entryMid * (marketClass.defaultRoundTripCostBps / 10_000.0) * 8.0
        let minStopDist = max(safeATR * 0.65, frictionStopFloor)

        let stopLoss: Double
        let atrBuffer = safeATR * atrBufferMult
        let maxAnchorDist = safeATR * 2.0
        if direction == .long {
            let recentSwingLow = ict.intactSwingLows.reversed().first(where: {
                !$0.isHigh && $0.price.isFinite && $0.price < entryMid && (entryMid - $0.price) <= maxAnchorDist
            })?.price
            let recentOBLow = ict.orderBlocks.reversed().first(where: {
                $0.direction == .long && $0.isUnmitigated && $0.bottom.isFinite && $0.bottom < entryMid && (entryMid - $0.bottom) <= maxAnchorDist
            })?.bottom
            let boundedLastLow: Double? = (lastBar.low < entryMid && (entryMid - lastBar.low) <= maxAnchorDist) ? lastBar.low : nil
            let boundedPullbackLow: Double? = pullbackZoneSLAnchor.flatMap {
                ($0.isFinite && $0 < entryMid && (entryMid - $0) <= maxAnchorDist) ? $0 : nil
            }
            let fallbackAnchor = max(min(lastBar.low, entryMid), entryMid - maxAnchorDist)
            let structuralAnchor = [recentSwingLow, recentOBLow, boundedLastLow, boundedPullbackLow].compactMap { $0 }.min() ?? fallbackAnchor
            let rawSL = structuralAnchor - atrBuffer
            stopLoss = max(min(rawSL, entryMid - minStopDist), entryMid * 0.05)
        } else {
            let recentSwingHigh = ict.intactSwingHighs.reversed().first(where: {
                $0.isHigh && $0.price.isFinite && $0.price > entryMid && ($0.price - entryMid) <= maxAnchorDist
            })?.price
            let recentOBHigh = ict.orderBlocks.reversed().first(where: {
                $0.direction == .short && $0.isUnmitigated && $0.top.isFinite && $0.top > entryMid && ($0.top - entryMid) <= maxAnchorDist
            })?.top
            let boundedLastHigh: Double? = (lastBar.high > entryMid && (lastBar.high - entryMid) <= maxAnchorDist) ? lastBar.high : nil
            let boundedPullbackHigh: Double? = pullbackZoneSLAnchor.flatMap {
                ($0.isFinite && $0 > entryMid && ($0 - entryMid) <= maxAnchorDist) ? $0 : nil
            }
            let fallbackAnchor = min(max(lastBar.high, entryMid), entryMid + maxAnchorDist)
            let structuralAnchor = [recentSwingHigh, recentOBHigh, boundedLastHigh, boundedPullbackHigh].compactMap { $0 }.max() ?? fallbackAnchor
            let rawSL = structuralAnchor + atrBuffer
            stopLoss = max(rawSL, entryMid + minStopDist)
        }

        let riskDistance = abs(entryMid - stopLoss)
        guard riskDistance.isFinite, riskDistance > minStopEps else { return nil }

        // Sane R:R & timeframe-scaled ATR ceilings prevent unrealistic distant targets
        let sanitizedMinRR = minimumRiskReward.isFinite ? minimumRiskReward : 2.0
        let minRR = max(min(sanitizedMinRR, 10.0), 1.0)
        // Account for round-trip trading friction so TP1 clears net R:R honestly
        let frictionDist = entryMid * (marketClass.defaultRoundTripCostBps / 10_000.0)
        let minTargetDist = riskDistance * minRR + frictionDist
        let maxTP1RR: Double
        let maxTP2RR: Double
        if timeframe == .m15 || timeframe == .m30 {
            maxTP1RR = max(minRR, 2.25)
            maxTP2RR = max(minRR * 1.5, 3.25)
        } else {
            maxTP1RR = min(max(minRR * 1.6, 3.5), 4.0)
            maxTP2RR = min(max(minRR * 2.2, 4.5), 6.0)
        }
        let maxTP1Dist = max(minTargetDist, min(riskDistance * max(maxTP1RR, minRR), safeATR * (atrTP2Multiplier * 0.7)))
        let maxTP2Dist = max(minTargetDist * 1.25, min(riskDistance * maxTP2RR, safeATR * atrTP2Multiplier))
        let defaultTP2Dist = min(maxTP2Dist, riskDistance * max(minRR * 1.65, 3.3))

        let tp1: Double
        let tp2: Double
        // Lower blocking-swing detection floor from 1.25R to 0.50R across BOTH entry & HTF intact swings
        let blockingFloorDist = riskDistance * 0.50

        if direction == .long {
            let minTP1Price = max(entryMid + blockingFloorDist, orderedHigh + minStopEps)
            let entryIntactHighs = ict.intactSwingHighs
                .filter { $0.isHigh && $0.price.isFinite && $0.price >= minTP1Price }
                .map(\.price)
            let htfIntactHighs = (htfICT?.intactSwingHighs ?? [])
                .filter { $0.isHigh && $0.price.isFinite && $0.price >= minTP1Price }
                .map(\.price)
            let allOpposingHighs = (entryIntactHighs + htfIntactHighs).sorted()
            let htfTP2Highs = htfIntactHighs.filter { $0 > entryMid + minTargetDist }.sorted()

            let entryPoolHighs = ict.liquidityPools
                .filter { $0.isIntact && $0.kind.isBuySide && $0.price.isFinite && $0.price >= minTP1Price }
                .map(\.price)
            let htfPoolHighs = (htfICT?.liquidityPools ?? [])
                .filter { $0.isIntact && $0.kind.isBuySide && $0.price.isFinite && $0.price >= minTP1Price }
                .map(\.price)
            let allPoolHighs = (entryPoolHighs + htfPoolHighs).sorted()

            // Respect real unbroken opposing liquidity (entry + HTF): anchor honestly to any intact swing >= 0.50R ahead
            // and strictly above the entry zone top so the R:R gate filters obstructed entries without inverting geometry.
            // Intact liquidity pools serve strictly as fallback target magnets when no intact swing lies in [minTargetDist, maxTP1Dist].
            let blockingSwing = allOpposingHighs.first(where: { $0 >= minTP1Price && $0 < entryMid + minTargetDist })
            let tp1SwingCandidate = allOpposingHighs.first(where: { $0 >= max(entryMid + minTargetDist, minTP1Price) && $0 <= entryMid + maxTP1Dist })
            let tp1PoolCandidate = allPoolHighs.first(where: { $0 >= max(entryMid + minTargetDist, minTP1Price) && $0 <= entryMid + maxTP1Dist })
            let tp1Candidate = tp1SwingCandidate ?? tp1PoolCandidate
            tp1 = max(blockingSwing ?? tp1Candidate ?? (entryMid + minTargetDist), minTP1Price)

            if enableTP2Target {
                let tp2Min = tp1 + riskDistance * 0.5
                let tp2Max = entryMid + maxTP2Dist
                let tp2Candidate = htfTP2Highs.first(where: { $0 >= tp2Min && $0 <= tp2Max })
                    ?? allOpposingHighs.first(where: { $0 >= tp2Min && $0 <= tp2Max })
                    ?? allPoolHighs.first(where: { $0 >= tp2Min && $0 <= tp2Max })
                let rawTP2 = tp2Candidate ?? max(tp2Min, entryMid + defaultTP2Dist)
                tp2 = min(rawTP2, max(tp2Min, tp2Max))
            } else {
                tp2 = tp1
            }
        } else {
            let shortFloor = entryMid * 0.05
            guard shortFloor < orderedLow - minStopEps else { return nil }
            let maxTP1Price = min(entryMid - blockingFloorDist, orderedLow - minStopEps)

            let entryIntactLows = ict.intactSwingLows
                .filter { !$0.isHigh && $0.price.isFinite && $0.price <= maxTP1Price && $0.price >= shortFloor }
                .map(\.price)
            let htfIntactLows = (htfICT?.intactSwingLows ?? [])
                .filter { !$0.isHigh && $0.price.isFinite && $0.price <= maxTP1Price && $0.price >= shortFloor }
                .map(\.price)
            let allOpposingLows = (entryIntactLows + htfIntactLows).sorted(by: >)
            let htfTP2Lows = htfIntactLows.filter { $0 < entryMid - minTargetDist }.sorted(by: >)

            let entryPoolLows = ict.liquidityPools
                .filter { $0.isIntact && !$0.kind.isBuySide && $0.price.isFinite && $0.price <= maxTP1Price && $0.price >= shortFloor }
                .map(\.price)
            let htfPoolLows = (htfICT?.liquidityPools ?? [])
                .filter { $0.isIntact && !$0.kind.isBuySide && $0.price.isFinite && $0.price <= maxTP1Price && $0.price >= shortFloor }
                .map(\.price)
            let allPoolLows = (entryPoolLows + htfPoolLows).sorted(by: >)

            let blockingSwing = allOpposingLows.first(where: { $0 <= maxTP1Price && $0 > entryMid - minTargetDist })
            let tp1SwingCandidate = allOpposingLows.first(where: { $0 <= min(entryMid - minTargetDist, maxTP1Price) && $0 >= entryMid - maxTP1Dist })
            let tp1PoolCandidate = allPoolLows.first(where: { $0 <= min(entryMid - minTargetDist, maxTP1Price) && $0 >= entryMid - maxTP1Dist })
            let tp1Candidate = tp1SwingCandidate ?? tp1PoolCandidate
            tp1 = min(max(blockingSwing ?? tp1Candidate ?? (entryMid - minTargetDist), shortFloor), orderedLow - minStopEps)

            if enableTP2Target {
                let tp2Min = max(tp1 - riskDistance * 0.5, shortFloor)
                let tp2Max = max(entryMid - maxTP2Dist, shortFloor)
                let tp2Candidate = htfTP2Lows.first(where: { $0 <= tp2Min && $0 >= tp2Max })
                    ?? allOpposingLows.first(where: { $0 <= tp2Min && $0 >= tp2Max })
                    ?? allPoolLows.first(where: { $0 <= tp2Min && $0 >= tp2Max })
                let rawTP2 = tp2Candidate ?? min(tp2Min, entryMid - defaultTP2Dist)
                tp2 = max(shortFloor, min(tp1, max(rawTP2, min(tp2Min, tp2Max))))
            } else {
                tp2 = tp1
            }
        }

        let geometryValid = direction == .long
            ? (stopLoss > 0 && stopLoss < orderedLow && orderedHigh < tp1)
            : (tp1 > 0 && tp1 < orderedLow && orderedHigh < stopLoss)
        guard geometryValid else { return nil }

        let reward1Dist = abs(tp1 - entryMid)
        let reward2Dist = abs(tp2 - entryMid)
        guard reward1Dist.isFinite, reward2Dist.isFinite else { return nil }

        let riskPct = (riskDistance / entryMid) * 100.0
        let reward1Pct = (reward1Dist / entryMid) * 100.0
        let reward2Pct = (reward2Dist / entryMid) * 100.0
        let rr1 = reward1Dist / riskDistance
        let rr2 = reward2Dist / riskDistance
        guard riskPct.isFinite, reward1Pct.isFinite, reward2Pct.isFinite, rr1.isFinite, rr2.isFinite else { return nil }

        return TradeLevels(
            entryLow: orderedLow,
            entryHigh: orderedHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: riskPct,
            reward1Percent: reward1Pct,
            reward2Percent: reward2Pct,
            riskRewardRatio: rr1,
            tp2RiskRewardRatio: rr2,
            isTP2Enabled: enableTP2Target
        )
    }

    /// Synthesizes deterministic ATR-anchored Entry Zone / SL / TP1 / TP2 for any actionable `BehavioralTrap`
    /// so Trap Alerts always have concrete auditable trade levels for automatic Journal tracking.
    public static func synthesizeTrapLevels(
        trap: BehavioralTrap,
        candles: [Candle],
        atr: Double,
        marketClass: MarketClass,
        timeframe: Timeframe,
        enableTP2Target: Bool = true,
        maxStopLossPercent: Double? = nil
    ) -> TradeLevels? {
        guard trap.level.isFinite, trap.level > 0,
              trap.extremePrice.isFinite, trap.extremePrice > 0
        else { return nil }

        let direction = trap.direction.institutionalDirection
        guard direction == .long || direction == .short else { return nil }

        let refClose: Double = {
            if let last = candles.last, last.close.isFinite, last.close > 0 {
                return last.close
            }
            return trap.level
        }()

        let validATR = (atr.isFinite && atr > 0) ? atr : (candles.last?.rangeSize ?? (refClose * 0.002))
        let safeATR = max(validATR, refClose * 0.0005, Double.leastNormalMagnitude)

        let atrBufferMult: Double
        let atrTP2Multiplier: Double
        switch timeframe {
        case .m15:
            atrBufferMult = 0.22
            atrTP2Multiplier = 8.0
        case .m30:
            atrBufferMult = 0.25
            atrTP2Multiplier = 9.0
        case .h1:
            atrBufferMult = 0.28
            atrTP2Multiplier = 10.0
        case .h4:
            atrBufferMult = 0.32
            atrTP2Multiplier = 11.0
        case .d1:
            atrBufferMult = 0.35
            atrTP2Multiplier = 12.0
        }

        let atrBuffer = safeATR * atrBufferMult
        let clampedTrapRef = min(refClose + safeATR * 0.45, max(refClose - safeATR * 0.45, trap.level))
        let entryLow: Double
        let entryHigh: Double
        if direction == .long {
            entryLow = min(refClose, clampedTrapRef) - safeATR * 0.15
            entryHigh = max(refClose, clampedTrapRef) + safeATR * 0.10
        } else {
            entryLow = min(refClose, clampedTrapRef) - safeATR * 0.10
            entryHigh = max(refClose, clampedTrapRef) + safeATR * 0.15
        }
        let orderedLow = max(min(entryLow, entryHigh), refClose * 0.05)
        let orderedHigh = max(entryLow, entryHigh)
        let entryMid = (orderedLow + orderedHigh) * 0.5
        guard entryMid.isFinite, entryMid > 0 else { return nil }
        let minStopEps = max(Double.leastNormalMagnitude, entryMid * 1e-12)
        let frictionDist = entryMid * (marketClass.defaultRoundTripCostBps / 10_000.0)
        let frictionStopFloor = frictionDist * 8.0
        let minStopDist = max(safeATR * 0.65, frictionStopFloor)
        let tightenedMinDist = max(safeATR * 0.35, frictionStopFloor)

        let resolvedMaxSL = (maxStopLossPercent != nil && maxStopLossPercent!.isFinite && maxStopLossPercent! > 0)
            ? maxStopLossPercent!
            : marketClass.defaultMaxStopLossPercent
        let maxSLFraction = max(0.005, resolvedMaxSL / 100.0)
        let stopLoss: Double
        if direction == .long {
            let rawSL = min(trap.extremePrice - atrBuffer, entryMid - minStopDist)
            let floorSL = max(entryMid * (1.0 - maxSLFraction), entryMid * 0.05)
            let tightened = min(entryMid - tightenedMinDist, max(rawSL, floorSL))
            stopLoss = max(tightened, floorSL)
        } else {
            let rawSL = max(trap.extremePrice + atrBuffer, entryMid + minStopDist)
            let capSL = entryMid * (1.0 + maxSLFraction)
            let tightened = max(entryMid + tightenedMinDist, min(rawSL, capSL))
            stopLoss = min(tightened, capSL)
        }

        let riskDistance = abs(entryMid - stopLoss)
        guard riskDistance.isFinite, riskDistance > minStopEps else { return nil }

        let maxTP1RR: Double = (timeframe == .m15 || timeframe == .m30) ? 2.25 : 3.5
        let maxTP2RR: Double = (timeframe == .m15 || timeframe == .m30) ? 3.25 : 4.5
        let tp1Floor = riskDistance * 1.5 + frictionDist
        let tp1Dist = max(tp1Floor, min(max(riskDistance * 2.0 + frictionDist, safeATR * 1.2), min(riskDistance * maxTP1RR + frictionDist, safeATR * (atrTP2Multiplier * 0.7))))
        let tp2Dist = max(tp1Dist + riskDistance * 0.5, min(max(tp1Dist + riskDistance * 0.5, riskDistance * min(3.2, maxTP2RR)), min(riskDistance * maxTP2RR, safeATR * atrTP2Multiplier)))

        let tp1: Double
        let tp2: Double
        if direction == .long {
            tp1 = entryMid + tp1Dist
            tp2 = enableTP2Target ? (entryMid + max(tp2Dist, tp1Dist + riskDistance * 0.5)) : tp1
        } else {
            let floor = entryMid * 0.05
            tp1 = max(floor, entryMid - tp1Dist)
            tp2 = enableTP2Target ? max(floor, min(tp1, entryMid - max(tp2Dist, tp1Dist + riskDistance * 0.5))) : tp1
        }

        let reward1Dist = abs(tp1 - entryMid)
        let reward2Dist = abs(tp2 - entryMid)
        let riskPct = (riskDistance / entryMid) * 100.0
        let reward1Pct = (reward1Dist / entryMid) * 100.0
        let reward2Pct = (reward2Dist / entryMid) * 100.0
        let rr1 = reward1Dist / riskDistance
        let rr2 = reward2Dist / riskDistance
        guard riskPct.isFinite, reward1Pct.isFinite, reward2Pct.isFinite, rr1.isFinite, rr2.isFinite else { return nil }

        return TradeLevels(
            entryLow: orderedLow,
            entryHigh: orderedHigh,
            entryMid: entryMid,
            stopLoss: stopLoss,
            tp1: tp1,
            tp2: tp2,
            riskPercent: riskPct,
            reward1Percent: reward1Pct,
            reward2Percent: reward2Pct,
            riskRewardRatio: rr1,
            tp2RiskRewardRatio: rr2,
            isTP2Enabled: enableTP2Target
        )
    }
}
