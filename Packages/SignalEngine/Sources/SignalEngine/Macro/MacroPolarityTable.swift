import Foundation

/// Distinguishes discount-rate/inflation macro surprises from real-economy growth surprises
/// so pro-growth USD beats (`GDP`, `Retail Sales`, `ISM/PMI`, `NFP`) do not hardcode SHORT equities.
public enum MacroTransmissionChannel: String, Codable, Sendable, Equatable, Hashable {
    case inflationAndRates
    case realGrowth
}

public enum MacroPolarityTable {
    /// Normalizes indicator titles into space-padded alphanumeric tokens for whole-word boundary matching
    /// (preventing substring collisions such as `"Optimism"` -> `.ismPmi`).
    private static func normalizedIndicatorTokens(_ rawName: String) -> String {
        var out = String()
        out.reserveCapacity(rawName.count + 2)
        out.append(" ")
        var lastWasSpace = true
        for scalar in rawName.lowercased().unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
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

    private static func hasWholeTerm(_ padded: String, _ term: String) -> Bool {
        padded.contains(" \(term) ")
    }

    /// Maps raw multi-source indicator names (e.g., `mql5` "CPI y/y" or `fxempire` "Inflation Rate YoY")
    /// to a canonical indicator key using whole-word boundary matching (excluding `"minutes"` and `"speaks"`).
    public static func canonicalIndicator(for rawName: String) -> CanonicalMacroIndicator? {
        let norm = normalizedIndicatorTokens(rawName)

        if hasWholeTerm(norm, "core cpi") || (hasWholeTerm(norm, "core") && hasWholeTerm(norm, "inflation")) {
            return .coreCpi
        }
        if hasWholeTerm(norm, "cpi") || hasWholeTerm(norm, "consumer price index") || hasWholeTerm(norm, "inflation rate") {
            return .cpi
        }
        if hasWholeTerm(norm, "core pce") {
            return .corePce
        }
        if hasWholeTerm(norm, "pce price") || hasWholeTerm(norm, "personal consumption expenditures") {
            return .pce
        }
        if hasWholeTerm(norm, "nonfarm payroll") || hasWholeTerm(norm, "nonfarm payrolls")
            || hasWholeTerm(norm, "non farm payroll") || hasWholeTerm(norm, "non farm payrolls")
            || hasWholeTerm(norm, "non farm employment") || hasWholeTerm(norm, "nfp") {
            return .nfp
        }
        if hasWholeTerm(norm, "unemployment rate") || hasWholeTerm(norm, "jobless rate") {
            return .unemploymentRate
        }
        if hasWholeTerm(norm, "initial jobless") || hasWholeTerm(norm, "jobless claims")
            || hasWholeTerm(norm, "continuing claims") || hasWholeTerm(norm, "unemployment claims")
            || hasWholeTerm(norm, "claimant count") {
            return .initialJoblessClaims
        }

        // Exclude non-decision central bank speeches, minutes, testimony, and press conferences from rate decisions
        let isSpeechOrMinutes = hasWholeTerm(norm, "minutes")
            || hasWholeTerm(norm, "speaks")
            || hasWholeTerm(norm, "speech")
            || hasWholeTerm(norm, "testifies")
            || hasWholeTerm(norm, "testimony")
            || hasWholeTerm(norm, "press conference")
            || (hasWholeTerm(norm, "statement") && !hasWholeTerm(norm, "rate"))
        if !isSpeechOrMinutes && (
            hasWholeTerm(norm, "interest rate") || hasWholeTerm(norm, "fed funds")
            || hasWholeTerm(norm, "rate decision") || hasWholeTerm(norm, "fomc")
            || hasWholeTerm(norm, "ecb rate") || hasWholeTerm(norm, "boe rate")
            || hasWholeTerm(norm, "boj rate") || hasWholeTerm(norm, "cash rate")
            || hasWholeTerm(norm, "official bank rate")
        ) {
            return .centralBankRate
        }
        if hasWholeTerm(norm, "gdp") || hasWholeTerm(norm, "gross domestic product") {
            return .gdp
        }
        if hasWholeTerm(norm, "retail sales") {
            return .retailSales
        }
        if hasWholeTerm(norm, "ism") || hasWholeTerm(norm, "pmi") {
            return .ismPmi
        }
        if hasWholeTerm(norm, "ppi") || hasWholeTerm(norm, "producer price") {
            return .ppi
        }
        if hasWholeTerm(norm, "average hourly earnings") || hasWholeTerm(norm, "wage growth") {
            return .averageHourlyEarnings
        }
        return nil
    }

    /// Maps a canonical macro indicator to its primary cross-asset transmission channel.
    public static func transmissionChannel(for indicator: CanonicalMacroIndicator?) -> MacroTransmissionChannel {
        switch indicator {
        case .cpi, .coreCpi, .pce, .corePce, .ppi, .centralBankRate, .averageHourlyEarnings:
            return .inflationAndRates
        case .gdp, .retailSales, .ismPmi, .nfp, .unemploymentRate, .initialJoblessClaims:
            return .realGrowth
        case nil:
            return .inflationAndRates
        }
    }

    /// True if a HIGHER-than-forecast reading is hawkish / bullish for the publishing currency.
    /// False if a HIGHER-than-forecast reading is dovish / bearish (e.g. Unemployment Rate, Jobless Claims).
    public static func isHigherHawkish(for indicator: CanonicalMacroIndicator) -> Bool {
        switch indicator {
        case .unemploymentRate, .initialJoblessClaims:
            return false
        case .cpi, .coreCpi, .pce, .corePce, .nfp, .centralBankRate,
             .gdp, .retailSales, .ismPmi, .ppi, .averageHourlyEarnings:
            return true
        }
    }

    /// Relative macro market-moving weight for simultaneous release cluster resolution.
    public static func clusterWeight(for indicator: CanonicalMacroIndicator?) -> Double {
        switch indicator {
        case .centralBankRate: return 3.0
        case .cpi, .coreCpi, .nfp: return 2.5
        case .pce, .corePce, .unemploymentRate: return 2.0
        case .gdp, .retailSales, .ismPmi, .ppi, .averageHourlyEarnings: return 1.3
        case .initialJoblessClaims: return 1.0
        case nil: return 0.8
        }
    }

    /// Maps a publishing currency's hawkish/dovish stance into concrete cross-market directional impacts,
    /// honoring `.inflationAndRates` vs `.realGrowth` equity/crypto transmission.
    public static func directionalImpacts(
        currency: String,
        stance: MacroStance,
        channel: MacroTransmissionChannel = .inflationAndRates
    ) -> [AssetMacroImpact] {
        let ccy = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard stance == .hawkish || stance == .dovish else {
            return [AssetMacroImpact(assetLabel: ccy, direction: .neutral)]
        }

        let isHawkish = (stance == .hawkish)
        switch ccy {
        case "USD":
            let equityDir: TradeDirection
            let cryptoDir: TradeDirection
            switch channel {
            case .inflationAndRates:
                equityDir = isHawkish ? .short : .long
                cryptoDir = isHawkish ? .short : .long
            case .realGrowth:
                // Pro-growth USD beats lift corporate earnings expectations (bullish equities) rather than hardcoding SHORT;
                // crypto faces competing strong-USD vs risk-on cross-currents so stays neutral instead of forced SHORT.
                equityDir = isHawkish ? .long : .short
                cryptoDir = .neutral
            }
            return [
                AssetMacroImpact(assetLabel: "USD", direction: isHawkish ? .long : .short),
                AssetMacroImpact(assetLabel: "XAU/USD", direction: isHawkish ? .short : .long),
                AssetMacroImpact(assetLabel: "BTC/USDT", direction: cryptoDir),
                AssetMacroImpact(assetLabel: "ETH/USDT", direction: cryptoDir),
                AssetMacroImpact(assetLabel: "SOL/USDT", direction: cryptoDir),
                AssetMacroImpact(assetLabel: "US500", direction: equityDir),
                AssetMacroImpact(assetLabel: "NAS100", direction: equityDir),
                AssetMacroImpact(assetLabel: "EUR/USD", direction: isHawkish ? .short : .long),
                AssetMacroImpact(assetLabel: "GBP/USD", direction: isHawkish ? .short : .long),
                AssetMacroImpact(assetLabel: "USD/JPY", direction: isHawkish ? .long : .short),
                AssetMacroImpact(assetLabel: "SPY", direction: equityDir),
                AssetMacroImpact(assetLabel: "QQQ", direction: equityDir),
                AssetMacroImpact(assetLabel: "NVDA", direction: equityDir),
                AssetMacroImpact(assetLabel: "AAPL", direction: equityDir),
                AssetMacroImpact(assetLabel: "MSFT", direction: equityDir)
            ]
        case "EUR":
            return [
                AssetMacroImpact(assetLabel: "EUR/USD", direction: isHawkish ? .long : .short)
            ]
        case "GBP":
            return [
                AssetMacroImpact(assetLabel: "GBP/USD", direction: isHawkish ? .long : .short)
            ]
        case "JPY":
            return [
                AssetMacroImpact(assetLabel: "USD/JPY", direction: isHawkish ? .short : .long)
            ]
        default:
            return [AssetMacroImpact(assetLabel: ccy, direction: isHawkish ? .long : .short)]
        }
    }

    /// Computes directional impact for a specific AssetDescriptor given a currency stance and transmission channel.
    public static func impactDirection(
        for asset: AssetDescriptor,
        currency: String,
        stance: MacroStance,
        channel: MacroTransmissionChannel = .inflationAndRates
    ) -> TradeDirection {
        guard stance == .hawkish || stance == .dovish else { return .neutral }
        let ccy = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let isHawkish = (stance == .hawkish)

        switch asset.marketClass {
        case .forex:
            if asset.baseCurrency.uppercased() == ccy {
                return isHawkish ? .long : .short
            }
            if asset.quoteCurrency.uppercased() == ccy {
                return isHawkish ? .short : .long
            }
            return .neutral
        case .metals:
            if ccy == "USD" {
                return isHawkish ? .short : .long
            }
            return .neutral
        case .indices, .stocks:
            guard ccy == "USD" else { return .neutral }
            switch channel {
            case .inflationAndRates:
                return isHawkish ? .short : .long
            case .realGrowth:
                return isHawkish ? .long : .short
            }
        case .crypto:
            guard ccy == "USD" else { return .neutral }
            switch channel {
            case .inflationAndRates:
                return isHawkish ? .short : .long
            case .realGrowth:
                return .neutral
            }
        }
    }

    /// Convenience overload automatically resolving the dominant transmission channel from a `MacroClusterImpulse`.
    public static func impactDirection(
        for asset: AssetDescriptor,
        impulse: MacroClusterImpulse
    ) -> TradeDirection {
        impactDirection(
            for: asset,
            currency: impulse.currency,
            stance: impulse.netStance,
            channel: impulse.dominantChannel
        )
    }
}
