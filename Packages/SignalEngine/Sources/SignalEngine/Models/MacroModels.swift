import Foundation

public enum MacroImportance: String, Codable, Sendable, Comparable, CaseIterable {
    case low
    case medium
    case high

    private var rank: Int {
        switch self {
        case .low: return 0
        case .medium: return 1
        case .high: return 2
        }
    }

    public static func < (lhs: MacroImportance, rhs: MacroImportance) -> Bool {
        lhs.rank < rhs.rank
    }
}

public enum CalendarTimeMode: String, Codable, Sendable, Equatable {
    case exact
    case date
    case notime
    case tentative
}

public enum CalendarSource: String, Codable, Sendable, Equatable {
    case biquote
    case forexFactory
}

public enum CanonicalMacroIndicator: String, Codable, Sendable, CaseIterable {
    case cpi
    case coreCpi
    case pce
    case corePce
    case nfp
    case unemploymentRate
    case centralBankRate
    case gdp
    case retailSales
    case ismPmi
    case ppi
    case averageHourlyEarnings
    case initialJoblessClaims
}

public struct EconomicEvent: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { semanticKey }
    /// Stable semantic fingerprint surviving upstream ID churn: country|canonicalOrName|dayBucket
    public let semanticKey: String
    public let source: CalendarSource
    public let upstreamEventId: String?
    public let countryCode: String
    public let currency: String
    public let name: String
    public let canonicalIndicator: CanonicalMacroIndicator?
    public let importance: MacroImportance
    public let timeMode: CalendarTimeMode
    public let scheduledEpochSeconds: TimeInterval
    public let unit: String?
    public let multiplier: String?
    /// Strictly nil until officially published — NEVER coerce nil to 0.
    public let actual: Double?
    public let forecast: Double?
    public let previous: Double?
    public let revisedPrevious: Double?
    /// True for biquote.io (publishes actuals); false for Forex Factory schedule-only fallback.
    public let supportsActualRelease: Bool

    public init(
        semanticKey: String,
        source: CalendarSource,
        upstreamEventId: String? = nil,
        countryCode: String,
        currency: String,
        name: String,
        canonicalIndicator: CanonicalMacroIndicator? = nil,
        importance: MacroImportance,
        timeMode: CalendarTimeMode,
        scheduledEpochSeconds: TimeInterval,
        unit: String? = nil,
        multiplier: String? = nil,
        actual: Double? = nil,
        forecast: Double? = nil,
        previous: Double? = nil,
        revisedPrevious: Double? = nil,
        supportsActualRelease: Bool = true
    ) {
        self.semanticKey = semanticKey
        self.source = source
        self.upstreamEventId = upstreamEventId
        self.countryCode = countryCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.name = name
        self.canonicalIndicator = canonicalIndicator
        self.importance = importance
        self.timeMode = timeMode
        self.scheduledEpochSeconds = scheduledEpochSeconds
        self.unit = unit
        self.multiplier = multiplier
        self.actual = actual
        self.forecast = forecast
        self.previous = previous
        self.revisedPrevious = revisedPrevious
        self.supportsActualRelease = supportsActualRelease
    }

    enum CodingKeys: String, CodingKey {
        case semanticKey, source, upstreamEventId, countryCode, currency, name
        case canonicalIndicator, importance, timeMode, scheduledEpochSeconds
        case unit, multiplier, actual, forecast, previous, revisedPrevious
        case supportsActualRelease
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            semanticKey: try c.decode(String.self, forKey: .semanticKey),
            source: try c.decode(CalendarSource.self, forKey: .source),
            upstreamEventId: try c.decodeIfPresent(String.self, forKey: .upstreamEventId),
            countryCode: try c.decode(String.self, forKey: .countryCode),
            currency: try c.decode(String.self, forKey: .currency),
            name: try c.decode(String.self, forKey: .name),
            canonicalIndicator: try c.decodeIfPresent(CanonicalMacroIndicator.self, forKey: .canonicalIndicator),
            importance: try c.decode(MacroImportance.self, forKey: .importance),
            timeMode: try c.decode(CalendarTimeMode.self, forKey: .timeMode),
            scheduledEpochSeconds: try c.decode(TimeInterval.self, forKey: .scheduledEpochSeconds),
            unit: try c.decodeIfPresent(String.self, forKey: .unit),
            multiplier: try c.decodeIfPresent(String.self, forKey: .multiplier),
            actual: try c.decodeIfPresent(Double.self, forKey: .actual),
            forecast: try c.decodeIfPresent(Double.self, forKey: .forecast),
            previous: try c.decodeIfPresent(Double.self, forKey: .previous),
            revisedPrevious: try c.decodeIfPresent(Double.self, forKey: .revisedPrevious),
            supportsActualRelease: (try? c.decodeIfPresent(Bool.self, forKey: .supportsActualRelease)) ?? true
        )
    }

    public var isExactClock: Bool { timeMode == .exact }
    public var isPublished: Bool { actual != nil }
    public var hasRevision: Bool {
        guard let rev = revisedPrevious, let prev = previous else { return revisedPrevious != nil }
        return abs(rev - prev) > 1e-9
    }
    public var scheduledDate: Date { Date(timeIntervalSince1970: scheduledEpochSeconds) }
}

