import Foundation

// MARK: - 2-Stage Margin Watcher State

public enum ScalpMarginWatchState: Codable, Sendable, Equatable, Hashable {
    /// Armed and waiting for price to dip into `[marginBandLow, marginBandHigh]`.
    case waitingForZone
    /// Price has entered the margin band; tracking adverse `extremePrice` without firing into adverse velocity.
    case inMarginZone(extremePrice: Double)
    /// 2-stage bounce confirmed (`>= 0.07 * ATR` off extreme OR 2 consecutive favorable ticks inside cutoff).
    case marginRejectedTrigger(triggerPrice: Double)
    /// Price sliced `> 0.15 * ATR` past the far edge of the band or `>= 0.80 * ATR` adverse from open.
    case invalidatedTooDeep(breachPrice: Double)
    /// Price ran `>= 0.45 * ATR` favorably without dipping into the margin zone.
    case missedRunaway(peakPrice: Double)
    /// Bar elapsed past cutoff (`35%` on 1m/3m, `40%` on 5m) without triggering.
    case missedCutoff(elapsedSeconds: TimeInterval)

    public var isTerminal: Bool {
        switch self {
        case .waitingForZone, .inMarginZone:
            return false
        case .marginRejectedTrigger, .invalidatedTooDeep, .missedRunaway, .missedCutoff:
            return true
        }
    }

    public var isTriggered: Bool {
        if case .marginRejectedTrigger = self { return true }
        return false
    }

    public var isInvalidated: Bool {
        if case .invalidatedTooDeep = self { return true }
        return false
    }

    public var shortLabel: String {
        switch self {
        case .waitingForZone: return "Waiting for Margin"
        case .inMarginZone: return "In Margin Zone"
        case .marginRejectedTrigger: return "Margin Rejected · EXECUTE"
        case .invalidatedTooDeep: return "Invalidated"
        case .missedRunaway: return "Missed · Runaway"
        case .missedCutoff: return "Missed · Cutoff"
        }
    }
}

public struct ScalpMarginWatchTransition: Codable, Sendable, Equatable {
    public let previousState: ScalpMarginWatchState
    public let currentState: ScalpMarginWatchState
    public let didChangeState: Bool
    public let elapsedSeconds: TimeInterval
    public let cutoffProgress: Double

    public init(
        previousState: ScalpMarginWatchState,
        currentState: ScalpMarginWatchState,
        didChangeState: Bool,
        elapsedSeconds: TimeInterval,
        cutoffProgress: Double
    ) {
        self.previousState = previousState
        self.currentState = currentState
        self.didChangeState = didChangeState
        self.elapsedSeconds = elapsedSeconds
        self.cutoffProgress = cutoffProgress
    }
}

// MARK: - ScalpAntiFlipGuard (Pure Value-Type State Machine — Zero `await` Overhead)

/// Pure `Sendable` struct state machine locking direction for the active candle (zero mid-bar flipping)
/// and executing the 2-stage safety-margin tick trigger:
/// 1. `.waitingForZone`
/// 2. `.inMarginZone(extremePrice)` — touched `[marginBandLow, marginBandHigh]`; NEVER fires into adverse velocity.
/// 3. `.marginRejectedTrigger(triggerPrice)` — fires ONLY when price stalls/bounces `>= 0.07 * ATR` off `extremePrice`
///    OR prints `2` consecutive favorable ticks inside cutoff.
/// 4. `.invalidatedTooDeep` — cancels immediately if price slices `> 0.15 * ATR` past the far edge of the band
///    (or `>= 0.80 * ATR` adverse from open).
/// 5. `.missedRunaway` — cancels if price runs `>= 0.45 * ATR` favorably without dipping into margin.
/// 6. `.missedCutoff` — cancels after `35%` of bar elapsed (`1m = 21s`, `3m = 63s`) or `40%` (`5m = 120s`).
///
/// Synchronized externally by `LivePriceEngine` / `@MainActor` coordinator at the call site.
public struct ScalpAntiFlipGuard: Sendable, Codable, Equatable {
    public static let rejectionBounceATRMultiple: Double = 0.07
    public static let requiredConsecutiveFavorableTicks: Int = 2
    public static let invalidationPastBandATRMultiple: Double = 0.15
    public static let invalidationFromOpenATRMultiple: Double = 0.80
    public static let runawayCancelATRMultiple: Double = 0.45

