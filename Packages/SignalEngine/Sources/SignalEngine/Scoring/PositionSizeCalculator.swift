import Foundation

public enum AccountCurrency: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case usd = "USD"
    case eur = "EUR"
    case gbp = "GBP"
    case jpy = "JPY"
    case aud = "AUD"
    case cad = "CAD"
    case chf = "CHF"
    case other = "Other"

    public var id: String { rawValue }

    public var symbolPrefix: String {
        switch self {
        case .usd: return "$"
        case .eur: return "€"
        case .gbp: return "£"
        case .jpy: return "¥"
        case .aud: return "A$"
        case .cad: return "C$"
        case .chf: return "CHF "
        case .other: return ""
        }
    }
}

public struct InstrumentContractSpec: Codable, Sendable, Equatable, Hashable {
    public var contractSize: Double
    public var pointValue: Double

    public init(contractSize: Double = 1.0, pointValue: Double = 1.0) {
        self.contractSize = contractSize
        self.pointValue = pointValue
    }

    public static func defaultSpec(for symbol: String, marketClass: MarketClass) -> InstrumentContractSpec {
        switch marketClass {
        case .metals:
            return InstrumentContractSpec(contractSize: 100.0, pointValue: 1.0) // 100 troy oz per standard gold lot
        case .forex:
            return InstrumentContractSpec(contractSize: 100_000.0, pointValue: 1.0) // 100k standard FX lot
        case .indices:
            return InstrumentContractSpec(contractSize: 1.0, pointValue: 1.0) // 1 share (ETF) or 1 CFD contract = $1/pt default, editable
        case .crypto, .stocks:
            return InstrumentContractSpec(contractSize: 1.0, pointValue: 1.0)
        }
    }
}

public struct PositionSizeInput: Codable, Sendable, Equatable, Hashable {
    public let symbol: String
    public let marketClass: MarketClass
    public let entryPrice: Double
    public let stopLossPrice: Double
    public let tp1Price: Double?
    public let accountBalance: Double
    public let riskPercent: Double
    public let accountCurrency: AccountCurrency
    /// Manual conversion rate: `1 USD = usdToAccountRate <AccountCurrency>` (always `1.0` when `accountCurrency == .usd`).
    public let usdToAccountRate: Double
    public let quoteToUSDRate: Double?
    public let contractSpec: InstrumentContractSpec
    /// Distinguishes US cash equity ETFs (`SPY`, `QQQ`, `IWM`, etc.) from 23/5 index CFDs (`US500`, `NAS100`).
    public let isCashEquityETF: Bool
    /// Optional Take Profit 2 target price for blended 2-leg sizing telemetry.
    public let tp2Price: Double?
    /// Fraction of position scaled out at TP1 when TP2 is enabled (`0.0...1.0`, default `0.50`).
    public let tp1AllocationFraction: Double

    public init(
        symbol: String,
        marketClass: MarketClass,
        entryPrice: Double,
        stopLossPrice: Double,
        tp1Price: Double? = nil,
        accountBalance: Double,
        riskPercent: Double,
        accountCurrency: AccountCurrency = .usd,
        usdToAccountRate: Double = 1.0,
        quoteToUSDRate: Double? = nil,
        contractSpec: InstrumentContractSpec? = nil,
        isCashEquityETF: Bool? = nil,
        tp2Price: Double? = nil,
        tp1AllocationFraction: Double = 0.50
    ) {
        self.symbol = symbol
        self.marketClass = marketClass
        self.entryPrice = entryPrice
        self.stopLossPrice = stopLossPrice
        self.tp1Price = tp1Price
        self.accountBalance = accountBalance
        self.riskPercent = riskPercent
        self.accountCurrency = accountCurrency
        self.usdToAccountRate = usdToAccountRate
        self.quoteToUSDRate = quoteToUSDRate
        self.contractSpec = contractSpec ?? InstrumentContractSpec.defaultSpec(for: symbol, marketClass: marketClass)
        self.isCashEquityETF = isCashEquityETF ?? (WatchlistDefaults.descriptor(for: symbol)?.isCashEquityETF ?? false)
        self.tp2Price = tp2Price
        self.tp1AllocationFraction = tp1AllocationFraction.isFinite ? min(1.0, max(0.0, tp1AllocationFraction)) : 0.50
    }

