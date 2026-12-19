import Foundation

/// Stop-tightness diagnostic bucket classifying a single trade's excursion path (MFE / MAE)
/// relative to its final outcome.
public enum StopTightnessCategory: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case cleanExecution = "clean_execution"
    case tightStopWhipsaw = "tight_stop_whipsaw"
    case gaveBackOneR = "gave_back_one_r"
    case deepDrawdownRecovery = "deep_drawdown_recovery"
    case noExcursionData = "no_excursion_data"

    public var displayLabel: String {
        switch self {
        case .cleanExecution: return "Clean Execution"
        case .tightStopWhipsaw: return "Tight Stop Whipsaw"
        case .gaveBackOneR: return "Gave Back ≥1R"
        case .deepDrawdownRecovery: return "Deep Drawdown Recovery"
        case .noExcursionData: return "No Excursion Data"
        }
    }
}

/// Per-trade deterministic execution forensics derived from `TrackedJournalTrade` and its
/// `JournalForensicsPayload` (`mfeR`, signed `maeR <= 0`, `frictionCostR`, `fillSlippageR`, `barsHeld`).
public struct TradeExecutionForensics: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    /// Maximum Favorable Excursion in planned-R units (may be nil on trades without excursion history).
    public let mfeR: Double?
    /// Maximum Adverse Excursion in planned-R units (signed `<= 0` per `SignalJournalEngine.swift`).
    public let maeR: Double?
    /// Non-negative adverse excursion magnitude (`max(0, -maeR)`).
    public let adverseDepthR: Double?
    public let realizedR: Double?
    public let frictionCostR: Double?
    public let fillSlippageR: Double?
    /// Ratio of captured profit (`realizedR / mfeR`) clamped to `[0.0, 1.0]` when `mfeR > 0`.
    public let captureEfficiency: Double?
    public let hitHalfRBeforeLoss: Bool
    public let hitOneRBeforeLoss: Bool
    public let stopTightnessFlag: StopTightnessCategory
    public let barsHeld: Int

    public init(
        id: String,
        mfeR: Double?,
        maeR: Double?,
        adverseDepthR: Double?,
        realizedR: Double?,
        frictionCostR: Double?,
        fillSlippageR: Double?,
        captureEfficiency: Double?,
        hitHalfRBeforeLoss: Bool,
        hitOneRBeforeLoss: Bool,
        stopTightnessFlag: StopTightnessCategory,
        barsHeld: Int
    ) {
        self.id = id
        self.mfeR = (mfeR?.isFinite == true) ? mfeR : nil
        self.maeR = (maeR?.isFinite == true) ? maeR : nil
        self.adverseDepthR = (adverseDepthR?.isFinite == true) ? max(0.0, adverseDepthR!) : nil
        self.realizedR = (realizedR?.isFinite == true) ? realizedR : nil
        self.frictionCostR = (frictionCostR?.isFinite == true) ? max(0.0, frictionCostR!) : nil
        self.fillSlippageR = (fillSlippageR?.isFinite == true) ? fillSlippageR : nil
        self.captureEfficiency = (captureEfficiency?.isFinite == true) ? min(1.0, max(0.0, captureEfficiency!)) : nil
        self.hitHalfRBeforeLoss = hitHalfRBeforeLoss
        self.hitOneRBeforeLoss = hitOneRBeforeLoss
        self.stopTightnessFlag = stopTightnessFlag
        self.barsHeld = max(0, barsHeld)
    }
}

/// Summary distribution statistics (`mean`, `median`, `p75`, `p90`) for an excursion metric.
public struct ExcursionDistributionSummary: Codable, Sendable, Equatable, Hashable {
    public let sampleCount: Int
    public let mean: Double
    public let median: Double
    public let p75: Double
    public let p90: Double

    public static let empty = ExcursionDistributionSummary(
        sampleCount: 0,
        mean: 0.0,
        median: 0.0,
        p75: 0.0,
        p90: 0.0
    )

