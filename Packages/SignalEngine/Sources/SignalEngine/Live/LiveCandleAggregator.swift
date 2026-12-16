import Foundation

public struct LiveTick: Codable, Sendable, Equatable, Hashable {
    public let price: Double
    public let epochSeconds: TimeInterval
    /// Explicit nil for OTC FX / Gold feeds where exchange volume is unavailable.
    public let volume: Double?

    public init(price: Double, epochSeconds: TimeInterval, volume: Double? = nil) {
        self.price = price
        self.epochSeconds = epochSeconds
        self.volume = volume
    }
}

public enum LiveCandleUpdate: Sendable, Equatable {
    case formingUpdated(Candle)
    case rolledOver(closed: Candle, forming: Candle)
    case rejected(reason: String)

    /// True whenever this update emitted a client-assembled rollover bar that is synthetic
    /// (foreground-tick sampled) until replaced by an authoritative exchange closed candle.
    public var isSyntheticRollover: Bool {
        if case .rolledOver = self { return true }
        return false
    }
}

/// Pure-Swift causal forming-candle aggregator for display-only live charts.
/// **Hard Invariant:** Forming candles emitted here (`isClosed == false`) are strictly display-only
/// and MUST NEVER be passed to `SignalEngine`, `CandleHygieneEngine`, or `PassiveOutcomeEvaluator`.
public struct LiveCandleAggregator: Sendable, Equatable {
    public let timeframe: Timeframe
    public let maxTickDeviationFraction: Double
    public let isOTCVolumeUnavailable: Bool
    public private(set) var formingCandle: Candle?
    public private(set) var lastValidPrice: Double?
    public private(set) var lastTickEpochSeconds: TimeInterval?
    public private(set) var minAllowedOpenEpochSeconds: TimeInterval?
    public private(set) var minAllowedTickEpochSeconds: TimeInterval?
    public private(set) var bucketPhaseOffsetSeconds: TimeInterval = 0.0
    /// True while one or more client-rolled synthetic closed bars have not yet been superseded by
    /// authoritative closed exchange candles via `acknowledgeAuthoritativeClosedBars(_:)`.
    public private(set) var isSyntheticRollover: Bool = false
    /// Open timestamps of client-rolled synthetic bars awaiting authoritative exchange replacement.
    public private(set) var syntheticRolloverOpenEpochs: Set<TimeInterval> = []
    private var pendingGapTicks: [LiveTick] = []

    public static func defaultMaxTickDeviation(for marketClass: MarketClass) -> Double {
        switch marketClass {
        case .forex, .metals, .indices:
            return 0.02
        case .stocks:
            return 0.05
        case .crypto:
            return 0.08
        }
    }

    public init(
        timeframe: Timeframe,
        seed: Candle? = nil,
        marketClass: MarketClass = .crypto,
        maxTickDeviationFraction: Double? = nil
    ) {
        self.timeframe = timeframe
        self.isOTCVolumeUnavailable = marketClass.isOTCVolumeUnavailable
        let dev = maxTickDeviationFraction ?? Self.defaultMaxTickDeviation(for: marketClass)
        self.maxTickDeviationFraction = (dev.isFinite && dev > 0) ? dev : Self.defaultMaxTickDeviation(for: marketClass)
        if let seed, seed.close.isFinite, seed.close > 0 {
            self.lastValidPrice = seed.close
            if seed.openTimeEpochSeconds.isFinite, seed.openTimeEpochSeconds > 0 {
                let step = timeframe.seconds
                let rawMod = seed.openTimeEpochSeconds.truncatingRemainder(dividingBy: step)
                self.bucketPhaseOffsetSeconds = rawMod >= 0 ? rawMod : (rawMod + step)
            }
            if !seed.isClosed {
                self.formingCandle = seed
                self.minAllowedOpenEpochSeconds = seed.openTimeEpochSeconds
                self.minAllowedTickEpochSeconds = seed.openTimeEpochSeconds
            } else if seed.closeTimeEpochSeconds.isFinite, seed.closeTimeEpochSeconds > 0 {
                // Guard delayed ticks directly against seed.closeTimeEpochSeconds so non-UTC TradFi seeds
                // (e.g. NYSE 13:30 UTC :30-offset 1H and 1D candles) never drop live open-session ticks.
                self.minAllowedOpenEpochSeconds = seed.closeTimeEpochSeconds
                self.minAllowedTickEpochSeconds = seed.closeTimeEpochSeconds
            }
        }
    }

