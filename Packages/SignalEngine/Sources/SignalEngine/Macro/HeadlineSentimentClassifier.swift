import Foundation

public struct NewsCatalystAssessment: Codable, Sendable, Equatable, Hashable {
    public let direction: TradeDirection
    public let netScore: Double
    public let matchingHeadlinesCount: Int
    public let isHighVolatilityNeutral: Bool
    public let headlineBadge: String
    public let summary: String
    public let topHeadline: String?

    public init(
        direction: TradeDirection,
        netScore: Double,
        matchingHeadlinesCount: Int,
        isHighVolatilityNeutral: Bool,
        headlineBadge: String,
        summary: String,
        topHeadline: String?
    ) {
        self.direction = direction
        self.netScore = netScore
        self.matchingHeadlinesCount = matchingHeadlinesCount
        self.isHighVolatilityNeutral = isHighVolatilityNeutral
        self.headlineBadge = headlineBadge
        self.summary = summary
        self.topHeadline = topHeadline
    }
}

public enum HeadlineSentimentClassifier {
    /// Maximum age for Fear & Greed snapshot before ignoring stale readings (48 hours).
    public static let maxFearGreedAgeSeconds: TimeInterval = 48.0 * 3_600.0

    private static let bullishTerms: [(String, Double)] = [
        ("etf approved", 2.0), ("etf approval", 2.0), ("spot etf", 1.2),
        ("rate cut", 1.8), ("rate cuts", 1.8), ("dovish", 1.6), ("cooler inflation", 1.6), ("cpi cools", 1.6),
        ("earnings beat", 1.5), ("beats estimates", 1.5), ("record inflows", 1.6),
        ("institutional buying", 1.5), ("treasury buyback", 1.2), ("stimulus", 1.3),
        ("upgrade", 1.0), ("upgrades", 1.0), ("surge", 0.9), ("surges", 0.9),
        ("rally", 0.9), ("rallies", 0.9), ("breakout", 0.8),
        ("partnership", 0.7), ("adoption", 0.8)
    ]

    private static let bearishTerms: [(String, Double)] = [
        ("exchange hack", -2.2), ("hack", -1.6), ("exploit", -2.0), ("drained", -1.9), ("insolvency", -2.2),
        ("bankruptcy", -2.2), ("sec lawsuit", -1.8), ("lawsuit", -1.4), ("indictment", -1.8), ("etf rejected", -2.0),
        ("rate hike", -1.8), ("rate hikes", -1.8), ("hawkish", -1.6), ("hotter inflation", -1.6), ("cpi surges", -1.6),
        ("earnings miss", -1.5), ("misses estimates", -1.5), ("outflows", -1.3),
        ("liquidation cascade", -1.5), ("downgrade", -1.1), ("downgrades", -1.1),
        ("ban", -1.4), ("banned", -1.4), ("sanction", -1.2), ("sanctions", -1.2),
        ("plunge", -1.0), ("plunges", -1.0), ("crash", -1.3), ("crashes", -1.3),
        ("sell off", -1.0), ("selloff", -1.0), ("tariff", -1.0), ("tariffs", -1.0)
    ]

    private static let volatileTerms: [String] = [
        "emergency meeting", "fomc", "cpi", "nfp", "powell", "war", "geopolitical", "flash", "halt", "volatility"
    ]

    private static let singleWordNegators: Set<String> = [
        "no", "not", "never", "without", "unlikely",
        "denies", "denied", "deny",
        "rejects", "rejected", "reject",
        "delays", "delayed", "delay",
        "pauses", "paused", "pause",
        "halts", "halted", "halt",
        "drops", "dropped", "drop",
        "avoids", "avoided", "avoid",
        "dismisses", "dismissed", "dismiss",
        "cancels", "canceled", "cancelled",
        "blocks", "blocked", "quashes", "ends"
    ]

    private static let twoWordNegators: [(String, String)] = [
        ("rules", "out"), ("ruled", "out"), ("ruling", "out"),
        ("walks", "back"), ("walked", "back"),
        ("holds", "off"), ("held", "off"),
        ("pushes", "back"), ("pushed", "back"),
        ("backs", "off"), ("backed", "off")
    ]

