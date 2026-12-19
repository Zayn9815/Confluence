import SwiftUI
import UIKit
import SignalEngine

/// Pure deterministic helper that snaps Trade Replay Entry & Exit timestamps onto the exact
/// sorted closed candles present on the chart, producing engine-agnostic `ChartReplayMarker` pins
/// with semantic `ChartReplayMarkerKind` tokens resolved dynamically from `DesignTheme`.
public enum TradeReplayMarkerBuilder {
    public struct BuildResult: Sendable {
        public let markers: [ChartReplayMarker]
        public let hasEntryBar: Bool
        public let hasExitBar: Bool
    }

    public static func buildMarkers(
        for trade: StrategyTradeItem,
        candles: [Candle]
    ) -> BuildResult {
        let sorted = candles.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        guard !sorted.isEmpty else {
            return BuildResult(markers: [], hasEntryBar: false, hasExitBar: false)
        }

        let tfSec = trade.timeframe.seconds
        let firstOpen = sorted.first!.openTimeEpochSeconds
        let lastClose = sorted.last!.closeTimeEpochSeconds

        func snapCandle(forCloseEpoch targetClose: TimeInterval) -> Candle? {
            guard targetClose >= firstOpen - tfSec && targetClose <= lastClose + tfSec else {
                return nil
            }
            if let exact = sorted.first(where: { abs($0.closeTimeEpochSeconds - targetClose) <= 1.0 }) {
                return exact
            }
            if let containing = sorted.first(where: { $0.openTimeEpochSeconds <= targetClose && targetClose <= $0.closeTimeEpochSeconds }) {
                return containing
            }
            return sorted.min { abs($0.closeTimeEpochSeconds - targetClose) < abs($1.closeTimeEpochSeconds - targetClose) }
        }

        var raw: [(ts: TimeInterval, marker: ChartReplayMarker)] = []
        var hasEntry = false
        var hasExit = false

        if let entryBar = snapCandle(forCloseEpoch: trade.entryEpochSeconds) {
            hasEntry = true
            let isLong = (trade.direction == .long)
            let entryMarker = ChartReplayMarker(
                id: "entry-\(trade.fingerprint)",
                timeEpochSeconds: entryBar.openTimeEpochSeconds,
                position: isLong ? .belowBar : .aboveBar,
                shape: isLong ? .arrowUp : .arrowDown,
                kind: .entry,
                text: isLong ? "ENTRY LONG" : "ENTRY SHORT",
                size: 1.5
            )
            raw.append((entryBar.openTimeEpochSeconds, entryMarker))
        }

        if let exitTS = trade.exitEpochSeconds,
           !trade.status.isActive,
           let exitBar = snapCandle(forCloseEpoch: exitTS) {
            hasExit = true
            let isLong = (trade.direction == .long)
            let rText = String(format: "%+.2fR", trade.netRMultiple)
            let exitMarker: ChartReplayMarker
            switch trade.status {
            case .tp2Win:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: isLong ? .aboveBar : .belowBar,
                    shape: .circle,
                    kind: .win,
                    text: "T2 WIN \(rText)",
                    size: 1.6
                )
            case .tp1Win:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: isLong ? .aboveBar : .belowBar,
                    shape: .circle,
                    kind: .win,
                    text: "T1 WIN \(rText)",
                    size: 1.6
                )
            case .slLoss:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: isLong ? .belowBar : .aboveBar,
                    shape: .square,
                    kind: .loss,
                    text: "SL HIT \(rText)",
                    size: 1.6
                )
            case .expired:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    kind: .neutral,
                    text: "EXPIRED",
                    size: 1.2
                )
            case .notFilled:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    kind: .neutral,
                    text: "NOT FILLED",
                    size: 1.2
                )
            case .invalidated:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    kind: .invalidated,
                    text: "INVALIDATED",
                    size: 1.2
                )
            case .open, .pending:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .circle,
                    kind: .entry,
                    text: trade.status.rawValue,
                    size: 1.2
                )
            }
            raw.append((exitBar.openTimeEpochSeconds, exitMarker))
        }

        let ordered = raw.sorted { $0.ts < $1.ts }.map(\.marker)
        return BuildResult(markers: ordered, hasEntryBar: hasEntry, hasExitBar: hasExit)
    }
}

/// Tap-to-open Full-Screen Interactive Chart powered by `ConfluenceChartContainerView`
/// (persistent `TradingView Full Web` by default, plus zero-dependency native `Levels` / `Replay` canvas).
/// - Short-circuits candle fetches while TradingView Full Web is active (zero redundant network calls).
/// - Wires pan-left historical paging up to 5,000 bars via `ChartPagingPolicy`.
/// - Applies user display-only Broker Price Offset consistently across Native Levels candles, levels, overlays & quotes.
/// - Auto-opens native `Levels` canvas for Trade Replay with WCAG-safe stacked Entry/Exit pins.
public struct FullScreenChartSheet: View {
    private enum SurfaceMode: String, Hashable {
        case tradingView
        case levels
    }

    private struct DerivedCacheKey: Equatable {
        let candlesRevision: Int
        let timeframe: Timeframe
        let engine: ChartEngineOption
        let brokerOffset: Double
        let selectedChipID: String?
        let proxySymbol: String?
    }

    let symbol: String
    let marketClass: MarketClass
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let coordinator: MarketScannerCoordinator?
    let replayContext: TradeReplayContext?
    let sourceSignal: TradeSignal?

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(ChartOverlayLayerSet.appStorageKey) private var overlayLayersRaw: Int = ChartOverlayLayerSet.defaultVisible.rawValue

    @State private var sheetInstanceId: String = UUID().uuidString
    @State private var session: ChartSessionController
    @State private var activeProviderName: String
    @State private var proxySymbolUsed: String? = nil
    @State private var loadError: String? = nil
    @State private var showRiskStrip: Bool = true
    @State private var isRulerModeActive: Bool = false
    @State private var surfaceMode: SurfaceMode
    @State private var lastLoadedNativeTimeframe: Timeframe? = nil
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var olderPageTask: Task<Void, Never>? = nil
    @State private var loadGuard = ChartLoadGenerationGuard()
    @State private var selectedStrategyChipID: String? = nil
    @State private var inspectedStrategyEvidence: StrategyChartEvidence? = nil

    // Memoized derived structures — recomputed ONLY on candle/timeframe/offset/chip changes, NEVER at 2Hz live ticks
    @State private var memoizedShiftedClosedCandles: [Candle] = []
    @State private var memoizedScaleResult: ChartScaleResult? = nil
    @State private var memoizedStrategyEvidence: StrategyChartEvidence? = nil
    @State private var memoizedReplayBuild: TradeReplayMarkerBuilder.BuildResult? = nil
    @State private var lastDerivedCacheKey: DerivedCacheKey? = nil

    private var activeLayers: ChartOverlayLayerSet {
        ChartOverlayLayerSet(rawValue: overlayLayersRaw)
    }

    private var use24HourTime: Bool {
        coordinator?.settings.payload.use24HourTime ?? true
    }

    private var useUTCTimeZone: Bool {
        coordinator?.settings.payload.useUTCTimeZone ?? true
    }

    private var availableStrategyChips: [StrategyChipItem] {
        guard let sig = sourceSignal else { return [] }
        return StrategyChartEvidenceBuilder.availableChips(for: sig)
    }

    private func toggleOverlayLayer(_ layer: ChartOverlayLayerSet) {
        var next = activeLayers
        if next.contains(layer) {
            next.remove(layer)
        } else {
            next.insert(layer)
        }
        overlayLayersRaw = next.rawValue
    }

