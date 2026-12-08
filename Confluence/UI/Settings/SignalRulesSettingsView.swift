import SwiftUI
import SignalEngine

/// Settings Category 4: Signal Rules & AI
/// Consolidates core Score/R:R/TP rules, Advanced Fixed-%/Strategy-Selection/Custom-Calibration rules
/// (with Random Subset permanently removed), and embedded optional Gemini AI Second-Opinion settings.
public struct SignalRulesSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @State private var geminiKeyInput = ""
    @State private var hasGeminiKey = false
    @State private var coreFloorNotice: String? = nil

    private let confidencePresets: [Double] = [70, 75, 80, 85]
    private let calibrationConfidencePresets: [Double] = [0, 70, 80, 90]

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var fixedRatioPreview: String {
        let sl = max(0.05, coordinator.settings.payload.fixedStopLossPercent)
        let tp1 = max(0.10, coordinator.settings.payload.fixedTP1Percent)
        let ratio = tp1 / sl
        return "1 : \(String(format: "%.2f", ratio))"
    }

    private var enabledStrategyCount: Int {
        coordinator.settings.payload.enabledStrategies.count
    }

    /// Mirrors the engine rule: `min(configured, max(1, enabled count))`.
    private var effectiveMinAligned: Int {
        min(max(3, coordinator.settings.payload.minimumAlignedStrategies), max(1, enabledStrategyCount))
    }

    private func strategyPresetButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.primaryInk)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(palette.elevatedSurface, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    public var body: some View {
        let isAdvanced = coordinator.settings.payload.showAdvancedSettings

        Form {
            // SECTION 1 — Strong Signal Raw Score Gate
            Section {
                HStack(spacing: 8) {
                    ForEach(confidencePresets, id: \.self) { preset in
                        let isSelected = Int(coordinator.settings.payload.minimumConfidencePercent.rounded()) == Int(preset)
                        Button {
                            coordinator.settings.payload.minimumConfidencePercent = preset
                        } label: {
                            Text("\(Int(preset))+")
                                .font(.caption.weight(.bold).monospacedDigit())
                                .foregroundStyle(isSelected ? palette.onAccentInk : palette.primaryInk)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(isSelected ? palette.champagneGold : palette.elevatedSurface, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)

                VStack(alignment: .leading) {
                    HStack {
                        Text("Minimum strength threshold")
                        Spacer()
                        Text("\(Int(max(70.0, coordinator.settings.payload.minimumConfidencePercent).rounded()))/100")
                            .font(.subheadline.weight(.bold).monospacedDigit())
                            .foregroundStyle(palette.longEmerald)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(palette.longEmerald.opacity(0.14), in: Capsule())
                    }
                    Slider(value: $coordinator.settings.payload.minimumConfidencePercent, in: 70...95, step: 1)
                }

                if isAdvanced {
                    Stepper(
                        "Fine adjust: \(Int(max(70.0, coordinator.settings.payload.minimumConfidencePercent).rounded()))",
                        value: $coordinator.settings.payload.minimumConfidencePercent,
                        in: 70...95,
                        step: 1
                    )
                    .font(.caption)
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.strongSignalScoreGate.copy.label, helpKey: .strongSignalScoreGate)
            } footer: {
                Text(SettingHelpKey.strongSignalScoreGate.copy.subtitle)
            }

            // SECTION 2 — Reward-to-Risk & Targets
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(SettingHelpKey.minimumRewardRatio.copy.label)
                        ConfluenceInfoButton(.minimumRewardRatio)
                        Spacer()
                        Text("1 : \(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward))")
                            .monospacedDigit()
                            .fontWeight(.semibold)
                    }
                    HStack(spacing: 6) {
                        ForEach([1.5, 2.0, 2.5, 3.0], id: \.self) { rr in
                            let selected = abs(coordinator.settings.payload.minimumRiskReward - rr) < 0.05
                            Button {
                                coordinator.settings.payload.minimumRiskReward = rr
                            } label: {
                                Text("1:\(String(format: "%.1f", rr))")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                                    .foregroundStyle(selected ? palette.canvas : palette.primaryInk)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(selected ? palette.champagneGold : palette.elevatedSurface, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer()
                    }
                    if isAdvanced {
                        Stepper(
                            "Fine ratio: 1 : \(String(format: "%.1f", coordinator.settings.payload.minimumRiskReward))",
                            value: $coordinator.settings.payload.minimumRiskReward,
                            in: 1.0...5.0,
                            step: 0.1
                        )
                        .font(.caption)
                    }
                }

                Toggle(isOn: $coordinator.settings.payload.enableTP2Target) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.enableTarget2.copy.label)
                        ConfluenceInfoButton(.enableTarget2)
                    }
                }
                Toggle(isOn: $coordinator.settings.payload.showWeakFilteredSignals) {
                    HStack(spacing: 6) {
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
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.oneSignalPerCorrelatedCluster.copy.label)
                        ConfluenceInfoButton(.oneSignalPerCorrelatedCluster)
                    }
                }
                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.enableChopFreeze },
                    set: { newValue in
                        coordinator.settings.payload.enableChopFreeze = newValue
                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.chopFreeze.copy.label)
                        ConfluenceInfoButton(.chopFreeze)
                    }
                }
                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.enableShockCooldown },
                    set: { newValue in
                        coordinator.settings.payload.enableShockCooldown = newValue
                        coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.shockCooldown.copy.label)
                        ConfluenceInfoButton(.shockCooldown)
                    }
                }

                if isAdvanced {
                    HStack(spacing: 6) {
                        Picker(SettingHelpKey.levelCalculationMode.copy.label, selection: $coordinator.settings.payload.levelCalculationMode) {
                            ForEach(TradeLevelMode.allCases) { mode in
                                Text(SettingHelpKey.displayLabel(for: mode)).tag(mode)
                            }
                        }
                        ConfluenceInfoButton(.levelCalculationMode)
                    }

                    if coordinator.settings.payload.levelCalculationMode == .fixedPercent {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Fixed Stop loss %")
                                Spacer()
                                Text(String(format: "%.2f%%", coordinator.settings.payload.fixedStopLossPercent))
                                    .monospacedDigit()
                                    .fontWeight(.semibold)
                                    .foregroundStyle(palette.shortCrimson)
                            }
                            Slider(value: $coordinator.settings.payload.fixedStopLossPercent, in: 0.25...5.0, step: 0.25)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("Fixed Target 1 %")
                                Spacer()
                                Text(String(format: "%.2f%%", coordinator.settings.payload.fixedTP1Percent))
                                    .monospacedDigit()
                                    .fontWeight(.semibold)
                                    .foregroundStyle(palette.longEmerald)
                            }
                            Slider(value: $coordinator.settings.payload.fixedTP1Percent, in: 0.5...12.0, step: 0.25)
                        }

                        if coordinator.settings.payload.enableTP2Target {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Fixed Target 2 %")
                                    Spacer()
                                    Text(String(format: "%.2f%%", coordinator.settings.payload.fixedTP2Percent))
                                        .monospacedDigit()
                                        .fontWeight(.semibold)
                                        .foregroundStyle(palette.longEmerald)
                                }
                                Slider(value: $coordinator.settings.payload.fixedTP2Percent, in: 1.0...20.0, step: 0.5)
                            }
                        }

                        HStack {
                            Text("Computed reward-to-risk")
                            Spacer()
                            Text(fixedRatioPreview)
                                .font(.subheadline.weight(.bold).monospacedDigit())
                                .foregroundStyle(palette.champagneGold)
                        }
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Max Stop loss % (Crypto / Stocks)")
                            ConfluenceInfoButton(.maxStopLossCap)
                            Spacer()
                            Text(String(format: "%.1f%%", coordinator.settings.payload.maxStopLossPercentCryptoStocks))
                                .monospacedDigit()
                        }
                        Slider(value: $coordinator.settings.payload.maxStopLossPercentCryptoStocks, in: 1.0...6.0, step: 0.5)
                    }

                    VStack(alignment: .leading) {
                        HStack {
                            Text("Max Stop loss % (Forex / Gold / Indices)")
                            Spacer()
                            Text(String(format: "%.2f%%", coordinator.settings.payload.maxStopLossPercentFXMetalsIndices))
                                .monospacedDigit()
                        }
                        Slider(value: $coordinator.settings.payload.maxStopLossPercentFXMetalsIndices, in: 0.5...3.0, step: 0.25)
                    }
                }
            } header: {
                Text("Risk, Targets & Feed Visibility")
            } footer: {
                Text(isAdvanced
                     ? SettingHelpKey.levelCalculationMode.copy.subtitle
                     : "Turn on \"Show extra controls\" in Settings for fixed-percentage levels, custom rule filters, and custom stats views.")
            }

            // SECTION 3 — Individual Strategy Toggles (each StrategyID gates exactly one detector)
            Section {
                HStack {
                    Text("Selected strategies (\(enabledStrategyCount)/\(StrategyID.allCases.count))")
                        .font(.subheadline.weight(.semibold))
                        .monospacedDigit()
                    Spacer()
                    Text("Min aligned: \(effectiveMinAligned)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(palette.champagneGold)
                }
                HStack(spacing: 8) {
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
                    .font(.caption)
                }
                if let notice = coreFloorNotice {
                    Label(notice, systemImage: "info.circle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.champagneGold)
                } else if enabledStrategyCount == 0 {
                    Label(MarketScannerCoordinator.noStrategiesEnabledMessage, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(palette.trapAmber)
                }

                // Crypto-Only Live Order Flow & Institutional Absorption Module
                VStack(alignment: .leading, spacing: 6) {
                    Toggle(isOn: Binding(
                        get: { coordinator.settings.payload.isOrderFlowEnabled },
                        set: { newValue in
                            coordinator.settings.payload.isOrderFlowEnabled = newValue
                            coordinator.reevaluateCachedSignalsForActiveStrategyProfile()
                        }
                    )) {
                        HStack(spacing: 6) {
                            Text("Order Flow (Crypto Only)")
                                .font(.subheadline.weight(.semibold))
                            Text("CRYPTO ONLY")
                                .font(.system(size: 9, weight: .heavy))
                                .foregroundStyle(palette.canvas)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(palette.champagneGold, in: Capsule())
                        }
                    }
                    Text("Live Order Book Imbalance, CVD divergence, passive absorption, resting walls & liquidations from free public crypto feeds. Automatically skipped on Forex & TradFi with zero score penalty.")
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }
                .padding(.vertical, 4)
            } header: {
                SettingsSectionHeader(SettingHelpKey.strategySelection.copy.label, helpKey: .strategySelection)
            } footer: {
                Text("Only selected strategies are scanned, with 100% dynamic weight re-normalization across active modules (zero dead weight). Keep at least 1 core price-action strategy enabled.")
            }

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
            }

            if isAdvanced {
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

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Minimum strength filter")
                            Spacer()
                            Text(coordinator.settings.payload.calibrationMinConfidencePercent > 0
                                 ? "≥\(Int(coordinator.settings.payload.calibrationMinConfidencePercent.rounded()))"
                                 : "Any")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(palette.champagneGold)
                        }
                        HStack(spacing: 6) {
                            ForEach(calibrationConfidencePresets, id: \.self) { val in
                                let selected = Int(coordinator.settings.payload.calibrationMinConfidencePercent.rounded()) == Int(val)
                                Button {
                                    coordinator.settings.payload.calibrationMinConfidencePercent = val
                                } label: {
                                    Text(val == 0 ? "Any" : "≥\(Int(val))")
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .foregroundStyle(selected ? palette.canvas : palette.primaryInk)
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 5)
                                        .background(selected ? palette.champagneGold : palette.elevatedSurface, in: Capsule())
                                }
                                .buttonStyle(.plain)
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
                            .font(.caption)
                            .foregroundStyle(palette.secondaryInk)
                        Spacer()
                        Text(coordinator.settings.buildCalibrationFilterConfig().summarySubtitle)
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundStyle(palette.champagneGold)
                    }
                } header: {
                    SettingsSectionHeader(SettingHelpKey.customCalibrationView.copy.label, helpKey: .customCalibrationView)
                } footer: {
                    Text(SettingHelpKey.customCalibrationView.copy.subtitle)
                }
            }

            // SECTION 5 — Embedded AI Second-Opinion (Optional · Always Visible Provider & Model Picker)
            Section {
                Toggle(isOn: $coordinator.settings.payload.geminiEnabled) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.aiSecondOpinion.copy.label)
                        ConfluenceInfoButton(.aiSecondOpinion)
                    }
                }

                HStack(spacing: 6) {
                    Picker("Provider", selection: Binding(
                        get: { coordinator.settings.payload.aiProvider },
                        set: { newProvider in
                            coordinator.settings.payload.aiProvider = newProvider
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

                HStack {
                    SecureField(
                        hasGeminiKey ? "\(activeProvider.shortLabel) key saved (••••)" : "Enter \(activeProvider.shortLabel) personal key",
                        text: $geminiKeyInput
                    )
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    Button("Save") {
                        let trimmed = geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !trimmed.isEmpty else { return }
                        Task {
                            try? await KeychainStore.shared.save(trimmed, for: activeProvider.keychainKey)
                            geminiKeyInput = ""
                            hasGeminiKey = await KeychainStore.shared.hasValue(for: activeProvider.keychainKey)
                        }
                    }
                    .disabled(geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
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
                }
                .disabled(coordinator.isTestingAIKey)

                if let msg = coordinator.aiKeyTestMessage {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(msg.hasPrefix("Connected") ? palette.longEmerald : palette.trapAmber)
                }

                if let note = activeProvider.rateLimitNote {
                    Text(note)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                }

                if hasGeminiKey {
                    Button(role: .destructive) {
                        Task {
                            try? await KeychainStore.shared.delete(activeProvider.keychainKey)
                            hasGeminiKey = await KeychainStore.shared.hasValue(for: activeProvider.keychainKey)
                            coordinator.aiKeyTestMessage = nil
                        }
                    } label: {
                        Label("Remove saved \(activeProvider.shortLabel) key", systemImage: "trash")
                    }
                }

                HStack(spacing: 6) {
                    Stepper(
                        "Daily limit: \(coordinator.settings.payload.geminiDailyCallLimit)",
                        value: $coordinator.settings.payload.geminiDailyCallLimit,
                        in: 5...100,
                        step: 5
                    )
                    ConfluenceInfoButton(.sharedDailyAILimit)
                }

                HStack {
                    Text("Used today (all providers)")
                    Spacer()
                    Text("\(coordinator.geminiDailyCallsUsed) / \(coordinator.settings.payload.geminiDailyCallLimit)")
                        .monospacedDigit()
                        .foregroundStyle(palette.secondaryInk)
                }
            } header: {
                Text("Optional Review Assistant (AI)")
            } footer: {
                Text("Confluence works 100% natively with this off. When enabled, your selected provider reviews new Strong setups, Trap warnings, and News setups, but can NEVER override deterministic Stop loss, Target 1, Target 2, risk limits, or Crisis suppression.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.canvas)
        .contentMargins(.bottom, 108, for: .scrollContent)
        .navigationTitle("Signal Rules & AI")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            let activeProvider = coordinator.settings.payload.aiProvider
            hasGeminiKey = await KeychainStore.shared.hasValue(for: activeProvider.keychainKey)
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
}
