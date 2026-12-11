import SwiftUI
import SignalEngine

public enum StrategyTradeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case wins = "Wins"
    case losses = "Losses"
    case open = "Open"
    case other = "Other"

    public var id: String { rawValue }
}

public enum StrategyTradeScope: String, CaseIterable, Identifiable {
    case counted = "Counted"
    case allSignals = "All Signals"

    public var id: String { rawValue }
}

/// Interactive drill-down screen opened when tapping any row in `Strategy Reliability Ranking`.
/// Lists recorded trades containing that strategy under either the exact Calibration Filter scope
/// (`Counted`, matching the Strategy Performance row 1:1) or `All Signals`, with synchronized header stats.
public struct StrategyTradesView: View {
    public let strategyId: String
    public let displayName: String
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette

    @State private var scope: StrategyTradeScope = .counted
    @State private var filter: StrategyTradeFilter = .all
    @State private var replayContext: TradeReplayContext? = nil
    @State private var loadingTradeId: String? = nil
    @State private var cachedTrades: [StrategyTradeItem] = []
    @State private var cachedBreakdown: StrategyDiagnosticBreakdown? = nil

    public init(
        strategyId: String,
        displayName: String,
        coordinator: MarketScannerCoordinator,
        palette: ConfluencePalette
    ) {
        self.strategyId = strategyId
        self.displayName = displayName
        self.coordinator = coordinator
        self.palette = palette
    }

    private var configuredFilter: CalibrationFilterConfig {
        coordinator.settings.buildCalibrationFilterConfig()
    }

    private var activeScopeFilter: CalibrationFilterConfig {
        switch scope {
        case .counted:
            return configuredFilter
        case .allSignals:
            return CalibrationFilterConfig(
                winDefinition: configuredFilter.winDefinition,
                categoryScope: .allEvaluated,
                minimumConfidencePercent: 0.0,
                minimumRiskReward: 0.0,
                excludeLegacyImmediateFill: true
            )
        }
    }

    private func isCountedWin(_ status: TradeLedgerStatus, under cfg: CalibrationFilterConfig) -> Bool {
        switch cfg.winDefinition {
        case .tp1OrTp2: return status == .tp1Win || status == .tp2Win
        case .tp2Only: return status == .tp2Win
        }
    }

    private func matchesChip(_ trade: StrategyTradeItem, tab: StrategyTradeFilter, under cfg: CalibrationFilterConfig) -> Bool {
        switch tab {
        case .all:
            return true
        case .wins:
            return isCountedWin(trade.status, under: cfg)
        case .losses:
            return trade.status.isLoss
        case .open:
            return trade.status.isActive
        case .other:
            return !isCountedWin(trade.status, under: cfg) && !trade.status.isLoss && !trade.status.isActive
        }
    }

    private func reloadCachedTrades() {
        let scopeFilter = activeScopeFilter
        cachedTrades = coordinator.trades(forStrategyId: strategyId, filter: scopeFilter)
        cachedBreakdown = coordinator.strategyBreakdown(forStrategyId: strategyId, filter: scopeFilter)
    }

    public var body: some View {
        let scopeFilter = activeScopeFilter
        let allTrades = cachedTrades
        let filteredTrades = allTrades.filter { matchesChip($0, tab: filter, under: scopeFilter) }
        let breakdown = cachedBreakdown
        let winCount = allTrades.filter { matchesChip($0, tab: .wins, under: scopeFilter) }.count
        let lossCount = allTrades.filter { matchesChip($0, tab: .losses, under: scopeFilter) }.count
        let openCount = allTrades.filter { matchesChip($0, tab: .open, under: scopeFilter) }.count
        let otherCount = allTrades.filter { matchesChip($0, tab: .other, under: scopeFilter) }.count

        VStack(spacing: DesignTokens.Spacing.xs) {
            // Scope Selector (Counted vs. All Signals) — keeps header & list 100% synchronized
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(StrategyTradeScope.allCases) { s in
                        let isSelected = (scope == s)
                        Button {
                            scope = s
                        } label: {
                            Text(s == .counted ? "Counted (\(configuredFilter.categoryScope.shortLabel))" : "All Signals")
                                .font(DesignTokens.Typography.caption.weight(isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? .white : palette.secondaryInk)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .frame(maxWidth: .infinity, minHeight: 34)
                                .sapphireActivePill(isSelected: isSelected)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(DesignTokens.Spacing.xxs)
                .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            }
            .padding(.horizontal, DesignTokens.Spacing.lg)
            .padding(.top, DesignTokens.Spacing.xs)
            .onAppear { reloadCachedTrades() }
            .onChange(of: scope) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.calibrationSummary.resolvedSignals) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.tradeLedgerVersion) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.journalCoordinator.journalMutationVersion) { _, _ in reloadCachedTrades() }
            .onChange(of: configuredFilter) { _, _ in reloadCachedTrades() }

            if let stats = breakdown {
                strategySummaryHeader(stats, scopeSubtitle: scopeFilter.summarySubtitle)
                    .padding(.horizontal, DesignTokens.Spacing.lg)
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(.caption)
                        .foregroundStyle(palette.champagneGold)
                    Text("No resolved filled trades yet under \(scopeFilter.summarySubtitle).")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                }
                .padding(DesignTokens.Spacing.md)
                .sapphireGlassCard(cornerRadius: DesignTokens.Radius.inner)
                .padding(.horizontal, DesignTokens.Spacing.lg)
            }