    public init(
        sampleCount: Int,
        mean: Double,
        median: Double,
        p75: Double,
        p90: Double
    ) {
        self.sampleCount = max(0, sampleCount)
        self.mean = mean.isFinite ? mean : 0.0
        self.median = median.isFinite ? median : 0.0
        self.p75 = p75.isFinite ? p75 : 0.0
        self.p90 = p90.isFinite ? p90 : 0.0
    }

    public static func compute(values: [Double]) -> ExcursionDistributionSummary {
        let sorted = values.filter(\.isFinite).sorted()
        guard !sorted.isEmpty else { return .empty }
        let n = sorted.count
        let mean = sorted.reduce(0.0, +) / Double(n)
        return ExcursionDistributionSummary(
            sampleCount: n,
            mean: mean,
            median: percentile(sorted, p: 0.50),
            p75: percentile(sorted, p: 0.75),
            p90: percentile(sorted, p: 0.90)
        )
    }

    private static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0.0 }
        if sorted.count == 1 { return sorted[0] }
        let clampedP = min(1.0, max(0.0, p))
        let pos = clampedP * Double(sorted.count - 1)
        let lo = Int(floor(pos))
        let hi = Int(ceil(pos))
        if lo == hi { return sorted[lo] }
        let weight = pos - Double(lo)
        let interpolated = sorted[lo] * (1.0 - weight) + sorted[hi] * weight
        return interpolated.isFinite ? interpolated : sorted[lo]
    }
}

/// Aggregate execution-quality and stop-tightness report across resolved closed-bar journal trades.
public struct ExecutionForensicsReport: Codable, Sendable, Equatable, Hashable {
    public let totalEvaluated: Int
    public let winCount: Int
    public let lossCount: Int
    public let withExcursionCount: Int
    public let excludedLiveTickCount: Int
    public let excludedQuarantinedCount: Int
    public let overallMFE: ExcursionDistributionSummary
    public let overallAdverseDepth: ExcursionDistributionSummary
    public let winnerMFE: ExcursionDistributionSummary
    public let winnerAdverseDepth: ExcursionDistributionSummary
    public let loserMFE: ExcursionDistributionSummary
    public let loserAdverseDepth: ExcursionDistributionSummary
    public let lossesReachingHalfRCount: Int
    public let lossesReachingOneRCount: Int
    public let lossesReachingHalfRPercent: Double
    public let lossesReachingOneRPercent: Double
    public let deepDrawdownRecoveryCount: Int
    public let deepDrawdownRecoveryPercent: Double
    public let averageCaptureEfficiency: Double?
    public let averageFrictionCostR: Double?
    public let averageFillSlippageR: Double?
    public let averageBarsHeld: Double?

