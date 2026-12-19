import SwiftUI
import SignalEngine

/// Pre-restore diff & integrity preview sheet presented before committing any File or Clipboard backup restore.
/// - Screen Job: Verify archive schema, SHA-256 checksum, local-vs-incoming record counts, and settings diff before writing.
/// - Surface Split: Solid Content-Layer cards inside `ScrollView`; system Liquid Glass `NavigationStack` sheet toolbar.
public struct BackupRestorePreviewSheet: View {
    public let preview: BackupRestorePreview
    public let mode: BackupImportMode
    public let sourceLabel: String
    public let onConfirm: (_ restoreSettingsInMerge: Bool) -> Void
    public let onCancel: () -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var restoreSettingsInMerge: Bool

    public init(
        preview: BackupRestorePreview,
        mode: BackupImportMode,
        sourceLabel: String,
        onConfirm: @escaping (_ restoreSettingsInMerge: Bool) -> Void,
        onCancel: @escaping () -> Void
    ) {
        self.preview = preview
        self.mode = mode
        self.sourceLabel = sourceLabel
        self.onConfirm = onConfirm
        self.onCancel = onCancel
        _restoreSettingsInMerge = State(initialValue: mode == .merge ? preview.willRestoreSettings : false)
    }

    private var isDestructiveReplace: Bool {
        mode == .replace || preview.willOverwriteLocalData
    }

