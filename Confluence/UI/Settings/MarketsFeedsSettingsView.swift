import SwiftUI
import SignalEngine

/// Settings Category 3: Markets & Data (Enabled Markets, API Keys, Feeds, Calendar/News/Positioning & Background Refresh).
public struct MarketsFeedsSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme

    @State private var finnhubKeyInput = ""
    @State private var hasFinnhubKey = false
    @State private var isSavingFinnhubKey = false
    @State private var finnhubStatusMessage: String? = nil
    @State private var finnhubStatusIsError = false
    @State private var showRemoveFinnhubConfirm = false

    @State private var isRefreshingCOT = false
    @State private var cotStatusMessage: String? = nil
    @State private var cotStatusIsError = false

    @State private var showClearTradingViewAlert = false
    @State private var tradingViewCacheFeedback: String? = nil

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private static var cotCacheFileURL: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("confluence_cftc_cot_cache.json")
    }

    private static func cotCacheModificationDate() -> Date? {
        guard let url = cotCacheFileURL,
              let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        else { return nil }
        return attrs[.modificationDate] as? Date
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
            .listRowBackground(theme.surface)

            Section {
                Toggle("Economic calendar", isOn: $coordinator.settings.payload.economicCalendarEnabled)
                Toggle("Breaking news radar", isOn: $coordinator.settings.payload.breakingNewsRadarEnabled)
                Toggle("Market positioning tracker", isOn: $coordinator.settings.payload.positioningFeedsEnabled)

                if coordinator.settings.payload.showAdvancedSettings {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        SecureField(
                            hasFinnhubKey ? "Finnhub key saved (••••)" : "Optional Finnhub news key",
                            text: $finnhubKeyInput
                        )
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.done)

                        Button {
                            saveFinnhubKey()
                        } label: {
                            if isSavingFinnhubKey {
                                ProgressView().controlSize(.small)
                            } else {
                                Text("Save")
                                    .font(DesignTokens.Typography.primaryLabel)
                            }
                        }
                        .buttonStyle(.borderless)
                        .foregroundStyle(theme.accent)
                        .minimumHitTarget()
                        .disabled(isSavingFinnhubKey || finnhubKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    if hasFinnhubKey {
                        Button(role: .destructive) {
                            showRemoveFinnhubConfirm = true
                        } label: {
                            Label("Remove Saved Finnhub Key", systemImage: "trash")
                                .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                        }
                    }

                    if let msg = finnhubStatusMessage {
                        Label(msg, systemImage: finnhubStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(finnhubStatusIsError ? theme.negative : theme.positive)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        refreshCOTReport()
                    } label: {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            Label("Refresh weekly positioning report now", systemImage: "arrow.triangle.2.circlepath")
                            Spacer()
                            if isRefreshingCOT {
                                ProgressView().controlSize(.small)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                    }
                    .foregroundStyle(theme.accent)
                    .disabled(isRefreshingCOT)

                    if let cotMsg = cotStatusMessage {
                        Label(cotMsg, systemImage: cotStatusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(cotStatusIsError ? theme.negative : theme.positive)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.macroNewsPositioningFeeds.copy.label, helpKey: .macroNewsPositioningFeeds)
            }
            .listRowBackground(theme.surface)

            Section {
                HStack(spacing: DesignTokens.Spacing.xxs) {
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

                HStack(spacing: DesignTokens.Spacing.xxs) {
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

                HStack(spacing: DesignTokens.Spacing.xxs) {
                    Picker(SettingHelpKey.chartEngine.copy.label, selection: Binding(
                        get: { coordinator.settings.payload.chartEngine },
                        set: { newEngine in
                            coordinator.settings.payload.chartEngine = newEngine
                            if newEngine == .tradingViewWeb && !coordinator.settings.payload.showTradingViewOption {
                                coordinator.settings.payload.showTradingViewOption = true
                            }
                        }
                    )) {
                        ForEach(ChartEngineOption.allCases) { engine in
                            Text(engine.displayLabel).tag(engine)
                        }
                    }
                    ConfluenceInfoButton(.chartEngine)
                }

                Toggle(isOn: $coordinator.settings.payload.tradingViewPreferDesktop) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.tradingViewPreferDesktop.copy.label)
                        ConfluenceInfoButton(.tradingViewPreferDesktop)
                    }
                }

                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.showTradingViewOption },
                    set: { enabled in
                        coordinator.settings.payload.showTradingViewOption = enabled
                        if !enabled && coordinator.settings.payload.chartEngine == .tradingViewWeb {
                            coordinator.settings.payload.chartEngine = .nativeLevels
                        }
                    }
                )) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.showTradingViewOption.copy.label)
                        ConfluenceInfoButton(.showTradingViewOption)
                    }
                }

                Button(role: .destructive) {
                    showClearTradingViewAlert = true
                } label: {
                    Label("Sign Out / Clear TradingView Cache", systemImage: "rectangle.portrait.and.arrow.right")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }

                if let msg = tradingViewCacheFeedback {
                    Label(msg, systemImage: "checkmark.circle.fill")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.positive)
                }
            } header: {
                Text("Live Price Feeds & Chart View")
            } footer: {
                Text("TradingView Full Web opens embedded inside Confluence with your signal banner pinned at the top, preserving login, layouts, drawings, and cookies across restarts. Clearing the TradingView cache signs out your embedded session and deletes local web cookies.")
            }
            .listRowBackground(theme.surface)

            Section {
                Toggle(isOn: $coordinator.settings.payload.scanOnOpenEnabled) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.scanOnOpen.copy.label)
                        ConfluenceInfoButton(.scanOnOpen)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.xxs) {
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
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let remaining = max(0, Int((nextEpoch - context.date.timeIntervalSince1970).rounded()))
                        let mins = remaining / 60
                        let secs = remaining % 60
                        HStack {
                            Text("Next scheduled scan")
                                .font(DesignTokens.Typography.body)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            Text(mins > 0 ? "In \(mins)m \(secs)s" : "In \(secs)s")
                                .font(DesignTokens.Typography.primaryValue)
                                .foregroundStyle(theme.accent)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }

                HStack {
                    Text("Estimated daily usage")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text(coordinator.scanUsageEstimate.summaryText)
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.trailing)
                }
                .accessibilityElement(children: .combine)

                Toggle(isOn: Binding(
                    get: { coordinator.settings.payload.backgroundRefreshEnabled },
                    set: { val in
                        coordinator.settings.payload.backgroundRefreshEnabled = val
                        coordinator.scheduleNextBackgroundRefresh()
                    }
                )) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.backgroundRefresh.copy.label)
                        ConfluenceInfoButton(.backgroundRefresh)
                    }
                }
            } header: {
                Text("Auto-Scan & Refresh")
            } footer: {
                Text("Low Power Mode automatically limits auto-scan to every 30 minutes or slower. Opening the app skips rescanning if the last scan ran less than 2 minutes ago.")
            }
            .listRowBackground(theme.surface)

            Section {
                Toggle("Show broker-matched levels on cards", isOn: $coordinator.settings.payload.showBrokerAdjustedLevels)

                NavigationLink {
                    BrokerPriceOffsetsCalibrationView(coordinator: coordinator)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.sm) {
                        Label("Match to broker price", systemImage: "arrow.left.arrow.right")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                        Spacer()
                        Text("\(coordinator.settings.payload.brokerPriceOffsets.count) set")
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                    }
                    .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.matchToBrokerPrice.copy.label, helpKey: .matchToBrokerPrice)
            } footer: {
                Text(SettingHelpKey.matchToBrokerPrice.copy.subtitle)
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Markets & Data")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Remove Saved Finnhub Key?",
            isPresented: $showRemoveFinnhubConfirm,
            titleVisibility: .visible
        ) {
            Button("Remove Finnhub Key", role: .destructive) {
                removeFinnhubKey()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes your optional Finnhub API key from the iOS Keychain. Public RSS news feeds remain active.")
        }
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

    private func saveFinnhubKey() {
        let trimmed = finnhubKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isSavingFinnhubKey else { return }
        isSavingFinnhubKey = true
        finnhubStatusMessage = nil
        Task {
            defer { isSavingFinnhubKey = false }
            do {
                try await KeychainStore.shared.save(trimmed, for: .finnhubAPIKey)
                finnhubKeyInput = ""
                hasFinnhubKey = await KeychainStore.shared.hasValue(for: .finnhubAPIKey)
                if hasFinnhubKey {
                    finnhubStatusIsError = false
                    finnhubStatusMessage = "Finnhub API key saved securely in Keychain."
                } else {
                    finnhubStatusIsError = true
                    finnhubStatusMessage = "Keychain write finished, but key could not be verified."
                }
            } catch {
                finnhubStatusIsError = true
                finnhubStatusMessage = "Could not save Finnhub key: \(SecretRedactor.redact(error.localizedDescription))"
            }
        }
    }

    private func removeFinnhubKey() {
        Task {
            do {
                try await KeychainStore.shared.delete(.finnhubAPIKey)
                hasFinnhubKey = await KeychainStore.shared.hasValue(for: .finnhubAPIKey)
                finnhubStatusIsError = false
                finnhubStatusMessage = "Finnhub API key removed from Keychain."
            } catch {
                finnhubStatusIsError = true
                finnhubStatusMessage = "Could not remove Finnhub key: \(SecretRedactor.redact(error.localizedDescription))"
            }
        }
    }

    private func refreshCOTReport() {
        guard !isRefreshingCOT else { return }
        isRefreshingCOT = true
        cotStatusMessage = nil
        let beforeMtime = Self.cotCacheModificationDate()
        Task {
            defer { isRefreshingCOT = false }
            await coordinator.refreshCOTManually()
            let afterMtime = Self.cotCacheModificationDate()
            if let afterMtime, beforeMtime.map({ afterMtime > $0 }) ?? true {
                cotStatusIsError = false
                cotStatusMessage = "Weekly CFTC COT positioning report refreshed."
            } else {
                cotStatusIsError = true
                cotStatusMessage = "Could not refresh CFTC COT report right now. Check your connection and try again."
            }
        }
    }
}

