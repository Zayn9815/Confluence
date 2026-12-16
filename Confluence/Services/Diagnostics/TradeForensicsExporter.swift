import Foundation
import SignalEngine

// MARK: - Date Window Filter for Trade Forensics

public enum ForensicsDateWindow: String, CaseIterable, Identifiable, Codable, Sendable {
    case fiveDays = "5 Days"
    case sevenDays = "7 Days"
    case thirtyDays = "30 Days"
    case all = "All"

    public var id: String { rawValue }

    public var lookbackSeconds: TimeInterval? {
        switch self {
        case .fiveDays: return 5.0 * 86_400.0
        case .sevenDays: return 7.0 * 86_400.0
        case .thirtyDays: return 30.0 * 86_400.0
        case .all: return nil
        }
    }

    public var fileSlug: String {
        switch self {
        case .fiveDays: return "5d"
        case .sevenDays: return "7d"
        case .thirtyDays: return "30d"
        case .all: return "all"
        }
    }

    public func includes(epochSeconds: TimeInterval, now: TimeInterval = Date().timeIntervalSince1970) -> Bool {
        guard let lookback = lookbackSeconds else { return true }
        return epochSeconds >= (now - lookback)
    }
}

// MARK: - Section 1: System Logs Export Bundle (Crash + Error + Normal)

public struct SystemLogsExportBundle: Codable, Sendable {
    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let appBuild: String
    public let summary: Summary
    public let crashLogs: [CrashLogSnapshot]
    public let errorLogs: [DiagnosticLogSnapshot]
    public let normalLogs: [DiagnosticLogSnapshot]
    public let feedHealth: [AntigravityDiagnosticBundle.FeedHealthSnapshot]

    public struct Summary: Codable, Sendable {
        public let totalCrashLogs: Int
        public let totalErrorLogs: Int
        public let totalWarningLogs: Int
        public let totalNormalLogs: Int
        public let timestampInvariantViolations: Int
    }
}

// MARK: - Section 2: Detailed Per-Trade Forensics Record & Antigravity Review Bundle

public struct TradeForensicsDetailRecord: Codable, Sendable, Identifiable {
    public let id: String
    public let symbol: String
    public let marketClass: String
    public let timeframe: String
    public let htfTimeframe: String?
    public let section: String
    public let direction: String
    public let createdAtISO8601: String
    public let filledAtISO8601: String?
    public let closedAtISO8601: String?
    public let createdAtEpochSeconds: TimeInterval

    // Outcome & Execution Metrics
    public let status: String
    public let outcomeLabel: String
    public let isWin: Bool
    public let isLoss: Bool
    public let isResolved: Bool
    public let scorePercent: Double
    public let plannedRR: Double
    public let netR: Double
    internal let rawNetR: Double
    internal let hasMacroContextSnapshot: Bool
    public let entryPrice: Double
    public let fillPrice: Double?
    public let fillSlippageR: Double?
    public let stopLoss: Double
    public let target1: Double
    public let target2: Double?
    public let mfeR: Double?
    public let maeR: Double?
    public let barsHeld: Int
    public let exitReason: String?

    // Why Signal Was Given + Strategies & Confirmations
    public let whyGiven: String
    public let confirmingStrategies: [String]
    public let opposingStrategies: [String]
    public let pillarsAligned: [String]
    public let rejectionReasons: [String]

    // Market Structure, Concepts, Psychology & Order Flow
    public let conceptsTriggered: [String]
    public let htfBias: String
    public let regime: String
    public let killzone: String
    public let dataProvider: String
    public let proDirection: String
    public let retailCrowdDirection: String
    public let psychologySummary: String
    public let behavioralBadges: [String]
    public let orderFlowStatus: String
    public let orderFlowSummaryText: String?

    // Macro & Breaking News Context at Signal Time
    public let preNewsBadge: String?
    public let postNewsCatalystBadge: String?
    public let nearbyMacroEvents: [String]
    public let nearbyNewsHeadlines: [String]

    // Automated Root-Cause Analysis for Antigravity
    public let winLossDiagnosis: String

    public init(
        id: String,
        symbol: String,
        marketClass: String,
        timeframe: String,
        htfTimeframe: String?,
        section: String,
        direction: String,
        createdAtISO8601: String,
        filledAtISO8601: String?,
        closedAtISO8601: String?,
        createdAtEpochSeconds: TimeInterval,
        status: String,
        outcomeLabel: String,
        isWin: Bool,
        isLoss: Bool,
        isResolved: Bool,
        scorePercent: Double,
        plannedRR: Double,
        netR: Double,
        rawNetR: Double? = nil,
        hasMacroContextSnapshot: Bool = true,
        entryPrice: Double,
        fillPrice: Double?,
        fillSlippageR: Double?,
        stopLoss: Double,
        target1: Double,
        target2: Double?,
        mfeR: Double?,
        maeR: Double?,
        barsHeld: Int,
        exitReason: String?,
        whyGiven: String,
        confirmingStrategies: [String],
        opposingStrategies: [String],
        pillarsAligned: [String],
        rejectionReasons: [String],
        conceptsTriggered: [String],
        htfBias: String,
        regime: String,
        killzone: String,
        dataProvider: String,
        proDirection: String,
        retailCrowdDirection: String,
        psychologySummary: String,
        behavioralBadges: [String],
        orderFlowStatus: String,
        orderFlowSummaryText: String?,
        preNewsBadge: String?,
        postNewsCatalystBadge: String?,
        nearbyMacroEvents: [String],
        nearbyNewsHeadlines: [String],
        winLossDiagnosis: String
    ) {
        self.id = id
        self.symbol = symbol
        self.marketClass = marketClass
        self.timeframe = timeframe
        self.htfTimeframe = htfTimeframe
        self.section = section
        self.direction = direction
        self.createdAtISO8601 = createdAtISO8601
        self.filledAtISO8601 = filledAtISO8601
        self.closedAtISO8601 = closedAtISO8601
        self.createdAtEpochSeconds = createdAtEpochSeconds
        self.status = status
        self.outcomeLabel = outcomeLabel
        self.isWin = isWin
        self.isLoss = isLoss
        self.isResolved = isResolved
        self.scorePercent = scorePercent
        self.plannedRR = plannedRR
        self.netR = netR
        self.rawNetR = rawNetR ?? netR
        self.hasMacroContextSnapshot = hasMacroContextSnapshot
        self.entryPrice = entryPrice
        self.fillPrice = fillPrice
        self.fillSlippageR = fillSlippageR
        self.stopLoss = stopLoss
        self.target1 = target1
        self.target2 = target2
        self.mfeR = mfeR
        self.maeR = maeR
        self.barsHeld = barsHeld
        self.exitReason = exitReason
        self.whyGiven = whyGiven
        self.confirmingStrategies = confirmingStrategies
        self.opposingStrategies = opposingStrategies
        self.pillarsAligned = pillarsAligned
        self.rejectionReasons = rejectionReasons
        self.conceptsTriggered = conceptsTriggered
        self.htfBias = htfBias
        self.regime = regime
        self.killzone = killzone
        self.dataProvider = dataProvider
        self.proDirection = proDirection
        self.retailCrowdDirection = retailCrowdDirection
        self.psychologySummary = psychologySummary
        self.behavioralBadges = behavioralBadges
        self.orderFlowStatus = orderFlowStatus
        self.orderFlowSummaryText = orderFlowSummaryText
        self.preNewsBadge = preNewsBadge
        self.postNewsCatalystBadge = postNewsCatalystBadge
        self.nearbyMacroEvents = nearbyMacroEvents
        self.nearbyNewsHeadlines = nearbyNewsHeadlines
        self.winLossDiagnosis = winLossDiagnosis
    }

