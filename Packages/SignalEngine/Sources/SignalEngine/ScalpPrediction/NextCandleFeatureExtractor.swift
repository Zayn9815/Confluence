import Foundation

// MARK: - Micro-Regime & Feature Cluster Models

public enum ScalpMicroRegimeKind: String, Codable, Sendable, Equatable, Hashable {
    case momentum = "Momentum"
    case meanReverting = "Mean-Reverting"
    case neutral = "Neutral"
}

public struct ScalpMicroRegimeSnapshot: Codable, Sendable, Equatable {
    public let kind: ScalpMicroRegimeKind
    /// Lag-1 return autocorrelation computed strictly over 60 closed bars (`±0.22` neutral deadband).
    public let lag1Autocorrelation60: Double
    /// Fraction of 60-bar impulse bars (`body >= 0.5 * ATR_7`) followed by a same-direction bar.
    public let impulseContinuationRate60: Double
    public let impulseSampleCount60: Int
    /// `+1.0` momentum tilt, `-1.0` mean-reverting tilt, `0.0` neutral.
    public let tiltMultiplier: Double

    public init(
        kind: ScalpMicroRegimeKind,
        lag1Autocorrelation60: Double,
        impulseContinuationRate60: Double,
        impulseSampleCount60: Int,
        tiltMultiplier: Double
    ) {
        self.kind = kind
        self.lag1Autocorrelation60 = lag1Autocorrelation60
        self.impulseContinuationRate60 = impulseContinuationRate60
        self.impulseSampleCount60 = impulseSampleCount60
        self.tiltMultiplier = tiltMultiplier
    }
}

public struct ScalpClusterScore: Codable, Sendable, Equatable {
    public let name: String
    /// Signed directional score in `[-1.0, +1.0]` (`> 0` bullish, `< 0` bearish).
    public let signedScore: Double
    /// Active normalized weight (`0.0 ... 1.0`). Cluster 4 is `0.0` on OTC FX/Gold.
    public let weight: Double
    public let isAvailable: Bool
    public let summary: String

    public init(
        name: String,
        signedScore: Double,
        weight: Double,
        isAvailable: Bool,
        summary: String
    ) {
        self.name = name
        self.signedScore = signedScore
        self.weight = weight
        self.isAvailable = isAvailable
        self.summary = summary
    }
}

public struct ScalpHitRateSummary: Codable, Sendable, Equatable {
    public static let minimumWarmupSamples: Int = 40

    public let resolvedCount: Int
    public let wins: Int
    public let winRate: Double?
    public let wilsonCI: WilsonInterval?
    public let displayLabel: String

    public init(resolvedCount: Int, wins: Int) {
        let safeTotal = max(0, resolvedCount)
        let safeWins = max(0, min(wins, safeTotal))
        self.resolvedCount = safeTotal
        self.wins = safeWins
        if safeTotal >= Self.minimumWarmupSamples {
            let rate = Double(safeWins) / Double(safeTotal)
            let ci = WilsonInterval.compute(wins: safeWins, total: safeTotal)
            self.winRate = rate
            self.wilsonCI = ci
            if let ci {
                self.displayLabel = String(format: "%.1f%% (%@, n=%d)", rate * 100.0, ci.percentRangeLabel, safeTotal)
            } else {
                self.displayLabel = String(format: "%.1f%% (n=%d)", rate * 100.0, safeTotal)
            }
        } else {
            self.winRate = nil
            self.wilsonCI = nil
            self.displayLabel = "Warmup (\(safeTotal)/\(Self.minimumWarmupSamples))"
        }
    }

    public var isWarmedUp: Bool {
        resolvedCount >= Self.minimumWarmupSamples
    }
}

public struct NextCandleFeatureSet: Codable, Sendable, Equatable {
    public let atr7: Double
    public let ema5: Double
    public let ema9: Double
    public let ema21: Double
    public let rsi7: Double
    public let vwap20: Double
    public let rvol10: Double?
    /// `(close - ema9) / atr7`
    public let stretchZ: Double
    public let lastBarCLV: Double
    public let lastBarBodyRatio: Double
    public let lastBarWickAsymmetry: Double
    public let isExhausted: Bool
    public let exhaustedDirection: TradeDirection
    public let microRegime: ScalpMicroRegimeSnapshot
    public let htfBias: TradeDirection
    public let intrabarHTFProgress: Double
    public let orderFlowAlignment: OrderFlowAlignment
    public let orderFlowAssessment: OrderFlowAssessment?
    public let nearestBidWallDistanceATR: Double?
    public let nearestAskWallDistanceATR: Double?
    public let behindPriceMagnetsLong: [Double]
    public let behindPriceMagnetsShort: [Double]
    public let runwayClearanceLongATR: Double
    public let runwayClearanceShortATR: Double
    public let clusters: [ScalpClusterScore]
    public let candidateDirection: TradeDirection
    public let convictionScore: Double
    public let pillarAgreementPercent: Double
    public let hitRate: ScalpHitRateSummary

