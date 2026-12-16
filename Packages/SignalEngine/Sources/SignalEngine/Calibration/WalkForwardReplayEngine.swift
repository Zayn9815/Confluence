import Foundation

public struct WalkForwardReplayReport: Codable, Sendable, Equatable {
    public let symbol: String
    public let timeframe: Timeframe
    public let barsEvaluated: Int
    public let strongSignalsEmitted: Int
    public let trapsDetected: Int
    public let strategyNetReturnPercent: Double
    public let buyAndHoldReturnPercent: Double
    public let maxDrawdownPercent: Double
    public let calibration: CalibrationSummary
    public let roundTripCostBps: Double

    public init(
        symbol: String,
        timeframe: Timeframe,
        barsEvaluated: Int,
        strongSignalsEmitted: Int,
        trapsDetected: Int,
        strategyNetReturnPercent: Double,
        buyAndHoldReturnPercent: Double,
        maxDrawdownPercent: Double,
        calibration: CalibrationSummary,
        roundTripCostBps: Double
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.barsEvaluated = barsEvaluated
        self.strongSignalsEmitted = strongSignalsEmitted
        self.trapsDetected = trapsDetected
        self.strategyNetReturnPercent = strategyNetReturnPercent
        self.buyAndHoldReturnPercent = buyAndHoldReturnPercent
        self.maxDrawdownPercent = maxDrawdownPercent
        self.calibration = calibration
        self.roundTripCostBps = roundTripCostBps
    }
}

public enum WalkForwardReplayEngine {
    private enum PositionPhase: Sendable {
        case pending
        case open
        case trackingTP2
    }

    private struct ActivePosition: Sendable {
        let signal: TradeSignal
        let levels: TradeLevels
        let orderedLow: Double
        let orderedHigh: Double
        let hasDistinctTP2: Bool
        let plannedRiskPct: Double
        let fillWindowBars: Int
        let maxLookforwardBars: Int
        let canonicalKey: String
        let trapKey: String?
        var phase: PositionPhase
        var barsWithoutFill: Int
        var barsHeld: Int
        var runnerBarsElapsed: Int
        var fillAnchorPrice: Double
        var fillSlippageR: Double?
        var filledAt: TimeInterval?
        var tp1HitAt: TimeInterval?
        var realizedLeg1R: Double
        var entryEquity: Double
    }

    private struct TrackedReplayTrap: Sendable {
        let key: String
        let trap: BehavioralTrap
        let atrReference: Double
        let startBarIndex: Int
    }

