import Foundation

// MARK: - Next-Candle Scalp Verdict Models

public enum ScalpActionVerdict: String, Codable, Sendable, Equatable, Hashable {
    case immediateBuy = "IMMEDIATE BUY"
    case immediateSell = "IMMEDIATE SELL"
    case waitForMarginBuy = "WAIT FOR MARGIN → BUY"
    case waitForMarginSell = "WAIT FOR MARGIN → SELL"
    case noTrade = "NO TRADE"

    public var direction: TradeDirection {
        switch self {
        case .immediateBuy, .waitForMarginBuy: return .long
        case .immediateSell, .waitForMarginSell: return .short
        case .noTrade: return .neutral
        }
    }

    public var isImmediate: Bool {
        self == .immediateBuy || self == .immediateSell
    }

    public var isWaitForMargin: Bool {
        self == .waitForMarginBuy || self == .waitForMarginSell
    }

    public var isActionable: Bool {
        self != .noTrade
    }
}

public struct ScalpSpotProtectiveLevels: Codable, Sendable, Equatable {
    public let entryPrice: Double
    public let stopLoss: Double
    public let takeProfit: Double
    public let riskRewardRatio: Double

    public init(entryPrice: Double, stopLoss: Double, takeProfit: Double, riskRewardRatio: Double) {
        self.entryPrice = entryPrice
        self.stopLoss = stopLoss
        self.takeProfit = takeProfit
        self.riskRewardRatio = riskRewardRatio
    }
}

/// Phase 1 self-contained input struct for `NextCandleScalpEngine`.
/// Accepts `formingCandle: Candle? = nil` directly so Phase 1 compiles and tests standalone
/// without depending on `SanitizedCandleSeries.formingCandle`.
public struct NextCandleScalpInput: Sendable, Equatable {
    public let asset: AssetDescriptor
    public let timeframe: Timeframe
    /// Strictly closed historical candles sorted ascending by open time.
    public let closedCandles: [Candle]
    /// Optional native forming candle for the active UTC bucket (used strictly for `preClosePrep` ARMED PREVIEW).
    public let formingCandle: Candle?
    /// Primary higher-timeframe closed candles (e.g., `5m` for `1m`, `15m` for `3m`/`5m`).
    public let htfTier1Candles: [Candle]
    /// Secondary higher-timeframe closed candles (e.g., `15m` for `1m`, `30m`/`1H` for `3m`/`5m`).
    public let htfTier2Candles: [Candle]
    public let htfTier1Timeframe: Timeframe?
    public let htfTier2Timeframe: Timeframe?
    public let serverNowEpochSeconds: TimeInterval
    public let didReceiveBarCloseEvent: Bool
    public let payoffMode: ScalpPayoffMode
    public let calendarEvents: [EconomicEvent]
    public let liveBidAskSpreadBps: Double?
    public let orderFlowSnapshot: OrderFlowSnapshot?
    /// Optional armed preview direction emitted during the prior bar's `preClosePrep` for `:00` reconciliation.
    public let armedPreviewDirection: TradeDirection?
    public let historicalResolvedCount: Int
    public let historicalWins: Int
    public let fixedExpiryPayoutRatio: Double

    public init(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        closedCandles: [Candle],
        formingCandle: Candle? = nil,
        htfTier1Candles: [Candle] = [],
        htfTier2Candles: [Candle] = [],
        htfTier1Timeframe: Timeframe? = nil,
        htfTier2Timeframe: Timeframe? = nil,
        serverNowEpochSeconds: TimeInterval,
        didReceiveBarCloseEvent: Bool = false,
        payoffMode: ScalpPayoffMode = .fixedExpiry,
        calendarEvents: [EconomicEvent] = [],
        liveBidAskSpreadBps: Double? = nil,
        orderFlowSnapshot: OrderFlowSnapshot? = nil,
        armedPreviewDirection: TradeDirection? = nil,
        historicalResolvedCount: Int = 0,
        historicalWins: Int = 0,
        fixedExpiryPayoutRatio: Double = 0.85
    ) {
        self.asset = asset
        self.timeframe = timeframe
        self.closedCandles = closedCandles
        self.formingCandle = formingCandle
        self.htfTier1Candles = htfTier1Candles
        self.htfTier2Candles = htfTier2Candles
        self.htfTier1Timeframe = htfTier1Timeframe
        self.htfTier2Timeframe = htfTier2Timeframe
        self.serverNowEpochSeconds = serverNowEpochSeconds
        self.didReceiveBarCloseEvent = didReceiveBarCloseEvent
        self.payoffMode = payoffMode
        self.calendarEvents = calendarEvents
        self.liveBidAskSpreadBps = liveBidAskSpreadBps
        self.orderFlowSnapshot = orderFlowSnapshot
        self.armedPreviewDirection = armedPreviewDirection
        self.historicalResolvedCount = historicalResolvedCount
        self.historicalWins = historicalWins
        self.fixedExpiryPayoutRatio = fixedExpiryPayoutRatio
    }
}

