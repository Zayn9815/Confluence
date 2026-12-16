import Foundation
import SwiftData
import SignalEngine

/// v1.0 persisted signal model — kept top-level and structurally unchanged so existing
/// sideloaded iPhones migrate automatically to additive columns/tables with zero data loss.
@Model
public final class PersistedSignalRecord {
    @Attribute(.unique) public var fingerprint: String
    public var symbol: String
    public var directionRaw: String
    public var categoryRaw: String
    public var createdAt: Date
    public var signalJSON: Data
    public var outcomeJSON: Data?
    public var activeStrategyProfileKey: String = ""
    public var enabledStrategyIDsCSV: String = ""
    public var orderFlowStatus: String = "off"
    public var isDismissedFromFeed: Bool = false

    public init(
        fingerprint: String,
        symbol: String,
        directionRaw: String,
        categoryRaw: String,
        createdAt: Date,
        signalJSON: Data,
        outcomeJSON: Data? = nil,
        activeStrategyProfileKey: String = "",
        enabledStrategyIDsCSV: String = "",
        orderFlowStatus: String = "off",
        isDismissedFromFeed: Bool = false
    ) {
        self.fingerprint = fingerprint
        self.symbol = symbol
        self.directionRaw = directionRaw
        self.categoryRaw = categoryRaw
        self.createdAt = createdAt
        self.signalJSON = signalJSON
        self.outcomeJSON = outcomeJSON
        self.activeStrategyProfileKey = activeStrategyProfileKey
        self.enabledStrategyIDsCSV = enabledStrategyIDsCSV
        self.orderFlowStatus = orderFlowStatus
        self.isDismissedFromFeed = isDismissedFromFeed
    }
}

public struct CalibrationExportBundle: Codable, Sendable {
    public let exportedAtISO8601: String
    public let appBundleId: String
    public let calibrationSummary: CalibrationSummary
    public let signals: [TradeSignal]
    public let outcomes: [SignalOutcomeRecord]
}

@MainActor
public final class ConfluenceDataStore {
    public static let maxStoredNotifications = 250
    public static let maxStoredLogs = 500
    public static let maxStoredTraps = 300
    public static let maxStoredCrashLogs = 100

    public let container: ModelContainer
    private let context: ModelContext
    public private(set) var didQuarantineCorruptStore: Bool = false

    public init(inMemory: Bool = false, customStoreURL: URL? = nil) {
        let schema = Schema([
            PersistedSignalRecord.self,
            StoredNotificationItem.self,
            DiagnosticLogEntry.self,
            TrapLogEntry.self,
            TradeLedgerEntry.self,
            TradeReplayCandleCache.self,
            PersistedOutcomeRecord.self,
            CrashLogEntry.self,
            JournalEntry.self,
            DemoWalletRecord.self,
            DemoPositionRecord.self,
            DemoWalletTransactionRecord.self,
            TrackedSignalJournalEntry.self
        ])

        let config: ModelConfiguration
        if let url = customStoreURL {
            config = ModelConfiguration(schema: schema, url: url)
        } else {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        }

        do {
            self.container = try ModelContainer(for: schema, configurations: [config])
        } catch {
            let nsErr = error as NSError
            let isLikelySchemaOrCorruption =
                nsErr.domain == NSCocoaErrorDomain && (nsErr.code == 134100 || nsErr.code == 134110 || nsErr.code == 134130 || nsErr.code == 134140 || nsErr.code == 259)
                || nsErr.localizedDescription.lowercased().contains("corrupt")
                || nsErr.localizedDescription.lowercased().contains("migration")
                || nsErr.localizedDescription.lowercased().contains("incompatible")

            if !inMemory && (isLikelySchemaOrCorruption || customStoreURL != nil) {
                // Quarantine corrupted/incompatible SQLite trio (.store, -wal, -shm) and recreate a clean store
                Self.quarantineStoreFiles(at: config.url)
                self.didQuarantineCorruptStore = true
                if let recovered = try? ModelContainer(for: schema, configurations: [config]) {
                    self.container = recovered
                } else {
                    self.container = Self.makeSafeInMemoryContainer(schema: schema)
                }
            } else {
                // Transient lock/file-protection error: use safe in-memory fallback without wiping on-disk data
                self.container = Self.makeSafeInMemoryContainer(schema: schema)
            }
        }
        self.context = ModelContext(container)
        backfillPersistedOutcomesIfNeeded(isCustomOrMemory: inMemory || customStoreURL != nil)
    }

