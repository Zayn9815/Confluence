import Foundation

// MARK: - Plain-English Order Flow Narrative Models

public enum OrderFlowEventTone: String, Codable, Sendable, Equatable, Hashable {
    case bullish
    case bearish
    case neutral
    case warning
    case unavailable
}

public struct OrderFlowEventCard: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let title: String
    public let statusLabel: String
    public let detail: String
    public let tone: OrderFlowEventTone
    public let isEvaluated: Bool

    public init(
        id: String,
        title: String,
        statusLabel: String,
        detail: String,
        tone: OrderFlowEventTone,
        isEvaluated: Bool
    ) {
        self.id = id
        self.title = title
        self.statusLabel = statusLabel
        self.detail = detail
        self.tone = tone
        self.isEvaluated = isEvaluated
    }
}

public struct OrderFlowWallComparison: Codable, Sendable, Equatable, Hashable, Identifiable {
    public let id: String
    public let side: String
    public let price: Double
    public let formattedPrice: String
    public let distanceBps: Double?
    public let sizeMultiple: Double?
    public let isConfirmed: Bool
    public let statusBadge: String
    public let levelRelation: String
    public let isBlockingTarget: Bool

    public init(
        id: String,
        side: String,
        price: Double,
        formattedPrice: String,
        distanceBps: Double?,
        sizeMultiple: Double?,
        isConfirmed: Bool,
        statusBadge: String,
        levelRelation: String,
        isBlockingTarget: Bool
    ) {
        self.id = id
        self.side = side
        self.price = price
        self.formattedPrice = formattedPrice
        self.distanceBps = distanceBps
        self.sizeMultiple = sizeMultiple
        self.isConfirmed = isConfirmed
        self.statusBadge = statusBadge
        self.levelRelation = levelRelation
        self.isBlockingTarget = isBlockingTarget
    }
}

public struct OrderFlowNarrative: Codable, Sendable, Equatable, Hashable {
    public let heroVerdict: String
    public let alignment: String
    public let venue: String
    public let isLiveStream: Bool
    public let spreadBps: Double?
    public let obiWeighted: Double
    public let cvdRatio: Double
    public let bidPressureFraction: Double
    public let aggressiveBuyFraction: Double
    public let restingBookSummary: String
    public let aggressiveFlowSummary: String
    public let eventCards: [OrderFlowEventCard]
    public let wallLevelComparisons: [OrderFlowWallComparison]
    public let actionableTakeaway: String
    public let capturedAtEpochSeconds: TimeInterval?

    public init(
        heroVerdict: String,
        alignment: String,
        venue: String,
        isLiveStream: Bool,
        spreadBps: Double?,
        obiWeighted: Double,
        cvdRatio: Double,
        bidPressureFraction: Double,
        aggressiveBuyFraction: Double,
        restingBookSummary: String,
        aggressiveFlowSummary: String,
        eventCards: [OrderFlowEventCard],
        wallLevelComparisons: [OrderFlowWallComparison],
        actionableTakeaway: String,
        capturedAtEpochSeconds: TimeInterval?
    ) {
        self.heroVerdict = heroVerdict
        self.alignment = alignment
        self.venue = venue
        self.isLiveStream = isLiveStream
        self.spreadBps = spreadBps
        self.obiWeighted = obiWeighted
        self.cvdRatio = cvdRatio
        self.bidPressureFraction = bidPressureFraction
        self.aggressiveBuyFraction = aggressiveBuyFraction
        self.restingBookSummary = restingBookSummary
        self.aggressiveFlowSummary = aggressiveFlowSummary
        self.eventCards = eventCards
        self.wallLevelComparisons = wallLevelComparisons
        self.actionableTakeaway = actionableTakeaway
        self.capturedAtEpochSeconds = capturedAtEpochSeconds
    }
}

// MARK: - Pure-Swift Plain-English Order Flow Narrative Builder

public enum OrderFlowNarrativeBuilder {
    public static let restWindowRequiredMessage = "Needs live stream window (batch REST scan)"

