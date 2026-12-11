import Foundation

// MARK: - Dual Payoff Mode & Spread Estimation

public enum ScalpPayoffMode: String, Codable, Sendable, CaseIterable, Equatable, Hashable, Identifiable {
    /// Binary / Fixed-Expiry mode: pure `Close > Entry` (BUY) or `Close < Entry` (SELL).
    case fixedExpiry = "fixed_expiry"
    /// Spot / CFD mode: spread-adjusted `Close > Entry + spread` with stricter spread-to-body friction gate.
    case spotCFD = "spot_cfd"

    public var id: String { rawValue }

    public var displayLabel: String {
        switch self {
        case .fixedExpiry: return "Fixed Expiry"
        case .spotCFD: return "Spot / CFD"
        }
    }

    /// Standard fixed-expiry breakeven win rate (`1 / (1 + payout)`), e.g., `0.85` payout -> `54.05%`.
    public static func fixedExpiryBreakevenWinRate(payoutRatio: Double = 0.85) -> Double {
        let safePayout = (payoutRatio.isFinite && payoutRatio > 0.05) ? payoutRatio : 0.85
        return 1.0 / (1.0 + safePayout)
    }
}

public struct ScalpSpreadEstimate: Codable, Sendable, Equatable, Hashable {
    public let effectiveSpreadBps: Double
    public let effectiveSpreadPrice: Double
    public let isSpreadEstimated: Bool
    public let sourceDescription: String

    public init(
        effectiveSpreadBps: Double,
        effectiveSpreadPrice: Double,
        isSpreadEstimated: Bool,
        sourceDescription: String
    ) {
        self.effectiveSpreadBps = effectiveSpreadBps
        self.effectiveSpreadPrice = effectiveSpreadPrice
        self.isSpreadEstimated = isSpreadEstimated
        self.sourceDescription = sourceDescription
    }

    /// Conservative per-symbol fallback spread in basis points when live bid/ask is unavailable (OTC FX/Metals/Indices).
    private static let fallbackBpsBySymbol: [String: Double] = [
        "EUR/USD": 1.2,
        "GBP/USD": 1.6,
        "USD/JPY": 1.4,
        "XAU/USD": 2.8,
        "US500": 1.8,
        "NAS100": 2.2,
        "SPY": 1.5,
        "QQQ": 1.5,
        "AAPL": 2.0,
        "NVDA": 2.4,
        "MSFT": 2.0,
        "BTC/USDT": 3.0,
        "ETH/USDT": 3.5,
        "SOL/USDT": 5.0
    ]

    public static func resolve(
        asset: AssetDescriptor,
        referencePrice: Double,
        liveBidAskSpreadBps: Double? = nil,
        orderFlowSnapshot: OrderFlowSnapshot? = nil
    ) -> ScalpSpreadEstimate {
        let safePrice = (referencePrice.isFinite && referencePrice > 0) ? referencePrice : 1.0

        if let liveBps = liveBidAskSpreadBps, liveBps.isFinite, liveBps > 0 {
            let spreadPrice = safePrice * (liveBps / 10_000.0)
            return ScalpSpreadEstimate(
                effectiveSpreadBps: liveBps,
                effectiveSpreadPrice: spreadPrice,
                isSpreadEstimated: false,
                sourceDescription: "Live Bid/Ask"
            )
        }

        if let snap = orderFlowSnapshot, snap.spreadBps.isFinite, snap.spreadBps > 0 {
            let spreadPrice = safePrice * (snap.spreadBps / 10_000.0)
            return ScalpSpreadEstimate(
                effectiveSpreadBps: snap.spreadBps,
                effectiveSpreadPrice: spreadPrice,
                isSpreadEstimated: false,
                sourceDescription: "\(snap.venue) Book"
            )
        }

        let upper = asset.symbol.uppercased()
        let fallbackBps = fallbackBpsBySymbol[upper] ?? asset.marketClass.defaultRoundTripCostBps
        let clampedBps = max(0.5, fallbackBps.isFinite ? fallbackBps : 3.0)
        let spreadPrice = safePrice * (clampedBps / 10_000.0)
        return ScalpSpreadEstimate(
            effectiveSpreadBps: clampedBps,
            effectiveSpreadPrice: spreadPrice,
            isSpreadEstimated: true,
            sourceDescription: "Estimated Fallback"
        )
    }
}

// MARK: - Veto Reasons & Evaluation Result

