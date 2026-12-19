import Foundation

public enum MacroSurpriseEngine {
    /// Default macro surprise TTL (4 hours); high-impact CPI/NFP/FOMC spikes expire faster (2 hours).
    public static func catalystTTLSeconds(for indicator: CanonicalMacroIndicator?) -> TimeInterval {
        switch indicator {
        case .cpi, .coreCpi, .nfp, .centralBankRate:
            return 2.0 * 3_600.0
        default:
            return 4.0 * 3_600.0
        }
    }

    /// Domain-calibrated consensus surprise standard deviation (`sigma`) for dimensionless z-score normalization.
    /// Automatically adapts between `"K"`-scaled and raw-unit payroll/claims prints.
    public static func calibratedSurpriseSigma(
        for indicator: CanonicalMacroIndicator,
        event: EconomicEvent,
        forecast: Double
    ) -> Double {
        let mult = (event.multiplier ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        switch indicator {
        case .nfp:
            let isRawUnits = (mult.isEmpty && abs(forecast) >= 10_000.0)
            return isRawUnits ? 35_000.0 : 35.0
        case .initialJoblessClaims:
            let isRawUnits = (mult.isEmpty && abs(forecast) >= 10_000.0)
            return isRawUnits ? 12_000.0 : 12.0
        case .cpi, .coreCpi, .pce, .corePce, .ppi:
            return 0.10
        case .unemploymentRate, .averageHourlyEarnings:
            return 0.10
        case .centralBankRate:
            return 0.125
        case .ismPmi:
            return 1.0
        case .gdp, .retailSales:
            return 0.25
        }
    }

    /// Evaluates Stage-2 Actual-vs-Forecast surprise for a single published event.
    /// Strictly returns `nil` when `actual == nil` or `forecast == nil` (NEVER coerces nil to 0)
    /// or when the release has exceeded its strict TTL (4h default, 2h for CPI/NFP/FOMC, unless `ttlOverrideSeconds` is provided).
    public static func evaluateSurprise(
        event: EconomicEvent,
        nowEpochSeconds: TimeInterval,
        whipsawWindowMinutes: Int = 5,
        ttlOverrideSeconds: TimeInterval? = nil
    ) -> MacroSurpriseResult? {
        guard event.supportsActualRelease,
              event.scheduledEpochSeconds.isFinite,
              nowEpochSeconds.isFinite,
              event.scheduledEpochSeconds <= nowEpochSeconds,
              let actual = event.actual, actual.isFinite,
              let forecast = event.forecast, forecast.isFinite
        else {
            return nil
        }

        let canonical = event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: event.name)
        let elapsedSeconds = nowEpochSeconds - event.scheduledEpochSeconds
        let ttlSeconds: TimeInterval
        if let override = ttlOverrideSeconds, override.isFinite, override > 0 {
            ttlSeconds = override
        } else {
            ttlSeconds = catalystTTLSeconds(for: canonical)
        }
        guard elapsedSeconds >= 0 && elapsedSeconds <= ttlSeconds else {
            return nil
        }

        let rawDelta = actual - forecast
        let denom = max(abs(forecast), 0.1)
        let surprisePct = (rawDelta / denom) * 100.0

        // Null-safe prior-revision delta (strictly gated on actual != nil above):
        // netDelta = (actual - forecast) + 0.5 * (revisedPrevious - previous)
        let hasRevisionPair: Bool
        let revisionDelta: Double
        if let rev = event.revisedPrevious, rev.isFinite,
           let prev = event.previous, prev.isFinite {
            hasRevisionPair = true
            revisionDelta = rev - prev
        } else {
            hasRevisionPair = false
            revisionDelta = 0.0
        }
        let netDelta = rawDelta + 0.5 * revisionDelta

        let stance: MacroStance
        let surpriseZScore: Double?
        let revisionZScore: Double?
        let channel: MacroTransmissionChannel

        if let canonical {
            channel = MacroPolarityTable.transmissionChannel(for: canonical)
            let higherIsHawkish = MacroPolarityTable.isHigherHawkish(for: canonical)
            let sigma = calibratedSurpriseSigma(for: canonical, event: event, forecast: forecast)
            let z = (sigma.isFinite && sigma > 0) ? (netDelta / sigma) : 0.0
            surpriseZScore = z.isFinite ? z : nil
            if hasRevisionPair && sigma.isFinite && sigma > 0 {
                let rz = revisionDelta / sigma
                revisionZScore = rz.isFinite ? rz : nil
            } else {
                revisionZScore = nil
            }
            let isMaterialSurprise = abs(netDelta) >= 1e-6 && abs(z) >= 0.90

            if !isMaterialSurprise {
                stance = .neutral
            } else if (netDelta > 0 && higherIsHawkish) || (netDelta < 0 && !higherIsHawkish) {
                stance = .hawkish
            } else {
                stance = .dovish
            }
        } else {
            // Unrecognized indicators NEVER default to hawkish — return neutral strictly.
            channel = .inflationAndRates
            surpriseZScore = nil
            revisionZScore = nil
            stance = .neutral
        }

        let singleRegimeTag: MacroRegimeTag? = {
            if stance == .mixedWhipsaw { return .mixedWhipsaw }
            guard let canonical, stance == .hawkish || stance == .dovish else { return nil }
            switch canonical {
            case .cpi, .coreCpi, .pce, .corePce, .ppi, .averageHourlyEarnings:
                return stance == .hawkish ? .hawkishInflationShock : .goldilocksDisinflation
            case .centralBankRate:
                return stance == .hawkish ? .hawkishInflationShock : .dovishPivotSignal
            case .gdp, .retailSales, .ismPmi, .nfp, .unemploymentRate, .initialJoblessClaims:
                return stance == .hawkish ? .reflationBoom : .growthSlowdown
            }
        }()

        let ccy = event.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let impacts = MacroPolarityTable.directionalImpacts(currency: ccy, stance: stance, channel: channel)
        let inWhipsaw = elapsedSeconds >= 0 && elapsedSeconds <= Double(max(0, whipsawWindowMinutes) * 60)

        let arrowParts = impacts.prefix(4).map { impact -> String in
            let arrow = impact.direction == .long ? "↑" : (impact.direction == .short ? "↓" : "→")
            return "\(impact.assetLabel) \(arrow)"
        }
        let stanceTag: String
        switch stance {
        case .hawkish: stanceTag = "Hawkish \(ccy)"
        case .dovish: stanceTag = "Dovish \(ccy)"
        case .neutral: stanceTag = "In-Line \(ccy)"
        case .mixedWhipsaw: stanceTag = "Mixed \(ccy)"
        }
        let summary = "\(event.name) (\(stanceTag)) -> \(arrowParts.joined(separator: " · "))"

        return MacroSurpriseResult(
            event: event,
            surpriseDelta: rawDelta,
            surprisePercent: surprisePct,
            currencyStance: stance,
            impacts: impacts,
            summaryLine: summary,
            isInPostNewsWhipsawWindow: inWhipsaw,
            surpriseZScore: surpriseZScore,
            revisionAdjustedDelta: netDelta,
            revisionZScore: revisionZScore,
            regimeTag: singleRegimeTag
        )
    }

