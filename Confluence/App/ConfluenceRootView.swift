import SwiftUI
import UIKit
import PopupView
import SignalEngine

public struct ConfluenceRootView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedTab: Int = 0

    public init(coordinator: MarketScannerCoordinator) {
        self.coordinator = coordinator
    }

    private var effectiveColorScheme: ColorScheme {
        switch coordinator.settings.payload.appearanceMode {
        case .system: return systemScheme
        case .dark: return .dark
        case .light: return .light
        }
    }

    private var palette: ConfluencePalette {
        ConfluencePalette.resolve(
            colorScheme: effectiveColorScheme,
            usePureBlackAMOLED: coordinator.settings.payload.usePureBlackAMOLED,
            useColorBlindSafe: coordinator.settings.payload.useColorBlindSafePalette,
            increaseContrast: colorSchemeContrast == .increased,
            themePreset: coordinator.settings.payload.terminalThemePreset,
            glassIntensity: coordinator.settings.payload.liquidGlassIntensity
        )
    }

    private var designTheme: DesignTheme {
        DesignTheme.resolve(
            colorScheme: effectiveColorScheme,
            pureBlackOLED: coordinator.settings.payload.usePureBlackAMOLED,
            colorBlindSafe: coordinator.settings.payload.useColorBlindSafePalette,
            increaseContrast: colorSchemeContrast == .increased,
            themePreset: coordinator.settings.payload.terminalThemePreset
        )
    }

    public var body: some View {
        let isBannerPresented = Binding<Bool>(
            get: { coordinator.activeBanner != nil },
            set: { if !$0 { coordinator.activeBanner = nil } }
        )
        let isOnboardingPresented = Binding<Bool>(
            get: { !coordinator.settings.payload.hasCompletedOnboarding },
            set: { if !$0 { coordinator.settings.payload.hasCompletedOnboarding = true } }
        )

        TabView(selection: $selectedTab) {
            SignalsTabView(
                coordinator: coordinator,
                palette: palette,
                isTabActive: selectedTab == 0,
                onSelectTab: { target in
                    selectTab(target)
                }
            )
            .tabItem {
                Label("Signals", systemImage: "dot.radiowaves.left.and.right")
            }
            .tag(0)

            StatsCalibrationTabView(coordinator: coordinator, palette: palette)
                .tabItem {
                    Label("Journal", systemImage: "book.closed.fill")
                }
                .tag(3)

            NewsCalendarTabView(coordinator: coordinator, palette: palette)
                .tabItem {
                    Label("News", systemImage: "newspaper.fill")
                }
                .tag(1)

            MarketsScannerTabView(coordinator: coordinator, palette: palette)
                .tabItem {
                    Label("Markets", systemImage: "chart.bar.fill")
                }
                .tag(2)

            SettingsTabView(coordinator: coordinator, palette: palette)
                .tabItem {
                    Label("Settings", systemImage: "gearshape.fill")
                }
                .tag(4)
        }
        .nativeTabBarMinimizeOnScroll()
        .environment(\.designTheme, designTheme)
        .environment(\.confluencePalette, palette)
        .tint(designTheme.accent)
        .preferredColorScheme(coordinator.settings.payload.appearanceMode.colorScheme)
        .fullScreenCover(isPresented: isOnboardingPresented) {
            OnboardingFlowView(palette: palette) {
                coordinator.settings.payload.hasCompletedOnboarding = true
            }
            .environment(\.designTheme, designTheme)
            .environment(\.confluencePalette, palette)
        }
        .alert(
            "Scan not started",
            isPresented: Binding(
                get: { coordinator.scanBlockedMessage != nil },
                set: { if !$0 { coordinator.scanBlockedMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { coordinator.scanBlockedMessage = nil }
        } message: {
            Text(coordinator.scanBlockedMessage ?? "")
        }
        .sheet(isPresented: $coordinator.isNotificationInboxPresented) {
            NotificationInboxSheet(coordinator: coordinator, palette: palette)
                .environment(\.designTheme, designTheme)
                .environment(\.confluencePalette, palette)
        }
        .onChange(of: coordinator.pendingDeepLink, initial: true) { _, link in
            guard let link else { return }
            switch link {
            case .signal(let fingerprint, _, _, _):
                selectedTab = 0
                coordinator.highlightedSignalFingerprint = fingerprint
            case .news(let eventID):
                selectedTab = 1
                if let eventID, !eventID.isEmpty {
                    coordinator.highlightedNewsEventID = eventID
                }
                coordinator.pendingDeepLink = nil
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            coordinator.trimNonVisibleCaches()
            TradingViewWebSessionManager.shared.handleMemoryWarning()
        }
        .popup(isPresented: isBannerPresented) {
            if let banner = coordinator.activeBanner {
                floatingBannerView(banner)
                    .environment(\.designTheme, designTheme)
                    .environment(\.confluencePalette, palette)
            }
        } customize: { params in
            params
                .type(.floater(verticalPadding: DesignTokens.Spacing.md, horizontalPadding: DesignTokens.Spacing.md, useSafeAreaInset: true))
                .position(.top)
                .animation(reduceMotion ? .linear(duration: 0.01) : DesignTokens.Motion.standard)
                .autohideIn(4.5)
                .dragToDismiss(true)
                .closeOnTap(true)
        }
    }

    private func selectTab(_ index: Int) {
        guard selectedTab != index else { return }
        if reduceMotion {
            selectedTab = index
        } else {
            withAnimation(DesignTokens.Motion.standard) {
                selectedTab = index
            }
        }
    }

    private func floatingBannerView(_ banner: FloatingAlertBanner) -> some View {
        let accent: Color = {
            switch banner.kind {
            case .strongSignal(let dir):
                return dir == .long ? designTheme.positive : (dir == .short ? designTheme.negative : designTheme.accent)
            case .trapAlert:
                return designTheme.warning
            case .macroRelease:
                return designTheme.accent
            }
        }()

        return Button {
            if let fp = banner.targetSignalId {
                let category: SignalCategory = (banner.kind == .trapAlert) ? .trapAlert : .strongSignal
                coordinator.pendingDeepLink = .signal(fingerprint: fp, category: category, market: nil, symbol: nil)
                selectedTab = 0
            } else {
                selectedTab = (banner.kind == .macroRelease) ? 1 : 0
            }
            coordinator.activeBanner = nil
        } label: {
            HStack(spacing: DesignTokens.Spacing.sm) {
                RoundedRectangle(cornerRadius: DesignTokens.Spacing.xxs, style: .continuous)
                    .fill(accent)
                    .frame(width: DesignTokens.Spacing.xxs, height: DesignTokens.Spacing.xxl)
                VStack(alignment: .leading, spacing: DesignTokens.Spacing.xxs) {
                    Text(banner.title)
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(designTheme.textPrimary)
                        .lineLimit(1)
                    Text(banner.subtitle)
                        .font(DesignTokens.Typography.caption)
                        .foregroundStyle(designTheme.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: DesignTokens.Spacing.xs)
                Image(systemName: "chevron.right")
                    .font(DesignTokens.Typography.caption.weight(.semibold))
                    .foregroundStyle(designTheme.textTertiary)
            }
            .padding(DesignTokens.Spacing.sm)
            .frame(minHeight: DesignTokens.Spacing.minHitTarget)
            .liquidGlassControl(
                .regular,
                in: RoundedRectangle(cornerRadius: DesignTokens.Radius.inner, style: .continuous),
                interactive: true,
                tint: accent
            )
        }
        .buttonStyle(.plain)
        .safeAreaPadding(.top, DesignTokens.Spacing.xxs)
    }
}