    public init(
        signal: TradeSignal,
        coordinator: MarketScannerCoordinator? = nil
    ) {
        self.symbol = signal.symbol
        self.marketClass = signal.marketClass
        self.levels = signal.levels
        self.overlays = signal.overlays
        self.coordinator = coordinator
        self.replayContext = nil
        self.sourceSignal = signal
        _session = State(initialValue: ChartSessionController(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            timeframe: signal.timeframe,
            initialCandles: signal.recentCandles
        ))
        _activeProviderName = State(initialValue: signal.dataProvider)
        let allowTV = coordinator?.settings.payload.showTradingViewOption ?? true
        let preferredEngine = coordinator?.settings.payload.chartEngine ?? .tradingViewWeb
        _surfaceMode = State(initialValue: (!allowTV || preferredEngine == .nativeLevels) ? .levels : .tradingView)
    }

    public init(
        replayContext: TradeReplayContext,
        coordinator: MarketScannerCoordinator? = nil
    ) {
        let trade = replayContext.trade
        self.symbol = trade.symbol
        self.marketClass = trade.marketClass
        self.levels = trade.levels
        self.overlays = trade.sourceSignal?.overlays ?? ChartOverlayData()
        self.coordinator = coordinator
        self.replayContext = replayContext
        self.sourceSignal = trade.sourceSignal
        _session = State(initialValue: ChartSessionController(
            symbol: trade.symbol,
            marketClass: trade.marketClass,
            timeframe: trade.timeframe,
            initialCandles: replayContext.initialCandles
        ))
        _activeProviderName = State(initialValue: replayContext.providerName)
        _surfaceMode = State(initialValue: .levels)
    }

    public init(
        asset: AssetDescriptor,
        timeframe: Timeframe,
        initialCandles: [Candle] = [],
        coordinator: MarketScannerCoordinator? = nil
    ) {
        self.symbol = asset.symbol
        self.marketClass = asset.marketClass
        self.levels = nil
        self.overlays = ChartOverlayData()
        self.coordinator = coordinator
        self.replayContext = nil
        self.sourceSignal = nil
        _session = State(initialValue: ChartSessionController(
            symbol: asset.symbol,
            marketClass: asset.marketClass,
            timeframe: timeframe,
            initialCandles: initialCandles
        ))
        _activeProviderName = State(initialValue: "TradingView")
        let allowTV = coordinator?.settings.payload.showTradingViewOption ?? true
        let preferredEngine = coordinator?.settings.payload.chartEngine ?? .tradingViewWeb
        _surfaceMode = State(initialValue: (!allowTV || preferredEngine == .nativeLevels) ? .levels : .tradingView)
    }

    private var isReplayMode: Bool { replayContext != nil }
    private var shouldShowSignalLevels: Bool { proxySymbolUsed == nil }
    private var showSurfaceSwitcherBar: Bool {
        !isReplayMode && (coordinator?.settings.payload.showTradingViewOption ?? true)
    }

    private var activeChartEngine: ChartEngineOption {
        if isReplayMode || surfaceMode == .levels || (coordinator?.settings.payload.showTradingViewOption == false) {
            return .nativeLevels
        }
        return .tradingViewWeb
    }

    /// Configured display-only Broker Price Offset (active in non-replay mode when `showBrokerAdjustedLevels == true`).
    private var configuredBrokerOffset: Double {
        guard !isReplayMode,
              coordinator?.settings.payload.showBrokerAdjustedLevels == true,
              let delta = coordinator?.settings.brokerOffset(for: symbol)?.offset,
              delta.isFinite, abs(delta) > 1e-12
        else { return 0.0 }
        return delta
    }

    private var hasConfiguredBrokerOffset: Bool {
        abs(configuredBrokerOffset) > 1e-12
    }

    /// Display-only offset applied uniformly in Native Levels mode (strictly 0 in TradingView Web & Replay modes).
    private var appliedNativeBrokerOffset: Double {
        activeChartEngine == .nativeLevels ? configuredBrokerOffset : 0.0
    }

    private var effectiveLevels: TradeLevels? {
        guard shouldShowSignalLevels, let lv = levels else { return nil }
        let delta = appliedNativeBrokerOffset
        guard abs(delta) > 1e-12 else { return lv }
        return Self.shiftLevels(lv, by: delta)
    }

    private var displayClosedCandles: [Candle] {
        let delta = appliedNativeBrokerOffset
        guard abs(delta) > 1e-12 else { return session.closedCandles }
        if lastDerivedCacheKey?.brokerOffset == delta,
           lastDerivedCacheKey?.candlesRevision == session.candlesRevision,
           memoizedShiftedClosedCandles.count == session.closedCandles.count {
            return memoizedShiftedClosedCandles
        }
        return session.closedCandles.map { Self.shiftCandle($0, by: delta) }
    }

    private var displayFormingCandle: Candle? {
        guard let forming = session.formingCandle else { return nil }
        let delta = appliedNativeBrokerOffset
        guard abs(delta) > 1e-12 else { return forming }
        return Self.shiftCandle(forming, by: delta)
    }

    private var displayOverlays: ChartOverlayData {
        guard shouldShowSignalLevels else { return ChartOverlayData() }
        let delta = appliedNativeBrokerOffset
        let raw = ChartOverlayData(
            zones: activeLayers.contains(.zones) ? overlays.zones : [],
            traps: activeLayers.contains(.traps) ? overlays.traps : [],
            structureEvents: overlays.structureEvents,
            equilibriumPrice: overlays.equilibriumPrice,
            ema20: activeLayers.contains(.movingAverages) ? overlays.ema20 : nil,
            ema50: activeLayers.contains(.movingAverages) ? overlays.ema50 : nil,
            ema200: activeLayers.contains(.movingAverages) ? overlays.ema200 : nil
        )
        guard abs(delta) > 1e-12 else { return raw }
        return Self.shiftOverlays(raw, by: delta)
    }

    private var activeOrderFlowSummary: ChartOrderFlowSummary? {
        guard !isReplayMode,
              activeChartEngine == .nativeLevels,
              marketClass == .crypto,
              coordinator?.settings.payload.isOrderFlowEnabled == true
        else { return nil }
        let raw: ChartOrderFlowSummary?
        if let live = coordinator?.liveOrderFlowService,
           live.activeSymbol == symbol,
           let assessment = live.latestAssessment,
           let summary = assessment.chartSummary {
            raw = summary
        } else {
            raw = sourceSignal?.orderFlowSummary
        }
        guard let raw else { return nil }
        let delta = appliedNativeBrokerOffset
        guard abs(delta) > 1e-12 else { return raw }
        return Self.shiftOrderFlowSummary(raw, by: delta)
    }

    private var activeOverlayModel: ChartSignalOverlayModel {
        // Avoid observing high-frequency live quote/order-flow ticks while TradingView Web is active
        if activeChartEngine == .tradingViewWeb {
            return ChartSignalOverlayModel.build(
                symbol: symbol,
                marketClass: marketClass,
                timeframe: session.timeframe,
                direction: sourceSignal?.direction,
                levels: nil,
                overlays: ChartOverlayData(),
                entryTimestamp: nil,
                breakevenPrice: nil,
                livePrice: nil,
                orderFlowSummary: nil
            )
        }
        let dir: TradeDirection? = sourceSignal?.direction
            ?? replayContext?.trade.direction
            ?? effectiveLevels.map { $0.tp1 >= $0.entryMid ? .long : .short }
        let entryTS: TimeInterval? = replayContext?.trade.entryEpochSeconds
            ?? sourceSignal?.recentCandles.last?.openTimeEpochSeconds
            ?? sourceSignal?.barCloseEpochSeconds
            ?? session.closedCandles.last?.openTimeEpochSeconds
        return ChartSignalOverlayModel.build(
            symbol: symbol,
            marketClass: marketClass,
            timeframe: session.timeframe,
            direction: dir,
            levels: activeLayers.contains(.tradeLevels) ? effectiveLevels : nil,
            overlays: displayOverlays,
            entryTimestamp: entryTS,
            breakevenPrice: nil,
            livePrice: displayFormingCandle?.close,
            orderFlowSummary: activeLayers.contains(.walls) ? activeOrderFlowSummary : nil
        )
    }

