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
        ("higher for longer", -1.6),
        ("earnings miss", -1.5), ("misses estimates", -1.5), ("outflows", -1.3),
        ("liquidation cascade", -1.5), ("downgrade", -1.1), ("downgrades", -1.1),
        ("ban", -1.4), ("banned", -1.4), ("sanction", -1.2), ("sanctions", -1.2),
        ("plunge", -1.0), ("plunges", -1.0), ("crash", -1.3), ("crashes", -1.3),
        ("sell off", -1.0), ("selloff", -1.0), ("tariff", -1.0), ("tariffs", -1.0)
    ]

    private static let volatileTerms: [String] = [
        "emergency meeting", "fomc", "cpi", "nfp", "powell", "war", "geopolitical", "flash", "halt", "volatility"
    ]

    // MARK: - Clause-Scoped Negation Parity Engine

    /// Negators that can negate a target sentiment phrase AND can also negate an inner negator
    /// for clause-scoped parity (e.g., `"does not rule out"`, `"cannot avoid"`, `"unlikely to pause"`).
    private static let outerCapableSingleNegators: Set<String> = [
        "no", "not", "never", "unlikely", "cannot", "neither",
        "fails", "failed", "fail", "failing",
        "refuses", "refused", "refuse", "refusing",
        "denies", "denied", "deny", "denying",
        "rejects", "rejected", "reject", "rejecting",
        "avoids", "avoided", "avoid", "avoiding",
        "prevents", "prevented", "prevent", "preventing",
        // Normalized single-token n't contractions emitted by `clauseTokenize`
        "doesn't", "don't", "didn't", "won't", "wouldn't",
        "can't", "couldn't", "isn't", "aren't", "wasn't", "weren't",
        "hasn't", "haven't", "hadn't", "shouldn't", "mustn't", "mightn't", "needn't", "ain't"
    ]

    /// Transitive `"prevent*"` verb forms allowed to span `<actor> from <inner-negator>` on outer hops
    /// (e.g., `"Hotter inflation prevents Fed from pausing rate hikes"`, `"Court prevents SEC from blocking ETF approval"`).
    private static let preventNegators: Set<String> = [
        "prevents", "prevented", "prevent", "preventing"
    ]

    /// Transitive action-verb negators that negate their direct object (inner negator, e.g., `"SEC drops lawsuit"`),
    /// and can be inverted by an outer negator (`"SEC does not drop lawsuit"`),
    /// but cannot serve as an outer negator inverting another negator across missing punctuation.
    /// Bare `"end"` and `"block"` are gated separately by `isVerbCuedBareNegator(_:at:)` to avoid
    /// inverting compound nouns (`"Year-end rally"`, `"Long-end selloff"`, `"Block Inc."`, `"Block trade"`).
    private static let innerOnlySingleNegators: Set<String> = [
        "delays", "delayed", "delay", "delaying",
        "pauses", "paused", "pause", "pausing",
        "halts", "halted", "halt", "halting",
        "drops", "dropped", "drop", "dropping",
        "dismisses", "dismissed", "dismiss", "dismissing",
        "cancels", "canceled", "cancelled", "cancel", "canceling", "cancelling",
        "blocks", "blocked", "blocking",
        "quashes", "quashed", "quash", "quashing",
        "ends", "ended", "ending"
    ]

    /// Bare verb stems that are also high-frequency financial/crypto nouns; honored as inner-only negators
    /// strictly when verb-cued (`isVerbCuedBareNegator(_:at:)`).
    private static let bareNounAmbiguousInnerNegators: Set<String> = [
        "end", "block"
    ]

    /// Preceding tokens that unambiguously cue bare `"end"` / `"block"` as a verb
    /// (infinitive `"to"`, modals/auxiliaries, direct logical negators, and plural institutional actors).
    private static let bareVerbDirectCues: Set<String> = [
        "to", "will", "would", "could", "can", "may", "might", "should", "must", "shall",
        "do", "does", "did",
        "not", "cannot", "never",
        "regulators", "lawmakers", "courts", "judges", "officials",
        "policymakers", "senators", "ministers", "authorities", "agencies", "banks"
    ]

    /// Single intervening adverbs allowed between a verb cue and bare `"end"` / `"block"`
    /// (e.g., `"Fed will soon end rate hikes"`, `"Fed does not yet end rate hikes"`, `"SEC could still block ETF approval"`).
    private static let bareVerbInterveningAdverbs: Set<String> = [
        "soon", "still", "likely", "yet", "finally", "quickly",
        "immediately", "effectively", "permanently", "temporarily",
        "abruptly", "also", "further", "potentially", "reportedly"
    ]

    /// Following tokens that mark bare `"block"` as a corporate, trading, or blockchain noun phrase
    /// rather than a transitive verb (`"Will Block shares surge?"`, `"Could block trade trigger selloff?"`).
    private static let blockNounFollowers: Set<String> = [
        "inc", "corp", "ltd", "llc", "plc",
        "shares", "stock", "stocks", "earnings", "guidance", "revenue", "profit", "results",
        "q1", "q2", "q3", "q4", "ceo", "cfo",
        "trade", "trades", "sale", "sales", "order", "orders", "deal", "deals",
        "size", "reward", "rewards", "time", "height", "space", "explorer", "production"
    ]

    /// Split-apostrophe `n't` contraction stems (resilient fallback for space-split tokens).
    private static let splitContractionStems: Set<String> = [
        "doesn", "don", "didn", "won", "wouldn",
        "can", "couldn", "isn", "aren", "wasn", "weren",
        "hasn", "haven", "hadn", "shouldn", "mustn", "mightn", "needn", "ain"
    ]

    /// Following tokens indicating `"can T-bills"` / `"won T-note"` rather than `can't` / `won't`.
    private static let treasuryCompoundFollowers: Set<String> = [
        "bill", "bills", "note", "notes", "bond", "bonds", "0", "1", "2", "3"
    ]

    private static let assetMatchers: [(symbol: String, keywords: [String])] = [
        ("BTC/USDT", ["bitcoin", "btc"]),
        ("ETH/USDT", ["ethereum", "eth", "ether"]),
        ("SOL/USDT", ["solana", "sol"]),
        ("XAU/USD", ["gold", "xau", "bullion"]),
        ("EUR/USD", ["euro", "eurozone", "ecb", "european central bank", "lagarde", "eur usd", "eurusd"]),
        ("GBP/USD", ["pound", "sterling", "boe", "bank of england", "bailey", "gbp usd", "gbpusd"]),
        ("USD/JPY", ["yen", "boj", "bank of japan", "ueda", "usd jpy", "usdjpy"]),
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
        (["reserve", "bank", "of", "new", "zealand"], "NZD", 2), (["rbnz"], "NZD", 2),
        (["bank", "of", "canada"], "CAD", 2), (["boc"], "CAD", 2),
        (["swiss", "national", "bank"], "CHF", 2), (["snb"], "CHF", 2),
        // Priority 1: Explicit currency / country identifiers (never bare English pronoun "us")
        (["united", "states"], "USD", 1), (["u", "s"], "USD", 1), (["usd"], "USD", 1), (["dollar"], "USD", 1), (["greenback"], "USD", 1),
        (["eurozone"], "EUR", 1), (["euro"], "EUR", 1), (["eur"], "EUR", 1),
        (["sterling"], "GBP", 1), (["pound"], "GBP", 1), (["gbp"], "GBP", 1),
        (["yen"], "JPY", 1), (["jpy"], "JPY", 1)
    ]

    /// 3-letter fiat ISO codes used to suppress quoted FX pairs (e.g., `"EUR/USD"`, `"USD/JPY"`)
    /// from emitting position-biased `priority = 1` currency cues in `currencyAwarePolarity`.
    private static let fxPairISOCodes: Set<String> = [
        "usd", "eur", "gbp", "jpy", "aud", "cad", "chf", "nzd"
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

    // MARK: - Clause-Aware Lexer (`Unicode.Scalar` Single-Pass O(N))

    private enum BarrierKind: Int, Sendable {
        case soft = 0   // ( ) [ ] — ― non-numeric –/‒ spaced/double -
        case comma = 1  // ,
        case colon = 2  // :
        case hard = 3   // . ; ! ? \n \r \u{0085} \u{2028} \u{2029} | … (and non-colon title->summary join)
    }

    private struct ClauseSegment: Sendable {
        let tokens: [String]
        let colonSentinelIndices: Set<Int>
        let commaSentinelIndices: Set<Int>
        let softBarrierIndices: Set<Int>
        let endedWithColon: Bool

        static let empty = ClauseSegment(
            tokens: [],
            colonSentinelIndices: [],
            commaSentinelIndices: [],
            softBarrierIndices: [],
            endedWithColon: false
        )
    }

    private struct ClauseTokenization: Sendable {
        let normalized: String
        let tokens: [String]
        let clauseIDs: [Int]
        let colonSentinelIndices: Set<Int>
        let commaSentinelIndices: Set<Int>
        let softBarrierIndices: Set<Int>
    }

    private static let clauseBarrierToken = "|"

    /// Curated abbreviations whose trailing `.` never ends a sentence inside financial headlines.
    /// Deliberately excludes units (`pct`, `bps`, `bn`, `bln`, `mln`, `yr`, `mo`, `wk`), `etc`, `est`, and `no`
    /// because they frequently end clauses (`"drops 5 pct. Exchange hack"`, `"No. 1 exchange hack"`).
    private static let nonBreakingAbbreviations: Set<String> = [
        // Prefix titles & honorifics
        "dr", "mr", "mrs", "ms", "prof", "rep", "sen", "gov", "pres", "st",
        // Comparison & editorial prefixes
        "vs", "approx", "fig", "vol",
        // Month abbreviations
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
        // Corporate entity suffixes
        "inc", "corp", "ltd", "co", "plc", "llc"
    ]

    private static func isASCIIDigit(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else { return false }
        return v >= 0x30 && v <= 0x39
    }

    private static func isASCIILetter(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else { return false }
        return v >= 0x61 && v <= 0x7A
    }

    private static func isApostropheScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else { return false }
        switch v {
        case 0x0027, 0x2019, 0x2018, 0x02BC, 0xFF07:
            return true
        default:
            return false
        }
    }

    private static func isCurrencySymbolScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let v = scalar?.value else { return false }
        switch v {
        case 0x0024, // $
             0x20AC, // €
             0x00A3, // £
             0x00A5: // ¥
            return true
        default:
            return false
        }
    }

    private static func isAlnumScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let s = scalar, !isApostropheScalar(s) else { return false }
        return CharacterSet.alphanumerics.contains(s)
    }

    private static func isWordScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let s = scalar, !isApostropheScalar(s) else { return false }
        return CharacterSet.alphanumerics.contains(s) || s.value == 0x26 // '&'
    }

    private static func isWhitespaceScalar(_ scalar: Unicode.Scalar?) -> Bool {
        guard let s = scalar else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(s)
    }

    private static let numericRangeUnitSuffixes: Set<String> = [
        "k", "m", "b", "bn", "mln", "bln", "t", "bp", "bps", "pct", "x", "yr", "y"
    ]

    /// True if the final segment of `token` (after any prior `–`/`‒`) is a numeric literal
    /// optionally followed by a financial unit suffix (e.g., `"90k"`, `"25bp"`, `"25bps"`, `"100m"`).
    private static func isNumericTokenWithUnitSuffix(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        let scalars = token.unicodeScalars
        var start = scalars.startIndex
        var cursor = start
        while cursor < scalars.endIndex {
            let v = scalars[cursor].value
            let nextIdx = scalars.index(after: cursor)
            if v == 0x2013 || v == 0x2012 {
                start = nextIdx
            }
            cursor = nextIdx
        }
        guard start < scalars.endIndex else { return false }
        let first = scalars[start]
        if first.value == 0x002E {
            let secondIdx = scalars.index(after: start)
            guard secondIdx < scalars.endIndex, isASCIIDigit(scalars[secondIdx]) else { return false }
        } else if !isASCIIDigit(first) {
            return false
        }
        var idx = start
        while idx < scalars.endIndex {
            let v = scalars[idx].value
            if (v >= 0x30 && v <= 0x39) || v == 0x002E || v == 0x002C {
                idx = scalars.index(after: idx)
            } else {
                break
            }
        }
        if idx == scalars.endIndex {
            return true
        }
        let suffix = String(token[idx...])
        return numericRangeUnitSuffixes.contains(suffix)
    }

    private static func isHardClauseBarrierScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x003B, // ;
             0x0021, // !
             0x003F, // ?
             0x000A, // \n
             0x000D, // \r
             0x0085, // NEXT LINE
             0x2028, // LINE SEPARATOR
             0x2029, // PARAGRAPH SEPARATOR
             0x007C, // | literal pipe
             0x2026: // … horizontal ellipsis
            return true
        default:
            return false
        }
    }

    private static func isSoftClauseBarrierScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x2014, // — em-dash
             0x2015, // ― horizontal bar
             0x0028, // (
             0x0029, // )
             0x005B, // [
             0x005D: // ]
            return true
        default:
            return false
        }
    }

    private static func tokenizeClauseSegment(_ segment: String) -> ClauseSegment {
        let scalars = Array(segment.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars)
        let count = scalars.count
        guard count > 0 else { return .empty }

        var tokens: [String] = []
        tokens.reserveCapacity(max(8, count / 5))
        var colonIndices = Set<Int>()
        var commaIndices = Set<Int>()
        var softIndices = Set<Int>()
        var currentToken = String()
        currentToken.reserveCapacity(16)
        var lastBarrierKind: BarrierKind? = nil

        func flushToken() {
            if !currentToken.isEmpty {
                tokens.append(currentToken)
                currentToken.removeAll(keepingCapacity: true)
                lastBarrierKind = nil
            }
        }

        func emitBarrier(_ kind: BarrierKind) {
            flushToken()
            guard !tokens.isEmpty else { return }
            if tokens.last != clauseBarrierToken {
                let idx = tokens.count
                tokens.append(clauseBarrierToken)
                lastBarrierKind = kind
                switch kind {
                case .colon: colonIndices.insert(idx)
                case .comma: commaIndices.insert(idx)
                case .soft: softIndices.insert(idx)
                case .hard: break
                }
            } else if let prevKind = lastBarrierKind, kind.rawValue > prevKind.rawValue {
                let idx = tokens.count - 1
                switch prevKind {
                case .colon: colonIndices.remove(idx)
                case .comma: commaIndices.remove(idx)
                case .soft: softIndices.remove(idx)
                case .hard: break
                }
                lastBarrierKind = kind
                switch kind {
                case .colon: colonIndices.insert(idx)
                case .comma: commaIndices.insert(idx)
                case .soft: softIndices.insert(idx)
                case .hard: break
                }
            }
        }

        var i = 0
        while i < count {
            let scalar = scalars[i]
            let prev: Unicode.Scalar? = i > 0 ? scalars[i - 1] : nil
            let next: Unicode.Scalar? = (i + 1 < count) ? scalars[i + 1] : nil
            let next2: Unicode.Scalar? = (i + 2 < count) ? scalars[i + 2] : nil

            // Check apostrophes BEFORE word scalars so U+02BC (Unicode category Lm) is reachable.
            if isApostropheScalar(scalar) {
                // 1. Word-final possessive 's (Fed's, Powell’s, BoEʼs, S&P 500's, U.S.'s) -> strip 's
                let hasWordBefore = !currentToken.isEmpty
                    || (prev?.value == 0x002E && tokens.last != nil && tokens.last != clauseBarrierToken)
                if hasWordBefore && next?.value == 0x0073 && !isWordScalar(next2) {
                    flushToken()
                    i += 2
                    continue
                }
                // 2. Negative n't contraction (doesn't, won’t, doesnʼt, can't, ...) -> single ASCII token
                if !currentToken.isEmpty && prev?.value == 0x006E && next?.value == 0x0074 && !isWordScalar(next2) {
                    currentToken.append("'t")
                    i += 2
                    continue
                }
                // 3. Single quotes ('no rate cuts'), plural possessives (markets'), other contractions -> plain separator
                flushToken()
                i += 1
                continue
            }

            if isWordScalar(scalar) {
                currentToken.unicodeScalars.append(scalar)
                i += 1
                continue
            }

            if scalar.value == 0x002E { // '.'
                // 1. Decimal numbers (3.0%, 0.25%, $100.5M, .25%)
                if (isASCIIDigit(prev) && isASCIIDigit(next)) || (!isAlnumScalar(prev) && isASCIIDigit(next)) {
                    currentToken.append(".")
                    i += 1
                    continue
                }
                // 2. Internal dot before alphanumeric (U.S., U.K., E.U., BTC.D, BRK.B, Crypto.com, e.g.)
                if isAlnumScalar(next) {
                    flushToken()
                    i += 1
                    continue
                }
                // 3. Trailing dot on single ASCII letter (U.S., U.K., E.U., a.m.) or known non-breaking abbreviation
                if !currentToken.isEmpty {
                    let isSingleASCIILetter = currentToken.utf8.count == 1
                        && isASCIILetter(currentToken.unicodeScalars.first)
                    if isSingleASCIILetter || nonBreakingAbbreviations.contains(currentToken) {
                        flushToken()
                        i += 1
                        continue
                    }
                }
                // 4. Sentence-ending period (or 5%., 3.0., "drops"., ...)
                emitBarrier(.hard)
                i += 1
                continue
            }

            if scalar.value == 0x002C { // ','
                if isASCIIDigit(prev) && isASCIIDigit(next) {
                    currentToken.append(",")
                    i += 1
                    continue
                }
                emitBarrier(.comma)
                i += 1
                continue
            }

            if scalar.value == 0x003A { // ':'
                if isASCIIDigit(prev) && isASCIIDigit(next) {
                    currentToken.append(":")
                    i += 1
                    continue
                }
                emitBarrier(.colon)
                i += 1
                continue
            }

            if scalar.value == 0x2013 || scalar.value == 0x2012 { // '–' en-dash / '‒' figure dash
                let prev2: Unicode.Scalar? = i >= 2 ? scalars[i - 2] : nil
                let next3: Unicode.Scalar? = (i + 3 < count) ? scalars[i + 3] : nil

                let leftIsDigit = isASCIIDigit(prev) && !currentToken.isEmpty
                let leftIsPctDigit = (prev?.value == 0x0025) && isASCIIDigit(prev2)
                    && currentToken.isEmpty && tokens.last != nil && tokens.last != clauseBarrierToken
                let leftIsUnitNum = !currentToken.isEmpty && isNumericTokenWithUnitSuffix(currentToken)
                let leftIsNumeric = leftIsDigit || leftIsPctDigit || leftIsUnitNum

                let rightIsPlainNum = isASCIIDigit(next) || (next?.value == 0x002E && isASCIIDigit(next2))
                let rightIsCurrencyNum = isCurrencySymbolScalar(next)
                    && (isASCIIDigit(next2) || (next2?.value == 0x002E && isASCIIDigit(next3)))

                if leftIsNumeric && (rightIsPlainNum || rightIsCurrencyNum) {
                    if leftIsPctDigit {
                        currentToken = tokens.removeLast()
                    }
                    currentToken.unicodeScalars.append(scalar)
                    i += rightIsCurrencyNum ? 2 : 1
                    continue
                }

                emitBarrier(.soft)
                i += 1
                continue
            }

            if scalar.value == 0x002D { // '-'
                if (isWhitespaceScalar(prev) && isWhitespaceScalar(next)) || prev?.value == 0x002D || next?.value == 0x002D {
                    emitBarrier(.soft)
                } else {
                    flushToken()
                }
                i += 1
                continue
            }

            if isHardClauseBarrierScalar(scalar) {
                emitBarrier(.hard)
                i += 1
                continue
            }

            if isSoftClauseBarrierScalar(scalar) {
                emitBarrier(.soft)
                i += 1
                continue
            }

            flushToken()
            i += 1
        }

        flushToken()
        let endedWithColon = (tokens.last == clauseBarrierToken) && colonIndices.contains(tokens.count - 1)
        while tokens.last == clauseBarrierToken {
            let removedIdx = tokens.count - 1
            colonIndices.remove(removedIdx)
            commaIndices.remove(removedIdx)
            softIndices.remove(removedIdx)
            tokens.removeLast()
        }
        return ClauseSegment(
            tokens: tokens,
            colonSentinelIndices: colonIndices,
            commaSentinelIndices: commaIndices,
            softBarrierIndices: softIndices,
            endedWithColon: endedWithColon
        )
    }

    private static func clauseTokenize(title: String, summary: String?) -> ClauseTokenization {
        let titleSeg = tokenizeClauseSegment(title)
        let summarySeg = summary.map(tokenizeClauseSegment) ?? .empty

        let tokens: [String]
        var colonIndices = titleSeg.colonSentinelIndices
        var commaIndices = titleSeg.commaSentinelIndices
        var softIndices = titleSeg.softBarrierIndices
        if !titleSeg.tokens.isEmpty && !summarySeg.tokens.isEmpty {
            let joinIdx = titleSeg.tokens.count
            if titleSeg.endedWithColon {
                colonIndices.insert(joinIdx)
            }
            let offset = joinIdx + 1
            for idx in summarySeg.colonSentinelIndices {
                colonIndices.insert(idx + offset)
            }
            for idx in summarySeg.commaSentinelIndices {
                commaIndices.insert(idx + offset)
            }
            for idx in summarySeg.softBarrierIndices {
                softIndices.insert(idx + offset)
            }
            tokens = titleSeg.tokens + [clauseBarrierToken] + summarySeg.tokens
        } else if !titleSeg.tokens.isEmpty {
            tokens = titleSeg.tokens
        } else {
            tokens = summarySeg.tokens
            colonIndices = summarySeg.colonSentinelIndices
            commaIndices = summarySeg.commaSentinelIndices
            softIndices = summarySeg.softBarrierIndices
        }

        var clauseIDs: [Int] = []
        clauseIDs.reserveCapacity(tokens.count)
        var currentClause = 0
        for tok in tokens {
            if tok == clauseBarrierToken {
                currentClause += 1
                clauseIDs.append(-1)
            } else {
                clauseIDs.append(currentClause)
            }
        }

        let normalized = tokens.isEmpty ? " " : " \(tokens.joined(separator: " ")) "
        return ClauseTokenization(
            normalized: normalized,
            tokens: tokens,
            clauseIDs: clauseIDs,
            colonSentinelIndices: colonIndices,
            commaSentinelIndices: commaIndices,
            softBarrierIndices: softIndices
        )
    }

    /// Clause boundaries (`"|"`), prepositions, and coordinating/subordinating conjunctions that bound negation scope.
    /// Deliberately excludes `"yet"` so `"Fed does not yet rule out rate hike"` and `"Powell not yet hawkish"` remain intact.
    private static let negationClauseBarriers: Set<String> = [
        clauseBarrierToken,
        "on", "after", "as", "amid", "amidst", "following", "over", "because",
        "despite", "while", "when", "if", "but", "from", "due",
        "with", "in", "into", "before", "by", "for", "than", "that",
        "and", "or", "&",
        "though", "although", "then",
        "during", "under", "ahead", "toward", "towards", "through", "against", "until", "since"
    ]

    /// Causal/attribution participial verbs opening a result or reason phrase
    /// (`"Bitcoin drops sparking selloff"`, `"Exchange halts withdrawals citing hack"`).
    /// Direct `not`/`never`/`n't` immediately preceding them (`"not sparking rally"`, `"not fearing crash"`) remains honored.
    private static let causalParticipleBarriers: Set<String> = [
        "sparking", "triggering", "causing", "fueling", "fuelling", "prompting",
        "citing", "blaming", "fearing"
    ]

    /// Affirmative idioms where `"no <word>"` asserts rather than negates (`"No doubt rate hike is coming"`).
    private static let affirmativeNoFollowers: Set<String> = [
        "doubt", "surprise", "wonder", "question", "secret"
    ]

    /// Necessity/appetite nouns in `"no <noun> for <term>"` that genuinely negate `<term>`
    /// (`"Fed sees no need for rate cuts"`, `"Powell in no rush for a rate cut"`).
    private static let noForNegationNouns: Set<String> = [
        "need", "rush", "case", "room", "urgency", "appetite"
    ]

    /// Verbs/adjectives immediately before `"that"` that genuinely negate the complement clause
    /// (logical negators `"not"`, `"never"`, and contractions are handled via `matchDirectLogicalBefore`).
    private static let directThatNegators: Set<String> = [
        "unlikely", "denies", "denied", "deny", "denying"
    ]

    private static func isSplitContraction(_ tokens: [String], endingAt idx: Int) -> Bool {
        guard idx >= 1, tokens[idx] == "t" else { return false }
        let stem = tokens[idx - 1]
        guard splitContractionStems.contains(stem) else { return false }
        if (stem == "can" || stem == "won"), idx + 1 < tokens.count,
           treasuryCompoundFollowers.contains(tokens[idx + 1]) {
            return false
        }
        return true
    }

    private static func isApostropheContraction(_ token: String) -> Bool {
        token.contains("'") && outerCapableSingleNegators.contains(token)
    }

    private static func isTwoWordPhrasalNegator(_ first: String, _ second: String) -> Bool {
        switch (first, second) {
        case ("rules", "out"), ("ruled", "out"), ("ruling", "out"), ("rule", "out"),
             ("walks", "back"), ("walked", "back"), ("walking", "back"), ("walk", "back"),
             ("holds", "off"), ("held", "off"), ("holding", "off"), ("hold", "off"),
             ("pushes", "back"), ("pushed", "back"), ("pushing", "back"), ("push", "back"),
             ("backs", "off"), ("backed", "off"), ("backing", "off"), ("back", "off"):
            return true
        default:
            return false
        }
    }

    private static func isPhrasalPrepositionTriple(_ first: String, _ second: String, _ prep: String) -> Bool {
        switch (first, second, prep) {
        case ("holds", "off", "on"), ("held", "off", "on"), ("holding", "off", "on"), ("hold", "off", "on"),
             ("holds", "off", "from"), ("held", "off", "from"), ("holding", "off", "from"), ("hold", "off", "from"),
             ("walks", "back", "on"), ("walked", "back", "on"), ("walking", "back", "on"), ("walk", "back", "on"),
             ("walks", "back", "from"), ("walked", "back", "from"), ("walking", "back", "from"), ("walk", "back", "from"),
             ("pushes", "back", "on"), ("pushed", "back", "on"), ("pushing", "back", "on"), ("push", "back", "on"),
             ("pushes", "back", "against"), ("pushed", "back", "against"), ("pushing", "back", "against"), ("push", "back", "against"),
             ("backs", "off", "on"), ("backed", "off", "on"), ("backing", "off", "on"), ("back", "off", "on"),
             ("backs", "off", "from"), ("backed", "off", "from"), ("backing", "off", "from"), ("back", "off", "from"):
            return true
        default:
            return false
        }
    }

    /// Matches `not`, `never`, or an `n't` contraction immediately preceding `barrierIdx`.
    /// Returns the start index of the matched negator, or `nil`.
    private static func matchDirectLogicalBefore(_ tokens: [String], barrierIdx: Int) -> Int? {
        if barrierIdx >= 1 {
            let prev = tokens[barrierIdx - 1]
            if prev == "not" || prev == "never" || isApostropheContraction(prev) {
                return barrierIdx - 1
            }
        }
        if barrierIdx >= 2 && isSplitContraction(tokens, endingAt: barrierIdx - 1) {
            return barrierIdx - 2
        }
        return nil
    }

    private static func isBareVerbCueEnding(at pos: Int, in tokens: [String]) -> Bool {
        guard pos >= 0, pos < tokens.count else { return false }
        let prev = tokens[pos]
        if bareVerbDirectCues.contains(prev) || isApostropheContraction(prev) {
            return true
        }
        return isSplitContraction(tokens, endingAt: pos)
    }

    private static func isVerbCuedBareNegator(_ tokens: [String], at idx: Int) -> Bool {
        let tok = tokens[idx]
        if tok == "end" {
            if idx + 1 < tokens.count && tokens[idx + 1] == "of" {
                return false
            }
        } else if tok == "block" {
            if idx + 1 < tokens.count && blockNounFollowers.contains(tokens[idx + 1]) {
                return false
            }
        } else {
            return false
        }

        if idx >= 1 && isBareVerbCueEnding(at: idx - 1, in: tokens) {
            return true
        }
        if idx >= 2 && bareVerbInterveningAdverbs.contains(tokens[idx - 1])
            && isBareVerbCueEnding(at: idx - 2, in: tokens) {
            return true
        }
        return false
    }

    private static func isInnerOnlyNegator(_ tokens: [String], at idx: Int) -> Bool {
        let tok = tokens[idx]
        if innerOnlySingleNegators.contains(tok) {
            return true
        }
        if bareNounAmbiguousInnerNegators.contains(tok) {
            return isVerbCuedBareNegator(tokens, at: idx)
        }
        return false
    }

    /// Matches `prevent* [<0..2 non-barrier object tokens>] from` on outer hops (`!isInnerSearch`)
    /// so `"Hotter inflation prevents Fed from pausing rate hikes"` and
    /// `"Court prevents SEC from blocking ETF approval"` preserve double-negation parity
    /// without crossing `"from"` on inner-search nouns (`"Bailout prevents bankruptcy from outflows"`).
    private static func matchPreventBeforeFrom(_ tokens: [String], fromIdx: Int) -> Int? {
        for dist in 1...3 {
            let pos = fromIdx - dist
            guard pos >= 0 else { break }
            let cand = tokens[pos]
            if preventNegators.contains(cand) {
                return pos
            }
            if negationClauseBarriers.contains(cand) || causalParticipleBarriers.contains(cand) {
                return nil
            }
        }
        return nil
    }

    /// Clause-scoped negation parity evaluator.
    /// Scans backward from `matchStart` in chained 3-token hops within the same clause (bounded by `"|"`
    /// and preposition/conjunction barriers), counting distinct negators without double-counting multi-word
    /// negators or contractions. Odd parity -> negated (`true`); even parity -> double-negated / un-negated (`false`).
    private static func isNegated(tokens: [String], before matchStart: Int) -> Bool {
        guard matchStart > 0, matchStart <= tokens.count else { return false }

        var negatorCount = 0
        var anchor = matchStart
        let maxReach = 3

        while anchor > 0 {
            let windowStart = max(0, anchor - maxReach)
            let isInnerSearch = (negatorCount == 0)
            var foundNegatorStart: Int? = nil
            var idx = anchor - 1

            while idx >= windowStart {
                let tok = tokens[idx]

                // 1. Clause/preposition/conjunction barriers (with zero-false-positive English exceptions)
                if negationClauseBarriers.contains(tok) {
                    if tok == "on" || tok == "from" || tok == "against" {
                        if idx >= 2 && isPhrasalPrepositionTriple(tokens[idx - 2], tokens[idx - 1], tok) {
                            negatorCount += 1
                            foundNegatorStart = idx - 2
                            break
                        }
                        if tok == "from", !isInnerSearch,
                           let preventStart = matchPreventBeforeFrom(tokens, fromIdx: idx) {
                            negatorCount += 1
                            foundNegatorStart = preventStart
                            break
                        }
                        return (negatorCount % 2) == 1
                    }

                    if tok == "for" {
                        if let directStart = matchDirectLogicalBefore(tokens, barrierIdx: idx) {
                            negatorCount += 1
                            foundNegatorStart = directStart
                            break
                        }
                        if idx >= 2 && tokens[idx - 2] == "no" && noForNegationNouns.contains(tokens[idx - 1]) {
                            negatorCount += 1
                            foundNegatorStart = idx - 2
                            break
                        }
                        return (negatorCount % 2) == 1
                    }

                    if tok == "as" && isInnerSearch {
                        if let directStart = matchDirectLogicalBefore(tokens, barrierIdx: idx) {
                            negatorCount += 1
                            foundNegatorStart = directStart
                            break
                        }
                        return (negatorCount % 2) == 1
                    }

                    if tok == "that" {
                        if let directStart = matchDirectLogicalBefore(tokens, barrierIdx: idx) {
                            negatorCount += 1
                            foundNegatorStart = directStart
                            break
                        }
                        if idx >= 1 && directThatNegators.contains(tokens[idx - 1]) {
                            negatorCount += 1
                            foundNegatorStart = idx - 1
                            break
                        }
                        return (negatorCount % 2) == 1
                    }

                    return (negatorCount % 2) == 1
                }

                // 2. Causal participle barriers ("Bitcoin drops sparking selloff" vs "not sparking rally")
                if causalParticipleBarriers.contains(tok) {
                    if isInnerSearch, let directStart = matchDirectLogicalBefore(tokens, barrierIdx: idx) {
                        negatorCount += 1
                        foundNegatorStart = directStart
                        break
                    }
                    return (negatorCount % 2) == 1
                }

                // 3. Terminal prepositional/coordinating negators ("without", "nor")
                if tok == "without" {
                    negatorCount += 1
                    if matchDirectLogicalBefore(tokens, barrierIdx: idx) != nil {
                        negatorCount += 1
                    }
                    return (negatorCount % 2) == 1
                }

                if tok == "nor" {
                    negatorCount += 1
                    return (negatorCount % 2) == 1
                }

                // 4. Split contractions ("doesn't" -> ["doesn", "t"])
                if isSplitContraction(tokens, endingAt: idx) {
                    negatorCount += 1
                    foundNegatorStart = idx - 1
                    break
                }

                // 5. Two-word phrasal negators ("rules out", "walk back", "hold off", ...)
                if idx >= 1 && isTwoWordPhrasalNegator(tokens[idx - 1], tok) {
                    negatorCount += 1
                    foundNegatorStart = idx - 1
                    break
                }

                // 6. Single-word negators (with affirmative-idiom guards)
                if tok == "not", idx + 1 < anchor,
                   tokens[idx + 1] == "only" || tokens[idx + 1] == "just" {
                    idx -= 1
                    continue
                }
                if tok == "no", idx + 1 < anchor,
                   affirmativeNoFollowers.contains(tokens[idx + 1]) {
                    idx -= 1
                    continue
                }

                if outerCapableSingleNegators.contains(tok) {
                    negatorCount += 1
                    foundNegatorStart = idx
                    break
                }

                if isInnerOnlyNegator(tokens, at: idx) {
                    if isInnerSearch {
                        negatorCount += 1
                        foundNegatorStart = idx
                        break
                    } else {
                        // Inner-only action verb (e.g. "drops", "halts") cannot invert another negator.
                        return (negatorCount % 2) == 1
                    }
                }

                idx -= 1
            }

            if let nextAnchor = foundNegatorStart {
                anchor = nextAnchor
            } else {
                break
            }
        }

        return (negatorCount % 2) == 1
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
        let tokenized = clauseTokenize(title: title, summary: summary)
        let normalized = tokenized.normalized
        let tokens = tokenized.tokens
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
    /// Applies clause-scoped negation parity, FX-pair cue suppression, O(1) dual colon/soft-barrier
    /// speaker-prefix scoping, and 4-tier clause/word-distance/priority-ordered central-bank attribution
    /// (avoiding the English `" us "` pronoun bug).
    public static func currencyAwarePolarity(for item: BreakingNewsItem, asset: AssetDescriptor) -> Double {
        let tokenized = clauseTokenize(title: item.title, summary: item.summary)
        let tokens = tokenized.tokens
        guard !tokens.isEmpty else { return item.polarityScore }

        // Suppress standalone `priority = 1` cues inside explicit FX pairs (e.g. "EUR/USD", "USD/JPY")
        // so quoted instruments never override explicit central banks or flip polarity via left/right token order.
        var fxPairIndices = Set<Int>()
        if tokens.count >= 2 {
            for i in 0..<(tokens.count - 1) {
                if fxPairISOCodes.contains(tokens[i]),
                   fxPairISOCodes.contains(tokens[i + 1]),
                   tokens[i] != tokens[i + 1],
                   tokenized.clauseIDs[i] == tokenized.clauseIDs[i + 1] {
                    fxPairIndices.insert(i)
                    fxPairIndices.insert(i + 1)
                }
            }
        }

        struct TokenSpan {
            let start: Int
            let end: Int
            let clause: Int
        }

        var hawkishAnchors: [TokenSpan] = []
        var dovishAnchors: [TokenSpan] = []

        for phrase in hawkishStancePhrases {
            for idx in findPhraseOccurrences(phrase, in: tokens) {
                let span = TokenSpan(start: idx, end: idx + phrase.count - 1, clause: tokenized.clauseIDs[idx])
                if isNegated(tokens: tokens, before: idx) {
                    dovishAnchors.append(span)
                } else {
                    hawkishAnchors.append(span)
                }
            }
        }
        for phrase in dovishStancePhrases {
            for idx in findPhraseOccurrences(phrase, in: tokens) {
                let span = TokenSpan(start: idx, end: idx + phrase.count - 1, clause: tokenized.clauseIDs[idx])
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

        // Precompute O(1) prefix counts for non-barrier word distance & barrier-kind range queries.
        let tokenCount = tokens.count
        var nonBarrierPrefix = [Int](repeating: 0, count: tokenCount + 1)
        var hardPrefix = [Int](repeating: 0, count: tokenCount + 1)
        var commaPrefix = [Int](repeating: 0, count: tokenCount + 1)
        var colonPrefix = [Int](repeating: 0, count: tokenCount + 1)
        var softPrefix = [Int](repeating: 0, count: tokenCount + 1)
        var lastColonBefore = [Int](repeating: -1, count: tokenCount + 1)
        var nextSoftBarrier = [Int](repeating: tokenCount, count: tokenCount + 1)

        for i in 0..<tokenCount {
            let isBarrier = (tokens[i] == clauseBarrierToken)
            let isColon = isBarrier && tokenized.colonSentinelIndices.contains(i)
            let isComma = isBarrier && tokenized.commaSentinelIndices.contains(i)
            let isSoft = isBarrier && tokenized.softBarrierIndices.contains(i)
            let isHard = isBarrier && !isColon && !isComma && !isSoft
            nonBarrierPrefix[i + 1] = nonBarrierPrefix[i] + (isBarrier ? 0 : 1)
            hardPrefix[i + 1] = hardPrefix[i] + (isHard ? 1 : 0)
            commaPrefix[i + 1] = commaPrefix[i] + (isComma ? 1 : 0)
            colonPrefix[i + 1] = colonPrefix[i] + (isColon ? 1 : 0)
            softPrefix[i + 1] = softPrefix[i] + (isSoft ? 1 : 0)
            lastColonBefore[i + 1] = isColon ? i : lastColonBefore[i]
        }
        for i in stride(from: tokenCount - 1, through: 0, by: -1) {
            let isSoft = (tokens[i] == clauseBarrierToken) && tokenized.softBarrierIndices.contains(i)
            nextSoftBarrier[i] = isSoft ? i : nextSoftBarrier[i + 1]
        }

        func isPrefixScopedCB(cueEnd: Int, anchorStart: Int) -> Bool {
            let scanStart = cueEnd + 1
            guard scanStart < anchorStart else { return false }

            // 1. Colon speaker prefix: last colon strictly in scanStart..<anchorStart,
            //    <= 3 non-barrier tokens from cueEnd to colon, only soft/colon barriers before colon,
            //    and only comma/soft barriers after colon (no hard '.', ';', '!', '?', or title->summary seam).
            let colonIdx = lastColonBefore[anchorStart]
            if colonIdx >= scanStart {
                let wordsBeforeColon = nonBarrierPrefix[colonIdx] - nonBarrierPrefix[scanStart]
                let hardOrCommaBeforeColon = (hardPrefix[colonIdx] - hardPrefix[scanStart])
                    + (commaPrefix[colonIdx] - commaPrefix[scanStart])
                let hardOrColonAfterColon = (hardPrefix[anchorStart] - hardPrefix[colonIdx + 1])
                    + (colonPrefix[anchorStart] - colonPrefix[colonIdx + 1])
                if wordsBeforeColon <= 3 && hardOrCommaBeforeColon == 0 && hardOrColonAfterColon == 0 {
                    return true
                }
            }

            // 2. Soft-barrier prefix (no colon): ONLY soft barriers in scanStart..<anchorStart,
            //    0 non-barrier tokens before the first soft barrier, and at most 2 soft barriers total
            //    (e.g., "European Central Bank (ECB) ...", "[ECB] ...", "(Fed) ...", "ECB — ...",
            //    while blocking verb+em-dash two-clause splits like "ECB pauses — hotter inflation lifts dollar").
            let nonSoftBarriers = (hardPrefix[anchorStart] - hardPrefix[scanStart])
                + (commaPrefix[anchorStart] - commaPrefix[scanStart])
                + (colonPrefix[anchorStart] - colonPrefix[scanStart])
            let firstSoft = nextSoftBarrier[scanStart]
            if nonSoftBarriers == 0 && firstSoft < anchorStart {
                let wordsBeforeSoft = nonBarrierPrefix[firstSoft] - nonBarrierPrefix[scanStart]
                let softCount = softPrefix[anchorStart] - softPrefix[scanStart]
                if wordsBeforeSoft == 0 && softCount <= 2 {
                    return true
                }
            }

            return false
        }

        // Clause-, 4-tier-, and non-barrier word-distance central-bank attribution:
        // rank strictly by (effectiveClauseDistance asc, tier asc, wordDistance asc, priority desc, isBeforeAnchor, tokenIndex asc).
        struct CBCandidate {
            let currency: String
            let tokenIndex: Int
            let effectiveClauseDistance: Int
            let tier: Int
            let wordDistance: Int
            let priority: Int
            let isBeforeAnchor: Bool
        }

        var candidates: [CBCandidate] = []
        for cue in cbCurrencyCues {
            for pos in findPhraseOccurrences(cue.phrase, in: tokens) {
                if cue.priority == 1 && cue.phrase.count == 1 && fxPairIndices.contains(pos) {
                    continue
                }
                let cueEnd = pos + cue.phrase.count - 1
                let cueClause = tokenized.clauseIDs[pos]
                var bestClauseDist = Int.max
                var bestTier = Int.max
                var bestWordDist = Int.max
                var beforeBest = false

                for anchor in anchorSpans {
                    let isNativeSameClause = (cueClause == anchor.clause)
                    let isPrefixCB = (cue.priority == 2)
                        && (cueClause < anchor.clause)
                        && isPrefixScopedCB(cueEnd: cueEnd, anchorStart: anchor.start)
                    let effClauseDist = (isNativeSameClause || isPrefixCB) ? 0 : abs(cueClause - anchor.clause)

                    let wordDist: Int
                    if cueEnd < anchor.start {
                        wordDist = 1 + (nonBarrierPrefix[anchor.start] - nonBarrierPrefix[cueEnd + 1])
                    } else if pos > anchor.end {
                        wordDist = 1 + (nonBarrierPrefix[pos] - nonBarrierPrefix[anchor.end + 1])
                    } else {
                        wordDist = 0
                    }
                    let isBefore = cueEnd <= anchor.start

                    let tier: Int
                    if effClauseDist == 0 {
                        if isNativeSameClause {
                            if cue.priority == 2 {
                                // Native subject or directly adjacent adjective-modifier CB -> tier 0;
                                // trailing non-adjacent object CB ("... hits Fed outlook") -> tier 2.
                                tier = (isBefore || wordDist <= 1) ? 0 : 2
                            } else {
                                // Direct pre-anchor modifier ("U.S. CPI surges", "BoJ eyes U.S. rate hike") -> tier 0;
                                // all other same-clause priority == 1 currencies -> tier 3.
                                tier = (isBefore && wordDist == 1) ? 0 : 3
                            }
                        } else {
                            // Prefix-scoped priority == 2 CB (colon speaker prefix or soft-barrier prefix).
                            tier = 1
                        }
                    } else {
                        tier = 3
                    }

                    let isBetter: Bool
                    if effClauseDist != bestClauseDist {
                        isBetter = effClauseDist < bestClauseDist
                    } else if tier != bestTier {
                        isBetter = tier < bestTier
                    } else if wordDist != bestWordDist {
                        isBetter = wordDist < bestWordDist
                    } else {
                        isBetter = isBefore && !beforeBest
                    }
                    if isBetter {
                        bestClauseDist = effClauseDist
                        bestTier = tier
                        bestWordDist = wordDist
                        beforeBest = isBefore
                    }
                }

                candidates.append(CBCandidate(
                    currency: cue.currency,
                    tokenIndex: pos,
                    effectiveClauseDistance: bestClauseDist,
                    tier: bestTier,
                    wordDistance: bestWordDist,
                    priority: cue.priority,
                    isBeforeAnchor: beforeBest
                ))
            }
        }

        let bestCB = candidates.min { lhs, rhs in
            if lhs.effectiveClauseDistance != rhs.effectiveClauseDistance {
                return lhs.effectiveClauseDistance < rhs.effectiveClauseDistance
            }
            if lhs.tier != rhs.tier {
                return lhs.tier < rhs.tier
            }
            if lhs.wordDistance != rhs.wordDistance {
                return lhs.wordDistance < rhs.wordDistance
            }
            if lhs.priority != rhs.priority {
                return lhs.priority > rhs.priority
            }
            if lhs.isBeforeAnchor != rhs.isBeforeAnchor {
                return lhs.isBeforeAnchor
            }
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
            // If an unrelated central bank (e.g. RBA/AUD, RBNZ/NZD) drove the headline, do not leak its raw polarity onto USD/EUR pairs.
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
