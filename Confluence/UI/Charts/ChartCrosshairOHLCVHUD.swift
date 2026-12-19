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

    @Environment(\.designTheme) private var theme

    public init(
        readout: ChartCrosshairReadout?,
        formingCandle: Candle?,
        latestClosedCandle: Candle?,
        previousClosedCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        precision: ChartPricePrecision
    ) {
        self.readout = readout
        self.formingCandle = formingCandle
        self.latestClosedCandle = latestClosedCandle
        self.previousClosedCandle = previousClosedCandle
        self.overlayModel = overlayModel
        self.precision = precision
    }

    /// Backwards-compatible initializer.
    public init(
        readout: ChartCrosshairReadout?,
        fallbackCandle: Candle?,
        overlayModel: ChartSignalOverlayModel,
        precision: ChartPricePrecision
    ) {
        self.readout = readout
        self.formingCandle = (fallbackCandle?.isClosed == false) ? fallbackCandle : nil
        self.latestClosedCandle = (fallbackCandle?.isClosed == true) ? fallbackCandle : nil
        self.previousClosedCandle = nil
        self.overlayModel = overlayModel
        self.precision = precision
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
        Group {
            if let ohlc = activeOHLC {
                let tone = ohlc.isBullish ? theme.positive : theme.negative
                ViewThatFits(in: .horizontal) {
                    singleLineReadout(ohlc: ohlc, tone: tone)
                    stackedReadout(ohlc: ohlc, tone: tone)
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Touch chart to inspect candles")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.Spacing.xxs)
                    rrBadge
                }
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.xxs + 2)
        .background(theme.surface)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }

    private func singleLineReadout(ohlc: ChartCrosshairReadout, tone: Color) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ohlcChip("O", precision.format(ohlc.open), tone: theme.textPrimary)
                ohlcChip("H", precision.format(ohlc.high), tone: theme.positive)
                ohlcChip("L", precision.format(ohlc.low), tone: theme.negative)
                ohlcChip("C", precision.format(ohlc.close), tone: tone)
            }
            if let pct = ohlc.changePercent {
                Text(String(format: "%+.2f%%", pct))
                    .font(DesignTokens.Typography.compactValue.weight(.bold))
                    .foregroundStyle(tone)
                    .fixedSize(horizontal: true, vertical: false)
            }
            Spacer(minLength: DesignTokens.Spacing.xxs)
            rrBadge
        }
    }

    private func stackedReadout(ohlc: ChartCrosshairReadout, tone: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ohlcChip("O", precision.format(ohlc.open), tone: theme.textPrimary)
                ohlcChip("H", precision.format(ohlc.high), tone: theme.positive)
                Spacer(minLength: DesignTokens.Spacing.xxs)
                if let pct = ohlc.changePercent {
                    Text(String(format: "%+.2f%%", pct))
                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                        .foregroundStyle(tone)
                        .fixedSize(horizontal: true, vertical: false)
                }
                rrBadge
            }
            HStack(spacing: DesignTokens.Spacing.xs) {
                ohlcChip("L", precision.format(ohlc.low), tone: theme.negative)
                ohlcChip("C", precision.format(ohlc.close), tone: tone)
                Spacer(minLength: DesignTokens.Spacing.xxs)
            }
        }
    }

    @ViewBuilder
    private var rrBadge: some View {
        if let rr = overlayModel.computedLiveRiskReward {
            Text("1:\(String(format: "%.2f", rr))")
                .font(DesignTokens.Typography.compactValue.weight(.bold))
                .foregroundStyle(theme.accent)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, DesignTokens.Spacing.xs)
                .padding(.vertical, 2)
                .background(theme.accentSubtle, in: Capsule())
        }
    }

    private func ohlcChip(_ label: String, _ value: String, tone: Color) -> some View {
        HStack(spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(tone)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    private var accessibilitySummary: String {
        var parts: [String] = []
        if let ohlc = activeOHLC {
            let prefix = ohlc.isForming ? "Forming bar" : "Closed bar"
            parts.append("\(prefix): Open \(precision.format(ohlc.open)), High \(precision.format(ohlc.high)), Low \(precision.format(ohlc.low)), Close \(precision.format(ohlc.close))")
            if let pct = ohlc.changePercent {
                parts.append(String(format: "change %+.2f percent", pct))
            }
        } else {
            parts.append("Touch chart to inspect candles")
        }
        if let rr = overlayModel.computedLiveRiskReward {
            parts.append("Risk reward 1 to \(String(format: "%.2f", rr))")
        }
        return parts.joined(separator: ". ")
    }
}