    /// Strictly causal bar-by-bar event-driven walk-forward simulator.
    /// - Pre-sanitizes entry & HTF candles via `CandleHygieneEngine.sanitize(...)` (stripping synthetic OTC volume and malformed/duplicate bars).
    /// - Enforces non-overlapping position concurrency (`maxConcurrentPositionsPerSymbol = 1` default) with explicit `pending -> open -> trackingTP2 -> closed` lifecycle.
    /// - Queries `SessionCalendar.sessionStatus(asset:at:)` at every bar close instead of hardcoding `isMarketClosed = false`.
    /// - Realizes equity & drawdown strictly on exit bars (and leg-1 TP1 locked-floor bars when TP2 is split), anchored additively to fill-time `entryEquity` with a hard `equity = max(0.0, equity)` bankruptcy floor.
    /// - Uses rolling 300-bar slices to eliminate `O(N^2)` prefix copying and computes causal `trapAccuracy` via `TrapEvaluationHelper`.
    public static func run(
        asset: AssetDescriptor,
        entryCandles: [Candle],
        htfCandles: [Candle] = [],
        timeframe: Timeframe,
        htfTimeframe: Timeframe = .h4,
        config: EngineConfig = EngineConfig(),
        warmupBars: Int = 45,
        roundTripCostBps: Double? = nil,
        maxConcurrentPositionsPerSymbol: Int = 1
    ) -> WalkForwardReplayReport {
        let costBps = roundTripCostBps ?? asset.marketClass.defaultRoundTripCostBps
        let effectiveMaxConcurrent = max(1, maxConcurrentPositionsPerSymbol)

        let replayServerNow: TimeInterval = entryCandles
            .filter { bar in
                bar.isClosed
                    && bar.openTimeEpochSeconds.isFinite
                    && bar.closeTimeEpochSeconds.isFinite
                    && bar.closeTimeEpochSeconds > bar.openTimeEpochSeconds
                    && bar.open.isFinite && bar.high.isFinite && bar.low.isFinite && bar.close.isFinite
                    && bar.open > 0 && bar.high > 0 && bar.low > 0 && bar.close > 0
                    && bar.high >= max(bar.open, bar.close)
                    && bar.low <= min(bar.open, bar.close)
            }
            .map(\.closeTimeEpochSeconds)
            .max() ?? 0.0

        let sanitizedEntry = CandleHygieneEngine.sanitize(
            rawCandles: entryCandles,
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            providerName: "WalkForwardFixture",
            serverNowEpochSeconds: replayServerNow,
            clockSkewSeconds: 0.0,
            enforceMinimumBars: false,
            asset: asset
        )
        let sorted = sanitizedEntry.candles

        let sanitizedHTF: [Candle] = htfCandles.isEmpty
            ? []
            : CandleHygieneEngine.sanitize(
                rawCandles: htfCandles,
                symbol: asset.symbol,
                marketClass: asset.marketClass,
                timeframe: htfTimeframe,
                providerName: "WalkForwardFixture",
                serverNowEpochSeconds: replayServerNow,
                clockSkewSeconds: 0.0,
                enforceMinimumBars: false,
                asset: asset
            ).candles

        guard sorted.count > warmupBars + 5, let finalBar = sorted.last else {
            return WalkForwardReplayReport(
                symbol: asset.symbol,
                timeframe: timeframe,
                barsEvaluated: 0,
                strongSignalsEmitted: 0,
                trapsDetected: 0,
                strategyNetReturnPercent: 0,
                buyAndHoldReturnPercent: 0,
                maxDrawdownPercent: 0,
                calibration: PassiveOutcomeEvaluator.summarize(records: []),
                roundTripCostBps: costBps
            )
        }

        let startPrice = sorted[warmupBars].close
        let endPrice = finalBar.close
        let buyAndHoldPct = startPrice > 0 ? ((endPrice - startPrice) / startPrice) * 100.0 : 0.0

        var outcomes: [SignalOutcomeRecord] = []
        var activePositions: [ActivePosition] = []
        var recentHistory: [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] = []
        var seenTrapKeys = Set<String>()
        var pendingTraps: [TrackedReplayTrap] = []
        var trapRespectedCount = 0
        var trapInvalidatedCount = 0

        var equity = 100.0
        var peakEquity = 100.0
        var maxDrawdown = 0.0
        var strongCount = 0
        var trapCount = 0
        var htfCursor = 0

        func realizeEquity(deltaR: Double, baseEquity: Double) {
            guard deltaR.isFinite, baseEquity.isFinite, baseEquity > 0.0, equity > 0.0 else { return }
            // Fixed 1% risk per trade (1R = 1% of fill-time entryEquity) with hard bankruptcy floor at 0.0.
            // Scaling split-leg realizations additively off `pos.entryEquity` ensures split-bar TP1 -> TP2
            // matches same-bar TP2 compounding exactly without compounding leg 2 on leg-1's modified equity.
            let nextEquity = max(0.0, equity + baseEquity * (deltaR / 100.0))
            equity = nextEquity.isFinite ? nextEquity : 0.0
            peakEquity = max(peakEquity, equity)
            if peakEquity > 0.0 {
                let dd = ((peakEquity - equity) / peakEquity) * 100.0
                if dd.isFinite {
                    maxDrawdown = max(maxDrawdown, min(100.0, max(0.0, dd)))
                }
            }
        }

        func makeOutcome(
            for pos: ActivePosition,
            status: SignalOutcomeStatus,
            lifecycle: SignalLifecycleStatus,
            rMultiple: Double,
            resolvedAt: TimeInterval?
        ) -> SignalOutcomeRecord {
            let sig = pos.signal
            let prob = min(0.99, max(0.01, sig.confidencePercent / 100.0))
            return SignalOutcomeRecord(
                signalId: sig.id,
                symbol: sig.symbol,
                marketClass: sig.marketClass,
                category: sig.category,
                direction: sig.direction,
                predictedProbability: prob,
                status: status,
                netReturnPercent: rMultiple * pos.plannedRiskPct,
                rMultiple: rMultiple,
                strategyIds: sig.alignedStrategies.map(\.id),
                hadMacroCatalyst: sig.postNewsCatalystBadge != nil,
                resolvedAtEpochSeconds: resolvedAt,
                regime: sig.regime,
                killzone: sig.killzone,
                timeframe: sig.timeframe,
                dataProvider: sig.dataProvider,
                riskRewardRatio: pos.levels.riskRewardRatio,
                entryBarCloseEpochSeconds: sig.barCloseEpochSeconds,
                lifecycleStatus: lifecycle,
                filledAtEpochSeconds: pos.filledAt,
                fillWindowBars: pos.fillWindowBars,
                isLegacyImmediateFill: false,
                origin: sig.origin,
                activeStrategyProfileKey: sig.activeStrategyProfileKey,
                enabledStrategyIDsCSV: sig.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ","),
                orderFlowStatus: sig.orderFlowStatus,
                canonicalKey: pos.canonicalKey,
                fillSlippageR: pos.fillSlippageR,
                trapKey: pos.trapKey
            )
        }

