import SwiftUI
import SignalEngine

/// Settings Category 1: Appearance & Feedback (Theme Mode, Pure Black OLED, Accessibility, Time Format, Audio & Haptics).
public struct AppearanceFeedbackSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var presetGridColumns: [GridItem] {
        if dynamicTypeSize.isAccessibilitySize {
            return [GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)]
        }
        return [
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs),
            GridItem(.flexible(), spacing: DesignTokens.Spacing.xs)
        ]
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Picker(SettingHelpKey.appearanceMode.copy.label, selection: $coordinator.settings.payload.appearanceMode) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    ConfluenceInfoButton(.appearanceMode)
                }

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.terminalThemePreset.copy.label)
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                        ConfluenceInfoButton(.terminalThemePreset)
                    }
                    LazyVGrid(columns: presetGridColumns, spacing: DesignTokens.Spacing.xs) {
                        ForEach(TerminalThemePreset.allCases) { preset in
                            themePresetTile(preset)
                        }
                    }
                }
                .padding(.vertical, DesignTokens.Spacing.xxs)

                if coordinator.settings.payload.appearanceMode != .light {
                    Toggle(isOn: $coordinator.settings.payload.usePureBlackAMOLED) {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Text(SettingHelpKey.pureBlackBackground.copy.label)
                            ConfluenceInfoButton(.pureBlackBackground)
                        }
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Picker(SettingHelpKey.liquidGlassIntensity.copy.label, selection: $coordinator.settings.payload.liquidGlassIntensity) {
                        ForEach(LiquidGlassIntensity.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    ConfluenceInfoButton(.liquidGlassIntensity)
                }

                Toggle(isOn: $coordinator.settings.payload.useColorBlindSafePalette) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.colorBlindSafePalette.copy.label)
                        ConfluenceInfoButton(.colorBlindSafePalette)
                    }
                }
            } header: {
                Text("Theme & Accessibility")
            } footer: {
                Text(SettingHelpKey.colorBlindSafePalette.copy.subtitle)
            }
            .listRowBackground(theme.surface)

            Section("Time Display") {
                Toggle(isOn: $coordinator.settings.payload.use24HourTime) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.clock24Hour.copy.label)
                        ConfluenceInfoButton(.clock24Hour)
                    }
                }
                Toggle(isOn: $coordinator.settings.payload.useUTCTimeZone) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.universalTimeDisplay.copy.label)
                        ConfluenceInfoButton(.universalTimeDisplay)
                    }
                }
            }
            .listRowBackground(theme.surface)

            Section("Feed Layout") {
                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Picker(SettingHelpKey.cardDensity.copy.label, selection: $coordinator.settings.payload.cardDensity) {
                        ForEach(CardDensity.allCases) { d in
                            Text(d.rawValue).tag(d)
                        }
                    }
                    ConfluenceInfoButton(.cardDensity)
                }

                Toggle(isOn: $coordinator.settings.payload.showMiniCharts) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.miniCharts.copy.label)
                        ConfluenceInfoButton(.miniCharts)
                    }
                }
            }
            .listRowBackground(theme.surface)

            Section {
                Toggle("In-app signal sound", isOn: $coordinator.settings.payload.inAppSignalSoundEnabled)
                Toggle("Notification sound", isOn: $coordinator.settings.payload.pushNotificationSoundEnabled)

                Picker("Sound style", selection: $coordinator.settings.payload.soundPreset) {
                    ForEach(SoundPreset.allCases) { preset in
                        Text(preset.rawValue).tag(preset)
                    }
                }

                Button {
                    SignalSoundEngine.shared.previewSound(
                        preset: coordinator.settings.payload.soundPreset,
                        hapticsEnabled: coordinator.settings.payload.hapticsEnabled
                    )
                } label: {
                    Label("Preview sound", systemImage: "speaker.wave.2.fill")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)

                if coordinator.settings.payload.showAdvancedSettings {
                    Toggle("Trap warning sound", isOn: $coordinator.settings.payload.trapAlertSoundEnabled)
                    Toggle("Pre-news reminder sound", isOn: $coordinator.settings.payload.preNewsCountdownSoundEnabled)
                    Toggle("News release sound", isOn: $coordinator.settings.payload.newsReleaseImpactSoundEnabled)
                }
            } header: {
                SettingsSectionHeader("Signal & Alert Audio", helpKey: .signalAudio)
            }
            .listRowBackground(theme.surface)

            Section("Touch Feedback") {
                Toggle(isOn: $coordinator.settings.payload.hapticsEnabled) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.haptics.copy.label)
                        ConfluenceInfoButton(.haptics)
                    }
                }
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Appearance & Feedback")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func themePresetTile(_ preset: TerminalThemePreset) -> some View {
        let isSelected = coordinator.settings.payload.terminalThemePreset == preset
        let tileShape = RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)

        return Button {
            coordinator.settings.payload.terminalThemePreset = preset
        } label: {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ZStack {
                    Circle()
                        .fill(Color(hex: preset.swatchBackgroundHex))
                        .frame(width: 24, height: 24)
                    Circle()
                        .fill(Color(hex: preset.swatchAccentHex))
                        .frame(width: 10, height: 10)
                }
                .overlay(
                    Circle()
                        .strokeBorder(theme.hairline, lineWidth: 0.75)
                )
                .accessibilityHidden(true)

                Text(preset.displayName)
                    .font(DesignTokens.Typography.secondary.weight(isSelected ? .bold : .medium))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 0)

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.sm)
            .padding(.vertical, DesignTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
            .background(
                tileShape.fill(isSelected ? theme.accentSubtle : theme.surfaceElevated)
            )
            .overlay(
                tileShape.strokeBorder(isSelected ? theme.accent : theme.hairline, lineWidth: isSelected ? 1.25 : 0.75)
            )
            .contentShape(tileShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.displayName), \(preset.subtitle)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