public enum ScalpVetoCode: String, Codable, Sendable, Equatable, Hashable {
    case insufficientData = "insufficient_data"
    case marketClosed = "market_closed"
    case deadTapeATRFloor = "dead_tape_atr_floor"
    case spreadFriction = "spread_friction"
    case microChop = "micro_chop"
    case shockCooldown = "shock_cooldown"
    case macroNewsBlackout = "macro_news_blackout"
    case asianDeadHours = "asian_dead_hours"
    case nyRollover = "ny_rollover"
    case usOpenAuction = "us_open_auction"
    case cryptoFundingSettlement = "crypto_funding_settlement"
}

public struct ScalpVetoReason: Codable, Sendable, Equatable, Hashable {
    public let code: ScalpVetoCode
    public let title: String
    public let detail: String

    public init(code: ScalpVetoCode, title: String, detail: String) {
        self.code = code
        self.title = title
        self.detail = detail
    }
}

public struct ScalpRegimeVetoResult: Codable, Sendable, Equatable {
    public let isVetoed: Bool
    public let reasons: [ScalpVetoReason]
    public let atr10: Double
    public let atr10Bps: Double
    public let chop10: Double
    public let efficiencyRatio10: Double
    public let dojiCountLast6: Int
    public let meanAdjacentOverlapLast6: Double
    public let medianTrueRange40: Double
    public let medianBody40Bps: Double
    public let spread: ScalpSpreadEstimate

    public init(
        isVetoed: Bool,
        reasons: [ScalpVetoReason],
        atr10: Double,
        atr10Bps: Double,
        chop10: Double,
        efficiencyRatio10: Double,
        dojiCountLast6: Int,
        meanAdjacentOverlapLast6: Double,
        medianTrueRange40: Double,
        medianBody40Bps: Double,
        spread: ScalpSpreadEstimate
    ) {
        self.isVetoed = isVetoed
        self.reasons = reasons
        self.atr10 = atr10
        self.atr10Bps = atr10Bps
        self.chop10 = chop10
        self.efficiencyRatio10 = efficiencyRatio10
        self.dojiCountLast6 = dojiCountLast6
        self.meanAdjacentOverlapLast6 = meanAdjacentOverlapLast6
        self.medianTrueRange40 = medianTrueRange40
        self.medianBody40Bps = medianBody40Bps
        self.spread = spread
    }

    public var primaryReasonText: String? {
        reasons.first?.title
    }
}

// MARK: - ScalpRegimeVetoEngine

/// Hard-veto gate isolated strictly to the `1m | 3m | 5m` Next-Candle Predictor.
/// Replaces `ConfluenceScorer`'s `21 bps` swing floor with timeframe-scaled `ATR(10)` floors,
/// enforces micro-chop, shock cooldown, exact-clock news blackouts, and the session-liquidity matrix.
/// Never modifies `ConfluenceScorer.swift`.
public enum ScalpRegimeVetoEngine {
    public static let minimumBars: Int = 20

    /// Timeframe-scaled minimum `ATR(10)` floor in price units (FX pips) or basis points.
    /// Crypto `1m` floor is `5.2 bps` (scaled by `sqrt(tfMinutes)` for `3m` and `5m`).
    public static func minimumATR10PriceFloor(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        referencePrice: Double
    ) -> Double {
        let safePrice = (referencePrice.isFinite && referencePrice > 0) ? referencePrice : 1.0
        switch asset.marketClass {
        case .crypto:
            let bps: Double
            switch timeframe {
            case .m1: bps = 5.2
            case .m3: bps = 9.0
            case .m5: bps = 11.6
            default: bps = 15.0
            }
            return safePrice * (bps / 10_000.0)

        case .forex:
            let pipSize = asset.symbol.uppercased().contains("JPY") ? 0.01 : 0.0001
            let pips: Double
            switch timeframe {
            case .m1: pips = 2.0
            case .m3: pips = 2.8
            case .m5: pips = 3.5
            default: pips = 5.0
            }
            return pips * pipSize

        case .metals:
            let bps: Double
            switch timeframe {
            case .m1: bps = 3.5
            case .m3: bps = 5.5
            case .m5: bps = 7.0
            default: bps = 10.0
            }
            return safePrice * (bps / 10_000.0)

        case .indices, .stocks:
            let bps: Double
            switch timeframe {
            case .m1: bps = 3.0
            case .m3: bps = 4.8
            case .m5: bps = 6.2
            default: bps = 9.0
            }
            return safePrice * (bps / 10_000.0)
        }
    }