    private var currentDerivedCacheKey: DerivedCacheKey {
        DerivedCacheKey(
            candlesRevision: session.candlesRevision,
            timeframe: session.timeframe,
            engine: activeChartEngine,
            brokerOffset: appliedNativeBrokerOffset,
            selectedChipID: selectedStrategyChipID,
            proxySymbol: proxySymbolUsed
        )
    }

    private func refreshMemoizedDerivedStateAsync() async {
        let key = currentDerivedCacheKey
        lastDerivedCacheKey = key

        let delta = key.brokerOffset
        let shiftedClosed: [Candle] = abs(delta) > 1e-12
            ? session.closedCandles.map { Self.shiftCandle($0, by: delta) }
            : []
        memoizedShiftedClosedCandles = shiftedClosed

        if let trade = replayContext?.trade {
            memoizedReplayBuild = TradeReplayMarkerBuilder.buildMarkers(
                for: trade,
                candles: session.closedCandles
            )
        } else {
            memoizedReplayBuild = nil
        }

        if key.engine == .nativeLevels {
            let sampleSource = abs(delta) > 1e-12 ? shiftedClosed : session.closedCandles
            let sample = Array(sampleSource.suffix(120))
            let shiftedTraps: [BehavioralTrap]
            if shouldShowSignalLevels {
                shiftedTraps = abs(delta) > 1e-12
                    ? overlays.traps.map { Self.shiftTrap($0, by: delta) }
                    : overlays.traps
            } else {
                shiftedTraps = []
            }
            memoizedScaleResult = ChartScaleRange.compute(
                candles: sample,
                levels: effectiveLevels,
                traps: shiftedTraps
            )

            if let chipID = selectedStrategyChipID,
               let sig = sourceSignal,
               let chip = availableStrategyChips.first(where: { $0.id == chipID }) {
                let rawEvidence: StrategyChartEvidence?
                if let coordinator {
                    rawEvidence = await coordinator.cachedOrBuildStrategyEvidence(
                        chip: chip,
                        signal: sig,
                        chartCandles: session.closedCandles,
                        chartTimeframe: session.timeframe
                    )
                } else {
                    rawEvidence = StrategyChartEvidenceBuilder.build(
                        chip: chip,
                        signal: sig,
                        chartCandles: session.closedCandles,
                        chartTimeframe: session.timeframe
                    )
                }
                guard !Task.isCancelled, currentDerivedCacheKey == key else { return }
                if let rawEvidence {
                    memoizedStrategyEvidence = (abs(delta) > 1e-12)
                        ? Self.shiftStrategyEvidence(rawEvidence, by: delta)
                        : rawEvidence
                } else {
                    memoizedStrategyEvidence = nil
                }
            } else {
                memoizedStrategyEvidence = nil
            }
        } else {
            memoizedScaleResult = nil
            memoizedStrategyEvidence = nil
        }
    }

    // MARK: - Display-Only Broker Offset Shift Helpers (Never Mutates Stored Signals/Outcomes)

    private static func shiftLevels(_ lv: TradeLevels, by delta: Double) -> TradeLevels {
        let eLo = lv.entryLow + delta
        let eHi = lv.entryHigh + delta
        let eMid = lv.entryMid + delta
        let sl = lv.stopLoss + delta
        let t1 = lv.tp1 + delta
        let t2 = lv.tp2 + delta
        guard [eLo, eHi, eMid, sl, t1, t2].allSatisfy({ $0.isFinite && $0 > 0 }) else {
            return lv
        }
        return TradeLevels(
            entryLow: eLo,
            entryHigh: eHi,
            entryMid: eMid,
            stopLoss: sl,
            tp1: t1,
            tp2: t2,
            riskPercent: lv.riskPercent,
            reward1Percent: lv.reward1Percent,
            reward2Percent: lv.reward2Percent,
            riskRewardRatio: lv.riskRewardRatio,
            tp2RiskRewardRatio: lv.tp2RiskRewardRatio,
            isTP2Enabled: lv.isTP2Enabled,
            netRiskRewardRatio: lv.netRiskRewardRatio
        )
    }

    private static func shiftCandle(_ bar: Candle, by delta: Double) -> Candle {
        let o = bar.open + delta
        let h = bar.high + delta
        let l = bar.low + delta
        let c = bar.close + delta
        guard o.isFinite, h.isFinite, l.isFinite, c.isFinite, l > 0 else { return bar }
        return Candle(
            openTimeEpochSeconds: bar.openTimeEpochSeconds,
            closeTimeEpochSeconds: bar.closeTimeEpochSeconds,
            open: o,
            high: h,
            low: l,
            close: c,
            volume: bar.volume,
            isClosed: bar.isClosed
        )
    }

    private static func shiftTrap(_ trap: BehavioralTrap, by delta: Double) -> BehavioralTrap {
        let shiftedLevel = trap.level + delta
        let shiftedExtreme = trap.extremePrice + delta
        guard shiftedLevel.isFinite, shiftedLevel > 0, shiftedExtreme.isFinite, shiftedExtreme > 0 else { return trap }
        return BehavioralTrap(
            id: trap.id,
            symbol: trap.symbol,
            direction: trap.direction,
            triggerKind: trap.triggerKind,
            level: shiftedLevel,
            extremePrice: shiftedExtreme,
            triggerBarIndex: trap.triggerBarIndex,
            triggerEpochSeconds: trap.triggerEpochSeconds,
            state: trap.state,
            returnedAtBarIndex: trap.returnedAtBarIndex,
            invalidatedAtBarIndex: trap.invalidatedAtBarIndex,
            expiresAtEpochSeconds: trap.expiresAtEpochSeconds,
            pierceATRMultiple: trap.pierceATRMultiple,
            rvolMultiple: trap.rvolMultiple,
            detail: trap.detail,
            computedScore: trap.computedScore,
            alignedPillarCount: trap.alignedPillarCount,
            returnedAtEpochSeconds: trap.returnedAtEpochSeconds
        )
    }

    private static func shiftOverlays(_ raw: ChartOverlayData, by delta: Double) -> ChartOverlayData {
        let shiftedZones = raw.zones.map { z in
            let t = z.top + delta
            let b = z.bottom + delta
            guard t.isFinite, b.isFinite, b > 0 else { return z }
            return PriceZoneOverlay(
                id: z.id,
                label: z.label,
                kind: z.kind,
                direction: z.direction,
                top: t,
                bottom: b,
                startBarIndex: z.startBarIndex,
                startEpochSeconds: z.startEpochSeconds
            )
        }
        let shiftedTraps = raw.traps.map { shiftTrap($0, by: delta) }
        let shiftedEvents = raw.structureEvents.map { ev in
            let p = ev.price + delta
            guard p.isFinite, p > 0 else { return ev }
            return StructureOverlayEvent(
                id: ev.id,
                kind: ev.kind,
                direction: ev.direction,
                price: p,
                timestampEpochSeconds: ev.timestampEpochSeconds,
                label: ev.label
            )
        }
        func shiftOpt(_ v: Double?) -> Double? {
            guard let v, (v + delta).isFinite, (v + delta) > 0 else { return v }
            return v + delta
        }
        return ChartOverlayData(
            zones: shiftedZones,
            traps: shiftedTraps,
            structureEvents: shiftedEvents,
            equilibriumPrice: shiftOpt(raw.equilibriumPrice),
            ema20: shiftOpt(raw.ema20),
            ema50: shiftOpt(raw.ema50),
            ema200: shiftOpt(raw.ema200)
        )
    }

