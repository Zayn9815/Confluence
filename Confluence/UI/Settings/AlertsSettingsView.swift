import SwiftUI
import UIKit
import UserNotifications
import SignalEngine

/// Settings Category 2: Alerts (Permissions, Category Toggles, Quiet Hours, Per-Market Alert Rules & Pre-News).
public struct AlertsSettingsView: View {
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var authorizationStatus: UNAuthorizationStatus = .notDetermined

    private let weekdayEntries: [(dayNum: Int, shortLabel: String, fullName: String)] = [
        (1, "S", "Sunday"),
        (2, "M", "Monday"),
        (3, "T", "Tuesday"),
        (4, "W", "Wednesday"),
        (5, "T", "Thursday"),
        (6, "F", "Friday"),
        (7, "S", "Saturday")
    ]

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private func refreshAuthState() async {
        await coordinator.refreshNotificationStatus()
        authorizationStatus = await PreNewsNotificationScheduler.shared.authorizationStatus()
    }

    public var body: some View {
        Form {
            Section("System Notification Permission") {
                HStack(spacing: DesignTokens.Spacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("iOS Notifications")
                            .font(DesignTokens.Typography.body)
                            .foregroundStyle(theme.textPrimary)
                        HStack(spacing: DesignTokens.Spacing.xxs) {
                            Image(systemName: statusIconName)
                                .font(DesignTokens.Typography.caption)
                                .foregroundStyle(statusColor)
                                .accessibilityHidden(true)
                            Text(coordinator.notificationStatusDescription)
                                .font(DesignTokens.Typography.secondary)
                                .foregroundStyle(statusColor)
                        }
                    }
                    Spacer(minLength: DesignTokens.Spacing.xs)

                    if authorizationStatus == .denied {
                        Button("Open iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.accent)
                        .buttonStyle(.borderless)
                        .minimumHitTarget()
                    } else if authorizationStatus == .notDetermined {
                        Button("Allow Notifications") {
                            Task {
                                await coordinator.requestNotifications()
                                authorizationStatus = await PreNewsNotificationScheduler.shared.authorizationStatus()
                            }
                        }
                        .font(DesignTokens.Typography.primaryLabel)
                        .foregroundStyle(theme.accent)
                        .buttonStyle(.borderless)
                        .minimumHitTarget()
                    } else {
                        Button("iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                openURL(url)
                            }
                        }
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textSecondary)
                        .buttonStyle(.borderless)
                        .minimumHitTarget()
                    }
                }
                .frame(minHeight: DesignTokens.Spacing.minHitTarget)

                HStack(spacing: DesignTokens.Spacing.sm) {
                    Text("Stored Bell Inbox")
                        .font(DesignTokens.Typography.body)
                        .foregroundStyle(theme.textPrimary)
                    Spacer()
                    Text("\(coordinator.notifications.count) saved · \(coordinator.unreadNotificationCount) unread")
                        .font(DesignTokens.Typography.compactValue)
                        .foregroundStyle(theme.textSecondary)
                }
                .accessibilityElement(children: .combine)

                Button {
                    coordinator.isNotificationInboxPresented = true
                } label: {
                    Label("Open Notification Inbox", systemImage: "bell.badge")
                        .frame(maxWidth: .infinity, minHeight: DesignTokens.Spacing.minHitTarget, alignment: .leading)
                }
                .foregroundStyle(theme.accent)
            }
            .listRowBackground(theme.surface)

            Section {
                Toggle("Strong setup alerts", isOn: $coordinator.settings.payload.alertRules.allowStrongSignals)
                Toggle("Behavioral trap warnings", isOn: $coordinator.settings.payload.alertRules.allowTrapAlerts)
                Toggle("Pre-news reminders", isOn: $coordinator.settings.payload.alertRules.allowPreNewsCountdowns)
                Toggle("Major economic release impacts", isOn: $coordinator.settings.payload.alertRules.allowMacroReleases)
            } header: {
                SettingsSectionHeader(SettingHelpKey.alertCategories.copy.label, helpKey: .alertCategories)
            }
            .listRowBackground(theme.surface)