    private enum CodingKeys: String, CodingKey {
        case symbol, marketClass, entryPrice, stopLossPrice, tp1Price
        case accountBalance, riskPercent, accountCurrency, usdToAccountRate
        case quoteToUSDRate, contractSpec, isCashEquityETF
        case tp2Price, tp1AllocationFraction
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let sym = try c.decode(String.self, forKey: .symbol)
        let mc = try c.decode(MarketClass.self, forKey: .marketClass)
        symbol = sym
        marketClass = mc
        entryPrice = try c.decode(Double.self, forKey: .entryPrice)
        stopLossPrice = try c.decode(Double.self, forKey: .stopLossPrice)
        tp1Price = try c.decodeIfPresent(Double.self, forKey: .tp1Price)
        accountBalance = try c.decode(Double.self, forKey: .accountBalance)
        riskPercent = try c.decode(Double.self, forKey: .riskPercent)
        accountCurrency = try c.decode(AccountCurrency.self, forKey: .accountCurrency)
        usdToAccountRate = try c.decode(Double.self, forKey: .usdToAccountRate)
        quoteToUSDRate = try c.decodeIfPresent(Double.self, forKey: .quoteToUSDRate)
        contractSpec = try c.decode(InstrumentContractSpec.self, forKey: .contractSpec)
        isCashEquityETF = (try? c.decodeIfPresent(Bool.self, forKey: .isCashEquityETF))
            ?? (WatchlistDefaults.descriptor(for: sym)?.isCashEquityETF ?? false)
        tp2Price = try c.decodeIfPresent(Double.self, forKey: .tp2Price)
        let rawFrac = (try? c.decodeIfPresent(Double.self, forKey: .tp1AllocationFraction)) ?? 0.50
        tp1AllocationFraction = rawFrac.isFinite ? min(1.0, max(0.0, rawFrac)) : 0.50
    }
}

/// Deterministic two-leg TP1 / TP2 position sizing breakdown with blended R:R, breakeven lock-in,
/// notional leverage estimate, and a 1-tap read-only copyable sizing plan.
public struct MultiTargetSizingPlan: Codable, Sendable, Equatable, Hashable {
    public let tp1AllocationFraction: Double
    public let tp2AllocationFraction: Double
    public let tp1Quantity: Double
    public let tp2Quantity: Double
    public let tp1SecondaryQuantity: Double?
    public let tp2SecondaryQuantity: Double?
    public let tp1RiskReward: Double
    public let tp2RiskReward: Double?
    public let blendedRiskReward: Double
    public let tp1ProfitAccount: Double
    public let tp2ProfitAccount: Double?
    public let totalBlendedProfitAccount: Double
    public let breakevenStopPrice: Double
    public let lockedProfitAtBreakevenAccount: Double
    public let estimatedLeverage: Double?
    public let copyableSummaryText: String

    public init(
        tp1AllocationFraction: Double,
        tp2AllocationFraction: Double,
        tp1Quantity: Double,
        tp2Quantity: Double,
        tp1SecondaryQuantity: Double? = nil,
        tp2SecondaryQuantity: Double? = nil,
        tp1RiskReward: Double,
        tp2RiskReward: Double? = nil,
        blendedRiskReward: Double,
        tp1ProfitAccount: Double,
        tp2ProfitAccount: Double? = nil,
        totalBlendedProfitAccount: Double,
        breakevenStopPrice: Double,
        lockedProfitAtBreakevenAccount: Double,
        estimatedLeverage: Double? = nil,
        copyableSummaryText: String
    ) {
        self.tp1AllocationFraction = tp1AllocationFraction.isFinite ? min(1.0, max(0.0, tp1AllocationFraction)) : 0.50
        self.tp2AllocationFraction = tp2AllocationFraction.isFinite ? min(1.0, max(0.0, tp2AllocationFraction)) : 0.50
        self.tp1Quantity = tp1Quantity.isFinite ? max(0.0, tp1Quantity) : 0.0
        self.tp2Quantity = tp2Quantity.isFinite ? max(0.0, tp2Quantity) : 0.0
        self.tp1SecondaryQuantity = (tp1SecondaryQuantity?.isFinite == true) ? max(0.0, tp1SecondaryQuantity!) : nil
        self.tp2SecondaryQuantity = (tp2SecondaryQuantity?.isFinite == true) ? max(0.0, tp2SecondaryQuantity!) : nil
        self.tp1RiskReward = tp1RiskReward.isFinite ? max(0.0, tp1RiskReward) : 0.0
        self.tp2RiskReward = (tp2RiskReward?.isFinite == true) ? max(0.0, tp2RiskReward!) : nil
        self.blendedRiskReward = blendedRiskReward.isFinite ? max(0.0, blendedRiskReward) : 0.0
        self.tp1ProfitAccount = tp1ProfitAccount.isFinite ? max(0.0, tp1ProfitAccount) : 0.0
        self.tp2ProfitAccount = (tp2ProfitAccount?.isFinite == true) ? max(0.0, tp2ProfitAccount!) : nil
        self.totalBlendedProfitAccount = totalBlendedProfitAccount.isFinite ? max(0.0, totalBlendedProfitAccount) : 0.0
        self.breakevenStopPrice = breakevenStopPrice.isFinite ? breakevenStopPrice : 0.0
        self.lockedProfitAtBreakevenAccount = lockedProfitAtBreakevenAccount.isFinite ? max(0.0, lockedProfitAtBreakevenAccount) : 0.0
        self.estimatedLeverage = (estimatedLeverage?.isFinite == true && estimatedLeverage! >= 0) ? estimatedLeverage : nil
        self.copyableSummaryText = copyableSummaryText
    }
}

