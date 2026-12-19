import Foundation

public enum CandlestickPatternDetector {
    /// Strictly causal candlestick price-action detector evaluated on `candles[0...endIndex]`.
    public static func detect(
        candles: [Candle],
        upTo endIndex: Int? = nil,
        weights: [String: Double] = [:],
        enabled: Set<StrategyID> = StrategyID.allSet
    ) -> [StrategyContribution] {
        // Hard gate: zero computation when every candlestick toggle is off.
        guard !enabled.isDisjoint(with: StrategyCategory.candlestickPatterns.strategies) else { return [] }
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= 14 else { return [] }

        let current = candles[lastIdx]
        let prev = candles[lastIdx - 1]
        let prev2 = candles[lastIdx - 2]

        // Canonical 14-bar causal Wilder RMA ATR over candles[0...lastIdx] (strictly prefix-invariant)
        let rawATR = WilderATRHelper.latestATR(candles: Array(candles[0...lastIdx]), period: 14) ?? 0.0
        let atr = max(rawATR.isFinite ? rawATR : 0.0, 1e-12)

        var results: [StrategyContribution] = []

        // 1. Bullish / Bearish Engulfing (strict opposite non-doji bodies)
        if enabled.contains(.candleBullishEngulfing),
            current.isStrictlyBullish && prev.isStrictlyBearish &&
            prev.bodySize >= atr * 0.15 &&
            current.bodySize > prev.bodySize * 1.05 &&
            current.close >= prev.open &&
            current.open <= prev.close &&
            current.bodySize >= atr * 0.45 {
            let sid: StrategyID = .candleBullishEngulfing
            let bodyATR = current.bodySize / atr
            let strength = min(1.0, max(0.5, 0.5 + ((bodyATR - 0.45) / 1.05) * 0.5))
            results.append(
                StrategyContribution(
                    id: sid.rawValue,
                    name: "Bullish Engulfing",
                    group: .candlestick,
                    direction: .long,
                    weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                    historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                    detail: "Closed bullish body engulfed prior bearish candle (\(String(format: "%.2f", bodyATR))x ATR).",
                    strength: strength
                )
            )
        } else if enabled.contains(.candleBearishEngulfing),
                    current.isStrictlyBearish && prev.isStrictlyBullish &&
                    prev.bodySize >= atr * 0.15 &&
                    current.bodySize > prev.bodySize * 1.05 &&
                    current.close <= prev.open &&
                    current.open >= prev.close &&
                    current.bodySize >= atr * 0.45 {
            let sid: StrategyID = .candleBearishEngulfing
            let bodyATR = current.bodySize / atr
            let strength = min(1.0, max(0.5, 0.5 + ((bodyATR - 0.45) / 1.05) * 0.5))
            results.append(
                StrategyContribution(
                    id: sid.rawValue,
                    name: "Bearish Engulfing",
                    group: .candlestick,
                    direction: .short,
                    weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                    historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                    detail: "Closed bearish body engulfed prior bullish candle (\(String(format: "%.2f", bodyATR))x ATR).",
                    strength: strength
                )
            )
        }

        // 2. Pin Bar / Hammer / Shooting Star Rejection Wick (context-gated to local 5-bar extreme)
        if enabled.contains(.candleHammerPinbar) || enabled.contains(.candleShootingStar), current.rangeSize >= atr * 0.65 {
            let lowerWickRatio = current.lowerWick / current.rangeSize
            let upperWickRatio = current.upperWick / current.rangeSize
            let bodyRatio = current.bodySize / current.rangeSize
            let prev5MinLow = candles[(lastIdx - 5)..<lastIdx].map(\.low).min() ?? current.low
            let prev5MaxHigh = candles[(lastIdx - 5)..<lastIdx].map(\.high).max() ?? current.high

            if enabled.contains(.candleHammerPinbar),
                lowerWickRatio >= 0.55 && upperWickRatio <= 0.22 && bodyRatio <= 0.35 &&
                current.low <= prev5MinLow + 0.15 * atr {
                let sid: StrategyID = .candleHammerPinbar
                let strength = min(1.0, max(0.5, 0.5 + ((lowerWickRatio - 0.55) / 0.30) * 0.5))
                results.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Hammer / Pin Rejection",
                        group: .candlestick,
                        direction: .long,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Strong lower rejection wick (\(Int((lowerWickRatio * 100).rounded()))% of bar range) at local low signaling demand absorption.",
                        strength: strength
                    )
                )
            } else if enabled.contains(.candleShootingStar),
                        upperWickRatio >= 0.55 && lowerWickRatio <= 0.22 && bodyRatio <= 0.35 &&
                        current.high >= prev5MaxHigh - 0.15 * atr {
                let sid: StrategyID = .candleShootingStar
                let strength = min(1.0, max(0.5, 0.5 + ((upperWickRatio - 0.55) / 0.30) * 0.5))
                results.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Shooting Star Rejection",
                        group: .candlestick,
                        direction: .short,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Strong upper rejection wick (\(Int((upperWickRatio * 100).rounded()))% of bar range) at local high signaling supply absorption.",
                        strength: strength
                    )
                )
            }
        }

        // 3. Strong Displacement / Marubozu
        if enabled.contains(.candleDisplacement),
            !current.isDoji &&
            current.rangeSize >= atr * 1.25 &&
            current.bodySize / max(current.rangeSize, 1e-12) >= 0.72 {
            let dir: TradeDirection = current.isStrictlyBullish ? .long : .short
            let sid: StrategyID = .candleDisplacement
            let rangeATR = current.rangeSize / atr
            let strength = min(1.0, max(0.5, 0.5 + ((rangeATR - 1.25) / 1.25) * 0.5))
            results.append(
                StrategyContribution(
                    id: sid.rawValue,
                    name: dir == .long ? "Bullish Displacement" : "Bearish Displacement",
                    group: .candlestick,
                    direction: dir,
                    weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                    historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                    detail: "Institutional displacement bar (\(String(format: "%.2f", rangeATR))x ATR, \(Int((current.bodySize / current.rangeSize * 100).rounded()))% body).",
                    strength: strength
                )
            )
        }

        // 4. Inside Bar Breakout (prev inside prev2 with minimum ATR mother-bar range & strict breakout body)
        let prevInsidePrev2 = prev.high <= prev2.high && prev.low >= prev2.low
        if enabled.contains(.candleInsideBreakout),
            prevInsidePrev2 &&
            prev2.rangeSize >= atr * 0.50 &&
            current.bodySize >= atr * 0.35 {
            let sid: StrategyID = .candleInsideBreakout
            let strength = min(1.0, max(0.5, 0.5 + (((current.bodySize / atr) - 0.35) / 1.0) * 0.5))
            if current.isStrictlyBullish && current.close > prev2.high {
                results.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Inside Bar Breakout",
                        group: .candlestick,
                        direction: .long,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Closed above mother-bar high after compression inside bar.",
                        strength: strength
                    )
                )
            } else if current.isStrictlyBearish && current.close < prev2.low {
                results.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Inside Bar Breakdown",
                        group: .candlestick,
                        direction: .short,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Closed below mother-bar low after compression inside bar.",
                        strength: strength
                    )
                )
            }
        }

        return results
    }
}
