import Foundation

/// Exact Wilson score binomial confidence interval (default 95%, z = 1.959964).
public struct WilsonInterval: Codable, Sendable, Equatable, Hashable {
    public let lower: Double
    public let upper: Double
    public let center: Double
    public let sampleSize: Int

    public init(lower: Double, upper: Double, center: Double, sampleSize: Int) {
        self.lower = lower
        self.upper = upper
        self.center = center
        self.sampleSize = sampleSize
    }

    public static func compute(
        wins: Int,
        total: Int,
        z: Double = 1.959963984540054
    ) -> WilsonInterval? {
        guard total > 0, z.isFinite, z > 0 else { return nil }
        let clampedWins = max(0, min(wins, total))
        let n = Double(total)
        let p = Double(clampedWins) / n
        let z2 = z * z
        let denom = 1.0 + z2 / n
        let center = (p + z2 / (2.0 * n)) / denom
        let varianceTerm = max(0.0, (p * (1.0 - p) + z2 / (4.0 * n)) / n)
        let margin = (z * sqrt(varianceTerm)) / denom
        return WilsonInterval(
            lower: max(0.0, center - margin),
            upper: min(1.0, center + margin),
            center: max(0.0, min(1.0, center)),
            sampleSize: total
        )
    }

    public var percentRangeLabel: String {
        let lo = Int((lower * 100.0).rounded())
        let hi = Int((upper * 100.0).rounded())
        return "\(lo)–\(hi)%"
    }

    public var formattedSummary: String {
        "(\(percentRangeLabel), n=\(sampleSize))"
    }
}

/// Strictly causal expanding-window out-of-sample (OOS) calibration quality metrics.
public struct OutOfSampleCalibrationMetrics: Codable, Sendable, Equatable {
    public let oosSampleCount: Int
    public let oosBrierScore: Double
    public let climatologyBrierScore: Double
    public let brierSkillScore: Double?
    public let expectedCalibrationError: Double

    public init(
        oosSampleCount: Int,
        oosBrierScore: Double,
        climatologyBrierScore: Double,
        brierSkillScore: Double?,
        expectedCalibrationError: Double
    ) {
        self.oosSampleCount = oosSampleCount
        self.oosBrierScore = oosBrierScore
        self.climatologyBrierScore = climatologyBrierScore
        self.brierSkillScore = brierSkillScore
        self.expectedCalibrationError = expectedCalibrationError
    }
}

/// Single bin of a reliability diagram comparing mean predicted probability vs empirical win rate
/// with exact Wilson 95% CI.
public struct ReliabilityBinStat: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let label: String
    public let binLower: Double
    public let binUpper: Double
    public let meanPredictedProbability: Double
    public let empiricalWinRate: Double
    public let sampleCount: Int
    public let wins: Int
    public let losses: Int
    public let winRateCI: WilsonInterval?
    /// Signed calibration gap (`empiricalWinRate - meanPredictedProbability`; negative = overconfident).
    public let calibrationGap: Double

    public init(
        id: String,
        label: String,
        binLower: Double,
        binUpper: Double,
        meanPredictedProbability: Double,
        empiricalWinRate: Double,
        sampleCount: Int,
        wins: Int,
        losses: Int,
        winRateCI: WilsonInterval?,
        calibrationGap: Double
    ) {
        self.id = id
        self.label = label
        self.binLower = binLower.isFinite ? min(1.0, max(0.0, binLower)) : 0.0
        self.binUpper = binUpper.isFinite ? min(1.0, max(0.0, binUpper)) : 1.0
        self.meanPredictedProbability = meanPredictedProbability.isFinite ? min(1.0, max(0.0, meanPredictedProbability)) : 0.0
        self.empiricalWinRate = empiricalWinRate.isFinite ? min(1.0, max(0.0, empiricalWinRate)) : 0.0
        self.sampleCount = max(0, sampleCount)
        self.wins = max(0, wins)
        self.losses = max(0, losses)
        self.winRateCI = winRateCI
        self.calibrationGap = calibrationGap.isFinite ? min(1.0, max(-1.0, calibrationGap)) : 0.0
    }
}