    private static func makeSafeInMemoryContainer(schema: Schema) -> ModelContainer {
        let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        if let container = try? ModelContainer(for: schema, configurations: [fallback]) {
            return container
        }
        // Final minimal schema fallback (zero force-try on full store config)
        let minimalSchema = Schema([PersistedSignalRecord.self])
        let minimalConfig = ModelConfiguration(schema: minimalSchema, isStoredInMemoryOnly: true)
        do {
            return try ModelContainer(for: minimalSchema, configurations: [minimalConfig])
        } catch {
            preconditionFailure("Unable to initialize in-memory SwiftData container: \(error)")
        }
    }

    private func backfillPersistedOutcomesIfNeeded(isCustomOrMemory: Bool) {
        let flagKey = "com.bilal.confluence.didBackfillOutcomes.v15"
        if !isCustomOrMemory && UserDefaults.standard.bool(forKey: flagKey) {
            return
        }
        guard let legacyRows = try? context.fetch(FetchDescriptor<PersistedSignalRecord>()) else { return }
        let existingOutcomeIDs: Set<String> = Set(
            ((try? context.fetch(FetchDescriptor<PersistedOutcomeRecord>())) ?? []).map(\.signalId)
        )
        var insertedAny = false
        for row in legacyRows {
            guard let data = row.outcomeJSON,
                  let decoded = try? JSONDecoder().decode(SignalOutcomeRecord.self, from: data),
                  !existingOutcomeIDs.contains(decoded.signalId)
            else { continue }
            let resolvedDate = decoded.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? row.createdAt
            context.insert(PersistedOutcomeRecord(signalId: decoded.signalId, outcomeJSON: data, resolvedAt: resolvedDate))
            insertedAny = true
        }
        if insertedAny {
            try? context.save()
        }
        if !isCustomOrMemory {
            UserDefaults.standard.set(true, forKey: flagKey)
        }
    }

