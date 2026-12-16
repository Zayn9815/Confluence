import Foundation

public enum WinRateOriginGroup: String, Codable, Sendable, CaseIterable, Identifiable {
    case strongSignals = "strong_signals"
    case weakAndFiltered = "weak_and_filtered"
    case trapAlerts = "trap_alerts"

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .strongSignals: return "Strong Signals"
        case .weakAndFiltered: return "Weak & Filtered"
        case .trapAlerts: return "Trap Alerts"
        }
    }
}

public struct TrapOutcomeSummaryItem: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let outcome: TrapRespectOutcome
    public let confidencePercent: Double

    public init(id: String, outcome: TrapRespectOutcome, confidencePercent: Double = 60.0) {
        self.id = id
        self.outcome = outcome
        self.confidencePercent = confidencePercent
    }
}

public struct OriginWinRateStat: Codable, Sendable, Equatable, Identifiable {
    public var id: String { group.rawValue }
    public let group: WinRateOriginGroup
    public let title: String
    public let wins: Int
    public let losses: Int
    public let totalResolved: Int
    public let winRate: Double
    public let winRateCI: WilsonInterval?
    public let positiveCountLabel: String
    public let negativeCountLabel: String

    public init(
        group: WinRateOriginGroup,
        title: String,
        wins: Int,
        losses: Int,
        totalResolved: Int,
        winRate: Double,
        winRateCI: WilsonInterval?,
        positiveCountLabel: String,
        negativeCountLabel: String
    ) {
        self.group = group
        self.title = title
        self.wins = wins
        self.losses = losses
        self.totalResolved = totalResolved
        self.winRate = winRate
        self.winRateCI = winRateCI
        self.positiveCountLabel = positiveCountLabel
        self.negativeCountLabel = negativeCountLabel
    }

    public var countsSummaryText: String {
        if totalResolved == 0 {
            return "No trades yet"
        }
        return "\(wins) \(positiveCountLabel) · \(losses) \(negativeCountLabel) (n=\(totalResolved))"
    }
}

public struct JournalSectionStat: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { section.rawValue }
    public let section: JournalSection
    public let title: String
    public let wins: Int
    public let losses: Int
    /// Strictly `.live` unresolved trades (excludes `.winTrackingTP2`, which is already counted in `wins`
    /// and tracked separately in `trackingTP2Count` so `wins + losses + liveCount + pendingCount + expiredCount` never double-counts).
    public let liveCount: Int
    public let pendingCount: Int
    public let expiredCount: Int
    public let totalResolved: Int
    public let winRate: Double
    public let winRateCI: WilsonInterval?
    public let averageR: Double
    /// Sub-count of `wins` currently in `.winTrackingTP2` running toward TP2.
    public let trackingTP2Count: Int

    public init(
        section: JournalSection,
        title: String,
        wins: Int,
        losses: Int,
        liveCount: Int,
        pendingCount: Int,
        expiredCount: Int = 0,
        totalResolved: Int,
        winRate: Double,
        winRateCI: WilsonInterval?,
        averageR: Double,
        trackingTP2Count: Int = 0
    ) {
        self.section = section
        self.title = title
        self.wins = wins
        self.losses = losses
        self.liveCount = liveCount
        self.pendingCount = pendingCount
        self.expiredCount = expiredCount
        self.totalResolved = totalResolved
        self.winRate = winRate
        self.winRateCI = winRateCI
        self.averageR = averageR
        self.trackingTP2Count = trackingTP2Count
    }

    enum CodingKeys: String, CodingKey {
        case section, title, wins, losses, liveCount, pendingCount, expiredCount
        case totalResolved, winRate, winRateCI, averageR, trackingTP2Count
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        section = try c.decode(JournalSection.self, forKey: .section)
        title = try c.decode(String.self, forKey: .title)
        wins = try c.decode(Int.self, forKey: .wins)
        losses = try c.decode(Int.self, forKey: .losses)
        liveCount = try c.decode(Int.self, forKey: .liveCount)
        pendingCount = try c.decode(Int.self, forKey: .pendingCount)
        expiredCount = (try? c.decodeIfPresent(Int.self, forKey: .expiredCount)) ?? 0
        totalResolved = try c.decode(Int.self, forKey: .totalResolved)
        winRate = try c.decode(Double.self, forKey: .winRate)
        winRateCI = try c.decodeIfPresent(WilsonInterval.self, forKey: .winRateCI)
        averageR = try c.decode(Double.self, forKey: .averageR)
        trackingTP2Count = (try? c.decodeIfPresent(Int.self, forKey: .trackingTP2Count)) ?? 0
    }
}