public struct NextCandleScalpVerdict: Codable, Sendable, Equatable, Identifiable {
    public var id: String {
        "\(symbol)_\(timeframe.rawValue)_\(Int(targetBarOpenEpochSeconds))_\(verdict.rawValue)"
    }
    public let symbol: String
    public let marketClass: MarketClass
    public let timeframe: Timeframe
    public let payoffMode: ScalpPayoffMode
    public let verdict: ScalpActionVerdict
    public let direction: TradeDirection
    public let confirmationStamp: ScalpConfirmationStamp
    public let isArmedPreview: Bool
    public let clock: CandleClockSnapshot
    public let targetBarOpenEpochSeconds: TimeInterval
    public let targetBarCloseEpochSeconds: TimeInterval
    public let referenceOpenPrice: Double
    public let immediateEntryPrice: Double?
    public let marginTargetPrice: Double?
    public let marginBandLow: Double?
    public let marginBandHigh: Double?
    public let invalidationPrice: Double?
    public let deltaFromOpenPrice: Double?
    public let convictionScore: Double
    public let pillarAgreementPercent: Double
    public let pWick: Double
    public let hitRate: ScalpHitRateSummary
    public let fixedExpiryBreakevenWinRate: Double
    public let spread: ScalpSpreadEstimate
    public let primaryReason: String
    public let vetoResult: ScalpRegimeVetoResult
    public let trapResult: ScalpTrapDefenseResult
    public let features: NextCandleFeatureSet?
    public let wickMargin: WickMarginAnalysis?
    public let spotProtectiveLevels: ScalpSpotProtectiveLevels?
    public let antiFlipGuard: ScalpAntiFlipGuard?

    public init(
        symbol: String,
        marketClass: MarketClass,
        timeframe: Timeframe,
        payoffMode: ScalpPayoffMode,
        verdict: ScalpActionVerdict,
        direction: TradeDirection,
        confirmationStamp: ScalpConfirmationStamp,
        isArmedPreview: Bool,
        clock: CandleClockSnapshot,
        targetBarOpenEpochSeconds: TimeInterval,
        targetBarCloseEpochSeconds: TimeInterval,
        referenceOpenPrice: Double,
        immediateEntryPrice: Double?,
        marginTargetPrice: Double?,
        marginBandLow: Double?,
        marginBandHigh: Double?,
        invalidationPrice: Double?,
        deltaFromOpenPrice: Double?,
        convictionScore: Double,
        pillarAgreementPercent: Double,
        pWick: Double,
        hitRate: ScalpHitRateSummary,
        fixedExpiryBreakevenWinRate: Double,
        spread: ScalpSpreadEstimate,
        primaryReason: String,
        vetoResult: ScalpRegimeVetoResult,
        trapResult: ScalpTrapDefenseResult,
        features: NextCandleFeatureSet?,
        wickMargin: WickMarginAnalysis?,
        spotProtectiveLevels: ScalpSpotProtectiveLevels?,
        antiFlipGuard: ScalpAntiFlipGuard?
    ) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.timeframe = timeframe
        self.payoffMode = payoffMode
        self.verdict = verdict
        self.direction = direction
        self.confirmationStamp = confirmationStamp
        self.isArmedPreview = isArmedPreview
        self.clock = clock
        self.targetBarOpenEpochSeconds = targetBarOpenEpochSeconds
        self.targetBarCloseEpochSeconds = targetBarCloseEpochSeconds
        self.referenceOpenPrice = referenceOpenPrice
        self.immediateEntryPrice = immediateEntryPrice
        self.marginTargetPrice = marginTargetPrice
        self.marginBandLow = marginBandLow
        self.marginBandHigh = marginBandHigh
        self.invalidationPrice = invalidationPrice
        self.deltaFromOpenPrice = deltaFromOpenPrice
        self.convictionScore = convictionScore
        self.pillarAgreementPercent = pillarAgreementPercent
        self.pWick = pWick
        self.hitRate = hitRate
        self.fixedExpiryBreakevenWinRate = fixedExpiryBreakevenWinRate
        self.spread = spread
        self.primaryReason = primaryReason
        self.vetoResult = vetoResult
        self.trapResult = trapResult
        self.features = features
        self.wickMargin = wickMargin
        self.spotProtectiveLevels = spotProtectiveLevels
        self.antiFlipGuard = antiFlipGuard
    }
}

