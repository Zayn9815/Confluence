import Foundation

// MARK: - Wick Margin Analysis Models

public struct ConditionalDipDepthResult: Codable, Sendable, Equatable {
    public let depthATR: Double
    public let dippedSampleCount: Int
    public let conditionalWinRate: Double
    public let beatsOpenEntry: Bool

    public init(
        depthATR: Double,
        dippedSampleCount: Int,
        conditionalWinRate: Double,
        beatsOpenEntry: Bool
    ) {
        self.depthATR = depthATR
        self.dippedSampleCount = dippedSampleCount
        self.conditionalWinRate = conditionalWinRate
        self.beatsOpenEntry = beatsOpenEntry
    }
}

public struct WickMarginAnalysis: Codable, Sendable, Equatable {
    public let direction: TradeDirection
    /// Decoupled opening counter-wick pullback risk `P_wick` in `[0.0, 1.0]`.
    public let pWick: Double
    public let priorBarSweptAndRejected: Bool
    public let hasBehindPriceMagnet: Bool
    public let nearestMagnetPrice: Double?
    public let openEntryWinRate: Double
    public let conditionalDipResults: [ConditionalDipDepthResult]
    public let conditionalWinRateConfirmsMargin: Bool
    public let requiredMarginATR: Double
    public let requiredMarginExceedsCap: Bool
    public let marginTargetPrice: Double
    public let marginBandLow: Double
    public let marginBandHigh: Double
    public let invalidationPrice: Double
    public let empiricalCounterWickQ25ATR: Double
    public let empiricalCounterWickQ50ATR: Double

    public init(
        direction: TradeDirection,
        pWick: Double,
        priorBarSweptAndRejected: Bool,
        hasBehindPriceMagnet: Bool,
        nearestMagnetPrice: Double?,
        openEntryWinRate: Double,
        conditionalDipResults: [ConditionalDipDepthResult],
        conditionalWinRateConfirmsMargin: Bool,
        requiredMarginATR: Double,
        requiredMarginExceedsCap: Bool,
        marginTargetPrice: Double,
        marginBandLow: Double,
        marginBandHigh: Double,
        invalidationPrice: Double,
        empiricalCounterWickQ25ATR: Double,
        empiricalCounterWickQ50ATR: Double
    ) {
        self.direction = direction
        self.pWick = pWick
        self.priorBarSweptAndRejected = priorBarSweptAndRejected
        self.hasBehindPriceMagnet = hasBehindPriceMagnet
        self.nearestMagnetPrice = nearestMagnetPrice
        self.openEntryWinRate = openEntryWinRate
        self.conditionalDipResults = conditionalDipResults
        self.conditionalWinRateConfirmsMargin = conditionalWinRateConfirmsMargin
        self.requiredMarginATR = requiredMarginATR
        self.requiredMarginExceedsCap = requiredMarginExceedsCap
        self.marginTargetPrice = marginTargetPrice
        self.marginBandLow = marginBandLow
        self.marginBandHigh = marginBandHigh
        self.invalidationPrice = invalidationPrice
        self.empiricalCounterWickQ25ATR = empiricalCounterWickQ25ATR
        self.empiricalCounterWickQ50ATR = empiricalCounterWickQ50ATR
    }
}

// MARK: - WickMarginAnalyzer

/// Decoupled counter-wick pullback risk (`P_wick`) and anti-adverse-selection margin band analyzer.
///
/// Key guarantees:
/// 1. Unconditional conditional win-rate check across the last 60–100 closed bars (**all bars — bullish and bearish**)
///    for candidate dip depths `d ∈ {0.20, 0.35, 0.50} * ATR_7` to reject adverse selection.
/// 2. `P_wick ∈ [0, 1]` weighted: prior-bar stretch/close-at-extreme (28%), behind-price structural magnet (24%),
///    empirical 30-bar opening counter-wick distribution (22%), prior-bar sweep/wick deficit (16%),
///    EMA/RSI stretch (10%) + optional crypto wall modifier.
/// 3. Margin target band clamped strictly to `0.18–0.45 * ATR_7` behind open and wider than `1.5x` effective spread.
public enum WickMarginAnalyzer {
    public static let candidateDipDepthsATR: [Double] = [0.20, 0.35, 0.50]
    public static let minMarginATR: Double = 0.18
    public static let maxMarginATR: Double = 0.45
    public static let invalidationPastBandATR: Double = 0.15
    public static let maxInvalidationFromOpenATR: Double = 0.80

