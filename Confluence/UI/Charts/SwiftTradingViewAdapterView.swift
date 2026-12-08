import SwiftUI
import UIKit
import QuartzCore
import SignalEngine

// MARK: - Self-Stopping CADisplayLink Pan Inertia Controller

@MainActor
private final class WeakDisplayLinkProxy: NSObject {
    weak var owner: SwiftTVInertiaController?

    init(owner: SwiftTVInertiaController) {
        self.owner = owner
    }

    @objc func handleTick(_ link: CADisplayLink) {
        guard let owner else {
            link.invalidate()
            return
        }
        owner.tick(link)
    }
}

@MainActor
private final class SwiftTVInertiaController {
    private var displayLink: CADisplayLink?
    private var velocityBarsPerSecond: Double = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var onStep: ((Double) -> Bool)?

    func start(velocityBarsPerSecond: Double, onStep: @escaping (Double) -> Bool) {
        stop()
        guard velocityBarsPerSecond.isFinite, abs(velocityBarsPerSecond) >= 0.4 else { return }
        self.velocityBarsPerSecond = velocityBarsPerSecond
        self.lastTimestamp = 0
        self.onStep = onStep

        let proxy = WeakDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.handleTick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        velocityBarsPerSecond = 0
        lastTimestamp = 0
        onStep = nil
    }

    fileprivate func tick(_ link: CADisplayLink) {
        let now = link.timestamp
        let dt: Double
        if lastTimestamp == 0 {
            dt = 1.0 / 60.0
        } else {
            dt = min(0.05, max(0.001, now - lastTimestamp))
        }
        lastTimestamp = now

        let deltaBars = velocityBarsPerSecond * dt
        // Exponential deceleration tuned for 60Hz/120Hz OLED scrolling
        velocityBarsPerSecond *= pow(0.04, dt)

        let shouldContinue = onStep?(deltaBars) ?? false
        if !shouldContinue || abs(velocityBarsPerSecond) < 0.15 {
            stop()
        }
    }
}

// MARK: - Cached Sorted Series + Causal EMA 20/50/200 (Precomputed Outside `body`)

public struct NativeChartSeriesCache: Sendable, Equatable {
    public let bars: [Candle]
    public let ema20: [Double?]
    public let ema50: [Double?]
    public let ema200: [Double?]

    public static func computeEMA(values: [Double], period: Int) -> [Double?] {
        let n = values.count
        guard n > 0, period > 0 else { return [] }
        var out = [Double?](repeating: nil, count: n)
        guard n >= period else { return out }
        let k = 2.0 / Double(period + 1)
        var sum = 0.0
        for i in 0..<period {
            sum += values[i]
        }
        var prev = sum / Double(period)
        out[period - 1] = prev
        if period < n {
            for i in period..<n {
                prev = values[i] * k + prev * (1.0 - k)
                out[i] = prev
            }
        }
        return out
    }

    public static func build(candles: [Candle], formingCandle: Candle?) -> NativeChartSeriesCache {
        var sorted = candles.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        if let forming = formingCandle {
            if let last = sorted.last, abs(last.openTimeEpochSeconds - forming.openTimeEpochSeconds) < 1.0 {
                sorted[sorted.count - 1] = forming
            } else if (sorted.last?.openTimeEpochSeconds ?? -1) < forming.openTimeEpochSeconds {
                sorted.append(forming)
            }
        }
        let closes = sorted.map(\.close)
        return NativeChartSeriesCache(
            bars: sorted,
            ema20: computeEMA(values: closes, period: 20),
            ema50: computeEMA(values: closes, period: 50),
            ema200: computeEMA(values: closes, period: 200)
        )
    }
}

// MARK: - Precomputed Multi-Pane Frame Data

private struct PreparedMultiPaneSlice {
    let startIndex: Int
    let visibleBars: [Candle]
    let ma20: [Double?]
    let ma50: [Double?]
    let ma200: [Double?]
    let volMA5: [Double?]
    let volMA10: [Double?]
    let maxVolume: Double

    static func build(
        cache: NativeChartSeriesCache,
        range: Range<Int>,
        computeVolume: Bool
    ) -> PreparedMultiPaneSlice {
        let allBars = cache.bars
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= allBars.count else {
            return PreparedMultiPaneSlice(
                startIndex: 0,
                visibleBars: [],
                ma20: [],
                ma50: [],
                ma200: [],
                volMA5: [],
                volMA10: [],
                maxVolume: 0
            )
        }

        let startIndex = range.lowerBound
        let endIndex = range.upperBound
        let count = endIndex - startIndex
        let visible = Array(allBars[startIndex..<endIndex])

        func sliceSMA(period: Int, valueAt: (Candle) -> Double) -> [Double?] {
            var out = [Double?](repeating: nil, count: count)
            let prefixStart = max(0, startIndex - period + 1)
            var runningSum = 0.0
            var windowCount = 0
            for idx in prefixStart..<endIndex {
                runningSum += valueAt(allBars[idx])
                windowCount += 1
                if windowCount > period {
                    runningSum -= valueAt(allBars[idx - period])
                    windowCount -= 1
                }
                if idx >= startIndex && windowCount >= min(period, 3) {
                    out[idx - startIndex] = runningSum / Double(windowCount)
                }
            }
            return out
        }

        let ma20 = cache.ema20.count == allBars.count ? Array(cache.ema20[startIndex..<endIndex]) : []
        let ma50 = cache.ema50.count == allBars.count ? Array(cache.ema50[startIndex..<endIndex]) : []
        let ma200 = cache.ema200.count == allBars.count ? Array(cache.ema200[startIndex..<endIndex]) : []
        let volMA5 = computeVolume ? sliceSMA(period: 5) { max(0.0, $0.volume ?? 0.0) } : []
        let volMA10 = computeVolume ? sliceSMA(period: 10) { max(0.0, $0.volume ?? 0.0) } : []

        var maxVol = 0.0
        if computeVolume {
            for bar in visible {
                if let v = bar.volume, v.isFinite, v > maxVol { maxVol = v }
            }
        }
        return PreparedMultiPaneSlice(
            startIndex: startIndex,
            visibleBars: visible,
            ma20: ma20,
            ma50: ma50,
            ma200: ma200,
            volMA5: volMA5,
            volMA10: volMA10,
            maxVolume: maxVol
        )
    }
}

private struct LevelLineDescriptor {
    let id: String
    let price: Double
    let label: String
    let color: Color
    let ink: Color
    let dash: [CGFloat]
    let priority: Int
    let lineWidth: CGFloat
}

private struct StrategyAnchorScreenGeometry {
    let arrowTip: CGPoint
    let badgeRect: CGRect
    let infoButtonCenter: CGPoint
    let combinedTapRect: CGRect
    let isAbove: Bool
    let accentColor: Color
}

private struct ChartFrameMetrics {
    let bars: [Candle]
    let total: Int
    let viewport: NativeChartHorizontalViewport
    let visibleRange: Range<Int>
    let showVolumePane: Bool
    let prepared: PreparedMultiPaneSlice
    let lowBound: Double
    let highBound: Double
    let autoFitSpan: Double
    let edgeNotice: OffScreenStrategyEdgeNotice?
    let canvasSize: CGSize
    let axisWidth: CGFloat
    let xAxisHeight: CGFloat
    let plotWidth: CGFloat
    let totalPlotHeight: CGFloat
    let pricePlotHeight: CGFloat
    let volumeTop: CGFloat
    let volumeHeight: CGFloat
    let anchorGeo: StrategyAnchorScreenGeometry?

    var totalRange: Double { max(highBound - lowBound, 1e-12) }
    var stepX: CGFloat { plotWidth / CGFloat(max(viewport.visibleBars, 1.0)) }

    func xForBar(_ globalIdx: Int) -> CGFloat {
        CGFloat(viewport.xPosition(forLogicalIndex: Double(globalIdx) + 0.5, plotWidth: Double(plotWidth)))
    }

    func yFor(_ price: Double) -> CGFloat {
        let norm = (price - lowBound) / totalRange
        return pricePlotHeight * (1.0 - CGFloat(norm))
    }
}

