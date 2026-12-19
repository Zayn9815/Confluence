import Foundation
import SignalEngine

/// Pure deterministic mapper from canonical Confluence symbols & timeframes to
/// TradingView symbols, deep-link URLs, and web fallback URLs.
public enum TradingViewSymbolMapper: Sendable {

    private static let explicitMap: [String: String] = [
        // Crypto
        "BTC/USDT": "BINANCE:BTCUSDT",
        "ETH/USDT": "BINANCE:ETHUSDT",
        "SOL/USDT": "BINANCE:SOLUSDT",
        // Forex
        "EUR/USD": "OANDA:EURUSD",
        "GBP/USD": "OANDA:GBPUSD",
        "USD/JPY": "OANDA:USDJPY",
        // Gold / Metals
        "XAU/USD": "OANDA:XAUUSD",
        // Indices (widget-safe CFD symbols avoid delayed exchange restrictions)
        "US500": "OANDA:SPX500USD",
        "NAS100": "OANDA:NAS100USD",
        // Index ETFs & US Stocks
        "SPY": "AMEX:SPY",
        "QQQ": "NASDAQ:QQQ",
        "AAPL": "NASDAQ:AAPL",
        "NVDA": "NASDAQ:NVDA",
        "MSFT": "NASDAQ:MSFT"
    ]

    private static let cryptoUSDBases: Set<String> = [
        "BTC", "ETH", "SOL", "XRP", "DOGE", "ADA", "AVAX", "LINK"
    ]

    public static func tradingViewSymbol(for canonicalSymbol: String) -> String {
        let normalized = canonicalSymbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if let mapped = explicitMap[normalized] {
            return mapped
        }
        if normalized.hasSuffix("/USDT") {
            let compact = normalized.replacingOccurrences(of: "/", with: "")
            return "BINANCE:\(compact)"
        }
        if normalized.hasSuffix("/USD") {
            let base = String(normalized.dropLast(4))
            if cryptoUSDBases.contains(base) {
                return "COINBASE:\(base)USD"
            }
        }
        if normalized.contains("/") {
            let compact = normalized.replacingOccurrences(of: "/", with: "")
            return "OANDA:\(compact)"
        }
        return normalized
    }

    public static func interval(for timeframe: Timeframe) -> String {
        switch timeframe {
        case .m15: return "15"
        case .m30: return "30"
        case .h1: return "60"
        case .h4: return "240"
        case .d1: return "D"
        }
    }

    public static func deepLinkURL(for canonicalSymbol: String, timeframe: Timeframe? = nil) -> URL? {
        let tvSymbol = tradingViewSymbol(for: canonicalSymbol)
        var components = URLComponents()
        components.scheme = "tradingview"
        components.host = "chart"
        var items = [URLQueryItem(name: "symbol", value: tvSymbol)]
        if let tf = timeframe {
            items.append(URLQueryItem(name: "interval", value: interval(for: tf)))
        }
        components.queryItems = items
        return components.url
    }

    public static func webFallbackURL(for canonicalSymbol: String, timeframe: Timeframe? = nil) -> URL? {
        let tvSymbol = tradingViewSymbol(for: canonicalSymbol)
        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.tradingview.com"
        components.path = "/chart/"
        var items = [URLQueryItem(name: "symbol", value: tvSymbol)]
        if let tf = timeframe {
            items.append(URLQueryItem(name: "interval", value: interval(for: tf)))
        }
        components.queryItems = items
        return components.url
    }
}
