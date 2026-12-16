import Foundation

public enum NewsDirectionBias: String, Codable, Sendable, Equatable, Hashable {
    case bullish = "BULLISH"
    case bearish = "BEARISH"
    case neutral = "NEUTRAL"
    case twoWayWhipsaw = "TWO-WAY WHIPSAW"

    public var tradeDirection: TradeDirection {
        switch self {
        case .bullish: return .long
        case .bearish: return .short
        case .neutral, .twoWayWhipsaw: return .neutral
        }
    }
}

public enum NewsCatalystSeverity: String, Codable, Sendable, Equatable, Hashable {
    case high = "High Impact"
    case medium = "Medium Impact"
    case low = "Low Impact"
}

public struct NewsAssetImpactSummary: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { symbol }
    public let symbol: String
    public let displayName: String
    public let direction: NewsDirectionBias
    public let rationale: String
    public let severity: NewsCatalystSeverity

    public init(
        symbol: String,
        displayName: String,
        direction: NewsDirectionBias,
        rationale: String,
        severity: NewsCatalystSeverity
    ) {
        self.symbol = symbol
        self.displayName = displayName
        self.direction = direction
        self.rationale = rationale
        self.severity = severity
    }
}

public struct NewsMarketSummary: Codable, Sendable, Equatable, Hashable {
    public let title: String
    public let source: String
    public let timestampEpochSeconds: TimeInterval
    public let url: String?
    public let severity: NewsCatalystSeverity
    public let headlineBias: NewsDirectionBias
    public let recap: String
    public let whyItMovesMarket: [String]
    public let assetImpacts: [NewsAssetImpactSummary]
    public let isPreReleasePending: Bool
    public let isWhipsawGuardActive: Bool
    public let eventCurrency: String?
    public let macroStance: MacroStance?
    public let transmissionChannel: MacroTransmissionChannel?

    public init(
        title: String,
        source: String,
        timestampEpochSeconds: TimeInterval,
        url: String?,
        severity: NewsCatalystSeverity,
        headlineBias: NewsDirectionBias,
        recap: String,
        whyItMovesMarket: [String],
        assetImpacts: [NewsAssetImpactSummary],
        isPreReleasePending: Bool,
        isWhipsawGuardActive: Bool,
        eventCurrency: String? = nil,
        macroStance: MacroStance? = nil,
        transmissionChannel: MacroTransmissionChannel? = nil
    ) {
        self.title = title
        self.source = source
        self.timestampEpochSeconds = timestampEpochSeconds
        self.url = url
        self.severity = severity
        self.headlineBias = headlineBias
        self.recap = recap
        self.whyItMovesMarket = whyItMovesMarket
        self.assetImpacts = assetImpacts
        self.isPreReleasePending = isPreReleasePending
        self.isWhipsawGuardActive = isWhipsawGuardActive
        self.eventCurrency = eventCurrency
        self.macroStance = macroStance
        self.transmissionChannel = transmissionChannel
    }

    enum CodingKeys: String, CodingKey {
        case title, source, timestampEpochSeconds, url, severity, headlineBias
        case recap, whyItMovesMarket, assetImpacts, isPreReleasePending
        case isWhipsawGuardActive, eventCurrency, macroStance, transmissionChannel
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            title: try c.decode(String.self, forKey: .title),
            source: try c.decode(String.self, forKey: .source),
            timestampEpochSeconds: try c.decode(TimeInterval.self, forKey: .timestampEpochSeconds),
            url: try c.decodeIfPresent(String.self, forKey: .url),
            severity: try c.decode(NewsCatalystSeverity.self, forKey: .severity),
            headlineBias: try c.decode(NewsDirectionBias.self, forKey: .headlineBias),
            recap: try c.decode(String.self, forKey: .recap),
            whyItMovesMarket: try c.decode([String].self, forKey: .whyItMovesMarket),
            assetImpacts: try c.decode([NewsAssetImpactSummary].self, forKey: .assetImpacts),
            isPreReleasePending: try c.decode(Bool.self, forKey: .isPreReleasePending),
            isWhipsawGuardActive: try c.decode(Bool.self, forKey: .isWhipsawGuardActive),
            eventCurrency: try c.decodeIfPresent(String.self, forKey: .eventCurrency),
            macroStance: try c.decodeIfPresent(MacroStance.self, forKey: .macroStance),
            transmissionChannel: try c.decodeIfPresent(MacroTransmissionChannel.self, forKey: .transmissionChannel)
        )
    }
}

