import SwiftUI
import SignalEngine

public enum NotificationInboxFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case signals = "Signals"
    case traps = "Traps"
    case news = "News"

    public var id: String { rawValue }
}

/// Persistent stored-notification inbox (latest 250 alerts) with category filter chips,
/// UTC-aware Today / Earlier grouping, unread indicators, swipe-to-delete & mark-read, and tap-to-navigate.
public struct NotificationInboxSheet: View {
    @Bindable public var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var filter: NotificationInboxFilter = .all
    @State private var showClearConfirm: Bool = false

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private func computeFilteredAndPartitioned() -> (filtered: [NotificationItemSnapshot], today: [NotificationItemSnapshot], earlier: [NotificationItemSnapshot]) {
        let filtered = coordinator.notifications.filter { item in
            switch filter {
            case .all: return true
            case .signals: return item.type == .strongSignal
            case .traps: return item.type == .trapAlert
            case .news: return item.type == .preNewsCountdown || item.type == .newsReleaseImpact
            }
        }

        let useUTC = coordinator.settings.payload.useUTCTimeZone
        let todayDateKey = TimeDisplayFormatter.formatDate(Date().timeIntervalSince1970, useUTCTimeZone: useUTC)

        var today: [NotificationItemSnapshot] = []
        var earlier: [NotificationItemSnapshot] = []
        today.reserveCapacity(filtered.count)
        earlier.reserveCapacity(filtered.count)

        for item in filtered {
            let itemDateKey = TimeDisplayFormatter.formatDate(item.createdAt.timeIntervalSince1970, useUTCTimeZone: useUTC)
            if itemDateKey == todayDateKey {
                today.append(item)
            } else {
                earlier.append(item)
            }
        }
        return (filtered, today, earlier)
    }