    public static func evaluate(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        candles: [Candle],
        upTo endIndex: Int? = nil,
        serverNowEpochSeconds: TimeInterval,
        payoffMode: ScalpPayoffMode = .fixedExpiry,
        calendarEvents: [EconomicEvent] = [],
        liveBidAskSpreadBps: Double? = nil,
        orderFlowSnapshot: OrderFlowSnapshot? = nil
    ) -> ScalpRegimeVetoResult {
        let lastIdx = min(endIndex ?? (candles.count - 1), candles.count - 1)
        let refPrice = (lastIdx >= 0 && lastIdx < candles.count) ? candles[lastIdx].close : 1.0
        let spread = ScalpSpreadEstimate.resolve(
            asset: asset,
            referencePrice: refPrice,
            liveBidAskSpreadBps: liveBidAskSpreadBps,
            orderFlowSnapshot: orderFlowSnapshot
        )

        guard lastIdx >= minimumBars - 1 else {
            return ScalpRegimeVetoResult(
                isVetoed: true,
                reasons: [
                    ScalpVetoReason(
                        code: .insufficientData,
                        title: "Insufficient Bars",
                        detail: "Need at least \(minimumBars) closed bars for scalp regime evaluation (got \(max(0, lastIdx + 1)))."
                    )
                ],
                atr10: 0,
                atr10Bps: 0,
                chop10: 100,
                efficiencyRatio10: 0,
                dojiCountLast6: 0,
                meanAdjacentOverlapLast6: 0,
                medianTrueRange40: 0,
                medianBody40Bps: 0,
                spread: spread
            )
        }

        let slice = Array(candles[0...lastIdx])
        let lastBar = slice[lastIdx]
        let safeClose = max(lastBar.close, Double.leastNormalMagnitude)
        let atr10Series = TrendMomentumDetector.computeATR(candles: slice, period: 10)
        let rawATR10 = atr10Series.last ?? lastBar.rangeSize
        let atr10 = rawATR10.isFinite ? max(0.0, rawATR10) : 0.0
        let atr10Bps = (atr10 / safeClose) * 10_000.0

        let chop10 = computeChoppinessIndex(candles: slice, period: 10)
        let er10 = computeEfficiencyRatio(candles: slice, period: 10)
        let (dojiCount6, meanOverlap6) = computeRecentDojiAndOverlap(candles: slice, window: 6)

        let trueRanges = computeTrueRanges(candles: slice)
        let medianTR40 = computeMedianTrueRange(trueRanges: trueRanges, excludingLast: true, lookback: 40)
        let bodyLookbackStart = max(0, slice.count - 40)
        let bodiesBps = slice[bodyLookbackStart..<slice.count].map { bar -> Double in
            let px = max(bar.close, Double.leastNormalMagnitude)
            return (bar.bodySize / px) * 10_000.0
        }
        let medianBody40Bps = median(of: bodiesBps)

        var reasons: [ScalpVetoReason] = []

        // 1. Session-Liquidity Matrix & Market Open Guard
        let sessionStatus = SessionCalendar.sessionStatus(asset: asset, at: serverNowEpochSeconds)
        if !sessionStatus.isOpen {
            reasons.append(
                ScalpVetoReason(
                    code: .marketClosed,
                    title: "Market Closed",
                    detail: sessionStatus.closedReason ?? "Session is currently closed."
                )
            )
        } else {
            reasons.append(contentsOf: evaluateSessionLiquidityVetoes(asset: asset, at: serverNowEpochSeconds))
        }

        // 2. Dead-Tape ATR(10) Floor (never bypassed by traps)
        let minATRPrice = minimumATR10PriceFloor(asset: asset, timeframe: timeframe, referencePrice: safeClose)
        if atr10 < minATRPrice {
            let minBps = (minATRPrice / safeClose) * 10_000.0
            reasons.append(
                ScalpVetoReason(
                    code: .deadTapeATRFloor,
                    title: "Dead Tape (Low ATR)",
                    detail: String(format: "ATR(10) %.1f bps is below %.1f bps %@ floor.", atr10Bps, minBps, timeframe.displayLabel)
                )
            )
        }

        // 3. Spot/CFD Spread Friction Gate
        if payoffMode == .spotCFD {
            let requiredBodyBps = spread.effectiveSpreadBps * 1.5
            if medianBody40Bps < requiredBodyBps {
                reasons.append(
                    ScalpVetoReason(
                        code: .spreadFriction,
                        title: "Spread Too Wide",
                        detail: String(
                            format: "40-bar median body (%.1f bps) < 1.5x %@ spread (%.1f bps).",
                            medianBody40Bps,
                            spread.isSpreadEstimated ? "estimated" : "live",
                            requiredBodyBps
                        )
                    )
                )
            } else if atr10Bps > 0 && spread.effectiveSpreadBps > atr10Bps * 0.65 {
                reasons.append(
                    ScalpVetoReason(
                        code: .spreadFriction,
                        title: "Spread Blowout",
                        detail: String(format: "Effective spread (%.1f bps) exceeds 65%% of ATR(10) (%.1f bps).", spread.effectiveSpreadBps, atr10Bps)
                    )
                )
            }
        }

        // 4. Micro-Chop Veto
        let isChoppyER = (chop10 >= 61.8 && er10 < 0.22)
        let isFlatER = (er10 < 0.16)
        let isDojiOverlap = (dojiCount6 >= 4 && meanOverlap6 >= 0.62)
        if isChoppyER || isFlatER || isDojiOverlap {
            let detail: String
            if isDojiOverlap {
                detail = String(format: "%d/6 doji bars with %.0f%% adjacent overlap.", dojiCount6, meanOverlap6 * 100.0)
            } else {
                detail = String(format: "CHOP(10) %.1f · ER(10) %.2f indicates micro-chop.", chop10, er10)
            }
            reasons.append(
                ScalpVetoReason(
                    code: .microChop,
                    title: "Micro-Chop",
                    detail: detail
                )
            )
        }

        // 5. Shock Candle Cooldown (2-3 bars until stabilization bar prints)
        if let shockReason = evaluateShockCooldown(
            asset: asset,
            trueRanges: trueRanges,
            medianTR40: medianTR40
        ) {
            reasons.append(shockReason)
        }

        // 6. Exact-Clock Macro News Blackout (High [-15m, +5m], Medium [-5m, +3m]; zero 6h macro or COT)
        if let newsReason = evaluateNewsBlackout(
            asset: asset,
            calendarEvents: calendarEvents,
            serverNowEpochSeconds: serverNowEpochSeconds
        ) {
            reasons.append(newsReason)
        }

        return ScalpRegimeVetoResult(
            isVetoed: !reasons.isEmpty,
            reasons: reasons,
            atr10: atr10,
            atr10Bps: atr10Bps,
            chop10: chop10,
            efficiencyRatio10: er10,
            dojiCountLast6: dojiCount6,
            meanAdjacentOverlapLast6: meanOverlap6,
            medianTrueRange40: medianTR40,
            medianBody40Bps: medianBody40Bps,
            spread: spread
        )
    }

