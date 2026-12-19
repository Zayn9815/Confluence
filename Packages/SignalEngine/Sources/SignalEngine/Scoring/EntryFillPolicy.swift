import Foundation

/// Outcome of evaluating a price or candle against a setup's bounded entry band.
public enum EntryFillDecision: Sendable, Equatable {
    /// Valid fill strictly inside the bounded two-sided entry zone.
    /// `slippageR` is signed slippage in planned-R units relative to `entryPrice`
    /// (`> 0` unfavorable slippage away from entry toward TP, `< 0` favorable price improvement).
    case fill(price: Double, slippageR: Double)
    /// Price gapped/moved past the adverse tolerance floor/ceiling (falling knife or already stopped out).
    case invalidatedPreEntry
    /// Price remains on the TP side of the entry zone awaiting pullback.
    case pending
}

/// Shared bounded two-sided Entry-Zone fill policy & unified 50/50 Partial-TP accounting
/// used identically by BOTH `SignalJournalEngine` and `PassiveOutcomeEvaluator`.
///
/// **Hard Invariants:**
/// - `plannedRisk = abs(entryPrice - stopLoss)` is fixed at setup creation; `1R` NEVER shrinks to `abs(fillPrice - stopLoss)`.
/// - `adverseTolerance = 0.10 * plannedRisk`.
/// - **LONG:** valid fill only if `max(entryLow - adverseTolerance, stopLoss.nextUp) <= price <= entryHigh`.
///   If `price < adverseFloor` (or `bar.open < adverseFloor`), returns `.invalidatedPreEntry`.
///   If `price > entryHigh`, returns `.pending`.
/// - **SHORT:** valid fill only if `entryLow <= price <= min(entryHigh + adverseTolerance, stopLoss.nextDown)`.
///   If `price > adverseCeiling` (or `bar.open > adverseCeiling`), returns `.invalidatedPreEntry`.
///   If `price < entryLow`, returns `.pending`.
public enum EntryFillPolicy: Sendable {
    public static let adverseToleranceFraction: Double = 0.10

    public static func plannedRisk(entryPrice: Double, stopLoss: Double) -> Double {
        let dist = abs(entryPrice - stopLoss)
        let minEps = max(abs(entryPrice) * 1e-12, Double.leastNormalMagnitude)
        return (dist.isFinite && dist > minEps) ? dist : minEps
    }

    public static func plannedRiskPercent(entryPrice: Double, stopLoss: Double) -> Double {
        let risk = plannedRisk(entryPrice: entryPrice, stopLoss: stopLoss)
        let denom = max(abs(entryPrice), Double.leastNormalMagnitude)
        let pct = (risk / denom) * 100.0
        return pct.isFinite ? pct : 0.0
    }

    public static func signedSlippageR(
        fillPrice: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection
    ) -> Double {
        let risk = plannedRisk(entryPrice: entryPrice, stopLoss: stopLoss)
        let rawDelta: Double
        switch direction {
        case .long:
            rawDelta = fillPrice - entryPrice
        case .short:
            rawDelta = entryPrice - fillPrice
        case .neutral:
            return 0.0
        }
        let r = rawDelta / risk
        return r.isFinite ? r : 0.0
    }

    /// Evaluates a single live price tick or creation snapshot price against the bounded entry band.
    public static func evaluateTick(
        price: Double,
        direction: TradeDirection,
        entryZoneLow: Double,
        entryZoneHigh: Double,
        entryPrice: Double,
        stopLoss: Double
    ) -> EntryFillDecision {
        guard price.isFinite, price > 0,
              entryZoneLow.isFinite, entryZoneLow > 0,
              entryZoneHigh.isFinite, entryZoneHigh > 0,
              entryPrice.isFinite, entryPrice > 0,
              stopLoss.isFinite, stopLoss > 0
        else { return .invalidatedPreEntry }

        let orderedLow = min(entryZoneLow, entryZoneHigh)
        let orderedHigh = max(entryZoneLow, entryZoneHigh)
        let risk = plannedRisk(entryPrice: entryPrice, stopLoss: stopLoss)
        let adverseTolerance = adverseToleranceFraction * risk

        switch direction {
        case .long:
            guard orderedHigh > stopLoss else { return .invalidatedPreEntry }
            let adverseFloor = max(orderedLow - adverseTolerance, stopLoss.nextUp)
            if price < adverseFloor || price <= stopLoss {
                return .invalidatedPreEntry
            }
            if price <= orderedHigh {
                let slip = signedSlippageR(fillPrice: price, entryPrice: entryPrice, stopLoss: stopLoss, direction: .long)
                return .fill(price: price, slippageR: slip)
            }
            return .pending

        case .short:
            guard orderedLow < stopLoss else { return .invalidatedPreEntry }
            let adverseCeiling = min(orderedHigh + adverseTolerance, stopLoss.nextDown)
            if price > adverseCeiling || price >= stopLoss {
                return .invalidatedPreEntry
            }
            if price >= orderedLow {
                let slip = signedSlippageR(fillPrice: price, entryPrice: entryPrice, stopLoss: stopLoss, direction: .short)
                return .fill(price: price, slippageR: slip)
            }
            return .pending

        case .neutral:
            return .invalidatedPreEntry
        }
    }

