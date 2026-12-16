import Foundation
import Observation
import UserNotifications
import SignalEngine

public enum AlertBannerKind: Sendable, Equatable {
    case strongSignal(TradeDirection)
    case trapAlert
}

public struct FloatingAlertBanner: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let kind: AlertBannerKind
    public let title: String
    public let subtitle: String
    public let targetSignalId: String?

    public init(
        kind: AlertBannerKind,
        title: String,
        subtitle: String,
        targetSignalId: String?
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.targetSignalId = targetSignalId
    }
}

/// `@MainActor @Observable` store owning the persistent Bell notification inbox, unread badge sync,
/// floating alert banners, deep-link routing, deduplicated pre-news inbox IDs, Quiet Hours badge gating,
/// and decoupled trap alert audio dispatch.
@MainActor
@Observable
public final class NotificationInboxStore {
    private let store: ConfluenceDataStore
    private let diagnosticLog: DiagnosticLogStore

    public var notifications: [NotificationItemSnapshot] = []
    public var unreadNotificationCount: Int = 0
    public var isNotificationInboxPresented: Bool = false
    public var pendingDeepLink: NavigationDeepLink?
    public var highlightedSignalFingerprint: String?
    public var highlightedNewsEventID: String?
    public var scheduledPreNewsCount: Int = 0
    public var notificationStatusDescription: String = "Checking..."
    public var activeBanner: FloatingAlertBanner?

    public init(store: ConfluenceDataStore, diagnosticLog: DiagnosticLogStore) {
        self.store = store
        self.diagnosticLog = diagnosticLog
    }

    /// Canonical Pre-News identifier matching `MacroSurpriseEngine.planPreNewsNotificationSlots` 1:1
    /// so foreground local triggers and scanner-side imminent inbox writes deduplicate cleanly.
    public nonisolated static func canonicalPreNewsID(for event: EconomicEvent, leadMinutes: Int) -> String {
        let cleanKey = event.semanticKey.replacingOccurrences(of: " ", with: "_")
        return "confluence.prenews.\(cleanKey).\(leadMinutes)m"
    }

    public func wireNotificationRouter() {
        let router = NotificationCenterRouter.shared
        router.onForegroundSystemNotification = { [weak self] snapshot in
            guard let self else { return }
            self.recordNotification(snapshot)
        }
        router.onMarkReadById = { [weak self] id in
            guard let self else { return }
            self.markNotificationRead(id: id)
        }
        router.onDeepLink = { [weak self] link in
            guard let self else { return }
            self.pendingDeepLink = link
        }
    }

    public func applySnapshot(items: [NotificationItemSnapshot], unreadCount: Int) {
        self.notifications = items
        self.unreadNotificationCount = unreadCount
        NotificationCenterRouter.shared.syncAppBadgeCount(unreadCount)
    }

    public func reloadNotifications() {
        let items = store.fetchNotifications()
        let unread = store.unreadNotificationCount()
        applySnapshot(items: items, unreadCount: unread)
    }

    public func reloadNotificationsAsync() async {
        let snapshot = await store.fetchNotificationInboxAsync()
        applySnapshot(items: snapshot.items, unreadCount: snapshot.unreadCount)
    }

    @discardableResult
    public func recordNotification(_ item: NotificationItemSnapshot) -> Bool {
        let inserted = store.saveNotification(item)
        if inserted {
            reloadNotifications()
        }
        return inserted
    }

    /// Batch-persists novel notifications via Track 4A's background actor and syncs inbox + badge ONCE.
    @discardableResult
    public func recordNotificationsAsync(_ items: [NotificationItemSnapshot]) async -> Set<String> {
        guard !items.isEmpty else { return [] }
        let existingIDs = Set(notifications.map(\.id))
        var seenBatchIDs = Set<String>()
        var novelItems: [NotificationItemSnapshot] = []
        for item in items {
            if !existingIDs.contains(item.id) && seenBatchIDs.insert(item.id).inserted {
                novelItems.append(item)
            }
        }
        guard !novelItems.isEmpty else { return [] }
        let savedCount = await store.saveNotificationsAsync(novelItems)
        if savedCount > 0 {
            await reloadNotificationsAsync()
            return Set(novelItems.map(\.id))
        }
        return []
    }

    public func markNotificationRead(id: String, read: Bool = true) {
        store.markNotificationRead(id: id, read: read)
        reloadNotifications()
    }

    public func markAllNotificationsRead() {
        store.markAllNotificationsRead()
        reloadNotifications()
    }

    public func deleteNotification(id: String) {
        store.deleteNotification(id: id)
        reloadNotifications()
    }

