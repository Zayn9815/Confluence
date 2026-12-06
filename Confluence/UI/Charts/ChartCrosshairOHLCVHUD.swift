import SwiftUI
import SignalEngine

/// Lightweight native SwiftUI top OHLCV + R:R strip driven by chart crosshair movement
/// (or the real latest candle when crosshair is idle). Zero JS bridge overhead.
public struct ChartCrosshairOHLCVHUD: View {
    let readout: ChartCrosshairReadout?
    let formingCandle: Candle?
    let latestClosedCandle: Candle?
    let previousClosedCandle: Candle?
    let overlayModel: ChartSignalOverlayModel
    let precision: ChartPricePrecision
    let palette: ConfluencePalette

    public init(
        readout: ChartCrosshairReadout?,
        formingCandle: Candle?,
        latestClosedCandle: Candle?,
        previousClosedCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        precision: ChartPricePrecision,
        palette: ConfluencePalette
    ) {
        self.readout = readout
        self.formingCandle = formingCandle
        self.latestClosedCandle = latestClosedCandle
        self.previousClosedCandle = previousClosedCandle
        self.overlayModel = overlayModel
        self.precision = precision
        self.palette = palette
    }

    /// Backwards-compatible initializer.
    public init(
        readout: ChartCrosshairReadout?,
        fallbackCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        precision: ChartPricePrecision,
        palette: ConfluencePalette
    ) {
        self.readout = readout
        self.formingCandle = (fallbackCandle?.isClosed == false) ? fallbackCandle : nil
        self.latestClosedCandle = (fallbackCandle?.isClosed == true) ? fallbackCandle : nil
        self.previousClosedCandle = nil
        self.overlayModel = overlayModel
        self.precision = precision
        self.palette = palette
    }

    /// Resolves the honest idle OHLC readout: skips degenerate single-tick flat forming stubs (`O == H == L == C`)
    /// so the HUD displays the real latest candle's OHLC and `%` move instead of `0.00%`.
    public nonisolated static func resolveIdleReadout(
        formingCandle: Candle?,
        latestClosedCandle: Candle?,
        previousClosedCandle: Candle?
    ) -> ChartCrosshairReadout? {
        if let forming = formingCandle,
           forming.open.isFinite, forming.close.isFinite,
           forming.high.isFinite, forming.low.isFinite {
            let hasRealIntrabarRange = (forming.high - forming.low) > 1e-12 || abs(forming.close - forming.open) > 1e-12
            if hasRealIntrabarRange || latestClosedCandle == nil {
                return ChartCrosshairReadout(
                    epochSeconds: forming.openTimeEpochSeconds,
                    open: forming.open,
                    high: forming.high,
                    low: forming.low,
                    close: forming.close,
                    previousClose: latestClosedCandle?.close,
                    isForming: true
                )
            }
        }
        guard let closed = latestClosedCandle else { return nil }
        return ChartCrosshairReadout(
            epochSeconds: closed.openTimeEpochSeconds,
            open: closed.open,
            high: closed.high,
            low: closed.low,
            close: closed.close,
            previousClose: previousClosedCandle?.close,
            isForming: !closed.isClosed
        )
    }

    private var activeOHLC: ChartCrosshairReadout? {
        if let readout { return readout }
        return Self.resolveIdleReadout(
            formingCandle: formingCandle,
            latestClosedCandle: latestClosedCandle,
            previousClosedCandle: previousClosedCandle
        )
    }

    public var body: some View {
        HStack(spacing: 6) {
            if let ohlc = activeOHLC {
                let tone = ohlc.isBullish ? palette.longEmerald : palette.shortCrimson
                HStack(spacing: 5) {
                    ohlcChip("O", precision.format(ohlc.open), tone: palette.primaryInk)
                    ohlcChip("H", precision.format(ohlc.high), tone: palette.longEmerald)
                    ohlcChip("L", precision.format(ohlc.low), tone: palette.shortCrimson)
                    ohlcChip("C", precision.format(ohlc.close), tone: tone)
                }
                if let pct = ohlc.changePercent {
                    Text(String(format: "%+.2f%%", pct))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(tone)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            } else {
                Text("Touch chart to inspect candles")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let rr = overlayModel.computedLiveRiskReward {
                Text("1:\(String(format: "%.2f", rr))")
                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(palette.champagneGold)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(palette.champagneGold.opacity(0.16), in: Capsule())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(palette.surface.opacity(0.92))
    }

    private func ohlcChip(_ label: String, _ value: String, tone: Color) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(.system(size: 10, weight: .semibold).monospacedDigit())
                .foregroundStyle(tone)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }
}
