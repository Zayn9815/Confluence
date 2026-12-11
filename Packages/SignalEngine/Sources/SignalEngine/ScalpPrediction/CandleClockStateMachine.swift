import Foundation

// MARK: - Candle-Clock Phase & Confirmation Stamp

public enum CandleClockPhase: String, Codable, Sendable, Equatable, Hashable {
    /// First 0s ..< 1.5s of a new UTC bar while the exchange seals B_{t-1}
    /// (bypassed immediately if Binance WS delivers `isCandleClosed == true`).
    case settlementHold = "settlement_hold"
    /// First <= 25% of the bar (1m: 1.5..15s, 3m: 1.5..45s, 5m: 1.5..75s).
    /// Both IMMEDIATE and WAIT FOR MARGIN entries are active into B_t.
    case earlyBarEntry = "early_bar_entry"
    /// > 25% up to cutoff (1m: 15..21s [35%], 3m: 45..63s [35%], 5m: 75..120s [40%]).
    /// No market chasing; WAIT FOR MARGIN entries only.
    case midBarPullbackOnly = "mid_bar_pullback_only"
    /// Past entry cutoff until pre-close prep (1m: 21..48s, 3m: 63..165s, 5m: 120..285s).
    /// Entry into B_t is locked out; display countdown to B_{t+1}.
    case lateBarLockout = "late_bar_lockout"
    /// Final 12s on 1m (48..<60s) and final 15s on 3m/5m (165..<180s / 285..<300s).
    /// Pre-fetch HTF/OrderFlow and emit ARMED PREVIEW using native formingCandle.
    case preClosePrep = "pre_close_prep"

    public var displayLabel: String {
        switch self {
        case .settlementHold: return "Settling Bar"
        case .earlyBarEntry: return "Early Entry"
        case .midBarPullbackOnly: return "Pullback Only"
        case .lateBarLockout: return "Entry Locked"
        case .preClosePrep: return "Pre-Close Prep"
        }
    }
}

public enum ScalpConfirmationStamp: String, Codable, Sendable, Equatable, Hashable {
    case armedPreview = "ARMED PREVIEW"
    case confirmed = "CONFIRMED"
    case aborted = "ABORTED"
    case liveWindow = "LIVE"
    case lockedOut = "LOCKED"
}

public struct CandleClockSnapshot: Codable, Sendable, Equatable, Hashable {
    public let timeframe: Timeframe
    public let serverNowEpochSeconds: TimeInterval
    public let barOpenEpochSeconds: TimeInterval
    public let barCloseEpochSeconds: TimeInterval
    public let elapsedSeconds: TimeInterval
    public let remainingSeconds: TimeInterval
    public let elapsedFraction: Double
    public let phase: CandleClockPhase
    public let settlementHoldSeconds: TimeInterval
    public let earlyEntryEndSeconds: TimeInterval
    public let cutoffSeconds: TimeInterval
    public let preClosePrepStartSeconds: TimeInterval
    public let didReceiveBarCloseEvent: Bool

    public init(
        timeframe: Timeframe,
        serverNowEpochSeconds: TimeInterval,
        barOpenEpochSeconds: TimeInterval,
        barCloseEpochSeconds: TimeInterval,
        elapsedSeconds: TimeInterval,
        remainingSeconds: TimeInterval,
        elapsedFraction: Double,
        phase: CandleClockPhase,
        settlementHoldSeconds: TimeInterval,
        earlyEntryEndSeconds: TimeInterval,
        cutoffSeconds: TimeInterval,
        preClosePrepStartSeconds: TimeInterval,
        didReceiveBarCloseEvent: Bool
    ) {
        self.timeframe = timeframe
        self.serverNowEpochSeconds = serverNowEpochSeconds
        self.barOpenEpochSeconds = barOpenEpochSeconds
        self.barCloseEpochSeconds = barCloseEpochSeconds
        self.elapsedSeconds = elapsedSeconds
        self.remainingSeconds = remainingSeconds
        self.elapsedFraction = elapsedFraction
        self.phase = phase
        self.settlementHoldSeconds = settlementHoldSeconds
        self.earlyEntryEndSeconds = earlyEntryEndSeconds
        self.cutoffSeconds = cutoffSeconds
        self.preClosePrepStartSeconds = preClosePrepStartSeconds
        self.didReceiveBarCloseEvent = didReceiveBarCloseEvent
    }

    public var allowsImmediateEntry: Bool {
        phase == .earlyBarEntry
    }

    public var allowsMarginEntry: Bool {
        phase == .earlyBarEntry || phase == .midBarPullbackOnly
    }

    public var isArmedPreviewWindow: Bool {
        phase == .preClosePrep
    }

    public var isEntryLockedOut: Bool {
        phase == .lateBarLockout || phase == .settlementHold
    }

    /// Target bar open timestamp: current bar B_t during active/settlement phases,
    /// or upcoming bar B_{t+1} during lockout / pre-close prep.
    public var targetBarOpenEpochSeconds: TimeInterval {
        switch phase {
        case .settlementHold, .earlyBarEntry, .midBarPullbackOnly:
            return barOpenEpochSeconds
        case .lateBarLockout, .preClosePrep:
            return barCloseEpochSeconds
        }
    }

    public var targetBarCloseEpochSeconds: TimeInterval {
        targetBarOpenEpochSeconds + timeframe.seconds
    }

    /// Progress (`0.0 ... 1.0`) toward the bar's margin entry cutoff (`35%` on 1m/3m, `40%` on 5m).
    public var cutoffProgress: Double {
        guard cutoffSeconds > 0 else { return 1.0 }
        return min(1.0, max(0.0, elapsedSeconds / cutoffSeconds))
    }
}