private struct BrokerPriceOffsetsCalibrationView: View {
    private enum FocusedField: Hashable {
        case brokerPrice
        case manualOffset
    }

    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @FocusState private var focusedField: FocusedField?

    @State private var selectedSymbol: String = "XAU/USD"
    @State private var brokerPriceText: String = ""
    @State private var manualOffsetText: String = ""
    @State private var pendingDeleteSymbol: String? = nil

    private var selectedMarketClass: MarketClass? {
        WatchlistDefaults.descriptor(for: selectedSymbol)?.marketClass
    }

    private var lastFeedPrice: Double? {
        coordinator.lastKnownPrice(for: selectedSymbol)
    }

    private func formattedDelta(_ offset: Double, for symbol: String) -> String {
        let marketClass = WatchlistDefaults.descriptor(for: symbol)?.marketClass
        let refPrice = coordinator.lastKnownPrice(for: symbol)
        let dec = PriceFormatHelper.decimals(for: symbol, marketClass: marketClass, referencePrice: refPrice)
        let sign = offset >= 0 ? "+" : "-"
        return "Delta: \(sign)\(PriceFormatHelper.format(abs(offset), decimals: dec))"
    }

    var body: some View {
        Form {
            Section {
                Picker("Instrument", selection: $selectedSymbol) {
                    ForEach(WatchlistDefaults.assets, id: \.symbol) { asset in
                        Text("\(asset.symbol) (\(asset.marketClass.displayName))").tag(asset.symbol)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Last Feed Close")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    if let last = lastFeedPrice {
                        let dec = PriceFormatHelper.decimals(
                            for: selectedSymbol,
                            marketClass: selectedMarketClass,
                            referencePrice: last
                        )
                        Text(PriceFormatHelper.format(last, decimals: dec))
                            .font(DesignTokens.Typography.primaryValue)
                            .foregroundStyle(theme.textPrimary)
                    } else {
                        Text("Run a scan first (or enter manual offset)")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textTertiary)
                    }
                }

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Your Broker Price")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    TextField("Enter live broker quote", text: $brokerPriceText)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .focused($focusedField, equals: .brokerPrice)
                }

                let parsedBrokerPrice = Self.parseLocaleSafeDouble(brokerPriceText)
                Button("Match to broker price") {
                    guard let bp = parsedBrokerPrice, bp > 0, let feed = lastFeedPrice else { return }
                    coordinator.settings.setBrokerOffset(bp - feed, for: selectedSymbol)
                    brokerPriceText = ""
                    focusedField = nil
                }
                .foregroundStyle(theme.accent)
                .disabled((parsedBrokerPrice ?? 0) <= 0 || lastFeedPrice == nil)

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Or Direct Delta (+/-)")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    TextField("e.g. -2.50", text: $manualOffsetText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                        .submitLabel(.done)
                        .focused($focusedField, equals: .manualOffset)
                }