public enum NewsTradeVerdict: String, Codable, Sendable, Equatable, Hashable {
    case actionableSetup = "ACTIONABLE NEWS + MATH SETUP"
    case technicalOnlySetup = "TECHNICAL SETUP (NEUTRAL NEWS)"
    case waitNoTrade = "WAIT / NO TRADE"
}

public struct NewsTradeEvaluation: Codable, Sendable, Equatable, Hashable {
    public let symbol: String
    public let newsBias: NewsDirectionBias
    public let verdict: NewsTradeVerdict
    public let signal: TradeSignal?
    public let headlineSummary: String
    public let alignmentNotes: [String]
    public let requiredConfirmations: [String]

    public init(
        symbol: String,
        newsBias: NewsDirectionBias,
        verdict: NewsTradeVerdict,
        signal: TradeSignal?,
        headlineSummary: String,
        alignmentNotes: [String],
        requiredConfirmations: [String]
    ) {
        self.symbol = symbol
        self.newsBias = newsBias
        self.verdict = verdict
        self.signal = signal
        self.headlineSummary = headlineSummary
        self.alignmentNotes = alignmentNotes
        self.requiredConfirmations = requiredConfirmations
    }
}

public enum NewsTradeAnalyzer {
    /// Produces a deterministic cross-asset market direction summary for an Economic Calendar event.
    public static func summarize(
        event: EconomicEvent,
        nowEpochSeconds: TimeInterval,
        whipsawWindowMinutes: Int = 5
    ) -> NewsMarketSummary {
        let severity: NewsCatalystSeverity
        switch event.importance {
        case .high: severity = .high
        case .medium: severity = .medium
        case .low: severity = .low
        }

        let ccy = event.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let canonical = event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: event.name)
        let channel = MacroPolarityTable.transmissionChannel(for: canonical)
        let surprise = MacroSurpriseEngine.evaluateSurprise(
            event: event,
            nowEpochSeconds: nowEpochSeconds,
            whipsawWindowMinutes: whipsawWindowMinutes
        )

        let secondsUntil = event.scheduledEpochSeconds - nowEpochSeconds
        let elapsedSinceRelease = nowEpochSeconds - event.scheduledEpochSeconds
        let whipsawSeconds = Double(max(0, whipsawWindowMinutes) * 60)
        // Gate post-release pending lock strictly on `event.supportsActualRelease` so Forex Factory
        // schedule-only events never stay locked pending for 60 minutes after their release time.
        let isPending = !event.isPublished && (secondsUntil > 0 || (event.supportsActualRelease && secondsUntil > -3_600))
        let isPreReleaseBlackout = event.isExactClock && isPending && secondsUntil > 0 && secondsUntil <= 15 * 60
        let isTimeBasedPostReleaseWhipsaw = event.isExactClock
            && event.importance >= .medium
            && whipsawSeconds > 0
            && elapsedSinceRelease >= 0
            && elapsedSinceRelease <= whipsawSeconds
        let isWhipsaw = isPreReleaseBlackout
            || isTimeBasedPostReleaseWhipsaw
            || (surprise?.isInPostNewsWhipsawWindow ?? false)

        let headlineBias: NewsDirectionBias
        var whyBullets: [String] = []
        let recap: String