    /// Builds a complete plain-English Order Flow narrative from a `ChartOrderFlowSummary`
    /// (works identically on live `TradeSignal` cards and persisted `TrackedJournalTrade` entries).
    public static func build(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        entry: Double?,
        stopLoss: Double?,
        target1: Double?,
        target2: Double?,
        precision: ChartPricePrecision
    ) -> OrderFlowNarrative {
        let divergence = resolveDivergence(from: summary)
        let absorption = resolveAbsorption(from: summary)
        let wallBlocksTP1 = resolveWallBlocksTP1(
            summary: summary,
            direction: direction,
            entry: entry,
            target1: target1
        )
        let blockingWallPrice = resolvedBlockingWallPrice(
            summary: summary,
            direction: direction,
            wallBlocksTP1: wallBlocksTP1,
            entry: entry,
            target1: target1
        )

        let isUnavailableOrThin = (summary.isLowLiquidity == true)
            || (summary.alignment == OrderFlowAlignment.unavailable.rawValue)
        let tradeCount = summary.tradeSampleCount
        let hasTradeWindow = summary.isLiveStream
            && (tradeCount ?? OrderFlowAnalyzer.minTradesForCVDAndAbsorption) >= OrderFlowAnalyzer.minTradesForCVDAndAbsorption

        let bidPct = Int((summary.bidPressureFraction * 100.0).rounded())
        let askPct = 100 - bidPct
        let aggressiveBuyFrac = min(0.95, max(0.05, (summary.cvdRatio + 1.0) * 0.5))

        // 1. Hero Verdict
        let heroVerdict = buildHeroVerdict(
            summary: summary,
            direction: direction,
            divergence: divergence,
            absorption: absorption,
            wallBlocksTP1: wallBlocksTP1,
            blockingWallPrice: blockingWallPrice,
            hasTradeWindow: hasTradeWindow,
            precision: precision
        )

        // 2. Resting Book & Aggressive Flow plain-English summaries (handle low-liquidity / unavailable FIRST)
        let restingBookSummary: String
        if isUnavailableOrThin {
            restingBookSummary = "Thin or unavailable order book — resting depth cannot reliably confirm this setup."
        } else if summary.obiWeighted >= 0.25 {
            restingBookSummary = "Heavy bid support stacked below price (\(bidPct)% Bid vs \(askPct)% Ask) — passive buyers are defending downside."
        } else if summary.obiWeighted <= -0.25 {
            restingBookSummary = "Heavy ask supply stacked above price (\(askPct)% Ask vs \(bidPct)% Bid) — passive sellers are capping upside."
        } else {
            restingBookSummary = "Balanced resting book around the spread (\(bidPct)% Bid vs \(askPct)% Ask) with no extreme liquidity skew."
        }

        let aggressiveFlowSummary: String
        if isUnavailableOrThin {
            aggressiveFlowSummary = "Order flow unavailable — wait for healthy order book liquidity before reading tape delta."
        } else if !summary.isLiveStream {
            aggressiveFlowSummary = "Batch REST snapshot — \(restWindowRequiredMessage.lowercased()) for aggressive trade delta."
        } else if !hasTradeWindow {
            let n = max(0, tradeCount ?? 0)
            aggressiveFlowSummary = "Warming up live tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption) trades) — wait for a fuller live stream window for strong delta conviction."
        } else if summary.cvdRatio >= 0.25 {
            aggressiveFlowSummary = "Aggressive market buyers are lifting offers (\(String(format: "CVD %+.0f%%", summary.cvdRatio * 100))), pushing upside momentum."
        } else if summary.cvdRatio <= -0.25 {
            aggressiveFlowSummary = "Aggressive market sellers are hitting bids (\(String(format: "CVD %+.0f%%", summary.cvdRatio * 100))), driving downside pressure."
        } else {
            aggressiveFlowSummary = "Two-way aggressive market orders with balanced tape delta (\(String(format: "CVD %+.0f%%", summary.cvdRatio * 100)))."
        }

        // 3. "What Happened & How" Event Cards
        let divergenceCard = buildDivergenceCard(
            divergence: divergence,
            isLiveStream: summary.isLiveStream,
            tradeSampleCount: tradeCount,
            isUnavailableOrThin: isUnavailableOrThin
        )
        let absorptionCard = buildAbsorptionCard(
            absorption: absorption,
            cvdRatio: summary.cvdRatio,
            isLiveStream: summary.isLiveStream,
            tradeSampleCount: tradeCount,
            isUnavailableOrThin: isUnavailableOrThin
        )
        let liquidationCard = buildLiquidationCard(
            summary: summary,
            hasTradeWindow: hasTradeWindow,
            isUnavailableOrThin: isUnavailableOrThin
        )
        let eventCards = [divergenceCard, absorptionCard, liquidationCard]

        // 4. "Liquidity Walls vs. Your Levels" comparisons
        let wallComparisons = buildWallComparisons(
            summary: summary,
            direction: direction,
            wallBlocksTP1: wallBlocksTP1,
            blockingWallPrice: blockingWallPrice,
            entry: entry,
            stopLoss: stopLoss,
            target1: target1,
            target2: target2,
            precision: precision
        )

        // 5. Concise 2-line Actionable Takeaway
        let actionableTakeaway = buildActionableTakeaway(
            summary: summary,
            direction: direction,
            divergence: divergence,
            absorption: absorption,
            wallBlocksTP1: wallBlocksTP1,
            blockingWallPrice: blockingWallPrice,
            hasTradeWindow: hasTradeWindow,
            isUnavailableOrThin: isUnavailableOrThin,
            precision: precision
        )

        return OrderFlowNarrative(
            heroVerdict: heroVerdict,
            alignment: summary.alignment,
            venue: summary.venue.isEmpty ? "Crypto Venue" : summary.venue,
            isLiveStream: summary.isLiveStream,
            spreadBps: summary.spreadBps,
            obiWeighted: summary.obiWeighted,
            cvdRatio: summary.cvdRatio,
            bidPressureFraction: summary.bidPressureFraction,
            aggressiveBuyFraction: aggressiveBuyFrac,
            restingBookSummary: restingBookSummary,
            aggressiveFlowSummary: aggressiveFlowSummary,
            eventCards: eventCards,
            wallLevelComparisons: wallComparisons,
            actionableTakeaway: actionableTakeaway,
            capturedAtEpochSeconds: summary.capturedAtEpochSeconds
        )
    }