    /// Evaluates a closed candle against the bounded two-sided entry band.
    public static func evaluateBar(
        bar: Candle,
        direction: TradeDirection,
        entryZoneLow: Double,
        entryZoneHigh: Double,
        entryPrice: Double,
        stopLoss: Double
    ) -> EntryFillDecision {
        guard bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
              bar.open > 0, bar.low > 0, bar.high >= bar.low,
              entryZoneLow.isFinite, entryZoneLow > 0,
              entryZoneHigh.isFinite, entryZoneHigh > 0,
              entryPrice.isFinite, entryPrice > 0,
              stopLoss.isFinite, stopLoss > 0
        else { return .invalidatedPreEntry }

        let orderedLow = min(entryZoneLow, entryZoneHigh)
        let orderedHigh = max(entryZoneLow, entryZoneHigh)
        let risk = plannedRisk(entryPrice: entryPrice, stopLoss: stopLoss)
        let adverseTolerance = adverseToleranceFraction * risk

        switch direction {
        case .long:
            guard orderedHigh > stopLoss else { return .invalidatedPreEntry }
            let adverseFloor = max(orderedLow - adverseTolerance, stopLoss.nextUp)
            if bar.open < adverseFloor || bar.open <= stopLoss {
                return .invalidatedPreEntry
            }
            if bar.open <= orderedHigh {
                let slip = signedSlippageR(fillPrice: bar.open, entryPrice: entryPrice, stopLoss: stopLoss, direction: .long)
                return .fill(price: bar.open, slippageR: slip)
            }
            // Bar opened on TP side (`bar.open > orderedHigh`): causal pullback crosses band at orderedHigh
            if bar.low <= orderedHigh {
                let fillPrice = orderedHigh
                let slip = signedSlippageR(fillPrice: fillPrice, entryPrice: entryPrice, stopLoss: stopLoss, direction: .long)
                return .fill(price: fillPrice, slippageR: slip)
            }
            return .pending

        case .short:
            guard orderedLow < stopLoss else { return .invalidatedPreEntry }
            let adverseCeiling = min(orderedHigh + adverseTolerance, stopLoss.nextDown)
            if bar.open > adverseCeiling || bar.open >= stopLoss {
                return .invalidatedPreEntry
            }
            if bar.open >= orderedLow {
                let slip = signedSlippageR(fillPrice: bar.open, entryPrice: entryPrice, stopLoss: stopLoss, direction: .short)
                return .fill(price: bar.open, slippageR: slip)
            }
            // Bar opened on TP side (`bar.open < orderedLow`): causal rally crosses band at orderedLow
            if bar.high >= orderedLow {
                let fillPrice = orderedLow
                let slip = signedSlippageR(fillPrice: fillPrice, entryPrice: entryPrice, stopLoss: stopLoss, direction: .short)
                return .fill(price: fillPrice, slippageR: slip)
            }
            return .pending

        case .neutral:
            return .invalidatedPreEntry
        }
    }

    // MARK: - Unified Fixed-Planned-1R & 50/50 Partial-TP Accounting

    public static func roundTripCostR(
        entryPrice: Double,
        stopLoss: Double,
        roundTripCostBps: Double
    ) -> Double {
        let costPct = max(0.0, roundTripCostBps) / 100.0
        let riskPct = plannedRiskPercent(entryPrice: entryPrice, stopLoss: stopLoss)
        let costR = costPct / max(riskPct, 0.01)
        return costR.isFinite ? costR : 0.0
    }

