import Foundation

/// Deterministic, plain-English trade thesis or rejection explanation rendered on every signal card.
/// Strictly Foundation-only and Codable/Hashable/Sendable for SwiftData/JSON persistence & cross-platform parity.
public struct SignalNarrative: Codable, Hashable, Sendable {
    public let title: String
    public let summary: String
    public let actionHint: String?

    public init(
        title: String,
        summary: String,
        actionHint: String? = nil
    ) {
        self.title = title
        self.summary = summary
        self.actionHint = actionHint
    }
}

/// Pure deterministic builder generating concise, plain-English trade narratives for
/// Strong Signals, Trap Alerts, and Weak & Filtered setups.
public enum SignalNarrativeBuilder {
    /// Builds a deterministic plain-English narrative for any `TradeSignal`.
    public static func build(for signal: TradeSignal) -> SignalNarrative {
        switch signal.category {
        case .strongSignal:
            return buildStrongNarrative(for: signal)
        case .trapAlert:
            return buildTrapNarrative(for: signal)
        case .weakSignal:
            return buildWeakNarrative(for: signal)
        }
    }

    /// Plain-English name for an individual `StrategyID` (free of cryptic abbreviations).
    public static func humanizeStrategy(_ sid: StrategyID) -> String {
        switch sid {
        case .ictBos:
            return "break of market structure"
        case .ictMss:
            return "market structure shift"
        case .ictOrderBlock:
            return "institutional order block"
        case .ictFvg:
            return "fair value price gap"
        case .ictLiquiditySweep:
            return "stop-run liquidity sweep"
        case .ictPremiumEq:
            return "premium pricing zone"
        case .ictDiscountEq:
            return "discount pricing zone"
        case .trapOslerRoundNumber:
            return "round-number stop sweep"
        case .trapNewsWhipsaw:
            return "post-news whipsaw reversal"
        case .trapLiquiditySwingSweep:
            return "swing-level stop hunt"
        case .trapAttentionFomo:
            return "crowd FOMO exhaustion spike"
        case .candleShootingStar:
            return "upper-wick rejection candle"
        case .candleBearishEngulfing:
            return "bearish engulfing reversal"
        case .candleBullishEngulfing:
            return "bullish engulfing reversal"
        case .candleInsideBreakout:
            return "inside-bar breakout"
        case .candleDisplacement:
            return "strong momentum displacement candle"
        case .candleHammerPinbar:
            return "lower-wick rejection hammer"
        case .momentumAtrSqueeze:
            return "volatility squeeze breakout"
        case .momentumEmaPullback:
            return "moving-average trend pullback"
        case .momentumRvol:
            return "above-average volume surge"
        case .momentumRsiDivergence:
            return "momentum divergence"
        case .positioningOkx:
            return "crypto futures positioning"
        case .positioningCot:
            return "institutional futures positioning"
        case .macroSurpriseCatalyst:
            return "macro economic catalyst"
        }
    }

    /// Plain-English name for a `StrategyContribution`.
    public static func humanizeContribution(_ contribution: StrategyContribution) -> String {
        if let sid = contribution.strategyID {
            return humanizeStrategy(sid)
        }
        let cleaned = contribution.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? "technical confirmation" : cleaned.lowercased()
    }

    // MARK: - Strong Signal Narrative

    private static func buildStrongNarrative(for signal: TradeSignal) -> SignalNarrative {
        let dirWord = directionPhrase(signal.direction)
        let scoreInt = Int(signal.confidencePercent.rounded())
        let concepts = topConcepts(from: signal, limit: 3)
        let pillarCount = Set(signal.alignedStrategies.map(\.pillar)).count

        var sentences: [String] = []

        // Sentence 1: Direction, raw score, and top 3 humanized confirming concepts
        if concepts.isEmpty {
            sentences.append(
                "\(signal.symbol) (\(signal.timeframe.displayLabel)) presents a \(dirWord) setup scoring \(scoreInt)/100 with multi-factor alignment."
            )
        } else {
            let conceptList = joinNaturalList(concepts)
            let pillarSuffix = pillarCount >= 2 ? " across \(pillarCount) independent strategy pillars" : ""
            sentences.append(
                "\(signal.symbol) (\(signal.timeframe.displayLabel)) presents a \(dirWord) setup scoring \(scoreInt)/100, backed by \(conceptList)\(pillarSuffix)."
            )
        }

        // Sentence 2: Session, regime, higher-timeframe alignment, and optional crypto order flow
        let contextClause = buildBackdropSentence(for: signal)
        if !contextClause.isEmpty {
            sentences.append(contextClause)
        }

        // Sentence 3: Planned TP1 / TP2 reward-to-risk geometry
        if let levelsSentence = buildLevelsSentence(for: signal.levels) {
            sentences.append(levelsSentence)
        }

        let hint: String? = signal.isMarketClosedSnapshot
            ? "Market is currently closed — wait for liquidity to reopen before acting."
            : nil

        return SignalNarrative(
            title: "Why Consider This Trade",
            summary: sentences.joined(separator: " "),
            actionHint: hint
        )
    }

