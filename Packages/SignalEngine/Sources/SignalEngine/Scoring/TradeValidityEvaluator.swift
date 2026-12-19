import Foundation

/// Live execution-readiness verdict evaluated dynamically on top of an immutable `TradeSignal`.
/// Strictly display/guidance-only: NEVER mutates saved signals or enters historical stats / calibration.
public enum TradeValidityStatus: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case validTakeNow = "VALID_TAKE_NOW"
    case waitPullback = "WAIT_PULLBACK"
    case cautionRisk = "CAUTION_RISK"
    case priceStale = "PRICE_STALE"
    case invalidDoNotTrade = "INVALID_DO_NOT_TRADE"

    public var displayTitle: String {
        switch self {
        case .validTakeNow: return "Valid · Take Now"
        case .waitPullback: return "Wait · Pullback"
        case .cautionRisk: return "Caution · Risk"
        case .priceStale: return "Price Stale"
        case .invalidDoNotTrade: return "Invalid · Do Not Trade"
        }
    }

    /// Feed sort priority so actionable setups stay on top and invalid setups sink below.
    public var sortRank: Int {
        switch self {
        case .validTakeNow: return 0
        case .waitPullback: return 1
        case .cautionRisk: return 2
        case .priceStale: return 3
        case .invalidDoNotTrade: return 4
        }
    }

    public var isInvalid: Bool {
        self == .invalidDoNotTrade
    }

    /// True for setups visible when `Active Only` is toggled ON (hides `Invalid · Do Not Trade`).
    public var isActiveForFilter: Bool {
        self != .invalidDoNotTrade
    }
}

public enum TradeValidityReasonCode: String, Codable, Sendable, Equatable, Hashable {
    // Hard non-quote invalidators
    case linkedJournalResolved
    case linkedOutcomeResolved
    case crisisRegime
    case riskStateReduce
    case marketClosed
    case highImpactPreNewsBlackout
    case highImpactPostNewsWhipsaw
    case expired
    case missingLevelsOrNeutral

    // Stale / untracked quote states
    case liveFeedUntracked
    case quoteMissing
    case quoteStale

    // Quote-based invalidators
    case stopLossBreached
    case tp1AlreadyReached
    case chasedTooFar

    // Wait / Pullback
    case movedTowardTP1
    case degradedRiskReward

    // Caution / Risk
    case adverseDrawdown
    case mediumImpactNewsWindow
    case highImpactNewsApproaching
    case highVolatilityRegime
    case offSessionLiquidity
    case lateValidityTimer
    case aiJudgeCaution

    // Valid
    case cleanEntryWindow
}

/// Snapshot of live market, quote, calendar, and journal state passed into `TradeValidityEvaluator`.
/// All prices MUST be raw (un-offset) to align 1:1 with raw `TradeSignal.levels`.
public struct TradeValidityContext: Codable, Sendable, Equatable {
    public let nowEpochSeconds: TimeInterval
    public let liveQuotePrice: Double?
    public let liveQuoteEpochSeconds: TimeInterval?
    public let isLiveFeedTracked: Bool
    public let isMarketOpen: Bool
    public let marketClosedReason: String?
    public let activeRegimeOverride: MarketRegime?
    public let calendarEvents: [EconomicEvent]
    public let exposedMacroCurrencies: Set<String>?
    public let linkedJournalStatus: JournalTradeStatus?
    public let linkedOutcomeStatus: SignalOutcomeStatus?
    public let configuredMinimumRiskReward: Double
    public let maxQuoteStalenessSeconds: TimeInterval
    public let preNewsBlackoutMinutes: Int
    public let postNewsWhipsawMinutes: Int
    /// Optional closed-bar count elapsed since `signal.barCloseEpochSeconds` for exact bar-aligned TradFi aging.
    public let closedBarsSinceSignal: Int?

    public init(
        nowEpochSeconds: TimeInterval,
        liveQuotePrice: Double? = nil,
        liveQuoteEpochSeconds: TimeInterval? = nil,
        isLiveFeedTracked: Bool = true,
        isMarketOpen: Bool = true,
        marketClosedReason: String? = nil,
        activeRegimeOverride: MarketRegime? = nil,
        calendarEvents: [EconomicEvent] = [],
        exposedMacroCurrencies: Set<String>? = nil,
        linkedJournalStatus: JournalTradeStatus? = nil,
        linkedOutcomeStatus: SignalOutcomeStatus? = nil,
        configuredMinimumRiskReward: Double = 2.0,
        maxQuoteStalenessSeconds: TimeInterval = 60.0,
        preNewsBlackoutMinutes: Int = 15,
        postNewsWhipsawMinutes: Int = 5,
        closedBarsSinceSignal: Int? = nil
    ) {
        self.nowEpochSeconds = nowEpochSeconds
        self.liveQuotePrice = liveQuotePrice
        self.liveQuoteEpochSeconds = liveQuoteEpochSeconds
        self.isLiveFeedTracked = isLiveFeedTracked
        self.isMarketOpen = isMarketOpen
        self.marketClosedReason = marketClosedReason
        self.activeRegimeOverride = activeRegimeOverride
        self.calendarEvents = calendarEvents
        self.exposedMacroCurrencies = exposedMacroCurrencies
        self.linkedJournalStatus = linkedJournalStatus
        self.linkedOutcomeStatus = linkedOutcomeStatus
        self.configuredMinimumRiskReward = configuredMinimumRiskReward
        self.maxQuoteStalenessSeconds = maxQuoteStalenessSeconds
        self.preNewsBlackoutMinutes = preNewsBlackoutMinutes
        self.postNewsWhipsawMinutes = postNewsWhipsawMinutes
        self.closedBarsSinceSignal = closedBarsSinceSignal
    }