    enum CodingKeys: String, CodingKey {
        case id, symbol, marketClass, timeframe, htfTimeframe, section, direction
        case createdAtISO8601, filledAtISO8601, closedAtISO8601, createdAtEpochSeconds
        case status, outcomeLabel, isWin, isLoss, isResolved
        case scorePercent, plannedRR, netR
        case entryPrice, fillPrice, fillSlippageR, stopLoss, target1, target2
        case mfeR, maeR, barsHeld, exitReason
        case whyGiven, confirmingStrategies, opposingStrategies, pillarsAligned, rejectionReasons
        case conceptsTriggered, htfBias, regime, killzone, dataProvider
        case proDirection, retailCrowdDirection, psychologySummary, behavioralBadges
        case orderFlowStatus, orderFlowSummaryText
        case preNewsBadge, postNewsCatalystBadge, nearbyMacroEvents, nearbyNewsHeadlines
        case winLossDiagnosis
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        symbol = try c.decode(String.self, forKey: .symbol)
        marketClass = try c.decode(String.self, forKey: .marketClass)
        timeframe = try c.decode(String.self, forKey: .timeframe)
        htfTimeframe = try c.decodeIfPresent(String.self, forKey: .htfTimeframe)
        section = try c.decode(String.self, forKey: .section)
        direction = try c.decode(String.self, forKey: .direction)
        createdAtISO8601 = try c.decode(String.self, forKey: .createdAtISO8601)
        filledAtISO8601 = try c.decodeIfPresent(String.self, forKey: .filledAtISO8601)
        closedAtISO8601 = try c.decodeIfPresent(String.self, forKey: .closedAtISO8601)
        createdAtEpochSeconds = try c.decode(TimeInterval.self, forKey: .createdAtEpochSeconds)
        status = try c.decode(String.self, forKey: .status)
        outcomeLabel = try c.decode(String.self, forKey: .outcomeLabel)
        isWin = try c.decode(Bool.self, forKey: .isWin)
        isLoss = try c.decode(Bool.self, forKey: .isLoss)
        isResolved = try c.decode(Bool.self, forKey: .isResolved)
        scorePercent = try c.decode(Double.self, forKey: .scorePercent)
        plannedRR = try c.decode(Double.self, forKey: .plannedRR)
        netR = try c.decode(Double.self, forKey: .netR)
        rawNetR = netR
        entryPrice = try c.decode(Double.self, forKey: .entryPrice)
        fillPrice = try c.decodeIfPresent(Double.self, forKey: .fillPrice)
        fillSlippageR = try c.decodeIfPresent(Double.self, forKey: .fillSlippageR)
        stopLoss = try c.decode(Double.self, forKey: .stopLoss)
        target1 = try c.decode(Double.self, forKey: .target1)
        target2 = try c.decodeIfPresent(Double.self, forKey: .target2)
        mfeR = try c.decodeIfPresent(Double.self, forKey: .mfeR)
        maeR = try c.decodeIfPresent(Double.self, forKey: .maeR)
        barsHeld = try c.decode(Int.self, forKey: .barsHeld)
        exitReason = try c.decodeIfPresent(String.self, forKey: .exitReason)
        whyGiven = try c.decode(String.self, forKey: .whyGiven)
        confirmingStrategies = try c.decode([String].self, forKey: .confirmingStrategies)
        opposingStrategies = try c.decode([String].self, forKey: .opposingStrategies)
        pillarsAligned = try c.decode([String].self, forKey: .pillarsAligned)
        rejectionReasons = try c.decode([String].self, forKey: .rejectionReasons)
        conceptsTriggered = try c.decode([String].self, forKey: .conceptsTriggered)
        htfBias = try c.decode(String.self, forKey: .htfBias)
        regime = try c.decode(String.self, forKey: .regime)
        killzone = try c.decode(String.self, forKey: .killzone)
        dataProvider = try c.decode(String.self, forKey: .dataProvider)
        proDirection = try c.decode(String.self, forKey: .proDirection)
        retailCrowdDirection = try c.decode(String.self, forKey: .retailCrowdDirection)
        psychologySummary = try c.decode(String.self, forKey: .psychologySummary)
        behavioralBadges = try c.decode([String].self, forKey: .behavioralBadges)
        orderFlowStatus = try c.decode(String.self, forKey: .orderFlowStatus)
        orderFlowSummaryText = try c.decodeIfPresent(String.self, forKey: .orderFlowSummaryText)
        preNewsBadge = try c.decodeIfPresent(String.self, forKey: .preNewsBadge)
        postNewsCatalystBadge = try c.decodeIfPresent(String.self, forKey: .postNewsCatalystBadge)
        nearbyMacroEvents = try c.decode([String].self, forKey: .nearbyMacroEvents)
        nearbyNewsHeadlines = try c.decode([String].self, forKey: .nearbyNewsHeadlines)
        hasMacroContextSnapshot = !nearbyMacroEvents.isEmpty
        winLossDiagnosis = try c.decode(String.self, forKey: .winLossDiagnosis)
    }
}