    public let symbol: String
    public let timeframe: Timeframe
    /// Direction locked for the entire lifetime of `barOpenEpochSeconds` (never flips mid-bar).
    public let lockedDirection: TradeDirection
    public let barOpenEpochSeconds: TimeInterval
    public let barCloseEpochSeconds: TimeInterval
    public let barOpenPrice: Double
    public let atr7: Double
    public let marginBandLow: Double
    public let marginBandHigh: Double
    public let invalidationPrice: Double
    public let cutoffSeconds: TimeInterval

    public private(set) var state: ScalpMarginWatchState
    public private(set) var consecutiveFavorableTicks: Int
    public private(set) var lastObservedPrice: Double?
    public private(set) var lastObservedEpochSeconds: TimeInterval?

    public init(
        symbol: String,
        timeframe: Timeframe,
        lockedDirection: TradeDirection,
        barOpenEpochSeconds: TimeInterval,
        barOpenPrice: Double,
        atr7: Double,
        marginBandLow: Double,
        marginBandHigh: Double,
        invalidationPrice: Double? = nil
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.lockedDirection = lockedDirection
        self.barOpenEpochSeconds = barOpenEpochSeconds
        self.barCloseEpochSeconds = barOpenEpochSeconds + timeframe.seconds
        self.barOpenPrice = barOpenPrice
        let safeATR = max(atr7.isFinite ? atr7 : 0.0, Double.leastNormalMagnitude)
        self.atr7 = safeATR
        let lo = min(marginBandLow, marginBandHigh)
        let hi = max(marginBandLow, marginBandHigh)
        self.marginBandLow = lo
        self.marginBandHigh = hi

        if let explicitInv = invalidationPrice, explicitInv.isFinite, explicitInv > 0 {
            self.invalidationPrice = explicitInv
        } else if lockedDirection == .long {
            let fromBand = lo - safeATR * Self.invalidationPastBandATRMultiple
            let fromOpen = barOpenPrice - safeATR * Self.invalidationFromOpenATRMultiple
            self.invalidationPrice = max(fromBand, fromOpen)
        } else {
            let fromBand = hi + safeATR * Self.invalidationPastBandATRMultiple
            let fromOpen = barOpenPrice + safeATR * Self.invalidationFromOpenATRMultiple
            self.invalidationPrice = min(fromBand, fromOpen)
        }

        self.cutoffSeconds = CandleClockStateMachine.cutoffSeconds(for: timeframe)
        self.state = .waitingForZone
        self.consecutiveFavorableTicks = 0
        self.lastObservedPrice = nil
        self.lastObservedEpochSeconds = nil
    }

