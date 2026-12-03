import Foundation
import UserNotifications
import SignalEngine

/// Manages `UNUserNotificationCenter` permissions, instant signal/trap/news release alerts,
/// and exact Stage-1 Pre-News Countdown scheduling strictly bounded to <= 40 pending slots
/// (safely respecting iOS's 64-notification hard cap).
@MainActor
public final class PreNewsNotificationScheduler {
    public static let shared = PreNewsNotificationScheduler()
    public static let preNewsPrefix = "confluence.prenews."
    public static let maxPreNewsSlots = 40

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

    private nonisolated static func fetchPendingPreNewsIdentifiers(prefix: String) async -> [String] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getPendingNotificationRequests { requests in
                let staleIds = requests.map(\.identifier).filter { $0.hasPrefix(prefix) }
                continuation.resume(returning: staleIds)
            }
        }
    }

    private nonisolated static func removePendingIdentifiers(_ ids: [String]) {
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
        content.userInfo = userInfo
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

    /// Serialized, race-free reschedule that cancels stale `confluence.prenews.*` reminders and schedules
    /// exact-clock pre-news countdowns for upcoming events (strictly bounded to <= 40 slots total).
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
            guard let self, myGen == self.rescheduleGeneration else { return 0 }
            return await self.performReschedulePreNewsCountdowns(
                events: events,
                settings: settings,
                nowEpochSeconds: nowEpochSeconds,
                generation: myGen
            )
        }
        rescheduleTail = task
        return await task.value
    }

    private func performReschedulePreNewsCountdowns(
        events: [EconomicEvent],
        settings: PersistedSettingsPayload,
        nowEpochSeconds: TimeInterval,
        generation: UInt64
    ) async -> Int {
        let staleIds = await Self.fetchPendingPreNewsIdentifiers(prefix: Self.preNewsPrefix)
        guard generation == rescheduleGeneration else { return 0 }
        if !staleIds.isEmpty {
            Self.removePendingIdentifiers(staleIds)
        }

        guard settings.economicCalendarEnabled, settings.alertRules.allowPreNewsCountdowns else { return 0 }
        var leads: [Int] = []
        if settings.preNewsLead15m { leads.append(15) }
        if settings.preNewsLead5m { leads.append(5) }
        guard !leads.isEmpty else { return 0 }

        // Request an expanded candidate pool so slots skipped for quiet hours can be backfilled up to 40
        let candidateSlots = MacroSurpriseEngine.planPreNewsNotificationSlots(
            events: events,
            nowEpochSeconds: nowEpochSeconds,
            leadTimesMinutes: leads,
            minimumImportance: settings.calendarPushImpactFilter.minimumImportance,
            maxSlots: Self.maxPreNewsSlots * 4
        )

        var scheduled = 0
        for slot in candidateSlots {
            guard generation == rescheduleGeneration else { return scheduled }
            if scheduled >= Self.maxPreNewsSlots { break }
            let fireDate = Date(timeIntervalSince1970: slot.fireEpochSeconds)
            guard AlertRuleEvaluator.shouldAllowPreNews(rules: settings.alertRules, at: fireDate) else {
                continue
            }
            let soundFile = (settings.pushNotificationSoundEnabled && settings.preNewsCountdownSoundEnabled)
                ? "news_release_ping.caf"
                : nil
            let added = await Self.scheduleLocalNotification(
                identifier: slot.identifier,
                title: "Pre-News Volatility Shield · \(slot.event.countryCode)",
                subtitle: "\(slot.event.name) in \(slot.leadMinutes)m",
                body: "High-impact \(slot.event.currency) release ahead. Expect spreads & stop-hunt whipsaws.",
                categoryIdentifier: "PRE_NEWS_SHIELD",
                userInfo: [
                    NotificationUserInfoKey.type: NotificationItemType.preNewsCountdown.rawValue,
                    NotificationUserInfoKey.notificationID: slot.identifier,
                    NotificationUserInfoKey.eventID: slot.event.id,
                    NotificationUserInfoKey.symbol: slot.event.currency
                ],
                soundFileName: soundFile,
                calendarFireEpochSeconds: slot.fireEpochSeconds
            )
            if added {
                scheduled += 1
            }
        }
        return scheduled
    }

    public func postSignalNotification(_ signal: TradeSignal, settings: PersistedSettingsPayload) async {
        let decision = AlertRuleEvaluator.evaluateSignalAlert(
            signal: signal,
            globalMinScore: settings.minimumConfidencePercent,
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
