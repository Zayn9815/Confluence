import SwiftUI
import SignalEngine

public enum StatsSubTab: String, CaseIterable, Identifiable {
    case calibration = "Calibration"
    case journal = "Journal"
    case scalpJournal = "Scalp"
    public var id: String { rawValue }
}

public struct StatsCalibrationTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme
    @State private var activeTab: StatsSubTab = .calibration

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    public var body: some View {
        let headline = coordinator.headlineCalibrationSummary
        let custom = coordinator.calibrationSummary
        let ofEdge = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: coordinator.journalCoordinator.allEntries)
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

        NavigationStack {
            VStack(spacing: DesignTokens.Spacing.sm) {
                SapphireScreenHeader(
                    systemImage: activeTab == .calibration ? "slider.horizontal.3" : (activeTab == .journal ? "book.closed.fill" : "bolt.fill"),
                    title: activeTab == .scalpJournal ? "Scalp Journal" : (activeTab == .journal ? "Signal Journal" : "Calibration Stats"),
                    subtitle: activeTab == .calibration ? "Causal Win-Rate & Brier Calibration" : "Automatic Closed-Bar Tracking"
                ) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        NavigationLink {
                            SignalRulesSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(
                                    Circle()
                                        .fill(
                                            LinearGradient(
                                                colors: [
                                                    Color.white.opacity(0.16),
                                                    Color(hex: ObsidianSapphireHex.sapphireAccent, opacity: 0.14),
                                                    Color(hex: ObsidianSapphireHex.cardBottom, opacity: 0.34)
                                                ],
                                                startPoint: .topLeading,
                                                endPoint: .bottomTrailing
                                            )
                                        )
                                )
                                .liquidGlassControl(.regular, in: Circle(), interactive: true)
                                .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Win-Rate and Signal Rules")

                        NotificationBellButton(
                            unreadCount: coordinator.unreadNotificationCount,
                            palette: palette
                        ) {
                            coordinator.isNotificationInboxPresented = true
                        }
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .padding(.top, DesignTokens.Spacing.sm)

                SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        ForEach(StatsSubTab.allCases) { tab in
                            let isSelected = (activeTab == tab)
                            Button {
                                guard activeTab != tab else { return }
                                withAnimation(DesignTokens.Motion.quick) {
                                    activeTab = tab
                                }
                            } label: {
                                Text(tab.rawValue)
                                    .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                    .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                    .frame(maxWidth: .infinity, minHeight: 36)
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

                if activeTab == .journal {
                    TradeJournalView(coordinator: coordinator, palette: palette, scope: .main)
                } else if activeTab == .scalpJournal {
                    TradeJournalView(coordinator: coordinator, palette: palette, scope: .scalp)
                } else {
                    ScrollView {
                        LazyVStack(spacing: DesignTokens.Spacing.md) {
                            // 1. Fixed 2x2 Headline KPI Grid (Win Rate + Wilson 95% CI, Closed Trades, Avg R, Brier Score)
                            LazyVGrid(
                                columns: [
                                    GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
                                    GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
                                ],
                                spacing: DesignTokens.Spacing.sm
                            ) {
                                headlineWinRateKPICard(
                                    summary: headline,
                                    accent: headline.resolvedSignals > 0
                                        ? (headline.winRate >= 0.5 ? theme.positive : theme.negative)
                                        : theme.accent
                                )
                                kpiCard(
                                    title: "Closed Trades",
                                    icon: "checkmark.seal",
                                    value: "\(headline.resolvedSignals)",
                                    sub: "\(headline.tp1Hits + headline.tp2Hits)W / \(headline.slHits)L · \(headline.openCount) Open",
                                    accent: theme.textPrimary
                                )
                                kpiCard(
                                    title: "Avg Realized R:R",
                                    icon: "arrow.up.right.square",
                                    value: headline.resolvedSignals > 0 ? String(format: "%+.2fR", headline.expectancyR) : "—",
                                    sub: "Net of cost bps · Filled Strong",
                                    accent: headline.resolvedSignals > 0
                                        ? (headline.expectancyR >= 0 ? theme.positive : theme.negative)
                                        : theme.textSecondary
                                )
                                kpiCard(
                                    title: "Brier Score",
                                    icon: "gauge.with.dots.needle.67percent",
                                    value: headline.resolvedSignals > 0 ? String(format: "%.3f", headline.brierScore) : "—",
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
                                strengthBuckets: coordinator.strengthBuckets,
                                palette: palette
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
                                        Text(custom.resolvedSignals > 0 ? String(format: "%.1f%%", custom.winRate * 100.0) : "—")
                                            .font(DesignTokens.Typography.sectionTitle.monospacedDigit())
                                            .foregroundStyle(custom.winRate >= 0.5 ? theme.positive : theme.negative)
                                        if let ci = custom.winRateCI {
                                            Text("95% CI \(ci.formattedSummary)")
                                                .font(DesignTokens.Typography.compactValue)
                                                .foregroundStyle(theme.textSecondary)
                                        }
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
                                        Text(filterConfig.summarySubtitle)
                                            .font(DesignTokens.Typography.caption)
                                            .foregroundStyle(theme.accent)
                                            .lineLimit(1)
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
                                                    coordinator: coordinator,
                                                    palette: palette
                                                )
                                            } label: {
                                                let rateColor = item.winRate >= 0.5 ? theme.positive : theme.negative
                                                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                                    HStack(spacing: DesignTokens.Spacing.sm) {
                                                        VStack(alignment: .leading, spacing: 2) {
                                                            Text(prettyName)
                                                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                                                .foregroundStyle(theme.textPrimary)
                                                                .lineLimit(1)
                                                            let ciText = item.winRateCI.map { " · CI \($0.percentRangeLabel)" } ?? ""
                                                            Text("\(item.wins)/\(item.totalResolved) wins (n=\(item.totalResolved))\(ciText)")
                                                                .font(DesignTokens.Typography.compactValue)
                                                                .foregroundStyle(theme.textTertiary)
                                                                .lineLimit(1)
                                                        }
                                                        Spacer(minLength: DesignTokens.Spacing.xs)
                                                        VStack(alignment: .trailing, spacing: 2) {
                                                            Text(String(format: "%.1f%%", item.winRate * 100.0))
                                                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                                                .foregroundStyle(rateColor)
                                                            Text(String(format: "%+.2fR", item.expectancyR))
                                                                .font(DesignTokens.Typography.compactValue)
                                                                .foregroundStyle(item.expectancyR >= 0 ? theme.accent : theme.negative)
                                                        }
                                                        Image(systemName: "chevron.right")
                                                            .font(DesignTokens.Typography.caption)
                                                            .foregroundStyle(theme.textTertiary)
                                                            .accessibilityHidden(true)
                                                    }

                                                    ProgressView(value: min(max(item.winRate, 0), 1))
                                                        .progressViewStyle(.linear)
                                                        .tint(rateColor)
                                                        .scaleEffect(x: 1, y: 0.65, anchor: .center)
                                                        .accessibilityHidden(true)
                                                }
                                                .padding(.horizontal, DesignTokens.Spacing.sm)
                                                .padding(.vertical, DesignTokens.Spacing.xs)
                                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                                .background(
                                                    theme.surfaceElevated,
                                                    in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                                )
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                                                        .strokeBorder(theme.hairline, lineWidth: 0.5)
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
                                Text("Asset Class Breakdown")
                                    .font(DesignTokens.Typography.primaryLabel)
                                    .foregroundStyle(theme.textPrimary)

                                ForEach(MarketClass.allCases, id: \.self) { market in
                                    let mStat = headline.marketStats[market]
                                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                        HStack {
                                            Text(market.displayName)
                                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                                .foregroundStyle(theme.textPrimary)
                                            Spacer()
                                            if let stat = mStat {
                                                VStack(alignment: .trailing, spacing: 2) {
                                                    Text(String(format: "%.1f%%", stat.winRate * 100.0))
                                                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                                        .foregroundStyle(stat.winRate >= 0.5 ? theme.positive : theme.negative)
                                                    let ciText = stat.winRateCI.map { "\($0.percentRangeLabel) · " } ?? ""
                                                    Text("\(ciText)n=\(stat.resolvedCount)")
                                                        .font(DesignTokens.Typography.compactValue)
                                                        .foregroundStyle(theme.textTertiary)
                                                }
                                            } else {
                                                Text("Awaiting outcomes")
                                                    .font(DesignTokens.Typography.caption)
                                                    .foregroundStyle(theme.textTertiary)
                                            }
                                        }
                                        if let stat = mStat {
                                            ProgressView(value: min(max(stat.winRate, 0), 1))
                                                .progressViewStyle(.linear)
                                                .tint(stat.winRate >= 0.5 ? theme.positive : theme.negative)
                                                .scaleEffect(x: 1, y: 0.65, anchor: .center)
                                                .accessibilityHidden(true)
                                        }
                                    }
                                    .padding(.vertical, DesignTokens.Spacing.xxs)
                                }
                            }
                            .padding(DesignTokens.Spacing.md)
                            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.lg)
                        .padding(.top, DesignTokens.Spacing.xs)
                        .padding(.bottom, DesignTokens.Spacing.xxl)
                    }
                }
            }
            .themedCanvasBackground(isTabRoot: true)
            .toolbar(.hidden, for: .navigationBar)
            .onChange(of: coordinator.requestedStatsSubTab, initial: true) { _, target in
                guard let target else { return }
                switch target {
                case 2: activeTab = .scalpJournal
                case 1: activeTab = .journal
                default: activeTab = .calibration
                }
                coordinator.requestedStatsSubTab = nil
            }
        }
    }

    // MARK: - Sub-Cards

    private func orderFlowEdgeCard(_ edge: CryptoOrderFlowEdgeDelta) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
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

            HStack(spacing: DesignTokens.Spacing.xs) {
                ofSliceTile("OF Aligned", stat: edge.aligned, accent: theme.positive)
                ofSliceTile("OF Conflict", stat: edge.conflicting, accent: theme.negative)
                ofSliceTile("OF Off", stat: edge.off, accent: theme.textSecondary)
            }

            if let wrDelta = edge.winRateDeltaAlignedVsConflicting {
                let rDeltaStr = edge.avgRDeltaAlignedVsConflicting.map { String(format: " (%+.2fR)", $0) } ?? ""
                Text(String(format: "Aligned vs. Conflicting edge: %+.1f%% win rate%@", wrDelta * 100.0, rDeltaStr))
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(wrDelta >= 0 ? theme.positive : theme.negative)
            } else {
                Text("Tracks whether live Crypto Order Flow alignment improves realized win rate once resolved crypto setups accumulate.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    private func ofSliceTile(_ title: String, stat: WinRateSliceStat, accent: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
            Text(stat.totalResolved > 0 ? String(format: "%.1f%%", stat.winRate * 100.0) : "—")
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(stat.totalResolved > 0 ? accent : theme.textTertiary)
            Text("n=\(stat.totalResolved)")
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textTertiary)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.traySurface, in: shape)
        .overlay(shape.strokeBorder(theme.hairline, lineWidth: 0.75))
    }

    private func headlineWinRateKPICard(summary: CalibrationSummary, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Text("WIN RATE")
                    .font(DesignTokens.Typography.caption.weight(.bold))
                    .tracking(0.5)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.accentGlow)
                    .accessibilityHidden(true)
            }

            Text(summary.resolvedSignals > 0 ? String(format: "%.1f%%", summary.winRate * 100.0) : "—")
                .font(.title.weight(.bold).monospacedDigit())
                .foregroundStyle(summary.resolvedSignals > 0 && summary.winRate >= 0.5 ? theme.positive : theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            VStack(alignment: .leading, spacing: 2) {
                if let ci = summary.winRateCI {
                    Text("95% CI: \(ci.percentRangeLabel)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                } else {
                    Text("Awaiting filled trades")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
                Text("Strong · TP1/TP2 · Filled")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.accentGlow)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }

    private func kpiCard(title: String, icon: String, value: String, sub: String, accent: Color) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Text(title.uppercased())
                    .font(DesignTokens.Typography.caption.weight(.bold))
                    .tracking(0.5)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                Spacer(minLength: 0)
                Image(systemName: icon)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
            }

            Text(value)
                .font(.title.weight(.bold).monospacedDigit())
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.78)

            Text(sub)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
    }
}
