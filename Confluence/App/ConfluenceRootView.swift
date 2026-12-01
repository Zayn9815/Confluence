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

    public var body: some View {
        let isBannerPresented = Binding<Bool>(
            get: { coordinator.activeBanner != nil },
            set: { if !$0 { coordinator.activeBanner = nil } }
        )
        let isOnboardingPresented = Binding<Bool>(
            get: { !coordinator.settings.payload.hasCompletedOnboarding },
            set: { if !$0 { coordinator.settings.payload.hasCompletedOnboarding = true } }
        )

        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                SignalsTabView(
                    coordinator: coordinator,
                    palette: palette,
                    isTabActive: selectedTab == 0,
                    onSelectTab: { target in
                        selectTab(target)
                    }
                )
                .toolbar(.hidden, for: .tabBar)
                .tag(0)

                NewsCalendarTabView(coordinator: coordinator, palette: palette)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(1)

                MarketsScannerTabView(coordinator: coordinator, palette: palette)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(2)

                StatsCalibrationTabView(coordinator: coordinator, palette: palette)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(3)

                SettingsTabView(coordinator: coordinator, palette: palette)
                    .toolbar(.hidden, for: .tabBar)
                    .tag(4)
            }

            sovereignFloatingBottomDock
                .padding(.horizontal, 14)
                .padding(.bottom, 6)
        }
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .environment(\.confluencePalette, palette)
        .tint(palette.champagneGold)
        .preferredColorScheme(coordinator.settings.payload.appearanceMode.colorScheme)
        .fullScreenCover(isPresented: isOnboardingPresented) {
            OnboardingFlowView(palette: palette) {
                coordinator.settings.payload.hasCompletedOnboarding = true
            }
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
        }
        .popup(isPresented: isBannerPresented) {
            if let banner = coordinator.activeBanner {
                floatingBannerView(banner)
                    .environment(\.confluencePalette, palette)
            }
        } customize: { params in
            params
                .type(.floater(verticalPadding: 16, horizontalPadding: 14, useSafeAreaInset: true))
                .position(.top)
                .animation(reduceMotion ? .linear(duration: 0.01) : .spring(response: 0.38, dampingFraction: 0.85))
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
            withAnimation(.snappy(duration: 0.22)) {
                selectedTab = index
            }
        }
    }

    private var sovereignFloatingBottomDock: some View {
        ZStack {
            // Smoked-glass capsule dock bar
            HStack(spacing: 0) {
                dockTabButton(title: "Signals", icon: "waveform.path.ecg", tag: 0)
                dockTabButton(title: "News", icon: "newspaper", tag: 1)

                // Spacer slot for center elevated diamond emblem (Stats & Journal)
                Spacer()
                    .frame(width: 72)

                dockTabButton(title: "Markets", icon: "chart.bar.fill", tag: 2)
                dockTabButton(title: "Settings", icon: "gearshape.fill", tag: 4)
            }
            .padding(.horizontal, 8)
            .frame(height: 62)
            .sovereignGlassCard(
                palette: palette,
                accent: palette.champagneGold,
                cornerRadius: 31,
                glowIntensity: 0.22
            )

            // Center Elevated Glowing Gold Confluence Emblem -> Stats & Journal (Tab 3)
            let isStatsSelected = (selectedTab == 3)
            Button {
                selectTab(3)
            } label: {
                ZStack {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    palette.champagneGold.opacity(isStatsSelected ? 0.42 : 0.24),
                                    palette.isLight ? palette.surface : Color(hex: 0x0A0D14, opacity: 0.96)
                                ],
                                center: .center,
                                startRadius: 4,
                                endRadius: 34
                            )
                        )
                        .frame(width: 62, height: 62)
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color(hex: 0xFFF2C6),
                                            palette.champagneGold,
                                            palette.champagneGold.opacity(0.45)
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: isStatsSelected ? 2.0 : 1.35
                                )
                        )
                        .shadow(
                            color: palette.champagneGold.opacity(isStatsSelected ? 0.65 : 0.36),
                            radius: isStatsSelected ? 14 : 9,
                            y: 2
                        )

                    ConfluenceBrandMark(size: 32, isLight: palette.isLight, showGlow: true)
                }
            }
            .buttonStyle(.plain)
            .offset(y: -12)
            .accessibilityLabel("Stats and Signal Journal")
            .accessibilityAddTraits(isStatsSelected ? .isSelected : [])
        }
        .frame(height: 72)
    }

    private func dockTabButton(title: String, icon: String, tag: Int) -> some View {
        let isSelected = (selectedTab == tag)
        return Button {
            selectTab(tag)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? palette.champagneGold : palette.secondaryInk)
                    .shadow(color: isSelected ? palette.champagneGold.opacity(0.55) : .clear, radius: 6)
                Text(title)
                    .font(.system(size: 9.5, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? palette.champagneGold : palette.secondaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isSelected {
                    Capsule()
                        .fill(
                            RadialGradient(
                                colors: [palette.champagneGold.opacity(palette.isLight ? 0.16 : 0.22), .clear],
                                center: .center,
                                startRadius: 2,
                                endRadius: 34
                            )
                        )
                        .padding(.vertical, 4)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func floatingBannerView(_ banner: FloatingAlertBanner) -> some View {
        let accent: Color = {
            switch banner.kind {
            case .strongSignal(let dir): return dir == .long ? palette.longEmerald : (dir == .short ? palette.shortCrimson : palette.champagneGold)
            case .trapAlert: return palette.trapAmber
            case .macroRelease: return palette.champagneGold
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
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 3)
                    .fill(accent)
                    .frame(width: 4, height: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(palette.primaryInk)
                    Text(banner.subtitle)
                        .font(.caption2)
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundStyle(palette.tertiaryInk)
            }
            .padding(12)
            .confluenceLiquidGlass(cornerRadius: 14, borderColor: accent.opacity(0.6))
            .shadow(color: .black.opacity(palette.isLight ? 0.14 : 0.28), radius: 12, y: 6)
        }
        .buttonStyle(.plain)
        .safeAreaPadding(.top, 4)
    }
}
