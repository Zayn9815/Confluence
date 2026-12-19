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
    /// Uses Wilder's RMA ATR(14) z-score, Kaufman Efficiency Ratio, causal multi-bar hysteresis
    /// for `.trending` <-> `.meanReverting` and `.highVol` to eliminate 1-bar boundary flicker,
    /// and a timeframe-aware ~24h shock window so orderly multi-week 4H/1D trends never false-trigger `.crisis`.
    /// Hard code rule: `.crisis` trips immediately in 1 bar (zero hysteresis lag) and ALWAYS sets `riskState = .reduce`.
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

        // 1. Precompute causal True Range, close-to-close steps, Wilder RMA ATR(14), and ATR% once over 0...lastIdx (O(N))
        let count = lastIdx + 1
        var trs = [Double](repeating: 0.0, count: count)
        var closeSteps = [Double](repeating: 0.0, count: count)
        for i in 0...lastIdx {
            let c = candles[i]
            if i == 0 {
                trs[0] = max(0.0, c.rangeSize.isFinite ? c.rangeSize : 0.0)
            } else {
                let prevClose = candles[i - 1].close
                let tr = max(c.high - c.low, max(abs(c.high - prevClose), abs(c.low - prevClose)))
                trs[i] = max(0.0, tr.isFinite ? tr : 0.0)
                let step = abs(c.close - prevClose)
                closeSteps[i] = step.isFinite ? step : 0.0
            }
        }

        // Canonical 14-bar Wilder RMA ATR series + scale-invariant ATR% series (prevents smooth exponential trends from faking vol expansion)
        let atrWindow = 14
        let prefixCandles = Array(candles[0...lastIdx])
        let alignedATR = WilderATRHelper.atrSeries(candles: prefixCandles, period: atrWindow)
        var atrPctByBar = [Double](repeating: 0.0, count: count)
        for i in (atrWindow - 1)...lastIdx {
            let val = alignedATR[i] ?? 0.0
            let c = candles[i].close
            let pct = (c.isFinite && c > 0 && val.isFinite) ? (val / c) * 100.0 : 0.0
            atrPctByBar[i] = pct.isFinite ? max(0.0, pct) : 0.0
        }

        // 2. Causal O(N) hysteresis state machine across 20...lastIdx (strictly prefix-invariant: reads only 0...t at step t).
        // Separate enter/exit hysteresis bands prevent 1-bar oscillation when ER hovers near 0.34 or ATR z hovers near 1.65.
        let trendEnterThreshold = 0.34
        let trendDecisiveEnterThreshold = 0.48
        let trendExitThreshold = 0.28
        let trendDecisiveExitThreshold = 0.20

        let highVolEnterZ = 1.65
        let highVolEnterRatio = 1.25
        let highVolEnterBarMult = 2.6
        let highVolDecisiveZ = 2.10
        let highVolDecisiveRatio = 1.35
        let highVolDecisiveBarMult = 2.8
        let highVolExitZ = 1.35
        let highVolExitRatio = 1.15
        let highVolExitBarMult = 2.2

        var isTrendingState = false
        var trendEnterStreak = 0
        var trendExitStreak = 0

        var isHighVolState = false
        var highVolEnterStreak = 0

        var atrPercent = 0.0
        var atrZScore = 0.0
        var atrPctRatio = 1.0
        var efficiencyRatio = 0.0
        var lastBarTRMultiple = 1.0

        let firstClassifiableIdx = 20
        for t in firstClassifiableIdx...lastIdx {
            let barClose = candles[t].close
            let safeClose = (barClose.isFinite && barClose > 0) ? barClose : 0.0
            let barATRPct = atrPctByBar[t]

            // Out-of-sample 60-bar baseline excludes current bar `t` so sudden volatility spikes aren't dampened
            let priorStart = max(atrWindow - 1, t - 60)
            let priorEnd = t - 1
            let priorCount = max(priorEnd - priorStart + 1, 1)
            var sumATRPct = 0.0
            for j in priorStart...priorEnd {
                sumATRPct += atrPctByBar[j]
            }
            let meanATRPct = sumATRPct / Double(priorCount)
            let varianceDenom = Double(max(priorCount - 1, 1))
            var sumSqDiff = 0.0
            for j in priorStart...priorEnd {
                let d = atrPctByBar[j] - meanATRPct
                sumSqDiff += d * d
            }
            let stdATRPct = sqrt(max(sumSqDiff / varianceDenom, 0.0))
            let pctEps = max(1e-6, meanATRPct * 1e-6)
            let rawZ = stdATRPct > pctEps ? (barATRPct - meanATRPct) / stdATRPct : 0.0
            let barATRZScore = rawZ.isFinite ? rawZ : 0.0
            let rawATRPctRatio = meanATRPct > pctEps ? (barATRPct / meanATRPct) : 1.0
            let barATRPctRatio = rawATRPctRatio.isFinite ? rawATRPctRatio : 1.0

            // Kaufman Efficiency Ratio over 20 bars ending at `t` (0 = noisy mean-reverting, 1 = clean trend)
            let rawNetMove = abs(candles[t].close - candles[t - 20].close)
            let netMove = rawNetMove.isFinite ? rawNetMove : 0.0
            var pathLength = 0.0
            for j in (t - 19)...t {
                pathLength += closeSteps[j]
            }
            let barRelEps = max(Double.leastNormalMagnitude, safeClose * 1e-12)
            let barER = (pathLength.isFinite && pathLength > barRelEps) ? min(1.0, max(0.0, netMove / pathLength)) : 0.0

            // Scale-invariant single-bar True Range expansion multiple (`barTRPct / meanATRPct`)
            let barTRPct = safeClose > 0 ? (trs[t] / safeClose) * 100.0 : 0.0
            let rawBarTRMult = meanATRPct > pctEps ? (barTRPct / meanATRPct) : 1.0
            let barTRMultiple = rawBarTRMult.isFinite ? rawBarTRMult : 1.0

            let isElevatedVol = (barATRZScore >= highVolEnterZ && barATRPctRatio >= highVolEnterRatio)
                || barTRMultiple >= highVolEnterBarMult
            let isStrongVolSurge = barTRMultiple >= highVolDecisiveBarMult
                || (barATRZScore >= highVolDecisiveZ && barATRPctRatio >= highVolDecisiveRatio)
            let isVolCooled = (barATRZScore < highVolExitZ || barATRPctRatio < highVolExitRatio)
                && barTRMultiple < highVolExitBarMult

            if t == firstClassifiableIdx {
                isTrendingState = barER >= trendEnterThreshold
                trendEnterStreak = (barER >= trendEnterThreshold) ? 1 : 0
                trendExitStreak = (barER < trendExitThreshold) ? 1 : 0

                isHighVolState = isStrongVolSurge
                highVolEnterStreak = isElevatedVol ? 1 : 0
            } else {
                // `.trending` <-> `.meanReverting` 2-bar / decisive-band hysteresis
                if barER >= trendEnterThreshold {
                    trendEnterStreak += 1
                } else {
                    trendEnterStreak = 0
                }
                if barER < trendExitThreshold {
                    trendExitStreak += 1
                } else {
                    trendExitStreak = 0
                }

                if !isTrendingState {
                    if barER >= trendDecisiveEnterThreshold || trendEnterStreak >= 2 {
                        isTrendingState = true
                        trendExitStreak = 0
                    }
                } else {
                    if barER < trendDecisiveExitThreshold || trendExitStreak >= 2 {
                        isTrendingState = false
                        trendEnterStreak = 0
                    }
                }

                // `.highVol` 2-bar / decisive-surge enter + cooled-band exit hysteresis
                if isElevatedVol {
                    highVolEnterStreak += 1
                } else {
                    highVolEnterStreak = 0
                }

                if !isHighVolState {
                    if isStrongVolSurge || highVolEnterStreak >= 2 {
                        isHighVolState = true
                    }
                } else {
                    if isVolCooled {
                        isHighVolState = false
                        highVolEnterStreak = 0
                    }
                }
            }

            if t == lastIdx {
                atrPercent = barATRPct
                atrZScore = barATRZScore
                atrPctRatio = barATRPctRatio
                efficiencyRatio = barER
                lastBarTRMultiple = barTRMultiple
            }
        }

        // 3. Timeframe-aware 24h shock window at `lastIdx` (up to 96 bars on 15m, 48 on 30m, 24 on 1H, 6 on 4H, min 2 prior bars on 1D)
        let lastClose = candles[lastIdx].close
        let shockWindowBars = max(2, min(96, Int((24.0 * 3_600.0 / max(timeframe.seconds, 60.0)).rounded())))
        var shockStart = max(0, lastIdx - shockWindowBars)
        let lastCloseTime = candles[lastIdx].closeTimeEpochSeconds
        if lastCloseTime.isFinite {
            let cutoffEpoch = lastCloseTime - 86_400.0
            let minBarsStart = max(0, lastIdx - 2)
            while shockStart < minBarsStart &&
                  candles[shockStart].closeTimeEpochSeconds.isFinite &&
                  candles[shockStart].closeTimeEpochSeconds < cutoffEpoch {
                shockStart += 1
            }
        }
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

        let crisisDrawdownThreshold: Double
        switch marketClass {
        case .forex: crisisDrawdownThreshold = 3.0
        case .metals, .indices: crisisDrawdownThreshold = 5.5
        case .stocks: crisisDrawdownThreshold = 8.0
        case .crypto: crisisDrawdownThreshold = 12.0
        }

        // Immediate 1-bar fast trip into `.crisis` (zero hysteresis lag; orderly bull trends require panic vol expansion)
        let isCrashShock = downsideDDPct >= crisisDrawdownThreshold
        let isBlowoffVolatilityShock = upsideRunUpPct >= crisisDrawdownThreshold &&
            ((atrZScore >= 2.0 && atrPctRatio >= 1.35) || lastBarTRMultiple >= 2.8)
        let isCrisisVolSpike = (atrZScore >= 3.0 && atrPctRatio >= 1.6)

        if isCrisisVolSpike || lastBarTRMultiple >= 4.2 || isCrashShock || isBlowoffVolatilityShock {
            return RegimeAssessment(
                regime: .crisis,
                riskState: .reduce,
                atrPercent: atrPercent,
                atrZScore: atrZScore,
                efficiencyRatio: efficiencyRatio,
                rollingDrawdownPercent: drawdownPct,
                summary: "Crisis volatility shock detected (ATR z=\(String(format: "%.2f", atrZScore)), ratio=\(String(format: "%.2f", atrPctRatio))x, bar=\(String(format: "%.1f", lastBarTRMultiple))x avg, shock=\(String(format: "%.1f", drawdownPct))%). Risk forced to REDUCE."
            )
        }

        if isHighVolState {
            return RegimeAssessment(
                regime: .highVol,
                riskState: .nearLimit,
                atrPercent: atrPercent,
                atrZScore: atrZScore,
                efficiencyRatio: efficiencyRatio,
                rollingDrawdownPercent: drawdownPct,
                summary: "Elevated volatility expansion (ATR z=\(String(format: "%.2f", atrZScore)), ratio=\(String(format: "%.2f", atrPctRatio))x). Tighten confluence and watch stops."
            )
        }

        if isTrendingState {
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