    // MARK: - Session-Liquidity Matrix

    private static func evaluateSessionLiquidityVetoes(
        asset: AssetDescriptor,
        at epochSeconds: TimeInterval
    ) -> [ScalpVetoReason] {
        var vetoes: [ScalpVetoReason] = []
        let date = Date(timeIntervalSince1970: epochSeconds)
        let utcCal = MarketHolidayCalendar.utcCalendar
        let nyCal = MarketHolidayCalendar.newYorkCalendar

        let utcHour = utcCal.component(.hour, from: date)
        let utcMinute = utcCal.component(.minute, from: date)
        let utcMins = utcHour * 60 + utcMinute

        let nyHour = nyCal.component(.hour, from: date)
        let nyMinute = nyCal.component(.minute, from: date)
        let nyMins = nyHour * 60 + nyMinute
        let nyWeekday = nyCal.component(.weekday, from: date) // 2..6 = Mon..Fri

        let upper = asset.symbol.uppercased()

        // EUR/USD & GBP/USD Asian dead hours: 22:00 - 05:30 UTC
        if upper == "EUR/USD" || upper == "GBP/USD" {
            if utcMins >= (22 * 60) || utcMins < (5 * 60 + 30) {
                vetoes.append(
                    ScalpVetoReason(
                        code: .asianDeadHours,
                        title: "Asian Dead Hours",
                        detail: "\(asset.symbol) scalp entries are blocked during 22:00–05:30 UTC low-liquidity hours."
                    )
                )
            }
        }

        // NY Rollover: 16:45 - 18:15 America/New_York (FX, Metals, 23/5 Indices)
        if asset.marketClass == .forex || asset.marketClass == .metals || asset.marketClass == .indices {
            if nyMins >= (16 * 60 + 45) && nyMins < (18 * 60 + 15) {
                vetoes.append(
                    ScalpVetoReason(
                        code: .nyRollover,
                        title: "NY Rollover",
                        detail: "Spread widening & liquidity vacuum during 16:45–18:15 ET rollover."
                    )
                )
            }
        }

        // US Open 5m Auction: 09:30 - 09:35 America/New_York (Indices & Stocks)
        if (asset.marketClass == .indices || asset.marketClass == .stocks) && (2...6).contains(nyWeekday) {
            if nyMins >= (9 * 60 + 30) && nyMins < (9 * 60 + 35) {
                vetoes.append(
                    ScalpVetoReason(
                        code: .usOpenAuction,
                        title: "US Open Auction",
                        detail: "Opening 5-minute imbalance auction (09:30–09:35 ET)."
                    )
                )
            }
        }

        // Crypto Perpetual Funding Settlement: [-5m, +3m] around 00:00, 08:00, 16:00 UTC
        if asset.marketClass == .crypto {
            let fundingCenters = [0, 480, 960, 1_440]
            for center in fundingCenters {
                let delta = utcMins - center
                if delta >= -5 && delta <= 3 {
                    let labelHour = (center % 1_440) / 60
                    vetoes.append(
                        ScalpVetoReason(
                            code: .cryptoFundingSettlement,
                            title: "Funding Settlement",
                            detail: String(format: "Crypto funding window (%02d:00 UTC, [-5m, +3m]).", labelHour)
                        )
                    )
                    break
                }
            }
        }

        return vetoes
    }

