import Foundation

/// Causal directional bias snapshot for a single timeframe (`15m`, `30m`, `1H`, `4H`, `1D`).
public struct TimeframeBiasSnapshot: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { timeframe.rawValue }
    public let timeframe: Timeframe
    /// Primary directional bias: ICT structure bias when non-neutral, else EMA stack trend direction.
    public let direction: TradeDirection
    public let structureBias: TradeDirection
    public let emaTrendDirection: TradeDirection
    public let dealingZone: DealingRangeZone?
    public let regime: MarketRegime?
    public let rsi14: Double?
    public let barCount: Int
    public let lastBarCloseEpochSeconds: TimeInterval?
    public let isAvailable: Bool
    /// Normalized causal position in `[0.0, 1.0]` within `[dealingRangeLow, dealingRangeHigh]`
    /// (`0.0` = deepest discount / range low, `0.5` = equilibrium, `1.0` = deepest premium / range high).
    public let dealingRangePosition: Double?

    public init(
        timeframe: Timeframe,
        direction: TradeDirection,
        structureBias: TradeDirection,
        emaTrendDirection: TradeDirection,
        dealingZone: DealingRangeZone? = nil,
        regime: MarketRegime? = nil,
        rsi14: Double? = nil,
        barCount: Int = 0,
        lastBarCloseEpochSeconds: TimeInterval? = nil,
        isAvailable: Bool,
        dealingRangePosition: Double? = nil
    ) {
        self.timeframe = timeframe
        self.direction = direction
        self.structureBias = structureBias
        self.emaTrendDirection = emaTrendDirection
        self.dealingZone = dealingZone
        self.regime = regime
        self.rsi14 = (rsi14?.isFinite == true) ? rsi14 : nil
        self.barCount = max(0, barCount)
        self.lastBarCloseEpochSeconds = (lastBarCloseEpochSeconds?.isFinite == true && lastBarCloseEpochSeconds! > 0)
            ? lastBarCloseEpochSeconds
            : nil
        self.isAvailable = isAvailable
        self.dealingRangePosition = (dealingRangePosition?.isFinite == true)
            ? min(1.0, max(0.0, dealingRangePosition!))
            : nil
    }

    enum CodingKeys: String, CodingKey {
        case timeframe, direction, structureBias, emaTrendDirection
        case dealingZone, regime, rsi14, barCount
        case lastBarCloseEpochSeconds, isAvailable, dealingRangePosition
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedRSI = try c.decodeIfPresent(Double.self, forKey: .rsi14)
        let decodedClose = try c.decodeIfPresent(TimeInterval.self, forKey: .lastBarCloseEpochSeconds)
        let decodedPos = try c.decodeIfPresent(Double.self, forKey: .dealingRangePosition)
        self.init(
            timeframe: try c.decode(Timeframe.self, forKey: .timeframe),
            direction: try c.decode(TradeDirection.self, forKey: .direction),
            structureBias: try c.decode(TradeDirection.self, forKey: .structureBias),
            emaTrendDirection: try c.decode(TradeDirection.self, forKey: .emaTrendDirection),
            dealingZone: try c.decodeIfPresent(DealingRangeZone.self, forKey: .dealingZone),
            regime: try c.decodeIfPresent(MarketRegime.self, forKey: .regime),
            rsi14: decodedRSI,
            barCount: try c.decodeIfPresent(Int.self, forKey: .barCount) ?? 0,
            lastBarCloseEpochSeconds: decodedClose,
            isAvailable: try c.decode(Bool.self, forKey: .isAvailable),
            dealingRangePosition: decodedPos
        )
    }
}

/// Strictly causal Multi-Timeframe Alignment Matrix snapshot across requested timeframes
/// (default `15m / 1H / 4H / 1D`, weighted `1D: 0.35, 4H: 0.30, 1H: 0.20, 30m/15m: 0.15`).
public struct MTFConfluenceSnapshot: Codable, Sendable, Equatable, Hashable {
    public let symbol: String
    public let referenceDirection: TradeDirection
    public let timeframes: [TimeframeBiasSnapshot]
    public let alignedCount: Int
    public let opposingCount: Int
    public let availableCount: Int
    /// Weighted alignment score in `0...100` against `referenceDirection` (or `consensusDirection` when neutral).
    public let alignmentScore: Double
    public let consensusDirection: TradeDirection
    /// `true` when higher-timeframe (`4H`/`1D`) candle series were requested but unavailable.
    public let usedHTFFallback: Bool
    public let summaryText: String