// MARK: - NextCandleScalpEngine

/// Isolated, strictly causal Next-Candle Close Predictor & Safety-Margin Entry Engine
/// for the Dedicated Scalping Desk (`1m | 3m | 5m`).
/// Never alters Main `15m–1D` `ConfluenceScorer`, `TradeLevelCalculator`, or Main Journal.
public enum NextCandleScalpEngine {
    public static let immediateConvictionFloor: Double = 68.0
    public static let immediateAgreementFloor: Double = 65.0
    public static let immediatePWickCeiling: Double = 0.42
    public static let immediateRunwayFloorATR: Double = 0.60
    public static let immediateStretchZCeiling: Double = 1.0

    public static let marginConvictionFloor: Double = 58.0
    public static let marginPWickHardCap: Double = 0.75
    public static let marginRequiredATRCap: Double = 0.45

    public static func evaluate(_ input: NextCandleScalpInput) -> NextCandleScalpVerdict {
        let clock = CandleClockStateMachine.evaluate(
            timeframe: input.timeframe,
            serverNowEpochSeconds: input.serverNowEpochSeconds,
            didReceiveBarCloseEvent: input.didReceiveBarCloseEvent
        )
        let breakeven = ScalpPayoffMode.fixedExpiryBreakevenWinRate(payoutRatio: input.fixedExpiryPayoutRatio)
        let hitRate = ScalpHitRateSummary(
            resolvedCount: input.historicalResolvedCount,
            wins: input.historicalWins
        )

        // Strictly filter closedCandles so unclosed/future bars can NEVER leak into closed analysis
        let strictClosed = input.closedCandles.filter {
            $0.isClosed && $0.closeTimeEpochSeconds <= input.serverNowEpochSeconds
                && $0.open.isFinite && $0.high.isFinite && $0.low.isFinite && $0.close.isFinite
                && $0.open > 0 && $0.high > 0 && $0.low > 0 && $0.close > 0
                && $0.high >= max($0.open, $0.close) && $0.low <= min($0.open, $0.close)
        }

        // Only append native formingCandle during `preClosePrep` (ARMED PREVIEW for B_{t+1}),
        // and ONLY when it belongs to the exact active UTC bucket.
        var isArmedPreview = false
        var analysisCandles = strictClosed
        if clock.isArmedPreviewWindow,
           let forming = input.formingCandle,
           isValidFormingCandle(forming, for: clock) {
            isArmedPreview = true
            let previewBar = Candle(
                openTimeEpochSeconds: forming.openTimeEpochSeconds,
                closeTimeEpochSeconds: forming.closeTimeEpochSeconds,
                open: forming.open,
                high: forming.high,
                low: forming.low,
                close: forming.close,
                volume: input.asset.marketClass.isOTCVolumeUnavailable ? nil : forming.volume,
                isClosed: true
            )
            if analysisCandles.last?.openTimeEpochSeconds != previewBar.openTimeEpochSeconds {
                analysisCandles.append(previewBar)
            }
        }

        let refOpen = analysisCandles.last?.close ?? 0.0

        // 1. Hard Regime, Session, Friction & News Veto Gate
        let vetoResult = ScalpRegimeVetoEngine.evaluate(
            asset: input.asset,
            timeframe: input.timeframe,
            candles: analysisCandles,
            serverNowEpochSeconds: input.serverNowEpochSeconds,
            payoffMode: input.payoffMode,
            calendarEvents: input.calendarEvents,
            liveBidAskSpreadBps: input.liveBidAskSpreadBps,
            orderFlowSnapshot: input.orderFlowSnapshot
        )

        if vetoResult.isVetoed {
            let stamp = CandleClockStateMachine.reconcilePreview(
                armedDirection: input.armedPreviewDirection,
                confirmedDirection: .neutral,
                hasHardVeto: true
            )
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: isArmedPreview ? .lockedOut : stamp,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: .clear,
                features: nil,
                wickMargin: nil,
                reason: vetoResult.primaryReasonText ?? "Regime Veto"
            )
        }

