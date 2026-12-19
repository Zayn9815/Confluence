import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SignalEngine

private enum LogsAnalysisSection: String, CaseIterable, Identifiable {
    case tradeForensics = "Trade Forensics"
    case systemLogs = "System Logs"

    var id: String { rawValue }
}

private enum SystemLogFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case crashes = "Crashes"
    case errors = "Errors"
    case warnings = "Warnings"
    case normal = "Normal"

    var id: String { rawValue }
}

private enum DiagnosticsExportError: Error, LocalizedError, Sendable {
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .generationFailed(let label):
            return "Could not generate \(label) JSON export."
        }
    }
}

@MainActor
@Observable
private final class DiagnosticsExportFeedbackState {
    var errorMessage: String?
}

private struct DiagnosticsJSONExportFile: Transferable, Sendable {
    let label: String
    let generateURL: @MainActor @Sendable () -> URL?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            guard let url = await item.generateURL() else {
                throw DiagnosticsExportError.generationFailed(item.label)
            }
            return SentTransferredFile(url)
        }
    }
}

/// Streamlined 2-Section iOS 27 Logs & Trade Forensics Hub:
/// - Section 1 (`Trade Forensics`): 5-Day / 7-Day / 30-Day / All detailed per-trade analysis (Why Given, Strategies,
///   Concepts, Psychology, Macro/News, Win/Loss Diagnosis) + 1-tap AI Review Bundle JSON export.
/// - Section 2 (`System Logs`): Unified Crash Logs, Errors, Warnings, Normal Logs, Feed Health, and 1-tap System Export.
public struct DiagnosticsHubView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var activeSection: LogsAnalysisSection = .tradeForensics
    @State private var systemFilter: SystemLogFilter = .all
    @State private var dateWindow: ForensicsDateWindow = .sevenDays
    @State private var expandedTradeIDs: Set<String> = []
    @State private var expandedCrashIDs: Set<String> = []
    @State private var showRuntimeHealth: Bool = true
    @State private var isRefreshingRuntimeHealth: Bool = false
    @State private var runtimeHealthTask: Task<Void, Never>?
    @State private var showFeedHealth: Bool = false
    @State private var showClearLogsConfirmation: Bool = false
    @State private var showResetConfirmation: Bool = false

    @State private var copiedFeedback: String?
    @State private var copiedToastTask: Task<Void, Never>?
    @State private var exportFeedback = DiagnosticsExportFeedbackState()
    @State private var cachedForensicsRecords: [TradeForensicsDetailRecord] = []
    @State private var cachedForensicsSummary: ForensicsWindowSummary?

    private var appVersion: String {
        AppVersionMetadata.currentShortVersion
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "7"
    }

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private func performAnimated(_ changes: () -> Void) {
        if reduceMotion {
            changes()
        } else {
            withAnimation(DesignTokens.Motion.standard, changes)
        }
    }

    private func refreshForensicsCache() {
        let records = TradeForensicsExporter.buildTradeRecords(window: dateWindow, coordinator: coordinator)
        cachedForensicsRecords = records
        cachedForensicsSummary = TradeForensicsExporter.summarize(
            records: records,
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )
    }

    private func makeForensicsJSONExport() -> DiagnosticsJSONExportFile {
        let coord = coordinator
        let window = dateWindow
        let version = appVersion
        let build = appBuild
        let feedback = exportFeedback
        return DiagnosticsJSONExportFile(label: "Trade Forensics (\(window.rawValue))") { [coord, feedback, window, version, build] in
            if let url = TradeForensicsExporter.exportTradeForensicsJSONFile(
                window: window,
                coordinator: coord,
                appVersion: version,
                appBuild: build
            ) {
                feedback.errorMessage = nil
                return url
            }
            feedback.errorMessage = "Could not build Trade Forensics JSON file. Check available storage and try again."
            return nil
        }
    }

    private func makeSystemLogsJSONExport() -> DiagnosticsJSONExportFile {
        let coord = coordinator
        let version = appVersion
        let build = appBuild
        let feedback = exportFeedback
        return DiagnosticsJSONExportFile(label: "System Logs") { [coord, feedback, version, build] in
            if let url = TradeForensicsExporter.exportSystemLogsJSONFile(
                coordinator: coord,
                appVersion: version,
                appBuild: build
            ) {
                feedback.errorMessage = nil
                return url
            }
            feedback.errorMessage = "Could not build System Logs JSON file. Check available storage and try again."
            return nil
        }
    }

    private func formatPrice(_ price: Double, symbol: String) -> String {
        ChartPricePrecision.resolve(symbol: symbol, referencePrice: price).format(price)
    }

    private func formatTimestamp(_ date: Date) -> String {
        TimeDisplayFormatter.formatDateTime(
            epochSeconds: date.timeIntervalSince1970,
            use24Hour: coordinator.settings.payload.use24HourTime,
            useUTC: coordinator.settings.payload.useUTCTimeZone
        )
    }

    private var kpiGridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)]
        }
        return [
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
        ]
    }

    public var body: some View {
        ScrollView {
            VStack(spacing: DesignTokens.Spacing.md) {
                Picker("Diagnostics Section", selection: $activeSection) {
                    ForEach(LogsAnalysisSection.allCases) { sec in
                        Text(sec.rawValue).tag(sec)
                    }
                }
                .pickerStyle(.segmented)

                if let exportError = exportFeedback.errorMessage {
                    Label(exportError, systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.negative)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(DesignTokens.Spacing.md)
                        .contentCardSurface()
                }

                if activeSection == .tradeForensics {
                    tradeForensicsSection
                } else {
                    systemLogsSection
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.md)
            .padding(.top, DesignTokens.Spacing.sm)
            .padding(.bottom, DesignTokens.Spacing.lg)
        }
        .themedCanvasBackground()
        .navigationTitle("Logs & Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshForensicsCache()
        }
        .task {
            await refreshRuntimeHealthSnapshot()
        }
        .onDisappear {
            copiedToastTask?.cancel()
            copiedToastTask = nil
            runtimeHealthTask?.cancel()
            runtimeHealthTask = nil
            isRefreshingRuntimeHealth = false
        }
        .onChange(of: dateWindow) { _, _ in
            refreshForensicsCache()
        }
        .onChange(of: coordinator.journalCoordinator.journalMutationVersion) { _, _ in
            refreshForensicsCache()
        }
        .onChange(of: coordinator.journalCoordinator.allEntries.count) { _, _ in
            refreshForensicsCache()
        }
        .onChange(of: coordinator.crashLogStore.entries.count) { _, _ in
            refreshForensicsCache()
        }
        .onChange(of: coordinator.diagnosticLog.entries.count) { _, _ in
            refreshForensicsCache()
        }
        .confirmationDialog(
            "Clear Runtime & Crash Logs?",
            isPresented: $showClearLogsConfirmation,
            titleVisibility: .visible
        ) {
            Button("Clear All Logs", role: .destructive) {
                coordinator.diagnosticLog.clear()
                coordinator.crashLogStore.clear()
                exportFeedback.errorMessage = nil
                refreshForensicsCache()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Removes all stored runtime diagnostic logs and crash reports. Signal history, calibration outcomes, automatic journal entries, and Keychain API keys remain untouched.")
        }
        .alert("Reset Logs, History & Caches?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                coordinator.store.resetCalibrationAndHistory()
                coordinator.diagnosticLog.reload()
                coordinator.crashLogStore.clear()
                coordinator.loadPersistedState()
                exportFeedback.errorMessage = nil
                refreshForensicsCache()
            }
        } message: {
            Text("Clears signal history, calibration outcomes, automatic journal entries, runtime logs, and crash logs. Your Keychain API keys and Bell inbox remain untouched.")
        }
    }

    // MARK: - SECTION 1: Trade Forensics (5-Day / 7-Day / 30-Day / All + AI Bundle)

    private var tradeForensicsSection: some View {
        let records = cachedForensicsRecords
        let summary = cachedForensicsSummary ?? TradeForensicsExporter.summarize(
            records: [],
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )

        return VStack(spacing: DesignTokens.Spacing.md) {
            Picker("Date Window", selection: $dateWindow) {
                ForEach(ForensicsDateWindow.allCases) { win in
                    Text(win.rawValue).tag(win)
                }
            }
            .pickerStyle(.segmented)

            // Single-Tap Export CTA + Quick Copy
            VStack(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ShareLink(
                        item: makeForensicsJSONExport(),
                        preview: SharePreview(
                            "Confluence_Trade_Forensics_\(dateWindow.fileSlug).json",
                            image: Image(systemName: "doc.text.magnifyingglass")
                        )
                    ) {
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            Image(systemName: "square.and.arrow.up")
                                .font(DesignTokens.Typography.heroTitle)
                                .foregroundStyle(theme.onAccent)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Export AI Review Bundle (\(dateWindow.rawValue))")
                                    .font(DesignTokens.Typography.sectionTitle)
                                    .foregroundStyle(theme.onAccent)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                                Text("Complete \(dateWindow.rawValue.lowercased()) trade, strategy, concept & news JSON")
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.onAccent.opacity(0.86))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, DesignTokens.Spacing.md)
                        .padding(.vertical, DesignTokens.Spacing.sm)
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                        .background(theme.accent, in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
                    }

                    Button {
                        let md = TradeForensicsExporter.buildAntigravityForensicsMarkdown(
                            window: dateWindow,
                            coordinator: coordinator,
                            appVersion: appVersion,
                            appBuild: appBuild
                        )
                        UIPasteboard.general.string = md
                        showCopiedToast("Copied \(dateWindow.rawValue) summary")
                    } label: {
                        VStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: copiedFeedback != nil ? "checkmark.circle.fill" : "doc.on.clipboard")
                                .font(DesignTokens.Typography.sectionTitle)
                            Text("Copy")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                        }
                        .foregroundStyle(copiedFeedback != nil ? theme.positive : theme.textPrimary)
                        .frame(minWidth: 56, minHeight: DesignTokens.Spacing.minHitTarget)
                        .padding(.vertical, DesignTokens.Spacing.xs)
                        .contentCardSurface(cornerRadius: DesignTokens.Radius.inner)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy trade forensics summary")
                }

                if let msg = copiedFeedback {
                    Label(msg, systemImage: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.positive)
                }
            }

            // Win Rate Honesty Card (Sample Size n + Exact Wilson 95% CI)
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack {
                    Text("Window Win Rate (\(dateWindow.rawValue))")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Spacer()
                    Text("\(summary.wins)W / \(summary.losses)L · \(summary.resolvedTrades) resolved")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }
                WinRateBadgeView(wins: summary.wins, totalResolved: summary.resolvedTrades)
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentCardSurface()

            // Secondary KPI Strip (Trades, Net R, Crashes)
            LazyVGrid(columns: kpiGridColumns, spacing: DesignTokens.Spacing.xs) {
                kpiTile(
                    value: "\(summary.totalTrades)",
                    label: "Total Logged",
                    tint: theme.accent
                )
                kpiTile(
                    value: summary.resolvedTrades > 0 ? String(format: "%+.1fR", summary.totalNetR) : "—",
                    label: "Net R",
                    tint: summary.resolvedTrades == 0 ? theme.textSecondary : (summary.totalNetR >= 0 ? theme.positive : theme.negative)
                )
                kpiTile(
                    value: "\(summary.crashCount)",
                    label: "Crashes",
                    tint: summary.crashCount == 0 ? theme.neutralAccent : theme.negative
                )
            }

            // Per-Trade Detailed Analysis Cards
            if records.isEmpty {
                VStack(spacing: DesignTokens.Spacing.sm) {
                    Image(systemName: "doc.text.magnifyingglass")
                        .font(.title)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityHidden(true)
                    Text("No Trades in \(dateWindow.rawValue)")
                        .font(theme.heroTitleFont)
                        .foregroundStyle(theme.textPrimary)
                    Text("Run live market scans and let setups play out. Every signal's strategy confirmations, ICT concepts, news context, and win/loss cause will appear here automatically.")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(DesignTokens.Spacing.xxl)
                .frame(maxWidth: .infinity)
                .contentCardSurface()
            } else {
                LazyVStack(spacing: DesignTokens.Spacing.sm) {
                    ForEach(records) { rec in
                        tradeForensicsCard(rec)
                    }
                }
            }
        }
    }

    private func kpiTile(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: DesignTokens.Spacing.xxs) {
            Text(value)
                .font(DesignTokens.Typography.heroTitle.monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(DesignTokens.Typography.caption.weight(.medium))
                .foregroundStyle(theme.textSecondary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Spacing.sm)
        .padding(.horizontal, DesignTokens.Spacing.xs)
        .contentCardSurface(cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
    }

    private func tradeForensicsCard(_ rec: TradeForensicsDetailRecord) -> some View {
        let isExpanded = expandedTradeIDs.contains(rec.id)
        let outcomeColor: Color = {
            if rec.isWin { return theme.positive }
            if rec.isLoss { return theme.negative }
            if rec.status == JournalTradeStatus.live.rawValue { return theme.neutralAccent }
            return theme.textSecondary
        }()
        let netRTag = rec.isResolved || rec.status == JournalTradeStatus.live.rawValue
            ? " (\(String(format: "%+.2fR", rec.netR)))"
            : ""
        let isLong = rec.direction.uppercased() == "LONG"
        let directionColor = isLong ? theme.positive : theme.negative

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            // Top Row: Symbol · TF · Direction + Raw Score + Expand Chevron
            Button {
                performAnimated {
                    if isExpanded {
                        expandedTradeIDs.remove(rec.id)
                    } else {
                        expandedTradeIDs.insert(rec.id)
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text("\(rec.symbol) · \(rec.timeframe)")
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(theme.textPrimary)
                            Label(rec.direction, systemImage: isLong ? "arrow.up.right" : "arrow.down.right")
                                .font(DesignTokens.Typography.caption.weight(.bold))
                                .foregroundStyle(directionColor)
                        }
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text("\(rec.outcomeLabel)\(netRTag)")
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(outcomeColor)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(outcomeColor.opacity(0.14), in: Capsule())
                                .overlay(Capsule().strokeBorder(outcomeColor.opacity(0.35), lineWidth: 0.75))

                            Text(rec.section)
                                .font(DesignTokens.Typography.caption.weight(.medium))
                                .foregroundStyle(theme.textSecondary)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(WinRateBadgeView.rawScoreLabel(rec.scorePercent))
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.accent)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint(isExpanded ? "Collapses trade forensics details" : "Expands trade forensics details")

            Divider().overlay(theme.hairline)

            // Concise Always-Visible Core Forensics Rows
            forensicsRow(label: "Why Given", value: rec.whyGiven)
            if !rec.confirmingStrategies.isEmpty {
                forensicsRow(label: "Strategies", value: rec.confirmingStrategies.joined(separator: " · "))
            }
            forensicsRow(label: rec.isLoss ? "Loss Cause" : "Diagnosis", value: rec.winLossDiagnosis)

            // Expanded Complete Forensics (Concepts, News/Macro, Psychology, Execution Levels)
            if isExpanded {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    Divider().overlay(theme.hairline)

                    forensicsRow(
                        label: "Structure",
                        value: "HTF \(rec.htfBias) · \(rec.regime) · \(rec.killzone) · \(rec.dataProvider)"
                    )

                    if !rec.conceptsTriggered.isEmpty {
                        forensicsRow(label: "Concepts", value: rec.conceptsTriggered.joined(separator: " | "))
                    }

                    forensicsRow(
                        label: "Psychology",
                        value: "Pro: \(rec.proDirection) vs Retail: \(rec.retailCrowdDirection) — \(rec.psychologySummary)"
                    )

                    if let ofText = rec.orderFlowSummaryText {
                        forensicsRow(label: "Order Flow", value: ofText)
                    }

                    let newsSummary: String = {
                        var parts: [String] = []
                        if let pre = rec.preNewsBadge { parts.append("Pre-News: \(pre)") }
                        if let post = rec.postNewsCatalystBadge { parts.append("Catalyst: \(post)") }
                        if let m = rec.nearbyMacroEvents.first { parts.append(m) }
                        if let h = rec.nearbyNewsHeadlines.first { parts.append(h) }
                        return parts.isEmpty ? "No nearby macro or breaking news conflict" : parts.joined(separator: " · ")
                    }()
                    forensicsRow(label: "News & Macro", value: newsSummary)

                    let mfeText = rec.mfeR.map { String(format: "%+.2fR", $0) } ?? "—"
                    let maeText = rec.maeR.map { String(format: "%+.2fR", $0) } ?? "—"
                    let entryFormatted = formatPrice(rec.entryPrice, symbol: rec.symbol)
                    let slFormatted = formatPrice(rec.stopLoss, symbol: rec.symbol)
                    let tp1Formatted = formatPrice(rec.target1, symbol: rec.symbol)
                    forensicsRow(
                        label: "Execution",
                        value: "Entry \(entryFormatted) · SL \(slFormatted) · TP1 \(tp1Formatted) · R:R 1:\(String(format: "%.1f", rec.plannedRR)) · MFE \(mfeText) / MAE \(maeText) · \(rec.barsHeld) bars"
                    )

                    if !rec.rejectionReasons.isEmpty {
                        forensicsRow(label: "Filter Notes", value: rec.rejectionReasons.joined(separator: "; "))
                    }
                }
                .padding(.top, DesignTokens.Spacing.xxs)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .contentCardSurface()
    }

    private func forensicsRow(label: String, value: String) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(label)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    Text(value)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textPrimary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                    Text(label)
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 80, alignment: .leading)
                    Text(value)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textPrimary)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: - SECTION 2: System Logs (Crashes, Errors, Warnings & Normal Runtime Logs)

    private var systemLogsSection: some View {
        let crashes = coordinator.crashLogStore.entries
        let allLogs = coordinator.diagnosticLog.entries
        let errorLogs = coordinator.diagnosticLog.errorOnlyEntries
        let warningLogs = allLogs.filter { $0.severity == .warn }
        let normalLogs = allLogs.filter { $0.severity == .info }

        return VStack(spacing: DesignTokens.Spacing.md) {
            // Filter Pills: All | Crashes | Errors | Warnings | Normal (all >= 44pt hit targets)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(SystemLogFilter.allCases) { f in
                        let isSelected = (systemFilter == f)
                        let badgeCount: Int = {
                            switch f {
                            case .all: return crashes.count + allLogs.count
                            case .crashes: return crashes.count
                            case .errors: return errorLogs.count
                            case .warnings: return warningLogs.count
                            case .normal: return normalLogs.count
                            }
                        }()
                        Button {
                            performAnimated {
                                systemFilter = f
                            }
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                Text(f.rawValue)
                                    .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                                if badgeCount > 0 {
                                    Text("\(badgeCount)")
                                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                                        .foregroundStyle(
                                            isSelected
                                                ? theme.onAccent
                                                : (f == .crashes || f == .errors ? theme.negative : (f == .warnings ? theme.warning : theme.textSecondary))
                                        )
                                }
                            }
                            .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                            .compactPillChrome(
                                fill: isSelected ? theme.accent : theme.surface,
                                horizontalPadding: DesignTokens.Spacing.md
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(f.rawValue), \(badgeCount) items")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
            }

            // Single-Tap Export System Logs Action + Copy
            HStack(spacing: DesignTokens.Spacing.xs) {
                ShareLink(
                    item: makeSystemLogsJSONExport(),
                    preview: SharePreview("Confluence_System_Logs.json", image: Image(systemName: "doc.badge.arrow.up"))
                ) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "square.and.arrow.up")
                            .accessibilityHidden(true)
                        Text("Export System Logs (JSON)")
                            .font(DesignTokens.Typography.sectionTitle)
                    }
                    .foregroundStyle(theme.onAccent)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .background(theme.accent, in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
                }

                Button {
                    var parts: [String] = []
                    for c in crashes {
                        parts.append("[CRASH][\(c.source.rawValue)] \(c.timestamp.ISO8601Format()) \(c.crashType): \(c.summary)")
                    }
                    for e in allLogs.prefix(80) {
                        parts.append("[\(e.severity.rawValue)][\(e.category.rawValue)] \(e.timestamp.ISO8601Format()): \(e.message)")
                    }
                    UIPasteboard.general.string = SecretRedactor.redact(parts.joined(separator: "\n"))
                    showCopiedToast("Copied system logs")
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                        .minimumHitTarget()
                        .contentCardSurface(cornerRadius: DesignTokens.Radius.inner)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy system logs")
            }

            if let msg = copiedFeedback {
                Label(msg, systemImage: "checkmark.circle.fill")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.positive)
            }

            // Crash Logs Block (shown in All & Crashes)
            if (systemFilter == .all || systemFilter == .crashes) && !crashes.isEmpty {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    Text("Crash & Hang Reports (\(crashes.count))")
                        .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                        .foregroundStyle(theme.negative)
                        .padding(.horizontal, DesignTokens.Spacing.xxs)

                    LazyVStack(spacing: DesignTokens.Spacing.xs) {
                        ForEach(crashes) { crash in
                            crashLogCard(crash)
                        }
                    }
                }
            }

            // Runtime / Error / Warning Logs List
            if systemFilter != .crashes {
                let displayedLogs: [DiagnosticLogSnapshot] = {
                    switch systemFilter {
                    case .all: return allLogs
                    case .errors: return errorLogs
                    case .warnings: return warningLogs
                    case .normal: return normalLogs
                    case .crashes: return []
                    }
                }()

                if displayedLogs.isEmpty && (systemFilter != .all || crashes.isEmpty) {
                    VStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "checkmark.shield")
                            .font(.title)
                            .foregroundStyle(theme.positive)
                            .accessibilityHidden(true)
                        Text(emptyLogTitle(for: systemFilter))
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                        Text("All runtime logs, warnings, feed errors, and crash breadcrumbs are automatically scrubbed of API keys.")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(DesignTokens.Spacing.xl)
                    .frame(maxWidth: .infinity)
                    .contentCardSurface()
                } else if !displayedLogs.isEmpty {
                    LazyVStack(spacing: DesignTokens.Spacing.xs) {
                        ForEach(displayedLogs.prefix(120)) { entry in
                            runtimeLogRow(entry)
                        }
                    }
                }
            } else if crashes.isEmpty {
                VStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.title)
                        .foregroundStyle(theme.positive)
                        .accessibilityHidden(true)
                    Text("Zero Crashes Recorded")
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(theme.textPrimary)
                    Text("MetricKit hangs, uncaught exceptions, and POSIX crash breadcrumbs appear here automatically.")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.center)
                }
                .padding(DesignTokens.Spacing.xl)
                .frame(maxWidth: .infinity)
                .contentCardSurface()
            }

            // Runtime, Persistence, WebSocket & Cache Health Card (T3 #18)
            runtimeAndPersistenceHealthCard

            // Collapsible Live Feed Health Check
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Button {
                        performAnimated {
                            showFeedHealth.toggle()
                        }
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Image(systemName: "stethoscope")
                                .foregroundStyle(theme.accent)
                                .accessibilityHidden(true)
                            Text("Feed Health & Latency")
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Image(systemName: showFeedHealth ? "chevron.up" : "chevron.down")
                                .font(DesignTokens.Typography.caption.weight(.bold))
                                .foregroundStyle(theme.textTertiary)
                                .accessibilityHidden(true)
                        }
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        showFeedHealth = true
                        Task { await coordinator.runFeedHealthCheck() }
                    } label: {
                        Group {
                            if coordinator.isCheckingHealth {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Check")
                                    .font(DesignTokens.Typography.secondary.weight(.bold))
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .compactPillChrome(fill: theme.accentSubtle, horizontalPadding: DesignTokens.Spacing.md)
                    }
                    .buttonStyle(.plain)
                    .disabled(coordinator.isCheckingHealth)
                    .accessibilityLabel("Run live feed health check")
                }

                if showFeedHealth {
                    if coordinator.feedHealthResults.isEmpty {
                        Text("Tap Check to test all OHLCV, positioning, calendar, and news feeds.")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                    } else {
                        ForEach(coordinator.feedHealthResults) { entry in
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Image(systemName: entry.healthy ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(entry.healthy ? theme.positive : theme.negative)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.name)
                                        .font(DesignTokens.Typography.primaryLabel)
                                        .foregroundStyle(theme.textPrimary)
                                    Text(entry.detail)
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.textSecondary)
                                }
                                Spacer()
                                if entry.latencyMs > 0 {
                                    Text("\(Int(entry.latencyMs.rounded()))ms")
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textTertiary)
                                }
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .contentCardSurface()

            // Maintenance Controls (Both Confirmed via Dialog/Alert)
            HStack(spacing: DesignTokens.Spacing.sm) {
                Button(role: .destructive) {
                    showClearLogsConfirmation = true
                } label: {
                    Label("Clear Logs", systemImage: "eraser")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                        .contentCardSurface(cornerRadius: DesignTokens.Radius.inner)
                }
                .buttonStyle(.plain)

                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Label("Reset All Data", systemImage: "trash")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.negative)
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                        .background(theme.negative.opacity(0.12), in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                                .strokeBorder(theme.negative.opacity(0.35), lineWidth: 0.75)
                        )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func emptyLogTitle(for filter: SystemLogFilter) -> String {
        switch filter {
        case .errors: return "Zero Errors Recorded"
        case .warnings: return "Zero Warnings Recorded"
        case .normal: return "No Normal Logs Yet"
        case .crashes: return "Zero Crashes Recorded"
        case .all: return "No Logs Yet"
        }
    }

    private func crashLogCard(_ crash: CrashLogSnapshot) -> some View {
        let isExpanded = expandedCrashIDs.contains(crash.id)
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(crash.source.rawValue.uppercased())
                    .font(DesignTokens.Typography.caption.weight(.bold))
                    .foregroundStyle(theme.onStatusFill)
                    .padding(.horizontal, DesignTokens.Spacing.xs)
                    .padding(.vertical, 2)
                    .background(theme.negative, in: Capsule())
                Text("v\(crash.appVersion) (\(crash.appBuild))")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                Spacer()
                Text(formatTimestamp(crash.timestamp))
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
            }

            Text(crash.crashType)
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            Text(crash.summary)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                performAnimated {
                    if isExpanded {
                        expandedCrashIDs.remove(crash.id)
                    } else {
                        expandedCrashIDs.insert(crash.id)
                    }
                }
            } label: {
                Label(isExpanded ? "Hide Stack Trace" : "Inspect Stack Trace", systemImage: isExpanded ? "chevron.up" : "chevron.down")
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.accent)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(crash.stackTrace)
                        .font(.caption2.monospaced())
                        .foregroundStyle(theme.textSecondary)
                        .textSelection(.enabled)
                }
                .padding(DesignTokens.Spacing.xs)
                .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous))
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private func runtimeLogRow(_ entry: DiagnosticLogSnapshot) -> some View {
        let sevColor: Color = {
            switch entry.severity {
            case .info: return theme.textSecondary
            case .warn: return theme.warning
            case .error: return theme.negative
            }
        }()
        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text(entry.severity.rawValue)
                    .font(DesignTokens.Typography.caption.weight(.bold))
                    .foregroundStyle(sevColor)
                Text(entry.category.rawValue)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.neutralAccent)
                Spacer()
                Text(formatTimestamp(entry.timestamp))
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textTertiary)
            }
            Text(entry.message)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Runtime & Persistence Health Card

    private var runtimeAndPersistenceHealthCard: some View {
        let snap = coordinator.latestDiagnosticsHealth

        return VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Button {
                    performAnimated {
                        showRuntimeHealth.toggle()
                    }
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "cpu")
                            .foregroundStyle(theme.accent)
                            .accessibilityHidden(true)
                        Text("Runtime & Persistence Health")
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Image(systemName: showRuntimeHealth ? "chevron.up" : "chevron.down")
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Button {
                    showRuntimeHealth = true
                    runtimeHealthTask?.cancel()
                    runtimeHealthTask = Task { @MainActor in
                        await refreshRuntimeHealthSnapshot()
                    }
                } label: {
                    Group {
                        if isRefreshingRuntimeHealth {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Refresh")
                                .font(DesignTokens.Typography.secondary.weight(.bold))
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .compactPillChrome(fill: theme.accentSubtle, horizontalPadding: DesignTokens.Spacing.md)
                }
                .buttonStyle(.plain)
                .disabled(isRefreshingRuntimeHealth)
                .accessibilityLabel("Refresh runtime and persistence health telemetry")
            }

            if showRuntimeHealth {
                if let snap {
                    let storeBytesText: String = snap.persistence.storeSizeBytes.map {
                        ByteCountFormatter.string(fromByteCount: $0, countStyle: .file)
                    } ?? (snap.persistence.isInMemoryFallback ? "In-Memory" : "Unknown")

                    let persistenceStatusColor: Color = (snap.persistence.didQuarantineCorruptStore || snap.persistence.failedSaveCount > 0 || snap.persistence.isInMemoryFallback)
                        ? theme.warning
                        : theme.positive

                    let networkLabel: String = {
                        guard snap.networkPath.isOnline else { return "Offline" }
                        var parts = [snap.networkPath.usesWiFiOrWired ? "Wi-Fi / Wired" : "Cellular"]
                        if snap.networkPath.isConstrained { parts.append("Low Data") }
                        if snap.networkPath.isExpensive && !snap.networkPath.usesWiFiOrWired { parts.append("Metered") }
                        return parts.joined(separator: " · ")
                    }()

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        healthKeyRow(
                            icon: "internaldrive",
                            iconColor: persistenceStatusColor,
                            label: "SwiftData Store",
                            value: "\(snap.persistence.schemaVersion) · \(storeBytesText)" + (snap.persistence.isInMemoryFallback ? " (Fallback)" : "")
                        )

                        if let counts = snap.persistence.tableCounts {
                            healthKeyRow(
                                icon: "tablecells",
                                iconColor: theme.accent,
                                label: "Stored Rows",
                                value: "\(counts.totalRows) total (\(counts.signals) sig · \(counts.outcomes) out · \(counts.trackedJournal) jrn · \(counts.trapLogs) traps)"
                            )
                        }

                        healthKeyRow(
                            icon: snap.persistence.failedSaveCount > 0 ? "exclamationmark.triangle.fill" : "checkmark.shield.fill",
                            iconColor: snap.persistence.failedSaveCount > 0 ? theme.negative : theme.positive,
                            label: "Write Health",
                            value: "Failed saves: \(snap.persistence.failedSaveCount) · Pending logs: \(snap.pendingDiagnosticLogs)"
                                + (snap.persistence.didQuarantineCorruptStore ? " · Store quarantined" : "")
                        )

                        Divider().overlay(theme.hairline)

                        healthKeyRow(
                            icon: "antenna.radiowaves.left.and.right",
                            iconColor: snap.livePrice.streamingQuoteCount > 0 ? theme.positive : theme.textSecondary,
                            label: "Live Price Sockets",
                            value: "\(snap.livePrice.activeSymbols.count)/8 slots · \(snap.livePrice.streamingQuoteCount) stream · \(snap.livePrice.polledQuoteCount) poll · \(snap.livePrice.staleOrOfflineQuoteCount) stale"
                        )

                        healthKeyRow(
                            icon: "arrow.triangle.2.circlepath",
                            iconColor: theme.neutralAccent,
                            label: "Venues & Reconnects",
                            value: "\(snap.livePrice.activeCryptoVenueLabel) / \(snap.livePrice.activeTradFiVenueLabel) · Reconn C:\(snap.livePrice.cryptoReconnectCount) T:\(snap.livePrice.tradFiReconnectCount) · Failover \(snap.livePrice.cryptoFailoverCount)"
                        )

                        healthKeyRow(
                            icon: "waveform.path.ecg",
                            iconColor: snap.liveOrderFlow.isStreaming ? theme.positive : theme.textSecondary,
                            label: "Order Flow Stream",
                            value: snap.liveOrderFlow.isEnabled
                                ? "\(snap.liveOrderFlow.isStreaming ? "Streaming" : "Idle") · \(snap.liveOrderFlow.activeSymbol ?? "None") (\(snap.liveOrderFlow.activeVenue ?? "—"))\(snap.liveOrderFlow.isLowPowerMode ? " · LPM" : "")"
                                : "Disabled (Off)"
                        )

                        Divider().overlay(theme.hairline)

                        healthKeyRow(
                            icon: snap.networkPath.isOnline ? "wifi" : "wifi.slash",
                            iconColor: snap.networkPath.isOnline ? theme.positive : theme.negative,
                            label: "Network & Budget",
                            value: "\(networkLabel) · Scan \(snap.scanConcurrencyBudget.maxConcurrentAssets)x (\(snap.scanConcurrencyBudget.reason))"
                        )

                        healthKeyRow(
                            icon: "memorychip",
                            iconColor: theme.accent,
                            label: "Caches & Boost",
                            value: "Evidence LRU \(snap.strategyEvidenceCacheCount)/\(MarketDataCacheAndReplayService.maxStrategyEvidenceEntries) · Macro Boost \(snap.isReleasePollingBoostActive ? "Active (30s)" : "Standby")"
                        )

                        Text("Captured \(formatTimestamp(snap.capturedAt))")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textTertiary)
                    }
                } else {
                    Text("Capturing runtime, SwiftData, WebSocket, and cache telemetry…")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                }
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private func healthKeyRow(
        icon: String,
        iconColor: Color,
        label: String,
        value: String
    ) -> some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
            Image(systemName: icon)
                .font(.caption.weight(.semibold))
                .foregroundStyle(iconColor)
                .frame(width: 16, alignment: .center)
                .padding(.top, 2)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(label)
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(theme.textSecondary)
                Text(value)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }

    private func refreshRuntimeHealthSnapshot() async {
        guard !isRefreshingRuntimeHealth else { return }
        isRefreshingRuntimeHealth = true
        defer { isRefreshingRuntimeHealth = false }
        _ = await coordinator.captureDiagnosticsHealthSnapshot()
    }

    private func showCopiedToast(_ message: String) {
        copiedToastTask?.cancel()
        copiedFeedback = message
        copiedToastTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            if copiedFeedback == message {
                copiedFeedback = nil
            }
        }
    }
}

