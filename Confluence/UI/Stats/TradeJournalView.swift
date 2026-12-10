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

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var selectedSection: JournalSection = .strongSignals
    @State private var statusFilter: JournalFilterTab = .all
    @State private var selectedEntry: TrackedJournalTrade? = nil
    @State private var orderFlowPayload: OrderFlowSheetPayload? = nil
    @State private var preparedCSVURL: URL? = nil

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var sectionEntries: [TrackedJournalTrade] {
        coordinator.journalCoordinator.entries(for: selectedSection)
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
        let stat = coordinator.journalCoordinator.stat(for: selectedSection)
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone

        ScrollView {
            VStack(spacing: DesignTokens.Spacing.md) {
                // 1. 3-Section Selector Bar (44pt targets)
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    ForEach(JournalSection.allCases) { section in
                        let isSelected = (selectedSection == section)
                        let secStat = coordinator.journalCoordinator.stat(for: section)
                        let totalCount = coordinator.journalCoordinator.entries(for: section).count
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
                                    .opacity(isSelected ? 0.9 : 0.75)
                                    .lineLimit(1)
                            }
                            .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                            .padding(.horizontal, DesignTokens.Spacing.xs)
                            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(
                                isSelected ? theme.accent : Color.clear,
                                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(DesignTokens.Spacing.xxs)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)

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

                // 3. Status Filter Chips + CSV ShareLink (all ≥ 44pt height)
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
                                        .padding(.horizontal, DesignTokens.Spacing.sm)
                                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                        .background(selected ? theme.accent : theme.surface, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }

                    if !coordinator.journalCoordinator.allEntries.isEmpty {
                        if let csvURL = preparedCSVURL {
                            ShareLink(item: csvURL) {
                                Label("Share", systemImage: "square.and.arrow.up")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.onAccent)
                                    .padding(.horizontal, DesignTokens.Spacing.sm)
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                    .background(theme.accent, in: Capsule())
                            }
                        } else {
                            Button {
                                preparedCSVURL = coordinator.exportJournalCSVURL()
                            } label: {
                                Label("CSV", systemImage: "square.and.arrow.up")
                                    .font(DesignTokens.Typography.caption.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                    .padding(.horizontal, DesignTokens.Spacing.sm)
                                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                    .background(theme.surface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // 4. Automatic Tracked Signal Feed
                if filteredEntries.isEmpty {
                    VStack(spacing: DesignTokens.Spacing.sm) {
                        Image(systemName: "waveform.path.ecg.rectangle")
                            .font(.title)
                            .foregroundStyle(theme.accent)
                            .accessibilityHidden(true)
                        Text(sectionEntries.isEmpty ? "No \(selectedSection.displayName) Logged Yet" : "No \(statusFilter.rawValue) Entries")
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                            .multilineTextAlignment(.center)
                        Text(
                            sectionEntries.isEmpty
                                ? "Confluence automatically records and tracks every scanned Strong Signal, Weak/Filtered setup, and Trap Alert live against market prices — zero manual entry required."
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
        .background(theme.canvas.ignoresSafeArea())
        .onAppear {
            coordinator.acquireActivePositionsLiveFeed()
        }
        .onChange(of: coordinator.journalCoordinator.allEntries.count) { _, _ in
            preparedCSVURL = nil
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
                    Text(entry.symbol)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)

                    Label(entry.direction.rawValue.uppercased(), systemImage: dirIcon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(dirColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, 2)
                        .background(dirColor.opacity(0.14), in: Capsule())

                    Text(entry.timeframe.displayLabel)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Text(entry.status.badgeLabel)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(statusTone)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(statusTone.opacity(0.14), in: Capsule())
                }

                // Data Point 2: Isolated Live Metrics & Progress Track
                JournalLiveMetricsLeafView(
                    entry: entry,
                    journalCoordinator: coordinator.journalCoordinator,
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

    private func shortSectionTitle(_ section: JournalSection) -> String {
        switch section {
        case .strongSignals: return "Strong"
        case .weakAndFiltered: return "Filtered"
        case .trapAlerts: return "Traps"
        }
    }

    private func summaryCell(_ title: String, _ value: String, _ accent: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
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
