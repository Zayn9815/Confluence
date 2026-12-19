import Foundation

public struct TrendMomentumSnapshot: Codable, Sendable, Equatable {
    public let ema20: Double?
    public let ema50: Double?
    public let ema200: Double?
    public let rsi14: Double?
    public let atr14: Double
    /// Explicit nil when OTC volume is unavailable ("RVOL = N/A").
    public let rvol: Double?
    public let htfTrendDirection: TradeDirection
    public let contributions: [StrategyContribution]

    public init(
        ema20: Double?,
        ema50: Double?,
        ema200: Double?,
        rsi14: Double?,
        atr14: Double,
        rvol: Double?,
        htfTrendDirection: TradeDirection,
        contributions: [StrategyContribution]
    ) {
        self.ema20 = ema20
        self.ema50 = ema50
        self.ema200 = ema200
        self.rsi14 = rsi14
        self.atr14 = atr14
        self.rvol = rvol
        self.htfTrendDirection = htfTrendDirection
        self.contributions = contributions
    }
}

public enum TrendMomentumDetector {
    /// Strictly causal EMA(20/50/200), RSI(14) + divergence, ATR squeeze breakout, and honest RVOL.
    public static func analyze(
        candles: [Candle],
        upTo endIndex: Int? = nil,
        weights: [String: Double] = [:],
        enabled: Set<StrategyID> = StrategyID.allSet,
        marketClass: MarketClass? = nil,
        isCashEquityETF: Bool = false,
        timeframe: Timeframe? = nil
    ) -> TrendMomentumSnapshot {
        // NOTE: EMA/ATR/RVOL values are always computed (ATR anchors Stop loss / Targets and EMAs feed HTF bias);
        // only the scored momentum StrategyContributions are hard-gated per `StrategyID`.
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= 20 else {
            return TrendMomentumSnapshot(
                ema20: nil, ema50: nil, ema200: nil, rsi14: nil,
                atr14: 0, rvol: nil, htfTrendDirection: .neutral, contributions: []
            )
        }

        let prefixCandles = Array(candles[0...lastIdx])
        let closes = prefixCandles.map(\.close)
        let ema20Series = computeEMA(values: closes, period: 20)
        let ema50Series = closes.count >= 50 ? computeEMA(values: closes, period: 50) : nil
        let ema200Series = closes.count >= 200 ? computeEMA(values: closes, period: 200) : nil
        let rsiSeries = computeRSI(closes: closes, period: 14)
        let atrSeries = computeATR(candles: prefixCandles, period: 14)

        let e20 = ema20Series.last
        let e50 = ema50Series?.last
        let e200 = ema200Series?.last
        let rsi = rsiSeries.last
        let atr = atrSeries.last ?? 0.0
        let lastBar = candles[lastIdx]

        // Compute honest RVOL (nil on OTC feeds without volume; DST-safe NY time-of-day normalized for intraday US equities)
        let isUSEquity = isCashEquityETF || (marketClass == .stocks)
        let barDur = lastBar.closeTimeEpochSeconds - lastBar.openTimeEpochSeconds
        let isIntraday = timeframe.map { $0 != .d1 } ?? (barDur.isFinite && barDur > 0 && barDur < 12.0 * 3_600.0)
        let useToDRVOL = isUSEquity && isIntraday
        let rvolResult = computeRVOLWithBasis(
            candles: candles,
            lastIdx: lastIdx,
            lookback: 20,
            useUSEquityTimeOfDayNormalization: useToDRVOL
        )
        let rvol = rvolResult?.value
        let usedToDRVOLBasis = rvolResult?.usedTimeOfDayBasis ?? false

        // Trend stack bias (strict comparison so exact close == ema20 stays neutral)
        var trendDir: TradeDirection = .neutral
        if let v20 = e20, let v50 = e50 {
            if let v200 = e200 {
                if v20 > v50 && v50 > v200 { trendDir = .long }
                else if v20 < v50 && v50 < v200 { trendDir = .short }
            } else {
                if v20 > v50 && lastBar.close > v50 { trendDir = .long }
                else if v20 < v50 && lastBar.close < v50 { trendDir = .short }
            }
        } else if let v20 = e20 {
            if lastBar.close > v20 {
                trendDir = .long
            } else if lastBar.close < v20 {
                trendDir = .short
            } else {
                trendDir = .neutral
            }
        }

        var contributions: [StrategyContribution] = []

        // 1. EMA Stack Pullback / Trend Continuation
        if enabled.contains(.momentumEmaPullback), let v20 = e20, let v50 = e50, atr > 0 {
            let sid: StrategyID = .momentumEmaPullback
            let bullishStack = (e200 == nil) ? (v20 > v50) : (v20 > v50 && v50 > e200!)
            let bearishStack = (e200 == nil) ? (v20 < v50) : (v20 < v50 && v50 < e200!)

            if bullishStack && lastBar.low <= v20 + atr * 0.35 && lastBar.close > v20 && lastBar.close > v50 {
                let distToEma = max(0.0, lastBar.low - v20) / atr
                let stackBonus = (e200 != nil) ? 0.15 : 0.0
                let strength = min(1.0, max(0.5, 0.85 + stackBonus - distToEma * 0.85))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "EMA Stack Pullback",
                        group: .trendMomentum,
                        direction: .long,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Bullish EMA(20/50\(e200 != nil ? "/200" : "")) alignment with pullback bounce off EMA-20.",
                        strength: strength
                    )
                )
            } else if bearishStack && lastBar.high >= v20 - atr * 0.35 && lastBar.close < v20 && lastBar.close < v50 {
                let distToEma = max(0.0, v20 - lastBar.high) / atr
                let stackBonus = (e200 != nil) ? 0.15 : 0.0
                let strength = min(1.0, max(0.5, 0.85 + stackBonus - distToEma * 0.85))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "EMA Stack Pullback",
                        group: .trendMomentum,
                        direction: .short,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Bearish EMA(20/50\(e200 != nil ? "/200" : "")) alignment with rejection at EMA-20.",
                        strength: strength
                    )
                )
            }
        }

        // 2. Causal RSI(14) Divergence over recent lookback (close-confirmed & mutually exclusive on outside bars)
        if enabled.contains(.momentumRsiDivergence), rsiSeries.count >= 16, let currentRSI = rsi, currentRSI.isFinite {
            let lookback = 12
            let windowStart = max(1, lastIdx - lookback)
            let windowEnd = lastIdx - 2
            var priorLowIdx: Int? = nil
            var priorHighIdx: Int? = nil

            if windowStart <= windowEnd {
                for i in windowStart...windowEnd {
                    let isLocalLow = candles[i].low <= candles[i - 1].low && candles[i].low <= candles[i + 1].low
                    let isLocalHigh = candles[i].high >= candles[i - 1].high && candles[i].high >= candles[i + 1].high
                    if isLocalLow {
                        if let best = priorLowIdx {
                            if candles[i].low < candles[best].low { priorLowIdx = i }
                        } else {
                            priorLowIdx = i
                        }
                    }
                    if isLocalHigh {
                        if let best = priorHighIdx {
                            if candles[i].high > candles[best].high { priorHighIdx = i }
                        } else {
                            priorHighIdx = i
                        }
                    }
                }
            }

            let rsiOffset = lastIdx - (rsiSeries.count - 1)
            let bullCloseConfirmed = lastBar.isStrictlyBullish || (lastBar.rangeSize > 0 && lastBar.close > lastBar.midpoint)
            let bearCloseConfirmed = lastBar.isStrictlyBearish || (lastBar.rangeSize > 0 && lastBar.close < lastBar.midpoint)

            var bullCandidate: (priorRSI: Double, delta: Double)? = nil
            if bullCloseConfirmed, let lowIdx = priorLowIdx {
                let priorLowRSIIndex = lowIdx - rsiOffset
                if priorLowRSIIndex >= 0 && priorLowRSIIndex < rsiSeries.count {
                    let priorRSI = rsiSeries[priorLowRSIIndex]
                    // Regular bullish divergence: lower price low + higher RSI low in oversold/neutral zone
                    if priorRSI.isFinite && lastBar.low < candles[lowIdx].low && currentRSI > priorRSI + 3.5 && priorRSI < 40.0 {
                        bullCandidate = (priorRSI: priorRSI, delta: currentRSI - priorRSI)
                    }
                }
            }

            var bearCandidate: (priorRSI: Double, delta: Double)? = nil
            if bearCloseConfirmed, let highIdx = priorHighIdx {
                let priorHighRSIIndex = highIdx - rsiOffset
                if priorHighRSIIndex >= 0 && priorHighRSIIndex < rsiSeries.count {
                    let priorRSI = rsiSeries[priorHighRSIIndex]
                    // Regular bearish divergence: higher price high + lower RSI high in overbought/neutral zone
                    if priorRSI.isFinite && lastBar.high > candles[highIdx].high && currentRSI < priorRSI - 3.5 && priorRSI > 60.0 {
                        bearCandidate = (priorRSI: priorRSI, delta: priorRSI - currentRSI)
                    }
                }
            }

            // Mutually exclusive resolution on outside bars so duplicate IDs can never fire in both directions
            let chosenDir: TradeDirection?
            if bullCandidate != nil && bearCandidate != nil {
                if lastBar.isStrictlyBullish && lastBar.close > lastBar.midpoint {
                    chosenDir = .long
                } else if lastBar.isStrictlyBearish && lastBar.close < lastBar.midpoint {
                    chosenDir = .short
                } else {
                    chosenDir = nil
                }
            } else if bullCandidate != nil {
                chosenDir = .long
            } else if bearCandidate != nil {
                chosenDir = .short
            } else {
                chosenDir = nil
            }

            let sid: StrategyID = .momentumRsiDivergence
            if chosenDir == .long, let cand = bullCandidate {
                let strength = min(1.0, max(0.5, 0.5 + ((cand.delta - 3.5) / 11.5) * 0.5))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Bullish RSI Divergence",
                        group: .trendMomentum,
                        direction: .long,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Lower price low with higher RSI(14) (\(String(format: "%.1f", cand.priorRSI)) -> \(String(format: "%.1f", currentRSI))).",
                        strength: strength
                    )
                )
            } else if chosenDir == .short, let cand = bearCandidate {
                let strength = min(1.0, max(0.5, 0.5 + ((cand.delta - 3.5) / 11.5) * 0.5))
                contributions.append(
                    StrategyContribution(
                        id: sid.rawValue,
                        name: "Bearish RSI Divergence",
                        group: .trendMomentum,
                        direction: .short,
                        weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                        historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                        detail: "Higher price high with lower RSI(14) (\(String(format: "%.1f", cand.priorRSI)) -> \(String(format: "%.1f", currentRSI))).",
                        strength: strength
                    )
                )
            }
        }

        // 3. ATR Squeeze Breakout (prior 4 consecutive bars compressed below 0.85 * 24-bar avg ATR, current bar expands & breaks 8-bar range)
        if enabled.contains(.momentumAtrSqueeze), atrSeries.count >= 25 && lastIdx >= 12 {
            let recentBaseline = atrSeries.suffix(25).dropLast()
            let avgATR = recentBaseline.reduce(0, +) / Double(max(recentBaseline.count, 1))
            let priorCompressedWindow = atrSeries.suffix(5).dropLast()
            let isSustainedSqueeze = priorCompressedWindow.count == 4 &&
                priorCompressedWindow.allSatisfy { $0.isFinite && $0 < avgATR * 0.85 }
            if avgATR > 0 && isSustainedSqueeze && atr > 0 && lastBar.rangeSize > atr * 1.25 {
                let sid: StrategyID = .momentumAtrSqueeze
                let rangeHigh = candles[(lastIdx - 8)..<lastIdx].map(\.high).max() ?? lastBar.high
                let rangeLow = candles[(lastIdx - 8)..<lastIdx].map(\.low).min() ?? lastBar.low
                let expMult = lastBar.rangeSize / atr
                let strength = min(1.0, max(0.5, 0.5 + ((expMult - 1.25) / 1.25) * 0.5))
                if lastBar.isStrictlyBullish && lastBar.close > rangeHigh {
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: "ATR Squeeze Breakout",
                            group: .trendMomentum,
                            direction: .long,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Volatility compression broke upward (\(String(format: "%.2f", expMult))x ATR bar).",
                            strength: strength
                        )
                    )
                } else if lastBar.isStrictlyBearish && lastBar.close < rangeLow {
                    contributions.append(
                        StrategyContribution(
                            id: sid.rawValue,
                            name: "ATR Squeeze Breakdown",
                            group: .trendMomentum,
                            direction: .short,
                            weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                            historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                            detail: "Volatility compression broke downward (\(String(format: "%.2f", expMult))x ATR bar).",
                            strength: strength
                        )
                    )
                }
            }
        }

        // 4. RVOL Confirmation (ONLY when real volume exists and candle has decisive non-doji body >= 15% of range)
        if enabled.contains(.momentumRvol),
           let rv = rvol, rv >= 1.5,
           lastBar.rangeSize > 0,
           lastBar.bodySize >= lastBar.rangeSize * 0.15,
           (lastBar.isStrictlyBullish || lastBar.isStrictlyBearish) {
            let sid: StrategyID = .momentumRvol
            let dir: TradeDirection = lastBar.isStrictlyBullish ? .long : .short
            let strength = min(1.0, max(0.5, 0.5 + (log(rv / 1.5) / log(4.0 / 1.5)) * 0.5))
            contributions.append(
                StrategyContribution(
                    id: sid.rawValue,
                    name: "RVOL Confirmation",
                    group: .trendMomentum,
                    direction: dir,
                    weight: ConfluenceScorer.resolvedWeight(for: sid, reliabilityWeights: weights),
                    historicalWinRate: ConfluenceScorer.defaultHistoricalWinRate(for: sid),
                    detail: "Relative volume expanded to \(String(format: "%.2f", rv))x \(usedToDRVOLBasis ? "same-time-of-day" : "20-bar") average.",
                    strength: strength
                )
            )
        }

        return TrendMomentumSnapshot(
            ema20: e20,
            ema50: e50,
            ema200: e200,
            rsi14: rsi,
            atr14: atr,
            rvol: rvol,
            htfTrendDirection: trendDir,
            contributions: contributions
        )
    }

    public static func computeEMA(values: [Double], period: Int) -> [Double] {
        guard values.count >= period, period > 0 else { return [] }
        let k = 2.0 / Double(period + 1)
        let sma = values.prefix(period).reduce(0, +) / Double(period)
        var out: [Double] = [sma]
        out.reserveCapacity(values.count - period + 1)
        var prev = sma
        for i in period..<values.count {
            let next = values[i] * k + prev * (1.0 - k)
            out.append(next)
            prev = next
        }
        return out
    }

    public static func computeRSI(closes: [Double], period: Int = 14) -> [Double] {
        guard period > 0, closes.count > period else { return [] }
        var avgGain = 0.0
        var avgLoss = 0.0
        for i in 1...period {
            let diff = closes[i] - closes[i - 1]
            if diff >= 0 { avgGain += diff } else { avgLoss += -diff }
        }
        avgGain /= Double(period)
        avgLoss /= Double(period)

        var out: [Double] = []
        let firstRS: Double
        if avgGain == 0 && avgLoss == 0 {
            firstRS = 50.0
        } else if avgLoss == 0 {
            firstRS = 100.0
        } else {
            firstRS = 100.0 - (100.0 / (1.0 + avgGain / avgLoss))
        }
        out.append(firstRS)

        for i in (period + 1)..<closes.count {
            let diff = closes[i] - closes[i - 1]
            let gain = max(diff, 0.0)
            let loss = max(-diff, 0.0)
            avgGain = (avgGain * Double(period - 1) + gain) / Double(period)
            avgLoss = (avgLoss * Double(period - 1) + loss) / Double(period)
            let rsi: Double
            if avgGain == 0 && avgLoss == 0 {
                rsi = 50.0
            } else if avgLoss == 0 {
                rsi = 100.0
            } else {
                rsi = 100.0 - (100.0 / (1.0 + avgGain / avgLoss))
            }
            out.append(rsi)
        }
        return out
    }

    public static func computeATR(candles: [Candle], period: Int = 14) -> [Double] {
        WilderATRHelper.atrSeries(candles: candles, period: period).compactMap { $0 }
    }

    /// Computes causal Relative Volume (RVOL) strictly from prior bars `0..<lastIdx` (100% prefix-invariant).
    /// When `useUSEquityTimeOfDayNormalization == true`, compares against prior trading days matching the same
    /// `America/New_York` `(hour, minute)` bucket (DST-safe!) whenever `>= 5` distinct prior days exist,
    /// falling back gracefully to the trailing `lookback`-bar average otherwise.
    public static func computeRVOL(
        candles: [Candle],
        lastIdx: Int,
        lookback: Int = 20,
        useUSEquityTimeOfDayNormalization: Bool = false
    ) -> Double? {
        computeRVOLWithBasis(
            candles: candles,
            lastIdx: lastIdx,
            lookback: lookback,
            useUSEquityTimeOfDayNormalization: useUSEquityTimeOfDayNormalization
        )?.value
    }

    private static func computeRVOLWithBasis(
        candles: [Candle],
        lastIdx: Int,
        lookback: Int,
        useUSEquityTimeOfDayNormalization: Bool
    ) -> (value: Double, usedTimeOfDayBasis: Bool)? {
        guard lookback > 0, lastIdx >= 5, lastIdx < candles.count,
              let currentVol = candles[lastIdx].volume, currentVol.isFinite, currentVol > 0 else { return nil }

        if useUSEquityTimeOfDayNormalization, candles[lastIdx].openTimeEpochSeconds.isFinite {
            let nyCal = MarketHolidayCalendar.newYorkCalendar
            let targetComps = nyCal.dateComponents(
                [.year, .month, .day, .hour, .minute],
                from: Date(timeIntervalSince1970: candles[lastIdx].openTimeEpochSeconds)
            )
            if let tYear = targetComps.year,
               let tMonth = targetComps.month,
               let tDay = targetComps.day,
               let tHour = targetComps.hour,
               let tMin = targetComps.minute {
                let targetDayKey = tYear * 10_000 + tMonth * 100 + tDay
                var sameTimeVolumes: [Double] = []
                var distinctPriorDays = Set<Int>()
                // Strictly causal scan over 0..<lastIdx (newest-first up to `lookback` prior matching sessions)
                for idx in stride(from: lastIdx - 1, through: 0, by: -1) {
                    let bar = candles[idx]
                    guard bar.openTimeEpochSeconds.isFinite,
                          let vol = bar.volume, vol.isFinite, vol > 0 else { continue }
                    let comps = nyCal.dateComponents(
                        [.year, .month, .day, .hour, .minute],
                        from: Date(timeIntervalSince1970: bar.openTimeEpochSeconds)
                    )
                    guard comps.hour == tHour && comps.minute == tMin,
                          let y = comps.year, let m = comps.month, let d = comps.day else { continue }
                    let dayKey = y * 10_000 + m * 100 + d
                    guard dayKey != targetDayKey else { continue }
                    if distinctPriorDays.insert(dayKey).inserted {
                        sameTimeVolumes.append(vol)
                        if sameTimeVolumes.count >= lookback {
                            break
                        }
                    }
                }
                if distinctPriorDays.count >= 5 {
                    let avg = sameTimeVolumes.reduce(0, +) / Double(sameTimeVolumes.count)
                    if avg.isFinite && avg > 0 {
                        let rvol = currentVol / avg
                        return rvol.isFinite ? (rvol, true) : nil
                    }
                }
            }
        }

        let start = max(0, lastIdx - lookback)
        let prior = candles[start..<lastIdx].compactMap(\.volume).filter { $0.isFinite && $0 > 0 }
        guard prior.count >= 5 else { return nil }
        let avg = prior.reduce(0, +) / Double(prior.count)
        guard avg.isFinite, avg > 0 else { return nil }
        let rvol = currentVol / avg
        return rvol.isFinite ? (rvol, false) : nil
    }
}
