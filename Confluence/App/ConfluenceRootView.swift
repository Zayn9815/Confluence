import SwiftUI
import UIKit
import PopupView
import SignalEngine

public struct ConfluenceRootView: View {
    @Bindable var coordinator: MarketScannerCoordinator
    @Environment(\.colorScheme) private var systemScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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

            // Bottom canvas fade scrim so scrolling card content never bleeds behind the dock
            LinearGradient(
                colors: [
                    palette.canvas.opacity(0.0),
                    palette.canvas.opacity(palette.isLight ? 0.84 : 0.88),
                    palette.canvas
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .frame(height: 118)
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)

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
            TradingViewWebSessionManager.shared.handleMemoryWarning()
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
        let dockShape = RoundedRectangle(cornerRadius: 32, style: .continuous)
        let useSolidDock = reduceTransparency || palette.glassIntensity == .off || palette.isPureBlackAMOLED
        let dockFillOpacity: Double = useSolidDock ? 0.98 : (palette.isLight ? 0.92 : 0.90)

        return HStack(spacing: 2) {
            dockTabButton(title: "Signals", icon: "dot.radiowaves.left.and.right", tag: 0, activeTint: palette.themePreset.isLiquidGlassModern ? Color(hex: 0x0EA5E9) : palette.champagneGold)
            dockTabButton(title: "Journal", icon: "book.closed.fill", tag: 3, activeTint: palette.themePreset.isLiquidGlassModern ? Color(hex: 0x6366F1) : palette.champagneGold)
            dockTabButton(title: "News", icon: "newspaper.fill", tag: 1, activeTint: palette.themePreset.isLiquidGlassModern ? Color(hex: 0xEC4899) : palette.champagneGold)
            dockTabButton(title: "Markets", icon: "chart.bar.fill", tag: 2, activeTint: palette.themePreset.isLiquidGlassModern ? palette.longEmerald : palette.champagneGold)
            dockTabButton(title: "Settings", icon: "gearshape.fill", tag: 4, activeTint: palette.themePreset.isLiquidGlassModern ? Color(hex: 0x4652DF) : palette.champagneGold)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(height: 64)
        .background {
            ZStack {
                if !useSolidDock {
                    dockShape.fill(.regularMaterial)
                }
                dockShape.fill(palette.surface.opacity(dockFillOpacity))
            }
            .shadow(color: Color.black.opacity(palette.isLight ? 0.12 : 0.45), radius: 14, y: 6)
        }
        .overlay(
            dockShape.strokeBorder(
                palette.isPureBlackAMOLED
                    ? palette.border.opacity(0.9)
                    : palette.champagneGold.opacity(palette.isLight ? 0.25 : 0.32),
                lineWidth: 0.9
            )
        )
    }

    private func dockTabButton(title: String, icon: String, tag: Int, activeTint: Color) -> some View {
        let isSelected = (selectedTab == tag)
        return Button {
            selectTab(tag)
        } label: {
            VStack(spacing: 3) {
                Image(systemName: icon)
                    .font(.system(size: 17, weight: isSelected ? .bold : .medium))
                    .foregroundStyle(isSelected ? activeTint : palette.secondaryInk.opacity(0.75))
                    .shadow(color: isSelected ? activeTint.opacity(palette.isLight ? 0.25 : 0.55) : .clear, radius: 6)
                Text(title)
                    .font(.system(size: 10, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.primaryInk : palette.secondaryInk)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                if isSelected {
                    Capsule()
                        .fill(
                            palette.isLight
                                ? activeTint.opacity(0.11)
                                : activeTint.opacity(0.18)
                        )
                        .padding(.vertical, 2)
                        .padding(.horizontal, 2)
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