    enum CodingKeys: String, CodingKey {
        case nowEpochSeconds, liveQuotePrice, liveQuoteEpochSeconds, isLiveFeedTracked
        case isMarketOpen, marketClosedReason, activeRegimeOverride, calendarEvents
        case exposedMacroCurrencies, linkedJournalStatus, linkedOutcomeStatus
        case configuredMinimumRiskReward, maxQuoteStalenessSeconds
        case preNewsBlackoutMinutes, postNewsWhipsawMinutes, closedBarsSinceSignal
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        nowEpochSeconds = try c.decode(TimeInterval.self, forKey: .nowEpochSeconds)
        liveQuotePrice = try c.decodeIfPresent(Double.self, forKey: .liveQuotePrice)
        liveQuoteEpochSeconds = try c.decodeIfPresent(TimeInterval.self, forKey: .liveQuoteEpochSeconds)
        isLiveFeedTracked = (try? c.decodeIfPresent(Bool.self, forKey: .isLiveFeedTracked)) ?? true
        isMarketOpen = (try? c.decodeIfPresent(Bool.self, forKey: .isMarketOpen)) ?? true
        marketClosedReason = try c.decodeIfPresent(String.self, forKey: .marketClosedReason)
        activeRegimeOverride = try c.decodeIfPresent(MarketRegime.self, forKey: .activeRegimeOverride)
        calendarEvents = (try? c.decodeIfPresent([EconomicEvent].self, forKey: .calendarEvents)) ?? []
        exposedMacroCurrencies = try c.decodeIfPresent(Set<String>.self, forKey: .exposedMacroCurrencies)
        linkedJournalStatus = try c.decodeIfPresent(JournalTradeStatus.self, forKey: .linkedJournalStatus)
        linkedOutcomeStatus = try c.decodeIfPresent(SignalOutcomeStatus.self, forKey: .linkedOutcomeStatus)
        configuredMinimumRiskReward = (try? c.decodeIfPresent(Double.self, forKey: .configuredMinimumRiskReward)) ?? 2.0
        maxQuoteStalenessSeconds = (try? c.decodeIfPresent(TimeInterval.self, forKey: .maxQuoteStalenessSeconds)) ?? 60.0
        preNewsBlackoutMinutes = (try? c.decodeIfPresent(Int.self, forKey: .preNewsBlackoutMinutes)) ?? 15
        postNewsWhipsawMinutes = (try? c.decodeIfPresent(Int.self, forKey: .postNewsWhipsawMinutes)) ?? 5
        closedBarsSinceSignal = try c.decodeIfPresent(Int.self, forKey: .closedBarsSinceSignal)
    }
}

/// Display-only session-paused countdown state surfaced on TradFi signal cards and journal runners
/// over weekends, daily rollovers, and algorithmic market holidays.
public struct SessionCountdownSnapshot: Codable, Sendable, Equatable, Hashable {
    public let isPausedForMarketClose: Bool
    public let closedReason: String?
    public let nextSessionOpenEpochSeconds: TimeInterval?
    public let secondsUntilReopen: TimeInterval?
    public let remainingValiditySeconds: TimeInterval
    public let label: String

    public init(
        isPausedForMarketClose: Bool,
        closedReason: String? = nil,
        nextSessionOpenEpochSeconds: TimeInterval? = nil,
        secondsUntilReopen: TimeInterval? = nil,
        remainingValiditySeconds: TimeInterval,
        label: String
    ) {
        self.isPausedForMarketClose = isPausedForMarketClose
        self.closedReason = closedReason
        self.nextSessionOpenEpochSeconds = (nextSessionOpenEpochSeconds?.isFinite == true && nextSessionOpenEpochSeconds! > 0)
            ? nextSessionOpenEpochSeconds
            : nil
        self.secondsUntilReopen = (secondsUntilReopen?.isFinite == true) ? max(0.0, secondsUntilReopen!) : nil
        self.remainingValiditySeconds = remainingValiditySeconds.isFinite ? max(0.0, remainingValiditySeconds) : 0.0
        self.label = label
    }
}

public struct TradeValidityAssessment: Codable, Sendable, Equatable {
    public let status: TradeValidityStatus
    public let primaryReason: String
    public let primaryReasonCode: TradeValidityReasonCode
    public let secondaryReasons: [String]
    public let signalAnchorEpochSeconds: TimeInterval
    public let validityWindowSeconds: TimeInterval
    public let expiresAtEpochSeconds: TimeInterval
    public let ageSeconds: TimeInterval
    public let remainingSeconds: TimeInterval
    public let remainingFraction: Double
    /// Non-nil ONLY when the quote is tracked, finite, positive, and within `maxQuoteStalenessSeconds`.
    public let livePrice: Double?
    public let quoteAgeSeconds: TimeInterval?
    public let liveRiskReward: Double?
    /// Signed progress from `entryMid` toward `tp1` (`0.0` at `entryMid`, `1.0` at `tp1`, negative on adverse side).
    public let entryToTP1Progress: Double?
    /// Adverse drawdown fraction (`0.0` inside/favorable to entry zone, `1.0` at stop loss).
    public let entryToSLDrawdown: Double?
    public let isPriceInsideEntryZone: Bool
    /// `true` when validity timer is paused for a closed TradFi weekend/holiday/rollover session.
    public let isTimerPausedForMarketClose: Bool
    /// Exact UTC epoch of next TradFi market reopen when `isTimerPausedForMarketClose == true`.
    public let nextSessionOpenEpochSeconds: TimeInterval?
    /// Human-readable countdown or paused-session label (e.g., `"Paused · Market Closed (Resumes Sun 17:00 ET)"`).
    public let sessionCountdownLabel: String?

