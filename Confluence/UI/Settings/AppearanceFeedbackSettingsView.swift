import SwiftUI
import SignalEngine

/// Settings Category 1: Appearance & Feedback (Obsidian Sapphire identity, Accessibility, Time Display, Feed Layout, Audio & Haptics).
public struct AppearanceFeedbackSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color(hex: 0x1D63ED), Color(hex: 0x0A1633)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 28, height: 28)
                        .overlay(
                            RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75)
                        )
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Theme")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.textPrimary)
                        Text("Obsidian Sapphire")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                }
                .listRowBackground(theme.surface)

                Toggle(isOn: $coordinator.settings.payload.useColorBlindSafePalette) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.colorBlindSafePalette.copy.label)
                        ConfluenceInfoButton(.colorBlindSafePalette)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)
            } header: {
                Text("Display & Accessibility")
            } footer: {
                Text(SettingHelpKey.colorBlindSafePalette.copy.subtitle)
            }

            Section("Time Display") {
                Toggle(isOn: $coordinator.settings.payload.use24HourTime) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.clock24Hour.copy.label)
                        ConfluenceInfoButton(.clock24Hour)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)

                Toggle(isOn: $coordinator.settings.payload.useUTCTimeZone) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.universalTimeDisplay.copy.label)
                        ConfluenceInfoButton(.universalTimeDisplay)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)
            }

            Section("Feed Layout") {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Picker(SettingHelpKey.cardDensity.copy.label, selection: $coordinator.settings.payload.cardDensity) {
                        ForEach(CardDensity.allCases) { d in
                            Text(d.rawValue).tag(d)
                        }
                    }
                    ConfluenceInfoButton(.cardDensity)
                }
                .listRowBackground(theme.surface)

                Toggle(isOn: $coordinator.settings.payload.showMiniCharts) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.miniCharts.copy.label)
                        ConfluenceInfoButton(.miniCharts)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)
            }

            Section {
                Toggle("In-app signal sound", isOn: $coordinator.settings.payload.inAppSignalSoundEnabled)
                    .tint(theme.accent)
                    .listRowBackground(theme.surface)
                Toggle("Notification sound", isOn: $coordinator.settings.payload.pushNotificationSoundEnabled)
                    .tint(theme.accent)
                    .listRowBackground(theme.surface)

                Picker("Sound style", selection: $coordinator.settings.payload.soundPreset) {
                    ForEach(SoundPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }
                .listRowBackground(theme.surface)

                Button {
                    SignalSoundEngine.shared.previewSound(
                        preset: coordinator.settings.payload.soundPreset,
                        hapticsEnabled: coordinator.settings.payload.hapticsEnabled
                    )
                } label: {
                    Label("Preview sound", systemImage: "speaker.wave.2.fill")
                        .foregroundStyle(theme.accent)
                }
                .listRowBackground(theme.surface)

                if coordinator.settings.payload.showAdvancedSettings {
                    Toggle("Trap warning sound", isOn: $coordinator.settings.payload.trapAlertSoundEnabled)
                        .tint(theme.accent)
                        .listRowBackground(theme.surface)
                    Toggle("Pre-news reminder sound", isOn: $coordinator.settings.payload.preNewsCountdownSoundEnabled)
                        .tint(theme.accent)
                        .listRowBackground(theme.surface)
                    Toggle("News release sound", isOn: $coordinator.settings.payload.newsReleaseImpactSoundEnabled)
                        .tint(theme.accent)
                        .listRowBackground(theme.surface)
                }
            } header: {
                SettingsSectionHeader("Signal & Alert Audio", helpKey: .signalAudio)
            }

            Section("Touch & Motion") {
                Toggle(isOn: $coordinator.settings.payload.hapticsEnabled) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.haptics.copy.label)
                        ConfluenceInfoButton(.haptics)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)

                Toggle(isOn: $coordinator.settings.payload.arrivalAnimationsEnabled) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.arrivalAnimations.copy.label)
                        ConfluenceInfoButton(.arrivalAnimations)
                    }
                }
                .tint(theme.accent)
                .listRowBackground(theme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Appearance & Feedback")
        .navigationBarTitleDisplayMode(.inline)
    }
}