        if let res = surprise {
            switch res.currencyStance {
            case .hawkish:
                headlineBias = isWhipsaw ? .twoWayWhipsaw : .bullish
                recap = "\(ccy) \(event.name) printed hawkish vs forecast (\(formatMacroNumber(event.actual, unit: event.unit)) vs \(formatMacroNumber(event.forecast, unit: event.unit)))."
                whyBullets.append("A hawkish \(ccy) surprise lifts \(ccy) rate expectations and yields.")
                if ccy == "USD" {
                    if channel == .realGrowth {
                        whyBullets.append("Stronger US real growth supports USD & US equities (S&P 500, Nasdaq 100) while lifting real yields against Gold (XAU/USD), EUR/USD, and GBP/USD.")
                    } else {
                        whyBullets.append("Hotter inflation / higher real yields typically pressure Gold (XAU/USD), Nasdaq 100, S&P 500, EUR/USD, GBP/USD, and Bitcoin while lifting USD/JPY.")
                    }
                } else {
                    whyBullets.append("Stronger \(ccy) pushes \(ccy)-base pairs higher and \(ccy)-quote pairs lower.")
                }
            case .dovish:
                headlineBias = isWhipsaw ? .twoWayWhipsaw : .bearish
                recap = "\(ccy) \(event.name) printed dovish vs forecast (\(formatMacroNumber(event.actual, unit: event.unit)) vs \(formatMacroNumber(event.forecast, unit: event.unit)))."
                whyBullets.append("A dovish \(ccy) surprise softens \(ccy) yield expectations and eases financial conditions.")
                if ccy == "USD" {
                    if channel == .realGrowth {
                        whyBullets.append("Weaker US real growth weighs on USD & US equities while supporting Gold (XAU/USD), EUR/USD, and GBP/USD.")
                    } else {
                        whyBullets.append("Softer inflation / lower yields typically support Gold (XAU/USD), Nasdaq 100, S&P 500, EUR/USD, GBP/USD, and Bitcoin while pressuring USD/JPY.")
                    }
                } else {
                    whyBullets.append("Softer \(ccy) weighs on \(ccy)-base pairs and lifts \(ccy)-quote pairs.")
                }
            case .neutral:
                headlineBias = .neutral
                recap = "\(ccy) \(event.name) printed broadly in-line with consensus (\(formatMacroNumber(event.actual, unit: event.unit)) vs \(formatMacroNumber(event.forecast, unit: event.unit)))."
                whyBullets.append("In-line prints rarely sustain one-way institutional repricing; watch for range liquidity sweeps.")
            case .mixedWhipsaw:
                headlineBias = .twoWayWhipsaw
                recap = "\(ccy) \(event.name) delivered mixed macro signals with elevated two-way whipsaw risk."
                whyBullets.append("Conflicting components trigger stop runs on both sides before a clean closed-bar direction emerges.")
            }
            if isWhipsaw {
                whyBullets.append("Post-release \(whipsawWindowMinutes)m whipsaw guard is active — spreads and stop-hunts dominate initial candles.")
            }
        } else if !event.isPublished {
            headlineBias = (event.importance == .high || isTimeBasedPostReleaseWhipsaw) ? .twoWayWhipsaw : .neutral
            let forecastStr = formatMacroNumber(event.forecast, unit: event.unit)
            let prevStr = formatMacroNumber(event.previous, unit: event.unit)
            if isTimeBasedPostReleaseWhipsaw {
                recap = "\(ccy) \(event.name) release window is live (Forecast: \(forecastStr), Previous: \(prevStr)). Actual print pending — post-news whipsaw guard active."
                whyBullets.append("Post-release \(whipsawWindowMinutes)m whipsaw guard is active even before actual figures publish — spreads and stop-hunts dominate initial candles.")
            } else if !isPending && !event.supportsActualRelease {
                recap = "\(ccy) \(event.name) scheduled time has passed (schedule-only feed does not publish actuals; Forecast: \(forecastStr), Previous: \(prevStr))."
                whyBullets.append("Schedule-only calendar feeds do not publish actual figures — verify post-release reaction strictly via closed-bar market structure.")
            } else {
                recap = "Upcoming \(ccy) \(event.name) (Forecast: \(forecastStr), Previous: \(prevStr)). Actual is unpublished."
            }
            if let canonical {
                let higherIsHawkish = MacroPolarityTable.isHigherHawkish(for: canonical)
                if higherIsHawkish {
                    if ccy == "USD" && channel == .realGrowth {
                        whyBullets.append("An actual print ABOVE forecast signals stronger \(ccy) growth (bullish USD & equities, headwind for Gold/EUR/GBP); BELOW forecast is softer.")
                    } else {
                        whyBullets.append("An actual print ABOVE forecast is hawkish for \(ccy) (bearish for risk assets & Gold if USD); BELOW forecast is dovish.")
                    }
                } else {
                    whyBullets.append("An actual print ABOVE forecast is dovish for \(ccy) (higher joblessness/claims); BELOW forecast is hawkish.")
                }
            } else {
                whyBullets.append("Unclassified macro event without fixed polarity mapping — verify directional reaction strictly via closed-bar market structure.")
            }
            if isPending {
                whyBullets.append("Never front-run an unpublished print: wait for the official release and a closed post-news candle.")
            }
        } else {
            let ttlSeconds = MacroSurpriseEngine.catalystTTLSeconds(for: canonical)
            let isExpiredTTL = (event.forecast != nil) && (elapsedSinceRelease > ttlSeconds)
            headlineBias = isTimeBasedPostReleaseWhipsaw ? .twoWayWhipsaw : .neutral
            if isExpiredTTL {
                let ttlHours = Int((ttlSeconds / 3_600.0).rounded())
                recap = "\(ccy) \(event.name) catalyst window expired (>\(ttlHours)h since release: \(formatMacroNumber(event.actual, unit: event.unit)) vs \(formatMacroNumber(event.forecast, unit: event.unit)))."
                whyBullets.append("Initial macro repricing window (>\(ttlHours)h TTL) has elapsed — rely on fresh closed-bar structure.")
            } else if event.forecast == nil {
                recap = "\(ccy) \(event.name) published without a consensus forecast comparison."
                whyBullets.append("Without a consensus benchmark, verify directional reaction strictly via closed-bar market structure.")
            } else {
                recap = "\(ccy) \(event.name) published (\(formatMacroNumber(event.actual, unit: event.unit)) vs \(formatMacroNumber(event.forecast, unit: event.unit))) without an active directional catalyst."
                whyBullets.append("Verify directional reaction strictly via closed-bar market structure.")
            }
            if isTimeBasedPostReleaseWhipsaw {
                whyBullets.append("Post-release \(whipsawWindowMinutes)m whipsaw guard is active — spreads and stop-hunts dominate initial candles.")
            }
        }

