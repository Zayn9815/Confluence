import Foundation
import SignalEngine

// MARK: - Environment Configuration (Zero Hardcoded Secrets)

public struct BotConfig: Sendable, Equatable {
    public let botToken: String
    public let allowedUserID: Int64
    public let port: UInt16
    public let autoAlertsOnStart: Bool
    public let mainAutoScanIntervalMinutes: Int
    public let scalpAutoScanIntervalMinutes: Int

    public init(
        botToken: String,
        allowedUserID: Int64,
        port: UInt16 = 10_000,
        autoAlertsOnStart: Bool = false,
        mainAutoScanIntervalMinutes: Int = 15,
        scalpAutoScanIntervalMinutes: Int = 5
    ) {
        self.botToken = botToken
        self.allowedUserID = allowedUserID
        self.port = port
        self.autoAlertsOnStart = autoAlertsOnStart
        self.mainAutoScanIntervalMinutes = max(5, mainAutoScanIntervalMinutes)
        self.scalpAutoScanIntervalMinutes = max(1, scalpAutoScanIntervalMinutes)
    }

    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) throws -> BotConfig {
        let token = (env["TELEGRAM_BOT_TOKEN"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            throw BotConfigError.missingEnvironmentVariable("TELEGRAM_BOT_TOKEN")
        }

        let userRaw = (env["ALLOWED_TELEGRAM_USER_ID"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let userID = Int64(userRaw), userID > 0 else {
            throw BotConfigError.invalidEnvironmentVariable("ALLOWED_TELEGRAM_USER_ID")
        }

        let port: UInt16 = {
            if let raw = env["PORT"]?.trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = UInt16(raw), parsed > 0 {
                return parsed
            }
            return 10_000
        }()

        let autoStart = ["1", "true", "yes", "on"].contains(
            (env["AUTO_ALERTS_ON_START"] ?? "false").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        )
        let mainMins = Int(env["AUTO_SCAN_INTERVAL_MINUTES"] ?? "") ?? 15
        let scalpMins = Int(env["SCALP_AUTO_SCAN_INTERVAL_MINUTES"] ?? "") ?? 5

        return BotConfig(
            botToken: token,
            allowedUserID: userID,
            port: port,
            autoAlertsOnStart: autoStart,
            mainAutoScanIntervalMinutes: mainMins,
            scalpAutoScanIntervalMinutes: scalpMins
        )
    }

    public func isAuthorized(userID: Int64?) -> Bool {
        guard let userID else { return false }
        return userID == allowedUserID
    }
}

public enum BotConfigError: Error, LocalizedError, Sendable {
    case missingEnvironmentVariable(String)
    case invalidEnvironmentVariable(String)

    public var errorDescription: String? {
        switch self {
        case .missingEnvironmentVariable(let key):
            return "Missing required environment variable: \(key)"
        case .invalidEnvironmentVariable(let key):
            return "Invalid environment variable value for: \(key)"
        }
    }
}

// MARK: - Bot Interactive Scanner State

public enum BotDeskMode: String, Sendable, Equatable, CaseIterable {
    case main = "main"
    case scalp = "scalp"

    public var displayName: String {
        switch self {
        case .main: return "Main Scanner"
        case .scalp: return "Scalp Desk"
        }
    }

    public var entryTimeframes: [Timeframe] {
        switch self {
        case .main: return [.m15, .m30, .h1]
        case .scalp: return Timeframe.scalpEntryTimeframes // 1m, 3m, 5m
        }
    }

    public var htfTimeframes: [Timeframe] {
        switch self {
        case .main: return Timeframe.mainHTFTimeframes // 1H, 4H, 1D
        case .scalp: return Timeframe.scalpHTFTimeframes // 5m, 15m, 30m, 1H
        }
    }
}

public enum BotScanScope: String, Sendable, Equatable, CaseIterable {
    case singlePair = "single"
    case allActive = "all"

    public var displayName: String {
        switch self {
        case .singlePair: return "Single Pair"
        case .allActive: return "All Active"
        }
    }
}

public struct BotScannerState: Sendable, Equatable {
    public var mode: BotDeskMode
    public var mainEntryTF: Timeframe
    public var mainHTFTF: Timeframe
    public var scalpEntryTF: Timeframe
    public var scalpHTFTF: Timeframe
    public var scope: BotScanScope
    public var selectedSymbol: String
    public var autoAlertsEnabled: Bool
    public var activeWatchlistSymbols: [String]

    public init(
        mode: BotDeskMode = .main,
        mainEntryTF: Timeframe = .m15,
        mainHTFTF: Timeframe = .h1,
        scalpEntryTF: Timeframe = .m1,
        scalpHTFTF: Timeframe = .m15,
        scope: BotScanScope = .allActive,
        selectedSymbol: String = "BTC/USDT",
        autoAlertsEnabled: Bool = false,
        activeWatchlistSymbols: [String] = WatchlistDefaults.assets.map(\.symbol)
    ) {
        self.mode = mode
        self.mainEntryTF = mainEntryTF
        self.mainHTFTF = Self.resolveMainHTF(entry: mainEntryTF, configured: mainHTFTF)
        self.scalpEntryTF = scalpEntryTF.isScalpingTimeframe ? scalpEntryTF : .m1
        self.scalpHTFTF = Timeframe.effectiveScalpHTF(for: self.scalpEntryTF, configured: scalpHTFTF)
        self.scope = scope
        self.selectedSymbol = selectedSymbol
        self.autoAlertsEnabled = autoAlertsEnabled
        self.activeWatchlistSymbols = activeWatchlistSymbols
    }

    public var currentEntryTF: Timeframe {
        mode == .main ? mainEntryTF : scalpEntryTF
    }

    public var currentHTFTF: Timeframe {
        mode == .main ? mainHTFTF : scalpHTFTF
    }

    public static func resolveMainHTF(entry: Timeframe, configured: Timeframe) -> Timeframe {
        if Timeframe.mainHTFTimeframes.contains(configured) && configured.seconds > entry.seconds {
            return configured
        }
        switch entry {
        case .m15, .m30: return .h1
        case .h1: return .h4
        default: return .d1
        }
    }

    public mutating func setEntryTimeframe(_ tf: Timeframe) {
        switch mode {
        case .main:
            guard BotDeskMode.main.entryTimeframes.contains(tf) else { return }
            mainEntryTF = tf
            mainHTFTF = Self.resolveMainHTF(entry: tf, configured: mainHTFTF)
        case .scalp:
            guard tf.isScalpingTimeframe else { return }
            scalpEntryTF = tf
            scalpHTFTF = Timeframe.effectiveScalpHTF(for: tf, configured: scalpHTFTF)
        }
    }

    @discardableResult
    public mutating func setHTFTimeframe(_ htf: Timeframe) -> Bool {
        switch mode {
        case .main:
            guard Timeframe.mainHTFTimeframes.contains(htf), htf.seconds > mainEntryTF.seconds else { return false }
            mainHTFTF = htf
            return true
        case .scalp:
            guard Timeframe.scalpHTFTimeframes.contains(htf), htf.seconds > scalpEntryTF.seconds else { return false }
            scalpHTFTF = htf
            return true
        }
    }

    public func buildEngineConfig() -> EngineConfig {
        switch mode {
        case .main:
            return EngineConfig(
                htfTimeframe: mainHTFTF,
                entryTimeframe: mainEntryTF,
                minimumConfidencePercent: 70.0,
                minimumRiskReward: 2.0,
                signalCooldownSeconds: 3_600,
                enabledStrategies: StrategyID.provenWinners,
                isOrderFlowEnabled: false
            )
        case .scalp:
            return EngineConfig(
                htfTimeframe: scalpHTFTF,
                entryTimeframe: scalpEntryTF,
                minimumConfidencePercent: 70.0,
                minimumRiskReward: 1.5,
                maxStopLossPercentCryptoStocks: 1.25,
                maxStopLossPercentFXMetalsIndices: 0.75,
                signalCooldownSeconds: 300,
                enabledStrategies: StrategyID.provenWinners,
                isOrderFlowEnabled: false
            )
        }
    }

    public func targetAssets() -> [AssetDescriptor] {
        switch scope {
        case .singlePair:
            if let desc = WatchlistDefaults.descriptor(for: selectedSymbol) {
                return [desc]
            }
            return Array(WatchlistDefaults.assets.prefix(1))
        case .allActive:
            let resolved = activeWatchlistSymbols.compactMap { WatchlistDefaults.descriptor(for: $0) }
            return resolved.isEmpty ? WatchlistDefaults.assets : resolved
        }
    }
}

// MARK: - TradingView Link Builder & Alert Formatting

public enum TradingViewLinkBuilder {
    public static func symbol(for canonical: String) -> String {
        let upper = canonical.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch upper {
        case "BTC/USDT": return "OKX:BTCUSDT"
        case "ETH/USDT": return "OKX:ETHUSDT"
        case "SOL/USDT": return "OKX:SOLUSDT"
        case "XRP/USDT": return "OKX:XRPUSDT"
        case "EUR/USD": return "OANDA:EURUSD"
        case "GBP/USD": return "OANDA:GBPUSD"
        case "USD/JPY": return "OANDA:USDJPY"
        case "AUD/USD": return "OANDA:AUDUSD"
        case "XAU/USD": return "OANDA:XAUUSD"
        case "US500": return "OANDA:SPX500USD"
        case "NAS100": return "OANDA:NAS100USD"
        case "SPY": return "AMEX:SPY"
        case "QQQ": return "NASDAQ:QQQ"
        case "AAPL": return "NASDAQ:AAPL"
        case "NVDA": return "NASDAQ:NVDA"
        case "MSFT": return "NASDAQ:MSFT"
        default:
            if upper.hasSuffix("/USDT") {
                return "OKX:\(upper.replacingOccurrences(of: "/", with: ""))"
            }
            if upper.contains("/") {
                return "OANDA:\(upper.replacingOccurrences(of: "/", with: ""))"
            }
            return upper
        }
    }

    public static func interval(for timeframe: Timeframe) -> String {
        switch timeframe {
        case .m1: return "1"
        case .m3: return "3"
        case .m5: return "5"
        case .m15: return "15"
        case .m30: return "30"
        case .h1: return "60"
        case .h4: return "240"
        case .d1: return "D"
        }
    }

    public static func chartURL(symbol canonical: String, timeframe: Timeframe) -> String {
        let tvSym = symbol(for: canonical)
        let encodedSym = tvSym.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? tvSym
        let iv = interval(for: timeframe)
        return "https://www.tradingview.com/chart/?symbol=\(encodedSym)&interval=\(iv)"
    }
}

public enum SignalMessageFormatter {
    public static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }

    public static func formatSignalAlert(_ signal: TradeSignal, mode: BotDeskMode, isAutoAlert: Bool) -> String {
        let dirBadge: String = {
            switch signal.direction {
            case .long: return "🟢 LONG"
            case .short: return "🔴 SHORT"
            case .neutral: return "⚪ NEUTRAL"
            }
        }()
        let modeTag = mode == .scalp ? "⚡ SCALP DESK" : "📡 MAIN SCANNER"
        let headerPrefix = isAutoAlert ? "🚨 AUTO ALERT · \(modeTag)" : modeTag
        let catLabel: String = {
            switch signal.category {
            case .strongSignal: return "STRONG SIGNAL (\(signal.tier.displayName))"
            case .trapAlert: return "TRAP ALERT"
            case .weakSignal: return "FILTERED"
            }
        }()
        let score = Int(signal.confidencePercent.rounded())
        let refPrice = signal.levels?.entryMid ?? signal.recentCandles.last?.close ?? 1.0
        let prec = ChartPricePrecision.resolve(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: refPrice
        )

        var lines: [String] = []
        lines.append("<b>\(headerPrefix)</b>")
        lines.append("<b>\(escapeHTML(signal.symbol))</b> · \(dirBadge) · <code>\(signal.timeframe.displayLabel) / HTF \(signal.htfTimeframe.displayLabel)</code>")
        lines.append("Status: <b>\(escapeHTML(catLabel))</b> · Score: <b>\(score)</b>")
        lines.append("HTF Bias: <code>\(signal.htfBias.rawValue.uppercased())</code> · Session: <code>\(escapeHTML(signal.killzone.displayName))</code> · Regime: <code>\(signal.regime.badgeLabel)</code>")

        if let lv = signal.levels {
            lines.append("")
            lines.append("Entry: <code>\(prec.format(lv.entryLow)) – \(prec.format(lv.entryHigh))</code>")
            lines.append("Stop Loss: <code>\(prec.format(lv.stopLoss))</code> (\(String(format: "%.2f%%", lv.riskPercent)))")
            lines.append("TP1: <code>\(prec.format(lv.tp1))</code> (<b>1:\(String(format: "%.2f", lv.riskRewardRatio))</b>)")
            if lv.isTP2Enabled && abs(lv.tp2 - lv.tp1) > 1e-9 {
                lines.append("TP2: <code>\(prec.format(lv.tp2))</code> (1:\(String(format: "%.2f", lv.tp2RiskRewardRatio)))")
            }
        }

        if !signal.alignedStrategies.isEmpty {
            let names = signal.alignedStrategies.prefix(4).map(\.name).joined(separator: " · ")
            lines.append("Aligned: \(escapeHTML(names))")
        }
        if !signal.rejectionReasons.isEmpty {
            lines.append("Gate: <i>\(escapeHTML(signal.rejectionReasons.prefix(2).joined(separator: " · ")))</i>")
        }
        lines.append("Feed: <code>\(escapeHTML(signal.dataProvider))</code>")
        return lines.joined(separator: "\n")
    }

    public static func scrubSecrets(_ text: String, token: String) -> String {
        guard !token.isEmpty else { return text }
        return text.replacingOccurrences(of: token, with: "[REDACTED]")
    }
}
