import SwiftUI
import UIKit
import SignalEngine

/// Interactive deterministic Position Size Calculator sheet launched from any `SignalCardView`.
/// Supports USD accounts natively, auto-fills live/cached FX conversion & cross rates with manual
/// override + sanity warnings, editable TP1/TP2 multi-target scale-out sizing with 1-tap copy,
/// correlated portfolio heat marginal impact (`sqrt(wᵀ Σ w)`), and per-symbol contract specifications.
public struct PositionSizeCalculatorSheet: View {
    private enum Field: Hashable {
        case conversionRate
        case quoteToUSD
        case balance
        case riskPercent
        case entry
        case stop
        case tp1
        case tp2
        case contractSize
        case pointValue
    }

    private enum RateSource: Equatable {
        case live
        case cached
        case manual

        var badgeLabel: String {
            switch self {
            case .live: return "Live"
            case .cached: return "Cached"
            case .manual: return "Manual"
            }
        }
    }

    public let signal: TradeSignal
    public let activeLevels: TradeLevels
    @Bindable public var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focusedField: Field?

    @State private var balanceText: String
    @State private var riskPercentText: String
    @State private var accountCurrency: AccountCurrency
    @State private var conversionRateText: String
    @State private var conversionRateSource: RateSource
    @State private var quoteToUSDRateText: String
    @State private var quoteRateSource: RateSource
    @State private var entryText: String
    @State private var stopText: String
    @State private var tp1Text: String
    @State private var tp2Text: String
    @State private var tp1AllocationFraction: Double = 0.50
    @State private var contractSizeText: String
    @State private var pointValueText: String
    @State private var copiedPlanFeedback: Bool = false
    @State private var copyToastTask: Task<Void, Never>? = nil

    private static let riskPresetValues: [Double] = [0.25, 0.50, 1.00, 2.00]
    private static let tp1SplitOptions: [Double] = [0.25, 0.50, 0.75, 1.00]

    public init(
        signal: TradeSignal,
        activeLevels: TradeLevels,
        coordinator: MarketScannerCoordinator
    ) {
        self.signal = signal
        self.activeLevels = activeLevels
        self.coordinator = coordinator

        let dec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: activeLevels.entryMid)
        let spec = coordinator.settings.contractSpec(for: signal.symbol, marketClass: signal.marketClass)
        let savedCurrency = coordinator.settings.payload.defaultAccountCurrency

        _balanceText = State(initialValue: Self.localeFormatted(coordinator.settings.payload.defaultAccountBalance, decimals: 0))
        _riskPercentText = State(initialValue: Self.localeFormatted(coordinator.settings.payload.defaultRiskPercent, decimals: 2))
        _accountCurrency = State(initialValue: savedCurrency)

        if savedCurrency == .usd {
            _conversionRateText = State(initialValue: Self.localeFormatted(1.0, decimals: 4))
            _conversionRateSource = State(initialValue: .live)
        } else if let autoRate = Self.lookupUSDToCurrencyRate(currencyCode: savedCurrency.rawValue, coordinator: coordinator) {
            _conversionRateText = State(initialValue: Self.localeFormatted(autoRate.rate, decimals: 4))
            _conversionRateSource = State(initialValue: autoRate.source)
        } else {
            _conversionRateText = State(initialValue: Self.localeFormatted(coordinator.settings.payload.manualUSDToAccountRate, decimals: 4))
            _conversionRateSource = State(initialValue: .manual)
        }

        if let quoteCcy = Self.extractFXCrossQuoteCurrency(symbol: signal.symbol, marketClass: signal.marketClass),
           let autoQuote = Self.lookupCurrencyToUSDRate(currencyCode: quoteCcy, coordinator: coordinator) {
            _quoteToUSDRateText = State(initialValue: Self.localeFormatted(autoQuote.rate, decimals: 5))
            _quoteRateSource = State(initialValue: autoQuote.source)
        } else {
            _quoteToUSDRateText = State(initialValue: "")
            _quoteRateSource = State(initialValue: .manual)
        }

