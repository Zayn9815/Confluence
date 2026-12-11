import Foundation

// MARK: - Anti-Fakeout Trap Defense Models

public enum ScalpTrapPatternKind: String, Codable, Sendable, Equatable, Hashable {
    case singleBarWickSweep = "single_bar_wick_sweep"
    case twoBarFakeoutReclaim = "two_bar_fakeout_reclaim"
    case climaxAbsorption = "climax_absorption"
}

public enum ScalpTrapDefenseAction: String, Codable, Sendable, Equatable, Hashable {
    /// No active fakeout or absorption trap detected on the latest closed bar.
    case clear
    /// Chasing the trapped direction is strictly blocked (output NO TRADE).
    case blockChasing
    /// Single-bar wick sweep passed all 4 reclaim gates; flip bias to Fade.
    case flipToFade
}

public struct ScalpTrapDefenseResult: Codable, Sendable, Equatable {
    public let action: ScalpTrapDefenseAction
    public let pattern: ScalpTrapPatternKind?
    /// Direction that is trapped and must NOT be chased.
    public let trappedDirection: TradeDirection
    /// Authorized fade direction when `action == .flipToFade`, otherwise `.neutral`.
    public let fadeDirection: TradeDirection
    public let sweptLevel: Double?
    public let extremePrice: Double?
    public let reclaimGatesPassedCount: Int
    public let reason: String?

    public init(
        action: ScalpTrapDefenseAction,
        pattern: ScalpTrapPatternKind?,
        trappedDirection: TradeDirection,
        fadeDirection: TradeDirection,
        sweptLevel: Double?,
        extremePrice: Double?,
        reclaimGatesPassedCount: Int,
        reason: String?
    ) {
        self.action = action
        self.pattern = pattern
        self.trappedDirection = trappedDirection
        self.fadeDirection = fadeDirection
        self.sweptLevel = sweptLevel
        self.extremePrice = extremePrice
        self.reclaimGatesPassedCount = reclaimGatesPassedCount
        self.reason = reason
    }

    public static let clear = ScalpTrapDefenseResult(
        action: .clear,
        pattern: nil,
        trappedDirection: .neutral,
        fadeDirection: .neutral,
        sweptLevel: nil,
        extremePrice: nil,
        reclaimGatesPassedCount: 0,
        reason: nil
    )

    public var blocksDirection: TradeDirection {
        action == .blockChasing ? trappedDirection : .neutral
    }
}

// MARK: - ScalpTrapDefenseFilter

/// Causal anti-fakeout filter for `1m | 3m | 5m` next-candle prediction:
/// 1. Single-bar wick sweep past recent `15 / 12 / 10`-bar extreme (`>= 0.15 * ATR_7`),
///    closing back inside with rejection wick `>= 55%` and weak close (`CLV <= 0.35` or `>= 0.65`)
///    -> blocks chasing or flips to Fade ONLY if all 4 reclaim gates pass.
/// 2. 2-bar fakeout & reclaim (`t-1` shallow breakout `<= 0.75 * ATR_7`, `t` slams back inside engulfing `open_{t-1}`).
/// 3. Climax absorption (`RVOL(10) >= 2.5`, `body <= 28%`, opposing wick `>= 45%` at extreme).
public enum ScalpTrapDefenseFilter {
    public static func extremeLookbackBars(for timeframe: Timeframe) -> Int {
        switch timeframe {
        case .m1: return 15
        case .m3: return 12
        case .m5: return 10
        default: return 12
        }
    }

