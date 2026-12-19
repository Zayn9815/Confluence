import Foundation
import Observation
import SignalEngine

/// Pure 1 Hz (or configurable interval) redraw throttle for live mini-charts and UI overlays.
public struct LiveChartThrottle: Sendable, Equatable {
    public let minimumIntervalSeconds: TimeInterval
    public private(set) var lastAcceptedEpochSeconds: TimeInterval?

    public init(minimumIntervalSeconds: TimeInterval = 1.0) {
        self.minimumIntervalSeconds = max(0.05, minimumIntervalSeconds)
    }

    public mutating func shouldEmit(at epochSeconds: TimeInterval) -> Bool {
        if let last = lastAcceptedEpochSeconds, (epochSeconds - last) < minimumIntervalSeconds {
            return false
        }
        lastAcceptedEpochSeconds = epochSeconds
        return true
    }

    public mutating func reset() {
        lastAcceptedEpochSeconds = nil
    }
}

/// Pure policy deciding when panning left should request another older page of closed candles.
public enum ChartPagingPolicy {
    public static let triggerBarsBeforeLeftEdge: Double = 40.0
    public static let maxLoadedBars: Int = HistoryMerge.defaultCap

    public static func shouldRequestOlderPage(
        visibleFromLogical: Double,
        currentBarCount: Int,
        isLoadingInitial: Bool,
        isLoadingOlder: Bool,
        hasReachedHistoryEnd: Bool,
        cap: Int = maxLoadedBars
    ) -> Bool {
        guard !isLoadingInitial, !isLoadingOlder, !hasReachedHistoryEnd else { return false }
        guard currentBarCount > 0, currentBarCount < cap else { return false }
        return visibleFromLogical <= triggerBarsBeforeLeftEdge
    }
}

/// Pure generation & cancellation guard coordinating initial chart reloads and pan-left
/// historical page fetches against `ChartSessionController`, ensuring cancelled or superseded
/// tasks never invoke `beginInitialLoad`/`beginOlderPageLoad` or strand loading indicators.
internal struct ChartLoadGenerationGuard: Sendable, Equatable {
    internal struct InitialLoadToken: Sendable, Equatable {
        let loadGeneration: Int
    }

    internal struct OlderPageToken: Sendable, Equatable {
        let loadGeneration: Int
        let olderPageGeneration: Int
    }

    internal private(set) var loadGeneration: Int = 0
    internal private(set) var olderPageGeneration: Int = 0

    internal init() {}

    internal func isCurrentInitialLoad(_ token: InitialLoadToken) -> Bool {
        token.loadGeneration == loadGeneration
    }

    internal func isCurrentOlderPage(_ token: OlderPageToken) -> Bool {
        token.loadGeneration == loadGeneration && token.olderPageGeneration == olderPageGeneration
    }

    @MainActor
    internal mutating func prepareInitialLoad(
        session: ChartSessionController,
        isNativeLevelsActive: Bool,
        hasCoordinator: Bool = true
    ) -> InitialLoadToken? {
        loadGeneration &+= 1
        olderPageGeneration &+= 1
        if session.isLoadingOlder {
            session.failOlderPageLoad()
        }
        guard isNativeLevelsActive, hasCoordinator else {
            if session.isLoadingInitial {
                session.failInitialLoad()
            }
            return nil
        }
        return InitialLoadToken(loadGeneration: loadGeneration)
    }

    @MainActor
    internal mutating func invalidateAll(session: ChartSessionController) {
        loadGeneration &+= 1
        olderPageGeneration &+= 1
        if session.isLoadingInitial {
            session.failInitialLoad()
        }
        if session.isLoadingOlder {
            session.failOlderPageLoad()
        }
    }

    @MainActor
    internal mutating func invalidateForTimeframeChange(
        session: ChartSessionController,
        isNativeLevelsActive: Bool
    ) {
        olderPageGeneration &+= 1
        if session.isLoadingOlder {
            session.failOlderPageLoad()
        }
        if !isNativeLevelsActive {
            loadGeneration &+= 1
            if session.isLoadingInitial {
                session.failInitialLoad()
            }
        }
    }

