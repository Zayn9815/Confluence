import Foundation

/// Portfolio correlated-heat risk tier derived from effective correlated risk `sqrt(wᵀ Σ w)`.
public enum PortfolioHeatLevel: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case low
    case moderate
    case elevated
    case critical

    public var displayLabel: String {
        switch self {
        case .low: return "Low Heat"
        case .moderate: return "Moderate Heat"
        case .elevated: return "Elevated Heat"
        case .critical: return "Critical Heat"
        }
    }
}

/// Single open or proposed directional risk allocation entering `PortfolioHeatEstimator`.
public struct PortfolioHeatPosition: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let symbol: String
    public let marketClass: MarketClass
    public let direction: TradeDirection
    /// Non-negative percentage of account equity risked if Stop Loss is hit (e.g., `1.0` = 1% equity risk).
    public let riskPercent: Double

    public init(
        id: String? = nil,
        symbol: String,
        marketClass: MarketClass,
        direction: TradeDirection,
        riskPercent: Double
    ) {
        self.id = id ?? "\(symbol.uppercased())|\(direction.rawValue)"
        self.symbol = symbol
        self.marketClass = marketClass
        self.direction = direction
        self.riskPercent = (riskPercent.isFinite && riskPercent > 0) ? riskPercent : 0.0
    }
}

/// Factor-cluster concentration breakdown when 2+ positions stack correlated risk.
public struct ClusterHeatWarning: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { clusterName }
    public let clusterName: String
    public let symbols: [String]
    public let undiversifiedRiskPercent: Double
    public let correlatedHeatPercent: Double
    public let summaryText: String

    public init(
        clusterName: String,
        symbols: [String],
        undiversifiedRiskPercent: Double,
        correlatedHeatPercent: Double,
        summaryText: String
    ) {
        self.clusterName = clusterName
        self.symbols = symbols
        self.undiversifiedRiskPercent = undiversifiedRiskPercent.isFinite ? max(0.0, undiversifiedRiskPercent) : 0.0
        self.correlatedHeatPercent = correlatedHeatPercent.isFinite ? max(0.0, correlatedHeatPercent) : 0.0
        self.summaryText = summaryText
    }
}

/// Effective correlated portfolio heat report comparing naive sum-of-risks vs `sqrt(wᵀ Σ w)`.
public struct PortfolioHeatReport: Codable, Sendable, Equatable, Hashable {
    public let positionCount: Int
    public let undiversifiedRiskPercent: Double
    public let correlatedHeatPercent: Double
    /// Ratio `correlatedHeatPercent / undiversifiedRiskPercent` in `[0.0, 1.0]` (`1.0` = zero diversification).
    public let diversificationRatio: Double
    public let heatLevel: PortfolioHeatLevel
    public let estimatedRiskAccount: Double?
    public let clusterWarnings: [ClusterHeatWarning]
    public let usedLiveCorrelationPairs: Int
    public let usedFallbackClusterPairs: Int
    public let summaryText: String

    public init(
        positionCount: Int,
        undiversifiedRiskPercent: Double,
        correlatedHeatPercent: Double,
        diversificationRatio: Double,
        heatLevel: PortfolioHeatLevel,
        estimatedRiskAccount: Double? = nil,
        clusterWarnings: [ClusterHeatWarning] = [],
        usedLiveCorrelationPairs: Int = 0,
        usedFallbackClusterPairs: Int = 0,
        summaryText: String
    ) {
        self.positionCount = max(0, positionCount)
        self.undiversifiedRiskPercent = undiversifiedRiskPercent.isFinite ? max(0.0, undiversifiedRiskPercent) : 0.0
        self.correlatedHeatPercent = correlatedHeatPercent.isFinite ? max(0.0, correlatedHeatPercent) : 0.0
        self.diversificationRatio = diversificationRatio.isFinite ? min(1.0, max(0.0, diversificationRatio)) : 1.0
        self.heatLevel = heatLevel
        self.estimatedRiskAccount = (estimatedRiskAccount?.isFinite == true && estimatedRiskAccount! >= 0) ? estimatedRiskAccount : nil
        self.clusterWarnings = clusterWarnings
        self.usedLiveCorrelationPairs = max(0, usedLiveCorrelationPairs)
        self.usedFallbackClusterPairs = max(0, usedFallbackClusterPairs)
        self.summaryText = summaryText
    }
}