public struct ForensicsSectionSummary: Codable, Sendable, Identifiable, Equatable {
    public var id: String { section }
    public let section: String
    public let totalTrades: Int
    public let resolvedTrades: Int
    public let wins: Int
    public let losses: Int
    public let openTrades: Int
    public let pendingTrades: Int
    public let expiredOrInvalidated: Int
    public let winRatePercent: Double
    public let wilson95LowPercent: Double?
    public let wilson95HighPercent: Double?
    public let totalNetR: Double
    public let expectancyR: Double
    public let profitFactor: Double?
    public let profitFactorLabel: String

    public init(
        section: String,
        totalTrades: Int,
        resolvedTrades: Int,
        wins: Int,
        losses: Int,
        openTrades: Int,
        pendingTrades: Int,
        expiredOrInvalidated: Int,
        winRatePercent: Double,
        wilson95LowPercent: Double?,
        wilson95HighPercent: Double?,
        totalNetR: Double,
        expectancyR: Double,
        profitFactor: Double?,
        profitFactorLabel: String
    ) {
        self.section = section
        self.totalTrades = totalTrades
        self.resolvedTrades = resolvedTrades
        self.wins = wins
        self.losses = losses
        self.openTrades = openTrades
        self.pendingTrades = pendingTrades
        self.expiredOrInvalidated = expiredOrInvalidated
        self.winRatePercent = winRatePercent
        self.wilson95LowPercent = wilson95LowPercent
        self.wilson95HighPercent = wilson95HighPercent
        self.totalNetR = totalNetR
        self.expectancyR = expectancyR
        self.profitFactor = profitFactor
        self.profitFactorLabel = profitFactorLabel
    }
}

public struct ForensicsWindowSummary: Codable, Sendable {
    public let totalTrades: Int
    public let strongTrades: Int
    public let trapTrades: Int
    public let filteredTrades: Int
    public let resolvedTrades: Int
    public let wins: Int
    public let losses: Int
    public let openTrades: Int
    public let pendingTrades: Int
    public let expiredOrInvalidated: Int
    public let winRatePercent: Double
    public let wilson95LowPercent: Double?
    public let wilson95HighPercent: Double?
    public let totalNetR: Double
    public let expectancyR: Double
    public let profitFactor: Double?
    public let profitFactorLabel: String?
    public let crashCount: Int
    public let errorCount: Int
    public let sectionSummaries: [ForensicsSectionSummary]

    public init(
        totalTrades: Int,
        strongTrades: Int,
        trapTrades: Int,
        filteredTrades: Int,
        resolvedTrades: Int,
        wins: Int,
        losses: Int,
        openTrades: Int,
        pendingTrades: Int,
        expiredOrInvalidated: Int,
        winRatePercent: Double,
        wilson95LowPercent: Double?,
        wilson95HighPercent: Double?,
        totalNetR: Double,
        expectancyR: Double,
        profitFactor: Double?,
        profitFactorLabel: String? = nil,
        crashCount: Int,
        errorCount: Int,
        sectionSummaries: [ForensicsSectionSummary] = []
    ) {
        self.totalTrades = totalTrades
        self.strongTrades = strongTrades
        self.trapTrades = trapTrades
        self.filteredTrades = filteredTrades
        self.resolvedTrades = resolvedTrades
        self.wins = wins
        self.losses = losses
        self.openTrades = openTrades
        self.pendingTrades = pendingTrades
        self.expiredOrInvalidated = expiredOrInvalidated
        self.winRatePercent = winRatePercent
        self.wilson95LowPercent = wilson95LowPercent
        self.wilson95HighPercent = wilson95HighPercent
        self.totalNetR = totalNetR
        self.expectancyR = expectancyR
        self.profitFactor = profitFactor
        self.profitFactorLabel = profitFactorLabel
        self.crashCount = crashCount
        self.errorCount = errorCount
        self.sectionSummaries = sectionSummaries
    }

    enum CodingKeys: String, CodingKey {
        case totalTrades, strongTrades, trapTrades, filteredTrades
        case resolvedTrades, wins, losses, openTrades, pendingTrades, expiredOrInvalidated
        case winRatePercent, wilson95LowPercent, wilson95HighPercent
        case totalNetR, expectancyR, profitFactor, profitFactorLabel
        case crashCount, errorCount, sectionSummaries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        totalTrades = try c.decode(Int.self, forKey: .totalTrades)
        strongTrades = try c.decode(Int.self, forKey: .strongTrades)
        trapTrades = try c.decode(Int.self, forKey: .trapTrades)
        filteredTrades = try c.decode(Int.self, forKey: .filteredTrades)
        resolvedTrades = try c.decode(Int.self, forKey: .resolvedTrades)
        wins = try c.decode(Int.self, forKey: .wins)
        losses = try c.decode(Int.self, forKey: .losses)
        openTrades = try c.decode(Int.self, forKey: .openTrades)
        pendingTrades = try c.decode(Int.self, forKey: .pendingTrades)
        expiredOrInvalidated = try c.decode(Int.self, forKey: .expiredOrInvalidated)
        winRatePercent = try c.decode(Double.self, forKey: .winRatePercent)
        wilson95LowPercent = try c.decodeIfPresent(Double.self, forKey: .wilson95LowPercent)
        wilson95HighPercent = try c.decodeIfPresent(Double.self, forKey: .wilson95HighPercent)
        totalNetR = try c.decode(Double.self, forKey: .totalNetR)
        expectancyR = try c.decode(Double.self, forKey: .expectancyR)
        profitFactor = try c.decodeIfPresent(Double.self, forKey: .profitFactor)
        profitFactorLabel = try c.decodeIfPresent(String.self, forKey: .profitFactorLabel)
        crashCount = try c.decode(Int.self, forKey: .crashCount)
        errorCount = try c.decode(Int.self, forKey: .errorCount)
        sectionSummaries = (try? c.decodeIfPresent([ForensicsSectionSummary].self, forKey: .sectionSummaries)) ?? []
    }
}

public struct ForensicsGroupBreakdown: Codable, Sendable, Identifiable {
    public var id: String { label }
    public let label: String
    public let total: Int
    public let wins: Int
    public let losses: Int
    public let winRatePercent: Double
    public let totalNetR: Double
    public let expectancyR: Double
}

public struct AntigravityTradeForensicsBundle: Codable, Sendable {
    public static let currentSchemaVersion = 3