public enum MacroStance: String, Codable, Sendable, Equatable {
    case hawkish
    case dovish
    case neutral
    case mixedWhipsaw
}

public struct AssetMacroImpact: Codable, Sendable, Equatable, Hashable {
    public let assetLabel: String
    public let direction: TradeDirection

    public init(assetLabel: String, direction: TradeDirection) {
        self.assetLabel = assetLabel
        self.direction = direction
    }
}

/// Institutional macro regime classification synthesized from simultaneous economic releases.
public enum MacroRegimeTag: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case stagflationShock = "stagflation_shock"
    case goldilocksDisinflation = "goldilocks_disinflation"
    case hotGrowthCoolingWages = "hot_growth_cooling_wages"
    case reflationBoom = "reflation_boom"
    case growthSlowdown = "growth_slowdown"
    case hawkishInflationShock = "hawkish_inflation_shock"
    case dovishPivotSignal = "dovish_pivot_signal"
    case mixedWhipsaw = "mixed_whipsaw"

    public var displayName: String {
        switch self {
        case .stagflationShock: return "Stagflation Shock"
        case .goldilocksDisinflation: return "Goldilocks Disinflation"
        case .hotGrowthCoolingWages: return "Hot Growth + Cooling Wages"
        case .reflationBoom: return "Reflation Boom"
        case .growthSlowdown: return "Growth Slowdown"
        case .hawkishInflationShock: return "Hawkish Inflation Shock"
        case .dovishPivotSignal: return "Dovish Pivot Signal"
        case .mixedWhipsaw: return "Mixed Whipsaw"
        }
    }
}

public struct MacroSurpriseResult: Codable, Sendable, Equatable {
    public let event: EconomicEvent
    public let surpriseDelta: Double
    public let surprisePercent: Double
    public let currencyStance: MacroStance
    public let impacts: [AssetMacroImpact]
    public let summaryLine: String
    public let isInPostNewsWhipsawWindow: Bool
    /// Indicator-calibrated dimensionless surprise z-score (`revisionAdjustedDelta / sigma`). Nil for unknown indicators.
    public let surpriseZScore: Double?
    /// Net delta incorporating half-weighted prior revision (`(actual - forecast) + 0.5 * (revisedPrevious - previous)`),
    /// strictly computed only when `event.actual != nil`.
    public let revisionAdjustedDelta: Double?
    /// Dimensionless prior-revision z-score (`(revisedPrevious - previous) / sigma`), strictly nil when `actual`,
    /// `previous`, `revisedPrevious`, or `canonicalIndicator` is absent.
    public let revisionZScore: Double?
    /// Optional single-release macro regime tag derived from indicator & stance.
    public let regimeTag: MacroRegimeTag?

