import Foundation

public enum MarketClass: String, Codable, Sendable, CaseIterable, Hashable {
    case crypto
    case forex
    case metals
    case indices
    case stocks

    public var displayName: String {
        switch self {
        case .crypto: return "Crypto"
        case .forex: return "Forex"
        case .metals: return "Gold"
        case .indices: return "Indices"
        case .stocks: return "Stocks"
        }
    }

    public var is24x7: Bool {
        self == .crypto
    }

    /// Typical round-trip fee + slippage estimate in basis points for walk-forward realism.
    public var defaultRoundTripCostBps: Double {
        switch self {
        case .crypto: return 15.0
        case .forex: return 2.5
        case .metals: return 4.0
        case .indices: return 3.0
        case .stocks: return 3.0
        }
    }

    public var defaultMaxStopLossPercent: Double {
        switch self {
        case .crypto, .stocks: return 3.0
        case .forex, .metals, .indices: return 1.5
        }
    }

    /// True for OTC feeds where reliable centralized exchange volume is unavailable.
    public var isOTCVolumeUnavailable: Bool {
        switch self {
        case .forex, .metals: return true
        case .crypto, .indices, .stocks: return false
        }
    }
}

public enum Timeframe: String, Codable, Sendable, CaseIterable, Hashable {
    case m15 = "15m"
    case m30 = "30m"
    case h1 = "1h"
    case h4 = "4h"
    case d1 = "1d"

    public var minutes: Int {
        switch self {
        case .m15: return 15
        case .m30: return 30
        case .h1: return 60
        case .h4: return 240
        case .d1: return 1_440
        }
    }

    public var seconds: TimeInterval {
        switch self {
        case .m15: return 900
        case .m30: return 1_800
        case .h1: return 3_600
        case .h4: return 14_400
        case .d1: return 86_400
        }
    }

    public var displayLabel: String {
        switch self {
        case .m15: return "15m"
        case .m30: return "30m"
        case .h1: return "1H"
        case .h4: return "4H"
        case .d1: return "1D"
        }
    }
}

public enum TradeDirection: String, Codable, Sendable, Hashable {
    case long
    case short
    case neutral

    public var opposite: TradeDirection {
        switch self {
        case .long: return .short
        case .short: return .long
        case .neutral: return .neutral
        }
    }
}

public enum SignalCategory: String, Codable, Sendable, Hashable {
    case strongSignal = "STRONG_SIGNAL"
    case weakSignal = "WEAK_SIGNAL"
    case trapAlert = "TRAP_ALERT"
}

public enum SignalTier: String, Codable, Sendable, Hashable {
    case aPlusInstitutional
    case highConviction
    case aligned
    case weakFiltered
    case trapWarning

    public var displayName: String {
        switch self {
        case .aPlusInstitutional: return "A+ Institutional"
        case .highConviction: return "High Conviction"
        case .aligned: return "Aligned"
        case .weakFiltered: return "Weak / Filtered"
        case .trapWarning: return "Trap Warning"
        }
    }
}

public enum MarketRegime: String, Codable, Sendable, CaseIterable, Hashable {
    case trending
    case meanReverting
    case highVol
    case crisis

    public var badgeLabel: String {
        switch self {
        case .trending: return "TRENDING"
        case .meanReverting: return "MEAN REVERT"
        case .highVol: return "HIGH VOL"
        case .crisis: return "CRISIS"
        }
    }
}

public enum RiskState: String, Codable, Sendable, Hashable {
    case safe
    case nearLimit = "near_limit"
    case reduce
}

public enum KillzoneSession: String, Codable, Sendable, CaseIterable, Hashable {
    case london
    case newYork
    case londonClose
    case asian
    case nyOpen
    case usLunch
    case usRTH
    case cryptoFunding
    case offSession

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = KillzoneSession(rawValue: raw) ?? .offSession
    }

    public var displayName: String {
        switch self {
        case .london: return "London KZ"
        case .newYork: return "NY KZ"
        case .londonClose: return "London Close"
        case .asian: return "Asian"
        case .nyOpen: return "NY Open"
        case .usLunch: return "US Lunch"
        case .usRTH: return "US RTH"
        case .cryptoFunding: return "Funding Window"
        case .offSession: return "Off-Session"
        }
    }

    public var isPrimeLiquidity: Bool {
        switch self {
        case .london, .newYork, .londonClose, .nyOpen, .usRTH, .cryptoFunding:
            return true
        case .asian, .usLunch, .offSession:
            return false
        }
    }
}

public enum StrategyGroup: String, Codable, Sendable, CaseIterable, Hashable {
    case ictSmc
    case candlestick
    case trendMomentum
    case behavioralTrap
    case macroCatalyst

    public var displayName: String {
        switch self {
        case .ictSmc: return "ICT / Smart Money"
        case .candlestick: return "Candlestick Action"
        case .trendMomentum: return "EMA / RSI / ATR"
        case .behavioralTrap: return "Behavioral Trap"
        case .macroCatalyst: return "Macro Catalyst"
        }
    }
}

