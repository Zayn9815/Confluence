import SwiftUI
import SignalEngine

/// High-performance 120Hz pure SwiftUI `Canvas` mini candlestick chart for Signal Cards.
/// Plots closed candles, optional display-only live price tick (throttled <= 1/s by caller),
/// active FVG/OB zones, active Trap lifecycle lines (`Trigger`/`Active`),
/// and numeric Entry / Stop loss / Target 1 / Target 2 levels with zero WKWebView overhead.
public struct MiniCandlestickCanvas: View, Equatable {
    let candles: [Candle]
    let levels: TradeLevels?
    let overlays: ChartOverlayData
    let palette: ConfluencePalette
    let height: CGFloat
    let livePrice: Double?
    let priceOffset: Double

    nonisolated public static func == (lhs: MiniCandlestickCanvas, rhs: MiniCandlestickCanvas) -> Bool {
        lhs.height == rhs.height &&
        lhs.livePrice == rhs.livePrice &&
        lhs.priceOffset == rhs.priceOffset &&
        lhs.levels == rhs.levels &&
        lhs.overlays == rhs.overlays &&
        lhs.candles.count == rhs.candles.count &&
        lhs.candles.last == rhs.candles.last &&
        lhs.palette.chart == rhs.palette.chart &&
        lhs.palette.themePreset == rhs.palette.themePreset
    }

    public init(
        candles: [Candle],
        levels: TradeLevels?,
        overlays: ChartOverlayData,
        palette: ConfluencePalette,
        height: CGFloat = 112,
        livePrice: Double? = nil,
        priceOffset: Double = 0.0
    ) {
        self.candles = candles
        self.levels = levels
        self.overlays = overlays
        self.palette = palette
        self.height = height
        self.livePrice = livePrice
        self.priceOffset = priceOffset.isFinite ? priceOffset : 0.0
    }