public struct StrengthBucketStat: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let label: String
    public let lowerBound: Double
    public let upperBound: Double?
    public let wins: Int
    public let losses: Int
    public let totalResolved: Int
    public let winRate: Double
    public let winRateCI: WilsonInterval?

    public init(
        id: String,
        label: String,
        lowerBound: Double,
        upperBound: Double?,
        wins: Int,
        losses: Int,
        totalResolved: Int,
        winRate: Double,
        winRateCI: WilsonInterval?
    ) {
        self.id = id
        self.label = label
        self.lowerBound = lowerBound
        self.upperBound = upperBound
        self.wins = wins
        self.losses = losses
        self.totalResolved = totalResolved
        self.winRate = winRate
        self.winRateCI = winRateCI
    }

    public var summaryText: String {
        if totalResolved == 0 {
            return "No trades yet"
        }
        let pct = Int((winRate * 100.0).rounded())
        if let ci = winRateCI {
            return "\(pct)% \(ci.formattedSummary)"
        }
        return "\(pct)% (n=\(totalResolved))"
    }
}

/// Breaks down win rates honestly across the 3 exact signal sections
/// (Strong Signals / Weak & Filtered / Trap Alerts) and raw score strength buckets,
/// with exact Wilson 95% CI, sample size `n`, and Crypto Order Flow edge comparison.
public enum WinRateBreakdown {
    private struct BucketDef: Sendable {
        let id: String
        let label: String
        let lower: Double
        let upper: Double?
    }

    private static let strengthBuckets: [BucketDef] = [
        BucketDef(id: "50_59", label: "50–59", lower: 50.0, upper: 60.0),
        BucketDef(id: "60_69", label: "60–69", lower: 60.0, upper: 70.0),
        BucketDef(id: "70_79", label: "70–79", lower: 70.0, upper: 80.0),
        BucketDef(id: "80_plus", label: "80+", lower: 80.0, upper: nil)
    ]