    public init(
        totalEvaluated: Int,
        winCount: Int,
        lossCount: Int,
        withExcursionCount: Int,
        excludedLiveTickCount: Int,
        excludedQuarantinedCount: Int,
        overallMFE: ExcursionDistributionSummary,
        overallAdverseDepth: ExcursionDistributionSummary,
        winnerMFE: ExcursionDistributionSummary,
        winnerAdverseDepth: ExcursionDistributionSummary,
        loserMFE: ExcursionDistributionSummary,
        loserAdverseDepth: ExcursionDistributionSummary,
        lossesReachingHalfRCount: Int,
        lossesReachingOneRCount: Int,
        lossesReachingHalfRPercent: Double,
        lossesReachingOneRPercent: Double,
        deepDrawdownRecoveryCount: Int,
        deepDrawdownRecoveryPercent: Double,
        averageCaptureEfficiency: Double?,
        averageFrictionCostR: Double?,
        averageFillSlippageR: Double?,
        averageBarsHeld: Double?
    ) {
        self.totalEvaluated = max(0, totalEvaluated)
        self.winCount = max(0, winCount)
        self.lossCount = max(0, lossCount)
        self.withExcursionCount = max(0, withExcursionCount)
        self.excludedLiveTickCount = max(0, excludedLiveTickCount)
        self.excludedQuarantinedCount = max(0, excludedQuarantinedCount)
        self.overallMFE = overallMFE
        self.overallAdverseDepth = overallAdverseDepth
        self.winnerMFE = winnerMFE
        self.winnerAdverseDepth = winnerAdverseDepth
        self.loserMFE = loserMFE
        self.loserAdverseDepth = loserAdverseDepth
        self.lossesReachingHalfRCount = max(0, lossesReachingHalfRCount)
        self.lossesReachingOneRCount = max(0, lossesReachingOneRCount)
        self.lossesReachingHalfRPercent = lossesReachingHalfRPercent.isFinite ? min(100.0, max(0.0, lossesReachingHalfRPercent)) : 0.0
        self.lossesReachingOneRPercent = lossesReachingOneRPercent.isFinite ? min(100.0, max(0.0, lossesReachingOneRPercent)) : 0.0
        self.deepDrawdownRecoveryCount = max(0, deepDrawdownRecoveryCount)
        self.deepDrawdownRecoveryPercent = deepDrawdownRecoveryPercent.isFinite ? min(100.0, max(0.0, deepDrawdownRecoveryPercent)) : 0.0
        self.averageCaptureEfficiency = (averageCaptureEfficiency?.isFinite == true) ? min(1.0, max(0.0, averageCaptureEfficiency!)) : nil
        self.averageFrictionCostR = (averageFrictionCostR?.isFinite == true) ? max(0.0, averageFrictionCostR!) : nil
        self.averageFillSlippageR = (averageFillSlippageR?.isFinite == true) ? averageFillSlippageR : nil
        self.averageBarsHeld = (averageBarsHeld?.isFinite == true) ? max(0.0, averageBarsHeld!) : nil
    }

    /// Plain-English stop-tightness and excursion takeaway for `TradeJournalView`.
    public var stopTightnessSummary: String {
        guard totalEvaluated > 0 else {
            return "No resolved closed-bar trades yet — execution telemetry updates automatically as trades close."
        }
        guard withExcursionCount > 0 else {
            return "Resolved \(totalEvaluated) trade\(totalEvaluated == 1 ? "" : "s"), awaiting bar-by-bar MFE/MAE excursion telemetry."
        }
        if lossCount == 0 {
            return "All \(winCount) resolved trade\(winCount == 1 ? "" : "s") won · Median winner MFE +\(String(format: "%.2f", winnerMFE.median))R, MAE -\(String(format: "%.2f", winnerAdverseDepth.median))R."
        }
        if lossesReachingOneRPercent >= 35.0 {
            return "\(Int(lossesReachingOneRPercent.rounded()))% of losses (\(lossesReachingOneRCount)/\(lossCount)) reached +1.0R before reversing — consider tighter breakeven protection."
        }
        if lossesReachingHalfRPercent >= 40.0 {
            return "\(Int(lossesReachingHalfRPercent.rounded()))% of losses (\(lossesReachingHalfRCount)/\(lossCount)) reached +0.5R before stopping out — review stop buffer placement."
        }
        if deepDrawdownRecoveryPercent >= 35.0 && winCount > 0 {
            return "\(Int(deepDrawdownRecoveryPercent.rounded()))% of winners (\(deepDrawdownRecoveryCount)/\(winCount)) recovered from ≥0.70R drawdown — stops are giving setups room to work."
        }
        return "Balanced stop placement: \(lossesReachingOneRCount)/\(lossCount) losses gave back +1.0R · Median MFE +\(String(format: "%.2f", overallMFE.median))R."
    }
}

