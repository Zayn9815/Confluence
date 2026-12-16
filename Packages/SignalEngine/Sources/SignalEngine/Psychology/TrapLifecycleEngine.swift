import Foundation

public enum TrapLifecycleEngine {
    /// Default 120-hour (5-day) historical macro window for post-news whipsaw trap lifecycle evaluation,
    /// decoupled from the short 2h/4h directional catalyst TTL so active Friday whipsaw traps survive
    /// full weekends and 3-day holiday weekends while preserving strict prefix invariance.
    public static let defaultTrapMacroHistoryWindowSeconds: TimeInterval = 120.0 * 3_600.0

    /// Closed-bar lifetime per bar duration so TradFi weekend closures and daily (`1D`) bars
    /// never suffer premature wall-clock expiry.
    public static func maxLifetimeBars(forBarDurationSeconds duration: TimeInterval) -> Int {
        guard duration.isFinite, duration > 0 else { return 16 }
        if duration <= 900.0 { return 24 }       // 15m
        if duration <= 1_800.0 { return 20 }     // 30m
        if duration <= 3_600.0 { return 16 }     // 1H
        if duration <= 14_400.0 { return 12 }    // 4H
        return 10                                // 1D+
    }

    /// Computes a clean volatility-scaled Osler psychological round-number step (`>= 0.75 * atr`),
    /// preventing high-ATR daily bars from matching trivial round numbers while preserving well-scaled steps.
    public static func effectiveOslerStep(baseStep: Double, atr: Double) -> Double {
        guard baseStep.isFinite, baseStep > 0 else { return 0.0 }
        let minStep = atr * 0.75
        guard minStep.isFinite, minStep > baseStep else { return baseStep }
        let exponent = floor(log10(minStep))
        let magnitude = pow(10.0, exponent)
        for mult in [1.0, 2.0, 5.0, 10.0] {
            let candidate = mult * magnitude
            if candidate.isFinite && candidate >= minStep - 1e-12 {
                return max(baseStep, candidate)
            }
        }
        return max(baseStep, 10.0 * magnitude)
    }

    /// Builds causal macro impulses over a 120h (5-day) history window (decoupled from the 2h/4h catalyst TTL)
    /// filtered to the asset's exposed macro currencies.
    public static func buildTrapMacroImpulses(
        events: [EconomicEvent],
        exposedCurrencies: Set<String>,
        upToEpochSeconds: TimeInterval,
        historyWindowSeconds: TimeInterval = defaultTrapMacroHistoryWindowSeconds,
        whipsawWindowMinutes: Int = 5
    ) -> [MacroClusterImpulse] {
        guard upToEpochSeconds.isFinite, historyWindowSeconds.isFinite, historyWindowSeconds > 0 else { return [] }
        let upperExposed = Set(exposedCurrencies.map { $0.uppercased() })
        guard !upperExposed.isEmpty else { return [] }
        let eligible = events.filter { ev in
            upperExposed.contains(ev.currency.uppercased()) &&
            ev.isPublished &&
            ev.scheduledEpochSeconds.isFinite &&
            ev.scheduledEpochSeconds < upToEpochSeconds &&
            (upToEpochSeconds - ev.scheduledEpochSeconds) <= historyWindowSeconds
        }
        return MacroSurpriseEngine.buildClusters(
            events: eligible,
            nowEpochSeconds: upToEpochSeconds,
            whipsawWindowMinutes: whipsawWindowMinutes,
            ttlOverrideSeconds: historyWindowSeconds
        )
    }

