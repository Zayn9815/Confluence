import SwiftUI
import SignalEngine

private struct WalkForwardReplayChartItem: Identifiable {
    let id: String
    let context: TradeReplayContext

    init(context: TradeReplayContext) {
        self.id = context.trade.fingerprint
        self.context = context
    }
}

/// Interactive Walk-Forward Strategy Lab sheet (strictly read-only, causal closed-bar simulation).
/// - Fetches live closed historical bars via `MarketScannerCoordinator.fetchChartCandles` (zero mock data).
/// - Executes `WalkForwardReplayEngine.run(...)` off `@MainActor` with configurable fee/slippage bps.
/// - Renders pure SwiftUI `Canvas` equity curve (Strategy vs. Buy & Hold), Wilson 95% CI win rate,
///   drawdown/profit-factor/Sharpe/Sortino KPIs, and tappable simulated trades opening `FullScreenChartSheet`.
public struct WalkForwardStrategyLabSheet: View {
    @Bindable public var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedSymbol: String
    @State private var selectedTimeframe: Timeframe
    @State private var feeBps: Double
    @State private var slippageBps: Double
    @State private var isRunning: Bool = false
    @State private var loadError: String? = nil
    @State private var report: WalkForwardReplayReport? = nil
    @State private var loadedEntryCandles: [Candle] = []
    @State private var loadedProviderName: String = ""
    @State private var replayTask: Task<Void, Never>? = nil
    @State private var selectedReplayChart: WalkForwardReplayChartItem? = nil

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
        let assets = coordinator.settings.activeWatchlistAssets
        let initialAsset = assets.first ?? WatchlistDefaults.assets[0]
        let defaultTotalBps = initialAsset.marketClass.defaultRoundTripCostBps
        _selectedSymbol = State(initialValue: initialAsset.symbol)
        _selectedTimeframe = State(initialValue: coordinator.settings.payload.entryTimeframe)
        _feeBps = State(initialValue: (defaultTotalBps * 0.6).rounded())
        _slippageBps = State(initialValue: max(0.0, (defaultTotalBps - (defaultTotalBps * 0.6).rounded())))
    }

    private var availableAssets: [AssetDescriptor] {
        let active = coordinator.settings.activeWatchlistAssets
        return active.isEmpty ? WatchlistDefaults.assets : active
    }

    private var selectedAsset: AssetDescriptor {
        availableAssets.first(where: { $0.symbol == selectedSymbol })
            ?? WatchlistDefaults.descriptor(for: selectedSymbol)
            ?? availableAssets[0]
    }

    private var kpiColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)]
        }
        return [
            GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
            GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
        ]
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    configurationCard

                    if let error = loadError {
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(theme.negative)
                                .accessibilityHidden(true)
                            Text(error)
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(DesignTokens.Spacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            theme.negative.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                        )
                    }

                    if let report {
                        resultsSection(report: report)
                    } else if !isRunning && loadError == nil {
                        emptyPromptCard
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.top, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.xl)
            }
            .themedCanvasBackground()
            .navigationTitle("Walk-Forward Strategy Lab")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: selectedSymbol) { _, _ in
                let defaultTotal = selectedAsset.marketClass.defaultRoundTripCostBps
                let feeDefault = (defaultTotal * 0.6).rounded()
                feeBps = feeDefault
                slippageBps = max(0.0, defaultTotal - feeDefault)
            }
            .onDisappear {
                replayTask?.cancel()
                replayTask = nil
                isRunning = false
            }
            .sheet(item: $selectedReplayChart) { item in
                FullScreenChartSheet(
                    replayContext: item.context,
                    coordinator: coordinator
                )
                .environment(\.designTheme, theme)
            }
        }
    }

    // MARK: - Configuration Controls Card

    private var configurationCard: some View {
        let totalCostBps = feeBps + slippageBps
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Causal Replay Parameters")
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Text("Uses your active strategy rules on real closed historical candles (up to 500 bars) with non-overlapping 1R position sizing.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Symbol")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                Picker("Symbol", selection: $selectedSymbol) {
                    ForEach(availableAssets) { asset in
                        Text("\(asset.symbol) · \(asset.marketClass.displayName)").tag(asset.symbol)
                    }
                }
                .pickerStyle(.menu)
                .tint(theme.accent)
                .disabled(isRunning)
            }
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)

            Picker("Timeframe", selection: $selectedTimeframe) {
                ForEach(Timeframe.allCases, id: \.self) { tf in
                    Text(tf.displayLabel).tag(tf)
                }
            }
            .pickerStyle(.segmented)
            .disabled(isRunning)

            Divider().overlay(theme.hairline)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack {
                    Text("Exchange Fees")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    Text(String(format: "%.1f bps", feeBps))
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                }
                Slider(value: $feeBps, in: 0...40, step: 0.5)
                    .tint(theme.accent)
                    .disabled(isRunning)
                    .accessibilityLabel("Exchange fees in basis points")

                HStack {
                    Text("Estimated Slippage")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    Text(String(format: "%.1f bps", slippageBps))
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                }
                Slider(value: $slippageBps, in: 0...40, step: 0.5)
                    .tint(theme.accent)
                    .disabled(isRunning)
                    .accessibilityLabel("Estimated slippage in basis points")

                HStack {
                    Text("Combined Round-Trip Friction")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                    Spacer()
                    Text(String(format: "%.1f bps", totalCostBps))
                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                        .foregroundStyle(theme.accent)
                }
            }

            Button {
                if isRunning {
                    replayTask?.cancel()
                    replayTask = nil
                    isRunning = false
                } else {
                    startWalkForwardReplay()
                }
            } label: {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    if isRunning {
                        ProgressView()
                            .tint(theme.onAccent)
                            .controlSize(.small)
                        Text("Running Causal Replay… (Tap to Cancel)")
                    } else {
                        Image(systemName: "play.fill")
                            .accessibilityHidden(true)
                        Text("Run Walk-Forward Replay")
                    }
                }
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.onAccent)
                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .background(
                    isRunning ? theme.warning : theme.accent,
                    in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                )
            }
            .buttonStyle(.plain)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private var emptyPromptCard: some View {
        VStack(spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "waveform.path.ecg.rectangle")
                .font(.title)
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            Text("Ready for Causal Simulation")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
            Text("Select any watchlist symbol, timeframe, and fee/slippage budget, then tap Run Walk-Forward Replay to test your active rules bar-by-bar with zero lookahead.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding(DesignTokens.Spacing.xl)
        .frame(maxWidth: .infinity)
        .contentCardSurface()
    }

    // MARK: - Results Section

    @ViewBuilder
    private func resultsSection(report: WalkForwardReplayReport) -> some View {
        let wins = report.calibration.tp1Hits + report.calibration.tp2Hits
        let totalResolved = report.calibration.resolvedSignals
        let validExposurePercent: Int? = report.exposureFraction.flatMap { frac in
            frac.isFinite ? Int((min(1.0, max(0.0, frac)) * 100.0).rounded()) : nil
        }
        let validTStat: Double? = report.expectancyTStat.flatMap { $0.isFinite ? $0 : nil }
        let sampleConfidenceText: String? = report.sampleConfidenceLabel.flatMap { text in
            text.isEmpty ? nil : text
        }
        let drawdownSubtitle: String = {
            guard totalResolved > 0 else { return "No closed trades" }
            if let tStat = validTStat {
                return String(format: "Avg %+.2fR · t=%.2f", report.calibration.expectancyR, tStat)
            }
            return String(format: "Avg %+.2fR / trade", report.calibration.expectancyR)
        }()

        // 1. Win Rate & Coverage Card
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(report.symbol) · \(report.timeframe.displayLabel) Replay")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Text("\(report.barsEvaluated) bars · \(String(format: "%.1f bps", report.roundTripCostBps))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text("\(report.symbol) · \(report.timeframe.displayLabel) Replay")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Text("\(report.barsEvaluated) bars · \(String(format: "%.1f bps", report.roundTripCostBps))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }
            }

            WinRateBadgeView(wins: wins, totalResolved: totalResolved, compact: false)

            if sampleConfidenceText != nil || validExposurePercent != nil {
                ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xs) {
                    if let confidenceLabel = sampleConfidenceText {
                        let style = sampleConfidenceVisual(
                            totalResolved: totalResolved,
                            expectancyTStat: validTStat
                        )
                        replayTelemetryBadge(
                            text: confidenceLabel,
                            icon: style.icon,
                            foreground: style.foreground,
                            fill: style.fill
                        )
                    }

                    if let exposurePct = validExposurePercent {
                        replayTelemetryBadge(
                            text: "Exposure \(exposurePct)%",
                            icon: "timer",
                            foreground: theme.textSecondary,
                            fill: theme.surfaceElevated
                        )
                    }
                }
            }

            Text("\(report.strongSignalsEmitted) strong signal\(report.strongSignalsEmitted == 1 ? "" : "s") · \(report.trapsDetected) trap\(report.trapsDetected == 1 ? "" : "s") · \(report.calibration.notFilledCount) unfilled · \(report.calibration.invalidatedCount) invalidated")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()

        // 2. Strategy Metrics KPI Grid
        LazyVGrid(columns: kpiColumns, spacing: DesignTokens.Spacing.sm) {
            kpiCard(
                title: "Strategy Net Return",
                value: String(format: "%+.2f%%", report.strategyNetReturnPercent),
                subtitle: String(format: "Buy & Hold %+.2f%%", report.buyAndHoldReturnPercent),
                tint: report.strategyNetReturnPercent >= 0 ? theme.positive : theme.negative
            )
            kpiCard(
                title: "Max Drawdown",
                value: String(format: "-%.2f%%", report.maxDrawdownPercent),
                subtitle: drawdownSubtitle,
                tint: report.maxDrawdownPercent <= 5.0 ? theme.positive : (report.maxDrawdownPercent <= 12.0 ? theme.warning : theme.negative)
            )
            kpiCard(
                title: "Profit Factor",
                value: report.profitFactor.map { String(format: "%.2f", $0) } ?? "—",
                subtitle: report.fillRatePercent.map { String(format: "Fill rate %.0f%%", $0) } ?? "Fill rate —",
                tint: (report.profitFactor ?? 0) >= 1.25 ? theme.positive : theme.textPrimary
            )
            kpiCard(
                title: "Sharpe / Sortino",
                value: "\(report.sharpeRatio.map { String(format: "%.2f", $0) } ?? "—") / \(report.sortinoRatio.map { String(format: "%.2f", $0) } ?? "—")",
                subtitle: "Exposure-adjusted",
                tint: theme.accent
            )
        }

        // 3. Pure SwiftUI Canvas Equity Curve (Strategy vs. Buy & Hold)
        if report.equityCurve.count >= 2 {
            equityCurveCard(curve: report.equityCurve, report: report)
        }

        // 4. Simulated Trades List (Tap -> FullScreenChartSheet Replay)
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack {
                Text("Simulated Trades (\(report.trades.count))")
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                if !report.trades.isEmpty {
                    Text("Tap to inspect chart")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                }
            }

            if report.trades.isEmpty {
                Text("No Strong Signals satisfied your active rules during this \(report.barsEvaluated)-bar window.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                LazyVStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(report.trades) { trade in
                        replayTradeRow(trade, report: report)
                    }
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private func sampleConfidenceVisual(
        totalResolved: Int,
        expectancyTStat: Double?
    ) -> (icon: String, foreground: Color, fill: Color) {
        if totalResolved >= 30, let tStat = expectancyTStat, tStat >= 2.0 {
            return ("checkmark.seal.fill", theme.positive, theme.positive.opacity(0.14))
        }
        if totalResolved < 15 {
            return ("exclamationmark.triangle.fill", theme.warning, theme.warning.opacity(0.14))
        }
        return ("chart.bar.doc.horizontal", theme.textSecondary, theme.surfaceElevated)
    }

    private func replayTelemetryBadge(
        text: String,
        icon: String,
        foreground: Color,
        fill: Color
    ) -> some View {
        Label(text, systemImage: icon)
            .font(DesignTokens.Typography.compactValue.weight(.semibold))
            .foregroundStyle(foreground)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(fill, in: Capsule())
    }

    private func kpiCard(
        title: String,
        value: String,
        subtitle: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
            Text(value)
                .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
        .accessibilityElement(children: .combine)
    }

    private func equityCurveCard(
        curve: [ReplayEquityPoint],
        report: WalkForwardReplayReport
    ) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                Text("Equity Curve (100 Base)")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer()
                HStack(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: 4) {
                        Circle().fill(theme.accent).frame(width: 6, height: 6)
                        Text("Strategy")
                    }
                    HStack(spacing: 4) {
                        Rectangle().fill(theme.textTertiary).frame(width: 10, height: 2)
                        Text("B&H")
                    }
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
            }

            Canvas(opaque: false, colorMode: .linear, rendersAsynchronously: false) { context, size in
                drawEquityCanvas(context: &context, size: size, curve: curve)
            }
            .frame(height: 180)
            .background(
                theme.surfaceElevated.opacity(0.6),
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(
                "Walk-forward equity curve for \(report.symbol) \(report.timeframe.displayLabel). Strategy net return \(String(format: "%+.2f", report.strategyNetReturnPercent)) percent versus buy and hold \(String(format: "%+.2f", report.buyAndHoldReturnPercent)) percent, maximum drawdown \(String(format: "%.2f", report.maxDrawdownPercent)) percent."
            )
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private func drawEquityCanvas(
        context: inout GraphicsContext,
        size: CGSize,
        curve: [ReplayEquityPoint]
    ) {
        guard curve.count >= 2 else { return }
        let leftPad: CGFloat = 42
        let rightPad: CGFloat = 10
        let topPad: CGFloat = 12
        let bottomPad: CGFloat = 14
        let plotW = max(20, size.width - leftPad - rightPad)
        let plotH = max(20, size.height - topPad - bottomPad)

        var minVal = 100.0
        var maxVal = 100.0
        for pt in curve {
            minVal = min(minVal, pt.strategyEquity, pt.buyAndHoldEquity)
            maxVal = max(maxVal, pt.strategyEquity, pt.buyAndHoldEquity)
        }
        let span = max(maxVal - minVal, 2.0)
        let lo = minVal - span * 0.10
        let hi = maxVal + span * 0.10
        let totalSpan = max(hi - lo, 1e-6)

        func xFor(_ idx: Int) -> CGFloat {
            leftPad + (CGFloat(idx) / CGFloat(max(1, curve.count - 1))) * plotW
        }
        func yFor(_ val: Double) -> CGFloat {
            topPad + (1.0 - CGFloat((val - lo) / totalSpan)) * plotH
        }

        // Baseline 100 reference line
        let baseY = yFor(100.0)
        var baseLine = Path()
        baseLine.move(to: CGPoint(x: leftPad, y: baseY))
        baseLine.addLine(to: CGPoint(x: leftPad + plotW, y: baseY))
        context.stroke(baseLine, with: .color(theme.chart.grid.color), style: StrokeStyle(lineWidth: 0.75, dash: [3, 3]))

        // Left Y labels (max, 100, min)
        for val in [hi, 100.0, lo] {
            let lbl = Text(String(format: "%.0f", val))
                .font(.system(size: 8.5, weight: .medium).monospacedDigit())
                .foregroundStyle(theme.textTertiary)
            context.draw(lbl, at: CGPoint(x: leftPad - 5, y: yFor(val)), anchor: .trailing)
        }

        // Buy & Hold dashed curve
        var bhPath = Path()
        for (i, pt) in curve.enumerated() {
            let p = CGPoint(x: xFor(i), y: yFor(pt.buyAndHoldEquity))
            if i == 0 { bhPath.move(to: p) } else { bhPath.addLine(to: p) }
        }
        context.stroke(
            bhPath,
            with: .color(theme.textTertiary.opacity(0.75)),
            style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
        )

        // Strategy equity curve + subtle area wash
        var stratPath = Path()
        var areaPath = Path()
        for (i, pt) in curve.enumerated() {
            let p = CGPoint(x: xFor(i), y: yFor(pt.strategyEquity))
            if i == 0 {
                stratPath.move(to: p)
                areaPath.move(to: CGPoint(x: p.x, y: baseY))
                areaPath.addLine(to: p)
            } else {
                stratPath.addLine(to: p)
                areaPath.addLine(to: p)
            }
        }
        let lastX = xFor(curve.count - 1)
        areaPath.addLine(to: CGPoint(x: lastX, y: baseY))
        areaPath.closeSubpath()

        context.fill(areaPath, with: .color(theme.accent.opacity(0.12)))
        context.stroke(stratPath, with: .color(theme.accent), lineWidth: 1.8)
    }

    private func replayTradeRow(_ trade: ReplayTradeSummary, report: WalkForwardReplayReport) -> some View {
        let isLong = (trade.direction == .long)
        let dirColor = theme.color(for: trade.direction)
        let statusTone: Color = {
            switch trade.status {
            case .hitTP1, .hitTP2: return theme.positive
            case .hitSL: return theme.negative
            case .invalidated: return theme.warning
            case .open, .pending, .notFilled, .expired: return theme.textSecondary
            }
        }()
        let statusText: String = {
            switch trade.status {
            case .hitTP2: return "TP2 WIN"
            case .hitTP1: return "TP1 WIN"
            case .hitSL: return "SL LOSS"
            case .notFilled: return "NOT FILLED"
            case .invalidated: return "INVALIDATED"
            case .expired: return "EXPIRED"
            case .open: return "OPEN"
            case .pending: return "PENDING"
            }
        }()
        let prec = ChartPricePrecision.resolve(
            symbol: report.symbol,
            marketClass: selectedAsset.marketClass,
            referencePrice: trade.entryPrice
        )
        let use24 = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone

        return Button {
            openTradeOnChart(trade: trade, report: report)
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Label(isLong ? "LONG" : "SHORT", systemImage: isLong ? "arrow.up.right" : "arrow.down.right")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(dirColor)
                        Text(statusText)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(statusTone)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(statusTone.opacity(0.14), in: Capsule())
                        Text(WinRateBadgeView.rawScoreLabel(trade.confidencePercent))
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Text("Entry \(prec.format(trade.entryPrice)) · \(TimeDisplayFormatter.formatDateTime(epochSeconds: trade.entryEpochSeconds, use24Hour: use24, useUTC: useUTC))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
                Text(String(format: "%+.2fR", trade.netRMultiple))
                    .font(DesignTokens.Typography.primaryValue)
                    .foregroundStyle(trade.netRMultiple > 0 ? theme.positive : (trade.netRMultiple < 0 ? theme.negative : theme.textSecondary))
                Image(systemName: "chevron.right")
                    .font(.caption)
                    .foregroundStyle(theme.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .background(
                theme.surfaceElevated,
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens simulated trade on interactive replay chart")
    }

    // MARK: - Actions

    private func startWalkForwardReplay() {
        let asset = selectedAsset
        let tf = selectedTimeframe
        let htf = AppSettingsStore.effectiveHTFTimeframe(
            for: tf,
            configured: coordinator.settings.payload.htfTimeframe
        )
        let config = coordinator.settings.buildEngineConfig(
            reliabilityWeights: coordinator.calibrationStore.currentReliabilityWeights()
        )
        let chosenFee = feeBps
        let chosenSlip = slippageBps

        replayTask?.cancel()
        isRunning = true
        loadError = nil

        replayTask = Task { @MainActor in
            defer {
                isRunning = false
                replayTask = nil
            }
            do {
                let entryResult = try await coordinator.fetchChartCandles(
                    symbol: asset.symbol,
                    timeframe: tf,
                    limit: 500
                )
                guard !Task.isCancelled else { return }
                guard entryResult.candles.count >= 55 else {
                    loadError = "Insufficient closed history for \(asset.symbol) \(tf.displayLabel) (\(entryResult.candles.count) bars returned; need at least 55 closed bars)."
                    report = nil
                    return
                }

                let htfCandles: [Candle]
                if htf != tf {
                    let htfRes = try? await coordinator.fetchChartCandles(
                        symbol: asset.symbol,
                        timeframe: htf,
                        limit: 300
                    )
                    htfCandles = htfRes?.candles ?? []
                } else {
                    htfCandles = []
                }
                guard !Task.isCancelled else { return }

                let entryCandles = entryResult.candles
                let computed = await Task.detached(priority: .userInitiated) {
                    WalkForwardReplayEngine.run(
                        asset: asset,
                        entryCandles: entryCandles,
                        htfCandles: htfCandles,
                        timeframe: tf,
                        htfTimeframe: htf,
                        config: config,
                        feeBps: chosenFee,
                        slippageBps: chosenSlip
                    )
                }.value

                guard !Task.isCancelled else { return }
                loadedEntryCandles = entryCandles
                loadedProviderName = entryResult.providerName
                report = computed
            } catch is CancellationError {
                return
            } catch {
                loadError = SecretRedactor.redact(error.localizedDescription)
                report = nil
            }
        }
    }

    private func openTradeOnChart(trade: ReplayTradeSummary, report: WalkForwardReplayReport) {
        let asset = selectedAsset
        let riskDist = abs(trade.entryPrice - trade.stopLoss)
        let r1Dist = abs(trade.tp1 - trade.entryPrice)
        let r2Dist = abs(trade.tp2 - trade.entryPrice)
        let safeMid = max(trade.entryPrice, 1e-9)
        let safeRisk = max(riskDist, 1e-9)
        let hasDistinctTP2 = abs(trade.tp2 - trade.tp1) > max(safeMid * 1e-6, 1e-9)

        let levels = TradeLevels(
            entryLow: trade.entryPrice,
            entryHigh: trade.entryPrice,
            entryMid: trade.entryPrice,
            stopLoss: trade.stopLoss,
            tp1: trade.tp1,
            tp2: trade.tp2,
            riskPercent: (riskDist / safeMid) * 100.0,
            reward1Percent: (r1Dist / safeMid) * 100.0,
            reward2Percent: (r2Dist / safeMid) * 100.0,
            riskRewardRatio: r1Dist / safeRisk,
            tp2RiskRewardRatio: r2Dist / safeRisk,
            isTP2Enabled: hasDistinctTP2
        )

        let ledgerStatus: TradeLedgerStatus = {
            switch trade.status {
            case .pending: return .pending
            case .open: return .open
            case .hitTP1: return .tp1Win
            case .hitTP2: return .tp2Win
            case .hitSL: return .slLoss
            case .expired: return .expired
            case .notFilled: return .notFilled
            case .invalidated: return .invalidated
            }
        }()

        let item = StrategyTradeItem(
            fingerprint: "wf_\(trade.id)",
            symbol: report.symbol,
            displayName: asset.displayName,
            marketClass: asset.marketClass,
            timeframe: report.timeframe,
            direction: trade.direction,
            category: .strongSignal,
            confidencePercent: trade.confidencePercent,
            levels: levels,
            status: ledgerStatus,
            netRMultiple: trade.netRMultiple,
            dataProvider: loadedProviderName.isEmpty ? "Walk-Forward Replay" : loadedProviderName,
            entryEpochSeconds: trade.entryEpochSeconds,
            exitEpochSeconds: trade.exitEpochSeconds,
            alignedStrategyIDs: [],
            sourceSignal: nil
        )

        let context = TradeReplayContext(
            trade: item,
            initialCandles: loadedEntryCandles,
            providerName: loadedProviderName.isEmpty ? "Walk-Forward Replay" : loadedProviderName
        )
        selectedReplayChart = WalkForwardReplayChartItem(context: context)
    }
}