    /// Convenience overload accepting a full `OrderFlowAssessment`.
    public static func build(
        assessment: OrderFlowAssessment,
        direction: TradeDirection,
        entry: Double?,
        stopLoss: Double?,
        target1: Double?,
        target2: Double?,
        precision: ChartPricePrecision
    ) -> OrderFlowNarrative {
        if let summary = assessment.chartSummary {
            return build(
                summary: summary,
                direction: direction,
                entry: entry,
                stopLoss: stopLoss,
                target1: target1,
                target2: target2,
                precision: precision
            )
        }
        let fallback = ChartOrderFlowSummary(
            obiWeighted: assessment.obiWeighted,
            cvdRatio: assessment.cvdRatio,
            divergenceTag: assessment.divergence.shortTag,
            absorptionTag: assessment.absorptionState.shortTag,
            alignment: assessment.alignment.rawValue,
            venue: assessment.venue,
            isLiveStream: assessment.isLiveWebSocket,
            spreadBps: assessment.spreadBps,
            compositeScore: assessment.compositeScore,
            confirmedWallBlocksTP1: assessment.confirmedWallBlocksTP1,
            tradeSampleCount: assessment.tradeSampleCount,
            capturedAtEpochSeconds: assessment.timestampEpochSeconds,
            divergenceRaw: assessment.divergence.rawValue,
            absorptionRaw: assessment.absorptionState.rawValue,
            isLowLiquidity: assessment.isLowLiquidity,
            blockingWallPrice: assessment.blockingWall?.price
        )
        return build(
            summary: fallback,
            direction: direction,
            entry: entry,
            stopLoss: stopLoss,
            target1: target1,
            target2: target2,
            precision: precision
        )
    }

    // MARK: - Private Builders

    private static func resolveDivergence(from summary: ChartOrderFlowSummary) -> OrderFlowDivergence {
        if let raw = summary.divergenceRaw, let parsed = OrderFlowDivergence(rawValue: raw) {
            return parsed
        }
        if let tag = summary.divergenceTag {
            if tag == "DIV+" { return .bullish }
            if tag == "DIV-" { return .bearish }
        }
        if !summary.isLiveStream {
            return .notEvaluated
        }
        if let count = summary.tradeSampleCount, count < OrderFlowAnalyzer.minTradesForCVDAndAbsorption {
            return .notEvaluated
        }
        return .none
    }

    private static func resolveAbsorption(from summary: ChartOrderFlowSummary) -> OrderFlowAbsorptionState {
        if let raw = summary.absorptionRaw, let parsed = OrderFlowAbsorptionState(rawValue: raw) {
            return parsed
        }
        if let tag = summary.absorptionTag {
            if tag == "ABSORB+" { return .bullishAbsorption }
            if tag == "ABSORB-" { return .bearishAbsorption }
        }
        if !summary.isLiveStream {
            return .notEvaluated
        }
        if let count = summary.tradeSampleCount, count < OrderFlowAnalyzer.minTradesForCVDAndAbsorption {
            return .notEvaluated
        }
        return .none
    }

    private static func resolveWallBlocksTP1(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        entry: Double?,
        target1: Double?
    ) -> Bool {
        if let explicit = summary.confirmedWallBlocksTP1 {
            return explicit
        }
        guard let e = entry, let t1 = target1, e.isFinite, t1.isFinite else { return false }
        if direction == .long {
            if let bw = summary.blockingWallPrice, bw.isFinite, bw > e, bw < t1 {
                return true
            }
            if let aw = summary.askWallPrice, summary.askWallConfirmed {
                return aw > e && aw < t1
            }
        }
        if direction == .short {
            if let bw = summary.blockingWallPrice, bw.isFinite, bw < e, bw > t1 {
                return true
            }
            if let bw = summary.bidWallPrice, summary.bidWallConfirmed {
                return bw < e && bw > t1
            }
        }
        return false
    }

    private static func resolvedBlockingWallPrice(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        wallBlocksTP1: Bool,
        entry: Double?,
        target1: Double?
    ) -> Double? {
        guard wallBlocksTP1 else { return nil }
        if let explicit = summary.blockingWallPrice, explicit.isFinite, explicit > 0 {
            return explicit
        }
        // Backwards-compatible fallback for legacy persisted summaries lacking `blockingWallPrice`:
        // only fall back to `askWallPrice`/`bidWallPrice` when that nearest wall is confirmed AND
        // strictly lies inside the (entry, target1) path so a confirmed wall outside the target path
        // is never displayed as blocking Target 1.
        guard let e = entry, let t1 = target1, e.isFinite, t1.isFinite else { return nil }
        if direction == .long,
           summary.askWallConfirmed,
           let aw = summary.askWallPrice,
           aw.isFinite, aw > 0,
           e < aw && aw < t1 {
            return aw
        }
        if direction == .short,
           summary.bidWallConfirmed,
           let bw = summary.bidWallPrice,
           bw.isFinite, bw > 0,
           t1 < bw && bw < e {
            return bw
        }
        return nil
    }