    public let schemaVersion: Int
    public let exportedAtISO8601: String
    public let appVersion: String
    public let appBuild: String
    public let bundleId: String
    public let dateWindow: String
    public let activeStrategyProfileKey: String
    public let enabledStrategies: [String]
    public let thresholds: ThresholdConfig
    public let summary: ForensicsWindowSummary
    public let byStrategy: [ForensicsGroupBreakdown]
    public let byRegime: [ForensicsGroupBreakdown]
    public let bySymbol: [ForensicsGroupBreakdown]
    public let byKillzone: [ForensicsGroupBreakdown]
    public let trades: [TradeForensicsDetailRecord]
    public let trapLogs: [TrapLogSnapshot]
    public let suppressedSignals: [SuppressedSignalEvent]

    public struct ThresholdConfig: Codable, Sendable {
        public let strongSignalMinScore: Double
        public let trapsAndFilteredMinScore: Double
        public let minimumRiskReward: Double
        public let entryTimeframe: String
        public let htfTimeframe: String
        public let orderFlowEnabled: Bool
    }
}

// MARK: - Exporter Implementation

public enum TradeForensicsExporter {
    private static let liveContextFallbackMaxAgeSeconds: TimeInterval = 48.0 * 3_600.0
    private static let systemLogsFilePrefix = "Confluence_System_Logs_"
    private static let tradeForensicsFilePrefix = "Confluence_Trade_Forensics_"

    private static func isoString(from date: Date) -> String {
        date.ISO8601Format()
    }