    public init(
        atr7: Double,
        ema5: Double,
        ema9: Double,
        ema21: Double,
        rsi7: Double,
        vwap20: Double,
        rvol10: Double?,
        stretchZ: Double,
        lastBarCLV: Double,
        lastBarBodyRatio: Double,
        lastBarWickAsymmetry: Double,
        isExhausted: Bool,
        exhaustedDirection: TradeDirection,
        microRegime: ScalpMicroRegimeSnapshot,
        htfBias: TradeDirection,
        intrabarHTFProgress: Double,
        orderFlowAlignment: OrderFlowAlignment,
        orderFlowAssessment: OrderFlowAssessment?,
        nearestBidWallDistanceATR: Double?,
        nearestAskWallDistanceATR: Double?,
        behindPriceMagnetsLong: [Double],
        behindPriceMagnetsShort: [Double],
        runwayClearanceLongATR: Double,
        runwayClearanceShortATR: Double,
        clusters: [ScalpClusterScore],
        candidateDirection: TradeDirection,
        convictionScore: Double,
        pillarAgreementPercent: Double,
        hitRate: ScalpHitRateSummary
    ) {
        self.atr7 = atr7
        self.ema5 = ema5
        self.ema9 = ema9
        self.ema21 = ema21
        self.rsi7 = rsi7
        self.vwap20 = vwap20
        self.rvol10 = rvol10
        self.stretchZ = stretchZ
        self.lastBarCLV = lastBarCLV
        self.lastBarBodyRatio = lastBarBodyRatio
        self.lastBarWickAsymmetry = lastBarWickAsymmetry
        self.isExhausted = isExhausted
        self.exhaustedDirection = exhaustedDirection
        self.microRegime = microRegime
        self.htfBias = htfBias
        self.intrabarHTFProgress = intrabarHTFProgress
        self.orderFlowAlignment = orderFlowAlignment
        self.orderFlowAssessment = orderFlowAssessment
        self.nearestBidWallDistanceATR = nearestBidWallDistanceATR
        self.nearestAskWallDistanceATR = nearestAskWallDistanceATR
        self.behindPriceMagnetsLong = behindPriceMagnetsLong
        self.behindPriceMagnetsShort = behindPriceMagnetsShort
        self.runwayClearanceLongATR = runwayClearanceLongATR
        self.runwayClearanceShortATR = runwayClearanceShortATR
        self.clusters = clusters
        self.candidateDirection = candidateDirection
        self.convictionScore = convictionScore
        self.pillarAgreementPercent = pillarAgreementPercent
        self.hitRate = hitRate
    }

    public func runwayClearanceATR(for direction: TradeDirection) -> Double {
        switch direction {
        case .long: return runwayClearanceLongATR
        case .short: return runwayClearanceShortATR
        case .neutral: return 0.0
        }
    }

    public func behindPriceMagnets(for direction: TradeDirection) -> [Double] {
        switch direction {
        case .long: return behindPriceMagnetsLong
        case .short: return behindPriceMagnetsShort
        case .neutral: return []
        }
    }
}

// MARK: - NextCandleFeatureExtractor

