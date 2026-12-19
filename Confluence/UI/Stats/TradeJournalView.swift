import SwiftUI
import UniformTypeIdentifiers
import SignalEngine

public enum JournalFilterTab: String, CaseIterable, Identifiable {
    case all = "All"
    case open = "Live"
    case wins = "Wins"
    case losses = "Losses"
    case expired = "Expired"
    public var id: String { rawValue }
}

private struct JournalCSVTransferItem: Transferable, Sendable {
    let filename: String
    let trackedEntries: [TrackedJournalTrade]
    let legacyEntries: [JournalEntrySnapshot]

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            let csv = item.trackedEntries.isEmpty
                ? BackupArchiveService.buildJournalCSV(entries: item.legacyEntries)
                : BackupArchiveService.buildTrackedJournalCSV(entries: item.trackedEntries)
            let safe = SecretRedactor.redact(csv)
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(item.filename)
            try Data(safe.utf8).write(to: url, options: .atomic)
            return SentTransferredFile(url)
        }
    }
}

private struct JournalReplaySheetItem: Identifiable {
    let id: String
    let context: TradeReplayContext

    init(context: TradeReplayContext) {
        self.id = context.trade.fingerprint
        self.context = context
    }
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
        .accessibilityHidden(true)
    }
}

// MARK: - 100% Automatic 3-Section Live Signal Journal View

/// 100% Automatic 3-Section Signal Journal (`Strong Signals` | `Weak & Filtered` | `Trap Alerts`).
/// Zero manual entry buttons, battery-safe <= 2 Hz live tracking, solid iOS 27 semantic surfaces.
public struct TradeJournalView: View {
    @Bindable public var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var selectedSection: JournalSection = .strongSignals
    @State private var statusFilter: JournalFilterTab = .all
    @State private var selectedEntry: TrackedJournalTrade? = nil
    @State private var orderFlowPayload: OrderFlowSheetPayload? = nil
    @State private var replaySheetItem: JournalReplaySheetItem? = nil
    @State private var pendingSheetAction: (() -> Void)? = nil
    @State private var chartLoadTask: Task<Void, Never>? = nil
    @State private var isLoadingChart: Bool = false

    private static let viewLiveFeedOwner = "journal_tab_view"

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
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

    private func syncJournalLiveFeed() {
        coordinator.acquireActivePositionsLiveFeed()
        let openSyms = coordinator.journalCoordinator.openTrackedSymbols
        if openSyms.isEmpty {
            coordinator.livePriceService.release(owner: Self.viewLiveFeedOwner)
        } else {
            coordinator.livePriceService.acquire(owner: Self.viewLiveFeedOwner, symbols: openSyms)
        }
    }