    private static func shiftOrderFlowSummary(_ s: ChartOrderFlowSummary, by delta: Double) -> ChartOrderFlowSummary {
        func shiftOpt(_ v: Double?) -> Double? {
            guard let v, (v + delta).isFinite, (v + delta) > 0 else { return v }
            return v + delta
        }
        return ChartOrderFlowSummary(
            obiWeighted: s.obiWeighted,
            cvdRatio: s.cvdRatio,
            divergenceTag: s.divergenceTag,
            absorptionTag: s.absorptionTag,
            alignment: s.alignment,
            venue: s.venue,
            isLiveStream: s.isLiveStream,
            bidWallPrice: shiftOpt(s.bidWallPrice),
            bidWallConfirmed: s.bidWallConfirmed,
            askWallPrice: shiftOpt(s.askWallPrice),
            askWallConfirmed: s.askWallConfirmed,
            spreadBps: s.spreadBps,
            bidWallDistanceBps: s.bidWallDistanceBps,
            askWallDistanceBps: s.askWallDistanceBps,
            bidWallSizeMultiple: s.bidWallSizeMultiple,
            askWallSizeMultiple: s.askWallSizeMultiple,
            longLiquidationRatio: s.longLiquidationRatio,
            shortLiquidationRatio: s.shortLiquidationRatio,
            liquidationExhaustionDirectionRaw: s.liquidationExhaustionDirectionRaw,
            compositeScore: s.compositeScore,
            confirmedWallBlocksTP1: s.confirmedWallBlocksTP1,
            tradeSampleCount: s.tradeSampleCount,
            capturedAtEpochSeconds: s.capturedAtEpochSeconds,
            divergenceRaw: s.divergenceRaw,
            absorptionRaw: s.absorptionRaw,
            isLowLiquidity: s.isLowLiquidity,
            blockingWallPrice: shiftOpt(s.blockingWallPrice)
        )
    }

    private static func shiftStrategyEvidence(_ ev: StrategyChartEvidence, by delta: Double) -> StrategyChartEvidence {
        func shiftPositive(_ value: Double) -> Double {
            let shifted = value + delta
            return (shifted.isFinite && shifted > 0) ? shifted : value
        }
        func shiftOptPositive(_ value: Double?) -> Double? {
            guard let value else { return nil }
            let shifted = value + delta
            return (shifted.isFinite && shifted > 0) ? shifted : value
        }
        let shiftedCandles = ev.causalCandles.map { c in
            let o = c.open + delta
            let h = c.high + delta
            let l = c.low + delta
            let cl = c.close + delta
            let hl = c.highlightPrice + delta
            guard o.isFinite, h.isFinite, l.isFinite, cl.isFinite, hl.isFinite,
                  o > 0, h > 0, l > 0, cl > 0, hl > 0
            else { return c }
            return StrategyCandleEvidence(
                id: c.id,
                barEpochSeconds: c.barEpochSeconds,
                open: o,
                high: h,
                low: l,
                close: cl,
                highlightPrice: hl,
                badgeNumber: c.badgeNumber,
                role: c.role
            )
        }
        let shiftedZones = ev.zones.map { z in
            let t = z.top + delta
            let b = z.bottom + delta
            guard t.isFinite, b.isFinite, t > 0, b > 0 else { return z }
            return StrategyZoneGeometry(
                id: z.id,
                label: z.label,
                top: t,
                bottom: b,
                startEpochSeconds: z.startEpochSeconds,
                endEpochSeconds: z.endEpochSeconds,
                midpoint: shiftOptPositive(z.midpoint),
                direction: z.direction
            )
        }
        let shiftedLines = ev.lines.map { l in
            let sp = l.startPrice + delta
            let ep = l.endPrice + delta
            guard sp.isFinite, ep.isFinite, sp > 0, ep > 0 else { return l }
            return StrategyLineGeometry(
                id: l.id,
                label: l.label,
                startEpochSeconds: l.startEpochSeconds,
                startPrice: sp,
                endEpochSeconds: l.endEpochSeconds,
                endPrice: ep,
                isDashed: l.isDashed,
                direction: l.direction
            )
        }
        let shiftedAnchor = StrategyIndicatorAnchor(
            label: ev.indicatorAnchor.label,
            epochSeconds: ev.indicatorAnchor.epochSeconds,
            price: shiftPositive(ev.indicatorAnchor.price),
            direction: ev.indicatorAnchor.direction,
            placeAboveBar: ev.indicatorAnchor.placeAboveBar
        )
        return StrategyChartEvidence(
            chip: ev.chip,
            symbol: ev.symbol,
            signalTimeframe: ev.signalTimeframe,
            chartTimeframe: ev.chartTimeframe,
            formationExplanation: ev.formationExplanation,
            causalCandles: shiftedCandles,
            invalidationPrice: shiftOptPositive(ev.invalidationPrice),
            invalidationHeadline: ev.invalidationHeadline,
            invalidationExplanation: ev.invalidationExplanation,
            zones: shiftedZones,
            lines: shiftedLines,
            indicatorAnchor: shiftedAnchor,
            emphasizeEMA: ev.emphasizeEMA,
            emphasizeVolumeBarEpoch: ev.emphasizeVolumeBarEpoch
        )
    }

    private func openInTradingView() {
        let deepURL = TradingViewSymbolMapper.deepLinkURL(for: symbol, timeframe: session.timeframe)
        let webURL = TradingViewSymbolMapper.webFallbackURL(for: symbol, timeframe: session.timeframe)
        Task { @MainActor in
            if let deep = deepURL {
                let opened = await UIApplication.shared.open(deep)
                if !opened, let fallback = webURL {
                    _ = await UIApplication.shared.open(fallback)
                }
            } else if let fallback = webURL {
                _ = await UIApplication.shared.open(fallback)
            }
        }
    }

    private var currentReferencePrice: Double? {
        displayFormingCandle?.close ?? displayClosedCandles.last?.close ?? effectiveLevels?.entryMid ?? levels?.entryMid
    }