/// Strictly causal 4-cluster feature extractor for `1m | 3m | 5m` next-candle close prediction.
/// Uses fast `ATR(7)`, `EMA(5/9/21)`, `RSI(7)`, `RVOL(10)`, `swingWing = 1`, and a 60-bar
/// `±0.22` autocorrelation + impulse-transition micro-regime tilt.
public enum NextCandleFeatureExtractor {
    public static func extract(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        candles: [Candle],
        upTo endIndex: Int? = nil,
        htfTier1Candles: [Candle] = [],
        htfTier2Candles: [Candle] = [],
        htfTier1Timeframe: Timeframe? = nil,
        htfTier2Timeframe: Timeframe? = nil,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        historicalResolvedCount: Int = 0,
        historicalWins: Int = 0
    ) -> NextCandleFeatureSet? {
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= 21 else { return nil }

        let slice = Array(candles[0...lastIdx])
        let closes = slice.map(\.close)
        let lastBar = slice[lastIdx]
        guard lastBar.close.isFinite, lastBar.close > 0 else { return nil }

        let atr7Series = TrendMomentumDetector.computeATR(candles: slice, period: 7)
        let rawATR7 = atr7Series.last ?? lastBar.rangeSize
        let atrFloor = max(lastBar.close * 0.0001, Double.leastNormalMagnitude)
        let atr7 = max(rawATR7.isFinite ? rawATR7 : 0.0, atrFloor)

        let ema5Series = TrendMomentumDetector.computeEMA(values: closes, period: 5)
        let ema9Series = TrendMomentumDetector.computeEMA(values: closes, period: 9)
        let ema21Series = TrendMomentumDetector.computeEMA(values: closes, period: 21)
        let rsi7Series = TrendMomentumDetector.computeRSI(closes: closes, period: 7)

        let ema5 = ema5Series.last ?? lastBar.close
        let ema9 = ema9Series.last ?? lastBar.close
        let ema21 = ema21Series.last ?? lastBar.close
        let rsi7 = rsi7Series.last ?? 50.0
        let vwap20 = computeRollingVWAPOrTWAP(candles: slice, window: 20)
        let rvol10 = asset.marketClass.isOTCVolumeUnavailable
            ? nil
            : TrendMomentumDetector.computeRVOL(candles: slice, lastIdx: lastIdx, lookback: 10)

        let stretchZ = clamp((lastBar.close - ema9) / atr7, -5.0, 5.0)
        let range = max(lastBar.rangeSize, Double.leastNormalMagnitude)
        let clv = lastBar.rangeSize > 0 ? clamp((lastBar.close - lastBar.low) / range, 0.0, 1.0) : 0.5
        let bodyRatio = lastBar.rangeSize > 0 ? clamp(lastBar.bodySize / range, 0.0, 1.0) : 0.0
        let wickAsym = lastBar.rangeSize > 0 ? clamp((lastBar.lowerWick - lastBar.upperWick) / range, -1.0, 1.0) : 0.0

        // 0. 60-Bar Micro-Regime Tilt (No 16-Bar Noise)
        let microRegime = computeMicroRegime60(candles: slice, atr7: atr7)

        // 1. Cluster 1 — Candle Anatomy + Exhaustion Cap
        let (isExhausted, exhaustedDir) = detectExhaustion(candles: slice, atr7: atr7)
        let rawBodySign = lastBar.isBullish ? 1.0 : -1.0
        let clvSigned = (clv - 0.5) * 2.0 // [-1, +1]
        var anatomyScore = 0.45 * (rawBodySign * bodyRatio) + 0.35 * clvSigned + 0.20 * wickAsym
        if microRegime.kind == .meanReverting {
            // In mean-reverting 60-bar micro-regimes, attenuate continuation chase on stretched closes
            anatomyScore *= 0.65
        } else if microRegime.kind == .momentum {
            anatomyScore *= 1.10
        }
        if isExhausted {
            // Exhaustion cap blocks chasing the exhausted side
            if (exhaustedDir == .long && anatomyScore > 0) || (exhaustedDir == .short && anatomyScore < 0) {
                anatomyScore = 0.0
            }
        }
        anatomyScore = clamp(anatomyScore, -1.0, 1.0)

        // 2. Cluster 2 — Micro-Structure (EMA 5/9/21, VWAP20, wing=1 BOS/CHoCH age<=1, same-bar sweep)
        let ema5Slope = ema5Series.count >= 2 ? (ema5 - ema5Series[ema5Series.count - 2]) / atr7 : 0.0
        let ema9Slope = ema9Series.count >= 2 ? (ema9 - ema9Series[ema9Series.count - 2]) / atr7 : 0.0
        let stackSign: Double
        if ema5 > ema9 && ema9 > ema21 {
            stackSign = 1.0
        } else if ema5 < ema9 && ema9 < ema21 {
            stackSign = -1.0
        } else if ema5 > ema9 {
            stackSign = 0.45
        } else if ema5 < ema9 {
            stackSign = -0.45
        } else {
            stackSign = 0.0
        }
        let slopeTerm = clamp((ema5Slope * 0.6 + ema9Slope * 0.4) * 1.4, -1.0, 1.0)
        let vwapTerm = clamp(((lastBar.close - vwap20) / atr7) * 0.6, -1.0, 1.0)

        // Fast wing=1 causal ICT structure (strictly prefix-safe on slice)
        let ict = CausalICTDetector.analyze(candles: slice, upTo: lastIdx, swingWing: 1)
        let freshBreakTerm: Double = {
            guard let recent = ict.structureBreaks.last, (lastIdx - recent.breakBarIndex) <= 1 else {
                return 0.0
            }
            return recent.direction == .long ? 0.55 : (recent.direction == .short ? -0.55 : 0.0)
        }()
        let sameBarSweepTerm: Double = {
            guard let sweep = ict.liquiditySweeps.last, sweep.sweepBarIndex == lastIdx else {
                return 0.0
            }
            return sweep.reversalDirection == .long ? 0.60 : (sweep.reversalDirection == .short ? -0.60 : 0.0)
        }()
        // Stretch penalty when price is already extended > 1.2 * ATR_7 from EMA9
        let stretchDampener = max(0.35, 1.0 - max(0.0, abs(stretchZ) - 1.0) * 0.35)
        let structureScore = clamp(
            (0.35 * stackSign + 0.25 * slopeTerm + 0.15 * vwapTerm + 0.15 * freshBreakTerm + 0.10 * sameBarSweepTerm) * stretchDampener,
            -1.0,
            1.0
        )

        // Structural magnets behind open (0.12 - 0.50 * ATR_7) & opposing runway clearance
        let (magnetsLong, magnetsShort) = collectBehindPriceMagnets(
            closePrice: lastBar.close,
            atr7: atr7,
            ema5: ema5,
            ema9: ema9,
            vwap20: vwap20,
            ict: ict
        )
        let runwayLong = computeRunwayClearanceATR(
            direction: .long,
            closePrice: lastBar.close,
            atr7: atr7,
            ict: ict,
            roundNumberStep: asset.roundNumberStep
        )
        let runwayShort = computeRunwayClearanceATR(
            direction: .short,
            closePrice: lastBar.close,
            atr7: atr7,
            ict: ict,
            roundNumberStep: asset.roundNumberStep
        )

        // 3. Cluster 3 — Low-Lag Micro-MTF (2-tier ladder + causal intrabar HTF progress)
        let (tier1TF, tier2TF) = defaultMTFLadder(for: timeframe)
        let resolvedTier1TF = htfTier1Timeframe ?? tier1TF
        let resolvedTier2TF = htfTier2Timeframe ?? tier2TF
        let serverNow = lastBar.closeTimeEpochSeconds

        let intrabarProgress = computeCausalIntrabarHTFProgress(
            closedLTFCandles: slice,
            htfTimeframe: resolvedTier1TF,
            serverNowEpochSeconds: serverNow
        )
        let tier1Score = evaluateHTFTierScore(candles: htfTier1Candles, serverNow: serverNow)
        let tier2Score = evaluateHTFTierScore(candles: htfTier2Candles, serverNow: serverNow)

        let mtfScore: Double
        if let t1 = tier1Score, let t2 = tier2Score {
            mtfScore = clamp(0.45 * t1 + 0.30 * t2 + 0.25 * intrabarProgress, -1.0, 1.0)
        } else if let t1 = tier1Score {
            mtfScore = clamp(0.65 * t1 + 0.35 * intrabarProgress, -1.0, 1.0)
        } else if let t2 = tier2Score {
            mtfScore = clamp(0.60 * t2 + 0.40 * intrabarProgress, -1.0, 1.0)
        } else {
            // Derive causal tier-1 trend directly from intrabar progress + EMA21 when HTF array isn't passed
            let fallbackHTF = clamp(((ema9 - ema21) / atr7) * 0.75, -1.0, 1.0)
            mtfScore = clamp(0.55 * fallbackHTF + 0.45 * intrabarProgress, -1.0, 1.0)
        }

        let htfBias: TradeDirection
        if mtfScore >= 0.18 {
            htfBias = .long
        } else if mtfScore <= -0.18 {
            htfBias = .short
        } else {
            htfBias = .neutral
        }

        // 4. Cluster 4 — Live Flow / Volume (25% Crypto/Exchange; 0% cleanly re-normalized on OTC FX/Gold)
        let prelimDir: TradeDirection = (anatomyScore + structureScore + mtfScore) >= 0 ? .long : .short
        let ofAssessment: OrderFlowAssessment?
        if asset.marketClass == .crypto, let snap = orderFlowSnapshot {
            ofAssessment = OrderFlowAnalyzer.evaluate(
                snapshot: snap,
                marketClass: asset.marketClass,
                isOrderFlowEnabled: true,
                isLiveEvaluation: true,
                candidateDirection: prelimDir,
                entryPrice: lastBar.close,
                takeProfit1: nil,
                nowEpochSeconds: serverNow
            )
        } else {
            ofAssessment = nil
        }

        let bidWallDistATR: Double? = {
            guard let wall = ofAssessment?.nearestBidWall, wall.price.isFinite, atr7 > 0 else { return nil }
            let dist = max(0.0, (lastBar.close - wall.price) / atr7)
            return dist.isFinite ? dist : nil
        }()
        let askWallDistATR: Double? = {
            guard let wall = ofAssessment?.nearestAskWall, wall.price.isFinite, atr7 > 0 else { return nil }
            let dist = max(0.0, (wall.price - lastBar.close) / atr7)
            return dist.isFinite ? dist : nil
        }()

        let flowAvailable: Bool
        let flowScore: Double
        let flowSummary: String
        let ofAlignment: OrderFlowAlignment

        if let assessment = ofAssessment, !assessment.isLowLiquidity, assessment.alignment != .unavailable {
            flowAvailable = true
            ofAlignment = assessment.alignment
            var wallMod = 0.0
            if let bidDist = bidWallDistATR, bidDist <= 0.50, assessment.nearestBidWall?.isConfirmed == true {
                wallMod += 0.18
            }
            if let askDist = askWallDistATR, askDist <= 0.50, assessment.nearestAskWall?.isConfirmed == true {
                wallMod -= 0.18
            }
            flowScore = clamp(assessment.compositeScore + wallMod, -1.0, 1.0)
            flowSummary = assessment.summary
        } else if !asset.marketClass.isOTCVolumeUnavailable, let rv = rvol10, rv.isFinite {
            flowAvailable = true
            ofAlignment = .neutral
            let rvolScale = min(rv, 3.0) / 3.0
            flowScore = clamp(clvSigned * rvolScale, -1.0, 1.0)
            flowSummary = String(format: "RVOL(10) %.2fx · CLV %.0f%%", rv, clv * 100.0)
        } else {
            flowAvailable = false
            ofAlignment = .unavailable
            flowScore = 0.0
            flowSummary = "OTC feed (re-normalized 35/40/25)"
        }

        // Exact weights: (25 / 30 / 20 / 25) when flow is available; (35 / 40 / 25 / 0) on OTC FX/Gold.
        let wAnatomy = flowAvailable ? 0.25 : 0.35
        let wStructure = flowAvailable ? 0.30 : 0.40
        let wMTF = flowAvailable ? 0.20 : 0.25
        let wFlow = flowAvailable ? 0.25 : 0.00

        let clusters: [ScalpClusterScore] = [
            ScalpClusterScore(
                name: "Candle Anatomy",
                signedScore: anatomyScore,
                weight: wAnatomy,
                isAvailable: true,
                summary: String(format: "Body %.0f%% · CLV %.0f%% · %@", bodyRatio * 100.0, clv * 100.0, microRegime.kind.rawValue)
            ),
            ScalpClusterScore(
                name: "Micro-Structure",
                signedScore: structureScore,
                weight: wStructure,
                isAvailable: true,
                summary: String(format: "EMA 5/9/21 · z=%+.2f · Runway %.2fx ATR", stretchZ, prelimDir == .long ? runwayLong : runwayShort)
            ),
            ScalpClusterScore(
                name: "Micro-MTF",
                signedScore: mtfScore,
                weight: wMTF,
                isAvailable: true,
                summary: "\(resolvedTier1TF.displayLabel)/\(resolvedTier2TF.displayLabel) bias \(htfBias.rawValue.uppercased())"
            ),
            ScalpClusterScore(
                name: "Live Flow / Volume",
                signedScore: flowScore,
                weight: wFlow,
                isAvailable: flowAvailable,
                summary: flowSummary
            )
        ]

        let weightedSum = clusters.reduce(0.0) { $0 + $1.signedScore * $1.weight }
        let candidateDir: TradeDirection
        if weightedSum >= 0.12 {
            candidateDir = .long
        } else if weightedSum <= -0.12 {
            candidateDir = .short
        } else {
            candidateDir = .neutral
        }

        // Agreement percentage across active clusters (weighted fraction pointing in candidateDir)
        let activeWeight = clusters.filter(\.isAvailable).reduce(0.0) { $0 + $1.weight }
        let agreeingWeight: Double = {
            guard candidateDir != .neutral, activeWeight > 0 else { return 0.0 }
            let sign = candidateDir == .long ? 1.0 : -1.0
            return clusters.filter(\.isAvailable).reduce(0.0) { acc, c in
                let directional = c.signedScore * sign
                if directional >= 0.08 {
                    return acc + c.weight
                } else if directional >= -0.05 {
                    return acc + c.weight * 0.45
                }
                return acc
            }
        }()
        let agreementPct = activeWeight > 0 ? clamp((agreeingWeight / activeWeight) * 100.0, 0.0, 100.0) : 0.0

        // Map weighted composite magnitude [0, 1] + pillar agreement into honest Conviction / Edge Score [0, 100]
        let magnitude = min(1.0, abs(weightedSum))
        let rawConviction = (magnitude * 72.0) + (agreementPct * 0.28)
        let conviction = clamp(rawConviction, 0.0, 96.0)

        let hitRate = ScalpHitRateSummary(resolvedCount: historicalResolvedCount, wins: historicalWins)

        return NextCandleFeatureSet(
            atr7: atr7,
            ema5: ema5,
            ema9: ema9,
            ema21: ema21,
            rsi7: rsi7,
            vwap20: vwap20,
            rvol10: rvol10,
            stretchZ: stretchZ,
            lastBarCLV: clv,
            lastBarBodyRatio: bodyRatio,
            lastBarWickAsymmetry: wickAsym,
            isExhausted: isExhausted,
            exhaustedDirection: exhaustedDir,
            microRegime: microRegime,
            htfBias: htfBias,
            intrabarHTFProgress: intrabarProgress,
            orderFlowAlignment: ofAlignment,
            orderFlowAssessment: ofAssessment,
            nearestBidWallDistanceATR: bidWallDistATR,
            nearestAskWallDistanceATR: askWallDistATR,
            behindPriceMagnetsLong: magnetsLong,
            behindPriceMagnetsShort: magnetsShort,
            runwayClearanceLongATR: runwayLong,
            runwayClearanceShortATR: runwayShort,
            clusters: clusters,
            candidateDirection: candidateDir,
            convictionScore: conviction,
            pillarAgreementPercent: agreementPct,
            hitRate: hitRate
        )
    }