    private static func computedDistanceBps(from reference: Double?, to price: Double) -> Double? {
        guard let ref = reference, ref.isFinite, ref > 0, price.isFinite, price > 0 else { return nil }
        let bps = (abs(price - ref) / ref) * 10_000.0
        return bps.isFinite ? bps : nil
    }

    private static func notEvaluatedDetail(
        isLiveStream: Bool,
        tradeSampleCount: Int?,
        isUnavailableOrThin: Bool
    ) -> String {
        if isUnavailableOrThin {
            return "Order book liquidity is too thin or unavailable to evaluate."
        }
        if isLiveStream {
            let n = max(0, tradeSampleCount ?? 0)
            return "Warming up live tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption))"
        }
        return restWindowRequiredMessage
    }

    private static func buildHeroVerdict(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        divergence: OrderFlowDivergence,
        absorption: OrderFlowAbsorptionState,
        wallBlocksTP1: Bool,
        blockingWallPrice: Double?,
        hasTradeWindow: Bool,
        precision: ChartPricePrecision
    ) -> String {
        if summary.isLowLiquidity == true || summary.alignment == OrderFlowAlignment.unavailable.rawValue {
            return "Thin Order Book — Order Flow Unavailable for Confirmation"
        }
        if wallBlocksTP1 {
            let priceSuffix = blockingWallPrice.map { " at \(precision.format($0))" } ?? ""
            if direction == .long {
                return "Caution: Confirmed Ask Wall\(priceSuffix) Blocking Target 1"
            } else if direction == .short {
                return "Caution: Confirmed Bid Wall\(priceSuffix) Blocking Target 1"
            }
            return "Caution: Confirmed Liquidity Wall\(priceSuffix) Blocking Target 1"
        }
        if absorption == .bullishAbsorption {
            return direction == .short
                ? "Caution: Institutional Buyers Absorbing Sells Against Short"
                : "Institutional Buyers Absorbing Sells — Upward Pressure Building"
        }
        if absorption == .bearishAbsorption {
            return direction == .long
                ? "Caution: Institutional Sellers Absorbing Buys Against Long"
                : "Institutional Sellers Absorbing Buys — Downward Pressure Building"
        }
        if divergence == .bullish {
            return direction == .short
                ? "Caution: Bullish CVD Divergence Fighting Short Setup"
                : "Bullish Order Flow Divergence — Buyers Stepping In on Dips"
        }
        if divergence == .bearish {
            return direction == .long
                ? "Caution: Bearish CVD Divergence Fighting Long Setup"
                : "Bearish Order Flow Divergence — Upside Momentum Fading"
        }

        switch summary.alignment {
        case OrderFlowAlignment.aligned.rawValue:
            if summary.isLiveStream && hasTradeWindow {
                if direction == .long {
                    return "Aggressive Buyers Confirming Long — Clear Path Toward TP1"
                } else if direction == .short {
                    return "Aggressive Sellers Confirming Short — Clear Path Toward TP1"
                }
                return "Order Flow Skewed in Setup Direction"
            } else if !summary.isLiveStream {
                if direction == .long {
                    return "Resting Bid Depth Skewed Long (REST Book Only — Tape Not Evaluated)"
                } else if direction == .short {
                    return "Resting Ask Depth Skewed Short (REST Book Only — Tape Not Evaluated)"
                }
                return "Resting Order Book Skewed in Setup Direction (REST Book Only)"
            } else {
                let n = max(0, summary.tradeSampleCount ?? 0)
                if direction == .long {
                    return "Resting Bid Depth Skewed Long — Warming Up Live Tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption))"
                } else if direction == .short {
                    return "Resting Ask Depth Skewed Short — Warming Up Live Tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption))"
                }
                return "Resting Book Aligned — Warming Up Live Tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption))"
            }
        case OrderFlowAlignment.conflicting.rawValue:
            let scopeNote = summary.isLiveStream ? "Order Flow" : "Resting Book (REST)"
            if direction == .long {
                return "Caution: \(scopeNote) Leaning Bearish Against Long Setup"
            } else if direction == .short {
                return "Caution: \(scopeNote) Leaning Bullish Against Short Setup"
            }
            return "\(scopeNote) Conflicting With Setup Direction"
        default:
            return "Balanced Order Book — No Dominant Institutional Tilt Yet"
        }
    }

