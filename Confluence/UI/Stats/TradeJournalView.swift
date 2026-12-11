import SwiftUI
import SignalEngine

public enum JournalFilterTab: String, CaseIterable, Identifiable {
    case all = "All"
    case open = "Live"
    case wins = "Wins"
    case losses = "Losses"
    case expired = "Expired"
    public var id: String { rawValue }
}

// MARK: - Isolated Live Tick Metrics Leaf (Zero Parent Card Re-evaluation on Ticks)

private struct JournalLiveMetricsLeafView: View {
    let entry: TrackedJournalTrade
    let journalCoordinator: SignalJournalCoordinator
    let precision: ChartPricePrecision

    @Environment(\.designTheme) private var theme

    var body: some View {
        let tick = entry.status.isOpen ? journalCoordinator.liveTickSlot(for: entry.id).metrics : nil
        let price = tick?.price ?? entry.currentPrice
        let pct = tick?.pnlPercent ?? entry.livePnLPercent
        let rMult: Double = entry.status.isOpen
            ? (tick?.rMultiple ?? entry.liveRMultiple)
            : (entry.realizedR ?? entry.liveRMultiple)
        let isPositive = rMult >= 0
        let tone = entry.status == .pending
            ? theme.textSecondary
            : (isPositive ? theme.positive : theme.negative)

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(entry.status.isOpen ? "Live \(precision.format(price))" : "Last \(precision.format(price))")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                if entry.status == .pending {
                    Text("Waiting for entry fill")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textTertiary)
                } else if entry.status == .expired {
                    Text("0.00R · Unfilled")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                } else {
                    Text("\(String(format: "%+.2fR", rMult)) · \(String(format: "%+.2f%%", pct))")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(tone)
                }
            }

            levelProgressTrack(currentPrice: price, isPositive: isPositive)
        }
    }

    private func levelProgressTrack(currentPrice: Double, isPositive: Bool) -> some View {
        let farTarget = entry.hasDistinctTP2 ? entry.target2 : entry.target1
        let minP = min(entry.stopLoss, farTarget)
        let maxP = max(entry.stopLoss, farTarget)
        let span = max(maxP - minP, 1e-9)

        func normalized(_ p: Double) -> Double {
            let raw = entry.direction == .short
                ? (maxP - p) / span
                : (p - minP) / span
            return min(1.0, max(0.0, raw))
        }

        let entryFrac = normalized(entry.anchorEntryPrice)
        let tp1Frac = normalized(entry.target1)
        let liveFrac = normalized(currentPrice)

        return GeometryReader { geo in
            let w = max(1, geo.size.width)
            let fillStart = min(entryFrac, liveFrac) * w
            let fillWidth = max(3, abs(liveFrac - entryFrac) * w)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(theme.hairline)
                    .frame(height: 5)
                if entry.status != .pending && entry.status != .expired {
                    Capsule()
                        .fill(isPositive ? theme.positive : theme.negative)
                        .frame(width: fillWidth, height: 5)
                        .offset(x: fillStart)
                }
                Rectangle()
                    .fill(theme.accent)
                    .frame(width: 2, height: 10)
                    .offset(x: max(0, min(w - 2, entryFrac * w)))
                if entry.hasDistinctTP2 {
                    Rectangle()
                        .fill(theme.positive)
                        .frame(width: 2, height: 10)
                        .offset(x: max(0, min(w - 2, tp1Frac * w)))
                }
                Circle()
                    .fill(entry.status == .pending ? theme.textSecondary : (isPositive ? theme.positive : theme.negative))
                    .frame(width: 8, height: 8)
                    .offset(x: max(0, min(w - 8, liveFrac * w - 4)))
            }
        }
        .frame(height: 10)
    }
}

// MARK: - 100% Automatic 3-Section Live Signal Journal View

/// 100% Automatic 3-Section Signal Journal (`Strong Signals` | `Weak & Filtered` | `Trap Alerts`).
/// Zero manual entry buttons, battery-safe <= 2 Hz live tracking, solid iOS 27 semantic surfaces.
public struct TradeJournalView: View {
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette
    public let scope: JournalStorageScope

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedSection: JournalSection = .strongSignals
    @State private var statusFilter: JournalFilterTab = .all
    @State private var selectedEntry: TrackedJournalTrade? = nil
    @State private var orderFlowPayload: OrderFlowSheetPayload? = nil
    @State private var preparedCSVURL: URL? = nil
    @State private var confirmClearScalpJournal: Bool = false
    @State private var scalpGradingMode: ScalpJournalGradingMode = .pureClose