    /// Classifies simultaneous macro release clusters into deterministic institutional regime tags
    /// (e.g., `.stagflationShock`, `.goldilocksDisinflation`, `.hotGrowthCoolingWages`, `.mixedWhipsaw`).
    public static func classifyRegimeTags(
        results: [MacroSurpriseResult],
        netStance: MacroStance
    ) -> [MacroRegimeTag] {
        var inflationHot = false
        var inflationCool = false
        var wagesHot = false
        var wagesCool = false
        var ratesHawkish = false
        var ratesDovish = false
        var growthHot = false
        var growthWeak = false

        for item in results {
            guard item.currencyStance == .hawkish || item.currencyStance == .dovish else { continue }
            guard let canonical = item.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: item.event.name) else { continue }
            let isHawkish = (item.currencyStance == .hawkish)

            switch canonical {
            case .cpi, .coreCpi, .pce, .corePce, .ppi:
                if isHawkish { inflationHot = true } else { inflationCool = true }
            case .averageHourlyEarnings:
                if isHawkish { wagesHot = true } else { wagesCool = true }
            case .centralBankRate:
                if isHawkish { ratesHawkish = true } else { ratesDovish = true }
            case .gdp, .retailSales, .ismPmi, .nfp, .unemploymentRate, .initialJoblessClaims:
                if isHawkish { growthHot = true } else { growthWeak = true }
            }
        }

        var tags: [MacroRegimeTag] = []
        func appendUnique(_ tag: MacroRegimeTag) {
            if !tags.contains(tag) { tags.append(tag) }
        }