/// Orthogonal strategy pillar grouping used for independence gating and per-pillar capping.
public enum StrategyPillar: String, Codable, Sendable, CaseIterable, Hashable {
    case structureICT = "structure_ict"
    case priceAction = "price_action"
    case momentum = "momentum"
    case trap = "trap"
    case positioning = "positioning"
    case macro = "macro"

    public var displayName: String {
        switch self {
        case .structureICT: return "Structure / ICT"
        case .priceAction: return "Price Action"
        case .momentum: return "Momentum"
        case .trap: return "Behavioral Trap"
        case .positioning: return "Positioning"
        case .macro: return "Macro"
        }
    }
}

public struct AssetDescriptor: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { symbol }
    public let symbol: String
    public let displayName: String
    public let marketClass: MarketClass
    public let baseCurrency: String
    public let quoteCurrency: String
    public let binanceSymbol: String?
    public let okxSwapInstId: String?
    public let krakenPair: String?
    public let yahooSymbol: String?
    public let biquoteSymbol: String?
    public let cftcContractCode: String?
    public let cftcDataset: String?
    public let roundNumberStep: Double
    public let priceDecimals: Int
    public let isCashEquityETF: Bool

    public init(
        symbol: String,
        displayName: String,
        marketClass: MarketClass,
        baseCurrency: String,
        quoteCurrency: String,
        binanceSymbol: String? = nil,
        okxSwapInstId: String? = nil,
        krakenPair: String? = nil,
        yahooSymbol: String? = nil,
        biquoteSymbol: String? = nil,
        cftcContractCode: String? = nil,
        cftcDataset: String? = nil,
        roundNumberStep: Double,
        priceDecimals: Int,
        isCashEquityETF: Bool = false
    ) {
        self.symbol = symbol
        self.displayName = displayName
        self.marketClass = marketClass
        self.baseCurrency = baseCurrency
        self.quoteCurrency = quoteCurrency
        self.binanceSymbol = binanceSymbol
        self.okxSwapInstId = okxSwapInstId
        self.krakenPair = krakenPair
        self.yahooSymbol = yahooSymbol
        self.biquoteSymbol = biquoteSymbol
        self.cftcContractCode = cftcContractCode
        self.cftcDataset = cftcDataset
        self.roundNumberStep = roundNumberStep
        self.priceDecimals = priceDecimals
        self.isCashEquityETF = isCashEquityETF
    }

    private enum CodingKeys: String, CodingKey {
        case symbol, displayName, marketClass, baseCurrency, quoteCurrency
        case binanceSymbol, okxSwapInstId, krakenPair, yahooSymbol, biquoteSymbol
        case cftcContractCode, cftcDataset, roundNumberStep, priceDecimals, isCashEquityETF
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        symbol = try c.decode(String.self, forKey: .symbol)
        displayName = try c.decode(String.self, forKey: .displayName)
        marketClass = try c.decode(MarketClass.self, forKey: .marketClass)
        baseCurrency = try c.decode(String.self, forKey: .baseCurrency)
        quoteCurrency = try c.decode(String.self, forKey: .quoteCurrency)
        binanceSymbol = try c.decodeIfPresent(String.self, forKey: .binanceSymbol)
        okxSwapInstId = try c.decodeIfPresent(String.self, forKey: .okxSwapInstId)
        krakenPair = try c.decodeIfPresent(String.self, forKey: .krakenPair)
        yahooSymbol = try c.decodeIfPresent(String.self, forKey: .yahooSymbol)
        biquoteSymbol = try c.decodeIfPresent(String.self, forKey: .biquoteSymbol)
        cftcContractCode = try c.decodeIfPresent(String.self, forKey: .cftcContractCode)
        cftcDataset = try c.decodeIfPresent(String.self, forKey: .cftcDataset)
        roundNumberStep = try c.decode(Double.self, forKey: .roundNumberStep)
        priceDecimals = try c.decode(Int.self, forKey: .priceDecimals)
        isCashEquityETF = (try? c.decodeIfPresent(Bool.self, forKey: .isCashEquityETF)) ?? false
    }

    public var exposedMacroCurrencies: Set<String> {
        switch marketClass {
        case .crypto:
            return ["USD"]
        case .forex:
            return [baseCurrency, quoteCurrency]
        case .metals:
            return ["USD", "XAU"]
        case .indices, .stocks:
            return ["USD"]
        }
    }
}