    /// Computes the UTC bucket open time for a given timestamp and timeframe.
    public static func bucketOpenEpoch(for epochSeconds: TimeInterval, timeframe: Timeframe) -> TimeInterval {
        bucketOpenEpoch(for: epochSeconds, timeframe: timeframe, phaseOffsetSeconds: 0.0)
    }

    /// Computes the phase-aligned bucket open time for a given timestamp, timeframe, and seed phase offset
    /// (e.g. `1_800s` for `:30`-offset US stock `1H` bars or `48_600s` for `13:30 UTC` `1D` equity bars).
    public static func bucketOpenEpoch(
        for epochSeconds: TimeInterval,
        timeframe: Timeframe,
        phaseOffsetSeconds: TimeInterval
    ) -> TimeInterval {
        let step = timeframe.seconds
        let safeOffset = (phaseOffsetSeconds.isFinite && phaseOffsetSeconds >= 0 && phaseOffsetSeconds < step)
            ? phaseOffsetSeconds
            : 0.0
        return floor((epochSeconds - safeOffset) / step) * step + safeOffset
    }

    /// True if a bar at `openTimeEpochSeconds` was synthetically assembled by client rollover
    /// and has not yet been replaced by an authoritative closed exchange bar.
    public func isSyntheticRolloverBar(openTimeEpochSeconds: TimeInterval) -> Bool {
        syntheticRolloverOpenEpochs.contains(openTimeEpochSeconds)
    }

    /// Clears synthetic rollover status for any bar open timestamp confirmed by authoritative closed exchange candles.
    public mutating func acknowledgeAuthoritativeClosedBars(_ bars: [Candle]) {
        for bar in bars where bar.isClosed && bar.openTimeEpochSeconds.isFinite && bar.openTimeEpochSeconds > 0 {
            syntheticRolloverOpenEpochs.remove(bar.openTimeEpochSeconds)
        }
        isSyntheticRollover = !syntheticRolloverOpenEpochs.isEmpty
    }

    public mutating func ingest(_ tick: LiveTick) -> LiveCandleUpdate {
        guard tick.price.isFinite, tick.price > 0 else {
            return .rejected(reason: "Non-positive or non-finite tick price")
        }
        guard tick.epochSeconds.isFinite, tick.epochSeconds > 0 else {
            return .rejected(reason: "Invalid tick timestamp")
        }

        if let lastEpoch = lastTickEpochSeconds, tick.epochSeconds < lastEpoch {
            return .rejected(reason: "Out-of-order tick timestamp")
        }

        // Guard tick timestamps directly against minAllowedTickEpochSeconds BEFORE touching gap state,
        // preventing delayed ticks inside already-closed buckets while allowing phase-offset TradFi ticks.
        if let minTick = minAllowedTickEpochSeconds, tick.epochSeconds < minTick {
            return .rejected(reason: "Delayed tick falls inside an already-closed candle bucket")
        }

        let bucketOpen = Self.bucketOpenEpoch(
            for: tick.epochSeconds,
            timeframe: timeframe,
            phaseOffsetSeconds: bucketPhaseOffsetSeconds
        )
        if let minOpen = minAllowedOpenEpochSeconds, bucketOpen < minOpen {
            return .rejected(reason: "Tick maps to an already-closed candle bucket")
        }
        if let current = formingCandle, bucketOpen < current.openTimeEpochSeconds {
            return .rejected(reason: "Out-of-order tick for an earlier candle bucket")
        }

        if let ref = lastValidPrice, ref > 0 {
            let deviation = abs(tick.price - ref) / ref
            if deviation > maxTickDeviationFraction {
                // Require 3 consecutive clustered ticks with strictly advancing timestamps anchored
                // to the INITIAL pending gap tick's price (never drifting step-by-step) to confirm
                // a legitimate Sunday/CPI/earnings gap while blocking bad-tick ramps and duplicate retries.
                if let initialGapTick = pendingGapTicks.first,
                   let lastPendingTick = pendingGapTicks.last {
                    if tick.epochSeconds <= lastPendingTick.epochSeconds {
                        return .rejected(reason: "Pending gap tick requires strictly advancing timestamp")
                    }
                    let clusterDeviation = abs(tick.price - initialGapTick.price) / initialGapTick.price
                    if clusterDeviation <= maxTickDeviationFraction {
                        pendingGapTicks.append(tick)
                    } else {
                        pendingGapTicks = [tick]
                    }
                } else {
                    pendingGapTicks = [tick]
                }

                if pendingGapTicks.count < 3 {
                    return .rejected(
                        reason: "Tick deviation \(String(format: "%.2f", deviation * 100))% exceeds guard (\(String(format: "%.2f", maxTickDeviationFraction * 100))%)"
                    )
                }

                // 3-tick gap confirmed: replay all 3 buffered ticks in order so gap open/high/low/volume are preserved!
                let confirmedTicks = pendingGapTicks
                pendingGapTicks.removeAll()
                return replayConfirmedGapTicks(confirmedTicks)
            } else {
                pendingGapTicks.removeAll()
            }
        }

        return applyAcceptedTick(tick)
    }