    /// Evaluates a live price tick synchronously (zero `await` overhead).
    /// Direction is strictly locked for `barOpenEpochSeconds` and can never flip mid-bar.
    @discardableResult
    public mutating func processTick(
        price: Double,
        tickEpochSeconds: TimeInterval
    ) -> ScalpMarginWatchTransition {
        let prev = state
        let elapsed = max(0.0, tickEpochSeconds - barOpenEpochSeconds)
        let progress = cutoffSeconds > 0 ? min(1.0, elapsed / cutoffSeconds) : 1.0

        guard price.isFinite, price > 0, tickEpochSeconds.isFinite else {
            return ScalpMarginWatchTransition(
                previousState: prev,
                currentState: state,
                didChangeState: false,
                elapsedSeconds: elapsed,
                cutoffProgress: progress
            )
        }

        // Terminal states are strictly immutable for the remainder of the bar (anti-flip guarantee)
        if state.isTerminal || lockedDirection == .neutral {
            lastObservedPrice = price
            lastObservedEpochSeconds = tickEpochSeconds
            return ScalpMarginWatchTransition(
                previousState: prev,
                currentState: state,
                didChangeState: false,
                elapsedSeconds: elapsed,
                cutoffProgress: progress
            )
        }

        // 1. Cutoff check (35% on 1m/3m, 40% on 5m)
        if elapsed > cutoffSeconds {
            state = .missedCutoff(elapsedSeconds: elapsed)
            lastObservedPrice = price
            lastObservedEpochSeconds = tickEpochSeconds
            return ScalpMarginWatchTransition(
                previousState: prev,
                currentState: state,
                didChangeState: state != prev,
                elapsedSeconds: elapsed,
                cutoffProgress: 1.0
            )
        }

        // 2. Hard invalidation check: > 0.15 * ATR past far edge OR >= 0.80 * ATR adverse from open
        if isInvalidationBreached(price: price) {
            state = .invalidatedTooDeep(breachPrice: price)
            consecutiveFavorableTicks = 0
            lastObservedPrice = price
            lastObservedEpochSeconds = tickEpochSeconds
            return ScalpMarginWatchTransition(
                previousState: prev,
                currentState: state,
                didChangeState: state != prev,
                elapsedSeconds: elapsed,
                cutoffProgress: progress
            )
        }

        switch state {
        case .waitingForZone:
            // 3. Runaway cancel (>= 0.45 * ATR favorably without dipping into margin)
            if isRunawayReached(price: price) {
                state = .missedRunaway(peakPrice: price)
            } else if isInsideOrBeyondNearEdge(price: price) {
                // Stage 1: Entered margin band — hold and track adverse extreme (never fire on first downward/adverse tick)
                state = .inMarginZone(extremePrice: price)
                consecutiveFavorableTicks = 0
            }

        case .inMarginZone(let extremePrice):
            if isMoreAdverse(price: price, than: extremePrice) {
                // Still moving into adverse velocity — update extreme and reset bounce counter
                state = .inMarginZone(extremePrice: price)
                consecutiveFavorableTicks = 0
            } else {
                // Check strict favorable tick progression
                if let prevPrice = lastObservedPrice, isStrictlyFavorable(price: price, over: prevPrice) {
                    consecutiveFavorableTicks += 1
                } else if let prevPrice = lastObservedPrice, isMoreAdverse(price: price, than: prevPrice) {
                    consecutiveFavorableTicks = 0
                }

                let bounceDistance = favorableDistance(from: extremePrice, to: price)
                let requiredBounce = atr7 * Self.rejectionBounceATRMultiple
                if bounceDistance >= requiredBounce || consecutiveFavorableTicks >= Self.requiredConsecutiveFavorableTicks {
                    // Stage 2: Rejection confirmed inside cutoff -> EXECUTE
                    state = .marginRejectedTrigger(triggerPrice: price)
                }
            }

        case .marginRejectedTrigger, .invalidatedTooDeep, .missedRunaway, .missedCutoff:
            break
        }

        lastObservedPrice = price
        lastObservedEpochSeconds = tickEpochSeconds

        return ScalpMarginWatchTransition(
            previousState: prev,
            currentState: state,
            didChangeState: state != prev,
            elapsedSeconds: elapsed,
            cutoffProgress: progress
        )
    }

    // MARK: - Direction-Symmetric Geometry Helpers

    private func isInvalidationBreached(price: Double) -> Bool {
        switch lockedDirection {
        case .long:
            let farBandBreach = marginBandLow - atr7 * Self.invalidationPastBandATRMultiple
            let openBreach = barOpenPrice - atr7 * Self.invalidationFromOpenATRMultiple
            let effectiveInv = max(invalidationPrice, max(farBandBreach, openBreach))
            return price <= effectiveInv
        case .short:
            let farBandBreach = marginBandHigh + atr7 * Self.invalidationPastBandATRMultiple
            let openBreach = barOpenPrice + atr7 * Self.invalidationFromOpenATRMultiple
            let effectiveInv = min(invalidationPrice, min(farBandBreach, openBreach))
            return price >= effectiveInv
        case .neutral:
            return true
        }
    }

    private func isRunawayReached(price: Double) -> Bool {
        let runawayDist = atr7 * Self.runawayCancelATRMultiple
        switch lockedDirection {
        case .long:
            return (price - barOpenPrice) >= runawayDist
        case .short:
            return (barOpenPrice - price) >= runawayDist
        case .neutral:
            return false
        }
    }

    private func isInsideOrBeyondNearEdge(price: Double) -> Bool {
        switch lockedDirection {
        case .long:
            return price <= marginBandHigh
        case .short:
            return price >= marginBandLow
        case .neutral:
            return false
        }
    }

    private func isMoreAdverse(price: Double, than reference: Double) -> Bool {
        switch lockedDirection {
        case .long: return price < reference
        case .short: return price > reference
        case .neutral: return false
        }
    }

    private func isStrictlyFavorable(price: Double, over reference: Double) -> Bool {
        switch lockedDirection {
        case .long: return price > reference
        case .short: return price < reference
        case .neutral: return false
        }
    }

    private func favorableDistance(from extreme: Double, to current: Double) -> Double {
        switch lockedDirection {
        case .long: return max(0.0, current - extreme)
        case .short: return max(0.0, extreme - current)
        case .neutral: return 0.0
        }
    }
}
