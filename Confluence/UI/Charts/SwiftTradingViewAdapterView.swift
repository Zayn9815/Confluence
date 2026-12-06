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

        let initialCount = candles.count + (formingCandle != nil ? 1 : 0)
        _viewport = State(initialValue: NativeChartHorizontalViewport.initial(totalBars: initialCount))
        _hasInitializedViewport = State(initialValue: initialCount > 0)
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
        var bars = candles.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        if let forming = formingCandle {
            if let last = bars.last, abs(last.openTimeEpochSeconds - forming.openTimeEpochSeconds) < 1.0 {
                bars[bars.count - 1] = forming
            } else if (bars.last?.openTimeEpochSeconds ?? -1) < forming.openTimeEpochSeconds {
                bars.append(forming)
            }
        }
        return bars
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
            // Clamp gracefully if signal candle sits just outside current timeframe's loaded range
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

        // Generous >= 44x44pt tap hit box spanning arrow + badge so tapping the drawn indicator works reliably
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

    public var body: some View {
        let bars = allBars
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

        GeometryReader { geo in
            let axisWidth = CGFloat(min(max(pricePrecision.minimumPriceScaleWidth + 6.0, 74.0), 98.0))
            let xAxisHeight: CGFloat = 22.0
            let plotWidth = max(40.0, geo.size.width - axisWidth)
            let totalPlotHeight = max(80.0, geo.size.height - xAxisHeight)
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

            ZStack(alignment: .topLeading) {
                // Layer 1: High-FPS SwiftUI Canvas
                Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                    let visibleSlice = prepared.visibleBars
                    guard !visibleSlice.isEmpty else { return }

                    let totalRange = max(highBound - lowBound, 1e-12)
                    let stepX = plotWidth / CGFloat(max(activeViewport.visibleBars, 1.0))

                    func xForBar(_ globalIdx: Int) -> CGFloat {
                        CGFloat(activeViewport.xPosition(forLogicalIndex: Double(globalIdx) + 0.5, plotWidth: Double(plotWidth)))
                    }
                    func yFor(_ price: Double) -> CGFloat {
                        let norm = (price - lowBound) / totalRange
                        return pricePlotHeight * (1.0 - CGFloat(norm))
                    }

                    // Build prioritized level lines and resolve right-axis pills up front so grid labels never collide
                    let refClose = visibleSlice.last?.close ?? ((lowBound + highBound) * 0.5)
                    var levelLines: [LevelLineDescriptor] = []

                    for trap in overlayModel.traps where trap.isActionable {
                        if trap.price >= lowBound && trap.price <= highBound {
                            levelLines.append(LevelLineDescriptor(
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
                        if of.bidWallConfirmed, let bp = of.bidWallPrice, bp >= lowBound && bp <= highBound {
                            levelLines.append(LevelLineDescriptor(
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
                        if of.askWallConfirmed, let ap = of.askWallPrice, ap >= lowBound && ap <= highBound {
                            levelLines.append(LevelLineDescriptor(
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
                       invPrice.isFinite, invPrice >= lowBound, invPrice <= highBound {
                        let isDuplicateOfSL = overlayModel.stopLoss.map { abs($0 - invPrice) <= max(invPrice * 0.0002, 1e-8) } ?? false
                        if !isDuplicateOfSL {
                            levelLines.append(LevelLineDescriptor(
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
                    if let ep = overlayModel.entryPrice, ep >= lowBound && ep <= highBound {
                        levelLines.append(LevelLineDescriptor(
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
                    if let sl = overlayModel.stopLoss, sl >= lowBound && sl <= highBound {
                        levelLines.append(LevelLineDescriptor(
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
                    if let t1 = overlayModel.takeProfit1, t1 >= lowBound && t1 <= highBound {
                        levelLines.append(LevelLineDescriptor(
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
                    if overlayModel.isTP2Enabled, let t2 = overlayModel.takeProfit2, t2 >= lowBound && t2 <= highBound {
                        levelLines.append(LevelLineDescriptor(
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
                    if let lp = overlayModel.livePrice, lp >= lowBound && lp <= highBound {
                        let liveColor = lp >= refClose ? palette.chart.bullCandle.color : palette.chart.bearCandle.color
                        levelLines.append(LevelLineDescriptor(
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

                    let pillInputs = levelLines.map {
                        RightAxisPillInput(id: $0.id, targetY: Double(yFor($0.price)), priority: $0.priority)
                    }
                    let pillPlacements = RightAxisPillLayout.resolve(
                        items: pillInputs,
                        plotHeight: Double(pricePlotHeight),
                        pillHeight: 15.0,
                        minGap: 2.0
                    )
                    let placementByID = Dictionary(uniqueKeysWithValues: pillPlacements.map { ($0.id, $0) })

                    // 1. Horizontal grid + collision-checked right-axis price ticks
                    for frac in [0.12, 0.36, 0.62, 0.86] {
                        let y = pricePlotHeight * CGFloat(frac)
                        var grid = Path()
                        grid.move(to: CGPoint(x: 0, y: y))
                        grid.addLine(to: CGPoint(x: plotWidth, y: y))
                        context.stroke(grid, with: .color(palette.border.opacity(0.42)), lineWidth: 0.5)

                        if !RightAxisPillLayout.collidesWithAnyPill(gridY: Double(y), placements: pillPlacements) {
                            let tickPrice = highBound - Double(frac) * totalRange
                            let tickText = Text(pricePrecision.format(tickPrice))
                                .font(.system(size: 9, weight: .medium).monospacedDigit())
                                .foregroundStyle(palette.tertiaryInk)
                            context.draw(tickText, at: CGPoint(x: plotWidth + 6, y: y), anchor: .leading)
                        }
                    }

                    // 2. Collision-free X-axis timestamps & vertical grid lines
                    let estLabelWidth: Double = (timeframe == .d1) ? 56.0 : (use24HourTime ? 76.0 : 92.0)
                    let xTicks = XAxisTickLayout.resolve(
                        viewport: activeViewport,
                        totalBars: total,
                        plotWidth: Double(plotWidth),
                        estimatedLabelWidth: estLabelWidth,
                        minGap: 10.0
                    )
                    for tick in xTicks where tick.barIndex >= 0 && tick.barIndex < total {
                        let cx = CGFloat(tick.x)
                        var vGrid = Path()
                        vGrid.move(to: CGPoint(x: cx, y: 0))
                        vGrid.addLine(to: CGPoint(x: cx, y: totalPlotHeight))
                        context.stroke(vGrid, with: .color(palette.border.opacity(0.22)), lineWidth: 0.5)

                        let label = formatAxisTime(bars[tick.barIndex].openTimeEpochSeconds)
                        let xText = Text(label)
                            .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(palette.tertiaryInk)
                        context.draw(xText, at: CGPoint(x: cx, y: totalPlotHeight + 11), anchor: .center)
                    }

                    // Pane & axis borders
                    var borders = Path()
                    borders.move(to: CGPoint(x: plotWidth, y: 0))
                    borders.addLine(to: CGPoint(x: plotWidth, y: totalPlotHeight))
                    if showVolumePane {
                        borders.move(to: CGPoint(x: 0, y: pricePlotHeight))
                        borders.addLine(to: CGPoint(x: size.width, y: pricePlotHeight))
                    }
                    borders.move(to: CGPoint(x: 0, y: totalPlotHeight))
                    borders.addLine(to: CGPoint(x: size.width, y: totalPlotHeight))
                    context.stroke(borders, with: .color(palette.border.opacity(0.8)), lineWidth: 0.75)

                    if showVolumePane {
                        let volLabel = Text("VOL · MA 5/10")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(palette.tertiaryInk)
                        context.draw(volLabel, at: CGPoint(x: 6, y: volumeTop + 8), anchor: .leading)
                    }

                    // 3. General FVG / OB Zones (dimmed slightly when a specific strategy is spotlighted)
                    let isSpotlightActive = (focusedStrategyEvidence != nil)
                    let baseZoneOpacityScale = isSpotlightActive ? 0.35 : 1.0
                    for zone in overlayModel.zones.prefix(3) {
                        guard zone.top >= lowBound && zone.bottom <= highBound else { continue }
                        let yTop = max(0, min(pricePlotHeight, yFor(zone.top)))
                        let yBot = max(0, min(pricePlotHeight, yFor(zone.bottom)))
                        let rect = CGRect(x: 0, y: min(yTop, yBot), width: plotWidth, height: max(2, abs(yBot - yTop)))
                        let fillColor: Color = (zone.direction == .long ? palette.chart.bullCandle.color : palette.chart.bearCandle.color)
                            .opacity((zone.kind == .orderBlock ? 0.14 : 0.08) * baseZoneOpacityScale)
                        context.fill(Path(rect), with: .color(fillColor))
                    }

                    // 3b. Spotlighted Strategy Zones & Causal Candle Highlight Columns
                    var causalBadgesByBarIndex: [Int: (badge: Int, color: Color)] = [:]
                    if let ev = focusedStrategyEvidence {
                        let stratAccent = accentColor(for: ev.chip.direction)

                        for z in ev.zones {
                            guard z.top >= lowBound && z.bottom <= highBound else { continue }
                            let startIdx = resolveBarIndex(forEpoch: z.startEpochSeconds, in: bars) ?? prepared.startIndex
                            let xStart = max(0, min(plotWidth, xForBar(startIdx) - stepX * 0.45))
                            let xEnd: CGFloat
                            if let endEpoch = z.endEpochSeconds,
                               let endIdx = resolveBarIndex(forEpoch: endEpoch, in: bars) {
                                xEnd = max(xStart + 6, min(plotWidth, xForBar(endIdx) + stepX * 0.45))
                            } else {
                                xEnd = plotWidth
                            }
                            let yTop = max(0, min(pricePlotHeight, yFor(z.top)))
                            let yBot = max(0, min(pricePlotHeight, yFor(z.bottom)))
                            let rect = CGRect(x: xStart, y: min(yTop, yBot), width: max(6, xEnd - xStart), height: max(4, abs(yBot - yTop)))
                            context.fill(Path(rect), with: .color(stratAccent.opacity(0.22)))
                            context.stroke(Path(rect), with: .color(stratAccent.opacity(0.90)), lineWidth: 1.3)

                            if let mid = z.midpoint, mid >= lowBound, mid <= highBound {
                                let midY = yFor(mid)
                                var midLine = Path()
                                midLine.move(to: CGPoint(x: rect.minX, y: midY))
                                midLine.addLine(to: CGPoint(x: rect.maxX, y: midY))
                                context.stroke(midLine, with: .color(stratAccent.opacity(0.75)), style: StrokeStyle(lineWidth: 0.9, dash: [4, 3]))
                            }

                            let zLabel = Text(z.label)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(stratAccent)
                            context.draw(zLabel, at: CGPoint(x: min(plotWidth - 36, rect.minX + 5), y: max(8, rect.minY + 8)), anchor: .leading)
                        }

                        for cItem in ev.causalCandles {
                            if let idx = resolveBarIndex(forEpoch: cItem.barEpochSeconds, in: bars) {
                                causalBadgesByBarIndex[idx] = (cItem.badgeNumber, stratAccent)
                                if visibleRange.contains(idx) {
                                    let cx = xForBar(idx)
                                    let colW = max(stepX * 0.92, 8.0)
                                    let colRect = CGRect(x: max(0, cx - colW * 0.5), y: 0, width: colW, height: pricePlotHeight)
                                    context.fill(Path(colRect), with: .color(stratAccent.opacity(0.11)))
                                }
                            }
                        }
                    }

                    // 4. Candlesticks (top pane) & Optional Volume Bars (bottom pane)
                    let bodyWidth = max(2.0, min(14.0, stepX * 0.66))
                    let emphasizedVolIdx: Int? = focusedStrategyEvidence?.emphasizeVolumeBarEpoch.flatMap {
                        resolveBarIndex(forEpoch: $0, in: bars)
                    }

                    for (localIdx, bar) in visibleSlice.enumerated() {
                        let globalIdx = prepared.startIndex + localIdx
                        let cx = xForBar(globalIdx)
                        guard cx >= -bodyWidth && cx <= plotWidth + bodyWidth else { continue }

                        let color = bar.isBullish ? palette.chart.bullCandle.color : palette.chart.bearCandle.color
                        let isCausalBar = (causalBadgesByBarIndex[globalIdx] != nil)
                        let candleAlpha: Double = {
                            if isSpotlightActive && !isCausalBar { return 0.78 }
                            return bar.isClosed ? 1.0 : 0.78
                        }()

                        let hiY = max(0, min(pricePlotHeight, yFor(bar.high)))
                        let loY = max(0, min(pricePlotHeight, yFor(bar.low)))
                        var wick = Path()
                        wick.move(to: CGPoint(x: cx, y: hiY))
                        wick.addLine(to: CGPoint(x: cx, y: loY))
                        context.stroke(wick, with: .color(color.opacity(candleAlpha * 0.95)), lineWidth: isCausalBar ? 1.5 : 1.0)

                        let oY = max(0, min(pricePlotHeight, yFor(bar.open)))
                        let cY = max(0, min(pricePlotHeight, yFor(bar.close)))
                        let bodyRect = CGRect(
                            x: cx - bodyWidth * 0.5,
                            y: min(oY, cY),
                            width: bodyWidth,
                            height: max(1.5, abs(cY - oY))
                        )
                        context.fill(Path(bodyRect), with: .color(color.opacity(candleAlpha)))

                        if let badgeInfo = causalBadgesByBarIndex[globalIdx] {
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

                        if showVolumePane, prepared.maxVolume > 0, let vol = bar.volume, vol.isFinite, vol > 0 {
                            let usableVolH = max(4.0, volumeHeight - 16.0)
                            let barH = max(1.5, CGFloat(min(1.0, vol / prepared.maxVolume)) * usableVolH)
                            let vRect = CGRect(
                                x: cx - bodyWidth * 0.5,
                                y: totalPlotHeight - barH - 2.0,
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

                    // 5. Moving Averages (MA20 / MA50)
                    let shouldDrawMAs = showMovingAverages || (focusedStrategyEvidence?.emphasizeEMA == true)
                    if shouldDrawMAs {
                        let emphasizeMA = (focusedStrategyEvidence?.emphasizeEMA == true)
                        let maWidth: CGFloat = emphasizeMA ? 2.1 : 1.2
                        let maAlpha: Double = emphasizeMA ? 1.0 : (isSpotlightActive ? 0.45 : 0.88)

                        func drawPriceCurve(_ values: [Double?], color: Color) {
                            var path = Path()
                            var started = false
                            for (i, val) in values.enumerated() {
                                guard let val, val.isFinite else { continue }
                                let y = yFor(val)
                                guard y >= -20, y <= pricePlotHeight + 20 else {
                                    started = false
                                    continue
                                }
                                let x = xForBar(prepared.startIndex + i)
                                let pt = CGPoint(x: x, y: max(0, min(pricePlotHeight, y)))
                                if !started {
                                    path.move(to: pt)
                                    started = true
                                } else {
                                    path.addLine(to: pt)
                                }
                            }
                            context.stroke(path, with: .color(color.opacity(maAlpha)), lineWidth: maWidth)
                        }
                        drawPriceCurve(prepared.ma20, color: palette.chart.ema20.color)
                        drawPriceCurve(prepared.ma50, color: palette.chart.ema50.color)
                    }

                    // 6. Volume MA(5) & MA(10) curves
                    if showVolumePane && showMovingAverages && prepared.maxVolume > 0 {
                        let usableVolH = max(4.0, volumeHeight - 16.0)
                        func drawVolCurve(_ values: [Double?], color: Color) {
                            var path = Path()
                            var started = false
                            for (i, val) in values.enumerated() {
                                guard let val, val.isFinite, val > 0 else { continue }
                                let frac = CGFloat(min(1.0, val / prepared.maxVolume))
                                let y = totalPlotHeight - (frac * usableVolH) - 2.0
                                let pt = CGPoint(x: xForBar(prepared.startIndex + i), y: y)
                                if !started {
                                    path.move(to: pt)
                                    started = true
                                } else {
                                    path.addLine(to: pt)
                                }
                            }
                            context.stroke(path, with: .color(color.opacity(0.85)), lineWidth: 1.0)
                        }
                        drawVolCurve(prepared.volMA5, color: palette.chart.ema20.color)
                        drawVolCurve(prepared.volMA10, color: palette.chart.ema50.color)
                    }

                    // 6b. Spotlighted Strategy Lines (BOS/MSS, Sweep, 50% EQ, Trap, RSI Divergence)
                    if let ev = focusedStrategyEvidence {
                        let stratAccent = accentColor(for: ev.chip.direction)
                        for line in ev.lines {
                            guard line.startPrice.isFinite, line.endPrice.isFinite else { continue }
                            guard max(line.startPrice, line.endPrice) >= lowBound && min(line.startPrice, line.endPrice) <= highBound else { continue }
                            let startIdx = resolveBarIndex(forEpoch: line.startEpochSeconds, in: bars) ?? prepared.startIndex
                            let endIdx = resolveBarIndex(forEpoch: line.endEpochSeconds, in: bars) ?? (total - 1)
                            let p1 = CGPoint(
                                x: max(0, min(plotWidth, xForBar(startIdx))),
                                y: max(0, min(pricePlotHeight, yFor(line.startPrice)))
                            )
                            let p2 = CGPoint(
                                x: max(0, min(plotWidth, xForBar(endIdx))),
                                y: max(0, min(pricePlotHeight, yFor(line.endPrice)))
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

                    // 7. Signal, Trap, Wall & Invalidation Horizontal Lines + Collision-Free Right-Axis Pills
                    for descriptor in levelLines {
                        let y = yFor(descriptor.price)
                        var line = Path()
                        line.move(to: CGPoint(x: 0, y: y))
                        line.addLine(to: CGPoint(x: plotWidth, y: y))
                        context.stroke(
                            line,
                            with: .color(descriptor.color.opacity(0.92)),
                            style: StrokeStyle(lineWidth: descriptor.lineWidth, dash: descriptor.dash)
                        )

                        guard let placement = placementByID[descriptor.id] else { continue }
                        let pillMidY = CGFloat(placement.resolvedY)

                        if placement.needsLeaderTick {
                            var leader = Path()
                            leader.move(to: CGPoint(x: plotWidth, y: y))
                            leader.addLine(to: CGPoint(x: plotWidth + 3.5, y: pillMidY))
                            context.stroke(leader, with: .color(descriptor.color.opacity(0.85)), lineWidth: 1.0)
                        }

                        let pillH: CGFloat = 15.0
                        let tagRect = CGRect(
                            x: plotWidth + 3.0,
                            y: pillMidY - pillH * 0.5,
                            width: axisWidth - 5.0,
                            height: pillH
                        )
                        context.fill(Path(roundedRect: tagRect, cornerRadius: 3.5), with: .color(descriptor.color))
                        let tagText = Text("\(descriptor.label) \(pricePrecision.format(descriptor.price))")
                            .font(.system(size: 7.5, weight: .bold).monospacedDigit())
                            .foregroundStyle(descriptor.ink)
                        context.draw(tagText, at: CGPoint(x: tagRect.midX, y: tagRect.midY), anchor: .center)
                    }

                    // 7b. Spotlighted Strategy Arrow & Compact Label Badge
                    if let ev = focusedStrategyEvidence, let aGeo = anchorGeo {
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

                        context.fill(
                            Path(roundedRect: aGeo.badgeRect, cornerRadius: 6),
                            with: .color(color)
                        )
                        let badgeText = Text(ev.indicatorAnchor.label)
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.onAccentInk)
                        context.draw(badgeText, at: CGPoint(x: aGeo.badgeRect.midX, y: aGeo.badgeRect.midY), anchor: .center)
                    }

                    // 7c. Trade Replay Entry / Exit Markers
                    for marker in replayMarkers {
                        if let idx = bars.firstIndex(where: { abs($0.openTimeEpochSeconds - marker.timeEpochSeconds) < 1.0 }),
                           visibleRange.contains(idx) {
                            let bar = bars[idx]
                            let cx = xForBar(idx)
                            let markerColor = Color(hex: marker.colorHex)
                            let isAbove = (marker.position == .aboveBar)
                            let cy = isAbove
                                ? max(12.0, yFor(bar.high) - 10.0)
                                : min(pricePlotHeight - 12.0, yFor(bar.low) + 10.0)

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

                            let labelY = isAbove ? max(7.0, cy - 9.0) : min(pricePlotHeight - 7.0, cy + 9.0)
                            let markerText = Text(marker.text)
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(markerColor)
                            context.draw(markerText, at: CGPoint(x: cx, y: labelY), anchor: .center)
                        }
                    }

                    // 8. Crosshair Guide
                    if let idx = inspectedBarIndex, idx >= 0, idx < total, visibleRange.contains(idx) {
                        let bar = bars[idx]
                        let cx = xForBar(idx)
                        let cy = max(0, min(pricePlotHeight, yFor(bar.close)))

                        var vLine = Path()
                        vLine.move(to: CGPoint(x: cx, y: 0))
                        vLine.addLine(to: CGPoint(x: cx, y: totalPlotHeight))
                        context.stroke(vLine, with: .color(palette.secondaryInk.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

                        var hLine = Path()
                        hLine.move(to: CGPoint(x: 0, y: cy))
                        hLine.addLine(to: CGPoint(x: plotWidth, y: cy))
                        context.stroke(hLine, with: .color(palette.secondaryInk.opacity(0.7)), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))
                    }
                }
                .allowsHitTesting(false)

                // Layer 2: Native UIKit Gesture Overlay (2D Pan, Anchored Pinch, Axis Stretch, Sheet Dismiss Guard)
                NativeChartGestureOverlay(
                    axisWidth: axisWidth,
                    onPlotPanBegan: {
                        inertia.stop()
                        panStartViewport = activeViewport
                        panStartLow = lowBound
                        panStartHigh = highBound
                        didUnlockVerticalPanInCurrentDrag = !isAutoFitY
                        verticalPanDeadzoneY = 0
                    },
                    onPlotPanChanged: { translation in
                        guard !bars.isEmpty else { return }
                        let startVP = panStartViewport ?? activeViewport
                        viewport = startVP.panned(
                            byHorizontalPixels: Double(translation.width),
                            plotWidth: Double(plotWidth),
                            totalBars: total
                        )

                        // Smooth 2D vertical panning: left/right swipes keep Auto-Fit Y intact;
                        // intentional vertical drags unlock manual 2D panning smoothly with zero jump.
                        if isAutoFitY && !didUnlockVerticalPanInCurrentDrag {
                            let dy = abs(translation.height)
                            let dx = abs(translation.width)
                            if dy > 16 && dy > dx * 1.15 {
                                didUnlockVerticalPanInCurrentDrag = true
                                isAutoFitY = false
                                verticalPanDeadzoneY = translation.height
                                panStartLow = lowBound
                                panStartHigh = highBound
                                manualLowBound = lowBound
                                manualHighBound = highBound
                            }
                        }

                        if !isAutoFitY {
                            let sLow = panStartLow ?? lowBound
                            let sHigh = panStartHigh ?? highBound
                            let effectiveDy = Double(translation.height - verticalPanDeadzoneY)
                            let next = NativeChartVerticalBounds.pannedVertically(
                                startLow: sLow,
                                startHigh: sHigh,
                                deltaPixels: effectiveDy,
                                plotHeight: Double(pricePlotHeight)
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

                        guard !bars.isEmpty, abs(velocity.x) > 40 else { return }
                        let barsPerPt = activeViewport.visibleBars / Double(max(plotWidth, 1.0))
                        let velocityBarsPerSec = Double(velocity.x) * barsPerPt
                        inertia.start(velocityBarsPerSecond: velocityBarsPerSec) { deltaBars in
                            let before = viewport
                            let after = viewport.panned(byBars: deltaBars, totalBars: total)
                            viewport = after
                            return abs(after.rightEdgeIndex - before.rightEdgeIndex) > 1e-6
                        }
                    },
                    onAxisPanBegan: {
                        inertia.stop()
                        axisStartLow = lowBound
                        axisStartHigh = highBound
                        axisReferenceSpan = autoFitResult.span
                        isAutoFitY = false
                        manualLowBound = lowBound
                        manualHighBound = highBound
                    },
                    onAxisPanChanged: { dy in
                        let sLow = axisStartLow ?? lowBound
                        let sHigh = axisStartHigh ?? highBound
                        let refSpan = axisReferenceSpan ?? autoFitResult.span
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
                        pinchStartViewport = activeViewport
                        pinchAnchorFraction = Double(anchorX / max(plotWidth, 1.0))
                    },
                    onPinchChanged: { scale, _ in
                        guard !bars.isEmpty else { return }
                        let startVP = pinchStartViewport ?? activeViewport
                        viewport = startVP.pinched(
                            scale: Double(scale),
                            anchorFraction: pinchAnchorFraction,
                            totalBars: total
                        )
                    },
                    onPinchEnded: {
                        pinchStartViewport = nil
                    },
                    onCrosshairBegan: { x in
                        inertia.stop()
                        isCrosshairActive = true
                        updateCrosshair(atX: x, plotWidth: plotWidth, viewport: activeViewport, bars: bars)
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    },
                    onCrosshairChanged: { x in
                        updateCrosshair(atX: x, plotWidth: plotWidth, viewport: activeViewport, bars: bars)
                    },
                    onCrosshairEnded: {
                        isCrosshairActive = false
                        inspectedBarIndex = nil
                        onCrosshairChange(nil)
                    },
                    onPlotTap: { loc in
                        guard !bars.isEmpty else { return }
                        // Tapping the drawn strategy arrow/indicator badge opens the (i) half-sheet
                        if let ev = focusedStrategyEvidence,
                           let aGeo = anchorGeo,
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
                            updateCrosshair(atX: loc.x, plotWidth: plotWidth, viewport: activeViewport, bars: bars)
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        }
                    },
                    onAxisDoubleTap: {
                        restoreAutoFitY(withHaptic: true)
                    }
                )
                .frame(width: geo.size.width, height: geo.size.height)

                // Layer 3a: On-Chart Tappable (i) Button Beside the Drawn Strategy Arrow/Indicator
                if let ev = focusedStrategyEvidence, let aGeo = anchorGeo {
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

                // Layer 3b: Anti-Squash Edge Pill When Selected Strategy Zone Sits Far Vertically
                if let notice = edgeNotice, let ev = focusedStrategyEvidence {
                    let isAbove = (notice.direction == .above)
                    let pillY = isAbove ? 22.0 : max(26.0, pricePlotHeight - 22.0)
                    let accent = accentColor(for: ev.chip.direction)

                    HStack(spacing: 6) {
                        Button {
                            slideVerticallyTo(price: notice.targetPrice, currentSpan: max(highBound - lowBound, 1e-9))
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
                    .position(x: plotWidth * 0.5, y: pillY)
                }

                // Layer 3c: Floating Latest / Auto-Fit Snap Pill
                if !activeViewport.isAnchoredAtLatest || !isAutoFitY {
                    Button {
                        snapToLatestAndAutoFit(totalBars: total)
                    } label: {
                        HStack(spacing: 4) {
                            Text(activeViewport.isAnchoredAtLatest ? "Auto-Fit" : "Latest")
                                .font(.caption2.weight(.bold))
                            Image(systemName: activeViewport.isAnchoredAtLatest ? "arrow.up.and.down.text.horizontal" : "arrow.right.to.line")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(palette.primaryInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .confluenceLiquidGlass(cornerRadius: 14, borderColor: palette.champagneGold.opacity(0.55))
                    }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.trailing, axisWidth + 10)
                    .padding(.bottom, xAxisHeight + 10)
                }
            }
        }
        .background(palette.canvas)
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
            // Re-enable Auto-Fit Y so anti-squash logic evaluates cleanly for the newly chosen strategy
            isAutoFitY = true
            manualLowBound = nil
            manualHighBound = nil
        }
        .onDisappear {
            inertia.stop()
        }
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
