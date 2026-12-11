import SwiftUI
import SignalEngine

/// Clean 5-category Drill-Down Settings Hub matching settings.PNG:
/// Single grouped SapphireGlassCard (no card-inside-card glass) with flat tinted rounded-square
/// SF Symbol tiles, plus a separate "Show extra controls" toggle card.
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
        "Obsidian Sapphire"
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.lg) {
                    // Screen Title + Configuration Header (single unified header, zero duplicate nav bar)
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.md) {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            Text("Settings")
                                .font(.largeTitle.weight(.bold))
                                .foregroundStyle(theme.textPrimary)
                            Text("Configuration")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(theme.textSecondary)
                        }
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        SapphireGlassContainer(spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                SapphireHeaderCircleButton(
                                    systemImage: "arrow.clockwise",
                                    isLoading: coordinator.isScanning,
                                    accessibilityLabel: "Scan live markets"
                                ) {
                                    Task { await coordinator.scanAllMarkets() }
                                }

                                NotificationBellButton(
                                    unreadCount: coordinator.unreadNotificationCount,
                                    palette: palette
                                ) {
                                    coordinator.isNotificationInboxPresented = true
                                }
                            }
                        }
                    }
                    .padding(.top, DesignTokens.Spacing.xs)

                    // Grouped Settings Rows inside ONE SapphireGlassCard (zero card-inside-card glass)
                    VStack(spacing: 0) {
                        NavigationLink {
                            AppearanceFeedbackSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            settingsRow(
                                icon: "paintbrush.fill",
                                tint: Color(hex: 0x6366F1),
                                title: "Appearance & Feedback",
                                subtitle: themeSummary
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            AlertsSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            settingsRow(
                                icon: "bell.badge.fill",
                                tint: theme.negative,
                                title: "Alerts",
                                subtitle: "\(coordinator.notificationStatusDescription) · \(coordinator.unreadNotificationCount) unread"
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            MarketsFeedsSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            settingsRow(
                                icon: "antenna.radiowaves.left.and.right",
                                tint: theme.accent,
                                title: "Markets & Data",
                                subtitle: "\(coordinator.settings.payload.enabledMarkets.count) markets · Automatic feeds"
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            SignalRulesSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            let aiBadge = coordinator.settings.payload.geminiEnabled ? coordinator.settings.payload.aiProvider.shortLabel : "Native"
                            settingsRow(
                                icon: "waveform.path.ecg",
                                tint: theme.positive,
                                title: "Signal Rules & AI",
                                subtitle: "Strength ≥\(Int(coordinator.settings.payload.minimumConfidencePercent.rounded())) · 1:\(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward)) · \(aiBadge)"
                            )
                        }
                        .buttonStyle(.plain)

                        rowDivider

                        NavigationLink {
                            DataDiagnosticsAboutSettingsView(coordinator: coordinator, palette: palette)
                        } label: {
                            settingsRow(
                                icon: "stethoscope",
                                tint: theme.warning,
                                title: "Data, Diagnostics & About",
                                subtitle: "v\(appVersion) · \(coordinator.diagnosticLog.errorOnlyCount) errors · \(coordinator.crashLogStore.entries.count) crashes"
                            )
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)

                    // Standalone "Show extra controls" Toggle Card
                    HStack(alignment: .center, spacing: DesignTokens.Spacing.md) {
                        SapphireIconTile(
                            systemImage: "slider.horizontal.3",
                            tint: theme.accent,
                            size: 40,
                            cornerRadius: DesignTokens.Radius.control
                        )

                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xxs) {
                                Text(SettingHelpKey.showAdvancedSettings.copy.label)
                                    .font(DesignTokens.Typography.primaryLabel)
                                    .foregroundStyle(theme.textPrimary)
                                ConfluenceInfoButton(.showAdvancedSettings)
                            }
                            Text(SettingHelpKey.showAdvancedSettings.copy.subtitle)
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: DesignTokens.Spacing.xs)

                        Toggle("", isOn: $coordinator.settings.payload.showAdvancedSettings)
                            .labelsHidden()
                            .tint(theme.accent)
                            .accessibilityLabel(SettingHelpKey.showAdvancedSettings.copy.label)
                    }
                    .padding(DesignTokens.Spacing.lg)
                    .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .padding(.bottom, DesignTokens.Spacing.xxl)
            }
            .themedCanvasBackground(isTabRoot: true)
            .toolbar(.hidden, for: .navigationBar)
        }
    }

    private var rowDivider: some View {
        Divider()
            .overlay(theme.hairline)
            .padding(.leading, 68)
    }

    private func settingsRow(icon: String, tint: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: DesignTokens.Spacing.md) {
            SapphireIconTile(
                systemImage: icon,
                tint: tint,
                size: 40,
                cornerRadius: DesignTokens.Radius.control
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(DesignTokens.Typography.primaryLabel)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(DesignTokens.Typography.secondary.monospacedDigit())
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            Spacer(minLength: DesignTokens.Spacing.xs)

            Image(systemName: "chevron.right")
                .font(DesignTokens.Typography.secondary.weight(.semibold))
                .foregroundStyle(theme.textSecondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, DesignTokens.Spacing.lg)
        .padding(.vertical, DesignTokens.Spacing.md)
        .frame(minHeight: 64)
        .contentShape(Rectangle())
    }
}