/// Deterministic, strictly read-only MAE/MFE, slippage, friction, and stop-tightness analyzer.
/// Enforces sticky live-tick and lookahead quarantine exclusion by default.
public enum ExecutionForensicsAnalyzer {
    /// Evaluates per-trade execution forensics from a single `TrackedJournalTrade`.
    public static func evaluate(trade: TrackedJournalTrade) -> TradeExecutionForensics {
        let rawMFE = trade.forensics?.mfeR.flatMap { $0.isFinite ? $0 : nil }
        let rawMAE = trade.forensics?.maeR.flatMap { $0.isFinite ? $0 : nil }
        let adverseDepth: Double? = rawMAE.map { max(0.0, -$0) }

        let resolvedR: Double? = {
            if let r = trade.realizedR, r.isFinite {
                return r
            }
            if trade.status == .loss {
                return -1.0
            }
            return nil
        }()

        let frictionR: Double? = {
            if let f = trade.forensics?.frictionCostR, f.isFinite, f >= 0 {
                return f
            }
            guard trade.entryPrice.isFinite, trade.entryPrice > 0,
                  trade.stopLoss.isFinite, trade.stopLoss > 0
            else { return nil }
            let computed = EntryFillPolicy.roundTripCostR(
                entryPrice: trade.entryPrice,
                stopLoss: trade.stopLoss,
                roundTripCostBps: trade.assetClass.defaultRoundTripCostBps
            )
            return computed.isFinite ? computed : nil
        }()

        let slippageR: Double? = (trade.fillSlippageR ?? trade.forensics?.fillSlippageR).flatMap { $0.isFinite ? $0 : nil }

        let captureEff: Double? = {
            guard let mfe = rawMFE, mfe > 1e-6, let r = resolvedR else { return nil }
            if r <= 0 { return 0.0 }
            let ratio = r / mfe
            return ratio.isFinite ? min(1.0, max(0.0, ratio)) : nil
        }()

        let isLoss = trade.status.isCountedLoss
        let isWin = trade.status.isCountedWin
        let hitHalfRBeforeLoss = isLoss && (rawMFE ?? -Double.infinity) >= 0.50
        let hitOneRBeforeLoss = isLoss && (rawMFE ?? -Double.infinity) >= 1.00

        let flag: StopTightnessCategory
        if rawMFE == nil && rawMAE == nil {
            flag = .noExcursionData
        } else if isLoss {
            if hitOneRBeforeLoss {
                flag = .gaveBackOneR
            } else if hitHalfRBeforeLoss {
                flag = .tightStopWhipsaw
            } else {
                flag = .cleanExecution
            }
        } else if isWin {
            if (adverseDepth ?? 0.0) >= 0.70 {
                flag = .deepDrawdownRecovery
            } else {
                flag = .cleanExecution
            }
        } else {
            flag = ((adverseDepth ?? 0.0) >= 0.70) ? .deepDrawdownRecovery : .cleanExecution
        }

        return TradeExecutionForensics(
            id: trade.id,
            mfeR: rawMFE,
            maeR: rawMAE,
            adverseDepthR: adverseDepth,
            realizedR: resolvedR,
            frictionCostR: frictionR,
            fillSlippageR: slippageR,
            captureEfficiency: captureEff,
            hitHalfRBeforeLoss: hitHalfRBeforeLoss,
            hitOneRBeforeLoss: hitOneRBeforeLoss,
            stopTightnessFlag: flag,
            barsHeld: max(0, trade.forensics?.barsHeld ?? 0)
        )
    }