    // MARK: - 60-Bar Micro-Regime Tilt (No 16-Bar Noise)

    public static func computeMicroRegime60(
        candles: [Candle],
        atr7: Double
    ) -> ScalpMicroRegimeSnapshot {
        let windowCount = min(60, candles.count)
        guard windowCount >= 20 else {
            return ScalpMicroRegimeSnapshot(
                kind: .neutral,
                lag1Autocorrelation60: 0.0,
                impulseContinuationRate60: 0.5,
                impulseSampleCount60: 0,
                tiltMultiplier: 0.0
            )
        }

        let recent = Array(candles.suffix(windowCount))
        var returns: [Double] = []
        returns.reserveCapacity(recent.count - 1)
        for i in 1..<recent.count {
            let prev = recent[i - 1].close
            let cur = recent[i].close
            guard prev > 0, cur > 0 else { continue }
            let r = log(cur / prev)
            if r.isFinite { returns.append(r) }
        }

        let rho1 = computeLag1Autocorrelation(returns)

        // 60-bar impulse transition rate (body >= 0.5 * ATR_7)
        let impulseThreshold = max(atr7 * 0.50, Double.leastNormalMagnitude)
        var impulseTotal = 0
        var continuationCount = 0
        for i in 0..<(recent.count - 1) {
            let bar = recent[i]
            guard bar.bodySize >= impulseThreshold else { continue }
            let next = recent[i + 1]
            let barDir = bar.close - bar.open
            let nextDir = next.close - next.open
            guard barDir != 0, nextDir != 0 else { continue }
            impulseTotal += 1
            if (barDir > 0 && nextDir > 0) || (barDir < 0 && nextDir < 0) {
                continuationCount += 1
            }
        }
        let contRate = impulseTotal > 0 ? (Double(continuationCount) / Double(impulseTotal)) : 0.5

        // Neutral deadband ±0.22 on rho1, blended with >= 56% impulse continuation/reversal rate
        let rhoMomentum = rho1 >= 0.22
        let rhoMeanRevert = rho1 <= -0.22
        let impulseMomentum = impulseTotal >= 6 && contRate >= 0.56
        let impulseMeanRevert = impulseTotal >= 6 && (1.0 - contRate) >= 0.56

        let kind: ScalpMicroRegimeKind
        let tilt: Double
        if (rhoMomentum && !impulseMeanRevert) || (impulseMomentum && !rhoMeanRevert && rho1 >= 0.10) {
            kind = .momentum
            tilt = 1.0
        } else if (rhoMeanRevert && !impulseMomentum) || (impulseMeanRevert && !rhoMomentum && rho1 <= -0.10) {
            kind = .meanReverting
            tilt = -1.0
        } else {
            kind = .neutral
            tilt = 0.0
        }

        return ScalpMicroRegimeSnapshot(
            kind: kind,
            lag1Autocorrelation60: rho1,
            impulseContinuationRate60: contRate,
            impulseSampleCount60: impulseTotal,
            tiltMultiplier: tilt
        )
    }