    public init(
        symbol: String,
        referenceDirection: TradeDirection,
        timeframes: [TimeframeBiasSnapshot],
        alignedCount: Int,
        opposingCount: Int,
        availableCount: Int,
        alignmentScore: Double,
        consensusDirection: TradeDirection,
        usedHTFFallback: Bool,
        summaryText: String
    ) {
        self.symbol = symbol
        self.referenceDirection = referenceDirection
        self.timeframes = timeframes
        self.alignedCount = max(0, alignedCount)
        self.opposingCount = max(0, opposingCount)
        self.availableCount = max(0, availableCount)
        self.alignmentScore = alignmentScore.isFinite ? min(100.0, max(0.0, alignmentScore)) : 0.0
        self.consensusDirection = consensusDirection
        self.usedHTFFallback = usedHTFFallback
        self.summaryText = summaryText
    }
}

/// Pure-Swift causal Multi-Timeframe Alignment Matrix evaluator.
/// When `asOfEpochSeconds` is provided, strictly filters every timeframe to closed bars
/// with `closeTimeEpochSeconds <= asOfEpochSeconds` so zero future information leaks.
public enum MTFConfluenceAnalyzer {
    public static func weight(for timeframe: Timeframe) -> Double {
        switch timeframe {
        case .d1: return 0.35
        case .h4: return 0.30
        case .h1: return 0.20
        case .m30, .m15: return 0.15
        }
    }

    /// Computes normalized causal price location in `[0.0, 1.0]` within `[low, high]`
    /// (`0.0` = range low / deep discount, `0.5` = equilibrium, `1.0` = range high / deep premium).
    public static func dealingRangePosition(close: Double, low: Double?, high: Double?) -> Double? {
        guard let l = low, let h = high,
              close.isFinite, l.isFinite, h.isFinite,
              h > l
        else { return nil }
        let span = h - l
        guard span > 1e-12 else { return nil }
        let raw = (close - l) / span
        return raw.isFinite ? min(1.0, max(0.0, raw)) : nil
    }

    public static func analyze(
        symbol: String,
        marketClass: MarketClass,
        isCashEquityETF: Bool = false,
        candlesByTimeframe: [Timeframe: [Candle]],
        referenceDirection: TradeDirection = .neutral,
        timeframes: [Timeframe] = [.m15, .h1, .h4, .d1],
        asOfEpochSeconds: TimeInterval? = nil
    ) -> MTFConfluenceSnapshot {
        let cutoff: TimeInterval? = (asOfEpochSeconds?.isFinite == true) ? asOfEpochSeconds : nil

        var snapshots: [TimeframeBiasSnapshot] = []
        snapshots.reserveCapacity(timeframes.count)

        for tf in timeframes {
            let raw = candlesByTimeframe[tf] ?? []
            let causal = raw.filter { bar in
                guard bar.isClosed,
                      bar.openTimeEpochSeconds.isFinite,
                      bar.closeTimeEpochSeconds.isFinite,
                      bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds,
                      bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
                      bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
                      bar.high >= max(bar.open, bar.close),
                      bar.low <= min(bar.open, bar.close)
                else { return false }
                if let cutoff {
                    return bar.closeTimeEpochSeconds <= cutoff
                }
                return true
            }.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }

            guard causal.count >= 21, let lastBar = causal.last else {
                snapshots.append(TimeframeBiasSnapshot(
                    timeframe: tf,
                    direction: .neutral,
                    structureBias: .neutral,
                    emaTrendDirection: .neutral,
                    dealingZone: nil,
                    regime: nil,
                    rsi14: nil,
                    barCount: causal.count,
                    lastBarCloseEpochSeconds: causal.last?.closeTimeEpochSeconds,
                    isAvailable: false,
                    dealingRangePosition: nil
                ))
                continue
            }

            let ict = CausalICTDetector.analyze(
                candles: causal,
                symbol: symbol,
                marketClass: marketClass
            )
            let momentum = TrendMomentumDetector.analyze(
                candles: causal,
                marketClass: marketClass,
                isCashEquityETF: isCashEquityETF,
                timeframe: tf
            )
            let regimeAssessment = MarketRegimeClassifier.classify(
                candles: causal,
                marketClass: marketClass,
                timeframe: tf
            )
            let resolvedDir: TradeDirection = (ict.currentStructureBias != .neutral)
                ? ict.currentStructureBias
                : momentum.htfTrendDirection
            let rangePos = dealingRangePosition(
                close: lastBar.close,
                low: ict.dealingRangeLow,
                high: ict.dealingRangeHigh
            )

            snapshots.append(TimeframeBiasSnapshot(
                timeframe: tf,
                direction: resolvedDir,
                structureBias: ict.currentStructureBias,
                emaTrendDirection: momentum.htfTrendDirection,
                dealingZone: ict.dealingZone,
                regime: regimeAssessment.regime,
                rsi14: momentum.rsi14,
                barCount: causal.count,
                lastBarCloseEpochSeconds: lastBar.closeTimeEpochSeconds,
                isAvailable: true,
                dealingRangePosition: rangePos
            ))
        }