    public init(
        event: EconomicEvent,
        surpriseDelta: Double,
        surprisePercent: Double,
        currencyStance: MacroStance,
        impacts: [AssetMacroImpact],
        summaryLine: String,
        isInPostNewsWhipsawWindow: Bool,
        surpriseZScore: Double? = nil,
        revisionAdjustedDelta: Double? = nil,
        revisionZScore: Double? = nil,
        regimeTag: MacroRegimeTag? = nil
    ) {
        self.event = event
        self.surpriseDelta = surpriseDelta
        self.surprisePercent = surprisePercent
        self.currencyStance = currencyStance
        self.impacts = impacts
        self.summaryLine = summaryLine
        self.isInPostNewsWhipsawWindow = isInPostNewsWhipsawWindow
        self.surpriseZScore = (surpriseZScore?.isFinite == true) ? surpriseZScore : nil
        self.revisionAdjustedDelta = (revisionAdjustedDelta?.isFinite == true) ? revisionAdjustedDelta : nil
        self.revisionZScore = (revisionZScore?.isFinite == true) ? revisionZScore : nil
        self.regimeTag = regimeTag
    }

    enum CodingKeys: String, CodingKey {
        case event, surpriseDelta, surprisePercent, currencyStance, impacts
        case summaryLine, isInPostNewsWhipsawWindow
        case surpriseZScore, revisionAdjustedDelta, revisionZScore, regimeTag
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            event: try c.decode(EconomicEvent.self, forKey: .event),
            surpriseDelta: try c.decode(Double.self, forKey: .surpriseDelta),
            surprisePercent: try c.decode(Double.self, forKey: .surprisePercent),
            currencyStance: try c.decode(MacroStance.self, forKey: .currencyStance),
            impacts: try c.decode([AssetMacroImpact].self, forKey: .impacts),
            summaryLine: try c.decode(String.self, forKey: .summaryLine),
            isInPostNewsWhipsawWindow: try c.decode(Bool.self, forKey: .isInPostNewsWhipsawWindow),
            surpriseZScore: try c.decodeIfPresent(Double.self, forKey: .surpriseZScore),
            revisionAdjustedDelta: try c.decodeIfPresent(Double.self, forKey: .revisionAdjustedDelta),
            revisionZScore: try c.decodeIfPresent(Double.self, forKey: .revisionZScore),
            regimeTag: try c.decodeIfPresent(MacroRegimeTag.self, forKey: .regimeTag)
        )
    }
}

public struct MacroClusterImpulse: Codable, Sendable, Equatable {
    public let currency: String
    public let clusterEpochSeconds: TimeInterval
    public let results: [MacroSurpriseResult]
    public let netStance: MacroStance
    public let impacts: [AssetMacroImpact]
    public let headlineStrip: String
    public let isWhipsawCautionActive: Bool
    /// Deduplicated ordered institutional macro regime tags classified across constituent releases.
    public let regimeTags: [MacroRegimeTag]
    /// Largest-magnitude signed prior-revision z-score among constituent releases (if any).
    public let maxRevisionZScore: Double?

    public init(
        currency: String,
        clusterEpochSeconds: TimeInterval,
        results: [MacroSurpriseResult],
        netStance: MacroStance,
        impacts: [AssetMacroImpact],
        headlineStrip: String,
        isWhipsawCautionActive: Bool,
        regimeTags: [MacroRegimeTag] = [],
        maxRevisionZScore: Double? = nil
    ) {
        self.currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        self.clusterEpochSeconds = clusterEpochSeconds
        self.results = results
        self.netStance = netStance
        self.impacts = impacts
        self.headlineStrip = headlineStrip
        self.isWhipsawCautionActive = isWhipsawCautionActive
        self.regimeTags = regimeTags
        self.maxRevisionZScore = (maxRevisionZScore?.isFinite == true) ? maxRevisionZScore : nil
    }