    private mutating func replayConfirmedGapTicks(_ ticks: [LiveTick]) -> LiveCandleUpdate {
        var lastUpdate: LiveCandleUpdate = .rejected(reason: "Empty gap buffer")
        var rolledClosed: Candle? = nil
        for bufferedTick in ticks {
            let update = applyAcceptedTick(bufferedTick)
            switch update {
            case .rolledOver(let closed, _):
                rolledClosed = closed
                lastUpdate = update
            case .formingUpdated, .rejected:
                lastUpdate = update
            }
        }
        if let closed = rolledClosed, let currentForming = formingCandle {
            return .rolledOver(closed: closed, forming: currentForming)
        }
        return lastUpdate
    }

    private mutating func applyAcceptedTick(_ tick: LiveTick) -> LiveCandleUpdate {
        let bucketOpen = Self.bucketOpenEpoch(
            for: tick.epochSeconds,
            timeframe: timeframe,
            phaseOffsetSeconds: bucketPhaseOffsetSeconds
        )
        let bucketClose = bucketOpen + timeframe.seconds
        let sanitizedVol: Double? = {
            if isOTCVolumeUnavailable { return nil }
            guard let v = tick.volume, v.isFinite, v >= 0 else { return nil }
            return v
        }()

        if let current = formingCandle {
            if bucketOpen < current.openTimeEpochSeconds {
                return .rejected(reason: "Out-of-order tick for an earlier candle bucket")
            }

            if bucketOpen == current.openTimeEpochSeconds {
                let updatedVolume: Double?
                if isOTCVolumeUnavailable {
                    updatedVolume = nil
                } else if let curV = current.volume, let addV = sanitizedVol {
                    updatedVolume = curV + addV
                } else {
                    updatedVolume = current.volume ?? sanitizedVol
                }

                let updated = Candle(
                    openTimeEpochSeconds: current.openTimeEpochSeconds,
                    closeTimeEpochSeconds: current.closeTimeEpochSeconds,
                    open: current.open,
                    high: max(current.high, tick.price),
                    low: min(current.low, tick.price),
                    close: tick.price,
                    volume: updatedVolume,
                    isClosed: false
                )
                formingCandle = updated
                lastValidPrice = tick.price
                lastTickEpochSeconds = tick.epochSeconds
                return .formingUpdated(updated)
            } else {
                // Rollover: seal previous forming bar as synthetic display rollover until replaced by exchange bar
                let closed = Candle(
                    openTimeEpochSeconds: current.openTimeEpochSeconds,
                    closeTimeEpochSeconds: current.closeTimeEpochSeconds,
                    open: current.open,
                    high: current.high,
                    low: current.low,
                    close: current.close,
                    volume: current.volume,
                    isClosed: true
                )
                let nextForming = Candle(
                    openTimeEpochSeconds: bucketOpen,
                    closeTimeEpochSeconds: bucketClose,
                    open: tick.price,
                    high: tick.price,
                    low: tick.price,
                    close: tick.price,
                    volume: sanitizedVol,
                    isClosed: false
                )
                formingCandle = nextForming
                lastValidPrice = tick.price
                lastTickEpochSeconds = tick.epochSeconds
                minAllowedOpenEpochSeconds = bucketOpen
                minAllowedTickEpochSeconds = max(minAllowedTickEpochSeconds ?? bucketOpen, bucketOpen)
                syntheticRolloverOpenEpochs.insert(closed.openTimeEpochSeconds)
                isSyntheticRollover = true
                return .rolledOver(closed: closed, forming: nextForming)
            }
        } else {
            let started = Candle(
                openTimeEpochSeconds: bucketOpen,
                closeTimeEpochSeconds: bucketClose,
                open: tick.price,
                high: tick.price,
                low: tick.price,
                close: tick.price,
                volume: sanitizedVol,
                isClosed: false
            )
            formingCandle = started
            lastValidPrice = tick.price
            lastTickEpochSeconds = tick.epochSeconds
            minAllowedOpenEpochSeconds = bucketOpen
            minAllowedTickEpochSeconds = max(minAllowedTickEpochSeconds ?? bucketOpen, bucketOpen)
            return .formingUpdated(started)
        }
    }
}