        let targetSymbols = impactedSymbols(forCurrency: ccy, channel: channel)
        if targetSymbols.isEmpty {
            whyBullets.append("No directly exposed \(ccy) pairs in active default watchlist.")
        }
        let assetImpacts: [NewsAssetImpactSummary] = targetSymbols.map { symbol in
            let desc = WatchlistDefaults.descriptor(for: symbol)
            let display = desc?.displayName ?? symbol
            let bias: NewsDirectionBias
            let rationale: String
            if let res = surprise, let desc {
                let dir = MacroPolarityTable.impactDirection(
                    for: desc,
                    currency: ccy,
                    stance: res.currencyStance,
                    channel: channel
                )
                if isWhipsaw {
                    bias = .twoWayWhipsaw
                    rationale = "Post-release whipsaw window active; directional lean after settlement is \(dir == .neutral ? "NEUTRAL" : dir.rawValue.uppercased())."
                } else {
                    bias = biasFrom(direction: dir)
                    rationale = rationaleForAsset(symbol: symbol, currency: ccy, stance: res.currencyStance, direction: dir)
                }
            } else {
                bias = (isTimeBasedPostReleaseWhipsaw || (isPending && event.importance == .high)) ? .twoWayWhipsaw : .neutral
                if isTimeBasedPostReleaseWhipsaw {
                    rationale = "Post-release \(whipsawWindowMinutes)m whipsaw guard active — wait for spreads to normalize and a closed candle."
                } else {
                    rationale = isPending
                        ? "Pending \(ccy) release — directional bias activates once Actual prints vs Forecast."
                        : "No decisive macro surprise — rely on closed-bar technical structure."
                }
            }
            return NewsAssetImpactSummary(
                symbol: symbol,
                displayName: display,
                direction: bias,
                rationale: rationale,
                severity: severity
            )
        }

