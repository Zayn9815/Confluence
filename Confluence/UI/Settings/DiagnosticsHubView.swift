import SwiftUI
import UIKit
import SignalEngine

private enum LogsAnalysisSection: String, CaseIterable, Identifiable {
    case systemLogs = "System Logs"
    case tradeForensics = "Trade Forensics"

    var id: String { rawValue }
}

private enum SystemLogFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case crashes = "Crashes"
    case errors = "Errors"
    case normal = "Normal"

    var id: String { rawValue }
}

/// Streamlined 2-Section Liquid Glass Logs & Trade Forensics Hub:
/// - Section 1 (`System Logs`): Unified Crash Logs, Error Logs, Normal Logs, Feed Health, and 1-tap System Export.
/// - Section 2 (`Trade Forensics`): 5-Day / 7-Day / 30-Day / All detailed per-trade analysis (Why Given, Strategies,
///   Concepts, Psychology, Macro/News, Win/Loss Diagnosis) + 1-tap Antigravity AI Review Bundle JSON export.
public struct DiagnosticsHubView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @State private var activeSection: LogsAnalysisSection = .tradeForensics
    @State private var systemFilter: SystemLogFilter = .all
    @State private var dateWindow: ForensicsDateWindow = .sevenDays
    @State private var expandedTradeIDs: Set<String> = []
    @State private var expandedCrashIDs: Set<String> = []
    @State private var showFeedHealth: Bool = false
    @State private var showResetConfirmation: Bool = false

    @State private var systemExportURL: URL?
    @State private var forensicsExportURL: URL?
    @State private var copiedFeedback: String?
    @State private var cachedForensicsRecords: [TradeForensicsDetailRecord] = []
    @State private var cachedForensicsSummary: ForensicsWindowSummary?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "7"
    }

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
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

    public var body: some View {
        ZStack {
            ObsidianSovereignBackdropView(palette: palette)

            ScrollView {
                VStack(spacing: 14) {
                    // 2-Section Primary Liquid Glass Switcher
                    twoSectionSwitcher

                    if activeSection == .tradeForensics {
                        tradeForensicsSection
                    } else {
                        systemLogsSection
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 16)
            }
            .contentMargins(.bottom, 108, for: .scrollContent)
        }
        .navigationTitle("Logs & Analysis")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            refreshForensicsCache()
        }
        .onChange(of: dateWindow) { _, _ in
            forensicsExportURL = nil
            refreshForensicsCache()
        }
        .onChange(of: coordinator.journalCoordinator.allEntries.count) { _, _ in
            forensicsExportURL = nil
            refreshForensicsCache()
        }
        .onChange(of: coordinator.crashLogStore.entries.count) { _, _ in
            refreshForensicsCache()
        }
        .onChange(of: coordinator.diagnosticLog.errorOnlyCount) { _, _ in
            refreshForensicsCache()
        }
        .alert("Reset Logs, History & Caches?", isPresented: $showResetConfirmation) {
            Button("Cancel", role: .cancel) {}
            Button("Reset", role: .destructive) {
                coordinator.store.resetCalibrationAndHistory()
                coordinator.diagnosticLog.reload()
                coordinator.crashLogStore.reload()
                coordinator.loadPersistedState()
                systemExportURL = nil
                forensicsExportURL = nil
                refreshForensicsCache()
            }
        } message: {
            Text("Clears signal history, calibration outcomes, automatic journal entries, runtime logs, and crash logs. Your Keychain API keys and Bell inbox remain untouched.")
        }
    }

    // MARK: - Top 2-Section Switcher

    private var twoSectionSwitcher: some View {
        HStack(spacing: 4) {
            ForEach(LogsAnalysisSection.allCases) { sec in
                let isSelected = (activeSection == sec)
                Button {
                    withAnimation(.snappy(duration: 0.2)) {
                        activeSection = sec
                    }
                } label: {
                    Text(sec.rawValue)
                        .font(.subheadline.weight(isSelected ? .bold : .medium))
                        .foregroundStyle(isSelected ? palette.onAccentInk : palette.primaryInk.opacity(0.82))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.champagneGold)
                                    .shadow(color: palette.champagneGold.opacity(0.32), radius: 8, y: 3)
                            }
                        }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 24, glowIntensity: 0.10)
    }

    // MARK: - SECTION 2: Trade Forensics (5-Day / 7-Day / 30-Day / All + Antigravity AI Bundle)

    private var tradeForensicsSection: some View {
        let records = cachedForensicsRecords
        let summary = cachedForensicsSummary ?? TradeForensicsExporter.summarize(
            records: [],
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )

        return VStack(spacing: 13) {
            // Date Range Filter Bar (5 Days | 7 Days | 30 Days | All)
            HStack(spacing: 4) {
                ForEach(ForensicsDateWindow.allCases) { win in
                    let isSelected = (dateWindow == win)
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            dateWindow = win
                        }
                    } label: {
                        Text(win.rawValue)
                            .font(.caption.weight(isSelected ? .bold : .medium))
                            .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background {
                                if isSelected {
                                    Capsule()
                                        .fill(palette.isLight ? Color.white.opacity(0.95) : palette.elevatedSurface)
                                        .shadow(color: Color.black.opacity(palette.isLight ? 0.06 : 0.2), radius: 6, y: 2)
                                }
                            }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 20, glowIntensity: 0.08)

            // Single Prominent Export CTA for Antigravity Review + Quick Copy
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    if let url = forensicsExportURL {
                        ShareLink(item: url) {
                            exportCTAContent(
                                title: "Share AI Review Bundle (\(dateWindow.rawValue))",
                                subtitle: "Ready · Tap to send JSON to Antigravity",
                                icon: "square.and.arrow.up"
                            )
                        }
                    } else {
                        Button {
                            forensicsExportURL = TradeForensicsExporter.exportTradeForensicsJSONFile(
                                window: dateWindow,
                                coordinator: coordinator,
                                appVersion: appVersion,
                                appBuild: appBuild
                            )
                        } label: {
                            exportCTAContent(
                                title: "Export AI Review Bundle (JSON)",
                                subtitle: "Complete \(dateWindow.rawValue.lowercased()) trade, strategy, concept & news forensics",
                                icon: "sparkles.rectangle.stack"
                            )
                        }
                        .buttonStyle(.plain)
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
                        VStack(spacing: 3) {
                            Image(systemName: copiedFeedback != nil ? "checkmark.circle.fill" : "doc.on.clipboard")
                                .font(.system(size: 16, weight: .semibold))
                            Text("Copy")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(copiedFeedback != nil ? palette.longEmerald : palette.primaryInk)
                        .frame(width: 60)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, 10)
                        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 16, glowIntensity: 0.08)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy trade forensics summary")
                }

                if let msg = copiedFeedback {
                    Text(msg)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.longEmerald)
                }
            }

            // 4 Minimalist Liquid Glass KPI Tiles
            HStack(spacing: 8) {
                kpiTile(value: "\(summary.totalTrades)", label: "Trades", tint: palette.champagneGold)
                kpiTile(
                    value: summary.resolvedTrades > 0 ? String(format: "%.1f%%", summary.winRatePercent) : "—",
                    label: "Win Rate",
                    tint: palette.longEmerald
                )
                kpiTile(
                    value: summary.resolvedTrades > 0 ? String(format: "%+.1fR", summary.totalNetR) : "—",
                    label: "Net R",
                    tint: summary.totalNetR >= 0 ? palette.macroIceBlue : palette.shortCrimson
                )
                kpiTile(
                    value: "\(summary.crashCount)",
                    label: "Crashes",
                    tint: summary.crashCount == 0 ? Color(hex: 0x8B5CF6) : palette.shortCrimson
                )
            }

            // Per-Trade Detailed Analysis Cards
            if records.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "chart.line.text.clipboard")
                        .font(.system(size: 30, weight: .light))
                        .foregroundStyle(palette.secondaryInk)
                    Text("No Trades in \(dateWindow.rawValue)")
                        .font(.headline.weight(.bold))
                        .foregroundStyle(palette.primaryInk)
                    Text("Run live market scans and let setups play out. Every signal's strategy confirmations, ICT concepts, news context, and win/loss cause will appear here automatically.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .padding(24)
                .frame(maxWidth: .infinity)
                .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 20, glowIntensity: 0.08)
            } else {
                LazyVStack(spacing: 11) {
                    ForEach(records) { rec in
                        tradeForensicsCard(rec)
                    }
                }
            }
        }
    }

    private func exportCTAContent(title: String, subtitle: String, icon: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Text(subtitle)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.88))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            Spacer(minLength: 2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(hex: 0x0369A1), Color(hex: 0x4652DF), Color(hex: 0x7C3AED)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
        )
        .shadow(color: Color(hex: 0x4652DF, opacity: 0.28), radius: 12, y: 5)
    }

    private func kpiTile(value: String, label: String, tint: Color) -> some View {
        VStack(spacing: 3) {
            Text(value)
                .font(.system(size: 16, weight: .bold).monospacedDigit())
                .foregroundStyle(tint)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(palette.secondaryInk)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .sovereignGlassCard(palette: palette, accent: tint, cornerRadius: 14, glowIntensity: 0.10)
    }

    private func tradeForensicsCard(_ rec: TradeForensicsDetailRecord) -> some View {
        let isExpanded = expandedTradeIDs.contains(rec.id)
        let outcomeColor: Color = {
            if rec.isWin { return palette.longEmerald }
            if rec.isLoss { return palette.shortCrimson }
            if rec.status == JournalTradeStatus.live.rawValue { return palette.macroIceBlue }
            return palette.secondaryInk
        }()
        let netRTag = rec.isResolved || rec.status == JournalTradeStatus.live.rawValue
            ? " (\(String(format: "%+.2fR", rec.netR)))"
            : ""

        return VStack(alignment: .leading, spacing: 8) {
            // Top Row: Symbol · TF · Direction + Score + Expand Chevron
            Button {
                withAnimation(.snappy(duration: 0.2)) {
                    if isExpanded {
                        expandedTradeIDs.remove(rec.id)
                    } else {
                        expandedTradeIDs.insert(rec.id)
                    }
                }
            } label: {
                HStack(alignment: .center, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text("\(rec.symbol) · \(rec.timeframe)")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(palette.primaryInk)
                            Text(rec.direction)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(rec.direction == "LONG" ? palette.longEmerald : palette.shortCrimson)
                        }
                        HStack(spacing: 6) {
                            Text("\(rec.outcomeLabel)\(netRTag)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(outcomeColor)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(outcomeColor.opacity(0.16), in: Capsule())
                                .overlay(Capsule().strokeBorder(outcomeColor.opacity(0.45), lineWidth: 0.75))

                            Text(rec.section)
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }

                    Spacer()

                    VStack(alignment: .trailing, spacing: 2) {
                        Text("\(Int(rec.scorePercent.rounded()))%")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(palette.champagneGold)
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }
            }
            .buttonStyle(.plain)

            Divider().overlay(palette.hairlineDivider)

            // Concise Always-Visible Core Forensics Rows
            forensicsRow(label: "Why Given", value: rec.whyGiven)
            if !rec.confirmingStrategies.isEmpty {
                forensicsRow(label: "Strategies", value: rec.confirmingStrategies.joined(separator: " · "))
            }
            forensicsRow(label: rec.isLoss ? "Loss Cause" : "Diagnosis", value: rec.winLossDiagnosis)

            // Expanded Complete Forensics (Concepts, News/Macro, Psychology, Execution Levels)
            if isExpanded {
                VStack(alignment: .leading, spacing: 6) {
                    Divider().overlay(palette.hairlineDivider)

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
                    forensicsRow(
                        label: "Execution",
                        value: "Entry \(formatCompact(rec.entryPrice)) · SL \(formatCompact(rec.stopLoss)) · TP1 \(formatCompact(rec.target1)) · R:R 1:\(String(format: "%.1f", rec.plannedRR)) · MFE \(mfeText) / MAE \(maeText) · \(rec.barsHeld) bars"
                    )

                    if !rec.rejectionReasons.isEmpty {
                        forensicsRow(label: "Filter Notes", value: rec.rejectionReasons.joined(separator: "; "))
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(14)
        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.08)
    }

    private func forensicsRow(label: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(palette.secondaryInk)
                .frame(width: 78, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundStyle(palette.primaryInk)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func formatCompact(_ price: Double) -> String {
        if abs(price) >= 1_000 { return String(format: "%.1f", price) }
        if abs(price) >= 10 { return String(format: "%.2f", price) }
        return String(format: "%.4f", price)
    }

    // MARK: - SECTION 1: System Logs (Crashes, Errors & Normal Runtime Logs)

    private var systemLogsSection: some View {
        let crashes = coordinator.crashLogStore.entries
        let allLogs = coordinator.diagnosticLog.entries
        let errorLogs = coordinator.diagnosticLog.errorAndCriticalEntries
        let normalLogs = allLogs.filter { $0.severity == .info }

        return VStack(spacing: 13) {
            // Filter Pills: All | Crashes | Errors | Normal
            HStack(spacing: 4) {
                ForEach(SystemLogFilter.allCases) { f in
                    let isSelected = (systemFilter == f)
                    let badgeCount: Int = {
                        switch f {
                        case .all: return crashes.count + allLogs.count
                        case .crashes: return crashes.count
                        case .errors: return errorLogs.count
                        case .normal: return normalLogs.count
                        }
                    }()
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            systemFilter = f
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(f.rawValue)
                                .font(.caption.weight(isSelected ? .bold : .medium))
                            if badgeCount > 0 {
                                Text("\(badgeCount)")
                                    .font(.system(size: 9, weight: .bold).monospacedDigit())
                                    .foregroundStyle(f == .crashes || f == .errors ? palette.shortCrimson : palette.secondaryInk)
                            }
                        }
                        .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(palette.isLight ? Color.white.opacity(0.95) : palette.elevatedSurface)
                                    .shadow(color: Color.black.opacity(palette.isLight ? 0.06 : 0.2), radius: 6, y: 2)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 20, glowIntensity: 0.08)

            // Single Clean Export System Logs Action + Copy + Clear
            HStack(spacing: 8) {
                if let url = systemExportURL {
                    ShareLink(item: url) {
                        HStack(spacing: 6) {
                            Image(systemName: "square.and.arrow.up")
                            Text("Share System Logs (JSON)")
                                .font(.subheadline.weight(.bold))
                        }
                        .foregroundStyle(palette.onAccentInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(palette.champagneGold, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                } else {
                    Button {
                        systemExportURL = TradeForensicsExporter.exportSystemLogsJSONFile(
                            coordinator: coordinator,
                            appVersion: appVersion,
                            appBuild: appBuild
                        )
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.badge.arrow.up")
                            Text("Export System Logs (JSON)")
                                .font(.subheadline.weight(.bold))
                        }
                        .foregroundStyle(palette.onAccentInk)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(palette.champagneGold, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    let iso = ISO8601DateFormatter()
                    var parts: [String] = []
                    for c in crashes {
                        parts.append("[CRASH][\(c.source.rawValue)] \(iso.string(from: c.timestamp)) \(c.crashType): \(c.summary)")
                    }
                    for e in allLogs.prefix(80) {
                        parts.append("[\(e.severity.rawValue)][\(e.category.rawValue)] \(iso.string(from: e.timestamp)): \(e.message)")
                    }
                    UIPasteboard.general.string = SecretRedactor.redact(parts.joined(separator: "\n"))
                    showCopiedToast("Copied system logs")
                } label: {
                    Image(systemName: "doc.on.clipboard")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(palette.primaryInk)
                        .frame(width: 44, height: 44)
                        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 15, glowIntensity: 0.08)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy system logs")
            }

            if let msg = copiedFeedback {
                Text(msg)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.longEmerald)
            }

            // Crash Logs Block (shown in All & Crashes)
            if (systemFilter == .all || systemFilter == .crashes) && !crashes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Crash & Hang Reports (\(crashes.count))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.shortCrimson)
                        .padding(.horizontal, 4)

                    ForEach(crashes) { crash in
                        crashLogCard(crash)
                    }
                }
            }

            // Runtime / Error Logs List
            if systemFilter != .crashes {
                let displayedLogs: [DiagnosticLogSnapshot] = {
                    switch systemFilter {
                    case .all: return allLogs
                    case .errors: return errorLogs
                    case .normal: return normalLogs
                    case .crashes: return []
                    }
                }()

                if displayedLogs.isEmpty && (systemFilter != .all || crashes.isEmpty) {
                    VStack(spacing: 8) {
                        Image(systemName: "checkmark.shield")
                            .font(.system(size: 28, weight: .light))
                            .foregroundStyle(palette.longEmerald)
                        Text(systemFilter == .errors ? "Zero Errors Recorded" : "No Logs Yet")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.primaryInk)
                        Text("All runtime logs, warnings, feed errors, and crash breadcrumbs are automatically scrubbed of API keys.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                            .multilineTextAlignment(.center)
                    }
                    .padding(22)
                    .frame(maxWidth: .infinity)
                    .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.08)
                } else if !displayedLogs.isEmpty {
                    LazyVStack(spacing: 8) {
                        ForEach(displayedLogs.prefix(120)) { entry in
                            runtimeLogRow(entry)
                        }
                    }
                }
            } else if crashes.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "checkmark.seal.fill")
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(palette.longEmerald)
                    Text("Zero Crashes Recorded")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(palette.primaryInk)
                    Text("MetricKit hangs, uncaught exceptions, and POSIX crash breadcrumbs appear here automatically.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                        .multilineTextAlignment(.center)
                }
                .padding(22)
                .frame(maxWidth: .infinity)
                .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.08)
            }

            // Collapsible Live Feed Health Check
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            showFeedHealth.toggle()
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "stethoscope")
                                .foregroundStyle(palette.champagneGold)
                            Text("Feed Health & Latency")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                            Spacer()
                            Image(systemName: showFeedHealth ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(palette.tertiaryInk)
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        showFeedHealth = true
                        Task { await coordinator.runFeedHealthCheck() }
                    } label: {
                        if coordinator.isCheckingHealth {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Check")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(palette.champagneGold)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(palette.champagneGold.opacity(0.12), in: Capsule())
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(coordinator.isCheckingHealth)
                }

                if showFeedHealth {
                    if coordinator.feedHealthResults.isEmpty {
                        Text("Tap Check to test all OHLCV, positioning, calendar, and news feeds.")
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                    } else {
                        ForEach(coordinator.feedHealthResults) { entry in
                            HStack(spacing: 8) {
                                Image(systemName: entry.healthy ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                    .foregroundStyle(entry.healthy ? palette.longEmerald : palette.shortCrimson)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(entry.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(palette.primaryInk)
                                    Text(entry.detail)
                                        .font(.caption2)
                                        .foregroundStyle(palette.secondaryInk)
                                }
                                Spacer()
                                if entry.latencyMs > 0 {
                                    Text("\(Int(entry.latencyMs.rounded()))ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(palette.tertiaryInk)
                                }
                            }
                        }
                    }
                }
            }
            .padding(14)
            .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 18, glowIntensity: 0.08)

            // Maintenance Controls
            HStack(spacing: 10) {
                Button(role: .destructive) {
                    coordinator.diagnosticLog.clear()
                    coordinator.crashLogStore.clear()
                    systemExportURL = nil
                } label: {
                    Label("Clear Logs", systemImage: "eraser")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .sovereignGlassCard(palette: palette, accent: nil, cornerRadius: 14, glowIntensity: 0.06)
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.secondaryInk)

                Button(role: .destructive) {
                    showResetConfirmation = true
                } label: {
                    Label("Reset All Data", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .sovereignGlassCard(palette: palette, accent: palette.shortCrimson, cornerRadius: 14, glowIntensity: 0.06)
                }
                .buttonStyle(.plain)
                .foregroundStyle(palette.shortCrimson)
            }
        }
    }

    private func crashLogCard(_ crash: CrashLogSnapshot) -> some View {
        let isExpanded = expandedCrashIDs.contains(crash.id)
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(crash.source.rawValue.uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.onDestructiveInk)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(palette.shortCrimson, in: Capsule())
                Text("v\(crash.appVersion) (\(crash.appBuild))")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.secondaryInk)
                Spacer()
                Text(crash.timestamp.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
            }

            Text(crash.crashType)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.primaryInk)

            Text(crash.summary)
                .font(.caption)
                .foregroundStyle(palette.secondaryInk)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if isExpanded {
                        expandedCrashIDs.remove(crash.id)
                    } else {
                        expandedCrashIDs.insert(crash.id)
                    }
                }
            } label: {
                Label(isExpanded ? "Hide Stack Trace" : "Inspect Stack Trace", systemImage: isExpanded ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.champagneGold)
            }
            .buttonStyle(.plain)

            if isExpanded {
                ScrollView(.horizontal, showsIndicators: true) {
                    Text(crash.stackTrace)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(palette.secondaryInk)
                        .textSelection(.enabled)
                }
                .padding(8)
                .background(palette.elevatedSurface.opacity(0.8), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
        }
        .padding(12)
        .sovereignGlassCard(palette: palette, accent: palette.shortCrimson, cornerRadius: 16, glowIntensity: 0.10)
    }

    private func runtimeLogRow(_ entry: DiagnosticLogSnapshot) -> some View {
        let sevColor: Color = {
            switch entry.severity {
            case .info: return palette.secondaryInk
            case .warn: return palette.trapAmber
            case .error: return palette.shortCrimson
            }
        }()
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(entry.severity.rawValue)
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(sevColor)
                Text(entry.category.rawValue)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(palette.macroIceBlue)
                Spacer()
                Text(entry.timestamp.formatted(date: .abbreviated, time: .standard))
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(palette.tertiaryInk)
            }
            Text(entry.message)
                .font(.caption)
                .foregroundStyle(palette.primaryInk)
                .fixedSize(horizontal: false, vertical: true)
            if let detail = entry.detail, !detail.isEmpty {
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryInk)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .sovereignGlassCard(palette: palette, accent: entry.severity == .error ? palette.shortCrimson : nil, cornerRadius: 14, glowIntensity: 0.06)
    }

    private func showCopiedToast(_ message: String) {
        copiedFeedback = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.2))
            if copiedFeedback == message {
                copiedFeedback = nil
            }
        }
    }
}
