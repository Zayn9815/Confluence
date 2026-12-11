import Foundation

// MARK: - Walk-Forward Grading & Fold Metrics

public enum NextCandleTradeOutcome: String, Codable, Sendable, Equatable, Hashable {
    case win = "WIN"
    case loss = "LOSS"
    case notFilled = "NOT_FILLED"
    case gappedThrough = "GAPPED_THROUGH"
    case invalidated = "INVALIDATED"
}

public struct NextCandleGradedSignal: Codable, Sendable, Equatable {
    public let barIndex: Int
    public let targetBarOpenEpochSeconds: TimeInterval
    public let verdict: ScalpActionVerdict
    public let payoffMode: ScalpPayoffMode
    public let entryPrice: Double
    public let expiryClosePrice: Double
    public let outcome: NextCandleTradeOutcome
    public let counterfactualImmediateWin: Bool
    /// Realized EV unit (`+payoutRatio` / `-1.0` in Fixed Expiry; `(netMove / ATR_7)` in Spot/CFD; `0.0` if unfilled).
    public let evUnits: Double

    public init(
        barIndex: Int,
        targetBarOpenEpochSeconds: TimeInterval,
        verdict: ScalpActionVerdict,
        payoffMode: ScalpPayoffMode,
        entryPrice: Double,
        expiryClosePrice: Double,
        outcome: NextCandleTradeOutcome,
        counterfactualImmediateWin: Bool,
        evUnits: Double
    ) {
        self.barIndex = barIndex
        self.targetBarOpenEpochSeconds = targetBarOpenEpochSeconds
        self.verdict = verdict
        self.payoffMode = payoffMode
        self.entryPrice = entryPrice
        self.expiryClosePrice = expiryClosePrice
        self.outcome = outcome
        self.counterfactualImmediateWin = counterfactualImmediateWin
        self.evUnits = evUnits
    }
}

public struct NextCandleWalkForwardFold: Codable, Sendable, Equatable {
    public let foldIndex: Int
    public let startBarIndex: Int
    public let endBarIndex: Int
    public let evaluatedBars: Int
    public let emittedSignals: Int
    public let immediateCount: Int
    public let immediateWins: Int
    public let marginEmittedCount: Int
    public let marginFilledCount: Int
    public let marginFilledWins: Int
    public let counterfactualMissedWinners: Int
    public let fillRate: Double
    public let immediateWinRate: Double
    public let marginFilledWinRate: Double
    public let counterfactualMissedWinnerRate: Double
    public let evPerEmittedSignal: Double

    public init(
        foldIndex: Int,
        startBarIndex: Int,
        endBarIndex: Int,
        evaluatedBars: Int,
        emittedSignals: Int,
        immediateCount: Int,
        immediateWins: Int,
        marginEmittedCount: Int,
        marginFilledCount: Int,
        marginFilledWins: Int,
        counterfactualMissedWinners: Int,
        fillRate: Double,
        immediateWinRate: Double,
        marginFilledWinRate: Double,
        counterfactualMissedWinnerRate: Double,
        evPerEmittedSignal: Double
    ) {
        self.foldIndex = foldIndex
        self.startBarIndex = startBarIndex
        self.endBarIndex = endBarIndex
        self.evaluatedBars = evaluatedBars
        self.emittedSignals = emittedSignals
        self.immediateCount = immediateCount
        self.immediateWins = immediateWins
        self.marginEmittedCount = marginEmittedCount
        self.marginFilledCount = marginFilledCount
        self.marginFilledWins = marginFilledWins
        self.counterfactualMissedWinners = counterfactualMissedWinners
        self.fillRate = fillRate
        self.immediateWinRate = immediateWinRate
        self.marginFilledWinRate = marginFilledWinRate
        self.counterfactualMissedWinnerRate = counterfactualMissedWinnerRate
        self.evPerEmittedSignal = evPerEmittedSignal
    }
}