    // MARK: - Shock Candle & News Blackout Helpers

    private static func evaluateShockCooldown(
        asset: AssetDescriptor,
        trueRanges: [Double],
        medianTR40: Double
    ) -> ScalpVetoReason? {
        guard medianTR40.isFinite, medianTR40 > 0, trueRanges.count >= 5 else { return nil }
        let shockMultiple: Double = (asset.marketClass == .crypto) ? 2.8 : 2.5
        let shockThreshold = medianTR40 * shockMultiple
        let stabilizationCap = medianTR40 * 1.35

        let lastIdx = trueRanges.count - 1
        // Inspect shock bar at age 0, 1, 2, or 3
        for age in 0...min(3, lastIdx) {
            let idx = lastIdx - age
            guard trueRanges[idx] >= shockThreshold else { continue }
            let multiple = trueRanges[idx] / medianTR40
            if age == 0 || age == 1 {
                return ScalpVetoReason(
                    code: .shockCooldown,
                    title: "Shock Cooldown",
                    detail: String(format: "Shock bar (%.1fx median TR) printed %d bar(s) ago — waiting for stabilization.", multiple, age)
                )
            }
            // age == 2 or 3: require at least one stabilization bar after the shock bar
            let postShockSlice = trueRanges[(idx + 1)...lastIdx]
            let hasStabilized = postShockSlice.contains { $0 <= stabilizationCap }
            if !hasStabilized || (age == 2 && trueRanges[lastIdx] > stabilizationCap) {
                return ScalpVetoReason(
                    code: .shockCooldown,
                    title: "Shock Cooldown",
                    detail: String(format: "Post-shock range still elevated (%.1fx median TR) without a stabilization bar.", multiple)
                )
            }
        }
        return nil
    }

    private static func evaluateNewsBlackout(
        asset: AssetDescriptor,
        calendarEvents: [EconomicEvent],
        serverNowEpochSeconds: TimeInterval
    ) -> ScalpVetoReason? {
        let exposed = asset.exposedMacroCurrencies
        for event in calendarEvents {
            // Strictly exact-clock releases only; never fire on date/tentative/notime placeholders
            guard event.timeMode == .exact else { continue }
            guard exposed.contains(event.currency.uppercased()) else { continue }

            let deltaSeconds = serverNowEpochSeconds - event.scheduledEpochSeconds
            switch event.importance {
            case .high:
                if deltaSeconds >= -900.0 && deltaSeconds <= 300.0 {
                    return ScalpVetoReason(
                        code: .macroNewsBlackout,
                        title: "High-Impact News",
                        detail: "\(event.currency) \(event.name) blackout window [-15m, +5m]."
                    )
                }
            case .medium:
                if deltaSeconds >= -300.0 && deltaSeconds <= 180.0 {
                    return ScalpVetoReason(
                        code: .macroNewsBlackout,
                        title: "Medium-Impact News",
                        detail: "\(event.currency) \(event.name) blackout window [-5m, +3m]."
                    )
                }
            case .low:
                continue
            }
        }
        return nil
    }