    // MARK: - Trap Alert Narrative

    private static func buildTrapNarrative(for signal: TradeSignal) -> SignalNarrative {
        let scoreInt = Int(signal.confidencePercent.rounded())
        let trapName = signal.trapDirection?.rawValue ?? "Liquidity Trap"
        let dirWord = directionPhrase(signal.direction)
        let concepts = topConcepts(from: signal, limit: 3)

        var sentences: [String] = []
        if concepts.isEmpty {
            sentences.append(
                "\(signal.symbol) (\(signal.timeframe.displayLabel)) triggered a \(trapName) favoring a \(dirWord) counter-move (score \(scoreInt)/100)."
            )
        } else {
            sentences.append(
                "\(signal.symbol) (\(signal.timeframe.displayLabel)) triggered a \(trapName) favoring a \(dirWord) counter-move (score \(scoreInt)/100), reinforced by \(joinNaturalList(concepts))."
            )
        }

        let contextClause = buildBackdropSentence(for: signal)
        if !contextClause.isEmpty {
            sentences.append(contextClause)
        }

        if let levelsSentence = buildLevelsSentence(for: signal.levels) {
            sentences.append(levelsSentence)
        }

        let hint: String
        if signal.isMarketClosedSnapshot {
            hint = "Market is closed — wait for reopen and clean confirmation inside the entry zone."
        } else if !signal.rejectionReasons.isEmpty {
            let caveats = signal.rejectionReasons.prefix(2).map(humanizeRejectionReason)
            hint = "Caution: \(joinNaturalList(caveats)) — wait for a clean fill inside the zone rather than chasing."
        } else {
            hint = "Wait for price to enter the marked zone cleanly rather than chasing extended wicks."
        }

        return SignalNarrative(
            title: "Why Consider This Trap Setup",
            summary: sentences.joined(separator: " "),
            actionHint: hint
        )
    }

    // MARK: - Weak & Filtered Narrative

    private static func buildWeakNarrative(for signal: TradeSignal) -> SignalNarrative {
        let dirWord = directionPhrase(signal.direction)
        let scoreInt = Int(signal.confidencePercent.rounded())

        let reasons = signal.rejectionReasons
        let humanizedReasons = deduplicatePreservingOrder(reasons.map(humanizeRejectionReason))

        var sentences: [String] = []
        if humanizedReasons.isEmpty {
            sentences.append(
                "This \(signal.symbol) (\(signal.timeframe.displayLabel)) \(dirWord) candidate scored \(scoreInt)/100 and did not meet all quality gates for an actionable trade."
            )
        } else {
            sentences.append(
                "This \(signal.symbol) (\(signal.timeframe.displayLabel)) \(dirWord) candidate (score \(scoreInt)/100) was filtered out because \(joinNaturalList(humanizedReasons))."
            )
        }

        if !signal.alignedStrategies.isEmpty {
            let top = topConcepts(from: signal, limit: 2)
            if !top.isEmpty {
                sentences.append(
                    "Although \(joinNaturalList(top)) appeared on the chart, the missing safeguards reduce reliability."
                )
            }
        }

        let conditions = buildActionConditions(from: reasons, signal: signal)
        let actionHint = "Valid only if: \(joinNaturalList(conditions))."

        return SignalNarrative(
            title: "Why Not to Take This Trade",
            summary: sentences.joined(separator: " "),
            actionHint: actionHint
        )
    }

    // MARK: - Shared Helpers

    private static func directionPhrase(_ direction: TradeDirection) -> String {
        switch direction {
        case .long: return "bullish (Long)"
        case .short: return "bearish (Short)"
        case .neutral: return "neutral"
        }
    }

    private static func topConcepts(from signal: TradeSignal, limit: Int) -> [String] {
        let sorted = signal.alignedStrategies.sorted { lhs, rhs in
            if abs(lhs.weight - rhs.weight) > 1e-6 {
                return lhs.weight > rhs.weight
            }
            return lhs.id < rhs.id
        }
        var out: [String] = []
        for c in sorted {
            let label = humanizeContribution(c)
            if !out.contains(label) {
                out.append(label)
                if out.count >= limit { break }
            }
        }
        if out.isEmpty {
            for sid in signal.matchedStrategyIDs {
                let label = humanizeStrategy(sid)
                if !out.contains(label) {
                    out.append(label)
                    if out.count >= limit { break }
                }
            }
        }
        return out
    }