        if (inflationHot || wagesHot) && growthWeak {
            appendUnique(.stagflationShock)
        }
        if growthHot && wagesCool {
            appendUnique(.hotGrowthCoolingWages)
        }
        if inflationCool && !growthWeak {
            appendUnique(.goldilocksDisinflation)
        }
        if growthHot && inflationHot {
            appendUnique(.reflationBoom)
        }
        if ratesDovish || (inflationCool && growthWeak) {
            appendUnique(.dovishPivotSignal)
        }
        if tags.isEmpty {
            if inflationHot || ratesHawkish || wagesHot {
                appendUnique(.hawkishInflationShock)
            } else if growthHot {
                appendUnique(.reflationBoom)
            } else if growthWeak {
                appendUnique(.growthSlowdown)
            } else if wagesCool {
                appendUnique(.goldilocksDisinflation)
            }
        }
        if netStance == .mixedWhipsaw {
            appendUnique(.mixedWhipsaw)
        }
        return tags
    }

    /// Aggregates simultaneous releases (within ±120s for the same currency, e.g., NFP + Unemployment + Wages)
    /// into a single weighted Net Macro Impulse, flagging `.mixedWhipsaw` when major prints disagree.
    public static func buildClusters(
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        whipsawWindowMinutes: Int = 5,
        ttlOverrideSeconds: TimeInterval? = nil
    ) -> [MacroClusterImpulse] {
        let evaluated = events.compactMap {
            evaluateSurprise(
                event: $0,
                nowEpochSeconds: nowEpochSeconds,
                whipsawWindowMinutes: whipsawWindowMinutes,
                ttlOverrideSeconds: ttlOverrideSeconds
            )
        }.sorted { $0.event.scheduledEpochSeconds < $1.event.scheduledEpochSeconds }

        var groups: [[MacroSurpriseResult]] = []
        for res in evaluated {
            let resCcy = res.event.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            if let idx = groups.firstIndex(where: { group in
                guard let first = group.first else { return false }
                let firstCcy = first.event.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
                return firstCcy == resCcy &&
                       abs(first.event.scheduledEpochSeconds - res.event.scheduledEpochSeconds) <= 120.0
            }) {
                groups[idx].append(res)
            } else {
                groups.append([res])
            }
        }

        return groups.compactMap { group -> MacroClusterImpulse? in
            guard let first = group.first else { return nil }
            let currency = first.event.currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let ts = first.event.scheduledEpochSeconds

            var hawkishScore = 0.0
            var dovishScore = 0.0
            var inflationWeight = 0.0
            var growthWeight = 0.0

            for item in group {
                let canonical = item.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: item.event.name)
                let baseW = MacroPolarityTable.clusterWeight(for: canonical)
                let zScale = item.surpriseZScore.map { min(1.5, max(0.75, abs($0))) } ?? 1.0
                let w = baseW * zScale
                switch item.currencyStance {
                case .hawkish: hawkishScore += w
                case .dovish: dovishScore += w
                case .neutral, .mixedWhipsaw: break
                }
                if let canonical {
                    let chWeight = baseW * (item.currencyStance == .neutral ? 0.25 : 1.0)
                    switch MacroPolarityTable.transmissionChannel(for: canonical) {
                    case .inflationAndRates: inflationWeight += chWeight
                    case .realGrowth: growthWeight += chWeight
                    }
                }
            }

            let netStance: MacroStance
            if hawkishScore > 0 && dovishScore > 0 && min(hawkishScore, dovishScore) / max(hawkishScore, dovishScore) >= 0.55 {
                netStance = .mixedWhipsaw
            } else if hawkishScore > dovishScore {
                netStance = .hawkish
            } else if dovishScore > hawkishScore {
                netStance = .dovish
            } else {
                netStance = .neutral
            }

            let dominantChannel: MacroTransmissionChannel = (growthWeight > inflationWeight) ? .realGrowth : .inflationAndRates
            let impacts = MacroPolarityTable.directionalImpacts(currency: currency, stance: netStance, channel: dominantChannel)
            let anyWhipsawWindow = group.contains(where: \.isInPostNewsWhipsawWindow) || netStance == .mixedWhipsaw

            let strip: String
            if netStance == .mixedWhipsaw {
                strip = "Mixed \(currency) Prints (\(group.map(\.event.name).prefix(2).joined(separator: " + "))) -> High Whipsaw Caution"
            } else {
                let arrowParts = impacts.prefix(3).map { imp -> String in
                    let arrow = imp.direction == .long ? "↑" : (imp.direction == .short ? "↓" : "→")
                    return "\(imp.assetLabel) \(arrow)"
                }
                let leadName = group.max(by: {
                    let lhs = $0.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: $0.event.name)
                    let rhs = $1.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: $1.event.name)
                    return MacroPolarityTable.clusterWeight(for: lhs) < MacroPolarityTable.clusterWeight(for: rhs)
                })?.event.name ?? first.event.name
                let adj = netStance == .hawkish ? "Hawkish" : (netStance == .dovish ? "Dovish" : "In-Line")
                strip = "\(adj) \(leadName) -> \(arrowParts.joined(separator: " · "))"
            }

            let regimeTags = classifyRegimeTags(results: group, netStance: netStance)
            let maxRevisionZ = group.compactMap(\.revisionZScore).max(by: { abs($0) < abs($1) })

            return MacroClusterImpulse(
                currency: currency,
                clusterEpochSeconds: ts,
                results: group,
                netStance: netStance,
                impacts: impacts,
                headlineStrip: strip,
                isWhipsawCautionActive: anyWhipsawWindow,
                regimeTags: regimeTags,
                maxRevisionZScore: maxRevisionZ
            )
        }
    }

    /// Evaluates Stage-1 Pre-News Countdown Shield for an asset.
    /// Strictly ignores events where `timeMode != .exact` (never shows countdown for placeholder clocks).
    public static func preNewsShield(
        for asset: AssetDescriptor,
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        blackoutMinutesBefore: Int = 15,
        bannerHorizonMinutes: Int = 60,
        minimumImportance: MacroImportance = .high
    ) -> PreNewsShieldStatus? {
        let exposed = Set(asset.exposedMacroCurrencies.map { $0.uppercased() })
        let upcoming = events
            .filter { ev in
                ev.isExactClock &&
                !ev.isPublished &&
                ev.importance >= minimumImportance &&
                exposed.contains(ev.currency.uppercased()) &&
                ev.scheduledEpochSeconds > nowEpochSeconds &&
                ev.scheduledEpochSeconds - nowEpochSeconds <= Double(bannerHorizonMinutes * 60)
            }
            .sorted { $0.scheduledEpochSeconds < $1.scheduledEpochSeconds }

        guard let next = upcoming.first else { return nil }
        let minutes = max(1, Int(ceil((next.scheduledEpochSeconds - nowEpochSeconds) / 60.0)))
        let blackout = minutes <= blackoutMinutesBefore
        let badge = "\(next.countryCode) \(next.name) in \(minutes)m · Expect Whipsaws"

        return PreNewsShieldStatus(
            event: next,
            minutesUntilRelease: minutes,
            isBlackoutActive: blackout,
            badgeText: badge
        )
    }

    /// Evaluates the strict time-based post-news whipsaw window (`[0, whipsawMinutesAfter * 60]`)
    /// for exact-clock releases affecting exposed currencies.
    /// Fires even before `actual` publishes, when `forecast == nil` (e.g. speeches/statements),
    /// or when `supportsActualRelease == false` (Forex Factory fallback), closing the `t = 0..5m` blackout hole.
    public static func postNewsWhipsaw(
        for exposedCurrencies: Set<String>,
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        whipsawMinutesAfter: Int = 5,
        minimumImportance: MacroImportance = .high
    ) -> PostNewsWhipsawStatus? {
        guard whipsawMinutesAfter > 0, !exposedCurrencies.isEmpty, nowEpochSeconds.isFinite else {
            return nil
        }
        let upperExposed = Set(exposedCurrencies.map { $0.uppercased() })
        let windowSeconds = Double(whipsawMinutesAfter * 60)
        let activeEvents = events
            .filter { ev in
                ev.isExactClock &&
                ev.importance >= minimumImportance &&
                upperExposed.contains(ev.currency.uppercased()) &&
                ev.scheduledEpochSeconds.isFinite &&
                nowEpochSeconds >= ev.scheduledEpochSeconds &&
                (nowEpochSeconds - ev.scheduledEpochSeconds) <= windowSeconds
            }
            .sorted { lhs, rhs in
                if lhs.importance != rhs.importance {
                    return lhs.importance > rhs.importance
                }
                return lhs.scheduledEpochSeconds > rhs.scheduledEpochSeconds
            }

        guard let active = activeEvents.first else { return nil }
        let elapsed = max(0.0, nowEpochSeconds - active.scheduledEpochSeconds)
        let remaining = max(0.0, windowSeconds - elapsed)
        let remMinutes = max(1, Int(ceil(remaining / 60.0)))
        let badge = "\(active.countryCode) \(active.name) released · Post-news whipsaw (\(remMinutes)m left)"

        return PostNewsWhipsawStatus(
            event: active,
            elapsedSeconds: elapsed,
            remainingSeconds: remaining,
            badgeText: badge
        )
    }

    public static func postNewsWhipsaw(
        for asset: AssetDescriptor,
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        whipsawMinutesAfter: Int = 5,
        minimumImportance: MacroImportance = .high
    ) -> PostNewsWhipsawStatus? {
        postNewsWhipsaw(
            for: asset.exposedMacroCurrencies,
            events: events,
            nowEpochSeconds: nowEpochSeconds,
            whipsawMinutesAfter: whipsawMinutesAfter,
            minimumImportance: minimumImportance
        )
    }

    /// Computes exact pre-news notification queue items strictly respecting iOS's 64-notification limit
    /// (enforcing a hard 40-slot budget for pre-news countdowns, `timeMode == .exact` only).
    /// Prioritizes by `(importance desc, scheduledTime asc, leadMinutes asc)` when filling the 40-slot cap so
    /// Medium events never starve High-impact CPI/FOMC and critical `5m` alerts are never dropped before `60m` alerts,
    /// then returns the selected slots ordered by `(importance desc, fireEpochSeconds asc)`.
    public static func planPreNewsNotificationSlots(
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        leadTimesMinutes: [Int],
        minimumImportance: MacroImportance = .high,
        maxSlots: Int = 40
    ) -> [(identifier: String, event: EconomicEvent, leadMinutes: Int, fireEpochSeconds: TimeInterval)] {
        // Ascending lead times (e.g. [5, 15, 60]) ensure shorter critical countdowns survive cap truncation
        let validLeads = Array(Set(leadTimesMinutes.filter { $0 > 0 })).sorted(by: <)
        guard !validLeads.isEmpty, maxSlots > 0, nowEpochSeconds.isFinite else { return [] }

        let horizon = nowEpochSeconds + 7 * 86_400
        let eligible = events
            .filter { ev in
                ev.isExactClock &&
                !ev.isPublished &&
                ev.importance >= minimumImportance &&
                ev.scheduledEpochSeconds.isFinite &&
                ev.scheduledEpochSeconds > nowEpochSeconds &&
                ev.scheduledEpochSeconds <= horizon
            }
            .sorted { lhs, rhs in
                if lhs.importance != rhs.importance {
                    return lhs.importance > rhs.importance
                }
                if abs(lhs.scheduledEpochSeconds - rhs.scheduledEpochSeconds) > 1e-6 {
                    return lhs.scheduledEpochSeconds < rhs.scheduledEpochSeconds
                }
                return lhs.semanticKey < rhs.semanticKey
            }

        var selected: [(identifier: String, event: EconomicEvent, leadMinutes: Int, fireEpochSeconds: TimeInterval)] = []
        selected.reserveCapacity(min(maxSlots, eligible.count * validLeads.count))

        for ev in eligible {
            for lead in validLeads {
                let fireAt = ev.scheduledEpochSeconds - Double(lead * 60)
                guard fireAt > nowEpochSeconds + 5.0 else { continue }
                if selected.count >= maxSlots { break }
                let cleanKey = ev.semanticKey.replacingOccurrences(of: " ", with: "_")
                selected.append((
                    identifier: "confluence.prenews.\(cleanKey).\(lead)m",
                    event: ev,
                    leadMinutes: lead,
                    fireEpochSeconds: fireAt
                ))
            }
            if selected.count >= maxSlots { break }
        }

        return selected.sorted { lhs, rhs in
            if lhs.event.importance != rhs.event.importance {
                return lhs.event.importance > rhs.event.importance
            }
            if abs(lhs.fireEpochSeconds - rhs.fireEpochSeconds) > 1e-6 {
                return lhs.fireEpochSeconds < rhs.fireEpochSeconds
            }
            if lhs.leadMinutes != rhs.leadMinutes {
                return lhs.leadMinutes < rhs.leadMinutes
            }
            return lhs.identifier < rhs.identifier
        }
    }
}
