import SwiftUI
import SignalEngine

/// Engine-agnostic chart container and lazy router.
/// Instantiates ONLY the currently selected `ChartEngineOption` engine for battery efficiency,
/// and layers the lightweight native SwiftUI top OHLCV + R:R crosshair strip on top.
public struct ConfluenceChartContainerView: View {
    public let selectedEngine: ChartEngineOption
    public let symbol: String
    public let closedCandles: [Candle]
    public let formingCandle: Candle?
    public let fitRequestToken: Int
    public let overlayModel: ChartSignalOverlayModel
    public let replayMarkers: [ChartReplayMarker]
    public let pricePrecision: ChartPricePrecision
    public let timeframe: Timeframe
    public let isDark: Bool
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
    @Binding public var tradingViewPreferDesktop: Bool

    @Environment(\.designTheme) private var theme
    @State private var crosshairReadout: ChartCrosshairReadout? = nil

    public init(
        selectedEngine: ChartEngineOption,
        symbol: String? = nil,
        closedCandles: [Candle],
        formingCandle: Candle?,
        fitRequestToken: Int,
        overlayModel: ChartSignalOverlayModel,
        replayMarkers: [ChartReplayMarker] = [],
        pricePrecision: ChartPricePrecision,
        timeframe: Timeframe,
        isDark: Bool,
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
        tradingViewPreferDesktop: Binding<Bool> = .constant(false)
    ) {
        self.selectedEngine = selectedEngine
        self.symbol = symbol ?? overlayModel.symbol
        self.closedCandles = closedCandles
        self.formingCandle = formingCandle
        self.fitRequestToken = fitRequestToken
        self.overlayModel = overlayModel
        self.replayMarkers = replayMarkers
        self.pricePrecision = pricePrecision
        self.timeframe = timeframe
        self.isDark = isDark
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
        self._tradingViewPreferDesktop = tradingViewPreferDesktop
    }

    private var latestClosedCandle: Candle? {
        closedCandles.last
    }

    private var previousClosedCandle: Candle? {
        guard closedCandles.count >= 2 else { return nil }
        return closedCandles[closedCandles.count - 2]
    }

    public var body: some View {
        VStack(spacing: 0) {
            if selectedEngine != .tradingViewWeb {
                ChartCrosshairOHLCVHUD(
                    readout: crosshairReadout,
                    formingCandle: formingCandle,
                    latestClosedCandle: latestClosedCandle,
                    previousClosedCandle: previousClosedCandle,
                    overlayModel: overlayModel,
                    precision: pricePrecision
                )
                Divider().overlay(theme.hairline)
            }

            // Lazy-instantiate ONLY the active engine (unselected engines are never created)
            switch selectedEngine {
            case .nativeLevels:
                SwiftTradingViewAdapterView(
                    candles: closedCandles,
                    formingCandle: formingCandle,
                    overlayModel: overlayModel,
                    replayMarkers: replayMarkers,
                    timeframe: timeframe,
                    pricePrecision: pricePrecision,
                    theme: theme,
                    isDark: isDark,
                    resetTrigger: fitRequestToken,
                    showMovingAverages: showMovingAverages,
                    showRiskRewardZones: showRiskRewardZones,
                    showKillzoneBands: showKillzoneBands,
                    isRulerModeActive: $isRulerModeActive,
                    viewportJumpRequest: viewportJumpRequest,
                    isReplayMode: isReplayMode,
                    onReturnToSetup: onReturnToSetup,
                    focusedStrategyEvidence: focusedStrategyEvidence,
                    use24HourTime: use24HourTime,
                    useUTCTimeZone: useUTCTimeZone,
                    onInspectStrategy: onInspectStrategy,
                    onVisibleLeftEdgeChanged: onVisibleLeftEdgeChanged,
                    onCrosshairChange: { readout in
                        crosshairReadout = readout
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

            case .tradingViewWeb:
                TradingViewWebAdapterView(
                    symbol: symbol,
                    timeframe: timeframe,
                    isDark: isDark,
                    preferDesktop: $tradingViewPreferDesktop
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onChange(of: selectedEngine) { _, _ in
            crosshairReadout = nil
        }
        .onChange(of: symbol) { _, _ in
            crosshairReadout = nil
        }
        .onChange(of: timeframe) { _, _ in
            crosshairReadout = nil
        }
    }
}