/// Chronological drift comparison contrasting recent rolling window vs earlier baseline performance.
public struct CalibrationDriftReport: Codable, Sendable, Equatable, Hashable {
    public let baselineSampleCount: Int
    public let recentSampleCount: Int
    public let baselineWinRate: Double
    public let recentWinRate: Double
    public let winRateDelta: Double
    public let baselineBrierScore: Double
    public let recentBrierScore: Double
    /// Positive means Brier score worsened (higher error) in the recent window.
    public let brierDelta: Double
    public let isDrifting: Bool
    public let statusLabel: String
    public let summaryText: String

    public init(
        baselineSampleCount: Int,
        recentSampleCount: Int,
        baselineWinRate: Double,
        recentWinRate: Double,
        winRateDelta: Double,
        baselineBrierScore: Double,
        recentBrierScore: Double,
        brierDelta: Double,
        isDrifting: Bool,
        statusLabel: String,
        summaryText: String
    ) {
        self.baselineSampleCount = max(0, baselineSampleCount)
        self.recentSampleCount = max(0, recentSampleCount)
        self.baselineWinRate = baselineWinRate.isFinite ? min(1.0, max(0.0, baselineWinRate)) : 0.0
        self.recentWinRate = recentWinRate.isFinite ? min(1.0, max(0.0, recentWinRate)) : 0.0
        self.winRateDelta = winRateDelta.isFinite ? min(1.0, max(-1.0, winRateDelta)) : 0.0
        self.baselineBrierScore = baselineBrierScore.isFinite ? max(0.0, baselineBrierScore) : 0.0
        self.recentBrierScore = recentBrierScore.isFinite ? max(0.0, recentBrierScore) : 0.0
        self.brierDelta = brierDelta.isFinite ? brierDelta : 0.0
        self.isDrifting = isDrifting
        self.statusLabel = statusLabel
        self.summaryText = summaryText
    }
}

/// Pure-Swift walk-forward Platt Scaling calibrator mapping raw confluence scores (`0...100`)
/// to empirical win probabilities.
///
/// **Hard Invariants:**
/// - Inactive (`calibratedProbability` returns `nil`) until at least `minimumSamples` (100) resolved filled trades exist.
/// - Strictly monotonic (`slopeA >= 0.05`) so a higher raw confluence score never produces a lower calibrated probability.
/// - **Display-Only:** The `minimumConfidencePercent` gate ALWAYS evaluates the RAW confluence score; calibrated probability
///   is surfaced alongside the score for honesty and Brier-score calibration only.
public struct ConfidenceCalibrator: Codable, Sendable, Equatable {
    public static let minimumSamples: Int = 100
    /// Effective pseudo-observation prior strength (`λ = 24`, inside `20–25`) for hierarchical
    /// Empirical Bayes L2 profile shrinkage centered on the disjoint out-of-profile global fit.
    public static let profilePriorPseudoSamples: Double = 24.0

    public let isActive: Bool
    public let sampleCount: Int
    public let slopeA: Double
    public let interceptB: Double
    public let oosBrierScore: Double?
    public let brierSkillScore: Double?
    public let expectedCalibrationError: Double?
    public let oosSampleCount: Int?

    public init(
        isActive: Bool,
        sampleCount: Int,
        slopeA: Double,
        interceptB: Double,
        oosBrierScore: Double? = nil,
        brierSkillScore: Double? = nil,
        expectedCalibrationError: Double? = nil,
        oosSampleCount: Int? = nil
    ) {
        self.isActive = isActive
        self.sampleCount = sampleCount
        self.slopeA = slopeA
        self.interceptB = interceptB
        self.oosBrierScore = oosBrierScore
        self.brierSkillScore = brierSkillScore
        self.expectedCalibrationError = expectedCalibrationError
        self.oosSampleCount = oosSampleCount
    }

