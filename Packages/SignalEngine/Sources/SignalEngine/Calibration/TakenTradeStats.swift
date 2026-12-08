import Foundation

/// Personal performance & soft display-only streak advisory computed strictly from trades
/// the user explicitly marked with the 1-tap "I took this trade" toggle.
/// Never affects automatic Signal Journal tracking, Calibration Stats, or signal generation gates.
public struct TakenTradeStats: Codable, Sendable, Equatable {
    public let totalTaken: Int
    public let openTaken: Int
    public let resolvedTaken: Int
    public let wins: Int
    public let losses: Int
    public let winRate: Double
    public let wilsonCI: WilsonInterval?
    public let avgR: Double
    public let totalR: Double
    /// Peak-to-trough equity curve drawdown in R across chronological resolved taken trades (>= 0).
    public let maxDrawdownR: Double
    /// Current trailing losing streak strictly across resolved taken trades.
    public let consecutiveTakenLosses: Int
    /// Soft, display-only cooldown reminder (active at >= 2 consecutive losses on taken trades).
    /// Strictly informational — never suppresses signals or alters auto-tracking.
    public let softStreakAdvisory: String?

    public init(
        totalTaken: Int = 0,
        openTaken: Int = 0,
        resolvedTaken: Int = 0,
        wins: Int = 0,
        losses: Int = 0,
        winRate: Double = 0,
        wilsonCI: WilsonInterval? = nil,
        avgR: Double = 0,
        totalR: Double = 0,
        maxDrawdownR: Double = 0,
        consecutiveTakenLosses: Int = 0,
        softStreakAdvisory: String? = nil
    ) {
        self.totalTaken = totalTaken
        self.openTaken = openTaken
        self.resolvedTaken = resolvedTaken
        self.wins = wins
        self.losses = losses
        self.winRate = winRate
        self.wilsonCI = wilsonCI
        self.avgR = avgR
        self.totalR = totalR
        self.maxDrawdownR = maxDrawdownR
        self.consecutiveTakenLosses = consecutiveTakenLosses
        self.softStreakAdvisory = softStreakAdvisory
    }

    public static func isTaken(_ entry: TrackedJournalTrade, takenKeys: Set<String>) -> Bool {
        if takenKeys.contains(entry.id) { return true }
        if let fk = entry.forensics?.canonicalKey, !fk.isEmpty, takenKeys.contains(fk) {
            return true
        }
        let canonical = CanonicalSignalKey.make(
            symbol: entry.symbol,
            timeframe: entry.timeframe,
            section: entry.section,
            direction: entry.direction,
            barOpenEpochSeconds: entry.signalBarTimestamp
        )
        return takenKeys.contains(canonical)
    }

    public static func compute(
        entries: [TrackedJournalTrade],
        takenKeys: Set<String>
    ) -> TakenTradeStats {
        guard !takenKeys.isEmpty else { return TakenTradeStats() }
        let taken = entries.filter { isTaken($0, takenKeys: takenKeys) }
        guard !taken.isEmpty else { return TakenTradeStats() }

        let openCount = taken.filter { $0.status.isOpen }.count
        let resolved = taken
            .filter { $0.status.isCountedWin || $0.status.isCountedLoss }
            .sorted {
                let t0 = $0.closedAt ?? $0.tp1HitAt ?? $0.createdAt
                let t1 = $1.closedAt ?? $1.tp1HitAt ?? $1.createdAt
                if t0 != t1 { return t0 < t1 }
                return $0.id < $1.id
            }

        let wins = resolved.filter { $0.status.isCountedWin }.count
        let losses = resolved.filter { $0.status.isCountedLoss }.count
        let n = wins + losses
        let wr = n > 0 ? Double(wins) / Double(n) : 0.0
        let ci = n > 0 ? WilsonInterval.compute(wins: wins, total: n) : nil

        var cumR = 0.0
        var peakR = 0.0
        var maxDD = 0.0
        for trade in resolved {
            let r = trade.realizedR ?? trade.liveRMultiple
            cumR += r
            if cumR > peakR {
                peakR = cumR
            }
            let dd = peakR - cumR
            if dd > maxDD {
                maxDD = dd
            }
        }
        let avgR = n > 0 ? cumR / Double(n) : 0.0

        var trailingLosses = 0
        for trade in resolved.reversed() {
            if trade.status.isCountedLoss {
                trailingLosses += 1
            } else {
                break
            }
        }

        let advisory: String? = {
            guard trailingLosses >= 2 else { return nil }
            if trailingLosses >= 3 {
                return "Soft Cooldown Advisory: \(trailingLosses) consecutive losses on trades you took. Consider stepping back or halving risk size. Auto-tracking & calibration continue unaffected."
            }
            return "Streak Watch (Display-Only): \(trailingLosses) back-to-back losses on trades you took. Review setup quality before taking the next trade."
        }()

        return TakenTradeStats(
            totalTaken: taken.count,
            openTaken: openCount,
            resolvedTaken: n,
            wins: wins,
            losses: losses,
            winRate: wr,
            wilsonCI: ci,
            avgR: avgR,
            totalR: cumR,
            maxDrawdownR: maxDD,
            consecutiveTakenLosses: trailingLosses,
            softStreakAdvisory: advisory
        )
    }
}
