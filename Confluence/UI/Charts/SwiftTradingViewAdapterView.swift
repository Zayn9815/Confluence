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
    private nonisolated(unsafe) var displayLink: CADisplayLink?
    private var velocityBarsPerSecond: Double = 0
    private var lastTimestamp: CFTimeInterval = 0
    private var onStep: ((Double) -> Bool)?

    deinit {
        displayLink?.invalidate()
    }

    func start(
        velocityBarsPerSecond: Double,
        reduceMotion: Bool = false,
        onStep: @escaping (Double) -> Bool
    ) {
        stop()
        guard !reduceMotion, velocityBarsPerSecond.isFinite, abs(velocityBarsPerSecond) >= 0.4 else { return }
        self.velocityBarsPerSecond = velocityBarsPerSecond
        self.lastTimestamp = 0
        self.onStep = onStep

        let proxy = WeakDisplayLinkProxy(owner: self)
        let link = CADisplayLink(target: proxy, selector: #selector(WeakDisplayLinkProxy.handleTick(_:)))
        if ProcessInfo.processInfo.isLowPowerModeEnabled {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        } else {
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        }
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

// MARK: - Precomputed Multi-Pane Frame Data

private struct PreparedMultiPaneSlice {
    let startIndex: Int
    let visibleBars: [Candle]
    let ma20: [Double?]
    let ma50: [Double?]
    let volMA5: [Double?]
    let volMA10: [Double?]
    let maxVolume: Double

    static func build(
        allBars: [Candle],
        range: Range<Int>,
        computeVolume: Bool
    ) -> PreparedMultiPaneSlice {
        guard !range.isEmpty, range.lowerBound >= 0, range.upperBound <= allBars.count else {
            return PreparedMultiPaneSlice(
                startIndex: 0,
                visibleBars: [],
                ma20: [],
                ma50: [],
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

        let ma20 = sliceSMA(period: 20, valueAt: \.close)
        let ma50 = sliceSMA(period: 50, valueAt: \.close)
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

private struct BarsTrackingKey: Equatable {
    let count: Int
    let firstOpenEpoch: TimeInterval?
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
/// - Supports pan-left historical paging with pixel-locked prepend index shift up to 5,000 bars.
/// - Supports per-signal strategy spotlighting with on-chart tappable arrow + `(i)` button and anti-squash edge pills.
public struct SwiftTradingViewAdapterView: ConfluenceChartAdapter {
    public let candles: [Candle]
    public let formingCandle: Candle?
    public let overlayModel: ChartSignalOverlayModel
    public let replayMarkers: [ChartReplayMarker]
    public let timeframe: Timeframe
    public let pricePrecision: ChartPricePrecision
    public let theme: DesignTheme
    public let isDark: Bool
    public let resetTrigger: Int
    public let showMovingAverages: Bool
    public let showRiskRewardZones: Bool
    public let showKillzoneBands: Bool
    @Binding public var isRulerModeActive: Bool
    public let viewportJumpRequest: ChartViewportJumpRequest?
    public let isReplayMode: Bool
    public let onReturnToSetup: (() -> Void)?
    public let focusedStrategyEvidence: StrategyChartEvidence?
    public let use24HourTime: Bool
    public let useUTCTimeZone: Bool
    public let onInspectStrategy: (StrategyChartEvidence) -> Void
    public let onVisibleLeftEdgeChanged: (Double) -> Void
    public let onCrosshairChange: (ChartCrosshairReadout?) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var viewport: NativeChartHorizontalViewport
    @State private var hasInitializedViewport: Bool = false
    @State private var previousFirstBarEpoch: TimeInterval? = nil
    @State private var previousBarCount: Int = 0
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
    @State private var rulerPointA: ChartRulerPoint? = nil
    @State private var rulerPointB: ChartRulerPoint? = nil
    @State private var handledJumpRequestID: UUID? = nil
    @State private var inertia = SwiftTVInertiaController()

    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let gregorianCalendar = Calendar(identifier: .gregorian)
    private static let utcTimeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

    private static let dailyAxisFormat: Date.FormatString = "\(month: .abbreviated) \(day: .defaultDigits)"
    private static let intraday24AxisFormat: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)):\(minute: .twoDigits)"
    private static let intraday12AxisFormat: Date.FormatString = "\(month: .twoDigits)/\(day: .twoDigits) \(hour: .defaultDigits(clock: .twelveHour, hourCycle: .oneBased)):\(minute: .twoDigits) \(dayPeriod: .standard(.abbreviated))"

    // Pre-allocated static UTC Date.VerbatimFormatStyle instances (zero hot-path allocations during 120Hz redraws)
    private static let dailyUTCStyle = Date.VerbatimFormatStyle(
        format: dailyAxisFormat,
        locale: posixLocale,
        timeZone: utcTimeZone,
        calendar: gregorianCalendar
    )
    private static let intraday24UTCStyle = Date.VerbatimFormatStyle(
        format: intraday24AxisFormat,
        locale: posixLocale,
        timeZone: utcTimeZone,
        calendar: gregorianCalendar
    )
    private static let intraday12UTCStyle = Date.VerbatimFormatStyle(
        format: intraday12AxisFormat,
        locale: posixLocale,
        timeZone: utcTimeZone,
        calendar: gregorianCalendar
    )

    public init(
        candles: [Candle],
        formingCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        replayMarkers: [ChartReplayMarker] = [],
        timeframe: Timeframe,
        pricePrecision: ChartPricePrecision,
        theme: DesignTheme,
        isDark: Bool,
        resetTrigger: Int = 0,
        showMovingAverages: Bool = true,
        showRiskRewardZones: Bool = true,
        showKillzoneBands: Bool = false,
        isRulerModeActive: Binding<Bool> = .constant(false),
        viewportJumpRequest: ChartViewportJumpRequest? = nil,
        isReplayMode: Bool = false,
        onReturnToSetup: (() -> Void)? = nil,
        focusedStrategyEvidence: StrategyChartEvidence? = nil,
        use24HourTime: Bool = true,
        useUTCTimeZone: Bool = true,
        onInspectStrategy: @escaping (StrategyChartEvidence) -> Void = { _ in },
        onVisibleLeftEdgeChanged: @escaping (Double) -> Void = { _ in },
        onCrosshairChange: @escaping (ChartCrosshairReadout?) -> Void
    ) {
        self.candles = candles
        self.formingCandle = formingCandle
        self.overlayModel = overlayModel
        self.replayMarkers = replayMarkers
        self.timeframe = timeframe
        self.pricePrecision = pricePrecision
        self.theme = theme
        self.isDark = isDark
        self.resetTrigger = resetTrigger
        self.showMovingAverages = showMovingAverages
        self.showRiskRewardZones = showRiskRewardZones
        self.showKillzoneBands = showKillzoneBands
        self._isRulerModeActive = isRulerModeActive
        self.viewportJumpRequest = viewportJumpRequest
        self.isReplayMode = isReplayMode
        self.onReturnToSetup = onReturnToSetup
        self.focusedStrategyEvidence = focusedStrategyEvidence
        self.use24HourTime = use24HourTime
        self.useUTCTimeZone = useUTCTimeZone
        self.onInspectStrategy = onInspectStrategy
        self.onVisibleLeftEdgeChanged = onVisibleLeftEdgeChanged
        self.onCrosshairChange = onCrosshairChange

        let initialCount = candles.count + (formingCandle != nil ? 1 : 0)
        _viewport = State(initialValue: NativeChartHorizontalViewport.initial(totalBars: initialCount))
        _hasInitializedViewport = State(initialValue: initialCount > 0)
        _previousFirstBarEpoch = State(initialValue: candles.first?.openTimeEpochSeconds ?? formingCandle?.openTimeEpochSeconds)
        _previousBarCount = State(initialValue: initialCount)
    }

    /// True ONLY when the series carries genuine non-zero exchange volume (always false for OTC Forex/Metals).
    public nonisolated static func hasVolumeData(bars: [Candle], marketClass: MarketClass) -> Bool {
        guard !marketClass.isOTCVolumeUnavailable else { return false }
        return bars.contains { bar in
            guard let v = bar.volume else { return false }
            return v.isFinite && v > 0
        }
    }

    private static func isSortedAscending(_ bars: [Candle]) -> Bool {
        guard bars.count > 1 else { return true }
        for i in 1..<bars.count where bars[i].openTimeEpochSeconds < bars[i - 1].openTimeEpochSeconds {
            return false
        }
        return true
    }

    private var allBars: [Candle] {
        // ChartSessionController maintains sorted closedCandles; avoid O(N log N) sorting in body when already sorted.
        let baseSorted = Self.isSortedAscending(candles)
        if baseSorted, formingCandle == nil {
            return candles
        }
        var bars = baseSorted ? candles : candles.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        if let forming = formingCandle {
            if let last = bars.last, abs(last.openTimeEpochSeconds - forming.openTimeEpochSeconds) < 1.0 {
                bars[bars.count - 1] = forming
            } else if (bars.last?.openTimeEpochSeconds ?? -.infinity) < forming.openTimeEpochSeconds {
                bars.append(forming)
            }
        }
        return bars
    }

    private func resolveAxisTimeStyle() -> Date.VerbatimFormatStyle {
        if useUTCTimeZone {
            if timeframe == .d1 { return Self.dailyUTCStyle }
            return use24HourTime ? Self.intraday24UTCStyle : Self.intraday12UTCStyle
        }
        let fmt: Date.FormatString = (timeframe == .d1)
            ? Self.dailyAxisFormat
            : (use24HourTime ? Self.intraday24AxisFormat : Self.intraday12AxisFormat)
        return Date.VerbatimFormatStyle(
            format: fmt,
            locale: Self.posixLocale,
            timeZone: TimeZone.current,
            calendar: Self.gregorianCalendar
        )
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
        theme.color(for: direction)
    }

    private func makeFrameMetrics(bars: [Candle], size: CGSize) -> ChartFrameMetrics {
        let total = bars.count
        let activeViewport = viewport.synced(forTotalBars: total)
        let visibleRange = activeViewport.visibleBarRange(totalBars: total)
        let showVolumePane = Self.hasVolumeData(bars: bars, marketClass: overlayModel.marketClass)
        let prepared = PreparedMultiPaneSlice.build(
            allBars: bars,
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

        let axisWidth = CGFloat(min(max(pricePrecision.minimumPriceScaleWidth + 10.0, 76.0), 108.0))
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
        let trackingKey = BarsTrackingKey(count: bars.count, firstOpenEpoch: bars.first?.openTimeEpochSeconds)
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
                rulerHUDOverlay(frame: frame)
                barCloseCountdownOverlay(frame: frame)
                bottomTrailingControlsOverlay(frame: frame)
            }
        }
        .background(theme.chart.background.color)
        .onChange(of: trackingKey) { _, _ in
            let currentBars = allBars
            let newCount = currentBars.count
            let newFirst = currentBars.first?.openTimeEpochSeconds
            let oldFirst = previousFirstBarEpoch
            previousFirstBarEpoch = newFirst
            previousBarCount = newCount

            if !hasInitializedViewport && newCount > 0 {
                viewport = NativeChartHorizontalViewport.initial(totalBars: newCount)
                hasInitializedViewport = true
            } else {
                // Older historical candles were prepended at index 0 (whether viewport is anchored
                // at latest during pinch-out or panned left): locate oldFirst directly so concurrent
                // forming-candle updates at the right edge never cause off-by-one drift.
                let prepended = Self.prependedBarCount(in: currentBars, previousFirstBarEpoch: oldFirst)
                if prepended > 0 {
                    viewport = viewport.shifted(byPrependedBars: prepended, newTotalBars: newCount)
                    if let pStart = panStartViewport {
                        panStartViewport = pStart.shifted(byPrependedBars: prepended, newTotalBars: newCount)
                    }
                    if let zStart = pinchStartViewport {
                        pinchStartViewport = zStart.shifted(byPrependedBars: prepended, newTotalBars: newCount)
                    }
                    if let idx = inspectedBarIndex {
                        inspectedBarIndex = min(max(newCount - 1, 0), idx + prepended)
                    }
                    if let ptA = rulerPointA {
                        rulerPointA = Self.shiftedRulerPoint(ptA, prependedBars: prepended, newTotalBars: newCount)
                    }
                    if let ptB = rulerPointB {
                        rulerPointB = Self.shiftedRulerPoint(ptB, prependedBars: prepended, newTotalBars: newCount)
                    }
                } else {
                    viewport = viewport.synced(forTotalBars: newCount)
                }
            }

            if let pendingJump = viewportJumpRequest,
               handledJumpRequestID != pendingJump.id,
               !currentBars.isEmpty {
                applyViewportJump(pendingJump, bars: currentBars)
            }
        }
        .onChange(of: resetTrigger) { _, _ in
            resetViewport(bars: allBars)
        }
        .onChange(of: overlayModel.symbol) { _, _ in
            resetViewport(bars: allBars)
        }
        .onChange(of: timeframe) { _, _ in
            resetViewport(bars: allBars)
        }
        .onChange(of: isRulerModeActive) { _, isActive in
            if isActive {
                isCrosshairActive = false
                inspectedBarIndex = nil
                onCrosshairChange(nil)
            } else {
                rulerPointA = nil
                rulerPointB = nil
            }
        }
        .onChange(of: viewportJumpRequest?.id) { _, _ in
            guard let req = viewportJumpRequest else { return }
            applyViewportJump(req, bars: allBars)
        }
        .onAppear {
            if let req = viewportJumpRequest, handledJumpRequestID != req.id {
                applyViewportJump(req, bars: allBars)
            }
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
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase != .active {
                inertia.stop()
            }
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
                let nextVP = startVP.panned(
                    byHorizontalPixels: Double(translation.width),
                    plotWidth: Double(frame.plotWidth),
                    totalBars: frame.total
                )
                viewport = nextVP
                if nextVP.leftEdgeIndex <= ChartPagingPolicy.triggerBarsBeforeLeftEdge {
                    onVisibleLeftEdgeChanged(nextVP.leftEdgeIndex)
                }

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

                onVisibleLeftEdgeChanged(viewport.leftEdgeIndex)

                guard !frame.bars.isEmpty, abs(velocity.x) > 40, !reduceMotion else { return }
                let barsPerPt = frame.viewport.visibleBars / Double(max(frame.plotWidth, 1.0))
                let velocityBarsPerSec = Double(velocity.x) * barsPerPt
                previousBarCount = frame.total
                // Capture Bindings & callback directly (never `self`) so inertia reads live totalBars across prepends without retain cycles.
                let viewportBinding = $viewport
                let barCountBinding = $previousBarCount
                let notifyLeftEdge = onVisibleLeftEdgeChanged
                inertia.start(velocityBarsPerSecond: velocityBarsPerSec, reduceMotion: reduceMotion) { deltaBars in
                    let before = viewportBinding.wrappedValue
                    let liveTotalBars = max(barCountBinding.wrappedValue, 1)
                    let after = before.panned(byBars: deltaBars, totalBars: liveTotalBars)
                    viewportBinding.wrappedValue = after
                    if after.leftEdgeIndex <= ChartPagingPolicy.triggerBarsBeforeLeftEdge {
                        notifyLeftEdge(after.leftEdgeIndex)
                    }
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
                onVisibleLeftEdgeChanged(viewport.leftEdgeIndex)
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
                if isRulerModeActive {
                    if let point = makeRulerPoint(at: loc, frame: frame) {
                        if rulerPointA == nil || rulerPointB != nil {
                            rulerPointA = point
                            rulerPointB = nil
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        } else {
                            rulerPointB = point
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                    }
                    return
                }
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
            },
            onTwoFingerTap: isRulerModeActive ? { p0, p1 in
                guard !frame.bars.isEmpty,
                      let ptA = makeRulerPoint(at: p0, frame: frame),
                      let ptB = makeRulerPoint(at: p1, frame: frame)
                else { return }
                if ptA.barIndex <= ptB.barIndex {
                    rulerPointA = ptA
                    rulerPointB = ptB
                } else {
                    rulerPointA = ptB
                    rulerPointB = ptA
                }
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            } : nil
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
                    .font(.body.weight(.bold))
                    .foregroundStyle(aGeo.accentColor)
                    .background(
                        Circle()
                            .fill(theme.surface.opacity(0.95))
                            .frame(width: 18, height: 18)
                    )
                    .minimumHitTarget()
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
            let pillY = isAbove ? 26.0 : max(28.0, frame.pricePlotHeight - 26.0)
            let accent = accentColor(for: ev.chip.direction)

            HStack(spacing: DesignTokens.Spacing.xs) {
                Button {
                    slideVerticallyTo(price: notice.targetPrice, currentSpan: frame.totalRange)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: isAbove ? "arrow.up.circle.fill" : "arrow.down.circle.fill")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accent)
                        Text("\(notice.label) · \(pricePrecision.format(notice.targetPrice))")
                            .font(DesignTokens.Typography.compactValue.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(1)
                        Text("Slide")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(accent)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .liquidGlassControl(.regular, in: Capsule(), interactive: true, tint: accent)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Slide chart vertically to \(notice.label) at \(pricePrecision.format(notice.targetPrice))")

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    onInspectStrategy(ev)
                } label: {
                    Image(systemName: "info.circle.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(accent)
                        .minimumHitTarget()
                        .liquidGlassControl(.regular, in: Circle(), interactive: true, tint: accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Explain \(ev.chip.fullTitle)")
            }
            .position(x: frame.plotWidth * 0.5, y: pillY)
        }
    }

    @ViewBuilder
    private func rulerHUDOverlay(frame: ChartFrameMetrics) -> some View {
        if isRulerModeActive {
            let measurement: ChartRulerMeasurement? = {
                guard let a = rulerPointA, let b = rulerPointB else { return nil }
                return ChartRulerMeasurement(start: a, end: b)
            }()
            let tone: Color = {
                guard let m = measurement else { return theme.accent }
                return m.priceDelta >= 0 ? theme.positive : theme.negative
            }()

            HStack(spacing: DesignTokens.Spacing.xs) {
                Group {
                    if let m = measurement {
                        let isUp = m.priceDelta >= 0
                        let sign = isUp ? "+" : "-"
                        let deltaFormatted = "\(sign)\(pricePrecision.format(abs(m.priceDelta)))"
                        let pctFormatted = String(format: "%+.2f%%", m.percentDelta)
                        let rText: String? = m.rMultiple(
                            entryPrice: overlayModel.entryPrice,
                            stopLoss: overlayModel.stopLoss,
                            direction: overlayModel.direction
                        ).map { String(format: "%+.2fR", $0) }

                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Image(systemName: isUp ? "arrow.up.right" : "arrow.down.right")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(tone)
                                .accessibilityHidden(true)
                            Text(deltaFormatted)
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(tone)
                            Text("(\(pctFormatted))")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                            Text("·")
                                .font(.caption2)
                                .foregroundStyle(theme.textTertiary)
                                .accessibilityHidden(true)
                            Text("\(m.barCount) \(m.barCount == 1 ? "bar" : "bars")")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                            if let rText {
                                Text("·")
                                    .font(.caption2)
                                    .foregroundStyle(theme.textTertiary)
                                    .accessibilityHidden(true)
                                Text(rText)
                                    .font(DesignTokens.Typography.compactValue.weight(.bold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityElement(children: .combine)
                    } else if let a = rulerPointA {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: "ruler")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                            Text("A \(pricePrecision.format(a.price)) · Tap point B")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                        }
                    } else {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: "ruler")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                            Text("Ruler · Tap A then B (or 2-finger tap)")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
                .liquidGlassControl(.regular, in: Capsule(), interactive: false, tint: tone)

                Button {
                    if rulerPointA != nil || rulerPointB != nil {
                        rulerPointA = nil
                        rulerPointB = nil
                    } else {
                        isRulerModeActive = false
                    }
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                } label: {
                    Image(systemName: (rulerPointA != nil || rulerPointB != nil) ? "arrow.counterclockwise" : "xmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: DesignTokens.Spacing.controlVisualHeight, height: DesignTokens.Spacing.controlVisualHeight)
                        .liquidGlassControl(.regular, in: Circle(), interactive: true, tint: tone)
                        .minimumHitTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel((rulerPointA != nil || rulerPointB != nil) ? "Clear ruler points" : "Close ruler")
            }
            .frame(maxWidth: max(160, frame.plotWidth - DesignTokens.Spacing.md), alignment: .leading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .padding(.top, DesignTokens.Spacing.xs)
            .padding(.leading, DesignTokens.Spacing.xs)
        }
    }

    @ViewBuilder
    private func barCloseCountdownOverlay(frame: ChartFrameMetrics) -> some View {
        if !isReplayMode && !frame.bars.isEmpty {
            ChartBarCloseCountdownPill(
                symbol: overlayModel.symbol,
                marketClass: overlayModel.marketClass,
                timeframe: timeframe,
                formingCloseEpochSeconds: formingCandle?.closeTimeEpochSeconds
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            .padding(.leading, DesignTokens.Spacing.xs)
            .padding(.bottom, frame.xAxisHeight + DesignTokens.Spacing.xs)
        }
    }

    @ViewBuilder
    private func bottomTrailingControlsOverlay(frame: ChartFrameMetrics) -> some View {
        let entryBarIndex: Int? = overlayModel.entryTimestamp.flatMap {
            resolveBarIndex(forEpoch: $0, in: frame.bars)
        }
        let showReturnToSetup = (entryBarIndex != nil && !frame.visibleRange.contains(entryBarIndex!))
        let showLatestOrAutoFit = (!frame.viewport.isAnchoredAtLatest || !isAutoFitY)

        if showReturnToSetup || showLatestOrAutoFit {
            HStack(spacing: DesignTokens.Spacing.xs) {
                if showReturnToSetup, let targetIdx = entryBarIndex {
                    Button {
                        if let onReturnToSetup {
                            onReturnToSetup()
                        }
                        jumpToBarIndex(targetIdx, totalBars: frame.total, focusPriceRange: nil)
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: "bookmark.fill")
                                .font(.caption2.weight(.bold))
                            Text("Return to Setup")
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
                        .liquidGlassControl(.regular, in: Capsule(), interactive: true, tint: theme.accent)
                        .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Return to setup candle")
                }

                if showLatestOrAutoFit {
                    let buttonLabel = frame.viewport.isAnchoredAtLatest ? "Auto-Fit" : "Latest"
                    Button {
                        snapToLatestAndAutoFit(totalBars: frame.total)
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Text(buttonLabel)
                                .font(.caption2.weight(.bold))
                            Image(systemName: frame.viewport.isAnchoredAtLatest ? "arrow.up.and.down.text.horizontal" : "arrow.right.to.line")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(theme.textPrimary)
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .frame(minHeight: DesignTokens.Spacing.controlVisualHeight)
                        .liquidGlassControl(.regular, in: Capsule(), interactive: true, tint: theme.accent)
                        .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(frame.viewport.isAnchoredAtLatest ? "Restore vertical auto-fit" : "Jump to latest candle and auto-fit")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, frame.axisWidth + DesignTokens.Spacing.xs)
            .padding(.bottom, frame.xAxisHeight + DesignTokens.Spacing.xxs)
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
        if showKillzoneBands && timeframe != .d1 {
            drawKillzoneBands(context: &context, frame: frame)
        }
        if showRiskRewardZones {
            drawRiskRewardZones(context: &context, frame: frame)
        }
        let causalBadges = drawZonesAndStrategyColumns(context: &context, frame: frame)
        drawCandlesAndVolume(context: &context, frame: frame, causalBadges: causalBadges)
        drawMovingAveragesAndStrategyLines(context: &context, frame: frame)
        drawLevelLinesAndPills(context: &context, frame: frame, levelLines: levelLines, placementByID: placementByID)
        drawStrategyAnchorAndMarkers(context: &context, frame: frame)
        drawRulerOverlay(context: &context, frame: frame)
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
                    color: theme.chart.trap.color,
                    ink: theme.onStatusFill,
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
                    color: theme.chart.tp1.color.opacity(0.88),
                    ink: theme.onStatusFill,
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
                    color: theme.chart.stopLoss.color.opacity(0.88),
                    ink: theme.onStatusFill,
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
                    color: theme.warning,
                    ink: theme.onStatusFill,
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
                color: theme.chart.entry.color,
                ink: theme.onAccent,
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
                color: theme.chart.stopLoss.color,
                ink: theme.onStatusFill,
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
                color: theme.chart.tp1.color,
                ink: theme.onStatusFill,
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
                color: theme.chart.tp2.color,
                ink: theme.onStatusFill,
                dash: [3, 3],
                priority: 85,
                lineWidth: 1.15
            ))
        }
        if let lp = overlayModel.livePrice, lp >= frame.lowBound && lp <= frame.highBound {
            let liveColor = lp >= refClose ? theme.chart.bullCandle.color : theme.chart.bearCandle.color
            lines.append(LevelLineDescriptor(
                id: "live",
                price: lp,
                label: "LIVE",
                color: liveColor,
                ink: theme.onStatusFill,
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
        let gridColor = theme.chart.grid.color
        let axisTextColor = theme.chart.axisText.color
        let borderColor = theme.chart.border.color

        for frac in [0.12, 0.36, 0.62, 0.86] {
            let y = frame.pricePlotHeight * CGFloat(frac)
            var grid = Path()
            grid.move(to: CGPoint(x: 0, y: y))
            grid.addLine(to: CGPoint(x: frame.plotWidth, y: y))
            context.stroke(grid, with: .color(gridColor), lineWidth: 0.5)

            if !RightAxisPillLayout.collidesWithAnyPill(gridY: Double(y), placements: pillPlacements) {
                let tickPrice = frame.highBound - Double(frac) * frame.totalRange
                let tickText = Text(pricePrecision.format(tickPrice))
                    .font(.system(size: 9, weight: .medium).monospacedDigit())
                    .foregroundStyle(axisTextColor)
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
        let axisTimeStyle = resolveAxisTimeStyle()
        for tick in xTicks where tick.barIndex >= 0 && tick.barIndex < frame.total {
            let cx = CGFloat(tick.x)
            var vGrid = Path()
            vGrid.move(to: CGPoint(x: cx, y: 0))
            vGrid.addLine(to: CGPoint(x: cx, y: frame.totalPlotHeight))
            context.stroke(vGrid, with: .color(gridColor.opacity(0.55)), lineWidth: 0.5)

            let date = Date(timeIntervalSince1970: frame.bars[tick.barIndex].openTimeEpochSeconds)
            let label = axisTimeStyle.format(date)
            let xText = Text(label)
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(axisTextColor)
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
        context.stroke(borders, with: .color(borderColor), lineWidth: 0.75)

        if frame.showVolumePane {
            let volLabel = Text("VOL · MA 5/10")
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(axisTextColor)
            context.draw(volLabel, at: CGPoint(x: 6, y: frame.volumeTop + 8), anchor: .leading)
        }
    }

    private func killzoneVisual(for session: KillzoneSession) -> (label: String, color: Color)? {
        switch session {
        case .london: return ("LDN", theme.accent)
        case .newYork: return ("NY", theme.neutralAccent)
        case .londonClose: return ("LC", theme.warning)
        case .asian: return ("ASIA", theme.textTertiary)
        case .nyOpen: return ("OPEN", theme.accent)
        case .usLunch: return ("LUNCH", theme.textTertiary)
        case .usRTH: return ("RTH", theme.neutralAccent)
        case .cryptoFunding: return ("FUND", theme.warning)
        case .offSession: return nil
        }
    }

    private func drawKillzoneBands(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        let visible = frame.prepared.visibleBars
        guard !visible.isEmpty else { return }
        let assetDesc = WatchlistDefaults.descriptor(for: overlayModel.symbol)
        let bandAlpha: Double = theme.increaseContrast ? 0.08 : 0.045
        let halfStep = frame.stepX * 0.5

        var runSession: KillzoneSession? = nil
        var runStartGlobal: Int = 0
        var runEndGlobal: Int = 0

        func flushBand() {
            guard let session = runSession, let visual = killzoneVisual(for: session) else { return }
            let xStart = max(0.0, min(frame.plotWidth, frame.xForBar(runStartGlobal) - halfStep))
            let xEnd = max(0.0, min(frame.plotWidth, frame.xForBar(runEndGlobal) + halfStep))
            let width = xEnd - xStart
            guard width >= 1.5 else { return }

            let bandRect = CGRect(x: xStart, y: 0, width: width, height: frame.pricePlotHeight)
            context.fill(Path(bandRect), with: .color(visual.color.opacity(bandAlpha)))

            if width >= 26.0 {
                let microText = Text(visual.label)
                    .font(.system(size: 7.5, weight: .semibold))
                    .foregroundStyle(visual.color.opacity(theme.increaseContrast ? 0.85 : 0.65))
                context.draw(microText, at: CGPoint(x: xStart + width * 0.5, y: 8.0), anchor: .center)
            }
        }

        for (localIdx, bar) in visible.enumerated() {
            let globalIdx = frame.prepared.startIndex + localIdx
            let kz: KillzoneSession
            if let assetDesc {
                kz = SessionCalendar.killzone(for: assetDesc, candle: bar)
            } else {
                kz = SessionCalendar.killzone(for: overlayModel.marketClass, candle: bar)
            }
            if kz == .offSession {
                flushBand()
                runSession = nil
            } else if runSession == kz {
                runEndGlobal = globalIdx
            } else {
                flushBand()
                runSession = kz
                runStartGlobal = globalIdx
                runEndGlobal = globalIdx
            }
        }
        flushBand()
    }

    private func drawRiskRewardZones(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        guard let entry = overlayModel.entryPrice, entry.isFinite, entry > 0 else { return }
        let spotlightDim: Double = (focusedStrategyEvidence != nil) ? 0.45 : 1.0

        let zoneMinX: CGFloat = {
            if let entryTS = overlayModel.entryTimestamp,
               let entryIdx = resolveBarIndex(forEpoch: entryTS, in: frame.bars) {
                let rawX = frame.xForBar(entryIdx) - frame.stepX * 0.5
                return max(0.0, min(frame.plotWidth, rawX))
            }
            return 0.0
        }()
        let zoneWidth = frame.plotWidth - zoneMinX
        guard zoneWidth > 2.0 else { return }

        func drawShadedBand(
            from priceA: Double,
            to priceB: Double,
            color: Color,
            standardAlpha: Double,
            highContrastAlpha: Double
        ) {
            guard priceA.isFinite, priceB.isFinite, priceA > 0, priceB > 0 else { return }
            let loP = min(priceA, priceB)
            let hiP = max(priceA, priceB)
            guard hiP >= frame.lowBound && loP <= frame.highBound else { return }

            let yTop = max(0.0, min(frame.pricePlotHeight, frame.yFor(hiP)))
            let yBot = max(0.0, min(frame.pricePlotHeight, frame.yFor(loP)))
            let h = abs(yBot - yTop)
            guard h >= 1.0 else { return }

            let rect = CGRect(x: zoneMinX, y: min(yTop, yBot), width: zoneWidth, height: h)
            let alpha = (theme.increaseContrast ? highContrastAlpha : standardAlpha) * spotlightDim
            let path = Path(rect)
            context.fill(path, with: .color(color.opacity(alpha)))
            if theme.increaseContrast {
                context.stroke(path, with: .color(color.opacity(0.42 * spotlightDim)), lineWidth: 0.75)
            }
        }

        if let sl = overlayModel.stopLoss {
            drawShadedBand(
                from: entry,
                to: sl,
                color: theme.chart.stopLoss.color,
                standardAlpha: 0.09,
                highContrastAlpha: 0.14
            )
        }
        if let tp1 = overlayModel.takeProfit1 {
            drawShadedBand(
                from: entry,
                to: tp1,
                color: theme.chart.tp1.color,
                standardAlpha: 0.09,
                highContrastAlpha: 0.14
            )
            if overlayModel.isTP2Enabled, let tp2 = overlayModel.takeProfit2 {
                drawShadedBand(
                    from: tp1,
                    to: tp2,
                    color: theme.chart.tp2.color,
                    standardAlpha: 0.05,
                    highContrastAlpha: 0.08
                )
            }
        }
    }

    private func drawZonesAndStrategyColumns(
        context: inout GraphicsContext,
        frame: ChartFrameMetrics
    ) -> [Int: (badge: Int, color: Color)] {
        let isSpotlightActive = (focusedStrategyEvidence != nil)
        let baseZoneOpacityScale = isSpotlightActive ? 0.35 : 1.0
        let fvgAndOBZones = overlayModel.zones.filter { $0.kind != .liquidityLevel }
        for zone in fvgAndOBZones.prefix(3) {
            guard zone.top >= frame.lowBound && zone.bottom <= frame.highBound else { continue }
            let xStart: CGFloat = {
                if let epoch = zone.startEpochSeconds,
                   let idx = resolveBarIndex(forEpoch: epoch, in: frame.bars) {
                    return max(0, min(frame.plotWidth, frame.xForBar(idx) - frame.stepX * 0.5))
                }
                return 0
            }()
            let w = frame.plotWidth - xStart
            guard w > 2 else { continue }
            let yTop = max(0, min(frame.pricePlotHeight, frame.yFor(zone.top)))
            let yBot = max(0, min(frame.pricePlotHeight, frame.yFor(zone.bottom)))
            let rect = CGRect(x: xStart, y: min(yTop, yBot), width: w, height: max(2, abs(yBot - yTop)))
            let fillColor: Color = (zone.direction == .long ? theme.chart.bullCandle.color : theme.chart.bearCandle.color)
                .opacity((zone.kind == .orderBlock ? 0.14 : 0.08) * baseZoneOpacityScale)
            context.fill(Path(rect), with: .color(fillColor))
        }

        // Causal Liquidity Pool levels (PDH/PDL, Asia/London H/L, EQH/EQL)
        for pool in overlayModel.liquidityPoolZones.prefix(4) {
            let midPrice = (pool.top + pool.bottom) * 0.5
            guard midPrice >= frame.lowBound && midPrice <= frame.highBound else { continue }
            let xStart: CGFloat = {
                if let epoch = pool.startEpochSeconds,
                   let idx = resolveBarIndex(forEpoch: epoch, in: frame.bars) {
                    return max(0, min(frame.plotWidth, frame.xForBar(idx)))
                }
                return 0
            }()
            guard frame.plotWidth - xStart > 12 else { continue }
            let y = max(4, min(frame.pricePlotHeight - 4, frame.yFor(midPrice)))
            let poolColor = (pool.direction == .long ? theme.chart.bullCandle.color : theme.chart.bearCandle.color)
                .opacity(0.68 * baseZoneOpacityScale)
            var line = Path()
            line.move(to: CGPoint(x: xStart, y: y))
            line.addLine(to: CGPoint(x: frame.plotWidth, y: y))
            context.stroke(
                line,
                with: .color(poolColor),
                style: StrokeStyle(lineWidth: 0.9, dash: [3, 3])
            )
            let tag = Text(pool.label)
                .font(.system(size: 7.5, weight: .semibold))
                .foregroundStyle(poolColor)
            context.draw(tag, at: CGPoint(x: min(frame.plotWidth - 28, xStart + 4), y: max(8, y - 6)), anchor: .leading)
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

            let color = bar.isBullish ? theme.chart.bullCandle.color : theme.chart.bearCandle.color
            let isCausalBar = (causalBadges[globalIdx] != nil)
            let isForming = !bar.isClosed
            let candleAlpha: Double = (isSpotlightActive && !isCausalBar) ? 0.52 : 1.0

            let hiY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.high)))
            let loY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.low)))
            var wick = Path()
            wick.move(to: CGPoint(x: cx, y: hiY))
            wick.addLine(to: CGPoint(x: cx, y: loY))
            if isForming {
                context.stroke(
                    wick,
                    with: .color(color.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.0, dash: [2, 1.5])
                )
            } else {
                context.stroke(wick, with: .color(color.opacity(candleAlpha * 0.95)), lineWidth: isCausalBar ? 1.5 : 1.0)
            }

            let oY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.open)))
            let cY = max(0, min(frame.pricePlotHeight, frame.yFor(bar.close)))
            let bodyRect = CGRect(
                x: cx - bodyWidth * 0.5,
                y: min(oY, cY),
                width: bodyWidth,
                height: max(1.8, abs(cY - oY))
            )

            if isForming {
                // Distinct display-only forming candle: translucent fill + crisp dashed border + live close dot
                context.fill(Path(bodyRect), with: .color(color.opacity(0.32)))
                context.stroke(
                    Path(bodyRect),
                    with: .color(color.opacity(0.95)),
                    style: StrokeStyle(lineWidth: 1.15, dash: [2.5, 2.0])
                )
                let dotRect = CGRect(x: cx - 2.2, y: cY - 2.2, width: 4.4, height: 4.4)
                context.fill(Path(ellipseIn: dotRect), with: .color(color))
            } else {
                context.fill(Path(bodyRect), with: .color(color.opacity(candleAlpha)))
            }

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
                let badgeInk = (focusedStrategyEvidence?.chip.direction == .neutral) ? theme.onAccent : theme.onStatusFill
                let numText = Text("\(badgeInfo.badge)")
                    .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(badgeInk)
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
                    context.stroke(Path(vRect), with: .color(theme.accent), lineWidth: 1.2)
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
            drawPriceCurve(frame.prepared.ma20, color: theme.chart.ema20.color)
            drawPriceCurve(frame.prepared.ma50, color: theme.chart.ema50.color)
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
            drawVolCurve(frame.prepared.volMA5, color: theme.chart.ema20.color)
            drawVolCurve(frame.prepared.volMA10, color: theme.chart.ema50.color)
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
            let pillPath = Path(roundedRect: tagRect, cornerRadius: 3.5)
            context.fill(pillPath, with: .color(descriptor.color))

            // Clip right-axis pill text strictly inside tagRect so long 6-digit / 8-dp prices never bleed outside pill bounds
            let tagText = Text("\(descriptor.label) \(pricePrecision.format(descriptor.price))")
                .font(.system(size: 7.5, weight: .bold).monospacedDigit())
                .foregroundStyle(descriptor.ink)
            let innerClip = tagRect.insetBy(dx: 2.0, dy: 0.0)
            context.drawLayer { layer in
                layer.clip(to: Path(roundedRect: innerClip, cornerRadius: 2.5))
                layer.draw(tagText, at: CGPoint(x: tagRect.midX, y: tagRect.midY), anchor: .center)
            }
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
            let badgeInk = (ev.indicatorAnchor.direction == .neutral) ? theme.onAccent : theme.onStatusFill
            let badgeText = Text(ev.indicatorAnchor.label)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(badgeInk)
            context.draw(badgeText, at: CGPoint(x: aGeo.badgeRect.midX, y: aGeo.badgeRect.midY), anchor: .center)
        }

        // Stack replay markers per (barIndex, position) so same-bar fill-bar SL exits never overlap,
        // resolve semantic colors dynamically from DesignTheme (WCAG AA + Light + Okabe-Ito),
        // and horizontally clamp capsule pills so edge bars never clip off-screen.
        var slotCountByKey: [String: Int] = [:]
        let pillH: CGFloat = 16.0
        let stackStep: CGFloat = pillH + 3.0

        for marker in replayMarkers {
            guard let idx = frame.bars.firstIndex(where: { abs($0.openTimeEpochSeconds - marker.timeEpochSeconds) < 1.0 }),
                  frame.visibleRange.contains(idx)
            else { continue }

            let bar = frame.bars[idx]
            let cx = frame.xForBar(idx)
            let fillColor = marker.kind.color(in: theme)
            let inkColor = marker.kind.inkColor(in: theme)
            let pointerColor = marker.kind.pointerColor(in: theme)
            let isAbove = (marker.position == .aboveBar)

            let slotKey = "\(idx)|\(marker.position.rawValue)"
            let slot = slotCountByKey[slotKey, default: 0]
            slotCountByKey[slotKey] = slot + 1

            let anchorY = isAbove
                ? max(12.0, frame.yFor(bar.high) - 8.0)
                : min(frame.pricePlotHeight - 12.0, frame.yFor(bar.low) + 8.0)

            if slot == 0 {
                var pin = Path()
                if isAbove {
                    pin.move(to: CGPoint(x: cx, y: anchorY + 4))
                    pin.addLine(to: CGPoint(x: cx - 4, y: anchorY - 3))
                    pin.addLine(to: CGPoint(x: cx + 4, y: anchorY - 3))
                    pin.closeSubpath()
                } else {
                    pin.move(to: CGPoint(x: cx, y: anchorY - 4))
                    pin.addLine(to: CGPoint(x: cx - 4, y: anchorY + 3))
                    pin.addLine(to: CGPoint(x: cx + 4, y: anchorY + 3))
                    pin.closeSubpath()
                }
                context.fill(pin, with: .color(pointerColor))
            }

            let markerText = Text(marker.text)
                .font(.system(size: 8.5, weight: .bold).monospacedDigit())
                .foregroundStyle(inkColor)
            let resolved = context.resolve(markerText)
            let textSize = resolved.measure(in: CGSize(width: max(40.0, frame.plotWidth - 16.0), height: pillH))
            let pillW = min(max(44.0, textSize.width + 12.0), max(44.0, frame.plotWidth - 8.0))
            let halfW = pillW * 0.5
            let clampedCenterX = min(frame.plotWidth - halfW - 4.0, max(halfW + 4.0, cx))

            let baseCenterY = isAbove
                ? (anchorY - 12.0 - CGFloat(slot) * stackStep)
                : (anchorY + 12.0 + CGFloat(slot) * stackStep)
            let clampedCenterY = min(frame.pricePlotHeight - pillH * 0.5 - 2.0, max(pillH * 0.5 + 2.0, baseCenterY))

            let pillRect = CGRect(
                x: clampedCenterX - halfW,
                y: clampedCenterY - pillH * 0.5,
                width: pillW,
                height: pillH
            )
            let pillPath = Path(roundedRect: pillRect, cornerRadius: pillH * 0.5)
            context.fill(pillPath, with: .color(fillColor))
            if marker.kind.needsSubtleBorder {
                context.stroke(pillPath, with: .color(theme.hairline), lineWidth: 0.75)
            }
            context.drawLayer { layer in
                layer.clip(to: pillPath)
                layer.draw(resolved, at: CGPoint(x: pillRect.midX, y: pillRect.midY), anchor: .center)
            }
        }
    }

    private func drawRulerOverlay(context: inout GraphicsContext, frame: ChartFrameMetrics) {
        guard isRulerModeActive, let ptA = rulerPointA else { return }
        let xA = max(0.0, min(frame.plotWidth, frame.xForBar(ptA.barIndex)))
        let yA = max(0.0, min(frame.pricePlotHeight, frame.yFor(ptA.price)))

        if let ptB = rulerPointB {
            let xB = max(0.0, min(frame.plotWidth, frame.xForBar(ptB.barIndex)))
            let yB = max(0.0, min(frame.pricePlotHeight, frame.yFor(ptB.price)))
            let isUp = ptB.price >= ptA.price
            let tone = isUp ? theme.positive : theme.negative

            let rect = CGRect(
                x: min(xA, xB),
                y: min(yA, yB),
                width: max(2.0, abs(xB - xA)),
                height: max(2.0, abs(yB - yA))
            )
            context.fill(Path(rect), with: .color(tone.opacity(theme.increaseContrast ? 0.18 : 0.12)))
            context.stroke(Path(rect), with: .color(tone.opacity(0.85)), lineWidth: 1.15)

            var diagonal = Path()
            diagonal.move(to: CGPoint(x: xA, y: yA))
            diagonal.addLine(to: CGPoint(x: xB, y: yB))
            context.stroke(
                diagonal,
                with: .color(tone.opacity(0.95)),
                style: StrokeStyle(lineWidth: 1.25, dash: [4, 3])
            )

            for pt in [CGPoint(x: xA, y: yA), CGPoint(x: xB, y: yB)] {
                let dot = CGRect(x: pt.x - 4.0, y: pt.y - 4.0, width: 8.0, height: 8.0)
                context.fill(Path(ellipseIn: dot), with: .color(tone))
                context.stroke(Path(ellipseIn: dot), with: .color(theme.surface), lineWidth: 1.0)
            }
        } else {
            var vGuide = Path()
            vGuide.move(to: CGPoint(x: xA, y: 0))
            vGuide.addLine(to: CGPoint(x: xA, y: frame.pricePlotHeight))
            context.stroke(
                vGuide,
                with: .color(theme.accent.opacity(0.55)),
                style: StrokeStyle(lineWidth: 0.9, dash: [3, 3])
            )

            var hGuide = Path()
            hGuide.move(to: CGPoint(x: 0, y: yA))
            hGuide.addLine(to: CGPoint(x: frame.plotWidth, y: yA))
            context.stroke(
                hGuide,
                with: .color(theme.accent.opacity(0.55)),
                style: StrokeStyle(lineWidth: 0.9, dash: [3, 3])
            )

            let dot = CGRect(x: xA - 4.5, y: yA - 4.5, width: 9.0, height: 9.0)
            context.fill(Path(ellipseIn: dot), with: .color(theme.accent))
            context.stroke(Path(ellipseIn: dot), with: .color(theme.surface), lineWidth: 1.2)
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
        context.stroke(vLine, with: .color(theme.textSecondary.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

        var hLine = Path()
        hLine.move(to: CGPoint(x: 0, y: cy))
        hLine.addLine(to: CGPoint(x: frame.plotWidth, y: cy))
        context.stroke(hLine, with: .color(theme.textSecondary.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
    }

    // MARK: - Viewport & Ruler Actions

    private func makeRulerPoint(at location: CGPoint, frame: ChartFrameMetrics) -> ChartRulerPoint? {
        guard !frame.bars.isEmpty, frame.plotWidth > 1, frame.pricePlotHeight > 1 else { return nil }
        let clampedX = max(0.0, min(frame.plotWidth, location.x))
        let clampedY = max(0.0, min(frame.pricePlotHeight, location.y))
        guard let idx = frame.viewport.barIndex(
            atX: Double(clampedX),
            plotWidth: Double(frame.plotWidth),
            totalBars: frame.total
        ) else { return nil }
        let norm = 1.0 - Double(clampedY / frame.pricePlotHeight)
        let price = frame.lowBound + norm * frame.totalRange
        guard price.isFinite, price > 0 else { return nil }
        return ChartRulerPoint(
            barIndex: idx,
            epochSeconds: frame.bars[idx].openTimeEpochSeconds,
            price: price
        )
    }

    private func applyViewportJump(_ request: ChartViewportJumpRequest, bars: [Candle]) {
        guard !bars.isEmpty else { return }
        guard let targetIdx = resolveBarIndex(forEpoch: request.targetEpochSeconds, in: bars) else { return }
        handledJumpRequestID = request.id
        jumpToBarIndex(targetIdx, totalBars: bars.count, focusPriceRange: request.focusPriceRange)
    }

    private func jumpToBarIndex(
        _ targetIdx: Int,
        totalBars: Int,
        focusPriceRange: ClosedRange<Double>?
    ) {
        guard totalBars > 0 else { return }
        inertia.stop()
        let vis = viewport.visibleBars
        let maxRight = NativeChartHorizontalViewport.latestRightEdge(totalBars: totalBars, visibleBars: vis)
        let minRight = NativeChartHorizontalViewport.minRightEdge(totalBars: totalBars, visibleBars: vis)
        let proposedRight = Double(targetIdx) + 0.5 + vis * 0.5
        let clampedRight = min(maxRight, max(minRight, proposedRight))
        let anchored = (maxRight - clampedRight) <= 0.35
        viewport = NativeChartHorizontalViewport(
            visibleBars: vis,
            rightEdgeIndex: anchored ? maxRight : clampedRight,
            isAnchoredAtLatest: anchored
        )
        if let range = focusPriceRange,
           range.lowerBound.isFinite,
           range.upperBound.isFinite,
           range.lowerBound > 0,
           range.upperBound > range.lowerBound {
            let span = range.upperBound - range.lowerBound
            let pad = max(span * 0.14, range.lowerBound * 0.001)
            let floorLow = max(Double.leastNormalMagnitude, range.lowerBound * 0.005)
            isAutoFitY = false
            manualLowBound = max(floorLow, range.lowerBound - pad)
            manualHighBound = range.upperBound + pad
        } else {
            isAutoFitY = true
            manualLowBound = nil
            manualHighBound = nil
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    private func resetViewport(bars: [Candle]) {
        let totalBars = bars.count
        inertia.stop()
        viewport = NativeChartHorizontalViewport.initial(totalBars: totalBars)
        hasInitializedViewport = totalBars > 0
        previousFirstBarEpoch = bars.first?.openTimeEpochSeconds
        previousBarCount = totalBars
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
        rulerPointA = nil
        rulerPointB = nil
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

    /// Computes how many older bars were prepended at index `0` relative to `previousFirstBarEpoch`,
    /// independent of whether the horizontal viewport is anchored at the latest bar or panned left.
    /// Returns `0` for appends, rolling evictions, or disjoint history swaps where `previousFirstBarEpoch` is absent.
    nonisolated static func prependedBarCount(
        in bars: [Candle],
        previousFirstBarEpoch: TimeInterval?
    ) -> Int {
        guard let oldFirst = previousFirstBarEpoch,
              let curFirst = bars.first?.openTimeEpochSeconds,
              curFirst < oldFirst - 0.5
        else {
            return 0
        }
        let prepended = bars.prefix(while: { $0.openTimeEpochSeconds < oldFirst - 0.5 }).count
        guard prepended > 0,
              prepended < bars.count,
              abs(bars[prepended].openTimeEpochSeconds - oldFirst) <= 0.5
        else {
            return 0
        }
        return prepended
    }

    /// Shifts a 2-point ruler anchor by `+prependedBars` clamped to `[0, newTotalBars - 1]`
    /// while preserving its exact original timestamp and price.
    nonisolated static func shiftedRulerPoint(
        _ point: ChartRulerPoint,
        prependedBars: Int,
        newTotalBars: Int
    ) -> ChartRulerPoint {
        ChartRulerPoint(
            barIndex: min(max(newTotalBars - 1, 0), point.barIndex + prependedBars),
            epochSeconds: point.epochSeconds,
            price: point.price
        )
    }
}

// MARK: - Isolated Battery-Safe Bar-Close Countdown Leaf (Zero TimelineView When Closed)

private struct ChartBarCloseCountdownPill: View {
    let symbol: String
    let marketClass: MarketClass
    let timeframe: Timeframe
    let formingCloseEpochSeconds: TimeInterval?

    @Environment(\.designTheme) private var theme

    private func sessionIsOpen(at epochSeconds: TimeInterval) -> Bool {
        if let asset = WatchlistDefaults.descriptor(for: symbol) {
            return SessionCalendar.sessionStatus(asset: asset, at: epochSeconds).isOpen
        }
        return SessionCalendar.sessionStatus(marketClass: marketClass, at: epochSeconds).isOpen
    }

    var body: some View {
        let initialNow = Date().timeIntervalSince1970
        if sessionIsOpen(at: initialNow) {
            TimelineView(.periodic(from: .now, by: 15)) { context in
                pillBody(nowEpoch: context.date.timeIntervalSince1970)
            }
        } else {
            staticClosedPill
        }
    }

    @ViewBuilder
    private func pillBody(nowEpoch: TimeInterval) -> some View {
        if !sessionIsOpen(at: nowEpoch) {
            staticClosedPill
        } else {
            let remaining = remainingBarCloseSeconds(nowEpoch: nowEpoch)
            let label = formatBarCountdown(remaining)
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: "clock")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .accessibilityHidden(true)
                Text("Bar \(label)")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Current \(timeframe.displayLabel) bar closes in \(label)")
        }
    }

    private var staticClosedPill: some View {
        HStack(spacing: DesignTokens.Spacing.xxs) {
            Image(systemName: "moon.zzz.fill")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
            Text("Closed")
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .liquidGlassControl(.regular, in: Capsule(), interactive: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Market closed")
    }

    private func remainingBarCloseSeconds(nowEpoch: TimeInterval) -> TimeInterval {
        let tfSec = max(60.0, timeframe.seconds)
        if let closeEpoch = formingCloseEpochSeconds, closeEpoch.isFinite, closeEpoch > nowEpoch {
            return min(tfSec, closeEpoch - nowEpoch)
        }
        let elapsed = nowEpoch.truncatingRemainder(dividingBy: tfSec)
        let rem = tfSec - (elapsed >= 0 ? elapsed : (elapsed + tfSec))
        return max(0.0, min(tfSec, rem))
    }

    private func formatBarCountdown(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "<1m" }
        let total = max(0, Int(seconds.rounded(.down)))
        if total < 60 { return "<1m" }
        let hours = total / 3_600
        let mins = (total % 3_600) / 60
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(mins)m"
    }
}