public struct NextCandleWalkForwardReport: Codable, Sendable, Equatable {
    public let symbol: String
    public let timeframe: Timeframe
    public let payoffMode: ScalpPayoffMode
    public let penetrationBufferATRMultiple: Double
    public let evaluatedBars: Int
    public let emittedSignals: Int
    public let immediateCount: Int
    public let immediateWins: Int
    public let immediateWinRate: Double
    public let immediateWilsonCI: WilsonInterval?
    public let marginEmittedCount: Int
    public let marginFilledCount: Int
    public let marginFilledWins: Int
    public let fillRate: Double
    public let marginFilledWinRate: Double
    public let marginFilledWilsonCI: WilsonInterval?
    public let totalFilledCount: Int
    public let totalFilledWins: Int
    public let combinedFilledWinRate: Double
    public let combinedWilsonCI: WilsonInterval?
    public let counterfactualMissedWinners: Int
    public let counterfactualMissedWinnerRate: Double
    public let evPerEmittedSignal: Double
    public let folds: [NextCandleWalkForwardFold]
    public let gradedSignals: [NextCandleGradedSignal]

    public init(
        symbol: String,
        timeframe: Timeframe,
        payoffMode: ScalpPayoffMode,
        penetrationBufferATRMultiple: Double,
        evaluatedBars: Int,
        emittedSignals: Int,
        immediateCount: Int,
        immediateWins: Int,
        immediateWinRate: Double,
        immediateWilsonCI: WilsonInterval?,
        marginEmittedCount: Int,
        marginFilledCount: Int,
        marginFilledWins: Int,
        fillRate: Double,
        marginFilledWinRate: Double,
        marginFilledWilsonCI: WilsonInterval?,
        totalFilledCount: Int,
        totalFilledWins: Int,
        combinedFilledWinRate: Double,
        combinedWilsonCI: WilsonInterval?,
        counterfactualMissedWinners: Int,
        counterfactualMissedWinnerRate: Double,
        evPerEmittedSignal: Double,
        folds: [NextCandleWalkForwardFold],
        gradedSignals: [NextCandleGradedSignal]
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.payoffMode = payoffMode
        self.penetrationBufferATRMultiple = penetrationBufferATRMultiple
        self.evaluatedBars = evaluatedBars
        self.emittedSignals = emittedSignals
        self.immediateCount = immediateCount
        self.immediateWins = immediateWins
        self.immediateWinRate = immediateWinRate
        self.immediateWilsonCI = immediateWilsonCI
        self.marginEmittedCount = marginEmittedCount
        self.marginFilledCount = marginFilledCount
        self.marginFilledWins = marginFilledWins
        self.fillRate = fillRate
        self.marginFilledWinRate = marginFilledWinRate
        self.marginFilledWilsonCI = marginFilledWilsonCI
        self.totalFilledCount = totalFilledCount
        self.totalFilledWins = totalFilledWins
        self.combinedFilledWinRate = combinedFilledWinRate
        self.combinedWilsonCI = combinedWilsonCI
        self.counterfactualMissedWinners = counterfactualMissedWinners
        self.counterfactualMissedWinnerRate = counterfactualMissedWinnerRate
        self.evPerEmittedSignal = evPerEmittedSignal
        self.folds = folds
        self.gradedSignals = gradedSignals
    }
}

// MARK: - NextCandleWalkForwardHarness

/// Leak-free purged walk-forward grading harness for `NextCandleScalpEngine`.
///
/// Grading invariants:
/// - `Immediate`: `Close_{t+1} > Open_{t+1}` (Fixed Expiry) or `> Open_{t+1} + effectiveSpread` (Spot / CFD).
/// - `Wait for Margin`: valid fill ONLY when `Open_{t+1} > marginTarget` (no gap-through) AND
///   `Low_{t+1} <= marginTarget - penetrationBuffer` (symmetrically for SELL), with pessimistic invalidation
///   if `Low_{t+1} <= invalidationPrice`, then grades `Close_{t+1}` vs `marginTarget` (+ `effectiveSpread` in Spot/CFD).
public enum NextCandleWalkForwardHarness {
    public static let defaultPenetrationBufferATRMultiple: Double = 0.03

