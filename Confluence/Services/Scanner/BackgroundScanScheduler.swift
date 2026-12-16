import Foundation
import BackgroundTasks
import Observation
import os
import SignalEngine

/// `@MainActor @Observable` scheduler owning iOS `BGAppRefreshTask` registration/submission,
/// unlocked one-shot completion guarding, manual scan debouncing, scan-on-open policy, and
/// foreground auto-scan loop management.
@MainActor
@Observable
public final class BackgroundScanScheduler {
    public static let backgroundTaskIdentifier = "com.bilal.confluence.refresh"
    public static let manualScanDebounceSeconds: TimeInterval = 5.0

    public var lastScanDate: Date?
    public var nextScheduledScanEpochSeconds: TimeInterval?

    @ObservationIgnored private var lastManualScanStartedAt: Date?
    @ObservationIgnored private var autoScanTask: Task<Void, Never>?

    public init() {}

    public func canStartManualScan(now: Date = Date()) -> Bool {
        if let lastStart = lastManualScanStartedAt,
           now.timeIntervalSince(lastStart) < Self.manualScanDebounceSeconds {
            return false
        }
        return true
    }

    public func markManualScanStarted(at date: Date = Date()) {
        lastManualScanStartedAt = date
    }

    /// Updates `lastScanDate` strictly when a scan finishes cleanly (not offline, cancelled,
    /// zero-strategies, or 100% failed) so scan-on-open and schedule countdowns remain honest.
    public func recordCleanScanCompletion(at date: Date = Date()) {
        lastScanDate = date
    }

    public func scanOnOpenIfDue(
        settings: PersistedSettingsPayload,
        isScanning: Bool,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970,
        onStartScan: () -> Void
    ) {
        guard !isScanning else { return }
        let due = ScanSchedulePolicy.shouldScanOnOpen(
            enabled: settings.scanOnOpenEnabled,
            lastScanEpochSeconds: lastScanDate?.timeIntervalSince1970,
            nowEpochSeconds: nowEpochSeconds
        )
        guard due else { return }
        onStartScan()
    }

    public func restartAutoScanLoop(
        configuredMinutes: @escaping @MainActor () -> Int,
        isScanning: @escaping @MainActor () -> Bool,
        onRunScan: @escaping @MainActor () async -> Void
    ) {
        stopAutoScanLoop()
        let initialMinutes = configuredMinutes()
        let effectiveMinutes = ScanSchedulePolicy.effectiveIntervalMinutes(
            configuredMinutes: initialMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        guard effectiveMinutes > 0 else {
            nextScheduledScanEpochSeconds = nil
            return
        }
        let now = Date().timeIntervalSince1970
        nextScheduledScanEpochSeconds = ScanSchedulePolicy.nextScanEpochSeconds(
            lastScanEpochSeconds: lastScanDate?.timeIntervalSince1970,
            configuredMinutes: initialMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            nowEpochSeconds: now
        )
        autoScanTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let cfgMin = configuredMinutes()
                let minutes = ScanSchedulePolicy.effectiveIntervalMinutes(
                    configuredMinutes: cfgMin,
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
                )
                guard minutes > 0 else {
                    self.nextScheduledScanEpochSeconds = nil
                    return
                }
                let nextEpoch = ScanSchedulePolicy.nextScanEpochSeconds(
                    lastScanEpochSeconds: self.lastScanDate?.timeIntervalSince1970,
                    configuredMinutes: cfgMin,
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    nowEpochSeconds: Date().timeIntervalSince1970
                )
                self.nextScheduledScanEpochSeconds = nextEpoch
                let sleepSec = max(15.0, (nextEpoch ?? (Date().timeIntervalSince1970 + Double(minutes * 60))) - Date().timeIntervalSince1970)
                try? await Task.sleep(for: .seconds(sleepSec))
                if Task.isCancelled { return }
                // Re-check schedule after waking in case a manual scan ran during sleep
                let recheckEpoch = ScanSchedulePolicy.nextScanEpochSeconds(
                    lastScanEpochSeconds: self.lastScanDate?.timeIntervalSince1970,
                    configuredMinutes: configuredMinutes(),
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    nowEpochSeconds: Date().timeIntervalSince1970
                )
                if let recheckEpoch, recheckEpoch > Date().timeIntervalSince1970 + 5.0 {
                    self.nextScheduledScanEpochSeconds = recheckEpoch
                    continue
                }
                if !isScanning() {
                    await onRunScan()
                }
            }
        }
    }

    public func stopAutoScanLoop() {
        autoScanTask?.cancel()
        autoScanTask = nil
    }

    // MARK: - BGAppRefreshTask Registration & Submission

    public func registerBackgroundTask(
        onRunBackgroundScan: @escaping @MainActor @Sendable () async -> Bool,
        onScheduleNext: @escaping @MainActor @Sendable () -> Void
    ) {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.backgroundTaskIdentifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let guardBox = BGTaskCompletionGuard(task: refreshTask)
            let work = Task { @MainActor in
                onScheduleNext()
                let succeeded = await onRunBackgroundScan()
                guardBox.completeOnce(success: succeeded && !Task.isCancelled)
            }
            refreshTask.expirationHandler = {
                work.cancel()
                guardBox.completeOnce(success: false)
            }
        }
    }

    public func scheduleNextBackgroundRefresh(
        settings: PersistedSettingsPayload,
        onError: ((String) -> Void)? = nil
    ) {
        guard settings.backgroundRefreshEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            return
        }
        let req = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        let interval = TimeInterval(max(15, settings.backgroundRefreshIntervalMinutes) * 60)
        req.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        do {
            try BGTaskScheduler.shared.submit(req)
        } catch {
            onError?("BGAppRefreshTask submission failed: \(error.localizedDescription)")
        }
    }
}

/// Strictly unlocks before invoking `BGAppRefreshTask.setTaskCompleted(success:)` to prevent
/// re-entrant lock inversion if Apple's completion handler synchronously invokes `expirationHandler`.
private final class BGTaskCompletionGuard: @unchecked Sendable {
    private let completedLock = OSAllocatedUnfairLock<Bool>(initialState: false)
    private let task: BGAppRefreshTask

    init(task: BGAppRefreshTask) {
        self.task = task
    }

    func completeOnce(success: Bool) {
        let shouldComplete = completedLock.withLock { completed -> Bool in
            guard !completed else { return false }
            completed = true
            return true
        }
        if shouldComplete {
            task.setTaskCompleted(success: success)
        }
    }
}