    public static func computeLag1Autocorrelation(_ returns: [Double]) -> Double {
        guard returns.count >= 10 else { return 0.0 }
        let n = returns.count - 1
        var sumX = 0.0
        var sumY = 0.0
        for i in 0..<n {
            sumX += returns[i]
            sumY += returns[i + 1]
        }
        let meanX = sumX / Double(n)
        let meanY = sumY / Double(n)

        var cov = 0.0
        var varX = 0.0
        var varY = 0.0
        for i in 0..<n {
            let dx = returns[i] - meanX
            let dy = returns[i + 1] - meanY
            cov += dx * dy
            varX += dx * dx
            varY += dy * dy
        }
        let denom = sqrt(varX * varY)
        guard denom.isFinite, denom > 1e-12 else { return 0.0 }
        return clamp(cov / denom, -1.0, 1.0)
    }

    // MARK: - Causal Intrabar HTF Progress & Helpers

    public static func defaultMTFLadder(for timeframe: Timeframe) -> (tier1: Timeframe, tier2: Timeframe) {
        switch timeframe {
        case .m1: return (.m5, .m15)
        case .m3: return (.m15, .m30)
        case .m5: return (.m15, .h1)
        default: return (.h1, .h4)
        }
    }

    /// Computes causal intrabar HTF directional progress strictly from closed LTF bars inside the active HTF bucket.
    public static func computeCausalIntrabarHTFProgress(
        closedLTFCandles: [Candle],
        htfTimeframe: Timeframe,
        serverNowEpochSeconds: TimeInterval
    ) -> Double {
        let bucketSeconds = max(htfTimeframe.seconds, 300.0)
        let bucketStart = floor(serverNowEpochSeconds / bucketSeconds) * bucketSeconds
        let inBucket = closedLTFCandles.filter {
            $0.isClosed && $0.openTimeEpochSeconds >= bucketStart && $0.closeTimeEpochSeconds <= serverNowEpochSeconds
        }
        guard let first = inBucket.first, let last = inBucket.last else { return 0.0 }
        let high = inBucket.map(\.high).max() ?? first.high
        let low = inBucket.map(\.low).min() ?? first.low
        let range = high - low
        guard range.isFinite, range > 0 else { return 0.0 }
        let bodyShare = (last.close - first.open) / range
        let clvSigned = (((last.close - low) / range) - 0.5) * 2.0
        return clamp(0.65 * bodyShare + 0.35 * clvSigned, -1.0, 1.0)
    }