    // MARK: - Pure Causal Math Helpers

    public static func computeTrueRanges(candles: [Candle]) -> [Double] {
        guard !candles.isEmpty else { return [] }
        var out: [Double] = []
        out.reserveCapacity(candles.count)
        for i in 0..<candles.count {
            let c = candles[i]
            if i == 0 {
                out.append(max(0.0, c.rangeSize.isFinite ? c.rangeSize : 0.0))
            } else {
                let pc = candles[i - 1].close
                let tr = max(c.high - c.low, max(abs(c.high - pc), abs(c.low - pc)))
                out.append(max(0.0, tr.isFinite ? tr : 0.0))
            }
        }
        return out
    }

    public static func computeChoppinessIndex(candles: [Candle], period: Int = 10) -> Double {
        guard period >= 2, candles.count > period else { return 50.0 }
        let start = candles.count - period
        var sumTR = 0.0
        var highestHigh = -Double.infinity
        var lowestLow = Double.infinity

        for i in start..<candles.count {
            let c = candles[i]
            let pc = candles[i - 1].close
            let tr = max(c.high - c.low, max(abs(c.high - pc), abs(c.low - pc)))
            if tr.isFinite && tr > 0 { sumTR += tr }
            if c.high > highestHigh { highestHigh = c.high }
            if c.low < lowestLow { lowestLow = c.low }
        }

        let span = highestHigh - lowestLow
        guard span.isFinite, span > 0, sumTR.isFinite, sumTR > 0 else { return 100.0 }
        let ratio = sumTR / span
        guard ratio > 0 else { return 100.0 }
        let raw = 100.0 * log10(ratio) / log10(Double(period))
        guard raw.isFinite else { return 100.0 }
        return min(100.0, max(0.0, raw))
    }

    public static func computeEfficiencyRatio(candles: [Candle], period: Int = 10) -> Double {
        guard period >= 2, candles.count > period else { return 0.5 }
        let lastIdx = candles.count - 1
        let startIdx = lastIdx - period
        let netChange = abs(candles[lastIdx].close - candles[startIdx].close)
        var pathLength = 0.0
        for i in (startIdx + 1)...lastIdx {
            let step = abs(candles[i].close - candles[i - 1].close)
            if step.isFinite { pathLength += step }
        }
        guard pathLength > 0 else { return 0.0 }
        let er = netChange / pathLength
        return er.isFinite ? min(1.0, max(0.0, er)) : 0.0
    }

    public static func computeRecentDojiAndOverlap(candles: [Candle], window: Int = 6) -> (dojiCount: Int, meanOverlap: Double) {
        guard candles.count >= window, window >= 2 else { return (0, 0.0) }
        let recent = Array(candles.suffix(window))
        var dojiCount = 0
        for bar in recent {
            if bar.rangeSize <= 0 || (bar.bodySize / bar.rangeSize) <= 0.22 {
                dojiCount += 1
            }
        }
        var overlapSum = 0.0
        var pairCount = 0
        for i in 1..<recent.count {
            let a = recent[i - 1]
            let b = recent[i]
            let overlap = max(0.0, min(a.high, b.high) - max(a.low, b.low))
            let denom = min(a.rangeSize, b.rangeSize)
            if denom > 0 {
                overlapSum += min(1.0, overlap / denom)
            } else if abs(a.close - b.close) <= Double.leastNormalMagnitude {
                overlapSum += 1.0
            }
            pairCount += 1
        }
        let meanOverlap = pairCount > 0 ? (overlapSum / Double(pairCount)) : 0.0
        return (dojiCount, meanOverlap.isFinite ? min(1.0, max(0.0, meanOverlap)) : 0.0)
    }

    public static func computeMedianTrueRange(
        trueRanges: [Double],
        excludingLast: Bool,
        lookback: Int = 40
    ) -> Double {
        let usable = excludingLast ? Array(trueRanges.dropLast()) : trueRanges
        guard !usable.isEmpty else { return 0.0 }
        let window = Array(usable.suffix(lookback)).filter { $0.isFinite && $0 >= 0 }
        return median(of: window)
    }

    public static func median(of values: [Double]) -> Double {
        let clean = values.filter(\.isFinite).sorted()
        guard !clean.isEmpty else { return 0.0 }
        let mid = clean.count / 2
        if clean.count % 2 == 0 {
            return (clean[mid - 1] + clean[mid]) * 0.5
        }
        return clean[mid]
    }
}