    private static func buildBackdropSentence(for signal: TradeSignal) -> String {
        var clauses: [String] = []

        let regimeText: String
        switch signal.regime {
        case .trending: regimeText = "trending market conditions"
        case .meanReverting: regimeText = "range-bound conditions"
        case .highVol: regimeText = "elevated volatility"
        case .crisis: regimeText = "crisis volatility"
        }

        let htfAligned: String
        if signal.htfBias == signal.direction && signal.direction != .neutral {
            htfAligned = "with higher-timeframe (\(signal.htfTimeframe.displayLabel)) trend alignment"
        } else if signal.htfBias == signal.direction.opposite && signal.direction != .neutral {
            htfAligned = "as a counter-trend move against the \(signal.htfTimeframe.displayLabel) bias"
        } else {
            htfAligned = "with a neutral \(signal.htfTimeframe.displayLabel) backdrop"
        }

        clauses.append("Formed during \(signal.killzone.displayName) in \(regimeText) \(htfAligned)")

        if signal.marketClass == .crypto {
            let isLiveOF = (signal.orderFlowSummary?.isLiveStream == true)
            let ofSource = isLiveOF ? "live exchange order flow" : "resting order book snapshot (REST)"
            switch signal.orderFlowStatus.lowercased() {
            case "aligned":
                if isLiveOF, let of = signal.orderFlowSummary, let tag = of.absorptionTag, !tag.isEmpty {
                    clauses.append("live exchange order flow shows passive absorption confirming the setup")
                } else if isLiveOF {
                    clauses.append("live exchange order flow confirms the direction")
                } else {
                    clauses.append("\(ofSource) leans in the setup direction")
                }
            case "conflicting":
                clauses.append("\(ofSource) shows opposing pressure")
            default:
                break
            }
        }

        if let catalyst = signal.postNewsCatalystBadge, !catalyst.isEmpty {
            switch classifyCatalystRelation(for: signal, badge: catalyst) {
            case .aligned:
                clauses.append("backed by an aligned recent macro catalyst (\(catalyst))")
            case .opposing:
                clauses.append("forming against an opposing recent macro catalyst (\(catalyst)) — exercise extra caution")
            case .whipsaw:
                clauses.append("forming amid post-news whipsaw caution (\(catalyst))")
            case .neutral:
                clauses.append("following recent macro news (\(catalyst))")
            }
        }

        guard !clauses.isEmpty else { return "" }
        if clauses.count == 1 {
            return "\(clauses[0])."
        }
        return "\(clauses[0]), and \(clauses.dropFirst().joined(separator: ", "))."
    }

    private enum CatalystRelation {
        case aligned
        case opposing
        case whipsaw
        case neutral
    }

    private static func classifyCatalystRelation(for signal: TradeSignal, badge: String) -> CatalystRelation {
        let badges = signal.psychologyReport.behavioralBadges
        let lower = badge.lowercased()

        if badges.contains("News Whipsaw Risk")
            || lower.contains("whipsaw")
            || lower.contains("volatility alert")
            || lower.contains("mixed ") {
            return .whipsaw
        }
        if badges.contains("Macro Catalyst Opposes") {
            return .opposing
        }
        if badges.contains("Macro Catalyst Aligned") {
            return .aligned
        }

        let catalystEvidence = signal.psychologyReport.evidence.filter {
            $0.badge == "Macro Release" || $0.badge == "Breaking News"
        }
        if !catalystEvidence.isEmpty, signal.direction != .neutral {
            if catalystEvidence.contains(where: { $0.proBias == signal.direction.opposite }) {
                return .opposing
            }
            if catalystEvidence.contains(where: { $0.proBias == signal.direction }) {
                return .aligned
            }
        }

        if lower.contains("news neutral") || lower.contains("in-line") {
            return .neutral
        }
        if signal.direction == .long {
            if lower.contains("news bearish") { return .opposing }
            if lower.contains("news bullish") { return .aligned }
        } else if signal.direction == .short {
            if lower.contains("news bullish") { return .opposing }
            if lower.contains("news bearish") { return .aligned }
        }
        return .neutral
    }