    private static func evaluateHTFTierScore(candles: [Candle], serverNow: TimeInterval) -> Double? {
        let closed = candles.filter { $0.isClosed && $0.closeTimeEpochSeconds <= serverNow }
        guard closed.count >= 10, let last = closed.last else { return nil }
        let closes = closed.map(\.close)
        let e5 = TrendMomentumDetector.computeEMA(values: closes, period: 5).last ?? last.close
        let e9 = TrendMomentumDetector.computeEMA(values: closes, period: 9).last ?? last.close
        let e21 = closed.count >= 21 ? (TrendMomentumDetector.computeEMA(values: closes, period: 21).last ?? e9) : e9
        let atr = max(TrendMomentumDetector.computeATR(candles: closed, period: 7).last ?? last.rangeSize, Double.leastNormalMagnitude)

        let stack: Double
        if e5 > e9 && e9 >= e21 { stack = 1.0 }
        else if e5 < e9 && e9 <= e21 { stack = -1.0 }
        else if e5 > e9 { stack = 0.4 }
        else if e5 < e9 { stack = -0.4 }
        else { stack = 0.0 }

        let dist = clamp(((last.close - e9) / atr) * 0.5, -1.0, 1.0)
        let clvSigned = last.rangeSize > 0 ? (((last.close - last.low) / last.rangeSize) - 0.5) * 2.0 : 0.0
        return clamp(0.55 * stack + 0.25 * dist + 0.20 * clvSigned, -1.0, 1.0)
    }

