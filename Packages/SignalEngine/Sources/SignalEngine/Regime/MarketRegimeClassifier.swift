import Foundation

public struct RegimeAssessment: Codable, Sendable, Equatable {
    public let regime: MarketRegime
    public let riskState: RiskState
    public let atrPercent: Double
    public let atrZScore: Double
    public let efficiencyRatio: Double
    public let rollingDrawdownPercent: Double
    public let summary: String

    public init(
        regime: MarketRegime,
        riskState: RiskState,
        atrPercent: Double,
        atrZScore: Double,
        efficiencyRatio: Double,
        rollingDrawdownPercent: Double,
        summary: String
    ) {
        self.regime = regime
        self.riskState = riskState
        self.atrPercent = atrPercent
        self.atrZScore = atrZScore
        self.efficiencyRatio = efficiencyRatio
        self.rollingDrawdownPercent = rollingDrawdownPercent
        self.summary = summary
    }
}

public enum MarketRegimeClassifier {
    /// Strictly causal regime classification computed solely from candles[0...endIndex].
    /// Uses Wilder's RMA ATR(14) z-score, Kaufman Efficiency Ratio, and a timeframe-aware ~24h shock window
    /// so orderly multi-week 4H/1D trends never false-trigger `.crisis`.
    /// Hard code rule: on `.crisis`, ALWAYS sets `riskState = .reduce`.
    public static func classify(
        candles: [Candle],
        upTo endIndex: Int? = nil,
        marketClass: MarketClass = .crypto,
        timeframe: Timeframe = .h1
    ) -> RegimeAssessment {
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= 20, candles[lastIdx].close.isFinite, candles[lastIdx].close > 0 else {
            return RegimeAssessment(
                regime: .meanReverting,
                riskState: .safe,
                atrPercent: 0,
                atrZScore: 0,
                efficiencyRatio: 0,
                rollingDrawdownPercent: 0,
                summary: "Insufficient bar history for regime classification."
            )
        }

        // Compute causal True Range series up to lastIdx
        var trs: [Double] = []
        trs.reserveCapacity(lastIdx + 1)
        for i in 0...lastIdx {
            let c = candles[i]
            if i == 0 {
                trs.append(max(0.0, c.rangeSize.isFinite ? c.rangeSize : 0.0))
            } else {
                let prevClose = candles[i - 1].close
                let tr = max(c.high - c.low, max(abs(c.high - prevClose), abs(c.low - prevClose)))
                trs.append(max(0.0, tr.isFinite ? tr : 0.0))
            }
        }

        // 14-bar Wilder RMA ATR series + scale-invariant ATR% series (prevents smooth exponential trends from faking vol expansion)
        let atrWindow = 14
        var atrSeries: [Double] = []
        var atrPctSeries: [Double] = []
        atrSeries.reserveCapacity(max(0, lastIdx - atrWindow + 2))
        atrPctSeries.reserveCapacity(max(0, lastIdx - atrWindow + 2))
        var runningATR = 0.0
        for j in 0..<atrWindow {
            runningATR += trs[j]
        }
        runningATR = max(0.0, runningATR / Double(atrWindow))
        atrSeries.append(runningATR)
        let firstRefClose = candles[atrWindow - 1].close
        atrPctSeries.append(firstRefClose > 0 ? (runningATR / firstRefClose) * 100.0 : 0.0)
        if atrWindow <= lastIdx {
            for i in atrWindow...lastIdx {
                runningATR = max(0.0, ((runningATR * Double(atrWindow - 1)) + trs[i]) / Double(atrWindow))
                atrSeries.append(runningATR)
                let c = candles[i].close
                atrPctSeries.append(c > 0 ? (runningATR / c) * 100.0 : 0.0)
            }
        }

        let currentATR = atrSeries.last ?? 0.0
        let lastClose = candles[lastIdx].close
        let relEps = max(Double.leastNormalMagnitude, lastClose * 1e-12)
        let atrPercent = lastClose > 0 ? (currentATR / lastClose) * 100.0 : 0.0

        // Out-of-sample baseline excludes current bar so sudden volatility spikes aren't dampened
        let priorATRSlice = atrSeries.count > 1 ? Array(atrSeries.dropLast().suffix(60)) : atrSeries
        let meanATR = priorATRSlice.reduce(0, +) / Double(max(priorATRSlice.count, 1))
        let priorATRPctSlice = atrPctSeries.count > 1 ? Array(atrPctSeries.dropLast().suffix(60)) : atrPctSeries
        let meanATRPct = priorATRPctSlice.reduce(0, +) / Double(max(priorATRPctSlice.count, 1))
        let variancePct = priorATRPctSlice.reduce(0.0) { acc, val in
            let d = val - meanATRPct
            return acc + d * d
        } / Double(max(priorATRPctSlice.count, 1))
        let stdATRPct = sqrt(max(variancePct, 0.0))
        let pctEps = max(1e-6, meanATRPct * 1e-6)
        let rawZ = stdATRPct > pctEps ? (atrPercent - meanATRPct) / stdATRPct : 0.0
        let atrZScore = rawZ.isFinite ? rawZ : 0.0

        // Kaufman Efficiency Ratio over 20 bars (0 = noisy mean-reverting, 1 = clean trend)
        let erLookback = min(20, lastIdx)
        let rawNetMove = abs(candles[lastIdx].close - candles[lastIdx - erLookback].close)
        let netMove = rawNetMove.isFinite ? rawNetMove : 0.0
        var pathLength = 0.0
        for i in (lastIdx - erLookback + 1)...lastIdx {
            let step = abs(candles[i].close - candles[i - 1].close)
            if step.isFinite {
                pathLength += step
            }
        }
        let efficiencyRatio = (pathLength.isFinite && pathLength > relEps) ? min(1.0, max(0.0, netMove / pathLength)) : 0.0

        // Timeframe-aware shock window (~24h intraday, max 6 bars on 4H, max 3 bars on 1D)
        let shockWindowBars = max(2, min(24, Int((24.0 * 3_600.0 / max(timeframe.seconds, 60.0)).rounded())))
        let shockStart = max(0, lastIdx - shockWindowBars)
        var peakHigh: Double? = nil
        var troughLow: Double? = nil
        for i in shockStart...lastIdx {
            let hi = candles[i].high
            let lo = candles[i].low
            if hi.isFinite && hi > 0 {
                peakHigh = peakHigh.map { max($0, hi) } ?? hi
            }
            if lo.isFinite && lo > 0 {
                troughLow = troughLow.map { min($0, lo) } ?? lo
            }
        }
        let downsideDDPct: Double = {
            guard let pk = peakHigh, pk > 0, lastClose.isFinite else { return 0.0 }
            let val = ((pk - lastClose) / pk) * 100.0
            return val.isFinite ? max(0.0, val) : 0.0
        }()
        let upsideRunUpPct: Double = {
            guard let tr = troughLow, tr > 0, lastClose.isFinite else { return 0.0 }
            let val = ((lastClose - tr) / tr) * 100.0
            return val.isFinite ? max(0.0, val) : 0.0
        }()
        let drawdownPct = max(downsideDDPct, upsideRunUpPct)
        let rawBarTRMult = meanATR > relEps ? trs[lastIdx] / meanATR : 1.0
        let lastBarTRMultiple = rawBarTRMult.isFinite ? rawBarTRMult : 1.0

        let crisisDrawdownThreshold: Double
        switch marketClass {
        case .forex: crisisDrawdownThreshold = 3.0
        case .metals, .indices: crisisDrawdownThreshold = 5.5
        case .stocks: crisisDrawdownThreshold = 8.0
        case .crypto: crisisDrawdownThreshold = 12.0
        }

        // Orderly bull trends do not trip crisis unless accompanied by panic volatility expansion
        let isCrashShock = downsideDDPct >= crisisDrawdownThreshold
        let isBlowoffVolatilityShock = upsideRunUpPct >= crisisDrawdownThreshold && (atrZScore >= 2.0 || lastBarTRMultiple >= 2.8)

        // Hard deterministic classification
        if atrZScore >= 3.0 || lastBarTRMultiple >= 4.2 || isCrashShock || isBlowoffVolatilityShock {
            return RegimeAssessment(
                regime: .crisis,
                riskState: .reduce,
                atrPercent: atrPercent,
                atrZScore: atrZScore,
                efficiencyRatio: efficiencyRatio,
                rollingDrawdownPercent: drawdownPct,
                summary: "Crisis volatility shock detected (ATR z=\(String(format: "%.2f", atrZScore)), bar=\(String(format: "%.1f", lastBarTRMultiple))x avg, shock=\(String(format: "%.1f", drawdownPct))%). Risk forced to REDUCE."
            )
        }

        if atrZScore >= 1.65 || lastBarTRMultiple >= 2.6 {
            return RegimeAssessment(
                regime: .highVol,
                riskState: .nearLimit,
                atrPercent: atrPercent,
                atrZScore: atrZScore,
                efficiencyRatio: efficiencyRatio,
                rollingDrawdownPercent: drawdownPct,
                summary: "Elevated volatility expansion (ATR z=\(String(format: "%.2f", atrZScore))). Tighten confluence and watch stops."
            )
        }

        if efficiencyRatio >= 0.34 {
            return RegimeAssessment(
                regime: .trending,
                riskState: .safe,
                atrPercent: atrPercent,
                atrZScore: atrZScore,
                efficiencyRatio: efficiencyRatio,
                rollingDrawdownPercent: drawdownPct,
                summary: "Directional trending regime (ER=\(String(format: "%.2f", efficiencyRatio)), ATR=\(String(format: "%.2f", atrPercent))%)."
            )
        }

        return RegimeAssessment(
            regime: .meanReverting,
            riskState: .safe,
            atrPercent: atrPercent,
            atrZScore: atrZScore,
            efficiencyRatio: efficiencyRatio,
            rollingDrawdownPercent: drawdownPct,
            summary: "Rotational mean-reverting range (ER=\(String(format: "%.2f", efficiencyRatio)), ATR=\(String(format: "%.2f", atrPercent))%)."
        )
    }
}