    private static func buildLevelsSentence(for levels: TradeLevels?) -> String? {
        guard let lv = levels,
              lv.riskPercent.isFinite,
              lv.riskRewardRatio.isFinite else { return nil }

        let riskStr = String(format: "%.2f%%", lv.riskPercent)
        let rr1Str = String(format: "1:%.2f", lv.riskRewardRatio)
        if lv.isTP2Enabled && lv.tp2RiskRewardRatio.isFinite {
            let rr2Str = String(format: "1:%.2f", lv.tp2RiskRewardRatio)
            return "Planned trade geometry risks \(riskStr) for a \(rr1Str) reward-to-risk ratio at Target 1 and \(rr2Str) at Target 2."
        }
        return "Planned trade geometry risks \(riskStr) for a \(rr1Str) reward-to-risk ratio at Target 1."
    }

    private static func humanizeRejectionReason(_ raw: String) -> String {
        let lower = raw.lowercased()
        if lower.contains("independent strategies aligned") {
            return "too few independent strategies agreed (\(raw))"
        }
        if lower.contains("multi-pillar independence") {
            return "the confirming signals came from a single strategy family instead of multiple independent pillars"
        }
        if lower.contains("confidence") && lower.contains("below") {
            return "its overall score fell below your minimum quality threshold (\(raw))"
        }
        if lower.contains("r:r") && lower.contains("below") {
            return "the reward-to-risk ratio is below your minimum floor (\(raw))"
        }
        if lower.contains("stop-loss") && lower.contains("exceeds") {
            return "the required stop-loss distance is wider than your risk cap (\(raw))"
        }
        if lower.contains("structural invalidation") {
            return "no clean structural price level was available to anchor a safe stop-loss"
        }
        if lower.contains("crisis regime") {
            return "the market is in a crisis volatility regime where automated risk protection blocks new trades"
        }
        if lower.contains("order flow conflict") {
            return "live crypto exchange order flow strongly opposes this direction"
        }
        if lower.contains("pre-news volatility shield") {
            return "a high-impact economic news release is imminent"
        }
        if lower.contains("post-news") || lower.contains("whipsaw") {
            return "post-news whipsaw volatility is still active"
        }
        if lower.contains("opposing unresolved") {
            return "an opposing liquidity trap is still active against this direction"
        }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildActionConditions(from reasons: [String], signal: TradeSignal) -> [String] {
        var conditions: [String] = []
        for raw in reasons {
            let lower = raw.lowercased()
            if lower.contains("independent strategies aligned") {
                conditions.append("more independent strategies confirm the same direction")
            } else if lower.contains("multi-pillar independence") {
                conditions.append("confirmation arrives from at least two distinct strategy pillars")
            } else if lower.contains("confidence") && lower.contains("below") {
                conditions.append("the confluence score rises above your minimum threshold")
            } else if lower.contains("r:r") && lower.contains("below") {
                conditions.append("a deeper pullback improves reward-to-risk above your floor")
            } else if lower.contains("stop-loss") && lower.contains("exceeds") {
                conditions.append("volatility tightens so the stop-loss fits within your max risk cap")
            } else if lower.contains("structural invalidation") {
                conditions.append("a clear swing structure forms to anchor stop-loss and targets")
            } else if lower.contains("crisis regime") {
                conditions.append("crisis volatility subsides back to normal market conditions")
            } else if lower.contains("order flow conflict") {
                conditions.append("exchange order flow shifts from opposing to neutral or aligned")
            } else if lower.contains("pre-news volatility shield") {
                conditions.append("the scheduled high-impact news release passes without whipsaw")
            } else if lower.contains("post-news") || lower.contains("whipsaw") {
                conditions.append("post-news volatility settles into clean directional structure")
            } else if lower.contains("opposing unresolved") {
                conditions.append("the opposing liquidity trap invalidates or resolves")
            }
        }

        let unique = deduplicatePreservingOrder(conditions)
        if !unique.isEmpty {
            return Array(unique.prefix(3))
        }
        if signal.regime == .crisis {
            return ["crisis volatility subsides and multi-pillar confluence confirms"]
        }
        return ["multiple independent strategy pillars align above your minimum score and reward-to-risk floor"]
    }

    private static func joinNaturalList(_ items: [String]) -> String {
        switch items.count {
        case 0: return ""
        case 1: return items[0]
        case 2: return "\(items[0]) and \(items[1])"
        default:
            let head = items.dropLast().joined(separator: ", ")
            return "\(head), and \(items[items.count - 1])"
        }
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for item in items where !item.isEmpty {
            if seen.insert(item).inserted {
                out.append(item)
            }
        }
        return out
    }
}
