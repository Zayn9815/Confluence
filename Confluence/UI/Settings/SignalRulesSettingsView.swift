import SwiftUI
import SignalEngine

/// Settings Category 4: Signal Rules & AI
/// Consolidates core Score/R:R/TP rules, Advanced Fixed-%/Strategy-Selection/Custom-Calibration rules
/// (with Random Subset permanently removed), and embedded optional AI Second-Opinion settings.
public struct SignalRulesSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme

    @State private var geminiKeyInput = ""
    @State private var hasGeminiKey = false
    @State private var isSavingAIKey = false
    @State private var aiKeyStatusMessage: String? = nil
    @State private var aiKeyStatusIsError = false
    @State private var showRemoveAIKeyConfirm = false
    @State private var coreFloorNotice: String? = nil

    private let confidencePresets: [Double] = [70, 75, 80, 85]
    private let riskRewardPresets: [Double] = [1.5, 2.0, 2.5, 3.0]
    private let calibrationConfidencePresets: [Double] = [0, 70, 80, 90]

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var clampedConfidenceValue: Double {
        min(95.0, max(70.0, coordinator.settings.payload.minimumConfidencePercent))
    }

    private var clampedConfidenceBinding: Binding<Double> {
        Binding(
            get: { clampedConfidenceValue },
            set: { coordinator.settings.payload.minimumConfidencePercent = min(95.0, max(70.0, $0)) }
        )
    }

    private var fixedRewardRiskRatio: Double {
        let sl = max(0.05, coordinator.settings.payload.fixedStopLossPercent)
        let tp1 = max(0.10, coordinator.settings.payload.fixedTP1Percent)
        return tp1 / sl
    }

    private var fixedRatioPreview: String {
        "1 : \(String(format: "%.2f", fixedRewardRiskRatio))"
    }

    private var fixedTP1Binding: Binding<Double> {
        Binding(
            get: { coordinator.settings.payload.fixedTP1Percent },
            set: { newTP1 in
                coordinator.settings.payload.fixedTP1Percent = newTP1
                if coordinator.settings.payload.fixedTP2Percent <= newTP1 {
                    let raised = min(20.0, max(1.0, ((newTP1 + 0.5) * 2.0).rounded(.up) / 2.0))
                    coordinator.settings.payload.fixedTP2Percent = raised
                }
            }
        )
    }

    private var fixedTP2Binding: Binding<Double> {
        Binding(
            get: { coordinator.settings.payload.fixedTP2Percent },
            set: { newTP2 in
                let minAllowed = min(20.0, max(1.0, ((coordinator.settings.payload.fixedTP1Percent + 0.5) * 2.0).rounded(.up) / 2.0))
                coordinator.settings.payload.fixedTP2Percent = max(minAllowed, newTP2)
            }
        )
    }

    private var enabledStrategyCount: Int {
        coordinator.settings.payload.enabledStrategies.count
    }

    /// Mirrors the engine rule: `min(configured, max(1, applicable enabled count))`.
    private var effectiveMinAligned: Int {
        min(max(3, coordinator.settings.payload.minimumAlignedStrategies), max(1, enabledStrategyCount))
    }

    private func strategyPresetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(DesignTokens.Typography.secondary.weight(.semibold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .compactPillChrome(fill: theme.surfaceElevated, horizontalPadding: DesignTokens.Spacing.xs)
        }
        .buttonStyle(.borderless)
    }

    public var body: some View {
        let isAdvanced = coordinator.settings.payload.showAdvancedSettings
        let clampedScoreInt = Int(clampedConfidenceValue.rounded())

        Form {
            // SECTION 1 — Strong Signal Raw Score Gate
            Section {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(confidencePresets, id: \.self) { preset in
                        let isSelected = clampedScoreInt == Int(preset)
                        Button {
                            coordinator.settings.payload.minimumConfidencePercent = preset
                        } label: {
                            Text("\(Int(preset))+")
                                .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                                .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                                .frame(maxWidth: .infinity)
                                .compactPillChrome(
                                    fill: isSelected ? theme.accent : theme.surfaceElevated,
                                    horizontalPadding: DesignTokens.Spacing.xs
                                )
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Minimum score \(Int(preset)) or higher")
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack {
                        Text("Minimum strength threshold")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text(WinRateBadgeView.rawScoreLabel(clampedConfidenceValue))
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.positive)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, DesignTokens.Spacing.sm)
                            .padding(.vertical, DesignTokens.Spacing.xxs)
                            .background(theme.positive.opacity(0.14), in: Capsule())
                    }
                    Slider(value: clampedConfidenceBinding, in: 70...95, step: 1)
                }

                if isAdvanced {
                    Stepper(
                        "Fine adjust: \(clampedScoreInt)/100",
                        value: clampedConfidenceBinding,
                        in: 70...95,
                        step: 1
                    )
                    .font(DesignTokens.Typography.secondary.monospacedDigit())
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.strongSignalScoreGate.copy.label, helpKey: .strongSignalScoreGate)
            } footer: {
                Text(SettingHelpKey.strongSignalScoreGate.copy.subtitle)
            }
            .listRowBackground(theme.surface)

            // SECTION 2 — Reward-to-Risk & Targets
            Section {
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.minimumRewardRatio.copy.label)
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                        ConfluenceInfoButton(.minimumRewardRatio)
                        Spacer()
                        Text("1 : \(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward))")
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.textPrimary)
                    }
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        ForEach(riskRewardPresets, id: \.self) { rr in
                            let selected = abs(coordinator.settings.payload.minimumRiskReward - rr) < 0.05
                            Button {
                                coordinator.settings.payload.minimumRiskReward = rr
                            } label: {
                                Text("1:\(String(format: "%.1f", rr))")
                                    .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                                    .foregroundStyle(selected ? theme.onAccent : theme.textPrimary)
                                    .frame(maxWidth: .infinity)
                                    .compactPillChrome(
                                        fill: selected ? theme.accent : theme.surfaceElevated,
                                        horizontalPadding: DesignTokens.Spacing.xs
                                    )
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Minimum reward to risk 1 to \(String(format: "%.1f", rr))")
                            .accessibilityAddTraits(selected ? .isSelected : [])
                        }
                    }
                    if isAdvanced {
                        Stepper(
                            "Fine ratio: 1 : \(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward))",
                            value: $coordinator.settings.payload.minimumRiskReward,
                            in: 1.0...5.0,
                            step: 0.1
                        )
                        .font(DesignTokens.Typography.secondary.monospacedDigit())
                    }
                }

                Toggle(isOn: $coordinator.settings.payload.enableTP2Target) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.enableTarget2.copy.label)
                        ConfluenceInfoButton(.enableTarget2)
                    }
                }
                Toggle(isOn: $coordinator.settings.payload.showWeakFilteredSignals) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.showWeakFilteredSignals.copy.label)
                        ConfluenceInfoButton(.showWeakFilteredSignals)
                    }
                }
                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.oneSignalPerCorrelatedCluster },
                    set: { newValue in
                        coordinator.settings.payload.oneSignalPerCorrelatedCluster = newValue
                        coordinator.recomputeCorrelations()
                    }
                )) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.oneSignalPerCorrelatedCluster.copy.label)
                        ConfluenceInfoButton(.oneSignalPerCorrelatedCluster)
                    }
                }

                if isAdvanced {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Picker(SettingHelpKey.levelCalculationMode.copy.label, selection: $coordinator.settings.payload.levelCalculationMode) {
                            ForEach(TradeLevelMode.allCases) { mode in
                                Text(SettingHelpKey.displayLabel(for: mode)).tag(mode)
                            }
                        }
                        ConfluenceInfoButton(.levelCalculationMode)
                    }

                    if coordinator.settings.payload.levelCalculationMode == .fixedPercent {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            HStack {
                                Text("Fixed Stop loss %")
                                    .font(DesignTokens.Typography.body)
                                Spacer()
                                Text(String(format: "%.2f%%", coordinator.settings.payload.fixedStopLossPercent))
                                    .font(DesignTokens.Typography.primaryValue)
                                    .foregroundStyle(theme.negative)
                            }
                            Slider(value: $coordinator.settings.payload.fixedStopLossPercent, in: 0.25...5.0, step: 0.25)
                        }

                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            HStack {
                                Text("Fixed Target 1 %")
                                    .font(DesignTokens.Typography.body)
                                Spacer()
                                Text(String(format: "%.2f%%", coordinator.settings.payload.fixedTP1Percent))
                                    .font(DesignTokens.Typography.primaryValue)
                                    .foregroundStyle(theme.positive)
                            }
                            Slider(value: fixedTP1Binding, in: 0.5...12.0, step: 0.25)
                        }

                        if coordinator.settings.payload.enableTP2Target {
                            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                HStack {
                                    Text("Fixed Target 2 %")
                                        .font(DesignTokens.Typography.body)
                                    Spacer()
                                    Text(String(format: "%.2f%%", coordinator.settings.payload.fixedTP2Percent))
                                        .font(DesignTokens.Typography.primaryValue)
                                        .foregroundStyle(theme.positive)
                                }
                                Slider(value: fixedTP2Binding, in: 1.0...20.0, step: 0.5)
                            }

                            if coordinator.settings.payload.fixedTP2Percent <= coordinator.settings.payload.fixedTP1Percent {
                                Label(
                                    "Fixed Target 2 % must stay above Fixed Target 1 %. Adjust Target 2 higher so extended targets remain valid.",
                                    systemImage: "exclamationmark.triangle.fill"
                                )
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(theme.warning)
                                .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        let isFixedRRBelowGate = fixedRewardRiskRatio + 1e-9 < coordinator.settings.payload.minimumRiskReward
                        HStack {
                            Text("Computed reward-to-risk")
                                .font(DesignTokens.Typography.body)
                            Spacer()
                            Text(fixedRatioPreview)
                                .font(DesignTokens.Typography.primaryValue)
                                .foregroundStyle(isFixedRRBelowGate ? theme.warning : theme.accent)
                        }

                        if isFixedRRBelowGate {
                            Label(
                                "Fixed ratio (\(fixedRatioPreview)) is below your minimum reward-to-risk gate (1 : \(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward))). Setups will be filtered out until Target 1 % increases or Stop loss % decreases.",
                                systemImage: "exclamationmark.triangle.fill"
                            )
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Text("Max Stop loss % (Crypto / Stocks)")
                                .font(DesignTokens.Typography.body)
                            ConfluenceInfoButton(.maxStopLossCap)
                            Spacer()
                            Text(String(format: "%.1f%%", coordinator.settings.payload.maxStopLossPercentCryptoStocks))
                                .font(DesignTokens.Typography.primaryValue)
                                .foregroundStyle(theme.textPrimary)
                        }
                        Slider(value: $coordinator.settings.payload.maxStopLossPercentCryptoStocks, in: 1.0...6.0, step: 0.5)
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                        HStack {
                            Text("Max Stop loss % (Forex / Gold / Indices)")
                                .font(DesignTokens.Typography.body)
                            Spacer()
                            Text(String(format: "%.2f%%", coordinator.settings.payload.maxStopLossPercentFXMetalsIndices))
                                .font(DesignTokens.Typography.primaryValue)
                                .foregroundStyle(theme.textPrimary)
                        }
                        Slider(value: $coordinator.settings.payload.maxStopLossPercentFXMetalsIndices, in: 0.5...3.0, step: 0.25)
                    }
                }
            } header: {
                Text("Risk, Targets & Feed Visibility")
            } footer: {
                Text(isAdvanced
                     ? SettingHelpKey.levelCalculationMode.copy.subtitle
                     : "Turn on \"Show extra controls\" in Settings for fixed-percentage levels, individual strategy toggles, and custom stats views.")
            }
            .listRowBackground(theme.surface)

            // SECTION 3 — Active Strategy Profile & Order Flow
            Section {
                HStack {
                    Text("Selected strategies (\(enabledStrategyCount)/\(StrategyID.allCases.count))")
                        .font(DesignTokens.Typography.sectionTitle.monospacedDigit())
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("Min aligned: \(effectiveMinAligned)")
                        .font(DesignTokens.Typography.compactValue.weight(.semibold))
                        .foregroundStyle(theme.accent)
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    strategyPresetButton("Proven Winners") {
                        coordinator.settings.payload.enabledStrategies = StrategyID.provenWinners
                        coreFloorNotice = nil
                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                    }
                    strategyPresetButton("Select All") {
                        coordinator.settings.payload.enabledStrategies = StrategyID.allSet
                        coreFloorNotice = nil
                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                    }
                    strategyPresetButton("1 Core Only") {
                        coordinator.settings.payload.enabledStrategies = [.ictBos]
                        coreFloorNotice = "At least 1 core candle strategy stays enabled so scans remain active."
                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                    }
                }

                if isAdvanced {
                    Stepper(
                        "Minimum aligned strategies: \(max(3, coordinator.settings.payload.minimumAlignedStrategies))",
                        value: Binding(
                            get: { max(3, coordinator.settings.payload.minimumAlignedStrategies) },
                            set: {
                                coordinator.settings.payload.minimumAlignedStrategies = $0
                                coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                            }
                        ),
                        in: 3...6,
                        step: 1
                    )
                    .font(DesignTokens.Typography.secondary.monospacedDigit())
                }

                if let notice = coreFloorNotice {
                    Label(notice, systemImage: "info.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.accent)
                } else if enabledStrategyCount == 0 {
                    Label(MarketScannerCoordinator.noStrategiesEnabledMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.warning)
                }

                // Crypto-Only Live Order Flow & Institutional Absorption Module
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Toggle(isOn: Binding(
                        get: { coordinator.settings.payload.isOrderFlowEnabled },
                        set: { newValue in
                            coordinator.settings.payload.isOrderFlowEnabled = newValue
                            coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                        }
                    )) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Text(SettingHelpKey.isOrderFlowEnabled.copy.label)
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(theme.textPrimary)
                            Text("CRYPTO ONLY")
                                .font(DesignTokens.Typography.caption.weight(.bold))
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(theme.accent, in: Capsule())
                            ConfluenceInfoButton(.isOrderFlowEnabled)
                        }
                    }
                    Text(SettingHelpKey.isOrderFlowEnabled.copy.subtitle)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, DesignTokens.Spacing.xxs)
            } header: {
                SettingsSectionHeader(SettingHelpKey.strategySelection.copy.label, helpKey: .strategySelection)
            } footer: {
                Text(isAdvanced
                     ? "Only selected strategies are scanned, with 100% dynamic weight re-normalization across per-market applicable modules. Keep at least 1 core price-action strategy enabled."
                     : "Turn on \"Show extra controls\" in Settings to customize individual strategy toggles. Keep at least 1 core price-action strategy enabled.")
            }
            .listRowBackground(theme.surface)

            if isAdvanced {
                ForEach(StrategyCategory.allCases) { category in
                    Section {
                        ForEach(category.strategies) { sid in
                            Toggle(sid.displayName, isOn: Binding(
                                get: { coordinator.settings.payload.enabledStrategies.contains(sid) },
                                set: { isOn in
                                    let ok = coordinator.settings.setStrategyEnforcingCoreFloor(sid, enabled: isOn)
                                    if ok {
                                        coreFloorNotice = nil
                                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                                    } else {
                                        coreFloorNotice = "Keep at least 1 core candle strategy enabled."
                                    }
                                }
                            ))
                        }
                    } header: {
                        let selected = category.strategies.filter { coordinator.settings.payload.enabledStrategies.contains($0) }.count
                        Text("\(category.displayName) (\(selected)/\(category.strategies.count))")
                    }
                    .listRowBackground(theme.surface)
                }

                // SECTION 4 — Custom Calibration View Filter (Advanced — never alters Fixed Headline Win Rate)
                Section {
                    Picker("Win rule", selection: $coordinator.settings.payload.calibrationWinDefinition) {
                        ForEach(CalibrationWinDefinition.allCases) { def in
                            Text(SettingHelpKey.displayLabel(for: def)).tag(def)
                        }
                    }

                    Picker("Included setups", selection: $coordinator.settings.payload.calibrationCategoryScope) {
                        ForEach(CalibrationCategoryScope.allCases) { scope in
                            Text(SettingHelpKey.displayLabel(for: scope)).tag(scope)
                        }
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        HStack {
                            Text("Minimum strength filter")
                                .font(DesignTokens.Typography.body)
                            Spacer()
                            Text(coordinator.settings.payload.calibrationMinConfidencePercent > 0
                                 ? "Score ≥\(Int(coordinator.settings.payload.calibrationMinConfidencePercent.rounded()))"
                                 : "Any")
                                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                .foregroundStyle(theme.accent)
                        }
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            ForEach(calibrationConfidencePresets, id: \.self) { val in
                                let selected = Int(coordinator.settings.payload.calibrationMinConfidencePercent.rounded()) == Int(val)
                                Button {
                                    coordinator.settings.payload.calibrationMinConfidencePercent = val
                                } label: {
                                    Text(val == 0 ? "Any" : "≥\(Int(val))")
                                        .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                                        .foregroundStyle(selected ? theme.onAccent : theme.textPrimary)
                                        .frame(maxWidth: .infinity)
                                        .compactPillChrome(
                                            fill: selected ? theme.accent : theme.surfaceElevated,
                                            horizontalPadding: DesignTokens.Spacing.xs
                                        )
                                }
                                .buttonStyle(.borderless)
                                .accessibilityAddTraits(selected ? .isSelected : [])
                            }
                        }
                    }

                    Picker("Minimum reward-to-risk filter", selection: $coordinator.settings.payload.calibrationMinRiskReward) {
                        Text("Any ratio").tag(0.0)
                        Text("≥ 1 : 1.5").tag(1.5)
                        Text("≥ 1 : 2.0").tag(2.0)
                        Text("≥ 1 : 2.5").tag(2.5)
                        Text("≥ 1 : 3.0").tag(3.0)
                    }

                    HStack {
                        Text("Active filter")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                        Spacer()
                        Text(coordinator.settings.buildCalibrationFilterConfig().summarySubtitle)
                            .font(DesignTokens.Typography.compactValue.weight(.semibold))
                            .foregroundStyle(theme.accent)
                    }
                } header: {
                    SettingsSectionHeader(SettingHelpKey.customCalibrationView.copy.label, helpKey: .customCalibrationView)
                } footer: {
                    Text(SettingHelpKey.customCalibrationView.copy.subtitle)
                }
                .listRowBackground(theme.surface)
            }

            // SECTION 5 — Embedded AI Second-Opinion (Optional · Always Visible Provider & Model Picker)
            Section {
                Toggle(isOn: $coordinator.settings.payload.geminiEnabled) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.aiSecondOpinion.copy.label)
                        ConfluenceInfoButton(.aiSecondOpinion)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Picker("Provider", selection: Binding(
                        get: { coordinator.settings.payload.aiProvider },
                        set: { newProvider in
                            coordinator.settings.payload.aiProvider = newProvider
                            geminiKeyInput = ""
                            coordinator.aiKeyTestMessage = nil
                            aiKeyStatusMessage = nil
                            aiKeyStatusIsError = false
                            let models = coordinator.availableModels(for: newProvider)
                            if !models.contains(where: { $0.id == coordinator.settings.payload.aiModelID }) {
                                coordinator.settings.payload.aiModelID = newProvider.defaultModelID
                            }
                            Task {
                                hasGeminiKey = await KeychainStore.shared.hasValue(for: newProvider.keychainKey)
                            }
                        }
                    )) {
                        ForEach(AIProviderOption.allCases) { provider in
                            Text(provider.displayName).tag(provider)
                        }
                    }
                    ConfluenceInfoButton(.aiProviderAndModel)
                }

                let activeProvider = coordinator.settings.payload.aiProvider
                let models = coordinator.availableModels(for: activeProvider)
                Picker("Model", selection: $coordinator.settings.payload.aiModelID) {
                    ForEach(models) { m in
                        Text(m.displayName).tag(m.id)
                    }
                    if !models.contains(where: { $0.id == coordinator.settings.payload.aiModelID }) {
                        Text(coordinator.settings.payload.aiModelID).tag(coordinator.settings.payload.aiModelID)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    SecureField(
                        hasGeminiKey ? "\(activeProvider.shortLabel) key saved (••••)" : "Enter \(activeProvider.shortLabel) personal key",
                        text: $geminiKeyInput
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)

                    Button {
                        saveAIKey(for: activeProvider)
                    } label: {
                        if isSavingAIKey {
                            ProgressView().controlSize(.small)
                        } else {
                            Text("Save")
                                .font(DesignTokens.Typography.primaryLabel)
                        }
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.accent)
                    .minimumHitTarget()
                    .disabled(isSavingAIKey || geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                if let statusMsg = aiKeyStatusMessage {
                    Label(statusMsg, systemImage: aiKeyStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(aiKeyStatusIsError ? theme.negative : theme.positive)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Button {
                    Task { await coordinator.testSelectedAIProviderKey() }
                } label: {
                    HStack {
                        Label("Test key & list models", systemImage: "sparkles")
                        Spacer()
                        if coordinator.isTestingAIKey {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)
                .disabled(coordinator.isTestingAIKey)

                if let msg = coordinator.aiKeyTestMessage {
                    Label(msg, systemImage: msg.hasPrefix("Connected") ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(msg.hasPrefix("Connected") ? theme.positive : theme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let note = activeProvider.rateLimitNote {
                    Text(note)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                }

                if hasGeminiKey {
                    Button(role: .destructive) {
                        showRemoveAIKeyConfirm = true
                    } label: {
                        Label("Remove saved \(activeProvider.shortLabel) key", systemImage: "trash")
                            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Stepper(
                        "Daily limit: \(coordinator.settings.payload.geminiDailyCallLimit)",
                        value: $coordinator.settings.payload.geminiDailyCallLimit,
                        in: 5...100,
                        step: 5
                    )
                    .monospacedDigit()
                    ConfluenceInfoButton(.sharedDailyAILimit)
                }

                HStack {
                    Text("Used today (all providers)")
                        .font(DesignTokens.Typography.body)
                    Spacer()
                    Text("\(coordinator.geminiDailyCallsUsed) / \(coordinator.settings.payload.geminiDailyCallLimit)")
                        .font(DesignTokens.Typography.primaryValue)
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)
            } header: {
                Text("Optional Review Assistant (AI)")
            } footer: {
                Text("Confluence works 100% natively with this off. When enabled, your selected provider reviews new Strong setups, Trap warnings, and News setups, but can NEVER override deterministic Stop loss, Target 1, Target 2, risk limits, or Crisis suppression.")
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Signal Rules & AI")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Remove Saved \(coordinator.settings.payload.aiProvider.shortLabel) Key?",
            isPresented: $showRemoveAIKeyConfirm,
            titleVisibility: .visible
        ) {
            let provider = coordinator.settings.payload.aiProvider
            Button("Remove \(provider.shortLabel) Key", role: .destructive) {
                removeAIKey(for: provider)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes your saved \(coordinator.settings.payload.aiProvider.shortLabel) API key from the iOS Keychain. Confluence continues working 100% natively without AI.")
        }
        .task {
            if coordinator.settings.payload.minimumConfidencePercent < 70.0 {
                coordinator.settings.payload.minimumConfidencePercent = 70.0
            }
            let activeProvider = coordinator.settings.payload.aiProvider
            hasGeminiKey = await KeychainStore.shared.hasValue(for: activeProvider.keychainKey)
            coordinator.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
        }
        .onChange(of: coordinator.settings.payload.calibrationWinDefinition) { _, _ in
            coordinator.recomputeCalibration()
        }
        .onChange(of: coordinator.settings.payload.calibrationCategoryScope) { _, _ in
            coordinator.recomputeCalibration()
        }
        .onChange(of: coordinator.settings.payload.calibrationMinConfidencePercent) { _, _ in
            coordinator.recomputeCalibration()
        }
        .onChange(of: coordinator.settings.payload.calibrationMinRiskReward) { _, _ in
            coordinator.recomputeCalibration()
        }
    }

    private func saveAIKey(for provider: AIProviderOption) {
        let trimmed = geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSavingAIKey else { return }
        isSavingAIKey = true
        aiKeyStatusMessage = nil
        Task {
            defer { isSavingAIKey = false }
            do {
                try await KeychainStore.shared.save(trimmed, for: provider.keychainKey)
                geminiKeyInput = ""
                coordinator.aiKeyTestMessage = nil
                hasGeminiKey = await KeychainStore.shared.hasValue(for: provider.keychainKey)
                if hasGeminiKey {
                    aiKeyStatusIsError = false
                    aiKeyStatusMessage = "\(provider.shortLabel) API key saved securely in Keychain."
                } else {
                    aiKeyStatusIsError = true
                    aiKeyStatusMessage = "Keychain write finished, but key could not be verified."
                }
            } catch {
                aiKeyStatusIsError = true
                aiKeyStatusMessage = "Could not save \(provider.shortLabel) key: \(SecretRedactor.redact(error.localizedDescription))"
            }
        }
    }

    private func removeAIKey(for provider: AIProviderOption) {
        Task {
            do {
                try await KeychainStore.shared.delete(provider.keychainKey)
                hasGeminiKey = await KeychainStore.shared.hasValue(for: provider.keychainKey)
                coordinator.aiKeyTestMessage = nil
                aiKeyStatusIsError = false
                aiKeyStatusMessage = "\(provider.shortLabel) API key removed from Keychain."
            } catch {
                aiKeyStatusIsError = true
                aiKeyStatusMessage = "Could not remove \(provider.shortLabel) key: \(SecretRedactor.redact(error.localizedDescription))"
            }
        }
    }
}
