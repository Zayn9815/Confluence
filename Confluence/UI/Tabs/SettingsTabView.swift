import SwiftUI
import SignalEngine

/// Clean 5-category Drill-Down Settings Hub with a top-level `Show Advanced Settings` toggle (default OFF).
public struct SettingsTabView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "2.1.0"
    }

    private var themeSummary: String {
        let p = coordinator.settings.payload
        let preset = p.terminalThemePreset.displayName
        let mode = p.appearanceMode.rawValue
        if p.appearanceMode != .light && p.usePureBlackAMOLED {
            return "\(preset) · \(mode) (Pure Black)"
        }
        return "\(preset) · \(mode) · \(p.cardDensity.rawValue)"
    }

    private var marketsDataSummary: String {
        let p = coordinator.settings.payload
        let marketCount = p.enabledMarkets.count
        var activeFeeds: [String] = []
        if p.economicCalendarEnabled { activeFeeds.append("Calendar") }
        if p.breakingNewsRadarEnabled { activeFeeds.append("News") }
        if p.positioningFeedsEnabled { activeFeeds.append("Positioning") }

        let customProvider = (p.tradFiProviderPreference != .auto || p.cryptoPrimaryExchange != .auto)
        let feedsSummary: String
        if activeFeeds.count == 3 {
            feedsSummary = customProvider ? "Custom providers · All feeds" : "All feeds active"
        } else if activeFeeds.isEmpty {
            feedsSummary = customProvider ? "Custom providers · Price only" : "Price feeds only"
        } else {
            let joined = activeFeeds.joined(separator: " + ")
            feedsSummary = customProvider ? "Custom · \(joined)" : joined
        }
        return "\(marketCount) markets · \(feedsSummary)"
    }

    private var clampedMinimumScore: Int {
        Int(max(70.0, coordinator.settings.payload.minimumConfidencePercent).rounded())
    }

    public var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        AppearanceFeedbackSettingsView(coordinator: coordinator)
                    } label: {
                        settingsRow(
                            icon: "paintbrush.fill",
                            color: theme.accent,
                            title: "Appearance & Feedback",
                            subtitle: themeSummary
                        )
                    }
                    .accessibilityIdentifier("settings.row.appearance")
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        AlertsSettingsView(coordinator: coordinator)
                    } label: {
                        settingsRow(
                            icon: "bell.badge.fill",
                            color: theme.negative,
                            title: "Alerts",
                            subtitle: "\(coordinator.notificationStatusDescription) · \(coordinator.unreadNotificationCount) unread"
                        )
                    }
                    .accessibilityIdentifier("settings.row.alerts")
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        MarketsFeedsSettingsView(coordinator: coordinator)
                    } label: {
                        settingsRow(
                            icon: "antenna.radiowaves.left.and.right",
                            color: theme.neutralAccent,
                            title: "Markets & Data",
                            subtitle: marketsDataSummary
                        )
                    }
                    .accessibilityIdentifier("settings.row.markets")
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        SignalRulesSettingsView(coordinator: coordinator)
                    } label: {
                        let aiBadge = coordinator.settings.payload.geminiEnabled ? coordinator.settings.payload.aiProvider.shortLabel : "Native"
                        settingsRow(
                            icon: "waveform.path.ecg",
                            color: theme.positive,
                            title: "Signal Rules & AI",
                            subtitle: "Score ≥\(clampedMinimumScore) · 1:\(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward)) · \(aiBadge)"
                        )
                    }
                    .accessibilityIdentifier("settings.row.signalRules")
                    .listRowBackground(theme.surface)

                    NavigationLink {
                        DataDiagnosticsAboutSettingsView(coordinator: coordinator)
                    } label: {
                        settingsRow(
                            icon: "stethoscope",
                            color: theme.warning,
                            title: "Data, Diagnostics & About",
                            subtitle: "v\(appVersion) · \(coordinator.diagnosticLog.errorOnlyCount) errors · \(coordinator.crashLogStore.entries.count) crashes"
                        )
                    }
                    .accessibilityIdentifier("settings.row.dataAbout")
                    .listRowBackground(theme.surface)
                } header: {
                    Text("Configuration")
                }

                Section {
                    Toggle(isOn: $coordinator.settings.payload.showAdvancedSettings) {
                        HStack(alignment: .center, spacing: DesignTokens.Spacing.xs) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(SettingHelpKey.showAdvancedSettings.copy.label)
                                    .font(DesignTokens.Typography.primaryLabel)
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
                    .accessibilityIdentifier("settings.toggle.advanced")
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    .listRowBackground(theme.surface)
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            .themedCanvasBackground()
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NotificationBellButton(
                        unreadCount: coordinator.unreadNotificationCount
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
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
            }
        }
        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
    }
}
