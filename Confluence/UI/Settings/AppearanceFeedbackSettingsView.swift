import SwiftUI
import SignalEngine

/// Settings Category 1: Appearance & Feedback (Theme Mode, Pure Black AMOLED, Accessibility, Time Format, Audio & Haptics).
public struct AppearanceFeedbackSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @Environment(\.designTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var previewScheme: ColorScheme {
        switch coordinator.settings.payload.appearanceMode {
        case .system: return colorScheme
        case .dark: return .dark
        case .light: return .light
        }
    }

    public var body: some View {
        Form {
            Section {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Picker(SettingHelpKey.appearanceMode.copy.label, selection: $coordinator.settings.payload.appearanceMode) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    ConfluenceInfoButton(.appearanceMode)
                }
                .listRowBackground(theme.surface)

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(SettingHelpKey.terminalThemePreset.copy.label)
                            .font(DesignTokens.Typography.sectionTitle)
                            .foregroundStyle(theme.textPrimary)
                        ConfluenceInfoButton(.terminalThemePreset)
                        Spacer()
                        Text("\(TerminalThemePreset.allCases.count) Themes")
                            .font(DesignTokens.Typography.caption.weight(.medium))
                            .foregroundStyle(theme.textTertiary)
                    }

                    LazyVGrid(
                        columns: [
                            GridItem(.flexible(), spacing: DesignTokens.Spacing.sm),
                            GridItem(.flexible(), spacing: DesignTokens.Spacing.sm)
                        ],
                        spacing: DesignTokens.Spacing.sm
                    ) {
                        ForEach(TerminalThemePreset.allCases) { preset in
                            themePresetTile(preset)
                        }
                    }
                }
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .listRowBackground(theme.surface)

                if coordinator.settings.payload.appearanceMode != .light {
                    Toggle(isOn: $coordinator.settings.payload.usePureBlackAMOLED) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(SettingHelpKey.pureBlackBackground.copy.label)
                            ConfluenceInfoButton(.pureBlackBackground)
                        }
                    }
                    .tint(theme.accent)
                    .listRowBackground(theme.surface)
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    Picker(SettingHelpKey.liquidGlassIntensity.copy.label, selection: $coordinator.settings.payload.liquidGlassIntensity) {
                        ForEach(LiquidGlassIntensity.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }
                    ConfluenceInfoButton(.liquidGlassIntensity)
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
                Text("Theme & Accessibility")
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

    private func themePresetTile(_ preset: TerminalThemePreset) -> some View {
        let isSelected = coordinator.settings.payload.terminalThemePreset == preset
        let preview = DesignTheme.resolve(
            colorScheme: previewScheme,
            pureBlackOLED: coordinator.settings.payload.usePureBlackAMOLED,
            colorBlindSafe: coordinator.settings.payload.useColorBlindSafePalette,
            increaseContrast: colorSchemeContrast == .increased,
            themePreset: preset
        )
        let tileShape = RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous)
        let cardShape = RoundedRectangle(cornerRadius: max(DesignTokens.Radius.micro, preview.innerRadius * 0.65), style: .continuous)

        return Button {
            coordinator.settings.payload.terminalThemePreset = preset
        } label: {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                // Miniature live terminal preview showing canvas, card surface, accent pill & directional bars
                ZStack(alignment: .topLeading) {
                    preview.canvas
                    LinearGradient(
                        colors: [preview.canvasWashPrimary, .clear],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 24)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(preview.accent)
                                .frame(width: 18, height: 5)
                            Spacer(minLength: 0)
                            Circle()
                                .fill(preview.positive)
                                .frame(width: 5, height: 5)
                            Circle()
                                .fill(preview.negative)
                                .frame(width: 5, height: 5)
                        }
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(preview.textPrimary.opacity(0.75))
                            .frame(width: 44, height: 4)
                        RoundedRectangle(cornerRadius: 2, style: .continuous)
                            .fill(preview.textTertiary.opacity(0.55))
                            .frame(width: 28, height: 3)
                    }
                    .padding(6)
                    .background(preview.surface, in: cardShape)
                    .overlay(cardShape.strokeBorder(preview.cardBorder, lineWidth: 0.75))
                    .padding(6)
                }
                .frame(height: 52)
                .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.micro, style: .continuous)
                        .strokeBorder(preview.cardBorder, lineWidth: 0.6)
                )

                HStack(alignment: .center, spacing: DesignTokens.Spacing.xxs) {
                    Text(preset.displayName)
                        .font(.system(.caption, design: preview.headerFontDesign, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer(minLength: 0)
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    }
                }
            }
            .padding(DesignTokens.Spacing.xs)
            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
            .background(isSelected ? theme.accentSubtle : theme.surfaceElevated.opacity(0.65), in: tileShape)
            .overlay(
                tileShape.strokeBorder(
                    isSelected ? theme.accent : theme.hairline,
                    lineWidth: isSelected ? 1.5 : 0.75
                )
            )
            .contentShape(tileShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(preset.displayName) theme\(isSelected ? ", selected" : "")")
    }
}
