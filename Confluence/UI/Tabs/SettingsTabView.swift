import SwiftUI
import SignalEngine

/// Clean 5-category Drill-Down Settings Hub with a top-level `Show Advanced Settings` toggle (default OFF).
public struct SettingsTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    private var themeSummary: String {
        let mode = coordinator.settings.payload.appearanceMode.rawValue
        if coordinator.settings.payload.appearanceMode != .light && coordinator.settings.payload.usePureBlackAMOLED {
            return "\(mode) (Pure Black) · \(coordinator.settings.payload.cardDensity.rawValue)"
        }
        return "\(mode) · \(coordinator.settings.payload.cardDensity.rawValue)"
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AppearanceFeedbackSettingsView(coordinator: coordinator, palette: palette)
                    } label: {
                        settingsRow(
                            icon: "paintbrush.fill",
                            color: theme.accent,
                            title: "Appearance & Feedback",
                            subtitle: themeSummary
                        )
                    }
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        AlertsSettingsView(coordinator: coordinator, palette: palette)
                    } label: {
                        settingsRow(
                            icon: "bell.badge.fill",
                            color: theme.negative,
                            title: "Alerts",
                            subtitle: "\(coordinator.notificationStatusDescription) · \(coordinator.unreadNotificationCount) unread"
                        )
                    }
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        MarketsFeedsSettingsView(coordinator: coordinator, palette: palette)
                    } label: {
                        settingsRow(
                            icon: "antenna.radiowaves.left.and.right",
                            color: theme.textSecondary,
                            title: "Markets & Data",
                            subtitle: "\(coordinator.settings.payload.enabledMarkets.count) markets · Automatic feeds"
                        )
                    }
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        SignalRulesSettingsView(coordinator: coordinator, palette: palette)
                    } label: {
                        let aiBadge = coordinator.settings.payload.geminiEnabled ? coordinator.settings.payload.aiProvider.shortLabel : "Native"
                        settingsRow(
                            icon: "waveform.path.ecg",
                            color: theme.positive,
                            title: "Signal Rules & AI",
                            subtitle: "Strength ≥\(Int(coordinator.settings.payload.minimumConfidencePercent.rounded())) · 1:\(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward)) · \(aiBadge)"
                        )
                    }
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        DataDiagnosticsAboutSettingsView(coordinator: coordinator, palette: palette)
                    } label: {
                        settingsRow(
                            icon: "stethoscope",
                            color: theme.warning,
                            title: "Data, Diagnostics & About",
                            subtitle: "v\(appVersion) · \(coordinator.diagnosticLog.errorOnlyCount) errors · \(coordinator.crashLogStore.entries.count) crashes"
                        )
                    }
                    .listRowBackground(theme.surface)
                } header: {
                    Text("Configuration")
                }

                Section {
                    Toggle(isOn: $coordinator.settings.payload.showAdvancedSettings) {
                        HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(SettingHelpKey.showAdvancedSettings.copy.label)
                                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Text(SettingHelpKey.showAdvancedSettings.copy.subtitle)
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textSecondary)
                            }
                            Spacer(minLength: DesignTokens.Spacing.xxs)
                            ConfluenceInfoButton(.showAdvancedSettings)
                        }
                    }
                    .tint(theme.accent)
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .listRowBackground(theme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .background(theme.canvas.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NotificationBellButton(
                        unreadCount: coordinator.unreadNotificationCount,
                        palette: palette
                    ) {
                        coordinator.isNotificationInboxPresented = true
                    }
                }
            }
        }
    }

    private func settingsRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.sm) {
            ZStack {
                RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                    .fill(color.opacity(0.16))
                    .frame(width: 32, height: 32)
                Image(systemName: icon)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(color)
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
    }
}