        _entryText = State(initialValue: Self.localeFormatted(activeLevels.entryMid, decimals: dec))
        _stopText = State(initialValue: Self.localeFormatted(activeLevels.stopLoss, decimals: dec))
        _tp1Text = State(initialValue: Self.localeFormatted(activeLevels.tp1, decimals: dec))
        let hasDistinctTP2 = activeLevels.isTP2Enabled && abs(activeLevels.tp2 - activeLevels.tp1) > max(abs(activeLevels.entryMid) * 1e-6, 1e-9)
        _tp2Text = State(initialValue: hasDistinctTP2 ? Self.localeFormatted(activeLevels.tp2, decimals: dec) : "")
        _contractSizeText = State(initialValue: Self.localeFormatted(spec.contractSize, decimals: 2))
        _pointValueText = State(initialValue: Self.localeFormatted(spec.pointValue, decimals: 2))
    }

    private static func localeFormatted(_ value: Double, decimals: Int) -> String {
        let raw = String(format: "%.\(decimals)f", value)
        let sep = Locale.current.decimalSeparator ?? "."
        guard sep != "." else { return raw }
        return raw.replacingOccurrences(of: ".", with: sep)
    }

    private static func extractFXCrossQuoteCurrency(symbol: String, marketClass: MarketClass) -> String? {
        guard marketClass == .forex else { return nil }
        let parts = symbol.uppercased().split(separator: "/")
        guard parts.count == 2 else { return nil }
        let base = String(parts[0])
        let quote = String(parts[1])
        guard base != "USD" && quote != "USD" else { return nil }
        return quote
    }

    @MainActor
    private static func lookupPairPrice(_ pair: String, coordinator: MarketScannerCoordinator) -> (price: Double, source: RateSource)? {
        let now = Date().timeIntervalSince1970
        if let quote = coordinator.livePriceService.latest(for: pair),
           quote.price.isFinite, quote.price > 0,
           quote.freshness(nowEpochSeconds: now) != .offline {
            return (quote.price, .live)
        }
        if let cached = coordinator.lastKnownPrice(for: pair), cached.isFinite, cached > 0 {
            return (cached, .cached)
        }
        return nil
    }

    /// Resolves `1 USD = rate <currencyCode>` from live or cached Confluence FX pairs.
    @MainActor
    private static func lookupUSDToCurrencyRate(currencyCode: String, coordinator: MarketScannerCoordinator) -> (rate: Double, source: RateSource)? {
        let ccy = currencyCode.uppercased()
        if ccy == "USD" { return (1.0, .live) }
        if let direct = lookupPairPrice("USD/\(ccy)", coordinator: coordinator) {
            return (direct.price, direct.source)
        }
        if let inverse = lookupPairPrice("\(ccy)/USD", coordinator: coordinator), inverse.price > 1e-9 {
            return (1.0 / inverse.price, inverse.source)
        }
        return nil
    }

    /// Resolves `1 <currencyCode> = rate USD` for FX cross quote conversion.
    @MainActor
    private static func lookupCurrencyToUSDRate(currencyCode: String, coordinator: MarketScannerCoordinator) -> (rate: Double, source: RateSource)? {
        let ccy = currencyCode.uppercased()
        if ccy == "USD" { return (1.0, .live) }
        if let direct = lookupPairPrice("\(ccy)/USD", coordinator: coordinator) {
            return (direct.price, direct.source)
        }
        if let inverse = lookupPairPrice("USD/\(ccy)", coordinator: coordinator), inverse.price > 1e-9 {
            return (1.0 / inverse.price, inverse.source)
        }
        return nil
    }

    private func parseDecimal(_ raw: String, locale: Locale = .current) -> Double? {
        LocaleDecimalParser.parse(raw, locale: locale)
    }

    private var fxCrossQuoteCurrency: String? {
        Self.extractFXCrossQuoteCurrency(symbol: signal.symbol, marketClass: signal.marketClass)
    }

    private var conversionRateSanityWarning: String? {
        guard accountCurrency != .usd, let rate = parseDecimal(conversionRateText), rate > 0 else { return nil }
        if accountCurrency == .jpy && rate < 50.0 {
            return "Check rate: 1 USD is typically ~100–160 JPY (entered \(conversionRateText))."
        }
        if (accountCurrency == .eur || accountCurrency == .gbp || accountCurrency == .chf || accountCurrency == .aud || accountCurrency == .cad) && rate > 10.0 {
            return "Check rate: 1 USD = \(conversionRateText) \(accountCurrency.rawValue) looks unusually high."
        }
        return nil
    }

    private var quoteToUSDSanityWarning: String? {
        guard let quoteCcy = fxCrossQuoteCurrency, let rate = parseDecimal(quoteToUSDRateText), rate > 0 else { return nil }
        if quoteCcy == "JPY" && rate > 1.0 {
            return "Check rate: 1 JPY is typically ~0.006–0.01 USD (did you enter USD/JPY instead of JPY -> USD?)."
        }
        return nil
    }

    private var computedResult: PositionSizeResult? {
        guard let bal = parseDecimal(balanceText),
              let riskPct = parseDecimal(riskPercentText),
              let entry = parseDecimal(entryText),
              let stop = parseDecimal(stopText) else { return nil }
        let rate: Double
        if accountCurrency == .usd {
            rate = 1.0
        } else {
            guard let parsedRate = parseDecimal(conversionRateText), parsedRate > 0 else { return nil }
            rate = parsedRate
        }
        let quoteRate: Double?
        if fxCrossQuoteCurrency != nil {
            guard let parsedQuote = parseDecimal(quoteToUSDRateText), parsedQuote > 0 else { return nil }
            quoteRate = parsedQuote
        } else {
            quoteRate = nil
        }
        guard let cSize = parseDecimal(contractSizeText), cSize > 0 else { return nil }
        let pVal: Double
        if signal.marketClass == .indices || signal.marketClass == .metals {
            guard let parsedPV = parseDecimal(pointValueText), parsedPV > 0 else { return nil }
            pVal = parsedPV
        } else {
            pVal = 1.0
        }
        let parsedTP1 = parseDecimal(tp1Text).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let parsedTP2 = parseDecimal(tp2Text).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        let input = PositionSizeInput(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            entryPrice: entry,
            stopLossPrice: stop,
            tp1Price: parsedTP1,
            accountBalance: bal,
            riskPercent: riskPct,
            accountCurrency: accountCurrency,
            usdToAccountRate: rate,
            quoteToUSDRate: quoteRate,
            contractSpec: InstrumentContractSpec(contractSize: cSize, pointValue: pVal),
            tp2Price: parsedTP2,
            tp1AllocationFraction: tp1AllocationFraction
        )
        return PositionSizeCalculator.calculate(input)
    }

    private var portfolioHeatImpact: PortfolioHeatMarginalImpact? {
        guard let riskPct = parseDecimal(riskPercentText),
              riskPct.isFinite, riskPct > 0, riskPct <= 100.0,
              signal.direction == .long || signal.direction == .short
        else { return nil }

        let defaultRisk = max(0.05, coordinator.settings.payload.defaultRiskPercent)
        let openEntries = coordinator.journalCoordinator.allEntries.filter { entry in
            (entry.status == .live || entry.status == .winTrackingTP2)
                && (entry.direction == .long || entry.direction == .short)
                && entry.id != signal.fingerprint
                && entry.effectiveCanonicalKey != CanonicalSignalKey.make(for: signal)
        }
        let existingPositions: [PortfolioHeatPosition] = openEntries.map { entry in
            PortfolioHeatPosition(
                id: entry.id,
                symbol: entry.symbol,
                marketClass: entry.assetClass,
                direction: entry.direction,
                riskPercent: defaultRisk
            )
        }
        let candidate = PortfolioHeatPosition(
            id: signal.fingerprint,
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            direction: signal.direction,
            riskPercent: riskPct
        )
        let candlesMap = coordinator.cachedCandlesSnapshot()
        let balance = parseDecimal(balanceText).flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        return PortfolioHeatEstimator.evaluateMarginalImpact(
            existing: existingPositions,
            candidate: candidate,
            candlesBySymbol: candlesMap,
            accountBalance: balance
        )
    }

    private var showContractSpecEditor: Bool {
        let sym = signal.symbol.uppercased()
        if sym == "SPY" || sym == "QQQ" { return false }
        return signal.marketClass == .indices || signal.marketClass == .metals
    }

    private var pricePrecision: ChartPricePrecision {
        ChartPricePrecision.resolve(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: activeLevels.entryMid
        )
    }

    public var body: some View {
        NavigationStack {
            Form {
                if let res = computedResult {
                    Section {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.sm) {
                            HStack(alignment: .firstTextBaseline, spacing: DesignTokens.Spacing.xs) {
                                Text(formatQuantity(res.primaryQuantity))
                                    .font(.largeTitle.weight(.bold).monospacedDigit())
                                    .foregroundStyle(theme.accent)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.75)
                                Text(res.primaryUnitLabel)
                                    .font(.headline.weight(.semibold))
                                    .foregroundStyle(theme.textPrimary)
                                Spacer(minLength: 0)
                                if let lev = res.estimatedLeverage, lev >= 0.05 {
                                    Text(String(format: "%.1fx", lev))
                                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                                        .foregroundStyle(lev > 20.0 ? theme.warning : theme.textSecondary)
                                        .padding(.horizontal, DesignTokens.Spacing.xs)
                                        .padding(.vertical, 3)
                                        .background(
                                            (lev > 20.0 ? theme.warning : theme.textSecondary).opacity(0.14),
                                            in: Capsule()
                                        )
                                }
                            }

                            if let sec = res.secondaryQuantity, let secLabel = res.secondaryUnitLabel {
                                Text("= \(formatQuantity(sec)) \(secLabel)")
                                    .font(DesignTokens.Typography.secondary.weight(.semibold).monospacedDigit())
                                    .foregroundStyle(theme.textSecondary)
                            }

                            Divider().overlay(theme.hairline)

                            HStack(spacing: DesignTokens.Spacing.xs) {
                                resultPill("RISK", "\(accountCurrency.symbolPrefix)\(String(format: "%.2f", res.riskAmountAccount))", theme.negative)
                                if let rw = res.estimatedReward1Account {
                                    resultPill("TP1 EST.", "+\(accountCurrency.symbolPrefix)\(String(format: "%.2f", rw))", theme.positive)
                                }
                                resultPill("NOTIONAL (USD)", "$\(String(format: "%.0f", res.estimatedNotionalUSD))", theme.neutralAccent)
                            }

                            if let quoteWarning = res.quoteRateWarning, res.requiresQuoteToUSDRate {
                                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.warning)
                                    Text(quoteWarning)
                                        .font(DesignTokens.Typography.caption)
                                        .foregroundStyle(theme.warning)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }

                            Text(res.formulaSummary)
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                    } header: {
                        Text("\(signal.symbol) · \(signal.direction.rawValue.uppercased()) Position Size")
                    } footer: {
                        Text(res.disclaimer)
                            .foregroundStyle(theme.warning)
                    }
                    .listRowBackground(theme.surface)

                    if let plan = res.multiTargetPlan {
                        multiTargetPlanSection(plan: plan, result: res)
                    }
                } else {
                    Section("Position Size") {
                        Text(fxCrossQuoteCurrency != nil
                             ? "Enter valid positive account balance, risk % (0–100), entry/stop prices (entry != stop loss), and the \(fxCrossQuoteCurrency!) -> USD quote rate."
                             : "Enter valid positive account balance, risk % (0–100), entry, and stop-loss prices (entry != stop loss).")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.negative)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .listRowBackground(theme.surface)
                }

                if let impact = portfolioHeatImpact {
                    portfolioHeatSection(impact: impact)
                }

                Section("Account & Risk") {
                    Picker("Account Currency", selection: $accountCurrency) {
                        ForEach(AccountCurrency.allCases) { cur in
                            Text(cur.rawValue).tag(cur)
                        }
                    }

                    if accountCurrency != .usd {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Text("1 USD = (\(accountCurrency.rawValue))")
                                rateSourceBadge(conversionRateSource)
                                Spacer(minLength: DesignTokens.Spacing.xxs)
                                TextField("e.g. 0.92", text: $conversionRateText)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                    .focused($focusedField, equals: .conversionRate)
                            }
                            if let warn = conversionRateSanityWarning {
                                Text(warn)
                                    .font(.caption2)
                                    .foregroundStyle(theme.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    if let quoteCcy = fxCrossQuoteCurrency {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                Text("1 \(quoteCcy) = (USD)")
                                rateSourceBadge(quoteRateSource)
                                Spacer(minLength: DesignTokens.Spacing.xxs)
                                TextField("e.g. 1.27", text: $quoteToUSDRateText)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                    .focused($focusedField, equals: .quoteToUSD)
                            }
                            if let warn = quoteToUSDSanityWarning {
                                Text(warn)
                                    .font(.caption2)
                                    .foregroundStyle(theme.warning)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    HStack {
                        Text("Account Balance (\(accountCurrency.rawValue))")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("10000", text: $balanceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .balance)
                    }

                    HStack {
                        Text("Risk Per Trade (%)")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("1.00", text: $riskPercentText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .riskPercent)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: DesignTokens.Spacing.xs) {
                            let currentRisk = parseDecimal(riskPercentText)
                            ForEach(Self.riskPresetValues, id: \.self) { val in
                                let label = Self.localeFormatted(val, decimals: 2)
                                let isSelected = currentRisk.map { abs($0 - val) < 1e-4 } ?? false
                                Button {
                                    riskPercentText = label
                                    focusedField = nil
                                } label: {
                                    Text("\(label)%")
                                        .font(DesignTokens.Typography.compactValue.weight(.bold))
                                        .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                                        .compactPillChrome(
                                            fill: isSelected ? theme.accent : theme.surfaceElevated,
                                            horizontalPadding: DesignTokens.Spacing.sm
                                        )
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Set risk to \(label) percent")
                                .accessibilityAddTraits(isSelected ? .isSelected : [])
                            }
                        }
                    }
                }
                .listRowBackground(theme.surface)

                Section {
                    HStack {
                        Text("Entry Price")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("Entry", text: $entryText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .entry)
                    }
                    HStack {
                        Text("Stop Loss")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("SL", text: $stopText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .stop)
                    }
                    HStack {
                        Text("Target 1 (Optional)")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("TP1", text: $tp1Text)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .tp1)
                    }
                    HStack {
                        Text("Target 2 (Optional)")
                        Spacer(minLength: DesignTokens.Spacing.xs)
                        TextField("TP2", text: $tp2Text)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($focusedField, equals: .tp2)
                    }
                    if parseDecimal(tp2Text).map({ $0.isFinite && $0 > 0 }) == true {
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            Text("TP1 Scale-Out Allocation")
                                .font(DesignTokens.Typography.caption.weight(.semibold))
                                .foregroundStyle(theme.textSecondary)
                            HStack(spacing: DesignTokens.Spacing.xs) {
                                ForEach(Self.tp1SplitOptions, id: \.self) { frac in
                                    let isSelected = abs(tp1AllocationFraction - frac) < 1e-4
                                    let pctLabel = "\(Int((frac * 100.0).rounded()))%"
                                    Button {
                                        tp1AllocationFraction = frac
                                        focusedField = nil
                                    } label: {
                                        Text(pctLabel)
                                            .font(DesignTokens.Typography.compactValue.weight(.bold))
                                            .foregroundStyle(isSelected ? theme.onAccent : theme.textPrimary)
                                            .frame(maxWidth: .infinity)
                                            .compactPillChrome(
                                                fill: isSelected ? theme.accent : theme.surfaceElevated,
                                                horizontalPadding: DesignTokens.Spacing.xs
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityLabel("Take \(pctLabel) profit at Target 1")
                                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                                }
                            }
                        }
                    }
                    Button {
                        resetPricesToSignal()
                    } label: {
                        Label("Reset Prices to Signal Levels", systemImage: "arrow.counterclockwise")
                            .font(DesignTokens.Typography.primaryLabel)
                            .foregroundStyle(theme.accent)
                            .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                } header: {
                    Text("Setup Prices")
                }
                .listRowBackground(theme.surface)

                if showContractSpecEditor {
                    Section {
                        HStack {
                            Text(signal.marketClass == .metals ? "Oz per Lot" : "Contract Size")
                            Spacer(minLength: DesignTokens.Spacing.xs)
                            TextField("1.00", text: $contractSizeText)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .focused($focusedField, equals: .contractSize)
                        }
                        if signal.marketClass == .indices || signal.marketClass == .metals {
                            HStack {
                                Text("USD Point Value")
                                Spacer(minLength: DesignTokens.Spacing.xs)
                                TextField("1.00", text: $pointValueText)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .monospacedDigit()
                                    .focused($focusedField, equals: .pointValue)
                            }
                        }
                    } header: {
                        Text("Broker Contract Spec (\(signal.symbol))")
                    } footer: {
                        Text("Default: 1.0 contract × $1.00/pt for US500/NAS100 CFDs, 100 oz/lot × $1.00/pt for XAU/USD. Saved per symbol when you tap Save Defaults.")
                    }
                    .listRowBackground(theme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .scrollDismissesKeyboard(.interactively)
            .themedCanvasBackground()
            .navigationTitle("Position Size Calculator")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save Defaults") {
                        persistDefaults()
                        dismiss()
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") {
                        focusedField = nil
                    }
                    .fontWeight(.semibold)
                }
            }
            .onDisappear {
                copyToastTask?.cancel()
                copyToastTask = nil
            }
            .onChange(of: accountCurrency) { _, newCurrency in
                if newCurrency == .usd {
                    conversionRateText = Self.localeFormatted(1.0, decimals: 4)
                    conversionRateSource = .live
                } else if let auto = Self.lookupUSDToCurrencyRate(currencyCode: newCurrency.rawValue, coordinator: coordinator) {
                    conversionRateText = Self.localeFormatted(auto.rate, decimals: 4)
                    conversionRateSource = auto.source
                } else {
                    conversionRateText = ""
                    conversionRateSource = .manual
                }
            }
            .onChange(of: conversionRateText) { _, _ in
                if focusedField == .conversionRate {
                    conversionRateSource = .manual
                }
            }
            .onChange(of: quoteToUSDRateText) { _, _ in
                if focusedField == .quoteToUSD {
                    quoteRateSource = .manual
                }
            }
        }
    }

    // MARK: - Multi-Target Sizing Plan & Portfolio Correlated Heat Sections

    private func multiTargetPlanSection(
        plan: MultiTargetSizingPlan,
        result res: PositionSizeResult
    ) -> some View {
        let prefix = accountCurrency.symbolPrefix
        let tp1Pct = Int((plan.tp1AllocationFraction * 100.0).rounded())
        let tp2Pct = Int((plan.tp2AllocationFraction * 100.0).rounded())

        return Section {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                planRow(
                    label: "Leg 1 · TP1 (\(tp1Pct)%)",
                    value: "\(formatQuantity(plan.tp1Quantity)) \(res.primaryUnitLabel) · +\(prefix)\(String(format: "%.2f", plan.tp1ProfitAccount)) (1:\(String(format: "%.1f", plan.tp1RiskReward)))",
                    color: theme.positive
                )

                if let tp2Profit = plan.tp2ProfitAccount, let tp2RR = plan.tp2RiskReward, plan.tp2Quantity > 0 {
                    planRow(
                        label: "Leg 2 · TP2 (\(tp2Pct)%)",
                        value: "\(formatQuantity(plan.tp2Quantity)) \(res.primaryUnitLabel) · +\(prefix)\(String(format: "%.2f", tp2Profit)) (1:\(String(format: "%.1f", tp2RR)))",
                        color: theme.positive
                    )
                }

                Divider().overlay(theme.hairline)

                planRow(
                    label: "Blended R:R / Profit",
                    value: "1:\(String(format: "%.2f", plan.blendedRiskReward)) · +\(prefix)\(String(format: "%.2f", plan.totalBlendedProfitAccount))",
                    color: theme.accent
                )

                planRow(
                    label: "Breakeven Lock (After TP1)",
                    value: "BE \(pricePrecision.format(plan.breakevenStopPrice)) · +\(prefix)\(String(format: "%.2f", plan.lockedProfitAtBreakevenAccount)) locked",
                    color: theme.textSecondary
                )

                Button {
                    UIPasteboard.general.string = SecretRedactor.redact(plan.copyableSummaryText)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copyToastTask?.cancel()
                    copiedPlanFeedback = true
                    copyToastTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(2.0))
                        guard !Task.isCancelled else { return }
                        copiedPlanFeedback = false
                    }
                } label: {
                    Label(
                        copiedPlanFeedback ? "Copied Read-Only Sizing Plan" : "Copy Sizing Plan",
                        systemImage: copiedPlanFeedback ? "checkmark.circle.fill" : "doc.on.clipboard"
                    )
                    .font(DesignTokens.Typography.secondary.weight(.semibold))
                    .foregroundStyle(copiedPlanFeedback ? theme.onStatusFill : theme.onAccent)
                    .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget)
                    .background(
                        copiedPlanFeedback ? theme.positive : theme.accent,
                        in: RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
                .padding(.top, DesignTokens.Spacing.xxs)
            }
            .padding(.vertical, DesignTokens.Spacing.xxs)
        } header: {
            Text("Multi-Target Sizing Plan")
        } footer: {
            Text("Read-only calculation summary for manual review — Confluence never submits brokerage orders.")
        }
        .listRowBackground(theme.surface)
    }

    private func portfolioHeatSection(impact: PortfolioHeatMarginalImpact) -> some View {
        let after = impact.afterReport
        let before = impact.beforeReport
        let heatColor = colorForHeatLevel(after.heatLevel)
        let heatIcon = iconForHeatLevel(after.heatLevel)

        return Section {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Label(after.heatLevel.displayLabel, systemImage: heatIcon)
                        .font(DesignTokens.Typography.caption.weight(.bold))
                        .foregroundStyle(heatColor)
                        .padding(.horizontal, DesignTokens.Spacing.xs)
                        .padding(.vertical, DesignTokens.Spacing.xxs)
                        .background(heatColor.opacity(0.14), in: Capsule())

                    Spacer(minLength: DesignTokens.Spacing.xs)

                    Text("\(after.positionCount) position\(after.positionCount == 1 ? "" : "s")")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }

                HStack(spacing: DesignTokens.Spacing.xs) {
                    resultPill("OPEN HEAT", String(format: "%.2f%%", before.correlatedHeatPercent), theme.textSecondary)
                    resultPill("WITH TRADE", String(format: "%.2f%%", after.correlatedHeatPercent), heatColor)
                    resultPill("DELTA", String(format: "%+.2f%%", impact.marginalHeatDeltaPercent), impact.marginalHeatDeltaPercent > 0.01 ? theme.warning : theme.positive)
                }

                Text("Effective √(wᵀΣw) heat \(String(format: "%.2f%%", after.correlatedHeatPercent)) vs. naive sum \(String(format: "%.2f%%", after.undiversifiedRiskPercent))")
                    .font(DesignTokens.Typography.compactValue)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                ForEach(after.clusterWarnings) { warning in
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(theme.warning)
                            .padding(.top, 2)
                            .accessibilityHidden(true)
                        Text(warning.summaryText)
                            .font(DesignTokens.Typography.caption)
                            .foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.vertical, DesignTokens.Spacing.xxs)
        } header: {
            Text("Portfolio Correlated Heat")
        } footer: {
            Text("Combines currently open automatic journal trades with this setup using rolling log-return correlations and macro-factor clusters.")
        }
        .listRowBackground(theme.surface)
    }

    private func planRow(label: String, value: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(DesignTokens.Typography.caption)
                .foregroundStyle(theme.textSecondary)
            Text(value)
                .font(DesignTokens.Typography.compactValue.weight(.semibold))
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func colorForHeatLevel(_ level: PortfolioHeatLevel) -> Color {
        switch level {
        case .low: return theme.positive
        case .moderate: return theme.accent
        case .elevated: return theme.warning
        case .critical: return theme.negative
        }
    }

    private func iconForHeatLevel(_ level: PortfolioHeatLevel) -> String {
        switch level {
        case .low: return "checkmark.shield.fill"
        case .moderate: return "gauge.medium"
        case .elevated: return "exclamationmark.triangle.fill"
        case .critical: return "flame.fill"
        }
    }

    private func resetPricesToSignal() {
        let dec = PriceFormatHelper.decimals(for: signal.symbol, marketClass: signal.marketClass, referencePrice: activeLevels.entryMid)
        entryText = Self.localeFormatted(activeLevels.entryMid, decimals: dec)
        stopText = Self.localeFormatted(activeLevels.stopLoss, decimals: dec)
        tp1Text = Self.localeFormatted(activeLevels.tp1, decimals: dec)
        let hasDistinctTP2 = activeLevels.isTP2Enabled && abs(activeLevels.tp2 - activeLevels.tp1) > max(abs(activeLevels.entryMid) * 1e-6, 1e-9)
        tp2Text = hasDistinctTP2 ? Self.localeFormatted(activeLevels.tp2, decimals: dec) : ""
        tp1AllocationFraction = 0.50
        focusedField = nil
    }

    private func persistDefaults() {
        if let bal = parseDecimal(balanceText), bal.isFinite, bal > 0 {
            coordinator.settings.payload.defaultAccountBalance = bal
        }
        if let risk = parseDecimal(riskPercentText), risk.isFinite, risk > 0, risk <= 100.0 {
            coordinator.settings.payload.defaultRiskPercent = risk
        }
        coordinator.settings.payload.defaultAccountCurrency = accountCurrency
        if accountCurrency == .usd {
            coordinator.settings.payload.manualUSDToAccountRate = 1.0
        } else if let rate = parseDecimal(conversionRateText), rate.isFinite, rate > 0 {
            coordinator.settings.payload.manualUSDToAccountRate = rate
        }
        if showContractSpecEditor, let cs = parseDecimal(contractSizeText), cs.isFinite, cs > 0 {
            let pv = parseDecimal(pointValueText) ?? 1.0
            coordinator.settings.setContractSpec(
                InstrumentContractSpec(contractSize: cs, pointValue: max(pv, 1e-6)),
                for: signal.symbol
            )
        }
    }

    private func rateSourceBadge(_ source: RateSource) -> some View {
        let color: Color = {
            switch source {
            case .live: return theme.positive
            case .cached: return theme.neutralAccent
            case .manual: return theme.textTertiary
            }
        }()
        return Text(source.badgeLabel)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(color)
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }

    private func resultPill(_ title: String, _ value: String, _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.caption2.weight(.bold))
                .foregroundStyle(theme.textTertiary)
            Text(value)
                .font(DesignTokens.Typography.secondary.weight(.bold).monospacedDigit())
                .foregroundStyle(color)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func formatQuantity(_ value: Double) -> String {
        if value >= 1000 { return String(format: "%.1f", value) }
        if value >= 10 { return String(format: "%.2f", value) }
        if value >= 0.1 { return String(format: "%.3f", value) }
        return String(format: "%.4f", value)
    }
}

