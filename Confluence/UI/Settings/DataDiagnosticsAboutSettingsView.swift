import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SignalEngine

private enum SettingsExportError: Error, LocalizedError, Sendable {
    case generationFailed(String)

    var errorDescription: String? {
        switch self {
        case .generationFailed(let label):
            return "Could not generate \(label) export file."
        }
    }
}

@MainActor
@Observable
private final class SettingsExportFeedbackState {
    var errorMessage: String?
}

private struct SettingsJSONExportFile: Transferable, Sendable {
    let label: String
    let generateURL: @MainActor @Sendable () -> URL?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .json) { item in
            guard let url = await item.generateURL() else {
                throw SettingsExportError.generationFailed(item.label)
            }
            return SentTransferredFile(url)
        }
    }
}

private struct SettingsCSVExportFile: Transferable, Sendable {
    let label: String
    let generateURL: @MainActor @Sendable () -> URL?

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(exportedContentType: .commaSeparatedText) { item in
            guard let url = await item.generateURL() else {
                throw SettingsExportError.generationFailed(item.label)
            }
            return SentTransferredFile(url)
        }
    }
}

/// Settings Category 5: Data, Diagnostics & About
/// Hosts Versioned Backup & Restore (with 1-tap Clipboard JSON fallback for LiveContainer),
/// single-tap Transferable CSV exports, Diagnostics Hub, Searchable Glossary, Risk Disclosure & About.
public struct DataDiagnosticsAboutSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme

    @State private var importMode: BackupImportMode = .merge
    @State private var showFileImporter = false
    @State private var backupStatusMessage: String?
    @State private var backupStatusIsError = false
    @State private var pendingReplaceData: Data?
    @State private var pendingReplaceSourceLabel: String = ""
    @State private var showReplaceConfirm = false
    @State private var showOnboardingReplay = false
    @State private var exportFeedback = SettingsExportFeedbackState()

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    private func makeBackupJSONExport() -> SettingsJSONExportFile {
        let coord = coordinator
        let feedback = exportFeedback
        return SettingsJSONExportFile(label: "Full Backup (JSON)") { [coord, feedback] in
            if let url = coord.exportBackupArchiveURL() {
                feedback.errorMessage = nil
                return url
            }
            feedback.errorMessage = "Could not build JSON backup file. Check available storage and try again."
            return nil
        }
    }

    private func makeTradeLedgerCSVExport() -> SettingsCSVExportFile {
        let coord = coordinator
        let feedback = exportFeedback
        return SettingsCSVExportFile(label: "Trade Ledger (CSV)") { [coord, feedback] in
            if let url = coord.exportTradeLedgerCSVURL() {
                feedback.errorMessage = nil
                return url
            }
            feedback.errorMessage = "Could not build Trade Ledger CSV. Check available storage and try again."
            return nil
        }
    }

    private func makeJournalCSVExport() -> SettingsCSVExportFile {
        let coord = coordinator
        let feedback = exportFeedback
        return SettingsCSVExportFile(label: "Automatic Journal (CSV)") { [coord, feedback] in
            if let url = coord.exportJournalCSVURL() {
                feedback.errorMessage = nil
                return url
            }
            feedback.errorMessage = "Could not build Automatic Journal CSV. Check available storage and try again."
            return nil
        }
    }

    private func performRestore(data: Data, mode: BackupImportMode, sourceLabel: String) {
        do {
            let summary = try coordinator.importBackupArchive(from: data, mode: mode)
            backupStatusIsError = false
            backupStatusMessage = "Restored \(sourceLabel) v\(summary.schemaVersion) backup: \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries."
        } catch {
            backupStatusIsError = true
            backupStatusMessage = SecretRedactor.redact(error.localizedDescription)
        }
    }

    private func handleRestoreRequest(data: Data, sourceLabel: String) {
        if importMode == .replace {
            pendingReplaceData = data
            pendingReplaceSourceLabel = sourceLabel
            showReplaceConfirm = true
        } else {
            performRestore(data: data, mode: .merge, sourceLabel: sourceLabel)
        }
    }

    public var body: some View {
        Form {
            Section {
                NavigationLink {
                    DiagnosticsHubView(coordinator: coordinator)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(DesignTokens.Typography.heroTitle)
                            .foregroundStyle(theme.accent)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Logs & Trade Forensics")
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(theme.textPrimary)
                            Text("System/Crash Logs · 5d/7d AI Trade Analysis Export")
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }
            } header: {
                SettingsSectionHeader("Logs & Analysis", helpKey: .diagnosticsAndLogs)
            } footer: {
                Text("Two clean sections: System Logs (crashes, errors, warnings & normal logs) and Trade Forensics (5-day / 7-day / 30-day per-trade analysis bundle).")
            }
            .listRowBackground(theme.surface)

            Section {
                ShareLink(
                    item: makeBackupJSONExport(),
                    preview: SharePreview("Confluence_Backup.json", image: Image(systemName: "externaldrive.badge.plus"))
                ) {
                    Label("Export Full Backup (JSON)", systemImage: "square.and.arrow.up")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)

                ShareLink(
                    item: makeTradeLedgerCSVExport(),
                    preview: SharePreview("Confluence_Trade_Ledger.csv", image: Image(systemName: "tablecells"))
                ) {
                    Label("Export Trade Ledger (CSV)", systemImage: "tablecells")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)

                ShareLink(
                    item: makeJournalCSVExport(),
                    preview: SharePreview("Confluence_Trade_Journal.csv", image: Image(systemName: "doc.text"))
                ) {
                    Label("Export Automatic Journal (CSV)", systemImage: "doc.text")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)

                if let exportError = exportFeedback.errorMessage {
                    Label(exportError, systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.negative)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Picker("Restore Mode", selection: $importMode) {
                    ForEach(BackupImportMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }

                if importMode == .replace {
                    Label(
                        "Replace mode overwrites all local signals, outcomes, automatic journal entries, trap logs, and settings after confirmation.",
                        systemImage: "exclamationmark.triangle.fill"
                    )
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    showFileImporter = true
                } label: {
                    Label("Restore Backup From File", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(importMode == .replace ? theme.negative : theme.accent)

                Button {
                    guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty
                    else {
                        backupStatusIsError = true
                        backupStatusMessage = "Clipboard is empty — copy a Confluence backup JSON first."
                        return
                    }
                    handleRestoreRequest(data: Data(text.utf8), sourceLabel: "clipboard")
                } label: {
                    Label("Restore From Clipboard JSON", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(importMode == .replace ? theme.negative : theme.accent)

                if let msg = backupStatusMessage {
                    Label(msg, systemImage: backupStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(backupStatusIsError ? theme.negative : theme.positive)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.backupAndRestore.copy.label, helpKey: .backupAndRestore)
            } footer: {
                Text("Keychain API keys are never included in backups, CSV cells are formula-escaped, and every export is scrubbed by SecretRedactor.")
            }
            .listRowBackground(theme.surface)

            Section("Learning, Legal & About") {
                NavigationLink {
                    GlossaryView()
                } label: {
                    Label("Quant & Trading Glossary (\(GlossaryView.allTerms.count) Terms)", systemImage: "book.closed")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }

                NavigationLink {
                    RiskDisclosureView()
                } label: {
                    Label("Risk Disclosure & Methodology", systemImage: "exclamationmark.shield")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }

                Button {
                    showOnboardingReplay = true
                } label: {
                    Label("Replay First-Run Onboarding", systemImage: "arrow.counterclockwise")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)

                NavigationLink {
                    AboutDeveloperSettingsView()
                } label: {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Image(systemName: "info.circle.fill")
                            .font(DesignTokens.Typography.heroTitle)
                            .foregroundStyle(theme.accent)
                            .frame(width: 28)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("About Confluence & Developer")
                                .font(DesignTokens.Typography.sectionTitle)
                                .foregroundStyle(theme.textPrimary)
                            Text("v\(appVersion) · Developer : Bilal")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                        }
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Data, Diagnostics & About")
        .navigationBarTitleDisplayMode(.inline)
        .fullScreenCover(isPresented: $showOnboardingReplay) {
            OnboardingFlowView(isReplay: true) {
                showOnboardingReplay = false
            }
            .environment(\.designTheme, theme)
        }
        .confirmationDialog(
            "Replace All Local Data?",
            isPresented: $showReplaceConfirm,
            titleVisibility: .visible
        ) {
            Button("Replace All Local Data", role: .destructive) {
                if let data = pendingReplaceData {
                    performRestore(data: data, mode: .replace, sourceLabel: pendingReplaceSourceLabel)
                }
                pendingReplaceData = nil
                pendingReplaceSourceLabel = ""
            }
            Button("Cancel", role: .cancel) {
                pendingReplaceData = nil
                pendingReplaceSourceLabel = ""
            }
        } message: {
            Text("This will permanently replace all local signals, passive outcomes, automatic journal entries, trap logs, and app settings with the selected backup. Keychain API keys are not affected.")
        }
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.json],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                do {
                    let data = try Data(contentsOf: url)
                    handleRestoreRequest(data: data, sourceLabel: "file")
                } catch {
                    backupStatusIsError = true
                    backupStatusMessage = SecretRedactor.redact(error.localizedDescription)
                }
            case .failure(let err):
                backupStatusIsError = true
                backupStatusMessage = SecretRedactor.redact(err.localizedDescription)
            }
        }
    }
}