    /// Aggregates execution forensics over resolved `TrackedJournalTrade` rows.
    /// - Strictly excludes `isLookaheadQuarantined == true`.
    /// - Strictly excludes `isLiveTickDrivenResolution == true` unless `includeLiveTicks == true`.
    public static func analyze(
        entries: [TrackedJournalTrade],
        section: JournalSection? = .strongSignals,
        includeLiveTicks: Bool = false
    ) -> ExecutionForensicsReport {
        var excludedQuarantined = 0
        var excludedLiveTick = 0
        var evaluatedPairs: [(trade: TrackedJournalTrade, forensics: TradeExecutionForensics)] = []

        for entry in entries {
            if let requiredSection = section, entry.section != requiredSection {
                continue
            }
            guard entry.status.isCountedWin || entry.status.isCountedLoss else {
                continue
            }
            if entry.isLookaheadQuarantined {
                excludedQuarantined += 1
                continue
            }
            if !includeLiveTicks && entry.isLiveTickDrivenResolution {
                excludedLiveTick += 1
                continue
            }
            evaluatedPairs.append((entry, evaluate(trade: entry)))
        }

        let winners = evaluatedPairs.filter { $0.trade.status.isCountedWin }
        let losers = evaluatedPairs.filter { $0.trade.status.isCountedLoss }

        let allMFEs = evaluatedPairs.compactMap(\.forensics.mfeR)
        let allAdverse = evaluatedPairs.compactMap(\.forensics.adverseDepthR)
        let winMFEs = winners.compactMap(\.forensics.mfeR)
        let winAdverse = winners.compactMap(\.forensics.adverseDepthR)
        let lossMFEs = losers.compactMap(\.forensics.mfeR)
        let lossAdverse = losers.compactMap(\.forensics.adverseDepthR)

        let withExcursion = evaluatedPairs.filter { $0.forensics.mfeR != nil || $0.forensics.maeR != nil }.count
        let halfRCount = losers.filter(\.forensics.hitHalfRBeforeLoss).count
        let oneRCount = losers.filter(\.forensics.hitOneRBeforeLoss).count
        let deepRecoveryCount = winners.filter { $0.forensics.stopTightnessFlag == .deepDrawdownRecovery }.count

        let halfRPct = losers.isEmpty ? 0.0 : (Double(halfRCount) / Double(losers.count)) * 100.0
        let oneRPct = losers.isEmpty ? 0.0 : (Double(oneRCount) / Double(losers.count)) * 100.0
        let deepRecPct = winners.isEmpty ? 0.0 : (Double(deepRecoveryCount) / Double(winners.count)) * 100.0

        let winnerCaptures = winners.compactMap(\.forensics.captureEfficiency)
        let avgCapture: Double? = winnerCaptures.isEmpty
            ? nil
            : (winnerCaptures.reduce(0.0, +) / Double(winnerCaptures.count))

        let frictions = evaluatedPairs.compactMap(\.forensics.frictionCostR)
        let avgFriction: Double? = frictions.isEmpty
            ? nil
            : (frictions.reduce(0.0, +) / Double(frictions.count))

        let slippages = evaluatedPairs.compactMap(\.forensics.fillSlippageR)
        let avgSlippage: Double? = slippages.isEmpty
            ? nil
            : (slippages.reduce(0.0, +) / Double(slippages.count))

        let bars = evaluatedPairs.map(\.forensics.barsHeld).filter { $0 > 0 }
        let avgBars: Double? = bars.isEmpty
            ? nil
            : (Double(bars.reduce(0, +)) / Double(bars.count))

        return ExecutionForensicsReport(
            totalEvaluated: evaluatedPairs.count,
            winCount: winners.count,
            lossCount: losers.count,
            withExcursionCount: withExcursion,
            excludedLiveTickCount: excludedLiveTick,
            excludedQuarantinedCount: excludedQuarantined,
            overallMFE: ExcursionDistributionSummary.compute(values: allMFEs),
            overallAdverseDepth: ExcursionDistributionSummary.compute(values: allAdverse),
            winnerMFE: ExcursionDistributionSummary.compute(values: winMFEs),
            winnerAdverseDepth: ExcursionDistributionSummary.compute(values: winAdverse),
            loserMFE: ExcursionDistributionSummary.compute(values: lossMFEs),
            loserAdverseDepth: ExcursionDistributionSummary.compute(values: lossAdverse),
            lossesReachingHalfRCount: halfRCount,
            lossesReachingOneRCount: oneRCount,
            lossesReachingHalfRPercent: halfRPct,
            lossesReachingOneRPercent: oneRPct,
            deepDrawdownRecoveryCount: deepRecoveryCount,
            deepDrawdownRecoveryPercent: deepRecPct,
            averageCaptureEfficiency: avgCapture,
            averageFrictionCostR: avgFriction,
            averageFillSlippageR: avgSlippage,
            averageBarsHeld: avgBars
        )
    }
}