    private var activePricePrecision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: symbol,
            marketClass: marketClass,
            referencePrice: currentReferencePrice
        )
    }

    private var lastClosedUTCLabel: String {
        guard let last = session.closedCandles.last else { return "No closed bars" }
        let use24 = use24HourTime
        let useUTC = useUTCTimeZone
        if session.timeframe == .d1 {
            return "Closed \(TimeDisplayFormatter.formatDate(last.closeTimeEpochSeconds, useUTCTimeZone: useUTC))"
        }
        return "Closed \(TimeDisplayFormatter.formatShortTime(epochSeconds: last.closeTimeEpochSeconds, use24Hour: use24, useUTC: useUTC))"
    }

    public var body: some View {
        let prec = activePricePrecision
        let activeReplayBuild: TradeReplayMarkerBuilder.BuildResult? = {
            if let cached = memoizedReplayBuild { return cached }
            guard let trade = replayContext?.trade else { return nil }
            return TradeReplayMarkerBuilder.buildMarkers(for: trade, candles: session.closedCandles)
        }()

        NavigationStack {
            VStack(spacing: 0) {
                // Trade Replay Outcome Banner
                if let trade = replayContext?.trade {
                    replayOutcomeBanner(trade: trade, build: activeReplayBuild)
                    Divider().overlay(theme.hairline)
                }

                // Signal Summary + Live Quote + Collapsible Entry/SL/TP1/TP2 Strip
                if let lv = effectiveLevels {
                    collapsibleRiskStrip(levels: lv, precision: prec, scaleResult: memoizedScaleResult)
                    Divider().overlay(theme.hairline)
                } else {
                    if !isReplayMode, let liveService = coordinator?.livePriceService {
                        ChartSheetLiveQuoteOnlyBar(
                            symbol: symbol,
                            precision: prec,
                            priceOffset: appliedNativeBrokerOffset,
                            showNativeOnlyBadge: hasConfiguredBrokerOffset && activeChartEngine == .tradingViewWeb,
                            livePriceService: liveService
                        )
                        Divider().overlay(theme.hairline)
                    }
                    if !availableStrategyChips.isEmpty {
                        strategyChipsRow(chips: availableStrategyChips)
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(theme.surface)
                        Divider().overlay(theme.hairline)
                    }
                }

                // Live Timeframe & Native Overlay Controls Bar
                if coordinator != nil && !isReplayMode {
                    chartControlsBar
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(theme.surface)
                    Divider().overlay(theme.hairline)
                }

                // TradingView | Levels Switcher & Deep-Link Bar
                if showSurfaceSwitcherBar {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Picker("Chart Mode", selection: $surfaceMode) {
                            Text("TradingView").tag(SurfaceMode.tradingView)
                            Text("Levels").tag(SurfaceMode.levels)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)
                        .accessibilityIdentifier("chart.sheet.modePicker")

                        Spacer(minLength: DesignTokens.Spacing.xxs)

                        Button {
                            openInTradingView()
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                Text("Open in TradingView")
                                    .font(.caption2.weight(.semibold))
                                Image(systemName: "arrow.up.right.square")
                                    .font(.caption2.weight(.semibold))
                            }
                            .foregroundStyle(theme.textPrimary)
                            .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.sm)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open \(symbol) in TradingView app or browser")
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                    .background(theme.surface)
                    Divider().overlay(theme.hairline)
                }

                // ETF Proxy Notice Banner (Levels mode)
                if activeChartEngine == .nativeLevels, let proxy = proxySymbolUsed {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(theme.warning)
                            .accessibilityHidden(true)
                        Text("ETF Proxy: \(proxy) — index levels hidden to avoid scale mismatch.")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(theme.textPrimary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .background(theme.warning.opacity(0.14))
                }

                // Inline Load Error (Levels mode only)
                if let err = loadError, activeChartEngine == .nativeLevels {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(theme.negative)
                            .accessibilityHidden(true)
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .background(theme.negative.opacity(0.14))
                }

                // Main Interactive Chart Surface
                ZStack {
                    ConfluenceChartContainerView(
                        selectedEngine: activeChartEngine,
                        symbol: symbol,
                        closedCandles: displayClosedCandles,
                        formingCandle: displayFormingCandle,
                        fitRequestToken: session.fitRequestToken,
                        overlayModel: activeOverlayModel,
                        replayMarkers: activeReplayBuild?.markers ?? [],
                        pricePrecision: prec,
                        timeframe: session.timeframe,
                        isDark: colorScheme == .dark,
                        showMovingAverages: activeLayers.contains(.movingAverages),
                        showRiskRewardZones: activeLayers.contains(.riskRewardZones) && activeLayers.contains(.tradeLevels),
                        showKillzoneBands: activeLayers.contains(.killzoneBands),
                        isRulerModeActive: $isRulerModeActive,
                        viewportJumpRequest: session.jumpRequest,
                        isReplayMode: isReplayMode,
                        onReturnToSetup: {
                            if let ts = activeOverlayModel.entryTimestamp {
                                session.requestJump(toEpoch: ts)
                            }
                        },
                        focusedStrategyEvidence: memoizedStrategyEvidence,
                        use24HourTime: use24HourTime,
                        useUTCTimeZone: useUTCTimeZone,
                        onInspectStrategy: { evidence in
                            inspectedStrategyEvidence = evidence
                        },
                        onVisibleLeftEdgeChanged: { visibleFromLogical in
                            loadOlderPageIfNeeded(visibleFromLogical: visibleFromLogical)
                        },
                        tradingViewPreferDesktop: Binding(
                            get: { coordinator?.settings.payload.tradingViewPreferDesktop ?? false },
                            set: { newVal in
                                coordinator?.settings.payload.tradingViewPreferDesktop = newVal
                            }
                        )
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if isReplayMode,
                       activeChartEngine == .nativeLevels,
                       let trade = replayContext?.trade,
                       let replayBuild = activeReplayBuild,
                       (replayBuild.hasEntryBar || replayBuild.hasExitBar) {
                        replayJumpPillsOverlay(trade: trade, build: replayBuild)
                    }

                    if activeChartEngine == .nativeLevels && session.isLoadingInitial && session.closedCandles.isEmpty {
                        ChartLoadingSkeletonView(
                            symbol: symbol,
                            timeframeLabel: session.timeframe.displayLabel
                        )
                        .allowsHitTesting(false)
                    } else if activeChartEngine == .nativeLevels && (session.isLoadingInitial || session.isLoadingOlder) {
                        VStack {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                ProgressView()
                                    .tint(theme.accent)
                                Text(session.isLoadingOlder ? "Loading older bars..." : "Loading \(session.timeframe.displayLabel)...")
                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                            }
                            .padding(.horizontal, DesignTokens.Spacing.md)
                            .padding(.vertical, DesignTokens.Spacing.xs)
                            .liquidGlassControl(.regular, interactive: false)
                            .padding(.top, DesignTokens.Spacing.xs)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                }

                // Footer: Attribution + Symbol or Loaded Bars
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(activeChartEngine.attributionLabel)
                        .font(.caption2)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.Spacing.xxs)
                    if activeChartEngine == .tradingViewWeb {
                        Text(TradingViewSymbolMapper.tradingViewSymbol(for: symbol))
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text("\(session.closedCandles.count) bars · \(activeProviderName) · \(lastClosedUTCLabel)")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(theme.surface)
            }
            .background {
                ZStack {
                    theme.canvas.ignoresSafeArea()
                    if !isReplayMode, let liveService = coordinator?.livePriceService {
                        NativeChartLiveQuoteBridgeLeaf(
                            symbol: symbol,
                            isActive: activeChartEngine == .nativeLevels,
                            livePriceService: liveService,
                            onQuote: { quote in
                                session.ingestLiveQuote(quote)
                            }
                        )
                    }
                }
            }
            .navigationTitle(isReplayMode ? "Replay · \(symbol) \(session.timeframe.displayLabel)" : "\(symbol) · \(session.timeframe.displayLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if coordinator != nil && !isReplayMode {
                        Button {
                            if activeChartEngine == .tradingViewWeb {
                                TradingViewWebSessionManager.shared.reload()
                            } else {
                                scheduleReloadChartData()
                            }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityLabel("Refresh chart")
                        .disabled(activeChartEngine == .nativeLevels && session.isLoadingInitial)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("chart.sheet.done")
                }
            }
            .task {
                await refreshMemoizedDerivedStateAsync()
                if !isReplayMode {
                    coordinator?.livePriceService.acquire(owner: "chart_\(symbol)_\(sheetInstanceId)", symbols: [symbol])
                    if activeChartEngine == .nativeLevels {
                        focusOrderFlowIfEligible()
                        if session.closedCandles.count < 120 {
                            scheduleReloadChartData()
                        }
                    }
                }
            }
            .task(id: currentDerivedCacheKey) {
                await refreshMemoizedDerivedStateAsync()
            }
            .onChange(of: surfaceMode) { _, newMode in
                if newMode == .levels && !isReplayMode {
                    focusOrderFlowIfEligible()
                    if session.closedCandles.count < 120 || lastLoadedNativeTimeframe != session.timeframe {
                        scheduleReloadChartData()
                    }
                } else if newMode == .tradingView && !isReplayMode {
                    isRulerModeActive = false
                    inspectedStrategyEvidence = nil
                    loadTask?.cancel()
                    loadTask = nil
                    olderPageTask?.cancel()
                    olderPageTask = nil
                    loadGuard.invalidateAll(session: session)
                    coordinator?.liveOrderFlowService.unfocus(symbol: symbol)
                }
            }
            .onChange(of: coordinator?.settings.payload.showTradingViewOption) { _, allowTV in
                if allowTV == false && surfaceMode != .levels {
                    surfaceMode = .levels
                }
            }
            .onDisappear {
                loadTask?.cancel()
                loadTask = nil
                olderPageTask?.cancel()
                olderPageTask = nil
                loadGuard.invalidateAll(session: session)
                if !isReplayMode {
                    coordinator?.livePriceService.release(owner: "chart_\(symbol)_\(sheetInstanceId)")
                    coordinator?.liveOrderFlowService.unfocus(symbol: symbol)
                }
            }
        }
        .interactiveDismissDisabled(true)
        .sheet(item: $inspectedStrategyEvidence) { evidence in
            StrategyEvidenceSheetView(
                evidence: evidence,
                precision: prec,
                use24HourTime: use24HourTime,
                useUTCTimeZone: useUTCTimeZone,
                onDismiss: { inspectedStrategyEvidence = nil }
            )
            .environment(\.designTheme, theme)
            .presentationDetents([.fraction(0.42), .medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(DesignTokens.Radius.sheet)
        }
    }

    private func focusOrderFlowIfEligible() {
        guard !isReplayMode,
              marketClass == .crypto,
              coordinator?.settings.payload.isOrderFlowEnabled == true
        else { return }
        // Pass raw un-offset exchange levels to LiveOrderFlowService so wall distances match exchange order books.
        let focusDir: TradeDirection = sourceSignal?.direction
            ?? levels.map { $0.tp1 >= $0.entryMid ? .long : .short }
            ?? .neutral
        coordinator?.liveOrderFlowService.focus(
            symbol: symbol,
            assetClass: marketClass,
            direction: focusDir,
            entryPrice: levels?.entryMid,
            takeProfit1: levels?.tp1
        )
    }

    // MARK: - Collapsible Signal & Risk Strip

    private func collapsibleRiskStrip(
        levels lv: TradeLevels,
        precision prec: ChartPricePrecision,
        scaleResult: ChartScaleResult?
    ) -> some View {
        let chips = availableStrategyChips
        let nonCoreOffScale = (scaleResult?.offScaleOverlays ?? []).filter { notice in
            !["entry", "sl", "t1", "t2"].contains(notice.id)
        }

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                if let sig = sourceSignal {
                    let isLong = sig.direction == .long
                    let dirColor = isLong ? theme.positive : theme.negative
                    HStack(spacing: 3) {
                        Image(systemName: isLong ? "arrow.up.right" : "arrow.down.right")
                            .font(.caption2.weight(.bold))
                        Text(isLong ? "BUY" : "SELL")
                            .font(.caption2.weight(.bold))
                        Text("· \(WinRateBadgeView.rawScoreLabel(sig.confidencePercent))")
                            .font(DesignTokens.Typography.compactValue.weight(.bold))
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(dirColor)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, 3)
                    .background(dirColor.opacity(0.14), in: Capsule())
                }
                if !isReplayMode, let liveService = coordinator?.livePriceService {
                    ChartSheetLiveQuoteInlineLeaf(
                        symbol: symbol,
                        precision: prec,
                        priceOffset: appliedNativeBrokerOffset,
                        livePriceService: liveService
                    )
                }
                Spacer(minLength: DesignTokens.Spacing.xxs)
                Button {
                    withAnimation(reduceMotion ? nil : DesignTokens.Motion.quick) {
                        showRiskStrip.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Signal & Levels")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: showRiskStrip ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(theme.textSecondary)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showRiskStrip ? "Collapse signal and levels strip" : "Expand signal and levels strip")
            }

            if showRiskStrip {
                if hasConfiguredBrokerOffset {
                    brokerOffsetNoticeBadge(precision: prec)
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    levelPill("Entry", prec.format(lv.entryMid), sub: "R:R 1:\(String(format: "%.1f", lv.riskRewardRatio))", theme.accent)
                    levelPill(
                        "Stop loss",
                        prec.format(lv.stopLoss),
                        sub: "-\(String(format: "%.2f", lv.riskPercent))%",
                        theme.negative
                    )
                    levelPill(
                        "Target 1",
                        prec.format(lv.tp1),
                        sub: "+\(String(format: "%.2f", lv.reward1Percent))%",
                        theme.positive
                    )
                    if lv.isTP2Enabled {
                        levelPill(
                            "Target 2",
                            prec.format(lv.tp2),
                            sub: "+\(String(format: "%.2f", lv.reward2Percent))% · 1:\(String(format: "%.1f", lv.tp2RiskRewardRatio))",
                            theme.positive
                        )
                    }
                }

                if !chips.isEmpty {
                    strategyChipsRow(chips: chips)
                }

                if let mtfSnap = coordinator?.mtfSnapshot(
                    for: symbol,
                    referenceDirection: sourceSignal?.direction ?? replayContext?.trade.direction
                ), !mtfSnap.timeframes.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        MTFAlignmentMatrixView(snapshot: mtfSnap, compact: true)
                    }
                }

                if !nonCoreOffScale.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            ForEach(nonCoreOffScale) { notice in
                                Text("\(notice.label) off-scale (\(prec.format(notice.price)))")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.warning)
                                    .padding(.horizontal, DesignTokens.Spacing.xs)
                                    .padding(.vertical, 3)
                                    .background(theme.warning.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .background(theme.surface)
    }

    @ViewBuilder
    private func brokerOffsetNoticeBadge(precision prec: ChartPricePrecision) -> some View {
        let sign = configuredBrokerOffset >= 0 ? "+" : "-"
        let mag = prec.format(abs(configuredBrokerOffset))
        if activeChartEngine == .nativeLevels {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: "arrow.up.and.down.circle.fill")
                    .font(.caption2.weight(.semibold))
                Text("Broker Offset \(sign)\(mag)")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
            }
            .foregroundStyle(theme.accent)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, 3)
            .background(theme.accentSubtle, in: Capsule())
            .accessibilityLabel("Broker price offset active: \(sign)\(mag)")
        } else {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: "info.circle.fill")
                    .font(.caption2.weight(.semibold))
                Text("Broker Offset (Native Levels only)")
                    .font(.caption2.weight(.semibold))
            }
            .foregroundStyle(theme.warning)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, 3)
            .background(theme.warning.opacity(0.14), in: Capsule())
            .accessibilityLabel("Broker price offset applies to Native Levels mode only; TradingView shows native exchange feed")
        }
    }

    private func strategyChipsRow(chips: [StrategyChipItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                let isAllSelected = (selectedStrategyChipID == nil)
                Button {
                    selectedStrategyChipID = nil
                    inspectedStrategyEvidence = nil
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Text("All")
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .foregroundStyle(isAllSelected ? theme.onAccent : theme.textSecondary)
                        .compactPillChrome(
                            fill: isAllSelected ? theme.accent : theme.surfaceElevated,
                            horizontalPadding: DesignTokens.Spacing.sm
                        )
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isAllSelected ? .isSelected : [])

                ForEach(chips) { chip in
                    let isSelected = (selectedStrategyChipID == chip.id)
                    let chipAccent = theme.color(for: chip.direction)
                    let selectedInk = (chip.direction == .neutral) ? theme.onAccent : theme.onStatusFill
                    Button {
                        if isSelected {
                            selectedStrategyChipID = nil
                            inspectedStrategyEvidence = nil
                        } else {
                            selectedStrategyChipID = chip.id
                            inspectedStrategyEvidence = nil
                            if surfaceMode != .levels {
                                surfaceMode = .levels
                            }
                        }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Circle()
                                .fill(isSelected ? selectedInk : chipAccent)
                                .frame(width: 5, height: 5)
                            Text(chip.shortTitle)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isSelected ? selectedInk : theme.textPrimary)
                        .compactPillChrome(
                            fill: isSelected ? chipAccent : theme.surfaceElevated,
                            horizontalPadding: DesignTokens.Spacing.sm
                        )
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Highlight \(chip.fullTitle) on chart")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private func replayOutcomeBanner(
        trade: StrategyTradeItem,
        build: TradeReplayMarkerBuilder.BuildResult?
    ) -> some View {
        let accent: Color
        let icon: String
        let headline: String
        let rStr = String(format: "%+.2fR", trade.netRMultiple)

        let exitTimeStr: String = {
            guard let ts = trade.exitEpochSeconds else { return "" }
            return " at \(TimeDisplayFormatter.formatDateTime(epochSeconds: ts, use24Hour: use24HourTime, useUTC: useUTCTimeZone))"
        }()

        switch trade.status {
        case .tp2Win:
            accent = theme.positive; icon = "checkmark.seal.fill"
            headline = "Target 2 WIN \(rStr)\(exitTimeStr)"
        case .tp1Win:
            accent = theme.positive; icon = "checkmark.circle.fill"
            headline = "Target 1 WIN \(rStr)\(exitTimeStr)"
        case .slLoss:
            accent = theme.negative; icon = "xmark.octagon.fill"
            headline = "Stop loss HIT \(rStr)\(exitTimeStr)"
        case .expired:
            accent = theme.textSecondary; icon = "clock.badge.xmark"
            headline = "EXPIRED (No level hit within window)"
        case .notFilled:
            accent = theme.textSecondary; icon = "tray.and.arrow.down"
            headline = "NOT FILLED (Entry zone untouched)"
        case .invalidated:
            accent = theme.warning; icon = "exclamationmark.triangle"
            headline = "INVALIDATED BEFORE FILL"
        case .pending:
            accent = theme.textSecondary; icon = "clock"
            headline = "PENDING FILL · \(trade.direction.rawValue.uppercased())"
        case .open:
            accent = theme.accent; icon = "hourglass"
            headline = "OPEN (FILLED) · \(trade.direction.rawValue.uppercased())"
        }

        let missingExitNote = (trade.exitEpochSeconds != nil && !trade.status.isActive && build?.hasExitBar == false)

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Image(systemName: icon)
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(headline)
                    .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: DesignTokens.Spacing.xxs)
                Text(WinRateBadgeView.rawScoreLabel(trade.confidencePercent))
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
            }
            if missingExitNote {
                Text("Historical exit bar predates the loaded bar window; showing cached entry snapshot.")
                    .font(.caption2)
                    .foregroundStyle(theme.warning)
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xs)
        .background(accent.opacity(0.14))
    }

    private var chartControlsBar: some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            // Timeframe pills (15m | 30m | 1H | 4H | 1D) with 44pt invisible hit height
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(Timeframe.allCases, id: \.self) { tf in
                        let isSelected = (session.timeframe == tf)
                        Button {
                            guard session.timeframe != tf else { return }
                            olderPageTask?.cancel()
                            olderPageTask = nil
                            let isNativeActive = (activeChartEngine == .nativeLevels)
                            loadGuard.invalidateForTimeframeChange(
                                session: session,
                                isNativeLevelsActive: isNativeActive
                            )
                            session.timeframe = tf
                            if isNativeActive {
                                scheduleReloadChartData()
                            } else {
                                loadTask?.cancel()
                                loadTask = nil
                            }
                        } label: {
                            Text(tf.displayLabel)
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(isSelected ? theme.onAccent : theme.textSecondary)
                                .compactPillChrome(
                                    fill: isSelected ? theme.accent : theme.surfaceElevated,
                                    horizontalPadding: DesignTokens.Spacing.xs
                                )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(tf.displayLabel) timeframe")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            // Overlay Layers Toggle, Ruler & Reset (Native Levels Canvas only)
            if activeChartEngine == .nativeLevels {
                Button {
                    isRulerModeActive.toggle()
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Image(systemName: "ruler")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(isRulerModeActive ? theme.onAccent : theme.textPrimary)
                        .compactPillChrome(
                            fill: isRulerModeActive ? theme.accent : theme.surfaceElevated,
                            horizontalPadding: DesignTokens.Spacing.xs
                        )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isRulerModeActive ? "Disable 2-point ruler" : "Enable 2-point ruler")
                .accessibilityAddTraits(isRulerModeActive ? .isSelected : [])

                Menu {
                    layerToggleButton("Trade Levels", layer: .tradeLevels)
                    layerToggleButton("Risk / Reward Zones", layer: .riskRewardZones)
                    layerToggleButton("FVG / OB & Liquidity", layer: .zones)
                    layerToggleButton("Behavioral Traps", layer: .traps)
                    layerToggleButton("Order Flow Walls", layer: .walls)
                    layerToggleButton("Moving Averages", layer: .movingAverages)
                    if session.timeframe != .d1 {
                        layerToggleButton("Killzone Bands", layer: .killzoneBands)
                    }
                } label: {
                    Image(systemName: "square.3.layers.3d")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(activeLayers == .defaultVisible ? theme.textPrimary : theme.accent)
                        .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.xs)
                }
                .accessibilityLabel("Chart Overlay Layers")

                Button {
                    session.requestResetView()
                } label: {
                    Text("Reset")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.xs)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Reset chart zoom and pan")
            }
        }
    }

    @ViewBuilder
    private func replayJumpPillsOverlay(
        trade: StrategyTradeItem,
        build: TradeReplayMarkerBuilder.BuildResult
    ) -> some View {
        let entryEpoch = build.markers.first(where: { $0.kind == .entry })?.timeEpochSeconds ?? trade.entryEpochSeconds
        let exitEpoch: TimeInterval? = build.markers.last(where: { $0.kind != .entry })?.timeEpochSeconds ?? trade.exitEpochSeconds
        let exitTone: Color = {
            switch trade.status {
            case .tp1Win, .tp2Win: return theme.positive
            case .slLoss: return theme.negative
            case .invalidated: return theme.warning
            default: return theme.accent
            }
        }()

        HStack(spacing: DesignTokens.Spacing.xs) {
            if build.hasEntryBar {
                Button {
                    session.requestJump(toEpoch: entryEpoch)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: "arrow.down.to.line")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(theme.accent)
                        Text("Jump to Entry")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
                    .liquidGlassControl(.regular, in: Capsule(), interactive: true, tint: theme.accent)
                    .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump chart viewport to trade entry candle")
            }

            if build.hasExitBar, let exitEpoch {
                Button {
                    session.requestJump(toEpoch: exitEpoch)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: "flag.checkered")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(exitTone)
                        Text("Jump to Exit")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
                    .liquidGlassControl(.regular, in: Capsule(), interactive: true, tint: exitTone)
                    .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump chart viewport to trade exit candle")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
        .padding(.leading, DesignTokens.Spacing.xs)
        .padding(.bottom, 26)
    }

    @ViewBuilder
    private func layerToggleButton(_ title: String, layer: ChartOverlayLayerSet) -> some View {
        Button {
            toggleOverlayLayer(layer)
        } label: {
            if activeLayers.contains(layer) {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func scheduleReloadChartData() {
        loadTask?.cancel()
        loadTask = nil
        olderPageTask?.cancel()
        olderPageTask = nil
        guard let token = loadGuard.prepareInitialLoad(
            session: session,
            isNativeLevelsActive: activeChartEngine == .nativeLevels,
            hasCoordinator: coordinator != nil
        ) else { return }
        loadTask = Task { @MainActor in
            await reloadChartData(token: token)
        }
    }

    private func reloadChartData(token: ChartLoadGenerationGuard.InitialLoadToken) async {
        var didFinish = false
        defer {
            loadGuard.cleanupInitialLoadIfNeeded(
                token: token,
                didFinish: didFinish,
                session: session
            )
            if loadGuard.isCurrentInitialLoad(token) {
                loadTask = nil
            }
        }
        guard !Task.isCancelled, loadGuard.isCurrentInitialLoad(token) else { return }

        let targetTimeframe = session.timeframe
        guard loadGuard.beginInitialLoadIfCurrent(
            token: token,
            isCancelled: Task.isCancelled,
            isNativeLevelsActive: activeChartEngine == .nativeLevels,
            hasCoordinator: coordinator != nil,
            session: session,
            timeframe: targetTimeframe
        ), let coordinator else { return }

        loadError = nil

        do {
            let res = try await coordinator.fetchChartCandles(
                symbol: symbol,
                timeframe: targetTimeframe,
                limit: 500
            )
            guard loadGuard.canCommitInitialLoad(
                token: token,
                isCancelled: Task.isCancelled,
                isNativeLevelsActive: activeChartEngine == .nativeLevels,
                expectedTimeframe: targetTimeframe,
                currentTimeframe: session.timeframe
            ) else { return }
            guard !res.candles.isEmpty else {
                loadError = "Provider returned 0 closed candles for \(symbol)."
                return
            }
            activeProviderName = res.providerName
            proxySymbolUsed = res.proxySymbolUsed
            session.finishInitialLoad(candles: res.candles)
            lastLoadedNativeTimeframe = targetTimeframe
            didFinish = true
        } catch is CancellationError {
            return
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return
        } catch {
            if loadGuard.canCommitInitialLoad(
                token: token,
                isCancelled: Task.isCancelled,
                isNativeLevelsActive: activeChartEngine == .nativeLevels,
                expectedTimeframe: targetTimeframe,
                currentTimeframe: session.timeframe
            ) {
                loadError = error.localizedDescription
            }
        }
    }

    /// Pan-left historical paging up to 5,000 bars (`ChartPagingPolicy.maxLoadedBars`) without shifting visible bars.
    private func loadOlderPageIfNeeded(visibleFromLogical: Double) {
        guard activeChartEngine == .nativeLevels,
              !isReplayMode,
              olderPageTask == nil,
              let coordinator,
              let oldestOpen = session.oldestOpenTimeEpochSeconds
        else { return }

        guard ChartPagingPolicy.shouldRequestOlderPage(
            visibleFromLogical: visibleFromLogical,
            currentBarCount: session.closedCandles.count,
            isLoadingInitial: session.isLoadingInitial,
            isLoadingOlder: session.isLoadingOlder,
            hasReachedHistoryEnd: session.hasReachedHistoryEnd
        ) else { return }

        let targetTF = session.timeframe
        let token = loadGuard.reserveOlderPageToken()
        olderPageTask = Task { @MainActor in
            await loadOlderPage(
                token: token,
                targetTimeframe: targetTF,
                oldestOpen: oldestOpen,
                coordinator: coordinator
            )
        }
    }

    private func loadOlderPage(
        token: ChartLoadGenerationGuard.OlderPageToken,
        targetTimeframe: Timeframe,
        oldestOpen: TimeInterval,
        coordinator: MarketScannerCoordinator
    ) async {
        var didFinish = false
        defer {
            loadGuard.cleanupOlderPageLoadIfNeeded(
                token: token,
                didFinish: didFinish,
                session: session
            )
            if loadGuard.isCurrentOlderPage(token) {
                olderPageTask = nil
            }
        }
        guard loadGuard.beginOlderPageLoadIfCurrent(
            token: token,
            isCancelled: Task.isCancelled,
            isNativeLevelsActive: activeChartEngine == .nativeLevels,
            expectedTimeframe: targetTimeframe,
            session: session
        ) else { return }

        do {
            let res = try await coordinator.fetchChartCandles(
                symbol: symbol,
                timeframe: targetTimeframe,
                limit: 500,
                endTimeEpochSeconds: oldestOpen - 1.0
            )
            guard loadGuard.canCommitOlderPageLoad(
                token: token,
                isCancelled: Task.isCancelled,
                isNativeLevelsActive: activeChartEngine == .nativeLevels,
                expectedTimeframe: targetTimeframe,
                currentTimeframe: session.timeframe
            ) else { return }
            let serverNow = res.serverDateEpochSeconds ?? Date().timeIntervalSince1970
            session.finishOlderPageLoad(olderCandles: res.candles, serverNowEpochSeconds: serverNow)
            didFinish = true
        } catch {
            // defer guarantees failOlderPageLoad() if this token still owns the older-page generation
        }
    }

    private func levelPill(_ title: String, _ value: String, sub: String?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(color)
            Text(value)
                .font(DesignTokens.Typography.secondary.weight(.semibold).monospacedDigit())
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let sub {
                Text(sub)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Isolated Live-Quote Leaves (Prevents 2Hz WebSocket Ticks From Churning Chart Parent or TradingView WebView)

private struct NativeChartLiveQuoteBridgeLeaf: View {
    let symbol: String
    let isActive: Bool
    let livePriceService: LivePriceService
    let onQuote: (LivePriceQuote) -> Void

    var body: some View {
        let quote = isActive ? livePriceService.slot(for: symbol).quote : nil
        Color.clear
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onChange(of: quote, initial: true) { _, nextQuote in
                guard isActive, let q = nextQuote else { return }
                onQuote(q)
            }
    }
}

private struct ChartSheetLiveQuoteInlineLeaf: View {
    let symbol: String
    let precision: ChartPricePrecision
    let priceOffset: Double
    let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

    var body: some View {
        let quote = livePriceService.slot(for: symbol).quote
        HStack(spacing: DesignTokens.Spacing.xxs) {
            if let q = quote {
                let shifted = q.price + priceOffset
                let displayPrice = (shifted.isFinite && shifted > 0) ? shifted : q.price
                Text(precision.format(displayPrice))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            ChartSheetFreshnessBadge(quote: quote)
        }
    }
}

private struct ChartSheetLiveQuoteOnlyBar: View {
    let symbol: String
    let precision: ChartPricePrecision
    let priceOffset: Double
    let showNativeOnlyBadge: Bool
    let livePriceService: LivePriceService

    @Environment(\.designTheme) private var theme

    var body: some View {
        if let quote = livePriceService.slot(for: symbol).quote {
            let shifted = quote.price + priceOffset
            let displayPrice = (shifted.isFinite && shifted > 0) ? shifted : quote.price
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Live \(precision.format(displayPrice))")
                    .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                ChartSheetFreshnessBadge(quote: quote)
                if abs(priceOffset) > 1e-12 {
                    let sign = priceOffset >= 0 ? "+" : "-"
                    Text("Offset \(sign)\(precision.format(abs(priceOffset)))")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .lineLimit(1)
                } else if showNativeOnlyBadge {
                    Text("Broker Offset (Native Levels only)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(theme.warning)
                        .lineLimit(1)
                }
                Spacer(minLength: DesignTokens.Spacing.xxs)
                Text(quote.sourceLabel)
                    .font(.caption2)
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .background(theme.surface)
        }
    }
}

private struct ChartSheetFreshnessBadge: View {
    let quote: LivePriceQuote?

    @Environment(\.designTheme) private var theme

    var body: some View {
        if let q = quote {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                badgeContent(quote: q, nowEpoch: context.date.timeIntervalSince1970)
            }
        } else {
            badgeContent(quote: nil, nowEpoch: Date().timeIntervalSince1970)
        }
    }

    private func badgeContent(quote: LivePriceQuote?, nowEpoch: TimeInterval) -> some View {
        let freshness = quote?.freshness(nowEpochSeconds: nowEpoch) ?? .offline
        let text: String = {
            switch freshness {
            case .live:
                return quote?.isStreaming == true ? "LIVE" : "~10s"
            case .delayed:
                return "DELAYED"
            case .offline:
                return "OFFLINE"
            }
        }()
        let color: Color = {
            switch freshness {
            case .live: return quote?.isStreaming == true ? theme.positive : theme.textSecondary
            case .delayed: return theme.warning
            case .offline: return theme.negative
            }
        }()
        return HStack(spacing: DesignTokens.Spacing.xxs) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.caption2.weight(.bold))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Feed status \(text)")
    }
}
