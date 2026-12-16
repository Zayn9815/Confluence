import Foundation
import UserNotifications
import SignalEngine

public struct PreNewsTargetRequest: Sendable, Equatable {
    public let identifier: String
    public let title: String
    public let subtitle: String
    public let body: String
    public let categoryIdentifier: String
    public let userInfo: [String: String]
    public let soundFileName: String?
    public let fireEpochSeconds: TimeInterval
    public let signature: String

    public init(
        identifier: String,
        title: String,
        subtitle: String,
        body: String,
        categoryIdentifier: String,
        userInfo: [String: String],
        soundFileName: String?,
        fireEpochSeconds: TimeInterval
    ) {
        self.identifier = identifier
        self.title = title
        self.subtitle = subtitle
        self.body = body
        self.categoryIdentifier = categoryIdentifier
        self.userInfo = userInfo
        self.soundFileName = soundFileName
        self.fireEpochSeconds = fireEpochSeconds
        let bucketEpoch = Int(floor(fireEpochSeconds))
        self.signature = "\(title)|\(subtitle)|\(body)|\(soundFileName ?? "none")|\(bucketEpoch)"
    }
}

/// Manages `UNUserNotificationCenter` permissions, instant signal/trap/news release alerts,
/// and exact Stage-1 Pre-News Countdown scheduling strictly bounded to <= 40 pending slots
/// (safely respecting iOS's 64-notification hard cap).
@MainActor
public final class PreNewsNotificationScheduler {
    public static let shared = PreNewsNotificationScheduler()
    public nonisolated static let preNewsPrefix = "confluence.prenews."
    public nonisolated static let maxPreNewsSlots = 40
    private nonisolated static let maxConcurrentNotificationAdds = 8

    private var rescheduleGeneration: UInt64 = 0
    private var rescheduleTail: Task<Int, Never>?

    public init() {}

    public func requestAuthorizationIfNeeded() async -> UNAuthorizationStatus {
        let current = await authorizationStatus()
        if current == .notDetermined {
            await Self.requestAlertAuthorization()
            return await authorizationStatus()
        }
        return current
    }

    public func authorizationStatus() async -> UNAuthorizationStatus {
        await Self.fetchAuthorizationStatus()
    }