/// Marginal correlated portfolio risk delta caused by adding a candidate trade to an existing book.
public struct PortfolioHeatMarginalImpact: Codable, Sendable, Equatable, Hashable {
    public let beforeReport: PortfolioHeatReport
    public let afterReport: PortfolioHeatReport
    public let marginalHeatDeltaPercent: Double

    public init(
        beforeReport: PortfolioHeatReport,
        afterReport: PortfolioHeatReport,
        marginalHeatDeltaPercent: Double
    ) {
        self.beforeReport = beforeReport
        self.afterReport = afterReport
        self.marginalHeatDeltaPercent = marginalHeatDeltaPercent.isFinite ? marginalHeatDeltaPercent : 0.0
    }
}

/// Pure-Swift Foundation-only correlated portfolio heat estimator (`sqrt(wᵀ Σ w)`).
/// Uses rolling Pearson log-return correlation from `CorrelationAnalyzer`, signed macro-factor
/// cluster fallbacks, and pure-Swift cyclic Jacobi eigendecomposition PSD projection (zero `Accelerate` imports).
public enum PortfolioHeatEstimator {
    public static func heatLevel(forCorrelatedHeatPercent heat: Double) -> PortfolioHeatLevel {
        guard heat.isFinite, heat >= 0 else { return .low }
        if heat >= 8.0 { return .critical }
        if heat >= 5.0 { return .elevated }
        if heat >= 3.0 { return .moderate }
        return .low
    }

    public static func estimate(
        positions: [PortfolioHeatPosition],
        candlesBySymbol: [String: [Candle]] = [:],
        accountBalance: Double? = nil,
        fallbackClusterCorrelation: Double = 0.75
    ) -> PortfolioHeatReport {
        let validPositions = positions.filter {
            ($0.direction == .long || $0.direction == .short)
                && $0.riskPercent.isFinite
                && $0.riskPercent > 0.0
        }
        let safeBalance: Double? = (accountBalance?.isFinite == true && accountBalance! > 0) ? accountBalance : nil

        guard !validPositions.isEmpty else {
            return PortfolioHeatReport(
                positionCount: 0,
                undiversifiedRiskPercent: 0.0,
                correlatedHeatPercent: 0.0,
                diversificationRatio: 1.0,
                heatLevel: .low,
                estimatedRiskAccount: safeBalance.map { _ in 0.0 },
                clusterWarnings: [],
                usedLiveCorrelationPairs: 0,
                usedFallbackClusterPairs: 0,
                summaryText: "No active directional risk positions."
            )
        }

        let safeFallback = fallbackClusterCorrelation.isFinite
            ? min(0.95, max(0.0, fallbackClusterCorrelation))
            : 0.75

        let n = validPositions.count
        let weights: [Double] = validPositions.map { pos in
            (pos.direction == .long ? 1.0 : -1.0) * pos.riskPercent
        }
        let undiversified = validPositions.reduce(0.0) { $0 + $1.riskPercent }

        if n == 1 {
            let heat = validPositions[0].riskPercent
            let level = heatLevel(forCorrelatedHeatPercent: heat)
            let riskAccount = safeBalance.map { $0 * (heat / 100.0) }
            return PortfolioHeatReport(
                positionCount: 1,
                undiversifiedRiskPercent: undiversified,
                correlatedHeatPercent: heat,
                diversificationRatio: 1.0,
                heatLevel: level,
                estimatedRiskAccount: riskAccount,
                clusterWarnings: [],
                usedLiveCorrelationPairs: 0,
                usedFallbackClusterPairs: 0,
                summaryText: "1 position · Effective heat \(String(format: "%.2f%%", heat)) (\(level.displayLabel))."
            )
        }

        // Build symmetric correlation matrix R (diagonal 1.0)
        var matrix = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            matrix[i][i] = 1.0
        }