public struct PositionSizeResult: Codable, Sendable, Equatable, Hashable {
    public let riskAmountAccount: Double
    public let riskAmountUSD: Double
    public let stopDistancePrice: Double
    public let stopDistancePips: Double?
    public let primaryQuantity: Double
    public let primaryUnitLabel: String
    public let secondaryQuantity: Double?
    public let secondaryUnitLabel: String?
    public let estimatedNotionalUSD: Double
    public let estimatedReward1Account: Double?
    public let formulaSummary: String
    public let disclaimer: String
    /// `true` when sizing an FX cross or non-USD crypto pair without a supplied `quoteToUSDRate`.
    public let requiresQuoteToUSDRate: Bool
    /// Explicit warning when a fallback quote-to-USD conversion estimate had to be used.
    public let quoteRateWarning: String?
    /// Optional multi-target sizing split when `tp1Price` (and optional `tp2Price`) is valid.
    public let multiTargetPlan: MultiTargetSizingPlan?
    /// Estimated effective notional leverage (`estimatedNotionalUSD / accountBalanceUSD`).
    public let estimatedLeverage: Double?

    public init(
        riskAmountAccount: Double,
        riskAmountUSD: Double,
        stopDistancePrice: Double,
        stopDistancePips: Double?,
        primaryQuantity: Double,
        primaryUnitLabel: String,
        secondaryQuantity: Double?,
        secondaryUnitLabel: String?,
        estimatedNotionalUSD: Double,
        estimatedReward1Account: Double?,
        formulaSummary: String,
        disclaimer: String,
        requiresQuoteToUSDRate: Bool = false,
        quoteRateWarning: String? = nil,
        multiTargetPlan: MultiTargetSizingPlan? = nil,
        estimatedLeverage: Double? = nil
    ) {
        self.riskAmountAccount = riskAmountAccount
        self.riskAmountUSD = riskAmountUSD
        self.stopDistancePrice = stopDistancePrice
        self.stopDistancePips = stopDistancePips
        self.primaryQuantity = primaryQuantity
        self.primaryUnitLabel = primaryUnitLabel
        self.secondaryQuantity = secondaryQuantity
        self.secondaryUnitLabel = secondaryUnitLabel
        self.estimatedNotionalUSD = estimatedNotionalUSD
        self.estimatedReward1Account = estimatedReward1Account
        self.formulaSummary = formulaSummary
        self.disclaimer = disclaimer
        self.requiresQuoteToUSDRate = requiresQuoteToUSDRate
        self.quoteRateWarning = quoteRateWarning
        self.multiTargetPlan = multiTargetPlan
        self.estimatedLeverage = (estimatedLeverage?.isFinite == true && estimatedLeverage! >= 0) ? estimatedLeverage : nil
    }

    private enum CodingKeys: String, CodingKey {
        case riskAmountAccount, riskAmountUSD, stopDistancePrice, stopDistancePips
        case primaryQuantity, primaryUnitLabel, secondaryQuantity, secondaryUnitLabel
        case estimatedNotionalUSD, estimatedReward1Account, formulaSummary, disclaimer
        case requiresQuoteToUSDRate, quoteRateWarning
        case multiTargetPlan, estimatedLeverage
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        riskAmountAccount = try c.decode(Double.self, forKey: .riskAmountAccount)
        riskAmountUSD = try c.decode(Double.self, forKey: .riskAmountUSD)
        stopDistancePrice = try c.decode(Double.self, forKey: .stopDistancePrice)
        stopDistancePips = try c.decodeIfPresent(Double.self, forKey: .stopDistancePips)
        primaryQuantity = try c.decode(Double.self, forKey: .primaryQuantity)
        primaryUnitLabel = try c.decode(String.self, forKey: .primaryUnitLabel)
        secondaryQuantity = try c.decodeIfPresent(Double.self, forKey: .secondaryQuantity)
        secondaryUnitLabel = try c.decodeIfPresent(String.self, forKey: .secondaryUnitLabel)
        estimatedNotionalUSD = try c.decode(Double.self, forKey: .estimatedNotionalUSD)
        estimatedReward1Account = try c.decodeIfPresent(Double.self, forKey: .estimatedReward1Account)
        formulaSummary = try c.decode(String.self, forKey: .formulaSummary)
        disclaimer = try c.decode(String.self, forKey: .disclaimer)
        requiresQuoteToUSDRate = (try? c.decodeIfPresent(Bool.self, forKey: .requiresQuoteToUSDRate)) ?? false
        quoteRateWarning = try c.decodeIfPresent(String.self, forKey: .quoteRateWarning)
        multiTargetPlan = try c.decodeIfPresent(MultiTargetSizingPlan.self, forKey: .multiTargetPlan)
        let rawLev = try c.decodeIfPresent(Double.self, forKey: .estimatedLeverage)
        estimatedLeverage = (rawLev?.isFinite == true && rawLev! >= 0) ? rawLev : nil
    }
}

