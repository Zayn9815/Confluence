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

    /// Evaluates Stage-2 Actual-vs-Forecast surprise for a single published event.
    /// Strictly returns `nil` when `actual == nil` or `forecast == nil` (NEVER coerces nil to 0)
    /// or when the release has exceeded its strict TTL (4h default, 2h for CPI/NFP/FOMC).
    public static func evaluateSurprise(
        event: EconomicEvent,
        nowEpochSeconds: TimeInterval,
        whipsawWindowMinutes: Int = 5
    ) -> MacroSurpriseResult? {
        guard event.supportsActualRelease,
              event.scheduledEpochSeconds <= nowEpochSeconds,
              let actual = event.actual, actual.isFinite,
              let forecast = event.forecast, forecast.isFinite
        else {
            return nil
        }

        let canonical = event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: event.name)
        let elapsedSeconds = nowEpochSeconds - event.scheduledEpochSeconds
        let ttlSeconds = catalystTTLSeconds(for: canonical)
        guard elapsedSeconds >= 0 && elapsedSeconds <= ttlSeconds else {
            return nil
        }

        let delta = actual - forecast
        let denom = max(abs(forecast), 0.1)
        let surprisePct = (delta / denom) * 100.0

        let higherIsHawkish = canonical.map { MacroPolarityTable.isHigherHawkish(for: $0) } ?? true

        // Category-aware materiality check: a 25 bps rate hike or 0.1pp unemployment jump is high-impact even when raw % of forecast is small
        let isMaterialSurprise: Bool = {
            if abs(delta) < 1e-6 { return false }
            switch canonical {
            case .centralBankRate:
                return abs(delta) >= 0.10 || abs(surprisePct) >= 1.5
            case .unemploymentRate:
                return abs(delta) >= 0.09 || abs(surprisePct) >= 1.5
            case .cpi, .coreCpi, .ppi, .pce, .corePce:
                return abs(delta) >= 0.05 || abs(surprisePct) >= 1.5
            default:
                return abs(surprisePct) >= 1.5
            }
        }()

        let stance: MacroStance
        if !isMaterialSurprise {
            stance = .neutral
        } else if (delta > 0 && higherIsHawkish) || (delta < 0 && !higherIsHawkish) {
            stance = .hawkish
        } else {
            stance = .dovish
        }

        let impacts = MacroPolarityTable.directionalImpacts(currency: event.currency, stance: stance)
        let inWhipsaw = elapsedSeconds >= 0 && elapsedSeconds <= Double(whipsawWindowMinutes * 60)

        let arrowParts = impacts.prefix(4).map { impact -> String in
            let arrow = impact.direction == .long ? "↑" : (impact.direction == .short ? "↓" : "→")
            return "\(impact.assetLabel) \(arrow)"
        }
        let stanceTag: String
        switch stance {
        case .hawkish: stanceTag = "Hawkish \(event.currency)"
        case .dovish: stanceTag = "Dovish \(event.currency)"
        case .neutral: stanceTag = "In-Line \(event.currency)"
        case .mixedWhipsaw: stanceTag = "Mixed \(event.currency)"
        }
        let summary = "\(event.name) (\(stanceTag)) -> \(arrowParts.joined(separator: " · "))"

        return MacroSurpriseResult(
            event: event,
            surpriseDelta: delta,
            surprisePercent: surprisePct,
            currencyStance: stance,
            impacts: impacts,
            summaryLine: summary,
            isInPostNewsWhipsawWindow: inWhipsaw
        )
    }

    /// Aggregates simultaneous releases (within ±120s for the same currency, e.g., NFP + Unemployment + Wages)
    /// into a single weighted Net Macro Impulse, flagging `.mixedWhipsaw` when major prints disagree.
    public static func buildClusters(
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        whipsawWindowMinutes: Int = 5
    ) -> [MacroClusterImpulse] {
        let evaluated = events.compactMap {
            evaluateSurprise(event: $0, nowEpochSeconds: nowEpochSeconds, whipsawWindowMinutes: whipsawWindowMinutes)
        }.sorted { $0.event.scheduledEpochSeconds < $1.event.scheduledEpochSeconds }

        var groups: [[MacroSurpriseResult]] = []
        for res in evaluated {
            if let idx = groups.firstIndex(where: { group in
                guard let first = group.first else { return false }
                return first.event.currency == res.event.currency &&
                       abs(first.event.scheduledEpochSeconds - res.event.scheduledEpochSeconds) <= 120.0
            }) {
                groups[idx].append(res)
            } else {
                groups.append([res])
            }
        }

        return groups.compactMap { group -> MacroClusterImpulse? in
            guard let first = group.first else { return nil }
            let currency = first.event.currency
            let ts = first.event.scheduledEpochSeconds

            var hawkishScore = 0.0
            var dovishScore = 0.0
            for item in group {
                let w = MacroPolarityTable.clusterWeight(
                    for: item.event.canonicalIndicator ?? MacroPolarityTable.canonicalIndicator(for: item.event.name)
                )
                switch item.currencyStance {
                case .hawkish: hawkishScore += w
                case .dovish: dovishScore += w
                case .neutral, .mixedWhipsaw: break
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

            let impacts = MacroPolarityTable.directionalImpacts(currency: currency, stance: netStance)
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

            return MacroClusterImpulse(
                currency: currency,
                clusterEpochSeconds: ts,
                results: group,
                netStance: netStance,
                impacts: impacts,
                headlineStrip: strip,
                isWhipsawCautionActive: anyWhipsawWindow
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
        let exposed = asset.exposedMacroCurrencies
        let upcoming = events
            .filter { ev in
                ev.isExactClock &&
                !ev.isPublished &&
                ev.importance >= minimumImportance &&
                exposed.contains(ev.currency) &&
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
        let windowSeconds = Double(whipsawMinutesAfter * 60)
        let activeEvents = events
            .filter { ev in
                ev.isExactClock &&
                ev.importance >= minimumImportance &&
                exposedCurrencies.contains(ev.currency) &&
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
    public static func planPreNewsNotificationSlots(
        events: [EconomicEvent],
        nowEpochSeconds: TimeInterval,
        leadTimesMinutes: [Int],
        minimumImportance: MacroImportance = .high,
        maxSlots: Int = 40
    ) -> [(identifier: String, event: EconomicEvent, leadMinutes: Int, fireEpochSeconds: TimeInterval)] {
        let validLeads = Array(Set(leadTimesMinutes.filter { $0 > 0 })).sorted(by: >)
        guard !validLeads.isEmpty, maxSlots > 0 else { return [] }

        let horizon = nowEpochSeconds + 7 * 86_400
        let eligible = events
            .filter { ev in
                ev.isExactClock &&
                !ev.isPublished &&
                ev.importance >= minimumImportance &&
                ev.scheduledEpochSeconds > nowEpochSeconds &&
                ev.scheduledEpochSeconds <= horizon
            }
            .sorted { $0.scheduledEpochSeconds < $1.scheduledEpochSeconds }

        var slots: [(identifier: String, event: EconomicEvent, leadMinutes: Int, fireEpochSeconds: TimeInterval)] = []

        for ev in eligible {
            for lead in validLeads {
                let fireAt = ev.scheduledEpochSeconds - Double(lead * 60)
                guard fireAt > nowEpochSeconds + 5.0 else { continue }
                if slots.count >= maxSlots { break }
                let cleanKey = ev.semanticKey.replacingOccurrences(of: " ", with: "_")
                slots.append((
                    identifier: "confluence.prenews.\(cleanKey).\(lead)m",
                    event: ev,
                    leadMinutes: lead,
                    fireEpochSeconds: fireAt
                ))
            }
            if slots.count >= maxSlots { break }
        }
        return slots
    }
}