public enum WatchlistDefaults {
    public static let assets: [AssetDescriptor] = [
        // Crypto
        AssetDescriptor(
            symbol: "BTC/USDT",
            displayName: "Bitcoin",
            marketClass: .crypto,
            baseCurrency: "BTC",
            quoteCurrency: "USDT",
            binanceSymbol: "BTCUSDT",
            okxSwapInstId: "BTC-USDT-SWAP",
            krakenPair: "XBTUSDT",
            yahooSymbol: "BTC-USD",
            biquoteSymbol: "BTCUSD",
            cftcContractCode: "133741",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 1_000.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "ETH/USDT",
            displayName: "Ethereum",
            marketClass: .crypto,
            baseCurrency: "ETH",
            quoteCurrency: "USDT",
            binanceSymbol: "ETHUSDT",
            okxSwapInstId: "ETH-USDT-SWAP",
            krakenPair: "ETHUSDT",
            yahooSymbol: "ETH-USD",
            biquoteSymbol: "ETHUSD",
            cftcContractCode: "146021",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 50.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "SOL/USDT",
            displayName: "Solana",
            marketClass: .crypto,
            baseCurrency: "SOL",
            quoteCurrency: "USDT",
            binanceSymbol: "SOLUSDT",
            okxSwapInstId: "SOL-USDT-SWAP",
            krakenPair: "SOLUSDT",
            yahooSymbol: "SOL-USD",
            biquoteSymbol: "SOLUSD",
            cftcContractCode: nil,
            cftcDataset: nil,
            roundNumberStep: 5.0,
            priceDecimals: 2
        ),
        // Forex
        AssetDescriptor(
            symbol: "EUR/USD",
            displayName: "Euro / US Dollar",
            marketClass: .forex,
            baseCurrency: "EUR",
            quoteCurrency: "USD",
            yahooSymbol: "EURUSD=X",
            biquoteSymbol: "EURUSD",
            cftcContractCode: "099741",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 0.0050,
            priceDecimals: 5
        ),
        AssetDescriptor(
            symbol: "GBP/USD",
            displayName: "British Pound / US Dollar",
            marketClass: .forex,
            baseCurrency: "GBP",
            quoteCurrency: "USD",
            yahooSymbol: "GBPUSD=X",
            biquoteSymbol: "GBPUSD",
            cftcContractCode: "096742",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 0.0050,
            priceDecimals: 5
        ),
        AssetDescriptor(
            symbol: "USD/JPY",
            displayName: "US Dollar / Japanese Yen",
            marketClass: .forex,
            baseCurrency: "USD",
            quoteCurrency: "JPY",
            yahooSymbol: "USDJPY=X",
            biquoteSymbol: "USDJPY",
            cftcContractCode: "097741",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 0.50,
            priceDecimals: 3
        ),
        // Gold / Metals
        AssetDescriptor(
            symbol: "XAU/USD",
            displayName: "Gold Spot / USD",
            marketClass: .metals,
            baseCurrency: "XAU",
            quoteCurrency: "USD",
            yahooSymbol: "GC=F",
            biquoteSymbol: "XAUUSD",
            cftcContractCode: "088691",
            cftcDataset: "72hh-3qpy",
            roundNumberStep: 10.0,
            priceDecimals: 2
        ),
        // Indices & Index ETFs
        AssetDescriptor(
            symbol: "US500",
            displayName: "S&P 500 Index",
            marketClass: .indices,
            baseCurrency: "SPX",
            quoteCurrency: "USD",
            yahooSymbol: "ES=F",
            biquoteSymbol: "US500",
            cftcContractCode: "13874A",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 50.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "NAS100",
            displayName: "Nasdaq 100 Index",
            marketClass: .indices,
            baseCurrency: "NDX",
            quoteCurrency: "USD",
            yahooSymbol: "NQ=F",
            biquoteSymbol: "USTEC",
            cftcContractCode: "209742",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 100.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "SPY",
            displayName: "SPDR S&P 500 ETF",
            marketClass: .indices,
            baseCurrency: "SPY",
            quoteCurrency: "USD",
            yahooSymbol: "SPY",
            biquoteSymbol: nil,
            cftcContractCode: "13874A",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 5.0,
            priceDecimals: 2,
            isCashEquityETF: true
        ),
        AssetDescriptor(
            symbol: "QQQ",
            displayName: "Invesco Nasdaq 100 ETF",
            marketClass: .indices,
            baseCurrency: "QQQ",
            quoteCurrency: "USD",
            yahooSymbol: "QQQ",
            biquoteSymbol: nil,
            cftcContractCode: "209742",
            cftcDataset: "gpe5-46if",
            roundNumberStep: 5.0,
            priceDecimals: 2,
            isCashEquityETF: true
        ),
        // US Stocks
        AssetDescriptor(
            symbol: "AAPL",
            displayName: "Apple Inc.",
            marketClass: .stocks,
            baseCurrency: "AAPL",
            quoteCurrency: "USD",
            yahooSymbol: "AAPL",
            biquoteSymbol: "AAPL",
            roundNumberStep: 5.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "NVDA",
            displayName: "NVIDIA Corp.",
            marketClass: .stocks,
            baseCurrency: "NVDA",
            quoteCurrency: "USD",
            yahooSymbol: "NVDA",
            biquoteSymbol: "NVDA",
            roundNumberStep: 5.0,
            priceDecimals: 2
        ),
        AssetDescriptor(
            symbol: "MSFT",
            displayName: "Microsoft Corp.",
            marketClass: .stocks,
            baseCurrency: "MSFT",
            quoteCurrency: "USD",
            yahooSymbol: "MSFT",
            biquoteSymbol: "MSFT",
            roundNumberStep: 5.0,
            priceDecimals: 2
        )
    ]

    public static func descriptor(for symbol: String) -> AssetDescriptor? {
        assets.first { $0.symbol.caseInsensitiveCompare(symbol) == .orderedSame }
    }
}