/// Pure-Swift deterministic position sizing engine supporting USD natively plus manual conversion rate
/// for non-USD accounts across FX (pip-based), Metals (`100 oz/lot`), Crypto, US Stocks/ETFs, and editable Index CFDs.
public enum PositionSizeCalculator {
    public static let standardDisclaimer = "Estimate only — verify contract specifications, pip value, margin, and fees with your broker before placing any order."

    public static func calculate(_ input: PositionSizeInput) -> PositionSizeResult? {
        guard input.accountBalance.isFinite, input.accountBalance > 0,
              input.riskPercent.isFinite, input.riskPercent > 0, input.riskPercent <= 100.0,
              input.entryPrice.isFinite, input.entryPrice > 0,
              input.stopLossPrice.isFinite, input.stopLossPrice > 0,
              input.contractSpec.contractSize.isFinite, input.contractSpec.contractSize > 0,
              input.contractSpec.pointValue.isFinite, input.contractSpec.pointValue > 0,
              (input.accountCurrency == .usd || (input.usdToAccountRate.isFinite && input.usdToAccountRate > 0))
        else { return nil }

        let stopDist = abs(input.entryPrice - input.stopLossPrice)
        guard stopDist.isFinite, stopDist > 1e-12 else { return nil }

        let riskAccount = input.accountBalance * (input.riskPercent / 100.0)
        let fxRate: Double = (input.accountCurrency == .usd) ? 1.0 : input.usdToAccountRate
        let riskUSD = riskAccount / fxRate
        guard riskAccount.isFinite, riskUSD.isFinite, riskUSD > 0 else { return nil }

        let isLong = input.entryPrice > input.stopLossPrice
        let reward1Account: Double? = input.tp1Price.flatMap { tp1 in
            guard tp1.isFinite, tp1 > 0, isLong ? (tp1 > input.entryPrice) : (tp1 < input.entryPrice) else { return nil }
            let rr = abs(tp1 - input.entryPrice) / stopDist
            let val = riskAccount * rr
            return val.isFinite ? val : nil
        }

        let upper = input.symbol.uppercased()
        let spec = input.contractSpec

        let baseResult: PositionSizeResult
        switch input.marketClass {
        case .forex:
            let pipSize = upper.contains("JPY") ? 0.01 : 0.0001
            let stopPips = stopDist / pipSize
            let lotUnits = max(spec.contractSize, 1.0)
            let pipValueUSD: Double
            let note: String
            var requiresQuoteRate = false
            var quoteWarn: String? = nil
            let providedQuoteToUSD = input.quoteToUSDRate.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }

            if upper.hasSuffix("/USD") || (upper.hasSuffix("USD") && !upper.hasPrefix("USD")) {
                pipValueUSD = lotUnits * pipSize
                note = "Quote USD (\(String(format: "$%.2f", pipValueUSD))/pip per lot)"
            } else if upper.hasPrefix("USD/") || upper.hasPrefix("USD") {
                pipValueUSD = (lotUnits * pipSize) / input.entryPrice
                note = "Base USD (\(String(format: "$%.2f", pipValueUSD))/pip per lot @ entry)"
            } else {
                let quoteToUSD: Double
                if let supplied = providedQuoteToUSD {
                    quoteToUSD = supplied
                    note = "Cross pair (\(String(format: "$%.2f", (lotUnits * pipSize) * supplied))/pip per lot)"
                } else {
                    requiresQuoteRate = true
                    let quoteCcy: String = {
                        let parts = upper.split(separator: "/")
                        if parts.count == 2 { return String(parts[1]) }
                        return upper.count >= 6 ? String(upper.suffix(3)) : "QUOTE"
                    }()
                    quoteToUSD = upper.contains("JPY") ? (1.0 / 150.0) : 1.0
                    quoteWarn = "Missing \(quoteCcy)/USD rate — enter live conversion rate for exact cross-pair lot sizing."
                    note = "Cross pair approx. (\(String(format: "$%.2f", (lotUnits * pipSize) * quoteToUSD))/pip per lot — \(quoteCcy)/USD required)"
                }
                pipValueUSD = (lotUnits * pipSize) * quoteToUSD
            }
            let lots = riskUSD / max(stopPips * pipValueUSD, 1e-12)
            let units = lots * lotUnits
            let notionalUSD: Double
            if upper.hasPrefix("USD") {
                notionalUSD = units
            } else if upper.hasSuffix("/USD") || (upper.hasSuffix("USD") && !upper.hasPrefix("USD")) {
                notionalUSD = units * input.entryPrice
            } else {
                let quoteToUSD = providedQuoteToUSD ?? (upper.contains("JPY") ? (1.0 / 150.0) : 1.0)
                notionalUSD = units * input.entryPrice * quoteToUSD
            }
            guard stopPips.isFinite, lots.isFinite, units.isFinite, notionalUSD.isFinite else { return nil }
            baseResult = PositionSizeResult(
                riskAmountAccount: riskAccount,
                riskAmountUSD: riskUSD,
                stopDistancePrice: stopDist,
                stopDistancePips: stopPips,
                primaryQuantity: lots,
                primaryUnitLabel: "Standard Lots",
                secondaryQuantity: units,
                secondaryUnitLabel: "Units",
                estimatedNotionalUSD: notionalUSD,
                estimatedReward1Account: reward1Account,
                formulaSummary: "\(String(format: "%.1f", stopPips)) pips · \(note)",
                disclaimer: standardDisclaimer,
                requiresQuoteToUSDRate: requiresQuoteRate,
                quoteRateWarning: quoteWarn
            )

        case .metals:
            let ozPerLot = max(spec.contractSize, 1.0)
            let pointVal = max(spec.pointValue, 1e-6)
            let dollarPerLotPerDollar = ozPerLot * pointVal
            let lots = riskUSD / max(stopDist * dollarPerLotPerDollar, 1e-12)
            let ounces = lots * ozPerLot
            let notionalUSD = lots * dollarPerLotPerDollar * input.entryPrice
            guard lots.isFinite, ounces.isFinite, notionalUSD.isFinite else { return nil }
            baseResult = PositionSizeResult(
                riskAmountAccount: riskAccount,
                riskAmountUSD: riskUSD,
                stopDistancePrice: stopDist,
                stopDistancePips: nil,
                primaryQuantity: lots,
                primaryUnitLabel: "Lots (\(Int(ozPerLot.rounded())) oz)",
                secondaryQuantity: ounces,
                secondaryUnitLabel: "Troy Oz",
                estimatedNotionalUSD: notionalUSD,
                estimatedReward1Account: reward1Account,
                formulaSummary: "Risk $\(String(format: "%.2f", riskUSD)) ÷ $\(String(format: "%.2f", stopDist * pointVal))/oz · \(Int(ozPerLot.rounded())) oz/lot",
                disclaimer: standardDisclaimer
            )

        case .indices:
            if input.isCashEquityETF {
                let shares = riskUSD / stopDist
                let notionalUSD = shares * input.entryPrice
                guard shares.isFinite, notionalUSD.isFinite else { return nil }
                baseResult = PositionSizeResult(
                    riskAmountAccount: riskAccount,
                    riskAmountUSD: riskUSD,
                    stopDistancePrice: stopDist,
                    stopDistancePips: nil,
                    primaryQuantity: shares,
                    primaryUnitLabel: "Shares",
                    secondaryQuantity: nil,
                    secondaryUnitLabel: nil,
                    estimatedNotionalUSD: notionalUSD,
                    estimatedReward1Account: reward1Account,
                    formulaSummary: "Risk $\(String(format: "%.2f", riskUSD)) ÷ $\(String(format: "%.2f", stopDist))/share",
                    disclaimer: standardDisclaimer
                )
            } else {
                let dollarPerPoint = max(spec.contractSize, 1e-6) * max(spec.pointValue, 1e-6)
                let contracts = riskUSD / max(stopDist * dollarPerPoint, 1e-12)
                let notionalUSD = contracts * input.entryPrice * dollarPerPoint
                guard contracts.isFinite, notionalUSD.isFinite else { return nil }
                baseResult = PositionSizeResult(
                    riskAmountAccount: riskAccount,
                    riskAmountUSD: riskUSD,
                    stopDistancePrice: stopDist,
                    stopDistancePips: nil,
                    primaryQuantity: contracts,
                    primaryUnitLabel: "Contracts",
                    secondaryQuantity: nil,
                    secondaryUnitLabel: nil,
                    estimatedNotionalUSD: notionalUSD,
                    estimatedReward1Account: reward1Account,
                    formulaSummary: "\(String(format: "%.1f", stopDist)) pts × $\(String(format: "%.2f", dollarPerPoint))/pt/contract",
                    disclaimer: standardDisclaimer
                )
            }

        case .crypto:
            let parts = upper.split(separator: "/")
            let baseTicker = parts.first.map(String.init) ?? upper
            let quoteTicker = parts.count == 2 ? String(parts[1]) : "USD"
            let usdQuotes: Set<String> = ["USD", "USDT", "USDC", "BUSD", "FDUSD", "DAI"]
            let isUSDQuoted = usdQuotes.contains(quoteTicker)

            let quoteToUSD: Double
            var requiresQuoteRate = false
            var quoteWarn: String? = nil
            if isUSDQuoted {
                quoteToUSD = 1.0
            } else if let supplied = input.quoteToUSDRate, supplied.isFinite, supplied > 0 {
                quoteToUSD = supplied
            } else {
                quoteToUSD = 1.0
                requiresQuoteRate = true
                quoteWarn = "Missing \(quoteTicker)/USD rate — enter live \(quoteTicker)/USD price for exact non-USD crypto sizing."
            }

            let stopDistUSD = stopDist * quoteToUSD
            guard stopDistUSD.isFinite, stopDistUSD > 1e-12 else { return nil }
            let units = riskUSD / stopDistUSD
            let notionalUSD = units * input.entryPrice * quoteToUSD
            guard units.isFinite, notionalUSD.isFinite else { return nil }
            baseResult = PositionSizeResult(
                riskAmountAccount: riskAccount,
                riskAmountUSD: riskUSD,
                stopDistancePrice: stopDist,
                stopDistancePips: nil,
                primaryQuantity: units,
                primaryUnitLabel: baseTicker,
                secondaryQuantity: nil,
                secondaryUnitLabel: nil,
                estimatedNotionalUSD: notionalUSD,
                estimatedReward1Account: reward1Account,
                formulaSummary: "Risk $\(String(format: "%.2f", riskUSD)) ÷ $\(String(format: "%.4f", stopDistUSD))/\(baseTicker)",
                disclaimer: standardDisclaimer,
                requiresQuoteToUSDRate: requiresQuoteRate,
                quoteRateWarning: quoteWarn
            )

        case .stocks:
            let shares = riskUSD / stopDist
            let notionalUSD = shares * input.entryPrice
            guard shares.isFinite, notionalUSD.isFinite else { return nil }
            baseResult = PositionSizeResult(
                riskAmountAccount: riskAccount,
                riskAmountUSD: riskUSD,
                stopDistancePrice: stopDist,
                stopDistancePips: nil,
                primaryQuantity: shares,
                primaryUnitLabel: "Shares",
                secondaryQuantity: nil,
                secondaryUnitLabel: nil,
                estimatedNotionalUSD: notionalUSD,
                estimatedReward1Account: reward1Account,
                formulaSummary: "Risk $\(String(format: "%.2f", riskUSD)) ÷ $\(String(format: "%.2f", stopDist))/share",
                disclaimer: standardDisclaimer
            )
        }