    public init(
        status: TradeValidityStatus,
        primaryReason: String,
        primaryReasonCode: TradeValidityReasonCode,
        secondaryReasons: [String] = [],
        signalAnchorEpochSeconds: TimeInterval,
        validityWindowSeconds: TimeInterval,
        expiresAtEpochSeconds: TimeInterval,
        ageSeconds: TimeInterval,
        remainingSeconds: TimeInterval,
        remainingFraction: Double,
        livePrice: Double? = nil,
        quoteAgeSeconds: TimeInterval? = nil,
        liveRiskReward: Double? = nil,
        entryToTP1Progress: Double? = nil,
        entryToSLDrawdown: Double? = nil,
        isPriceInsideEntryZone: Bool = false,
        isTimerPausedForMarketClose: Bool = false,
        nextSessionOpenEpochSeconds: TimeInterval? = nil,
        sessionCountdownLabel: String? = nil
    ) {
        self.status = status
        self.primaryReason = primaryReason
        self.primaryReasonCode = primaryReasonCode
        self.secondaryReasons = secondaryReasons
        self.signalAnchorEpochSeconds = signalAnchorEpochSeconds
        self.validityWindowSeconds = validityWindowSeconds
        self.expiresAtEpochSeconds = expiresAtEpochSeconds
        self.ageSeconds = ageSeconds
        self.remainingSeconds = remainingSeconds
        self.remainingFraction = remainingFraction
        self.livePrice = livePrice
        self.quoteAgeSeconds = quoteAgeSeconds
        self.liveRiskReward = liveRiskReward
        self.entryToTP1Progress = entryToTP1Progress
        self.entryToSLDrawdown = entryToSLDrawdown
        self.isPriceInsideEntryZone = isPriceInsideEntryZone
        self.isTimerPausedForMarketClose = isTimerPausedForMarketClose
        self.nextSessionOpenEpochSeconds = (nextSessionOpenEpochSeconds?.isFinite == true && nextSessionOpenEpochSeconds! > 0)
            ? nextSessionOpenEpochSeconds
            : nil
        self.sessionCountdownLabel = sessionCountdownLabel
    }

    enum CodingKeys: String, CodingKey {
        case status, primaryReason, primaryReasonCode, secondaryReasons
        case signalAnchorEpochSeconds, validityWindowSeconds, expiresAtEpochSeconds
        case ageSeconds, remainingSeconds, remainingFraction
        case livePrice, quoteAgeSeconds, liveRiskReward
        case entryToTP1Progress, entryToSLDrawdown, isPriceInsideEntryZone
        case isTimerPausedForMarketClose, nextSessionOpenEpochSeconds, sessionCountdownLabel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            status: try c.decode(TradeValidityStatus.self, forKey: .status),
            primaryReason: try c.decode(String.self, forKey: .primaryReason),
            primaryReasonCode: try c.decode(TradeValidityReasonCode.self, forKey: .primaryReasonCode),
            secondaryReasons: (try? c.decodeIfPresent([String].self, forKey: .secondaryReasons)) ?? [],
            signalAnchorEpochSeconds: try c.decode(TimeInterval.self, forKey: .signalAnchorEpochSeconds),
            validityWindowSeconds: try c.decode(TimeInterval.self, forKey: .validityWindowSeconds),
            expiresAtEpochSeconds: try c.decode(TimeInterval.self, forKey: .expiresAtEpochSeconds),
            ageSeconds: try c.decode(TimeInterval.self, forKey: .ageSeconds),
            remainingSeconds: try c.decode(TimeInterval.self, forKey: .remainingSeconds),
            remainingFraction: try c.decode(Double.self, forKey: .remainingFraction),
            livePrice: try c.decodeIfPresent(Double.self, forKey: .livePrice),
            quoteAgeSeconds: try c.decodeIfPresent(TimeInterval.self, forKey: .quoteAgeSeconds),
            liveRiskReward: try c.decodeIfPresent(Double.self, forKey: .liveRiskReward),
            entryToTP1Progress: try c.decodeIfPresent(Double.self, forKey: .entryToTP1Progress),
            entryToSLDrawdown: try c.decodeIfPresent(Double.self, forKey: .entryToSLDrawdown),
            isPriceInsideEntryZone: (try? c.decodeIfPresent(Bool.self, forKey: .isPriceInsideEntryZone)) ?? false,
            isTimerPausedForMarketClose: (try? c.decodeIfPresent(Bool.self, forKey: .isTimerPausedForMarketClose)) ?? false,
            nextSessionOpenEpochSeconds: try c.decodeIfPresent(TimeInterval.self, forKey: .nextSessionOpenEpochSeconds),
            sessionCountdownLabel: try c.decodeIfPresent(String.self, forKey: .sessionCountdownLabel)
        )
    }

    public var isExpired: Bool {
        remainingSeconds <= 0
    }
}

/// Pure, deterministic, non-mutating evaluator computing live "Can I take this trade right now?" status
/// on top of an immutable closed-candle `TradeSignal`.
public enum TradeValidityEvaluator {
    /// Hard fill-window expiry duration aligned 1:1 with `PassiveOutcomeEvaluator.defaultFillWindowBars`
    /// and `SignalJournalEngine.pendingExpirySeconds`:
    /// - `15m`: 4h (16 bars)
    /// - `30m`: 6h (12 bars)
    /// - `1H`: 12h (12 bars)
    /// - `4H`: 24h (6 bars)
    /// - `1D`: 72h (3 bars)
    public static func validityWindowSeconds(for timeframe: Timeframe) -> TimeInterval {
        Double(PassiveOutcomeEvaluator.defaultFillWindowBars(for: timeframe)) * timeframe.seconds
    }

    /// Optimal fresh-entry window (`3 / 3 / 3 / 2 / 1` trading bars). Setups beyond this age that remain
    /// inside `validityWindowSeconds` surface `.cautionRisk` (aging setup) rather than premature hard `.expired`.
    public static func freshActionWindowSeconds(for timeframe: Timeframe) -> TimeInterval {
        switch timeframe {
        case .m15: return 2_700.0
        case .m30: return 5_400.0
        case .h1: return 10_800.0
        case .h4: return 28_800.0
        case .d1: return 86_400.0
        }
    }