        return NewsMarketSummary(
            title: "\(event.countryCode) \(event.name)",
            source: event.source == .biquote ? "biquote.io Calendar" : "Forex Factory Schedule",
            timestampEpochSeconds: event.scheduledEpochSeconds,
            url: nil,
            severity: severity,
            headlineBias: headlineBias,
            recap: recap,
            whyItMovesMarket: whyBullets,
            assetImpacts: assetImpacts,
            isPreReleasePending: isPending,
            isWhipsawGuardActive: isWhipsaw,
            eventCurrency: ccy,
            macroStance: surprise?.currencyStance,
            transmissionChannel: channel
        )
    }

    /// Produces a deterministic cross-asset market direction summary for a Breaking News headline.
    public static func summarize(newsItem: BreakingNewsItem) -> NewsMarketSummary {
        let absPolarity = abs(newsItem.polarityScore)
        let severity: NewsCatalystSeverity
        if absPolarity >= 1.5 {
            severity = .high
        } else if absPolarity >= 0.8 || !newsItem.matchedKeywords.isEmpty {
            severity = .medium
        } else {
            severity = .low
        }

        let headlineBias: NewsDirectionBias
        switch newsItem.sentiment {
        case .bullish: headlineBias = .bullish
        case .bearish: headlineBias = .bearish
        case .volatileNeutral:
            headlineBias = newsItem.matchedKeywords.isEmpty ? .neutral : .twoWayWhipsaw
        }

        var whyBullets: [String] = []
        if !newsItem.matchedKeywords.isEmpty {
            whyBullets.append("Detected catalysts: \(newsItem.matchedKeywords.prefix(4).joined(separator: ", ")).")
        }
        switch headlineBias {
        case .bullish:
            whyBullets.append("Positive headline polarity (\(String(format: "%+.1f", newsItem.polarityScore))) supports risk appetite / buying flows on directly linked pairs.")
        case .bearish:
            whyBullets.append("Negative headline polarity (\(String(format: "%+.1f", newsItem.polarityScore))) introduces headline de-risking or selling pressure on exposed assets.")
        case .twoWayWhipsaw:
            whyBullets.append("Event-driven macro/geopolitical volatility often sweeps both highs and lows before establishing trend continuation.")
        case .neutral:
            whyBullets.append("Informational headline without strong directional polarity — technical structure governs trade selection.")
        }

        let rawSymbols = newsItem.affectedAssets.isEmpty ? ["BTC/USDT", "XAU/USD", "US500", "NAS100"] : newsItem.affectedAssets
        let assetImpacts: [NewsAssetImpactSummary] = rawSymbols.compactMap { sym in
            guard let desc = WatchlistDefaults.descriptor(for: sym) else { return nil }
            let pairBias = assetBiasForHeadline(newsItem: newsItem, asset: desc, baseBias: headlineBias)
            let rationale: String
            switch pairBias {
            case .bullish:
                rationale = "Headline tailwind favors LONG continuation if closed-bar structure & R:R confirm."
            case .bearish:
                rationale = "Headline headwind favors SHORT continuation if closed-bar structure & R:R confirm."
            case .twoWayWhipsaw:
                rationale = "Headline raises intraday volatility; wait for liquidity sweep + BOS/MSS confirmation."
            case .neutral:
                rationale = "Indirect or neutral headline exposure; trade only on independent multi-strategy confluence."
            }
            return NewsAssetImpactSummary(
                symbol: desc.symbol,
                displayName: desc.displayName,
                direction: pairBias,
                rationale: rationale,
                severity: severity
            )
        }

        let recap = newsItem.summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            ? newsItem.summary!
            : newsItem.title

        return NewsMarketSummary(
            title: newsItem.title,
            source: newsItem.source,
            timestampEpochSeconds: newsItem.publishedEpochSeconds,
            url: newsItem.url,
            severity: severity,
            headlineBias: headlineBias,
            recap: recap,
            whyItMovesMarket: whyBullets,
            assetImpacts: assetImpacts,
            isPreReleasePending: false,
            isWhipsawGuardActive: headlineBias == .twoWayWhipsaw
        )
    }

    /// Fuses a selected news item's directional bias with live/closed-candle deterministic `SignalEngine.analyze(...)`
    /// (including optional live crypto `orderFlowSnapshot`) to emit an Actionable News+Math setup,
    /// Technical-Only setup (when news is neutral), or explicit `WAIT / NO TRADE` safety verdict.
    public static func evaluateTrade(
        summary: NewsMarketSummary,
        asset: AssetDescriptor,
        rawEntryCandles: [Candle],
        rawHTFCandles: [Candle],
        timeframe: Timeframe,
        htfTimeframe: Timeframe = .h4,
        okxDerivatives: OKXDerivativesSnapshot? = nil,
        cftcCOTRecords: [CFTCCOTRecord] = [],
        calendarEvents: [EconomicEvent] = [],
        breakingNews: [BreakingNewsItem] = [],
        fearGreed: FearGreedSnapshot? = nil,
        config: EngineConfig = EngineConfig(),
        dataProvider: String,
        serverNowEpochSeconds: TimeInterval,
        orderFlowSnapshot: OrderFlowSnapshot? = nil
    ) -> NewsTradeEvaluation {
        let assetImpact = summary.assetImpacts.first { $0.symbol.caseInsensitiveCompare(asset.symbol) == .orderedSame }
        let newsBias: NewsDirectionBias
        if let impact = assetImpact {
            newsBias = impact.direction
        } else if let ccy = summary.eventCurrency, let stance = summary.macroStance {
            let dir = MacroPolarityTable.impactDirection(
                for: asset,
                currency: ccy,
                stance: stance,
                channel: summary.transmissionChannel ?? .inflationAndRates
            )
            newsBias = summary.isWhipsawGuardActive ? .twoWayWhipsaw : biasFrom(direction: dir)
        } else {
            newsBias = summary.headlineBias
        }

        let analysis = SignalEngine.analyze(
            asset: asset,
            rawEntryCandles: rawEntryCandles,
            rawHTFCandles: rawHTFCandles,
            timeframe: timeframe,
            htfTimeframe: htfTimeframe,
            okxDerivatives: okxDerivatives,
            cftcCOTRecords: cftcCOTRecords,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            config: config,
            dataProvider: dataProvider,
            serverNowEpochSeconds: serverNowEpochSeconds,
            orderFlowSnapshot: orderFlowSnapshot
        )

        var notes: [String] = []
        var confirmNeeded: [String] = []

        if summary.isPreReleasePending {
            confirmNeeded.append("Wait for the official Actual print to publish before entering.")
        }
        if summary.isWhipsawGuardActive || newsBias == .twoWayWhipsaw {
            confirmNeeded.append("Wait out the initial volatility/whipsaw window and confirm a closed-bar BOS/MSS.")
        }
        if analysis.regimeAssessment.regime == .crisis {
            confirmNeeded.append("Crisis volatility regime active (risk_state=reduce) — stand aside until ATR normalizes.")
        }

        guard let rawSignal = analysis.signal else {
            if !analysis.hygieneReport.isUsable {
                let reason = analysis.hygieneReport.rejectionReason?.rawValue ?? "insufficient closed candles"
                confirmNeeded.append("Wait for clean closed-candle feed (\(reason)).")
                return NewsTradeEvaluation(
                    symbol: asset.symbol,
                    newsBias: newsBias,
                    verdict: .waitNoTrade,
                    signal: nil,
                    headlineSummary: "Unable to build a closed-bar setup on \(asset.symbol) (\(reason)).",
                    alignmentNotes: notes,
                    requiredConfirmations: deduplicatePreservingOrder(confirmNeeded)
                )
            } else {
                let reason = "Score below 50/100 minimum setup floor"
                notes.append("Closed-candle feed passed hygiene checks, but technical alignment scored below the 50/100 minimum setup floor.")
                confirmNeeded.append("Wait for stronger multi-pillar closed-bar confluence (>= 50/100 floor) before acting.")
                return NewsTradeEvaluation(
                    symbol: asset.symbol,
                    newsBias: newsBias,
                    verdict: .waitNoTrade,
                    signal: nil,
                    headlineSummary: "WAIT / NO TRADE on \(asset.symbol): Closed candles are clean, but alignment did not clear the 50/100 setup floor (\(reason)).",
                    alignmentNotes: notes,
                    requiredConfirmations: deduplicatePreservingOrder(confirmNeeded)
                )
            }
        }

        let signal = rawSignal.withOrigin(.news)

        notes.append("Technical engine direction: \(signal.direction.rawValue.uppercased()) (Score \(Int(signal.confidencePercent.rounded()))/100 · \(signal.alignedStrategies.count) aligned).")
        if let lv = signal.levels {
            notes.append("Calculated R:R 1:\(String(format: "%.2f", lv.riskRewardRatio)) with \(String(format: "%.2f", lv.riskPercent))% stop distance.")
        }
        if signal.isMarketClosedSnapshot {
            confirmNeeded.append("\(asset.symbol) market is currently closed — re-verify at session open before acting.")
        }

        let newsDir = newsBias.tradeDirection
        let newsOpposesMath = (newsDir != .neutral && signal.direction != .neutral && newsDir != signal.direction)

        if newsOpposesMath {
            notes.append("Conflict: News bias leans \(newsBias.rawValue), while closed-bar structure favors \(signal.direction.rawValue.uppercased()).")
            confirmNeeded.append("Wait for a closed-bar \(newsDir == .long ? "Bullish" : "Bearish") MSS/BOS or Liquidity Sweep aligning chart structure with the news catalyst.")
        } else if newsDir != .neutral && newsDir == signal.direction {
            notes.append("Alignment confirmed: Both news catalyst (\(newsBias.rawValue)) and chart math agree \(signal.direction.rawValue.uppercased()).")
        } else if newsDir == .neutral {
            notes.append("News catalyst is neutral — evaluation relies strictly on closed-bar technical confluence.")
        }

        if !signal.rejectionReasons.isEmpty {
            confirmNeeded.append(contentsOf: signal.rejectionReasons)
        }

        let passesTechnicalAndRiskGates = (signal.category == .strongSignal)
            && !summary.isPreReleasePending
            && !summary.isWhipsawGuardActive
            && !newsOpposesMath
            && !signal.isMarketClosedSnapshot
            && analysis.regimeAssessment.regime != .crisis

        let verdict: NewsTradeVerdict
        let headlineSummary: String
        if passesTechnicalAndRiskGates && newsDir != .neutral && newsDir == signal.direction {
            verdict = .actionableSetup
            headlineSummary = "\(asset.symbol) \(signal.direction.rawValue.uppercased()) passes full News + Math confluence (Score \(Int(signal.confidencePercent.rounded()))/100 · \(signal.strengthBreakdown?.strengthLabel ?? signal.tier.displayName))."
        } else if passesTechnicalAndRiskGates && newsDir == .neutral {
            verdict = .technicalOnlySetup
            headlineSummary = "\(asset.symbol) \(signal.direction.rawValue.uppercased()) passes closed-bar technical gates (Score \(Int(signal.confidencePercent.rounded()))/100), with neutral news catalyst (technical-only setup)."
        } else if newsOpposesMath {
            verdict = .waitNoTrade
            headlineSummary = "WAIT / NO TRADE on \(asset.symbol): News leans \(newsBias.rawValue) but closed-bar math opposes (\(signal.direction.rawValue.uppercased()))."
        } else if summary.isPreReleasePending {
            verdict = .waitNoTrade
            headlineSummary = "WAIT / NO TRADE on \(asset.symbol): Catalyst is not yet published."
        } else {
            verdict = .waitNoTrade
            headlineSummary = "WAIT / NO TRADE on \(asset.symbol): Closed-bar technical & risk gates are not yet fully confirmed."
        }

        return NewsTradeEvaluation(
            symbol: asset.symbol,
            newsBias: newsBias,
            verdict: verdict,
            signal: signal,
            headlineSummary: headlineSummary,
            alignmentNotes: notes,
            requiredConfirmations: deduplicatePreservingOrder(confirmNeeded)
        )
    }

    // MARK: - Private Helpers

    private static func impactedSymbols(
        forCurrency currency: String,
        channel: MacroTransmissionChannel = .inflationAndRates
    ) -> [String] {
        let ccy = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let derived = MacroPolarityTable.directionalImpacts(currency: ccy, stance: .hawkish, channel: channel)
            .map(\.assetLabel)
            .filter { WatchlistDefaults.descriptor(for: $0) != nil }
        if !derived.isEmpty {
            return derived
        }
        // Fallback to any WatchlistDefaults asset explicitly exposed to `ccy` (returns [] for non-watchlist currencies
        // instead of fabricating 4 unrelated USD/EUR impacts).
        return WatchlistDefaults.assets
            .filter { $0.exposedMacroCurrencies.contains(ccy) }
            .map(\.symbol)
    }

    private static func biasFrom(direction: TradeDirection) -> NewsDirectionBias {
        switch direction {
        case .long: return .bullish
        case .short: return .bearish
        case .neutral: return .neutral
        }
    }

    private static func rationaleForAsset(
        symbol: String,
        currency: String,
        stance: MacroStance,
        direction: TradeDirection
    ) -> String {
        guard direction != .neutral else {
            return "Limited direct directional transmission from this \(currency) release."
        }
        let stanceText = (stance == .hawkish) ? "Hawkish \(currency)" : "Dovish \(currency)"
        let move = (direction == .long) ? "upside" : "downside"
        return "\(stanceText) surprise historically transmits \(move) pressure onto \(symbol)."
    }

    private static func assetBiasForHeadline(
        newsItem: BreakingNewsItem,
        asset: AssetDescriptor,
        baseBias: NewsDirectionBias
    ) -> NewsDirectionBias {
        // Preserve `.twoWayWhipsaw` when the headline carries conflicting/volatile-neutral polarity.
        if baseBias == .twoWayWhipsaw && abs(newsItem.polarityScore) < 0.8 {
            return .twoWayWhipsaw
        }
        let effectivePolarity = HeadlineSentimentClassifier.currencyAwarePolarity(for: newsItem, asset: asset)
        if effectivePolarity >= 0.8 {
            return .bullish
        }
        if effectivePolarity <= -0.8 {
            return .bearish
        }
        if baseBias == .twoWayWhipsaw {
            return .twoWayWhipsaw
        }
        return .neutral
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        out.reserveCapacity(items.count)
        for item in items where !item.isEmpty {
            if seen.insert(item).inserted {
                out.append(item)
            }
        }
        return out
    }

    private static func formatMacroNumber(_ value: Double?, unit: String?) -> String {
        guard let v = value, v.isFinite else { return "—" }
        let formatted = abs(v) >= 100 ? String(format: "%.1f", v) : String(format: "%.2f", v)
        if let u = unit, !u.isEmpty {
            return "\(formatted)\(u)"
        }
        return formatted
    }
}