    @MainActor
    internal func beginInitialLoadIfCurrent(
        token: InitialLoadToken,
        isCancelled: Bool,
        isNativeLevelsActive: Bool,
        hasCoordinator: Bool,
        session: ChartSessionController,
        timeframe: Timeframe
    ) -> Bool {
        guard !isCancelled,
              token.loadGeneration == loadGeneration,
              isNativeLevelsActive,
              hasCoordinator
        else {
            if token.loadGeneration == loadGeneration && session.isLoadingInitial {
                session.failInitialLoad()
            }
            return false
        }
        session.beginInitialLoad(for: timeframe)
        return true
    }

    internal func canCommitInitialLoad(
        token: InitialLoadToken,
        isCancelled: Bool,
        isNativeLevelsActive: Bool,
        expectedTimeframe: Timeframe,
        currentTimeframe: Timeframe
    ) -> Bool {
        !isCancelled
            && isNativeLevelsActive
            && token.loadGeneration == loadGeneration
            && currentTimeframe == expectedTimeframe
    }

    @MainActor
    internal func cleanupInitialLoadIfNeeded(
        token: InitialLoadToken,
        didFinish: Bool,
        session: ChartSessionController
    ) {
        guard !didFinish, token.loadGeneration == loadGeneration, session.isLoadingInitial else { return }
        session.failInitialLoad()
    }

    internal mutating func reserveOlderPageToken() -> OlderPageToken {
        olderPageGeneration &+= 1
        return OlderPageToken(
            loadGeneration: loadGeneration,
            olderPageGeneration: olderPageGeneration
        )
    }

    @MainActor
    internal func beginOlderPageLoadIfCurrent(
        token: OlderPageToken,
        isCancelled: Bool,
        isNativeLevelsActive: Bool,
        expectedTimeframe: Timeframe,
        session: ChartSessionController
    ) -> Bool {
        guard !isCancelled,
              token.loadGeneration == loadGeneration,
              token.olderPageGeneration == olderPageGeneration,
              isNativeLevelsActive,
              session.timeframe == expectedTimeframe,
              !session.isLoadingInitial,
              !session.isLoadingOlder,
              !session.hasReachedHistoryEnd
        else { return false }
        session.beginOlderPageLoad()
        return true
    }

    internal func canCommitOlderPageLoad(
        token: OlderPageToken,
        isCancelled: Bool,
        isNativeLevelsActive: Bool,
        expectedTimeframe: Timeframe,
        currentTimeframe: Timeframe
    ) -> Bool {
        !isCancelled
            && isNativeLevelsActive
            && token.loadGeneration == loadGeneration
            && token.olderPageGeneration == olderPageGeneration
            && currentTimeframe == expectedTimeframe
    }

    @MainActor
    internal func cleanupOlderPageLoadIfNeeded(
        token: OlderPageToken,
        didFinish: Bool,
        session: ChartSessionController
    ) {
        guard !didFinish,
              token.loadGeneration == loadGeneration,
              token.olderPageGeneration == olderPageGeneration,
              session.isLoadingOlder
        else { return }
        session.failOlderPageLoad()
    }
}

/// Display-only controller for `FullScreenChartSheet` managing closed history, lazy pan-left paging,
/// and live display-only forming candle updates. Forming candles NEVER flow back to `SignalEngine`.
@MainActor
@Observable
public final class ChartSessionController {
    public let symbol: String
    public let marketClass: MarketClass
    public var timeframe: Timeframe

    public private(set) var closedCandles: [Candle]
    public private(set) var formingCandle: Candle?
    public private(set) var isLoadingInitial: Bool = false
    public private(set) var isLoadingOlder: Bool = false
    public private(set) var hasReachedHistoryEnd: Bool = false
    public private(set) var fitRequestToken: Int = 1
    public private(set) var candlesRevision: Int = 0
    public private(set) var jumpRequest: ChartViewportJumpRequest? = nil

    private var aggregator: LiveCandleAggregator