    public func clearAllNotifications() {
        store.clearAllNotifications()
        reloadNotifications()
    }

    public func handleNotificationTap(_ item: NotificationItemSnapshot) {
        markNotificationRead(id: item.id)
        isNotificationInboxPresented = false
        if let fp = item.signalFingerprint, !fp.isEmpty {
            let category: SignalCategory? = (item.type == .trapAlert) ? .trapAlert : .strongSignal
            pendingDeepLink = .signal(
                fingerprint: fp,
                category: category,
                market: item.marketClass,
                symbol: item.symbol
            )
        } else {
            pendingDeepLink = .news(eventID: item.eventID)
        }
    }

    public func refreshNotificationStatus() async {
        let status = await PreNewsNotificationScheduler.shared.authorizationStatus()
        switch status {
        case .authorized: notificationStatusDescription = "Authorized"
        case .provisional: notificationStatusDescription = "Provisional"
        case .denied: notificationStatusDescription = "Denied (Enable in iOS Settings)"
        case .notDetermined: notificationStatusDescription = "Not Requested"
        case .ephemeral: notificationStatusDescription = "Ephemeral"
        @unknown default: notificationStatusDescription = "Unknown"
        }
    }

    public func requestNotifications() async {
        _ = await PreNewsNotificationScheduler.shared.requestAuthorizationIfNeeded()
        await refreshNotificationStatus()
    }

    public func reschedulePreNewsCountdownsNow(
        events: [EconomicEvent],
        settings: PersistedSettingsPayload,
        nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970
    ) async {
        guard settings.economicCalendarEnabled else {
            self.scheduledPreNewsCount = await PreNewsNotificationScheduler.shared.reschedulePreNewsCountdowns(
                events: [],
                settings: settings,
                nowEpochSeconds: nowEpochSeconds
            )
            return
        }
        self.scheduledPreNewsCount = await PreNewsNotificationScheduler.shared.reschedulePreNewsCountdowns(
            events: events,
            settings: settings,
            nowEpochSeconds: nowEpochSeconds
        )
    }

    /// Evaluates alert rules & Quiet Hours BEFORE mutating the Bell inbox or app badge,
    /// stores Quiet-Hours-eligible alerts silently (`isRead: true`), drops muted/below-floor alerts,
    /// and decouples Trap Alert audio from `inAppSignalSoundEnabled`.
    public func dispatchArrivalFeedback(
        for signal: TradeSignal,
        settings: PersistedSettingsPayload,
        isBackground: Bool,
        now: Date = Date()
    ) async {
        let clampedMinScore = max(70.0, settings.minimumConfidencePercent)
        let decision = AlertRuleEvaluator.evaluateSignalAlert(
            signal: signal,
            globalMinScore: clampedMinScore,
            rules: settings.alertRules,
            at: now
        )
        let isQuietHours = AlertRuleEvaluator.isInsideQuietHours(settings.alertRules.quietHours, at: now)

        let title: String
        if signal.category == .trapAlert, let td = signal.trapDirection {
            title = "\(td.rawValue) · \(signal.symbol)"
        } else {
            title = "\(signal.direction.rawValue.uppercased()) \(signal.symbol) · Score \(Int(signal.confidencePercent.rounded()))"
        }

        if !decision.allowAnyDelivery {
            if isQuietHours {
                var nonQuietRules = settings.alertRules
                nonQuietRules.quietHours.enabled = false
                let baseDecision = AlertRuleEvaluator.evaluateSignalAlert(
                    signal: signal,
                    globalMinScore: clampedMinScore,
                    rules: nonQuietRules,
                    at: now
                )
                if baseDecision.allowAnyDelivery {
                    // Archive silently during Quiet Hours with isRead = true (zero badge leak)
                    let silentItem = NotificationItemSnapshot(
                        id: "confluence.signal.\(signal.fingerprint)",
                        createdAt: Date(timeIntervalSince1970: signal.generatedAtEpochSeconds),
                        type: (signal.category == .trapAlert) ? .trapAlert : .strongSignal,
                        title: title,
                        subtitle: signal.psychologyReport.whatHappened,
                        symbol: signal.symbol,
                        marketClass: signal.marketClass,
                        timeframe: signal.timeframe,
                        direction: signal.direction,
                        confidence: signal.confidencePercent,
                        signalFingerprint: signal.fingerprint,
                        isRead: true
                    )
                    _ = await recordNotificationsAsync([silentItem])
                }
            }
            if let reason = decision.suppressedReason {
                diagnosticLog.log(.info, category: .notification, message: "Suppressed alert for \(signal.symbol): \(reason)")
            }
            return
        }

        let item = NotificationItemSnapshot(
            id: "confluence.signal.\(signal.fingerprint)",
            createdAt: Date(timeIntervalSince1970: signal.generatedAtEpochSeconds),
            type: (signal.category == .trapAlert) ? .trapAlert : .strongSignal,
            title: title,
            subtitle: signal.psychologyReport.whatHappened,
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            timeframe: signal.timeframe,
            direction: signal.direction,
            confidence: signal.confidencePercent,
            signalFingerprint: signal.fingerprint,
            isRead: false
        )
        _ = await recordNotificationsAsync([item])

        if isBackground {
            if decision.allowPush {
                await PreNewsNotificationScheduler.shared.postSignalNotification(signal, settings: settings)
            }
        } else {
            if decision.allowBanner {
                let bannerKind: AlertBannerKind = (signal.category == .trapAlert) ? .trapAlert : .strongSignal(signal.direction)
                self.activeBanner = FloatingAlertBanner(
                    kind: bannerKind,
                    title: title,
                    subtitle: signal.psychologyReport.whatHappened,
                    targetSignalId: signal.fingerprint
                )
            }

            if decision.allowSound {
                let audioKind: AlertAudioKind = (signal.category == .trapAlert)
                    ? .trapWarning
                    : .tradeSignal(settings.soundPreset)
                // Decoupled: turning OFF inAppSignalSoundEnabled must NOT silence Trap Alerts
                let soundAllowed = (signal.category == .trapAlert)
                    ? settings.trapAlertSoundEnabled
                    : settings.inAppSignalSoundEnabled

                SignalSoundEngine.shared.playAlert(
                    kind: audioKind,
                    soundEnabled: soundAllowed,
                    hapticsEnabled: settings.hapticsEnabled
                )
            }
        }
    }