    private static func quarantineStoreFiles(at storeURL: URL) {
        let fm = FileManager.default
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: storeURL.path + suffix)
            if fm.fileExists(atPath: src.path) {
                let dst = URL(fileURLWithPath: storeURL.path + ".quarantine.\(stamp)" + suffix)
                try? fm.moveItem(at: src, to: dst)
            }
        }
    }

    // MARK: - Signals, Soft-Dismiss Feed Removal & Decoupled Outcomes

    @discardableResult
    public func upsertSignal(_ signal: TradeSignal, unDismiss: Bool = false) -> TradeSignal {
        let fp = signal.fingerprint
        let descriptor = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        let stratCSV = signal.matchedStrategyIDs.map(\.rawValue).sorted().joined(separator: ",")
        let signalToPersist: TradeSignal
        if let existing = try? context.fetch(descriptor).first {
            let existingSignal = try? JSONDecoder().decode(TradeSignal.self, from: existing.signalJSON)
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
            guard let encoded = try? JSONEncoder().encode(signalToPersist) else { return signalToPersist }
            existing.signalJSON = encoded
            existing.activeStrategyProfileKey = signalToPersist.activeStrategyProfileKey
            existing.enabledStrategyIDsCSV = stratCSV
            existing.orderFlowStatus = signalToPersist.orderFlowStatus
            if unDismiss {
                existing.isDismissedFromFeed = false
            }
            // Otherwise preserve existing.isDismissedFromFeed so re-scans never resurrect dismissed cards.
        } else {
            signalToPersist = signal
            guard let encoded = try? JSONEncoder().encode(signalToPersist) else { return signalToPersist }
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
        }

        // Also record Strong & Trap setups into the structured Trade Ledger (hard crisis circuit-breaker)
        if let lv = signalToPersist.levels,
           signalToPersist.regime != .crisis,
           (signalToPersist.category == .strongSignal || signalToPersist.category == .trapAlert) {
            upsertTradeLedgerEntry(from: signalToPersist, levels: lv)
        }
        try? context.save()
        return signalToPersist
    }

    public func updateOutcome(_ outcome: SignalOutcomeRecord) {
        let fp = outcome.signalId
        guard let encoded = try? JSONEncoder().encode(outcome) else { return }

        // Persist into decoupled PersistedOutcomeRecord (survives signal card dismissal!)
        let outcomeDesc = FetchDescriptor<PersistedOutcomeRecord>(
            predicate: #Predicate { $0.signalId == fp }
        )
        let resolvedDate = outcome.resolvedAtEpochSeconds.map { Date(timeIntervalSince1970: $0) } ?? Date()
        if let existingOutcome = try? context.fetch(outcomeDesc).first {
            existingOutcome.outcomeJSON = encoded
            existingOutcome.resolvedAt = resolvedDate
        } else {
            context.insert(PersistedOutcomeRecord(signalId: fp, outcomeJSON: encoded, resolvedAt: resolvedDate))
        }

        // Also mirror onto PersistedSignalRecord if still present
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
            switch outcome.status {
            case .hitTP2: ledger.statusRaw = TradeLedgerStatus.tp2Win.rawValue
            case .hitTP1: ledger.statusRaw = TradeLedgerStatus.tp1Win.rawValue
            case .hitSL: ledger.statusRaw = TradeLedgerStatus.slLoss.rawValue
            case .expired: ledger.statusRaw = TradeLedgerStatus.expired.rawValue
            case .notFilled: ledger.statusRaw = TradeLedgerStatus.notFilled.rawValue
            case .invalidated: ledger.statusRaw = TradeLedgerStatus.invalidated.rawValue
            case .open: ledger.statusRaw = TradeLedgerStatus.open.rawValue
            case .pending: ledger.statusRaw = TradeLedgerStatus.pending.rawValue
            }
            ledger.netRMultiple = outcome.rMultiple
            if let ts = outcome.resolvedAtEpochSeconds {
                ledger.exitedAt = Date(timeIntervalSince1970: ts)
            }
        }
        try? context.save()
    }

    /// Soft-dismisses a single signal card from the feed while retaining its SwiftData row so
    /// `PassiveOutcomeEvaluator`, `TradeLedgerEntry`, replay caches, and backups continue resolving it.
    public func dismissSignal(fingerprint: String) {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        if let rows = try? context.fetch(desc), !rows.isEmpty {
            for r in rows { r.isDismissedFromFeed = true }
            try? context.save()
        }
    }

    /// Soft-dismisses a set of signal cards from the feed without freezing unresolved SwiftData outcomes.
    public func dismissSignals(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty else { return }
        if let rows = try? context.fetch(FetchDescriptor<PersistedSignalRecord>()) {
            var changed = false
            for r in rows where fingerprints.contains(r.fingerprint) && !r.isDismissedFromFeed {
                r.isDismissedFromFeed = true
                changed = true
            }
            if changed {
                try? context.save()
            }
        }
    }

    /// Soft-dismisses all signal cards in a specific tab category without freezing unresolved SwiftData outcomes.
    public func dismissSignals(category: SignalCategory) {
        let raw = category.rawValue
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.categoryRaw == raw }
        )
        if let rows = try? context.fetch(desc), !rows.isEmpty {
            for r in rows { r.isDismissedFromFeed = true }
            try? context.save()
        }
    }

    /// Soft-dismisses all signal cards from the Signals feed without freezing unresolved SwiftData outcomes.
    public func dismissAllSignals() {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.isDismissedFromFeed == false }
        )
        if let rows = try? context.fetch(desc), !rows.isEmpty {
            for r in rows { r.isDismissedFromFeed = true }
            try? context.save()
        }
    }

    /// Returns all currently dismissed signal fingerprints (used on startup to avoid re-alerting dismissed cards).
    public func fetchDismissedSignalFingerprints() -> Set<String> {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.isDismissedFromFeed == true }
        )
        let rows = (try? context.fetch(desc)) ?? []
        return Set(rows.map(\.fingerprint))
    }

    /// Soft-dismisses a single signal card from the feed WITHOUT deleting unresolved SwiftData rows or Calibration Stats.
    public func deleteSignal(fingerprint: String) {
        dismissSignal(fingerprint: fingerprint)
    }

    /// Soft-dismisses a selected set of signal cards WITHOUT deleting unresolved SwiftData rows or Calibration Stats.
    public func deleteSignals(fingerprints: Set<String>) {
        dismissSignals(fingerprints: fingerprints)
    }

    /// Soft-dismisses all signal cards in a specific tab category WITHOUT deleting unresolved SwiftData rows.
    public func deleteSignals(category: SignalCategory) {
        dismissSignals(category: category)
    }

    /// Soft-dismisses all signal cards from the Signals feed WITHOUT deleting unresolved SwiftData rows.
    public func deleteAllSignals() {
        dismissAllSignals()
    }

    private func upsertTradeLedgerEntry(from signal: TradeSignal, levels: TradeLevels) {
        let fp = signal.fingerprint
        let desc = FetchDescriptor<TradeLedgerEntry>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        if (try? context.fetch(desc).first) != nil {
            return
        }
        let stratData = (try? JSONEncoder().encode(signal.alignedStrategies.map(\.id))) ?? Data()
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

    public func upsertTradeLedgerSnapshot(_ snapshot: TradeLedgerSnapshot) {
        let fp = snapshot.fingerprint
        let desc = FetchDescriptor<TradeLedgerEntry>(
            predicate: #Predicate { $0.fingerprint == fp }
        )
        let stratData = (try? JSONEncoder().encode(snapshot.alignedStrategyIDs)) ?? Data()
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
            try? context.save()
            return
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
            activeStrategyProfileKey: snapshot.activeStrategyProfileKey,
            enabledStrategyIDsCSV: snapshot.enabledStrategyIDsCSV,
            orderFlowStatus: snapshot.orderFlowStatus
        )
        entry.exitedAt = snapshot.exitedAt
        context.insert(entry)
        try? context.save()
    }

    public func fetchSignals(limit: Int = 250, includeDismissed: Bool = false) -> [TradeSignal] {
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
        return rows.compactMap { try? JSONDecoder().decode(TradeSignal.self, from: $0.signalJSON) }
    }

    public func fetchAllSignals(includeDismissed: Bool = true) -> [TradeSignal] {
        fetchSignals(limit: 0, includeDismissed: includeDismissed)
    }

    public func fetchOutcomeRecords() -> [SignalOutcomeRecord] {
        var bySignalId: [String: SignalOutcomeRecord] = [:]

        // Primary decoupled source (survives signal card dismissal)
        let outcomeDesc = FetchDescriptor<PersistedOutcomeRecord>(
            sortBy: [SortDescriptor(\.resolvedAt, order: .reverse)]
        )
        if let outcomeRows = try? context.fetch(outcomeDesc) {
            for row in outcomeRows {
                if let decoded = try? JSONDecoder().decode(SignalOutcomeRecord.self, from: row.outcomeJSON) {
                    bySignalId[decoded.signalId] = decoded
                }
            }
        }

        // Legacy fallback merge
        let legacyDesc = FetchDescriptor<PersistedSignalRecord>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        if let legacyRows = try? context.fetch(legacyDesc) {
            for row in legacyRows {
                guard let data = row.outcomeJSON,
                      let decoded = try? JSONDecoder().decode(SignalOutcomeRecord.self, from: data),
                      bySignalId[decoded.signalId] == nil
                else { continue }
                bySignalId[decoded.signalId] = decoded
            }
        }

        return bySignalId.values.sorted {
            ($0.resolvedAtEpochSeconds ?? 0) > ($1.resolvedAtEpochSeconds ?? 0)
        }
    }

    public func fetchTradeLedger(limit: Int = 300) -> [TradeLedgerSnapshot] {
        var descriptor = FetchDescriptor<TradeLedgerEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        if limit > 0 {
            descriptor.fetchLimit = limit
        }
        guard let rows = try? context.fetch(descriptor) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    public func recentDeduplicationHistory() -> [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] {
        fetchSignals(limit: 100, includeDismissed: true).map { sig in
            (sig.fingerprint, sig.symbol, sig.direction, sig.generatedAtEpochSeconds)
        }
    }

    // MARK: - Stored Notification Inbox (Latest 250)

    @discardableResult
    public func saveNotification(_ item: NotificationItemSnapshot) -> Bool {
        let targetId = item.id
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.id == targetId }
        )
        if (try? context.fetch(desc).first) != nil {
            return false // Deduplicated
        }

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
        pruneNotificationsIfNeeded()
        try? context.save()
        return true
    }

    public func fetchNotifications(limit: Int = maxStoredNotifications) -> [NotificationItemSnapshot] {
        var desc = FetchDescriptor<StoredNotificationItem>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        desc.fetchLimit = limit
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    public func unreadNotificationCount() -> Int {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.isRead == false }
        )
        return (try? context.fetchCount(desc)) ?? 0
    }

    public func markNotificationRead(id: String, read: Bool = true) {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.id == id }
        )
        if let row = try? context.fetch(desc).first {
            row.isRead = read
            try? context.save()
        }
    }

    public func markAllNotificationsRead() {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.isRead == false }
        )
        if let rows = try? context.fetch(desc) {
            for r in rows { r.isRead = true }
            try? context.save()
        }
    }

    public func deleteNotification(id: String) {
        let desc = FetchDescriptor<StoredNotificationItem>(
            predicate: #Predicate { $0.id == id }
        )
        if let row = try? context.fetch(desc).first {
            context.delete(row)
            try? context.save()
        }
    }

    public func clearAllNotifications() {
        let desc = FetchDescriptor<StoredNotificationItem>()
        if let rows = try? context.fetch(desc) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    private func pruneNotificationsIfNeeded() {
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<StoredNotificationItem>())) ?? 0
        let excess = total - Self.maxStoredNotifications
        guard excess > 0 else { return }
        var desc = FetchDescriptor<StoredNotificationItem>(
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
    }

    // MARK: - Diagnostic Runtime Logs (500-Entry Ring Buffer)

    public func appendDiagnosticLog(_ entry: DiagnosticLogSnapshot) {
        let model = DiagnosticLogEntry(
            id: entry.id,
            timestamp: entry.timestamp,
            severityRaw: entry.severity.rawValue,
            categoryRaw: entry.category.rawValue,
            message: entry.message,
            detail: entry.detail
        )
        context.insert(model)
        pruneLogsIfNeeded()
        try? context.save()
    }

    public func fetchDiagnosticLogs(limit: Int = maxStoredLogs) -> [DiagnosticLogSnapshot] {
        var desc = FetchDescriptor<DiagnosticLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        desc.fetchLimit = limit
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    public func clearDiagnosticLogs() {
        let desc = FetchDescriptor<DiagnosticLogEntry>()
        if let rows = try? context.fetch(desc) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    private func pruneLogsIfNeeded() {
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<DiagnosticLogEntry>())) ?? 0
        let excess = total - Self.maxStoredLogs
        guard excess > 0 else { return }
        var desc = FetchDescriptor<DiagnosticLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
    }

    // MARK: - Trap Lifecycle Logs

    public func upsertTrapLog(
        trap: BehavioralTrap,
        timeframe: Timeframe,
        positioningContext: String,
        candles: [Candle] = [],
        postTrapOutcome: TrapRespectOutcome? = nil
    ) {
        let key = "\(trap.symbol)|\(timeframe.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
        let desc = FetchDescriptor<TrapLogEntry>(
            predicate: #Predicate { $0.trapKey == key }
        )

        let triggeredEpoch = trap.triggerEpochSeconds
        let barLag = candles.isEmpty ? 0 : max(0, (candles.count - 1) - trap.triggerBarIndex)
        let isBackfilled = barLag > 1

        func candleCloseDate(at idx: Int?) -> Date? {
            guard let i = idx, i >= 0, i < candles.count else { return nil }
            return Date(timeIntervalSince1970: candles[i].closeTimeEpochSeconds)
        }

        // Strictly candle-timestamped lifecycle transitions — NEVER wall-clock Date()
        let activatedDate: Date? = {
            guard trap.state != .trigger else { return nil }
            let candidate = candleCloseDate(at: trap.triggerBarIndex + 1)
                ?? Date(timeIntervalSince1970: triggeredEpoch + timeframe.seconds)
            return candidate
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

        if let existing = try? context.fetch(desc).first {
            existing.currentStateRaw = trap.state.rawValue
            if existing.activatedAt == nil, let act = activatedDate { existing.activatedAt = act }
            if existing.returnedAt == nil, let ret = returnedDate {
                if let act = existing.activatedAt, ret <= act {
                    existing.returnedAt = act.addingTimeInterval(timeframe.seconds)
                } else {
                    existing.returnedAt = ret
                }
            }
            if existing.invalidatedAt == nil, let inv = invalidatedDate { existing.invalidatedAt = inv }
            if let outcome = postTrapOutcome {
                // Never downgrade an already-invalidated parent trap back to respected/pending
                if existing.postTrapOutcomeRaw != TrapRespectOutcome.invalidated.rawValue {
                    existing.postTrapOutcomeRaw = outcome.rawValue
                }
            }
        } else {
            let entry = TrapLogEntry(
                trapKey: key,
                symbol: trap.symbol,
                timeframeRaw: timeframe.rawValue,
                directionRaw: trap.direction.rawValue,
                triggerKindRaw: trap.triggerKind.rawValue,
                priceLevel: trap.level,
                positioningContext: positioningContext,
                triggeredAt: Date(timeIntervalSince1970: triggeredEpoch),
                activatedAt: activatedDate,
                returnedAt: returnedDate,
                invalidatedAt: invalidatedDate,
                currentStateRaw: trap.state.rawValue,
                postTrapOutcomeRaw: (postTrapOutcome ?? .pending).rawValue,
                isBackfilled: isBackfilled
            )
            context.insert(entry)
            pruneTrapLogsIfNeeded()
        }
        try? context.save()
    }

    /// Forces a parent `TrapLogEntry` to `.invalid` / `.invalidated` when its linked `TRAP_ALERT` journal trade hits SL.
    public func invalidateTrapLog(trapKey: String, at epochSeconds: TimeInterval) {
        let desc = FetchDescriptor<TrapLogEntry>(
            predicate: #Predicate { $0.trapKey == trapKey }
        )
        guard let existing = try? context.fetch(desc).first else { return }
        existing.currentStateRaw = TrapLifecycleState.invalid.rawValue
        existing.postTrapOutcomeRaw = TrapRespectOutcome.invalidated.rawValue
        let invDate = Date(timeIntervalSince1970: epochSeconds)
        if let act = existing.activatedAt, invDate < act {
            existing.invalidatedAt = act
        } else {
            existing.invalidatedAt = existing.invalidatedAt ?? invDate
        }
        try? context.save()
    }

    public func fetchTrapLogs(limit: Int = maxStoredTraps) -> [TrapLogSnapshot] {
        var desc = FetchDescriptor<TrapLogEntry>(
            sortBy: [SortDescriptor(\.triggeredAt, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    private static func trapStateRank(_ raw: String) -> Int {
        switch TrapLifecycleState(rawValue: raw) {
        case .trigger: return 0
        case .active: return 1
        case .returned: return 2
        case .invalid: return 3
        case nil: return 0
        }
    }

    private static func trapOutcomeRank(_ raw: String) -> Int {
        switch TrapRespectOutcome(rawValue: raw) {
        case .pending: return 0
        case .respected: return 2
        case .invalidated: return 3
        case nil: return 0
        }
    }

    /// Inserts or monotonically updates a `TrapLogEntry` from a v3 backup archive snapshot.
    /// In `mergeMode`, never downgrades `.invalidated` -> `.respected`/`.pending` or regresses lifecycle state.
    @discardableResult
    public func upsertTrapLogSnapshot(_ snapshot: TrapLogSnapshot, mergeMode: Bool = false) -> Bool {
        let key = snapshot.trapKey
        let desc = FetchDescriptor<TrapLogEntry>(
            predicate: #Predicate { $0.trapKey == key }
        )
        if let existing = try? context.fetch(desc).first {
            if mergeMode {
                let localOutRank = Self.trapOutcomeRank(existing.postTrapOutcomeRaw)
                let candOutRank = Self.trapOutcomeRank(snapshot.postTrapOutcome.rawValue)
                let localStateRank = Self.trapStateRank(existing.currentStateRaw)
                let candStateRank = Self.trapStateRank(snapshot.currentState.rawValue)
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
                try? context.save()
                return true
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
            try? context.save()
            return true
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
        try? context.save()
        return true
    }

    private func pruneTrapLogsIfNeeded() {
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<TrapLogEntry>())) ?? 0
        let excess = total - Self.maxStoredTraps
        guard excess > 0 else { return }
        var desc = FetchDescriptor<TrapLogEntry>(
            sortBy: [SortDescriptor(\.triggeredAt, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
    }

    // MARK: - Trade Replay Candle Cache & Signal Lookups

    public static let maxReplayCaches = 200

    public func fetchSignal(fingerprint: String) -> TradeSignal? {
        let desc = FetchDescriptor<PersistedSignalRecord>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        guard let row = try? context.fetch(desc).first else { return nil }
        return try? JSONDecoder().decode(TradeSignal.self, from: row.signalJSON)
    }

    public func fetchSignalsByFingerprint(limit: Int = 500, includeDismissed: Bool = true) -> [String: TradeSignal] {
        let all = fetchSignals(limit: limit, includeDismissed: includeDismissed)
        var map: [String: TradeSignal] = [:]
        map.reserveCapacity(all.count)
        for s in all {
            map[s.fingerprint] = s
        }
        return map
    }

    public func saveReplayCandles(
        fingerprint: String,
        symbol: String,
        timeframe: Timeframe,
        providerName: String,
        candles: [Candle]
    ) {
        let merged = Self.deduplicateAndSortCandles(candles)
        guard !merged.isEmpty, let encoded = try? JSONEncoder().encode(merged) else { return }
        let desc = FetchDescriptor<TradeReplayCandleCache>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        if let existing = try? context.fetch(desc).first {
            existing.candlesJSON = encoded
            existing.providerName = providerName
            existing.updatedAt = Date()
        } else {
            let row = TradeReplayCandleCache(
                fingerprint: fingerprint,
                symbol: symbol,
                timeframeRaw: timeframe.rawValue,
                providerName: providerName,
                candlesJSON: encoded
            )
            context.insert(row)
            pruneReplayCachesIfNeeded()
        }
        try? context.save()
    }

    public func fetchReplayCandles(fingerprint: String) -> (candles: [Candle], providerName: String)? {
        let desc = FetchDescriptor<TradeReplayCandleCache>(
            predicate: #Predicate { $0.fingerprint == fingerprint }
        )
        guard let row = try? context.fetch(desc).first,
              let decoded = try? JSONDecoder().decode([Candle].self, from: row.candlesJSON),
              !decoded.isEmpty
        else { return nil }
        return (Self.deduplicateAndSortCandles(decoded), row.providerName)
    }

    private func pruneReplayCachesIfNeeded() {
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<TradeReplayCandleCache>())) ?? 0
        let excess = total - Self.maxReplayCaches
        guard excess > 0 else { return }
        var desc = FetchDescriptor<TradeReplayCandleCache>(
            sortBy: [SortDescriptor(\.updatedAt, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
    }

    public static func deduplicateAndSortCandles(_ candles: [Candle]) -> [Candle] {
        var byOpen: [Int: Candle] = [:]
        for bar in candles where bar.isClosed {
            let key = Int(bar.openTimeEpochSeconds.rounded())
            byOpen[key] = bar
        }
        return byOpen.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
    }

    // MARK: - Native Crash Logs (Latest 100)

    @discardableResult
    public func saveCrashLog(_ snapshot: CrashLogSnapshot) -> Bool {
        let targetId = snapshot.id
        let desc = FetchDescriptor<CrashLogEntry>(
            predicate: #Predicate { $0.id == targetId }
        )
        if (try? context.fetch(desc).first) != nil {
            return false // Already stored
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
        pruneCrashLogsIfNeeded()
        try? context.save()
        return true
    }

    public func fetchCrashLogs(limit: Int = maxStoredCrashLogs) -> [CrashLogSnapshot] {
        var desc = FetchDescriptor<CrashLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .reverse)]
        )
        desc.fetchLimit = limit
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    public func clearCrashLogs() {
        if let rows = try? context.fetch(FetchDescriptor<CrashLogEntry>()) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    private func pruneCrashLogsIfNeeded() {
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<CrashLogEntry>())) ?? 0
        let excess = total - Self.maxStoredCrashLogs
        guard excess > 0 else { return }
        var desc = FetchDescriptor<CrashLogEntry>(
            sortBy: [SortDescriptor(\.timestamp, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
    }

    // MARK: - Trade Journal (v1.4 Purely Additive 9th Table)

    public func upsertJournalEntry(_ snapshot: JournalEntrySnapshot) {
        let targetId = snapshot.id
        let stratData = (try? JSONEncoder().encode(snapshot.strategyIDs)) ?? Data()
        let tagsData = (try? JSONEncoder().encode(snapshot.tags)) ?? Data()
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
        try? context.save()
    }

    public func fetchJournalEntries(limit: Int = 500) -> [JournalEntrySnapshot] {
        var desc = FetchDescriptor<JournalEntry>(
            sortBy: [SortDescriptor(\.takenAt, order: .reverse)]
        )
        if limit > 0 {
            desc.fetchLimit = limit
        }
        guard let rows = try? context.fetch(desc) else { return [] }
        return rows.map { $0.toSnapshot() }
    }

    public func journalEntry(forSignalFingerprint fp: String) -> JournalEntrySnapshot? {
        let targetFP: String? = fp
        let desc = FetchDescriptor<JournalEntry>(
            predicate: #Predicate { $0.signalFingerprint == targetFP }
        )
        return (try? context.fetch(desc).first)?.toSnapshot()
    }

    public func deleteJournalEntry(id: String) {
        let desc = FetchDescriptor<JournalEntry>(
            predicate: #Predicate { $0.id == id }
        )
        if let rows = try? context.fetch(desc) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    public func clearJournalEntries() {
        if let rows = try? context.fetch(FetchDescriptor<JournalEntry>()) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    // MARK: - Automatic 3-Section Signal Journal (v1.6 Purely Additive)

    public static let quarantineMigrationDefaultsKey = "journal_migration_v2_quarantine_lookahead"

    /// Idempotent lookahead-quarantine migration over persisted `TrackedSignalJournalEntry` rows.
    /// Pass `force: true` (e.g. immediately after restoring a backup archive) to re-audit all rows
    /// regardless of whether the one-time `UserDefaults` migration flag was already set.
    @discardableResult
    public func runLookaheadQuarantineMigrationIfNeeded(
        force: Bool = false,
        defaults: UserDefaults = .standard
    ) -> Int {
        if !force && defaults.bool(forKey: Self.quarantineMigrationDefaultsKey) {
            return 0
        }
        let existing = loadTrackedJournalEntries()
        var toQuarantine: [TrackedJournalTrade] = []
        for var entry in existing where !entry.isLookaheadQuarantined {
            if let reason = SignalJournalEngine.detectLookaheadQuarantineReason(entry) {
                entry.isLookaheadQuarantined = true
                entry.quarantineReason = reason
                var forensics = entry.resolvedForensicsPayload()
                forensics.quarantineReason = reason
                entry.forensics = forensics
                toQuarantine.append(entry)
            }
        }
        if !toQuarantine.isEmpty {
            _ = upsertTrackedJournalEntries(toQuarantine, allowQuarantinedWrite: true)
        }
        if !force {
            defaults.set(true, forKey: Self.quarantineMigrationDefaultsKey)
        }
        return toQuarantine.count
    }

    public func loadTrackedJournalEntries() -> [TrackedJournalTrade] {
        let desc = FetchDescriptor<TrackedSignalJournalEntry>(
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        return ((try? context.fetch(desc)) ?? []).map { $0.toTrackedTrade() }
    }

    @discardableResult
    public func upsertTrackedJournalEntry(
        _ trade: TrackedJournalTrade,
        allowQuarantinedWrite: Bool = false
    ) -> [String] {
        upsertTrackedJournalEntries([trade], allowQuarantinedWrite: allowQuarantinedWrite)
    }

    /// Persists automatic journal trades after enforcing causal timestamp invariants.
    /// Rejects violating writes (unless `allowQuarantinedWrite == true` for the quarantine migration)
    /// and returns violation reason strings for diagnostic accounting.
    @discardableResult
    public func upsertTrackedJournalEntries(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool = false
    ) -> [String] {
        guard !trades.isEmpty else { return [] }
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
        guard !accepted.isEmpty else { return violations }

        if accepted.count <= 25 {
            var seenInBatch: [String: TrackedSignalJournalEntry] = [:]
            for trade in accepted {
                if let cached = seenInBatch[trade.id] {
                    cached.apply(from: trade)
                    continue
                }
                let targetId = trade.id
                let desc = FetchDescriptor<TrackedSignalJournalEntry>(
                    predicate: #Predicate { $0.id == targetId }
                )
                if let existing = try? context.fetch(desc).first {
                    existing.apply(from: trade)
                    seenInBatch[trade.id] = existing
                } else {
                    let row = TrackedSignalJournalEntry(from: trade)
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
                    existing.apply(from: trade)
                } else {
                    let row = TrackedSignalJournalEntry(from: trade)
                    context.insert(row)
                    byId[trade.id] = row
                }
            }
        }
        try? context.save()
        return violations
    }

    /// Prunes closed/expired journal entries keeping the newest `keepingNewest` closed items (open trades are never pruned).
    public func pruneClosedJournalEntries(keepingNewest limit: Int = 500) {
        let safeLimit = max(0, limit)
        let pendingRaw = JournalTradeStatus.pending.rawValue
        let liveRaw = JournalTradeStatus.live.rawValue
        let trackingRaw = JournalTradeStatus.winTrackingTP2.rawValue
        let closedPredicate = #Predicate<TrackedSignalJournalEntry> {
            $0.statusRaw != pendingRaw &&
            $0.statusRaw != liveRaw &&
            $0.statusRaw != trackingRaw
        }
        try? context.save()
        let total = (try? context.fetchCount(FetchDescriptor<TrackedSignalJournalEntry>(predicate: closedPredicate))) ?? 0
        let excess = total - safeLimit
        guard excess > 0 else { return }
        var desc = FetchDescriptor<TrackedSignalJournalEntry>(
            predicate: closedPredicate,
            sortBy: [SortDescriptor(\.createdAt, order: .forward)]
        )
        desc.fetchLimit = excess
        guard let overflow = try? context.fetch(desc), !overflow.isEmpty else { return }
        for stale in overflow {
            context.delete(stale)
        }
        try? context.save()
    }

    public func clearTrackedJournalEntries() {
        if let rows = try? context.fetch(FetchDescriptor<TrackedSignalJournalEntry>()) {
            for r in rows { context.delete(r) }
            try? context.save()
        }
    }

    // MARK: - Reset & Export

    public func resetCalibrationAndHistory() {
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
        try? context.save()
        clearDiskCaches()
    }

    public func clearDiskCaches() {
        guard let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return }
        let targets = [
            "confluence_cftc_cot_cache.json",
            "confluence_ff_calendar_cache.json"
        ]
        for file in targets {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(file))
        }
    }

    public func exportCalibrationJSON() -> URL? {
        let signals = fetchAllSignals(includeDismissed: true)
        let outcomes = fetchOutcomeRecords()
        let summary = PassiveOutcomeEvaluator.summarize(records: outcomes, filter: .headlineFixed)
        let bundle = CalibrationExportBundle(
            exportedAtISO8601: ISO8601DateFormatter().string(from: Date()),
            appBundleId: "com.bilal.confluence",
            calibrationSummary: summary,
            signals: signals,
            outcomes: outcomes
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let raw = try? encoder.encode(bundle),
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
