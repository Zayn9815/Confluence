import SwiftUI
import SignalEngine

public enum StatsSubTab: String, CaseIterable, Identifiable {
    case calibration = "Calibration"
    case journal = "Journal"
    public var id: String { rawValue }
}

public struct StatsCalibrationTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var activeTab: StatsSubTab = .calibration
    @State private var cachedOrderFlowEdge: CryptoOrderFlowEdgeDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: [])

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private func refreshOrderFlowEdgeCache() {
        cachedOrderFlowEdge = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: coordinator.journalCoordinator.allEntries)
    }

    public var body: some View {
        let headline = coordinator.headlineCalibrationSummary
        let custom = coordinator.calibrationSummary
        let ofEdge = cachedOrderFlowEdge
        let filterConfig = coordinator.settings.buildCalibrationFilterConfig()
        let hasCustomFilterDiff = (
            filterConfig.winDefinition != CalibrationFilterConfig.headlineFixed.winDefinition ||
            filterConfig.categoryScope != CalibrationFilterConfig.headlineFixed.categoryScope ||
            filterConfig.minimumConfidencePercent > 0 ||
            filterConfig.minimumRiskReward > 0
        )

        let customBreakdownSub: String = {
            if filterConfig.winDefinition == .tp2Only {
                if custom.tp1PartialsExcluded > 0 {
                    return "\(custom.tp2Hits) Target 2 · \(custom.slHits) Stop loss (\(custom.tp1PartialsExcluded) Target 1 Partial)"
                }
                return "\(custom.tp2Hits) Target 2 · \(custom.slHits) Stop loss"
            }
            return "\(custom.tp1Hits) Target 1 · \(custom.tp2Hits) Target 2 · \(custom.slHits) Stop loss"
        }()

        let kpiColumns: [GridItem] = dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)]
            : [
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
            ]

        NavigationStack {
            VStack(spacing: 0) {
                Picker("Stats Mode", selection: $activeTab) {
                    ForEach(StatsSubTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)

                if activeTab == .journal {
                    TradeJournalView(coordinator: coordinator)
                } else {
                    ScrollView {
                        VStack(spacing: DesignTokens.Spacing.md) {
                            // Scope Clarity Header for Headline KPIs
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Headline Calibration")
                                    .font(DesignTokens.Typography.primaryLabel)
                                    .foregroundStyle(theme.textPrimary)
                                Text("Closed-Bar Passive Audit · Net of Cost · Strong Filled v1.4+")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, DesignTokens.Spacing.xxs)

                            // 1. Fixed 2x2 Headline KPI Grid (Win Rate + Wilson 95% CI, Closed Trades, Avg R, Brier Score)
                            LazyVGrid(columns: kpiColumns, spacing: DesignTokens.Spacing.sm) {
                                headlineWinRateKPICard(summary: headline)
                                kpiCard(
                                    title: "Closed Trades",
                                    value: "\(headline.resolvedSignals)",
                                    sub: "\(headline.tp1Hits + headline.tp2Hits)W / \(headline.slHits)L · \(headline.openCount) Open",
                                    accent: theme.textPrimary
                                )
                                kpiCard(
                                    title: "Avg Realized R:R",
                                    value: headline.resolvedSignals > 0 ? String(format: "%+.2fR", headline.expectancyR) : "—",
                                    sub: "Net of cost bps · Filled Strong",
                                    accent: headline.resolvedSignals > 0
                                        ? (headline.expectancyR >= 0 ? theme.positive : theme.negative)
                                        : theme.textSecondary
                                )
                                kpiCard(
                                    title: "Brier Score",
                                    value: headline.effectiveBrierScore.map { String(format: "%.3f", $0) } ?? "—",
                                    sub: headline.isCalibrationActive
                                        ? "Platt active (n=\(headline.calibrationSampleCount))"
                                        : "Raw score (\(headline.calibrationSampleCount)/\(ConfidenceCalibrator.minimumSamples))",
                                    accent: theme.accent
                                )
                            }

                            // 2. 3-Bucket Comparison + Score Strength Buckets
                            WinRateBreakdownView(
                                journalSectionStats: coordinator.journalSectionStats,
                                originStats: coordinator.originWinRates,
                                strengthBuckets: coordinator.strengthBuckets
                            )

                            // 3. Crypto Order Flow Edge Delta
                            orderFlowEdgeCard(ofEdge)

                            // 4. Fill Lifecycle & Legacy Transparency Strip
                            if headline.notFilledCount > 0 || headline.invalidatedCount > 0 || headline.openCount > 0 || headline.legacyExcludedCount > 0 {
                                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                                    HStack(spacing: DesignTokens.Spacing.xs) {
                                        Label("Fill Lifecycle Transparency", systemImage: "checkmark.shield")
                                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                                            .foregroundStyle(theme.textPrimary)
                                        Spacer()
                                        if headline.openCount > 0 {
                                            Text("\(headline.openCount) Open")
                                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                                .foregroundStyle(theme.accent)
                                        }
                                    }
                                    Text("Not filled: \(headline.notFilledCount) · Invalidated before fill: \(headline.invalidatedCount) (excluded from Win Rate denominator)")
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textSecondary)
                                    if headline.legacyExcludedCount > 0 {
                                        Text("Excludes \(headline.legacyExcludedCount) pre-v1.4 legacy-immediate-fill trade(s) from the headline Win Rate.")
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.warning)
                                    }
                                }
                                .padding(DesignTokens.Spacing.md)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                            }

                            // 5. Optional Custom View (Filtered) Card
                            if hasCustomFilterDiff {
                                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                                    HStack {
                                        Text("Custom View (Filtered)")
                                            .font(DesignTokens.Typography.caption.weight(.semibold))
                                            .foregroundStyle(theme.accent)
                                        Spacer()
                                        Text(filterConfig.summarySubtitle)
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.textSecondary)
                                            .lineLimit(1)
                                    }
                                    HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xs) {
                                        WinRateBadgeView(
                                            winRatePercent: custom.winRate * 100.0,
                                            resolvedCount: custom.resolvedSignals,
                                            confidenceInterval: custom.winRateCI,
                                            compact: false
                                        )
                                        Spacer()
                                        Text(custom.resolvedSignals > 0 ? String(format: "%+.2fR", custom.expectancyR) : "—")
                                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                            .foregroundStyle(custom.expectancyR >= 0 ? theme.accent : theme.negative)
                                    }
                                    Text("\(customBreakdownSub) · Headline record above remains fixed to Strong · TP1/TP2 · Filled v1.4+.")
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.textTertiary)
                                }
                                .padding(DesignTokens.Spacing.md)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                            }

                            // 6. Interactive Strategy Performance -> StrategyTradesView
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                                HStack(alignment: .firstTextBaseline) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Strategy Performance")
                                            .font(DesignTokens.Typography.primaryLabel)
                                            .foregroundStyle(theme.textPrimary)
                                        Text("Closed-Bar Passive Audit · \(filterConfig.summarySubtitle)")
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.accent)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                    if !custom.strategyRankings.isEmpty {
                                        Text("Tap to replay")
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.textTertiary)
                                    }
                                }

                                if custom.strategyRankings.isEmpty {
                                    Text("No resolved passive outcomes match yet. Signals must first touch their Entry Zone within the fill window, then hit TP1, TP2, or SL on subsequent closed bars.")
                                        .font(DesignTokens.Typography.secondary)
                                        .foregroundStyle(theme.textSecondary)
                                } else {
                                    VStack(spacing: DesignTokens.Spacing.xs) {
                                        ForEach(custom.strategyRankings) { item in
                                            let prettyName = StrategyID.displayName(forRawKey: item.strategyId)
                                            NavigationLink {
                                                StrategyTradesView(
                                                    strategyId: item.strategyId,
                                                    displayName: prettyName,
                                                    coordinator: coordinator
                                                )
                                            } label: {
                                                HStack(spacing: DesignTokens.Spacing.sm) {
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(prettyName)
                                                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                                                            .foregroundStyle(theme.textPrimary)
                                                            .lineLimit(1)
                                                        WinRateBadgeView(
                                                            wins: item.wins,
                                                            totalResolved: item.totalResolved,
                                                            compact: true
                                                        )
                                                    }
                                                    Spacer(minLength: DesignTokens.Spacing.xs)
                                                    Text(String(format: "%+.2fR", item.expectancyR))
                                                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                                        .foregroundStyle(item.expectancyR >= 0 ? theme.accent : theme.negative)
                                                    Image(systemName: "chevron.right")
                                                        .font(DesignTokens.Typography.caption)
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
                                        }
                                    }
                                }
                            }
                            .padding(DesignTokens.Spacing.md)
                            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                            // 7. Asset Class Breakdown
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Asset Class Breakdown")
                                        .font(DesignTokens.Typography.primaryLabel)
                                        .foregroundStyle(theme.textPrimary)
                                    Text("Closed-Bar Passive Audit · Net of Cost")
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.textSecondary)
                                }

                                ForEach(MarketClass.allCases, id: \.self) { market in
                                    let mStat = headline.marketStats[market]
                                    Group {
                                        if dynamicTypeSize.isAccessibilitySize {
                                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                                Text(market.displayName)
                                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                                    .foregroundStyle(theme.textPrimary)
                                                if let stat = mStat {
                                                    WinRateBadgeView(
                                                        wins: stat.wins,
                                                        totalResolved: stat.resolvedCount,
                                                        compact: true
                                                    )
                                                } else {
                                                    Text("Awaiting outcomes")
                                                        .font(DesignTokens.Typography.caption)
                                                        .foregroundStyle(theme.textTertiary)
                                                }
                                            }
                                        } else {
                                            HStack {
                                                Text(market.displayName)
                                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                                    .foregroundStyle(theme.textPrimary)
                                                Spacer()
                                                if let stat = mStat {
                                                    WinRateBadgeView(
                                                        wins: stat.wins,
                                                        totalResolved: stat.resolvedCount,
                                                        compact: true
                                                    )
                                                } else {
                                                    Text("Awaiting outcomes")
                                                        .font(DesignTokens.Typography.caption)
                                                        .foregroundStyle(theme.textTertiary)
                                                }
                                            }
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.vertical, DesignTokens.Spacing.xxs)
                                    .accessibilityElement(children: .combine)
                                }
                            }
                            .padding(DesignTokens.Spacing.md)
                            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .padding(.top, DesignTokens.Spacing.xs)
                        .padding(.bottom, DesignTokens.Spacing.lg)
                    }
                }
            }
            .themedCanvasBackground()
            .onAppear { refreshOrderFlowEdgeCache() }
            .onChange(of: coordinator.journalCoordinator.journalMutationVersion) { _, _ in
                refreshOrderFlowEdgeCache()
            }
            .onChange(of: coordinator.journalCoordinator.allEntries.count) { _, _ in
                refreshOrderFlowEdgeCache()
            }
            .navigationTitle(activeTab == .journal ? "Signal Journal" : "Calibration Stats")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SignalRulesSettingsView(coordinator: coordinator)
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("Win-Rate and Signal Rules")
                }

                ToolbarItem(placement: .topBarTrailing) {
                    NotificationBellButton(
                        unreadCount: coordinator.unreadNotificationCount
                    ) {
                        coordinator.isNotificationInboxPresented = true
                    }
                }
            }
        }
    }

    // MARK: - Sub-Cards

    private func orderFlowEdgeCard(_ edge: CryptoOrderFlowEdgeDelta) -> some View {
        let tiles = Group {
            ofSliceTile("OF Aligned", stat: edge.aligned, accent: theme.positive)
            if edge.neutral.totalResolved > 0 {
                ofSliceTile("OF Mixed", stat: edge.neutral, accent: theme.accent)
            }
            ofSliceTile("OF Conflict", stat: edge.conflicting, accent: theme.negative)
            ofSliceTile("OF Off", stat: edge.off, accent: theme.textSecondary)
        }

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text("Crypto Order Flow Edge")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    if edge.isLowConfidence {
                        Text("Low Sample (<30)")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.warning)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(theme.warning.opacity(0.14), in: Capsule())
                    }
                }
                Text("Automatic Live-Tracked Journal · Closed-Bar Strong Crypto · Last 500 Closed")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: DesignTokens.Spacing.xs) {
                    tiles
                }
            } else if edge.neutral.totalResolved > 0 {
                LazyVGrid(
                    columns: [
                        GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
                        GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
                    ],
                    spacing: DesignTokens.Spacing.xs
                ) {
                    tiles
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    tiles
                }
            }

            if let wrDelta = edge.winRateDeltaAlignedVsConflicting {
                let rDeltaStr = edge.avgRDeltaAlignedVsConflicting.map { String(format: " (%+.2fR)", $0) } ?? ""
                let diffCIStr: String = {
                    if let lo = edge.differenceCI95Low, let hi = edge.differenceCI95High, lo.isFinite, hi.isFinite {
                        return String(format: " · 95% CI [%+.0f%%, %+.0f%%]", lo * 100.0, hi * 100.0)
                    }
                    return ""
                }()
                Text(String(format: "Aligned vs. Conflicting edge: %+.1f%% win rate%@%@", wrDelta * 100.0, rDeltaStr, diffCIStr))
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(wrDelta >= 0 ? theme.positive : theme.negative)
            } else {
                Text("Tracks whether live Crypto Order Flow alignment improves realized win rate once resolved crypto setups accumulate.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textTertiary)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func ofSliceTile(_ title: String, stat: WinRateSliceStat, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(stat.totalResolved > 0 ? accent : theme.textSecondary)
                .lineLimit(1)
            WinRateBadgeView(
                wins: stat.wins,
                totalResolved: stat.totalResolved,
                compact: true
            )
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .combine)
    }

    private func headlineWinRateKPICard(summary: CalibrationSummary) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text("Win Rate")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
            WinRateBadgeView(
                winRatePercent: summary.winRate * 100.0,
                resolvedCount: summary.resolvedSignals,
                confidenceInterval: summary.winRateCI,
                compact: false
            )
            Text("Strong · TP1/TP2 · Filled")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.accent)
                .lineLimit(1)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .accessibilityElement(children: .combine)
    }

    private func kpiCard(title: String, value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
            Text(value)
                .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                .foregroundStyle(accent)
            Text(sub)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .accessibilityElement(children: .combine)
    }
}