        var livePairCount = 0
        var fallbackPairCount = 0
        var candlesCache: [String: [Candle]] = [:]
        for (k, v) in candlesBySymbol {
            candlesCache[k.uppercased()] = v
        }

        for i in 0..<n {
            let posI = validPositions[i]
            let symI = posI.symbol.uppercased()
            let factorI = CorrelationAnalyzer.macroFactor(for: posI.symbol, marketClass: posI.marketClass)

            for j in (i + 1)..<n {
                let posJ = validPositions[j]
                let symJ = posJ.symbol.uppercased()

                let rho: Double
                if symI == symJ {
                    rho = 1.0
                } else if let sI = candlesCache[symI],
                          let sJ = candlesCache[symJ],
                          let liveRho = CorrelationAnalyzer.rollingPearsonCorrelation(seriesA: sI, seriesB: sJ),
                          liveRho.isFinite {
                    rho = min(1.0, max(-1.0, liveRho))
                    livePairCount += 1
                } else if let fI = factorI,
                          let fJ = CorrelationAnalyzer.macroFactor(for: posJ.symbol, marketClass: posJ.marketClass),
                          fI.factorName == fJ.factorName {
                    rho = Double(fI.sign * fJ.sign) * safeFallback
                    fallbackPairCount += 1
                } else {
                    rho = 0.0
                }

                matrix[i][j] = rho
                matrix[j][i] = rho
            }
        }

        let psdMatrix = projectToNearestPSDCorrelation(matrix)
        let correlatedHeat = computeQuadraticHeat(weights: weights, corrMatrix: psdMatrix, undiversifiedRisk: undiversified)
        let divRatio = (undiversified > 1e-12) ? min(1.0, max(0.0, correlatedHeat / undiversified)) : 1.0
        let level = heatLevel(forCorrelatedHeatPercent: correlatedHeat)
        let riskAccount = safeBalance.map { $0 * (correlatedHeat / 100.0) }

        // Build per-cluster warnings for any macro-factor bucket with >= 2 stacked positions
        var clusterIndices: [String: [Int]] = [:]
        for i in 0..<n {
            let pos = validPositions[i]
            let factorName = CorrelationAnalyzer.macroFactor(for: pos.symbol, marketClass: pos.marketClass)?.factorName
                ?? pos.marketClass.displayName
            clusterIndices[factorName, default: []].append(i)
        }

        var clusterWarnings: [ClusterHeatWarning] = []
        for (clusterName, indices) in clusterIndices where indices.count >= 2 {
            let subWeights = indices.map { weights[$0] }
            let subUndiv = indices.reduce(0.0) { $0 + validPositions[$1].riskPercent }
            let k = indices.count
            var subMatrix = Array(repeating: Array(repeating: 0.0, count: k), count: k)
            for a in 0..<k {
                for b in 0..<k {
                    subMatrix[a][b] = psdMatrix[indices[a]][indices[b]]
                }
            }
            let subHeat = computeQuadraticHeat(weights: subWeights, corrMatrix: subMatrix, undiversifiedRisk: subUndiv)
            // Warn when effective cluster heat exceeds 60% of sum-of-risks (non-hedged concentration)
            if subHeat >= max(1.0, subUndiv * 0.60) {
                let uniqueSyms = Array(Set(indices.map { validPositions[$0].symbol })).sorted()
                let text = "\(clusterName): \(String(format: "%.2f%%", subHeat)) correlated heat across \(uniqueSyms.joined(separator: ", ")) (naive \(String(format: "%.2f%%", subUndiv)))."
                clusterWarnings.append(ClusterHeatWarning(
                    clusterName: clusterName,
                    symbols: uniqueSyms,
                    undiversifiedRiskPercent: subUndiv,
                    correlatedHeatPercent: subHeat,
                    summaryText: text
                ))
            }
        }
        clusterWarnings.sort { lhs, rhs in
            if abs(lhs.correlatedHeatPercent - rhs.correlatedHeatPercent) > 1e-9 {
                return lhs.correlatedHeatPercent > rhs.correlatedHeatPercent
            }
            return lhs.clusterName < rhs.clusterName
        }