        let maxLookforwardBars = 48

        for t in warmupBars..<sorted.count {
            let bar = sorted[t]
            let nowEpoch = bar.closeTimeEpochSeconds

            // 1. Advance active positions emitted on strictly earlier bars (< t) on newly closed `bar`
            if !activePositions.isEmpty {
                var nextPositions: [ActivePosition] = []
                nextPositions.reserveCapacity(activePositions.count)

                for var pos in activePositions {
                    let dir = pos.signal.direction
                    let lv = pos.levels

                    switch pos.phase {
                    case .pending:
                        let decision = EntryFillPolicy.evaluateBar(
                            bar: bar,
                            direction: dir,
                            entryZoneLow: pos.orderedLow,
                            entryZoneHigh: pos.orderedHigh,
                            entryPrice: lv.entryMid,
                            stopLoss: lv.stopLoss
                        )
                        switch decision {
                        case .invalidatedPreEntry:
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .invalidated,
                                lifecycle: .invalidated,
                                rMultiple: 0.0,
                                resolvedAt: nowEpoch
                            ))

                        case .fill(let fillP, let slippageR):
                            pos.phase = .open
                            pos.fillAnchorPrice = fillP
                            pos.fillSlippageR = slippageR
                            pos.filledAt = nowEpoch
                            pos.barsHeld = 1
                            pos.entryEquity = equity

                            // Conservative Fill-Bar Rule: check SL ONLY on the fill bar (TP begins next bar)
                            let slHitOnFill = (dir == .long) ? (bar.low <= lv.stopLoss) : (bar.high >= lv.stopLoss)
                            if slHitOnFill {
                                let finalR = EntryFillPolicy.finalizedLossNetR(
                                    fillAnchor: fillP,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps
                                )
                                realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .hitSL,
                                    lifecycle: .resolved,
                                    rMultiple: finalR,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                nextPositions.append(pos)
                            }

                        case .pending:
                            let reachedTP1BeforeFill = (dir == .long) ? (bar.high >= lv.tp1) : (bar.low <= lv.tp1)
                            if reachedTP1BeforeFill {
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .invalidated,
                                    lifecycle: .invalidated,
                                    rMultiple: 0.0,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                pos.barsWithoutFill += 1
                                if pos.barsWithoutFill >= pos.fillWindowBars {
                                    outcomes.append(makeOutcome(
                                        for: pos,
                                        status: .notFilled,
                                        lifecycle: .notFilled,
                                        rMultiple: 0.0,
                                        resolvedAt: nowEpoch
                                    ))
                                } else {
                                    nextPositions.append(pos)
                                }
                            }
                        }

                    case .open:
                        pos.barsHeld += 1
                        let slHit = (dir == .long) ? (bar.low <= lv.stopLoss) : (bar.high >= lv.stopLoss)
                        let tp2Hit = pos.hasDistinctTP2 && ((dir == .long) ? (bar.high >= lv.tp2) : (bar.low <= lv.tp2))
                        let tp1Hit = (dir == .long) ? (bar.high >= lv.tp1) : (bar.low <= lv.tp1)

                        // Pessimistic same-bar SL-first resolution
                        if slHit {
                            let finalR = EntryFillPolicy.finalizedLossNetR(
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps
                            )
                            realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitSL,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp2Hit {
                            let finalR = EntryFillPolicy.finalizedTP2NetR(
                                tp1: lv.tp1,
                                tp2: lv.tp2,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP2,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp1Hit {
                            if !pos.hasDistinctTP2 {
                                let finalR = EntryFillPolicy.finalizedTP1NetR(
                                    tp1: lv.tp1,
                                    fillAnchor: pos.fillAnchorPrice,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps,
                                    hasDistinctTP2: false
                                )
                                realizeEquity(deltaR: finalR, baseEquity: pos.entryEquity)
                                outcomes.append(makeOutcome(
                                    for: pos,
                                    status: .hitTP1,
                                    lifecycle: .resolved,
                                    rMultiple: finalR,
                                    resolvedAt: nowEpoch
                                ))
                            } else {
                                // Realize the guaranteed locked TP1+BE floor (`0.50 * leg1NetR - 0.50 * costR`)
                                // off fill-time `entryEquity` so TP1 -> BE produces zero phantom drawdown
                                // and TP1 -> TP2 realizes the exact remaining leg-2 upside cleanly.
                                let leg1LockedFloorR = EntryFillPolicy.finalizedTP1NetR(
                                    tp1: lv.tp1,
                                    fillAnchor: pos.fillAnchorPrice,
                                    entryPrice: lv.entryMid,
                                    stopLoss: lv.stopLoss,
                                    direction: dir,
                                    roundTripCostBps: costBps,
                                    hasDistinctTP2: true
                                )
                                realizeEquity(deltaR: leg1LockedFloorR, baseEquity: pos.entryEquity)
                                pos.phase = .trackingTP2
                                pos.tp1HitAt = nowEpoch
                                pos.runnerBarsElapsed = 0
                                pos.realizedLeg1R = leg1LockedFloorR
                                nextPositions.append(pos)
                            }
                        } else if pos.barsHeld >= pos.maxLookforwardBars {
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .expired,
                                lifecycle: .resolved,
                                rMultiple: 0.0,
                                resolvedAt: nowEpoch
                            ))
                        } else {
                            nextPositions.append(pos)
                        }

                    case .trackingTP2:
                        pos.barsHeld += 1
                        pos.runnerBarsElapsed += 1
                        let beHit: Bool = (dir == .long)
                            ? (bar.low <= max(pos.fillAnchorPrice, lv.stopLoss))
                            : (bar.high >= min(pos.fillAnchorPrice, lv.stopLoss))
                        let tp2Hit = pos.hasDistinctTP2 && ((dir == .long) ? (bar.high >= lv.tp2) : (bar.low <= lv.tp2))
                        let runnerExpired = pos.runnerBarsElapsed >= (2 * pos.fillWindowBars) || pos.barsHeld >= pos.maxLookforwardBars

                        // Conservative same-bar BE + TP2 -> lock TP1 win
                        if beHit {
                            let finalR = EntryFillPolicy.finalizedTP1NetR(
                                tp1: lv.tp1,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP1,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if tp2Hit {
                            let finalR = EntryFillPolicy.finalizedTP2NetR(
                                tp1: lv.tp1,
                                tp2: lv.tp2,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP2,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else if runnerExpired {
                            let finalR = EntryFillPolicy.finalizedTP1NetR(
                                tp1: lv.tp1,
                                fillAnchor: pos.fillAnchorPrice,
                                entryPrice: lv.entryMid,
                                stopLoss: lv.stopLoss,
                                direction: dir,
                                roundTripCostBps: costBps,
                                hasDistinctTP2: true
                            )
                            realizeEquity(deltaR: finalR - pos.realizedLeg1R, baseEquity: pos.entryEquity)
                            outcomes.append(makeOutcome(
                                for: pos,
                                status: .hitTP1,
                                lifecycle: .resolved,
                                rMultiple: finalR,
                                resolvedAt: nowEpoch
                            ))
                        } else {
                            nextPositions.append(pos)
                        }
                    }
                }
                activePositions = nextPositions
            }

            // 2. Causally advance tracked traps on newly closed `bar` via TrapEvaluationHelper
            if !pendingTraps.isEmpty {
                var remainingTraps: [TrackedReplayTrap] = []
                remainingTraps.reserveCapacity(pendingTraps.count)
                for tracked in pendingTraps {
                    guard t > tracked.startBarIndex else {
                        remainingTraps.append(tracked)
                        continue
                    }
                    let forwardEnd = min(t, tracked.startBarIndex + 24)
                    let forwardSlice = Array(sorted[(tracked.startBarIndex + 1)...forwardEnd])
                    let trapOutcome = TrapEvaluationHelper.evaluateTrapRespect(
                        trap: tracked.trap,
                        subsequentClosedCandles: forwardSlice,
                        atrReference: tracked.atrReference
                    )
                    switch trapOutcome {
                    case .respected:
                        trapRespectedCount += 1
                    case .invalidated:
                        trapInvalidatedCount += 1
                    case .pending:
                        if (t - tracked.startBarIndex) < 24 {
                            remainingTraps.append(tracked)
                        }
                    }
                }
                pendingTraps = remainingTraps
            }

            // 3. Emit new signals strictly on bars `warmupBars..<(sorted.count - 1)`
            guard t < sorted.count - 1 else { continue }

            while htfCursor < sanitizedHTF.count && sanitizedHTF[htfCursor].closeTimeEpochSeconds <= nowEpoch {
                htfCursor += 1
            }

            let entrySlice = Array(sorted[max(0, t - 299)...t])
            let htfSlice: [Candle] = htfCursor > 0
                ? Array(sanitizedHTF[max(0, htfCursor - 300)..<htfCursor])
                : []
            let sessionStatus = SessionCalendar.sessionStatus(asset: asset, at: nowEpoch)

            let eval = SignalEngine.evaluateSanitizedWithReplayContext(
                asset: asset,
                entryCandles: entrySlice,
                htfCandles: htfSlice,
                timeframe: timeframe,
                htfTimeframe: htfTimeframe,
                positioning: nil,
                calendarEvents: [],
                config: config,
                dataProvider: "WalkForwardFixture",
                isMarketClosed: !sessionStatus.isOpen,
                marketClosedReason: sessionStatus.closedReason,
                nowEpochSeconds: nowEpoch,
                orderFlowSnapshot: nil,
                isLiveEvaluation: false
            )

            // Register newly detected actionable traps for causal TrapEvaluationHelper accuracy tracking
            for trap in eval.activeTraps {
                let key = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
                if seenTrapKeys.insert(key).inserted {
                    pendingTraps.append(TrackedReplayTrap(
                        key: key,
                        trap: trap,
                        atrReference: eval.atr14,
                        startBarIndex: t
                    ))
                }
            }

            if eval.signal?.category == .trapAlert {
                trapCount += 1
            }

            // Respect maxConcurrentPositionsPerSymbol (default 1 = strictly non-overlapping) and bankruptcy guard
            guard activePositions.count < effectiveMaxConcurrent, equity > 0.0 else { continue }
            guard let signal = eval.signal,
                  signal.category == .strongSignal,
                  let lv = signal.levels,
                  signal.direction == .long || signal.direction == .short
            else { continue }

            if ConfluenceScorer.shouldSuppressDuplicate(
                fingerprint: signal.fingerprint,
                symbol: signal.symbol,
                direction: signal.direction,
                nowEpochSeconds: nowEpoch,
                recentHistory: recentHistory,
                cooldownSeconds: config.signalCooldownSeconds
            ) {
                continue
            }

            strongCount += 1
            recentHistory.append((signal.fingerprint, signal.symbol, signal.direction, nowEpoch))

            let tol = max(abs(lv.entryMid) * 1e-9, Double.leastNormalMagnitude)
            let hasDistinctTP2: Bool = lv.isTP2Enabled && (
                (signal.direction == .long && lv.tp2 > lv.tp1 + tol) ||
                (signal.direction == .short && lv.tp2 < lv.tp1 - tol)
            )
            let plannedRiskPct = EntryFillPolicy.plannedRiskPercent(entryPrice: lv.entryMid, stopLoss: lv.stopLoss)
            let fillWindow = PassiveOutcomeEvaluator.defaultFillWindowBars(for: signal.timeframe)
            let canonical = CanonicalSignalKey.make(for: signal)
            let resolvedTrapKey: String? = {
                guard let td = signal.trapDirection,
                      let matching = signal.overlays.traps.last(where: { $0.direction == td && $0.isActionable })
                else { return nil }
                return "\(matching.symbol)|\(signal.timeframe.rawValue)|\(matching.direction.rawValue)|\(Int(matching.triggerEpochSeconds))"
            }()

            activePositions.append(ActivePosition(
                signal: signal,
                levels: lv,
                orderedLow: min(lv.entryLow, lv.entryHigh),
                orderedHigh: max(lv.entryLow, lv.entryHigh),
                hasDistinctTP2: hasDistinctTP2,
                plannedRiskPct: plannedRiskPct,
                fillWindowBars: fillWindow,
                maxLookforwardBars: maxLookforwardBars,
                canonicalKey: canonical,
                trapKey: resolvedTrapKey,
                phase: .pending,
                barsWithoutFill: 0,
                barsHeld: 0,
                runnerBarsElapsed: 0,
                fillAnchorPrice: lv.entryMid,
                fillSlippageR: nil,
                filledAt: nil,
                tp1HitAt: nil,
                realizedLeg1R: 0.0,
                entryEquity: equity
            ))
        }

        // Record any positions still open at the end of the replay window
        for pos in activePositions {
            switch pos.phase {
            case .pending:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .pending,
                    lifecycle: .pending,
                    rMultiple: 0.0,
                    resolvedAt: nil
                ))
            case .open:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .open,
                    lifecycle: .open,
                    rMultiple: 0.0,
                    resolvedAt: nil
                ))
            case .trackingTP2:
                outcomes.append(makeOutcome(
                    for: pos,
                    status: .hitTP1,
                    lifecycle: .resolved,
                    rMultiple: pos.realizedLeg1R,
                    resolvedAt: pos.tp1HitAt
                ))
            }
        }

        let trapStats: TrapAccuracyStats? = (trapRespectedCount + trapInvalidatedCount) > 0
            ? TrapAccuracyStats(respectedCount: trapRespectedCount, invalidatedCount: trapInvalidatedCount)
            : nil
        let summary = PassiveOutcomeEvaluator.summarize(records: outcomes, trapStats: trapStats)

        return WalkForwardReplayReport(
            symbol: asset.symbol,
            timeframe: timeframe,
            barsEvaluated: sorted.count - warmupBars - 1,
            strongSignalsEmitted: strongCount,
            trapsDetected: trapCount,
            strategyNetReturnPercent: equity - 100.0,
            buyAndHoldReturnPercent: buyAndHoldPct,
            maxDrawdownPercent: maxDrawdown,
            calibration: summary,
            roundTripCostBps: costBps
        )
    }
}