    private static let assetMatchers: [(symbol: String, keywords: [String])] = [
        ("BTC/USDT", ["bitcoin", "btc"]),
        ("ETH/USDT", ["ethereum", "eth", "ether"]),
        ("SOL/USDT", ["solana", "sol"]),
        ("XAU/USD", ["gold", "xau", "bullion"]),
        ("EUR/USD", ["euro", "ecb", "eur usd", "eurusd"]),
        ("GBP/USD", ["pound", "sterling", "boe", "gbp usd", "gbpusd"]),
        ("USD/JPY", ["yen", "boj", "usd jpy", "usdjpy"]),
        ("US500", ["s&p 500", "s&p500", "sp500", "wall street"]),
        ("NAS100", ["nasdaq", "tech stocks", "ndx", "nas100"]),
        ("SPY", ["spy", "spdr s&p", "s&p 500 etf", "s&p 500"]),
        ("QQQ", ["qqq", "invesco qqq", "nasdaq 100 etf", "nasdaq"]),
        ("AAPL", ["apple", "aapl"]),
        ("NVDA", ["nvidia", "nvda"]),
        ("MSFT", ["microsoft", "msft"])
    ]

    /// Macro-wide USD keywords that impact all USD-exposed assets additively (never starved by `US500`).
    private static let usdMacroWideTerms: [String] = [
        "fed", "fomc", "cpi", "nfp", "powell", "pce",
        "federal reserve", "inflation", "treasury", "dollar",
        "nonfarm payrolls", "non farm payrolls", "central bank"
    ]

    private static let usdMacroWideAssets: [String] = [
        "US500", "NAS100", "SPY", "QQQ",
        "XAU/USD", "EUR/USD", "GBP/USD", "USD/JPY",
        "BTC/USDT", "ETH/USDT", "SOL/USDT",
        "AAPL", "NVDA", "MSFT"
    ]

    private static let hawkishStancePhrases: [[String]] = [
        ["rate", "hike"], ["rate", "hikes"], ["hawkish"],
        ["hotter", "inflation"], ["cpi", "surges"], ["higher", "for", "longer"]
    ]

    private static let dovishStancePhrases: [[String]] = [
        ["rate", "cut"], ["rate", "cuts"], ["dovish"],
        ["cooler", "inflation"], ["cpi", "cools"]
    ]

    /// Central-bank & currency cue tokens for proximity attribution (strictly excludes English pronoun `"us"`).
    private static let cbCurrencyCues: [(phrase: [String], currency: String, priority: Int)] = [
        // Priority 2: Central Banks & Governors
        (["federal", "reserve"], "USD", 2), (["fed"], "USD", 2), (["fomc"], "USD", 2), (["powell"], "USD", 2),
        (["european", "central", "bank"], "EUR", 2), (["ecb"], "EUR", 2), (["lagarde"], "EUR", 2),
        (["bank", "of", "england"], "GBP", 2), (["boe"], "GBP", 2), (["bailey"], "GBP", 2),
        (["bank", "of", "japan"], "JPY", 2), (["boj"], "JPY", 2), (["ueda"], "JPY", 2),
        (["reserve", "bank", "of", "australia"], "AUD", 2), (["rba"], "AUD", 2),
        (["bank", "of", "canada"], "CAD", 2), (["boc"], "CAD", 2),
        (["swiss", "national", "bank"], "CHF", 2), (["snb"], "CHF", 2),
        // Priority 1: Explicit currency / country identifiers (never bare English pronoun "us")
        (["united", "states"], "USD", 1), (["u", "s"], "USD", 1), (["usd"], "USD", 1), (["dollar"], "USD", 1), (["greenback"], "USD", 1),
        (["eurozone"], "EUR", 1), (["euro"], "EUR", 1), (["eur"], "EUR", 1),
        (["sterling"], "GBP", 1), (["pound"], "GBP", 1), (["gbp"], "GBP", 1),
        (["yen"], "JPY", 1), (["jpy"], "JPY", 1)
    ]