                let parsedDirectDelta = Self.parseLocaleSafeDouble(manualOffsetText)
                Button("Save Direct Offset") {
                    guard let delta = parsedDirectDelta else { return }
                    coordinator.settings.setBrokerOffset(delta, for: selectedSymbol)
                    manualOffsetText = ""
                    focusedField = nil
                }
                .foregroundStyle(theme.accent)
                .disabled(parsedDirectDelta == nil)
            } header: {
                Text("Calibrate Symbol")
            } footer: {
                Text("Formula: offset = brokerPrice − lastFeedClose. Offsets older than 24 hours are flagged as stale so you can recalibrate.")
            }
            .listRowBackground(theme.surface)

            Section("Saved Broker Offsets") {
                if coordinator.settings.payload.brokerPriceOffsets.isEmpty {
                    Text("No broker price offsets saved.")
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                } else {
                    ForEach(coordinator.settings.payload.brokerPriceOffsets.keys.sorted(), id: \.self) { sym in
                        if let entry = coordinator.settings.payload.brokerPriceOffsets[sym] {
                            let stale = entry.isStale()
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                                    HStack(spacing: DesignTokens.Spacing.xs) {
                                        Text(sym)
                                            .font(DesignTokens.Typography.primaryLabel)
                                            .foregroundStyle(theme.textPrimary)
                                        if stale {
                                            Text("STALE >24h")
                                                .font(DesignTokens.Typography.caption.weight(.bold))
                                                .foregroundStyle(theme.warning)
                                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                                .padding(.vertical, 2)
                                                .background(theme.warning.opacity(0.16), in: Capsule())
                                        }
                                    }
                                    Text(formattedDelta(entry.offset, for: sym))
                                        .font(DesignTokens.Typography.compactValue)
                                        .foregroundStyle(theme.textSecondary)
                                }
                                Spacer()
                                Button(role: .destructive) {
                                    pendingDeleteSymbol = sym
                                } label: {
                                    Image(systemName: "trash")
                                        .font(DesignTokens.Typography.body.weight(.semibold))
                                        .foregroundStyle(theme.negative)
                                        .minimumHitTarget()
                                }
                                .buttonStyle(.borderless)
                                .accessibilityLabel("Delete broker offset for \(sym)")
                            }
                        }
                    }
                }
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Broker Price Offsets")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") {
                    focusedField = nil
                }
                .font(DesignTokens.Typography.sectionTitle)
            }
        }
        .confirmationDialog(
            "Delete Broker Offset?",
            isPresented: Binding(
                get: { pendingDeleteSymbol != nil },
                set: { if !$0 { pendingDeleteSymbol = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let sym = pendingDeleteSymbol {
                Button("Delete Offset for \(sym)", role: .destructive) {
                    coordinator.settings.setBrokerOffset(0, for: sym)
                    pendingDeleteSymbol = nil
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteSymbol = nil
            }
        } message: {
            if let sym = pendingDeleteSymbol {
                Text("Removes the saved display price offset for \(sym). Engine analysis and journal history are unaffected.")
            }
        }
    }

    private static func parseLocaleSafeDouble(_ raw: String, locale: Locale = .current) -> Double? {
        LocaleDecimalParser.parse(raw, locale: locale)
    }
}
