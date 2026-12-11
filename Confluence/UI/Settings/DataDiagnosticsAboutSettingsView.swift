import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SignalEngine

/// Settings Category 5: Data, Diagnostics & About
/// Hosts Versioned Backup & Restore (with 1-tap Clipboard JSON fallback for LiveContainer), CSV exports, Diagnostics Hub, Searchable Glossary, Risk Disclosure & About.
public struct DataDiagnosticsAboutSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @State private var importMode: BackupImportMode = .merge
    @State private var showFileImporter = false
    @State private var backupStatusMessage: String?
    @State private var backupStatusIsError = false
    @State private var preparedBackupURL: URL?

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    public var body: some View {
        Form {
            Section {
                NavigationLink {
                    DiagnosticsHubView(coordinator: coordinator, palette: palette)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles.rectangle.stack")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(palette.champagneGold)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Logs & Trade Forensics")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                            Text("System/Crash Logs · 5d/7d AI Trade Analysis Export")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
            } header: {
                SettingsSectionHeader("Logs & Analysis", helpKey: .diagnosticsAndLogs)
            } footer: {
                Text("Two clean sections: System Logs (crashes, errors & normal logs) and Trade Forensics (5-day / 7-day per-trade analysis bundle ready for Antigravity).")
            }
            .listRowBackground(palette.surface)

            Section {
                if let backupURL = preparedBackupURL {
                    ShareLink(item: backupURL) {
                        Label("Share Full Backup File", systemImage: "square.and.arrow.up")
                    }
                } else {
                    Button {
                        preparedBackupURL = coordinator.exportBackupArchiveURL()
                    } label: {
                        Label("Export Full Backup (JSON)", systemImage: "externaldrive.badge.plus")
                    }
                }

                Picker("Restore Mode", selection: $importMode) {
                    ForEach(BackupImportMode.allCases) { m in
                        Text(m.rawValue).tag(m)
                    }
                }

                Button {
                    showFileImporter = true
                } label: {
                    Label("Restore Backup From File", systemImage: "square.and.arrow.down")
                }

                Button {
                    guard let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !text.isEmpty
                    else {
                        backupStatusIsError = true
                        backupStatusMessage = "Clipboard is empty — copy a Confluence backup JSON first."
                        return
                    }
                    do {
                        let summary = try coordinator.importBackupArchive(from: Data(text.utf8), mode: importMode)
                        backupStatusIsError = false
                        backupStatusMessage = "Restored clipboard v\(summary.schemaVersion) backup: \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries."
                    } catch {
                        backupStatusIsError = true
                        backupStatusMessage = error.localizedDescription
                    }
                } label: {
                    Label("Restore From Clipboard JSON", systemImage: "doc.on.clipboard")
                }

                if let msg = backupStatusMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(backupStatusIsError ? palette.shortCrimson : palette.longEmerald)
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.backupAndRestore.copy.label, helpKey: .backupAndRestore)
            } footer: {
                Text("Keychain API keys are never included in backups, and every export is scrubbed by SecretRedactor.")
            }
            .listRowBackground(palette.surface)

            Section("Learning, Legal & About") {
                NavigationLink {
                    GlossaryView(palette: palette)
                } label: {
                    Label("Quant & Trading Glossary (\(GlossaryView.allTerms.count) Terms)", systemImage: "book.closed")
                }

                NavigationLink {
                    RiskDisclosureView(palette: palette)
                } label: {
                    Label("Risk Disclosure & Methodology", systemImage: "exclamationmark.shield")
                }

                Button {
                    coordinator.settings.payload.hasCompletedOnboarding = false
                } label: {
                    Label("Replay First-Run Onboarding", systemImage: "arrow.counterclockwise")
                }

                NavigationLink {
                    AboutDeveloperSettingsView(palette: palette)
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "info.circle.fill")
                            .font(.body.weight(.semibold))
                            .foregroundStyle(palette.champagneGold)
                            .frame(width: 26)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("About Confluence & Developer")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(palette.primaryInk)
                            Text("v\(appVersion) · Developer : Bilal")
                                .font(.caption)
                                .foregroundStyle(palette.secondaryInk)
                        }
                    }
                }
            }
            .listRowBackground(palette.surface)
        }
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Data, Diagnostics & About")
        .navigationBarTitleDisplayMode(.inline)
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
                    let summary = try coordinator.importBackupArchive(from: data, mode: importMode)
                    backupStatusIsError = false
                    backupStatusMessage = "Restored v\(summary.schemaVersion) backup: \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries."
                } catch {
                    backupStatusIsError = true
                    backupStatusMessage = error.localizedDescription
                }
            case .failure(let err):
                backupStatusIsError = true
                backupStatusMessage = err.localizedDescription
            }
        }
    }
}
