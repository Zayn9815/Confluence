import SwiftUI
import SignalEngine

/// Settings Category 3: Markets & Data (Enabled Markets, API Keys, Feeds, Calendar/News/Positioning & Background Refresh).
public struct MarketsFeedsSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @State private var finnhubKeyInput = ""
    @State private var hasFinnhubKey = false
    @State private var showClearTradingViewAlert = false
    @State private var tradingViewCacheFeedback: String? = nil

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    public var body: some View {
        Form {
            Section {
                ForEach(MarketClass.allCases, id: \.self) { market in
                    Toggle(market.displayName, isOn: Binding(
                        get: { coordinator.settings.payload.enabledMarkets.contains(market) },
                        set: { _ in coordinator.settings.toggleMarket(market) }
                    ))
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.enabledMarkets.copy.label, helpKey: .enabledMarkets)
            }

            Section {
                Toggle("Economic calendar", isOn: $coordinator.settings.payload.economicCalendarEnabled)
                Toggle("Breaking news radar", isOn: $coordinator.settings.payload.breakingNewsRadarEnabled)
                Toggle("Market positioning tracker", isOn: $coordinator.settings.payload.positioningFeedsEnabled)

                if coordinator.settings.payload.showAdvancedSettings {
                    HStack {
                        SecureField(
                            hasFinnhubKey ? "Finnhub key saved (••••)" : "Optional Finnhub news key",
                            text: $finnhubKeyInput
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        Button("Save") {
                            let trimmed = finnhubKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            Task {
                                try? await KeychainStore.shared.save(trimmed, for: .finnhubAPIKey)
                                finnhubKeyInput = ""
                                hasFinnhubKey = await KeychainStore.shared.hasValue(for: .finnhubAPIKey)
                            }
                        }
                        .disabled(finnhubKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    Button {
                        Task { await coordinator.refreshCOTManually() }
                    } label: {
                        Label("Refresh weekly positioning report now", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.macroNewsPositioningFeeds.copy.label, helpKey: .macroNewsPositioningFeeds)
            }

            Section {
                HStack(spacing: 6) {
                    Picker(SettingHelpKey.tradFiLiveFeed.copy.label, selection: Binding(
                        get: { coordinator.settings.payload.tradFiLiveFeedMode },
                        set: { newVal in
                            coordinator.settings.payload.tradFiLiveFeedMode = newVal
                            coordinator.syncLiveFeedModesFromSettings()
                        }
                    )) {
                        ForEach(TradFiLiveFeedMode.allCases) { mode in
                            Text(mode.displayLabel).tag(mode)
                        }
                    }
                    ConfluenceInfoButton(.tradFiLiveFeed)
                }

                HStack(spacing: 6) {
                    Picker(SettingHelpKey.cryptoLiveFeed.copy.label, selection: Binding(
                        get: { coordinator.settings.payload.cryptoLiveFeedMode },
                        set: { newVal in
                            coordinator.settings.payload.cryptoLiveFeedMode = newVal
                            coordinator.syncLiveFeedModesFromSettings()
                        }
                    )) {
                        ForEach(CryptoLiveFeedMode.allCases) { mode in
                            Text(mode.displayLabel).tag(mode)
                        }
                    }
                    ConfluenceInfoButton(.cryptoLiveFeed)
                }

                HStack(spacing: 6) {
                    Picker(SettingHelpKey.chartEngine.copy.label, selection: $coordinator.settings.payload.chartEngine) {
                        ForEach(ChartEngineOption.allCases) { engine in
                            Text(engine.displayLabel).tag(engine)
                        }
                    }
                    ConfluenceInfoButton(.chartEngine)
                }

                Toggle(isOn: $coordinator.settings.payload.tradingViewPreferDesktop) {
                    Text("TradingView Desktop Web Mode")
                }

                Toggle(isOn: $coordinator.settings.payload.showTradingViewOption) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.showTradingViewOption.copy.label)
                        ConfluenceInfoButton(.showTradingViewOption)
                    }
                }

                Button(role: .destructive) {
                    showClearTradingViewAlert = true
                } label: {
                    Label("Sign Out / Clear TradingView Cache", systemImage: "rectangle.portrait.and.arrow.right")
                }

                if let msg = tradingViewCacheFeedback {
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(palette.longEmerald)
                }
            } header: {
                Text("Live Price Feeds & Chart View")
            } footer: {
                Text("TradingView Full Web opens embedded inside Confluence with your signal banner pinned at the top, preserving login, layouts, drawings, and cookies across restarts. Clearing the TradingView cache signs out your embedded session and deletes local web cookies.")
            }

            Section {
                Toggle(isOn: $coordinator.settings.payload.scanOnOpenEnabled) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.scanOnOpen.copy.label)
                        ConfluenceInfoButton(.scanOnOpen)
                    }
                }

                HStack(spacing: 6) {
                    Picker(SettingHelpKey.autoScanSchedule.copy.label, selection: Binding(
                        get: { ScanIntervalOption(rawValue: coordinator.settings.payload.autoScanIntervalMinutes) ?? .every30Minutes },
                        set: { opt in
                            coordinator.settings.payload.autoScanIntervalMinutes = opt.rawValue
                            coordinator.restartAutoScanLoop()
                        }
                    )) {
                        ForEach(ScanIntervalOption.allCases) { opt in
                            Text(opt.displayLabel).tag(opt)
                        }
                    }
                    ConfluenceInfoButton(.autoScanSchedule)
                }

                if let nextEpoch = coordinator.nextScheduledScanEpochSeconds {
                    let remaining = max(0, Int((nextEpoch - Date().timeIntervalSince1970).rounded()))
                    let mins = remaining / 60
                    let secs = remaining % 60
                    HStack {
                        Text("Next scheduled scan")
                        Spacer()
                        Text(mins > 0 ? "In \(mins)m \(secs)s" : "In \(secs)s")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.champagneGold)
                    }
                }

                HStack {
                    Text("Estimated daily usage")
                    Spacer()
                    Text(coordinator.scanUsageEstimate.summaryText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(palette.secondaryInk)
                        .multilineTextAlignment(.trailing)
                }

                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.backgroundRefreshEnabled },
                    set: { val in
                        coordinator.settings.payload.backgroundRefreshEnabled = val
                        coordinator.scheduleNextBackgroundRefresh()
                    }
                )) {
                    HStack(spacing: 6) {
                        Text(SettingHelpKey.backgroundRefresh.copy.label)
                        ConfluenceInfoButton(.backgroundRefresh)
                    }
                }
            } header: {
                Text("Auto-Scan & Refresh")
            } footer: {
                Text("Low Power Mode automatically limits auto-scan to every 30 minutes or slower. Opening the app skips rescanning if the last scan ran less than 2 minutes ago.")
            }

            Section {
                Toggle("Show broker-matched levels on cards", isOn: $coordinator.settings.payload.showBrokerAdjustedLevels)

                NavigationLink {
                    BrokerPriceOffsetsCalibrationView(coordinator: coordinator, palette: palette)
                } label: {
                    HStack {
                        Label("Match to broker price", systemImage: "arrow.left.arrow.right")
                        Spacer()
                        Text("\(coordinator.settings.payload.brokerPriceOffsets.count) set")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(palette.secondaryInk)
                    }
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.matchToBrokerPrice.copy.label, helpKey: .matchToBrokerPrice)
            } footer: {
                Text(SettingHelpKey.matchToBrokerPrice.copy.subtitle)
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.canvas)
        .contentMargins(.bottom, 108, for: .scrollContent)
        .navigationTitle("Markets & Data")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Sign Out & Clear TradingView Cache?", isPresented: $showClearTradingViewAlert) {
            Button("Cancel", role: .cancel) {}
            Button("Sign Out & Clear", role: .destructive) {
                Task { @MainActor in
                    await TradingViewWebSessionManager.shared.clearSessionAndCache()
                    tradingViewCacheFeedback = "TradingView session signed out and local web cache cleared."
                }
            }
        } message: {
            Text("This signs out of TradingView inside Confluence, clears saved TradingView cookies and local layout URL, and resets the embedded TradingView browser.")
        }
        .task {
            hasFinnhubKey = await KeychainStore.shared.hasValue(for: .finnhubAPIKey)
        }
    }
}

