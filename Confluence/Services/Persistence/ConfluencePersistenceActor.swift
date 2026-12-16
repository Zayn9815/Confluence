import Foundation
import os
import OSLog
import SwiftData
import SignalEngine

// MARK: - Strictly Sendable Persistence DTOs & Telemetry

public struct PersistenceTelemetry: Sendable, Equatable {
    public var failedSaveCount: Int
    public var lastSaveErrorDescription: String?
    public var lastSaveErrorAt: Date?

    public init(
        failedSaveCount: Int = 0,
        lastSaveErrorDescription: String? = nil,
        lastSaveErrorAt: Date? = nil
    ) {
        self.failedSaveCount = failedSaveCount
        self.lastSaveErrorDescription = lastSaveErrorDescription
        self.lastSaveErrorAt = lastSaveErrorAt
    }
}

public struct PersistenceTableCounts: Sendable, Equatable {
    public let signals: Int
    public let outcomes: Int
    public let tradeLedger: Int
    public let trackedJournal: Int
    public let trapLogs: Int
    public let notifications: Int
    public let diagnosticLogs: Int
    public let crashLogs: Int
    public let replayCaches: Int

    public var totalRows: Int {
        signals + outcomes + tradeLedger + trackedJournal + trapLogs
            + notifications + diagnosticLogs + crashLogs + replayCaches
    }

    public init(
        signals: Int = 0,
        outcomes: Int = 0,
        tradeLedger: Int = 0,
        trackedJournal: Int = 0,
        trapLogs: Int = 0,
        notifications: Int = 0,
        diagnosticLogs: Int = 0,
        crashLogs: Int = 0,
        replayCaches: Int = 0
    ) {
        self.signals = signals
        self.outcomes = outcomes
        self.tradeLedger = tradeLedger
        self.trackedJournal = trackedJournal
        self.trapLogs = trapLogs
        self.notifications = notifications
        self.diagnosticLogs = diagnosticLogs
        self.crashLogs = crashLogs
        self.replayCaches = replayCaches
    }
}

public struct PersistenceHealthSnapshot: Sendable, Equatable {
    public let didQuarantineCorruptStore: Bool
    public let failedSaveCount: Int
    public let lastSaveErrorDescription: String?
    public let lastSaveErrorAt: Date?
    public let didVerifyOutcomeBackfill: Bool
    public let schemaVersion: String
    public let storeSizeBytes: Int64?
    public let isInMemoryFallback: Bool
    public let tableCounts: PersistenceTableCounts?

    public init(
        didQuarantineCorruptStore: Bool,
        failedSaveCount: Int,
        lastSaveErrorDescription: String?,
        lastSaveErrorAt: Date?,
        didVerifyOutcomeBackfill: Bool,
        schemaVersion: String,
        storeSizeBytes: Int64? = nil,
        isInMemoryFallback: Bool = false,
        tableCounts: PersistenceTableCounts? = nil
    ) {
        self.didQuarantineCorruptStore = didQuarantineCorruptStore
        self.failedSaveCount = failedSaveCount
        self.lastSaveErrorDescription = lastSaveErrorDescription
        self.lastSaveErrorAt = lastSaveErrorAt
        self.didVerifyOutcomeBackfill = didVerifyOutcomeBackfill
        self.schemaVersion = schemaVersion
        self.storeSizeBytes = storeSizeBytes
        self.isInMemoryFallback = isInMemoryFallback
        self.tableCounts = tableCounts
    }
}

public struct ReplayCandlesSnapshot: Sendable, Equatable {
    public let candles: [Candle]
    public let providerName: String

    public init(candles: [Candle], providerName: String) {
        self.candles = candles
        self.providerName = providerName
    }
}

public struct ReplayCandleSaveInput: Sendable, Equatable {
    public let fingerprint: String
    public let symbol: String
    public let timeframe: Timeframe
    public let providerName: String
    public let candles: [Candle]

    public init(
        fingerprint: String,
        symbol: String,
        timeframe: Timeframe,
        providerName: String,
        candles: [Candle]
    ) {
        self.fingerprint = fingerprint
        self.symbol = symbol
        self.timeframe = timeframe
        self.providerName = providerName
        self.candles = candles
    }
}

public struct DeduplicationHistoryEntry: Sendable, Equatable {
    public let fingerprint: String
    public let symbol: String
    public let direction: TradeDirection
    public let epochSeconds: TimeInterval

    public init(
        fingerprint: String,
        symbol: String,
        direction: TradeDirection,
        epochSeconds: TimeInterval
    ) {
        self.fingerprint = fingerprint
        self.symbol = symbol
        self.direction = direction
        self.epochSeconds = epochSeconds
    }
}

public struct TrapLogUpsertInput: Sendable {
    public let trap: BehavioralTrap
    public let timeframe: Timeframe
    public let positioningContext: String
    public let candles: [Candle]
    public let postTrapOutcome: TrapRespectOutcome?

    public init(
        trap: BehavioralTrap,
        timeframe: Timeframe,
        positioningContext: String,
        candles: [Candle] = [],
        postTrapOutcome: TrapRespectOutcome? = nil
    ) {
        self.trap = trap
        self.timeframe = timeframe
        self.positioningContext = positioningContext
        self.candles = candles
        self.postTrapOutcome = postTrapOutcome
    }
}

public struct TrackedJournalUpsertResult: Sendable, Equatable {
    public let acceptedIDs: Set<String>
    public let violations: [String]
    public let didSave: Bool

    public init(
        acceptedIDs: Set<String>,
        violations: [String],
        didSave: Bool
    ) {
        self.acceptedIDs = acceptedIDs
        self.violations = violations
        self.didSave = didSave
    }
}

public struct NotificationInboxSnapshot: Sendable, Equatable {
    public let items: [NotificationItemSnapshot]
    public let unreadCount: Int

    public init(items: [NotificationItemSnapshot], unreadCount: Int) {
        self.items = items
        self.unreadCount = unreadCount
    }
}

/// Complete dashboard state snapshot loaded off `@MainActor`.
/// Deliberately excludes legacy `JournalEntry` rows (migration/backup/lazy-CSV only).
public struct PersistedDashboardSnapshot: Sendable {
    public let dismissedSignalFingerprints: Set<String>
    public let feedSignals: [TradeSignal]
    public let allSignalsByFingerprint: [String: TradeSignal]
    public let outcomeRecords: [SignalOutcomeRecord]
    public let tradeLedger: [TradeLedgerSnapshot]
    public let trapLogs: [TrapLogSnapshot]
    public let trackedJournalEntries: [TrackedJournalTrade]
    public let notifications: [NotificationItemSnapshot]
    public let unreadNotificationCount: Int

    public init(
        dismissedSignalFingerprints: Set<String>,
        feedSignals: [TradeSignal],
        allSignalsByFingerprint: [String: TradeSignal],
        outcomeRecords: [SignalOutcomeRecord],
        tradeLedger: [TradeLedgerSnapshot],
        trapLogs: [TrapLogSnapshot],
        trackedJournalEntries: [TrackedJournalTrade],
        notifications: [NotificationItemSnapshot],
        unreadNotificationCount: Int
    ) {
        self.dismissedSignalFingerprints = dismissedSignalFingerprints
        self.feedSignals = feedSignals
        self.allSignalsByFingerprint = allSignalsByFingerprint
        self.outcomeRecords = outcomeRecords
        self.tradeLedger = tradeLedger
        self.trapLogs = trapLogs
        self.trackedJournalEntries = trackedJournalEntries
        self.notifications = notifications
        self.unreadNotificationCount = unreadNotificationCount
    }
}

public struct BackupExportDataSnapshot: Sendable {
    public let signals: [TradeSignal]
    public let outcomes: [SignalOutcomeRecord]
    public let tradeLedger: [TradeLedgerSnapshot]
    public let journalEntries: [JournalEntrySnapshot]
    public let trackedJournalEntries: [TrackedJournalTrade]
    public let trapLogs: [TrapLogSnapshot]

    public init(
        signals: [TradeSignal],
        outcomes: [SignalOutcomeRecord],
        tradeLedger: [TradeLedgerSnapshot],
        journalEntries: [JournalEntrySnapshot],
        trackedJournalEntries: [TrackedJournalTrade],
        trapLogs: [TrapLogSnapshot]
    ) {
        self.signals = signals
        self.outcomes = outcomes
        self.tradeLedger = tradeLedger
        self.journalEntries = journalEntries
        self.trackedJournalEntries = trackedJournalEntries
        self.trapLogs = trapLogs
    }
}

public struct BackupRestorePersistenceResult: Sendable, Equatable {
    public let signalsImported: Int
    public let outcomesImported: Int
    public let journalImported: Int
    public let trapLogsImported: Int
    public let didSave: Bool

    public init(
        signalsImported: Int,
        outcomesImported: Int,
        journalImported: Int,
        trapLogsImported: Int,
        didSave: Bool
    ) {
        self.signalsImported = signalsImported
        self.outcomesImported = outcomesImported
        self.journalImported = journalImported
        self.trapLogsImported = trapLogsImported
        self.didSave = didSave
    }
}

// MARK: - Stateless Shared SwiftData Operations Engine

internal enum ConfluencePersistenceOperations {
    private static let logger = Logger(subsystem: "com.bilal.confluence", category: "persistence")

    @discardableResult
    internal static func commitOrRollback(
        context: ModelContext,
        operation: String,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard context.hasChanges else { return true }
        do {
            try context.save()
            return true
        } catch {
            context.rollback()
            let scrubbed = SecretRedactor.redact(String(describing: error))
            telemetry.failedSaveCount += 1
            telemetry.lastSaveErrorDescription = "\(operation): \(scrubbed)"
            telemetry.lastSaveErrorAt = Date()
            logger.error("SwiftData save failed during \(operation, privacy: .public): \(scrubbed, privacy: .public)")
            return false
        }
    }

    // MARK: - Outcome Backfill Migration

    @discardableResult
    internal static func backfillPersistedOutcomes(
        in context: ModelContext,
        decoder: JSONDecoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let legacyRows: [PersistedSignalRecord]
        let existingOutcomes: [PersistedOutcomeRecord]
        do {
            legacyRows = try context.fetch(FetchDescriptor<PersistedSignalRecord>())
            existingOutcomes = try context.fetch(FetchDescriptor<PersistedOutcomeRecord>())
        } catch {
            let scrubbed = SecretRedactor.redact(String(describing: error))
            logger.error("Outcome backfill fetch failed: \(scrubbed, privacy: .public)")
            return false
        }

        var existingOutcomeIDs = Set(existingOutcomes.map(\.signalId))
        var insertedAny = false
        for row in legacyRows {
            guard let data = row.outcomeJSON,
                  let decoded = try? decoder.decode(SignalOutcomeRecord.self, from: data),
                  !existingOutcomeIDs.contains(decoded.signalId)
            else { continue }
            let resolvedDate = decoded.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? row.createdAt
            context.insert(PersistedOutcomeRecord(signalId: decoded.signalId, outcomeJSON: data, resolvedAt: resolvedDate))
            existingOutcomeIDs.insert(decoded.signalId)
            insertedAny = true
        }

        if insertedAny {
            return commitOrRollback(context: context, operation: "backfillPersistedOutcomes", telemetry: &telemetry)
        }
        return true
    }

    // MARK: - Signals, Trade Ledger & Outcomes

    @discardableResult
    internal static func upsertSignal(
        _ signal: TradeSignal,
        unDismiss: Bool,
        in context: ModelContext,
        encoder: JSONEncoder,
        decoder: JSONDecoder,
        telemetry: inout PersistenceTelemetry
    ) -> TradeSignal {
        upsertSignals(
            [signal],
            unDismiss: unDismiss,
            in: context,
            encoder: encoder,
            decoder: decoder,
            telemetry: &telemetry
        ).first ?? signal
    }

    @discardableResult
    internal static func upsertSignals(
        _ signals: [TradeSignal],
        unDismiss: Bool,
        in context: ModelContext,
        encoder: JSONEncoder,
        decoder: JSONDecoder,
        telemetry: inout PersistenceTelemetry
    ) -> [TradeSignal] {
        guard !signals.isEmpty else { return [] }
        var persisted: [TradeSignal] = []
        persisted.reserveCapacity(signals.count)
        var seenSignals: [String: PersistedSignalRecord] = [:]
        var seenLedgerFPs: Set<String> = []

        for signal in signals {
            let fp = signal.fingerprint
            let stratCSV = signal.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ",")
            let existing: PersistedSignalRecord?
            if let cached = seenSignals[fp] {
                existing = cached
            } else {
                let desc = FetchDescriptor<PersistedSignalRecord>(
                    predicate: #Predicate { $0.fingerprint == fp }
                )
                existing = try? context.fetch(desc).first
            }

            let signalToPersist: TradeSignal
            if let existing {
                let existingSignal = try? decoder.decode(TradeSignal.self, from: existing.signalJSON)
                let existingGeneratedAt: TimeInterval = {
                    if let gen = existingSignal?.generatedAtEpochSeconds, gen.isFinite, gen > 0 {
                        return gen
                    }
                    let createdTs = existing.createdAt.timeIntervalSince1970
                    return (createdTs.isFinite && createdTs > 0) ? createdTs : signal.generatedAtEpochSeconds
                }()
                signalToPersist = (existingGeneratedAt.isFinite && existingGeneratedAt > 0)
                    ? signal.withGeneratedAt(existingGeneratedAt)
                    : signal
                guard let encoded = try? encoder.encode(signalToPersist) else {
                    persisted.append(signalToPersist)
                    continue
                }
                existing.signalJSON = encoded
                existing.activeStrategyProfileKey = signalToPersist.activeStrategyProfileKey
                existing.enabledStrategyIDsCSV = stratCSV
                existing.orderFlowStatus = signalToPersist.orderFlowStatus
                if unDismiss {
                    existing.isDismissedFromFeed = false
                }
                seenSignals[fp] = existing
            } else {
                signalToPersist = signal
                guard let encoded = try? encoder.encode(signalToPersist) else {
                    persisted.append(signalToPersist)
                    continue
                }
                let record = PersistedSignalRecord(
                    fingerprint: fp,
                    symbol: signalToPersist.symbol,
                    directionRaw: signalToPersist.direction.rawValue,
                    categoryRaw: signalToPersist.category.rawValue,
                    createdAt: Date(timeIntervalSince1970: signalToPersist.generatedAtEpochSeconds),
                    signalJSON: encoded,
                    activeStrategyProfileKey: signalToPersist.activeStrategyProfileKey,
                    enabledStrategyIDsCSV: stratCSV,
                    orderFlowStatus: signalToPersist.orderFlowStatus,
                    isDismissedFromFeed: false
                )
                context.insert(record)
                seenSignals[fp] = record
            }

            if let lv = signalToPersist.levels,
               signalToPersist.regime != .crisis,
               (signalToPersist.category == .strongSignal || signalToPersist.category == .trapAlert),
               !seenLedgerFPs.contains(fp) {
                upsertTradeLedgerEntryNoSave(from: signalToPersist, levels: lv, in: context, encoder: encoder)
                seenLedgerFPs.insert(fp)
            }
            persisted.append(signalToPersist)
        }

