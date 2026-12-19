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

public struct QuietHoursMutedRecord: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let notificationID: String
    public let type: NotificationItemType
    public let title: String
    public let symbol: String?
    public let confidence: Double?
    public let mutedAtEpochSeconds: TimeInterval
    public let sessionKey: String

    public init(
        id: String = UUID().uuidString,
        notificationID: String,
        type: NotificationItemType,
        title: String,
        symbol: String? = nil,
        confidence: Double? = nil,
        mutedAtEpochSeconds: TimeInterval,
        sessionKey: String
    ) {
        self.id = id
        self.notificationID = notificationID
        self.type = type
        self.title = title
        self.symbol = symbol
        self.confidence = confidence
        self.mutedAtEpochSeconds = mutedAtEpochSeconds
        self.sessionKey = sessionKey
    }
}

public struct QuietHoursDigestSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String { sessionKey }
    public let sessionKey: String
    public let windowLabel: String
    public let totalMutedCount: Int
    public let strongSignalCount: Int
    public let trapAlertCount: Int
    public let macroAndNewsCount: Int
    public let topSymbols: [String]
    public let mutedNotificationIDs: [String]
    public let items: [QuietHoursMutedRecord]
    public let earliestEpochSeconds: TimeInterval
    public let latestEpochSeconds: TimeInterval
    public let isRead: Bool

    public init(
        sessionKey: String,
        windowLabel: String,
        totalMutedCount: Int,
        strongSignalCount: Int,
        trapAlertCount: Int,
        macroAndNewsCount: Int,
        topSymbols: [String],
        mutedNotificationIDs: [String],
        items: [QuietHoursMutedRecord] = [],
        earliestEpochSeconds: TimeInterval,
        latestEpochSeconds: TimeInterval,
        isRead: Bool
    ) {
        self.sessionKey = sessionKey
        self.windowLabel = windowLabel
        self.totalMutedCount = totalMutedCount
        self.strongSignalCount = strongSignalCount
        self.trapAlertCount = trapAlertCount
        self.macroAndNewsCount = macroAndNewsCount
        self.topSymbols = topSymbols
        self.mutedNotificationIDs = mutedNotificationIDs
        self.items = items
        self.earliestEpochSeconds = earliestEpochSeconds
        self.latestEpochSeconds = latestEpochSeconds
        self.isRead = isRead
    }

    public var summaryLine: String {
        var parts: [String] = []
        if strongSignalCount > 0 {
            parts.append("\(strongSignalCount) signal\(strongSignalCount == 1 ? "" : "s")")
        }
        if trapAlertCount > 0 {
            parts.append("\(trapAlertCount) trap\(trapAlertCount == 1 ? "" : "s")")
        }
        if macroAndNewsCount > 0 {
            parts.append("\(macroAndNewsCount) macro/news")
        }
        let breakdown = parts.isEmpty ? "\(totalMutedCount) alerts" : parts.joined(separator: " · ")
        return "\(totalMutedCount) muted during Quiet Hours (\(breakdown))"
    }
}

/// `@MainActor @Observable` store owning the persistent Bell notification inbox, unread badge sync,
/// floating alert banners, deep-link routing, deduplicated pre-news inbox IDs, Quiet Hours badge gating,
/// Smart Quiet-Hours Digest catch-up, and decoupled trap alert audio dispatch.
@MainActor
@Observable
public final class NotificationInboxStore {
    private nonisolated static let quietMutedRecordsKey = "confluence.quiet_digest.records.v1"
    private nonisolated static let quietReadSessionsKey = "confluence.quiet_digest.read_sessions.v1"
    private nonisolated static let quietDismissedSessionsKey = "confluence.quiet_digest.dismissed_sessions.v1"
    private nonisolated static let maxQuietMutedRecords = 200
    private nonisolated static let quietDigestMaxAgeSeconds: TimeInterval = 48 * 3_600
    private nonisolated static let quietRecordRetentionSeconds: TimeInterval = 72 * 3_600

    private let store: ConfluenceDataStore
    private let diagnosticLog: DiagnosticLogStore
    private let defaults: UserDefaults