    private static func detectExhaustion(candles: [Candle], atr7: Double) -> (Bool, TradeDirection) {
        guard let last = candles.last, atr7 > 0 else { return (false, .neutral) }
        // Climax bar >= 2.1 * ATR_7
        if last.rangeSize >= atr7 * 2.1 {
            return (true, last.isBullish ? .long : .short)
        }
        // >= 4-bar same-color streak with shrinking bodies
        if candles.count >= 4 {
            let tail = Array(candles.suffix(4))
            let allBull = tail.allSatisfy(\.isBullish)
            let allBear = tail.allSatisfy(\.isBearish)
            if allBull || allBear {
                let bodies = tail.map(\.bodySize)
                let shrinking = bodies[3] < bodies[2] && bodies[2] <= bodies[1] * 1.05 && bodies[3] < bodies[0] * 0.80
                if shrinking {
                    return (true, allBull ? .long : .short)
                }
            }
        }
        return (false, .neutral)
    }

    private static func computeRollingVWAPOrTWAP(candles: [Candle], window: Int) -> Double {
        let slice = Array(candles.suffix(window))
        guard !slice.isEmpty else { return 0.0 }
        var pvSum = 0.0
        var vSum = 0.0
        var tpSum = 0.0
        for bar in slice {
            let tp = (bar.high + bar.low + bar.close) / 3.0
            tpSum += tp
            if let vol = bar.volume, vol.isFinite, vol > 0 {
                pvSum += tp * vol
                vSum += vol
            }
        }
        if vSum > 0 && pvSum.isFinite {
            return pvSum / vSum
        }
        return tpSum / Double(slice.count)
    }

