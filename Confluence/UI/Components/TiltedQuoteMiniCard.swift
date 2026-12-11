import SwiftUI
import SignalEngine

/// 3D-tilted flanking live watchlist quote card (`+14°` left pair, `-14°` right pair, perspective `0.48`).
/// Wired strictly to real `LivePriceService` quotes and `cachedClosedCandlesBySymbol` (zero mock data).
public struct TiltedQuoteMiniCard: View {
    public let asset: AssetDescriptor
    public let candles: [Candle]
    public let livePriceService: LivePriceService
    public let palette: ConfluencePalette
    public let tiltDegrees: Double
    public let onTap: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(
        asset: AssetDescriptor,
        candles: [Candle],
        livePriceService: LivePriceService,
        palette: ConfluencePalette,
        tiltDegrees: Double,
        onTap: @escaping () -> Void
    ) {
        self.asset = asset
        self.candles = candles
        self.livePriceService = livePriceService
        self.palette = palette
        self.tiltDegrees = tiltDegrees
        self.onTap = onTap
    }

    private var displayPrice: Double? {
        if let q = livePriceService.latest(for: asset.symbol), q.price.isFinite, q.price > 0 {
            return q.price
        }
        if let last = candles.last?.close, last.isFinite, last > 0 {
            return last
        }
        return nil
    }

    private var changePercent: Double? {
        guard let current = displayPrice, current > 0 else { return nil }
        let slice = candles.suffix(24)
        guard let anchor = slice.first?.open, anchor.isFinite, anchor > 0 else { return nil }
        let pct = ((current - anchor) / anchor) * 100.0
        return pct.isFinite ? pct : nil
    }

    private var sparklineValues: [Double] {
        var pts = candles.suffix(22).map(\.close).filter { $0.isFinite && $0 > 0 }
        if let q = livePriceService.latest(for: asset.symbol), q.price.isFinite, q.price > 0 {
            pts.append(q.price)
        }
        return pts
    }

    private var accentColor: Color {
        if let pct = changePercent {
            if pct > 0.005 { return asset.marketClass == .metals ? palette.champagneGold : palette.longEmerald }
            if pct < -0.005 { return palette.shortCrimson }
        }
        return palette.champagneGold
    }

    private var shortSymbolLabel: String {
        if asset.symbol.hasSuffix("/USDT") {
            return String(asset.symbol.dropLast(5))
        }
        return asset.symbol
    }

    public var body: some View {
        let prec = PriceFormatHelper.precision(
            for: asset.symbol,
            marketClass: asset.marketClass,
            referencePrice: displayPrice
        )
        let formattedPrice = displayPrice.map { prec.format($0) } ?? "—"
        let formattedChange: String = {
            guard let pct = changePercent else { return "Scan" }
            let sign = pct >= 0 ? "+" : ""
            return "\(sign)\(String(format: "%.2f", pct))%"
        }()
        let isPositive = (changePercent ?? 0) >= 0

        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    AssetBadgeIcon(symbol: asset.symbol, marketClass: asset.marketClass, palette: palette, size: 15)
                    Text(shortSymbolLabel)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }

                Text(formattedPrice)
                    .font(.system(size: 13, weight: .bold, design: .rounded).monospacedDigit())
                    .foregroundStyle(palette.primaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.68)

                HStack(spacing: 2) {
                    if changePercent != nil {
                        Image(systemName: isPositive ? "arrowtriangle.up.fill" : "arrowtriangle.down.fill")
                            .font(.system(size: 6, weight: .bold))
                    }
                    Text(formattedChange)
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(changePercent != nil ? accentColor : palette.tertiaryInk)

                MiniGlowingSparkline(values: sparklineValues, accent: accentColor)
                    .frame(height: 22)
                    .padding(.top, 1)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(
                elevated: false,
                cornerRadius: DesignTokens.Radius.inner,
                accentBorder: accentColor.opacity(0.35)
            )
            .rotation3DEffect(
                .degrees(reduceMotion ? 0 : tiltDegrees),
                axis: (x: 0, y: 1, z: 0),
                perspective: 0.48
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(asset.displayName), price \(formattedPrice), change \(formattedChange). Tap to open chart.")
    }
}

/// Pure SwiftUI `Canvas` smooth glowing sparkline for tilted hero cards & overview tiles.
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
                    Gradient(colors: [accent.opacity(0.48), accent.opacity(0.10), accent.opacity(0.0)]),
                    startPoint: CGPoint(x: 0, y: 0),
                    endPoint: CGPoint(x: 0, y: size.height)
                )
            )
            // Soft outer neon glow stroke
            context.stroke(line, with: .color(accent.opacity(0.50)), style: StrokeStyle(lineWidth: 4.0, lineCap: .round, lineJoin: .round))
            // Crisp bright foreground curve
            context.stroke(line, with: .color(accent), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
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