/// Native Multi-Pane SwiftUI `Canvas` financial chart ("Levels" surface).
/// - Auto-Fit Y-axis ON by default (keeps visible candles + Entry/SL/T1/T2 cleanly framed at latest bars).
/// - Smooth 2D panning + anchored pinch-to-zoom + right-axis vertical scaling via UIKit gestures
///   that prevent iOS sheet swipe-to-dismiss interference.
/// - Collision-free right-axis pills (Entry prioritized over LIVE) & non-colliding bottom date ticks.
/// - Hides empty volume pane on OTC/zero-volume instruments so candles receive 100% height.
/// - Supports per-signal strategy spotlighting with on-chart tappable arrow + `(i)` button and anti-squash edge pills.
public struct SwiftTradingViewAdapterView: ConfluenceChartAdapter {
    public let candles: [Candle]
    public let formingCandle: Candle?
    public let overlayModel: ChartSignalOverlayModel
    public let replayMarkers: [ChartReplayMarker]
    public let timeframe: Timeframe
    public let pricePrecision: ChartPricePrecision
    public let palette: ConfluencePalette
    public let isDark: Bool
    public let resetTrigger: Int
    public let showMovingAverages: Bool
    public let focusedStrategyEvidence: StrategyChartEvidence?
    public let use24HourTime: Bool
    public let useUTCTimeZone: Bool
    public let onInspectStrategy: (StrategyChartEvidence) -> Void
    public let onCrosshairChange: (ChartCrosshairReadout?) -> Void

    @State private var viewport: NativeChartHorizontalViewport
    @State private var hasInitializedViewport: Bool = false
    @State private var isAutoFitY: Bool = true
    @State private var manualLowBound: Double? = nil
    @State private var manualHighBound: Double? = nil

    // Active gesture snapshots
    @State private var panStartViewport: NativeChartHorizontalViewport? = nil
    @State private var panStartLow: Double? = nil
    @State private var panStartHigh: Double? = nil
    @State private var didUnlockVerticalPanInCurrentDrag: Bool = false
    @State private var verticalPanDeadzoneY: CGFloat = 0

    @State private var axisStartLow: Double? = nil
    @State private var axisStartHigh: Double? = nil
    @State private var axisReferenceSpan: Double? = nil

    @State private var pinchStartViewport: NativeChartHorizontalViewport? = nil
    @State private var pinchAnchorFraction: Double = 0.5

    @State private var inspectedBarIndex: Int? = nil
    @State private var isCrosshairActive: Bool = false
    @State private var inertia = SwiftTVInertiaController()
    @State private var seriesCache: NativeChartSeriesCache

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let utcTimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

    private static let dailyAxisFormat: Date.FormatString = "\(month: .abbreviated) \(day: .defaultDigits)"
    private static let intraday24AxisFormat: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    private static let intraday12AxisFormat: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"

    public init(
        candles: [Candle],
        formingCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        replayMarkers: [ChartReplayMarker] = [],
        timeframe: Timeframe,
        pricePrecision: ChartPricePrecision,
        palette: ConfluencePalette,
        isDark: Bool,
        resetTrigger: Int = 0,
        showMovingAverages: Bool = true,
        focusedStrategyEvidence: StrategyChartEvidence? = nil,
        use24HourTime: Bool = true,
        useUTCTimeZone: Bool = true,
        onInspectStrategy: @escaping (StrategyChartEvidence) -> Void = { _ in },
        onCrosshairChange: @escaping (ChartCrosshairReadout?) -> Void
    ) {
        self.candles = candles
        self.formingCandle = formingCandle
        self.overlayModel = overlayModel
        self.replayMarkers = replayMarkers
        self.timeframe = timeframe
        self.pricePrecision = pricePrecision
        self.palette = palette
        self.isDark = isDark
        self.resetTrigger = resetTrigger
        self.showMovingAverages = showMovingAverages
        self.focusedStrategyEvidence = focusedStrategyEvidence
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.onInspectStrategy = onInspectStrategy
        self.onCrosshairChange = onCrosshairChange

        let cache = NativeChartSeriesCache.build(candles: candles, formingCandle: formingCandle)
        _seriesCache = State(initialValue: cache)
        _viewport = State(initialValue: NativeChartHorizontalViewport.initial(totalBars: cache.bars.count))
        _hasInitializedViewport = State(initialValue: !cache.bars.isEmpty)
    }

    /// True ONLY when the series carries genuine non-zero exchange volume (always false for OTC Forex/Metals).
    public nonisolated static func hasVolumeData(bars: [Candle], marketClass: MarketClass) -> Bool {
        guard !marketClass.isOTCVolumeUnavailable else { return false }
        return bars.contains { bar in
            guard let v = bar.volume else { return false }
            return v.isFinite && v > 0
        }
    }

    private var allBars: [Candle] {
        seriesCache.bars
    }

    private func formatAxisTime(_ epoch: TimeInterval) -> String {
        let date = Date(timeIntervalSince1970: epoch)
        let tz = useUTCTimeZone ? Self.utcTimeZone : TimeZone.current
        let fmt: Date.FormatString
        if timeframe == .d1 {
            fmt = Self.dailyAxisFormat
        } else {
            fmt = use24HourTime ? Self.intraday24AxisFormat : Self.intraday12AxisFormat
        }
        let style = Date.VerbatimFormatStyle(
            format: fmt,
            locale: Self.posixLocale,
            timeZone: tz,
            calendar: Self.gregorianCalendar
        )
        return style.format(date)
    }

    private func resolveBarIndex(forEpoch epoch: TimeInterval, in bars: [Candle]) -> Int? {
        guard !bars.isEmpty, epoch.isFinite else { return nil }
        if let exact = bars.firstIndex(where: { abs($0.openTimeEpochSeconds - epoch) <= 1.0 }) {
            return exact
        }
        if let containing = bars.firstIndex(where: { $0.openTimeEpochSeconds <= epoch && epoch < $0.closeTimeEpochSeconds }) {
            return containing
        }
        let tolerance = max(timeframe.seconds * 2.0, 3_600.0)
        if let nearest = bars.indices.min(by: {
            abs(bars[$0].openTimeEpochSeconds - epoch) < abs(bars[$1].openTimeEpochSeconds - epoch)
        }) {
            if abs(bars[nearest].openTimeEpochSeconds - epoch) <= tolerance {
                return nearest
            }
            if epoch >= bars.first!.openTimeEpochSeconds && epoch <= bars.last!.closeTimeEpochSeconds {
                return nearest
            }
        }
        return nil
    }

    private func accentColor(for direction: TradeDirection) -> Color {
        switch direction {
        case .long: return palette.longEmerald
        case .short: return palette.shortCrimson
        case .neutral: return palette.champagneGold
        }
    }

