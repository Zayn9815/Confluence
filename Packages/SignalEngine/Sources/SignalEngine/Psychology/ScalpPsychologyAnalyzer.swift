import Foundation

// MARK: - Isolated Scalp Desk Psychology & Tilt Guard (Zero Mixing with Main Journal)

public enum ScalpStreakKind: String, Codable, Sendable, Equatable {
    case none
    case win
    case loss
}

public enum ScalpTiltState: String, Codable, Sendable, Equatable {
    case calm = "Locked In"
    case elevated = "Watch Pace"
    case tiltWarning = "Cool Down"

    public var badgeLabel: String { rawValue }
}

/// Pure, deterministic Scalp Journal psychology summary computed strictly from scalp journal trades.
/// Tracks streaks, rapid-fire hourly cadence, recent 10-trade form, and tilt guard state without
/// ever touching or mixing with Main Journal / Main Calibration records.
public struct ScalpPsychologySummary: Codable, Sendable, Equatable {
    public let totalResolved: Int
    public let currentStreakKind: ScalpStreakKind
    public let currentStreakCount: Int
    public let maxWinStreak: Int
    public let maxLossStreak: Int
    public let recentTenWins: Int
    public let recentTenLosses: Int
    public let tradesLast60Minutes: Int
    public let netRecentR: Double
    public let tiltState: ScalpTiltState
    public let headlineCue: String

    public init(
        totalResolved: Int,
        currentStreakKind: ScalpStreakKind,
        currentStreakCount: Int,
        maxWinStreak: Int,
        maxLossStreak: Int,
        recentTenWins: Int,
        recentTenLosses: Int,
        tradesLast60Minutes: Int,
        netRecentR: Double,
        tiltState: ScalpTiltState,
        headlineCue: String
    ) {
        self.totalResolved = totalResolved
        self.currentStreakKind = currentStreakKind
        self.currentStreakCount = currentStreakCount
        self.maxWinStreak = maxWinStreak
        self.maxLossStreak = maxLossStreak
        self.recentTenWins = recentTenWins
        self.recentTenLosses = recentTenLosses
        self.tradesLast60Minutes = tradesLast60Minutes
        self.netRecentR = netRecentR
        self.tiltState = tiltState
        self.headlineCue = headlineCue
    }
}

public enum ScalpPsychologyAnalyzer {
    /// Computes an isolated Scalp Psychology summary strictly from `TrackedJournalTrade` entries
    /// belonging to the Scalp Journal (excluding lookahead-quarantined rows).
    public static func analyze(
        entries: [TrackedJournalTrade],
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) -> ScalpPsychologySummary {
        let valid = entries.filter { !$0.isLookaheadQuarantined }

        // Cadence over rolling 60m window (counts filled/active or closed scalp executions, excluding unfilled pending/expired)
        let cutoff60m = nowEpochSeconds - 3_600.0
        let tradesLastHour = valid.filter { entry in
            guard entry.status != .expired else { return false }
            let stamp = entry.filledAt ?? entry.createdAt
            return stamp >= cutoff60m && stamp <= nowEpochSeconds + 60.0
        }.count

        // Resolved win/loss stream ordered chronologically
        let resolved = valid
            .filter { $0.status.isCountedWin || $0.status.isCountedLoss }
            .sorted { ($0.closedAt ?? $0.lastEvaluatedAt) < ($1.closedAt ?? $1.lastEvaluatedAt) }

        guard !resolved.isEmpty else {
            let emptyCue: String
            let state: ScalpTiltState
            if tradesLastHour >= 8 {
                state = .elevated
                emptyCue = "High scalp pace (\(tradesLastHour) setups in 60m). Stay selective until open scalps resolve."
            } else {
                state = .calm
                emptyCue = "No resolved scalps yet. Discipline, streaks, and tilt tracking start automatically once scalp trades close."
            }
            return ScalpPsychologySummary(
                totalResolved: 0,
                currentStreakKind: .none,
                currentStreakCount: 0,
                maxWinStreak: 0,
                maxLossStreak: 0,
                recentTenWins: 0,
                recentTenLosses: 0,
                tradesLast60Minutes: tradesLastHour,
                netRecentR: 0.0,
                tiltState: state,
                headlineCue: emptyCue
            )
        }

        var maxWin = 0
        var maxLoss = 0
        var curWin = 0
        var curLoss = 0

        for trade in resolved {
            if trade.status.isCountedWin {
                curWin += 1
                curLoss = 0
                if curWin > maxWin { maxWin = curWin }
            } else if trade.status.isCountedLoss {
                curLoss += 1
                curWin = 0
                if curLoss > maxLoss { maxLoss = curLoss }
            }
        }

        let streakKind: ScalpStreakKind
        let streakCount: Int
        if curWin > 0 {
            streakKind = .win
            streakCount = curWin
        } else if curLoss > 0 {
            streakKind = .loss
            streakCount = curLoss
        } else {
            streakKind = .none
            streakCount = 0
        }

        let lastTen = Array(resolved.suffix(10))
        let lastTenWins = lastTen.filter { $0.status.isCountedWin }.count
        let lastTenLosses = lastTen.filter { $0.status.isCountedLoss }.count
        let netRecentR = lastTen.reduce(0.0) { acc, item in
            let r = item.realizedR ?? item.liveRMultiple
            return acc + (r.isFinite ? r : 0.0)
        }

        let tiltState: ScalpTiltState
        let cue: String
        if curLoss >= 3 || tradesLastHour >= 10 || (lastTen.count >= 5 && netRecentR <= -3.0) {
            tiltState = .tiltWarning
            if curLoss >= 3 {
                cue = "\(curLoss) consecutive scalp losses — step back for 15–30m before taking the next 1m–5m trigger."
            } else if tradesLastHour >= 10 {
                cue = "Over-trading alert (\(tradesLastHour) scalps/hr). Slow down and wait strictly for A+ HTF-aligned sweeps."
            } else {
                cue = "Recent scalp drawdown (\(String(format: "%+.2fR", netRecentR)) over last \(lastTen.count)) — tighten selectivity and pause revenge entries."
            }
        } else if curLoss == 2 || tradesLastHour >= 6 {
            tiltState = .elevated
            if curLoss == 2 {
                cue = "2 scalp losses in a row — cut size or wait for clean HTF bias + order flow alignment before firing again."
            } else {
                cue = "Elevated scalp tempo (\(tradesLastHour) scalps/hr). Avoid forcing mid-range entries between killzones."
            }
        } else if curWin >= 3 {
            tiltState = .calm
            cue = "\(curWin)-win scalp streak (\(String(format: "%+.2fR", netRecentR)) recent). Protect gains — don't widen risk out of overconfidence."
        } else {
            tiltState = .calm
            cue = "Execution pace is steady (\(lastTenWins)W-\(lastTenLosses)L recent · \(tradesLastHour)/hr). Stick to strict HTF-aligned triggers."
        }

        return ScalpPsychologySummary(
            totalResolved: resolved.count,
            currentStreakKind: streakKind,
            currentStreakCount: streakCount,
            maxWinStreak: maxWin,
            maxLossStreak: maxLoss,
            recentTenWins: lastTenWins,
            recentTenLosses: lastTenLosses,
            tradesLast60Minutes: tradesLastHour,
            netRecentR: netRecentR,
            tiltState: tiltState,
            headlineCue: cue
        )
    }
}
