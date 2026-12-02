import Foundation

/// Single canonical deduplication & cross-table reconciliation key shared across
/// `SignalJournalEngine`, `PassiveOutcomeEvaluator`, and `ConfluenceDataStore`.
///
/// Format: `SYMBOL|TF|SECTION|DIRECTION|closedBarEpoch`
public enum CanonicalSignalKey {
    public static func section(for category: SignalCategory) -> JournalSection {
        switch category {
        case .strongSignal: return .strongSignals
        case .weakSignal: return .weakAndFiltered
        case .trapAlert: return .trapAlerts
        }
    }

    public static func category(for section: JournalSection) -> SignalCategory {
        switch section {
        case .strongSignals: return .strongSignal
        case .weakAndFiltered: return .weakSignal
        case .trapAlerts: return .trapAlert
        }
    }

    public static func make(
        symbol: String,
        timeframe: Timeframe,
        section: JournalSection,
        direction: TradeDirection,
        closedBarEpochSeconds: TimeInterval
    ) -> String {
        let epoch = Int(closedBarEpochSeconds.isFinite ? closedBarEpochSeconds.rounded() : 0)
        return "\(symbol)|\(timeframe.rawValue)|\(section.rawValue)|\(direction.rawValue)|\(epoch)"
    }

    public static func make(
        symbol: String,
        timeframe: Timeframe,
        category: SignalCategory,
        direction: TradeDirection,
        closedBarEpochSeconds: TimeInterval
    ) -> String {
        make(
            symbol: symbol,
            timeframe: timeframe,
            section: section(for: category),
            direction: direction,
            closedBarEpochSeconds: closedBarEpochSeconds
        )
    }

    public static func make(for signal: TradeSignal) -> String {
        make(
            symbol: signal.symbol,
            timeframe: signal.timeframe,
            category: signal.category,
            direction: signal.direction,
            closedBarEpochSeconds: signal.barCloseEpochSeconds
        )
    }

    public static func make(for trade: TrackedJournalTrade) -> String {
        if let existing = trade.canonicalKey, !existing.isEmpty {
            return existing
        }
        return make(
            symbol: trade.symbol,
            timeframe: trade.timeframe,
            section: trade.section,
            direction: trade.direction,
            closedBarEpochSeconds: trade.signalBarTimestamp + trade.timeframe.seconds
        )
    }

    public static func make(for outcome: SignalOutcomeRecord) -> String? {
        if let existing = outcome.canonicalKey, !existing.isEmpty {
            return existing
        }
        guard let tf = outcome.timeframe,
              let barClose = outcome.entryBarCloseEpochSeconds,
              barClose.isFinite, barClose > 0
        else { return nil }
        return make(
            symbol: outcome.symbol,
            timeframe: tf,
            category: outcome.category,
            direction: outcome.direction,
            closedBarEpochSeconds: barClose
        )
    }

    /// One-time legacy fallback matcher linking pre-v2.1 `SignalOutcomeRecord` and `TrackedJournalTrade` rows
    /// that predate `canonicalKey`.
    public static func legacyMatches(outcome: SignalOutcomeRecord, trade: TrackedJournalTrade) -> Bool {
        if outcome.signalId == trade.id {
            return true
        }
        if let ocKey = make(for: outcome), ocKey == make(for: trade) {
            return true
        }
        guard outcome.symbol == trade.symbol,
              outcome.direction == trade.direction,
              outcome.category == category(for: trade.section)
        else { return false }

        if let tf = outcome.timeframe, tf != trade.timeframe {
            return false
        }
        let tradeBarClose = trade.signalBarTimestamp + trade.timeframe.seconds
        if let outcomeClose = outcome.entryBarCloseEpochSeconds, outcomeClose.isFinite {
            return abs(outcomeClose - tradeBarClose) <= trade.timeframe.seconds * 0.5
        }
        if let outcomeResolved = outcome.resolvedAtEpochSeconds,
           let tradeClosed = trade.closedAt,
           outcomeResolved.isFinite, tradeClosed.isFinite {
            return abs(outcomeResolved - tradeClosed) <= trade.timeframe.seconds
        }
        return false
    }
}