    public var notifications: [NotificationItemSnapshot] = []
    public var unreadNotificationCount: Int = 0
    public var isNotificationInboxPresented: Bool = false
    public var pendingDeepLink: NavigationDeepLink?
    public var highlightedSignalFingerprint: String?
    public var highlightedNewsEventID: String?
    public var scheduledPreNewsCount: Int = 0
    public var notificationStatusDescription: String = "Checking..."
    public var activeBanner: FloatingAlertBanner?
    public private(set) var quietHoursDigest: QuietHoursDigestSummary? = nil

    @ObservationIgnored private var lastQuietHoursConfig: QuietHoursConfig = QuietHoursConfig()

    public init(
        store: ConfluenceDataStore,
        diagnosticLog: DiagnosticLogStore,
        defaults: UserDefaults = .standard
    ) {
        self.store = store
        self.diagnosticLog = diagnosticLog
        self.defaults = defaults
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
        pruneQuietHoursMutedRecord(notificationID: id)
        reloadNotifications()
    }

    public func clearAllNotifications() {
        store.clearAllNotifications()
        clearQuietHoursMutedRecords()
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
                    recordQuietHoursMutedItem(silentItem, config: settings.alertRules.quietHours, at: now)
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
        if isQuietHours && !insertedIDs.isEmpty {
            let itemByID = Dictionary(batchItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for id in insertedIDs {
                if let mutedItem = itemByID[id] {
                    recordQuietHoursMutedItem(mutedItem, config: settings.alertRules.quietHours, at: now)
                }
            }
        }
        if isBackground && AlertRuleEvaluator.shouldAllowMacroRelease(rules: settings.alertRules, at: now) {
            for id in insertedIDs {
                if let cluster = clusterByID[id] {
                    await PreNewsNotificationScheduler.shared.postMacroReleaseNotification(cluster, settings: settings)
                }
            }
        }
    }

    // MARK: - Smart Quiet-Hours Digest (Overnight Collapse & Zero Badge Leak)

    /// Collapses alerts muted across an overnight Quiet Hours window (e.g. Mon 23:30 + Tue 02:15 for `22:00–07:00`)
    /// into a single deterministic session key anchored to the calendar day the window started.
    public nonisolated static func quietWindowSessionKey(
        for config: QuietHoursConfig,
        at date: Date,
        calendar: Calendar = .current
    ) -> String {
        let comps = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        let nowMinutes = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let startMinutes = config.startHour * 60 + config.startMinute
        let endMinutes = config.endHour * 60 + config.endMinute

        var anchorDate = calendar.startOfDay(for: date)
        if startMinutes > endMinutes && nowMinutes < endMinutes {
            anchorDate = calendar.date(byAdding: .day, value: -1, to: anchorDate)
                ?? anchorDate.addingTimeInterval(-86_400)
        }
        let anchorComps = calendar.dateComponents([.year, .month, .day], from: anchorDate)
        let y = anchorComps.year ?? 1970
        let m = anchorComps.month ?? 1
        let d = anchorComps.day ?? 1
        return String(
            format: "%04d-%02d-%02d|%02d:%02d-%02d:%02d",
            y, m, d,
            config.startHour, config.startMinute,
            config.endHour, config.endMinute
        )
    }

    public nonisolated static func buildQuietHoursDigest(
        records: [QuietHoursMutedRecord],
        config: QuietHoursConfig,
        at now: Date = Date(),
        calendar: Calendar = .current,
        dismissedSessionKeys: Set<String> = [],
        readSessionKeys: Set<String> = []
    ) -> QuietHoursDigestSummary? {
        guard !records.isEmpty else { return nil }
        let nowEpoch = now.timeIntervalSince1970
        let minAllowedEpoch = nowEpoch - quietDigestMaxAgeSeconds

        let activeSessionKey: String? = AlertRuleEvaluator.isInsideQuietHours(config, at: now, calendar: calendar)
            ? quietWindowSessionKey(for: config, at: now, calendar: calendar)
            : nil

        let eligible = records.filter { rec in
            guard rec.mutedAtEpochSeconds.isFinite,
                  rec.mutedAtEpochSeconds >= minAllowedEpoch,
                  !dismissedSessionKeys.contains(rec.sessionKey)
            else { return false }
            if let activeSessionKey, rec.sessionKey == activeSessionKey {
                return false
            }
            return true
        }
        guard !eligible.isEmpty else { return nil }

        let grouped = Dictionary(grouping: eligible, by: \.sessionKey)
        guard let latestSession = grouped.max(by: { lhs, rhs in
            let lMax = lhs.value.map(\.mutedAtEpochSeconds).max() ?? 0
            let rMax = rhs.value.map(\.mutedAtEpochSeconds).max() ?? 0
            if lMax != rMax { return lMax < rMax }
            return lhs.key < rhs.key
        }) else { return nil }

        let sessionKey = latestSession.key
        let sortedItems = latestSession.value.sorted { lhs, rhs in
            if lhs.mutedAtEpochSeconds != rhs.mutedAtEpochSeconds {
                return lhs.mutedAtEpochSeconds > rhs.mutedAtEpochSeconds
            }
            return lhs.notificationID < rhs.notificationID
        }

        var strongCount = 0
        var trapCount = 0
        var macroNewsCount = 0
        var symbolCounts: [String: Int] = [:]
        var symbolLatest: [String: TimeInterval] = [:]
        var notifIDs: [String] = []
        var seenNotifIDs: Set<String> = []

        for item in sortedItems {
            switch item.type {
            case .strongSignal: strongCount += 1
            case .trapAlert: trapCount += 1
            case .preNewsCountdown, .newsReleaseImpact: macroNewsCount += 1
            }
            if let sym = item.symbol, !sym.isEmpty {
                symbolCounts[sym, default: 0] += 1
                symbolLatest[sym] = max(symbolLatest[sym] ?? 0, item.mutedAtEpochSeconds)
            }
            if seenNotifIDs.insert(item.notificationID).inserted {
                notifIDs.append(item.notificationID)
            }
        }

        let topSymbols = symbolCounts.keys.sorted { lhs, rhs in
            let lc = symbolCounts[lhs, default: 0]
            let rc = symbolCounts[rhs, default: 0]
            if lc != rc { return lc > rc }
            let lt = symbolLatest[lhs, default: 0]
            let rt = symbolLatest[rhs, default: 0]
            if lt != rt { return lt > rt }
            return lhs < rhs
        }.prefix(4)

        let windowLabel: String = {
            if let pipeIdx = sessionKey.firstIndex(of: "|") {
                let rawWindow = String(sessionKey[sessionKey.index(after: pipeIdx)...])
                let parts = rawWindow.split(separator: "-")
                if parts.count == 2 {
                    return "\(parts[0]) – \(parts[1])"
                }
            }
            return config.formattedWindow
        }()

        let earliest = sortedItems.map(\.mutedAtEpochSeconds).min() ?? nowEpoch
        let latest = sortedItems.map(\.mutedAtEpochSeconds).max() ?? nowEpoch

        return QuietHoursDigestSummary(
            sessionKey: sessionKey,
            windowLabel: windowLabel,
            totalMutedCount: sortedItems.count,
            strongSignalCount: strongCount,
            trapAlertCount: trapCount,
            macroAndNewsCount: macroNewsCount,
            topSymbols: Array(topSymbols),
            mutedNotificationIDs: notifIDs,
            items: sortedItems,
            earliestEpochSeconds: earliest,
            latestEpochSeconds: latest,
            isRead: readSessionKeys.contains(sessionKey)
        )
    }

    public func refreshQuietHoursDigest(
        config: QuietHoursConfig,
        now: Date = Date(),
        calendar: Calendar = .current
    ) {
        self.lastQuietHoursConfig = config
        let records = loadQuietMutedRecords(pruningOlderThan: now.timeIntervalSince1970 - Self.quietRecordRetentionSeconds)
        let dismissed = loadStringSet(forKey: Self.quietDismissedSessionsKey)
        let read = loadStringSet(forKey: Self.quietReadSessionsKey)
        self.quietHoursDigest = Self.buildQuietHoursDigest(
            records: records,
            config: config,
            at: now,
            calendar: calendar,
            dismissedSessionKeys: dismissed,
            readSessionKeys: read
        )
    }

    public func markQuietHoursDigestRead() {
        guard let current = quietHoursDigest else { return }
        var read = loadStringSet(forKey: Self.quietReadSessionsKey)
        read.insert(current.sessionKey)
        saveStringSet(read, forKey: Self.quietReadSessionsKey)
        self.quietHoursDigest = QuietHoursDigestSummary(
            sessionKey: current.sessionKey,
            windowLabel: current.windowLabel,
            totalMutedCount: current.totalMutedCount,
            strongSignalCount: current.strongSignalCount,
            trapAlertCount: current.trapAlertCount,
            macroAndNewsCount: current.macroAndNewsCount,
            topSymbols: current.topSymbols,
            mutedNotificationIDs: current.mutedNotificationIDs,
            items: current.items,
            earliestEpochSeconds: current.earliestEpochSeconds,
            latestEpochSeconds: current.latestEpochSeconds,
            isRead: true
        )
    }

    public func dismissQuietHoursDigest() {
        guard let current = quietHoursDigest else { return }
        var dismissed = loadStringSet(forKey: Self.quietDismissedSessionsKey)
        dismissed.insert(current.sessionKey)
        saveStringSet(dismissed, forKey: Self.quietDismissedSessionsKey)
        self.quietHoursDigest = nil
    }

    private func recordQuietHoursMutedItem(
        _ item: NotificationItemSnapshot,
        config: QuietHoursConfig,
        at date: Date,
        calendar: Calendar = .current
    ) {
        self.lastQuietHoursConfig = config
        let sessionKey = Self.quietWindowSessionKey(for: config, at: date, calendar: calendar)
        let cutoff = date.timeIntervalSince1970 - Self.quietRecordRetentionSeconds
        var records = loadQuietMutedRecords(pruningOlderThan: cutoff)
        if !records.contains(where: { $0.notificationID == item.id && $0.sessionKey == sessionKey }) {
            records.append(QuietHoursMutedRecord(
                id: "\(sessionKey)::\(item.id)",
                notificationID: item.id,
                type: item.type,
                title: item.title,
                symbol: item.symbol,
                confidence: item.confidence,
                mutedAtEpochSeconds: date.timeIntervalSince1970,
                sessionKey: sessionKey
            ))
            if records.count > Self.maxQuietMutedRecords {
                records = Array(records.suffix(Self.maxQuietMutedRecords))
            }
            saveQuietMutedRecords(records)
        }
        refreshQuietHoursDigest(config: config, now: date, calendar: calendar)
    }

    private func pruneQuietHoursMutedRecord(notificationID: String) {
        var records = loadQuietMutedRecords(pruningOlderThan: nil)
        let before = records.count
        records.removeAll { $0.notificationID == notificationID }
        guard records.count != before else { return }
        saveQuietMutedRecords(records)
        if quietHoursDigest != nil {
            refreshQuietHoursDigest(config: lastQuietHoursConfig)
        }
    }

    private func clearQuietHoursMutedRecords() {
        defaults.removeObject(forKey: Self.quietMutedRecordsKey)
        self.quietHoursDigest = nil
    }

    private func loadQuietMutedRecords(pruningOlderThan cutoff: TimeInterval?) -> [QuietHoursMutedRecord] {
        guard let data = defaults.data(forKey: Self.quietMutedRecordsKey),
              let decoded = try? JSONDecoder().decode([QuietHoursMutedRecord].self, from: data)
        else { return [] }
        guard let cutoff else { return decoded }
        let kept = decoded.filter { $0.mutedAtEpochSeconds.isFinite && $0.mutedAtEpochSeconds >= cutoff }
        if kept.count != decoded.count {
            saveQuietMutedRecords(kept)
        }
        return kept
    }

    private func saveQuietMutedRecords(_ records: [QuietHoursMutedRecord]) {
        if let encoded = try? JSONEncoder().encode(records) {
            defaults.set(encoded, forKey: Self.quietMutedRecordsKey)
        }
    }

    private func loadStringSet(forKey key: String) -> Set<String> {
        Set(defaults.stringArray(forKey: key) ?? [])
    }

    private func saveStringSet(_ set: Set<String>, forKey key: String) {
        defaults.set(Array(set).sorted().suffix(64).map { $0 }, forKey: key)
    }
}