        let balanceUSD = input.accountBalance / fxRate
        let leverage: Double? = (balanceUSD.isFinite && balanceUSD > 1e-12 && baseResult.estimatedNotionalUSD.isFinite && baseResult.estimatedNotionalUSD >= 0)
            ? (baseResult.estimatedNotionalUSD / balanceUSD)
            : nil
        let plan = buildMultiTargetPlan(
            input: input,
            result: baseResult,
            tp1AllocationFraction: input.tp1AllocationFraction
        )

        return PositionSizeResult(
            riskAmountAccount: baseResult.riskAmountAccount,
            riskAmountUSD: baseResult.riskAmountUSD,
            stopDistancePrice: baseResult.stopDistancePrice,
            stopDistancePips: baseResult.stopDistancePips,
            primaryQuantity: baseResult.primaryQuantity,
            primaryUnitLabel: baseResult.primaryUnitLabel,
            secondaryQuantity: baseResult.secondaryQuantity,
            secondaryUnitLabel: baseResult.secondaryUnitLabel,
            estimatedNotionalUSD: baseResult.estimatedNotionalUSD,
            estimatedReward1Account: baseResult.estimatedReward1Account,
            formulaSummary: baseResult.formulaSummary,
            disclaimer: baseResult.disclaimer,
            requiresQuoteToUSDRate: baseResult.requiresQuoteToUSDRate,
            quoteRateWarning: baseResult.quoteRateWarning,
            multiTargetPlan: plan,
            estimatedLeverage: leverage
        )
    }

    /// Builds a deterministic two-leg TP1 / TP2 sizing plan with blended R:R, breakeven lock-in,
    /// estimated leverage, and a copyable read-only summary. Returns `nil` if `tp1Price` is absent or invalid.
    public static func buildMultiTargetPlan(
        input: PositionSizeInput,
        result: PositionSizeResult,
        tp1AllocationFraction: Double? = nil
    ) -> MultiTargetSizingPlan? {
        guard let tp1 = input.tp1Price,
              tp1.isFinite, tp1 > 0,
              input.entryPrice.isFinite, input.entryPrice > 0,
              input.stopLossPrice.isFinite, input.stopLossPrice > 0
        else { return nil }

        let stopDist = abs(input.entryPrice - input.stopLossPrice)
        guard stopDist.isFinite, stopDist > 1e-12 else { return nil }

        let isLong = input.entryPrice > input.stopLossPrice
        guard isLong ? (tp1 > input.entryPrice) : (tp1 < input.entryPrice) else { return nil }

        let tp1RR = abs(tp1 - input.entryPrice) / stopDist
        guard tp1RR.isFinite, tp1RR > 0 else { return nil }

        let validTP2: Double? = input.tp2Price.flatMap { tp2 in
            guard tp2.isFinite, tp2 > 0 else { return nil }
            let beyondTP1 = isLong ? (tp2 > tp1 + 1e-12) : (tp2 < tp1 - 1e-12)
            return beyondTP1 ? tp2 : nil
        }

        let requestedFrac = tp1AllocationFraction ?? input.tp1AllocationFraction
        let clampedRequested = requestedFrac.isFinite ? min(1.0, max(0.0, requestedFrac)) : 0.50

        let tp1Frac: Double
        let tp2Frac: Double
        let tp2RR: Double?
        if let tp2 = validTP2 {
            let rr2 = abs(tp2 - input.entryPrice) / stopDist
            guard rr2.isFinite, rr2 > 0 else { return nil }
            tp1Frac = clampedRequested
            tp2Frac = 1.0 - tp1Frac
            tp2RR = rr2
        } else {
            tp1Frac = 1.0
            tp2Frac = 0.0
            tp2RR = nil
        }

        let tp1Qty = result.primaryQuantity * tp1Frac
        let tp2Qty = result.primaryQuantity * tp2Frac
        let tp1Sec = result.secondaryQuantity.map { $0 * tp1Frac }
        let tp2Sec = result.secondaryQuantity.map { $0 * tp2Frac }

        let tp1Profit = result.riskAmountAccount * tp1RR * tp1Frac
        let tp2Profit: Double? = tp2RR.map { result.riskAmountAccount * $0 * tp2Frac }
        let blendedRR = tp1Frac * tp1RR + tp2Frac * (tp2RR ?? tp1RR)
        let totalProfit = tp1Profit + (tp2Profit ?? 0.0)
        let breakevenPrice = input.entryPrice
        let lockedAtBE = tp1Profit

        let fxRate: Double = (input.accountCurrency == .usd) ? 1.0 : input.usdToAccountRate
        let balanceUSD = (fxRate.isFinite && fxRate > 0) ? (input.accountBalance / fxRate) : 0.0
        let leverage: Double? = (balanceUSD.isFinite && balanceUSD > 1e-12 && result.estimatedNotionalUSD.isFinite && result.estimatedNotionalUSD >= 0)
            ? (result.estimatedNotionalUSD / balanceUSD)
            : nil

        let ccyPrefix = input.accountCurrency.symbolPrefix
        let prec = ChartPricePrecision.resolve(symbol: input.symbol, marketClass: input.marketClass, referencePrice: input.entryPrice)
        let dirLabel = isLong ? "LONG" : "SHORT"
        let qtyFormat: String = (result.primaryQuantity >= 100.0) ? "%.2f" : "%.4f"
        var lines: [String] = [
            "CONFLUENCE SIZING PLAN (READ-ONLY) | \(input.symbol) \(dirLabel)",
            "Risk: \(ccyPrefix)\(String(format: "%.2f", result.riskAmountAccount)) (\(String(format: "%.2f%%", input.riskPercent)) of \(ccyPrefix)\(String(format: "%.2f", input.accountBalance)))",
            "Total Size: \(String(format: qtyFormat, result.primaryQuantity)) \(result.primaryUnitLabel) (Notional $\(String(format: "%.0f", result.estimatedNotionalUSD))\(leverage.map { " · \(String(format: "%.2fx", $0)) lev" } ?? ""))",
            "Entry: \(prec.format(input.entryPrice)) | Stop Loss: \(prec.format(input.stopLossPrice))",
            "Leg 1 (TP1 \(Int((tp1Frac * 100.0).rounded()))%): \(String(format: qtyFormat, tp1Qty)) \(result.primaryUnitLabel) @ \(prec.format(tp1)) -> +\(ccyPrefix)\(String(format: "%.2f", tp1Profit)) (1:\(String(format: "%.2f", tp1RR)))"
        ]
        if let tp2 = validTP2, let rr2 = tp2RR, let p2 = tp2Profit {
            lines.append("Leg 2 (TP2 \(Int((tp2Frac * 100.0).rounded()))%): \(String(format: qtyFormat, tp2Qty)) \(result.primaryUnitLabel) @ \(prec.format(tp2)) -> +\(ccyPrefix)\(String(format: "%.2f", p2)) (1:\(String(format: "%.2f", rr2)))")
            lines.append("Blended Target: +\(ccyPrefix)\(String(format: "%.2f", totalProfit)) (Blended R:R 1:\(String(format: "%.2f", blendedRR))) | BE Stop: \(prec.format(breakevenPrice)) (Locks +\(ccyPrefix)\(String(format: "%.2f", lockedAtBE)))")
        }
        lines.append(standardDisclaimer)

        return MultiTargetSizingPlan(
            tp1AllocationFraction: tp1Frac,
            tp2AllocationFraction: tp2Frac,
            tp1Quantity: tp1Qty,
            tp2Quantity: tp2Qty,
            tp1SecondaryQuantity: tp1Sec,
            tp2SecondaryQuantity: tp2Sec,
            tp1RiskReward: tp1RR,
            tp2RiskReward: tp2RR,
            blendedRiskReward: blendedRR,
            tp1ProfitAccount: tp1Profit,
            tp2ProfitAccount: tp2Profit,
            totalBlendedProfitAccount: totalProfit,
            breakevenStopPrice: breakevenPrice,
            lockedProfitAtBreakevenAccount: lockedAtBE,
            estimatedLeverage: leverage,
            copyableSummaryText: lines.joined(separator: "\n")
        )
    }
}