    /// Computes exact cumulative open-session trading seconds between `startEpoch` and `endEpoch`
    /// using `SessionCalendar` / `MarketHolidayCalendar` so TradFi weekend, holiday, and equity overnight
    /// closures never falsely expire active setups.
    public static func openSessionElapsedSeconds(
        symbol: String,
        marketClass: MarketClass,
        from startEpoch: TimeInterval,
        to endEpoch: TimeInterval
    ) -> TimeInterval {
        guard startEpoch.isFinite, endEpoch.isFinite, endEpoch > startEpoch else { return 0.0 }
        if marketClass == .crypto {
            return endEpoch - startEpoch
        }

        let resolvedAsset = WatchlistDefaults.descriptor(for: symbol)
        let upper = symbol.uppercased()
        let isFallbackETF = (marketClass == .indices) && (upper == "SPY" || upper == "QQQ")

        func isSessionOpen(at epoch: TimeInterval) -> Bool {
            if let asset = resolvedAsset {
                return SessionCalendar.sessionStatus(asset: asset, at: epoch).isOpen
            }
            return MarketHolidayCalendar.sessionStatus(
                marketClass: marketClass,
                isUSCashEquityETF: isFallbackETF,
                at: epoch
            ).isOpen
        }

        // All NYSE/CME/FX session open/close & DST boundaries lie on exact 30-minute (1,800s) multiples.
        // Cap exact integration at 30 calendar days (well past max 3-day 1D fill window) to bound CPU cost.
        let step: TimeInterval = 1_800.0
        let maxExactEnd = min(endEpoch, startEpoch + 30.0 * 86_400.0)
        var cursor = startEpoch
        var openSeconds = 0.0

        while cursor < maxExactEnd {
            let nextBoundary = (floor(cursor / step) + 1.0) * step
            let segEnd = min(maxExactEnd, nextBoundary)
            let segLen = segEnd - cursor
            if segLen > 0 {
                let midpoint = cursor + segLen * 0.5
                if isSessionOpen(at: midpoint) {
                    openSeconds += segLen
                }
            }
            cursor = segEnd
        }

        if endEpoch > maxExactEnd {
            // Beyond 30 calendar days, estimate remaining open seconds conservatively so overdue stays monotonic.
            let extraDays = (endEpoch - maxExactEnd) / 86_400.0
            let isCashEquity = (marketClass == .stocks) || isFallbackETF
            let openPerDay: Double = isCashEquity ? 23_400.0 : 82_800.0
            openSeconds += extraDays * (5.0 / 7.0) * openPerDay
        }
        return openSeconds
    }

    /// Resolves macro-exposed currencies for a signal (using `WatchlistDefaults` when known,
    /// with deterministic fallback for custom/non-watchlist symbols).
    public static func resolvedExposedCurrencies(for signal: TradeSignal) -> Set<String> {
        if let desc = WatchlistDefaults.descriptor(for: signal.symbol) {
            return desc.exposedMacroCurrencies
        }
        switch signal.marketClass {
        case .crypto, .indices, .stocks:
            return ["USD"]
        case .metals:
            return ["USD", "XAU"]
        case .forex:
            let parts = signal.symbol
                .uppercased()
                .split(separator: "/")
                .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { $0.count == 3 }
            if parts.count == 2 {
                return Set(parts)
            }
            return ["USD"]
        }
    }