    /// Builds rich, human- and AI-readable trade forensic records by joining automatic Journal trades
    /// deterministically with their persisted `TradeSignal` and frozen capture-time macro/news context.
    @MainActor
    public static func buildTradeRecords(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        now: TimeInterval = Date().timeIntervalSince1970
    ) -> [TradeForensicsDetailRecord] {
        let signalsByFP = coordinator.store.fetchSignalsByFingerprint(limit: 0, includeDismissed: true)
        let sortedSignals = signalsByFP.values.sorted { lhs, rhs in
            if abs(lhs.generatedAtEpochSeconds - rhs.generatedAtEpochSeconds) > 1e-6 {
                return lhs.generatedAtEpochSeconds < rhs.generatedAtEpochSeconds
            }
            return lhs.fingerprint < rhs.fingerprint
        }
        var signalsByCanonical: [String: TradeSignal] = [:]
        signalsByCanonical.reserveCapacity(sortedSignals.count)
        for sig in sortedSignals {
            signalsByCanonical[CanonicalSignalKey.make(for: sig)] = sig
        }

        let allEntries = coordinator.journalCoordinator.allEntries
            .filter { !$0.isLookaheadQuarantined && window.includes(epochSeconds: $0.createdAt, now: now) }
            .sorted { $0.createdAt > $1.createdAt }

        let calendar = coordinator.calendarEvents
        let headlines = coordinator.breakingNews

        return allEntries.map { trade in
            let canonical = trade.canonicalKey ?? CanonicalSignalKey.make(for: trade)
            let expectedCategory = CanonicalSignalKey.category(for: trade.section)
            let expectedClose = CanonicalSignalKey.resolvedBarCloseEpoch(for: trade)
            let sig = signalsByCanonical[canonical]
                ?? sortedSignals.first(where: {
                    $0.symbol == trade.symbol
                    && $0.timeframe == trade.timeframe
                    && $0.category == expectedCategory
                    && $0.direction == trade.direction
                    && abs($0.barCloseEpochSeconds - expectedClose) <= 1.0
                })
            let f = trade.resolvedForensicsPayload()

            let confirmingNames: [String] = {
                if !f.confirmingStrategies.isEmpty {
                    return f.confirmingStrategies.map { StrategyID.displayName(forRawKey: $0) }
                }
                if let sig, !sig.alignedStrategies.isEmpty {
                    return sig.alignedStrategies.map(\.name)
                }
                return trade.matchedStrategyIDs.map { StrategyID.displayName(forRawKey: $0) }
            }()

            let opposingNames = f.opposingStrategies.map { StrategyID.displayName(forRawKey: $0) }

            let pillars: [String] = {
                let rawIDs = !f.confirmingStrategies.isEmpty ? f.confirmingStrategies : trade.matchedStrategyIDs
                var seen: [String] = []
                for raw in rawIDs {
                    if let sid = StrategyID(rawValue: raw) {
                        let p = sid.pillar.rawValue
                        if !seen.contains(p) { seen.append(p) }
                    }
                }
                if seen.isEmpty, let sig {
                    for s in sig.alignedStrategies {
                        let p = s.pillar.rawValue
                        if !seen.contains(p) { seen.append(p) }
                    }
                }
                return seen
            }()

            let concepts: [String] = {
                var list: [String] = []
                if let sig {
                    for s in sig.alignedStrategies {
                        let item = "\(s.name): \(s.detail)"
                        if !list.contains(item) { list.append(item) }
                    }
                }
                if list.isEmpty {
                    for vote in f.strategyVotes where vote.vote == "confirm" || vote.vote == "aligned" {
                        let item = "\(StrategyID.displayName(forRawKey: vote.strategyID)): \(vote.detail)"
                        if !list.contains(item) { list.append(item) }
                    }
                }
                if list.isEmpty {
                    list = confirmingNames
                }
                return list
            }()

            let plannedRisk = abs(trade.entryPrice - trade.stopLoss)
            let plannedRR = plannedRisk > 1e-9 ? abs(trade.target1 - trade.entryPrice) / plannedRisk : 0.0
            let rawNetR = trade.realizedR ?? (trade.status.isOpen ? trade.liveRMultiple : 0.0)
            let safeRawNetR = rawNetR.isFinite ? rawNetR : 0.0

            let regimeLabel = (f.regime ?? sig?.regime)?.badgeLabel ?? "Unknown"
            let killzoneLabel = (f.killzone ?? sig?.killzone)?.displayName ?? "Unknown"
            let htfBiasLabel = (f.htfBias ?? sig?.htfBias)?.rawValue.uppercased() ?? "NEUTRAL"
            let providerLabel = f.dataProvider ?? sig?.dataProvider ?? "Live Feed"

            let psychSummary = sig?.psychologyReport.whatHappened
                ?? f.signalRationale
                ?? "Deterministic \(trade.section.displayName) evaluation."
            let proDir = sig?.psychologyReport.proDirection.rawValue.uppercased() ?? "NEUTRAL"
            let retailDir = sig?.psychologyReport.retailCrowdDirection.rawValue.uppercased() ?? "NEUTRAL"
            let badges = sig?.psychologyReport.behavioralBadges ?? []

            let ofText: String? = {
                if let of = trade.orderFlowSummary ?? sig?.orderFlowSummary {
                    var parts = [
                        of.venue,
                        String(format: "OBI %+.0f%%", of.obiWeighted * 100),
                        String(format: "CVD %+.0f%%", of.cvdRatio * 100)
                    ]
                    if let a = of.absorptionTag { parts.append(a) }
                    if let d = of.divergenceTag { parts.append(d) }
                    return parts.joined(separator: " · ")
                }
                return nil
            }()

            // Prefer frozen capture-time macro/news snapshots; fall back to live feeds ONLY for recent (<48h) trades.
            let assetDesc = WatchlistDefaults.descriptor(for: trade.symbol)
            let exposedCurrencies = assetDesc?.exposedMacroCurrencies ?? ["USD"]
            let isWithinLiveFallbackWindow = abs(now - trade.createdAt) <= Self.liveContextFallbackMaxAgeSeconds

            let nearbyMacro: [String]
            let hasMacroSnapshot: Bool
            if let frozenMacro = f.nearbyMacroEvents {
                nearbyMacro = frozenMacro
                hasMacroSnapshot = true
            } else if isWithinLiveFallbackWindow && !calendar.isEmpty {
                nearbyMacro = Array(
                    calendar
                        .filter { ev in
                            exposedCurrencies.contains(ev.currency)
                            && abs(ev.scheduledEpochSeconds - trade.createdAt) <= 3.0 * 3_600.0
                        }
                        .prefix(4)
                        .map { ev -> String in
                            let act = ev.actual.map { String(format: "%.2f", $0) } ?? "pending"
                            let fc = ev.forecast.map { String(format: "%.2f", $0) } ?? "n/a"
                            return "\(ev.currency) \(ev.name) (\(ev.importance.rawValue), actual: \(act), forecast: \(fc))"
                        }
                )
                hasMacroSnapshot = true
            } else {
                nearbyMacro = []
                hasMacroSnapshot = false
            }

            let nearbyNews: [String]
            if let frozenNews = f.nearbyNewsHeadlines {
                nearbyNews = frozenNews
            } else if isWithinLiveFallbackWindow && !headlines.isEmpty {
                nearbyNews = Array(
                    headlines
                        .filter { item in
                            abs(item.publishedEpochSeconds - trade.createdAt) <= 6.0 * 3_600.0
                            && (item.affectedAssets.contains(trade.symbol)
                                || item.affectedAssets.contains(where: { exposedCurrencies.contains($0) })
                                || item.affectedAssets.isEmpty)
                        }
                        .prefix(3)
                        .map { "[\($0.sentiment.rawValue)] \($0.title) (\($0.source))" }
                )
            } else {
                nearbyNews = []
            }

            let whyGiven: String = {
                if let rationale = f.signalRationale, !rationale.isEmpty {
                    return rationale
                }
                let stratPart = confirmingNames.isEmpty ? "Technical confluence" : confirmingNames.prefix(4).joined(separator: " + ")
                let pillarPart = pillars.isEmpty ? "" : " across \(pillars.count) pillar(s)"
                return "\(trade.direction.rawValue.uppercased()) setup (Score \(Int(trade.score.rounded()))/100\(pillarPart)) driven by \(stratPart) in \(regimeLabel) / \(killzoneLabel) with HTF \(htfBiasLabel)."
            }()

            let rejectionReasons = !f.rejectionDetails.isEmpty
                ? f.rejectionDetails
                : (sig?.rejectionReasons ?? (trade.filterReason.map { [$0] } ?? []))

            let diagnosis: String = buildDiagnosis(
                trade: trade,
                netR: safeRawNetR,
                htfBias: f.htfBias ?? sig?.htfBias,
                regime: f.regime ?? sig?.regime,
                opposingCount: opposingNames.count,
                mfeR: f.mfeR,
                maeR: f.maeR,
                exitReason: f.exitReason,
                preNews: sig?.preNewsBadge,
                postNews: sig?.postNewsCatalystBadge,
                nearbyMacroCount: nearbyMacro.count
            )

            return TradeForensicsDetailRecord(
                id: trade.id,
                symbol: trade.symbol,
                marketClass: trade.assetClass.displayName,
                timeframe: trade.timeframe.displayLabel,
                htfTimeframe: sig?.htfTimeframe.displayLabel,
                section: trade.section.displayName,
                direction: trade.direction.rawValue.uppercased(),
                createdAtISO8601: isoString(from: Date(timeIntervalSince1970: trade.createdAt)),
                filledAtISO8601: trade.filledAt.map { isoString(from: Date(timeIntervalSince1970: $0)) },
                closedAtISO8601: trade.closedAt.map { isoString(from: Date(timeIntervalSince1970: $0)) },
                createdAtEpochSeconds: trade.createdAt,
                status: trade.status.rawValue,
                outcomeLabel: trade.status.badgeLabel,
                isWin: trade.status.isCountedWin,
                isLoss: trade.status.isCountedLoss,
                isResolved: trade.status.isCountedWin || trade.status.isCountedLoss,
                scorePercent: (trade.score * 10.0).rounded() / 10.0,
                plannedRR: (plannedRR * 100.0).rounded() / 100.0,
                netR: (safeRawNetR * 100.0).rounded() / 100.0,
                rawNetR: safeRawNetR,
                hasMacroContextSnapshot: hasMacroSnapshot,
                entryPrice: trade.entryPrice,
                fillPrice: trade.fillPrice,
                fillSlippageR: trade.fillSlippageR,
                stopLoss: trade.stopLoss,
                target1: trade.target1,
                target2: trade.isTP2Enabled ? trade.target2 : nil,
                mfeR: f.mfeR,
                maeR: f.maeR,
                barsHeld: f.barsHeld,
                exitReason: f.exitReason,
                whyGiven: SecretRedactor.redact(whyGiven),
                confirmingStrategies: confirmingNames,
                opposingStrategies: opposingNames,
                pillarsAligned: pillars,
                rejectionReasons: rejectionReasons,
                conceptsTriggered: concepts.map(SecretRedactor.redact),
                htfBias: htfBiasLabel,
                regime: regimeLabel,
                killzone: killzoneLabel,
                dataProvider: providerLabel,
                proDirection: proDir,
                retailCrowdDirection: retailDir,
                psychologySummary: SecretRedactor.redact(psychSummary),
                behavioralBadges: badges,
                orderFlowStatus: trade.orderFlowStatus,
                orderFlowSummaryText: ofText,
                preNewsBadge: sig?.preNewsBadge,
                postNewsCatalystBadge: sig?.postNewsCatalystBadge,
                nearbyMacroEvents: nearbyMacro,
                nearbyNewsHeadlines: nearbyNews,
                winLossDiagnosis: SecretRedactor.redact(diagnosis)
            )
        }
    }