    public var body: some View {
        let partitioned = computeFilteredAndPartitioned()

        NavigationStack {
            VStack(spacing: 0) {
                filterBar
                    .padding(.horizontal, DesignTokens.Spacing.md)
                    .padding(.vertical, DesignTokens.Spacing.xs)
                    .background(theme.surface)

                Divider().overlay(theme.hairline)

                if partitioned.filtered.isEmpty {
                    emptyState(hasAnyNotifications: !coordinator.notifications.isEmpty)
                } else {
                    List {
                        if !partitioned.today.isEmpty {
                            Section {
                                ForEach(partitioned.today) { item in
                                    notificationRow(item, isToday: true)
                                }
                            } header: {
                                Text("TODAY")
                                    .font(DesignTokens.Typography.caption.weight(.bold))
                                    .foregroundStyle(theme.textSecondary)
                            }
                            .listRowBackground(theme.surface)
                        }

                        if !partitioned.earlier.isEmpty {
                            Section {
                                ForEach(partitioned.earlier) { item in
                                    notificationRow(item, isToday: false)
                                }
                            } header: {
                                Text("EARLIER")
                                    .font(DesignTokens.Typography.caption.weight(.bold))
                                    .foregroundStyle(theme.textSecondary)
                            }
                            .listRowBackground(theme.surface)
                        }
                    }
                    .listStyle(.insetGrouped)
                    .scrollContentBackground(.hidden)
                }
            }
            .themedCanvasBackground()
            .navigationTitle("Notifications")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if coordinator.unreadNotificationCount > 0 {
                        Button("Mark All Read") {
                            coordinator.markAllNotificationsRead()
                        }
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.accent)
                    }
                }
                if !coordinator.notifications.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear All", role: .destructive) {
                            showClearConfirm = true
                        }
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.negative)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .font(DesignTokens.Typography.sectionTitle)
                }
            }
            .confirmationDialog(
                "Clear all stored notifications?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Clear All Notifications", role: .destructive) {
                    coordinator.clearAllNotifications()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Removes all saved alerts from your Notification Inbox.")
            }
        }
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(NotificationInboxFilter.allCases) { tab in
                    let selected = (filter == tab)
                    Button {
                        filter = tab
                    } label: {
                        Text(tab.rawValue)
                            .font(DesignTokens.Typography.secondary.weight(.semibold))
                            .foregroundStyle(selected ? theme.onAccent : theme.textSecondary)
                            .compactPillChrome(
                                fill: selected ? theme.accent : theme.surfaceElevated,
                                horizontalPadding: DesignTokens.Spacing.md
                            )
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
        }
    }

    private func emptyState(hasAnyNotifications: Bool) -> some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            Spacer()
            Image(systemName: hasAnyNotifications ? "line.3.horizontal.decrease.circle" : "bell.slash")
                .font(.largeTitle)
                .foregroundStyle(theme.textTertiary)
                .accessibilityHidden(true)

            if hasAnyNotifications && filter != .all {
                Text("No \(filter.rawValue) Alerts")
                    .font(theme.heroTitleFont)
                    .foregroundStyle(theme.textPrimary)
                Text("You have \(coordinator.notifications.count) stored notifications in other categories.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignTokens.Spacing.xxl)

                Button("Show All") {
                    filter = .all
                }
                .font(DesignTokens.Typography.primaryLabel)
                .foregroundStyle(theme.onAccent)
                .compactPillChrome(fill: theme.accent, horizontalPadding: DesignTokens.Spacing.lg)
                .buttonStyle(.plain)
            } else {
                Text("No Stored Alerts Yet")
                    .font(theme.heroTitleFont)
                    .foregroundStyle(theme.textPrimary)
                Text("Strong Signals, Behavioral Trap Warnings, Pre-News Countdowns, and Macro Release impacts are saved here automatically so nothing is lost when dismissed from the lock screen.")
                    .font(DesignTokens.Typography.secondary)
                    .foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignTokens.Spacing.xxl)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func formattedRowTimestamp(_ date: Date, isToday: Bool) -> String {
        let use24 = coordinator.settings.payload.use24HourTime
        let useUTC = coordinator.settings.payload.useUTCTimeZone
        if isToday {
            return TimeDisplayFormatter.formatShortTime(
                epochSeconds: date.timeIntervalSince1970,
                use24Hour: use24,
                useUTC: useUTC
            )
        }
        return TimeDisplayFormatter.formatDateTime(
            epochSeconds: date.timeIntervalSince1970,
            use24Hour: use24,
            useUTC: useUTC
        )
    }

    private func notificationRow(_ item: NotificationItemSnapshot, isToday: Bool) -> some View {
        let isHighConviction = (item.confidence ?? 0) >= 70.0
        let isLowScoreMuted = item.confidence.map { $0 < 50.0 } ?? false
        let rowAccent = isLowScoreMuted ? theme.textSecondary : accentColor(for: item)
        let timestampLabel = formattedRowTimestamp(item.createdAt, isToday: isToday)

        return Button {
            coordinator.handleNotificationTap(item)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.sm) {
                ZStack {
                    RoundedRectangle(cornerRadius: theme.controlRadius, style: .continuous)
                        .fill(rowAccent.opacity(isLowScoreMuted ? 0.10 : 0.16))
                        .frame(width: 34, height: 34)
                    Image(systemName: iconName(for: item))
                        .font(DesignTokens.Typography.sectionTitle)
                        .foregroundStyle(rowAccent)
                }
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    HStack(spacing: DesignTokens.Spacing.xs) {
                        if !item.isRead {
                            Circle()
                                .fill(theme.accent)
                                .frame(width: 8, height: 8)
                                .accessibilityHidden(true)
                        }
                        Text(item.title)
                            .font(DesignTokens.Typography.sectionTitle.weight(isHighConviction || !item.isRead ? .bold : .medium))
                            .foregroundStyle(isLowScoreMuted ? theme.textSecondary : theme.textPrimary)
                            .lineLimit(1)
                        Spacer()
                        Text(timestampLabel)
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textTertiary)
                    }

                    Text(item.subtitle)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(isLowScoreMuted ? theme.textTertiary : theme.textSecondary)
                        .lineLimit(2)

                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(item.type.displayName)
                            .font(DesignTokens.Typography.caption.weight(.semibold))
                            .foregroundStyle(rowAccent)
                        if let tf = item.timeframe {
                            Text("· \(tf.displayLabel)")
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textTertiary)
                        }
                        if let conf = item.confidence {
                            Text(WinRateBadgeView.rawScoreLabel(conf))
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(isHighConviction ? theme.accent : (isLowScoreMuted ? theme.textTertiary : theme.textSecondary))
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(
                                    isHighConviction ? theme.accentSubtle : theme.surfaceElevated,
                                    in: Capsule()
                                )
                        }
                    }
                }
            }
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .opacity(isLowScoreMuted ? 0.72 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(rowAccessibilityLabel(for: item, timestamp: timestampLabel))
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                coordinator.deleteNotification(id: item.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                coordinator.markNotificationRead(id: item.id, read: !item.isRead)
            } label: {
                Label(item.isRead ? "Unread" : "Read", systemImage: item.isRead ? "envelope.badge" : "envelope.open")
            }
            .tint(theme.accent)
        }
    }

    private func rowAccessibilityLabel(for item: NotificationItemSnapshot, timestamp: String) -> String {
        var parts: [String] = []
        if !item.isRead {
            parts.append("Unread")
        }
        parts.append(item.title)
        parts.append(item.subtitle)
        parts.append(item.type.displayName)
        if let tf = item.timeframe {
            parts.append(tf.displayLabel)
        }
        if let conf = item.confidence {
            parts.append(WinRateBadgeView.rawScoreLabel(conf))
        }
        parts.append(timestamp)
        return parts.joined(separator: ", ")
    }

    private func iconName(for item: NotificationItemSnapshot) -> String {
        switch item.type {
        case .strongSignal:
            return item.direction == .short ? "arrow.down.right.circle.fill" : "arrow.up.right.circle.fill"
        case .trapAlert:
            return "exclamationmark.triangle.fill"
        case .preNewsCountdown:
            return "clock.badge.exclamationmark.fill"
        case .newsReleaseImpact:
            return "newspaper.fill"
        }
    }

    private func accentColor(for item: NotificationItemSnapshot) -> Color {
        switch item.type {
        case .strongSignal:
            return item.direction == .short ? theme.negative : theme.positive
        case .trapAlert:
            return theme.warning
        case .preNewsCountdown:
            return theme.accent
        case .newsReleaseImpact:
            return theme.accent
        }
    }
}