    private static func buildDivergenceCard(
        divergence: OrderFlowDivergence,
        isLiveStream: Bool,
        tradeSampleCount: Int?,
        isUnavailableOrThin: Bool
    ) -> OrderFlowEventCard {
        if isUnavailableOrThin {
            return OrderFlowEventCard(
                id: "divergence",
                title: "CVD Price Divergence",
                statusLabel: "Unavailable",
                detail: "Order book liquidity is too thin or unavailable to evaluate CVD divergence.",
                tone: .unavailable,
                isEvaluated: false
            )
        }
        switch divergence {
        case .notEvaluated:
            return OrderFlowEventCard(
                id: "divergence",
                title: "CVD Price Divergence",
                statusLabel: isLiveStream ? "Warming Up" : "Not Evaluated",
                detail: notEvaluatedDetail(isLiveStream: isLiveStream, tradeSampleCount: tradeSampleCount, isUnavailableOrThin: false),
                tone: .unavailable,
                isEvaluated: false
            )
        case .bullish:
            return OrderFlowEventCard(
                id: "divergence",
                title: "CVD Price Divergence",
                statusLabel: "Bullish Divergence",
                detail: "Price dipped while aggressive buying delta shifted higher — sellers are losing follow-through.",
                tone: .bullish,
                isEvaluated: true
            )
        case .bearish:
            return OrderFlowEventCard(
                id: "divergence",
                title: "CVD Price Divergence",
                statusLabel: "Bearish Divergence",
                detail: "Price pushed higher while aggressive selling delta rose — upside breakout lacks real tape demand.",
                tone: .bearish,
                isEvaluated: true
            )
        case .none:
            return OrderFlowEventCard(
                id: "divergence",
                title: "CVD Price Divergence",
                statusLabel: "None Detected",
                detail: "Price movement and aggressive market delta are tracking together without hidden divergence.",
                tone: .neutral,
                isEvaluated: true
            )
        }
    }

    private static func buildAbsorptionCard(
        absorption: OrderFlowAbsorptionState,
        cvdRatio: Double,
        isLiveStream: Bool,
        tradeSampleCount: Int?,
        isUnavailableOrThin: Bool
    ) -> OrderFlowEventCard {
        if isUnavailableOrThin {
            return OrderFlowEventCard(
                id: "absorption",
                title: "Passive Absorption",
                statusLabel: "Unavailable",
                detail: "Order book liquidity is too thin or unavailable to evaluate passive absorption.",
                tone: .unavailable,
                isEvaluated: false
            )
        }
        switch absorption {
        case .notEvaluated:
            return OrderFlowEventCard(
                id: "absorption",
                title: "Passive Absorption",
                statusLabel: isLiveStream ? "Warming Up" : "Not Evaluated",
                detail: notEvaluatedDetail(isLiveStream: isLiveStream, tradeSampleCount: tradeSampleCount, isUnavailableOrThin: false),
                tone: .unavailable,
                isEvaluated: false
            )
        case .bullishAbsorption:
            return OrderFlowEventCard(
                id: "absorption",
                title: "Passive Absorption",
                statusLabel: "Buyers Absorbing",
                detail: "Aggressive sellers attacked bids (\(String(format: "CVD %+.0f%%", cvdRatio * 100))), but passive institutional limit buyers soaked up the selling and held price firm.",
                tone: .bullish,
                isEvaluated: true
            )
        case .bearishAbsorption:
            return OrderFlowEventCard(
                id: "absorption",
                title: "Passive Absorption",
                statusLabel: "Sellers Absorbing",
                detail: "Aggressive buyers lifted offers (\(String(format: "CVD %+.0f%%", cvdRatio * 100))), but passive institutional limit sellers soaked up the buying and capped price.",
                tone: .bearish,
                isEvaluated: true
            )
        case .none:
            return OrderFlowEventCard(
                id: "absorption",
                title: "Passive Absorption",
                statusLabel: "None Detected",
                detail: "No heavy one-sided market aggression is stalling against a passive limit wall right now.",
                tone: .neutral,
                isEvaluated: true
            )
        }
    }

    private static func buildLiquidationCard(
        summary: ChartOrderFlowSummary,
        hasTradeWindow: Bool,
        isUnavailableOrThin: Bool
    ) -> OrderFlowEventCard {
        if isUnavailableOrThin {
            return OrderFlowEventCard(
                id: "liquidations",
                title: "Liquidation Flush",
                statusLabel: "Unavailable",
                detail: "Order book liquidity is too thin or unavailable to evaluate liquidation pressure.",
                tone: .unavailable,
                isEvaluated: false
            )
        }
        let longRatio = summary.longLiquidationRatio ?? 0.0
        let shortRatio = summary.shortLiquidationRatio ?? 0.0
        let exhaustDir = summary.liquidationExhaustionDirectionRaw ?? TradeDirection.neutral.rawValue

        if !summary.isLiveStream && longRatio == 0 && shortRatio == 0 {
            return OrderFlowEventCard(
                id: "liquidations",
                title: "Liquidation Flush",
                statusLabel: "Not Evaluated",
                detail: restWindowRequiredMessage,
                tone: .unavailable,
                isEvaluated: false
            )
        }
        if summary.isLiveStream && !hasTradeWindow && longRatio == 0 && shortRatio == 0 {
            let n = max(0, summary.tradeSampleCount ?? 0)
            return OrderFlowEventCard(
                id: "liquidations",
                title: "Liquidation Flush",
                statusLabel: "Warming Up",
                detail: "Warming up live tape (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption)) — monitoring liquidation stream.",
                tone: .unavailable,
                isEvaluated: false
            )
        }

        if exhaustDir == TradeDirection.long.rawValue || (longRatio >= 0.15 && longRatio > shortRatio * 1.5) {
            return OrderFlowEventCard(
                id: "liquidations",
                title: "Liquidation Flush",
                statusLabel: "Long Flush Exhaustion",
                detail: "Forced long liquidations flushed leveraged buyers (\(String(format: "%.0f%%", longRatio * 100)) of rolling tape), often exhausting downside momentum.",
                tone: .bullish,
                isEvaluated: true
            )
        }
        if exhaustDir == TradeDirection.short.rawValue || (shortRatio >= 0.15 && shortRatio > longRatio * 1.5) {
            return OrderFlowEventCard(
                id: "liquidations",
                title: "Liquidation Flush",
                statusLabel: "Short Squeeze Flush",
                detail: "Forced short liquidations squeezed bears (\(String(format: "%.0f%%", shortRatio * 100)) of rolling tape), raising near-term upside exhaustion risk.",
                tone: .bearish,
                isEvaluated: true
            )
        }
        return OrderFlowEventCard(
            id: "liquidations",
            title: "Liquidation Flush",
            statusLabel: "Calm Tape",
            detail: "No abnormal forced liquidation cascade detected in the current window.",
            tone: .neutral,
            isEvaluated: true
        )
    }

