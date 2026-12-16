import Foundation

/// Canonical strictly-causal Wilder RMA (Smoothed Moving Average) Average True Range helper.
/// Shared across `CausalICTDetector`, `CandlestickPatternDetector`, `TrendMomentumDetector`,
/// `MarketRegimeClassifier`, and `StrategyChartEvidenceBuilder` so all detectors agree 1:1 on ATR.
public enum WilderATRHelper {
    /// Computes a 1:1 index-aligned Wilder RMA ATR series over `candles`.
    /// - Returns: Array of length `candles.count` where indices `0..<(period - 1)` are `nil`,
    ///   index `period - 1` is the initial `period`-bar SMA of True Range, and each subsequent
    ///   index `i >= period` is `((prevRMA * (period - 1)) + tr[i]) / period`.
    /// - Causality: `atrSeries(candles: candles, period: period)[i]` depends strictly on `candles[0...i]`.
    public static func atrSeries(candles: [Candle], period: Int = 14) -> [Double?] {
        guard !candles.isEmpty else { return [] }
        guard period > 0, candles.count >= period else {
            return Array(repeating: nil, count: candles.count)
        }

        var trs: [Double] = []
        trs.reserveCapacity(candles.count)
        for i in 0..<candles.count {
            let c = candles[i]
            if i == 0 {
                let r = c.rangeSize
                trs.append((r.isFinite && r > 0.0) ? r : 0.0)
            } else {
                let pc = candles[i - 1].close
                let tr: Double
                if c.high.isFinite && c.low.isFinite && pc.isFinite {
                    tr = max(c.high - c.low, max(abs(c.high - pc), abs(c.low - pc)))
                } else if c.rangeSize.isFinite {
                    tr = c.rangeSize
                } else {
                    tr = 0.0
                }
                trs.append((tr.isFinite && tr > 0.0) ? tr : 0.0)
            }
        }

        var out: [Double?] = Array(repeating: nil, count: candles.count)
        var sum = 0.0
        for j in 0..<period {
            sum += trs[j]
        }
        var rma = max(0.0, sum / Double(period))
        out[period - 1] = rma.isFinite ? rma : 0.0

        if period < candles.count {
            let weightPrev = Double(period - 1)
            let denom = Double(period)
            for i in period..<candles.count {
                let next = ((rma * weightPrev) + trs[i]) / denom
                rma = (next.isFinite && next > 0.0) ? next : 0.0
                out[i] = rma
            }
        }
        return out
    }

    /// Returns the latest strictly causal Wilder RMA ATR over `candles`, or `nil` when `candles.count < period`.
    public static func latestATR(candles: [Candle], period: Int = 14) -> Double? {
        guard period > 0, candles.count >= period else { return nil }
        return atrSeries(candles: candles, period: period).last ?? nil
    }
}