    /// Normalizes text to space-padded tokens splitting `/` and `-` into token boundaries
    /// so `"BTC/USDT"` matches `"btc"` and `"Central Bank"` never matches `"ban"`.
    public static func normalizedTokenString(_ text: String) -> String {
        var out = String()
        out.reserveCapacity(text.count + 2)
        out.append(" ")
        var lastWasSpace = true
        for scalar in text.lowercased().unicodeScalars {
            let isKeep = CharacterSet.alphanumerics.contains(scalar) || scalar == "&"
            if isKeep {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        if !lastWasSpace {
            out.append(" ")
        }
        return out
    }

    private static func containsWholeTerm(_ normalizedPadded: String, term: String) -> Bool {
        normalizedPadded.contains(" \(term) ")
    }

    private static func tokenize(_ text: String) -> (normalized: String, tokens: [String]) {
        let normalized = normalizedTokenString(text)
        let tokens = normalized.split(separator: " ").map(String.init)
        return (normalized, tokens)
    }

    private static let negationClauseBarriers: Set<String> = [
        "on", "after", "as", "amid", "following", "over", "because",
        "despite", "while", "when", "if", "but", "from", "due"
    ]

    /// True if any single-word or two-word negator occurs within the 3 tokens immediately preceding `matchStart`
    /// without crossing a causal/clause preposition barrier (except phrasal two-word negators immediately followed
    /// by `"on"`, e.g. `"Fed holds off on rate cut"` or `"Powell walks back on rate cuts"`).
    private static func isNegated(tokens: [String], before matchStart: Int) -> Bool {
        guard matchStart > 0 else { return false }
        let windowStart = max(0, matchStart - 3)
        for idx in stride(from: matchStart - 1, through: windowStart, by: -1) {
            let tok = tokens[idx]
            if negationClauseBarriers.contains(tok) {
                if tok == "on", idx >= 2,
                   twoWordNegators.contains(where: { $0.0 == tokens[idx - 2] && $0.1 == tokens[idx - 1] }) {
                    return true
                }
                break
            }
            if singleWordNegators.contains(tok) {
                return true
            }
            if idx >= 1,
               twoWordNegators.contains(where: { $0.0 == tokens[idx - 1] && $0.1 == tok }) {
                return true
            }
        }
        return false
    }

    /// Finds all non-overlapping start indices of `phrase` inside `tokens`.
    private static func findPhraseOccurrences(_ phrase: [String], in tokens: [String]) -> [Int] {
        guard !phrase.isEmpty, tokens.count >= phrase.count else { return [] }
        var indices: [Int] = []
        var i = 0
        let maxStart = tokens.count - phrase.count
        while i <= maxStart {
            var matched = true
            for j in 0..<phrase.count where tokens[i + j] != phrase[j] {
                matched = false
                break
            }
            if matched {
                indices.append(i)
                i += phrase.count
            } else {
                i += 1
            }
        }
        return indices
    }

    /// Deterministic on-device financial polarity classifier + asset tagger (zero ML bloat).
    public static func classify(
        id: String,
        title: String,
        summary: String? = nil,
        source: String,
        url: String? = nil,
        publishedEpochSeconds: TimeInterval
    ) -> BreakingNewsItem {
        let (normalized, tokens) = tokenize("\(title) \(summary ?? "")")
        var score = 0.0
        var matched: [String] = []
        var consumed = [Bool](repeating: false, count: tokens.count)

        let combinedTerms = (bullishTerms + bearishTerms)
            .map { (term: $0.0, tokens: $0.0.split(separator: " ").map(String.init), weight: $0.1) }
            .sorted { lhs, rhs in
                if lhs.tokens.count != rhs.tokens.count { return lhs.tokens.count > rhs.tokens.count }
                return lhs.term.count > rhs.term.count
            }

        for entry in combinedTerms {
            let len = entry.tokens.count
            guard len > 0, tokens.count >= len else { continue }
            for start in 0...(tokens.count - len) {
                var overlaps = false
                for offset in 0..<len where consumed[start + offset] {
                    overlaps = true
                    break
                }
                if overlaps { continue }

                var matchesAll = true
                for offset in 0..<len where tokens[start + offset] != entry.tokens[offset] {
                    matchesAll = false
                    break
                }
                if matchesAll {
                    let negated = isNegated(tokens: tokens, before: start)
                    score += negated ? -entry.weight : entry.weight
                    matched.append(negated ? "negated:\(entry.term)" : entry.term)
                    for offset in 0..<len {
                        consumed[start + offset] = true
                    }
                    break
                }
            }
        }

        let hasVolatile = volatileTerms.contains { containsWholeTerm(normalized, term: $0) }
        if hasVolatile && matched.isEmpty {
            matched.append("macro-volatility")
        }

        let sentiment: NewsSentiment
        if score >= 0.8 {
            sentiment = .bullish
        } else if score <= -0.8 {
            sentiment = .bearish
        } else {
            sentiment = .volatileNeutral
        }

        var affected: [String] = []
        var seenAssets = Set<String>()
        func appendAsset(_ symbol: String) {
            if seenAssets.insert(symbol).inserted {
                affected.append(symbol)
            }
        }

        for matcher in assetMatchers {
            if matcher.keywords.contains(where: { containsWholeTerm(normalized, term: $0) }) {
                appendAsset(matcher.symbol)
            }
        }
        // Dynamic ticker matching across WatchlistDefaults (covers any future added symbols too)
        for descriptor in WatchlistDefaults.assets {
            let symNorm = normalizedTokenString(descriptor.symbol).trimmingCharacters(in: .whitespaces)
            let baseLower = descriptor.baseCurrency.lowercased()
            if !symNorm.isEmpty && containsWholeTerm(normalized, term: symNorm) {
                appendAsset(descriptor.symbol)
            } else if baseLower.count >= 3 && containsWholeTerm(normalized, term: baseLower) {
                appendAsset(descriptor.symbol)
            }
        }
        if affected.isEmpty && (containsWholeTerm(normalized, term: "crypto") || containsWholeTerm(normalized, term: "digital asset")) {
            appendAsset("BTC/USDT")
        }
        // Append macro-wide USD assets ADDITIVELY whenever Fed/FOMC/CPI/NFP/Powell/Inflation headlines appear
        // (never gated on `affected.isEmpty`, so matching `US500` never starves Gold/FX/Nasdaq/BTC!).
        if usdMacroWideTerms.contains(where: { containsWholeTerm(normalized, term: $0) }) {
            for sym in usdMacroWideAssets {
                appendAsset(sym)
            }
        }

        return BreakingNewsItem(
            id: id,
            title: title,
            summary: summary,
            source: source,
            url: url,
            publishedEpochSeconds: publishedEpochSeconds,
            affectedAssets: affected,
            sentiment: sentiment,
            polarityScore: score,
            matchedKeywords: matched
        )
    }

    /// Single shared currency-aware central-bank & macro polarity resolver used by BOTH
    /// `HeadlineSentimentClassifier` and `NewsTradeAnalyzer`.
    /// Applies 3-token negation scope, proximity-based central-bank attribution (avoiding fixed CB priority
    /// and the English `" us "` pronoun bug), and preserves two-way/mixed neutral scores cleanly.
    public static func currencyAwarePolarity(for item: BreakingNewsItem, asset: AssetDescriptor) -> Double {
        let (_, tokens) = tokenize("\(item.title) \(item.summary ?? "")")
        guard !tokens.isEmpty else { return item.polarityScore }

        struct TokenSpan {
            let start: Int
            let end: Int
        }

        var hawkishAnchors: [TokenSpan] = []
        var dovishAnchors: [TokenSpan] = []

        for phrase in hawkishStancePhrases {
            for idx in findPhraseOccurrences(phrase, in: tokens) {
                let span = TokenSpan(start: idx, end: idx + phrase.count - 1)
                if isNegated(tokens: tokens, before: idx) {
                    dovishAnchors.append(span)
                } else {
                    hawkishAnchors.append(span)
                }
            }
        }
        for phrase in dovishStancePhrases {
            for idx in findPhraseOccurrences(phrase, in: tokens) {
                let span = TokenSpan(start: idx, end: idx + phrase.count - 1)
                if isNegated(tokens: tokens, before: idx) {
                    hawkishAnchors.append(span)
                } else {
                    dovishAnchors.append(span)
                }
            }
        }

        let hasHawkish = !hawkishAnchors.isEmpty
        let hasDovish = !dovishAnchors.isEmpty
        // If both hawkish and dovish cues appear (genuine two-way whipsaw/mixed) or neither appears, preserve raw score.
        guard hasHawkish != hasDovish else { return item.polarityScore }

        let stance: MacroStance = hasHawkish ? .hawkish : .dovish
        let anchorSpans = hasHawkish ? hawkishAnchors : dovishAnchors

        // Proximity-based central-bank attribution: select the CB/currency phrase whose token span is closest
        // to the stance cue span, preferring subjects strictly preceding the stance phrase (e.g., "Fed hike hits ECB" -> USD).
        struct CBCandidate {
            let currency: String
            let tokenIndex: Int
            let distance: Int
            let isBeforeAnchor: Bool
            let priority: Int
        }

        var candidates: [CBCandidate] = []
        for cue in cbCurrencyCues {
            for pos in findPhraseOccurrences(cue.phrase, in: tokens) {
                let cueEnd = pos + cue.phrase.count - 1
                var bestDist = Int.max
                var beforeBest = false
                for anchor in anchorSpans {
                    let dist: Int
                    if cueEnd < anchor.start {
                        dist = anchor.start - cueEnd
                    } else if pos > anchor.end {
                        dist = pos - anchor.end
                    } else {
                        dist = 0
                    }
                    let isBefore = cueEnd <= anchor.start
                    if dist < bestDist || (dist == bestDist && isBefore && !beforeBest) {
                        bestDist = dist
                        beforeBest = isBefore
                    }
                }
                candidates.append(CBCandidate(
                    currency: cue.currency,
                    tokenIndex: pos,
                    distance: bestDist,
                    isBeforeAnchor: beforeBest,
                    priority: cue.priority
                ))
            }
        }

        let bestCB = candidates.min { lhs, rhs in
            if lhs.distance != rhs.distance { return lhs.distance < rhs.distance }
            if lhs.isBeforeAnchor != rhs.isBeforeAnchor { return lhs.isBeforeAnchor }
            if lhs.priority != rhs.priority { return lhs.priority > rhs.priority }
            return lhs.tokenIndex < rhs.tokenIndex
        }

        guard let ccy = bestCB?.currency else { return item.polarityScore }
        let dir = MacroPolarityTable.impactDirection(
            for: asset,
            currency: ccy,
            stance: stance,
            channel: .inflationAndRates
        )
        let magnitude = max(abs(item.polarityScore), 1.0)
        switch dir {
        case .long: return magnitude
        case .short: return -magnitude
        case .neutral:
            // If an unrelated central bank (e.g. RBA/AUD) drove the headline, do not leak its raw polarity onto USD/EUR pairs.
            return asset.exposedMacroCurrencies.contains(ccy) ? item.polarityScore : 0.0
        }
    }

    /// Aggregates recent breaking news (`<= 6h` old matching the asset) + optional crypto Fear & Greed (`<= 48h` fresh)
    /// into a disciplined, bounded `NewsCatalystAssessment` for direct SignalEngine fusion.
    public static func analyzeNewsCatalyst(
        for asset: AssetDescriptor,
        breakingNews: [BreakingNewsItem],
        fearGreed: FearGreedSnapshot?,
        nowEpochSeconds: TimeInterval,
        maxAgeSeconds: TimeInterval = 6 * 3_600
    ) -> NewsCatalystAssessment? {
        let relevant = breakingNews.filter { item in
            let age = nowEpochSeconds - item.publishedEpochSeconds
            guard age >= 0 && age <= maxAgeSeconds else { return false }
            return item.affectedAssets.contains { $0.caseInsensitiveCompare(asset.symbol) == .orderedSame }
        }

        var weightedScore = 0.0
        var hasVolatileOnly = false
        for item in relevant {
            let ageHours = max(0.0, (nowEpochSeconds - item.publishedEpochSeconds) / 3_600.0)
            let recencyWeight = max(0.35, 1.0 - (ageHours / 6.0) * 0.65)
            let effectivePolarity = currencyAwarePolarity(for: item, asset: asset)
            weightedScore += effectivePolarity * recencyWeight
            if item.sentiment == .volatileNeutral && !item.matchedKeywords.isEmpty {
                hasVolatileOnly = true
            }
        }

        // Optional contrarian sentiment nudge for Crypto extremes only (strictly capped at 48h freshness)
        var fearGreedNote: String? = nil
        if asset.marketClass == .crypto,
           let fg = fearGreed,
           fg.updatedEpochSeconds.isFinite,
           nowEpochSeconds.isFinite,
           fg.updatedEpochSeconds <= nowEpochSeconds,
           (nowEpochSeconds - fg.updatedEpochSeconds) <= maxFearGreedAgeSeconds {
            if fg.value <= 20 {
                weightedScore += 0.35
                fearGreedNote = "Fear & Greed \(fg.value) (\(fg.classification))"
            } else if fg.value >= 80 {
                weightedScore -= 0.35
                fearGreedNote = "Fear & Greed \(fg.value) (\(fg.classification))"
            }
        }

        guard !relevant.isEmpty || fearGreedNote != nil else { return nil }

        let clampedScore = max(-2.0, min(2.0, weightedScore))
        let direction: TradeDirection
        let badge: String
        if clampedScore >= 0.6 {
            direction = .long
            badge = "News Bullish (\(relevant.count))"
        } else if clampedScore <= -0.6 {
            direction = .short
            badge = "News Bearish (\(relevant.count))"
        } else {
            direction = .neutral
            badge = hasVolatileOnly ? "News Volatility Alert" : "News Neutral"
        }

        let topHeadline = relevant.max(by: { abs($0.polarityScore) < abs($1.polarityScore) })?.title
        var parts: [String] = []
        if !relevant.isEmpty {
            parts.append("\(relevant.count) recent \(asset.symbol) headline\(relevant.count == 1 ? "" : "s") (\(direction == .neutral ? "mixed/volatile" : direction.rawValue.uppercased()))")
        }
        if let fgNote = fearGreedNote {
            parts.append(fgNote)
        }

        return NewsCatalystAssessment(
            direction: direction,
            netScore: clampedScore,
            matchingHeadlinesCount: relevant.count,
            isHighVolatilityNeutral: direction == .neutral && hasVolatileOnly,
            headlineBadge: badge,
            summary: parts.joined(separator: " · "),
            topHeadline: topHeadline
        )
    }
}
