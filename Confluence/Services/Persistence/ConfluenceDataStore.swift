import Foundation
import os
import SQLite3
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
    public nonisolated static let maxStoredNotifications = 250
    public nonisolated static let maxStoredLogs = 500
    public nonisolated static let maxStoredTraps = 300
    public nonisolated static let maxStoredCrashLogs = 100
    public nonisolated static let maxReplayCaches = 200
    public nonisolated static let diagnosticBatchMaxCount = 20
    public nonisolated static let diagnosticBatchFlushDelaySeconds: TimeInterval = 2.0
    public nonisolated static let quarantineMigrationDefaultsKey = "journal_migration_v2_quarantine_lookahead"

    public let container: ModelContainer
    private let defaults: UserDefaults
    private let syncEncoder = JSONEncoder()
    private let syncDecoder = JSONDecoder()
    private let sharedTelemetry = OSAllocatedUnfairLock<PersistenceTelemetry>(initialState: PersistenceTelemetry())
    private let diagnosticClearEpochBox = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let syncWriteGenerationBox = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    private let diagnosticCommitLock = NSLock()

    public private(set) var didQuarantineCorruptStore: Bool = false
    public private(set) var didVerifyOutcomeBackfill: Bool = false
    public private(set) var isInMemoryFallback: Bool = false
    private let activeStoreURL: URL?

    private var cachedBackgroundActorTask: Task<ConfluencePersistenceActor, Never>?
    private var pendingDiagnosticLogs: [DiagnosticLogSnapshot] = []
    private var inFlightDiagnosticBatch: (epoch: UInt64, logs: [DiagnosticLogSnapshot])?
    private var diagnosticFlushTimerTask: Task<Void, Never>?
    private var activeDiagnosticFlushTask: Task<Void, Never>?
    private var diagnosticFlushGeneration: UInt64 = 0

    public var failedSaveCount: Int {
        sharedTelemetry.withLock { $0.failedSaveCount }
    }

    public var pendingDiagnosticLogCount: Int {
        pendingDiagnosticLogs.count + (inFlightDiagnosticBatch?.logs.count ?? 0)
    }

    public init(
        inMemory: Bool = false,
        customStoreURL: URL? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        let schema = Schema(versionedSchema: ConfluenceSchemaV2_3.self)

        let config: ModelConfiguration
        if let url = customStoreURL {
            config = ModelConfiguration(schema: schema, url: url)
        } else {
            config = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory)
        }

        let isDiskBackedRequested = (customStoreURL != nil) || !inMemory
        do {
            // Open without `migrationPlan:` while `ConfluenceMigrationPlan.stages.isEmpty` so
            // existing unversioned v1.0–v1.6 SQLite stores upgrade via lightweight migration
            // without triggering Core Data staged-migration error 134504.
            self.container = try ModelContainer(for: schema, configurations: [config])
            self.activeStoreURL = isDiskBackedRequested ? config.url : nil
            self.isInMemoryFallback = false
        } catch {
            let isCorruptionOrMigration = Self.isLikelySchemaOrCorruptionError(error)
                || (isDiskBackedRequested && Self.isCorruptSQLiteStoreFile(at: config.url))
            if isDiskBackedRequested && isCorruptionOrMigration {
                // Quarantine corrupted/incompatible SQLite trio (.store, -wal, -shm) and recreate a clean store.
                Self.quarantineStoreFiles(at: config.url)
                self.didQuarantineCorruptStore = true
                if let recovered = try? ModelContainer(for: schema, configurations: [config]) {
                    self.container = recovered
                    self.activeStoreURL = config.url
                    self.isInMemoryFallback = false
                } else {
                    self.container = Self.makeSafeInMemoryContainer(schema: schema)
                    self.activeStoreURL = nil
                    self.isInMemoryFallback = true
                }
            } else {
                // Transient lock/permission/disk-full error: do NOT destroy on-disk user data.
                self.container = Self.makeSafeInMemoryContainer(schema: schema)
                self.activeStoreURL = nil
                self.isInMemoryFallback = isDiskBackedRequested
            }
        }
        backfillPersistedOutcomesIfNeeded(isCustomOrMemory: inMemory || customStoreURL != nil)
    }

    /// Directly probes an on-disk SQLite store file when SwiftData wraps Core Data load failures
    /// inside an opaque `SwiftDataError.loadIssueModelContainer` without preserving `NSUnderlyingErrorKey`.
    /// Returns `true` strictly for invalid SQLite headers or SQLite corruption (`SQLITE_CORRUPT`/`SQLITE_NOTADB`/failed `PRAGMA quick_check`),
    /// and returns `false` on transient lock/permission/missing-file conditions so user data is never destroyed spuriously.
    internal nonisolated static func isCorruptSQLiteStoreFile(at url: URL) -> Bool {
        let path = url.path
        let fm = FileManager.default
        guard fm.fileExists(atPath: path),
              let attrs = try? fm.attributesOfItem(atPath: path),
              let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
              fileSize > 0
        else {
            return false
        }

        // 1. Verify the 16-byte SQLite3 magic header directly (catches truncated/non-SQLite files cleanly).
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        let header: Data
        do {
            header = try handle.read(upToCount: 16) ?? Data()
        } catch {
            return false
        }
        let sqliteMagic = Data("SQLite format 3\0".utf8)
        if header.count < 16 || header != sqliteMagic {
            return true
        }

        // 2. Probe B-tree integrity read-only via SQLite3 (`PRAGMA quick_check(1)`).
        var db: OpaquePointer?
        let openRC = sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil)
        defer {
            if let db {
                _ = sqlite3_close(db)
            }
        }
        if openRC == SQLITE_CORRUPT || openRC == SQLITE_NOTADB {
            return true
        }
        guard openRC == SQLITE_OK, let db else {
            return false
        }

        var stmt: OpaquePointer?
        let prepRC = sqlite3_prepare_v2(db, "PRAGMA quick_check(1);", -1, &stmt, nil)
        defer {
            if let stmt {
                _ = sqlite3_finalize(stmt)
            }
        }
        if prepRC == SQLITE_CORRUPT || prepRC == SQLITE_NOTADB {
            return true
        }
        guard prepRC == SQLITE_OK, let stmt else {
            return false
        }

        let stepRC = sqlite3_step(stmt)
        if stepRC == SQLITE_CORRUPT || stepRC == SQLITE_NOTADB {
            return true
        }
        if stepRC == SQLITE_ROW, let cText = sqlite3_column_text(stmt, 0) {
            let result = String(cString: cText).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return result != "ok"
        }
        return false
    }

    /// Walks underlying and detailed error chains to classify genuine SQLite corruption (`11`/`26`)
    /// or Core Data schema/migration errors while protecting user data on transient lock/permission errors.
    internal nonisolated static func isLikelySchemaOrCorruptionError(_ error: Error) -> Bool {
        let cocoaCorruptionOrMigrationCodes: Set<Int> = [259, 134100, 134110, 134130, 134140, 134504]
        let sqliteCorruptionCodes: Set<Int> = [11, 26]
        let keywords = ["corrupt", "malformed", "not a database", "migration", "incompatible"]

        var queue: [NSError] = [error as NSError]
        var visited: Set<ObjectIdentifier> = []

        while !queue.isEmpty {
            let current = queue.removeFirst()
            guard visited.insert(ObjectIdentifier(current)).inserted else { continue }

            if current.domain == NSCocoaErrorDomain && cocoaCorruptionOrMigrationCodes.contains(current.code) {
                return true
            }
            if current.domain == "NSSQLiteErrorDomain" && sqliteCorruptionCodes.contains(current.code) {
                return true
            }
            if let intCode = current.userInfo["NSSQLiteErrorDomain"] as? Int,
               sqliteCorruptionCodes.contains(intCode) {
                return true
            }
            if let numCode = current.userInfo["NSSQLiteErrorDomain"] as? NSNumber,
               sqliteCorruptionCodes.contains(numCode.intValue) {
                return true
            }

            let descLower = current.localizedDescription.lowercased()
            if keywords.contains(where: { descLower.contains($0) }) {
                return true
            }
            if let failureReason = (current.userInfo[NSLocalizedFailureReasonErrorKey] as? String)?.lowercased(),
               keywords.contains(where: { failureReason.contains($0) }) {
                return true
            }

            if let underlying = current.userInfo[NSUnderlyingErrorKey] as? NSError {
                queue.append(underlying)
            }
            if let detailed = current.userInfo["NSDetailedErrors"] as? [NSError] {
                queue.append(contentsOf: detailed)
            }
            if let multiple = current.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
                queue.append(contentsOf: multiple)
            }
            for child in current.underlyingErrors {
                queue.append(child as NSError)
            }
        }
        return false
    }

    private static func makeSafeInMemoryContainer(schema: Schema) -> ModelContainer {
        let fallback = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true)
        do {
            return try ModelContainer(for: schema, configurations: [fallback])
        } catch {
            preconditionFailure("Unable to initialize full 13-table in-memory SwiftData container: \(error)")
        }
    }

    private func makeSyncContext() -> ModelContext {
        let ctx = ModelContext(container)
        ctx.autosaveEnabled = false
        return ctx
    }

    private func recordSyncTelemetry(_ op: PersistenceTelemetry) {
        guard op.failedSaveCount > 0 else { return }
        sharedTelemetry.withLock { current in
            current.failedSaveCount += op.failedSaveCount
            current.lastSaveErrorDescription = op.lastSaveErrorDescription
            current.lastSaveErrorAt = op.lastSaveErrorAt
        }
    }

    private func withSyncWrite<T>(_ body: (ModelContext, inout PersistenceTelemetry) -> T) -> T {
        let ctx = makeSyncContext()
        var op = PersistenceTelemetry()
        let result = body(ctx, &op)
        recordSyncTelemetry(op)
        syncWriteGenerationBox.withLock { $0 &+= 1 }
        return result
    }

    private func backfillPersistedOutcomesIfNeeded(isCustomOrMemory: Bool) {
        let flagKey = "com.bilal.confluence.didBackfillOutcomes.v15"
        if !isCustomOrMemory && !didQuarantineCorruptStore && defaults.bool(forKey: flagKey) {
            self.didVerifyOutcomeBackfill = true
            return
        }
        let verified = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.backfillPersistedOutcomes(
                in: ctx,
                decoder: syncDecoder,
                telemetry: &telemetry
            )
        }
        self.didVerifyOutcomeBackfill = verified
        if !isCustomOrMemory && verified {
            defaults.set(true, forKey: flagKey)
        }
    }

    private static func quarantineStoreFiles(at storeURL: URL) {
        let fm = FileManager.default
        let stamp = "\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(8))"
        for suffix in ["", "-wal", "-shm"] {
            let src = URL(fileURLWithPath: storeURL.path + suffix)
            if fm.fileExists(atPath: src.path) {
                let dst = URL(fileURLWithPath: storeURL.path + ".quarantine.\(stamp)" + suffix)
                try? fm.moveItem(at: src, to: dst)
            }
        }
    }

    // MARK: - Background @ModelActor Host & Telemetry

    /// Returns the lazily-initialized single long-lived background-queue `@ModelActor` bound off `@MainActor`.
    public func persistenceActor() async -> ConfluencePersistenceActor {
        if let task = cachedBackgroundActorTask {
            return await task.value
        }
        let container = self.container
        let verifiedBackfill = self.didVerifyOutcomeBackfill
        let epochBox = self.diagnosticClearEpochBox
        let telemetryBox = self.sharedTelemetry
        let syncGenBox = self.syncWriteGenerationBox
        let commitLock = self.diagnosticCommitLock
        let task = Task {
            await ConfluencePersistenceActor.makeHostedBackground(
                container: container,
                didVerifyOutcomeBackfill: verifiedBackfill,
                clearEpochBox: epochBox,
                telemetryBox: telemetryBox,
                syncWriteGenerationBox: syncGenBox,
                diagnosticCommitLock: commitLock
            )
        }
        cachedBackgroundActorTask = task
        return await task.value
    }

    private nonisolated static func measureStoreSizeBytes(at storeURL: URL?) -> Int64? {
        guard let storeURL else { return nil }
        let fm = FileManager.default
        var totalBytes: Int64 = 0
        var foundAnyFile = false
        for suffix in ["", "-wal", "-shm"] {
            let path = storeURL.path + suffix
            if fm.fileExists(atPath: path),
               let attrs = try? fm.attributesOfItem(atPath: path),
               let size = (attrs[.size] as? NSNumber)?.int64Value {
                totalBytes += max(0, size)
                foundAnyFile = true
            }
        }
        return foundAnyFile ? totalBytes : nil
    }

    public func fetchTableCountsAsync() async -> PersistenceTableCounts {
        let actor = await persistenceActor()
        return await actor.fetchTableCounts()
    }

    public func persistenceHealthSnapshot() async -> PersistenceHealthSnapshot {
        let telemetry = sharedTelemetry.withLock { $0 }
        let version = ConfluenceSchemaV2_3.versionIdentifier
        let storeURL = self.activeStoreURL
        async let countsTask = fetchTableCountsAsync()
        async let sizeTask: Int64? = Task.detached(priority: .utility) {
            Self.measureStoreSizeBytes(at: storeURL)
        }.value
        let (counts, sizeBytes) = await (countsTask, sizeTask)
        return PersistenceHealthSnapshot(
            didQuarantineCorruptStore: didQuarantineCorruptStore,
            failedSaveCount: telemetry.failedSaveCount,
            lastSaveErrorDescription: telemetry.lastSaveErrorDescription,
            lastSaveErrorAt: telemetry.lastSaveErrorAt,
            didVerifyOutcomeBackfill: didVerifyOutcomeBackfill,
            schemaVersion: "\(version.major).\(version.minor).\(version.patch)",
            storeSizeBytes: sizeBytes,
            isInMemoryFallback: isInMemoryFallback,
            tableCounts: counts
        )
    }

    // MARK: - Async Batch Snapshots (Off-MainActor via @ModelActor)

    public func loadDashboardSnapshotAsync(
        signalLimit: Int = 150,
        ledgerLimit: Int = 300,
        trapLimit: Int = 300,
        notificationLimit: Int = maxStoredNotifications
    ) async -> PersistedDashboardSnapshot {
        let actor = await persistenceActor()
        return await actor.loadDashboardSnapshot(
            signalLimit: signalLimit,
            ledgerLimit: ledgerLimit,
            trapLimit: trapLimit,
            notificationLimit: notificationLimit
        )
    }

    public func loadBackupExportSnapshotAsync() async -> BackupExportDataSnapshot {
        let actor = await persistenceActor()
        return await actor.loadBackupExportSnapshot()
    }

    // MARK: - Signals, Soft-Dismiss Feed Removal & Decoupled Outcomes

    @discardableResult
    public func upsertSignal(_ signal: TradeSignal, unDismiss: Bool = false) -> TradeSignal {
        withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertSignal(
                signal,
                unDismiss: unDismiss,
                in: ctx,
                encoder: syncEncoder,
                decoder: syncDecoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func upsertSignalAsync(_ signal: TradeSignal, unDismiss: Bool = false) async -> TradeSignal {
        let actor = await persistenceActor()
        return await actor.upsertSignal(signal, unDismiss: unDismiss)
    }

    @discardableResult
    public func upsertSignalsAsync(_ signals: [TradeSignal], unDismiss: Bool = false) async -> [TradeSignal] {
        let actor = await persistenceActor()
        return await actor.upsertSignals(signals, unDismiss: unDismiss)
    }

    public func updateOutcome(_ outcome: SignalOutcomeRecord) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.updateOutcome(
                outcome,
                in: ctx,
                encoder: syncEncoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func updateOutcomeAsync(_ outcome: SignalOutcomeRecord) async -> Bool {
        let actor = await persistenceActor()
        return await actor.updateOutcome(outcome)
    }

    @discardableResult
    public func updateOutcomesAndReplayCandlesAsync(
        outcomes: [SignalOutcomeRecord],
        replaySaves: [ReplayCandleSaveInput]
    ) async -> Bool {
        let actor = await persistenceActor()
        return await actor.updateOutcomesAndReplayCandles(outcomes: outcomes, replaySaves: replaySaves)
    }

    /// Soft-dismisses a single signal card from the feed while retaining its SwiftData row so
    /// `PassiveOutcomeEvaluator`, `TradeLedgerEntry`, replay caches, and backups continue resolving it.
    public func dismissSignal(fingerprint: String) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.dismissSignal(
                fingerprint: fingerprint,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignalAsync(fingerprint: String) async -> Bool {
        let actor = await persistenceActor()
        return await actor.dismissSignal(fingerprint: fingerprint)
    }

    /// Soft-dismisses a set of signal cards from the feed without freezing unresolved SwiftData outcomes.
    public func dismissSignals(fingerprints: Set<String>) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.dismissSignals(
                fingerprints: fingerprints,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignalsAsync(fingerprints: Set<String>) async -> Bool {
        let actor = await persistenceActor()
        return await actor.dismissSignals(fingerprints: fingerprints)
    }

    /// Soft-dismisses all signal cards in a specific tab category without freezing unresolved SwiftData outcomes.
    public func dismissSignals(category: SignalCategory) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.dismissSignals(
                category: category,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissSignalsAsync(category: SignalCategory) async -> Bool {
        let actor = await persistenceActor()
        return await actor.dismissSignals(category: category)
    }

    /// Soft-dismisses all signal cards from the Signals feed without freezing unresolved SwiftData outcomes.
    public func dismissAllSignals() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.dismissAllSignals(
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func dismissAllSignalsAsync() async -> Bool {
        let actor = await persistenceActor()
        return await actor.dismissAllSignals()
    }

    /// Returns all currently dismissed signal fingerprints (used on startup to avoid re-alerting dismissed cards).
    public func fetchDismissedSignalFingerprints() -> Set<String> {
        ConfluencePersistenceOperations.fetchDismissedSignalFingerprints(in: makeSyncContext())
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

    public func upsertTradeLedgerSnapshot(_ snapshot: TradeLedgerSnapshot) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertTradeLedgerSnapshot(
                snapshot,
                in: ctx,
                encoder: syncEncoder,
                telemetry: &telemetry
            )
        }
    }

    public func fetchSignals(limit: Int = 250, includeDismissed: Bool = false) -> [TradeSignal] {
        ConfluencePersistenceOperations.fetchSignals(
            limit: limit,
            includeDismissed: includeDismissed,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func fetchSignalsAsync(limit: Int = 250, includeDismissed: Bool = false) async -> [TradeSignal] {
        let actor = await persistenceActor()
        return await actor.fetchSignals(limit: limit, includeDismissed: includeDismissed)
    }

    public func fetchAllSignals(includeDismissed: Bool = true) -> [TradeSignal] {
        fetchSignals(limit: 0, includeDismissed: includeDismissed)
    }

    public func fetchAllSignalsAsync(includeDismissed: Bool = true) async -> [TradeSignal] {
        let actor = await persistenceActor()
        return await actor.fetchAllSignals(includeDismissed: includeDismissed)
    }

    public func fetchOutcomeRecords() -> [SignalOutcomeRecord] {
        ConfluencePersistenceOperations.fetchOutcomeRecords(
            in: makeSyncContext(),
            decoder: syncDecoder,
            skipLegacySignalScan: didVerifyOutcomeBackfill
        )
    }

    public func fetchOutcomeRecordsAsync() async -> [SignalOutcomeRecord] {
        let actor = await persistenceActor()
        return await actor.fetchOutcomeRecords()
    }

    public func fetchTradeLedger(limit: Int = 300) -> [TradeLedgerSnapshot] {
        ConfluencePersistenceOperations.fetchTradeLedger(
            limit: limit,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func fetchTradeLedgerAsync(limit: Int = 300) async -> [TradeLedgerSnapshot] {
        let actor = await persistenceActor()
        return await actor.fetchTradeLedger(limit: limit)
    }

    public func recentDeduplicationHistory() -> [(fingerprint: String, symbol: String, direction: TradeDirection, epochSeconds: TimeInterval)] {
        ConfluencePersistenceOperations.recentDeduplicationHistory(
            limit: 100,
            in: makeSyncContext(),
            decoder: syncDecoder
        ).map { ($0.fingerprint, $0.symbol, $0.direction, $0.epochSeconds) }
    }

    public func recentDeduplicationHistoryAsync(limit: Int = 100) async -> [DeduplicationHistoryEntry] {
        let actor = await persistenceActor()
        return await actor.recentDeduplicationHistory(limit: limit)
    }

    @discardableResult
    public func pruneStaleDismissedSignalsAsync(olderThanDays: Int = 90) async -> Int {
        let actor = await persistenceActor()
        return await actor.pruneStaleDismissedSignals(olderThanDays: olderThanDays)
    }

    // MARK: - Stored Notification Inbox (Latest 250)

    @discardableResult
    public func saveNotification(_ item: NotificationItemSnapshot) -> Bool {
        withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.saveNotifications([item], in: ctx, telemetry: &telemetry) > 0
        }
    }

    @discardableResult
    public func saveNotificationAsync(_ item: NotificationItemSnapshot) async -> Bool {
        let actor = await persistenceActor()
        return await actor.saveNotification(item)
    }

    @discardableResult
    public func saveNotificationsAsync(_ items: [NotificationItemSnapshot]) async -> Int {
        let actor = await persistenceActor()
        return await actor.saveNotifications(items)
    }

    public func fetchNotificationInboxAsync(limit: Int = maxStoredNotifications) async -> NotificationInboxSnapshot {
        let actor = await persistenceActor()
        return await actor.fetchNotificationInbox(limit: limit)
    }

    public func fetchNotifications(limit: Int = maxStoredNotifications) -> [NotificationItemSnapshot] {
        ConfluencePersistenceOperations.fetchNotifications(limit: limit, in: makeSyncContext())
    }

    public func unreadNotificationCount() -> Int {
        ConfluencePersistenceOperations.unreadNotificationCount(in: makeSyncContext())
    }

    public func markNotificationRead(id: String, read: Bool = true) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.markNotificationRead(
                id: id,
                read: read,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func markNotificationReadAsync(id: String, read: Bool = true) async -> Bool {
        let actor = await persistenceActor()
        return await actor.markNotificationRead(id: id, read: read)
    }

    public func markAllNotificationsRead() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.markAllNotificationsRead(in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func markAllNotificationsReadAsync() async -> Bool {
        let actor = await persistenceActor()
        return await actor.markAllNotificationsRead()
    }

    public func deleteNotification(id: String) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.deleteNotification(id: id, in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func deleteNotificationAsync(id: String) async -> Bool {
        let actor = await persistenceActor()
        return await actor.deleteNotification(id: id)
    }

    public func clearAllNotifications() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.clearAllNotifications(in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func clearAllNotificationsAsync() async -> Bool {
        let actor = await persistenceActor()
        return await actor.clearAllNotifications()
    }

    // MARK: - Diagnostic Runtime Logs (Coalesced 2s / 20-Row Batched Ring Buffer)

    private func currentDiagnosticClearEpoch() -> UInt64 {
        diagnosticClearEpochBox.withLock { $0 }
    }

    @discardableResult
    private func bumpDiagnosticClearEpoch() -> UInt64 {
        diagnosticClearEpochBox.withLock { epoch in
            epoch &+= 1
            return epoch
        }
    }

    private func scheduleBackgroundDiagnosticFlush() {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        let prior = activeDiagnosticFlushTask
        diagnosticFlushGeneration &+= 1
        let myGen = diagnosticFlushGeneration
        activeDiagnosticFlushTask = Task { @MainActor [weak self] in
            if let prior {
                await prior.value
            }
            guard let self else { return }
            await self.drainPendingDiagnosticLogsToActor()
            if self.diagnosticFlushGeneration == myGen {
                self.activeDiagnosticFlushTask = nil
            }
        }
    }

    private func drainPendingDiagnosticLogsToActor() async {
        guard !pendingDiagnosticLogs.isEmpty else { return }
        let batch = pendingDiagnosticLogs
        let epoch = currentDiagnosticClearEpoch()
        pendingDiagnosticLogs.removeAll(keepingCapacity: true)
        inFlightDiagnosticBatch = (epoch: epoch, logs: batch)
        let actor = await persistenceActor()
        _ = await actor.appendDiagnosticLogs(batch, epoch: epoch)
        if inFlightDiagnosticBatch?.epoch == epoch {
            inFlightDiagnosticBatch = nil
        }
    }

    /// Buffers a diagnostic log entry for coalesced background persistence (flushes at 20 rows,
    /// after 2.0 seconds, immediately on `.error`, or on explicit `flushDiagnosticLogs*` / fetch).
    public func appendDiagnosticLog(_ entry: DiagnosticLogSnapshot) {
        pendingDiagnosticLogs.append(entry)
        if pendingDiagnosticLogs.count > Self.maxStoredLogs {
            pendingDiagnosticLogs = Array(pendingDiagnosticLogs.suffix(Self.maxStoredLogs))
        }
        if entry.severity == .error || pendingDiagnosticLogs.count >= Self.diagnosticBatchMaxCount {
            scheduleBackgroundDiagnosticFlush()
        } else if diagnosticFlushTimerTask == nil {
            let delayNanoseconds = UInt64(Self.diagnosticBatchFlushDelaySeconds * 1_000_000_000)
            diagnosticFlushTimerTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(nanoseconds: delayNanoseconds)
                } catch {
                    return
                }
                guard let self, !Task.isCancelled else { return }
                self.diagnosticFlushTimerTask = nil
                await self.flushDiagnosticLogsAsync()
            }
        }
    }

    /// Persists an explicit batch of diagnostic logs (along with any pending buffered entries)
    /// in a single transaction + single ring-buffer prune.
    public func appendDiagnosticLogs(_ entries: [DiagnosticLogSnapshot]) {
        guard !entries.isEmpty || !pendingDiagnosticLogs.isEmpty else { return }
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        var combined = pendingDiagnosticLogs
        combined.append(contentsOf: entries)
        pendingDiagnosticLogs.removeAll(keepingCapacity: true)
        if combined.count > Self.maxStoredLogs {
            combined = Array(combined.suffix(Self.maxStoredLogs))
        }
        let commitLock = self.diagnosticCommitLock
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.appendDiagnosticLogs(
                combined,
                in: ctx,
                telemetry: &telemetry,
                commitLock: commitLock
            )
        }
    }

    /// Synchronously drains buffered diagnostic logs into SQLite (for deterministic tests & teardown).
    public func flushDiagnosticLogs() {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        guard !pendingDiagnosticLogs.isEmpty else { return }
        let batch = pendingDiagnosticLogs
        pendingDiagnosticLogs.removeAll(keepingCapacity: true)
        let commitLock = self.diagnosticCommitLock
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.appendDiagnosticLogs(
                batch,
                in: ctx,
                telemetry: &telemetry,
                commitLock: commitLock
            )
        }
    }

    /// Asynchronously flushes all buffered diagnostic logs on the background `@ModelActor`.
    public func flushDiagnosticLogsAsync() async {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        if !pendingDiagnosticLogs.isEmpty {
            scheduleBackgroundDiagnosticFlush()
        }
        while let inFlight = activeDiagnosticFlushTask {
            await inFlight.value
            if !pendingDiagnosticLogs.isEmpty && activeDiagnosticFlushTask == nil {
                scheduleBackgroundDiagnosticFlush()
            }
        }
    }

    public func fetchDiagnosticLogs(limit: Int = maxStoredLogs) -> [DiagnosticLogSnapshot] {
        flushDiagnosticLogs()
        var persisted = ConfluencePersistenceOperations.fetchDiagnosticLogs(
            limit: limit,
            in: makeSyncContext()
        )
        if let inFlight = inFlightDiagnosticBatch, inFlight.epoch == currentDiagnosticClearEpoch() {
            var seenIDs = Set(persisted.map(\.id))
            for item in inFlight.logs where seenIDs.insert(item.id).inserted {
                persisted.append(item)
            }
            persisted.sort { $0.timestamp > $1.timestamp }
            if limit > 0 && persisted.count > limit {
                persisted = Array(persisted.prefix(limit))
            }
        }
        return persisted
    }

    public func fetchDiagnosticLogsAsync(limit: Int = maxStoredLogs) async -> [DiagnosticLogSnapshot] {
        await flushDiagnosticLogsAsync()
        let actor = await persistenceActor()
        return await actor.fetchDiagnosticLogs(limit: limit)
    }

    public func clearDiagnosticLogs() {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        pendingDiagnosticLogs.removeAll(keepingCapacity: false)
        inFlightDiagnosticBatch = nil
        diagnosticCommitLock.withLock {
            _ = bumpDiagnosticClearEpoch()
            _ = withSyncWrite { ctx, telemetry in
                ConfluencePersistenceOperations.clearDiagnosticLogs(in: ctx, telemetry: &telemetry)
            }
        }
    }

    @discardableResult
    public func clearDiagnosticLogsAsync() async -> Bool {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        pendingDiagnosticLogs.removeAll(keepingCapacity: false)
        inFlightDiagnosticBatch = nil
        let newEpoch = bumpDiagnosticClearEpoch()
        if let inFlight = activeDiagnosticFlushTask {
            await inFlight.value
        }
        let actor = await persistenceActor()
        return await actor.clearDiagnosticLogs(newEpoch: newEpoch)
    }

    // MARK: - Trap Lifecycle Logs

    public func upsertTrapLog(
        trap: BehavioralTrap,
        timeframe: Timeframe,
        positioningContext: String,
        candles: [Candle] = [],
        postTrapOutcome: TrapRespectOutcome? = nil
    ) {
        let input = TrapLogUpsertInput(
            trap: trap,
            timeframe: timeframe,
            positioningContext: positioningContext,
            candles: candles,
            postTrapOutcome: postTrapOutcome
        )
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertTrapLogs([input], in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func upsertTrapLogAsync(_ input: TrapLogUpsertInput) async -> Bool {
        let actor = await persistenceActor()
        return await actor.upsertTrapLog(input)
    }

    @discardableResult
    public func upsertTrapLogsAsync(_ inputs: [TrapLogUpsertInput]) async -> Bool {
        let actor = await persistenceActor()
        return await actor.upsertTrapLogs(inputs)
    }

    /// Forces a parent `TrapLogEntry` to `.invalid` / `.invalidated` when its linked `TRAP_ALERT` journal trade hits SL.
    public func invalidateTrapLog(trapKey: String, at epochSeconds: TimeInterval) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.invalidateTrapLog(
                trapKey: trapKey,
                at: epochSeconds,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func invalidateTrapLogAsync(trapKey: String, at epochSeconds: TimeInterval) async -> Bool {
        let actor = await persistenceActor()
        return await actor.invalidateTrapLog(trapKey: trapKey, at: epochSeconds)
    }

    public func fetchTrapLogs(limit: Int = maxStoredTraps) -> [TrapLogSnapshot] {
        ConfluencePersistenceOperations.fetchTrapLogs(limit: limit, in: makeSyncContext())
    }

    public func fetchTrapLogsAsync(limit: Int = maxStoredTraps) async -> [TrapLogSnapshot] {
        let actor = await persistenceActor()
        return await actor.fetchTrapLogs(limit: limit)
    }

    /// Inserts or monotonically updates a `TrapLogEntry` from a v3 backup archive snapshot.
    /// In `mergeMode`, never downgrades `.invalidated` -> `.respected`/`.pending` or regresses lifecycle state.
    @discardableResult
    public func upsertTrapLogSnapshot(_ snapshot: TrapLogSnapshot, mergeMode: Bool = false) -> Bool {
        withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertTrapLogSnapshot(
                snapshot,
                mergeMode: mergeMode,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    // MARK: - Trade Replay Candle Cache & Signal Lookups

    public func fetchSignal(fingerprint: String) -> TradeSignal? {
        ConfluencePersistenceOperations.fetchSignal(
            fingerprint: fingerprint,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func fetchSignalsByFingerprint(limit: Int = 500, includeDismissed: Bool = true) -> [String: TradeSignal] {
        ConfluencePersistenceOperations.fetchSignalsByFingerprint(
            limit: limit,
            includeDismissed: includeDismissed,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func fetchSignalsByFingerprintAsync(limit: Int = 500, includeDismissed: Bool = true) async -> [String: TradeSignal] {
        let actor = await persistenceActor()
        return await actor.fetchSignalsByFingerprint(limit: limit, includeDismissed: includeDismissed)
    }

    public func saveReplayCandles(
        fingerprint: String,
        symbol: String,
        timeframe: Timeframe,
        providerName: String,
        candles: [Candle]
    ) {
        let input = ReplayCandleSaveInput(
            fingerprint: fingerprint,
            symbol: symbol,
            timeframe: timeframe,
            providerName: providerName,
            candles: candles
        )
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.saveReplayCandles(
                input,
                in: ctx,
                encoder: syncEncoder,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func saveReplayCandlesAsync(_ input: ReplayCandleSaveInput) async -> Bool {
        let actor = await persistenceActor()
        return await actor.saveReplayCandles(input)
    }

    public func fetchReplayCandles(fingerprint: String) -> (candles: [Candle], providerName: String)? {
        guard let snap = ConfluencePersistenceOperations.fetchReplayCandles(
            fingerprint: fingerprint,
            in: makeSyncContext(),
            decoder: syncDecoder
        ) else { return nil }
        return (snap.candles, snap.providerName)
    }

    public func fetchReplayCandlesAsync(fingerprint: String) async -> ReplayCandlesSnapshot? {
        let actor = await persistenceActor()
        return await actor.fetchReplayCandles(fingerprint: fingerprint)
    }

    public nonisolated static func deduplicateAndSortCandles(_ candles: [Candle]) -> [Candle] {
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
        withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.saveCrashLog(snapshot, in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func saveCrashLogAsync(_ snapshot: CrashLogSnapshot) async -> Bool {
        let actor = await persistenceActor()
        return await actor.saveCrashLog(snapshot)
    }

    public func fetchCrashLogs(limit: Int = maxStoredCrashLogs) -> [CrashLogSnapshot] {
        ConfluencePersistenceOperations.fetchCrashLogs(limit: limit, in: makeSyncContext())
    }

    public func fetchCrashLogsAsync(limit: Int = maxStoredCrashLogs) async -> [CrashLogSnapshot] {
        let actor = await persistenceActor()
        return await actor.fetchCrashLogs(limit: limit)
    }

    public func clearCrashLogs() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.clearCrashLogs(in: ctx, telemetry: &telemetry)
        }
    }

    @discardableResult
    public func clearCrashLogsAsync() async -> Bool {
        let actor = await persistenceActor()
        return await actor.clearCrashLogs()
    }

    // MARK: - Trade Journal (v1.4 Purely Additive 9th Table — Retained for Migration, Backup & Lazy CSV)

    public func upsertJournalEntry(_ snapshot: JournalEntrySnapshot) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertJournalEntry(
                snapshot,
                in: ctx,
                encoder: syncEncoder,
                telemetry: &telemetry
            )
        }
    }

    public func fetchJournalEntries(limit: Int = 500) -> [JournalEntrySnapshot] {
        ConfluencePersistenceOperations.fetchJournalEntries(
            limit: limit,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func fetchJournalEntriesAsync(limit: Int = 500) async -> [JournalEntrySnapshot] {
        let actor = await persistenceActor()
        return await actor.fetchJournalEntries(limit: limit)
    }

    public func journalEntry(forSignalFingerprint fp: String) -> JournalEntrySnapshot? {
        ConfluencePersistenceOperations.journalEntry(
            forSignalFingerprint: fp,
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func deleteJournalEntry(id: String) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.deleteJournalEntry(id: id, in: ctx, telemetry: &telemetry)
        }
    }

    public func clearJournalEntries() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.clearJournalEntries(in: ctx, telemetry: &telemetry)
        }
    }

    // MARK: - Automatic 3-Section Signal Journal (v1.6 Purely Additive)

    /// Idempotent lookahead-quarantine migration over persisted `TrackedSignalJournalEntry` rows.
    /// Pass `force: true` (e.g. immediately after restoring a backup archive) to re-audit all rows
    /// regardless of whether the one-time `UserDefaults` migration flag was already set.
    @discardableResult
    public func runLookaheadQuarantineMigrationIfNeeded(
        force: Bool = false,
        defaults: UserDefaults? = nil
    ) -> Int {
        let targetDefaults = defaults ?? self.defaults
        if !force && targetDefaults.bool(forKey: Self.quarantineMigrationDefaultsKey) {
            return 0
        }
        let quarantinedCount = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.runLookaheadQuarantineAudit(
                in: ctx,
                encoder: syncEncoder,
                decoder: syncDecoder,
                telemetry: &telemetry
            )
        }
        if !force {
            targetDefaults.set(true, forKey: Self.quarantineMigrationDefaultsKey)
        }
        return quarantinedCount
    }

    @discardableResult
    public func runLookaheadQuarantineMigrationAsync(
        force: Bool = false,
        defaults: UserDefaults? = nil
    ) async -> Int {
        let targetDefaults = defaults ?? self.defaults
        if !force && targetDefaults.bool(forKey: Self.quarantineMigrationDefaultsKey) {
            return 0
        }
        let actor = await persistenceActor()
        let quarantinedCount = await actor.runLookaheadQuarantineAudit()
        if !force {
            targetDefaults.set(true, forKey: Self.quarantineMigrationDefaultsKey)
        }
        return quarantinedCount
    }

    public func loadTrackedJournalEntries() -> [TrackedJournalTrade] {
        ConfluencePersistenceOperations.loadTrackedJournalEntries(
            in: makeSyncContext(),
            decoder: syncDecoder
        )
    }

    public func loadTrackedJournalEntriesAsync() async -> [TrackedJournalTrade] {
        let actor = await persistenceActor()
        return await actor.loadTrackedJournalEntries()
    }

    @discardableResult
    public func upsertTrackedJournalEntry(
        _ trade: TrackedJournalTrade,
        allowQuarantinedWrite: Bool = false
    ) -> [String] {
        upsertTrackedJournalEntries([trade], allowQuarantinedWrite: allowQuarantinedWrite)
    }

    /// Persists automatic journal trades after enforcing causal timestamp invariants and returns
    /// full acceptance, violation, and save-outcome details so callers only invalidate parent traps
    /// when the journal write actually committed.
    @discardableResult
    public func upsertTrackedJournalEntriesDetailed(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool = false
    ) -> TrackedJournalUpsertResult {
        withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.upsertTrackedJournalEntries(
                trades,
                allowQuarantinedWrite: allowQuarantinedWrite,
                in: ctx,
                encoder: syncEncoder,
                telemetry: &telemetry
            )
        }
    }

    /// Persists automatic journal trades after enforcing causal timestamp invariants.
    /// Rejects violating writes (unless `allowQuarantinedWrite == true` for the quarantine migration)
    /// and returns violation reason strings for diagnostic accounting.
    @discardableResult
    public func upsertTrackedJournalEntries(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool = false
    ) -> [String] {
        upsertTrackedJournalEntriesDetailed(trades, allowQuarantinedWrite: allowQuarantinedWrite).violations
    }

    @discardableResult
    public func upsertTrackedJournalEntriesAsync(
        _ trades: [TrackedJournalTrade],
        allowQuarantinedWrite: Bool = false
    ) async -> TrackedJournalUpsertResult {
        let actor = await persistenceActor()
        return await actor.upsertTrackedJournalEntries(trades, allowQuarantinedWrite: allowQuarantinedWrite)
    }

    /// Prunes closed/expired journal entries keeping the newest `keepingNewest` closed items
    /// ordered by effective closure time (`closedAt ?? lastEvaluatedAt`). Open trades are never pruned.
    public func pruneClosedJournalEntries(keepingNewest limit: Int = 500) {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.pruneClosedJournalEntries(
                keepingNewest: limit,
                in: ctx,
                telemetry: &telemetry
            )
        }
    }

    @discardableResult
    public func pruneClosedJournalEntriesAsync(keepingNewest limit: Int = 500) async -> Bool {
        let actor = await persistenceActor()
        return await actor.pruneClosedJournalEntries(keepingNewest: limit)
    }

    public func clearTrackedJournalEntries() {
        _ = withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.clearTrackedJournalEntries(in: ctx, telemetry: &telemetry)
        }
    }

    // MARK: - Backup Restore, Reset & Reconciled Calibration Export

    internal func restoreBackupArchive(
        _ archive: ConfluenceBackupArchive,
        mode: BackupImportMode
    ) -> BackupRestorePersistenceResult {
        if mode == .replace {
            diagnosticFlushTimerTask?.cancel()
            diagnosticFlushTimerTask = nil
            pendingDiagnosticLogs.removeAll(keepingCapacity: false)
            inFlightDiagnosticBatch = nil
            return diagnosticCommitLock.withLock {
                _ = bumpDiagnosticClearEpoch()
                return withSyncWrite { ctx, telemetry in
                    ConfluencePersistenceOperations.restoreBackupArchive(
                        archive,
                        mode: mode,
                        in: ctx,
                        encoder: syncEncoder,
                        decoder: syncDecoder,
                        skipLegacySignalScan: didVerifyOutcomeBackfill,
                        telemetry: &telemetry
                    )
                }
            }
        }
        return withSyncWrite { ctx, telemetry in
            ConfluencePersistenceOperations.restoreBackupArchive(
                archive,
                mode: mode,
                in: ctx,
                encoder: syncEncoder,
                decoder: syncDecoder,
                skipLegacySignalScan: didVerifyOutcomeBackfill,
                telemetry: &telemetry
            )
        }
    }

    public func restoreBackupArchiveAsync(
        _ archive: ConfluenceBackupArchive,
        mode: BackupImportMode
    ) async -> BackupRestorePersistenceResult {
        if mode == .replace {
            diagnosticFlushTimerTask?.cancel()
            diagnosticFlushTimerTask = nil
            pendingDiagnosticLogs.removeAll(keepingCapacity: false)
            inFlightDiagnosticBatch = nil
            _ = bumpDiagnosticClearEpoch()
            if let inFlight = activeDiagnosticFlushTask {
                await inFlight.value
            }
        }
        let actor = await persistenceActor()
        return await actor.restoreBackupArchive(archive, mode: mode)
    }

    public func resetCalibrationAndHistory() {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        pendingDiagnosticLogs.removeAll(keepingCapacity: false)
        inFlightDiagnosticBatch = nil
        diagnosticCommitLock.withLock {
            _ = bumpDiagnosticClearEpoch()
            _ = withSyncWrite { ctx, telemetry in
                ConfluencePersistenceOperations.resetCalibrationAndHistory(in: ctx, telemetry: &telemetry)
            }
        }
    }

    @discardableResult
    public func resetCalibrationAndHistoryAsync() async -> Bool {
        diagnosticFlushTimerTask?.cancel()
        diagnosticFlushTimerTask = nil
        pendingDiagnosticLogs.removeAll(keepingCapacity: false)
        inFlightDiagnosticBatch = nil
        _ = bumpDiagnosticClearEpoch()
        if let inFlight = activeDiagnosticFlushTask {
            await inFlight.value
        }
        let actor = await persistenceActor()
        return await actor.resetCalibrationAndHistory()
    }

    public nonisolated func clearDiskCaches() {
        ConfluencePersistenceOperations.clearDiskCaches()
    }

    public func exportCalibrationJSON() -> URL? {
        ConfluencePersistenceOperations.exportCalibrationJSON(
            in: makeSyncContext(),
            decoder: syncDecoder,
            skipLegacySignalScan: didVerifyOutcomeBackfill
        )
    }

    public func exportCalibrationJSONAsync() async -> URL? {
        let actor = await persistenceActor()
        return await actor.exportCalibrationJSON()
    }
}