        let available = snapshots.filter(\.isAvailable)
        var longWeight = 0.0
        var shortWeight = 0.0
        var totalAvailableWeight = 0.0

        for snap in available {
            let w = weight(for: snap.timeframe)
            totalAvailableWeight += w
            switch snap.direction {
            case .long: longWeight += w
            case .short: shortWeight += w
            case .neutral: break
            }
        }

        let consensusDirection: TradeDirection
        if longWeight > shortWeight && longWeight > 0 {
            consensusDirection = .long
        } else if shortWeight > longWeight && shortWeight > 0 {
            consensusDirection = .short
        } else {
            consensusDirection = .neutral
        }

        let targetDirection = (referenceDirection != .neutral) ? referenceDirection : consensusDirection
        let alignedCount: Int
        let opposingCount: Int
        let alignmentScore: Double

        if targetDirection == .neutral || available.isEmpty || totalAvailableWeight <= 1e-12 {
            alignedCount = 0
            opposingCount = 0
            alignmentScore = 0.0
        } else {
            alignedCount = available.filter { $0.direction == targetDirection }.count
            opposingCount = available.filter { $0.direction == targetDirection.opposite }.count
            let alignedWeight = available
                .filter { $0.direction == targetDirection }
                .reduce(0.0) { $0 + weight(for: $1.timeframe) }
            let rawScore = (alignedWeight / totalAvailableWeight) * 100.0
            alignmentScore = rawScore.isFinite ? min(100.0, max(0.0, rawScore)) : 0.0
        }

        let requestedHTFs = timeframes.filter { $0 == .h4 || $0 == .d1 }
        let usedHTFFallback = !requestedHTFs.isEmpty && requestedHTFs.allSatisfy { tf in
            !(snapshots.first(where: { $0.timeframe == tf })?.isAvailable ?? false)
        }

        let summaryText: String
        if available.isEmpty {
            summaryText = "MTF bias unavailable — run a scan to load multi-timeframe candles."
        } else if targetDirection == .neutral {
            summaryText = "MTF mixed (\(available.count)/\(timeframes.count) TFs active · no directional consensus)"
        } else {
            let suffix = usedHTFFallback ? " · HTF Fallback" : ""
            summaryText = "\(alignedCount)/\(available.count) TFs aligned \(targetDirection.rawValue.uppercased()) (\(Int(alignmentScore.rounded()))/100)\(suffix)"
        }

        return MTFConfluenceSnapshot(
            symbol: symbol,
            referenceDirection: referenceDirection,
            timeframes: snapshots,
            alignedCount: alignedCount,
            opposingCount: opposingCount,
            availableCount: available.count,
            alignmentScore: alignmentScore,
            consensusDirection: consensusDirection,
            usedHTFFallback: usedHTFFallback,
            summaryText: summaryText
        )
    }
}