            Section {
                Toggle("Enable quiet hours", isOn: $coordinator.settings.payload.alertRules.quietHours.enabled)

                if coordinator.settings.payload.alertRules.quietHours.enabled {
                    Picker("Start hour", selection: $coordinator.settings.payload.alertRules.quietHours.startHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d:00", h))
                                .monospacedDigit()
                                .tag(h)
                        }
                    }

                    Picker("End hour", selection: $coordinator.settings.payload.alertRules.quietHours.endHour) {
                        ForEach(0..<24, id: \.self) { h in
                            Text(String(format: "%02d:00", h))
                                .monospacedDigit()
                                .tag(h)
                        }
                    }

                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                        Text("Active days (\(coordinator.settings.payload.alertRules.quietHours.formattedWindow))")
                            .font(DesignTokens.Typography.secondary)
                            .foregroundStyle(theme.textSecondary)
                            .monospacedDigit()

                        weekdaySelector
                    }
                    .padding(.vertical, DesignTokens.Spacing.xxs)
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.quietHours.copy.label, helpKey: .quietHours)
            } footer: {
                Text(SettingHelpKey.quietHours.copy.subtitle)
            }
            .listRowBackground(theme.surface)

            Section {
                ForEach(MarketClass.allCases, id: \.self) { market in
                    NavigationLink {
                        MarketAlertRuleDetailView(market: market, coordinator: coordinator)
                    } label: {
                        let rule = coordinator.settings.payload.alertRules.rule(for: market)
                        HStack(spacing: DesignTokens.Spacing.sm) {
                            Text(market.displayName)
                                .font(DesignTokens.Typography.body)
                                .foregroundStyle(theme.textPrimary)
                            Spacer()
                            if !rule.enabled {
                                Label("Muted", systemImage: "bell.slash")
                                    .font(DesignTokens.Typography.secondary)
                                    .foregroundStyle(theme.textTertiary)
                            } else {
                                let floorText = rule.minScoreOverride.map { "Score ≥\(Int(max(70.0, $0).rounded()))" } ?? "Global"
                                Text("ON · \(floorText)")
                                    .font(DesignTokens.Typography.compactValue.weight(.semibold))
                                    .foregroundStyle(theme.positive)
                            }
                        }
                        .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                    }
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.perMarketAlertRules.copy.label, helpKey: .perMarketAlertRules)
            }
            .listRowBackground(theme.surface)

            Section {
                Picker("Calendar alert impact", selection: $coordinator.settings.payload.calendarPushImpactFilter) {
                    ForEach(CalendarImpactFilter.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }

                Toggle("Pre-news reminder (15 min before)", isOn: $coordinator.settings.payload.preNewsLead15m)
                Toggle("Pre-news reminder (5 min before)", isOn: $coordinator.settings.payload.preNewsLead5m)
                Toggle(isOn: $coordinator.settings.payload.pauseSignalsDuringPreNewsWindow) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.pauseDuringPreNews.copy.label)
                        ConfluenceInfoButton(.pauseDuringPreNews)
                    }
                }
            } header: {
                SettingsSectionHeader(SettingHelpKey.preNewsCountdowns.copy.label, helpKey: .preNewsCountdowns)
            } footer: {
                Text(SettingHelpKey.preNewsCountdowns.copy.subtitle)
            }
            .listRowBackground(theme.surface)

            Section("Risk Protection") {
                Toggle(isOn: $coordinator.settings.payload.autoSuppressCrisisAlerts) {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Text(SettingHelpKey.crisisAlertSuppression.copy.label)
                        ConfluenceInfoButton(.crisisAlertSuppression)
                    }
                }
            }
            .listRowBackground(theme.surface)
        }
        .tint(theme.accent)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("Alerts")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshAuthState()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task { await refreshAuthState() }
            }
        }
        .onChange(of: coordinator.settings.payload.alertRules) { _, _ in
            Task { await coordinator.reschedulePreNewsCountdownsNow() }
        }
        .onChange(of: coordinator.settings.payload.preNewsLead15m) { _, _ in
            Task { await coordinator.reschedulePreNewsCountdownsNow() }
        }
        .onChange(of: coordinator.settings.payload.preNewsLead5m) { _, _ in
            Task { await coordinator.reschedulePreNewsCountdownsNow() }
        }
        .onChange(of: coordinator.settings.payload.calendarPushImpactFilter) { _, _ in
            Task { await coordinator.reschedulePreNewsCountdownsNow() }
        }
    }

    private var statusIconName: String {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return "checkmark.circle.fill"
        case .denied: return "exclamationmark.triangle.fill"
        case .notDetermined: return "bell.badge"
        @unknown default: return "questionmark.circle"
        }
    }

    private var statusColor: Color {
        switch authorizationStatus {
        case .authorized, .provisional, .ephemeral: return theme.positive
        case .denied: return theme.negative
        case .notDetermined: return theme.warning
        @unknown default: return theme.textSecondary
        }
    }

    @ViewBuilder
    private var weekdaySelector: some View {
        if dynamicTypeSize.isAccessibilitySize {
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: DesignTokens.Spacing.minHitTarget), spacing: DesignTokens.Spacing.xxs)],
                spacing: DesignTokens.Spacing.xxs
            ) {
                ForEach(weekdayEntries, id: \.dayNum) { entry in
                    weekdayButton(entry)
                }
            }
        } else {
            HStack(spacing: 0) {
                ForEach(weekdayEntries, id: \.dayNum) { entry in
                    weekdayButton(entry)
                }
            }
        }
    }

    private func weekdayButton(_ entry: (dayNum: Int, shortLabel: String, fullName: String)) -> some View {
        let active = coordinator.settings.payload.alertRules.quietHours.activeWeekdays.contains(entry.dayNum)
        return Button {
            if active {
                coordinator.settings.payload.alertRules.quietHours.activeWeekdays.remove(entry.dayNum)
            } else {
                coordinator.settings.payload.alertRules.quietHours.activeWeekdays.insert(entry.dayNum)
            }
        } label: {
            Text(entry.shortLabel)
                .font(DesignTokens.Typography.secondary.weight(.bold))
                .foregroundStyle(active ? theme.onAccent : theme.textSecondary)
                .frame(width: 34, height: 34)
                .background(active ? theme.accent : theme.surfaceElevated, in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(active ? Color.clear : theme.hairline, lineWidth: 0.75)
                )
                .frame(maxWidth: .infinity)
                .minimumHitTarget()
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(entry.fullName)
        .accessibilityValue(active ? "Quiet hours active" : "Inactive")
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

private struct MarketAlertRuleDetailView: View {
    let market: MarketClass
    @Bindable var coordinator: MarketScannerCoordinator

    @Environment(\.designTheme) private var theme

    private var clampedGlobalFloor: Double {
        min(95.0, max(70.0, coordinator.settings.payload.minimumConfidencePercent))
    }

    private func binding<T>(_ keyPath: WritableKeyPath<MarketAlertRule, T>) -> Binding<T> {
        Binding(
            get: { coordinator.settings.payload.alertRules.rule(for: market)[keyPath: keyPath] },
            set: { newValue in
                var current = coordinator.settings.payload.alertRules.rule(for: market)
                current[keyPath: keyPath] = newValue
                coordinator.settings.payload.alertRules.marketRules[market] = current
            }
        )
    }

    var body: some View {
        let rule = coordinator.settings.payload.alertRules.rule(for: market)
        Form {
            Section("Delivery Channels") {
                Toggle("Enable \(market.displayName) Alerts", isOn: binding(\.enabled))
                if rule.enabled {
                    Toggle("Push Notifications", isOn: binding(\.allowPush))
                    Toggle("In-App Banner", isOn: binding(\.allowBanner))
                    Toggle("Alert Sound", isOn: binding(\.allowSound))
                }
            }
            .listRowBackground(theme.surface)

            if rule.enabled {
                Section {
                    Toggle("Custom Minimum Score Override", isOn: Binding(
                        get: { rule.minScoreOverride != nil },
                        set: { enabled in
                            var current = coordinator.settings.payload.alertRules.rule(for: market)
                            current.minScoreOverride = enabled ? clampedGlobalFloor : nil
                            coordinator.settings.payload.alertRules.marketRules[market] = current
                        }
                    ))

                    if let overrideVal = rule.minScoreOverride {
                        let clampedOverride = min(95.0, max(70.0, overrideVal))
                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            HStack {
                                Text("\(market.displayName) Alert Score Floor")
                                    .font(DesignTokens.Typography.body)
                                    .foregroundStyle(theme.textPrimary)
                                Spacer()
                                Text(WinRateBadgeView.rawScoreLabel(clampedOverride))
                                    .font(DesignTokens.Typography.primaryValue)
                                    .foregroundStyle(theme.accent)
                            }
                            Slider(
                                value: Binding(
                                    get: { clampedOverride },
                                    set: { val in
                                        var current = coordinator.settings.payload.alertRules.rule(for: market)
                                        current.minScoreOverride = min(95.0, max(70.0, val))
                                        coordinator.settings.payload.alertRules.marketRules[market] = current
                                    }
                                ),
                                in: 70...95,
                                step: 1
                            )
                        }
                    }
                } header: {
                    Text("Score Threshold")
                } footer: {
                    Text("When OFF, inherits the global Strong Signal raw score gate (\(WinRateBadgeView.rawScoreLabel(clampedGlobalFloor))).")
                }
                .listRowBackground(theme.surface)
            }
        }
        .tint(theme.accent)
        .scrollContentBackground(.hidden)
        .themedCanvasBackground()
        .navigationTitle("\(market.displayName) Alerts")
        .navigationBarTitleDisplayMode(.inline)
    }
}