    public static func grossR(
        markPrice: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection
    ) -> Double {
        guard markPrice.isFinite, fillAnchor.isFinite else { return 0.0 }
        let risk = plannedRisk(entryPrice: entryPrice, stopLoss: stopLoss)
        let delta: Double
        switch direction {
        case .long: delta = markPrice - fillAnchor
        case .short: delta = fillAnchor - markPrice
        case .neutral: return 0.0
        }
        let r = delta / risk
        return r.isFinite ? r : 0.0
    }

    public static func legNetR(
        targetPrice: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double
    ) -> Double {
        let gross = grossR(
            markPrice: targetPrice,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction
        )
        let cost = roundTripCostR(entryPrice: entryPrice, stopLoss: stopLoss, roundTripCostBps: roundTripCostBps)
        let net = gross - cost
        return net.isFinite ? net : 0.0
    }

    /// Locked partial R when TP1 is hit while TP2 runner remains active (`0.50 * leg1NetR`).
    public static func partialTP1LockedR(
        tp1: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double,
        hasDistinctTP2: Bool
    ) -> Double {
        let leg1 = legNetR(
            targetPrice: tp1,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        return hasDistinctTP2 ? (0.50 * leg1) : leg1
    }

    /// Live blended R while tracking TP2 after TP1 is locked: `0.50 * leg1NetR + 0.50 * leg2LiveNetR`
    /// (deducts `0.50 * costR` leg-2 exit friction so live tracking R aligns monotonically with
    /// `finalizedTP1NetR` at breakeven and `finalizedTP2NetR` at TP2).
    public static func blendedTrackingTP2LiveR(
        tp1: Double,
        markPrice: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double
    ) -> Double {
        let leg1 = legNetR(
            targetPrice: tp1,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        let leg2Live = legNetR(
            targetPrice: markPrice,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        let blended = 0.50 * leg1 + 0.50 * leg2Live
        return blended.isFinite ? blended : 0.0
    }

    /// Final net R when TP2 is hit: `0.50 * leg1NetR + 0.50 * leg2NetR` (or `leg1NetR` if no distinct TP2).
    public static func finalizedTP2NetR(
        tp1: Double,
        tp2: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double,
        hasDistinctTP2: Bool
    ) -> Double {
        let leg1 = legNetR(
            targetPrice: tp1,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        guard hasDistinctTP2 else { return leg1 }
        let leg2 = legNetR(
            targetPrice: tp2,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        let blended = 0.50 * leg1 + 0.50 * leg2
        return blended.isFinite ? blended : 0.0
    }

    /// Final net R when runner exits at BE or expires after TP1:
    /// `0.50 * leg1NetR + 0.50 * (-costR)` when `hasDistinctTP2 == true`, else `1.0 * leg1NetR`.
    public static func finalizedTP1NetR(
        tp1: Double,
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double,
        hasDistinctTP2: Bool
    ) -> Double {
        let leg1 = legNetR(
            targetPrice: tp1,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction,
            roundTripCostBps: roundTripCostBps
        )
        guard hasDistinctTP2 else { return leg1 }
        let cost = roundTripCostR(entryPrice: entryPrice, stopLoss: stopLoss, roundTripCostBps: roundTripCostBps)
        let blended = 0.50 * leg1 + 0.50 * (-cost)
        return blended.isFinite ? blended : 0.0
    }

    /// Final net R when Stop Loss is hit, anchored strictly to planned 1R.
    public static func finalizedLossNetR(
        fillAnchor: Double,
        entryPrice: Double,
        stopLoss: Double,
        direction: TradeDirection,
        roundTripCostBps: Double
    ) -> Double {
        let slGross = grossR(
            markPrice: stopLoss,
            fillAnchor: fillAnchor,
            entryPrice: entryPrice,
            stopLoss: stopLoss,
            direction: direction
        )
        let cost = roundTripCostR(entryPrice: entryPrice, stopLoss: stopLoss, roundTripCostBps: roundTripCostBps)
        let net = slGross - cost
        return net.isFinite ? net : -1.0
    }
}