private struct BrokerPriceOffsetsCalibrationView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    let palette: ConfluencePalette

    @State private var selectedSymbol: String = "XAU/USD"
    @State private var brokerPriceText: String = ""
    @State private var manualOffsetText: String = ""

    private var lastFeedPrice: Double? {
        coordinator.lastKnownPrice(for: selectedSymbol)
    }

    var body: some View {
        Form {
            Section {
                Picker("Instrument", selection: $selectedSymbol) {
                    ForEach(WatchlistDefaults.assets, id: \.symbol) { asset in
                        Text("\(asset.symbol) (\(asset.marketClass.displayName))").tag(asset.symbol)
                    }
                }

                HStack {
                    Text("Last Feed Close")
                    Spacer()
                    if let last = lastFeedPrice {
                        let dec = PriceFormatHelper.decimals(for: selectedSymbol, referencePrice: last)
                        Text(PriceFormatHelper.format(last, decimals: dec))
                            .fontWeight(.semibold)
                            .monospacedDigit()
                    } else {
                        Text("Run a scan first (or enter manual offset)")
                            .font(.caption)
                            .foregroundStyle(palette.tertiaryInk)
                    }
                }

                HStack {
                    Text("Your Broker Price")
                    Spacer()
                    TextField("Enter live broker quote", text: $brokerPriceText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                }

                let parsedBrokerPrice = Self.parseLocaleSafeDouble(brokerPriceText)
                Button("Match to broker price") {
                    guard let bp = parsedBrokerPrice, bp > 0, let feed = lastFeedPrice else { return }
                    coordinator.settings.setBrokerOffset(bp - feed, for: selectedSymbol)
                    brokerPriceText = ""
                }
                .disabled((parsedBrokerPrice ?? 0) <= 0 || lastFeedPrice == nil)

                HStack {
                    Text("Or Direct Delta (+/-)")
                    Spacer()
                    TextField("e.g. -2.50", text: $manualOffsetText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                }

                let parsedDirectDelta = Self.parseLocaleSafeDouble(manualOffsetText)
                Button("Save Direct Offset") {
                    guard let delta = parsedDirectDelta else { return }
                    coordinator.settings.setBrokerOffset(delta, for: selectedSymbol)
                    manualOffsetText = ""
                }
                .disabled(parsedDirectDelta == nil)
            } header: {
                Text("Calibrate Symbol")
            } footer: {
                Text("Formula: offset = brokerPrice − lastFeedClose. Offsets older than 24 hours are flagged as stale so you can recalibrate.")
            }

            Section("Saved Broker Offsets") {
                if coordinator.settings.payload.brokerPriceOffsets.isEmpty {
                    Text("No broker price offsets saved.")
                        .font(.caption)
                        .foregroundStyle(palette.secondaryInk)
                } else {
                    ForEach(coordinator.settings.payload.brokerPriceOffsets.keys.sorted(), id: \.self) { sym in
                        if let entry = coordinator.settings.payload.brokerPriceOffsets[sym] {
                            let stale = entry.isStale()
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(sym).fontWeight(.semibold)
                                        if stale {
                                            Text("STALE >24h")
                                                .font(.system(size: 9, weight: .bold))
                                                .foregroundStyle(palette.trapAmber)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(palette.trapAmber.opacity(0.16), in: Capsule())
                                        }
                                    }
                                    Text(String(format: "Delta: %+.5f", entry.offset))
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(palette.secondaryInk)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    coordinator.settings.setBrokerOffset(0, for: sym)
                                } label: {
                                    Image(systemName: "trash")
                                }
                            }
                        }
                    }
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(palette.canvas)
        .contentMargins(.bottom, 108, for: .scrollContent)
        .navigationTitle("Broker Price Offsets")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func parseLocaleSafeDouble(_ raw: String) -> Double? {
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
        guard !s.isEmpty else { return nil }
        let hasComma = s.contains(",")
        let hasDot = s.contains(".")
        if hasComma && hasDot {
            if let lastComma = s.lastIndex(of: ","), let lastDot = s.lastIndex(of: ".") {
                if lastComma > lastDot {
                    s = s.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
                } else {
                    s = s.replacingOccurrences(of: ",", with: "")
                }
            }
        } else if hasComma {
            let parts = s.split(separator: ",", omittingEmptySubsequences: false)
            if parts.count > 2 || (parts.count == 2 && parts[1].count == 3 && parts[0].count <= 3 && parts[0] != "0" && parts[0] != "-0") {
                s = s.replacingOccurrences(of: ",", with: "")
            } else {
                s = s.replacingOccurrences(of: ",", with: ".")
            }
        }
        guard let value = Double(s), value.isFinite else { return nil }
        return value
    }
}