    /// Computes Strong-Signal headline KPI summary alongside independent per-section summaries
    /// (`Strong Signals`, `Weak & Filtered`, `Trap Alerts`), summing unrounded `rawNetR` before rounding.
    public static func summarize(
        records: [TradeForensicsDetailRecord],
        crashCount: Int,
        errorCount: Int
    ) -> ForensicsWindowSummary {
        let strongName = JournalSection.strongSignals.displayName
        let trapName = JournalSection.trapAlerts.displayName
        let filteredName = JournalSection.weakAndFiltered.displayName

        let strongRecords = records.filter { $0.section == strongName }
        let trapRecords = records.filter { $0.section == trapName }
        let filteredRecords = records.filter { $0.section == filteredName }

        let strongSummary = summarizeSection(name: strongName, records: strongRecords)
        let trapSummary = summarizeSection(name: trapName, records: trapRecords)
        let filteredSummary = summarizeSection(name: filteredName, records: filteredRecords)

        return ForensicsWindowSummary(
            totalTrades: records.count,
            strongTrades: strongRecords.count,
            trapTrades: trapRecords.count,
            filteredTrades: filteredRecords.count,
            resolvedTrades: strongSummary.resolvedTrades,
            wins: strongSummary.wins,
            losses: strongSummary.losses,
            openTrades: strongSummary.openTrades,
            pendingTrades: strongSummary.pendingTrades,
            expiredOrInvalidated: strongSummary.expiredOrInvalidated,
            winRatePercent: strongSummary.winRatePercent,
            wilson95LowPercent: strongSummary.wilson95LowPercent,
            wilson95HighPercent: strongSummary.wilson95HighPercent,
            totalNetR: strongSummary.totalNetR,
            expectancyR: strongSummary.expectancyR,
            profitFactor: strongSummary.profitFactor,
            profitFactorLabel: strongSummary.profitFactorLabel,
            crashCount: crashCount,
            errorCount: errorCount,
            sectionSummaries: [strongSummary, trapSummary, filteredSummary]
        )
    }

    private static func summarizeSection(
        name: String,
        records: [TradeForensicsDetailRecord]
    ) -> ForensicsSectionSummary {
        let resolved = records.filter(\.isResolved)
        let wins = resolved.filter(\.isWin)
        let losses = resolved.filter(\.isLoss)
        let winRate = resolved.isEmpty ? 0.0 : (Double(wins.count) / Double(resolved.count)) * 100.0
        let ci = WilsonInterval.compute(wins: wins.count, total: resolved.count)
        let totalNetR = resolved.reduce(0.0) { $0 + $1.rawNetR }
        let expectancyR = resolved.isEmpty ? 0.0 : totalNetR / Double(resolved.count)

        let grossWinR = wins.reduce(0.0) { $0 + max(0.0, $1.rawNetR) }
        let grossLossR = losses.reduce(0.0) { $0 + abs(min(0.0, $1.rawNetR)) }
        let pf: Double? = (grossLossR > 1e-6) ? ((grossWinR / grossLossR) * 100.0).rounded() / 100.0 : nil
        let pfLabel: String = {
            if let pf, pf.isFinite {
                return String(format: "%.2f", pf)
            }
            if !wins.isEmpty && grossLossR <= 1e-6 {
                return "∞ (100% WR)"
            }
            return "—"
        }()

        return ForensicsSectionSummary(
            section: name,
            totalTrades: records.count,
            resolvedTrades: resolved.count,
            wins: wins.count,
            losses: losses.count,
            openTrades: records.filter { $0.status == JournalTradeStatus.live.rawValue }.count,
            pendingTrades: records.filter { $0.status == JournalTradeStatus.pending.rawValue }.count,
            expiredOrInvalidated: records.filter { $0.status == JournalTradeStatus.expired.rawValue }.count,
            winRatePercent: (winRate * 10.0).rounded() / 10.0,
            wilson95LowPercent: ci.map { ($0.lower * 1000.0).rounded() / 10.0 },
            wilson95HighPercent: ci.map { ($0.upper * 1000.0).rounded() / 10.0 },
            totalNetR: (totalNetR * 100.0).rounded() / 100.0,
            expectancyR: (expectancyR * 100.0).rounded() / 100.0,
            profitFactor: pf,
            profitFactorLabel: pfLabel
        )
    }