    enum CodingKeys: String, CodingKey {
        case isActive, sampleCount, slopeA, interceptB
        case oosBrierScore, brierSkillScore, expectedCalibrationError, oosSampleCount
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        isActive = try c.decode(Bool.self, forKey: .isActive)
        sampleCount = try c.decode(Int.self, forKey: .sampleCount)
        slopeA = try c.decode(Double.self, forKey: .slopeA)
        interceptB = try c.decode(Double.self, forKey: .interceptB)
        oosBrierScore = try c.decodeIfPresent(Double.self, forKey: .oosBrierScore)
        brierSkillScore = try c.decodeIfPresent(Double.self, forKey: .brierSkillScore)
        expectedCalibrationError = try c.decodeIfPresent(Double.self, forKey: .expectedCalibrationError)
        oosSampleCount = try c.decodeIfPresent(Int.self, forKey: .oosSampleCount)
    }

    public static let inactive = ConfidenceCalibrator(
        isActive: false,
        sampleCount: 0,
        slopeA: 1.0,
        interceptB: 0.0
    )

    /// Fits L2-regularized Platt scaling `p(s) = sigmoid(a * x + b)` where `x = (score - 50) / 25`
    /// using deterministic active-set projected Newton-Raphson updates with Platt target smoothing,
    /// and attaches chronological expanding-window OOS metrics whenever `N > minimumSamples`.
    public static func fit(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> ConfidenceCalibrator {
        let ordered = chronologicallySortedEligible(records: records, filter: filter)
        let samples = ordered.map { rec -> (score: Double, isWin: Bool) in
            let prob = rec.predictedProbability.isFinite ? min(1.0, max(0.0, rec.predictedProbability)) : 0.5
            return (score: prob * 100.0, isWin: filter.isCountedWin(rec.status))
        }
        return fitPlatt(samples: samples)
    }

    /// Fits walk-forward Platt scaling directly over resolved automatic `TrackedJournalTrade` entries
    /// (defaults to `.strongSignals`, excluding `.pending`, `.live`, and `.expired`; strictly inactive until `N >= minimumSamples`).
    public static func fit(
        journalEntries: [TrackedJournalTrade],
        section: JournalSection? = .strongSignals
    ) -> ConfidenceCalibrator {
        let eligible = journalEntries.filter { entry in
            guard !entry.isLookaheadQuarantined, !entry.isLiveTickDrivenResolution else { return false }
            let sectionMatches = section.map { entry.section == $0 } ?? true
            return sectionMatches && (entry.status.isCountedWin || entry.status.isCountedLoss)
        }.sorted { lhs, rhs in
            let lt = lhs.closedAt ?? lhs.tp1HitAt ?? lhs.createdAt
            let rt = rhs.closedAt ?? rhs.tp1HitAt ?? rhs.createdAt
            if lt != rt { return lt < rt }
            return lhs.id < rhs.id
        }
        let samples: [(score: Double, isWin: Bool)] = eligible.map { entry in
            let safeScore = entry.score.isFinite ? min(100.0, max(0.0, entry.score)) : 50.0
            return (score: safeScore, isWin: entry.status.isCountedWin)
        }
        return fitPlatt(samples: samples)
    }

    /// Strictly causal chronological expanding-window out-of-sample (OOS) evaluation:
    /// sorts resolved filled records chronologically, and for each trade `k >= minimumSamples`
    /// predicts `p_OOS(k)` using a Platt calibrator fitted strictly on `0 ..< k`.
    /// Returns `nil` when `eligible.count <= minimumSamples`.
    public static func evaluateOutOfSample(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> OutOfSampleCalibrationMetrics? {
        let ordered = chronologicallySortedEligible(records: records, filter: filter)
        let samples = ordered.map { rec -> (score: Double, isWin: Bool) in
            let prob = rec.predictedProbability.isFinite ? min(1.0, max(0.0, rec.predictedProbability)) : 0.5
            return (score: prob * 100.0, isWin: filter.isCountedWin(rec.status))
        }
        return evaluateOutOfSample(orderedSamples: samples)
    }

    private static func chronologicallySortedEligible(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig
    ) -> [SignalOutcomeRecord] {
        records.filter {
            filter.matchesRecord($0) && filter.isCountedInWinRateDenominator($0.status)
        }.sorted { lhs, rhs in
            let lt = lhs.resolvedAtEpochSeconds ?? lhs.entryBarCloseEpochSeconds ?? 0.0
            let rt = rhs.resolvedAtEpochSeconds ?? rhs.entryBarCloseEpochSeconds ?? 0.0
            if lt != rt { return lt < rt }
            return lhs.signalId < rhs.signalId
        }
    }

    private static func evaluateOutOfSample(
        orderedSamples: [(score: Double, isWin: Bool)]
    ) -> OutOfSampleCalibrationMetrics? {
        let total = orderedSamples.count
        guard total > minimumSamples else { return nil }

        let oosCount = total - minimumSamples
        // For N <= 300, stride == 1 (exact refit at every trade k). For very large histories,
        // stride bounds refits at <= 200 while staying 100% strictly causal (only training on 0..<k).
        let refitStride = max(1, oosCount / 200)
        var currentA = 1.0
        var currentB = 0.0
        var hasFit = false

        var brierSum = 0.0
        var winSum = 0.0
        // 10 equal-width probability bins over [0.0, 1.0] for Expected Calibration Error (ECE)
        var binCounts = Array(repeating: 0, count: 10)
        var binPredSums = Array(repeating: 0.0, count: 10)
        var binWinSums = Array(repeating: 0.0, count: 10)

        for k in minimumSamples..<total {
            if !hasFit || ((k - minimumSamples) % refitStride == 0) {
                let prefix = Array(orderedSamples[0..<k])
                let params = solvePlattParameters(
                    samples: prefix,
                    priorA: 1.0,
                    priorB: 0.0,
                    priorLambda: 1e-2,
                    useTargetSmoothing: true,
                    initialA: hasFit ? currentA : nil,
                    initialB: hasFit ? currentB : nil
                )
                currentA = params.a
                currentB = params.b
                hasFit = true
            }

            let sample = orderedSamples[k]
            let x = (sample.score - 50.0) / 25.0
            let z = max(-30.0, min(30.0, currentA * x + currentB))
            let p = max(0.01, min(0.99, 1.0 / (1.0 + exp(-z))))
            let y = sample.isWin ? 1.0 : 0.0

            let diff = p - y
            brierSum += diff * diff
            winSum += y

            let binIdx = min(9, max(0, Int(p * 10.0)))
            binCounts[binIdx] += 1
            binPredSums[binIdx] += p
            binWinSums[binIdx] += y
        }

        let m = Double(oosCount)
        let oosBrier = brierSum / m
        let yBar = winSum / m
        let climBrier = yBar * (1.0 - yBar)
        let bss: Double? = (climBrier > 1e-12) ? (1.0 - (oosBrier / climBrier)) : nil

        var ece = 0.0
        for b in 0..<10 where binCounts[b] > 0 {
            let nb = Double(binCounts[b])
            let meanP = binPredSums[b] / nb
            let meanY = binWinSums[b] / nb
            ece += (nb / m) * abs(meanP - meanY)
        }

        return OutOfSampleCalibrationMetrics(
            oosSampleCount: oosCount,
            oosBrierScore: oosBrier,
            climatologyBrierScore: climBrier,
            brierSkillScore: bss,
            expectedCalibrationError: max(0.0, min(1.0, ece))
        )
    }

    private static func fitPlatt(samples: [(score: Double, isWin: Bool)]) -> ConfidenceCalibrator {
        guard samples.count >= minimumSamples else {
            return ConfidenceCalibrator(
                isActive: false,
                sampleCount: samples.count,
                slopeA: 1.0,
                interceptB: 0.0
            )
        }

        let params = solvePlattParameters(
            samples: samples,
            priorA: 1.0,
            priorB: 0.0,
            priorLambda: 1e-2,
            useTargetSmoothing: true
        )
        let oos = evaluateOutOfSample(orderedSamples: samples)

        return ConfidenceCalibrator(
            isActive: true,
            sampleCount: samples.count,
            slopeA: params.a,
            interceptB: params.b,
            oosBrierScore: oos?.oosBrierScore,
            brierSkillScore: oos?.brierSkillScore,
            expectedCalibrationError: oos?.expectedCalibrationError,
            oosSampleCount: oos?.oosSampleCount
        )
    }

    /// Active-set projected Newton-Raphson solver for box-constrained L2-regularized Platt scaling:
    /// `a in [0.05, 10.0]`, `b in [-8.0, 8.0]`, centered on Gaussian prior `(priorA, priorB)`
    /// with curvature weight `priorLambda`. Preserves Sprint 1 P0-02 convergence on noisy/flat/inverted data.
    private static func solvePlattParameters(
        samples: [(score: Double, isWin: Bool)],
        priorA: Double,
        priorB: Double,
        priorLambda: Double,
        useTargetSmoothing: Bool,
        initialA: Double? = nil,
        initialB: Double? = nil
    ) -> (a: Double, b: Double) {
        let clampedPriorA = max(0.05, min(10.0, priorA.isFinite ? priorA : 1.0))
        let clampedPriorB = max(-8.0, min(8.0, priorB.isFinite ? priorB : 0.0))
        guard !samples.isEmpty else {
            return (clampedPriorA, clampedPriorB)
        }

        let xs: [Double] = samples.map { ($0.score - 50.0) / 25.0 }
        let ts: [Double]
        if useTargetSmoothing {
            let nPos = Double(samples.filter(\.isWin).count)
            let nNeg = Double(samples.count) - nPos
            // Platt target smoothing avoids infinite weights on linearly separable subsets
            let tPos = (nPos + 1.0) / (nPos + 2.0)
            let tNeg = 1.0 / (nNeg + 2.0)
            ts = samples.map { $0.isWin ? tPos : tNeg }
        } else {
            ts = samples.map { $0.isWin ? 1.0 : 0.0 }
        }

        var a = max(0.05, min(10.0, initialA ?? clampedPriorA))
        var b = max(-8.0, min(8.0, initialB ?? clampedPriorB))
        let lambda = max(1e-6, priorLambda)

        func loss(_ ca: Double, _ cb: Double) -> Double {
            var total = 0.5 * lambda * ((ca - clampedPriorA) * (ca - clampedPriorA) + (cb - clampedPriorB) * (cb - clampedPriorB))
            for idx in 0..<xs.count {
                let z = max(-30.0, min(30.0, ca * xs[idx] + cb))
                let log1pExp = z > 0 ? (z + log1p(exp(-z))) : log1p(exp(z))
                total += log1pExp - ts[idx] * z
            }
            return total
        }

        for _ in 0..<60 {
            var gA = lambda * (a - clampedPriorA)
            var gB = lambda * (b - clampedPriorB)
            var hAA = lambda
            var hBB = lambda
            var hAB = 0.0

            for idx in 0..<xs.count {
                let x = xs[idx]
                let t = ts[idx]
                let z = max(-30.0, min(30.0, a * x + b))
                let p = 1.0 / (1.0 + exp(-z))
                let diff = p - t
                let w = max(1e-6, p * (1.0 - p))

                gA += diff * x
                gB += diff
                hAA += w * x * x
                hBB += w
                hAB += w * x
            }

            // Active-set box constraints: a in [0.05, 10.0], b in [-8.0, 8.0]
            let aAtLow = (a <= 0.05 + 1e-12) && (gA > 0)
            let aAtHigh = (a >= 10.0 - 1e-12) && (gA < 0)
            let bAtLow = (b <= -8.0 + 1e-12) && (gB > 0)
            let bAtHigh = (b >= 8.0 - 1e-12) && (gB < 0)
            let aFixed = aAtLow || aAtHigh
            let bFixed = bAtLow || bAtHigh

            let projectedGradNorm = (aFixed ? 0.0 : abs(gA)) + (bFixed ? 0.0 : abs(gB))
            if (aFixed && bFixed) || projectedGradNorm < 1e-7 {
                break
            }

            let stepA: Double
            let stepB: Double
            if aFixed {
                stepA = 0.0
                stepB = gB / max(hBB, 1e-12)
            } else if bFixed {
                stepA = gA / max(hAA, 1e-12)
                stepB = 0.0
            } else {
                let det = hAA * hBB - hAB * hAB
                if det.isFinite && abs(det) > 1e-12 {
                    stepA = (hBB * gA - hAB * gB) / det
                    stepB = (-hAB * gA + hAA * gB) / det
                } else {
                    stepA = gA / max(hAA, 1e-12)
                    stepB = gB / max(hBB, 1e-12)
                }
            }

            let currentLoss = loss(a, b)

            func armijoSearch(dirA: Double, dirB: Double) -> (improved: Bool, nextA: Double, nextB: Double) {
                var alpha = 1.0
                for _ in 0..<20 {
                    let candA = max(0.05, min(10.0, a - alpha * dirA))
                    let candB = max(-8.0, min(8.0, b - alpha * dirB))
                    let dA = candA - a
                    let dB = candB - b
                    let directionalDeriv = gA * dA + gB * dB
                    if directionalDeriv < 0.0 {
                        let candLoss = loss(candA, candB)
                        if candLoss.isFinite && candLoss <= currentLoss + 1e-4 * directionalDeriv {
                            return (true, candA, candB)
                        }
                    }
                    alpha *= 0.5
                }
                return (false, a, b)
            }

            var result = armijoSearch(dirA: stepA, dirB: stepB)
            if !result.improved {
                // Diagonally preconditioned projected gradient fallback guarantees descent under box projection
                let pgA = aFixed ? 0.0 : (gA / max(hAA, 1e-12))
                let pgB = bFixed ? 0.0 : (gB / max(hBB, 1e-12))
                result = armijoSearch(dirA: pgA, dirB: pgB)
            }

            if !result.improved { break }
            let delta = abs(result.nextA - a) + abs(result.nextB - b)
            a = result.nextA
            b = result.nextB
            if delta < 1e-8 { break }
        }

        return (a, b)
    }

    /// Slice-aware hierarchical Empirical Bayes Platt calibrator for `activeProfileKey`:
    /// fits a strictly disjoint out-of-profile global prior `(priorA, priorB)` (eliminating baseline
    /// self-contamination) and minimizes the profile logistic NLL with a smooth Gaussian L2 prior
    /// (`λ_pseudo = 24`, precision `0.25 * 24 = 6.0`), eliminating the abrupt `N = 99 -> 100` cliff.
    public static func fit(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed,
        activeProfileKey: String?
    ) -> ConfidenceCalibrator {
        guard let rawKey = activeProfileKey, !rawKey.isEmpty else {
            return fit(records: records, filter: filter)
        }

        let orderedEligible = chronologicallySortedEligible(records: records, filter: filter)
        guard orderedEligible.count >= minimumSamples else {
            return ConfidenceCalibrator(
                isActive: false,
                sampleCount: orderedEligible.count,
                slopeA: 1.0,
                interceptB: 0.0
            )
        }

        let targetKey = ActiveStrategyProfile.normalizedKey(rawKey)
        let matchingRecords = orderedEligible.filter { $0.effectiveStrategyProfileKey == targetKey }
        let otherRecords = orderedEligible.filter { $0.effectiveStrategyProfileKey != targetKey }

        func toSamples(_ slice: [SignalOutcomeRecord]) -> [(score: Double, isWin: Bool)] {
            slice.map { rec in
                let prob = rec.predictedProbability.isFinite ? min(1.0, max(0.0, rec.predictedProbability)) : 0.5
                return (score: prob * 100.0, isWin: filter.isCountedWin(rec.status))
            }
        }

        // If no trades match the active profile yet, fall back cleanly to the overall global fit
        if matchingRecords.isEmpty {
            return fitPlatt(samples: toSamples(orderedEligible))
        }
        // If ALL eligible trades belong to the active profile, fit directly without an empty disjoint prior
        if otherRecords.isEmpty {
            return fitPlatt(samples: toSamples(matchingRecords))
        }

        let otherSamples = toSamples(otherRecords)
        let matchingSamples = toSamples(matchingRecords)

        // Fit strictly disjoint out-of-profile global prior (zero double-counting of `matching`)
        let priorParams = solvePlattParameters(
            samples: otherSamples,
            priorA: 1.0,
            priorB: 0.0,
            priorLambda: otherSamples.count >= minimumSamples ? 1e-2 : 1.0,
            useTargetSmoothing: otherSamples.count >= minimumSamples
        )

        // Smooth hierarchical Empirical Bayes MAP fit centered on `(priorA, priorB)` across all n >= 1.
        // Because logistic Fisher information per observation is ~0.25, priorLambda = 0.25 * 24 = 6.0
        // gives smooth shrinkage weight w(n) ≈ n / (n + 24) with zero discontinuity at n = 99 -> 100.
        let ebPriorLambda = 0.25 * profilePriorPseudoSamples
        let posterior = solvePlattParameters(
            samples: matchingSamples,
            priorA: priorParams.a,
            priorB: priorParams.b,
            priorLambda: ebPriorLambda,
            useTargetSmoothing: false
        )

        let oos = evaluateOutOfSample(orderedSamples: matchingSamples.count > minimumSamples ? matchingSamples : toSamples(orderedEligible))

        return ConfidenceCalibrator(
            isActive: true,
            sampleCount: orderedEligible.count,
            slopeA: posterior.a,
            interceptB: posterior.b,
            oosBrierScore: oos?.oosBrierScore,
            brierSkillScore: oos?.brierSkillScore,
            expectedCalibrationError: oos?.expectedCalibrationError,
            oosSampleCount: oos?.oosSampleCount
        )
    }

    /// Maps a raw confluence score (`0...100`) to a calibrated win probability (`0.01...0.99`),
    /// or `nil` if fewer than `minimumSamples` (100) resolved filled trades have been observed.
    public func calibratedProbability(forRawScore rawScorePercent: Double) -> Double? {
        guard isActive, rawScorePercent.isFinite else { return nil }
        let x = (rawScorePercent - 50.0) / 25.0
        let z = max(-30.0, min(30.0, slopeA * x + interceptB))
        let p = 1.0 / (1.0 + exp(-z))
        return max(0.01, min(0.99, p))
    }

    /// Computes equal-width reliability diagram bins comparing predicted probabilities (calibrated when
    /// `calibrator` is active, else raw score / 100) against empirical win rates with Wilson 95% CIs.
    public static func reliabilityDiagram(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed,
        calibrator: ConfidenceCalibrator? = nil,
        binCount: Int = 10
    ) -> [ReliabilityBinStat] {
        let ordered = chronologicallySortedEligible(records: records, filter: filter)
        guard !ordered.isEmpty else { return [] }

        let safeBins = max(2, min(20, binCount))
        let width = 1.0 / Double(safeBins)
        var predSums = Array(repeating: 0.0, count: safeBins)
        var wins = Array(repeating: 0, count: safeBins)
        var counts = Array(repeating: 0, count: safeBins)

        for rec in ordered {
            let rawProb = rec.predictedProbability.isFinite ? min(1.0, max(0.0, rec.predictedProbability)) : 0.5
            let predProb: Double
            if let cal = calibrator, cal.isActive, let calP = cal.calibratedProbability(forRawScore: rawProb * 100.0) {
                predProb = calP
            } else {
                predProb = rawProb
            }
            let binIdx = min(safeBins - 1, max(0, Int(floor(predProb / width))))
            counts[binIdx] += 1
            predSums[binIdx] += predProb
            if filter.isCountedWin(rec.status) {
                wins[binIdx] += 1
            }
        }

        var output: [ReliabilityBinStat] = []
        for idx in 0..<safeBins where counts[idx] > 0 {
            let n = counts[idx]
            let w = wins[idx]
            let l = n - w
            let lower = Double(idx) * width
            let upper = min(1.0, Double(idx + 1) * width)
            let meanPred = predSums[idx] / Double(n)
            let empWR = Double(w) / Double(n)
            let loPct = Int((lower * 100.0).rounded())
            let hiPct = Int((upper * 100.0).rounded())
            output.append(ReliabilityBinStat(
                id: "rel_bin_\(loPct)_\(hiPct)",
                label: "\(loPct)–\(hiPct)%",
                binLower: lower,
                binUpper: upper,
                meanPredictedProbability: meanPred,
                empiricalWinRate: empWR,
                sampleCount: n,
                wins: w,
                losses: l,
                winRateCI: WilsonInterval.compute(wins: w, total: n),
                calibrationGap: empWR - meanPred
            ))
        }
        return output
    }

    /// Detects chronological calibration & win-rate drift between earlier baseline history and the
    /// most recent `recentWindow` resolved filled trades. Returns `nil` when fewer than `recentWindow + 10`
    /// resolved trades exist.
    public static func detectDrift(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed,
        recentWindow: Int = 30
    ) -> CalibrationDriftReport? {
        let ordered = chronologicallySortedEligible(records: records, filter: filter)
        let window = max(10, recentWindow)
        guard ordered.count >= window + 10 else { return nil }

        let splitIndex = ordered.count - window
        let baseline = ordered[0..<splitIndex]
        let recent = ordered[splitIndex..<ordered.count]

        func sliceMetrics(_ slice: ArraySlice<SignalOutcomeRecord>) -> (winRate: Double, brier: Double) {
            var winCount = 0
            var brierSum = 0.0
            for rec in slice {
                let p = rec.predictedProbability.isFinite ? min(1.0, max(0.0, rec.predictedProbability)) : 0.5
                let y = filter.isCountedWin(rec.status) ? 1.0 : 0.0
                if y > 0.5 { winCount += 1 }
                let diff = p - y
                brierSum += diff * diff
            }
            let n = Double(max(1, slice.count))
            return (Double(winCount) / n, brierSum / n)
        }

        let baseM = sliceMetrics(baseline)
        let recM = sliceMetrics(recent)
        let wrDelta = recM.winRate - baseM.winRate
        let brierDelta = recM.brier - baseM.brier

        let isDrifting = (baseline.count >= 20 && recent.count >= 15) && (brierDelta >= 0.04 || wrDelta <= -0.12)
        let isWatch = !isDrifting && (brierDelta >= 0.02 || wrDelta <= -0.07)
        let statusLabel = isDrifting ? "Drift Alert" : (isWatch ? "Watch" : "Stable")
        let wrDeltaPct = Int((wrDelta * 100.0).rounded())
        let summaryText: String
        if isDrifting {
            summaryText = "Recent \(recent.count) trades drifted (\(wrDeltaPct >= 0 ? "+\(wrDeltaPct)" : "\(wrDeltaPct)")% WR, Brier \(String(format: "%+.3f", brierDelta)) vs prior \(baseline.count))."
        } else if isWatch {
            summaryText = "Mild shift in last \(recent.count) trades (\(wrDeltaPct >= 0 ? "+\(wrDeltaPct)" : "\(wrDeltaPct)")% WR, Brier \(String(format: "%+.3f", brierDelta)))."
        } else {
            summaryText = "Calibration stable across recent \(recent.count) trades vs \(baseline.count) baseline (Brier \(String(format: "%+.3f", brierDelta)))."
        }

        return CalibrationDriftReport(
            baselineSampleCount: baseline.count,
            recentSampleCount: recent.count,
            baselineWinRate: baseM.winRate,
            recentWinRate: recM.winRate,
            winRateDelta: wrDelta,
            baselineBrierScore: baseM.brier,
            recentBrierScore: recM.brier,
            brierDelta: brierDelta,
            isDrifting: isDrifting,
            statusLabel: statusLabel,
            summaryText: summaryText
        )
    }
}