    public init(
        coordinator: MarketScannerCoordinator,
        palette: ConfluencePalette,
        scope: JournalStorageScope = .main
    ) {
        self.coordinator = coordinator
        self.palette = palette
        self.scope = scope
    }

    private var activeJournal: SignalJournalCoordinator {
        scope == .scalp ? coordinator.scalpJournalCoordinator : coordinator.journalCoordinator
    }

    private var sectionEntries: [TrackedJournalTrade] {
        activeJournal.entries(for: selectedSection)
    }

    private var filteredEntries: [TrackedJournalTrade] {
        sectionEntries.filter { entry in
            switch statusFilter {
            case .all: return true
            case .open: return entry.status.isOpen
            case .wins: return entry.status.isCountedWin
            case .losses: return entry.status.isCountedLoss
            case .expired: return entry.status == .expired
            }
        }
    }

    public var body: some View {
        let journal = activeJournal
        let stat = journal.stat(for: selectedSection)
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone

        ScrollView {
            LazyVStack(spacing: DesignTokens.Spacing.md) {
                if scope == .scalp {
                    scalpDualModeNextCandleCard(journal: journal)
                    scalpHeadlineKPIGrid(journal: journal)
                    scalpPsychologyCard(summary: journal.scalpPsychology)
                }

                // 1. 3-Section Selector Bar (Floating Glass Capsule · 44pt targets)
                SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        ForEach(JournalSection.allCases) { section in
                            let isSelected = (selectedSection == section)
                            let secStat = journal.stat(for: section)
                            let totalCount = journal.entries(for: section).count
                            let liveBadge = secStat.liveCount + secStat.pendingCount
                            Button {
                                if reduceMotion {
                                    selectedSection = section
                                } else {
                                    withAnimation(DesignTokens.Motion.quick) {
                                        selectedSection = section
                                    }
                                }
                            } label: {
                                VStack(spacing: 2) {
                                    Text(shortSectionTitle(section))
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.85)
                                    Text(liveBadge > 0 ? "\(liveBadge) live · \(totalCount)" : "\(totalCount) total")
                                        .font(DesignTokens.Typography.compactValue)
                                        .opacity(isSelected ? 0.92 : 0.78)
                                        .lineLimit(1)
                                }
                                .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .sapphireActivePill(isSelected: isSelected)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                        }
                    }
                    .padding(DesignTokens.Spacing.xxs)
                    .liquidGlassControl(.regular, in: Capsule(), interactive: false)
                }

                // 2. Section Summary Strip (Live, Pending, Win Rate, Avg R)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    summaryCell("Live", "\(stat.liveCount)", theme.accent)
                    summaryCell("Pending", "\(stat.pendingCount)", theme.textSecondary)
                    summaryCell(
                        "Win Rate",
                        stat.totalResolved > 0 ? String(format: "%.1f%%", stat.winRate * 100.0) : "—",
                        stat.totalResolved > 0 ? (stat.winRate >= 0.5 ? theme.positive : theme.negative) : theme.textTertiary
                    )
                    summaryCell(
                        "Avg R",
                        stat.totalResolved > 0 ? String(format: "%+.2fR", stat.averageR) : "—",
                        stat.totalResolved > 0 ? (stat.averageR >= 0 ? theme.positive : theme.negative) : theme.textTertiary
                    )
                }
                .padding(DesignTokens.Spacing.md)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                // 3. Status Filter Chips + CSV/Clear (all ≥ 44pt height)
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            ForEach(JournalFilterTab.allCases) { tab in
                                let selected = (statusFilter == tab)
                                Button {
                                    statusFilter = tab
                                } label: {
                                    Text(tab.rawValue)
                                        .font(DesignTokens.Typography.caption.weight(.semibold))
                                        .foregroundStyle(selected ? theme.onAccent : theme.textSecondary)
                                        .compactPillChrome(fill: selected ? theme.accent : theme.surface)
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }

                    if scope == .scalp {
                        if !journal.allEntries.isEmpty {
                            Button {
                                confirmClearScalpJournal = true
                            } label: {
                                Label("Clear", systemImage: "trash")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.negative)
                                    .compactPillChrome(fill: theme.surface)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Clear Scalp Journal")
                        }
                    } else if !journal.allEntries.isEmpty {
                        if let csvURL = preparedCSVURL {
                            ShareLink(item: csvURL) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.onAccent)
                                    .compactPillChrome(fill: theme.accent)
                            }
                        } else {
                            Button {
                                preparedCSVURL = coordinator.exportJournalCSVURL()
                            } label: {
                                Label("CSV", systemImage: "square.and.arrow.up")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                    .compactPillChrome(fill: theme.surface)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 4. Automatic Tracked Signal Feed
                if filteredEntries.isEmpty {
                    VStack(spacing: DesignTokens.Spacing.sm) {
                        Image(systemName: scope == .scalp ? "bolt.shield" : "waveform.path.ecg.rectangle")
                            .font(.title)
                            .foregroundStyle(theme.accent)
                            .accessibilityHidden(true)
                        Text(sectionEntries.isEmpty
                             ? (scope == .scalp ? "No Scalp \(selectedSection.displayName) Logged Yet" : "No \(selectedSection.displayName) Logged Yet")
                             : "No \(statusFilter.rawValue) Entries")
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.center)
                        Text(
                            sectionEntries.isEmpty
                                ? (scope == .scalp
                                    ? "Run a scan on the Scalp Desk (1m, 3m, or 5m). Every scalp trade, Win %, R multiple, and tilt streak tracks automatically here — completely separate from your Main Journal."
                                    : "Confluence automatically records and tracks every scanned Strong Signal, Weak/Filtered setup, and Trap Alert live against market prices — zero manual entry required.")
                                : "No entries in \(selectedSection.displayName) match the \(statusFilter.rawValue) filter."
                        )
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)

                        if !sectionEntries.isEmpty && statusFilter != .all {
                            Button {
                                statusFilter = .all
                            } label: {
                                Text("Show All Entries")
                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                    .foregroundStyle(theme.onAccent)
                                    .padding(.horizontal, DesignTokens.Spacing.lg)
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                    .background(theme.accent, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(DesignTokens.Spacing.xl)
                    .frame(maxWidth: .infinity)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                } else {
                    LazyVStack(spacing: DesignTokens.Spacing.sm) {
                        ForEach(filteredEntries) { entry in
                            journalCard(entry, use24h: use24h, useUTC: useUTC)
                                .id(entry.id)
                        }
                    }
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.top, DesignTokens.Spacing.xs)
            .padding(.bottom, DesignTokens.Spacing.lg)
        }
        .themedCanvasBackground()
        .onAppear {
            coordinator.acquireActivePositionsLiveFeed()
        }
        .onChange(of: journal.allEntries.count) { _, _ in
            preparedCSVURL = nil
        }
        .confirmationDialog(
            "Clear Scalp Journal?",
            isPresented: $confirmClearScalpJournal,
            titleVisibility: .visible
        ) {
            Button("Clear Scalp Journal", role: .destructive) {
                coordinator.scalpJournalCoordinator.clearAllEntries()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Permanently clears all tracked scalp trades and scalp streak stats. Your Main Journal and Main Calibration history remain untouched.")
        }
        .sheet(item: $selectedEntry) { entry in
            JournalTradeDetailSheet(
                entry: entry,
                use24h: use24h,
                useUTC: useUTC,
                onOpenOrderFlow: { summary in
                    selectedEntry = nil
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(220))
                        orderFlowPayload = OrderFlowSheetPayload(
                            id: "journal_\(entry.id)",
                            symbol: entry.symbol,
                            timeframe: entry.timeframe,
                            direction: entry.direction,
                            summary: summary,
                            entry: entry.anchorEntryPrice,
                            stopLoss: entry.stopLoss,
                            target1: entry.target1,
                            target2: entry.hasDistinctTP2 ? entry.target2 : nil,
                            isHistoricalSnapshot: true
                        )
                    }
                }
            )
            .environment(\.designTheme, theme)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $orderFlowPayload) { payload in
            OrderFlowInsightSheet(
                payload: payload,
                palette: palette,
                use24HourTime: use24h,
                useUTCTimeZone: useUTC
            )
            .environment(\.designTheme, theme)
        }
    }

    // MARK: - Decluttered Journal Card (≤ 3 Data Points + Tap for Detail Sheet)

    private func journalCard(_ entry: TrackedJournalTrade, use24h: Bool, useUTC: Bool) -> some View {
        let prec = ChartPricePrecision.resolve(
            symbol: entry.symbol,
            marketClass: entry.assetClass,
            referencePrice: entry.anchorEntryPrice
        )
        let statusTone = statusColor(for: entry.status)
        let dirColor = directionColor(for: entry.direction)
        let dirIcon = entry.direction == .long ? "arrow.up.right" : (entry.direction == .short ? "arrow.down.right" : "minus")

        return Button {
            selectedEntry = entry
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                // Data Point 1: Symbol + Direction + Status
                HStack(spacing: DesignTokens.Spacing.xs) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(dirColor)
                        .frame(width: 3, height: 22)
                        .accessibilityHidden(true)

                    Text(entry.symbol)
                        .font(theme.sectionTitleFont)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)

                    Label(entry.direction.rawValue.uppercased(), systemImage: dirIcon)
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(dirColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(dirColor.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(dirColor.opacity(0.28), lineWidth: 0.5))

                    Text(entry.timeframe.displayLabel)
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Text(entry.status.badgeLabel)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(statusTone)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(statusTone.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(statusTone.opacity(0.28), lineWidth: 0.5))
                }

                // Data Point 2: Isolated Live Metrics & Progress Track
                JournalLiveMetricsLeafView(
                    entry: entry,
                    journalCoordinator: activeJournal,
                    precision: prec
                )

                // Data Point 3: Score + Timestamp Footer
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Score \(Int(entry.score.rounded()))")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.accent)

                    Text("·")
                        .foregroundStyle(theme.textTertiary)

                    Text(TimeDisplayFormatter.formatDateTime(epochSeconds: entry.createdAt, use24Hour: use24h, useUTC: useUTC))
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    if entry.isWinLocked {
                        Text("Win Locked")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.positive)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens journal trade levels and breakdown")
    }

    // MARK: - Isolated Scalp KPI & Scalp Psychology Subviews

    private func scalpDualModeNextCandleCard(journal: SignalJournalCoordinator) -> some View {
        let stats = journal.dualModeStats(for: scalpGradingMode)
        let fillRateLabel = stats.marginEmittedResolved > 0
            ? String(format: "%.0f%% (%d/%d)", stats.marginFillRate * 100.0, stats.marginFilledCount, stats.marginEmittedResolved)
            : "0/0"

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Next-Candle Performance")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Text("\(stats.totalRecords) tracked · \(scalpGradingMode.displayLabel) grading")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .monospacedDigit()
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
            }

            // Control-Layer Liquid Glass Segmented Toggle (Fixed Expiry | Spread-Adjusted)
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(ScalpJournalGradingMode.allCases) { mode in
                        let isSelected = (scalpGradingMode == mode)
                        Button {
                            if reduceMotion {
                                scalpGradingMode = mode
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    scalpGradingMode = mode
                                }
                            }
                        } label: {
                            Text(mode.displayLabel)
                                .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                .foregroundStyle(isSelected ? .white : theme.textSecondary)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .sapphireActivePill(isSelected: isSelected, style: .sapphireGlow)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(DesignTokens.Spacing.xxs)
                .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            }

            // 3 Solid-Surface KPI Tiles: Immediate Win %, Margin-Filled Win %, Margin Fill Rate %
            LazyVGrid(
                columns: [
                    GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
                    GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
                    GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
                ],
                spacing: DesignTokens.Spacing.xs
            ) {
                dualModeKPITile(
                    title: "Immediate Win %",
                    value: stats.immediateHitRate.displayLabel,
                    subtitle: "n=\(stats.immediateResolved)"
                )
                dualModeKPITile(
                    title: "Margin-Filled Win %",
                    value: stats.marginFilledHitRate.displayLabel,
                    subtitle: "n=\(stats.marginFilledCount)"
                )
                dualModeKPITile(
                    title: "Margin Fill Rate %",
                    value: fillRateLabel,
                    subtitle: "of \(stats.marginEmittedResolved) armed"
                )
            }
        }
        .padding(DesignTokens.Spacing.lg)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func dualModeKPITile(title: String, value: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(value)
                .font(DesignTokens.Typography.compactValue)
                .foregroundStyle(theme.textPrimary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(theme.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
    }

    private func scalpHeadlineKPIGrid(journal: SignalJournalCoordinator) -> some View {
        let strongStat = journal.stat(for: .strongSignals)
        let totalWins = journal.sectionStats.reduce(0) { $0 + $1.wins }
        let totalLosses = journal.sectionStats.reduce(0) { $0 + $1.losses }
        let totalResolved = totalWins + totalLosses
        let totalOpen = journal.sectionStats.reduce(0) { $0 + $1.liveCount + $1.pendingCount }
        let headlineStat = strongStat.totalResolved > 0 ? strongStat : JournalSectionStat(
            section: .strongSignals,
            title: "All Scalps",
            wins: totalWins,
            losses: totalLosses,
            liveCount: totalOpen,
            pendingCount: 0,
            expiredCount: 0,
            totalResolved: totalResolved,
            winRate: totalResolved > 0 ? Double(totalWins) / Double(totalResolved) : 0,
            winRateCI: totalResolved > 0 ? WilsonInterval.compute(wins: totalWins, total: totalResolved) : nil,
            averageR: strongStat.averageR
        )
        let winAccent = headlineStat.totalResolved > 0
            ? (headlineStat.winRate >= 0.5 ? theme.positive : theme.negative)
            : theme.accent
        let rAccent = headlineStat.totalResolved > 0
            ? (headlineStat.averageR >= 0 ? theme.positive : theme.negative)
            : theme.textSecondary

        return LazyVGrid(
            columns: [
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
                GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
            ],
            spacing: DesignTokens.Spacing.sm
        ) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Label("Scalp Win %", systemImage: "bolt.fill")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.accent)
                Text(headlineStat.totalResolved > 0 ? String(format: "%.1f%%", headlineStat.winRate * 100.0) : "—")
                    .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                    .foregroundStyle(winAccent)
                    .contentTransition(.numericText())
                if let ci = headlineStat.winRateCI {
                    Text("n=\(headlineStat.totalResolved) · CI \(ci.formattedSummary)")
                        .font(DesignTokens.Typography.caption.monospacedDigit())
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                } else {
                    Text("Isolated 1m–5m record")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card, accentBorder: winAccent.opacity(0.32))

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Label("Scalp Avg R", systemImage: "flame.fill")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                Text(headlineStat.totalResolved > 0 ? String(format: "%+.2fR", headlineStat.averageR) : "—")
                    .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                    .foregroundStyle(rAccent)
                    .contentTransition(.numericText())
                Text("\(totalWins)W / \(totalLosses)L · \(totalOpen) Active")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        }
    }