        // 2. Clock Lockout / Settlement Hold Check
        if clock.phase == .lateBarLockout {
            let secs = Int(ceil(clock.remainingSeconds))
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: false,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: .clear,
                features: nil,
                wickMargin: nil,
                reason: "Entry Locked · Next bar in \(secs)s"
            )
        }
        if clock.phase == .settlementHold {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: false,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: .clear,
                features: nil,
                wickMargin: nil,
                reason: "Settling prior candle close…"
            )
        }

        // 3. Extract 4 Orthogonal Feature Clusters + 60-Bar Micro-Regime
        guard let features = NextCandleFeatureExtractor.extract(
            asset: input.asset,
            timeframe: input.timeframe,
            candles: analysisCandles,
            htfTier1Candles: input.htfTier1Candles,
            htfTier2Candles: input.htfTier2Candles,
            htfTier1Timeframe: input.htfTier1Timeframe,
            htfTier2Timeframe: input.htfTier2Timeframe,
            orderFlowSnapshot: input.orderFlowSnapshot,
            historicalResolvedCount: input.historicalResolvedCount,
            historicalWins: input.historicalWins
        ) else {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: .clear,
                features: nil,
                wickMargin: nil,
                reason: "Insufficient Closed History"
            )
        }

        // 4. Anti-Fakeout Trap Defense Filter
        let trapResult = ScalpTrapDefenseFilter.evaluate(
            timeframe: input.timeframe,
            candles: analysisCandles,
            atr7: features.atr7,
            htfBias: features.htfBias,
            runwayClearanceATRForFade: { dir in features.runwayClearanceATR(for: dir) },
            orderFlowAlignmentForFade: { dir in
                guard let snap = input.orderFlowSnapshot, input.asset.marketClass == .crypto else {
                    return .neutral
                }
                return OrderFlowAnalyzer.evaluate(
                    snapshot: snap,
                    marketClass: input.asset.marketClass,
                    isOrderFlowEnabled: true,
                    isLiveEvaluation: true,
                    candidateDirection: dir,
                    entryPrice: refOpen,
                    takeProfit1: nil,
                    nowEpochSeconds: input.serverNowEpochSeconds
                ).alignment
            }
        )

        var effectiveDirection = features.candidateDirection
        var effectiveConviction = features.convictionScore
        var effectiveAgreement = features.pillarAgreementPercent

        switch trapResult.action {
        case .clear:
            break
        case .blockChasing:
            if effectiveDirection == trapResult.trappedDirection || effectiveDirection == .neutral {
                return makeNoTradeVerdict(
                    input: input,
                    clock: clock,
                    isArmedPreview: isArmedPreview,
                    stamp: isArmedPreview ? .lockedOut : CandleClockStateMachine.reconcilePreview(
                        armedDirection: input.armedPreviewDirection,
                        confirmedDirection: .neutral,
                        hasHardVeto: true
                    ),
                    referenceOpenPrice: refOpen,
                    hitRate: hitRate,
                    breakeven: breakeven,
                    vetoResult: vetoResult,
                    trapResult: trapResult,
                    features: features,
                    wickMargin: nil,
                    reason: trapResult.reason ?? "Fakeout Trap Blocked"
                )
            }
        case .flipToFade:
            effectiveDirection = trapResult.fadeDirection
            effectiveConviction = max(effectiveConviction, 70.0)
            effectiveAgreement = max(effectiveAgreement, 70.0)
        }

        // Exhaustion Cap check (blocks direct chasing of exhausted moves)
        if features.isExhausted && effectiveDirection == features.exhaustedDirection {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: nil,
                reason: "Exhaustion Cap (Climax / Shrinking Streak)"
            )
        }

        guard effectiveDirection != .neutral else {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: nil,
                reason: "No Directional Edge"
            )
        }

        // 5. Decoupled Pullback Risk (P_wick) & Anti-Adverse-Selection Margin Analysis
        let wickMargin = WickMarginAnalyzer.analyze(
            direction: effectiveDirection,
            candles: analysisCandles,
            features: features,
            spread: vetoResult.spread,
            payoffMode: input.payoffMode,
            openReferencePrice: refOpen
        )

        // 6. 2D Classification Matrix
        if effectiveConviction < marginConvictionFloor {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: wickMargin,
                reason: String(format: "Low Conviction (%.0f < %.0f)", effectiveConviction, marginConvictionFloor)
            )
        }

        if wickMargin.pWick >= marginPWickHardCap {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: wickMargin,
                reason: String(format: "High Pullback Risk (P_wick %.0f%%)", wickMargin.pWick * 100.0)
            )
        }

        if wickMargin.requiredMarginExceedsCap || wickMargin.requiredMarginATR > marginRequiredATRCap {
            return makeNoTradeVerdict(
                input: input,
                clock: clock,
                isArmedPreview: isArmedPreview,
                stamp: .lockedOut,
                referenceOpenPrice: refOpen,
                hitRate: hitRate,
                breakeven: breakeven,
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: wickMargin,
                reason: String(format: "Margin Too Deep (%.2fx > 0.45x ATR)", wickMargin.requiredMarginATR)
            )
        }

        let runwayATR = features.runwayClearanceATR(for: effectiveDirection)
        let qualifiesImmediate = (clock.allowsImmediateEntry || isArmedPreview)
            && effectiveConviction >= immediateConvictionFloor
            && effectiveAgreement >= immediateAgreementFloor
            && (wickMargin.pWick < immediatePWickCeiling || wickMargin.priorBarSweptAndRejected)
            && runwayATR >= immediateRunwayFloorATR
            && abs(features.stretchZ) < immediateStretchZCeiling

        let confirmationStamp: ScalpConfirmationStamp = isArmedPreview
            ? .armedPreview
            : CandleClockStateMachine.reconcilePreview(
                armedDirection: input.armedPreviewDirection,
                confirmedDirection: effectiveDirection,
                hasHardVeto: false
            )

        if qualifiesImmediate {
            let action: ScalpActionVerdict = (effectiveDirection == .long) ? .immediateBuy : .immediateSell
            let spotLevels = computeSpotProtectiveLevels(
                payoffMode: input.payoffMode,
                direction: effectiveDirection,
                entryPrice: refOpen,
                invalidationPrice: wickMargin.invalidationPrice,
                atr7: features.atr7,
                runwayATR: runwayATR
            )
            return NextCandleScalpVerdict(
                symbol: input.asset.symbol,
                marketClass: input.asset.marketClass,
                timeframe: input.timeframe,
                payoffMode: input.payoffMode,
                verdict: action,
                direction: effectiveDirection,
                confirmationStamp: confirmationStamp,
                isArmedPreview: isArmedPreview,
                clock: clock,
                targetBarOpenEpochSeconds: clock.targetBarOpenEpochSeconds,
                targetBarCloseEpochSeconds: clock.targetBarCloseEpochSeconds,
                referenceOpenPrice: refOpen,
                immediateEntryPrice: refOpen,
                marginTargetPrice: nil,
                marginBandLow: nil,
                marginBandHigh: nil,
                invalidationPrice: wickMargin.invalidationPrice,
                deltaFromOpenPrice: 0.0,
                convictionScore: effectiveConviction,
                pillarAgreementPercent: effectiveAgreement,
                pWick: wickMargin.pWick,
                hitRate: hitRate,
                fixedExpiryBreakevenWinRate: breakeven,
                spread: vetoResult.spread,
                primaryReason: wickMargin.priorBarSweptAndRejected
                    ? "Prior bar swept & rejected · Clear runway"
                    : "High conviction · Low pullback risk",
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: wickMargin,
                spotProtectiveLevels: spotLevels,
                antiFlipGuard: nil
            )
        }

        // WAIT FOR MARGIN branch: requires behind-price magnet AND unconditional conditional win-rate confirmation
        let qualifiesMargin = (clock.allowsMarginEntry || isArmedPreview)
            && wickMargin.hasBehindPriceMagnet
            && wickMargin.conditionalWinRateConfirmsMargin
            && wickMargin.pWick < marginPWickHardCap

        if qualifiesMargin {
            let action: ScalpActionVerdict = (effectiveDirection == .long) ? .waitForMarginBuy : .waitForMarginSell
            let delta = wickMargin.marginTargetPrice - refOpen
            let guardState = ScalpAntiFlipGuard(
                symbol: input.asset.symbol,
                timeframe: input.timeframe,
                lockedDirection: effectiveDirection,
                barOpenEpochSeconds: clock.targetBarOpenEpochSeconds,
                barOpenPrice: refOpen,
                atr7: features.atr7,
                marginBandLow: wickMargin.marginBandLow,
                marginBandHigh: wickMargin.marginBandHigh,
                invalidationPrice: wickMargin.invalidationPrice
            )
            let spotLevels = computeSpotProtectiveLevels(
                payoffMode: input.payoffMode,
                direction: effectiveDirection,
                entryPrice: wickMargin.marginTargetPrice,
                invalidationPrice: wickMargin.invalidationPrice,
                atr7: features.atr7,
                runwayATR: runwayATR
            )
            return NextCandleScalpVerdict(
                symbol: input.asset.symbol,
                marketClass: input.asset.marketClass,
                timeframe: input.timeframe,
                payoffMode: input.payoffMode,
                verdict: action,
                direction: effectiveDirection,
                confirmationStamp: confirmationStamp,
                isArmedPreview: isArmedPreview,
                clock: clock,
                targetBarOpenEpochSeconds: clock.targetBarOpenEpochSeconds,
                targetBarCloseEpochSeconds: clock.targetBarCloseEpochSeconds,
                referenceOpenPrice: refOpen,
                immediateEntryPrice: nil,
                marginTargetPrice: wickMargin.marginTargetPrice,
                marginBandLow: wickMargin.marginBandLow,
                marginBandHigh: wickMargin.marginBandHigh,
                invalidationPrice: wickMargin.invalidationPrice,
                deltaFromOpenPrice: delta,
                convictionScore: effectiveConviction,
                pillarAgreementPercent: effectiveAgreement,
                pWick: wickMargin.pWick,
                hitRate: hitRate,
                fixedExpiryBreakevenWinRate: breakeven,
                spread: vetoResult.spread,
                primaryReason: clock.phase == .midBarPullbackOnly
                    ? "Mid-bar pullback only · Wait for margin rejection"
                    : "Elevated pullback risk · Wait for margin dip",
                vetoResult: vetoResult,
                trapResult: trapResult,
                features: features,
                wickMargin: wickMargin,
                spotProtectiveLevels: spotLevels,
                antiFlipGuard: guardState
            )
        }

        let noMarginReason: String
        if !wickMargin.conditionalWinRateConfirmsMargin {
            noMarginReason = "Adverse Selection (Dip Fails Edge)"
        } else if !wickMargin.hasBehindPriceMagnet {
            noMarginReason = "No Behind-Price Magnet"
        } else {
            noMarginReason = "Runway / Stretch Filter"
        }

        return makeNoTradeVerdict(
            input: input,
            clock: clock,
            isArmedPreview: isArmedPreview,
            stamp: .lockedOut,
            referenceOpenPrice: refOpen,
            hitRate: hitRate,
            breakeven: breakeven,
            vetoResult: vetoResult,
            trapResult: trapResult,
            features: features,
            wickMargin: wickMargin,
            reason: noMarginReason
        )
    }

    // MARK: - Helpers

    private static func isValidFormingCandle(_ bar: Candle, for clock: CandleClockSnapshot) -> Bool {
        guard bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite,
              bar.open > 0, bar.high > 0, bar.low > 0, bar.close > 0,
              bar.high >= max(bar.open, bar.close),
              bar.low <= min(bar.open, bar.close)
        else { return false }
        return abs(bar.openTimeEpochSeconds - clock.barOpenEpochSeconds) <= 1.0 &&
               abs(bar.closeTimeEpochSeconds - clock.barCloseEpochSeconds) <= 1.0
    }

    private static func computeSpotProtectiveLevels(
        payoffMode: ScalpPayoffMode,
        direction: TradeDirection,
        entryPrice: Double,
        invalidationPrice: Double,
        atr7: Double,
        runwayATR: Double
    ) -> ScalpSpotProtectiveLevels? {
        guard payoffMode == .spotCFD, entryPrice > 0, atr7 > 0, direction != .neutral else {
            return nil
        }
        let targetDist = max(atr7 * 0.75, min(atr7 * 1.25, max(runwayATR, 0.75) * atr7 * 0.90))
        let sl: Double
        let tp: Double
        switch direction {
        case .long:
            sl = min(invalidationPrice, entryPrice - atr7 * 0.55)
            tp = entryPrice + targetDist
        case .short:
            sl = max(invalidationPrice, entryPrice + atr7 * 0.55)
            tp = max(Double.leastNormalMagnitude, entryPrice - targetDist)
        case .neutral:
            return nil
        }
        let risk = max(abs(entryPrice - sl), Double.leastNormalMagnitude)
        let reward = abs(tp - entryPrice)
        let rr = reward / risk
        return ScalpSpotProtectiveLevels(
            entryPrice: entryPrice,
            stopLoss: sl,
            takeProfit: tp,
            riskRewardRatio: rr.isFinite ? rr : 0.0
        )
    }

    private static func makeNoTradeVerdict(
        input: NextCandleScalpInput,
        clock: CandleClockSnapshot,
        isArmedPreview: Bool,
        stamp: ScalpConfirmationStamp,
        referenceOpenPrice: Double,
        hitRate: ScalpHitRateSummary,
        breakeven: Double,
        vetoResult: ScalpRegimeVetoResult,
        trapResult: ScalpTrapDefenseResult,
        features: NextCandleFeatureSet?,
        wickMargin: WickMarginAnalysis?,
        reason: String
    ) -> NextCandleScalpVerdict {
        NextCandleScalpVerdict(
            symbol: input.asset.symbol,
            marketClass: input.asset.marketClass,
            timeframe: input.timeframe,
            payoffMode: input.payoffMode,
            verdict: .noTrade,
            direction: .neutral,
            confirmationStamp: stamp,
            isArmedPreview: isArmedPreview,
            clock: clock,
            targetBarOpenEpochSeconds: clock.targetBarOpenEpochSeconds,
            targetBarCloseEpochSeconds: clock.targetBarCloseEpochSeconds,
            referenceOpenPrice: referenceOpenPrice,
            immediateEntryPrice: nil,
            marginTargetPrice: nil,
            marginBandLow: nil,
            marginBandHigh: nil,
            invalidationPrice: wickMargin?.invalidationPrice,
            deltaFromOpenPrice: nil,
            convictionScore: features?.convictionScore ?? 0.0,
            pillarAgreementPercent: features?.pillarAgreementPercent ?? 0.0,
            pWick: wickMargin?.pWick ?? 0.0,
            hitRate: hitRate,
            fixedExpiryBreakevenWinRate: breakeven,
            spread: vetoResult.spread,
            primaryReason: reason,
            vetoResult: vetoResult,
            trapResult: trapResult,
            features: features,
            wickMargin: wickMargin,
            spotProtectiveLevels: nil,
            antiFlipGuard: nil
        )
    }
}
