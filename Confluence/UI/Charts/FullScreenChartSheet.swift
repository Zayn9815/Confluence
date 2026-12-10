import SwiftUI
import UIKit
import SignalEngine

/// Pure deterministic helper that snaps Trade Replay Entry & Exit timestamps onto the exact
/// sorted closed candles present on the chart, producing engine-agnostic `ChartReplayMarker` pins.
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
                colorHex: 0xDEB853,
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
                    colorHex: 0x10B981,
                    text: "T2 WIN \(rText)",
                    size: 1.6
                )
            case .tp1Win:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: isLong ? .aboveBar : .belowBar,
                    shape: .circle,
                    colorHex: 0x10B981,
                    text: "T1 WIN \(rText)",
                    size: 1.6
                )
            case .slLoss:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: isLong ? .belowBar : .aboveBar,
                    shape: .square,
                    colorHex: 0xEF4444,
                    text: "SL HIT \(rText)",
                    size: 1.6
                )
            case .expired:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    colorHex: 0x9CA7BA,
                    text: "EXPIRED",
                    size: 1.2
                )
            case .notFilled:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    colorHex: 0x9CA7BA,
                    text: "NOT FILLED",
                    size: 1.2
                )
            case .invalidated:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .square,
                    colorHex: 0xF59E0B,
                    text: "INVALIDATED",
                    size: 1.2
                )
            case .open, .pending:
                exitMarker = ChartReplayMarker(
                    id: "exit-\(trade.fingerprint)",
                    timeEpochSeconds: exitBar.openTimeEpochSeconds,
                    position: .aboveBar,
                    shape: .circle,
                    colorHex: 0xDEB853,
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
/// - Auto-opens native `Levels` canvas for Trade Replay with Entry/Exit pins and `ChartOverlayLayerSet` toggles.
public struct FullScreenChartSheet: View {
    private enum SurfaceMode: String, Hashable {
        case tradingView
        case levels
    }

    let symbol: String
    let marketClass: MarketClass
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let palette: ConfluencePalette
    let coordinator: MarketScannerCoordinator?
    let replayContext: TradeReplayContext?
    let sourceSignal: TradeSignal?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage(ChartOverlayLayerSet.appStorageKey) private var overlayLayersRaw: Int = ChartOverlayLayerSet.all.rawValue

    @State private var sheetInstanceId: String = UUID().uuidString
    @State private var session: ChartSessionController
    @State private var activeProviderName: String
    @State private var proxySymbolUsed: String? = nil
    @State private var loadError: String? = nil
    @State private var showRiskStrip: Bool = true
    @State private var surfaceMode: SurfaceMode
    @State private var lastLoadedNativeTimeframe: Timeframe? = nil
    @State private var loadTask: Task<Void, Never>? = nil
    @State private var loadGeneration: Int = 0
    @State private var selectedStrategyChipID: String? = nil
    @State private var inspectedStrategyEvidence: StrategyChartEvidence? = nil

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

    private var focusedStrategyEvidence: StrategyChartEvidence? {
        guard activeChartEngine == .nativeLevels,
              let chipID = selectedStrategyChipID,
              let sig = sourceSignal,
              let chip = availableStrategyChips.first(where: { $0.id == chipID })
        else { return nil }
        return StrategyChartEvidenceBuilder.build(
            chip: chip,
            signal: sig,
            chartCandles: session.closedCandles,
            chartTimeframe: session.timeframe
        )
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

    private static let dailyUTCFormat = Date.VerbatimFormatStyle(
        format: "\(month: .abbreviated) \(day: .defaultDigits) UTC",
        locale: Locale(identifier: "en_US_POSIX"),
        timeZone: TimeZone(secondsFromGMT: 0) ?? .gmt,
        calendar: Calendar(identifier: .gregorian)
    )
    private static let dailyLocalFormat: Date.FormatString = "\(month: .abbreviated) \(day: .defaultDigits)"

    public init(
        signal: TradeSignal,
        palette: ConfluencePalette,
        coordinator: MarketScannerCoordinator? = nil
    ) {
        self.symbol = signal.symbol
        self.marketClass = signal.marketClass
        self.levels = signal.levels
        self.overlays = signal.overlays
        self.palette = palette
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
        let preferredEngine = coordinator?.settings.payload.chartEngine ?? .tradingViewWeb
        _surfaceMode = State(initialValue: preferredEngine == .nativeLevels ? .levels : .tradingView)
    }

    public init(
        replayContext: TradeReplayContext,
        palette: ConfluencePalette,
        coordinator: MarketScannerCoordinator? = nil
    ) {
        let trade = replayContext.trade
        self.symbol = trade.symbol
        self.marketClass = trade.marketClass
        self.levels = trade.levels
        self.overlays = trade.sourceSignal?.overlays ?? ChartOverlayData()
        self.palette = palette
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
        palette: ConfluencePalette,
        coordinator: MarketScannerCoordinator? = nil
    ) {
        self.symbol = asset.symbol
        self.marketClass = asset.marketClass
        self.levels = nil
        self.overlays = ChartOverlayData()
        self.palette = palette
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
        let preferredEngine = coordinator?.settings.payload.chartEngine ?? .tradingViewWeb
        _surfaceMode = State(initialValue: preferredEngine == .nativeLevels ? .levels : .tradingView)
    }

    private var isReplayMode: Bool { replayContext != nil }
    private var shouldShowSignalLevels: Bool { proxySymbolUsed == nil }
    private var showSurfaceSwitcherBar: Bool {
        !isReplayMode && (coordinator?.settings.payload.showTradingViewOption ?? true)
    }

    private var activeChartEngine: ChartEngineOption {
        if isReplayMode || surfaceMode == .levels {
            return .nativeLevels
        }
        return .tradingViewWeb
    }

    private var activeOrderFlowSummary: ChartOrderFlowSummary? {
        guard !isReplayMode,
              activeChartEngine == .nativeLevels,
              marketClass == .crypto,
              coordinator?.settings.payload.isOrderFlowEnabled == true
        else { return nil }
        if let live = coordinator?.liveOrderFlowService,
           live.activeSymbol == symbol,
           let assessment = live.latestAssessment,
           let summary = assessment.chartSummary {
            return summary
        }
        return sourceSignal?.orderFlowSummary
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
        let filteredOverlays: ChartOverlayData = shouldShowSignalLevels
            ? ChartOverlayData(
                zones: activeLayers.contains(.zones) ? overlays.zones : [],
                traps: activeLayers.contains(.traps) ? overlays.traps : [],
                structureEvents: overlays.structureEvents,
                equilibriumPrice: overlays.equilibriumPrice,
                ema20: activeLayers.contains(.movingAverages) ? overlays.ema20 : nil,
                ema50: activeLayers.contains(.movingAverages) ? overlays.ema50 : nil,
                ema200: activeLayers.contains(.movingAverages) ? overlays.ema200 : nil
            )
            : ChartOverlayData()
        return ChartSignalOverlayModel.build(
            symbol: symbol,
            marketClass: marketClass,
            timeframe: session.timeframe,
            direction: dir,
            levels: activeLayers.contains(.tradeLevels) ? effectiveLevels : nil,
            overlays: filteredOverlays,
            entryTimestamp: entryTS,
            breakevenPrice: nil,
            livePrice: nativeActiveQuote?.price,
            orderFlowSummary: activeLayers.contains(.walls) ? activeOrderFlowSummary : nil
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

    /// Only read inside `.nativeLevels` mode so TradingView Full Web never re-renders on live price ticks.
    private var nativeActiveQuote: LivePriceQuote? {
        guard !isReplayMode, activeChartEngine == .nativeLevels else { return nil }
        return coordinator?.livePriceService.latest(for: symbol)
    }

    private var currentReferencePrice: Double? {
        nativeActiveQuote?.price ?? session.formingCandle?.close ?? session.closedCandles.last?.close ?? levels?.entryMid
    }

    private var activePricePrecision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: symbol,
            marketClass: marketClass,
            referencePrice: currentReferencePrice
        )
    }

    private var effectiveLevels: TradeLevels? {
        guard shouldShowSignalLevels else { return nil }
        return levels
    }

    private var replayMarkerBuild: TradeReplayMarkerBuilder.BuildResult? {
        guard let trade = replayContext?.trade else { return nil }
        return TradeReplayMarkerBuilder.buildMarkers(for: trade, candles: session.closedCandles)
    }

    private var lastClosedUTCLabel: String {
        guard let last = session.closedCandles.last else { return "No closed bars" }
        let use24 = coordinator?.settings.payload.use24HourTime ?? true
        let useUTC = coordinator?.settings.payload.useUTCTimeZone ?? true
        if session.timeframe == .d1 {
            let date = Date(timeIntervalSince1970: last.closeTimeEpochSeconds)
            if useUTC {
                return "Closed \(Self.dailyUTCFormat.format(date))"
            }
            let localStyle = Date.VerbatimFormatStyle(
                format: Self.dailyLocalFormat,
                locale: Locale(identifier: "en_US_POSIX"),
                timeZone: TimeZone.current,
                calendar: Calendar(identifier: .gregorian)
            )
            return "Closed \(localStyle.format(date))"
        }
        return "Closed \(TimeDisplayFormatter.formatShortTime(epochSeconds: last.closeTimeEpochSeconds, use24Hour: use24, useUTC: useUTC))"
    }

    public var body: some View {
        let prec = activePricePrecision
        let scaleResult: ChartScaleResult? = (activeChartEngine == .nativeLevels)
            ? session.computeScaleResult(levels: effectiveLevels, traps: shouldShowSignalLevels ? overlays.traps : [])
            : nil

        NavigationStack {
            VStack(spacing: 0) {
                // Trade Replay Outcome Banner
                if let trade = replayContext?.trade {
                    replayOutcomeBanner(trade: trade, build: replayMarkerBuild)
                    Divider().overlay(palette.border)
                }

                // Signal Summary + Live Quote + Collapsible Entry/SL/TP1/TP2 Strip
                if let lv = effectiveLevels {
                    collapsibleRiskStrip(levels: lv, precision: prec, scaleResult: scaleResult)
                    Divider().overlay(palette.border)
                } else {
                    if !isReplayMode, let liveService = coordinator?.livePriceService {
                        ChartSheetLiveQuoteOnlyBar(
                            symbol: symbol,
                            precision: prec,
                            livePriceService: liveService,
                            palette: palette
                        )
                        Divider().overlay(palette.border)
                    }
                    if !availableStrategyChips.isEmpty {
                        strategyChipsRow(chips: availableStrategyChips)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(palette.surface)
                        Divider().overlay(palette.border)
                    }
                }

                // Live Timeframe & Native Overlay Controls Bar
                if coordinator != nil && !isReplayMode {
                    chartControlsBar
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(palette.surface)
                    Divider().overlay(palette.border)
                }

                // TradingView | Levels Switcher & Deep-Link Bar
                if showSurfaceSwitcherBar {
                    HStack(spacing: 8) {
                        Picker("Chart Mode", selection: $surfaceMode) {
                            Text("TradingView").tag(SurfaceMode.tradingView)
                            Text("Levels").tag(SurfaceMode.levels)
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 210)

                        Spacer()

                        Button {
                            openInTradingView()
                        } label: {
                            HStack(spacing: 4) {
                                Text("Open in TradingView")
                                    .font(.caption2.weight(.semibold))
                                Image(systemName: "arrow.up.right.square")
                                    .font(.system(size: 10, weight: .semibold))
                            }
                            .foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(palette.elevatedSurface, in: Capsule())
                            .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.surface)
                    Divider().overlay(palette.border)
                }

                // ETF Proxy Notice Banner (Levels mode)
                if activeChartEngine == .nativeLevels, let proxy = proxySymbolUsed {
                    HStack(spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(palette.trapAmber)
                        Text("ETF Proxy: \(proxy) — index levels hidden to avoid scale mismatch.")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(palette.primaryInk)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(palette.trapAmber.opacity(0.14))
                }

                // Inline Load Error (Levels mode only)
                if let err = loadError, activeChartEngine == .nativeLevels {
                    HStack(spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(palette.shortCrimson)
                        Text(err)
                            .font(.caption2)
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(2)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(palette.shortCrimson.opacity(0.14))
                }

                // Main Interactive Chart Surface
                ZStack {
                    ConfluenceChartContainerView(
                        selectedEngine: activeChartEngine,
                        symbol: symbol,
                        closedCandles: session.closedCandles,
                        formingCandle: session.formingCandle,
                        fitRequestToken: session.fitRequestToken,
                        overlayModel: activeOverlayModel,
                        replayMarkers: replayMarkerBuild?.markers ?? [],
                        pricePrecision: prec,
                        timeframe: session.timeframe,
                        palette: palette,
                        isDark: colorScheme == .dark,
                        showMovingAverages: activeLayers.contains(.movingAverages),
                        focusedStrategyEvidence: focusedStrategyEvidence,
                        use24HourTime: use24HourTime,
                        useUTCTimeZone: useUTCTimeZone,
                        onInspectStrategy: { evidence in
                            inspectedStrategyEvidence = evidence
                        },
                        tradingViewPreferDesktop: Binding(
                            get: { coordinator?.settings.payload.tradingViewPreferDesktop ?? false },
                            set: { newVal in
                                coordinator?.settings.payload.tradingViewPreferDesktop = newVal
                            }
                        )
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if activeChartEngine == .nativeLevels && session.isLoadingInitial && session.closedCandles.isEmpty {
                        ChartLoadingSkeletonView(
                            symbol: symbol,
                            timeframeLabel: session.timeframe.displayLabel,
                            palette: palette
                        )
                        .allowsHitTesting(false)
                    } else if activeChartEngine == .nativeLevels && (session.isLoadingInitial || session.isLoadingOlder) {
                        VStack {
                            HStack(spacing: 8) {
                                ProgressView()
                                    .tint(palette.champagneGold)
                                Text(session.isLoadingOlder ? "Loading older bars..." : "Loading \(session.timeframe.displayLabel)...")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(palette.primaryInk)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 7)
                            .background(.ultraThinMaterial, in: Capsule())
                            .padding(.top, 10)
                            Spacer()
                        }
                    }
                }

                // Footer: Attribution + Symbol or Loaded Bars
                HStack(spacing: 8) {
                    Text(activeChartEngine.attributionLabel)
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                        .lineLimit(1)
                    Spacer()
                    if activeChartEngine == .tradingViewWeb {
                        Text(TradingViewSymbolMapper.tradingViewSymbol(for: symbol))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    } else {
                        Text("\(session.closedCandles.count) bars · \(activeProviderName) · \(lastClosedUTCLabel)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(palette.surface)
            }
            .background(palette.canvas)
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
                        .disabled(activeChartEngine == .nativeLevels && session.isLoadingInitial)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task {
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
            .onChange(of: surfaceMode) { _, newMode in
                if newMode == .levels && !isReplayMode {
                    focusOrderFlowIfEligible()
                    if session.closedCandles.count < 120 || lastLoadedNativeTimeframe != session.timeframe {
                        scheduleReloadChartData()
                    }
                } else if newMode == .tradingView && !isReplayMode {
                    inspectedStrategyEvidence = nil
                    coordinator?.liveOrderFlowService.unfocus(symbol: symbol)
                }
            }
            .onDisappear {
                loadTask?.cancel()
                loadTask = nil
                if !isReplayMode {
                    coordinator?.livePriceService.release(owner: "chart_\(symbol)_\(sheetInstanceId)")
                    coordinator?.liveOrderFlowService.unfocus(symbol: symbol)
                }
            }
            .onChange(of: nativeActiveQuote) { _, newQuote in
                guard let q = newQuote, !isReplayMode, activeChartEngine == .nativeLevels else { return }
                session.ingestLiveQuote(q)
            }
        }
        .interactiveDismissDisabled(true)
        .sheet(item: $inspectedStrategyEvidence) { evidence in
            StrategyEvidenceSheetView(
                evidence: evidence,
                precision: prec,
                palette: palette,
                use24HourTime: use24HourTime,
                useUTCTimeZone: useUTCTimeZone,
                onDismiss: { inspectedStrategyEvidence = nil }
            )
            .presentationDetents([.fraction(0.42), .medium, .large])
            .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.42)))
            .presentationDragIndicator(.visible)
            .presentationCornerRadius(20)
        }
    }

    private func focusOrderFlowIfEligible() {
        guard !isReplayMode,
              marketClass == .crypto,
              coordinator?.settings.payload.isOrderFlowEnabled == true
        else { return }
        let focusDir: TradeDirection = sourceSignal?.direction
            ?? effectiveLevels.map { $0.tp1 >= $0.entryMid ? .long : .short }
            ?? .neutral
        coordinator?.liveOrderFlowService.focus(
            symbol: symbol,
            assetClass: marketClass,
            direction: focusDir,
            entryPrice: effectiveLevels?.entryMid,
            takeProfit1: effectiveLevels?.tp1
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

        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                if let sig = sourceSignal {
                    let isLong = sig.direction == .long
                    let dirColor = isLong ? palette.longEmerald : palette.shortCrimson
                    HStack(spacing: 3) {
                        Image(systemName: isLong ? "arrow.up.right" : "arrow.down.right")
                            .font(.system(size: 9, weight: .bold))
                        Text(isLong ? "BUY" : "SELL")
                            .font(.system(size: 10, weight: .bold))
                        Text("· \(Int(sig.confidencePercent.rounded()))%")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                    }
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(dirColor)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(dirColor.opacity(0.14), in: Capsule())
                }
                if !isReplayMode, let liveService = coordinator?.livePriceService {
                    ChartSheetLiveQuoteInlineLeaf(
                        symbol: symbol,
                        precision: prec,
                        livePriceService: liveService,
                        palette: palette
                    )
                }
                Spacer(minLength: 4)
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showRiskStrip.toggle()
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text("Signal & Levels")
                            .font(.caption2.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: showRiskStrip ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .fixedSize(horizontal: true, vertical: false)
                    .foregroundStyle(palette.secondaryInk)
                }
                .buttonStyle(.plain)
            }

            if showRiskStrip {
                HStack(spacing: 10) {
                    levelPill("Entry", prec.format(lv.entryMid), sub: "R:R 1:\(String(format: "%.1f", lv.riskRewardRatio))", palette.champagneGold)
                    levelPill(
                        "Stop loss",
                        prec.format(lv.stopLoss),
                        sub: "-\(String(format: "%.2f", lv.riskPercent))%",
                        palette.shortCrimson
                    )
                    levelPill(
                        "Target 1",
                        prec.format(lv.tp1),
                        sub: "+\(String(format: "%.2f", lv.reward1Percent))%",
                        palette.longEmerald
                    )
                    if lv.isTP2Enabled {
                        levelPill(
                            "Target 2",
                            prec.format(lv.tp2),
                            sub: "+\(String(format: "%.2f", lv.reward2Percent))% · 1:\(String(format: "%.1f", lv.tp2RiskRewardRatio))",
                            palette.longEmerald
                        )
                    }
                }

                if !chips.isEmpty {
                    strategyChipsRow(chips: chips)
                }

                if !nonCoreOffScale.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(nonCoreOffScale) { notice in
                                Text("\(notice.label) off-scale (\(prec.format(notice.price)))")
                                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(palette.trapAmber)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(palette.trapAmber.opacity(0.14), in: Capsule())
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(palette.surface)
    }

    private func strategyChipsRow(chips: [StrategyChipItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                let isAllSelected = (selectedStrategyChipID == nil)
                Button {
                    selectedStrategyChipID = nil
                    inspectedStrategyEvidence = nil
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Text("All")
                        .font(.system(size: 10.5, weight: .bold))
                        .lineLimit(1)
                        .foregroundStyle(isAllSelected ? palette.onAccentInk : palette.secondaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4.5)
                        .background(isAllSelected ? palette.champagneGold : palette.elevatedSurface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                isAllSelected ? palette.champagneGold : palette.border,
                                lineWidth: 0.75
                            )
                        )
                }
                .buttonStyle(.plain)

                ForEach(chips) { chip in
                    let isSelected = (selectedStrategyChipID == chip.id)
                    let chipAccent: Color = {
                        switch chip.direction {
                        case .long: return palette.longEmerald
                        case .short: return palette.shortCrimson
                        case .neutral: return palette.champagneGold
                        }
                    }()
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
                        HStack(spacing: 4) {
                            Circle()
                                .fill(isSelected ? palette.onAccentInk : chipAccent)
                                .frame(width: 5, height: 5)
                            Text(chip.shortTitle)
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .fixedSize(horizontal: true, vertical: false)
                        .foregroundStyle(isSelected ? palette.onAccentInk : palette.primaryInk)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(isSelected ? chipAccent : palette.elevatedSurface, in: Capsule())
                        .overlay(
                            Capsule().strokeBorder(
                                isSelected ? chipAccent : palette.border,
                                lineWidth: 0.75
                            )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.vertical, 1)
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
            let use24 = coordinator?.settings.payload.use24HourTime ?? true
            let useUTC = coordinator?.settings.payload.useUTCTimeZone ?? true
            return " at \(TimeDisplayFormatter.formatDateTime(epochSeconds: ts, use24Hour: use24, useUTC: useUTC))"
        }()

        switch trade.status {
        case .tp2Win:
            accent = palette.longEmerald; icon = "checkmark.seal.fill"
            headline = "Target 2 WIN \(rStr)\(exitTimeStr)"
        case .tp1Win:
            accent = palette.longEmerald; icon = "checkmark.circle.fill"
            headline = "Target 1 WIN \(rStr)\(exitTimeStr)"
        case .slLoss:
            accent = palette.shortCrimson; icon = "xmark.octagon.fill"
            headline = "Stop loss HIT \(rStr)\(exitTimeStr)"
        case .expired:
            accent = palette.secondaryInk; icon = "clock.badge.xmark"
            headline = "EXPIRED (No level hit within window)"
        case .notFilled:
            accent = palette.secondaryInk; icon = "tray.and.arrow.down"
            headline = "NOT FILLED (Entry zone untouched)"
        case .invalidated:
            accent = palette.trapAmber; icon = "exclamationmark.triangle"
            headline = "INVALIDATED BEFORE FILL"
        case .pending:
            accent = palette.secondaryInk; icon = "clock"
            headline = "PENDING FILL · \(trade.direction.rawValue.uppercased())"
        case .open:
            accent = palette.champagneGold; icon = "hourglass"
            headline = "OPEN (FILLED) · \(trade.direction.rawValue.uppercased())"
        }

        let missingExitNote = (trade.exitEpochSeconds != nil && !trade.status.isActive && build?.hasExitBar == false)

        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: icon).foregroundStyle(accent)
                Text(headline)
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                Spacer()
                Text("\(Int(trade.confidencePercent.rounded())) Score")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
            }
            if missingExitNote {
                Text("Historical exit bar predates the loaded bar window; showing cached entry snapshot.")
                    .font(.caption2)
                    .foregroundStyle(palette.trapAmber)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(accent.opacity(0.14))
    }

    private var chartControlsBar: some View {
        let chartTFs: [Timeframe] = (sourceSignal?.timeframe.isScalpingTimeframe == true || session.timeframe.isScalpingTimeframe)
            ? Timeframe.scalpChartTimeframes
            : Timeframe.allCases
        return HStack(spacing: 6) {
            // Timeframe pills (Scalp: 1m|3m|5m|15m|1H, Main: 15m|30m|1H|4H|1D)
            HStack(spacing: 4) {
                ForEach(chartTFs, id: \.self) { tf in
                    let isSelected = (session.timeframe == tf)
                    Button {
                        guard session.timeframe != tf else { return }
                        session.timeframe = tf
                        if activeChartEngine == .nativeLevels {
                            scheduleReloadChartData()
                        }
                    } label: {
                        Text(tf.displayLabel)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .foregroundStyle(isSelected ? palette.onAccentInk : palette.secondaryInk)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 5)
                            .background(isSelected ? palette.champagneGold : palette.elevatedSurface, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

            Spacer(minLength: 2)

            // Overlay Layers Toggle & Reset (Native Levels Canvas only)
            if activeChartEngine == .nativeLevels {
                Menu {
                    layerToggleButton("Trade Levels", layer: .tradeLevels)
                    layerToggleButton("FVG / OB Zones", layer: .zones)
                    layerToggleButton("Behavioral Traps", layer: .traps)
                    layerToggleButton("Order Flow Walls", layer: .walls)
                    layerToggleButton("Moving Averages", layer: .movingAverages)
                } label: {
                    Image(systemName: "square.3.layers.3d")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(activeLayers == .all ? palette.primaryInk : palette.champagneGold)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.elevatedSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                }
                .accessibilityLabel("Chart Overlay Layers")

                Button {
                    session.requestResetView()
                } label: {
                    Text("Reset")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(palette.elevatedSurface, in: Capsule())
                        .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
                }
                .buttonStyle(.plain)
            }
        }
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
        loadGeneration &+= 1
        guard activeChartEngine == .nativeLevels else { return }
        let generation = loadGeneration
        loadTask = Task { @MainActor in
            await reloadChartData(generation: generation)
        }
    }

    private func reloadChartData(generation: Int) async {
        guard activeChartEngine == .nativeLevels else { return }
        guard let coordinator else { return }
        let targetTimeframe = session.timeframe
        session.beginInitialLoad(for: targetTimeframe)
        loadError = nil

        do {
            let res = try await coordinator.fetchChartCandles(
                symbol: symbol,
                timeframe: targetTimeframe,
                limit: 500
            )
            guard !Task.isCancelled, generation == loadGeneration else { return }
            guard !res.candles.isEmpty else {
                loadError = "Provider returned 0 closed candles for \(symbol)."
                session.failInitialLoad()
                return
            }
            activeProviderName = res.providerName
            proxySymbolUsed = res.proxySymbolUsed
            session.finishInitialLoad(candles: res.candles)
            lastLoadedNativeTimeframe = targetTimeframe
        } catch is CancellationError {
            return
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            if !Task.isCancelled && generation == loadGeneration {
                session.failInitialLoad()
            }
            return
        } catch {
            guard !Task.isCancelled, generation == loadGeneration else { return }
            loadError = error.localizedDescription
            session.failInitialLoad()
        }
    }

    private func levelPill(_ title: String, _ value: String, sub: String?, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(color)
            Text(value)
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.primaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if let sub {
                Text(sub)
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: - Isolated Live-Quote Leaf Views (Prevents WebSocket Ticks From Churning TradingView WKWebView)

private struct ChartSheetLiveQuoteInlineLeaf: View {
    let symbol: String
    let precision: ChartPricePrecision
    let livePriceService: LivePriceService
    let palette: ConfluencePalette

    var body: some View {
        let quote = livePriceService.latest(for: symbol)
        HStack(spacing: 5) {
            if let q = quote {
                Text(precision.format(q.price))
                    .font(.subheadline.weight(.bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            ChartSheetFreshnessBadge(quote: quote, palette: palette)
        }
    }
}

private struct ChartSheetLiveQuoteOnlyBar: View {
    let symbol: String
    let precision: ChartPricePrecision
    let livePriceService: LivePriceService
    let palette: ConfluencePalette

    var body: some View {
        if let quote = livePriceService.latest(for: symbol) {
            HStack(spacing: 8) {
                Text("Live \(precision.format(quote.price))")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                ChartSheetFreshnessBadge(quote: quote, palette: palette)
                Spacer(minLength: 4)
                Text(quote.sourceLabel)
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(palette.surface)
        }
    }
}

private struct ChartSheetFreshnessBadge: View {
    let quote: LivePriceQuote?
    let palette: ConfluencePalette

    var body: some View {
        let now = Date().timeIntervalSince1970
        let freshness = quote?.freshness(nowEpochSeconds: now) ?? .offline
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
            case .live: return quote?.isStreaming == true ? palette.longEmerald : palette.secondaryInk
            case .delayed: return palette.trapAmber
            case .offline: return palette.shortCrimson
            }
        }()
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 5.5, height: 5.5)
            Text(text)
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(color)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .fixedSize(horizontal: true, vertical: false)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}
