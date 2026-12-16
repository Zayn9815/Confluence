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

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var scope: StrategyTradeScope = .counted
    @State private var filter: StrategyTradeFilter = .all
    @State private var replayContext: TradeReplayContext? = nil
    @State private var loadingTradeId: String? = nil
    @State private var replayLoadTask: Task<Void, Never>? = nil
    @State private var cachedTradesByFilter: [StrategyTradeFilter: [StrategyTradeItem]] = [:]
    @State private var cachedTabCounts: [StrategyTradeFilter: Int] = [:]
    @State private var cachedBreakdown: StrategyDiagnosticBreakdown? = nil

    public init(
        strategyId: String,
        displayName: String,
        coordinator: MarketScannerCoordinator
    ) {
        self.strategyId = strategyId
        self.displayName = displayName
        self.coordinator = coordinator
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

    private func reloadCachedTrades() {
        let scopeFilter = activeScopeFilter
        let allTrades = coordinator.trades(forStrategyId: strategyId, filter: scopeFilter)
        var wins: [StrategyTradeItem] = []
        var losses: [StrategyTradeItem] = []
        var open: [StrategyTradeItem] = []
        var other: [StrategyTradeItem] = []
        wins.reserveCapacity(allTrades.count)
        losses.reserveCapacity(allTrades.count)

        for trade in allTrades {
            if isCountedWin(trade.status, under: scopeFilter) {
                wins.append(trade)
            } else if trade.status.isLoss {
                losses.append(trade)
            } else if trade.status.isActive {
                open.append(trade)
            } else {
                other.append(trade)
            }
        }

        cachedTradesByFilter = [
            .all: allTrades,
            .wins: wins,
            .losses: losses,
            .open: open,
            .other: other
        ]
        cachedTabCounts = [
            .all: allTrades.count,
            .wins: wins.count,
            .losses: losses.count,
            .open: open.count,
            .other: other.count
        ]
        cachedBreakdown = coordinator.strategyBreakdown(forStrategyId: strategyId, filter: scopeFilter)
    }

    public var body: some View {
        let scopeFilter = activeScopeFilter
        let filteredTrades = cachedTradesByFilter[filter] ?? []
        let breakdown = cachedBreakdown

        VStack(spacing: 0) {
            // Scope Selector (Counted vs. All Signals) — keeps header & list 100% synchronized
            Picker("Scope", selection: $scope) {
                Text("Counted (\(configuredFilter.categoryScope.shortLabel))").tag(StrategyTradeScope.counted)
                Text("All Signals").tag(StrategyTradeScope.allSignals)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.top, DesignTokens.Spacing.xs)
            .padding(.bottom, DesignTokens.Spacing.xs)
            .background(theme.surface)
            .onAppear { reloadCachedTrades() }
            .onDisappear {
                replayLoadTask?.cancel()
                replayLoadTask = nil
                loadingTradeId = nil
            }
            .onChange(of: scope) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.calibrationSummary.resolvedSignals) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.tradeLedgerVersion) { _, _ in reloadCachedTrades() }
            .onChange(of: coordinator.journalCoordinator.journalMutationVersion) { _, _ in reloadCachedTrades() }
            .onChange(of: configuredFilter) { _, _ in reloadCachedTrades() }

            if let stats = breakdown {
                strategySummaryHeader(stats, scopeSubtitle: scopeFilter.summarySubtitle)
                Divider().overlay(theme.hairline)
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "info.circle")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                    Text("No resolved filled trades yet under \(scopeFilter.summarySubtitle).")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(theme.surface)
                Divider().overlay(theme.hairline)
            }

            // Filter Chips (44pt invisible hit targets, O(1) precomputed counts)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(StrategyTradeFilter.allCases) { tab in
                        let isSelected = (filter == tab)
                        let tabCount = cachedTabCounts[tab] ?? 0
                        Button {
                            filter = tab
                        } label: {
                            Text("\(tab.rawValue) (\(tabCount))")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(isSelected ? theme.onAccent : theme.textSecondary)
                                .lineLimit(1)
                                .compactPillChrome(fill: isSelected ? theme.accent : theme.surfaceElevated)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xxs)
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
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.top, DesignTokens.Spacing.xxs)
                    .padding(.bottom, DesignTokens.Spacing.lg)
                }
            }
        }
        .themedCanvasBackground()
        .navigationTitle(displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: replaySheetBinding) { wrapper in
            FullScreenChartSheet(
                replayContext: wrapper.context,
                coordinator: coordinator
            )
            .environment(\.designTheme, theme)
        }
    }

    private var replaySheetBinding: Binding<ReplaySheetWrapper?> {
        Binding(
            get: { replayContext.map { ReplaySheetWrapper(context: $0) } },
            set: { if $0 == nil { replayContext = nil } }
        )
    }

    private func strategySummaryHeader(_ s: StrategyDiagnosticBreakdown, scopeSubtitle: String) -> some View {
        let gridColumns: [GridItem] = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)]
            : [
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
            ]

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Text("Scope: \(scopeSubtitle)")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
                .lineLimit(2)

            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("WIN RATE (95% CI)")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textTertiary)
                    WinRateBadgeView(
                        wins: s.wins,
                        totalResolved: s.wins + s.losses,
                        compact: true
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                statPill("EXPECTANCY", String(format: "%+.2fR", s.expectancyR), s.expectancyR >= 0 ? theme.accent : theme.negative)
                statPill("RECORD", "\(s.wins)W / \(s.losses)L", theme.textPrimary)
                statPill("BRIER", String(format: "%.3f", s.brierContribution), theme.accent)
            }

            if !s.bestPairs.isEmpty || !s.worstPairs.isEmpty {
                ConfluenceFlowLayout(horizontalSpacing: DesignTokens.Spacing.xs, verticalSpacing: DesignTokens.Spacing.xxs) {
                    if !s.bestPairs.isEmpty {
                        Text("Best: \(s.bestPairs.joined(separator: ", "))")
                            .foregroundStyle(theme.positive)
                    }
                    if !s.worstPairs.isEmpty {
                        Text("Weak: \(s.worstPairs.joined(separator: ", "))")
                            .foregroundStyle(theme.negative)
                    }
                }
                .font(DesignTokens.Typography.caption.weight(.medium))
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .background(theme.surface)
    }

    private func statPill(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func categoryTagSpec(for category: SignalCategory) -> (label: String, color: Color) {
        switch category {
        case .strongSignal: return ("Strong", theme.accent)
        case .trapAlert: return ("Trap", theme.warning)
        case .weakSignal: return ("Filtered", theme.textSecondary)
        }
    }

    private func directionIcon(_ direction: TradeDirection) -> String {
        switch direction {
        case .long: return "arrow.up.right"
        case .short: return "arrow.down.right"
        case .neutral: return "minus"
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
        let dirColor = theme.color(for: trade.direction)
        let dirIcon = directionIcon(trade.direction)
        let isLoading = (loadingTradeId == trade.fingerprint)

        return Button {
            guard loadingTradeId == nil else { return }
            loadingTradeId = trade.fingerprint
            replayLoadTask?.cancel()
            replayLoadTask = Task {
                let ctx = await coordinator.loadTradeReplayContext(for: trade)
                guard !Task.isCancelled else { return }
                loadingTradeId = nil
                replayContext = ctx
            }
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(trade.symbol)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Text(trade.timeframe.displayLabel)
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(theme.surfaceElevated, in: Capsule())
                    Label(trade.direction.rawValue.uppercased(), systemImage: dirIcon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(dirColor)
                        .lineLimit(1)
                    Text(categoryTag.label)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(categoryTag.color)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(categoryTag.color.opacity(0.14), in: Capsule())
                    Spacer(minLength: DesignTokens.Spacing.xxs)

                    Text(trade.status.rawValue)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(outcomeColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(outcomeColor.opacity(0.15), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                }

                // Price levels row (dynamic precision; adapts to 2x2 grid at AX3+)
                let levelsContent = Group {
                    levelPair("ENTRY", prec.format(trade.levels.entryMid), theme.accent)
                    levelPair("SL", prec.format(trade.levels.stopLoss), theme.negative)
                    levelPair("TP1", prec.format(trade.levels.tp1), theme.positive)
                    if trade.levels.isTP2Enabled {
                        levelPair("TP2", prec.format(trade.levels.tp2), theme.positive)
                    }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
                            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
                        ],
                        alignment: .leading,
                        spacing: DesignTokens.Spacing.xs
                    ) {
                        levelsContent
                    }
                } else {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        levelsContent
                    }
                }

                // Dedicated timestamps line (prevents 390pt crowding with R & Replay button)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("In \(formatUTC(trade.entryEpochSeconds))")
                    if let ex = trade.exitEpochSeconds {
                        Text("→ Out \(formatUTC(ex))")
                    }
                }
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)

                // Footer: Net R, Raw Score (no %), Replay cue
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(String(format: "%+.2fR", trade.netRMultiple))
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(trade.netRMultiple >= 0 ? theme.positive : theme.negative)
                    Text("· \(WinRateBadgeView.rawScoreLabel(trade.confidencePercent))")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    if isLoading {
                        ProgressView().controlSize(.mini)
                    } else {
                        Label("Replay", systemImage: "play.circle.fill")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens interactive chart replay for this setup")
    }

    private func levelPair(_ label: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(color)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusColor(_ status: TradeLedgerStatus) -> Color {
        switch status {
        case .tp1Win, .tp2Win: return theme.positive
        case .slLoss: return theme.negative
        case .open: return theme.accent
        case .pending: return theme.textSecondary
        case .invalidated: return theme.warning
        case .notFilled, .expired: return theme.textTertiary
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