    private func scalpPsychologyCard(summary: ScalpPsychologySummary) -> some View {
        let tiltColor: Color = {
            switch summary.tiltState {
            case .calm: return theme.positive
            case .elevated: return theme.warning
            case .tiltWarning: return theme.negative
            }
        }()
        let tiltIcon: String = {
            switch summary.tiltState {
            case .calm: return "checkmark.shield.fill"
            case .elevated: return "exclamationmark.triangle.fill"
            case .tiltWarning: return "hand.raised.fill"
            }
        }()
        let streakText: String = {
            switch summary.currentStreakKind {
            case .none: return "—"
            case .win: return "\(summary.currentStreakCount)W"
            case .loss: return "\(summary.currentStreakCount)L"
            }
        }()
        let streakColor: Color = {
            switch summary.currentStreakKind {
            case .none: return theme.textSecondary
            case .win: return theme.positive
            case .loss: return theme.negative
            }
        }()

        return HStack(spacing: 0) {
            Rectangle()
                .fill(tiltColor)
                .frame(width: 4)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Label("Scalp Psychology & Tilt Guard", systemImage: "brain.head.profile")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    Label(summary.tiltState.badgeLabel, systemImage: tiltIcon)
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(tiltColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 3)
                        .background(tiltColor.opacity(0.14), in: Capsule())
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    summaryCell("Streak", streakText, streakColor)
                    summaryCell("Max Loss", "\(summary.maxLossStreak)L", summary.maxLossStreak >= 3 ? theme.negative : theme.textSecondary)
                    summaryCell("Pace (1h)", "\(summary.tradesLast60Minutes)", summary.tradesLast60Minutes >= 6 ? theme.warning : theme.accent)
                    summaryCell(
                        "Last 10",
                        summary.totalResolved > 0 ? "\(summary.recentTenWins)W-\(summary.recentTenLosses)L" : "—",
                        summary.netRecentR >= 0 ? theme.positive : theme.negative
                    )
                }

                Text(summary.headlineCue)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .clipShape(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card, accentBorder: tiltColor.opacity(0.28))
    }