    private var formattedExportDate: String {
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = iso.date(from: preview.exportedAtISO8601) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        let fallbackISO = ISO8601DateFormatter()
        if let date = fallbackISO.date(from: preview.exportedAtISO8601) {
            return date.formatted(date: .abbreviated, time: .shortened)
        }
        return preview.exportedAtISO8601
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                    if isDestructiveReplace {
                        destructiveReplaceBanner
                    }

                    archiveMetadataCard
                    recordDiffTableCard
                    settingsDiffCard
                    keychainExclusionNotice
                    confirmActionButton
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.top, DesignTokens.Spacing.sm)
                .padding(.bottom, DesignTokens.Spacing.xl)
            }
            .themedCanvasBackground()
            .navigationTitle(isDestructiveReplace ? "Review Replace Restore" : "Review Merge Restore")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        onCancel()
                    }
                }
            }
        }
    }

    // MARK: - Content-Layer Cards

    private var destructiveReplaceBanner: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundStyle(theme.negative)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                Text("Destructive Full Replace")
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.negative)
                Text("All local signals, calibration outcomes, automatic journal entries, trap logs, and app settings will be permanently replaced with this backup.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.negative.opacity(0.12), in: RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
                .strokeBorder(theme.negative.opacity(0.40), lineWidth: 1.0)
        )
        .accessibilityElement(children: .combine)
    }

    private var archiveMetadataCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                Text("Backup Snapshot")
                    .font(DesignTokens.Typography.sectionTitle)
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                integrityStatusBadge
            }

            Divider().overlay(theme.hairline)

            metadataRow("Source", value: sourceLabel.capitalized)
            metadataRow("Schema", value: "v\(preview.archiveSchemaVersion) (App v\(preview.appVersion))")
            metadataRow("Exported", value: formattedExportDate)
            metadataRow("Restore Mode", value: mode.rawValue)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private var integrityStatusBadge: some View {
        let icon: String
        let text: String
        let tone: Color
        if preview.integrityVerified {
            icon = "checkmark.shield.fill"
            text = "SHA-256 Verified"
            tone = theme.positive
        } else if preview.isLegacyUnverifiedSchema {
            icon = "exclamationmark.shield.fill"
            text = "Legacy Unverified"
            tone = theme.warning
        } else {
            icon = "exclamationmark.triangle.fill"
            text = "Unverified"
            tone = theme.warning
        }
        return Label(text, systemImage: icon)
            .font(DesignTokens.Typography.caption.weight(.semibold))
            .foregroundStyle(tone)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(tone.opacity(0.14), in: Capsule())
    }

    private var recordDiffTableCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("Local vs. Incoming Records")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text("Dataset")
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Local")
                        .frame(width: 52, alignment: .trailing)
                    Text("Backup")
                        .frame(width: 56, alignment: .trailing)
                    Text("Action")
                        .frame(width: 108, alignment: .trailing)
                }
                .font(DesignTokens.Typography.caption.weight(.semibold))
                .foregroundStyle(theme.textTertiary)
            }

            Divider().overlay(theme.hairline)

            diffRow(
                title: "Signals",
                localCount: preview.localSignalCount,
                archiveCount: preview.archiveSignalCount,
                actionText: isDestructiveReplace
                    ? "Replace (\(preview.archiveSignalCount))"
                    : "+\(preview.signalsToAdd) · \(preview.signalsToUpdate) upd",
                accent: isDestructiveReplace ? theme.negative : theme.accent
            )

            diffRow(
                title: "Outcomes",
                localCount: preview.localOutcomeCount,
                archiveCount: preview.archiveOutcomeCount,
                actionText: isDestructiveReplace
                    ? "Replace (\(preview.archiveOutcomeCount))"
                    : "\(preview.outcomesToImport) import" + (preview.outcomesSkippedByMonotonicGuard > 0 ? " · \(preview.outcomesSkippedByMonotonicGuard) kept" : ""),
                accent: isDestructiveReplace ? theme.negative : theme.positive
            )

            diffRow(
                title: "Auto Journal",
                localCount: preview.localTrackedJournalCount,
                archiveCount: preview.archiveTrackedJournalCount,
                actionText: isDestructiveReplace
                    ? "Replace (\(preview.archiveTrackedJournalCount))"
                    : "\(preview.journalEntriesToImport) import" + (preview.journalEntriesSkipped > 0 ? " · \(preview.journalEntriesSkipped) kept" : ""),
                accent: isDestructiveReplace ? theme.negative : theme.positive
            )

            diffRow(
                title: "Trap Logs",
                localCount: preview.localTrapLogCount,
                archiveCount: preview.archiveTrapLogCount,
                actionText: isDestructiveReplace
                    ? "Replace (\(preview.archiveTrapLogCount))"
                    : "\(preview.trapLogsToImport) import" + (preview.trapLogsSkipped > 0 ? " · \(preview.trapLogsSkipped) kept" : ""),
                accent: isDestructiveReplace ? theme.negative : theme.neutralAccent
            )

            if preview.archiveLegacyJournalCount > 0 || preview.localLegacyJournalCount > 0 {
                diffRow(
                    title: "Legacy Journal",
                    localCount: preview.localLegacyJournalCount,
                    archiveCount: preview.archiveLegacyJournalCount,
                    actionText: isDestructiveReplace ? "Replace" : "Import archive",
                    accent: theme.textSecondary
                )
            }

            if !isDestructiveReplace && preview.outcomesSkippedByMonotonicGuard > 0 {
                Text("Monotonic terminal protection keeps \(preview.outcomesSkippedByMonotonicGuard) higher-precedence local outcome(s) (e.g. TP2 over TP1).")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private var settingsDiffCard: some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
            Text("App Settings")
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)

            if mode == .merge {
                Toggle(isOn: $restoreSettingsInMerge) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Also restore app settings")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Text("Off by default in Merge mode so your current theme, watchlist, and alert rules stay intact.")
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .tint(theme.accent)
            } else {
                Text("Settings will be replaced with the archive configuration.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.warning)
            }

            if preview.settingsDiffSummary.isEmpty {
                Text("No settings differences detected against your current configuration.")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textTertiary)
            } else {
                Divider().overlay(theme.hairline)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text("Differences in Archive (\(preview.settingsDiffSummary.count))")
                        .font(DesignTokens.Typography.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                    ForEach(preview.settingsDiffSummary, id: \.self) { line in
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 5))
                                .foregroundStyle(theme.accent)
                                .padding(.top, 5)
                                .accessibilityHidden(true)
                            Text(line)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if preview.archiveHasValidTVChartURL {
                Label("Includes a validated TradingView chart URL.", systemImage: "link")
                    .font(DesignTokens.Typography.caption)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface()
    }

    private var keychainExclusionNotice: some View {
        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
            Image(systemName: "key.fill")
                .font(.caption)
                .foregroundStyle(theme.textSecondary)
                .padding(.top, 2)
                .accessibilityHidden(true)
            Text("Keychain API keys (Gemini, DeepSeek, OpenRouter, Finnhub) and encrypted TradingView session cookies are never included in backups and remain untouched.")
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(DesignTokens.Spacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentCardSurface(elevated: true, cornerRadius: DesignTokens.Radius.inner)
        .accessibilityElement(children: .combine)
    }

    private var confirmActionButton: some View {
        Button(role: isDestructiveReplace ? .destructive : nil) {
            onConfirm(mode == .merge ? restoreSettingsInMerge : true)
        } label: {
            Label(
                isDestructiveReplace ? "Replace All Local Data" : "Confirm Merge Restore",
                systemImage: isDestructiveReplace ? "exclamationmark.triangle.fill" : "square.and.arrow.down"
            )
            .font(DesignTokens.Typography.sectionTitle)
            .foregroundStyle(isDestructiveReplace ? theme.onStatusFill : theme.onAccent)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
            .padding(.horizontal, DesignTokens.Spacing.md)
            .background(
                isDestructiveReplace ? theme.negative : theme.accent,
                in: RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Helpers

    private func metadataRow(_ label: String, value: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Text(label)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
            Spacer(minLength: DesignTokens.Spacing.xs)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private func diffRow(
        title: String,
        localCount: Int,
        archiveCount: Int,
        actionText: String,
        accent: Color
    ) -> some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Text("Local \(localCount) · Backup \(archiveCount)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                    Text(actionText)
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(accent)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Text(title)
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("\(localCount)")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .frame(width: 52, alignment: .trailing)
                    Text("\(archiveCount)")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                        .frame(width: 56, alignment: .trailing)
                    Text(actionText)
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(accent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(width: 108, alignment: .trailing)
                }
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

#Preview("BackupRestorePreviewSheet — Merge") {
    BackupRestorePreviewSheet(
        preview: BackupRestorePreview(
            archiveSchemaVersion: 3,
            exportedAtISO8601: "2026-12-16T18:30:00Z",
            appVersion: "2.2.0",
            mode: .merge,
            integrityVerified: true,
            isLegacyUnverifiedSchema: false,
            archiveSignalCount: 48,
            archiveOutcomeCount: 112,
            archiveTrackedJournalCount: 95,
            archiveLegacyJournalCount: 0,
            archiveTrapLogCount: 34,
            localSignalCount: 14,
            localOutcomeCount: 98,
            localTrackedJournalCount: 82,
            localLegacyJournalCount: 0,
            localTrapLogCount: 28,
            archiveHasValidTVChartURL: true,
            signalsToAdd: 36,
            signalsToUpdate: 12,
            outcomesToImport: 19,
            outcomesSkippedByMonotonicGuard: 3,
            journalEntriesToImport: 18,
            journalEntriesSkipped: 5,
            trapLogsToImport: 9,
            trapLogsSkipped: 3,
            willOverwriteLocalData: false,
            willRestoreSettings: false,
            settingsDiffSummary: [
                "Entry timeframe: 1H -> 15m",
                "Minimum confidence score: 75 -> 78"
            ]
        ),
        mode: .merge,
        sourceLabel: "file",
        onConfirm: { _ in },
        onCancel: {}
    )
    .environment(\.designTheme, .resolve(colorScheme: .dark, themePreset: .champagneObsidian))
}