    public var body: some View {
        Canvas { context, size in
            let slice = Array(candles.suffix(36))
            guard !slice.isEmpty else { return }
            let offset = priceOffset

            var minPrice = (slice.map(\.low).min() ?? 0) + offset
            var maxPrice = (slice.map(\.high).max() ?? 1) + offset
            let refClose = (slice.last?.close ?? ((minPrice + maxPrice) * 0.5 - offset)) + offset
            let shiftedLive: Double? = livePrice.flatMap { lp in
                guard lp.isFinite, lp > 0 else { return nil }
                let adjusted = lp + offset
                return (adjusted.isFinite && adjusted > 0) ? adjusted : nil
            }

            if let lp = shiftedLive, abs(lp - refClose) / max(abs(refClose), 1e-9) <= 0.20 {
                minPrice = min(minPrice, lp)
                maxPrice = max(maxPrice, lp)
            }

            if let lv = levels {
                minPrice = min(minPrice, lv.stopLoss, lv.tp1, lv.entryLow)
                maxPrice = max(maxPrice, lv.stopLoss, lv.tp1, lv.entryHigh)
            }
            for trap in overlays.traps where trap.isActionable {
                let shiftedTrap = trap.level + offset
                if abs(shiftedTrap - refClose) / max(abs(refClose), 1e-9) <= 0.20 {
                    minPrice = min(minPrice, shiftedTrap)
                    maxPrice = max(maxPrice, shiftedTrap)
                }
            }

            let span = max(maxPrice - minPrice, max(abs(refClose) * 1e-6, 1e-9))
            let pad = span * 0.08
            let lowBound = minPrice - pad
            let highBound = maxPrice + pad
            let totalRange = highBound - lowBound
            guard totalRange.isFinite, totalRange > 0 else { return }

            func yFor(_ price: Double) -> CGFloat {
                let norm = (price - lowBound) / totalRange
                guard norm.isFinite else { return size.height * 0.5 }
                return size.height * (1.0 - CGFloat(norm))
            }

            // 1. Subtle dotted horizontal & vertical grid lines
            let gridStyle = StrokeStyle(lineWidth: 0.5, dash: [2, 3])
            for frac in [0.22, 0.50, 0.78] {
                let y = size.height * CGFloat(frac)
                var grid = Path()
                grid.move(to: CGPoint(x: 0, y: y))
                grid.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(grid, with: .color(palette.chart.grid.color), style: gridStyle)
            }
            for frac in [0.25, 0.50, 0.75] {
                let x = size.width * CGFloat(frac)
                var vgrid = Path()
                vgrid.move(to: CGPoint(x: x, y: 0))
                vgrid.addLine(to: CGPoint(x: x, y: size.height))
                context.stroke(vgrid, with: .color(palette.chart.grid.color.opacity(0.55)), style: gridStyle)
            }

            // 2. Active FVG & Order Block Zones
            for zone in overlays.zones.prefix(3) {
                let yTop = yFor(zone.top + offset)
                let yBot = yFor(zone.bottom + offset)
                let rect = CGRect(x: 0, y: min(yTop, yBot), width: size.width, height: max(2, abs(yBot - yTop)))
                let fillColor: Color = (zone.direction == .long ? palette.chart.bullCandle.color : palette.chart.bearCandle.color).opacity(zone.kind == .orderBlock ? 0.14 : 0.08)
                context.fill(Path(rect), with: .color(fillColor))
            }

            // 3. Active Trap Lifecycle Lines (Trigger / Active / Returned)
            for trap in overlays.traps where trap.isActionable {
                let trapLevel = trap.level + offset
                guard trapLevel >= lowBound && trapLevel <= highBound else { continue }
                let y = yFor(trapLevel)
                var line = Path()
                line.move(to: CGPoint(x: 0, y: y))
                line.addLine(to: CGPoint(x: size.width, y: y))
                context.stroke(
                    line,
                    with: .color(palette.chart.trap.color.opacity(0.85)),
                    style: StrokeStyle(lineWidth: 1.0, dash: [4, 3])
                )
            }

            // 4. Trade Levels (Entry Band, Stop loss, Target 1, Target 2 — already offset-adjusted by caller)
            if let lv = levels {
                let entryTop = yFor(lv.entryHigh)
                let entryBot = yFor(lv.entryLow)
                let entryRect = CGRect(x: 0, y: min(entryTop, entryBot), width: size.width, height: max(2, abs(entryBot - entryTop)))
                context.fill(Path(entryRect), with: .color(palette.chart.entry.color.opacity(0.16)))

                drawLevelLine(context: context, width: size.width, y: yFor(lv.stopLoss), color: palette.chart.stopLoss.color.opacity(0.80), dash: [3, 3])
                drawLevelLine(context: context, width: size.width, y: yFor(lv.tp1), color: palette.chart.tp1.color.opacity(0.80), dash: [4, 2])
                if lv.isTP2Enabled && lv.tp2 >= lowBound && lv.tp2 <= highBound {
                    drawLevelLine(context: context, width: size.width, y: yFor(lv.tp2), color: palette.chart.tp2.color.opacity(0.80), dash: [2, 3])
                }
            }

            // 5. Smooth causal short & medium MA curves for visual flow depth
            let hasLive = shiftedLive != nil
            let totalSlots = slice.count + (hasLive ? 1 : 0)
            let rightPadding: CGFloat = 6.0
            let plotWidth = max(size.width - rightPadding, 1)
            let stepX = plotWidth / CGFloat(max(totalSlots, 1))
            let bodyWidth = max(2.2, min(7.0, stepX * 0.60))

            if slice.count >= 6 {
                var fastPath = Path()
                var slowPath = Path()
                for i in 0..<slice.count {
                    let cx = (CGFloat(i) + 0.5) * stepX
                    let fastStart = max(0, i - 4)
                    let fastAvg = (slice[fastStart...i].reduce(0.0) { $0 + $1.close } / Double(i - fastStart + 1)) + offset
                    let slowStart = max(0, i - 11)
                    let slowAvg = (slice[slowStart...i].reduce(0.0) { $0 + $1.close } / Double(i - slowStart + 1)) + offset
                    let fp = CGPoint(x: cx, y: yFor(fastAvg))
                    let sp = CGPoint(x: cx, y: yFor(slowAvg))
                    if i == 0 {
                        fastPath.move(to: fp)
                        slowPath.move(to: sp)
                    } else {
                        fastPath.addLine(to: fp)
                        slowPath.addLine(to: sp)
                    }
                }
                context.stroke(slowPath, with: .color(palette.champagneGold.opacity(palette.isLight ? 0.30 : 0.34)), lineWidth: 1.0)
                context.stroke(fastPath, with: .color(palette.secondaryInk.opacity(palette.isLight ? 0.32 : 0.36)), lineWidth: 0.9)
            }

            // 6. Candlesticks (+ optional display-only live tick marker)
            for (i, bar) in slice.enumerated() {
                let cx = (CGFloat(i) + 0.5) * stepX
                let color = bar.isBullish ? palette.longEmerald : palette.shortCrimson

                var wick = Path()
                wick.move(to: CGPoint(x: cx, y: yFor(bar.high + offset)))
                wick.addLine(to: CGPoint(x: cx, y: yFor(bar.low + offset)))
                context.stroke(wick, with: .color(color.opacity(0.88)), lineWidth: 1.0)

                let oY = yFor(bar.open + offset)
                let cY = yFor(bar.close + offset)
                let bodyRect = CGRect(
                    x: cx - bodyWidth * 0.5,
                    y: min(oY, cY),
                    width: bodyWidth,
                    height: max(1.8, abs(cY - oY))
                )
                context.fill(Path(roundedRect: bodyRect, cornerRadius: 0.8), with: .color(color))
            }

            if let lp = shiftedLive, lp >= lowBound, lp <= highBound {
                let isUp = lp >= refClose
                let liveColor = isUp ? palette.longEmerald : palette.shortCrimson
                let y = yFor(lp)
                drawLevelLine(context: context, width: size.width, y: y, color: liveColor.opacity(0.70), dash: [2, 2])

                let cx = (CGFloat(slice.count) + 0.5) * stepX
                let oY = yFor(refClose)
                let liveRect = CGRect(
                    x: cx - bodyWidth * 0.5,
                    y: min(oY, y),
                    width: bodyWidth,
                    height: max(2.0, abs(y - oY))
                )
                context.fill(Path(roundedRect: liveRect, cornerRadius: 0.8), with: .color(liveColor.opacity(0.92)))
            }
        }
        .frame(height: height)
        .background {
            ZStack(alignment: .bottom) {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(palette.isLight ? palette.canvas.opacity(0.85) : Color(hex: 0x05070B, opacity: 0.92))
                if !palette.isLight {
                    LinearGradient(
                        colors: [.clear, palette.champagneGold.opacity(0.06), palette.longEmerald.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(palette.border.opacity(0.75), lineWidth: 0.6)
            )
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private var accessibilitySummary: String {
        let count = min(candles.count, 36)
        let lastClose = candles.last.map { String(format: "%.2f", $0.close + priceOffset) } ?? "unavailable"
        return "Mini candlestick chart showing \(count) recent closed bars, last close \(lastClose). Double tap to open full interactive chart."
    }

    private func drawLevelLine(context: GraphicsContext, width: CGFloat, y: CGFloat, color: Color, dash: [CGFloat]) {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: width, y: y))
        context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: 1.0, dash: dash))
    }
}