    public static func evaluate(
        timeframe: Timeframe,
        candles: [Candle],
        upTo endIndex: Int? = nil,
        atr7: Double,
        htfBias: TradeDirection,
        runwayClearanceATRForFade: (TradeDirection) -> Double,
        orderFlowAlignmentForFade: (TradeDirection) -> OrderFlowAlignment
    ) -> ScalpTrapDefenseResult {
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        let lookback = extremeLookbackBars(for: timeframe)
        guard lastIdx >= lookback + 2, atr7.isFinite, atr7 > 0 else { return .clear }

        let bar = candles[lastIdx]
        let prev = candles[lastIdx - 1]
        guard bar.rangeSize > 0,
              bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite
        else { return .clear }

        let priorWindow = candles[(lastIdx - lookback)..<lastIdx]
        guard let priorHigh = priorWindow.map(\.high).max(),
              let priorLow = priorWindow.map(\.low).min()
        else { return .clear }

        let upperWickRatio = bar.upperWick / bar.rangeSize
        let lowerWickRatio = bar.lowerWick / bar.rangeSize
        let bodyRatio = bar.bodySize / bar.rangeSize
        let clv = (bar.close - bar.low) / bar.rangeSize // 0 = closed at low, 1 = closed at high

        // 1. Single-Bar Wick Sweep (High Sweep -> traps Longs; Low Sweep -> traps Shorts)
        let highPierce = bar.high - priorHigh
        if highPierce >= atr7 * 0.15 &&
            bar.close <= priorHigh &&
            upperWickRatio >= 0.55 &&
            clv <= 0.35 {
            return buildSweepDecision(
                trappedDirection: .long,
                fadeDirection: .short,
                sweptLevel: priorHigh,
                extremePrice: bar.high,
                closeConfirms: bar.close < bar.open || clv <= 0.25,
                htfBias: htfBias,
                runwayATR: runwayClearanceATRForFade(.short),
                orderFlowAlignment: orderFlowAlignmentForFade(.short),
                summary: String(
                    format: "Upper wick sweep (+%.2fx ATR, %.0f%% wick) trapped breakout buyers.",
                    highPierce / atr7,
                    upperWickRatio * 100.0
                )
            )
        }

        let lowPierce = priorLow - bar.low
        if lowPierce >= atr7 * 0.15 &&
            bar.close >= priorLow &&
            lowerWickRatio >= 0.55 &&
            clv >= 0.65 {
            return buildSweepDecision(
                trappedDirection: .short,
                fadeDirection: .long,
                sweptLevel: priorLow,
                extremePrice: bar.low,
                closeConfirms: bar.close > bar.open || clv >= 0.75,
                htfBias: htfBias,
                runwayATR: runwayClearanceATRForFade(.long),
                orderFlowAlignment: orderFlowAlignmentForFade(.long),
                summary: String(
                    format: "Lower wick sweep (-%.2fx ATR, %.0f%% wick) trapped breakdown sellers.",
                    lowPierce / atr7,
                    lowerWickRatio * 100.0
                )
            )
        }

        // 2. 2-Bar Fakeout & Reclaim
        let preBreakWindow = candles[(lastIdx - lookback - 1)..<(lastIdx - 1)]
        if let prevRangeHigh = preBreakWindow.map(\.high).max(),
           let prevRangeLow = preBreakWindow.map(\.low).min() {
            let shallowUpBreak = prev.close > prevRangeHigh &&
                (prev.high - prevRangeHigh) <= atr7 * 0.75
            if shallowUpBreak && bar.close < prevRangeHigh && bar.close <= prev.open {
                return ScalpTrapDefenseResult(
                    action: .blockChasing,
                    pattern: .twoBarFakeoutReclaim,
                    trappedDirection: .long,
                    fadeDirection: .neutral,
                    sweptLevel: prevRangeHigh,
                    extremePrice: max(prev.high, bar.high),
                    reclaimGatesPassedCount: 0,
                    reason: "2-bar fakeout above range high slammed back inside and engulfed prior open."
                )
            }

            let shallowDownBreak = prev.close < prevRangeLow &&
                (prevRangeLow - prev.low) <= atr7 * 0.75
            if shallowDownBreak && bar.close > prevRangeLow && bar.close >= prev.open {
                return ScalpTrapDefenseResult(
                    action: .blockChasing,
                    pattern: .twoBarFakeoutReclaim,
                    trappedDirection: .short,
                    fadeDirection: .neutral,
                    sweptLevel: prevRangeLow,
                    extremePrice: min(prev.low, bar.low),
                    reclaimGatesPassedCount: 0,
                    reason: "2-bar fakeout below range low reclaimed inside and engulfed prior open."
                )
            }
        }

        // 3. Climax Absorption (requires real exchange volume: RVOL(10) >= 2.5)
        if let rvol10 = TrendMomentumDetector.computeRVOL(candles: candles, lastIdx: lastIdx, lookback: 10),
           rvol10 >= 2.5,
           bodyRatio <= 0.28 {
            if bar.high >= priorHigh && upperWickRatio >= 0.45 {
                return ScalpTrapDefenseResult(
                    action: .blockChasing,
                    pattern: .climaxAbsorption,
                    trappedDirection: .long,
                    fadeDirection: .neutral,
                    sweptLevel: priorHigh,
                    extremePrice: bar.high,
                    reclaimGatesPassedCount: 0,
                    reason: String(
                        format: "Climax absorption at high (%.1fx RVOL, %.0f%% body, %.0f%% upper wick).",
                        rvol10,
                        bodyRatio * 100.0,
                        upperWickRatio * 100.0
                    )
                )
            }
            if bar.low <= priorLow && lowerWickRatio >= 0.45 {
                return ScalpTrapDefenseResult(
                    action: .blockChasing,
                    pattern: .climaxAbsorption,
                    trappedDirection: .short,
                    fadeDirection: .neutral,
                    sweptLevel: priorLow,
                    extremePrice: bar.low,
                    reclaimGatesPassedCount: 0,
                    reason: String(
                        format: "Climax absorption at low (%.1fx RVOL, %.0f%% body, %.0f%% lower wick).",
                        rvol10,
                        bodyRatio * 100.0,
                        lowerWickRatio * 100.0
                    )
                )
            }
        }

        return .clear
    }