    public static func analyze(
        direction: TradeDirection,
        candles: [Candle],
        upTo endIndex: Int? = nil,
        features: NextCandleFeatureSet,
        spread: ScalpSpreadEstimate,
        payoffMode: ScalpPayoffMode = .fixedExpiry,
        openReferencePrice: Double? = nil
    ) -> WickMarginAnalysis {
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        let slice = lastIdx >= 0 ? Array(candles[0...lastIdx]) : []
        let atr7 = max(features.atr7, Double.leastNormalMagnitude)
        let lastBar = slice.last
        let refOpen: Double = {
            if let explicit = openReferencePrice, explicit.isFinite, explicit > 0 { return explicit }
            return lastBar?.close ?? 1.0
        }()

        let spreadCost = (payoffMode == .spotCFD) ? spread.effectiveSpreadPrice : 0.0

        // 1. Unconditional 60-100 bar conditional win-rate check (all bars — bullish & bearish)
        let evalWindowCount = min(100, slice.count)
        let evalSlice = Array(slice.suffix(evalWindowCount))
        let (openWinRate, dipResults) = computeUnconditionalConditionalWinRates(
            direction: direction,
            bars: evalSlice,
            atr7: atr7,
            spreadCost: spreadCost
        )
        let conditionalConfirms = dipResults.contains { $0.beatsOpenEntry }

        // 2. Empirical 30-bar opening counter-wick distribution (in ATR_7 units)
        let recent30 = Array(slice.suffix(30))
        let counterWicksATR: [Double] = recent30.map { bar -> Double in
            let wick: Double
            switch direction {
            case .long:
                wick = max(0.0, bar.open - bar.low)
            case .short:
                wick = max(0.0, bar.high - bar.open)
            case .neutral:
                wick = 0.0
            }
            return clamp(wick / atr7, 0.0, 2.0)
        }.sorted()

        let q25 = quantile(sortedValues: counterWicksATR, q: 0.25)
        let q50 = quantile(sortedValues: counterWicksATR, q: 0.50)

        // 3. Component 1 (28%): Prior-bar stretch / close-at-extreme
        let closeExtremeScore: Double = {
            switch direction {
            case .long:
                // Closing right at high with a large body raises next-bar counter-wick risk
                let clvTerm = clamp((features.lastBarCLV - 0.55) / 0.45, 0.0, 1.0)
                let bodyTerm = clamp((lastBar?.bodySize ?? 0.0) / (atr7 * 1.4), 0.0, 1.0)
                return clamp(0.60 * clvTerm + 0.40 * bodyTerm, 0.0, 1.0)
            case .short:
                let clvTerm = clamp((0.45 - features.lastBarCLV) / 0.45, 0.0, 1.0)
                let bodyTerm = clamp((lastBar?.bodySize ?? 0.0) / (atr7 * 1.4), 0.0, 1.0)
                return clamp(0.60 * clvTerm + 0.40 * bodyTerm, 0.0, 1.0)
            case .neutral:
                return 0.5
            }
        }()

        // 4. Component 2 (24%): Behind-price structural magnet within 0.12 - 0.50 * ATR_7
        let magnets = features.behindPriceMagnets(for: direction)
        let nearestMagnet = magnets.first
        let hasMagnet = (nearestMagnet != nil)
        let magnetScore: Double = {
            guard let m = nearestMagnet else { return 0.10 }
            let distATR = abs(refOpen - m) / atr7
            // Peak magnet pull between 0.18 and 0.42 * ATR
            if distATR >= 0.18 && distATR <= 0.42 {
                return 0.90
            }
            return 0.65
        }()

        // 5. Component 3 (22%): Empirical 30-bar opening counter-wick distribution
        let empiricalWickScore = clamp(q50 / 0.45, 0.0, 1.0)

        // 6. Component 4 (16%): Prior-bar sweep / wick deficit
        let priorBarSweptAndRejected: Bool = {
            guard let bar = lastBar, bar.rangeSize > 0 else { return false }
            switch direction {
            case .long:
                return (bar.lowerWick / bar.rangeSize) >= 0.40 && features.lastBarCLV >= 0.58
            case .short:
                return (bar.upperWick / bar.rangeSize) >= 0.40 && features.lastBarCLV <= 0.42
            case .neutral:
                return false
            }
        }()
        let wickDeficitScore: Double = {
            if priorBarSweptAndRejected { return 0.0 }
            guard let bar = lastBar, bar.rangeSize > 0 else { return 0.5 }
            let favorableWickRatio = (direction == .long)
                ? (bar.lowerWick / bar.rangeSize)
                : (bar.upperWick / bar.rangeSize)
            return clamp(1.0 - (favorableWickRatio / 0.35), 0.0, 1.0)
        }()

        // 7. Component 5 (10%): EMA(9) / RSI(7) stretch
        let emaRsiStretchScore: Double = {
            let zTerm = clamp(abs(features.stretchZ) / 1.8, 0.0, 1.0)
            let rsiTerm: Double
            switch direction {
            case .long:
                rsiTerm = clamp((features.rsi7 - 58.0) / 30.0, 0.0, 1.0)
            case .short:
                rsiTerm = clamp((42.0 - features.rsi7) / 30.0, 0.0, 1.0)
            case .neutral:
                rsiTerm = 0.0
            }
            return clamp(0.60 * zTerm + 0.40 * rsiTerm, 0.0, 1.0)
        }()

        // Optional Crypto wall modifier
        var wallModifier = 0.0
        if direction == .long {
            if let askDist = features.nearestAskWallDistanceATR, askDist <= 0.50 {
                wallModifier += 0.08
            }
            if let bidDist = features.nearestBidWallDistanceATR, bidDist <= 0.45 {
                wallModifier -= 0.05
            }
        } else if direction == .short {
            if let bidDist = features.nearestBidWallDistanceATR, bidDist <= 0.50 {
                wallModifier += 0.08
            }
            if let askDist = features.nearestAskWallDistanceATR, askDist <= 0.45 {
                wallModifier -= 0.05
            }
        }

        let rawPWick = (0.28 * closeExtremeScore)
            + (0.24 * magnetScore)
            + (0.22 * empiricalWickScore)
            + (0.16 * wickDeficitScore)
            + (0.10 * emaRsiStretchScore)
            + wallModifier
        let pWick = clamp(rawPWick, 0.0, 1.0)

        // 8. Margin Target Band Computation (0.18 - 0.45 * ATR_7 behind open, wider than 1.5x spread)
        let magnetDistATR = nearestMagnet.map { clamp(abs(refOpen - $0) / atr7, 0.12, 0.50) }
        let empiricalBlendATR = (q25 + q50) * 0.5
        let bodyRetrace35ATR = clamp(((lastBar?.bodySize ?? 0.0) * 0.35) / atr7, 0.10, 0.50)

        let rawTargetDistATR: Double
        if let mDist = magnetDistATR {
            rawTargetDistATR = 0.45 * mDist + 0.35 * empiricalBlendATR + 0.20 * bodyRetrace35ATR
        } else {
            rawTargetDistATR = 0.60 * empiricalBlendATR + 0.40 * bodyRetrace35ATR
        }

        let spreadFloorATR = (spread.effectiveSpreadPrice * 1.5) / atr7
        let requiredMarginATR = max(rawTargetDistATR, spreadFloorATR)
        let requiredMarginExceedsCap = spreadFloorATR > maxMarginATR || rawTargetDistATR > 0.65

        let clampedTargetATR = clamp(max(rawTargetDistATR, spreadFloorATR), minMarginATR, maxMarginATR)
        let halfBandATR = min(0.06, max(0.03, (clampedTargetATR - minMarginATR) * 0.35 + 0.03))
        let nearDistATR = max(minMarginATR, clampedTargetATR - halfBandATR)
        let farDistATR = min(maxMarginATR, clampedTargetATR + halfBandATR)

        let marginTargetPrice: Double
        let bandLow: Double
        let bandHigh: Double
        let invalidationPrice: Double

        switch direction {
        case .long:
            marginTargetPrice = max(Double.leastNormalMagnitude, refOpen - clampedTargetATR * atr7)
            bandHigh = max(Double.leastNormalMagnitude, refOpen - nearDistATR * atr7)
            bandLow = max(Double.leastNormalMagnitude, refOpen - farDistATR * atr7)
            let invFromBand = bandLow - invalidationPastBandATR * atr7
            let invCap = refOpen - maxInvalidationFromOpenATR * atr7
            invalidationPrice = max(Double.leastNormalMagnitude, max(invFromBand, invCap))

        case .short:
            marginTargetPrice = refOpen + clampedTargetATR * atr7
            bandLow = refOpen + nearDistATR * atr7
            bandHigh = refOpen + farDistATR * atr7
            let invFromBand = bandHigh + invalidationPastBandATR * atr7
            let invCap = refOpen + maxInvalidationFromOpenATR * atr7
            invalidationPrice = min(invFromBand, invCap)

        case .neutral:
            marginTargetPrice = refOpen
            bandLow = refOpen
            bandHigh = refOpen
            invalidationPrice = refOpen
        }

        return WickMarginAnalysis(
            direction: direction,
            pWick: pWick,
            priorBarSweptAndRejected: priorBarSweptAndRejected,
            hasBehindPriceMagnet: hasMagnet,
            nearestMagnetPrice: nearestMagnet,
            openEntryWinRate: openWinRate,
            conditionalDipResults: dipResults,
            conditionalWinRateConfirmsMargin: conditionalConfirms,
            requiredMarginATR: requiredMarginATR,
            requiredMarginExceedsCap: requiredMarginExceedsCap,
            marginTargetPrice: marginTargetPrice,
            marginBandLow: min(bandLow, bandHigh),
            marginBandHigh: max(bandLow, bandHigh),
            invalidationPrice: invalidationPrice,
            empiricalCounterWickQ25ATR: q25,
            empiricalCounterWickQ50ATR: q50
        )
    }