    enum CodingKeys: String, CodingKey {
        case currency, clusterEpochSeconds, results, netStance, impacts
        case headlineStrip, isWhipsawCautionActive, regimeTags, maxRevisionZScore
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            currency: try c.decode(String.self, forKey: .currency),
            clusterEpochSeconds: try c.decode(TimeInterval.self, forKey: .clusterEpochSeconds),
            results: try c.decode([MacroSurpriseResult].self, forKey: .results),
            netStance: try c.decode(MacroStance.self, forKey: .netStance),
            impacts: try c.decode([AssetMacroImpact].self, forKey: .impacts),
            headlineStrip: try c.decode(String.self, forKey: .headlineStrip),
            isWhipsawCautionActive: try c.decode(Bool.self, forKey: .isWhipsawCautionActive),
            regimeTags: (try? c.decodeIfPresent([MacroRegimeTag].self, forKey: .regimeTags)) ?? [],
            maxRevisionZScore: try c.decodeIfPresent(Double.self, forKey: .maxRevisionZScore)
        )
    }

    /// Primary headline macro regime tag for compact news/signal badges.
    public var primaryRegimeTag: MacroRegimeTag? {
        regimeTags.first
    }

    /// Weighted dominant economic transmission channel across constituent releases
    /// (`.inflationAndRates` vs `.realGrowth`), preventing pro-growth USD surprises from hardcoding SHORT equities.
    public var dominantChannel: MacroTransmissionChannel {
        var inflationWeight = 0.0
        var growthWeight = 0.0
        for item in results {
            let canonical = item.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: item.event.name)
            guard let canonical else { continue }
            let weight = MacroPolarityTable.clusterWeight(for: canonical) * (item.currencyStance == .neutral ? 0.25 : 1.0)
            switch MacroPolarityTable.transmissionChannel(for: canonical) {
            case .inflationAndRates: inflationWeight += weight
            case .realGrowth: growthWeight += weight
            }
        }
        return growthWeight > inflationWeight ? .realGrowth : .inflationAndRates
    }
}

public struct PreNewsShieldStatus: Codable, Sendable, Equatable {
    public let event: EconomicEvent
    public let minutesUntilRelease: Int
    public let isBlackoutActive: Bool
    public let badgeText: String

    public init(event: EconomicEvent, minutesUntilRelease: Int, isBlackoutActive: Bool, badgeText: String) {
        self.event = event
        self.minutesUntilRelease = minutesUntilRelease
        self.isBlackoutActive = isBlackoutActive
        self.badgeText = badgeText
    }
}

public struct PostNewsWhipsawStatus: Codable, Sendable, Equatable {
    public let event: EconomicEvent
    public let elapsedSeconds: TimeInterval
    public let remainingSeconds: TimeInterval
    public let badgeText: String

    public init(
        event: EconomicEvent,
        elapsedSeconds: TimeInterval,
        remainingSeconds: TimeInterval,
        badgeText: String
    ) {
        self.event = event
        self.elapsedSeconds = elapsedSeconds
        self.remainingSeconds = remainingSeconds
        self.badgeText = badgeText
    }
}

public enum NewsSentiment: String, Codable, Sendable, Equatable {
    case bullish = "Bullish"
    case bearish = "Bearish"
    case volatileNeutral = "Volatile"
}

public struct BreakingNewsItem: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let summary: String?
    public let source: String
    public let url: String?
    public let publishedEpochSeconds: TimeInterval
    public let affectedAssets: [String]
    public let sentiment: NewsSentiment
    public let polarityScore: Double
    public let matchedKeywords: [String]
    public let aiImpactNote: String?

    public init(
        id: String,
        title: String,
        summary: String? = nil,
        source: String,
        url: String? = nil,
        publishedEpochSeconds: TimeInterval,
        affectedAssets: [String],
        sentiment: NewsSentiment,
        polarityScore: Double,
        matchedKeywords: [String],
        aiImpactNote: String? = nil
    ) {
        self.id = id
        self.title = title
        self.summary = summary
        self.source = source
        self.url = url
        self.publishedEpochSeconds = publishedEpochSeconds
        self.affectedAssets = affectedAssets
        self.sentiment = sentiment
        self.polarityScore = polarityScore
        self.matchedKeywords = matchedKeywords
        self.aiImpactNote = aiImpactNote
    }
}

public struct FearGreedSnapshot: Codable, Sendable, Equatable {
    public let value: Int
    public let classification: String
    public let updatedEpochSeconds: TimeInterval
    public let source: String

    public init(value: Int, classification: String, updatedEpochSeconds: TimeInterval, source: String) {
        self.value = value
        self.classification = classification
        self.updatedEpochSeconds = updatedEpochSeconds
        self.source = source
    }
}