    private func openInteractiveChart(for entry: TrackedJournalTrade) {
        let riskDist = abs(entry.anchorEntryPrice - entry.stopLoss)
        let r1Dist = abs(entry.target1 - entry.anchorEntryPrice)
        let r2Dist = abs(entry.target2 - entry.anchorEntryPrice)
        let safeMid = max(entry.anchorEntryPrice, 1e-9)
        let safeRisk = max(riskDist, 1e-9)
        let levels = TradeLevels(
            entryLow: entry.entryZoneLow,
            entryHigh: entry.entryZoneHigh,
            entryMid: entry.anchorEntryPrice,
            stopLoss: entry.stopLoss,
            tp1: entry.target1,
            tp2: entry.target2,
            riskPercent: (riskDist / safeMid) * 100.0,
            reward1Percent: (r1Dist / safeMid) * 100.0,
            reward2Percent: (r2Dist / safeMid) * 100.0,
            riskRewardRatio: r1Dist / safeRisk,
            tp2RiskRewardRatio: r2Dist / safeRisk,
            isTP2Enabled: entry.hasDistinctTP2
        )
        let ledgerStatus: TradeLedgerStatus = {
            switch entry.status {
            case .pending: return .pending
            case .live: return .open
            case .winTrackingTP2, .winTP1: return .tp1Win
            case .winTP2: return .tp2Win
            case .loss: return .slLoss
            case .expired: return .notFilled
            }
        }()
        let sourceSig = coordinator.signals.first {
            $0.fingerprint == entry.id || CanonicalSignalKey.make(for: $0) == entry.effectiveCanonicalKey
        }
        let tradeItem = StrategyTradeItem(
            fingerprint: entry.id,
            symbol: entry.symbol,
            displayName: WatchlistDefaults.descriptor(for: entry.symbol)?.displayName ?? entry.symbol,
            marketClass: entry.assetClass,
            timeframe: entry.timeframe,
            direction: entry.direction,
            category: CanonicalSignalKey.category(for: entry.section),
            confidencePercent: entry.score,
            levels: levels,
            status: ledgerStatus,
            netRMultiple: entry.effectiveRMultiple,
            dataProvider: entry.forensics?.dataProvider ?? sourceSig?.dataProvider ?? "Live Feed",
            entryEpochSeconds: entry.filledAt ?? (entry.signalBarTimestamp + entry.timeframe.seconds),
            exitEpochSeconds: entry.closedAt,
            alignedStrategyIDs: entry.matchedStrategyIDs,
            sourceSignal: sourceSig
        )

        chartLoadTask?.cancel()
        isLoadingChart = true
        chartLoadTask = Task {
            let ctx = await coordinator.loadTradeReplayContext(for: tradeItem)
            guard !Task.isCancelled else { return }
            isLoadingChart = false
            chartLoadTask = nil
            guard selectedEntry == nil, orderFlowPayload == nil else { return }
            replaySheetItem = JournalReplaySheetItem(context: ctx)
        }
    }

    public var body: some View {
        let stat = coordinator.journalCoordinator.stat(for: selectedSection)
        let forensicsReport = ExecutionForensicsAnalyzer.analyze(
            entries: sectionEntries,
            section: selectedSection,
            includeLiveTicks: false
        )
        let use24h = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        let hasExportableEntries = !coordinator.journalCoordinator.allEntries.isEmpty || !coordinator.journalEntries.isEmpty

        ScrollView {
            VStack(spacing: DesignTokens.Spacing.md) {
                // 1. 3-Section Selector Bar (44pt targets; adapts vertically at AX3+)
                sectionSelectorBar

                // 2. Section Summary Strip (Live, Pending, Win Rate + Wilson 95% CI, Avg R)
                sectionSummaryStrip(stat: stat)

                // 2b. Execution Forensics Summary Card (hidden when 0 resolved closed-bar trades)
                if forensicsReport.totalEvaluated > 0 {
                    executionForensicsSummaryCard(report: forensicsReport)
                }

                // 3. Status Filter Chips + Single-Tap Transferable CSV ShareLink (all >= 44pt height)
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

                    if hasExportableEntries {
                        ShareLink(
                            item: JournalCSVTransferItem(
                                filename: "Confluence_Trade_Journal.csv",
                                trackedEntries: coordinator.journalCoordinator.allEntries,
                                legacyEntries: coordinator.journalEntries
                            ),
                            preview: SharePreview(
                                "Confluence_Trade_Journal.csv",
                                image: Image(systemName: "doc.text")
                            )
                        ) {
                            Label("CSV", systemImage: "square.and.arrow.up")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.textPrimary)
                                .compactPillChrome(fill: theme.surface)
                        }
                        .accessibilityLabel("Export trade journal as CSV")
                    }
                }

                if isLoadingChart {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Loading trade chart replay…")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .padding(DesignTokens.Spacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.control)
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
        .themedCanvasBackground()
        .onAppear {
            syncJournalLiveFeed()
        }
        .onChange(of: coordinator.journalCoordinator.openTrackedSymbols) { _, _ in
            syncJournalLiveFeed()
        }
        .onDisappear {
            coordinator.livePriceService.release(owner: Self.viewLiveFeedOwner)
            chartLoadTask?.cancel()
            chartLoadTask = nil
            isLoadingChart = false
        }
        .sheet(
            item: $selectedEntry,
            onDismiss: {
                let action = pendingSheetAction
                pendingSheetAction = nil
                action?()
            }
        ) { entry in
            JournalTradeDetailSheet(
                entry: entry,
                use24h: use24h,
                useUTC: useUTC,
                onOpenChart: {
                    pendingSheetAction = {
                        openInteractiveChart(for: entry)
                    }
                    selectedEntry = nil
                },
                onOpenOrderFlow: { summary in
                    chartLoadTask?.cancel()
                    chartLoadTask = nil
                    isLoadingChart = false
                    pendingSheetAction = {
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
                            isHistoricalSnapshot: true,
                            isBrokerOffsetActive: false
                        )
                    }
                    selectedEntry = nil
                }
            )
            .environment(\.designTheme, theme)
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $orderFlowPayload) { payload in
            OrderFlowInsightSheet(
                payload: payload,
                use24HourTime: use24h,
                useUTCTimeZone: useUTC
            )
            .environment(\.designTheme, theme)
        }
        .sheet(item: $replaySheetItem) { item in
            FullScreenChartSheet(
                replayContext: item.context,
                coordinator: coordinator
            )
            .environment(\.designTheme, theme)
        }
    }