    public init(
        symbol: String,
        marketClass: MarketClass,
        timeframe: Timeframe,
        initialCandles: [Candle]
    ) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.timeframe = timeframe
        let sorted = Self.canonicalSortedClosed(initialCandles)
        self.closedCandles = sorted
        self.aggregator = LiveCandleAggregator(
            timeframe: timeframe,
            seed: sorted.last,
            marketClass: marketClass
        )
    }

    private static func canonicalSortedClosed(_ candles: [Candle]) -> [Candle] {
        let sorted = candles
            .filter(\.isClosed)
            .sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        var deduped: [Candle] = []
        deduped.reserveCapacity(sorted.count)
        for bar in sorted {
            if let last = deduped.last, abs(last.openTimeEpochSeconds - bar.openTimeEpochSeconds) < 1.0 {
                deduped[deduped.count - 1] = bar
            } else {
                deduped.append(bar)
            }
        }
        return deduped
    }

    public var oldestOpenTimeEpochSeconds: TimeInterval? {
        closedCandles.first?.openTimeEpochSeconds
    }

    public func beginInitialLoad(for newTimeframe: Timeframe) {
        timeframe = newTimeframe
        isLoadingInitial = true
        isLoadingOlder = false
        hasReachedHistoryEnd = false
        formingCandle = nil
        jumpRequest = nil
        aggregator = LiveCandleAggregator(
            timeframe: newTimeframe,
            seed: nil,
            marketClass: marketClass
        )
    }

    public func finishInitialLoad(candles: [Candle]) {
        let sorted = Self.canonicalSortedClosed(candles)
        closedCandles = sorted
        formingCandle = nil
        aggregator = LiveCandleAggregator(
            timeframe: timeframe,
            seed: sorted.last,
            marketClass: marketClass
        )
        isLoadingInitial = false
        isLoadingOlder = false
        hasReachedHistoryEnd = sorted.count < 20
        candlesRevision &+= 1
        fitRequestToken += 1
    }

    public func failInitialLoad() {
        isLoadingInitial = false
    }

    public func beginOlderPageLoad() {
        isLoadingOlder = true
    }

    public func finishOlderPageLoad(olderCandles: [Candle], serverNowEpochSeconds: TimeInterval) {
        let beforeCount = closedCandles.count
        let beforeFirst = closedCandles.first?.openTimeEpochSeconds
        let merged = HistoryMerge.merge(
            existing: closedCandles,
            older: olderCandles,
            serverNowEpochSeconds: serverNowEpochSeconds,
            cap: ChartPagingPolicy.maxLoadedBars
        )
        closedCandles = merged
        isLoadingOlder = false
        if merged.count != beforeCount || merged.first?.openTimeEpochSeconds != beforeFirst {
            candlesRevision &+= 1
        }
        if merged.count <= beforeCount || merged.count >= ChartPagingPolicy.maxLoadedBars {
            hasReachedHistoryEnd = true
        }
        // Do NOT bump fitRequestToken so user scroll stays intact!
    }

    public func failOlderPageLoad() {
        isLoadingOlder = false
    }

    public func requestResetView() {
        jumpRequest = nil
        fitRequestToken += 1
    }

    /// Emits a one-shot viewport jump request to center a target candle timestamp and optional price range.
    public func requestJump(
        toEpoch epochSeconds: TimeInterval,
        focusPriceRange: ClosedRange<Double>? = nil
    ) {
        guard epochSeconds.isFinite, epochSeconds > 0 else { return }
        jumpRequest = ChartViewportJumpRequest(
            targetEpochSeconds: epochSeconds,
            focusPriceRange: focusPriceRange
        )
    }

    /// Ingests a foreground live quote into the display-only `LiveCandleAggregator`
    /// without bumping `fitRequestToken`.
    @discardableResult
    public func ingestLiveQuote(_ quote: LivePriceQuote) -> Candle? {
        guard !isLoadingInitial, quote.symbol == symbol else { return nil }
        let tick = LiveTick(price: quote.price, epochSeconds: quote.asOfEpochSeconds, volume: nil)
        let update = aggregator.ingest(tick)
        switch update {
        case .formingUpdated(let forming):
            formingCandle = forming
            return forming
        case .rolledOver(let closed, let nextForming):
            if closedCandles.isEmpty || closed.openTimeEpochSeconds > (closedCandles.last?.openTimeEpochSeconds ?? -.infinity) {
                closedCandles.append(closed)
                if closedCandles.count > ChartPagingPolicy.maxLoadedBars {
                    closedCandles.removeFirst(closedCandles.count - ChartPagingPolicy.maxLoadedBars)
                }
                candlesRevision &+= 1
            }
            formingCandle = nextForming
            return nextForming
        case .rejected:
            return nil
        }
    }

    public func computeScaleResult(levels: TradeLevels?, traps: [BehavioralTrap]) -> ChartScaleResult? {
        let sample = Array(closedCandles.suffix(120))
        return ChartScaleRange.compute(candles: sample, levels: levels, traps: traps)
    }
}