        let summaryText = "\(n) positions · Correlated heat \(String(format: "%.2f%%", correlatedHeat)) vs naive \(String(format: "%.2f%%", undiversified)) (\(level.displayLabel))."

        return PortfolioHeatReport(
            positionCount: n,
            undiversifiedRiskPercent: undiversified,
            correlatedHeatPercent: correlatedHeat,
            diversificationRatio: divRatio,
            heatLevel: level,
            estimatedRiskAccount: riskAccount,
            clusterWarnings: clusterWarnings,
            usedLiveCorrelationPairs: livePairCount,
            usedFallbackClusterPairs: fallbackPairCount,
            summaryText: summaryText
        )
    }

    /// Convenience wrapper estimating correlated heat across active directional `TradeSignal` rows
    /// (defaults to `.strongSignal` entries with uniform `riskPercentPerTrade`).
    public static func estimate(
        signals: [TradeSignal],
        riskPercentPerTrade: Double = 1.0,
        candlesBySymbol: [String: [Candle]] = [:],
        accountBalance: Double? = nil
    ) -> PortfolioHeatReport {
        let safeRisk = (riskPercentPerTrade.isFinite && riskPercentPerTrade > 0) ? riskPercentPerTrade : 1.0
        var mergedCandles = candlesBySymbol
        var positions: [PortfolioHeatPosition] = []

        for sig in signals where sig.category == .strongSignal && (sig.direction == .long || sig.direction == .short) {
            positions.append(PortfolioHeatPosition(
                id: sig.fingerprint,
                symbol: sig.symbol,
                marketClass: sig.marketClass,
                direction: sig.direction,
                riskPercent: safeRisk
            ))
            if mergedCandles[sig.symbol] == nil && !sig.recentCandles.isEmpty {
                mergedCandles[sig.symbol] = sig.recentCandles
            }
        }

        return estimate(
            positions: positions,
            candlesBySymbol: mergedCandles,
            accountBalance: accountBalance
        )
    }

    /// Evaluates the marginal correlated heat impact of adding `candidate` to an `existing` book.
    public static func evaluateMarginalImpact(
        existing: [PortfolioHeatPosition],
        candidate: PortfolioHeatPosition,
        candlesBySymbol: [String: [Candle]] = [:],
        accountBalance: Double? = nil
    ) -> PortfolioHeatMarginalImpact {
        let before = estimate(
            positions: existing,
            candlesBySymbol: candlesBySymbol,
            accountBalance: accountBalance
        )
        let after = estimate(
            positions: existing + [candidate],
            candlesBySymbol: candlesBySymbol,
            accountBalance: accountBalance
        )
        let delta = after.correlatedHeatPercent - before.correlatedHeatPercent
        return PortfolioHeatMarginalImpact(
            beforeReport: before,
            afterReport: after,
            marginalHeatDeltaPercent: delta
        )
    }

    // MARK: - Pure-Swift Jacobi PSD Projection & Quadratic Form

    private static func computeQuadraticHeat(
        weights: [Double],
        corrMatrix: [[Double]],
        undiversifiedRisk: Double
    ) -> Double {
        let n = weights.count
        guard n > 0, corrMatrix.count == n else { return 0.0 }
        var quad = 0.0
        for i in 0..<n {
            let wi = weights[i]
            for j in 0..<n {
                quad += wi * corrMatrix[i][j] * weights[j]
            }
        }
        let maxQuad = undiversifiedRisk * undiversifiedRisk
        let clampedQuad = min(maxQuad, max(0.0, quad.isFinite ? quad : 0.0))
        let heat = sqrt(clampedQuad)
        return heat.isFinite ? min(undiversifiedRisk, max(0.0, heat)) : 0.0
    }

    /// Projects an arbitrary symmetric correlation matrix onto the nearest positive semi-definite
    /// correlation matrix using pure-Swift cyclic Jacobi eigendecomposition (zero `Accelerate` imports).
    private static func projectToNearestPSDCorrelation(_ input: [[Double]]) -> [[Double]] {
        let n = input.count
        guard n >= 2 else { return input }

        var a = input
        var v = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            v[i][i] = 1.0
        }

        let maxIterations = min(200, max(30, 8 * n * n))
        for _ in 0..<maxIterations {
            var p = 0
            var q = 1
            var maxOffDiag = 0.0
            for i in 0..<n {
                for j in (i + 1)..<n {
                    let absVal = abs(a[i][j])
                    if absVal > maxOffDiag {
                        maxOffDiag = absVal
                        p = i
                        q = j
                    }
                }
            }
            if maxOffDiag <= 1e-12 {
                break
            }

            let app = a[p][p]
            let aqq = a[q][q]
            let apq = a[p][q]
            guard apq.isFinite, abs(apq) > 1e-15 else { break }

            let tau = (aqq - app) / (2.0 * apq)
            let t: Double
            if tau >= 0 {
                t = 1.0 / (tau + sqrt(1.0 + tau * tau))
            } else {
                t = -1.0 / (-tau + sqrt(1.0 + tau * tau))
            }
            let c = 1.0 / sqrt(1.0 + t * t)
            let s = t * c

            a[p][p] = app - t * apq
            a[q][q] = aqq + t * apq
            a[p][q] = 0.0
            a[q][p] = 0.0

            for k in 0..<n where k != p && k != q {
                let akp = a[k][p]
                let akq = a[k][q]
                let newKP = c * akp - s * akq
                let newKQ = s * akp + c * akq
                a[k][p] = newKP
                a[p][k] = newKP
                a[k][q] = newKQ
                a[q][k] = newKQ
            }

            for k in 0..<n {
                let vkp = v[k][p]
                let vkq = v[k][q]
                v[k][p] = c * vkp - s * vkq
                v[k][q] = s * vkp + c * vkq
            }
        }

        // Fast path: if already PSD (all eigenvalues >= -1e-12), return exact original matrix
        var needsProjection = false
        var eigenvalues = Array(repeating: 0.0, count: n)
        for i in 0..<n {
            let lam = a[i][i]
            if !lam.isFinite || lam < -1e-12 {
                needsProjection = true
            }
            eigenvalues[i] = (lam.isFinite && lam > 0.0) ? lam : 0.0
        }
        if !needsProjection {
            return input
        }

        // Reconstruct R_psd = V * diag(max(0, lambda)) * Vᵀ
        var psd = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            for j in i..<n {
                var sum = 0.0
                for k in 0..<n where eigenvalues[k] > 0.0 {
                    sum += v[i][k] * eigenvalues[k] * v[j][k]
                }
                psd[i][j] = sum
                psd[j][i] = sum
            }
        }

        // Re-scale diagonal back to unit variance correlation matrix
        var normalized = Array(repeating: Array(repeating: 0.0, count: n), count: n)
        for i in 0..<n {
            let di = psd[i][i]
            normalized[i][i] = 1.0
            for j in (i + 1)..<n {
                let dj = psd[j][j]
                let denom = sqrt(max(0.0, di * dj))
                let corr: Double = (denom > 1e-12) ? min(1.0, max(-1.0, psd[i][j] / denom)) : 0.0
                normalized[i][j] = corr
                normalized[j][i] = corr
            }
        }
        return normalized
    }
}