        _ = commitOrRollback(context: context, operation: "upsertSignals", telemetry: &telemetry)
        return persisted
    }

    private static func upsertTradeLedgerEntryNoSave(
        from signal: TradeSignal,
        levels: TradeLevels,
        in context: ModelContext,
        encoder: JSONEncoder
    ) {
        let fp = signal.fingerprint
        let desc = FetchDescriptor<TradeLedgerEntry>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        if (try? context.fetch(desc).first) != nil {
            return
        }
        let stratData = (try? encoder.encode(signal.alignedStrategies.map(\.id))) ?? Data()
        let entry = TradeLedgerEntry(
            fingerprint: fp,
            symbol: signal.symbol,
            marketRaw: signal.marketClass.rawValue,
            timeframeRaw: signal.timeframe.rawValue,
            directionRaw: signal.direction.rawValue,
            entryLow: levels.entryLow,
            entryHigh: levels.entryHigh,
            entryMid: levels.entryMid,
            stopLoss: levels.stopLoss,
            tp1: levels.tp1,
            tp2: levels.tp2,
            confidencePercent: signal.confidencePercent,
            regimeRaw: signal.regime.rawValue,
            killzoneRaw: signal.killzone.rawValue,
            dataProvider: signal.dataProvider,
            alignedStrategyIDsJSON: stratData,
            statusRaw: TradeLedgerStatus.pending.rawValue,
            netRMultiple: 0.0,
            createdAt: Date(timeIntervalSince1970: signal.generatedAtEpochSeconds),
            activeStrategyProfileKey: signal.activeStrategyProfileKey,
            enabledStrategyIDsCSV: signal.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ","),
            orderFlowStatus: signal.orderFlowStatus
        )
        context.insert(entry)
    }

    private static func applyOutcomeNoSave(
        _ outcome: SignalOutcomeRecord,
        in context: ModelContext,
        encoder: JSONEncoder,
        seenOutcomes: inout [String: PersistedOutcomeRecord]
    ) {
        let fp = outcome.signalId
        guard let encoded = try? encoder.encode(outcome) else { return }
        let resolvedDate = outcome.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? Date()

        if let existingOutcome = seenOutcomes[fp] {
            existingOutcome.outcomeJSON = encoded
            existingOutcome.resolvedAt = resolvedDate
        } else {
            let outcomeDesc = FetchDescriptor<PersistedOutcomeRecord>(
                predicate: #Predicate { $0.signalId == fp }
            )
            if let existingOutcome = try? context.fetch(outcomeDesc).first {
                existingOutcome.outcomeJSON = encoded
                existingOutcome.resolvedAt = resolvedDate
                seenOutcomes[fp] = existingOutcome
            } else {
                let row = PersistedOutcomeRecord(signalId: fp, outcomeJSON: encoded, resolvedAt: resolvedDate)
                context.insert(row)
                seenOutcomes[fp] = row
            }
        }

        let descriptor = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        if let existing = try? context.fetch(descriptor).first {
            existing.outcomeJSON = encoded
        }

        let ledgerDesc = FetchDescriptor<TradeLedgerEntry>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        if let ledger = try? context.fetch(ledgerDesc).first {
            ledger.statusRaw = mirroredLedgerStatus(for: outcome.status).rawValue
            ledger.netRMultiple = outcome.rMultiple
            if let ts = outcome.resolvedAtEpochSeconds {
                ledger.exitedAt = Date(timeIntervalSince1970: ts)
            }
        }
    }

    @discardableResult
    internal static func updateOutcome(
        _ outcome: SignalOutcomeRecord,
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        var seen: [String: PersistedOutcomeRecord] = [:]
        applyOutcomeNoSave(outcome, in: context, encoder: encoder, seenOutcomes: &seen)
        return commitOrRollback(context: context, operation: "updateOutcome", telemetry: &telemetry)
    }

    @discardableResult
    internal static func updateOutcomesAndReplayCandles(
        outcomes: [SignalOutcomeRecord],
        replaySaves: [ReplayCandleSaveInput],
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        var seenOutcomes: [String: PersistedOutcomeRecord] = [:]
        for outcome in outcomes {
            applyOutcomeNoSave(outcome, in: context, encoder: encoder, seenOutcomes: &seenOutcomes)
        }
        if !replaySaves.isEmpty {
            stageReplayCandleSavesNoSave(replaySaves, in: context, encoder: encoder)
        }
        return commitOrRollback(context: context, operation: "updateOutcomesAndReplayCandles", telemetry: &telemetry)
    }

    @discardableResult
    internal static func dismissSignal(
        fingerprint: String,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        guard let rows = try? context.fetch(desc), !rows.isEmpty else { return true }
        for r in rows where !r.isDismissedFromFeed {
            r.isDismissedFromFeed = true
        }
        return commitOrRollback(context: context, operation: "dismissSignal", telemetry: &telemetry)
    }

    @discardableResult
    internal static func dismissSignals(
        fingerprints: Set<String>,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard !fingerprints.isEmpty else { return true }
        var changed = false
        if fingerprints.count <= 32 {
            for fp in fingerprints {
                let desc = FetchDescriptor<PersistedSignalRecord>(
                    predicate: #Predicate { $0.fingerprint == fp && $0.isDismissedFromFeed == false }
                )
                if let rows = try? context.fetch(desc), !rows.isEmpty {
                    for r in rows {
                        r.isDismissedFromFeed = true
                        changed = true
                    }
                }
            }
        } else {
            let desc = FetchDescriptor<PersistedSignalRecord>(
                predicate: #Predicate { $0.isDismissedFromFeed == false }
            )
            if let rows = try? context.fetch(desc) {
                for r in rows where fingerprints.contains(r.fingerprint) {
                    r.isDismissedFromFeed = true
                    changed = true
                }
            }
        }
        guard changed else { return true }
        return commitOrRollback(context: context, operation: "dismissSignals", telemetry: &telemetry)
    }

    @discardableResult
    internal static func dismissSignals(
        category: SignalCategory,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let raw = category.rawValue
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.categoryRaw == raw && $0.isDismissedFromFeed == false }
        )
        guard let rows = try? context.fetch(desc), !rows.isEmpty else { return true }
        for r in rows { r.isDismissedFromFeed = true }
        return commitOrRollback(context: context, operation: "dismissSignalsByCategory", telemetry: &telemetry)
    }

    @discardableResult
    internal static func dismissAllSignals(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.isDismissedFromFeed == false }
        )
        guard let rows = try? context.fetch(desc), !rows.isEmpty else { return true }
        for r in rows { r.isDismissedFromFeed = true }
        return commitOrRollback(context: context, operation: "dismissAllSignals", telemetry: &telemetry)
    }

    internal static func fetchDismissedSignalFingerprints(in context: ModelContext) -> Set<String> {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.isDismissedFromFeed == true }
        )
        let rows = (try? context.fetch(desc)) ?? []
        return Set(rows.map(\.fingerprint))
    }

    @discardableResult
    internal static func upsertTradeLedgerSnapshot(
        _ snapshot: TradeLedgerSnapshot,
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let fp = snapshot.fingerprint
        let desc = FetchDescriptor<TradeLedgerEntry>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        let stratData = (try? encoder.encode(snapshot.alignedStrategyIDs)) ?? Data()
        if let existing = try? context.fetch(desc).first {
            existing.statusRaw = snapshot.status.rawValue
            existing.netRMultiple = snapshot.netRMultiple
            existing.exitedAt = snapshot.exitedAt
            if !snapshot.activeStrategyProfileKey.isEmpty {
                existing.activeStrategyProfileKey = snapshot.activeStrategyProfileKey
            }
            if !snapshot.enabledStrategyIDsCSV.isEmpty {
                existing.enabledStrategyIDsCSV = snapshot.enabledStrategyIDsCSV
            }
            existing.orderFlowStatus = snapshot.orderFlowStatus
            return commitOrRollback(context: context, operation: "upsertTradeLedgerSnapshot", telemetry: &telemetry)
        }
        let entry = TradeLedgerEntry(
            fingerprint: fp,
            symbol: snapshot.symbol,
            marketRaw: snapshot.marketClass.rawValue,
            timeframeRaw: snapshot.timeframe.rawValue,
            directionRaw: snapshot.direction.rawValue,
            entryLow: snapshot.entryLow,
            entryHigh: snapshot.entryHigh,
            entryMid: snapshot.entryMid,
            stopLoss: snapshot.stopLoss,
            tp1: snapshot.tp1,
            tp2: snapshot.tp2,
            confidencePercent: snapshot.confidencePercent,
            regimeRaw: snapshot.regime.rawValue,
            killzoneRaw: snapshot.killzone.rawValue,
            dataProvider: snapshot.dataProvider,
            alignedStrategyIDsJSON: stratData,
            statusRaw: snapshot.status.rawValue,
            netRMultiple: snapshot.netRMultiple,
            createdAt: snapshot.createdAt,
            exitedAt: snapshot.exitedAt,
            activeStrategyProfileKey: snapshot.activeStrategyProfileKey,
            enabledStrategyIDsCSV: snapshot.enabledStrategyIDsCSV,
            orderFlowStatus: snapshot.orderFlowStatus
        )
        context.insert(entry)
        return commitOrRollback(context: context, operation: "upsertTradeLedgerSnapshot", telemetry: &telemetry)
    }

    internal static func fetchSignals(
        limit: Int,
        includeDismissed: Bool,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [TradeSignal] {
        var descriptor: FetchDescriptor<PersistedSignalRecord>
        if includeDismissed {
            descriptor = FetchDescriptor<PersistedSignalRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
            )
        } else {
            descriptor = FetchDescriptor<PersistedSignalRecord>(
                predicate: #Predicate { $0.isDismissedFromFeed == false },
                sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
            )
        }
        if limit > 0 {
            descriptor.fetchLimit = limit
        }
        guard let rows = try? context.fetch(descriptor) else { return [] }
        return rows.compactMap { try? decoder.decode(TradeSignal.self, from: $0.signalJSON) }
    }

    internal static func fetchSignal(
        fingerprint: String,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> TradeSignal? {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        guard let row = try? context.fetch(desc).first else { return nil }
        return try? decoder.decode(TradeSignal.self, from: row.signalJSON)
    }

    internal static func fetchSignalsByFingerprint(
        limit: Int,
        includeDismissed: Bool,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [String: TradeSignal] {
        let all = fetchSignals(limit: limit, includeDismissed: includeDismissed, in: context, decoder: decoder)
        var map: [String: TradeSignal] = [:]
        map.reserveCapacity(all.count)
        for s in all {
            map[s.fingerprint] = s
        }
        return map
    }

    internal static func fetchOutcomeRecords(
        in context: ModelContext,
        decoder: JSONDecoder,
        skipLegacySignalScan: Bool
    ) -> [SignalOutcomeRecord] {
        var bySignalId: [String: SignalOutcomeRecord] = [:]

        let outcomeDesc = FetchDescriptor<PersistedOutcomeRecord>(
            sortBy: [SortDescriptor(\.resolvedAt, order: .reverse)]
        )
        if let outcomeRows = try? context.fetch(outcomeDesc) {
            for row in outcomeRows {
                if let decoded = try? decoder.decode(SignalOutcomeRecord.self, from: row.outcomeJSON) {
                    bySignalId[decoded.signalId] = decoded
                }
            }
        }

        // Skip full-table PersistedSignalRecord fallback scan once backfill has been verified.
        if !skipLegacySignalScan {
            let legacyDesc = FetchDescriptor<PersistedSignalRecord>(
                sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
            )
            if let legacyRows = try? context.fetch(legacyDesc) {
                for row in legacyRows {
                    guard let data = row.outcomeJSON,
                          let decoded = try? decoder.decode(SignalOutcomeRecord.self, from: data),
                          bySignalId[decoded.signalId] == nil
                    else { continue }
                    bySignalId[decoded.signalId] = decoded
                }
            }
        }

        return bySignalId.values.sorted {
            ($0.resolvedAtEpochSeconds ?? 0) > ($1.resolvedAtEpochSeconds ?? 0)
        }
    }

    internal static func fetchTradeLedger(
        limit: Int,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [TradeLedgerSnapshot] {
        var descriptor = FetchDescriptor<TradeLedgerEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        if limit > 0 {
            descriptor.fetchLimit = limit
        }
        guard let rows = try? context.fetch(descriptor) else { return [] }
        return rows.map { $0.toSnapshot(decoder: decoder) }
    }

    internal static func recentDeduplicationHistory(
        limit: Int,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [DeduplicationHistoryEntry] {
        fetchSignals(limit: limit, includeDismissed: true, in: context, decoder: decoder).map { sig in
            DeduplicationHistoryEntry(
                fingerprint: sig.fingerprint,
                symbol: sig.symbol,
                direction: sig.direction,
                epochSeconds: sig.generatedAtEpochSeconds
            )
        }
    }

    /// Prunes dismissed `PersistedSignalRecord` rows older than `olderThanDays` ONLY when their
    /// decoupled `PersistedOutcomeRecord` is terminal (or the signal had no trade levels), preserving
    /// all unresolved signals and all `PersistedOutcomeRecord` rows forever.
    @discardableResult
    internal static func pruneStaleDismissedSignals(
        olderThanDays: Int,
        in context: ModelContext,
        decoder: JSONDecoder,
        telemetry: inout PersistenceTelemetry
    ) -> Int {
        let safeDays = max(1, olderThanDays)
        let cutoff = Date().addingTimeInterval(-Double(safeDays) * 86_400.0)
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.isDismissedFromFeed == true && $0.createdAt < cutoff }
        )
        guard let staleRows = try? context.fetch(desc), !staleRows.isEmpty else { return 0 }

        var terminalSignalIDs: Set<String> = []
        if let outcomeRows = try? context.fetch(FetchDescriptor<PersistedOutcomeRecord>()) {
            for row in outcomeRows {
                if let decoded = try? decoder.decode(SignalOutcomeRecord.self, from: row.outcomeJSON) {
                    switch decoded.status {
                    case .hitTP1, .hitTP2, .hitSL, .expired, .notFilled, .invalidated:
                        terminalSignalIDs.insert(decoded.signalId)
                    case .pending, .open:
                        break
                    }
                }
            }
        }

        var deleted = 0
        for row in staleRows {
            let isTerminal = terminalSignalIDs.contains(row.fingerprint)
            let hasNoLevels: Bool = {
                if isTerminal { return false }
                guard let decoded = try? decoder.decode(TradeSignal.self, from: row.signalJSON) else {
                    return true
                }
                return decoded.levels == nil
            }()
            if isTerminal || hasNoLevels {
                context.delete(row)
                deleted += 1
            }
        }

        guard deleted > 0 else { return 0 }
        let didSave = commitOrRollback(context: context, operation: "pruneStaleDismissedSignals", telemetry: &telemetry)
        return didSave ? deleted : 0
    }

    // MARK: - Notifications (Single-Commit 250-Row Ring Buffer)

    @discardableResult
    internal static func saveNotifications(
        _ items: [NotificationItemSnapshot],
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Int {
        guard !items.isEmpty else { return 0 }
        let cap = ConfluenceDataStore.maxStoredNotifications

        var dedupByID: [String: NotificationItemSnapshot] = [:]
        var orderedUnique: [NotificationItemSnapshot] = []
        orderedUnique.reserveCapacity(items.count)
        for item in items {
            if dedupByID[item.id] == nil {
                dedupByID[item.id] = item
                orderedUnique.append(item)
            }
        }

        var newItems: [NotificationItemSnapshot] = []
        newItems.reserveCapacity(orderedUnique.count)
        for item in orderedUnique {
            let targetId = item.id
            let desc = FetchDescriptor<StoredNotificationItem>(
                predicate: #Predicate { $0.id == targetId }
            )
            if (try? context.fetch(desc).first) == nil {
                newItems.append(item)
            }
        }
        guard !newItems.isEmpty else { return 0 }

        if newItems.count > cap {
            newItems = Array(newItems.sorted { $0.createdAt > $1.createdAt }.prefix(cap))
        }

        let existingCount = (try? context.fetchCount(FetchDescriptor<StoredNotificationItem>())) ?? 0
        let excess = (existingCount + newItems.count) - cap
        if excess > 0 && existingCount > 0 {
            var pruneDesc = FetchDescriptor<StoredNotificationItem>(
                sortBy: [SortDescriptor(\.createdAt, order: .forward)]
            )
            pruneDesc.fetchLimit = min(excess, existingCount)
            if let overflow = try? context.fetch(pruneDesc) {
                for stale in overflow {
                    context.delete(stale)
                }
            }
        }

        for item in newItems {
            let model = StoredNotificationItem(
                id: item.id,
                createdAt: item.createdAt,
                typeRaw: item.type.rawValue,
                title: item.title,
                subtitle: item.subtitle,
                symbol: item.symbol,
                marketRaw: item.marketClass?.rawValue,
                timeframeRaw: item.timeframe?.rawValue,
                directionRaw: item.direction?.rawValue,
                confidence: item.confidence,
                signalFingerprint: item.signalFingerprint,
                eventID: item.eventID,
                isRead: item.isRead
            )
            context.insert(model)
        }

        let didSave = commitOrRollback(context: context, operation: "saveNotifications", telemetry: &telemetry)
        return didSave ? newItems.count : 0
    }

    internal static func fetchNotifications(limit: Int, in context: ModelContext) -> [NotificationItemSnapshot] {
        var desc = FetchDescriptor<StoredNotificationItem>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    internal static func unreadNotificationCount(in context: ModelContext) -> Int {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.isRead == false }
        )
        return (try? context.fetchCount(desc)) ?? 0
    }

    @discardableResult
    internal static func markNotificationRead(
        id: String,
        read: Bool,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.id == id }
        )
        guard let row = try? context.fetch(desc).first else { return true }
        row.isRead = read
        return commitOrRollback(context: context, operation: "markNotificationRead", telemetry: &telemetry)
    }

    @discardableResult
    internal static func markAllNotificationsRead(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.isRead == false }
        )
        guard let rows = try? context.fetch(desc), !rows.isEmpty else { return true }
        for r in rows { r.isRead = true }
        return commitOrRollback(context: context, operation: "markAllNotificationsRead", telemetry: &telemetry)
    }

    @discardableResult
    internal static func deleteNotification(
        id: String,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.id == id }
        )
        guard let row = try? context.fetch(desc).first else { return true }
        context.delete(row)
        return commitOrRollback(context: context, operation: "deleteNotification", telemetry: &telemetry)
    }

    @discardableResult
    internal static func clearAllNotifications(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard let rows = try? context.fetch(FetchDescriptor<StoredNotificationItem>()), !rows.isEmpty else {
            return true
        }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "clearAllNotifications", telemetry: &telemetry)
    }

    // MARK: - Diagnostic Logs (Single-Commit 500-Row Ring Buffer)

    @discardableResult
    internal static func appendDiagnosticLogs(
        _ entries: [DiagnosticLogSnapshot],
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry,
        commitLock: NSLock? = nil,
        shouldCommit: (() -> Bool)? = nil
    ) -> Bool {
        guard !entries.isEmpty else { return true }
        let cap = ConfluenceDataStore.maxStoredLogs

        var dedupByID: [String: DiagnosticLogSnapshot] = [:]
        for entry in entries {
            dedupByID[entry.id] = entry
        }
        var candidates = Array(dedupByID.values)
        if candidates.count > cap {
            candidates = Array(candidates.sorted { $0.timestamp > $1.timestamp }.prefix(cap))
        }

        let finalCandidates = candidates

        func executeAppend(telemetry: inout PersistenceTelemetry) -> Bool {
            if let shouldCommit, !shouldCommit() {
                return false
            }
            // Reset any cached persistent snapshots inside commitLock so concurrent sync flushes
            // or wipes committed right before lock acquisition are always observed cleanly.
            context.rollback()

            var newEntries: [DiagnosticLogSnapshot] = []
            newEntries.reserveCapacity(finalCandidates.count)

            if finalCandidates.count <= 32 {
                for entry in finalCandidates {
                    let targetId = entry.id
                    let desc = FetchDescriptor<DiagnosticLogEntry>(
                        predicate: #Predicate { $0.id == targetId }
                    )
                    if (try? context.fetch(desc).first) == nil {
                        newEntries.append(entry)
                    }
                }
            } else {
                let existingRows = (try? context.fetch(FetchDescriptor<DiagnosticLogEntry>())) ?? []
                let existingIDs = Set(existingRows.map(\.id))
                for entry in finalCandidates where !existingIDs.contains(entry.id) {
                    newEntries.append(entry)
                }
            }

            guard !newEntries.isEmpty else { return true }

            let existingCount = (try? context.fetchCount(FetchDescriptor<DiagnosticLogEntry>())) ?? 0
            let excess = (existingCount + newEntries.count) - cap
            if excess > 0 && existingCount > 0 {
                var pruneDesc = FetchDescriptor<DiagnosticLogEntry>(
                    sortBy: [SortDescriptor(\.timestamp, order: .forward)]
                )
                pruneDesc.fetchLimit = min(excess, existingCount)
                if let overflow = try? context.fetch(pruneDesc) {
                    for stale in overflow {
                        context.delete(stale)
                    }
                }
            }

            for entry in newEntries {
                let model = DiagnosticLogEntry(
                    id: entry.id,
                    timestamp: entry.timestamp,
                    severityRaw: entry.severity.rawValue,
                    categoryRaw: entry.category.rawValue,
                    message: entry.message,
                    detail: entry.detail
                )
                context.insert(model)
            }

            if let shouldCommit, !shouldCommit() {
                context.rollback()
                return false
            }
            return commitOrRollback(context: context, operation: "appendDiagnosticLogs", telemetry: &telemetry)
        }

        if let commitLock {
            return commitLock.withLock {
                executeAppend(telemetry: &telemetry)
            }
        }
        return executeAppend(telemetry: &telemetry)
    }

    internal static func fetchDiagnosticLogs(limit: Int, in context: ModelContext) -> [DiagnosticLogSnapshot] {
        var desc = FetchDescriptor<DiagnosticLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    @discardableResult
    internal static func clearDiagnosticLogs(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard let rows = try? context.fetch(FetchDescriptor<DiagnosticLogEntry>()), !rows.isEmpty else {
            return true
        }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "clearDiagnosticLogs", telemetry: &telemetry)
    }

    // MARK: - Trap Lifecycle Logs (Monotonic + Single-Commit 300-Row Ring Buffer)

    internal static func trapStateRank(_ raw: String) -> Int {
        switch TrapLifecycleState(rawValue: raw) {
        case .trigger: return 0
        case .active: return 1
        case .returned: return 2
        case .invalid: return 3
        case nil: return 0
        }
    }

    internal static func trapOutcomeRank(_ raw: String) -> Int {
        switch TrapRespectOutcome(rawValue: raw) {
        case .pending: return 0
        case .respected: return 2
        case .invalidated: return 3
        case nil: return 0
        }
    }

    @discardableResult
    internal static func upsertTrapLogs(
        _ inputs: [TrapLogUpsertInput],
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard !inputs.isEmpty else { return true }
        let cap = ConfluenceDataStore.maxStoredTraps

        var existingRowsByKey: [String: TrapLogEntry] = [:]
        var updatedKeys: Set<String> = []
        var newEntriesByKey: [String: TrapLogEntry] = [:]
        var newEntryOrder: [String] = []

        for input in inputs {
            let trap = input.trap
            let timeframe = input.timeframe
            let candles = input.candles
            let key = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"

            let triggeredEpoch = trap.triggerEpochSeconds
            let barLag = candles.isEmpty ? 0 : max(0, (candles.count - 1) - trap.triggerBarIndex)
            let isBackfilled = barLag > 1

            func candleCloseDate(at idx: Int?) -> Date? {
                guard let i = idx, i >= 0, i < candles.count else { return nil }
                return Date(timeIntervalSince1970: candles[i].closeTimeEpochSeconds)
            }

            let activatedDate: Date? = {
                guard trap.state != .trigger else { return nil }
                return candleCloseDate(at: trap.triggerBarIndex + 1)
                    ?? Date(timeIntervalSince1970: triggeredEpoch + timeframe.seconds)
            }()
            let returnedDate: Date? = {
                guard trap.state == .returned || trap.returnedAtBarIndex != nil else { return nil }
                let raw = candleCloseDate(at: trap.returnedAtBarIndex)
                    ?? Date(timeIntervalSince1970: triggeredEpoch + 2.0 * timeframe.seconds)
                if let act = activatedDate, raw <= act {
                    return act.addingTimeInterval(timeframe.seconds)
                }
                return raw
            }()
            let invalidatedDate: Date? = {
                guard trap.state == .invalid || trap.invalidatedAtBarIndex != nil else { return nil }
                let raw = candleCloseDate(at: trap.invalidatedAtBarIndex)
                    ?? Date(timeIntervalSince1970: min(trap.expiresAtEpochSeconds, triggeredEpoch + 2.0 * timeframe.seconds))
                if let act = activatedDate, raw < act {
                    return act
                }
                return raw
            }()

            let existing: TrapLogEntry?
            if let cached = existingRowsByKey[key] {
                existing = cached
            } else if let pending = newEntriesByKey[key] {
                existing = pending
            } else {
                let desc = FetchDescriptor<TrapLogEntry>(
                    predicate: #Predicate { $0.trapKey == key }
                )
                if let fetched = try? context.fetch(desc).first {
                    existingRowsByKey[key] = fetched
                    existing = fetched
                } else {
                    existing = nil
                }
            }

            if let existing {
                if existingRowsByKey[key] != nil {
                    updatedKeys.insert(key)
                }
                let stateIsInvalid = existing.currentStateRaw == TrapLifecycleState.invalid.rawValue
                let outcomeIsInvalidated = existing.postTrapOutcomeRaw == TrapRespectOutcome.invalidated.rawValue
                let anyInvalidated = stateIsInvalid || outcomeIsInvalidated

                if !stateIsInvalid {
                    let allowStateAdvance = (!outcomeIsInvalidated || trap.state == .invalid)
                        && trapStateRank(trap.state.rawValue) > trapStateRank(existing.currentStateRaw)
                    if allowStateAdvance {
                        existing.currentStateRaw = trap.state.rawValue
                    }
                }
                if existing.activatedAt == nil, let act = activatedDate {
                    existing.activatedAt = act
                }
                if !anyInvalidated, existing.returnedAt == nil, let ret = returnedDate {
                    if let act = existing.activatedAt, ret <= act {
                        existing.returnedAt = act.addingTimeInterval(timeframe.seconds)
                    } else {
                        existing.returnedAt = ret
                    }
                }
                if existing.invalidatedAt == nil, let inv = invalidatedDate {
                    existing.invalidatedAt = inv
                }
                let resolvedOutcome: TrapRespectOutcome? = input.postTrapOutcome ?? (trap.state == .invalid ? .invalidated : nil)
                if let outcome = resolvedOutcome, !outcomeIsInvalidated {
                    let isStateInvalidNow = existing.currentStateRaw == TrapLifecycleState.invalid.rawValue
                    let allowOutcomeAdvance = (!isStateInvalidNow || outcome == .invalidated)
                        && trapOutcomeRank(outcome.rawValue) > trapOutcomeRank(existing.postTrapOutcomeRaw)
                    if allowOutcomeAdvance {
                        existing.postTrapOutcomeRaw = outcome.rawValue
                    }
                }
            } else {
                let initialOutcome: TrapRespectOutcome = input.postTrapOutcome ?? (trap.state == .invalid ? .invalidated : .pending)
                let entry = TrapLogEntry(
                    trapKey: key,
                    symbol: trap.symbol,
                    timeframeRaw: timeframe.rawValue,
                    directionRaw: trap.direction.rawValue,
                    triggerKindRaw: trap.triggerKind.rawValue,
                    priceLevel: trap.level,
                    positioningContext: input.positioningContext,
                    triggeredAt: Date(timeIntervalSince1970: triggeredEpoch),
                    activatedAt: activatedDate,
                    returnedAt: returnedDate,
                    invalidatedAt: invalidatedDate,
                    currentStateRaw: trap.state.rawValue,
                    postTrapOutcomeRaw: initialOutcome.rawValue,
                    isBackfilled: isBackfilled
                )
                newEntriesByKey[key] = entry
                newEntryOrder.append(key)
            }
        }

        var entriesToInsert = newEntryOrder.compactMap { newEntriesByKey[$0] }
        if entriesToInsert.count > cap {
            entriesToInsert = Array(entriesToInsert.sorted { $0.triggeredAt > $1.triggeredAt }.prefix(cap))
        }

        if !entriesToInsert.isEmpty {
            let existingCount = (try? context.fetchCount(FetchDescriptor<TrapLogEntry>())) ?? 0
            let excess = (existingCount + entriesToInsert.count) - cap
            if excess > 0 && existingCount > 0 {
                var pruneDesc = FetchDescriptor<TrapLogEntry>(
                    sortBy: [SortDescriptor(\.triggeredAt, order: .forward)]
                )
                pruneDesc.fetchLimit = min(existingCount, excess + updatedKeys.count)
                if let candidates = try? context.fetch(pruneDesc) {
                    var remainingToDelete = excess
                    for stale in candidates where remainingToDelete > 0 {
                        if updatedKeys.contains(stale.trapKey) { continue }
                        context.delete(stale)
                        remainingToDelete -= 1
                    }
                }
            }
            for entry in entriesToInsert {
                context.insert(entry)
            }
        }

        return commitOrRollback(context: context, operation: "upsertTrapLogs", telemetry: &telemetry)
    }

    @discardableResult
    internal static func invalidateTrapLog(
        trapKey: String,
        at epochSeconds: TimeInterval,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<TrapLogEntry>(
            predicate: #Predicate { $0.trapKey == trapKey }
        )
        guard let existing = try? context.fetch(desc).first else { return true }
        existing.currentStateRaw = TrapLifecycleState.invalid.rawValue
        existing.postTrapOutcomeRaw = TrapRespectOutcome.invalidated.rawValue
        let invDate = Date(timeIntervalSince1970: epochSeconds)
        if let act = existing.activatedAt, invDate < act {
            existing.invalidatedAt = act
        } else {
            existing.invalidatedAt = existing.invalidatedAt ?? invDate
        }
        return commitOrRollback(context: context, operation: "invalidateTrapLog", telemetry: &telemetry)
    }

    internal static func fetchTrapLogs(limit: Int, in context: ModelContext) -> [TrapLogSnapshot] {
        var desc = FetchDescriptor<TrapLogEntry>(
            sortBy: [SortDescriptor(\.triggeredAt, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    @discardableResult
    internal static func upsertTrapLogSnapshot(
        _ snapshot: TrapLogSnapshot,
        mergeMode: Bool,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let key = snapshot.trapKey
        let desc = FetchDescriptor<TrapLogEntry>(
            predicate: #Predicate { $0.trapKey == key }
        )
        if let existing = try? context.fetch(desc).first {
            if mergeMode {
                let localOutRank = trapOutcomeRank(existing.postTrapOutcomeRaw)
                let candOutRank = trapOutcomeRank(snapshot.postTrapOutcome.rawValue)
                let localStateRank = trapStateRank(existing.currentStateRaw)
                let candStateRank = trapStateRank(snapshot.currentState.rawValue)
                if candOutRank < localOutRank || candStateRank < localStateRank {
                    return false
                }
                if candOutRank > localOutRank {
                    existing.postTrapOutcomeRaw = snapshot.postTrapOutcome.rawValue
                }
                if candStateRank > localStateRank {
                    existing.currentStateRaw = snapshot.currentState.rawValue
                }
                if existing.activatedAt == nil { existing.activatedAt = snapshot.activatedAt }
                if existing.returnedAt == nil { existing.returnedAt = snapshot.returnedAt }
                if existing.invalidatedAt == nil { existing.invalidatedAt = snapshot.invalidatedAt }
                return commitOrRollback(context: context, operation: "upsertTrapLogSnapshot", telemetry: &telemetry)
            }
            existing.symbol = snapshot.symbol
            existing.timeframeRaw = snapshot.timeframe.rawValue
            existing.directionRaw = snapshot.direction.rawValue
            existing.triggerKindRaw = snapshot.triggerKind.rawValue
            existing.priceLevel = snapshot.priceLevel
            existing.positioningContext = snapshot.positioningContext
            existing.triggeredAt = snapshot.triggeredAt
            existing.activatedAt = snapshot.activatedAt
            existing.returnedAt = snapshot.returnedAt
            existing.invalidatedAt = snapshot.invalidatedAt
            existing.currentStateRaw = snapshot.currentState.rawValue
            existing.postTrapOutcomeRaw = snapshot.postTrapOutcome.rawValue
            existing.isBackfilled = snapshot.isBackfilled
            return commitOrRollback(context: context, operation: "upsertTrapLogSnapshot", telemetry: &telemetry)
        }
        let row = TrapLogEntry(
            trapKey: snapshot.trapKey,
            symbol: snapshot.symbol,
            timeframeRaw: snapshot.timeframe.rawValue,
            directionRaw: snapshot.direction.rawValue,
            triggerKindRaw: snapshot.triggerKind.rawValue,
            priceLevel: snapshot.priceLevel,
            positioningContext: snapshot.positioningContext,
            triggeredAt: snapshot.triggeredAt,
            activatedAt: snapshot.activatedAt,
            returnedAt: snapshot.returnedAt,
            invalidatedAt: snapshot.invalidatedAt,
            currentStateRaw: snapshot.currentState.rawValue,
            postTrapOutcomeRaw: snapshot.postTrapOutcome.rawValue,
            isBackfilled: snapshot.isBackfilled
        )
        context.insert(row)
        return commitOrRollback(context: context, operation: "upsertTrapLogSnapshot", telemetry: &telemetry)
    }

    // MARK: - Trade Replay Candle Cache (Single-Commit 200-Row Ring Buffer)

    private static func stageReplayCandleSavesNoSave(
        _ inputs: [ReplayCandleSaveInput],
        in context: ModelContext,
        encoder: JSONEncoder
    ) {
        guard !inputs.isEmpty else { return }
        let cap = ConfluenceDataStore.maxReplayCaches

        var dedupOrder: [String] = []
        var latestByFP: [String: (ReplayCandleSaveInput, Data)] = [:]
        for input in inputs {
            let merged = ConfluenceDataStore.deduplicateAndSortCandles(input.candles)
            guard !merged.isEmpty, let encoded = try? encoder.encode(merged) else { continue }
            if latestByFP[input.fingerprint] == nil {
                dedupOrder.append(input.fingerprint)
            }
            latestByFP[input.fingerprint] = (input, encoded)
        }
        guard !dedupOrder.isEmpty else { return }

        var updatedFPs: Set<String> = []
        var newRows: [TradeReplayCandleCache] = []
        let now = Date()

        for fp in dedupOrder {
            guard let (input, encoded) = latestByFP[fp] else { continue }
            let desc = FetchDescriptor<TradeReplayCandleCache>(
                predicate: #Predicate { $0.fingerprint == fp }
            )
            if let existing = try? context.fetch(desc).first {
                existing.candlesJSON = encoded
                existing.providerName = input.providerName
                existing.updatedAt = now
                updatedFPs.insert(fp)
            } else {
                newRows.append(TradeReplayCandleCache(
                    fingerprint: fp,
                    symbol: input.symbol,
                    timeframeRaw: input.timeframe.rawValue,
                    providerName: input.providerName,
                    candlesJSON: encoded,
                    updatedAt: now
                ))
            }
        }

        if newRows.count > cap {
            newRows = Array(newRows.suffix(cap))
        }

        if !newRows.isEmpty {
            let existingCount = (try? context.fetchCount(FetchDescriptor<TradeReplayCandleCache>())) ?? 0
            let excess = (existingCount + newRows.count) - cap
            if excess > 0 && existingCount > 0 {
                var pruneDesc = FetchDescriptor<TradeReplayCandleCache>(
                    sortBy: [SortDescriptor(\.updatedAt, order: .forward)]
                )
                pruneDesc.fetchLimit = min(existingCount, excess + updatedFPs.count)
                if let candidates = try? context.fetch(pruneDesc) {
                    var remainingToDelete = excess
                    for stale in candidates where remainingToDelete > 0 {
                        if updatedFPs.contains(stale.fingerprint) { continue }
                        context.delete(stale)
                        remainingToDelete -= 1
                    }
                }
            }
            for row in newRows {
                context.insert(row)
            }
        }
    }

    @discardableResult
    internal static func saveReplayCandles(
        _ input: ReplayCandleSaveInput,
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        stageReplayCandleSavesNoSave([input], in: context, encoder: encoder)
        return commitOrRollback(context: context, operation: "saveReplayCandles", telemetry: &telemetry)
    }

    internal static func fetchReplayCandles(
        fingerprint: String,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> ReplayCandlesSnapshot? {
        let desc = FetchDescriptor<TradeReplayCandleCache>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        guard let row = try? context.fetch(desc).first,
              let decoded = try? decoder.decode([Candle].self, from: row.candlesJSON),
              !decoded.isEmpty
        else { return nil }
        return ReplayCandlesSnapshot(
            candles: ConfluenceDataStore.deduplicateAndSortCandles(decoded),
            providerName: row.providerName
        )
    }

    // MARK: - Native Crash Logs (Single-Commit 100-Row Ring Buffer)

    @discardableResult
    internal static func saveCrashLog(
        _ snapshot: CrashLogSnapshot,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let targetId = snapshot.id
        let desc = FetchDescriptor<CrashLogEntry>(
            predicate: #Predicate { $0.id == targetId }
        )
        if (try? context.fetch(desc).first) != nil {
            return false
        }

        let cap = ConfluenceDataStore.maxStoredCrashLogs
        let existingCount = (try? context.fetchCount(FetchDescriptor<CrashLogEntry>())) ?? 0
        let excess = (existingCount + 1) - cap
        if excess > 0 && existingCount > 0 {
            var pruneDesc = FetchDescriptor<CrashLogEntry>(
                sortBy: [SortDescriptor(\.timestamp, order: .forward)]
            )
            pruneDesc.fetchLimit = min(excess, existingCount)
            if let overflow = try? context.fetch(pruneDesc) {
                for stale in overflow {
                    context.delete(stale)
                }
            }
        }

        let row = CrashLogEntry(
            id: snapshot.id,
            timestamp: snapshot.timestamp,
            sourceRaw: snapshot.source.rawValue,
            appVersion: snapshot.appVersion,
            appBuild: snapshot.appBuild,
            crashType: snapshot.crashType,
            summary: snapshot.summary,
            stackTrace: snapshot.stackTrace
        )
        context.insert(row)
        return commitOrRollback(context: context, operation: "saveCrashLog", telemetry: &telemetry)
    }

    internal static func fetchCrashLogs(limit: Int, in context: ModelContext) -> [CrashLogSnapshot] {
        var desc = FetchDescriptor<CrashLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    @discardableResult
    internal static func clearCrashLogs(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard let rows = try? context.fetch(FetchDescriptor<CrashLogEntry>()), !rows.isEmpty else {
            return true
        }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "clearCrashLogs", telemetry: &telemetry)
    }

    // MARK: - Legacy Trade Journal (v1.4 Table Retained for Migration, Backup & Lazy CSV Fallback)

    @discardableResult
    internal static func upsertJournalEntry(
        _ snapshot: JournalEntrySnapshot,
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let targetId = snapshot.id
        let stratData = (try? encoder.encode(snapshot.strategyIDs)) ?? Data()
        let tagsData = (try? encoder.encode(snapshot.tags)) ?? Data()
        let desc = FetchDescriptor<JournalEntry>(
            predicate: #Predicate { $0.id == targetId }
        )
        if let existing = try? context.fetch(desc).first {
            existing.signalFingerprint = snapshot.signalFingerprint
            existing.symbol = snapshot.symbol
            existing.marketRaw = snapshot.marketClass.rawValue
            existing.timeframeRaw = snapshot.timeframe.rawValue
            existing.directionRaw = snapshot.direction.rawValue
            existing.plannedEntry = snapshot.plannedEntry
            existing.actualFillPrice = snapshot.actualFillPrice
            existing.stopLoss = snapshot.stopLoss
            existing.tp1 = snapshot.tp1
            existing.tp2 = snapshot.tp2
            existing.exitPrice = snapshot.exitPrice
            existing.positionSizeText = snapshot.positionSizeText
            existing.outcomeRaw = snapshot.outcome.rawValue
            existing.actualRMultiple = snapshot.actualRMultiple
            existing.systemRMultiple = snapshot.systemRMultiple
            existing.strategyIDsJSON = stratData
            existing.tagsJSON = tagsData
            existing.notes = snapshot.notes
            existing.takenAt = snapshot.takenAt
            existing.closedAt = snapshot.closedAt
        } else {
            let row = JournalEntry(
                id: snapshot.id,
                signalFingerprint: snapshot.signalFingerprint,
                symbol: snapshot.symbol,
                marketRaw: snapshot.marketClass.rawValue,
                timeframeRaw: snapshot.timeframe.rawValue,
                directionRaw: snapshot.direction.rawValue,
                plannedEntry: snapshot.plannedEntry,
                actualFillPrice: snapshot.actualFillPrice,
                stopLoss: snapshot.stopLoss,
                tp1: snapshot.tp1,
                tp2: snapshot.tp2,
                exitPrice: snapshot.exitPrice,
                positionSizeText: snapshot.positionSizeText,
                outcomeRaw: snapshot.outcome.rawValue,
                actualRMultiple: snapshot.actualRMultiple,
                systemRMultiple: snapshot.systemRMultiple,
                strategyIDsJSON: stratData,
                tagsJSON: tagsData,
                notes: snapshot.notes,
                takenAt: snapshot.takenAt,
                closedAt: snapshot.closedAt
            )
            context.insert(row)
        }
        return commitOrRollback(context: context, operation: "upsertJournalEntry", telemetry: &telemetry)
    }

    internal static func fetchJournalEntries(
        limit: Int,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [JournalEntrySnapshot] {
        var desc = FetchDescriptor<JournalEntry>(
            sortBy: [SortDescriptor(\.takenAt, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot(decoder: decoder) }
    }

    internal static func journalEntry(
        forSignalFingerprint fp: String,
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> JournalEntrySnapshot? {
        let targetFP: String? = fp
        let desc = FetchDescriptor<JournalEntry>(
            predicate: #Predicate { $0.signalFingerprint == targetFP }
        )
        return (try? context.fetch(desc).first)?.toSnapshot(decoder: decoder)
    }

    @discardableResult
    internal static func deleteJournalEntry(
        id: String,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let desc = FetchDescriptor<JournalEntry>(
            predicate: #Predicate { $0.id == id }
        )
        guard let rows = try? context.fetch(desc), !rows.isEmpty else { return true }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "deleteJournalEntry", telemetry: &telemetry)
    }

    @discardableResult
    internal static func clearJournalEntries(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard let rows = try? context.fetch(FetchDescriptor<JournalEntry>()), !rows.isEmpty else {
            return true
        }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "clearJournalEntries", telemetry: &telemetry)
    }

    // MARK: - Automatic 3-Section Tracked Signal Journal

    internal static func loadTrackedJournalEntries(
        in context: ModelContext,
        decoder: JSONDecoder
    ) -> [TrackedJournalTrade] {
        let desc = FetchDescriptor<TrackedSignalJournalEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return ((try? context.fetch(desc)) ?? []).map { $0.toTrackedTrade(decoder: decoder) }
    }

    @discardableResult
    internal static func upsertTrackedJournalEntries(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool,
        in context: ModelContext,
        encoder: JSONEncoder,
        telemetry: inout PersistenceTelemetry
    ) -> TrackedJournalUpsertResult {
        guard !trades.isEmpty else {
            return TrackedJournalUpsertResult(acceptedIDs: [], violations: [], didSave: true)
        }
        var violations: [String] = []
        var accepted: [TrackedJournalTrade] = []
        accepted.reserveCapacity(trades.count)

        for trade in trades {
            if !allowQuarantinedWrite && !trade.isLookaheadQuarantined,
               let violation = SignalJournalEngine.validateTimestampInvariants(trade) {
                violations.append(violation)
                continue
            }
            accepted.append(trade)
        }
        guard !accepted.isEmpty else {
            return TrackedJournalUpsertResult(acceptedIDs: [], violations: violations, didSave: true)
        }

        if accepted.count <= 25 {
            var seenInBatch: [String: TrackedSignalJournalEntry] = [:]
            for trade in accepted {
                if let cached = seenInBatch[trade.id] {
                    cached.apply(from: trade, encoder: encoder)
                    continue
                }
                let targetId = trade.id
                let desc = FetchDescriptor<TrackedSignalJournalEntry>(
                    predicate: #Predicate { $0.id == targetId }
                )
                if let existing = try? context.fetch(desc).first {
                    existing.apply(from: trade, encoder: encoder)
                    seenInBatch[trade.id] = existing
                } else {
                    let row = TrackedSignalJournalEntry(from: trade, encoder: encoder)
                    context.insert(row)
                    seenInBatch[trade.id] = row
                }
            }
        } else {
            let existingRows = (try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>())) ?? []
            var byId: [String: TrackedSignalJournalEntry] = Dictionary(
                existingRows.map { ($0.id, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            for trade in accepted {
                if let existing = byId[trade.id] {
                    existing.apply(from: trade, encoder: encoder)
                } else {
                    let row = TrackedSignalJournalEntry(from: trade, encoder: encoder)
                    context.insert(row)
                    byId[trade.id] = row
                }
            }
        }

        let didSave = commitOrRollback(context: context, operation: "upsertTrackedJournalEntries", telemetry: &telemetry)
        return TrackedJournalUpsertResult(
            acceptedIDs: didSave ? Set(accepted.map(\.id)) : [],
            violations: violations,
            didSave: didSave
        )
    }

    @discardableResult
    internal static func runLookaheadQuarantineAudit(
        in context: ModelContext,
        encoder: JSONEncoder,
        decoder: JSONDecoder,
        telemetry: inout PersistenceTelemetry
    ) -> Int {
        guard let rows = try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>()), !rows.isEmpty else {
            return 0
        }
        var quarantinedCount = 0
        for row in rows where !row.isLookaheadQuarantined {
            var entry = row.toTrackedTrade(decoder: decoder)
            if let reason = SignalJournalEngine.detectLookaheadQuarantineReason(entry) {
                entry.isLookaheadQuarantined = true
                entry.quarantineReason = reason
                var forensics = entry.resolvedForensicsPayload()
                forensics.quarantineReason = reason
                entry.forensics = forensics
                row.apply(from: entry, encoder: encoder)
                quarantinedCount += 1
            }
        }
        guard quarantinedCount > 0 else { return 0 }
        let didSave = commitOrRollback(context: context, operation: "runLookaheadQuarantineAudit", telemetry: &telemetry)
        return didSave ? quarantinedCount : 0
    }

    /// Prunes closed/expired journal entries keeping the newest `keepingNewest` closed items sorted by
    /// effective closure time (`closedAt ?? lastEvaluatedAt`, tiebreak `createdAt`). Open trades are never pruned.
    @discardableResult
    internal static func pruneClosedJournalEntries(
        keepingNewest limit: Int,
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        let safeLimit = max(0, limit)
        let pendingRaw = JournalTradeStatus.pending.rawValue
        let liveRaw = JournalTradeStatus.live.rawValue
        let trackingRaw = JournalTradeStatus.winTrackingTP2.rawValue
        let closedPredicate = #Predicate<TrackedSignalJournalEntry> {
            $0.statusRaw != pendingRaw &&
            $0.statusRaw != liveRaw &&
            $0.statusRaw != trackingRaw
        }
        let total = (try? context.fetchCount(FetchDescriptor<TrackedSignalJournalEntry>(predicate: closedPredicate))) ?? 0
        guard total > safeLimit else { return true }

        let desc = FetchDescriptor<TrackedSignalJournalEntry>(predicate: closedPredicate)
        guard let closedRows = try? context.fetch(desc), closedRows.count > safeLimit else { return true }

        let sortedOldestFirst = closedRows.sorted { lhs, rhs in
            let lhsClose = lhs.closedAt ?? lhs.lastEvaluatedAt
            let rhsClose = rhs.closedAt ?? rhs.lastEvaluatedAt
            if lhsClose != rhsClose {
                return lhsClose < rhsClose
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt < rhs.createdAt
            }
            return lhs.id < rhs.id
        }
        let deleteCount = closedRows.count - safeLimit
        for stale in sortedOldestFirst.prefix(deleteCount) {
            context.delete(stale)
        }
        return commitOrRollback(context: context, operation: "pruneClosedJournalEntries", telemetry: &telemetry)
    }

    @discardableResult
    internal static func clearTrackedJournalEntries(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        guard let rows = try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>()), !rows.isEmpty else {
            return true
        }
        for r in rows { context.delete(r) }
        return commitOrRollback(context: context, operation: "clearTrackedJournalEntries", telemetry: &telemetry)
    }

    // MARK: - Batch Snapshots, Restore, Reset & Reconciled Calibration Export

    internal static func loadDashboardSnapshot(
        signalLimit: Int,
        ledgerLimit: Int,
        trapLimit: Int,
        notificationLimit: Int,
        in context: ModelContext,
        decoder: JSONDecoder,
        skipLegacySignalScan: Bool
    ) -> PersistedDashboardSnapshot {
        let dismissed = fetchDismissedSignalFingerprints(in: context)
        let feedSignals = fetchSignals(limit: signalLimit, includeDismissed: false, in: context, decoder: decoder)
        let allByFP = fetchSignalsByFingerprint(limit: 500, includeDismissed: true, in: context, decoder: decoder)
        let outcomes = fetchOutcomeRecords(in: context, decoder: decoder, skipLegacySignalScan: skipLegacySignalScan)
        let ledger = fetchTradeLedger(limit: ledgerLimit, in: context, decoder: decoder)
        let traps = fetchTrapLogs(limit: trapLimit, in: context)
        let tracked = loadTrackedJournalEntries(in: context, decoder: decoder)
        let notifications = fetchNotifications(limit: notificationLimit, in: context)
        let unreadCount = unreadNotificationCount(in: context)

        return PersistedDashboardSnapshot(
            dismissedSignalFingerprints: dismissed,
            feedSignals: feedSignals,
            allSignalsByFingerprint: allByFP,
            outcomeRecords: outcomes,
            tradeLedger: ledger,
            trapLogs: traps,
            trackedJournalEntries: tracked,
            notifications: notifications,
            unreadNotificationCount: unreadCount
        )
    }

    internal static func loadBackupExportSnapshot(
        in context: ModelContext,
        decoder: JSONDecoder,
        skipLegacySignalScan: Bool
    ) -> BackupExportDataSnapshot {
        BackupExportDataSnapshot(
            signals: fetchSignals(limit: 0, includeDismissed: true, in: context, decoder: decoder),
            outcomes: fetchOutcomeRecords(in: context, decoder: decoder, skipLegacySignalScan: skipLegacySignalScan),
            tradeLedger: fetchTradeLedger(limit: 0, in: context, decoder: decoder),
            journalEntries: fetchJournalEntries(limit: 0, in: context, decoder: decoder),
            trackedJournalEntries: loadTrackedJournalEntries(in: context, decoder: decoder),
            trapLogs: fetchTrapLogs(limit: 0, in: context)
        )
    }

    internal static func fetchTableCounts(in context: ModelContext) -> PersistenceTableCounts {
        PersistenceTableCounts(
            signals: (try? context.fetchCount(FetchDescriptor<PersistedSignalRecord>())) ?? 0,
            outcomes: (try? context.fetchCount(FetchDescriptor<PersistedOutcomeRecord>())) ?? 0,
            tradeLedger: (try? context.fetchCount(FetchDescriptor<TradeLedgerEntry>())) ?? 0,
            trackedJournal: (try? context.fetchCount(FetchDescriptor<TrackedSignalJournalEntry>())) ?? 0,
            trapLogs: (try? context.fetchCount(FetchDescriptor<TrapLogEntry>())) ?? 0,
            notifications: (try? context.fetchCount(FetchDescriptor<StoredNotificationItem>())) ?? 0,
            diagnosticLogs: (try? context.fetchCount(FetchDescriptor<DiagnosticLogEntry>())) ?? 0,
            crashLogs: (try? context.fetchCount(FetchDescriptor<CrashLogEntry>())) ?? 0,
            replayCaches: (try? context.fetchCount(FetchDescriptor<TradeReplayCandleCache>())) ?? 0
        )
    }

    internal static func mirroredLedgerStatus(for status: SignalOutcomeStatus) -> TradeLedgerStatus {
        switch status {
        case .hitTP2: return .tp2Win
        case .hitTP1: return .tp1Win
        case .hitSL: return .slLoss
        case .expired: return .expired
        case .notFilled: return .notFilled
        case .invalidated: return .invalidated
        case .open: return .open
        case .pending: return .pending
        }
    }

    /// Executes full backup restore (signals, trade ledger, outcomes, legacy journal, tracked journal,
    /// trap logs, and forced lookahead quarantine audit) inside a minimal atomic commit sequence.
    internal static func restoreBackupArchive(
        _ archive: ConfluenceBackupArchive,
        mode: BackupImportMode,
        in context: ModelContext,
        encoder: JSONEncoder,
        decoder: JSONDecoder,
        skipLegacySignalScan: Bool,
        telemetry: inout PersistenceTelemetry
    ) -> BackupRestorePersistenceResult {
        if mode == .replace {
            let wipeTables: [() -> Void] = [
                { ((try? context.fetch(FetchDescriptor<PersistedSignalRecord>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<PersistedOutcomeRecord>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<TradeLedgerEntry>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<TrapLogEntry>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<DiagnosticLogEntry>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<TradeReplayCandleCache>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<JournalEntry>())) ?? []).forEach { context.delete($0) } },
                { ((try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>())) ?? []).forEach { context.delete($0) } }
            ]
            for wipe in wipeTables { wipe() }
            guard commitOrRollback(context: context, operation: "restoreBackupArchive.wipe", telemetry: &telemetry) else {
                return BackupRestorePersistenceResult(
                    signalsImported: 0,
                    outcomesImported: 0,
                    journalImported: 0,
                    trapLogsImported: 0,
                    didSave: false
                )
            }
            clearDiskCaches()
        }

        // Load existing rows once for O(1) lookup and zero duplicate @Attribute(.unique) inserts.
        let existingSignalRows = (try? context.fetch(FetchDescriptor<PersistedSignalRecord>())) ?? []
        var signalRowByFP: [String: PersistedSignalRecord] = Dictionary(
            existingSignalRows.map { ($0.fingerprint, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        let existingLedgerRows = (try? context.fetch(FetchDescriptor<TradeLedgerEntry>())) ?? []
        var ledgerRowByFP: [String: TradeLedgerEntry] = Dictionary(
            existingLedgerRows.map { ($0.fingerprint, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        // Snapshot pre-existing local ledger ranks BEFORE signal upserts seed fresh `.pending` rows
        // and BEFORE Loop 1 upgrades local ledger entries from the archive.
        var preExistingLocalLedgerRankById: [String: Int] = [:]
        var existingLedgerById: [String: TradeLedgerSnapshot] = [:]
        if mode == .merge {
            for row in existingLedgerRows {
                let snap = row.toSnapshot(decoder: decoder)
                let rank = BackupArchiveService.ledgerPrecedence(snap.status)
                preExistingLocalLedgerRankById[snap.fingerprint] = max(preExistingLocalLedgerRankById[snap.fingerprint] ?? -1, rank)
                if existingLedgerById[snap.fingerprint] == nil {
                    existingLedgerById[snap.fingerprint] = snap
                }
            }
        }

        let existingOutcomeRows = (try? context.fetch(FetchDescriptor<PersistedOutcomeRecord>())) ?? []
        var outcomeRowByID: [String: PersistedOutcomeRecord] = Dictionary(
            existingOutcomeRows.map { ($0.signalId, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var existingOutcomesById: [String: SignalOutcomeRecord] = [:]
        if mode == .merge {
            for rec in fetchOutcomeRecords(in: context, decoder: decoder, skipLegacySignalScan: skipLegacySignalScan) {
                existingOutcomesById[rec.signalId] = rec
            }
        }

        // 1. Signals + default ledger seeding
        for sig in archive.signals {
            let fp = sig.fingerprint
            let stratCSV = sig.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ",")
            let signalToPersist: TradeSignal
            if let existing = signalRowByFP[fp] {
                let existingSignal = try? decoder.decode(TradeSignal.self, from: existing.signalJSON)
                let existingGeneratedAt: TimeInterval = {
                    if let gen = existingSignal?.generatedAtEpochSeconds, gen.isFinite, gen > 0 {
                        return gen
                    }
                    let createdTs = existing.createdAt.timeIntervalSince1970
                    return (createdTs.isFinite && createdTs > 0) ? createdTs : sig.generatedAtEpochSeconds
                }()
                signalToPersist = (existingGeneratedAt.isFinite && existingGeneratedAt > 0)
                    ? sig.withGeneratedAt(existingGeneratedAt)
                    : sig
                if let encoded = try? encoder.encode(signalToPersist) {
                    existing.signalJSON = encoded
                    existing.activeStrategyProfileKey = signalToPersist.activeStrategyProfileKey
                    existing.enabledStrategyIDsCSV = stratCSV
                    existing.orderFlowStatus = signalToPersist.orderFlowStatus
                }
            } else {
                signalToPersist = sig
                if let encoded = try? encoder.encode(signalToPersist) {
                    let row = PersistedSignalRecord(
                        fingerprint: fp,
                        symbol: signalToPersist.symbol,
                        directionRaw: signalToPersist.direction.rawValue,
                        categoryRaw: signalToPersist.category.rawValue,
                        createdAt: Date(timeIntervalSince1970: signalToPersist.generatedAtEpochSeconds),
                        signalJSON: encoded,
                        activeStrategyProfileKey: signalToPersist.activeStrategyProfileKey,
                        enabledStrategyIDsCSV: stratCSV,
                        orderFlowStatus: signalToPersist.orderFlowStatus,
                        isDismissedFromFeed: false
                    )
                    context.insert(row)
                    signalRowByFP[fp] = row
                }
            }

            if let lv = signalToPersist.levels,
               signalToPersist.regime != .crisis,
               (signalToPersist.category == .strongSignal || signalToPersist.category == .trapAlert),
               ledgerRowByFP[fp] == nil {
                let stratData = (try? encoder.encode(signalToPersist.alignedStrategies.map(\.id))) ?? Data()
                let entry = TradeLedgerEntry(
                    fingerprint: fp,
                    symbol: signalToPersist.symbol,
                    marketRaw: signalToPersist.marketClass.rawValue,
                    timeframeRaw: signalToPersist.timeframe.rawValue,
                    directionRaw: signalToPersist.direction.rawValue,
                    entryLow: lv.entryLow,
                    entryHigh: lv.entryHigh,
                    entryMid: lv.entryMid,
                    stopLoss: lv.stopLoss,
                    tp1: lv.tp1,
                    tp2: lv.tp2,
                    confidencePercent: signalToPersist.confidencePercent,
                    regimeRaw: signalToPersist.regime.rawValue,
                    killzoneRaw: signalToPersist.killzone.rawValue,
                    dataProvider: signalToPersist.dataProvider,
                    alignedStrategyIDsJSON: stratData,
                    statusRaw: TradeLedgerStatus.pending.rawValue,
                    netRMultiple: 0.0,
                    createdAt: Date(timeIntervalSince1970: signalToPersist.generatedAtEpochSeconds),
                    activeStrategyProfileKey: signalToPersist.activeStrategyProfileKey,
                    enabledStrategyIDsCSV: stratCSV,
                    orderFlowStatus: signalToPersist.orderFlowStatus
                )
                context.insert(entry)
                ledgerRowByFP[fp] = entry
                if mode == .merge, existingLedgerById[fp] == nil {
                    existingLedgerById[fp] = entry.toSnapshot(decoder: decoder)
                }
            }
        }

        // 2. Trade Ledger (monotonic merge guard)
        for ledger in archive.tradeLedger {
            if mode == .merge {
                let candRank = BackupArchiveService.ledgerPrecedence(ledger.status)
                if let local = existingLedgerById[ledger.fingerprint] {
                    let localRank = BackupArchiveService.ledgerPrecedence(local.status)
                    if candRank < localRank { continue }
                    if candRank <= localRank && localRank >= 2 { continue }
                }
                if let localOutcome = existingOutcomesById[ledger.fingerprint] {
                    let localOutcomeRank = BackupArchiveService.outcomePrecedence(localOutcome.status)
                    if candRank < localOutcomeRank { continue }
                    if candRank <= localOutcomeRank && localOutcomeRank >= 2 { continue }
                }
            }
            if let existing = ledgerRowByFP[ledger.fingerprint] {
                existing.statusRaw = ledger.status.rawValue
                existing.netRMultiple = ledger.netRMultiple
                existing.exitedAt = ledger.exitedAt
                if !ledger.activeStrategyProfileKey.isEmpty {
                    existing.activeStrategyProfileKey = ledger.activeStrategyProfileKey
                }
                if !ledger.enabledStrategyIDsCSV.isEmpty {
                    existing.enabledStrategyIDsCSV = ledger.enabledStrategyIDsCSV
                }
                existing.orderFlowStatus = ledger.orderFlowStatus
            } else {
                let stratData = (try? encoder.encode(ledger.alignedStrategyIDs)) ?? Data()
                let entry = TradeLedgerEntry(
                    fingerprint: ledger.fingerprint,
                    symbol: ledger.symbol,
                    marketRaw: ledger.marketClass.rawValue,
                    timeframeRaw: ledger.timeframe.rawValue,
                    directionRaw: ledger.direction.rawValue,
                    entryLow: ledger.entryLow,
                    entryHigh: ledger.entryHigh,
                    entryMid: ledger.entryMid,
                    stopLoss: ledger.stopLoss,
                    tp1: ledger.tp1,
                    tp2: ledger.tp2,
                    confidencePercent: ledger.confidencePercent,
                    regimeRaw: ledger.regime.rawValue,
                    killzoneRaw: ledger.killzone.rawValue,
                    dataProvider: ledger.dataProvider,
                    alignedStrategyIDsJSON: stratData,
                    statusRaw: ledger.status.rawValue,
                    netRMultiple: ledger.netRMultiple,
                    createdAt: ledger.createdAt,
                    exitedAt: ledger.exitedAt,
                    activeStrategyProfileKey: ledger.activeStrategyProfileKey,
                    enabledStrategyIDsCSV: ledger.enabledStrategyIDsCSV,
                    orderFlowStatus: ledger.orderFlowStatus
                )
                context.insert(entry)
                ledgerRowByFP[ledger.fingerprint] = entry
            }
            if mode == .merge {
                existingLedgerById[ledger.fingerprint] = ledger
            }
        }

        // 3. Outcomes (monotonic merge guard + same-archive matching status pairing)
        var acceptedOutcomeCount = 0
        for outcome in archive.outcomes {
            if mode == .merge {
                let candRank = BackupArchiveService.outcomePrecedence(outcome.status)
                let mirroredStatus = mirroredLedgerStatus(for: outcome.status)
                if let localOutcome = existingOutcomesById[outcome.signalId] {
                    let localRank = BackupArchiveService.outcomePrecedence(localOutcome.status)
                    if candRank < localRank { continue }
                    if candRank <= localRank && localRank >= 2 { continue }
                    if candRank == localRank && localOutcome.filledAtEpochSeconds != nil && outcome.filledAtEpochSeconds == nil { continue }
                }
                if let localLedger = existingLedgerById[outcome.signalId] {
                    let localLedgerRank = BackupArchiveService.ledgerPrecedence(localLedger.status)
                    if candRank < localLedgerRank { continue }
                    if candRank <= localLedgerRank && localLedgerRank >= 2 {
                        let preExistingRank = preExistingLocalLedgerRankById[outcome.signalId] ?? -1
                        let isSameArchiveMatchingStatus = (candRank > preExistingRank)
                            && (localLedger.status == mirroredStatus)
                        if !isSameArchiveMatchingStatus {
                            continue
                        }
                    }
                }
            }
            guard let encoded = try? encoder.encode(outcome) else { continue }
            let fp = outcome.signalId
            let resolvedDate = outcome.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? Date()
            if let existingOutcome = outcomeRowByID[fp] {
                existingOutcome.outcomeJSON = encoded
                existingOutcome.resolvedAt = resolvedDate
            } else {
                let row = PersistedOutcomeRecord(signalId: fp, outcomeJSON: encoded, resolvedAt: resolvedDate)
                context.insert(row)
                outcomeRowByID[fp] = row
            }
            if let existingSignal = signalRowByFP[fp] {
                existingSignal.outcomeJSON = encoded
            }
            if let ledgerRow = ledgerRowByFP[fp] {
                ledgerRow.statusRaw = mirroredLedgerStatus(for: outcome.status).rawValue
                ledgerRow.netRMultiple = outcome.rMultiple
                if let ts = outcome.resolvedAtEpochSeconds {
                    ledgerRow.exitedAt = Date(timeIntervalSince1970: ts)
                }
            }
            acceptedOutcomeCount += 1
            if mode == .merge {
                existingOutcomesById[fp] = outcome
                if let localLedger = existingLedgerById[fp] {
                    existingLedgerById[fp] = TradeLedgerSnapshot(
                        fingerprint: localLedger.fingerprint,
                        symbol: localLedger.symbol,
                        marketClass: localLedger.marketClass,
                        timeframe: localLedger.timeframe,
                        direction: localLedger.direction,
                        entryLow: localLedger.entryLow,
                        entryHigh: localLedger.entryHigh,
                        entryMid: localLedger.entryMid,
                        stopLoss: localLedger.stopLoss,
                        tp1: localLedger.tp1,
                        tp2: localLedger.tp2,
                        confidencePercent: localLedger.confidencePercent,
                        regime: localLedger.regime,
                        killzone: localLedger.killzone,
                        dataProvider: localLedger.dataProvider,
                        alignedStrategyIDs: localLedger.alignedStrategyIDs,
                        status: mirroredLedgerStatus(for: outcome.status),
                        netRMultiple: outcome.rMultiple,
                        createdAt: localLedger.createdAt,
                        exitedAt: outcome.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? localLedger.exitedAt,
                        activeStrategyProfileKey: localLedger.activeStrategyProfileKey,
                        enabledStrategyIDsCSV: localLedger.enabledStrategyIDsCSV,
                        orderFlowStatus: localLedger.orderFlowStatus
                    )
                }
            }
        }

        // 4. Legacy Journal Entries
        let existingJournalRows = (try? context.fetch(FetchDescriptor<JournalEntry>())) ?? []
        var journalRowByID: [String: JournalEntry] = Dictionary(
            existingJournalRows.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var existingJournalById: [String: JournalEntrySnapshot] = (mode == .merge)
            ? Dictionary(existingJournalRows.map { ($0.id, $0.toSnapshot(decoder: decoder)) }, uniquingKeysWith: { first, _ in first })
            : [:]
        var acceptedJournalCount = 0
        for entry in archive.journalEntries {
            if mode == .merge, let local = existingJournalById[entry.id] {
                let canAdvanceOpenToResolved = (local.outcome == .open && entry.outcome != .open)
                if !canAdvanceOpenToResolved { continue }
            }
            let stratData = (try? encoder.encode(entry.strategyIDs)) ?? Data()
            let tagsData = (try? encoder.encode(entry.tags)) ?? Data()
            if let existing = journalRowByID[entry.id] {
                existing.signalFingerprint = entry.signalFingerprint
                existing.symbol = entry.symbol
                existing.marketRaw = entry.marketClass.rawValue
                existing.timeframeRaw = entry.timeframe.rawValue
                existing.directionRaw = entry.direction.rawValue
                existing.plannedEntry = entry.plannedEntry
                existing.actualFillPrice = entry.actualFillPrice
                existing.stopLoss = entry.stopLoss
                existing.tp1 = entry.tp1
                existing.tp2 = entry.tp2
                existing.exitPrice = entry.exitPrice
                existing.positionSizeText = entry.positionSizeText
                existing.outcomeRaw = entry.outcome.rawValue
                existing.actualRMultiple = entry.actualRMultiple
                existing.systemRMultiple = entry.systemRMultiple
                existing.strategyIDsJSON = stratData
                existing.tagsJSON = tagsData
                existing.notes = entry.notes
                existing.takenAt = entry.takenAt
                existing.closedAt = entry.closedAt
            } else {
                let row = JournalEntry(
                    id: entry.id,
                    signalFingerprint: entry.signalFingerprint,
                    symbol: entry.symbol,
                    marketRaw: entry.marketClass.rawValue,
                    timeframeRaw: entry.timeframe.rawValue,
                    directionRaw: entry.direction.rawValue,
                    plannedEntry: entry.plannedEntry,
                    actualFillPrice: entry.actualFillPrice,
                    stopLoss: entry.stopLoss,
                    tp1: entry.tp1,
                    tp2: entry.tp2,
                    exitPrice: entry.exitPrice,
                    positionSizeText: entry.positionSizeText,
                    outcomeRaw: entry.outcome.rawValue,
                    actualRMultiple: entry.actualRMultiple,
                    systemRMultiple: entry.systemRMultiple,
                    strategyIDsJSON: stratData,
                    tagsJSON: tagsData,
                    notes: entry.notes,
                    takenAt: entry.takenAt,
                    closedAt: entry.closedAt
                )
                context.insert(row)
                journalRowByID[entry.id] = row
            }
            acceptedJournalCount += 1
            if mode == .merge {
                existingJournalById[entry.id] = entry
            }
        }

        // 5. Tracked Signal Journal Entries + Forced Lookahead Quarantine Audit
        let existingTrackedRows = (try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>())) ?? []
        var trackedRowByID: [String: TrackedSignalJournalEntry] = Dictionary(
            existingTrackedRows.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var existingTrackedById: [String: TrackedJournalTrade] = (mode == .merge)
            ? Dictionary(existingTrackedRows.map { ($0.id, $0.toTrackedTrade(decoder: decoder)) }, uniquingKeysWith: { first, _ in first })
            : [:]
        var acceptedTrackedCount = 0
        for candidate in archive.trackedJournalEntries {
            if mode == .merge, let local = existingTrackedById[candidate.id] {
                if !local.status.isOpen && candidate.status.isOpen { continue }
                if local.isWinLocked && !candidate.isWinLocked { continue }
                if local.isWinLocked && candidate.status == .loss { continue }
                if local.filledAt != nil && candidate.filledAt == nil { continue }
                let localRank = BackupArchiveService.trackedPrecedence(local.status)
                let candRank = BackupArchiveService.trackedPrecedence(candidate.status)
                if candRank < localRank { continue }
                if candRank <= localRank && !local.status.isOpen { continue }
            }
            if !candidate.isLookaheadQuarantined,
               SignalJournalEngine.validateTimestampInvariants(candidate) != nil {
                continue
            }
            if let existing = trackedRowByID[candidate.id] {
                existing.apply(from: candidate, encoder: encoder)
            } else {
                let row = TrackedSignalJournalEntry(from: candidate, encoder: encoder)
                context.insert(row)
                trackedRowByID[candidate.id] = row
            }
            acceptedTrackedCount += 1
            if mode == .merge {
                existingTrackedById[candidate.id] = candidate
            }
        }

        // Always re-run lookahead quarantine audit across all tracked rows in the same commit.
        for row in trackedRowByID.values where !row.isLookaheadQuarantined {
            var trade = row.toTrackedTrade(decoder: decoder)
            if let reason = SignalJournalEngine.detectLookaheadQuarantineReason(trade) {
                trade.isLookaheadQuarantined = true
                trade.quarantineReason = reason
                var forensics = trade.resolvedForensicsPayload()
                forensics.quarantineReason = reason
                trade.forensics = forensics
                row.apply(from: trade, encoder: encoder)
            }
        }

        // 6. Trap Logs (monotonic merge guard)
        let existingTrapRows = (try? context.fetch(FetchDescriptor<TrapLogEntry>())) ?? []
        var trapRowByKey: [String: TrapLogEntry] = Dictionary(
            existingTrapRows.map { ($0.trapKey, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var importedTrapCount = 0
        for snapshot in archive.trapLogs {
            if let existing = trapRowByKey[snapshot.trapKey] {
                if mode == .merge {
                    let localOutRank = trapOutcomeRank(existing.postTrapOutcomeRaw)
                    let candOutRank = trapOutcomeRank(snapshot.postTrapOutcome.rawValue)
                    let localStateRank = trapStateRank(existing.currentStateRaw)
                    let candStateRank = trapStateRank(snapshot.currentState.rawValue)
                    if candOutRank < localOutRank || candStateRank < localStateRank {
                        continue
                    }
                    if candOutRank > localOutRank {
                        existing.postTrapOutcomeRaw = snapshot.postTrapOutcome.rawValue
                    }
                    if candStateRank > localStateRank {
                        existing.currentStateRaw = snapshot.currentState.rawValue
                    }
                    if existing.activatedAt == nil { existing.activatedAt = snapshot.activatedAt }
                    if existing.returnedAt == nil { existing.returnedAt = snapshot.returnedAt }
                    if existing.invalidatedAt == nil { existing.invalidatedAt = snapshot.invalidatedAt }
                } else {
                    existing.symbol = snapshot.symbol
                    existing.timeframeRaw = snapshot.timeframe.rawValue
                    existing.directionRaw = snapshot.direction.rawValue
                    existing.triggerKindRaw = snapshot.triggerKind.rawValue
                    existing.priceLevel = snapshot.priceLevel
                    existing.positioningContext = snapshot.positioningContext
                    existing.triggeredAt = snapshot.triggeredAt
                    existing.activatedAt = snapshot.activatedAt
                    existing.returnedAt = snapshot.returnedAt
                    existing.invalidatedAt = snapshot.invalidatedAt
                    existing.currentStateRaw = snapshot.currentState.rawValue
                    existing.postTrapOutcomeRaw = snapshot.postTrapOutcome.rawValue
                    existing.isBackfilled = snapshot.isBackfilled
                }
                importedTrapCount += 1
            } else {
                let row = TrapLogEntry(
                    trapKey: snapshot.trapKey,
                    symbol: snapshot.symbol,
                    timeframeRaw: snapshot.timeframe.rawValue,
                    directionRaw: snapshot.direction.rawValue,
                    triggerKindRaw: snapshot.triggerKind.rawValue,
                    priceLevel: snapshot.priceLevel,
                    positioningContext: snapshot.positioningContext,
                    triggeredAt: snapshot.triggeredAt,
                    activatedAt: snapshot.activatedAt,
                    returnedAt: snapshot.returnedAt,
                    invalidatedAt: snapshot.invalidatedAt,
                    currentStateRaw: snapshot.currentState.rawValue,
                    postTrapOutcomeRaw: snapshot.postTrapOutcome.rawValue,
                    isBackfilled: snapshot.isBackfilled
                )
                context.insert(row)
                trapRowByKey[snapshot.trapKey] = row
                importedTrapCount += 1
            }
        }

        let didSave = commitOrRollback(context: context, operation: "restoreBackupArchive", telemetry: &telemetry)
        return BackupRestorePersistenceResult(
            signalsImported: didSave ? archive.signals.count : 0,
            outcomesImported: didSave ? acceptedOutcomeCount : 0,
            journalImported: didSave ? (acceptedTrackedCount + acceptedJournalCount) : 0,
            trapLogsImported: didSave ? importedTrapCount : 0,
            didSave: didSave
        )
    }

    @discardableResult
    internal static func resetCalibrationAndHistory(
        in context: ModelContext,
        telemetry: inout PersistenceTelemetry
    ) -> Bool {
        if let rows = try? context.fetch(FetchDescriptor<PersistedSignalRecord>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<PersistedOutcomeRecord>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<TradeLedgerEntry>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<TrapLogEntry>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<DiagnosticLogEntry>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<TradeReplayCandleCache>()) {
            for r in rows { context.delete(r) }
        }
        if let rows = try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>()) {
            for r in rows { context.delete(r) }
        }
        let didSave = commitOrRollback(context: context, operation: "resetCalibrationAndHistory", telemetry: &telemetry)
        clearDiskCaches()
        return didSave
    }

    internal static func clearDiskCaches() {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let targets = [
            "confluence_cftc_cot_cache.json",
            "confluence_ff_calendar_cache.json"
        ]
        for file in targets {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
    }

    internal static func exportCalibrationJSON(
        in context: ModelContext,
        decoder: JSONDecoder,
        skipLegacySignalScan: Bool
    ) -> URL? {
        let signals = fetchSignals(limit: 0, includeDismissed: true, in: context, decoder: decoder)
        let rawOutcomes = fetchOutcomeRecords(in: context, decoder: decoder, skipLegacySignalScan: skipLegacySignalScan)
        let trackedEntries = loadTrackedJournalEntries(in: context, decoder: decoder)
        let reconciledOutcomes = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: rawOutcomes,
            journalEntries: trackedEntries
        )
        let summary = PassiveOutcomeEvaluator.summarize(records: reconciledOutcomes, filter: .headlineFixed)
        let bundle = CalibrationExportBundle(
            exportedAtISO8601: Date.ISO8601FormatStyle().format(Date()),
            appBundleId: "com.bilal.confluence",
            calibrationSummary: summary,
            signals: signals,
            outcomes: reconciledOutcomes
        )
        let exportEncoder = JSONEncoder()
        exportEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let raw = try? exportEncoder.encode(bundle),
              let rawStr = String(data: raw, encoding: .utf8) else { return nil }
        let safe = SecretRedactor.redact(rawStr)
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("Confluence_Calibration_Export.json")
        do {
            try Data(safe.utf8).write(to: tmp, options: .atomic)
            return tmp
        } catch {
            return nil
        }
    }
}

// MARK: - Background @ModelActor Persistence Engine

/// Dedicated background-queue SwiftData actor exposing strictly `Sendable` snapshot DTOs.
/// Always construct via `makeBackground(container:didVerifyOutcomeBackfill:diagnosticClearEpoch:)`
/// so `ModelContext(container)` binds to a private serial background queue rather than `@MainActor`.
@ModelActor
public actor ConfluencePersistenceActor {
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var localTelemetry = PersistenceTelemetry()
    private var sharedTelemetryBox: OSAllocatedUnfairLock<PersistenceTelemetry>?
    private var didVerifyOutcomeBackfill: Bool = false
    private var diagnosticClearEpoch: UInt64 = 0
    private var sharedClearEpochBox: OSAllocatedUnfairLock<UInt64>?
    private var lastSeenSyncWriteGeneration: UInt64 = 0
    private var sharedSyncWriteGenerationBox: OSAllocatedUnfairLock<UInt64>?
    private var sharedDiagnosticCommitLock: NSLock?

    /// Factory guaranteeing `ModelContext(container)` is created off `@MainActor`
    /// so `DefaultSerialModelExecutor` executes on a private background serial queue.
    public static func makeBackground(
        container: ModelContainer,
        didVerifyOutcomeBackfill: Bool = false,
        diagnosticClearEpoch: UInt64 = 0
    ) async -> ConfluencePersistenceActor {
        await Task.detached(priority: .userInitiated) {
            let actor = ConfluencePersistenceActor(modelContainer: container)
            await actor.configure(
                didVerifyOutcomeBackfill: didVerifyOutcomeBackfill,
                diagnosticClearEpoch: diagnosticClearEpoch
            )
            return actor
        }.value
    }

    internal static func makeHostedBackground(
        container: ModelContainer,
        didVerifyOutcomeBackfill: Bool,
        clearEpochBox: OSAllocatedUnfairLock<UInt64>,
        telemetryBox: OSAllocatedUnfairLock<PersistenceTelemetry>,
        syncWriteGenerationBox: OSAllocatedUnfairLock<UInt64>,
        diagnosticCommitLock: NSLock
    ) async -> ConfluencePersistenceActor {
        let initialEpoch = clearEpochBox.withLock { $0 }
        let initialSyncGen = syncWriteGenerationBox.withLock { $0 }
        return await Task.detached(priority: .userInitiated) {
            let actor = ConfluencePersistenceActor(modelContainer: container)
            await actor.configureHosted(
                didVerifyOutcomeBackfill: didVerifyOutcomeBackfill,
                diagnosticClearEpoch: initialEpoch,
                clearEpochBox: clearEpochBox,
                telemetryBox: telemetryBox,
                initialSyncWriteGeneration: initialSyncGen,
                syncWriteGenerationBox: syncWriteGenerationBox,
                diagnosticCommitLock: diagnosticCommitLock
            )
            return actor
        }.value
    }

    public func configure(didVerifyOutcomeBackfill: Bool, diagnosticClearEpoch: UInt64 = 0) {
        modelContext.autosaveEnabled = false
        self.didVerifyOutcomeBackfill = didVerifyOutcomeBackfill
        self.diagnosticClearEpoch = diagnosticClearEpoch
    }

    internal func configureHosted(
        didVerifyOutcomeBackfill: Bool,
        diagnosticClearEpoch: UInt64,
        clearEpochBox: OSAllocatedUnfairLock<UInt64>,
        telemetryBox: OSAllocatedUnfairLock<PersistenceTelemetry>,
        initialSyncWriteGeneration: UInt64,
        syncWriteGenerationBox: OSAllocatedUnfairLock<UInt64>,
        diagnosticCommitLock: NSLock
    ) {
        modelContext.autosaveEnabled = false
        self.didVerifyOutcomeBackfill = didVerifyOutcomeBackfill
        self.diagnosticClearEpoch = diagnosticClearEpoch
        self.sharedClearEpochBox = clearEpochBox
        self.sharedTelemetryBox = telemetryBox
        self.lastSeenSyncWriteGeneration = initialSyncWriteGeneration
        self.sharedSyncWriteGenerationBox = syncWriteGenerationBox
        self.sharedDiagnosticCommitLock = diagnosticCommitLock
    }

    /// Invalidates cached persistent object graphs when `@MainActor` committed a synchronous write,
    /// preserving a single serialized background actor while ensuring subsequent reads/writes see fresh SQLite rows.
    private func syncWithMainActorWritesIfNeeded() {
        guard let box = sharedSyncWriteGenerationBox else { return }
        let current = box.withLock { $0 }
        if current != lastSeenSyncWriteGeneration {
            modelContext.rollback()
            lastSeenSyncWriteGeneration = current
        }
    }

    private func withSyncedRead<T>(_ body: () -> T) -> T {
        syncWithMainActorWritesIfNeeded()
        return body()
    }

    private func withTelemetry<T>(_ body: (inout PersistenceTelemetry) -> T) -> T {
        syncWithMainActorWritesIfNeeded()
        var op = PersistenceTelemetry()
        let result = body(&op)
        if op.failedSaveCount > 0 {
            let recorded = op
            localTelemetry.failedSaveCount += recorded.failedSaveCount
            localTelemetry.lastSaveErrorDescription = recorded.lastSaveErrorDescription
            localTelemetry.lastSaveErrorAt = recorded.lastSaveErrorAt
            sharedTelemetryBox?.withLock { current in
                current.failedSaveCount += recorded.failedSaveCount
                current.lastSaveErrorDescription = recorded.lastSaveErrorDescription
                current.lastSaveErrorAt = recorded.lastSaveErrorAt
            }
        }
        return result
    }

    // MARK: Telemetry

    internal nonisolated static func trapStateRank(_ raw: String) -> Int {
        ConfluencePersistenceOperations.trapStateRank(raw)
    }

    internal nonisolated static func trapOutcomeRank(_ raw: String) -> Int {
        ConfluencePersistenceOperations.trapOutcomeRank(raw)
    }

    public func telemetrySnapshot() -> PersistenceTelemetry {
        sharedTelemetryBox?.withLock { $0 } ?? localTelemetry
    }

    public func fetchTableCounts() -> PersistenceTableCounts {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchTableCounts(in: modelContext)
        }
    }

    public func setDidVerifyOutcomeBackfill(_ verified: Bool) {
        self.didVerifyOutcomeBackfill = verified
    }

    // MARK: Dashboard & Backup Batch Reads

    public func loadDashboardSnapshot(
        signalLimit: Int = 150,
        ledgerLimit: Int = 300,
        trapLimit: Int = 300,
        notificationLimit: Int = ConfluenceDataStore.maxStoredNotifications
    ) -> PersistedDashboardSnapshot {
        withSyncedRead {
            ConfluencePersistenceOperations.loadDashboardSnapshot(
                signalLimit: signalLimit,
                ledgerLimit: ledgerLimit,
                trapLimit: trapLimit,
                notificationLimit: notificationLimit,
                in: modelContext,
                decoder: decoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill
            )
        }
    }

    public func loadBackupExportSnapshot() -> BackupExportDataSnapshot {
        withSyncedRead {
            ConfluencePersistenceOperations.loadBackupExportSnapshot(
                in: modelContext,
                decoder: decoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill
            )
        }
    }

    // MARK: Signals & Outcomes

    @discardableResult
    public func upsertSignal(_ signal: TradeSignal, unDismiss: Bool = false) -> TradeSignal {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertSignal(
                signal,
                unDismiss: unDismiss,
                in: modelContext,
                encoder: encoder,
                decoder: decoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func upsertSignals(_ signals: [TradeSignal], unDismiss: Bool = false) -> [TradeSignal] {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertSignals(
                signals,
                unDismiss: unDismiss,
                in: modelContext,
                encoder: encoder,
                decoder: decoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func updateOutcome(_ outcome: SignalOutcomeRecord) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.updateOutcome(
                outcome,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func updateOutcomesAndReplayCandles(
        outcomes: [SignalOutcomeRecord],
        replaySaves: [ReplayCandleSaveInput]
    ) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.updateOutcomesAndReplayCandles(
                outcomes: outcomes,
                replaySaves: replaySaves,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignal(fingerprint: String) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.dismissSignal(
                fingerprint: fingerprint,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignals(fingerprints: Set<String>) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.dismissSignals(
                fingerprints: fingerprints,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignals(category: SignalCategory) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.dismissSignals(
                category: category,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissAllSignals() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.dismissAllSignals(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    public func fetchDismissedSignalFingerprints() -> Set<String> {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchDismissedSignalFingerprints(in: modelContext)
        }
    }

    public func fetchSignals(limit: Int = 250, includeDismissed: Bool = false) -> [TradeSignal] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchSignals(
                limit: limit,
                includeDismissed: includeDismissed,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    public func fetchAllSignals(includeDismissed: Bool = true) -> [TradeSignal] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchSignals(
                limit: 0,
                includeDismissed: includeDismissed,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    public func fetchSignal(fingerprint: String) -> TradeSignal? {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchSignal(
                fingerprint: fingerprint,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    public func fetchSignalsByFingerprint(limit: Int = 500, includeDismissed: Bool = true) -> [String: TradeSignal] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchSignalsByFingerprint(
                limit: limit,
                includeDismissed: includeDismissed,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    public func fetchOutcomeRecords() -> [SignalOutcomeRecord] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchOutcomeRecords(
                in: modelContext,
                decoder: decoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill
            )
        }
    }

    public func fetchTradeLedger(limit: Int = 300) -> [TradeLedgerSnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchTradeLedger(
                limit: limit,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    @discardableResult
    public func upsertTradeLedgerSnapshot(_ snapshot: TradeLedgerSnapshot) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertTradeLedgerSnapshot(
                snapshot,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    public func recentDeduplicationHistory(limit: Int = 100) -> [DeduplicationHistoryEntry] {
        withSyncedRead {
            ConfluencePersistenceOperations.recentDeduplicationHistory(
                limit: limit,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    @discardableResult
    public func pruneStaleDismissedSignals(olderThanDays: Int = 90) -> Int {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.pruneStaleDismissedSignals(
                olderThanDays: olderThanDays,
                in: modelContext,
                decoder: decoder,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Notifications

    @discardableResult
    public func saveNotification(_ item: NotificationItemSnapshot) -> Bool {
        saveNotifications([item]) > 0
    }

    @discardableResult
    public func saveNotifications(_ items: [NotificationItemSnapshot]) -> Int {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.saveNotifications(
                items,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    public func fetchNotificationInbox(limit: Int = ConfluenceDataStore.maxStoredNotifications) -> NotificationInboxSnapshot {
        withSyncedRead {
            NotificationInboxSnapshot(
                items: ConfluencePersistenceOperations.fetchNotifications(limit: limit, in: modelContext),
                unreadCount: ConfluencePersistenceOperations.unreadNotificationCount(in: modelContext)
            )
        }
    }

    public func fetchNotifications(limit: Int = ConfluenceDataStore.maxStoredNotifications) -> [NotificationItemSnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchNotifications(limit: limit, in: modelContext)
        }
    }

    public func unreadNotificationCount() -> Int {
        withSyncedRead {
            ConfluencePersistenceOperations.unreadNotificationCount(in: modelContext)
        }
    }

    @discardableResult
    public func markNotificationRead(id: String, read: Bool = true) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.markNotificationRead(
                id: id,
                read: read,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func markAllNotificationsRead() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.markAllNotificationsRead(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func deleteNotification(id: String) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.deleteNotification(
                id: id,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func clearAllNotifications() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.clearAllNotifications(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Diagnostic Logs (Batched + Clear-Epoch Guarded)

    @discardableResult
    public func appendDiagnosticLogs(_ entries: [DiagnosticLogSnapshot], epoch: UInt64) -> Bool {
        let capturedClearEpoch = diagnosticClearEpoch
        let clearEpochBox = sharedClearEpochBox
        let isStillValidEpoch: () -> Bool = {
            let activeEpoch = max(capturedClearEpoch, clearEpochBox?.withLock { $0 } ?? 0)
            return epoch >= activeEpoch
        }
        guard isStillValidEpoch() else { return false }
        let commitLock = sharedDiagnosticCommitLock
        return withTelemetry { telemetry in
            ConfluencePersistenceOperations.appendDiagnosticLogs(
                entries,
                in: modelContext,
                telemetry: &telemetry,
                commitLock: commitLock,
                shouldCommit: isStillValidEpoch
            )
        }
    }

    public func fetchDiagnosticLogs(limit: Int = ConfluenceDataStore.maxStoredLogs) -> [DiagnosticLogSnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchDiagnosticLogs(limit: limit, in: modelContext)
        }
    }

    @discardableResult
    public func clearDiagnosticLogs(newEpoch: UInt64) -> Bool {
        if newEpoch > diagnosticClearEpoch {
            diagnosticClearEpoch = newEpoch
        }
        sharedClearEpochBox?.withLock { current in
            if newEpoch > current { current = newEpoch }
        }
        let commitLock = sharedDiagnosticCommitLock
        return withTelemetry { telemetry in
            if let commitLock {
                return commitLock.withLock {
                    modelContext.rollback()
                    return ConfluencePersistenceOperations.clearDiagnosticLogs(
                        in: modelContext,
                        telemetry: &telemetry
                    )
                }
            }
            return ConfluencePersistenceOperations.clearDiagnosticLogs(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Trap Logs

    @discardableResult
    public func upsertTrapLog(_ input: TrapLogUpsertInput) -> Bool {
        upsertTrapLogs([input])
    }

    @discardableResult
    public func upsertTrapLogs(_ inputs: [TrapLogUpsertInput]) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertTrapLogs(
                inputs,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func invalidateTrapLog(trapKey: String, at epochSeconds: TimeInterval) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.invalidateTrapLog(
                trapKey: trapKey,
                at: epochSeconds,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    public func fetchTrapLogs(limit: Int = ConfluenceDataStore.maxStoredTraps) -> [TrapLogSnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchTrapLogs(limit: limit, in: modelContext)
        }
    }

    @discardableResult
    public func upsertTrapLogSnapshot(_ snapshot: TrapLogSnapshot, mergeMode: Bool = false) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertTrapLogSnapshot(
                snapshot,
                mergeMode: mergeMode,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Trade Replay Candles

    @discardableResult
    public func saveReplayCandles(_ input: ReplayCandleSaveInput) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.saveReplayCandles(
                input,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    public func fetchReplayCandles(fingerprint: String) -> ReplayCandlesSnapshot? {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchReplayCandles(
                fingerprint: fingerprint,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    // MARK: Crash Logs

    @discardableResult
    public func saveCrashLog(_ snapshot: CrashLogSnapshot) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.saveCrashLog(
                snapshot,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    public func fetchCrashLogs(limit: Int = ConfluenceDataStore.maxStoredCrashLogs) -> [CrashLogSnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchCrashLogs(limit: limit, in: modelContext)
        }
    }

    @discardableResult
    public func clearCrashLogs() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.clearCrashLogs(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Legacy JournalEntry (Migration & On-Demand Backup/CSV Fallback Only)

    @discardableResult
    public func upsertJournalEntry(_ snapshot: JournalEntrySnapshot) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertJournalEntry(
                snapshot,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    public func fetchJournalEntries(limit: Int = 500) -> [JournalEntrySnapshot] {
        withSyncedRead {
            ConfluencePersistenceOperations.fetchJournalEntries(
                limit: limit,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    public func journalEntry(forSignalFingerprint fp: String) -> JournalEntrySnapshot? {
        withSyncedRead {
            ConfluencePersistenceOperations.journalEntry(
                forSignalFingerprint: fp,
                in: modelContext,
                decoder: decoder
            )
        }
    }

    @discardableResult
    public func deleteJournalEntry(id: String) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.deleteJournalEntry(
                id: id,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func clearJournalEntries() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.clearJournalEntries(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Automatic 3-Section Tracked Signal Journal

    public func loadTrackedJournalEntries() -> [TrackedJournalTrade] {
        withSyncedRead {
            ConfluencePersistenceOperations.loadTrackedJournalEntries(
                in: modelContext,
                decoder: decoder
            )
        }
    }

    @discardableResult
    public func upsertTrackedJournalEntries(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool = false
    ) -> TrackedJournalUpsertResult {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.upsertTrackedJournalEntries(
                trades,
                allowQuarantinedWrite: allowQuarantinedWrite,
                in: modelContext,
                encoder: encoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func runLookaheadQuarantineAudit() -> Int {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.runLookaheadQuarantineAudit(
                in: modelContext,
                encoder: encoder,
                decoder: decoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func pruneClosedJournalEntries(keepingNewest limit: Int = 500) -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.pruneClosedJournalEntries(
                keepingNewest: limit,
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func clearTrackedJournalEntries() -> Bool {
        withTelemetry { telemetry in
            ConfluencePersistenceOperations.clearTrackedJournalEntries(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    // MARK: Backup, Reset & Reconciled Calibration Export

    public func restoreBackupArchive(
        _ archive: ConfluenceBackupArchive,
        mode: BackupImportMode
    ) -> BackupRestorePersistenceResult {
        if mode == .replace {
            let sharedEpoch = sharedClearEpochBox?.withLock { $0 } ?? 0
            if sharedEpoch > diagnosticClearEpoch {
                diagnosticClearEpoch = sharedEpoch
            }
        }
        let commitLock = (mode == .replace) ? sharedDiagnosticCommitLock : nil
        return withTelemetry { telemetry in
            if let commitLock {
                return commitLock.withLock {
                    modelContext.rollback()
                    return ConfluencePersistenceOperations.restoreBackupArchive(
                        archive,
                        mode: mode,
                        in: modelContext,
                        encoder: encoder,
                        decoder: decoder,
                        skipLegacySignalScan: didVerifyOutcomeBackfill,
                        telemetry: &telemetry
                    )
                }
            }
            return ConfluencePersistenceOperations.restoreBackupArchive(
                archive,
                mode: mode,
                in: modelContext,
                encoder: encoder,
                decoder: decoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func resetCalibrationAndHistory() -> Bool {
        let sharedEpoch = sharedClearEpochBox?.withLock { $0 } ?? 0
        if sharedEpoch > diagnosticClearEpoch {
            diagnosticClearEpoch = sharedEpoch
        }
        let commitLock = sharedDiagnosticCommitLock
        return withTelemetry { telemetry in
            if let commitLock {
                return commitLock.withLock {
                    modelContext.rollback()
                    return ConfluencePersistenceOperations.resetCalibrationAndHistory(
                        in: modelContext,
                        telemetry: &telemetry
                    )
                }
            }
            return ConfluencePersistenceOperations.resetCalibrationAndHistory(
                in: modelContext,
                telemetry: &telemetry
            )
        }
    }

    public func exportCalibrationJSON() -> URL? {
        withSyncedRead {
            ConfluencePersistenceOperations.exportCalibrationJSON(
                in: modelContext,
                decoder: decoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill
            )
        }
    }
}