    private nonisolated static func requestAlertAuthorization() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                continuation.resume()
            }
        }
    }

    private nonisolated static func fetchAuthorizationStatus() async -> UNAuthorizationStatus {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: settings.authorizationStatus)
            }
        }
    }

    private nonisolated static func fetchExistingPreNewsSignatures(prefix: String) async -> [String: String] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                var existing: [String: String] = [:]
                for req in requests where req.identifier.hasPrefix(prefix) {
                    let c = req.content
                    let fireBucket: Int = {
                        if let calTrig = req.trigger as? UNCalendarNotificationTrigger,
                           let nextDate = calTrig.nextTriggerDate() {
                            return Int(floor(nextDate.timeIntervalSince1970))
                        }
                        return 0
                    }()
                    let soundKey = c.userInfo["confluence_sound_file"] as? String ?? "none"
                    existing[req.identifier] = "\(c.title)|\(c.subtitle)|\(c.body)|\(soundKey)|\(fireBucket)"
                }
                continuation.resume(returning: existing)
            }
        }
    }

    private nonisolated static func removePendingIdentifiers(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    private nonisolated static func scheduleLocalNotification(
        identifier: String,
        title: String,
        subtitle: String? = nil,
        body: String,
        categoryIdentifier: String? = nil,
        userInfo: [String: String],
        soundFileName: String?,
        calendarFireEpochSeconds: TimeInterval? = nil,
        delaySeconds: TimeInterval = 1
    ) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = title
        if let subtitle {
            content.subtitle = subtitle
        }
        content.body = body
        if let categoryIdentifier {
            content.categoryIdentifier = categoryIdentifier
        }
        var enrichedUserInfo = userInfo
        enrichedUserInfo["confluence_sound_file"] = soundFileName ?? "none"
        content.userInfo = enrichedUserInfo
        if let soundFileName {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(soundFileName))
        }

        let trigger: UNNotificationTrigger
        if let fireEpoch = calendarFireEpochSeconds {
            let utcCal = MarketHolidayCalendar.utcCalendar
            let fireDate = Date(timeIntervalSince1970: fireEpoch)
            var comps = utcCal.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
            comps.timeZone = utcCal.timeZone
            trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)
        } else {
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, delaySeconds), repeats: false)
        }

        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        return await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().add(request) { error in
                continuation.resume(returning: error == nil)
            }
        }
    }

    /// Pure, testable pre-news target builder computing exact copy, importance label, and quiet-hours filtering.
    public nonisolated static func buildPreNewsTargets(
        events: [EconomicEvent],
        settings: PersistedSettingsPayload,
        nowEpochSeconds: TimeInterval
    ) -> [PreNewsTargetRequest] {
        guard settings.economicCalendarEnabled, settings.alertRules.allowPreNewsCountdowns else {
            return []
        }
        var leads: [Int] = []
        if settings.preNewsLead15m { leads.append(15) }
        if settings.preNewsLead5m { leads.append(5) }
        guard !leads.isEmpty else { return [] }

        // Request an expanded candidate pool so slots skipped for quiet hours can be backfilled up to 40
        let candidateSlots = MacroSurpriseEngine.planPreNewsNotificationSlots(
            events: events,
            nowEpochSeconds: nowEpochSeconds,
            leadTimesMinutes: leads,
            minimumImportance: settings.calendarPushImpactFilter.minimumImportance,
            maxSlots: Self.maxPreNewsSlots * 4
        )

        var targets: [PreNewsTargetRequest] = []
        targets.reserveCapacity(min(Self.maxPreNewsSlots, candidateSlots.count))

        let soundFile = (settings.pushNotificationSoundEnabled && settings.preNewsCountdownSoundEnabled)
            ? "news_release_ping.caf"
            : nil

        for slot in candidateSlots {
            if targets.count >= Self.maxPreNewsSlots { break }
            let fireDate = Date(timeIntervalSince1970: slot.fireEpochSeconds)
            guard AlertRuleEvaluator.shouldAllowPreNews(rules: settings.alertRules, at: fireDate) else {
                continue
            }

            let impactLabel: String
            switch slot.event.importance {
            case .high:
                impactLabel = "High-impact"
            case .medium:
                impactLabel = "Medium-impact"
            case .low:
                impactLabel = "Scheduled"
            }

            targets.append(
                PreNewsTargetRequest(
                    identifier: slot.identifier,
                    title: "Pre-News Volatility Shield · \(slot.event.countryCode)",
                    subtitle: "\(slot.event.name) in \(slot.leadMinutes)m",
                    body: "\(impactLabel) \(slot.event.currency) release ahead. Expect spreads & stop-hunt whipsaws.",
                    categoryIdentifier: "PRE_NEWS_SHIELD",
                    userInfo: [
                        NotificationUserInfoKey.type: NotificationItemType.preNewsCountdown.rawValue,
                        NotificationUserInfoKey.notificationID: slot.identifier,
                        NotificationUserInfoKey.eventID: slot.event.id,
                        NotificationUserInfoKey.symbol: slot.event.currency
                    ],
                    soundFileName: soundFile,
                    fireEpochSeconds: slot.fireEpochSeconds
                )
            )
        }
        return targets
    }

    /// Computes exact diff sets between existing pending IDs/signatures and desired targets.
    /// Removes ONLY obsolete IDs (never deleting IDs about to be updated, avoiding Apple's remove/add race).
    public nonisolated static func computePreNewsDiff(
        existingSignaturesByID: [String: String],
        targets: [PreNewsTargetRequest]
    ) -> (obsoleteIDs: [String], toUpsert: [PreNewsTargetRequest], unchangedCount: Int) {
        let targetIDs = Set(targets.map(\.identifier))
        let existingIDs = Set(existingSignaturesByID.keys)
        let obsoleteIDs = Array(existingIDs.subtracting(targetIDs)).sorted()
        var toUpsert: [PreNewsTargetRequest] = []
        var unchangedCount = 0
        for target in targets {
            if existingSignaturesByID[target.identifier] == target.signature {
                unchangedCount += 1
            } else {
                toUpsert.append(target)
            }
        }
        return (obsoleteIDs, toUpsert, unchangedCount)
    }

    /// Executes the diff-sync completely off `@MainActor` with bounded concurrent `.add` IPC (max 8 concurrent).
    private nonisolated static func diffSyncPreNewsRequests(
        prefix: String,
        targets: [PreNewsTargetRequest]
    ) async -> Int {
        let existing = await fetchExistingPreNewsSignatures(prefix: prefix)
        let diff = computePreNewsDiff(existingSignaturesByID: existing, targets: targets)
        if !diff.obsoleteIDs.isEmpty {
            removePendingIdentifiers(diff.obsoleteIDs)
        }
        guard !diff.toUpsert.isEmpty else {
            return diff.unchangedCount
        }

        let toUpsert = diff.toUpsert
        var addedCount = 0
        var nextIndex = 0
        await withTaskGroup(of: Bool.self) { group in
            let initial = min(Self.maxConcurrentNotificationAdds, toUpsert.count)
            for _ in 0..<initial {
                let req = toUpsert[nextIndex]
                nextIndex += 1
                group.addTask {
                    await scheduleLocalNotification(
                        identifier: req.identifier,
                        title: req.title,
                        subtitle: req.subtitle,
                        body: req.body,
                        categoryIdentifier: req.categoryIdentifier,
                        userInfo: req.userInfo,
                        soundFileName: req.soundFileName,
                        calendarFireEpochSeconds: req.fireEpochSeconds
                    )
                }
            }
            while let added = await group.next() {
                if added { addedCount += 1 }
                if nextIndex < toUpsert.count {
                    let req = toUpsert[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await scheduleLocalNotification(
                            identifier: req.identifier,
                            title: req.title,
                            subtitle: req.subtitle,
                            body: req.body,
                            categoryIdentifier: req.categoryIdentifier,
                            userInfo: req.userInfo,
                            soundFileName: req.soundFileName,
                            calendarFireEpochSeconds: req.fireEpochSeconds
                        )
                    }
                }
            }
        }
        return diff.unchangedCount + addedCount
    }

    /// Serialized, race-free reschedule that diff-syncs `confluence.prenews.*` reminders off `@MainActor`
    /// and schedules exact-clock pre-news countdowns for upcoming events (strictly bounded to <= 40 slots total).
    public func reschedulePreNewsCountdowns(
        events: [EconomicEvent],
        settings: PersistedSettingsPayload,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) async -> Int {
        rescheduleGeneration &+= 1
        let myGen = rescheduleGeneration
        let previous = rescheduleTail
        let task = Task { @MainActor [weak self] () -> Int in
            _ = await previous?.value
            defer {
                if let self, self.rescheduleGeneration == myGen {
                    self.rescheduleTail = nil
                }
            }
            guard let self, myGen == self.rescheduleGeneration else { return 0 }
            let targets = Self.buildPreNewsTargets(
                events: events,
                settings: settings,
                nowEpochSeconds: nowEpochSeconds
            )
            return await Self.diffSyncPreNewsRequests(
                prefix: Self.preNewsPrefix,
                targets: targets
            )
        }
        rescheduleTail = task
        return await task.value
    }

    public func postSignalNotification(_ signal: TradeSignal, settings: PersistedSettingsPayload) async {
        let decision = AlertRuleEvaluator.evaluateSignalAlert(
            signal: signal,
            globalMinScore: max(70.0, settings.minimumConfidencePercent),
            rules: settings.alertRules
        )
        guard decision.allowPush else { return }

        let notifId = "confluence.signal.\(signal.fingerprint)"
        let itemType: NotificationItemType = (signal.category == .trapAlert) ? .trapAlert : .strongSignal
        let title: String
        let body: String
        let soundFile: String?
        if signal.category == .trapAlert, let trap = signal.trapDirection {
            title = "\(trap.rawValue) · \(signal.symbol) (\(signal.timeframe.displayLabel))"
            body = signal.psychologyReport.whatHappened
            soundFile = (decision.allowSound && settings.pushNotificationSoundEnabled && settings.trapAlertSoundEnabled)
                ? "trap_warning.caf"
                : nil
        } else {
            let dir = signal.direction.rawValue.uppercased()
            let rr = signal.levels.map { "1:\(String(format: "%.1f", $0.riskRewardRatio))" } ?? ""
            title = "\(dir) \(signal.symbol) · Score \(Int(signal.confidencePercent.rounded())) (\(signal.tier.displayName))"
            body = "\(signal.timeframe.displayLabel) \(rr) · \(signal.psychologyReport.whatHappened)"
            soundFile = (decision.allowSound && settings.pushNotificationSoundEnabled)
                ? settings.soundPreset.cafFileName
                : nil
        }

        _ = await Self.scheduleLocalNotification(
            identifier: notifId,
            title: title,
            body: body,
            userInfo: [
                NotificationUserInfoKey.type: itemType.rawValue,
                NotificationUserInfoKey.notificationID: notifId,
                NotificationUserInfoKey.signalFingerprint: signal.fingerprint,
                NotificationUserInfoKey.symbol: signal.symbol,
                NotificationUserInfoKey.market: signal.marketClass.rawValue,
                NotificationUserInfoKey.category: signal.category.rawValue,
                NotificationUserInfoKey.timeframe: signal.timeframe.rawValue,
                NotificationUserInfoKey.direction: signal.direction.rawValue,
                NotificationUserInfoKey.confidence: String(format: "%.1f", signal.confidencePercent)
            ],
            soundFileName: soundFile
        )
    }

    public func postMacroReleaseNotification(_ cluster: MacroClusterImpulse, settings: PersistedSettingsPayload) async {
        guard AlertRuleEvaluator.shouldAllowMacroRelease(rules: settings.alertRules) else { return }

        let id = "confluence.macro.\(cluster.currency).\(Int(cluster.clusterEpochSeconds))"
        let soundFile = (settings.pushNotificationSoundEnabled && settings.newsReleaseImpactSoundEnabled)
            ? "news_release_ping.caf"
            : nil
        _ = await Self.scheduleLocalNotification(
            identifier: id,
            title: "Macro Release · \(cluster.currency)",
            body: cluster.headlineStrip,
            userInfo: [
                NotificationUserInfoKey.type: NotificationItemType.newsReleaseImpact.rawValue,
                NotificationUserInfoKey.notificationID: id,
                NotificationUserInfoKey.symbol: cluster.currency,
                NotificationUserInfoKey.eventID: cluster.results.first?.event.id ?? id
            ],
            soundFileName: soundFile
        )
    }
}
