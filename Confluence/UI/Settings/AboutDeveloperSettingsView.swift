import SwiftUI

public struct AboutDeveloperSettingsView: View {
    @Environment(\.designTheme) private var theme

    @State private var showLicensesSheet = false

    private let developerProfileURL = URL(string: "https://github.com/Zayn9815")!
    private let projectRepositoryURL = URL(string: "https://github.com/Zayn9815/Confluence")!

    public init() {}

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    private var appBuild: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "7"
    }

    public var body: some View {
        Form {
            Section("Application") {
                infoRow(title: "App Name", value: "Confluence")
                infoRow(title: "Subtitle", value: "Confluence Terminal")
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Bundle ID")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("com.bilal.confluence")
                        .font(.caption.monospaced())
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Version")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("\(appVersion) (\(appBuild))")
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            }
            .listRowBackground(theme.surface)

            Section("Developer") {
                HStack {
                    Text("Developer : Bilal")
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                }
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)

                Link(destination: developerProfileURL) {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Label("GitHub Profile (@Zayn9815)", systemImage: "person.crop.circle")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.accent)
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }

                Link(destination: projectRepositoryURL) {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Label("Project Repository (Confluence)", systemImage: "chevron.left.forwardslash.chevron.right")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.accent)
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }
            }
            .listRowBackground(theme.surface)

            Section("Attribution & Legal") {
                Button {
                    showLicensesSheet = true
                } label: {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Label("Open-Source Licenses & Attribution", systemImage: "doc.plaintext")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(theme.textTertiary)
                            .accessibilityHidden(true)
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }

                Text("Confluence is strictly a read-only analytical terminal with automatic Signal Journal tracking. It never executes real orders, connects brokerage accounts, or stores trading private keys.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .listRowBackground(theme.surface)
        }
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("About & Developer")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showLicensesSheet) {
            OpenSourceAttributionSheet()
                .environment(\.designTheme, theme)
        }
    }

    private func infoRow(title: String, value: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            Text(title)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.textPrimary)
            Spacer()
            Text(value)
                .font(DesignTokens.Typography.body)
                .foregroundStyle(theme.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct OpenSourceAttributionSheet: View {
    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Interactive Charting Engines") {
                    licenseRow("TradingView Full Web", "Persistent embedded TradingView web chart with automatic symbol & timeframe sync")
                    licenseRow("Confluence Native Levels Canvas", "Zero-dependency SwiftUI Canvas engine for Trade Replay pins and live Entry/SL/TP overlays")
                }
                .listRowBackground(theme.surface)

                Section("SwiftUI Packages (MIT)") {
                    licenseRow("exyte/PopupView", "MIT License — Translucent floating live alert banners")
                }
                .listRowBackground(theme.surface)

                Section("Public Data & Research Attribution") {
                    licenseRow("CFTC Commitments of Traders", "Public Domain Socrata JSON (publicreporting.cftc.gov)")
                    licenseRow("Behavioral Finance Foundations", "Carol Osler (Stop-Loss Clustering), Barber & Odean (Attention FOMO), Kahneman & Tversky / Shefrin & Statman (Disposition Effect)")
                }
                .listRowBackground(theme.surface)
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .themedCanvasBackground()
            .navigationTitle("Licenses & Attribution")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(DesignTokens.Typography.sectionTitle)
                }
            }
        }
    }

    private func licenseRow(_ title: String, _ desc: String) -> some View {
        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
            Text(title)
                .font(DesignTokens.Typography.sectionTitle)
                .foregroundStyle(theme.textPrimary)
            Text(desc)
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, DesignTokens.Spacing.xxs)
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    NavigationStack {
        AboutDeveloperSettingsView()
    }
    .environment(\.designTheme, .resolve(colorScheme: .dark))
}