/// Locale-aware numeric input parser (Foundation-only) shared across Position Size Calculator
/// and Broker Price Offsets so comma-decimal keyboards never strip 3-decimal fractional values by 1,000x.
public enum LocaleDecimalParser {
    public static func parse(_ raw: String, locale: Locale = .current) -> Double? {
        var s = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "\u{00A0}", with: "")
            .replacingOccurrences(of: "\u{202F}", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "'")
        guard !s.isEmpty else { return nil }

        // Preserve optional leading sign (+ or -) for negative broker price offsets
        var signPrefix = ""
        if s.hasPrefix("-") || s.hasPrefix("+") {
            signPrefix = String(s.removeFirst())
        }
        guard !s.isEmpty, s.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == "." || $0 == "," || $0 == "'") }) else {
            return nil
        }

        func isValidThousandsGrouping(_ parts: [Substring]) -> Bool {
            guard parts.count >= 2,
                  (1...3).contains(parts[0].count),
                  parts[0].first != Character("0"),
                  parts[0].allSatisfy(\.isNumber),
                  parts.dropFirst().allSatisfy({ $0.count == 3 && $0.allSatisfy(\.isNumber) })
            else { return false }
            return true
        }

        let localeDec = locale.decimalSeparator ?? "."
        let localeGroup = locale.groupingSeparator ?? (localeDec == "," ? "." : ",")

        let hasApostrophe = s.contains("'")
        let hasComma = s.contains(",")
        let hasDot = s.contains(".")
        let normalized: String

        if hasApostrophe {
            // Swiss/Liechtenstein apostrophe grouping (e.g. "1'250.50", "1’250.50", "1'250'000").
            // Reject ambiguous mixed comma+dot alongside apostrophes, and validate strict 3-digit integer grouping.
            guard !(hasComma && hasDot) else { return nil }
            if hasDot || hasComma {
                let decimalSep: Character = hasDot ? "." : ","
                let decParts = s.split(separator: decimalSep, omittingEmptySubsequences: false)
                guard decParts.count == 2,
                      !decParts[1].isEmpty,
                      decParts[1].allSatisfy(\.isNumber)
                else { return nil }
                let grpParts = decParts[0].split(separator: "'", omittingEmptySubsequences: false)
                guard isValidThousandsGrouping(grpParts) else { return nil }
                normalized = "\(grpParts.joined()).\(decParts[1])"
            } else {
                let grpParts = s.split(separator: "'", omittingEmptySubsequences: false)
                guard isValidThousandsGrouping(grpParts) else { return nil }
                normalized = grpParts.joined()
            }
        } else if hasComma && hasDot {
            guard let lastComma = s.lastIndex(of: ","), let lastDot = s.lastIndex(of: ".") else {
                return nil
            }
            let decimalSep: Character = (lastComma > lastDot) ? "," : "."
            let groupSep: Character = (decimalSep == ",") ? "." : ","
            let decParts = s.split(separator: decimalSep, omittingEmptySubsequences: false)
            guard decParts.count == 2, !decParts[1].isEmpty, decParts[1].allSatisfy(\.isNumber) else {
                return nil
            }
            let grpParts = decParts[0].split(separator: groupSep, omittingEmptySubsequences: false)
            guard isValidThousandsGrouping(grpParts) else { return nil }
            normalized = "\(grpParts.joined()).\(decParts[1])"
        } else if hasComma || hasDot {
            let sep: Character = hasComma ? "," : "."
            let parts = s.split(separator: sep, omittingEmptySubsequences: false)
            if parts.count > 2 {
                // Reject multiple dots whenever '.' is the locale's decimal separator or not its grouping separator
                // (prevents en_US/de_CH/fr_FR double-dot typos like "1.085.000" while keeping de_DE "1.234.567"
                // and international comma-grouped millions like "1,000,000" / "1,234,567").
                if sep == "." && (String(sep) == localeDec || String(sep) != localeGroup) {
                    return nil
                }
                guard isValidThousandsGrouping(parts) else { return nil } // rejects "100.50.2", "1,23,456"
                normalized = parts.joined()
            } else {
                // 2 parts: treat as thousands ONLY when sep explicitly matches locale.groupingSeparator
                // (prevents 1,000x misparse in fr_FR "150.250" and de_CH "1,250" where grouping is NNBSP / apostrophe).
                let sepIsGrouping = (String(sep) == localeGroup) && (String(sep) != localeDec)
                if sepIsGrouping && isValidThousandsGrouping(parts) {
                    normalized = parts.joined() // "10.000" in de_DE -> 10000; "10,000" in en_US -> 10000
                } else {
                    guard parts.count == 2, !parts[1].isEmpty else { return nil }
                    normalized = "\(parts[0]).\(parts[1])" // "1,5" -> 1.5; "150.250" in fr_FR -> 150.25; "0.001" -> 0.001
                }
            }
        } else {
            normalized = s
        }

        guard let value = Double(signPrefix + normalized), value.isFinite else { return nil }
        return value
    }
}

