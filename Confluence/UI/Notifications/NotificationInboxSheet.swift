import SwiftUI
import SignalEngine

public enum NotificationInboxFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case signals = "Signals"
    case traps = "Traps"
    case news = "News"

    public var id: String { rawValue }
}

/// Persistent stored-notification inbox (latest 250 alerts) matching notifications.PNG:
/// Floating glass top pills (Mark All Read / Clear All / Done), category filter pills,
/// TODAY / EARLIER sections, and SapphireGlassCard alert rows whose titles wrap up to 2 lines without truncating.
public struct NotificationInboxSheet: View {
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette
    @Environment(\.designTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var filter: NotificationInboxFilter = .all
    @State private var showClearConfirm: Bool = false

    public init(coordinator: MarketScannerCoordinator, palette: ConfluencePalette) {
        self.coordinator = coordinator
        self.palette = palette
    }

    private var filteredItems: [NotificationItemSnapshot] {
        coordinator.notifications.filter { item in
            switch filter {
            case .all: return true
            case .signals: return item.type == .strongSignal
            case .traps: return item.type == .trapAlert
            case .news: return item.type == .preNewsCountdown || item.type == .newsReleaseImpact
            }
        }
    }

    private var todayItems: [NotificationItemSnapshot] {
        filteredItems.filter { Calendar.current.isDateInToday($0.createdAt) }
    }

    private var earlierItems: [NotificationItemSnapshot] {
        filteredItems.filter { !Calendar.current.isDateInToday($0.createdAt) }
    }

    public var body: some View {
        NavigationStack {
            VStack(spacing: DesignTokens.Spacing.sm) {
                topActionBar
                    .padding(.horizontal, DesignTokens.Spacing.lg)
                    .padding(.top, DesignTokens.Spacing.md)

                filterBar
                    .padding(.horizontal, DesignTokens.Spacing.lg)

                if filteredItems.isEmpty {
                    emptyState
                } else {
                    List {
                        if !todayItems.isEmpty {
                            Section {
                                ForEach(todayItems) { item in
                                    notificationRow(item)
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                        .listRowInsets(
                                            EdgeInsets(
                                                top: DesignTokens.Spacing.xs / 2,
                                                leading: DesignTokens.Spacing.lg,
                                                bottom: DesignTokens.Spacing.xs / 2,
                                                trailing: DesignTokens.Spacing.lg
                                            )
                                        )
                                }
                            } header: {
                                sectionHeader("TODAY")
                            }
                        }

                        if !earlierItems.isEmpty {
                            Section {
                                ForEach(earlierItems) { item in
                                    notificationRow(item)
                                        .listRowBackground(Color.clear)
                                        .listRowSeparator(.hidden)
                                        .listRowInsets(
                                            EdgeInsets(
                                                top: DesignTokens.Spacing.xs / 2,
                                                leading: DesignTokens.Spacing.lg,
                                                bottom: DesignTokens.Spacing.xs / 2,
                                                trailing: DesignTokens.Spacing.lg
                                            )
                                        )
                                }
                            } header: {
                                sectionHeader("EARLIER")
                            }
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                }
            }
            .themedCanvasBackground(isTabRoot: true)
            .toolbar(.hidden, for: .navigationBar)
            .confirmationDialog(
                "Clear all stored notifications?",
                isPresented: $showClearConfirm,
                titleVisibility: .visible
            ) {
                Button("Clear All Notifications", role: .destructive) {
                    coordinator.clearAllNotifications()
                }
                Button("Cancel", role: .cancel) {}
            }
        }
    }

    // MARK: - Top Floating Glass Pills (Mark All Read | Clear All · Done)

    private var topActionBar: some View {
        SapphireGlassContainer(spacing: DesignTokens.Spacing.sm) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                if coordinator.unreadNotificationCount > 0 {
                    Button {
                        coordinator.markAllNotificationsRead()
                    } label: {
                        Text("Mark All Read")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.accentGlow)
                            .padding(.horizontal, DesignTokens.Spacing.lg)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .liquidGlassControl(.regular, interactive: true)
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: DesignTokens.Spacing.xs)

                HStack(spacing: DesignTokens.Spacing.md) {
                    if !coordinator.notifications.isEmpty {
                        Button {
                            showClearConfirm = true
                        } label: {
                            Text("Clear All")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.negative)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        dismiss()
                    } label: {
                        Text("Done")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DesignTokens.Spacing.lg)
                .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            }
        }
    }

    // MARK: - Category Filter Pills (All | Signals | Traps | News)

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            SapphireGlassContainer(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ForEach(NotificationInboxFilter.allCases) { tab in
                        let selected = (filter == tab)
                        SapphireFilterPillButton(title: tab.rawValue, isSelected: selected) {
                            if reduceMotion {
                                filter = tab
                            } else {
                                withAnimation(DesignTokens.Motion.quick) {
                                    filter = tab
                                }
                            }
                        }
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(DesignTokens.Typography.caption.weight(.bold))
            .tracking(0.8)
            .foregroundStyle(theme.textSecondary)
            .padding(.top, DesignTokens.Spacing.xs)
            .padding(.bottom, DesignTokens.Spacing.xxs)
    }

    private var emptyState: some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            Spacer()
            SapphireIconTile(systemImage: "bell.slash", tint: theme.accent, size: 52, cornerRadius: DesignTokens.Radius.inner)
            Text("No Stored Alerts Yet")
                .font(.headline.weight(.bold))
                .foregroundStyle(theme.textPrimary)
            Text("Strong Signals, Behavioral Trap Warnings, Pre-News Countdowns, and Macro Release impacts are saved here automatically so nothing is lost when dismissed from the lock screen.")
                .font(DesignTokens.Typography.secondary)
                .foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, DesignTokens.Spacing.xxxl)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Notification Card Row (SapphireGlassCard · 2-Line Wrapping Title)

    private func notificationRow(_ item: NotificationItemSnapshot) -> some View {
        let isHighConviction = (item.confidence ?? 0) >= 70.0
        let isLowScoreMuted = item.confidence.map { $0 < 50.0 } ?? false
        let rowAccent = isLowScoreMuted ? theme.textSecondary : accentColor(for: item)

        return Button {
            coordinator.handleNotificationTap(item)
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: DesignTokens.Spacing.md) {
                SapphireIconTile(
                    systemImage: iconName(for: item),
                    tint: rowAccent,
                    size: 42,
                    cornerRadius: DesignTokens.Radius.control
                )

                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            if !item.isRead {
                                Circle()
                                    .fill(theme.accentGlow)
                                    .frame(width: 7, height: 7)
                                    .accessibilityHidden(true)
                            }
                            Text(item.title)
                                .font(.subheadline.weight(isHighConviction || !item.isRead ? .bold : .semibold))
                                .foregroundStyle(isLowScoreMuted ? theme.textSecondary : theme.textPrimary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                                .layoutPriority(1)
                        }

                        Spacer(minLength: DesignTokens.Spacing.xs)

                        Text(item.createdAt, style: .relative)
                            .font(DesignTokens.Typography.compactValue)
                            .foregroundStyle(theme.textSecondary)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }

                    Text(item.subtitle)
                        .font(DesignTokens.Typography.secondary)
                        .foregroundStyle(theme.textSecondary)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)

                    HStack(spacing: DesignTokens.Spacing.xs) {
                        Text(shortTypeLabel(for: item))
                            .font(DesignTokens.Typography.caption.weight(.bold))
                            .foregroundStyle(typeLabelColor(for: item, muted: isLowScoreMuted))

                        if let tf = item.timeframe {
                            Text("·")
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(theme.textTertiary)
                            Text(tf.displayLabel)
                                .font(DesignTokens.Typography.compactValue)
                                .foregroundStyle(theme.textSecondary)
                        }

                        if let conf = item.confidence {
                            let scoreInt = Int(conf.rounded())
                            Text("\(scoreInt)/100")
                                .font(DesignTokens.Typography.compactValue.weight(.bold))
                                .foregroundStyle(theme.accentGlow)
                                .padding(.horizontal, DesignTokens.Spacing.xs)
                                .padding(.vertical, 2)
                                .background(theme.accent.opacity(0.22), in: Capsule())
                                .overlay(Capsule().strokeBorder(theme.accentGlow.opacity(0.35), lineWidth: 0.6))
                        }

                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(DesignTokens.Spacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
            .sapphireGlassCard(cornerRadius: DesignTokens.Radius.card)
            .opacity(isLowScoreMuted ? 0.78 : 1.0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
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

    private func shortTypeLabel(for item: NotificationItemSnapshot) -> String {
        switch item.type {
        case .strongSignal: return "Signal"
        case .trapAlert: return "Trap"
        case .preNewsCountdown, .newsReleaseImpact: return "News"
        }
    }

    private func typeLabelColor(for item: NotificationItemSnapshot, muted: Bool) -> Color {
        if muted { return theme.textSecondary }
        switch item.type {
        case .strongSignal: return theme.positive
        case .trapAlert: return theme.warning
        case .preNewsCountdown, .newsReleaseImpact: return theme.accentGlow
        }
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
        case .preNewsCountdown, .newsReleaseImpact:
            return theme.accent
        }
    }
}