    private static func buildSweepDecision(
        trappedDirection: TradeDirection,
        fadeDirection: TradeDirection,
        sweptLevel: Double,
        extremePrice: Double,
        closeConfirms: Bool,
        htfBias: TradeDirection,
        runwayATR: Double,
        orderFlowAlignment: OrderFlowAlignment,
        summary: String
    ) -> ScalpTrapDefenseResult {
        // All 4 reclaim gates must pass to flip to Fade; otherwise strictly block chasing.
        let gate1CloseConfirms = closeConfirms
        let gate2HTFPermits = (htfBias == fadeDirection || htfBias == .neutral)
        let gate3ClearRunway = runwayATR.isFinite && runwayATR >= 0.60
        let gate4NonConflictingOF = (orderFlowAlignment != .conflicting)

        let passedCount = [gate1CloseConfirms, gate2HTFPermits, gate3ClearRunway, gate4NonConflictingOF]
            .filter { $0 }.count

        if passedCount == 4 {
            return ScalpTrapDefenseResult(
                action: .flipToFade,
                pattern: .singleBarWickSweep,
                trappedDirection: trappedDirection,
                fadeDirection: fadeDirection,
                sweptLevel: sweptLevel,
                extremePrice: extremePrice,
                reclaimGatesPassedCount: 4,
                reason: "\(summary) All 4 reclaim gates passed — authorized fade."
            )
        }

        return ScalpTrapDefenseResult(
            action: .blockChasing,
            pattern: .singleBarWickSweep,
            trappedDirection: trappedDirection,
            fadeDirection: .neutral,
            sweptLevel: sweptLevel,
            extremePrice: extremePrice,
            reclaimGatesPassedCount: passedCount,
            reason: "\(summary) Blocking breakout chase (\(passedCount)/4 fade gates)."
        )
    }
}
