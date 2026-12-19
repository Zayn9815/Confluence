import SwiftUI
import UIKit
import UserNotifications

/// 4-page first-run onboarding flow (and safe replay mode) with mandatory Risk Disclosure acknowledgement.
public struct OnboardingFlowView: View {
    public let isReplay: Bool
    public let onComplete: () -> Void

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var page = 0
    @State private var acceptedDisclosure: Bool
    @State private var notificationStatus: UNAuthorizationStatus = .notDetermined

    public init(isReplay: Bool = false, onComplete: @escaping () -> Void) {
        self.isReplay = isReplay
        self.onComplete = onComplete
        _acceptedDisclosure = State(initialValue: isReplay)
    }

    private var isNotificationsGranted: Bool {
        notificationStatus == .authorized || notificationStatus == .provisional || notificationStatus == .ephemeral
    }

    private var isNotificationsDenied: Bool {
        notificationStatus == .denied
    }

    public var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DesignTokens.Spacing.sm) {
                ConfluenceBrandMark(size: 30, showGlow: true)
                Text("Confluence")
                    .font(.system(.title3, design: theme.headerFontDesign, weight: .semibold))
                    .foregroundStyle(theme.textPrimary)
                Spacer(minLength: DesignTokens.Spacing.xs)
                if isReplay {
                    Button {
                        onComplete()
                    } label: {
                        Text("Close")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(theme.accent)
                            .minimumHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Close walkthrough")
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.xl)
            .padding(.top, DesignTokens.Spacing.md)

            TabView(selection: $page) {
                onboardingPage(
                    icon: "waveform.path.ecg",
                    accent: theme.accent,
                    title: "Deterministic Closed-Candle Analysis",
                    subtitle: "Confluence scans Crypto, FX, Gold, Indices, and US Stocks strictly on closed candles — dropping open forming bars to eliminate repainting.",
                    bullets: [
                        "ICT/SMC, Candlesticks, Momentum, Behavioral Traps & Macro News fused in pure Swift code.",
                        "All Entry, Stop Loss, TP1/TP2, and R:R numbers are computed deterministically."
                    ]
                ).tag(0)

                onboardingPage(
                    icon: "checkmark.shield.fill",
                    accent: theme.positive,
                    title: "Honest Scores & Causal Fill Rules",
                    subtitle: "No fake win rates or optimistic fills. Every passive outcome must first touch its Entry Zone within the fill window.",
                    bullets: [
                        "Raw Scores (0–100) are labeled Score until 100 resolved filled trades activate walk-forward Platt calibration.",
                        "Fill bars check SL only; same-bar SL + TP conflicts resolve pessimistically as SL first.",
                        "Every Win Rate shows sample size n and its exact Wilson 95% Confidence Interval."
                    ]
                ).tag(1)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(theme.neutralAccent)
                            .accessibilityHidden(true)
                        Text("Private, Read-Only & Keychain-First")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                        Text("Confluence works out of the box with free feeds and zero bundled secrets.")
                            .font(.subheadline)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                            ForEach([
                                "Optional Gemini, DeepSeek, OpenRouter, and Finnhub keys are stored strictly in your device's encrypted iOS Keychain.",
                                "Read-only terminal: never connects to brokers, never executes orders, never requests private trading keys."
                            ], id: \.self) { b in
                                HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.caption)
                                        .foregroundStyle(theme.neutralAccent)
                                        .padding(.top, 2)
                                        .accessibilityHidden(true)
                                    Text(b)
                                        .font(DesignTokens.Typography.body)
                                        .foregroundStyle(theme.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                        .padding(DesignTokens.Spacing.md)
                        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)

                        Button {
                            if isNotificationsDenied {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url, options: [:], completionHandler: nil)
                                }
                            } else {
                                Task {
                                    let status = await PreNewsNotificationScheduler.shared.requestAuthorizationIfNeeded()
                                    notificationStatus = status
                                }
                            }
                        } label: {
                            HStack(spacing: DesignTokens.Spacing.sm) {
                                Image(systemName: isNotificationsGranted ? "bell.badge.fill" : (isNotificationsDenied ? "bell.slash.fill" : "bell.fill"))
                                    .foregroundStyle(isNotificationsGranted ? theme.positive : (isNotificationsDenied ? theme.warning : theme.accent))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        isNotificationsGranted
                                            ? "Live Signal & Pre-News Alerts Enabled"
                                            : (isNotificationsDenied ? "Alerts Disabled in iOS Settings" : "Enable Signal & Pre-News Alerts (Optional)")
                                    )
                                    .font(DesignTokens.Typography.primaryLabel)
                                    .foregroundStyle(theme.textPrimary)
                                    .multilineTextAlignment(.leading)

                                    Text(
                                        isNotificationsDenied
                                            ? "Tap to open iOS Settings -> Confluence and allow notifications."
                                            : "Receive local alerts for new Strong setups, Trap alerts, and 15m/5m macro countdowns."
                                    )
                                    .font(DesignTokens.Typography.caption)
                                    .foregroundStyle(theme.textSecondary)
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(DesignTokens.Spacing.md)
                            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                            .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                        }
                        .buttonStyle(.plain)
                        .disabled(isNotificationsGranted)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.xl)
                    .padding(.vertical, DesignTokens.Spacing.lg)
                }
                .tag(2)

                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 42))
                            .foregroundStyle(theme.warning)
                            .accessibilityHidden(true)
                        Text("Risk Disclosure")
                            .font(.title2.weight(.bold))
                            .foregroundStyle(theme.textPrimary)
                        Text("Trading financial markets involves substantial risk of loss. Confluence provides deterministic analytical tools and position-sizing estimates for informational purposes only — not financial advice. Always verify prices, spreads, contract sizes, and risk directly with your broker.")
                            .font(.subheadline)
                            .foregroundStyle(theme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)

                        Toggle(isOn: $acceptedDisclosure) {
                            Text("I understand Confluence is a read-only analysis tool, not financial advice, and I am solely responsible for my trading decisions.")
                                .font(DesignTokens.Typography.primaryLabel)
                                .foregroundStyle(theme.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .tint(theme.accent)
                        .accessibilityIdentifier("onboarding.disclosureToggle")
                        .padding(DesignTokens.Spacing.md)
                        .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
                    }
                    .padding(.horizontal, DesignTokens.Spacing.xl)
                    .padding(.vertical, DesignTokens.Spacing.lg)
                }
                .tag(3)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))

            VStack(spacing: DesignTokens.Spacing.xs) {
                if page == 3 && !isReplay && !acceptedDisclosure {
                    Text("Accept the disclosure above to continue")
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(theme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }

                HStack {
                    if page > 0 {
                        Button {
                            withAnimation(reduceMotion ? nil : DesignTokens.Motion.standard) { page -= 1 }
                        } label: {
                            Text("Back")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.textSecondary)
                                .frame(minWidth: DesignTokens.Spacing.minHitTarget, minHeight: DesignTokens.Spacing.minHitTarget)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    Spacer()
                    if page < 3 {
                        Button {
                            withAnimation(reduceMotion ? nil : DesignTokens.Motion.standard) { page += 1 }
                        } label: {
                            Text("Next")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(theme.onAccent)
                                .padding(.horizontal, DesignTokens.Spacing.xxl)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(theme.accent, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("onboarding.next")
                    } else {
                        let canFinish = isReplay || acceptedDisclosure
                        Button {
                            onComplete()
                        } label: {
                            Text(isReplay ? "Done" : "Enter Confluence")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(canFinish ? theme.onAccent : theme.textSecondary)
                                .padding(.horizontal, DesignTokens.Spacing.xxl)
                                .frame(minHeight: DesignTokens.Spacing.minHitTarget)
                                .background(canFinish ? theme.accent : theme.surfaceElevated, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(!canFinish)
                        .accessibilityIdentifier("onboarding.enterButton")
                    }
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.xl)
            .padding(.top, DesignTokens.Spacing.xs)
            .padding(.bottom, DesignTokens.Spacing.xl)
        }
        .themedCanvasBackground()
        .interactiveDismissDisabled(!isReplay)
        .task {
            await refreshNotificationStatus()
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                Task {
                    await refreshNotificationStatus()
                }
            }
        }
    }

    private func refreshNotificationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        notificationStatus = settings.authorizationStatus
    }

    private func onboardingPage(icon: String, accent: Color, title: String, subtitle: String, bullets: [String]) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(alignment: .leading, spacing: DesignTokens.Spacing.md) {
                Image(systemName: icon)
                    .font(.system(size: 42))
                    .foregroundStyle(accent)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.title2.weight(.bold))
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xs) {
                    ForEach(bullets, id: \.self) { b in
                        HStack(alignment: .top, spacing: DesignTokens.Spacing.xs) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(accent)
                                .padding(.top, 2)
                                .accessibilityHidden(true)
                            Text(b)
                                .font(DesignTokens.Typography.body)
                                .foregroundStyle(theme.textSecondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(DesignTokens.Spacing.md)
                .contentCardSurface(elevated: false, cornerRadius: DesignTokens.Radius.card)
            }
            .padding(.horizontal, DesignTokens.Spacing.xl)
            .padding(.vertical, DesignTokens.Spacing.lg)
        }
    }
}