    /// 3-bucket breakdown over historical `SignalOutcomeRecord` rows aligned 1:1 with `JournalSection`:
    /// Strong Signals, Weak & Filtered, and Trap Alerts.
    public static func byOrigin(
        records: [SignalOutcomeRecord],
        trapOutcomes: [TrapOutcomeSummaryItem] = [],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> [OriginWinRateStat] {
        let eligibleByLegacy = records.filter { rec in
            if filter.excludeLegacyImmediateFill && rec.effectiveIsLegacyImmediateFill {
                return false
            }
            let confPct = rec.predictedProbability * 100.0
            if filter.minimumConfidencePercent > 0 && confPct + 1e-6 < filter.minimumConfidencePercent {
                return false
            }
            if filter.minimumRiskReward > 0 {
                guard let rr = rec.riskRewardRatio, rr + 1e-6 >= filter.minimumRiskReward else {
                    return false
                }
            }
            return true
        }

        // 1. Strong Signals
        let strongResolved = eligibleByLegacy.filter {
            $0.category == .strongSignal &&
            filter.isCountedInWinRateDenominator($0.status)
        }
        let strongWins = strongResolved.filter { filter.isCountedWin($0.status) }.count
        let strongLosses = strongResolved.count - strongWins
        let strongStat = OriginWinRateStat(
            group: .strongSignals,
            title: WinRateOriginGroup.strongSignals.title,
            wins: strongWins,
            losses: strongLosses,
            totalResolved: strongResolved.count,
            winRate: strongResolved.isEmpty ? 0.0 : Double(strongWins) / Double(strongResolved.count),
            winRateCI: WilsonInterval.compute(wins: strongWins, total: strongResolved.count),
            positiveCountLabel: "Wins",
            negativeCountLabel: "Losses"
        )

        // 2. Weak & Filtered
        let weakResolved = eligibleByLegacy.filter {
            $0.category == .weakSignal &&
            filter.isCountedInWinRateDenominator($0.status)
        }
        let weakWins = weakResolved.filter { filter.isCountedWin($0.status) }.count
        let weakLosses = weakResolved.count - weakWins
        let weakStat = OriginWinRateStat(
            group: .weakAndFiltered,
            title: WinRateOriginGroup.weakAndFiltered.title,
            wins: weakWins,
            losses: weakLosses,
            totalResolved: weakResolved.count,
            winRate: weakResolved.isEmpty ? 0.0 : Double(weakWins) / Double(weakResolved.count),
            winRateCI: WilsonInterval.compute(wins: weakWins, total: weakResolved.count),
            positiveCountLabel: "Wins",
            negativeCountLabel: "Losses"
        )

        // 3. Trap Alerts (trap outcome records + unique level-less TrapEvaluationHelper outcomes)
        let allTrapRecords = eligibleByLegacy.filter { $0.category == .trapAlert }
        let trapResolved = allTrapRecords.filter { filter.isCountedInWinRateDenominator($0.status) }

        var existingTrapKeys = Set<String>()
        for rec in allTrapRecords {
            existingTrapKeys.insert(rec.signalId)
            if let ck = rec.canonicalKey, !ck.isEmpty {
                existingTrapKeys.insert(ck)
            }
            if let computedCK = CanonicalSignalKey.make(for: rec), !computedCK.isEmpty {
                existingTrapKeys.insert(computedCK)
            }
            if let tk = rec.trapKey, !tk.isEmpty {
                existingTrapKeys.insert(tk)
            } else if let tf = rec.timeframe,
                      let barClose = rec.entryBarCloseEpochSeconds,
                      barClose.isFinite,
                      abs(barClose) < 1e15,
                      rec.direction == .long || rec.direction == .short {
                // Pre-Sprint-1 legacy `.trapAlert` records lacking `trapKey` synthesize the canonical
                // trap key so they never double-count against `trapOutcomes`.
                let trapDir: TrapDirection = (rec.direction == .short) ? .bullTrap : .bearTrap
                existingTrapKeys.insert("\(rec.symbol)|\(tf.rawValue)|\(trapDir.rawValue)|\(Int(barClose))")
            }
        }

        let levelTrapWins = trapResolved.filter { filter.isCountedWin($0.status) }.count
        let levelTrapLosses = trapResolved.count - levelTrapWins

        // Deduplicate trapOutcomes by id (keeping latest resolved status) before excluding already-tracked traps
        var latestTrapById: [String: TrapOutcomeSummaryItem] = [:]
        for item in trapOutcomes where item.outcome == .respected || item.outcome == .invalidated {
            if filter.minimumConfidencePercent > 0 && item.confidencePercent + 1e-6 < filter.minimumConfidencePercent {
                continue
            }
            latestTrapById[item.id] = item
        }
        let additionalTraps = latestTrapById.values.filter { !existingTrapKeys.contains($0.id) }
        let trapWorked = additionalTraps.filter { $0.outcome == .respected }.count
        let trapFailed = additionalTraps.filter { $0.outcome == .invalidated }.count

        let totalTrapWins = levelTrapWins + trapWorked
        let totalTrapLosses = levelTrapLosses + trapFailed
        let totalTrapResolved = totalTrapWins + totalTrapLosses
        let trapsStat = OriginWinRateStat(
            group: .trapAlerts,
            title: WinRateOriginGroup.trapAlerts.title,
            wins: totalTrapWins,
            losses: totalTrapLosses,
            totalResolved: totalTrapResolved,
            winRate: totalTrapResolved == 0 ? 0.0 : Double(totalTrapWins) / Double(totalTrapResolved),
            winRateCI: WilsonInterval.compute(wins: totalTrapWins, total: totalTrapResolved),
            positiveCountLabel: "Wins",
            negativeCountLabel: "Losses"
        )

        return [strongStat, weakStat, trapsStat]
    }

    /// 3-bucket breakdown directly over automatic `TrackedJournalTrade` entries.
    /// Counts `.winTrackingTP2`, `.winTP1`, `.winTP2` as WIN; `.loss` as LOSS;
    /// strictly excludes `.pending`, `.live`, and `.expired` from the Win Rate denominator.
    public static func byJournalSection(
        entries: [TrackedJournalTrade]
    ) -> [JournalSectionStat] {
        let validEntries = entries.filter { !$0.isLookaheadQuarantined }
        return JournalSection.allCases.map { section in
            let sectionItems = validEntries.filter { $0.section == section }
            let winsList = sectionItems.filter { $0.status.isCountedWin }
            let lossList = sectionItems.filter { $0.status.isCountedLoss }
            let counted = winsList + lossList
            let liveCount = sectionItems.filter { $0.status == .live }.count
            let trackingTP2Count = sectionItems.filter { $0.status == .winTrackingTP2 }.count
            let pendingCount = sectionItems.filter { $0.status == .pending }.count
            let expiredCount = sectionItems.filter { $0.status == .expired }.count

            let totalResolved = counted.count
            let winRate = totalResolved == 0 ? 0.0 : Double(winsList.count) / Double(totalResolved)
            let avgR = totalResolved == 0
                ? 0.0
                : counted.reduce(0.0) { $0 + $1.effectiveRMultiple } / Double(totalResolved)

            return JournalSectionStat(
                section: section,
                title: section.displayName,
                wins: winsList.count,
                losses: lossList.count,
                liveCount: liveCount,
                pendingCount: pendingCount,
                expiredCount: expiredCount,
                totalResolved: totalResolved,
                winRate: winRate,
                winRateCI: WilsonInterval.compute(wins: winsList.count, total: totalResolved),
                averageR: avgR,
                trackingTP2Count: trackingTP2Count
            )
        }
    }

    public static func byStrengthBucket(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> [StrengthBucketStat] {
        let resolved = records.filter { rec in
            filter.matchesRecord(rec) && filter.isCountedInWinRateDenominator(rec.status)
        }

        let hasSub50 = resolved.contains { ($0.predictedProbability * 100.0) < 50.0 }
        let activeBuckets: [BucketDef] = hasSub50
            ? ([BucketDef(id: "under_50", label: "<50", lower: 0.0, upper: 50.0)] + strengthBuckets)
            : strengthBuckets

        return activeBuckets.map { bucket in
            let matching = resolved.filter { rec in
                let rawScore = rec.predictedProbability * 100.0
                let score = rawScore.isFinite ? max(0.0, rawScore) : 0.0
                if let upper = bucket.upper {
                    return score >= bucket.lower && score < upper
                } else {
                    return score >= bucket.lower
                }
            }
            let wins = matching.filter { filter.isCountedWin($0.status) }.count
            let losses = matching.count - wins
            let total = matching.count
            return StrengthBucketStat(
                id: bucket.id,
                label: bucket.label,
                lowerBound: bucket.lower,
                upperBound: bucket.upper,
                wins: wins,
                losses: losses,
                totalResolved: total,
                winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
                winRateCI: WilsonInterval.compute(wins: wins, total: total)
            )
        }
    }

    /// Overall vs active-profile performance comparison (pre-upgrade empty keys map to `"legacy_baseline"`).
    public static func byActiveProfile(
        records: [SignalOutcomeRecord],
        activeProfileKey: String,
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> ProfileWinRateComparison {
        let resolved = records.filter {
            filter.matchesRecord($0) && filter.isCountedInWinRateDenominator($0.status)
        }
        let targetKey = ActiveStrategyProfile.normalizedKey(activeProfileKey)
        let matching = resolved.filter { $0.effectiveStrategyProfileKey == targetKey }
        return ProfileWinRateComparison(
            activeProfileKey: targetKey,
            overall: computeSliceStat(label: "Overall", records: resolved, filter: filter),
            activeProfile: computeSliceStat(label: "Active Profile", records: matching, filter: filter)
        )
    }

    /// Exact Newcombe-Wilson (1998, Method 10) 95% confidence interval for the difference
    /// of two independent binomial proportions `p1 - p2`.
    public static func newcombeWilsonDifferenceCI(
        wins1: Int,
        total1: Int,
        wins2: Int,
        total2: Int,
        z: Double = 1.959963984540054
    ) -> (lower: Double, upper: Double)? {
        guard total1 > 0, total2 > 0,
              let ci1 = WilsonInterval.compute(wins: wins1, total: total1, z: z),
              let ci2 = WilsonInterval.compute(wins: wins2, total: total2, z: z)
        else { return nil }

        let p1 = Double(max(0, min(wins1, total1))) / Double(total1)
        let p2 = Double(max(0, min(wins2, total2))) / Double(total2)
        let diff = p1 - p2
        let d1Low = p1 - ci1.lower
        let d2High = ci2.upper - p2
        let d1High = ci1.upper - p1
        let d2Low = p2 - ci2.lower
        let deltaLow = sqrt(d1Low * d1Low + d2High * d2High)
        let deltaHigh = sqrt(d1High * d1High + d2Low * d2Low)
        return (
            lower: max(-1.0, diff - deltaLow),
            upper: min(1.0, diff + deltaHigh)
        )
    }

    /// Crypto-Only Order Flow Edge Delta comparing win rate and average R:R when Order Flow was
    /// Aligned vs. Neutral vs. Conflicting vs. Off (over `SignalOutcomeRecord`).
    public static func cryptoOrderFlowEdgeDelta(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> CryptoOrderFlowEdgeDelta {
        let cryptoResolved = records.filter {
            $0.marketClass == .crypto &&
            filter.matchesRecord($0) &&
            filter.isCountedInWinRateDenominator($0.status)
        }
        let aligned = cryptoResolved.filter { $0.orderFlowStatus == OrderFlowAlignment.aligned.rawValue }
        let neutral = cryptoResolved.filter { $0.orderFlowStatus == OrderFlowAlignment.neutral.rawValue }
        let conflicting = cryptoResolved.filter { $0.orderFlowStatus == OrderFlowAlignment.conflicting.rawValue }
        let off = cryptoResolved.filter {
            $0.orderFlowStatus == "off" || $0.orderFlowStatus == OrderFlowAlignment.unavailable.rawValue || $0.orderFlowStatus.isEmpty
        }

        let alignedStat = computeSliceStat(label: "Order Flow Aligned", records: aligned, filter: filter)
        let neutralStat = computeSliceStat(label: "Order Flow Neutral", records: neutral, filter: filter)
        let conflictingStat = computeSliceStat(label: "Order Flow Conflicting", records: conflicting, filter: filter)
        let offStat = computeSliceStat(label: "Order Flow Off", records: off, filter: filter)

        let wrDelta: Double? = (alignedStat.totalResolved > 0 && conflictingStat.totalResolved > 0)
            ? (alignedStat.winRate - conflictingStat.winRate)
            : nil
        let rDelta: Double? = (alignedStat.totalResolved > 0 && conflictingStat.totalResolved > 0)
            ? (alignedStat.averageR - conflictingStat.averageR)
            : nil
        let diffCI = newcombeWilsonDifferenceCI(
            wins1: alignedStat.wins,
            total1: alignedStat.totalResolved,
            wins2: conflictingStat.wins,
            total2: conflictingStat.totalResolved
        )

        return CryptoOrderFlowEdgeDelta(
            aligned: alignedStat,
            conflicting: conflictingStat,
            off: offStat,
            winRateDeltaAlignedVsConflicting: wrDelta,
            avgRDeltaAlignedVsConflicting: rDelta,
            neutral: neutralStat,
            differenceCI95Low: diffCI?.lower,
            differenceCI95High: diffCI?.upper
        )
    }

    /// Crypto-Only Order Flow Edge Delta directly over automatic `TrackedJournalTrade` entries.
    /// Defaults to `.strongSignals` and closed-candle resolutions (`includeLiveTicks == false`) so
    /// unclosed live ticks and weak/trap noise never contaminate Crypto Order Flow edge metrics.
    public static func cryptoOrderFlowEdgeDelta(
        entries: [TrackedJournalTrade],
        includeLiveTicks: Bool = false
    ) -> CryptoOrderFlowEdgeDelta {
        let cryptoCounted = entries.filter { entry in
            !entry.isLookaheadQuarantined &&
            entry.assetClass == .crypto &&
            entry.section == .strongSignals &&
            (includeLiveTicks || !entry.isLiveTickDrivenResolution) &&
            (entry.status.isCountedWin || entry.status.isCountedLoss)
        }
        let aligned = cryptoCounted.filter { $0.orderFlowStatus == OrderFlowAlignment.aligned.rawValue }
        let neutral = cryptoCounted.filter { $0.orderFlowStatus == OrderFlowAlignment.neutral.rawValue }
        let conflicting = cryptoCounted.filter { $0.orderFlowStatus == OrderFlowAlignment.conflicting.rawValue }
        let off = cryptoCounted.filter {
            $0.orderFlowStatus == "off" || $0.orderFlowStatus == OrderFlowAlignment.unavailable.rawValue || $0.orderFlowStatus.isEmpty
        }

        let alignedStat = computeJournalSliceStat(label: "Order Flow Aligned", entries: aligned)
        let neutralStat = computeJournalSliceStat(label: "Order Flow Neutral", entries: neutral)
        let conflictingStat = computeJournalSliceStat(label: "Order Flow Conflicting", entries: conflicting)
        let offStat = computeJournalSliceStat(label: "Order Flow Off", entries: off)

        let wrDelta: Double? = (alignedStat.totalResolved > 0 && conflictingStat.totalResolved > 0)
            ? (alignedStat.winRate - conflictingStat.winRate)
            : nil
        let rDelta: Double? = (alignedStat.totalResolved > 0 && conflictingStat.totalResolved > 0)
            ? (alignedStat.averageR - conflictingStat.averageR)
            : nil
        let diffCI = newcombeWilsonDifferenceCI(
            wins1: alignedStat.wins,
            total1: alignedStat.totalResolved,
            wins2: conflictingStat.wins,
            total2: conflictingStat.totalResolved
        )

        return CryptoOrderFlowEdgeDelta(
            aligned: alignedStat,
            conflicting: conflictingStat,
            off: offStat,
            winRateDeltaAlignedVsConflicting: wrDelta,
            avgRDeltaAlignedVsConflicting: rDelta,
            neutral: neutralStat,
            differenceCI95Low: diffCI?.lower,
            differenceCI95High: diffCI?.upper
        )
    }

    /// 2D `Regime × Killzone` expectancy & win-rate heatmap over historical `SignalOutcomeRecord` rows.
    public static func byRegimeAndKillzone(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> [RegimeKillzoneCellStat] {
        struct Key: Hashable {
            let regime: MarketRegime
            let killzone: KillzoneSession
        }

        let eligible = records.filter { rec in
            filter.matchesRecord(rec) && filter.isCountedInWinRateDenominator(rec.status)
        }
        var grouped: [Key: [SignalOutcomeRecord]] = [:]
        for rec in eligible {
            guard let regime = rec.regime, let kz = rec.killzone else { continue }
            grouped[Key(regime: regime, killzone: kz), default: []].append(rec)
        }

        return grouped.map { key, items in
            let wins = items.filter { filter.isCountedWin($0.status) }.count
            let total = items.count
            let losses = total - wins
            let avgR = total == 0 ? 0.0 : (items.reduce(0.0) { $0 + ($1.rMultiple.isFinite ? $1.rMultiple : 0.0) } / Double(total))
            return RegimeKillzoneCellStat(
                regime: key.regime,
                killzone: key.killzone,
                wins: wins,
                losses: losses,
                totalResolved: total,
                winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
                averageR: avgR,
                winRateCI: WilsonInterval.compute(wins: wins, total: total)
            )
        }.sorted { lhs, rhs in
            if lhs.regime.rawValue != rhs.regime.rawValue {
                return lhs.regime.rawValue < rhs.regime.rawValue
            }
            return lhs.killzone.rawValue < rhs.killzone.rawValue
        }
    }

    /// 2D `Regime × Killzone` expectancy & win-rate heatmap directly over automatic `TrackedJournalTrade` rows.
    /// Strictly excludes lookahead-quarantined trades and live-tick resolutions unless `includeLiveTicks == true`.
    public static func byRegimeAndKillzone(
        entries: [TrackedJournalTrade],
        section: JournalSection? = .strongSignals,
        includeLiveTicks: Bool = false
    ) -> [RegimeKillzoneCellStat] {
        struct Key: Hashable {
            let regime: MarketRegime
            let killzone: KillzoneSession
        }

        let eligible = entries.filter { entry in
            guard !entry.isLookaheadQuarantined else { return false }
            guard includeLiveTicks || !entry.isLiveTickDrivenResolution else { return false }
            if let reqSection = section, entry.section != reqSection { return false }
            return entry.status.isCountedWin || entry.status.isCountedLoss
        }

        var grouped: [Key: [TrackedJournalTrade]] = [:]
        for entry in eligible {
            guard let regime = entry.forensics?.regime, let kz = entry.forensics?.killzone else { continue }
            grouped[Key(regime: regime, killzone: kz), default: []].append(entry)
        }

        return grouped.map { key, items in
            let wins = items.filter { $0.status.isCountedWin }.count
            let total = items.count
            let losses = total - wins
            let avgR = total == 0 ? 0.0 : (items.reduce(0.0) { $0 + $1.effectiveRMultiple } / Double(total))
            return RegimeKillzoneCellStat(
                regime: key.regime,
                killzone: key.killzone,
                wins: wins,
                losses: losses,
                totalResolved: total,
                winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
                averageR: avgR,
                winRateCI: WilsonInterval.compute(wins: wins, total: total)
            )
        }.sorted { lhs, rhs in
            if lhs.regime.rawValue != rhs.regime.rawValue {
                return lhs.regime.rawValue < rhs.regime.rawValue
            }
            return lhs.killzone.rawValue < rhs.killzone.rawValue
        }
    }

    /// 2D `MarketClass × Timeframe` expectancy & win-rate breakdown over historical `SignalOutcomeRecord` rows.
    public static func byMarketAndTimeframe(
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig = .headlineFixed
    ) -> [MarketTimeframeCellStat] {
        struct Key: Hashable {
            let marketClass: MarketClass
            let timeframe: Timeframe
        }

        let eligible = records.filter { rec in
            filter.matchesRecord(rec) && filter.isCountedInWinRateDenominator(rec.status)
        }
        var grouped: [Key: [SignalOutcomeRecord]] = [:]
        for rec in eligible {
            guard let tf = rec.timeframe else { continue }
            grouped[Key(marketClass: rec.marketClass, timeframe: tf), default: []].append(rec)
        }

        return grouped.map { key, items in
            let wins = items.filter { filter.isCountedWin($0.status) }.count
            let total = items.count
            let losses = total - wins
            let avgR = total == 0 ? 0.0 : (items.reduce(0.0) { $0 + ($1.rMultiple.isFinite ? $1.rMultiple : 0.0) } / Double(total))
            return MarketTimeframeCellStat(
                marketClass: key.marketClass,
                timeframe: key.timeframe,
                wins: wins,
                losses: losses,
                totalResolved: total,
                winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
                averageR: avgR,
                winRateCI: WilsonInterval.compute(wins: wins, total: total)
            )
        }.sorted { lhs, rhs in
            if lhs.marketClass.rawValue != rhs.marketClass.rawValue {
                return lhs.marketClass.rawValue < rhs.marketClass.rawValue
            }
            return lhs.timeframe.minutes < rhs.timeframe.minutes
        }
    }

    private static func computeSliceStat(
        label: String,
        records: [SignalOutcomeRecord],
        filter: CalibrationFilterConfig
    ) -> WinRateSliceStat {
        let wins = records.filter { filter.isCountedWin($0.status) }.count
        let total = records.count
        let losses = total - wins
        let avgR = total == 0 ? 0.0 : (records.reduce(0.0) { $0 + $1.rMultiple } / Double(total))
        return WinRateSliceStat(
            label: label,
            wins: wins,
            losses: losses,
            totalResolved: total,
            winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
            averageR: avgR,
            winRateCI: WilsonInterval.compute(wins: wins, total: total)
        )
    }

    private static func computeJournalSliceStat(
        label: String,
        entries: [TrackedJournalTrade]
    ) -> WinRateSliceStat {
        let wins = entries.filter { $0.status.isCountedWin }.count
        let total = entries.count
        let losses = total - wins
        let avgR = total == 0 ? 0.0 : (entries.reduce(0.0) { $0 + $1.effectiveRMultiple } / Double(total))
        return WinRateSliceStat(
            label: label,
            wins: wins,
            losses: losses,
            totalResolved: total,
            winRate: total == 0 ? 0.0 : Double(wins) / Double(total),
            averageR: avgR,
            winRateCI: WilsonInterval.compute(wins: wins, total: total)
        )
    }
}

public struct WinRateSliceStat: Codable, Sendable, Equatable, Hashable {
    public let label: String
    public let wins: Int
    public let losses: Int
    public let totalResolved: Int
    public let winRate: Double
    public let averageR: Double
    public let winRateCI: WilsonInterval?

    public var isLowConfidence: Bool {
        totalResolved < 30
    }

    public static let empty = WinRateSliceStat(
        label: "Order Flow Neutral",
        wins: 0,
        losses: 0,
        totalResolved: 0,
        winRate: 0.0,
        averageR: 0.0,
        winRateCI: nil
    )

    public init(
        label: String,
        wins: Int,
        losses: Int,
        totalResolved: Int,
        winRate: Double,
        averageR: Double,
        winRateCI: WilsonInterval?
    ) {
        self.label = label
        self.wins = wins
        self.losses = losses
        self.totalResolved = totalResolved
        self.winRate = winRate
        self.averageR = averageR
        self.winRateCI = winRateCI
    }
}

public struct ProfileWinRateComparison: Codable, Sendable, Equatable, Hashable {
    public let activeProfileKey: String
    public let overall: WinRateSliceStat
    public let activeProfile: WinRateSliceStat

    public init(activeProfileKey: String, overall: WinRateSliceStat, activeProfile: WinRateSliceStat) {
        self.activeProfileKey = activeProfileKey
        self.overall = overall
        self.activeProfile = activeProfile
    }
}

public struct CryptoOrderFlowEdgeDelta: Codable, Sendable, Equatable, Hashable {
    public let aligned: WinRateSliceStat
    public let neutral: WinRateSliceStat
    public let conflicting: WinRateSliceStat
    public let off: WinRateSliceStat
    public let winRateDeltaAlignedVsConflicting: Double?
    public let avgRDeltaAlignedVsConflicting: Double?
    /// Newcombe-Wilson 95% confidence interval lower bound for `aligned.winRate - conflicting.winRate`.
    public let differenceCI95Low: Double?
    /// Newcombe-Wilson 95% confidence interval upper bound for `aligned.winRate - conflicting.winRate`.
    public let differenceCI95High: Double?

    public var totalSamples: Int {
        aligned.totalResolved + neutral.totalResolved + conflicting.totalResolved + off.totalResolved
    }

    /// Both legs of the Aligned vs. Conflicting edge comparison must reach `n >= 30`
    /// before clearing the low-confidence warning.
    public var isLowConfidence: Bool {
        aligned.totalResolved < 30 || conflicting.totalResolved < 30
    }

    public init(
        aligned: WinRateSliceStat,
        conflicting: WinRateSliceStat,
        off: WinRateSliceStat,
        winRateDeltaAlignedVsConflicting: Double?,
        avgRDeltaAlignedVsConflicting: Double?,
        neutral: WinRateSliceStat = .empty,
        differenceCI95Low: Double? = nil,
        differenceCI95High: Double? = nil
    ) {
        self.aligned = aligned
        self.neutral = neutral
        self.conflicting = conflicting
        self.off = off
        self.winRateDeltaAlignedVsConflicting = winRateDeltaAlignedVsConflicting
        self.avgRDeltaAlignedVsConflicting = avgRDeltaAlignedVsConflicting
        self.differenceCI95Low = differenceCI95Low
        self.differenceCI95High = differenceCI95High
    }

    enum CodingKeys: String, CodingKey {
        case aligned, neutral, conflicting, off
        case winRateDeltaAlignedVsConflicting, avgRDeltaAlignedVsConflicting
        case differenceCI95Low, differenceCI95High
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        aligned = try c.decode(WinRateSliceStat.self, forKey: .aligned)
        neutral = (try? c.decodeIfPresent(WinRateSliceStat.self, forKey: .neutral)) ?? .empty
        conflicting = try c.decode(WinRateSliceStat.self, forKey: .conflicting)
        off = try c.decode(WinRateSliceStat.self, forKey: .off)
        winRateDeltaAlignedVsConflicting = try c.decodeIfPresent(Double.self, forKey: .winRateDeltaAlignedVsConflicting)
        avgRDeltaAlignedVsConflicting = try c.decodeIfPresent(Double.self, forKey: .avgRDeltaAlignedVsConflicting)
        differenceCI95Low = try c.decodeIfPresent(Double.self, forKey: .differenceCI95Low)
        differenceCI95High = try c.decodeIfPresent(Double.self, forKey: .differenceCI95High)
    }
}

/// Single 2D heatmap cell for `MarketRegime × KillzoneSession` win rate & expectancy.
public struct RegimeKillzoneCellStat: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(regime.rawValue)|\(killzone.rawValue)" }
    public let regime: MarketRegime
    public let killzone: KillzoneSession
    public let wins: Int
    public let losses: Int
    public let totalResolved: Int
    public let winRate: Double
    public let averageR: Double
    public let winRateCI: WilsonInterval?

    public var isLowConfidence: Bool {
        totalResolved < 15
    }

    public init(
        regime: MarketRegime,
        killzone: KillzoneSession,
        wins: Int,
        losses: Int,
        totalResolved: Int,
        winRate: Double,
        averageR: Double,
        winRateCI: WilsonInterval?
    ) {
        self.regime = regime
        self.killzone = killzone
        self.wins = max(0, wins)
        self.losses = max(0, losses)
        self.totalResolved = max(0, totalResolved)
        self.winRate = winRate.isFinite ? min(1.0, max(0.0, winRate)) : 0.0
        self.averageR = averageR.isFinite ? averageR : 0.0
        self.winRateCI = winRateCI
    }
}

/// Single 2D matrix cell for `MarketClass × Timeframe` win rate & expectancy.
public struct MarketTimeframeCellStat: Codable, Sendable, Equatable, Hashable, Identifiable {
    public var id: String { "\(marketClass.rawValue)|\(timeframe.rawValue)" }
    public let marketClass: MarketClass
    public let timeframe: Timeframe
    public let wins: Int
    public let losses: Int
    public let totalResolved: Int
    public let winRate: Double
    public let averageR: Double
    public let winRateCI: WilsonInterval?

    public var isLowConfidence: Bool {
        totalResolved < 15
    }

    public init(
        marketClass: MarketClass,
        timeframe: Timeframe,
        wins: Int,
        losses: Int,
        totalResolved: Int,
        winRate: Double,
        averageR: Double,
        winRateCI: WilsonInterval?
    ) {
        self.marketClass = marketClass
        self.timeframe = timeframe
        self.wins = max(0, wins)
        self.losses = max(0, losses)
        self.totalResolved = max(0, totalResolved)
        self.winRate = winRate.isFinite ? min(1.0, max(0.0, winRate)) : 0.0
        self.averageR = averageR.isFinite ? averageR : 0.0
        self.winRateCI = winRateCI
    }
}
