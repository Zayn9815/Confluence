import Foundation

/// Structured identifier for deterministic Skeptic Veto / Filter rules so the Shadow Lab
/// can measure whether each filter actually saves R or costs R over time.
public enum VetoRuleID: String, Codable, Sendable, CaseIterable, Identifiable {
    case chopFreeze = "chop_freeze"
    case shockCooldown = "shock_cooldown"
    case crisisRegime = "crisis_regime"
    case preNewsWindow = "pre_news_window"
    case orderFlowConflict = "order_flow_conflict"
    case opposingTrap = "opposing_trap"
    case lowConfidence = "low_confidence"
    case lowRiskReward = "low_risk_reward"
    case wideStopLoss = "wide_stop_loss"
    case insufficientConfluence = "insufficient_confluence"
    case correlatedClusterCap = "correlated_cluster_cap"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .chopFreeze: return "Chop Regime Freeze"
        case .shockCooldown: return "Volatility Shock Cooldown"
        case .crisisRegime: return "Crisis Circuit-Breaker"
        case .preNewsWindow: return "News Volatility Shield"
        case .orderFlowConflict: return "Order Flow Conflict Veto"
        case .opposingTrap: return "Opposing Trap Block"
        case .lowConfidence: return "Minimum Score Floor"
        case .lowRiskReward: return "Minimum Reward Ratio"
        case .wideStopLoss: return "Max Stop Distance Cap"
        case .insufficientConfluence: return "Confluence Gate"
        case .correlatedClusterCap: return "Correlated Cluster Cap"
        }
    }

    /// Maps deterministic `ConfluenceScorer` rejection / filter strings to a structured `VetoRuleID`.
    public static func infer(fromReason reason: String?) -> VetoRuleID? {
        guard let raw = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased()
        if lower.contains("chop freeze") || lower.contains("mean-reverting") { return .chopFreeze }
        if lower.contains("shock cooldown") || lower.contains("atr expansion") { return .shockCooldown }
        if lower.contains("crisis regime") || lower.contains("circuit-breaker") { return .crisisRegime }
        if lower.contains("pre-news") || lower.contains("post-news") || lower.contains("whipsaw") { return .preNewsWindow }
        if lower.contains("order flow conflict") { return .orderFlowConflict }
        if lower.contains("opposing unresolved") || lower.contains("trap active") { return .opposingTrap }
        if lower.contains("confidence") || lower.contains("below") && lower.contains("% gate") { return .lowConfidence }
        if lower.contains("r:r") || lower.contains("risk-reward") { return .lowRiskReward }
        if lower.contains("stop-loss") || lower.contains("exceeds") && lower.contains("% cap") { return .wideStopLoss }
        if lower.contains("correlated cluster") { return .correlatedClusterCap }
        if lower.contains("independent strategies") || lower.contains("multi-pillar") || lower.contains("structural invalidation") {
            return .insufficientConfluence
        }
        return nil
    }
}

/// Shadow-lab performance breakdown for a single deterministic veto rule.
public struct RuleCostRow: Codable, Sendable, Equatable, Identifiable {
    public var id: String { rule.rawValue }
    public let rule: VetoRuleID
    public let blockedTotal: Int
    public let blockedResolved: Int
    public let blockedWinners: Int
    public let blockedLosers: Int
    /// Positive `netRSaved` means the rule blocked net-losing setups (saving R).
    /// Negative `netRSaved` means the rule blocked net-winning setups (costing R).
    public let netRSaved: Double

    public var blockedWinRate: Double {
        blockedResolved > 0 ? Double(blockedWinners) / Double(blockedResolved) : 0
    }

    public var verdictLabel: String {
        guard blockedResolved >= 5 else { return "Collecting (\(blockedResolved)/5)" }
        if netRSaved >= 0.5 { return "Saving Edge" }
        if netRSaved <= -0.5 { return "Costing Edge" }
        return "Neutral"
    }

    public init(
        rule: VetoRuleID,
        blockedTotal: Int,
        blockedResolved: Int,
        blockedWinners: Int,
        blockedLosers: Int,
        netRSaved: Double
    ) {
        self.rule = rule
        self.blockedTotal = blockedTotal
        self.blockedResolved = blockedResolved
        self.blockedWinners = blockedWinners
        self.blockedLosers = blockedLosers
        self.netRSaved = netRSaved
    }
}

/// Shadow Lab scorecard aggregating all resolved `Weak & Filtered` journal trades by their veto rule.
public struct RuleCostScorecard: Codable, Sendable, Equatable {
    public let rows: [RuleCostRow]
    public let totalShadowEvaluated: Int
    public let totalNetRSaved: Double

    public init(rows: [RuleCostRow], totalShadowEvaluated: Int, totalNetRSaved: Double) {
        self.rows = rows
        self.totalShadowEvaluated = totalShadowEvaluated
        self.totalNetRSaved = totalNetRSaved
    }

    public static func build(from journalEntries: [TrackedJournalTrade]) -> RuleCostScorecard {
        let shadowEntries = journalEntries.filter { $0.section == .weakAndFiltered }
        struct Bucket {
            var total: Int = 0
            var resolved: Int = 0
            var wins: Int = 0
            var losses: Int = 0
            var netRSaved: Double = 0
        }
        var buckets: [VetoRuleID: Bucket] = [:]

        for entry in shadowEntries {
            var matchedRules: Set<VetoRuleID> = []
            if let primary = VetoRuleID.infer(fromReason: entry.filterReason) {
                matchedRules.insert(primary)
            }
            if let details = entry.forensics?.rejectionDetails {
                for reason in details {
                    if let r = VetoRuleID.infer(fromReason: reason) {
                        matchedRules.insert(r)
                    }
                }
            }
            guard !matchedRules.isEmpty else { continue }
            let isWin = entry.status.isCountedWin
            let isLoss = entry.status.isCountedLoss
            let isResolved = isWin || isLoss
            let realizedR = entry.realizedR ?? entry.liveRMultiple
            // Blocking a losing trade (-1.0R) saves +1.0R; blocking a winning trade (+2.0R) costs -2.0R.
            let savedDelta = isResolved ? -realizedR : 0.0

            for rule in matchedRules {
                var b = buckets[rule] ?? Bucket()
                b.total += 1
                if isResolved {
                    b.resolved += 1
                    if isWin { b.wins += 1 }
                    if isLoss { b.losses += 1 }
                    b.netRSaved += savedDelta
                }
                buckets[rule] = b
            }
        }

        let rows: [RuleCostRow] = buckets.map { rule, b in
            RuleCostRow(
                rule: rule,
                blockedTotal: b.total,
                blockedResolved: b.resolved,
                blockedWinners: b.wins,
                blockedLosers: b.losses,
                netRSaved: b.netRSaved
            )
        }
        .sorted {
            if $0.blockedResolved != $1.blockedResolved {
                return $0.blockedResolved > $1.blockedResolved
            }
            return abs($0.netRSaved) > abs($1.netRSaved)
        }

        let totalResolvedShadow = shadowEntries.filter { $0.status.isCountedWin || $0.status.isCountedLoss }.count
        let totalSaved = shadowEntries
            .filter { $0.status.isCountedWin || $0.status.isCountedLoss }
            .reduce(0.0) { $0 - ($1.realizedR ?? $1.liveRMultiple) }

        return RuleCostScorecard(
            rows: rows,
            totalShadowEvaluated: totalResolvedShadow,
            totalNetRSaved: totalSaved
        )
    }
}