    // MARK: - Adaptive Section Selector & Summary Strip

    private var sectionSelectorBar: some View {
        let buttons = ForEach(JournalSection.allCases) { section in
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

        return Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: DesignTokens.Spacing.xxs) {
                    buttons
                }
            } else {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    buttons
                }
            }
        }
        .padding(DesignTokens.Spacing.xxs)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.inner)
    }

    private func sectionSummaryStrip(stat: JournalSectionStat) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        summaryCell("Live", "\(stat.liveCount)", theme.accent)
                        summaryCell("Pending", "\(stat.pendingCount)", theme.textSecondary)
                        summaryCell(
                            "Avg R",
                            stat.totalResolved > 0 ? String(format: "%+.2fR", stat.averageR) : "—",
                            stat.totalResolved > 0 ? (stat.averageR >= 0 ? theme.positive : theme.negative) : theme.textTertiary
                        )
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Win Rate (95% Wilson CI)")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                        WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: false)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    summaryCell("Live", "\(stat.liveCount)", theme.accent)
                    summaryCell("Pending", "\(stat.pendingCount)", theme.textSecondary)
                    summaryCell(
                        "Avg R",
                        stat.totalResolved > 0 ? String(format: "%+.2fR", stat.averageR) : "—",
                        stat.totalResolved > 0 ? (stat.averageR >= 0 ? theme.positive : theme.negative) : theme.textTertiary
                    )
                }

                Divider().overlay(theme.hairline)

                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Win Rate")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer(minLength: DesignTokens.Spacing.xs)
                    WinRateBadgeView(wins: stat.wins, totalResolved: stat.totalResolved, compact: true)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
    }

    private func executionForensicsSummaryCard(report: ExecutionForensicsReport) -> some View {
        let mfeValue = report.overallMFE.sampleCount > 0
            ? String(format: "+%.2fR", report.overallMFE.mean)
            : "—"
        let maeValue = report.overallAdverseDepth.sampleCount > 0
            ? String(format: "-%.2fR", report.overallAdverseDepth.mean)
            : "—"
        let captureValue = report.averageCaptureEfficiency.map {
            String(format: "%.0f%%", $0 * 100.0)
        } ?? "—"

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Label("Execution Forensics", systemImage: "waveform.path.ecg")
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                Text("n=\(report.totalEvaluated) closed-bar")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
            }

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    summaryCell("Avg MFE", mfeValue, theme.positive)
                    summaryCell("Avg MAE Depth", maeValue, theme.negative)
                    summaryCell("Capture Eff.", captureValue, theme.accent)
                }
            } else {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    summaryCell("Avg MFE", mfeValue, theme.positive)
                    summaryCell("Avg MAE Depth", maeValue, theme.negative)
                    summaryCell("Capture Eff.", captureValue, theme.accent)
                }
            }

            if report.lossCount > 0 {
                Divider().overlay(theme.hairline)
                lossDiagnosticsSplit(report: report)
            }

            Divider().overlay(theme.hairline)

            Text(report.stopTightnessSummary)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
        .accessibilityElement(children: .combine)
    }

    private func lossDiagnosticsSplit(report: ExecutionForensicsReport) -> some View {
        let hasLossExcursion = report.loserMFE.sampleCount > 0
        let whipsawPct = Int(report.tightStopWhipsawPercent.rounded())
        let givebackPct = Int(report.lossesReachingOneRPercent.rounded())
        let adversePct = Int(report.immediateAdverseStopPercent.rounded())

        let whipsawValue = hasLossExcursion ? "\(whipsawPct)% (\(report.tightStopWhipsawCount)/\(report.lossCount))" : "—"
        let givebackValue = hasLossExcursion ? "\(givebackPct)% (\(report.lossesReachingOneRCount)/\(report.lossCount))" : "—"
        let adverseValue = hasLossExcursion ? "\(adversePct)% (\(report.immediateAdverseStopCount)/\(report.lossCount))" : "—"

        let whipsawColor = (hasLossExcursion && report.tightStopWhipsawCount > 0) ? theme.warning : theme.textSecondary
        let givebackColor = (hasLossExcursion && report.lossesReachingOneRCount > 0) ? theme.warning : theme.textSecondary
        let adverseColor = (hasLossExcursion && report.immediateAdverseStopCount > 0) ? theme.negative : theme.textSecondary

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            Text("Loss Diagnostics (\(report.lossCount) \(report.lossCount == 1 ? "loss" : "losses"))")
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textSecondary)

            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    lossDiagnosticCell(
                        title: "Tight-Stop Whipsaws (0.5–1R)",
                        icon: "exclamationmark.triangle.fill",
                        value: whipsawValue,
                        tint: whipsawColor
                    )
                    lossDiagnosticCell(
                        title: "Profit Givebacks (≥1R)",
                        icon: "arrow.uturn.down.circle.fill",
                        value: givebackValue,
                        tint: givebackColor
                    )
                    lossDiagnosticCell(
                        title: "Immediate Adverse (<0.25R)",
                        icon: "xmark.octagon.fill",
                        value: adverseValue,
                        tint: adverseColor
                    )
                }
            } else {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    lossDiagnosticCell(
                        title: "Whipsaws 0.5–1R",
                        icon: "exclamationmark.triangle.fill",
                        value: whipsawValue,
                        tint: whipsawColor
                    )
                    lossDiagnosticCell(
                        title: "Givebacks ≥1R",
                        icon: "arrow.uturn.down.circle.fill",
                        value: givebackValue,
                        tint: givebackColor
                    )
                    lossDiagnosticCell(
                        title: "Adverse <0.25R",
                        icon: "xmark.octagon.fill",
                        value: adverseValue,
                        tint: adverseColor
                    )
                }
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            theme.surfaceElevated,
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
    }

    private func lossDiagnosticCell(
        title: String,
        icon: String,
        value: String,
        tint: Color
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                .minimumScaleFactor(0.85)
            HStack(spacing: DesignTokens.Spacing.xxs) {
                Image(systemName: icon)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
                Text(value)
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(tint)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Decluttered Journal Card (<= 3 Data Points + Sibling 1-Tap Chart Launch)

    private func journalCard(_ entry: TrackedJournalTrade, use24h: Bool, useUTC: Bool) -> some View {
        let prec = ChartPricePrecision.resolve(
            symbol: entry.symbol,
            marketClass: entry.assetClass,
            referencePrice: entry.anchorEntryPrice
        )
        let statusTone = statusColor(for: entry.status)
        let dirColor = theme.color(for: entry.direction)
        let dirIcon = entry.direction == .long ? "arrow.up.right" : (entry.direction == .short ? "arrow.down.right" : "minus")

        return HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
            Button {
                chartLoadTask?.cancel()
                chartLoadTask = nil
                isLoadingChart = false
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

                    if entry.status.isOpen && entry.assetClass != .crypto {
                        let nowEpoch = Date().timeIntervalSince1970
                        let windowSec = TradeValidityEvaluator.validityWindowSeconds(for: entry.timeframe)
                        let openElapsed = TradeValidityEvaluator.openSessionElapsedSeconds(
                            symbol: entry.symbol,
                            marketClass: entry.assetClass,
                            from: entry.signalBarTimestamp,
                            to: nowEpoch
                        )
                        let sessionSnap = TradeValidityEvaluator.sessionCountdown(
                            symbol: entry.symbol,
                            marketClass: entry.assetClass,
                            remainingValiditySeconds: max(0.0, windowSec - openElapsed),
                            nowEpochSeconds: nowEpoch
                        )
                        if sessionSnap.isPausedForMarketClose {
                            Label(sessionSnap.label, systemImage: "pause.circle.fill")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.warning)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(theme.warning.opacity(0.14), in: Capsule())
                        }
                    }

                    // Data Point 3: Raw Score (no %) + Timestamp Footer
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(WinRateBadgeView.rawScoreLabel(entry.score))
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
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens journal trade levels and execution forensics")

            // Sibling 1-Tap Chart Replay Launch Button (44x44pt HIG target, never nested inside parent Button)
            Button {
                openInteractiveChart(for: entry)
            } label: {
                Image(systemName: "chart.xyaxis.line")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 34, height: 34)
                    .background(
                        theme.accentSubtle,
                        in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
                    )
                    .minimumHitTarget()
            }
            .buttonStyle(.plain)
            .disabled(isLoadingChart)
            .accessibilityLabel("Open chart replay for \(entry.symbol) \(entry.timeframe.displayLabel)")
        }
        .padding(.leading, DesignTokens.Spacing.md)
        .padding(.trailing, DesignTokens.Spacing.xs)
        .padding(.vertical, DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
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
}

// MARK: - Progressive Disclosure Journal Detail Sheet

private struct JournalTradeDetailSheet: View {
    let entry: TrackedJournalTrade
    let use24h: Bool
    let useUTC: Bool
    let onOpenChart: () -> Void
    let onOpenOrderFlow: (ChartOrderFlowSummary) -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private var statusVisual: (icon: String, color: Color) {
        switch entry.status {
        case .pending: return ("clock", theme.textSecondary)
        case .live: return ("bolt.fill", theme.accent)
        case .winTrackingTP2, .winTP1, .winTP2: return ("checkmark.circle.fill", theme.positive)
        case .loss: return ("xmark.circle.fill", theme.negative)
        case .expired: return ("minus.circle", theme.textTertiary)
        }
    }

    var body: some View {
        let prec = ChartPricePrecision.resolve(
            symbol: entry.symbol,
            marketClass: entry.assetClass,
            referencePrice: entry.anchorEntryPrice
        )
        let visual = statusVisual
        let rValue = entry.status.isOpen ? entry.liveRMultiple : entry.effectiveRMultiple
        let forensics = ExecutionForensicsAnalyzer.evaluate(trade: entry)
        let rColor = entry.status == .pending || entry.status == .expired
            ? theme.textSecondary
            : (rValue >= 0 ? theme.positive : theme.negative)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    // Direct Chart Launch CTA
                    Button(action: onOpenChart) {
                        Label("Open Interactive Chart", systemImage: "chart.xyaxis.line")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.onAccent)
                            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                            .background(theme.accent, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    // Trade Levels & Performance Telemetry Card
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        HStack {
                            Text("Tracked Levels & Outcome")
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Label(entry.status.badgeLabel, systemImage: visual.icon)
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(visual.color)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, DesignTokens.Spacing.xxs)
                                .background(visual.color.opacity(0.14), in: Capsule())
                        }

                        levelRow("Planned Entry", value: prec.format(entry.entryPrice), color: theme.textPrimary)
                        if let fill = entry.fillPrice, fill.isFinite, fill > 0 {
                            levelRow("Fill Price", value: prec.format(fill), color: theme.accent)
                        }
                        levelRow("Stop Loss", value: prec.format(entry.stopLoss), color: theme.negative)
                        levelRow("Target 1", value: prec.format(entry.target1), color: theme.positive)
                        if entry.hasDistinctTP2 {
                            levelRow("Target 2", value: prec.format(entry.target2), color: theme.positive)
                        }
                        if !entry.status.isOpen && entry.status != .pending && entry.status != .expired {
                            levelRow("Exit Price", value: prec.format(entry.currentPrice), color: visual.color)
                        }

                        Divider().overlay(theme.hairline)

                        if entry.status != .pending && entry.status != .expired {
                            levelRow(
                                entry.status.isOpen ? "Live R / PnL%" : "Realized R / PnL%",
                                value: "\(String(format: "%+.2fR", rValue)) · \(String(format: "%+.2f%%", entry.livePnLPercent))",
                                color: rColor
                            )
                        }
                        if forensics.mfeR != nil || forensics.maeR != nil {
                            JournalExcursionBarView(
                                forensics: forensics,
                                displayedR: (entry.status != .pending && entry.status != .expired) ? rValue : nil
                            )
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                        }
                        if let mfe = forensics.mfeR {
                            levelRow("Max Favorable (MFE)", value: String(format: "%+.2fR", mfe), color: theme.positive)
                        }
                        if let mae = forensics.maeR {
                            levelRow("Max Adverse (MAE)", value: String(format: "%+.2fR", mae), color: theme.negative)
                        }
                        if let cap = forensics.captureEfficiency {
                            levelRow("Capture Efficiency", value: String(format: "%.0f%%", cap * 100.0), color: theme.accent)
                        }
                        if forensics.barsHeld > 0 {
                            levelRow("Bars Held", value: "\(forensics.barsHeld)", color: theme.textSecondary)
                        }
                        levelRow("Raw Score", value: WinRateBadgeView.rawScoreLabel(entry.score), color: theme.accent)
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
                        if let exitReason = entry.forensics?.exitReason, !exitReason.isEmpty {
                            levelRow("Resolution", value: exitReason, color: theme.textSecondary)
                        }
                        levelRow("Section", value: entry.section.displayName, color: theme.textSecondary)
                        levelRow(
                            "Captured",
                            value: TimeDisplayFormatter.formatDateTime(epochSeconds: entry.createdAt, use24Hour: use24h, useUTC: useUTC),
                            color: theme.textSecondary
                        )
                        if let filledAt = entry.filledAt {
                            levelRow(
                                "Filled",
                                value: TimeDisplayFormatter.formatDateTime(epochSeconds: filledAt, use24Hour: use24h, useUTC: useUTC),
                                color: theme.textSecondary
                            )
                        }
                        if let closedAt = entry.closedAt {
                            levelRow(
                                "Closed",
                                value: TimeDisplayFormatter.formatDateTime(epochSeconds: closedAt, use24Hour: use24h, useUTC: useUTC),
                                color: theme.textSecondary
                            )
                        }
                        if entry.status.isOpen && entry.assetClass != .crypto {
                            let nowEpoch = Date().timeIntervalSince1970
                            let windowSec = TradeValidityEvaluator.validityWindowSeconds(for: entry.timeframe)
                            let openElapsed = TradeValidityEvaluator.openSessionElapsedSeconds(
                                symbol: entry.symbol,
                                marketClass: entry.assetClass,
                                from: entry.signalBarTimestamp,
                                to: nowEpoch
                            )
                            let sessionSnap = TradeValidityEvaluator.sessionCountdown(
                                symbol: entry.symbol,
                                marketClass: entry.assetClass,
                                remainingValiditySeconds: max(0.0, windowSec - openElapsed),
                                nowEpochSeconds: nowEpoch
                            )
                            if sessionSnap.isPausedForMarketClose {
                                levelRow("Session Timer", value: sessionSnap.label, color: theme.warning)
                            }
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
                                .foregroundStyle(theme.textPrimary)
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(theme.surfaceElevated, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(DesignTokens.Spacing.md)
            }
            .themedCanvasBackground()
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
        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(label)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: DesignTokens.Spacing.xs)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .multilineTextAlignment(.trailing)
        }
    }
}