    private func shortSectionTitle(_ section: JournalSection) -> String {
        switch section {
        case .strongSignals: return "Strong"
        case .weakAndFiltered: return "Filtered"
        case .trapAlerts: return "Traps"
        }
    }

    private func summaryCell(_ title: String, _ value: String, _ accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title.uppercased())
                .font(DesignTokens.Typography.caption.weight(.bold))
                .tracking(0.3)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
            Text(value)
                .font(DesignTokens.Typography.primaryValue)
                .foregroundStyle(accent)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusColor(for status: JournalTradeStatus) -> Color {
        switch status {
        case .pending: return theme.textSecondary
        case .live: return theme.accent
        case .winTrackingTP2, .winTP1, .winTP2: return theme.positive
        case .loss: return theme.negative
        case .expired: return theme.textTertiary
        }
    }

    private func directionColor(for direction: TradeDirection) -> Color {
        switch direction {
        case .long: return theme.positive
        case .short: return theme.negative
        case .neutral: return theme.textSecondary
        }
    }
}

// MARK: - Progressive Disclosure Journal Detail Sheet

private struct JournalTradeDetailSheet: View {
    let entry: TrackedJournalTrade
    let use24h: Bool
    let useUTC: Bool
    let onOpenOrderFlow: (ChartOrderFlowSummary) -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let prec = ChartPricePrecision.resolve(
            symbol: entry.symbol,
            marketClass: entry.assetClass,
            referencePrice: entry.anchorEntryPrice
        )
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // Trade Levels Card
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        HStack {
                            Text("Tracked Levels")
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Text(entry.status.badgeLabel)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.accent)
                        }

                        levelRow("Entry", value: prec.format(entry.anchorEntryPrice), color: theme.textPrimary)
                        levelRow("Stop Loss", value: prec.format(entry.stopLoss), color: theme.negative)
                        levelRow("Target 1", value: prec.format(entry.target1), color: theme.positive)
                        if entry.hasDistinctTP2 {
                            levelRow("Target 2", value: prec.format(entry.target2), color: theme.positive)
                        }
                        levelRow("Score", value: "\(Int(entry.score.rounded()))/100", color: theme.accent)
                    }
                    .padding(DesignTokens.Spacing.md)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                    // Context & Timestamps Card
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        Text("Audit Trail")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)

                        if let reason = entry.filterReason, !reason.isEmpty {
                            Text(reason)
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(entry.section == .trapAlerts ? theme.warning : theme.textSecondary)
                        }
                        levelRow("Section", value: entry.section.displayName, color: theme.textSecondary)
                        levelRow(
                            "Captured",
                            value: TimeDisplayFormatter.formatDateTime(epochSeconds: entry.createdAt, use24Hour: use24h, useUTC: useUTC),
                            color: theme.textSecondary
                        )
                        if let closedAt = entry.closedAt {
                            levelRow(
                                "Closed",
                                value: TimeDisplayFormatter.formatDateTime(epochSeconds: closedAt, use24Hour: use24h, useUTC: useUTC),
                                color: theme.textSecondary
                            )
                        }
                    }
                    .padding(DesignTokens.Spacing.md)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                    if entry.assetClass == .crypto, let ofSummary = entry.orderFlowSummary {
                        Button {
                            onOpenOrderFlow(ofSummary)
                        } label: {
                            Label("View Historical Order Flow", systemImage: "waveform.path.ecg")
                                .font(DesignTokens.Typography.secondary.weight(.semibold))
                                .foregroundStyle(theme.onAccent)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(DesignTokens.Spacing.md)
            }
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle("\(entry.symbol) · \(entry.timeframe.displayLabel)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func levelRow(_ label: String, value: String, color: Color) -> some View {
        HStack {
            Text(label)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
            Spacer()
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
        }
    }
}