    // MARK: - Unconditional Conditional Win-Rate Verification (Zero Adverse Selection)

    /// Evaluates candidate dip depths `d ∈ {0.20, 0.35, 0.50} * ATR_7` unconditionally across ALL
    /// bars in the 60–100 bar window (both bullish and bearish bars included) so dipping losers
    /// are never filtered out.
    public static func computeUnconditionalConditionalWinRates(
        direction: TradeDirection,
        bars: [Candle],
        atr7: Double,
        spreadCost: Double
    ) -> (openEntryWinRate: Double, results: [ConditionalDipDepthResult]) {
        guard direction != .neutral, !bars.isEmpty, atr7.isFinite, atr7 > 0 else {
            return (0.0, [])
        }

        var openWins = 0
        for bar in bars {
            if direction == .long {
                if bar.close > bar.open + spreadCost { openWins += 1 }
            } else {
                if bar.close < bar.open - spreadCost { openWins += 1 }
            }
        }
        let openRate = Double(openWins) / Double(bars.count)

        let minDippedSamples = min(8, max(4, bars.count / 10))
        var results: [ConditionalDipDepthResult] = []
        results.reserveCapacity(candidateDipDepthsATR.count)

        for depth in candidateDipDepthsATR {
            var dippedCount = 0
            var dippedWins = 0
            let dipOffset = depth * atr7
            for bar in bars {
                if direction == .long {
                    let level = bar.open - dipOffset
                    if bar.low <= level {
                        dippedCount += 1
                        if bar.close > level + spreadCost {
                            dippedWins += 1
                        }
                    }
                } else {
                    let level = bar.open + dipOffset
                    if bar.high >= level {
                        dippedCount += 1
                        if bar.close < level - spreadCost {
                            dippedWins += 1
                        }
                    }
                }
            }
            let condRate = dippedCount > 0 ? (Double(dippedWins) / Double(dippedCount)) : 0.0
            let beats = dippedCount >= minDippedSamples && condRate > openRate + 0.01
            results.append(
                ConditionalDipDepthResult(
                    depthATR: depth,
                    dippedSampleCount: dippedCount,
                    conditionalWinRate: condRate,
                    beatsOpenEntry: beats
                )
            )
        }

        return (openRate, results)
    }

    private static func quantile(sortedValues: [Double], q: Double) -> Double {
        guard !sortedValues.isEmpty else { return 0.0 }
        let clampedQ = clamp(q, 0.0, 1.0)
        let idx = clampedQ * Double(sortedValues.count - 1)
        let lo = Int(floor(idx))
        let hi = Int(ceil(idx))
        if lo == hi { return sortedValues[lo] }
        let frac = idx - Double(lo)
        return sortedValues[lo] * (1.0 - frac) + sortedValues[hi] * frac
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(hi, max(lo, value))
    }
}