    /// Formats a non-negative duration into compact institutional text (`45s`, `12m`, `1h 20m`, `2d 3h`).
    public static func formatCompactDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0m" }
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 {
            return "\(total)s"
        }
        let days = total / 86_400
        let hours = (total % 86_400) / 3_600
        let minutes = (total % 3_600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h \(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// Computes a session-aware countdown snapshot for TradFi cards and journal runners.
    /// Pauses non-crypto countdowns cleanly during weekends, rollovers, and holidays with exact ET reopen label.
    public static func sessionCountdown(
        symbol: String,
        marketClass: MarketClass,
        isUSCashEquityETF: Bool? = nil,
        remainingValiditySeconds: TimeInterval,
        nowEpochSeconds: TimeInterval,
        isMarketOpenOverride: Bool? = nil,
        marketClosedReasonOverride: String? = nil
    ) -> SessionCountdownSnapshot {
        let upper = symbol.uppercased()
        let resolvedETF = isUSCashEquityETF
            ?? WatchlistDefaults.descriptor(for: symbol)?.isCashEquityETF
            ?? (marketClass == .indices && (upper == "SPY" || upper == "QQQ"))
        let safeNow = nowEpochSeconds.isFinite ? nowEpochSeconds : 0.0
        let calStatus = MarketHolidayCalendar.sessionStatus(
            marketClass: marketClass,
            isUSCashEquityETF: resolvedETF,
            at: safeNow
        )
        let isOpen = isMarketOpenOverride ?? calStatus.isOpen
        let clampedRemaining = max(0.0, remainingValiditySeconds.isFinite ? remainingValiditySeconds : 0.0)

        if marketClass != .crypto && !isOpen {
            let nextOpen = MarketHolidayCalendar.nextSessionOpen(
                marketClass: marketClass,
                isUSCashEquityETF: resolvedETF,
                after: safeNow
            )
            let secsUntil = nextOpen.map { max(0.0, $0 - safeNow) }
            let reason = marketClosedReasonOverride ?? calStatus.closedReason
            let label: String
            if let nextOpen {
                label = "Paused · Market Closed (Resumes \(MarketHolidayCalendar.formatNextReopenLabel(epochSeconds: nextOpen)))"
            } else {
                label = "Paused · Market Closed"
            }
            return SessionCountdownSnapshot(
                isPausedForMarketClose: true,
                closedReason: reason,
                nextSessionOpenEpochSeconds: nextOpen,
                secondsUntilReopen: secsUntil,
                remainingValiditySeconds: clampedRemaining,
                label: label
            )
        }

        let label = clampedRemaining > 0.0 ? "\(formatCompactDuration(clampedRemaining)) left" : "Expired"
        return SessionCountdownSnapshot(
            isPausedForMarketClose: false,
            closedReason: nil,
            nextSessionOpenEpochSeconds: nil,
            secondsUntilReopen: nil,
            remainingValiditySeconds: clampedRemaining,
            label: label
        )
    }

    /// Evaluates live trade validity in strict priority order:
    /// 1. Non-quote hard `Invalid · Do Not Trade` (resolved journal/outcome, crisis/reduce, market closed,
    ///    high-impact exact-clock pre-news blackout OR post-news whipsaw even before `actual` publishes,
    ///    timer expired, missing levels / neutral direction)
    /// 2. `Price Stale` (untracked outside 8-symbol cap, missing/invalid quote, stale > maxQuoteStalenessSeconds)
    /// 3. Quote-based hard `Invalid · Do Not Trade` (SL breached, TP1 reached, chased >= 60% or live R:R < 0.80)
    /// 4. `Wait · Pullback` (moved >= 30% past entry toward TP1 or live R:R degraded below floor)
    /// 5. `Caution · Risk` (adverse drawdown > 50%, medium news window, high news in (blackout, 45m],
    ///    high-vol regime, non-crypto off-session, late timer <= 25%, AI Judge caution)
    /// 6. `Valid · Take Now`
    public static func evaluate(
        signal: TradeSignal,
        context: TradeValidityContext
    ) -> TradeValidityAssessment {
        let anchor: TimeInterval = (signal.barCloseEpochSeconds.isFinite && signal.barCloseEpochSeconds > 0)
            ? signal.barCloseEpochSeconds
            : signal.generatedAtEpochSeconds
        let window = validityWindowSeconds(for: signal.timeframe)
        let freshWindow = freshActionWindowSeconds(for: signal.timeframe)
        let now = context.nowEpochSeconds.isFinite ? context.nowEpochSeconds : anchor
        let upperSymbol = signal.symbol.uppercased()
        let isUSCashEquity = (signal.marketClass == .stocks)
            || (signal.marketClass == .indices && (upperSymbol == "SPY" || upperSymbol == "QQQ"))

        let ageSeconds: TimeInterval
        let expiresAt: TimeInterval
        if let explicitBars = context.closedBarsSinceSignal, explicitBars >= 0 {
            ageSeconds = Double(explicitBars) * signal.timeframe.seconds
            expiresAt = now + (window - ageSeconds)
        } else if signal.marketClass == .crypto {
            ageSeconds = max(0.0, now - anchor)
            expiresAt = anchor + window
        } else {
            let rawWallElapsed = max(0.0, now - anchor)
            let openElapsed = openSessionElapsedSeconds(
                symbol: signal.symbol,
                marketClass: signal.marketClass,
                from: anchor,
                to: now
            )
            if signal.timeframe == .d1 && isUSCashEquity {
                // US Cash Equity 1D bar = 6.5h (23,400s) RTH session
                ageSeconds = (openElapsed / 23_400.0) * 86_400.0
                expiresAt = now + (window - ageSeconds)
            } else {
                ageSeconds = openElapsed
                let closedGap = max(0.0, rawWallElapsed - openElapsed)
                expiresAt = anchor + window + closedGap
            }
        }
        let remainingSeconds = window - ageSeconds
        let remainingFraction = max(0.0, min(1.0, remainingSeconds / window))
        let exposed = context.exposedMacroCurrencies ?? resolvedExposedCurrencies(for: signal)

        let countdownSnap = sessionCountdown(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            isUSCashEquityETF: isUSCashEquity,
            remainingValiditySeconds: remainingSeconds,
            nowEpochSeconds: now,
            isMarketOpenOverride: context.isMarketOpen,
            marketClosedReasonOverride: context.marketClosedReason
        )

        func makeAssessment(
            status: TradeValidityStatus,
            reason: String,
            code: TradeValidityReasonCode,
            secondary: [String] = [],
            livePrice: Double? = nil,
            quoteAge: TimeInterval? = nil,
            liveRR: Double? = nil,
            progress: Double? = nil,
            drawdown: Double? = nil,
            insideEntry: Bool = false
        ) -> TradeValidityAssessment {
            TradeValidityAssessment(
                status: status,
                primaryReason: reason,
                primaryReasonCode: code,
                secondaryReasons: secondary,
                signalAnchorEpochSeconds: anchor,
                validityWindowSeconds: window,
                expiresAtEpochSeconds: expiresAt,
                ageSeconds: ageSeconds,
                remainingSeconds: remainingSeconds,
                remainingFraction: remainingFraction,
                livePrice: livePrice,
                quoteAgeSeconds: quoteAge,
                liveRiskReward: liveRR,
                entryToTP1Progress: progress,
                entryToSLDrawdown: drawdown,
                isPriceInsideEntryZone: insideEntry,
                isTimerPausedForMarketClose: countdownSnap.isPausedForMarketClose,
                nextSessionOpenEpochSeconds: countdownSnap.nextSessionOpenEpochSeconds,
                sessionCountdownLabel: countdownSnap.label
            )
        }

        // MARK: - 1. Non-Quote Hard Invalidators (Checked BEFORE Quote Staleness)

        if let jStatus = context.linkedJournalStatus, let resolvedReason = resolvedJournalReason(jStatus) {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: resolvedReason,
                code: .linkedJournalResolved
            )
        }

        if let oStatus = context.linkedOutcomeStatus, let outcomeReason = resolvedOutcomeReason(oStatus) {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: outcomeReason,
                code: .linkedOutcomeResolved
            )
        }

        if signal.regime == .crisis || context.activeRegimeOverride == .crisis {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "Crisis volatility regime active",
                code: .crisisRegime
            )
        }

