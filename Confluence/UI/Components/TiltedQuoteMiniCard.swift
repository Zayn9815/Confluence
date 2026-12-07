import SwiftUI
import SignalEngine

/// Pure SwiftUI `Canvas` smooth glowing sparkline for watchlist & overview tiles.
public struct MiniGlowingSparkline: View {
    public let values: [Double]
    public let accent: Color

    public init(values: [Double], accent: Color) {
        self.values = values
        self.accent = accent
    }

    public var body: some View {
        Canvas { context, size in
            guard values.count >= 2 else {
                // Subtle baseline when not yet scanned
                var flat = Path()
                flat.move(to: CGPoint(x: 0, y: size.height * 0.65))
                flat.addLine(to: CGPoint(x: size.width, y: size.height * 0.65))
                context.stroke(flat, with: .color(accent.opacity(0.28)), style: StrokeStyle(lineWidth: 1.0, dash: [3, 3]))
                return
            }

            let minV = values.min() ?? 0
            let maxV = values.max() ?? 1
            let span = max(maxV - minV, 1e-9)
            let stepX = size.width / CGFloat(values.count - 1)

            func point(at idx: Int) -> CGPoint {
                let norm = (values[idx] - minV) / span
                let x = CGFloat(idx) * stepX
                let y = size.height * (0.90 - CGFloat(norm) * 0.78)
                return CGPoint(x: x, y: y)
            }

            var line = Path()
            let first = point(at: 0)
            line.move(to: first)
            for i in 1..<values.count {
                let prev = point(at: i - 1)
                let cur = point(at: i)
                let mid = CGPoint(x: (prev.x + cur.x) * 0.5, y: (prev.y + cur.y) * 0.5)
                line.addQuadCurve(to: mid, control: prev)
                if i == values.count - 1 {
                    line.addLine(to: cur)
                }
            }

            // Soft area fill under sparkline
            var fillPath = line
            fillPath.addLine(to: CGPoint(x: size.width, y: size.height))
            fillPath.addLine(to: CGPoint(x: 0, y: size.height))
            fillPath.closeSubpath()

            context.fill(
                fillPath,
                with: .linearGradient(
                    Gradient(colors: [accent.opacity(0.32), accent.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            // Soft outer glow stroke
            context.stroke(line, with: .color(accent.opacity(0.38)), style: StrokeStyle(lineWidth: 3.2, lineCap: .round, lineJoin: .round))
            // Crisp foreground curve
            context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
        }
    }
}

/// Reusable semantic medallion icon for watchlist assets (Crypto, Forex, Metals, Indices, Stocks).
public struct AssetBadgeIcon: View {
    public let symbol: String
    public let marketClass: MarketClass
    public let palette: ConfluencePalette
    public let size: CGFloat

    public init(symbol: String, marketClass: MarketClass, palette: ConfluencePalette, size: CGFloat = 18) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.palette = palette
        self.size = size
    }

    private var iconSpec: (symbolName: String, tint: Color) {
        let upper = symbol.uppercased()
        if upper.hasPrefix("BTC") { return ("bitcoinsign.circle.fill", Color(hex: 0xF7931A)) }
        if upper.hasPrefix("ETH") { return ("diamond.fill", Color(hex: 0x8C9EFF)) }
        if upper.hasPrefix("SOL") { return ("sparkles", Color(hex: 0x14F195)) }
        if upper.contains("XAU") || marketClass == .metals { return ("cube.fill", palette.champagneGold) }
        if marketClass == .forex { return ("dollarsign.circle.fill", Color(hex: 0x60A5FA)) }
        if marketClass == .indices { return ("chart.line.uptrend.xyaxis.circle.fill", Color(hex: 0x38BDF8)) }
        return ("building.2.crop.circle.fill", palette.shortCrimson)
    }

    public var body: some View {
        let spec = iconSpec
        ZStack {
            Circle()
                .fill(spec.tint.opacity(0.18))
                .frame(width: size, height: size)
            Image(systemName: spec.symbolName)
                .font(.system(size: size * 0.58, weight: .bold))
                .foregroundStyle(spec.tint)
        }
    }
}