    private static func collectBehindPriceMagnets(
        closePrice: Double,
        atr7: Double,
        ema5: Double,
        ema9: Double,
        vwap20: Double,
        ict: ICTAnalysis
    ) -> (longMagnets: [Double], shortMagnets: [Double]) {
        var candidates: [Double] = [ema5, ema9, vwap20]
        for swing in ict.swings.suffix(8) {
            candidates.append(swing.price)
        }
        for fvg in ict.fvgs.suffix(6) where fvg.isUnmitigated {
            candidates.append(fvg.top)
            candidates.append(fvg.bottom)
            candidates.append(fvg.midpoint)
        }
        for ob in ict.orderBlocks.suffix(6) where ob.isUnmitigated {
            candidates.append(ob.top)
            candidates.append(ob.bottom)
        }

        let minDist = atr7 * 0.12
        let maxDist = atr7 * 0.50

        var longMagnets: [Double] = []
        var shortMagnets: [Double] = []
        for level in candidates where level.isFinite && level > 0 {
            let belowDist = closePrice - level
            if belowDist >= minDist && belowDist <= maxDist {
                longMagnets.append(level)
            }
            let aboveDist = level - closePrice
            if aboveDist >= minDist && aboveDist <= maxDist {
                shortMagnets.append(level)
            }
        }
        return (longMagnets.sorted(by: >), shortMagnets.sorted())
    }

    private static func computeRunwayClearanceATR(
        direction: TradeDirection,
        closePrice: Double,
        atr7: Double,
        ict: ICTAnalysis,
        roundNumberStep: Double
    ) -> Double {
        guard atr7 > 0 else { return 0.0 }
        var opposingLevels: [Double] = []

        switch direction {
        case .long:
            for swing in ict.swings.suffix(12) where swing.isHigh && swing.price > closePrice {
                opposingLevels.append(swing.price)
            }
            for ob in ict.orderBlocks.suffix(6) where ob.isUnmitigated && ob.direction == .short && ob.bottom > closePrice {
                opposingLevels.append(ob.bottom)
            }
            for fvg in ict.fvgs.suffix(6) where fvg.isUnmitigated && fvg.direction == .short && fvg.bottom > closePrice {
                opposingLevels.append(fvg.bottom)
            }
            if roundNumberStep.isFinite && roundNumberStep > 0 {
                let nextRound = ceil((closePrice + atr7 * 0.05) / roundNumberStep) * roundNumberStep
                if nextRound > closePrice { opposingLevels.append(nextRound) }
            }
            guard let nearest = opposingLevels.min() else { return 2.5 }
            return clamp((nearest - closePrice) / atr7, 0.0, 5.0)

        case .short:
            for swing in ict.swings.suffix(12) where !swing.isHigh && swing.price < closePrice {
                opposingLevels.append(swing.price)
            }
            for ob in ict.orderBlocks.suffix(6) where ob.isUnmitigated && ob.direction == .long && ob.top < closePrice {
                opposingLevels.append(ob.top)
            }
            for fvg in ict.fvgs.suffix(6) where fvg.isUnmitigated && fvg.direction == .long && fvg.top < closePrice {
                opposingLevels.append(fvg.top)
            }
            if roundNumberStep.isFinite && roundNumberStep > 0 {
                let prevRound = floor((closePrice - atr7 * 0.05) / roundNumberStep) * roundNumberStep
                if prevRound < closePrice && prevRound > 0 { opposingLevels.append(prevRound) }
            }
            guard let nearest = opposingLevels.max() else { return 2.5 }
            return clamp((closePrice - nearest) / atr7, 0.0, 5.0)

        case .neutral:
            return 0.0
        }
    }

    private static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(hi, max(lo, value))
    }
}