    /// Batches macro cluster and imminent pre-news inbox records (single DB commit + badge sync),
    /// using canonical pre-news IDs and Quiet Hours `isRead: true` gating.
    public func recordMacroAndPreNewsNotifications(
        clusters: [MacroClusterImpulse],
        imminentShield: PreNewsShieldStatus?,
        settings: PersistedSettingsPayload,
        isBackground: Bool,
        now: Date = Date()
    ) async {
        let nowEpoch = now.timeIntervalSince1970
        let isQuietHours = AlertRuleEvaluator.isInsideQuietHours(settings.alertRules.quietHours, at: now)

        var batchItems: [NotificationItemSnapshot] = []
        var clusterByID: [String: MacroClusterImpulse] = [:]

        if settings.alertRules.allowMacroReleases {
            for cluster in clusters where abs(nowEpoch - cluster.clusterEpochSeconds) <= 3_600 {
                let id = "confluence.macro.\(cluster.currency).\(Int(cluster.clusterEpochSeconds))"
                let item = NotificationItemSnapshot(
                    id: id,
                    createdAt: Date(timeIntervalSince1970: cluster.clusterEpochSeconds),
                    type: .newsReleaseImpact,
                    title: "Macro Release · \(cluster.currency)",
                    subtitle: cluster.headlineStrip,
                    symbol: cluster.currency,
                    eventID: cluster.results.first?.event.id ?? id,
                    isRead: isQuietHours
                )
                batchItems.append(item)
                clusterByID[id] = cluster
            }
        }

        if settings.alertRules.allowPreNewsCountdowns,
           let shield = imminentShield,
           shield.minutesUntilRelease <= 15 {
            let leadMinutes = shield.minutesUntilRelease <= 5 ? 5 : 15
            let id = Self.canonicalPreNewsID(for: shield.event, leadMinutes: leadMinutes)
            let item = NotificationItemSnapshot(
                id: id,
                createdAt: now,
                type: .preNewsCountdown,
                title: "Pre-News Volatility Shield · \(shield.event.currency)",
                subtitle: "\(shield.event.name) in \(max(1, shield.minutesUntilRelease))m",
                symbol: shield.event.currency,
                eventID: shield.event.id,
                isRead: isQuietHours
            )
            batchItems.append(item)
        }

        let insertedIDs = await recordNotificationsAsync(batchItems)
        if isBackground && AlertRuleEvaluator.shouldAllowMacroRelease(rules: settings.alertRules, at: now) {
            for id in insertedIDs {
                if let cluster = clusterByID[id] {
                    await PreNewsNotificationScheduler.shared.postMacroReleaseNotification(cluster, settings: settings)
                }
            }
        }
    }
}