    private static func buildWallComparisons(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        wallBlocksTP1: Bool,
        blockingWallPrice: Double?,
        entry: Double?,
        stopLoss: Double?,
        target1: Double?,
        target2: Double?,
        precision: ChartPricePrecision
    ) -> [OrderFlowWallComparison] {
        var list: [OrderFlowWallComparison] = []

        // Prefer the actual confirmed blocking wall on the target-facing side when a confirmed wall blocks TP1
        // so an unconfirmed flash wall (or non-blocking nearest wall) never shadows the blocking wall card.
        let useBlockingForBid = (direction == .short && wallBlocksTP1 && blockingWallPrice != nil)
        let effectiveBidPrice: Double? = useBlockingForBid ? blockingWallPrice : summary.bidWallPrice
        if let bidPrice = effectiveBidPrice, bidPrice.isFinite, bidPrice > 0 {
            let matchesNearestBid: Bool = {
                guard summary.bidWallConfirmed, let nearest = summary.bidWallPrice, nearest.isFinite, nearest > 0 else { return false }
                let tol = max(bidPrice * 0.0005, Double.leastNormalMagnitude)
                return abs(nearest - bidPrice) <= tol
            }()
            let bidConfirmed = useBlockingForBid ? true : summary.bidWallConfirmed
            let distBps: Double? = (useBlockingForBid && !matchesNearestBid)
                ? computedDistanceBps(from: entry, to: bidPrice)
                : (summary.bidWallDistanceBps ?? computedDistanceBps(from: entry, to: bidPrice))
            let sizeMultiple: Double? = (useBlockingForBid && !matchesNearestBid) ? nil : summary.bidWallSizeMultiple
            let blocksShortTP1: Bool = {
                if useBlockingForBid { return true }
                guard direction == .short, let e = entry, let t1 = target1, e.isFinite, t1.isFinite else { return false }
                return bidPrice < e && bidPrice > t1
            }()
            let isBlocking = blocksShortTP1 && bidConfirmed
            let relation = describeWallRelation(
                wallPrice: bidPrice,
                isBidWall: true,
                isConfirmed: bidConfirmed,
                isBlockingTarget: isBlocking,
                direction: direction,
                entry: entry,
                stopLoss: stopLoss,
                target1: target1,
                target2: target2,
                precision: precision
            )
            list.append(OrderFlowWallComparison(
                id: "bid_wall",
                side: "Bid Wall",
                price: bidPrice,
                formattedPrice: precision.format(bidPrice),
                distanceBps: distBps,
                sizeMultiple: sizeMultiple,
                isConfirmed: bidConfirmed,
                statusBadge: bidConfirmed ? "Confirmed 6s+" : "Unconfirmed Flash",
                levelRelation: relation,
                isBlockingTarget: isBlocking
            ))
        }

        let useBlockingForAsk = (direction == .long && wallBlocksTP1 && blockingWallPrice != nil)
        let effectiveAskPrice: Double? = useBlockingForAsk ? blockingWallPrice : summary.askWallPrice
        if let askPrice = effectiveAskPrice, askPrice.isFinite, askPrice > 0 {
            let matchesNearestAsk: Bool = {
                guard summary.askWallConfirmed, let nearest = summary.askWallPrice, nearest.isFinite, nearest > 0 else { return false }
                let tol = max(askPrice * 0.0005, Double.leastNormalMagnitude)
                return abs(nearest - askPrice) <= tol
            }()
            let askConfirmed = useBlockingForAsk ? true : summary.askWallConfirmed
            let distBps: Double? = (useBlockingForAsk && !matchesNearestAsk)
                ? computedDistanceBps(from: entry, to: askPrice)
                : (summary.askWallDistanceBps ?? computedDistanceBps(from: entry, to: askPrice))
            let sizeMultiple: Double? = (useBlockingForAsk && !matchesNearestAsk) ? nil : summary.askWallSizeMultiple
            let blocksLongTP1: Bool = {
                if useBlockingForAsk { return true }
                guard direction == .long, let e = entry, let t1 = target1, e.isFinite, t1.isFinite else { return false }
                return askPrice > e && askPrice < t1
            }()
            let isBlocking = blocksLongTP1 && askConfirmed
            let relation = describeWallRelation(
                wallPrice: askPrice,
                isBidWall: false,
                isConfirmed: askConfirmed,
                isBlockingTarget: isBlocking,
                direction: direction,
                entry: entry,
                stopLoss: stopLoss,
                target1: target1,
                target2: target2,
                precision: precision
            )
            list.append(OrderFlowWallComparison(
                id: "ask_wall",
                side: "Ask Wall",
                price: askPrice,
                formattedPrice: precision.format(askPrice),
                distanceBps: distBps,
                sizeMultiple: sizeMultiple,
                isConfirmed: askConfirmed,
                statusBadge: askConfirmed ? "Confirmed 6s+" : "Unconfirmed Flash",
                levelRelation: relation,
                isBlockingTarget: isBlocking
            ))
        }

        if direction == .neutral, wallBlocksTP1, let bp = blockingWallPrice, bp.isFinite, bp > 0 {
            let tol = max(bp * 0.0005, Double.leastNormalMagnitude)
            let alreadyShown = list.contains { abs($0.price - bp) <= tol }
            if !alreadyShown {
                let distBps = computedDistanceBps(from: entry, to: bp)
                let relation = target1.map {
                    "Confirmed liquidity wall at \(precision.format(bp)) sits in front of TP1 (\(precision.format($0))) — may block Target 1."
                } ?? "Confirmed liquidity wall at \(precision.format(bp)) stands in front of Target 1."
                list.append(OrderFlowWallComparison(
                    id: "blocking_wall",
                    side: "Blocking Wall",
                    price: bp,
                    formattedPrice: precision.format(bp),
                    distanceBps: distBps,
                    sizeMultiple: nil,
                    isConfirmed: true,
                    statusBadge: "Confirmed 6s+",
                    levelRelation: relation,
                    isBlockingTarget: true
                ))
            }
        }

        return list
    }