            // Filter Chips (Wins + Losses + Open + Other == All)
            ScrollView(.horizontal, showsIndicators: false) {
                SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        ForEach(StrategyTradeFilter.allCases) { tab in
                            let isSelected = (filter == tab)
                            let tabCount: Int = {
                                switch tab {
                                case .all: return allTrades.count
                                case .wins: return winCount
                                case .losses: return lossCount
                                case .open: return openCount
                                case .other: return otherCount
                                }
                            }()
                            SapphireFilterPillButton(
                                title: "\(tab.rawValue) (\(tabCount))",
                                isSelected: isSelected
                            ) {
                                filter = tab
                            }
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
            }

            if filteredTrades.isEmpty {
                ContentUnavailableView(
                    "No \(filter.rawValue) Trades",
                    systemImage: "chart.line.uptrend.xyaxis",
                    description: Text("No recorded setups match \(scopeFilter.summarySubtitle) in this filter for \(displayName).")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: DesignTokens.Spacing.sm) {
                        ForEach(filteredTrades) { trade in
                            tradeCard(trade)
                        }
                    }
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .padding(.top, DesignTokens.Spacing.xxs)
                    .padding(.bottom, DesignTokens.Spacing.xxl)
                }
            }
        }
        .themedCanvasBackground()
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: replaySheetBinding) { wrapper in
            FullScreenChartSheet(
                replayContext: wrapper.context,
                palette: palette,
                coordinator: coordinator
            )
        }
    }

    private var replaySheetBinding: Binding<ReplaySheetWrapper?> {
        Binding(
            get: { replayContext.map { ReplaySheetWrapper(context: $0) } },
            set: { if $0 == nil { replayContext = nil } }
        )
    }

    private func strategySummaryHeader(_ s: StrategyDiagnosticBreakdown, scopeSubtitle: String) -> some View {
        let wrText: String = {
            let pct = String(format: "%.1f%%", s.winRate * 100.0)
            if let ci = s.winRateCI {
                return "\(pct) (\(ci.percentRangeLabel))"
            }
            return pct
        }()
        return VStack(alignment: .leading, spacing: 8) {
            Text("Scope: \(scopeSubtitle)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(palette.champagneGold)
                .lineLimit(1)

            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: 10),
                    GridItem(.flexible(), spacing: 10)
                ],
                spacing: 8
            ) {
                statPill("WIN RATE (95% CI)", wrText, s.winRate >= 0.5 ? palette.longEmerald : palette.shortCrimson)
                statPill("EXPECTANCY", String(format: "%+.2fR", s.expectancyR), s.expectancyR >= 0 ? palette.champagneGold : palette.shortCrimson)
                statPill("RECORD", "\(s.wins)W / \(s.losses)L", palette.primaryInk)
                statPill("BRIER", String(format: "%.3f", s.brierContribution), palette.champagneGold)
            }
            if !s.bestPairs.isEmpty || !s.worstPairs.isEmpty {
                ConfluenceFlowLayout(horizontalSpacing: 8, verticalSpacing: 4) {
                    if !s.bestPairs.isEmpty {
                        Text("Best: \(s.bestPairs.joined(separator: ", "))")
                            .foregroundStyle(palette.longEmerald)
                    }
                    if !s.worstPairs.isEmpty {
                        Text("Weak: \(s.worstPairs.joined(separator: ", "))")
                            .foregroundStyle(palette.shortCrimson)
                    }
                }
                .font(.caption2.weight(.medium))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.surface)
    }

    private func statPill(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(palette.tertiaryInk)
            Text(value)
                .font(.caption.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func categoryTagSpec(for category: SignalCategory) -> (label: String, color: Color) {
        switch category {
        case .strongSignal: return ("Strong", palette.champagneGold)
        case .trapAlert: return ("Trap", palette.trapAmber)
        case .weakSignal: return ("Filtered", palette.secondaryInk)
        }
    }

    private func tradeCard(_ trade: StrategyTradeItem) -> some View {
        let prec = ChartPricePrecision.resolve(
            symbol: trade.symbol,
            marketClass: trade.marketClass,
            referencePrice: trade.levels.entryMid
        )
        let outcomeColor = statusColor(trade.status)
        let categoryTag = categoryTagSpec(for: trade.category)
        let isLoading = (loadingTradeId == trade.fingerprint)

        return Button {
            guard loadingTradeId == nil else { return }
            loadingTradeId = trade.fingerprint
            Task {
                let ctx = await coordinator.loadTradeReplayContext(for: trade)
                loadingTradeId = nil
                replayContext = ctx
            }
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(trade.symbol)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Text(trade.timeframe.displayLabel)
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(palette.elevatedSurface, in: Capsule())
                    Text(trade.direction.rawValue.uppercased())
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(trade.direction == .long ? palette.longEmerald : palette.shortCrimson)
                    Text(categoryTag.label)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(categoryTag.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(categoryTag.color.opacity(0.14), in: Capsule())
                    Spacer(minLength: 4)

                    Text(trade.status.rawValue)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(outcomeColor)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(outcomeColor.opacity(0.15), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }

                // Price levels row (dynamic precision)
                HStack(spacing: 10) {
                    levelPair("ENTRY", prec.format(trade.levels.entryMid), palette.champagneGold)
                    levelPair("SL", prec.format(trade.levels.stopLoss), palette.shortCrimson)
                    levelPair("TP1", prec.format(trade.levels.tp1), palette.longEmerald)
                    if trade.levels.isTP2Enabled {
                        levelPair("TP2", prec.format(trade.levels.tp2), palette.longEmerald)
                    }
                }

                // Dedicated timestamps line (prevents 390pt crowding with R & Replay button)
                HStack(spacing: 6) {
                    Text("In \(formatUTC(trade.entryEpochSeconds))")
                    if let ex = trade.exitEpochSeconds {
                        Text("→ Out \(formatUTC(ex))")
                    }
                }
                .font(.caption2.monospacedDigit())
                .foregroundStyle(palette.tertiaryInk)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

                // Footer: Net R, Score, Replay cue
                HStack(spacing: 8) {
                    Text(String(format: "%+.2fR", trade.netRMultiple))
                        .font(.caption.weight(.bold).monospacedDigit())
                        .foregroundStyle(trade.netRMultiple >= 0 ? palette.longEmerald : palette.shortCrimson)
                    Text("· Score \(Int(trade.confidencePercent.rounded()))%")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                    Spacer()
                    if isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Replay", systemImage: "play.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.champagneGold)
                    }
                }
            }
            .padding(12)
            .institutionalCard(palette: palette, accentBorder: outcomeColor.opacity(0.35))
        }
        .buttonStyle(.plain)
    }

    private func levelPair(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(label)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
            Text(value)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(palette.primaryInk)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusColor(_ status: TradeLedgerStatus) -> Color {
        switch status {
        case .tp1Win, .tp2Win: return palette.longEmerald
        case .slLoss: return palette.shortCrimson
        case .open: return palette.champagneGold
        case .pending: return palette.secondaryInk
        case .invalidated: return palette.trapAmber
        case .notFilled, .expired: return palette.tertiaryInk
        }
    }

    private func formatUTC(_ epoch: TimeInterval) -> String {
        TimeDisplayFormatter.formatCompactStamp(
            epochSeconds: epoch,
            use24Hour: coordinator.settings.payload.use24HourTime,
            useUTC: coordinator.settings.payload.useUTCTimeZone
        )
    }
}

private struct ReplaySheetWrapper: Identifiable {
    let id: String
    let context: TradeReplayContext

    init(context: TradeReplayContext) {
        self.id = context.trade.fingerprint
        self.context = context
    }
}