// MARK: - Deterministic UTC Candle-Clock State Machine

/// Pure, deterministic UTC candle-clock state machine with exact non-overlapping boundaries
/// designed for single-iPhone execution timing across `1m | 3m | 5m`.
public enum CandleClockStateMachine {
    public static let defaultSettlementHoldSeconds: TimeInterval = 1.5

    /// Early-bar entry window upper bound (`25%` of bar duration): `1m = 15s`, `3m = 45s`, `5m = 75s`.
    public static func earlyEntryEndSeconds(for timeframe: Timeframe) -> TimeInterval {
        (timeframe.seconds * 0.25).rounded()
    }

    /// Entry cutoff fraction: `35%` on `1m / 3m`, `40%` on `5m`.
    public static func cutoffFraction(for timeframe: Timeframe) -> Double {
        switch timeframe {
        case .m1, .m3:
            return 0.35
        case .m5:
            return 0.40
        default:
            return 0.35
        }
    }

    /// Exact entry cutoff in seconds: `1m = 21s`, `3m = 63s`, `5m = 120s`.
    public static func cutoffSeconds(for timeframe: Timeframe) -> TimeInterval {
        (timeframe.seconds * cutoffFraction(for: timeframe)).rounded()
    }

    /// Pre-close prep lead time before `:00`: `12s` on `1m`, `15s` on `3m / 5m`.
    public static func preClosePrepLeadSeconds(for timeframe: Timeframe) -> TimeInterval {
        switch timeframe {
        case .m1:
            return 12.0
        case .m3, .m5:
            return 15.0
        default:
            return 15.0
        }
    }

    /// Exact start second of `preClosePrep`: `1m = 48s`, `3m = 165s`, `5m = 285s`.
    public static func preClosePrepStartSeconds(for timeframe: Timeframe) -> TimeInterval {
        max(cutoffSeconds(for: timeframe), timeframe.seconds - preClosePrepLeadSeconds(for: timeframe))
    }

    /// Evaluates the exact non-overlapping clock phase at `serverNowEpochSeconds` synced to UTC.
    ///
    /// Boundaries (for duration `T`):
    /// - `settlementHold`: `0.0 <= elapsed < 1.5` (unless `didReceiveBarCloseEvent == true`, waking immediately into `earlyBarEntry`)
    /// - `earlyBarEntry`: `1.5 <= elapsed <= 0.25 * T` (or `0.0 <= elapsed <= 0.25 * T` on WS close wake)
    /// - `midBarPullbackOnly`: `0.25 * T < elapsed <= cutoff` (`21s / 63s / 120s`)
    /// - `lateBarLockout`: `cutoff < elapsed < preClosePrepStart` (`48s / 165s / 285s`)
    /// - `preClosePrep`: `preClosePrepStart <= elapsed < T`
    public static func evaluate(
        timeframe: Timeframe,
        serverNowEpochSeconds: TimeInterval,
        didReceiveBarCloseEvent: Bool = false
    ) -> CandleClockSnapshot {
        let safeNow = serverNowEpochSeconds.isFinite ? serverNowEpochSeconds : 0.0
        let duration = max(timeframe.seconds, 60.0)
        let barOpen = floor(safeNow / duration) * duration
        let barClose = barOpen + duration
        // Clamp against floating-point drift at exact bucket boundaries
        let rawElapsed = safeNow - barOpen
        let elapsed = min(max(0.0, rawElapsed), max(0.0, duration - 1e-6))
        let remaining = max(0.0, barClose - safeNow)
        let fraction = min(1.0, max(0.0, elapsed / duration))

        let settleEnd = defaultSettlementHoldSeconds
        let earlyEnd = earlyEntryEndSeconds(for: timeframe)
        let cutoff = cutoffSeconds(for: timeframe)
        let prepStart = preClosePrepStartSeconds(for: timeframe)

        let phase: CandleClockPhase
        if elapsed < settleEnd && !didReceiveBarCloseEvent {
            phase = .settlementHold
        } else if elapsed <= earlyEnd {
            phase = .earlyBarEntry
        } else if elapsed <= cutoff {
            phase = .midBarPullbackOnly
        } else if elapsed < prepStart {
            phase = .lateBarLockout
        } else {
            phase = .preClosePrep
        }

        return CandleClockSnapshot(
            timeframe: timeframe,
            serverNowEpochSeconds: safeNow,
            barOpenEpochSeconds: barOpen,
            barCloseEpochSeconds: barClose,
            elapsedSeconds: elapsed,
            remainingSeconds: remaining,
            elapsedFraction: fraction,
            phase: phase,
            settlementHoldSeconds: settleEnd,
            earlyEntryEndSeconds: earlyEnd,
            cutoffSeconds: cutoff,
            preClosePrepStartSeconds: prepStart,
            didReceiveBarCloseEvent: didReceiveBarCloseEvent
        )
    }

    /// Reconciles an armed preview direction emitted during `preClosePrep` of `B_{t-1}`
    /// against the freshly sealed verdict for `B_t` at `:00`.
    public static func reconcilePreview(
        armedDirection: TradeDirection?,
        confirmedDirection: TradeDirection,
        hasHardVeto: Bool
    ) -> ScalpConfirmationStamp {
        guard !hasHardVeto, confirmedDirection != .neutral else {
            return armedDirection != nil ? .aborted : .lockedOut
        }
        if let armed = armedDirection, armed != .neutral {
            return armed == confirmedDirection ? .confirmed : .aborted
        }
        return .confirmed
    }
}