    private func makeFrameMetrics(bars: [Candle], size: CGSize) -> ChartFrameMetrics {
        let total = bars.count
        let activeViewport = viewport.synced(forTotalBars: total)
        let visibleRange = activeViewport.visibleBarRange(totalBars: total)
        let showVolumePane = Self.hasVolumeData(bars: bars, marketClass: overlayModel.marketClass)
        let prepared = PreparedMultiPaneSlice.build(
            cache: seriesCache,
            range: visibleRange,
            computeVolume: showVolumePane
        )

        let isViewingLatestOrSignal: Bool = {
            if activeViewport.isAnchoredAtLatest { return true }
            if visibleRange.upperBound >= max(0, total - 2) { return true }
            if let entryTS = overlayModel.entryTimestamp,
               let entryIdx = resolveBarIndex(forEpoch: entryTS, in: bars),
               visibleRange.contains(entryIdx) {
                return true
            }
            return false
        }()

        let autoFitResult = NativeChartVerticalBounds.computeAutoFit(
            visibleCandles: prepared.visibleBars,
            includeSetupLevels: isViewingLatestOrSignal,
            overlayModel: overlayModel,
            focusedStrategyRange: focusedStrategyEvidence?.focusPriceRange
        )

        let lowBound: Double
        let highBound: Double
        let edgeNotice: OffScreenStrategyEdgeNotice?
        if isAutoFitY {
            lowBound = autoFitResult.lowBound
            highBound = autoFitResult.highBound
            edgeNotice = autoFitResult.offScreenStrategyNotice
        } else if let mLow = manualLowBound, let mHigh = manualHighBound,
                  mLow.isFinite, mHigh.isFinite, mHigh > mLow {
            lowBound = mLow
            highBound = mHigh
            edgeNotice = NativeChartVerticalBounds.evaluateManualEdgeNotice(
                lowBound: mLow,
                highBound: mHigh,
                focusedStrategyRange: focusedStrategyEvidence?.focusPriceRange
            )
        } else {
            lowBound = autoFitResult.lowBound
            highBound = autoFitResult.highBound
            edgeNotice = autoFitResult.offScreenStrategyNotice
        }

        let axisWidth = CGFloat(min(max(pricePrecision.minimumPriceScaleWidth + 6.0, 74.0), 98.0))
        let xAxisHeight: CGFloat = 22.0
        let plotWidth = max(40.0, size.width - axisWidth)
        let totalPlotHeight = max(80.0, size.height - xAxisHeight)
        let pricePlotHeight = showVolumePane ? (totalPlotHeight * 0.76) : totalPlotHeight
        let volumeTop = pricePlotHeight
        let volumeHeight = showVolumePane ? max(24.0, totalPlotHeight - pricePlotHeight) : 0.0

        let anchorGeo = strategyAnchorGeometry(
            evidence: focusedStrategyEvidence,
            bars: bars,
            viewport: activeViewport,
            plotWidth: plotWidth,
            pricePlotHeight: pricePlotHeight,
            lowBound: lowBound,
            highBound: highBound
        )

        return ChartFrameMetrics(
            bars: bars,
            total: total,
            viewport: activeViewport,
            visibleRange: visibleRange,
            showVolumePane: showVolumePane,
            prepared: prepared,
            lowBound: lowBound,
            highBound: highBound,
            autoFitSpan: autoFitResult.span,
            edgeNotice: edgeNotice,
            canvasSize: size,
            axisWidth: axisWidth,
            xAxisHeight: xAxisHeight,
            plotWidth: plotWidth,
            totalPlotHeight: totalPlotHeight,
            pricePlotHeight: pricePlotHeight,
            volumeTop: volumeTop,
            volumeHeight: volumeHeight,
            anchorGeo: anchorGeo
        )
    }

    private func strategyAnchorGeometry(
        evidence: StrategyChartEvidence?,
        bars: [Candle],
        viewport: NativeChartHorizontalViewport,
        plotWidth: CGFloat,
        pricePlotHeight: CGFloat,
        lowBound: Double,
        highBound: Double
    ) -> StrategyAnchorScreenGeometry? {
        guard let ev = evidence, !bars.isEmpty else { return nil }
        let barIdx = resolveBarIndex(forEpoch: ev.indicatorAnchor.epochSeconds, in: bars) ?? (bars.count - 1)

        let totalRange = max(highBound - lowBound, 1e-12)
        func yFor(_ price: Double) -> CGFloat {
            let norm = (price - lowBound) / totalRange
            return pricePlotHeight * (1.0 - CGFloat(norm))
        }

        let bar = bars[barIdx]
        let cx = CGFloat(viewport.xPosition(forLogicalIndex: Double(barIdx) + 0.5, plotWidth: Double(plotWidth)))
        guard cx >= -16, cx <= plotWidth + 16 else { return nil }

        let rawAnchorPrice = ev.indicatorAnchor.price.isFinite && ev.indicatorAnchor.price > 0
            ? ev.indicatorAnchor.price
            : (ev.indicatorAnchor.placeAboveBar ? bar.high : bar.low)
        let rawY = yFor(rawAnchorPrice)
        guard rawY >= -40, rawY <= pricePlotHeight + 40 else { return nil }

        let isAbove = ev.indicatorAnchor.placeAboveBar
        let clampedX = min(plotWidth - 52, max(24, cx))
        let tipY = isAbove
            ? max(32.0, min(pricePlotHeight - 28.0, rawY - 6.0))
            : max(28.0, min(pricePlotHeight - 32.0, rawY + 6.0))

        let badgeW = min(max(CGFloat(ev.indicatorAnchor.label.count) * 6.0 + 16.0, 56.0), 124.0)
        let badgeH: CGFloat = 19.0
        let infoSize: CGFloat = 22.0
        let spacing: CGFloat = 4.0
        let totalPairW = badgeW + spacing + infoSize

        var badgeMinX = clampedX - badgeW * 0.5
        if badgeMinX + totalPairW > plotWidth - 6.0 {
            badgeMinX = max(6.0, plotWidth - 6.0 - totalPairW)
        }
        badgeMinX = max(6.0, badgeMinX)

        let badgeMidY = isAbove
            ? max(14.0, tipY - 19.0)
            : min(pricePlotHeight - 14.0, tipY + 19.0)

        let badgeRect = CGRect(
            x: badgeMinX,
            y: badgeMidY - badgeH * 0.5,
            width: badgeW,
            height: badgeH
        )
        let infoCenter = CGPoint(
            x: min(plotWidth - 14.0, badgeRect.maxX + spacing + infoSize * 0.5),
            y: badgeRect.midY
        )

        let rawTapBox = badgeRect.union(CGRect(x: clampedX - 16, y: tipY - 16, width: 32, height: 32))
        let expandX = max(0, (44.0 - rawTapBox.width) * 0.5)
        let expandY = max(0, (44.0 - rawTapBox.height) * 0.5)
        let combinedTapRect = rawTapBox.insetBy(dx: -expandX, dy: -expandY)

        return StrategyAnchorScreenGeometry(
            arrowTip: CGPoint(x: clampedX, y: tipY),
            badgeRect: badgeRect,
            infoButtonCenter: infoCenter,
            combinedTapRect: combinedTapRect,
            isAbove: isAbove,
            accentColor: accentColor(for: ev.indicatorAnchor.direction)
        )
    }

    // MARK: - View Body