        if signal.riskState == .reduce {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "Risk state reduced — stand aside",
                code: .riskStateReduce
            )
        }

        if !context.isMarketOpen {
            let reason: String
            if let suffix = context.marketClosedReason?.trimmingCharacters(in: .whitespacesAndNewlines),
               !suffix.isEmpty {
                reason = "Market closed · \(suffix)"
            } else {
                reason = "Market closed"
            }
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: reason,
                code: .marketClosed
            )
        }

        // High-impact exact-clock post-news whipsaw window (fires even before `actual` publishes or on Forex Factory fallback)
        if let postWhipsaw = MacroSurpriseEngine.postNewsWhipsaw(
            for: exposed,
            events: context.calendarEvents,
            nowEpochSeconds: now,
            whipsawMinutesAfter: context.postNewsWhipsawMinutes,
            minimumImportance: .high
        ) {
            let remMin = max(1, Int(ceil(postWhipsaw.remainingSeconds / 60.0)))
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "\(postWhipsaw.event.countryCode) \(postWhipsaw.event.name) just released · Post-news whipsaw (\(remMin)m left)",
                code: .highImpactPostNewsWhipsaw
            )
        }

        // High-impact exact-clock pre-news blackout window
        if let preBlackoutEvent = upcomingExactEvent(
            for: exposed,
            events: context.calendarEvents,
            nowEpochSeconds: now,
            minMinutesAhead: 0,
            maxMinutesAhead: max(0, context.preNewsBlackoutMinutes),
            exactImportance: .high
        ) {
            let mins = max(1, Int(ceil((preBlackoutEvent.scheduledEpochSeconds - now) / 60.0)))
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "\(preBlackoutEvent.countryCode) \(preBlackoutEvent.name) in \(mins)m · Pre-news blackout",
                code: .highImpactPreNewsBlackout
            )
        }

        // Timeframe validity window expiry (strictly anchored to closed signal candle)
        if remainingSeconds <= 0 {
            let overdue = abs(remainingSeconds)
            let reason = overdue >= 60.0
                ? "Validity expired \(formatCompactDuration(overdue)) ago"
                : "Validity window expired"
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: reason,
                code: .expired
            )
        }

        // Missing or invalid levels / neutral direction
        guard signal.direction != .neutral,
              let lv = signal.levels,
              isLevelGeometryValid(lv, direction: signal.direction)
        else {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "No actionable trade levels",
                code: .missingLevelsOrNeutral
            )
        }

        // MARK: - 2. Price Stale / Untracked Check (NEVER falsely show Valid or false SL/TP hit)

        guard context.isLiveFeedTracked else {
            return makeAssessment(
                status: .priceStale,
                reason: "Outside live price feed (8-symbol cap)",
                code: .liveFeedUntracked
            )
        }

        guard let quote = context.liveQuotePrice,
              quote.isFinite,
              quote > 0,
              let quoteEpoch = context.liveQuoteEpochSeconds,
              quoteEpoch.isFinite
        else {
            return makeAssessment(
                status: .priceStale,
                reason: "Live quote unavailable",
                code: .quoteMissing
            )
        }

        let quoteAge = now - quoteEpoch
        if quoteEpoch > now + 15.0 {
            return makeAssessment(
                status: .priceStale,
                reason: "Live quote timestamp out of sync",
                code: .quoteStale,
                quoteAge: quoteAge
            )
        }

        let stalenessLimit = (context.maxQuoteStalenessSeconds.isFinite && context.maxQuoteStalenessSeconds > 0)
            ? context.maxQuoteStalenessSeconds
            : 60.0
        if quoteAge > stalenessLimit {
            return makeAssessment(
                status: .priceStale,
                reason: "Live quote stale (\(formatCompactDuration(quoteAge)) old)",
                code: .quoteStale,
                quoteAge: quoteAge
            )
        }

        // MARK: - 3. Quote-Based Hard Invalidators (Fresh, Tracked Quote)

        let clampedQuoteAge = max(0.0, quoteAge)
        let zoneLow = min(lv.entryLow, lv.entryHigh)
        let zoneHigh = max(lv.entryLow, lv.entryHigh)
        let isInsideEntry = (quote >= zoneLow && quote <= zoneHigh)

        let isSLBreached: Bool
        let isTP1Reached: Bool
        switch signal.direction {
        case .long:
            isSLBreached = quote <= lv.stopLoss
            isTP1Reached = quote >= lv.tp1
        case .short:
            isSLBreached = quote >= lv.stopLoss
            isTP1Reached = quote <= lv.tp1
        case .neutral:
            isSLBreached = false
            isTP1Reached = false
        }

        if isSLBreached {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "Stop loss breached",
                code: .stopLossBreached,
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: 0.0,
                drawdown: 1.0,
                insideEntry: isInsideEntry
            )
        }

        if isTP1Reached {
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "TP1 target already reached",
                code: .tp1AlreadyReached,
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: 0.0,
                progress: 1.0,
                drawdown: 0.0,
                insideEntry: isInsideEntry
            )
        }

        let rewardSpan = (signal.direction == .long) ? (lv.tp1 - lv.entryMid) : (lv.entryMid - lv.tp1)
        let favorableMove = (signal.direction == .long) ? (quote - lv.entryMid) : (lv.entryMid - quote)
        let progress: Double = (rewardSpan > 1e-12) ? (favorableMove / rewardSpan) : 0.0

        let liveReward = abs(lv.tp1 - quote)
        let liveRisk = abs(quote - lv.stopLoss)
        let liveRR: Double = (liveRisk > 1e-12) ? (liveReward / liveRisk) : 0.0

        let drawdown: Double
        switch signal.direction {
        case .long:
            if quote < zoneLow {
                let slSpan = zoneLow - lv.stopLoss
                drawdown = slSpan > 1e-12 ? (zoneLow - quote) / slSpan : 1.0
            } else {
                drawdown = 0.0
            }
        case .short:
            if quote > zoneHigh {
                let slSpan = lv.stopLoss - zoneHigh
                drawdown = slSpan > 1e-12 ? (quote - zoneHigh) / slSpan : 1.0
            } else {
                drawdown = 0.0
            }
        case .neutral:
            drawdown = 0.0
        }

        if progress >= 0.60 {
            let pct = Int((progress * 100.0).rounded())
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: "Chased too far (\(pct)% to TP1)",
                code: .chasedTooFar,
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: liveRR,
                progress: progress,
                drawdown: drawdown,
                insideEntry: isInsideEntry
            )
        }

        if liveRR < 0.80 {
            let rrText = String(format: "1:%.2f", liveRR)
            let reason = favorableMove > 0
                ? "Chased past entry · Live R:R \(rrText)"
                : "Live R:R \(rrText) below 1:0.80 minimum"
            return makeAssessment(
                status: .invalidDoNotTrade,
                reason: reason,
                code: .chasedTooFar,
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: liveRR,
                progress: progress,
                drawdown: drawdown,
                insideEntry: isInsideEntry
            )
        }

        // MARK: - 4 & 5. Compute Risk Cautions BEFORE Wait · Pullback so cautions are NEVER hidden

        let plannedRiskSpan = EntryFillPolicy.plannedRisk(entryPrice: lv.entryMid, stopLoss: lv.stopLoss)
        let adverseTolerance = EntryFillPolicy.adverseToleranceFraction * plannedRiskSpan
        let isBeyondAdverseTolerance: Bool
        switch signal.direction {
        case .long:
            let adverseFloor = max(zoneLow - adverseTolerance, lv.stopLoss.nextUp)
            isBeyondAdverseTolerance = quote < adverseFloor
        case .short:
            let adverseCeiling = min(zoneHigh + adverseTolerance, lv.stopLoss.nextDown)
            isBeyondAdverseTolerance = quote > adverseCeiling
        case .neutral:
            isBeyondAdverseTolerance = false
        }

        var cautions: [(code: TradeValidityReasonCode, text: String)] = []

        if isBeyondAdverseTolerance || drawdown > 0.50 {
            let ddPct = Int((drawdown * 100.0).rounded())
            let ddReason = drawdown > 0.50
                ? "Price \(ddPct)% toward stop loss (beyond 0.10R adverse band)"
                : "Price past 0.10R adverse entry tolerance (\(ddPct)% toward SL)"
            cautions.append((.adverseDrawdown, ddReason))
        }

        // Medium-impact exact-clock macro event within [-preNewsBlackoutMinutes, +postNewsWhipsawMinutes]
        if let medPost = exactPostNewsEvent(
            for: exposed,
            events: context.calendarEvents,
            nowEpochSeconds: now,
            whipsawMinutesAfter: context.postNewsWhipsawMinutes,
            exactImportance: .medium
        ) {
            cautions.append((.mediumImpactNewsWindow, "\(medPost.countryCode) \(medPost.name) just released · Medium impact"))
        } else if let medPre = upcomingExactEvent(
            for: exposed,
            events: context.calendarEvents,
            nowEpochSeconds: now,
            minMinutesAhead: 0,
            maxMinutesAhead: max(0, context.preNewsBlackoutMinutes),
            exactImportance: .medium
        ) {
            let mins = max(1, Int(ceil((medPre.scheduledEpochSeconds - now) / 60.0)))
            cautions.append((.mediumImpactNewsWindow, "\(medPre.countryCode) \(medPre.name) in \(mins)m · Medium impact"))
        }

        // High-impact exact-clock event approaching in (preNewsBlackoutMinutes, 45m]
        let blackoutMins = max(0, context.preNewsBlackoutMinutes)
        if blackoutMins < 45,
           let highSoon = upcomingExactEvent(
               for: exposed,
               events: context.calendarEvents,
               nowEpochSeconds: now,
               minMinutesAhead: blackoutMins,
               maxMinutesAhead: 45,
               exactImportance: .high
           ) {
            let mins = max(1, Int(ceil((highSoon.scheduledEpochSeconds - now) / 60.0)))
            cautions.append((.highImpactNewsApproaching, "\(highSoon.countryCode) \(highSoon.name) in \(mins)m"))
        }

        if signal.regime == .highVol || context.activeRegimeOverride == .highVol {
            cautions.append((.highVolatilityRegime, "High-volatility regime — size down"))
        }

        let liveKillzone = SessionCalendar.killzone(for: signal.marketClass, at: now)
        if liveKillzone == .offSession && signal.marketClass != .crypto {
            cautions.append((.offSessionLiquidity, "Off-session liquidity — wider spreads"))
        }

        if remainingFraction <= 0.25 {
            cautions.append((.lateValidityTimer, "Late in validity window (\(formatCompactDuration(remainingSeconds)) left)"))
        } else if ageSeconds >= freshWindow {
            cautions.append((.lateValidityTimer, "Aging setup — \(formatCompactDuration(remainingSeconds)) left in fill window"))
        }

        if signal.aiJudgment != nil && !signal.aiConfirmed {
            cautions.append((.aiJudgeCaution, "AI Judge flagged caution"))
        }

        // MARK: - 4. Wait · Pullback (preserving all Priority-5 risk cautions in secondaryReasons)

        let isPastEntryFavorably: Bool
        switch signal.direction {
        case .long: isPastEntryFavorably = quote > zoneHigh
        case .short: isPastEntryFavorably = quote < zoneLow
        case .neutral: isPastEntryFavorably = false
        }

        let plannedRR: Double = (lv.riskRewardRatio.isFinite && lv.riskRewardRatio > 0)
            ? lv.riskRewardRatio
            : (plannedRiskSpan > 1e-12 ? rewardSpan / plannedRiskSpan : 2.0)
        let minRRConfig = (context.configuredMinimumRiskReward.isFinite && context.configuredMinimumRiskReward > 0)
            ? context.configuredMinimumRiskReward
            : 2.0
        let waitRRFloor = max(1.2, min(minRRConfig * 0.75, plannedRR * 0.65))

        if isPastEntryFavorably && progress >= 0.30 {
            let pct = Int((progress * 100.0).rounded())
            return makeAssessment(
                status: .waitPullback,
                reason: "Price moved \(pct)% to TP1 — wait for pullback",
                code: .movedTowardTP1,
                secondary: cautions.map(\.text),
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: liveRR,
                progress: progress,
                drawdown: drawdown,
                insideEntry: isInsideEntry
            )
        }

        if isPastEntryFavorably && liveRR < waitRRFloor {
            let rrText = String(format: "1:%.2f", liveRR)
            return makeAssessment(
                status: .waitPullback,
                reason: "Live R:R degraded to \(rrText) — wait for pullback",
                code: .degradedRiskReward,
                secondary: cautions.map(\.text),
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: liveRR,
                progress: progress,
                drawdown: drawdown,
                insideEntry: isInsideEntry
            )
        }

        // MARK: - 5. Caution · Risk

        if let firstCaution = cautions.first {
            let secondary = Array(cautions.dropFirst().map(\.text))
            return makeAssessment(
                status: .cautionRisk,
                reason: firstCaution.text,
                code: firstCaution.code,
                secondary: secondary,
                livePrice: quote,
                quoteAge: clampedQuoteAge,
                liveRR: liveRR,
                progress: progress,
                drawdown: drawdown,
                insideEntry: isInsideEntry
            )
        }

        // MARK: - 6. Valid · Take Now

        let rrText = String(format: "1:%.2f", liveRR)
        let validReason: String
        if isInsideEntry {
            validReason = "Inside entry zone · R:R \(rrText)"
        } else if drawdown > 0 {
            validReason = "Near entry (better price) · R:R \(rrText)"
        } else {
            validReason = "Near entry zone · R:R \(rrText)"
        }

        return makeAssessment(
            status: .validTakeNow,
            reason: validReason,
            code: .cleanEntryWindow,
            livePrice: quote,
            quoteAge: clampedQuoteAge,
            liveRR: liveRR,
            progress: progress,
            drawdown: drawdown,
            insideEntry: isInsideEntry
        )
    }

    // MARK: - Private Helpers

    private static func resolvedJournalReason(_ status: JournalTradeStatus) -> String? {
        switch status {
        case .pending, .live:
            return nil
        case .winTP2:
            return "Journal trade already won (TP2 hit)"
        case .winTP1:
            return "Journal trade already won (TP1 hit)"
        case .winTrackingTP2:
            return "TP1 already hit in journal (runner active)"
        case .loss:
            return "Journal trade already stopped out (SL hit)"
        case .expired:
            return "Journal setup expired before entry"
        }
    }

    private static func resolvedOutcomeReason(_ status: SignalOutcomeStatus) -> String? {
        switch status {
        case .pending, .open:
            return nil
        case .hitTP2:
            return "Outcome already resolved (TP2 hit)"
        case .hitTP1:
            return "Outcome already resolved (TP1 hit)"
        case .hitSL:
            return "Outcome already resolved (SL hit)"
        case .invalidated:
            return "Setup invalidated before entry fill"
        case .notFilled:
            return "Fill window closed without entry"
        case .expired:
            return "Setup outcome expired"
        }
    }

    private static func isLevelGeometryValid(_ lv: TradeLevels, direction: TradeDirection) -> Bool {
        guard lv.entryLow.isFinite, lv.entryHigh.isFinite, lv.entryMid.isFinite,
              lv.stopLoss.isFinite, lv.tp1.isFinite,
              lv.entryLow > 0, lv.entryHigh > 0, lv.entryMid > 0,
              lv.stopLoss > 0, lv.tp1 > 0
        else {
            return false
        }
        let zoneLow = min(lv.entryLow, lv.entryHigh)
        let zoneHigh = max(lv.entryLow, lv.entryHigh)
        switch direction {
        case .long:
            return lv.stopLoss < zoneLow && zoneLow <= zoneHigh && zoneHigh < lv.tp1
                && lv.stopLoss < lv.entryMid && lv.entryMid < lv.tp1
        case .short:
            return lv.tp1 < zoneLow && zoneLow <= zoneHigh && zoneHigh < lv.stopLoss
                && lv.tp1 < lv.entryMid && lv.entryMid < lv.stopLoss
        case .neutral:
            return false
        }
    }

    private static func upcomingExactEvent(
        for exposedCurrencies: Set<String>,
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        minMinutesAhead: Int,
        maxMinutesAhead: Int,
        exactImportance: MacroImportance
    ) -> EconomicEvent? {
        guard maxMinutesAhead > minMinutesAhead, !exposedCurrencies.isEmpty else { return nil }
        let minSec = Double(minMinutesAhead * 60)
        let maxSec = Double(maxMinutesAhead * 60)
        return events
            .filter { ev in
                let delta = ev.scheduledEpochSeconds - nowEpochSeconds
                let passesLowerBound = (minMinutesAhead == 0) ? (delta >= 0.0) : (delta > minSec)
                return ev.isExactClock &&
                    !ev.isPublished &&
                    ev.importance == exactImportance &&
                    exposedCurrencies.contains(ev.currency) &&
                    ev.scheduledEpochSeconds.isFinite &&
                    passesLowerBound &&
                    delta <= maxSec
            }
            .min { $0.scheduledEpochSeconds < $1.scheduledEpochSeconds }
    }

    private static func exactPostNewsEvent(
        for exposedCurrencies: Set<String>,
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        whipsawMinutesAfter: Int,
        exactImportance: MacroImportance
    ) -> EconomicEvent? {
        guard whipsawMinutesAfter > 0, !exposedCurrencies.isEmpty else { return nil }
        let windowSec = Double(whipsawMinutesAfter * 60)
        return events
            .filter { ev in
                ev.isExactClock &&
                ev.importance == exactImportance &&
                exposedCurrencies.contains(ev.currency) &&
                ev.scheduledEpochSeconds.isFinite &&
                nowEpochSeconds >= ev.scheduledEpochSeconds &&
                (nowEpochSeconds - ev.scheduledEpochSeconds) <= windowSec
            }
            .max { $0.scheduledEpochSeconds < $1.scheduledEpochSeconds }
    }
}
