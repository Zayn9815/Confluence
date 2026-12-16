import SwiftUI

@main
public struct ConfluenceApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var coordinator: MarketScannerCoordinator
    private let isRunningTests: Bool

    public init() {
        let args = ProcessInfo.processInfo.arguments
        let isUITesting = args.contains("--uitesting")
        let runningTests = isUITesting || (ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil)
        self.isRunningTests = runningTests

        let defaults: UserDefaults
        if isUITesting {
            let suiteName = "com.bilal.confluence.uitest.\(UUID().uuidString)"
            defaults = UserDefaults(suiteName: suiteName) ?? .standard
        } else if runningTests {
            defaults = UserDefaults(suiteName: "com.bilal.confluence.testhost") ?? .standard
        } else {
            defaults = .standard
        }

        let settings = AppSettingsStore(defaults: defaults)
        if isUITesting {
            if args.contains("--uitesting-skip-onboarding") {
                settings.payload.hasCompletedOnboarding = true
            }
            if args.contains("--uitesting-native-chart") {
                settings.setChartEngine(.nativeLevels)
            }
        }

        let store = ConfluenceDataStore(inMemory: runningTests)
        let coord = MarketScannerCoordinator(settings: settings, store: store)
        if !runningTests {
            NotificationCenterRouter.shared.registerAsDelegate()
            coord.crashLogStore.startMonitoring()
            coord.registerBackgroundTask()
        }
        _coordinator = State(initialValue: coord)
    }

    @State private var inactiveDisconnectTask: Task<Void, Never>?

    public var body: some Scene {
        WindowGroup {
            ConfluenceRootView(coordinator: coordinator)
                .onChange(of: scenePhase, initial: true) { _, newPhase in
                    guard !isRunningTests else { return }
                    switch newPhase {
                    case .active:
                        inactiveDisconnectTask?.cancel()
                        inactiveDisconnectTask = nil
                        SignalSoundEngine.shared.prepareHaptics()
                        coordinator.handleScenePhaseActive(true)
                    case .background:
                        inactiveDisconnectTask?.cancel()
                        inactiveDisconnectTask = nil
                        coordinator.handleScenePhaseActive(false)
                        coordinator.scheduleNextBackgroundRefresh()
                    case .inactive:
                        // Grace debounce (5s) avoids socket flicker during brief Control Center / FaceID pulls
                        // while still disconnecting if the user remains in App Switcher or on a phone call.
                        inactiveDisconnectTask?.cancel()
                        let coord = coordinator
                        inactiveDisconnectTask = Task { @MainActor in
                            try? await Task.sleep(for: .seconds(5))
                            guard !Task.isCancelled else { return }
                            coord.handleScenePhaseActive(false)
                        }
                    @unknown default:
                        break
                    }
                }
        }
    }
}