    /// Strictly causal 4-stage Behavioral Trap state machine (`trigger` -> `active` -> `returned` -> `invalid`),
    /// inspired by BigTradeTrap's close-only invalidation + Osler Stop-Clustering + Barber-Odean Attention FOMO +
    /// Kahneman-Tversky Disposition Effect breakeven walls.
    public static func evaluate(
        symbol: String,
        roundNumberStep: Double,
        candles: [Candle],
        ict: ICTAnalysis,
        recentNewsImpulses: [MacroClusterImpulse] = [],
        upTo endIndex: Int? = nil,
        lifetimeHours: Double = 48.0,
        enabled: Set<StrategyID> = StrategyID.allSet,
        exposedMacroCurrencies: Set<String>? = nil,
        macroHistoryWindowSeconds: TimeInterval = defaultTrapMacroHistoryWindowSeconds
    ) -> [BehavioralTrap] {
        // Hard gate: zero computation when every trap toggle is off; each detector below is gated individually.
        let detectNews = enabled.contains(.trapNewsWhipsaw)
        let detectOsler = enabled.contains(.trapOslerRoundNumber)
        let detectSwing = enabled.contains(.trapLiquiditySwingSweep)
        let detectFomo = enabled.contains(.trapAttentionFomo)
        guard detectNews || detectOsler || detectSwing || detectFomo else { return [] }
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        guard lastIdx >= 15 else { return [] }

        let resolvedExposedCurrencies = resolveExposedCurrencies(
            symbol: symbol,
            explicit: exposedMacroCurrencies
        )
        let safeMacroWindow = (macroHistoryWindowSeconds.isFinite && macroHistoryWindowSeconds > 0)
            ? macroHistoryWindowSeconds
            : defaultTrapMacroHistoryWindowSeconds
        // Filter macro impulses strictly by exposed currencies (prefix-invariant: no dependence on candles[lastIdx]).
        let scopedImpulses = recentNewsImpulses.filter { imp in
            imp.clusterEpochSeconds.isFinite &&
            resolvedExposedCurrencies.contains(imp.currency.uppercased())
        }

        let atrSeries = TrendMomentumDetector.computeATR(candles: Array(candles[0...lastIdx]), period: 14)
        let ema20Series = TrendMomentumDetector.computeEMA(values: candles[0...lastIdx].map(\.close), period: 20)
        let safeLifetimeHours = (lifetimeHours.isFinite && lifetimeHours > 0) ? lifetimeHours : 48.0
        let useDefaultScaledLifetime = (lifetimeHours == 48.0)

        var traps: [BehavioralTrap] = []
        var trapMaxBars: [Int] = []

        func appendTrap(_ trap: BehavioralTrap, maxBars: Int) {
            traps.append(trap)
            trapMaxBars.append(maxBars)
        }

        // Scan causally from bar 14 (prefix-invariant: traps only retire via close-through invalidation or closed-bar expiry,
        // never retroactively vanishing when `lastIdx` advances beyond an arbitrary fixed lookback window).
        let scanStart = 14
        for i in scanStart...lastIdx {
            let bar = candles[i]
            guard bar.open.isFinite, bar.high.isFinite, bar.low.isFinite, bar.close.isFinite, bar.close > 0 else {
                continue
            }
            let rawBarDuration = bar.closeTimeEpochSeconds - bar.openTimeEpochSeconds
            let barDurationSeconds: TimeInterval = (rawBarDuration.isFinite && rawBarDuration >= 60.0) ? rawBarDuration : 3_600.0
            let lifetimeBars: Int = useDefaultScaledLifetime
                ? maxLifetimeBars(forBarDurationSeconds: barDurationSeconds)
                : max(1, Int(ceil((safeLifetimeHours * 3_600.0) / barDurationSeconds)))
            // Display-only estimated expiry anchored strictly to bar `i`'s own duration (prefix-invariant).
            let barLifetimeSeconds: TimeInterval = Double(lifetimeBars) * barDurationSeconds

            let atrIdx = max(0, i - 13)
            let rawATR = atrIdx < atrSeries.count ? atrSeries[atrIdx] : bar.rangeSize
            let atrFloor = max(bar.close * 0.0005, Double.leastNormalMagnitude)
            let atr = max(rawATR.isFinite ? rawATR : 0.0, atrFloor)
            let rvol = TrendMomentumDetector.computeRVOL(candles: candles, lastIdx: i, lookback: 20)
            let emaIdx = i - 19
            let ema20 = (emaIdx >= 0 && emaIdx < ema20Series.count) ? ema20Series[emaIdx] : nil

            // 1. Transition all existing traps on bar `i` (strictly close-through invalidation + closed-bar-count expiry)
            for idx in traps.indices {
                let t = traps[idx]
                guard t.state != .invalid else { continue }
                guard i > t.triggerBarIndex else { continue }

                // Step trigger -> active on the bar after creation (never double-jump trigger -> active -> returned on the same bar)
                let wasAlreadyActive = (t.state == .active)
                var nextState = (t.state == .trigger) ? TrapLifecycleState.active : t.state
                var returnedIdx = t.returnedAtBarIndex
                var returnedEpoch = t.returnedAtEpochSeconds
                var invalidIdx = t.invalidatedAtBarIndex

                let barsElapsed = i - t.triggerBarIndex
                if barsElapsed > trapMaxBars[idx] {
                    nextState = .invalid
                    invalidIdx = i
                } else {
                    // Invalidate ONLY when a candle CLOSES strictly through the trap level (BigTradeTrap rule)
                    let closedThrough: Bool
                    switch t.direction {
                    case .bullTrap:
                        closedThrough = bar.close > t.level
                    case .bearTrap:
                        closedThrough = bar.close < t.level
                    }

                    if closedThrough {
                        nextState = .invalid
                        invalidIdx = i
                    } else if wasAlreadyActive {
                        // Price retested an already-active trap level without closing through it -> Returned (disposition wall)
                        let touched: Bool
                        switch t.direction {
                        case .bullTrap:
                            touched = bar.high >= t.level
                        case .bearTrap:
                            touched = bar.low <= t.level
                        }
                        if touched {
                            nextState = .returned
                            returnedIdx = i
                            returnedEpoch = bar.closeTimeEpochSeconds
                        }
                    }
                }

                traps[idx] = BehavioralTrap(
                    id: t.id,
                    symbol: t.symbol,
                    direction: t.direction,
                    triggerKind: t.triggerKind,
                    level: t.level,
                    extremePrice: t.extremePrice,
                    triggerBarIndex: t.triggerBarIndex,
                    triggerEpochSeconds: t.triggerEpochSeconds,
                    state: nextState,
                    returnedAtBarIndex: returnedIdx,
                    invalidatedAtBarIndex: invalidIdx,
                    expiresAtEpochSeconds: t.expiresAtEpochSeconds,
                    pierceATRMultiple: t.pierceATRMultiple,
                    rvolMultiple: t.rvolMultiple,
                    detail: t.detail,
                    returnedAtEpochSeconds: returnedEpoch
                )
            }

            // 2. Detect new traps forming on bar `i` (skip flat zero-range bars to prevent division/EMA noise spikes).
            // Distinct trap kinds are evaluated independently (no cross-kind `continue`) so co-occurring traps
            // (e.g., Osler round-number sweep coinciding with an ICT Liquidity Swing Sweep) are both captured.
            guard bar.rangeSize > 0 else { continue }
            let wickRatioUpper = bar.upperWick / bar.rangeSize
            let wickRatioLower = bar.lowerWick / bar.rangeSize

            // 2a. Post-News Whipsaw Trap (intraday bars <= 1H spanning within 15m of a macro release and reversing sharply)
            // Strict causality: release timestamp MUST be strictly `< bar.closeTimeEpochSeconds` (never `<=`).
            let isIntradayBar = (bar.closeTimeEpochSeconds - bar.openTimeEpochSeconds) <= 3_600.0
            let matchingMacro = isIntradayBar ? scopedImpulses.first { imp in
                imp.clusterEpochSeconds < bar.closeTimeEpochSeconds &&
                (bar.openTimeEpochSeconds - imp.clusterEpochSeconds) <= 900.0 &&
                (bar.closeTimeEpochSeconds - imp.clusterEpochSeconds) <= safeMacroWindow
            } : nil
            if detectNews, let macro = matchingMacro, bar.rangeSize >= atr * 1.4 {
                if wickRatioUpper >= 0.45 && bar.close < bar.open {
                    let level = bar.open + bar.rangeSize * 0.25
                    appendTrap(
                        BehavioralTrap(
                            id: "\(symbol)-news-bulltrap-\(i)",
                            symbol: symbol,
                            direction: .bullTrap,
                            triggerKind: .postNewsWhipsawTrap,
                            level: level,
                            extremePrice: bar.high,
                            triggerBarIndex: i,
                            triggerEpochSeconds: bar.closeTimeEpochSeconds,
                            state: .trigger,
                            expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                            pierceATRMultiple: (bar.high - level) / atr,
                            rvolMultiple: rvol,
                            detail: "Post-news spike during \(macro.headlineStrip) reversed below open, trapping breakout buyers."
                        ),
                        maxBars: lifetimeBars
                    )
                } else if wickRatioLower >= 0.45 && bar.close > bar.open {
                    let level = bar.open - bar.rangeSize * 0.25
                    appendTrap(
                        BehavioralTrap(
                            id: "\(symbol)-news-beartrap-\(i)",
                            symbol: symbol,
                            direction: .bearTrap,
                            triggerKind: .postNewsWhipsawTrap,
                            level: level,
                            extremePrice: bar.low,
                            triggerBarIndex: i,
                            triggerEpochSeconds: bar.closeTimeEpochSeconds,
                            state: .trigger,
                            expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                            pierceATRMultiple: (level - bar.low) / atr,
                            rvolMultiple: rvol,
                            detail: "Post-news flush during \(macro.headlineStrip) reclaimed above open, trapping panic sellers."
                        ),
                        maxBars: lifetimeBars
                    )
                }
            }

            // 2b. Osler Psychological Round-Number Stop-Cluster Sweep (volatility-scaled step >= 0.75 * ATR)
            if detectOsler, roundNumberStep.isFinite, roundNumberStep > 0 {
                let effectiveStep = effectiveOslerStep(baseStep: roundNumberStep, atr: atr)
                if effectiveStep.isFinite, effectiveStep > 0 {
                    let nearestUpperRound = floor((bar.high - atr * 0.15) / effectiveStep) * effectiveStep
                    let nearestLowerRound = ceil((bar.low + atr * 0.15) / effectiveStep) * effectiveStep

                    if nearestUpperRound.isFinite && nearestUpperRound > 0 &&
                        bar.high > nearestUpperRound &&
                        bar.close < nearestUpperRound &&
                        bar.open <= nearestUpperRound &&
                        (bar.high - nearestUpperRound) >= atr * 0.15 &&
                        wickRatioUpper >= 0.42 {
                        appendTrap(
                            BehavioralTrap(
                                id: "\(symbol)-osler-bulltrap-\(i)",
                                symbol: symbol,
                                direction: .bullTrap,
                                triggerKind: .oslerRoundNumberSweep,
                                level: nearestUpperRound,
                                extremePrice: bar.high,
                                triggerBarIndex: i,
                                triggerEpochSeconds: bar.closeTimeEpochSeconds,
                                state: .trigger,
                                expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                                pierceATRMultiple: (bar.high - nearestUpperRound) / atr,
                                rvolMultiple: rvol,
                                detail: "Pierced psychological round level \(formatLevel(nearestUpperRound, symbol: symbol)) by \(String(format: "%.2f", (bar.high - nearestUpperRound) / atr))x ATR and closed back below."
                            ),
                            maxBars: lifetimeBars
                        )
                    } else if nearestLowerRound.isFinite && nearestLowerRound > 0 &&
                        bar.low < nearestLowerRound &&
                        bar.close > nearestLowerRound &&
                        bar.open >= nearestLowerRound &&
                        (nearestLowerRound - bar.low) >= atr * 0.15 &&
                        wickRatioLower >= 0.42 {
                        appendTrap(
                            BehavioralTrap(
                                id: "\(symbol)-osler-beartrap-\(i)",
                                symbol: symbol,
                                direction: .bearTrap,
                                triggerKind: .oslerRoundNumberSweep,
                                level: nearestLowerRound,
                                extremePrice: bar.low,
                                triggerBarIndex: i,
                                triggerEpochSeconds: bar.closeTimeEpochSeconds,
                                state: .trigger,
                                expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                                pierceATRMultiple: (nearestLowerRound - bar.low) / atr,
                                rvolMultiple: rvol,
                                detail: "Swept stop cluster below psychological round level \(formatLevel(nearestLowerRound, symbol: symbol)) by \(String(format: "%.2f", (nearestLowerRound - bar.low) / atr))x ATR and reclaimed above."
                            ),
                            maxBars: lifetimeBars
                        )
                    }
                }
            }

            // 2c. Confirmed ICT Swing Liquidity Sweep Trap
            if detectSwing, let sweep = ict.liquiditySweeps.first(where: { $0.sweepBarIndex == i }) {
                let pierceATR = sweep.pierceDepth / atr
                if pierceATR.isFinite && pierceATR >= 0.15 {
                    let trapDir: TrapDirection = (sweep.reversalDirection == .short) ? .bullTrap : .bearTrap
                    appendTrap(
                        BehavioralTrap(
                            id: "\(symbol)-swing-trap-\(i)",
                            symbol: symbol,
                            direction: trapDir,
                            triggerKind: .liquiditySwingSweep,
                            level: sweep.sweptLevel,
                            extremePrice: sweep.extremePrice,
                            triggerBarIndex: i,
                            triggerEpochSeconds: bar.closeTimeEpochSeconds,
                            state: .trigger,
                            expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                            pierceATRMultiple: pierceATR,
                            rvolMultiple: rvol,
                            detail: "Swept prior swing liquidity at \(formatLevel(sweep.sweptLevel, symbol: symbol)) (\(String(format: "%.2f", pierceATR))x ATR) and closed back inside range."
                        ),
                        maxBars: lifetimeBars
                    )
                }
            }

            // 2d. Barber & Odean Attention-Driven Retail FOMO Spike (RVOL > 3.0x or extreme parabolic extension + failure close)
            let isAttentionVolumeSpike = (rvol ?? 0.0) >= 3.0
            let isParabolicRange = bar.rangeSize >= atr * 2.4
            if detectFomo, (isAttentionVolumeSpike || isParabolicRange), let eq = ema20, eq.isFinite {
                let distFromEMA = (bar.high - eq) / atr
                let distBelowEMA = (eq - bar.low) / atr

                if distFromEMA.isFinite && distFromEMA >= 2.0 && wickRatioUpper >= 0.45 {
                    let trapLevel = max(bar.open, bar.close) + bar.upperWick * 0.25
                    appendTrap(
                        BehavioralTrap(
                            id: "\(symbol)-fomo-bulltrap-\(i)",
                            symbol: symbol,
                            direction: .bullTrap,
                            triggerKind: .attentionFOMOSpike,
                            level: trapLevel,
                            extremePrice: bar.high,
                            triggerBarIndex: i,
                            triggerEpochSeconds: bar.closeTimeEpochSeconds,
                            state: .trigger,
                            expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                            pierceATRMultiple: (bar.high - trapLevel) / atr,
                            rvolMultiple: rvol,
                            detail: "Attention spike (\(rvol.map { String(format: "%.1fx RVOL", $0) } ?? String(format: "%.1fx ATR", bar.rangeSize / atr))) extended \(String(format: "%.1f", distFromEMA))x ATR above EMA-20 with exhaustion upper wick."
                        ),
                        maxBars: lifetimeBars
                    )
                } else if distBelowEMA.isFinite && distBelowEMA >= 2.0 && wickRatioLower >= 0.45 {
                    let trapLevel = min(bar.open, bar.close) - bar.lowerWick * 0.25
                    appendTrap(
                        BehavioralTrap(
                            id: "\(symbol)-fomo-beartrap-\(i)",
                            symbol: symbol,
                            direction: .bearTrap,
                            triggerKind: .attentionFOMOSpike,
                            level: trapLevel,
                            extremePrice: bar.low,
                            triggerBarIndex: i,
                            triggerEpochSeconds: bar.closeTimeEpochSeconds,
                            state: .trigger,
                            expiresAtEpochSeconds: bar.closeTimeEpochSeconds + barLifetimeSeconds,
                            pierceATRMultiple: (trapLevel - bar.low) / atr,
                            rvolMultiple: rvol,
                            detail: "Capitulation spike (\(rvol.map { String(format: "%.1fx RVOL", $0) } ?? String(format: "%.1fx ATR", bar.rangeSize / atr))) stretched \(String(format: "%.1f", distBelowEMA))x ATR below EMA-20 with absorption lower wick."
                        ),
                        maxBars: lifetimeBars
                    )
                }
            }
        }

        // Preserve actionable traps ranked by (recency, disposition retest state, pierce ATR multiple)
        // when capping display to 6 (with remaining slots filled by latest invalidated traps).
        let actionable = traps.filter(\.isActionable)
        if actionable.count >= 6 {
            let ranked = actionable.sorted { lhs, rhs in
                if lhs.triggerBarIndex != rhs.triggerBarIndex {
                    return lhs.triggerBarIndex > rhs.triggerBarIndex
                }
                let lhsReturned = (lhs.state == .returned) ? 1 : 0
                let rhsReturned = (rhs.state == .returned) ? 1 : 0
                if lhsReturned != rhsReturned {
                    return lhsReturned > rhsReturned
                }
                if abs(lhs.pierceATRMultiple - rhs.pierceATRMultiple) > 1e-6 {
                    return lhs.pierceATRMultiple > rhs.pierceATRMultiple
                }
                return lhs.id < rhs.id
            }
            return Array(ranked.prefix(6)).sorted {
                if $0.triggerBarIndex != $1.triggerBarIndex {
                    return $0.triggerBarIndex < $1.triggerBarIndex
                }
                return $0.id < $1.id
            }
        }
        let actionableIDs = Set(actionable.map(\.id))
        let inactiveTail = traps.filter { !actionableIDs.contains($0.id) }.suffix(6 - actionable.count)
        return (Array(inactiveTail) + actionable).sorted {
            if $0.triggerBarIndex != $1.triggerBarIndex {
                return $0.triggerBarIndex < $1.triggerBarIndex
            }
            return $0.id < $1.id
        }
    }

    private static func resolveExposedCurrencies(symbol: String, explicit: Set<String>?) -> Set<String> {
        if let explicit, !explicit.isEmpty {
            return Set(explicit.map { $0.uppercased() })
        }
        if let desc = WatchlistDefaults.descriptor(for: symbol) {
            return Set(desc.exposedMacroCurrencies.map { $0.uppercased() })
        }
        let parts = symbol.uppercased().split(separator: "/")
        if parts.count == 2 {
            let base = String(parts[0])
            let quote = String(parts[1])
            if quote == "USDT" || quote == "USDC" || quote == "USD" {
                return base == "XAU" ? ["USD", "XAU"] : ["USD"]
            }
            return [base, quote]
        }
        return ["USD"]
    }

    private static func formatLevel(_ value: Double, symbol: String) -> String {
        ChartPricePrecision.resolve(symbol: symbol, referencePrice: value).format(value)
    }
}