    private static func describeWallRelation(
        wallPrice: Double,
        isBidWall: Bool,
        isConfirmed: Bool,
        isBlockingTarget: Bool,
        direction: TradeDirection,
        entry: Double?,
        stopLoss: Double?,
        target1: Double?,
        target2: Double?,
        precision: ChartPricePrecision
    ) -> String {
        let wallQuality = isConfirmed ? "persistent resting liquidity" : "unconfirmed flash liquidity"
        guard let e = entry, let t1 = target1, e.isFinite, e > 0, t1.isFinite, t1 > 0 else {
            if isBlockingTarget {
                return isBidWall
                    ? "Confirmed buy wall at \(precision.format(wallPrice)) sits directly between Entry and Target 1 — may block Target 1."
                    : "Confirmed sell wall at \(precision.format(wallPrice)) sits directly between Entry and Target 1 — may block Target 1."
            }
            return isBidWall
                ? "Resting bid support (\(wallQuality)) near \(precision.format(wallPrice))."
                : "Resting ask resistance (\(wallQuality)) near \(precision.format(wallPrice))."
        }

        if direction == .long {
            if !isBidWall {
                if isBlockingTarget || (wallPrice > e && wallPrice < t1) {
                    return isConfirmed
                        ? "Sits directly between Entry and TP1 (\(precision.format(t1))) — heavy sell wall may block Target 1."
                        : "Appears between Entry and TP1 (\(precision.format(t1))) — watch if it persists past 6s."
                }
                if wallPrice <= e {
                    return "Resting ask liquidity below your Long Entry (\(precision.format(e))) (\(wallQuality)) — price sits below this supply rather than blocking Target 1."
                }
                if let t2 = target2, t2.isFinite, wallPrice >= t1 && wallPrice <= t2 {
                    return "Sits between TP1 (\(precision.format(t1))) and TP2 (\(precision.format(t2))) — expect resistance after TP1."
                }
                return "Overhead ask liquidity above targets (\(wallQuality))."
            } else {
                if let sl = stopLoss, sl.isFinite {
                    if wallPrice <= e && wallPrice >= sl {
                        return "Cushions between Entry and Stop Loss (\(precision.format(sl))) — supports your downside protection."
                    }
                    if wallPrice < sl {
                        return "Sits below Stop Loss (\(precision.format(sl))) — secondary support outside trade invalidation."
                    }
                } else if wallPrice <= e {
                    return "Cushions below Entry (\(precision.format(e))) — supports your downside protection."
                }
                return "Bid liquidity stepping up above Entry (\(wallQuality))."
            }
        } else if direction == .short {
            if isBidWall {
                if isBlockingTarget || (wallPrice < e && wallPrice > t1) {
                    return isConfirmed
                        ? "Sits directly between Entry and TP1 (\(precision.format(t1))) — heavy buy wall may block Target 1."
                        : "Appears between Entry and TP1 (\(precision.format(t1))) — watch if it persists past 6s."
                }
                if wallPrice >= e {
                    return "Resting bid liquidity above your Short Entry (\(precision.format(e))) (\(wallQuality)) — sits behind entry rather than blocking Target 1."
                }
                if let t2 = target2, t2.isFinite, wallPrice <= t1 && wallPrice >= t2 {
                    return "Sits between TP1 (\(precision.format(t1))) and TP2 (\(precision.format(t2))) — expect demand after TP1."
                }
                return "Lower bid liquidity beyond targets (\(wallQuality))."
            } else {
                if let sl = stopLoss, sl.isFinite {
                    if wallPrice >= e && wallPrice <= sl {
                        return "Caps price between Entry and Stop Loss (\(precision.format(sl))) — reinforces your invalidation wall."
                    }
                    if wallPrice > sl {
                        return "Sits above Stop Loss (\(precision.format(sl))) — secondary supply outside trade invalidation."
                    }
                } else if wallPrice >= e {
                    return "Caps price above Entry (\(precision.format(e))) — reinforces your invalidation wall."
                }
                return "Ask liquidity pressing down below Entry (\(wallQuality))."
            }
        }

        return isBidWall
            ? "Bid wall (\(wallQuality)) anchored at \(precision.format(wallPrice))."
            : "Ask wall (\(wallQuality)) anchored at \(precision.format(wallPrice))."
    }