// MARK: - Horizontal MAE <-> 0R <-> MFE Excursion Bar (Accessible Content-Layer Telemetry)

private struct JournalExcursionBarView: View {
    let forensics: TradeExecutionForensics
    let displayedR: Double?

    @Environment(\.designTheme) private var theme

    private var tightnessVisual: (icon: String, color: Color) {
        switch forensics.stopTightnessFlag {
        case .cleanExecution: return ("checkmark.circle.fill", theme.positive)
        case .tightStopWhipsaw, .gaveBackOneR: return ("exclamationmark.triangle.fill", theme.warning)
        case .immediateAdverseStop: return ("xmark.octagon.fill", theme.negative)
        case .deepDrawdownRecovery: return ("arrow.uturn.up.circle.fill", theme.neutralAccent)
        case .noExcursionData: return ("minus.circle", theme.textTertiary)
        }
    }

    var body: some View {
        let maeDepth = forensics.adverseDepthR ?? 0.0
        let mfe = max(0.0, forensics.mfeR ?? 0.0)
        let leftScale = max(1.0, maeDepth)
        let rightScale = max(2.0, mfe, displayedR ?? 0.0)
        let totalSpan = leftScale + rightScale
        let zeroFrac = leftScale / max(totalSpan, 1e-6)
        let maeWidthFrac = min(zeroFrac, maeDepth / max(totalSpan, 1e-6))
        let mfeWidthFrac = min(1.0 - zeroFrac, mfe / max(totalSpan, 1e-6))
        let realizedFrac: Double? = displayedR.map { r in
            min(1.0, max(0.0, (leftScale + r) / max(totalSpan, 1e-6)))
        }
        let flagStyle = tightnessVisual

        let maeText = forensics.maeR.map { String(format: "%+.2fR", $0) } ?? "0.00R"
        let mfeText = forensics.mfeR.map { String(format: "%+.2fR", $0) } ?? "0.00R"
        let realizedVoiceOver = displayedR.map { String(format: "%+.2fR", $0) } ?? "unfilled"

        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Excursion Range (MAE ↔ 0R ↔ MFE)")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                if forensics.stopTightnessFlag != .noExcursionData {
                    Label(forensics.stopTightnessFlag.displayLabel, systemImage: flagStyle.icon)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(flagStyle.color)
                        .lineLimit(1)
                }
            }

            GeometryReader { geo in
                let w = max(1.0, geo.size.width)
                let zeroX = zeroFrac * w
                let maeW = maeWidthFrac * w
                let mfeW = mfeWidthFrac * w

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(theme.surfaceElevated)
                        .frame(height: 8)

                    if maeW > 0.5 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(theme.negative.opacity(0.85))
                            .frame(width: maeW, height: 8)
                            .offset(x: max(0, zeroX - maeW))
                    }

                    if mfeW > 0.5 {
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(theme.positive.opacity(0.85))
                            .frame(width: mfeW, height: 8)
                            .offset(x: zeroX)
                    }

                    Rectangle()
                        .fill(theme.textPrimary)
                        .frame(width: 2, height: 14)
                        .offset(x: max(0, min(w - 2, zeroX - 1)))

                    if let rFrac = realizedFrac {
                        Circle()
                            .fill(theme.accent)
                            .overlay(Circle().strokeBorder(theme.surface, lineWidth: 1.5))
                            .frame(width: 10, height: 10)
                            .offset(x: max(0, min(w - 10, rFrac * w - 5)))
                    }
                }
            }
            .frame(height: 14)

            HStack {
                Text("MAE \(maeText)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.negative)
                Spacer()
                Text("0R")
                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                    .foregroundStyle(theme.textTertiary)
                Spacer()
                Text("MFE \(mfeText)")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.positive)
            }
        }
        .padding(DesignTokens.Spacing.sm)
        .background(
            theme.surfaceElevated.opacity(0.55),
            in: RoundedRectangle(cornerRadius: DesignTokens.Radius.control, style: .continuous)
        )
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            "Trade excursion bar. Maximum adverse excursion \(maeText), maximum favorable excursion \(mfeText), current or realized outcome \(realizedVoiceOver), stop assessment \(forensics.stopTightnessFlag.displayLabel)."
        )
    }
}