    public var body: some View {
        let bars = allBars
        return GeometryReader { geo in
            let frame = makeFrameMetrics(bars: bars, size: geo.size)
            ZStack(alignment: .topLeading) {
                Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    drawChartCanvas(context: &context, size: size, frame: frame)
                }
                .allowsHitTesting(false)

                gestureOverlay(frame: frame)
                strategyInfoButtonOverlay(frame: frame)
                offScreenStrategyEdgePillOverlay(frame: frame)
                latestAutoFitButtonOverlay(frame: frame)
            }
        }
        .background(palette.canvas)
        .onChange(of: candles) { _, newCandles in
            seriesCache = NativeChartSeriesCache.build(candles: newCandles, formingCandle: formingCandle)
        }
        .onChange(of: formingCandle) { _, newForming in
            seriesCache = NativeChartSeriesCache.build(candles: candles, formingCandle: newForming)
        }
        .onChange(of: bars.count) { _, newCount in
            if !hasInitializedViewport && newCount > 0 {
                viewport = NativeChartHorizontalViewport.initial(totalBars: newCount)
                hasInitializedViewport = true
            } else {
                viewport = viewport.synced(forTotalBars: newCount)
            }
        }
        .onChange(of: resetTrigger) { _, _ in
            resetViewport(totalBars: allBars.count)
        }
        .onChange(of: overlayModel.symbol) { _, _ in
            resetViewport(totalBars: allBars.count)
        }
        .onChange(of: timeframe) { _, _ in
            resetViewport(totalBars: allBars.count)
        }
        .onChange(of: focusedStrategyEvidence?.id) { _, _ in
            guard let ev = focusedStrategyEvidence else { return }
            let currentBars = allBars
            let indices = ev.causalCandles.compactMap { resolveBarIndex(forEpoch: $0.barEpochSeconds, in: currentBars) }
            if !indices.isEmpty {
                viewport = viewport.framing(indices: indices, totalBars: currentBars.count)
            }
            isAutoFitY = true
            manualLowBound = nil
            manualHighBound = nil
        }
        .onDisappear {
            inertia.stop()
        }
    }

    // MARK: - Interactive Overlays

    private func gestureOverlay(frame: ChartFrameMetrics) -> some View {
        NativeChartGestureOverlay(
            axisWidth: frame.axisWidth,
            onPlotPanBegan: {
                inertia.stop()
                panStartViewport = frame.viewport
                panStartLow = frame.lowBound
                panStartHigh = frame.highBound
                didUnlockVerticalPanInCurrentDrag = !isAutoFitY
                verticalPanDeadzoneY = 0
            },
            onPlotPanChanged: { translation in
                guard !frame.bars.isEmpty else { return }
                let startVP = panStartViewport ?? frame.viewport
                viewport = startVP.panned(
                    byHorizontalPixels: Double(translation.width),
                    plotWidth: Double(frame.plotWidth),
                    totalBars: frame.total
                )

                if isAutoFitY && !didUnlockVerticalPanInCurrentDrag {
                    let dy = abs(translation.height)
                    let dx = abs(translation.width)
                    if dy > 16 && dy > dx * 1.15 {
                        didUnlockVerticalPanInCurrentDrag = true
                        isAutoFitY = false
                        verticalPanDeadzoneY = translation.height
                        panStartLow = frame.lowBound
                        panStartHigh = frame.highBound
                        manualLowBound = frame.lowBound
                        manualHighBound = frame.highBound
                    }
                }

                if !isAutoFitY {
                    let sLow = panStartLow ?? frame.lowBound
                    let sHigh = panStartHigh ?? frame.highBound
                    let effectiveDy = Double(translation.height - verticalPanDeadzoneY)
                    let next = NativeChartVerticalBounds.pannedVertically(
                        startLow: sLow,
                        startHigh: sHigh,
                        deltaPixels: effectiveDy,
                        plotHeight: Double(frame.pricePlotHeight)
                    )
                    manualLowBound = next.low
                    manualHighBound = next.high
                }
            },
            onPlotPanEnded: { velocity in
                panStartViewport = nil
                panStartLow = nil
                panStartHigh = nil
                didUnlockVerticalPanInCurrentDrag = false
                verticalPanDeadzoneY = 0

                guard !frame.bars.isEmpty, abs(velocity.x) > 40 else { return }
                let barsPerPt = frame.viewport.visibleBars / Double(max(frame.plotWidth, 1.0))
                let velocityBarsPerSec = Double(velocity.x) * barsPerPt
                let totalBars = frame.total
                inertia.start(velocityBarsPerSecond: velocityBarsPerSec) { deltaBars in
                    let before = viewport
                    let after = viewport.panned(byBars: deltaBars, totalBars: totalBars)
                    viewport = after
                    return abs(after.rightEdgeIndex - before.rightEdgeIndex) > 1e-6
                }
            },
            onAxisPanBegan: {
                inertia.stop()
                axisStartLow = frame.lowBound
                axisStartHigh = frame.highBound
                axisReferenceSpan = frame.autoFitSpan
                isAutoFitY = false
                manualLowBound = frame.lowBound
                manualHighBound = frame.highBound
            },
            onAxisPanChanged: { dy in
                let sLow = axisStartLow ?? frame.lowBound
                let sHigh = axisStartHigh ?? frame.highBound
                let refSpan = axisReferenceSpan ?? frame.autoFitSpan
                let scaled = NativeChartVerticalBounds.scaledVertically(
                    startLow: sLow,
                    startHigh: sHigh,
                    deltaPixels: Double(dy),
                    referenceSpan: refSpan
                )
                manualLowBound = scaled.low
                manualHighBound = scaled.high
            },
            onAxisPanEnded: {
                axisStartLow = nil
                axisStartHigh = nil
                axisReferenceSpan = nil
            },
            onPinchBegan: { anchorX in
                inertia.stop()
                pinchStartViewport = frame.viewport
                pinchAnchorFraction = Double(anchorX / max(frame.plotWidth, 1.0))
            },
            onPinchChanged: { scale, _ in
                guard !frame.bars.isEmpty else { return }
                let startVP = pinchStartViewport ?? frame.viewport
                viewport = startVP.pinched(
                    scale: Double(scale),
                    anchorFraction: pinchAnchorFraction,
                    totalBars: frame.total
                )
            },
            onPinchEnded: {
                pinchStartViewport = nil
            },
            onCrosshairBegan: { x in
                inertia.stop()
                isCrosshairActive = true
                updateCrosshair(atX: x, plotWidth: frame.plotWidth, viewport: frame.viewport, bars: frame.bars)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            },
            onCrosshairChanged: { x in
                updateCrosshair(atX: x, plotWidth: frame.plotWidth, viewport: frame.viewport, bars: frame.bars)
            },
            onCrosshairEnded: {
                isCrosshairActive = false
                inspectedBarIndex = nil
                onCrosshairChange(nil)
            },
            onPlotTap: { loc in
                guard !frame.bars.isEmpty else { return }
                if let ev = focusedStrategyEvidence,
                   let aGeo = frame.anchorGeo,
                   aGeo.combinedTapRect.contains(loc) {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onInspectStrategy(ev)
                    return
                }
                if isCrosshairActive || inspectedBarIndex != nil {
                    isCrosshairActive = false
                    inspectedBarIndex = nil
                    onCrosshairChange(nil)
                } else {
                    updateCrosshair(atX: loc.x, plotWidth: frame.plotWidth, viewport: frame.viewport, bars: frame.bars)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
            },
            onAxisDoubleTap: {
                restoreAutoFitY(withHaptic: true)
            }
        )
        .frame(width: frame.canvasSize.width, height: frame.canvasSize.height)
    }

    @ViewBuilder
    private func strategyInfoButtonOverlay(frame: ChartFrameMetrics) -> some View {
        if let ev = focusedStrategyEvidence, let aGeo = frame.anchorGeo {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                onInspectStrategy(ev)
            } label: {
                Image(systemName: "info.circle.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(aGeo.accentColor)
                    .background(
                        Circle()
                            .fill(palette.surface.opacity(0.95))
                            .frame(width: 18, height: 18)
                    )
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .position(x: aGeo.infoButtonCenter.x, y: aGeo.infoButtonCenter.y)
            .accessibilityLabel("Explain \(ev.chip.fullTitle) on this chart")
        }
    }

    @ViewBuilder
    private func offScreenStrategyEdgePillOverlay(frame: ChartFrameMetrics) -> some View {
        if let notice = frame.edgeNotice, let ev = focusedStrategyEvidence {
            let isAbove = (notice.direction == .above)
            let pillY = isAbove ? 22.0 : max(26.0, frame.pricePlotHeight - 22.0)
            let accent = accentColor(for: ev.chip.direction)

            HStack(spacing: 6) {
                Button {
                    slideVerticallyTo(price: notice.targetPrice, currentSpan: frame.totalRange)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: isAbove ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(accent)
                        Text("\(notice.label) · \(pricePrecision.format(notice.targetPrice))")
                            .font(.system(size: 10.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(palette.primaryInk)
                            .lineLimit(1)
                        Text("Slide")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(accent)
                    }
                }
                .buttonStyle(.plain)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onInspectStrategy(ev)
                } label: {
                    Image(systemName: "info.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Explain \(ev.chip.fullTitle)")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .confluenceLiquidGlass(cornerRadius: 14, borderColor: accent.opacity(0.55))
            .position(x: frame.plotWidth * 0.5, y: pillY)
        }
    }

    @ViewBuilder
    private func latestAutoFitButtonOverlay(frame: ChartFrameMetrics) -> some View {
        if !frame.viewport.isAnchoredAtLatest || !isAutoFitY {
            Button {
                snapToLatestAndAutoFit(totalBars: frame.total)
            } label: {
                HStack(spacing: 4) {
                    Text(frame.viewport.isAnchoredAtLatest ? "Auto-Fit" : "Latest")
                        .font(.caption2.weight(.bold))
                    Image(systemName: frame.viewport.isAnchoredAtLatest ? "arrow.up.and.down.text.horizontal" : "arrow.right.to.line")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(palette.primaryInk)
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .confluenceLiquidGlass(cornerRadius: 14, borderColor: palette.champagneGold.opacity(0.55))
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, frame.axisWidth + 10)
            .padding(.bottom, frame.xAxisHeight + 10)
        }
    }

    // MARK: - Modular Canvas Drawing Pipeline

    private func drawChartCanvas(context: inout GraphicsContext, size: CGSize, frame: ChartFrameMetrics) {
        let visibleSlice = frame.prepared.visibleBars
        guard !visibleSlice.isEmpty else { return }

        let levelLines = buildLevelLines(frame: frame, visibleSlice: visibleSlice)
        let pillInputs = levelLines.map {
            RightAxisPillInput(id: $0.id, targetY: Double(frame.yFor($0.price)), priority: $0.priority)
        }
        let pillPlacements = RightAxisPillLayout.resolve(
            items: pillInputs,
            plotHeight: Double(frame.pricePlotHeight),
            pillHeight: 15.0,
            minGap: 2.0
        )
        let placementByID = Dictionary(uniqueKeysWithValues: pillPlacements.map { ($0.id, $0) })

        drawGridAndAxes(context: &context, size: size, frame: frame, pillPlacements: pillPlacements)
        let causalBadges = drawZonesAndStrategyColumns(context: &context, frame: frame)
        drawCandlesAndVolume(context: &context, frame: frame, causalBadges: causalBadges)
        drawMovingAveragesAndStrategyLines(context: &context, frame: frame)
        drawLevelLinesAndPills(context: &context, frame: frame, levelLines: levelLines, placementByID: placementByID)
        drawStrategyAnchorAndMarkers(context: &context, frame: frame)
        drawCrosshair(context: &context, frame: frame)
    }

    private func buildLevelLines(frame: ChartFrameMetrics, visibleSlice: [Candle]) -> [LevelLineDescriptor] {
        let refClose = visibleSlice.last?.close ?? ((frame.lowBound + frame.highBound) * 0.5)
        var lines: [LevelLineDescriptor] = []

        for trap in overlayModel.traps where trap.isActionable {
            if trap.price >= frame.lowBound && trap.price <= frame.highBound {
                lines.append(LevelLineDescriptor(
                    id: "trap-\(trap.id)",
                    price: trap.price,
                    label: "TRAP",
                    color: palette.chart.trap.color,
                    ink: palette.onAccentInk,
                    dash: [4, 3],
                    priority: 70,
                    lineWidth: 1.05
                ))
            }
        }
        if overlayModel.marketClass == .crypto, let of = overlayModel.orderFlowSummary {
            if of.bidWallConfirmed, let bp = of.bidWallPrice, bp >= frame.lowBound && bp <= frame.highBound {
                lines.append(LevelLineDescriptor(
                    id: "bid-wall",
                    price: bp,
                    label: "BID",
                    color: palette.chart.tp1.color.opacity(0.88),
                    ink: palette.onDestructiveInk,
                    dash: [2, 3],
                    priority: 60,
                    lineWidth: 1.0
                ))
            }
            if of.askWallConfirmed, let ap = of.askWallPrice, ap >= frame.lowBound && ap <= frame.highBound {
                lines.append(LevelLineDescriptor(
                    id: "ask-wall",
                    price: ap,
                    label: "ASK",
                    color: palette.chart.stopLoss.color.opacity(0.88),
                    ink: palette.onDestructiveInk,
                    dash: [2, 3],
                    priority: 60,
                    lineWidth: 1.0
                ))
            }
        }
        if let ev = focusedStrategyEvidence,
           let invPrice = ev.invalidationPrice,
           invPrice.isFinite, invPrice >= frame.lowBound, invPrice <= frame.highBound {
            let isDuplicateOfSL = overlayModel.stopLoss.map { abs($0 - invPrice) <= max(invPrice * 0.0002, 1e-8) } ?? false
            if !isDuplicateOfSL {
                lines.append(LevelLineDescriptor(
                    id: "strategy-inv",
                    price: invPrice,
                    label: "INV",
                    color: palette.trapAmber,
                    ink: palette.onAccentInk,
                    dash: [3, 3],
                    priority: 76,
                    lineWidth: 1.1
                ))
            }
        }
        if let ep = overlayModel.entryPrice, ep >= frame.lowBound && ep <= frame.highBound {
            lines.append(LevelLineDescriptor(
                id: "entry",
                price: ep,
                label: "E",
                color: palette.chart.entry.color,
                ink: palette.onAccentInk,
                dash: [5, 3],
                priority: 100,
                lineWidth: 1.25
            ))
        }
        if let sl = overlayModel.stopLoss, sl >= frame.lowBound && sl <= frame.highBound {
            lines.append(LevelLineDescriptor(
                id: "sl",
                price: sl,
                label: "SL",
                color: palette.chart.stopLoss.color,
                ink: palette.onDestructiveInk,
                dash: [],
                priority: 95,
                lineWidth: 1.2
            ))
        }
        if let t1 = overlayModel.takeProfit1, t1 >= frame.lowBound && t1 <= frame.highBound {
            lines.append(LevelLineDescriptor(
                id: "t1",
                price: t1,
                label: "T1",
                color: palette.chart.tp1.color,
                ink: palette.onDestructiveInk,
                dash: [],
                priority: 90,
                lineWidth: 1.2
            ))
        }
        if overlayModel.isTP2Enabled, let t2 = overlayModel.takeProfit2, t2 >= frame.lowBound && t2 <= frame.highBound {
            lines.append(LevelLineDescriptor(
                id: "t2",
                price: t2,
                label: "T2",
                color: palette.chart.tp2.color,
                ink: palette.onDestructiveInk,
                dash: [3, 3],
                priority: 85,
                lineWidth: 1.15
            ))
        }
        if let lp = overlayModel.livePrice, lp >= frame.lowBound && lp <= frame.highBound {
            let liveColor = lp >= refClose ? palette.chart.bullCandle.color : palette.chart.bearCandle.color
            lines.append(LevelLineDescriptor(
                id: "live",
                price: lp,
                label: "LIVE",
                color: liveColor,
                ink: palette.onDestructiveInk,
                dash: [2, 2],
                priority: 80,
                lineWidth: 1.05
            ))
        }
        return lines
    }

    private func drawGridAndAxes(
        context: inout GraphicsContext,
        size: CGSize,
        frame: ChartFrameMetrics,
        pillPlacements: [RightAxisPillPlacement]
    ) {
        for frac in [0.12, 0.36, 0.62, 0.86] {
            let y = frame.pricePlotHeight * CGFloat(frac)
            var grid = Path()
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: frame.plotWidth, y: y))
            context.stroke(grid, with: .color(palette.border.opacity(0.42)), lineWidth: 0.5)

            if !RightAxisPillLayout.collidesWithAnyPill(gridY: Double(y), placements: pillPlacements) {
                let tickPrice = frame.highBound - Double(frac) * frame.totalRange
                let tickText = Text(pricePrecision.format(tickPrice))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
                context.draw(tickText, at: CGPoint(x: frame.plotWidth + 6, y: y), anchor: .leading)
            }
        }

        let estLabelWidth: Double = (timeframe == .d1) ? 56.0 : (use24HourTime ? 76.0 : 92.0)
        let xTicks = XAxisTickLayout.resolve(
            viewport: frame.viewport,
            totalBars: frame.total,
            plotWidth: Double(frame.plotWidth),
            estimatedLabelWidth: estLabelWidth,
            minGap: 10.0
        )
        for tick in xTicks where tick.barIndex >= 0 && tick.barIndex < frame.total {
            let cx = CGFloat(tick.x)
            var vGrid = Path()
            vGrid.move(to: CGPoint(x: cx, y: 0))
            vGrid.addLine(to: CGPoint(x: cx, y: frame.totalPlotHeight))
            context.stroke(vGrid, with: .color(palette.border.opacity(0.22)), lineWidth: 0.5)

            let label = formatAxisTime(frame.bars[tick.barIndex].openTimeEpochSeconds)
            let xText = Text(label)
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(palette.tertiaryInk)
            context.draw(xText, at: CGPoint(x: cx, y: frame.totalPlotHeight + 11), anchor: .center)
        }

        var borders = Path()
        borders.move(to: CGPoint(x: frame.plotWidth, y: 0))
        borders.addLine(to: CGPoint(x: frame.plotWidth, y: frame.totalPlotHeight))
        if frame.showVolumePane {
            borders.move(to: CGPoint(x: 0, y: frame.pricePlotHeight))
            borders.addLine(to: CGPoint(x: size.width, y: frame.pricePlotHeight))
        }
        borders.move(to: CGPoint(x: 0, y: frame.totalPlotHeight))
        borders.addLine(to: CGPoint(x: size.width, y: frame.totalPlotHeight))
        context.stroke(borders, with: .color(palette.border.opacity(0.8)), lineWidth: 0.75)

        if frame.showVolumePane {
            let volLabel = Text("VOL · MA 5/10")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)
            context.draw(volLabel, at: CGPoint(x: 6, y: frame.volumeTop + 8), anchor: .leading)
        }
    }

    private func drawZonesAndStrategyColumns(
        context: inout GraphicsContext,
        frame: ChartFrameMetrics
    ) -> [Int: (badge: Int, color: Color)] {
        let isSpotlightActive = (focusedStrategyEvidence != nil)
        let baseZoneOpacityScale = isSpotlightActive ? 0.35 : 1.0

        // Shaded Entry Zone + Proportional R:R Risk/Reward Boxes (rendered strictly behind candles)
        if let ep = overlayModel.entryPrice, ep.isFinite {
            let boxStartX: CGFloat = {
                if let entryTS = overlayModel.entryTimestamp,
                   let idx = resolveBarIndex(forEpoch: entryTS, in: frame.bars) {
                    return max(0, min(frame.plotWidth - 24, frame.xForBar(idx)))
                }
                return max(0, frame.plotWidth * 0.62)
            }()
            let boxWidth = max(12, frame.plotWidth - boxStartX)

            if let sl = overlayModel.stopLoss, sl.isFinite,
               max(ep, sl) >= frame.lowBound, min(ep, sl) <= frame.highBound {
                let y1 = max(0, min(frame.pricePlotHeight, frame.yFor(ep)))
                let y2 = max(0, min(frame.pricePlotHeight, frame.yFor(sl)))
                let riskRect = CGRect(x: boxStartX, y: min(y1, y2), width: boxWidth, height: max(2, abs(y2 - y1)))
                context.fill(Path(riskRect), with: .color(palette.chart.stopLoss.color.opacity(0.10 * baseZoneOpacityScale)))
            }

            if let tp1 = overlayModel.takeProfit1, tp1.isFinite,
               max(ep, tp1) >= frame.lowBound, min(ep, tp1) <= frame.highBound {
                let y1 = max(0, min(frame.pricePlotHeight, frame.yFor(ep)))
                let y2 = max(0, min(frame.pricePlotHeight, frame.yFor(tp1)))
                let rewardRect = CGRect(x: boxStartX, y: min(y1, y2), width: boxWidth, height: max(2, abs(y2 - y1)))
                context.fill(Path(rewardRect), with: .color(palette.chart.tp1.color.opacity(0.10 * baseZoneOpacityScale)))
            }

            if overlayModel.isTP2Enabled,
               let tp1 = overlayModel.takeProfit1, tp1.isFinite,
               let tp2 = overlayModel.takeProfit2, tp2.isFinite,
               max(tp1, tp2) >= frame.lowBound, min(tp1, tp2) <= frame.highBound {
                let y1 = max(0, min(frame.pricePlotHeight, frame.yFor(tp1)))
                let y2 = max(0, min(frame.pricePlotHeight, frame.yFor(tp2)))
                let tp2Rect = CGRect(x: boxStartX, y: min(y1, y2), width: boxWidth, height: max(2, abs(y2 - y1)))
                context.fill(Path(tp2Rect), with: .color(palette.chart.tp2.color.opacity(0.06 * baseZoneOpacityScale)))
            }
        }

        if let eLow = overlayModel.entryLow, let eHigh = overlayModel.entryHigh,
           eLow.isFinite, eHigh.isFinite, eHigh > eLow,
           eHigh >= frame.lowBound, eLow <= frame.highBound {
            let yTop = max(0, min(frame.pricePlotHeight, frame.yFor(eHigh)))
            let yBot = max(0, min(frame.pricePlotHeight, frame.yFor(eLow)))
            let ezRect = CGRect(x: 0, y: min(yTop, yBot), width: frame.plotWidth, height: max(2, abs(yBot - yTop)))
            context.fill(Path(ezRect), with: .color(palette.chart.entry.color.opacity(0.14 * baseZoneOpacityScale)))
        }

        for zone in overlayModel.zones.prefix(3) {
            guard zone.top >= frame.lowBound && zone.bottom <= frame.highBound else { continue }
            let yTop = max(0, min(frame.pricePlotHeight, frame.yFor(zone.top)))
            let yBot = max(0, min(frame.pricePlotHeight, frame.yFor(zone.bottom)))
            let rect = CGRect(x: 0, y: min(yTop, yBot), width: frame.plotWidth, height: max(2, abs(yBot - yTop)))
            let fillColor: Color = (zone.direction == .long ? palette.chart.bullCandle.color : palette.chart.bearCandle.color)
                .opacity((zone.kind == .orderBlock ? 0.14 : 0.08) * baseZoneOpacityScale)
            context.fill(Path(rect), with: .color(fillColor))
        }

        var causalBadgesByBarIndex: [Int: (badge: Int, color: Color)] = [:]
        guard let ev = focusedStrategyEvidence else { return causalBadgesByBarIndex }
        let stratAccent = accentColor(for: ev.chip.direction)

        for z in ev.zones {
            guard z.top >= frame.lowBound && z.bottom <= frame.highBound else { continue }
            let startIdx = resolveBarIndex(forEpoch: z.startEpochSeconds, in: frame.bars) ?? frame.prepared.startIndex
            let xStart = max(0, min(frame.plotWidth, frame.xForBar(startIdx) - frame.stepX * 0.45))
            let xEnd: CGFloat
            if let endEpoch = z.endEpochSeconds,
               let endIdx = resolveBarIndex(forEpoch: endEpoch, in: frame.bars) {
                xEnd = max(xStart + 6, min(frame.plotWidth, frame.xForBar(endIdx) + frame.stepX * 0.45))
            } else {
                xEnd = frame.plotWidth
            }
            let yTop = max(0, min(frame.pricePlotHeight, frame.yFor(z.top)))
            let yBot = max(0, min(frame.pricePlotHeight, frame.yFor(z.bottom)))
            let rect = CGRect(x: xStart, y: min(yTop, yBot), width: max(6, xEnd - xStart), height: max(4, abs(yBot - yTop)))
            context.fill(Path(rect), with: .color(stratAccent.opacity(0.22)))
            context.stroke(Path(rect), with: .color(stratAccent.opacity(0.90)), lineWidth: 1.3)

            if let mid = z.midpoint, mid >= frame.lowBound, mid <= frame.highBound {
                let midY = frame.yFor(mid)
                var midLine = Path()
                midLine.move(to: CGPoint(x: rect.minX, y: midY))
                midLine.addLine(to: CGPoint(x: rect.maxX, y: midY))
                context.stroke(midLine, with: .color(stratAccent.opacity(0.75)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
            }

            let zLabel = Text(z.label)
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(stratAccent)
            context.draw(zLabel, at: CGPoint(x: min(frame.plotWidth - 36, rect.minX + 5), y: max(8, rect.minY + 8)), anchor: .leading)
        }

        for cItem in ev.causalCandles {
            if let idx = resolveBarIndex(forEpoch: cItem.barEpochSeconds, in: frame.bars) {
                causalBadgesByBarIndex[idx] = (cItem.badgeNumber, stratAccent)
                if frame.visibleRange.contains(idx) {
                    let cx = frame.xForBar(idx)
                    let colW = max(frame.stepX * 0.92, 8.0)
                    let colRect = CGRect(x: max(0, cx - colW * 0.5), y: 0, width: colW, height: frame.pricePlotHeight)
                    context.fill(Path(colRect), with: .color(stratAccent.opacity(0.11)))
                }
            }
        }
        return causalBadgesByBarIndex
    }

    private func drawCandlesAndVolume(
        context: inout GraphicsContext,
        frame: ChartFrameMetrics,
        causalBadges: [Int: (badge: Int, color: Color)]
    ) {
        let isSpotlightActive = (focusedStrategyEvidence != nil)
        let bodyWidth = max(2.0, min(14.0, frame.stepX * 0.66))
        let emphasizedVolIdx: Int? = focusedStrategyEvidence?.emphasizeVolumeBarEpoch.flatMap {
            resolveBarIndex(forEpoch: $0, in: frame.bars)
        }

        for (localIdx, bar) in frame.prepared.visibleBars.enumerated() {
            let globalIdx = frame.prepared.startIndex + localIdx
            let cx = frame.xForBar(globalIdx)
            guard cx >= -bodyWidth && cx <= frame.plotWidth + bodyWidth else { continue }

            let color = bar.isBullish ? palette.chart.bullCandle.color : palette.chart.bearCandle.color
            let isCausalBar = (causalBadges[globalIdx] != nil)
            let candleAlpha: Double = (isSpotlightActive && !isCausalBar) ? 0.78 : (bar.isClosed ? 1.0 : 0.78)

            let hiY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.high)))
            let loY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.low)))
            var wick = Path()
            wick.move(to: CGPoint(x: cx, y: hiY))
            wick.addLine(to: CGPoint(x: cx, y: loY))
            context.stroke(wick, with: .color(color.opacity(candleAlpha * 0.95)), lineWidth: isCausalBar ? 1.5 : 1.0)

            let oY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.open)))
            let cY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.close)))
            let bodyRect = CGRect(
                x: cx - bodyWidth * 0.5,
                y: min(oY, cY),
                width: bodyWidth,
                height: max(1.5, abs(cY - oY))
            )
            context.fill(Path(bodyRect), with: .color(color.opacity(candleAlpha)))

            if let badgeInfo = causalBadges[globalIdx] {
                let haloRect = CGRect(
                    x: cx - bodyWidth * 0.5 - 2.0,
                    y: max(1, hiY - 2.0),
                    width: bodyWidth + 4.0,
                    height: max(6.0, loY - hiY + 4.0)
                )
                context.stroke(
                    Path(roundedRect: haloRect, cornerRadius: 3),
                    with: .color(badgeInfo.color.opacity(0.95)),
                    lineWidth: 1.4
                )

                let dotY = max(9.0, hiY - 10.0)
                let dotRect = CGRect(x: cx - 6.5, y: dotY - 6.5, width: 13, height: 13)
                context.fill(Path(ellipseIn: dotRect), with: .color(badgeInfo.color))
                let numText = Text("\(badgeInfo.badge)")
                    .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.onAccentInk)
                context.draw(numText, at: CGPoint(x: cx, y: dotY), anchor: .center)
            }

            if frame.showVolumePane, frame.prepared.maxVolume > 0, let vol = bar.volume, vol.isFinite, vol > 0 {
                let usableVolH = max(4.0, frame.volumeHeight - 16.0)
                let barH = max(1.5, CGFloat(min(1.0, vol / frame.prepared.maxVolume)) * usableVolH)
                let vRect = CGRect(
                    x: cx - bodyWidth * 0.5,
                    y: frame.totalPlotHeight - barH - 2.0,
                    width: bodyWidth,
                    height: barH
                )
                let isVolFocus = (emphasizedVolIdx == globalIdx)
                context.fill(Path(vRect), with: .color(color.opacity(isVolFocus ? 0.85 : 0.36)))
                if isVolFocus {
                    context.stroke(Path(vRect), with: .color(palette.champagneGold), lineWidth: 1.2)
                }
            }
        }
    }

    private func drawMovingAveragesAndStrategyLines(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        let isSpotlightActive = (focusedStrategyEvidence != nil)
        let emphasizeMA = (focusedStrategyEvidence?.emphasizeEMA == true)
        if showMovingAverages || emphasizeMA {
            let maWidth: CGFloat = emphasizeMA ? 2.1 : 1.2
            let maAlpha: Double = emphasizeMA ? 1.0 : (isSpotlightActive ? 0.45 : 0.88)

            func drawPriceCurve(_ values: [Double?], color: Color) {
                var path = Path()
                var started = false
                for (i, val) in values.enumerated() {
                    guard let val, val.isFinite else { continue }
                    let y = frame.yFor(val)
                    guard y >= -20, y <= frame.pricePlotHeight + 20 else {
                        started = false
                        continue
                    }
                    let pt = CGPoint(x: frame.xForBar(frame.prepared.startIndex + i), y: max(0, min(frame.pricePlotHeight, y)))
                    if !started {
                        path.move(to: pt)
                        started = true
                    } else {
                        path.addLine(to: pt)
                    }
                }
                context.stroke(path, with: .color(color.opacity(maAlpha)), lineWidth: maWidth)
            }
            drawPriceCurve(frame.prepared.ma20, color: palette.chart.ema20.color)
            drawPriceCurve(frame.prepared.ma50, color: palette.chart.ema50.color)
            drawPriceCurve(frame.prepared.ma200, color: palette.chart.ema200.color)
        }

        if frame.showVolumePane && showMovingAverages && frame.prepared.maxVolume > 0 {
            let usableVolH = max(4.0, frame.volumeHeight - 16.0)
            func drawVolCurve(_ values: [Double?], color: Color) {
                var path = Path()
                var started = false
                for (i, val) in values.enumerated() {
                    guard let val, val.isFinite, val > 0 else { continue }
                    let frac = CGFloat(min(1.0, val / frame.prepared.maxVolume))
                    let y = frame.totalPlotHeight - (frac * usableVolH) - 2.0
                    let pt = CGPoint(x: frame.xForBar(frame.prepared.startIndex + i), y: y)
                    if !started {
                        path.move(to: pt)
                        started = true
                    } else {
                        path.addLine(to: pt)
                    }
                }
                context.stroke(path, with: .color(color.opacity(0.85)), lineWidth: 1.0)
            }
            drawVolCurve(frame.prepared.volMA5, color: palette.chart.ema20.color)
            drawVolCurve(frame.prepared.volMA10, color: palette.chart.ema50.color)
        }

        if let ev = focusedStrategyEvidence {
            let stratAccent = accentColor(for: ev.chip.direction)
            for line in ev.lines {
                guard line.startPrice.isFinite, line.endPrice.isFinite else { continue }
                guard max(line.startPrice, line.endPrice) >= frame.lowBound && min(line.startPrice, line.endPrice) <= frame.highBound else { continue }
                let startIdx = resolveBarIndex(forEpoch: line.startEpochSeconds, in: frame.bars) ?? frame.prepared.startIndex
                let endIdx = resolveBarIndex(forEpoch: line.endEpochSeconds, in: frame.bars) ?? max(0, frame.total - 1)
                let p1 = CGPoint(
                    x: max(0, min(frame.plotWidth, frame.xForBar(startIdx))),
                    y: max(0, min(frame.pricePlotHeight, frame.yFor(line.startPrice)))
                )
                let p2 = CGPoint(
                    x: max(0, min(frame.plotWidth, frame.xForBar(endIdx))),
                    y: max(0, min(frame.pricePlotHeight, frame.yFor(line.endPrice)))
                )
                var linePath = Path()
                linePath.move(to: p1)
                linePath.addLine(to: p2)
                context.stroke(
                    linePath,
                    with: .color(stratAccent),
                    style: StrokeStyle(lineWidth: 1.8, dash: line.isDashed ? [5, 3] : [])
                )
                for pt in [p1, p2] {
                    let dot = CGRect(x: pt.x - 3, y: pt.y - 3, width: 6, height: 6)
                    context.fill(Path(ellipseIn: dot), with: .color(stratAccent))
                }
            }
        }
    }

    private func drawLevelLinesAndPills(
        context: inout GraphicsContext,
        frame: ChartFrameMetrics,
        levelLines: [LevelLineDescriptor],
        placementByID: [String: RightAxisPillPlacement]
    ) {
        for descriptor in levelLines {
            let y = frame.yFor(descriptor.price)
            var line = Path()
            line.move(to: CGPoint(x: 0, y: y))
            line.addLine(to: CGPoint(x: frame.plotWidth, y: y))
            context.stroke(
                line,
                with: .color(descriptor.color.opacity(0.92)),
                style: StrokeStyle(lineWidth: descriptor.lineWidth, dash: descriptor.dash)
            )

            guard let placement = placementByID[descriptor.id] else { continue }
            let pillMidY = CGFloat(placement.resolvedY)

            if placement.needsLeaderTick {
                var leader = Path()
                leader.move(to: CGPoint(x: frame.plotWidth, y: y))
                leader.addLine(to: CGPoint(x: frame.plotWidth + 3.5, y: pillMidY))
                context.stroke(leader, with: .color(descriptor.color.opacity(0.85)), lineWidth: 1.0)
            }

            let pillH: CGFloat = 15.0
            let tagRect = CGRect(
                x: frame.plotWidth + 3.0,
                y: pillMidY - pillH * 0.5,
                width: frame.axisWidth - 5.0,
                height: pillH
            )
            context.fill(Path(roundedRect: tagRect, cornerRadius: 3.5), with: .color(descriptor.color))
            let tagText = Text("\(descriptor.label) \(pricePrecision.format(descriptor.price))")
                .font(.system(size: 7.5, weight: .bold).monospacedDigit())
                .foregroundStyle(descriptor.ink)
            context.draw(tagText, at: CGPoint(x: tagRect.midX, y: tagRect.midY), anchor: .center)
        }
    }

    private func drawStrategyAnchorAndMarkers(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        if let ev = focusedStrategyEvidence, let aGeo = frame.anchorGeo {
            let tip = aGeo.arrowTip
            let color = aGeo.accentColor
            var arrow = Path()
            if aGeo.isAbove {
                arrow.move(to: CGPoint(x: tip.x, y: tip.y + 4))
                arrow.addLine(to: CGPoint(x: tip.x - 5, y: tip.y - 4))
                arrow.addLine(to: CGPoint(x: tip.x + 5, y: tip.y - 4))
                arrow.closeSubpath()
            } else {
                arrow.move(to: CGPoint(x: tip.x, y: tip.y - 4))
                arrow.addLine(to: CGPoint(x: tip.x - 5, y: tip.y + 4))
                arrow.addLine(to: CGPoint(x: tip.x + 5, y: tip.y + 4))
                arrow.closeSubpath()
            }
            context.fill(arrow, with: .color(color))
            context.fill(Path(roundedRect: aGeo.badgeRect, cornerRadius: 6), with: .color(color))
            let badgeText = Text(ev.indicatorAnchor.label)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(palette.onAccentInk)
            context.draw(badgeText, at: CGPoint(x: aGeo.badgeRect.midX, y: aGeo.badgeRect.midY), anchor: .center)
        }

        for marker in replayMarkers {
            if let idx = frame.bars.firstIndex(where: { abs($0.openTimeEpochSeconds - marker.timeEpochSeconds) < 1.0 }),
               frame.visibleRange.contains(idx) {
                let bar = frame.bars[idx]
                let cx = frame.xForBar(idx)
                let markerColor = Color(hex: marker.colorHex)
                let isAbove = (marker.position == .aboveBar)
                let cy = isAbove
                    ? max(12.0, frame.yFor(bar.high) - 10.0)
                    : min(frame.pricePlotHeight - 12.0, frame.yFor(bar.low) + 10.0)

                var pin = Path()
                if isAbove {
                    pin.move(to: CGPoint(x: cx, y: cy + 5))
                    pin.addLine(to: CGPoint(x: cx - 4, y: cy - 2))
                    pin.addLine(to: CGPoint(x: cx + 4, y: cy - 2))
                    pin.closeSubpath()
                } else {
                    pin.move(to: CGPoint(x: cx, y: cy - 5))
                    pin.addLine(to: CGPoint(x: cx - 4, y: cy + 2))
                    pin.addLine(to: CGPoint(x: cx + 4, y: cy + 2))
                    pin.closeSubpath()
                }
                context.fill(pin, with: .color(markerColor))

                let labelY = isAbove ? max(7.0, cy - 9.0) : min(frame.pricePlotHeight - 7.0, cy + 9.0)
                let markerText = Text(marker.text)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(markerColor)
                context.draw(markerText, at: CGPoint(x: cx, y: labelY), anchor: .center)
            }
        }
    }

    private func drawCrosshair(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        guard let idx = inspectedBarIndex, idx >= 0, idx < frame.total, frame.visibleRange.contains(idx) else { return }
        let bar = frame.bars[idx]
        let cx = frame.xForBar(idx)
        let cy = max(0, min(frame.pricePlotHeight, frame.yFor(bar.close)))

        var vLine = Path()
        vLine.move(to: CGPoint(x: cx, y: 0))
        vLine.addLine(to: CGPoint(x: cx, y: frame.totalPlotHeight))
        context.stroke(vLine, with: .color(palette.secondaryInk.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

        var hLine = Path()
        hLine.move(to: CGPoint(x: 0, y: cy))
        hLine.addLine(to: CGPoint(x: frame.plotWidth, y: cy))
        context.stroke(hLine, with: .color(palette.secondaryInk.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
    }

    // MARK: - Viewport Actions

    private func resetViewport(totalBars: Int) {
        inertia.stop()
        viewport = NativeChartHorizontalViewport.initial(totalBars: totalBars)
        hasInitializedViewport = totalBars > 0
        isAutoFitY = true
        manualLowBound = nil
        manualHighBound = nil
        panStartViewport = nil
        panStartLow = nil
        panStartHigh = nil
        axisStartLow = nil
        axisStartHigh = nil
        axisReferenceSpan = nil
        pinchStartViewport = nil
        inspectedBarIndex = nil
        isCrosshairActive = false
        onCrosshairChange(nil)
    }

    private func restoreAutoFitY(withHaptic: Bool) {
        inertia.stop()
        isAutoFitY = true
        manualLowBound = nil
        manualHighBound = nil
        if withHaptic {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
        }
    }

    private func snapToLatestAndAutoFit(totalBars: Int) {
        inertia.stop()
        let latestRight = NativeChartHorizontalViewport.latestRightEdge(
            totalBars: totalBars,
            visibleBars: viewport.visibleBars
        )
        viewport = NativeChartHorizontalViewport(
            visibleBars: viewport.visibleBars,
            rightEdgeIndex: latestRight,
            isAnchoredAtLatest: true
        )
        isAutoFitY = true
        manualLowBound = nil
        manualHighBound = nil
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func slideVerticallyTo(price: Double, currentSpan: Double) {
        inertia.stop()
        let next = NativeChartVerticalBounds.centered(on: price, preservingSpan: currentSpan)
        isAutoFitY = false
        manualLowBound = next.low
        manualHighBound = next.high
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func updateCrosshair(
        atX x: CGFloat,
        plotWidth: CGFloat,
        viewport: NativeChartHorizontalViewport,
        bars: [Candle]
    ) {
        guard let idx = viewport.barIndex(atX: Double(x), plotWidth: Double(plotWidth), totalBars: bars.count) else {
            return
        }
        if inspectedBarIndex != idx {
            inspectedBarIndex = idx
            let bar = bars[idx]
            let prevClose = idx > 0 ? bars[idx - 1].close : nil
            onCrosshairChange(ChartCrosshairReadout(
                epochSeconds: bar.openTimeEpochSeconds,
                open: bar.open,
                high: bar.high,
                low: bar.low,
                close: bar.close,
                previousClose: prevClose,
                isForming: !bar.isClosed
            ))
        }
    }
}