    private static func buildActionableTakeaway(
        summary: ChartOrderFlowSummary,
        direction: TradeDirection,
        divergence: OrderFlowDivergence,
        absorption: OrderFlowAbsorptionState,
        wallBlocksTP1: Bool,
        blockingWallPrice: Double?,
        hasTradeWindow: Bool,
        isUnavailableOrThin: Bool,
        precision: ChartPricePrecision
    ) -> String {
        let dirLabel = direction == .neutral ? "setup" : direction.rawValue.uppercased()
        if isUnavailableOrThin {
            return "Order flow is unavailable due to a thin or wide-spread book.\nRely on closed-candle structure and wait for normal liquidity before acting."
        }
        if wallBlocksTP1 {
            if let wp = blockingWallPrice {
                return "A confirmed liquidity wall at \(precision.format(wp)) stands in front of TP1 for this \(dirLabel).\nWait for the wall to pull or absorb before expecting clean follow-through."
            }
            return "A confirmed liquidity wall stands in front of TP1 for this \(dirLabel).\nWait for the wall to pull or absorb before expecting clean follow-through."
        }
        if summary.alignment == OrderFlowAlignment.aligned.rawValue {
            if !summary.isLiveStream {
                return "Resting order book depth leans with this \(dirLabel) on this REST snapshot, with live tape not yet evaluated.\nTreat chart structure as primary until a live WebSocket window confirms aggressive flow."
            }
            if !hasTradeWindow {
                let n = max(0, summary.tradeSampleCount ?? 0)
                return "Resting book depth favors this \(dirLabel), while live tape is warming up (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption) trades).\nRespect your structural Entry zone while live delta builds conviction."
            }
            if absorption.isDetected {
                return "Live passive absorption backs your \(dirLabel) bias on \(summary.venue.isEmpty ? "the tape" : summary.venue).\nStructure and order flow point the same way — stick to your planned Entry and Stop Loss."
            }
            return "Resting book depth and market aggression confirm this \(dirLabel) bias.\nRespect your structural Entry zone and manage size strictly inside your stop distance."
        }
        if summary.alignment == OrderFlowAlignment.conflicting.rawValue {
            if !summary.isLiveStream {
                return "Resting order book skew currently leans against this \(dirLabel) on this REST snapshot (live tape not evaluated).\nLet closed-candle structure prove itself and avoid chasing into opposing resting depth."
            }
            if divergence.isDetected || absorption.isDetected {
                return "Live tape shows opposing absorption/divergence fighting this \(dirLabel) setup.\nConsider waiting for tape pressure to flip or reducing conviction until flow clears."
            }
            return "Order book skew currently leans against this \(dirLabel) direction.\nLet closed-candle structure prove itself and avoid chasing into opposing resting depth."
        }
        if !summary.isLiveStream {
            return "Resting order book is balanced on this REST snapshot, with live tape events not yet evaluated.\nTreat chart structure as primary until a live WebSocket window confirms aggressive flow."
        }
        if !hasTradeWindow {
            let n = max(0, summary.tradeSampleCount ?? 0)
            return "Resting book is balanced while live tape is warming up (\(n)/\(OrderFlowAnalyzer.minTradesForCVDAndAbsorption) trades).\nRely on your closed-bar confluence rules and respect the defined invalidation level."
        }
        return "Order flow is neutral for this \(dirLabel) with no confirmed wall blocking your target path.\nRely on your closed-bar confluence rules and respect the defined invalidation level."
    }
}