    /// Exports Section 1 (`System Logs`: Crash + Error + Normal logs + Feed Health) as a scrubbed JSON file.
    @MainActor
    public static func exportSystemLogsJSONFile(
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> URL? {
        let allLogs = coordinator.diagnosticLog.entries
        let errors = allLogs.filter { $0.severity == .error || $0.severity == .warn }
        let normal = allLogs.filter { $0.severity == .info }
        let crashes = coordinator.crashLogStore.entries

        let bundle = SystemLogsExportBundle(
            schemaVersion: 2,
            exportedAtISO8601: isoString(from: Date()),
            appVersion: appVersion,
            appBuild: appBuild,
            summary: .init(
                totalCrashLogs: crashes.count,
                totalErrorLogs: allLogs.filter { $0.severity == .error }.count,
                totalWarningLogs: allLogs.filter { $0.severity == .warn }.count,
                totalNormalLogs: normal.count,
                timestampInvariantViolations: coordinator.journalCoordinator.timestampInvariantViolations
            ),
            crashLogs: crashes,
            errorLogs: errors,
            normalLogs: normal,
            feedHealth: coordinator.feedHealthResults.map {
                AntigravityDiagnosticBundle.FeedHealthSnapshot(
                    name: $0.name,
                    healthy: $0.healthy,
                    latencyMs: $0.latencyMs,
                    detail: SecretRedactor.redact($0.detail),
                    successCount: $0.successCount,
                    failureCount: $0.failureCount,
                    fallbackCount: $0.fallbackCount,
                    lastLatencyMs: $0.lastLatencyMs,
                    droppedFormingBars: $0.droppedFormingBars,
                    closedBarCount: $0.closedBarCount,
                    lastBarTimestampISO8601: $0.lastBarTimestampISO8601,
                    lastError: $0.lastError.map(SecretRedactor.redact)
                )
            }
        )

        return writeRedactedJSON(
            bundle,
            filename: "\(Self.systemLogsFilePrefix)\(Int(Date().timeIntervalSince1970)).json",
            cleanupPrefix: Self.systemLogsFilePrefix
        )
    }

    /// Exports Section 2 (`Trade Forensics`: complete 5d / 7d / 30d / all AI analysis bundle) as a scrubbed JSON file.
    @MainActor
    public static func exportTradeForensicsJSONFile(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> URL? {
        let now = Date().timeIntervalSince1970
        let trades = buildTradeRecords(window: window, coordinator: coordinator, now: now)
        let summary = summarize(
            records: trades,
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )
        // Scope strategy/regime/symbol/killzone breakdowns strictly to Strong Signals (matching headline KPIs).
        let strongResolved = trades.filter {
            $0.section == JournalSection.strongSignals.displayName && $0.isResolved
        }

        let byStrategy = buildMultiKeyBreakdown(records: strongResolved) { $0.confirmingStrategies }
        let byRegime = buildSingleKeyBreakdown(records: strongResolved) { $0.regime }
        let bySymbol = buildSingleKeyBreakdown(records: strongResolved) { $0.symbol }
        let byKillzone = buildSingleKeyBreakdown(records: strongResolved) { $0.killzone }

        let windowedTraps = coordinator.trapLogs.filter {
            window.includes(epochSeconds: $0.triggeredAt.timeIntervalSince1970, now: now)
        }
        let windowedSuppressed = coordinator.journalCoordinator.suppressedSignals.filter {
            window.includes(epochSeconds: $0.timestamp.timeIntervalSince1970, now: now)
        }

        let effectiveHTF = AppSettingsStore.effectiveHTFTimeframe(
            for: coordinator.settings.payload.entryTimeframe,
            configured: coordinator.settings.payload.htfTimeframe
        )

        let bundle = AntigravityTradeForensicsBundle(
            schemaVersion: AntigravityTradeForensicsBundle.currentSchemaVersion,
            exportedAtISO8601: isoString(from: Date()),
            appVersion: appVersion,
            appBuild: appBuild,
            bundleId: AppVersionMetadata.bundleIdentifier,
            dateWindow: window.rawValue,
            activeStrategyProfileKey: coordinator.settings.activeStrategyProfile.profileKey,
            enabledStrategies: coordinator.settings.payload.enabledStrategies.map(\.displayName).sorted(),
            thresholds: .init(
                strongSignalMinScore: max(70.0, coordinator.settings.payload.minimumConfidencePercent),
                trapsAndFilteredMinScore: 50.0,
                minimumRiskReward: coordinator.settings.payload.minimumRiskReward,
                entryTimeframe: coordinator.settings.payload.entryTimeframe.displayLabel,
                htfTimeframe: effectiveHTF.displayLabel,
                orderFlowEnabled: coordinator.settings.payload.isOrderFlowEnabled
            ),
            summary: summary,
            byStrategy: byStrategy,
            byRegime: byRegime,
            bySymbol: bySymbol,
            byKillzone: byKillzone,
            trades: trades,
            trapLogs: windowedTraps,
            suppressedSignals: windowedSuppressed
        )

        return writeRedactedJSON(
            bundle,
            filename: "\(Self.tradeForensicsFilePrefix)\(window.fileSlug)_\(Int(now)).json",
            cleanupPrefix: Self.tradeForensicsFilePrefix
        )
    }

    /// Builds a concise, paste-ready Markdown summary of the selected window for instant Antigravity chat review.
    @MainActor
    public static func buildAntigravityForensicsMarkdown(
        window: ForensicsDateWindow,
        coordinator: MarketScannerCoordinator,
        appVersion: String,
        appBuild: String
    ) -> String {
        let now = Date().timeIntervalSince1970
        let trades = buildTradeRecords(window: window, coordinator: coordinator, now: now)
        let summary = summarize(
            records: trades,
            crashCount: coordinator.crashLogStore.entries.count,
            errorCount: coordinator.diagnosticLog.errorOnlyCount
        )
        let strongResolved = trades.filter {
            $0.section == JournalSection.strongSignals.displayName && $0.isResolved
        }
        let byStrategy = buildMultiKeyBreakdown(records: strongResolved) { $0.confirmingStrategies }
        let pfText = summary.profitFactorLabel ?? "—"

        var lines: [String] = [
            "# Confluence Trade Forensics Report (\(window.rawValue))",
            "- **Generated:** \(isoString(from: Date())) · v\(appVersion) (\(appBuild))",
            "- **Strong Signals Headline:** \(summary.strongTrades) logged (\(summary.wins)W / \(summary.losses)L · \(String(format: "%.1f%%", summary.winRatePercent)) WR · \(String(format: "%+.2fR", summary.totalNetR)) net · \(String(format: "%+.2fR", summary.expectancyR)) avg · PF \(pfText))",
            "- **Total Logged (All Sections):** \(summary.totalTrades) (\(summary.strongTrades) Strong · \(summary.trapTrades) Traps · \(summary.filteredTrades) Weak/Filtered)",
            "- **System Health:** \(summary.crashCount) crashes · \(summary.errorCount) errors"
        ]

        if !summary.sectionSummaries.isEmpty {
            lines.append("\n## Per-Section Summary")
            for sec in summary.sectionSummaries {
                lines.append("- **\(sec.section):** \(sec.totalTrades) total · \(sec.wins)W/\(sec.losses)L (\(String(format: "%.1f%%", sec.winRatePercent)) WR, \(String(format: "%+.2fR", sec.totalNetR)) net, PF \(sec.profitFactorLabel))")
            }
        }

        if !byStrategy.isEmpty {
            lines.append("\n## Strategy Performance (Strong Signals)")
            for s in byStrategy {
                lines.append("- **\(s.label):** \(s.wins)W/\(s.losses)L (\(String(format: "%.0f%%", s.winRatePercent)), \(String(format: "%+.2fR", s.totalNetR)) net, \(String(format: "%+.2fR", s.expectancyR)) avg)")
            }
        }

        lines.append("\n## Detailed Trade Breakdown (\(trades.count))")
        if trades.isEmpty {
            lines.append("- No trades recorded in the \(window.rawValue) window.")
        } else {
            for t in trades.prefix(40) {
                let strats = t.confirmingStrategies.isEmpty ? "None" : t.confirmingStrategies.joined(separator: ", ")
                let macroFallback = t.hasMacroContextSnapshot ? "No macro conflict" : "Historical macro snapshot unavailable"
                let newsInfo = t.postNewsCatalystBadge ?? t.preNewsBadge ?? t.nearbyMacroEvents.first ?? macroFallback
                lines.append("- **\(t.symbol) \(t.timeframe) \(t.direction)** [\(t.section) · \(t.outcomeLabel) · \(String(format: "%+.2fR", t.netR)) · Score \(Int(t.scorePercent.rounded()))/100]")
                lines.append("  - Why: \(t.whyGiven)")
                lines.append("  - Strategies: \(strats) | HTF: \(t.htfBias) | Regime: \(t.regime) | Killzone: \(t.killzone)")
                lines.append("  - News/Macro: \(newsInfo) | Psych: Pro \(t.proDirection) vs Retail \(t.retailCrowdDirection)")
                lines.append("  - Diagnosis: \(t.winLossDiagnosis)")
            }
        }

        return SecretRedactor.redact(lines.joined(separator: "\n"))
    }

    // MARK: - Private Helpers

    private static func buildDiagnosis(
        trade: TrackedJournalTrade,
        netR: Double,
        htfBias: TradeDirection?,
        regime: MarketRegime?,
        opposingCount: Int,
        mfeR: Double?,
        maeR: Double?,
        exitReason: String?,
        preNews: String?,
        postNews: String?,
        nearbyMacroCount: Int
    ) -> String {
        let htfAligned = (htfBias != nil && htfBias == trade.direction)
        let htfCounter = (htfBias != nil && htfBias != .neutral && htfBias != trade.direction)

        switch trade.status {
        case .winTP2:
            return "Full TP2 expansion (\(String(format: "%+.2fR", netR))). \(htfAligned ? "HTF trend aligned cleanly." : "Captured full move despite non-aligned HTF.")"
        case .winTP1, .winTrackingTP2:
            let runner = (trade.status == .winTrackingTP2) ? "Runner tracking TP2 with breakeven protection." : "Locked TP1 profit."
            return "TP1 target achieved (\(String(format: "%+.2fR", netR))). \(runner)"
        case .loss:
            var factors: [String] = []
            if htfCounter { factors.append("counter-trend against HTF bias") }
            if regime == .highVol || regime == .crisis { factors.append("elevated \(regime?.badgeLabel ?? "volatility") regime") }
            if opposingCount >= 2 { factors.append("\(opposingCount) opposing strategy votes") }
            if preNews != nil || postNews != nil || nearbyMacroCount > 0 { factors.append("nearby macro/news volatility") }
            if let mfe = mfeR, mfe >= 0.8 { factors.append("reversed after reaching \(String(format: "+%.2fR", mfe)) MFE") }
            if let mae = maeR, mae <= -0.95 && (mfeR ?? 0) < 0.25 { factors.append("immediate adverse sweep after fill") }
            let reason = factors.isEmpty ? (exitReason ?? "Stopped out at structural invalidation.") : "Likely drivers: \(factors.joined(separator: ", "))."
            return "Stopped out (\(String(format: "%+.2fR", netR))). \(reason)"
        case .live:
            return "Active live trade (\(String(format: "%+.2fR", netR)) floating)."
        case .pending:
            return "Awaiting entry zone pullback fill."
        case .expired:
            return exitReason ?? "Entry zone expired without fill or invalidated before entry."
        }
    }

    private static func buildSingleKeyBreakdown(
        records: [TradeForensicsDetailRecord],
        key: (TradeForensicsDetailRecord) -> String
    ) -> [ForensicsGroupBreakdown] {
        let grouped = Dictionary(grouping: records, by: key)
        return grouped.map { label, items in
            makeBreakdown(label: label, items: items)
        }.sorted { $0.totalNetR > $1.totalNetR }
    }

    private static func buildMultiKeyBreakdown(
        records: [TradeForensicsDetailRecord],
        keys: (TradeForensicsDetailRecord) -> [String]
    ) -> [ForensicsGroupBreakdown] {
        var bucket: [String: [TradeForensicsDetailRecord]] = [:]
        for rec in records {
            for k in Set(keys(rec)) where !k.isEmpty {
                bucket[k, default: []].append(rec)
            }
        }
        return bucket.map { label, items in
            makeBreakdown(label: label, items: items)
        }.sorted { $0.totalNetR > $1.totalNetR }
    }

    private static func makeBreakdown(label: String, items: [TradeForensicsDetailRecord]) -> ForensicsGroupBreakdown {
        let wins = items.filter(\.isWin).count
        let losses = items.filter(\.isLoss).count
        let wr = items.isEmpty ? 0.0 : (Double(wins) / Double(items.count)) * 100.0
        let totalR = items.reduce(0.0) { $0 + $1.rawNetR }
        let expR = items.isEmpty ? 0.0 : totalR / Double(items.count)
        return ForensicsGroupBreakdown(
            label: label,
            total: items.count,
            wins: wins,
            losses: losses,
            winRatePercent: (wr * 10.0).rounded() / 10.0,
            totalNetR: (totalR * 100.0).rounded() / 100.0,
            expectancyR: (expR * 100.0).rounded() / 100.0
        )
    }

    private static func writeRedactedJSON<T: Encodable>(
        _ payload: T,
        filename: String,
        cleanupPrefix: String
    ) -> URL? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(payload),
              let raw = String(data: data, encoding: .utf8)
        else { return nil }
        let scrubbed = SecretRedactor.redact(raw)

        let fm = FileManager.default
        let tmpDir = fm.temporaryDirectory
        if let existingFiles = try? fm.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
            for fileURL in existingFiles {
                let name = fileURL.lastPathComponent
                if name.hasPrefix(cleanupPrefix) && name.hasSuffix(".json") && name != filename {
                    try? fm.removeItem(at: fileURL)
                }
            }
        }

        let url = tmpDir.appendingPathComponent(filename)
        do {
            try scrubbed.data(using: .utf8)?.write(to: url, options: .atomic)
            return url
        } catch {
            return nil
        }
    }
}