    /// Grades a single emitted verdict against the realized next closed bar `B_{t+1}`.
    public static func gradeSingleBar(
        barIndex: Int,
        verdict: NextCandleScalpVerdict,
        nextBar: Candle,
        penetrationBufferATRMultiple: Double = defaultPenetrationBufferATRMultiple,
        fixedExpiryPayoutRatio: Double = 0.85
    ) -> NextCandleGradedSignal? {
        guard verdict.verdict.isActionable else { return nil }
        let spreadCost = (verdict.payoffMode == .spotCFD) ? verdict.spread.effectiveSpreadPrice : 0.0
        let atr7 = max(verdict.features?.atr7 ?? nextBar.rangeSize, Double.leastNormalMagnitude)
        let safePayout = (fixedExpiryPayoutRatio.isFinite && fixedExpiryPayoutRatio > 0) ? fixedExpiryPayoutRatio : 0.85

        let counterfactualWin: Bool
        switch verdict.direction {
        case .long:
            counterfactualWin = nextBar.close > (nextBar.open + spreadCost)
        case .short:
            counterfactualWin = nextBar.close < (nextBar.open - spreadCost)
        case .neutral:
            counterfactualWin = false
        }

        if verdict.verdict.isImmediate {
            let entry = nextBar.open
            let isWin = counterfactualWin
            let ev: Double
            if verdict.payoffMode == .fixedExpiry {
                ev = isWin ? safePayout : -1.0
            } else {
                let rawMove = (verdict.direction == .long)
                    ? (nextBar.close - entry - spreadCost)
                    : (entry - nextBar.close - spreadCost)
                ev = rawMove / atr7
            }
            return NextCandleGradedSignal(
                barIndex: barIndex,
                targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                verdict: verdict.verdict,
                payoffMode: verdict.payoffMode,
                entryPrice: entry,
                expiryClosePrice: nextBar.close,
                outcome: isWin ? .win : .loss,
                counterfactualImmediateWin: counterfactualWin,
                evUnits: ev.isFinite ? ev : 0.0
            )
        }

        // WAIT FOR MARGIN grading with anti-illusion penetrationBuffer and gap-through rejection
        guard let target = verdict.marginTargetPrice, target.isFinite, target > 0 else {
            return nil
        }
        let buffer = max(0.0, atr7 * max(0.0, penetrationBufferATRMultiple))
        let invalidation = verdict.invalidationPrice

        switch verdict.direction {
        case .long:
            // Gap-through check: open must start strictly above marginTarget
            guard nextBar.open > target else {
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .gappedThrough,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: 0.0
                )
            }
            // Anti-illusion penetration check: Low must penetrate target by at least penetrationBuffer
            guard nextBar.low <= (target - buffer) else {
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .notFilled,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: 0.0
                )
            }
            // Pessimistic invalidation check
            if let inv = invalidation, nextBar.low <= inv {
                let ev = (verdict.payoffMode == .fixedExpiry) ? -1.0 : ((inv - target - spreadCost) / atr7)
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .invalidated,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: ev.isFinite ? ev : -1.0
                )
            }
            let isWin = nextBar.close > (target + spreadCost)
            let ev = (verdict.payoffMode == .fixedExpiry)
                ? (isWin ? safePayout : -1.0)
                : ((nextBar.close - target - spreadCost) / atr7)
            return NextCandleGradedSignal(
                barIndex: barIndex,
                targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                verdict: verdict.verdict,
                payoffMode: verdict.payoffMode,
                entryPrice: target,
                expiryClosePrice: nextBar.close,
                outcome: isWin ? .win : .loss,
                counterfactualImmediateWin: counterfactualWin,
                evUnits: ev.isFinite ? ev : 0.0
            )

        case .short:
            // Gap-through check: open must start strictly below marginTarget
            guard nextBar.open < target else {
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .gappedThrough,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: 0.0
                )
            }
            // Anti-illusion penetration check: High must penetrate target by at least penetrationBuffer
            guard nextBar.high >= (target + buffer) else {
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .notFilled,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: 0.0
                )
            }
            // Pessimistic invalidation check
            if let inv = invalidation, nextBar.high >= inv {
                let ev = (verdict.payoffMode == .fixedExpiry) ? -1.0 : ((target - inv - spreadCost) / atr7)
                return NextCandleGradedSignal(
                    barIndex: barIndex,
                    targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                    verdict: verdict.verdict,
                    payoffMode: verdict.payoffMode,
                    entryPrice: target,
                    expiryClosePrice: nextBar.close,
                    outcome: .invalidated,
                    counterfactualImmediateWin: counterfactualWin,
                    evUnits: ev.isFinite ? ev : -1.0
                )
            }
            let isWin = nextBar.close < (target - spreadCost)
            let ev = (verdict.payoffMode == .fixedExpiry)
                ? (isWin ? safePayout : -1.0)
                : ((target - nextBar.close - spreadCost) / atr7)
            return NextCandleGradedSignal(
                barIndex: barIndex,
                targetBarOpenEpochSeconds: nextBar.openTimeEpochSeconds,
                verdict: verdict.verdict,
                payoffMode: verdict.payoffMode,
                entryPrice: target,
                expiryClosePrice: nextBar.close,
                outcome: isWin ? .win : .loss,
                counterfactualImmediateWin: counterfactualWin,
                evUnits: ev.isFinite ? ev : 0.0
            )

        case .neutral:
            return nil
        }
    }

    /// Runs a strictly causal, leak-free purged walk-forward evaluation over `closedCandles`.
    public static func run(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        closedCandles: [Candle],
        htfTier1Candles: [Candle] = [],
        htfTier2Candles: [Candle] = [],
        payoffMode: ScalpPayoffMode = .fixedExpiry,
        calendarEvents: [EconomicEvent] = [],
        liveBidAskSpreadBps: Double? = nil,
        warmupBars: Int = 65,
        foldCount: Int = 3,
        purgeBars: Int = 5,
        penetrationBufferATRMultiple: Double = defaultPenetrationBufferATRMultiple,
        fixedExpiryPayoutRatio: Double = 0.85
    ) -> NextCandleWalkForwardReport {
        let startIdx = max(warmupBars, 25)
        let endIdx = closedCandles.count - 2
        guard endIdx >= startIdx else {
            return emptyReport(
                symbol: asset.symbol,
                timeframe: timeframe,
                payoffMode: payoffMode,
                penetrationBufferATRMultiple: penetrationBufferATRMultiple
            )
        }

        let totalSpan = endIdx - startIdx + 1
        let safeFolds = max(1, min(foldCount, totalSpan / 10 > 0 ? totalSpan / 10 : 1))
        let foldWidth = max(1, totalSpan / safeFolds)

        var folds: [NextCandleWalkForwardFold] = []
        var allGraded: [NextCandleGradedSignal] = []

        var runningResolved = 0
        var runningWins = 0

        for f in 0..<safeFolds {
            let fStart = startIdx + f * foldWidth + (f > 0 ? purgeBars : 0)
            let fEnd = (f == safeFolds - 1) ? endIdx : min(endIdx, startIdx + (f + 1) * foldWidth - 1)
            guard fStart <= fEnd else { continue }

            var foldGraded: [NextCandleGradedSignal] = []
            for t in fStart...fEnd {
                let prefix = Array(closedCandles[0...t])
                let barClose = closedCandles[t].closeTimeEpochSeconds
                let causalHTF1 = htfTier1Candles.filter { $0.closeTimeEpochSeconds <= barClose }
                let causalHTF2 = htfTier2Candles.filter { $0.closeTimeEpochSeconds <= barClose }

                let input = NextCandleScalpInput(
                    asset: asset,
                    timeframe: timeframe,
                    closedCandles: prefix,
                    formingCandle: nil,
                    htfTier1Candles: causalHTF1,
                    htfTier2Candles: causalHTF2,
                    serverNowEpochSeconds: barClose + 2.0,
                    didReceiveBarCloseEvent: true,
                    payoffMode: payoffMode,
                    calendarEvents: calendarEvents,
                    liveBidAskSpreadBps: liveBidAskSpreadBps,
                    orderFlowSnapshot: nil,
                    historicalResolvedCount: runningResolved,
                    historicalWins: runningWins,
                    fixedExpiryPayoutRatio: fixedExpiryPayoutRatio
                )

                let verdict = NextCandleScalpEngine.evaluate(input)
                if let graded = gradeSingleBar(
                    barIndex: t,
                    verdict: verdict,
                    nextBar: closedCandles[t + 1],
                    penetrationBufferATRMultiple: penetrationBufferATRMultiple,
                    fixedExpiryPayoutRatio: fixedExpiryPayoutRatio
                ) {
                    foldGraded.append(graded)
                    allGraded.append(graded)
                    if graded.outcome == .win || graded.outcome == .loss || graded.outcome == .invalidated {
                        runningResolved += 1
                        if graded.outcome == .win { runningWins += 1 }
                    }
                }
            }

            folds.append(
                summarizeFold(
                    foldIndex: f,
                    startBarIndex: fStart,
                    endBarIndex: fEnd,
                    graded: foldGraded
                )
            )
        }

        let evaluatedBars = folds.reduce(0) { $0 + $1.evaluatedBars }
        let emitted = allGraded.count
        let immSignals = allGraded.filter { $0.verdict.isImmediate }
        let immWins = immSignals.filter { $0.outcome == .win }.count
        let immRate = immSignals.isEmpty ? 0.0 : Double(immWins) / Double(immSignals.count)

        let marginSignals = allGraded.filter { $0.verdict.isWaitForMargin }
        let marginFilled = marginSignals.filter { $0.outcome == .win || $0.outcome == .loss || $0.outcome == .invalidated }
        let marginFilledWins = marginFilled.filter { $0.outcome == .win }.count
        let fillRate = marginSignals.isEmpty ? 0.0 : Double(marginFilled.count) / Double(marginSignals.count)
        let marginWinRate = marginFilled.isEmpty ? 0.0 : Double(marginFilledWins) / Double(marginFilled.count)

        let unfilledMargin = marginSignals.filter { $0.outcome == .notFilled || $0.outcome == .gappedThrough }
        let missedWinners = unfilledMargin.filter(\.counterfactualImmediateWin).count
        let missedWinnerRate = unfilledMargin.isEmpty ? 0.0 : Double(missedWinners) / Double(unfilledMargin.count)

        let totalFilled = immSignals.count + marginFilled.count
        let totalFilledWins = immWins + marginFilledWins
        let combinedRate = totalFilled > 0 ? Double(totalFilledWins) / Double(totalFilled) : 0.0
        let totalEV = allGraded.reduce(0.0) { $0 + $1.evUnits }
        let evPerEmitted = emitted > 0 ? (totalEV / Double(emitted)) : 0.0

        return NextCandleWalkForwardReport(
            symbol: asset.symbol,
            timeframe: timeframe,
            payoffMode: payoffMode,
            penetrationBufferATRMultiple: penetrationBufferATRMultiple,
            evaluatedBars: evaluatedBars,
            emittedSignals: emitted,
            immediateCount: immSignals.count,
            immediateWins: immWins,
            immediateWinRate: immRate,
            immediateWilsonCI: WilsonInterval.compute(wins: immWins, total: immSignals.count),
            marginEmittedCount: marginSignals.count,
            marginFilledCount: marginFilled.count,
            marginFilledWins: marginFilledWins,
            fillRate: fillRate,
            marginFilledWinRate: marginWinRate,
            marginFilledWilsonCI: WilsonInterval.compute(wins: marginFilledWins, total: marginFilled.count),
            totalFilledCount: totalFilled,
            totalFilledWins: totalFilledWins,
            combinedFilledWinRate: combinedRate,
            combinedWilsonCI: WilsonInterval.compute(wins: totalFilledWins, total: totalFilled),
            counterfactualMissedWinners: missedWinners,
            counterfactualMissedWinnerRate: missedWinnerRate,
            evPerEmittedSignal: evPerEmitted,
            folds: folds,
            gradedSignals: allGraded
        )
    }

    private static func summarizeFold(
        foldIndex: Int,
        startBarIndex: Int,
        endBarIndex: Int,
        graded: [NextCandleGradedSignal]
    ) -> NextCandleWalkForwardFold {
        let evalBars = max(0, endBarIndex - startBarIndex + 1)
        let imm = graded.filter { $0.verdict.isImmediate }
        let immWins = imm.filter { $0.outcome == .win }.count
        let margin = graded.filter { $0.verdict.isWaitForMargin }
        let marginFilled = margin.filter { $0.outcome == .win || $0.outcome == .loss || $0.outcome == .invalidated }
        let marginWins = marginFilled.filter { $0.outcome == .win }.count
        let unfilled = margin.filter { $0.outcome == .notFilled || $0.outcome == .gappedThrough }
        let missedWinners = unfilled.filter(\.counterfactualImmediateWin).count
        let evSum = graded.reduce(0.0) { $0 + $1.evUnits }

        return NextCandleWalkForwardFold(
            foldIndex: foldIndex,
            startBarIndex: startBarIndex,
            endBarIndex: endBarIndex,
            evaluatedBars: evalBars,
            emittedSignals: graded.count,
            immediateCount: imm.count,
            immediateWins: immWins,
            marginEmittedCount: margin.count,
            marginFilledCount: marginFilled.count,
            marginFilledWins: marginWins,
            counterfactualMissedWinners: missedWinners,
            fillRate: margin.isEmpty ? 0.0 : Double(marginFilled.count) / Double(margin.count),
            immediateWinRate: imm.isEmpty ? 0.0 : Double(immWins) / Double(imm.count),
            marginFilledWinRate: marginFilled.isEmpty ? 0.0 : Double(marginWins) / Double(marginFilled.count),
            counterfactualMissedWinnerRate: unfilled.isEmpty ? 0.0 : Double(missedWinners) / Double(unfilled.count),
            evPerEmittedSignal: graded.isEmpty ? 0.0 : evSum / Double(graded.count)
        )
    }

    private static func emptyReport(
        symbol: String,
        timeframe: Timeframe,
        payoffMode: ScalpPayoffMode,
        penetrationBufferATRMultiple: Double
    ) -> NextCandleWalkForwardReport {
        NextCandleWalkForwardReport(
            symbol: symbol,
            timeframe: timeframe,
            payoffMode: payoffMode,
            penetrationBufferATRMultiple: penetrationBufferATRMultiple,
            evaluatedBars: 0,
            emittedSignals: 0,
            immediateCount: 0,
            immediateWins: 0,
            immediateWinRate: 0.0,
            immediateWilsonCI: nil,
            marginEmittedCount: 0,
            marginFilledCount: 0,
            marginFilledWins: 0,
            fillRate: 0.0,
            marginFilledWinRate: 0.0,
            marginFilledWilsonCI: nil,
            totalFilledCount: 0,
            totalFilledWins: 0,
            combinedFilledWinRate: 0.0,
            combinedWilsonCI: nil,
            counterfactualMissedWinners: 0,
            counterfactualMissedWinnerRate: 0.0,
            evPerEmittedSignal: 0.0,
            folds: [],
            gradedSignals: []
        )
    }
}
