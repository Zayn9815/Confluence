import XCTest

/// Lean, zero-flake, zero-network XCUITest smoke suite for Confluence.
/// Launches the app with `--uitesting` (isolating UserDefaults + in-memory SwiftData + suppressing
/// automatic network scans, WebSockets, and system permission prompts) without injecting any mock data.
final class ConfluenceSmokeUITests: XCTestCase {

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    // MARK: - Helpers

    @MainActor
    private func launchApp(
        skipOnboarding: Bool = true,
        nativeChart: Bool = false
    ) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["--uitesting"]
        if skipOnboarding {
            args.append("--uitesting-skip-onboarding")
        }
        if nativeChart {
            args.append("--uitesting-native-chart")
        }
        app.launchArguments = args
        app.launch()
        return app
    }

    @MainActor
    private func assertNavBarTitle(_ expected: String, in app: XCUIApplication, timeout: TimeInterval = 8) {
        let navBar = app.navigationBars[expected].firstMatch
        if navBar.waitForExistence(timeout: timeout) {
            return
        }
        // Fallback for large-title / inline header variations in SwiftUI NavigationStack
        let staticHeader = app.navigationBars.staticTexts[expected].firstMatch
        XCTAssertTrue(
            staticHeader.waitForExistence(timeout: 3),
            "Expected navigation title '\(expected)' to appear"
        )
    }

    // MARK: - 1. 4-Page Onboarding & Mandatory Risk Disclosure Gate

    @MainActor
    func testOnboardingFourPagesAndMandatoryRiskDisclosureGate() {
        let app = launchApp(skipOnboarding: false, nativeChart: false)

        // Page 0
        XCTAssertTrue(
            app.staticTexts["Deterministic Closed-Candle Analysis"].waitForExistence(timeout: 10),
            "Onboarding page 0 headline should appear on fresh first-run launch"
        )

        // Advance through pages 0 -> 1 -> 2 -> 3 without triggering notification system prompt
        let nextButton = app.buttons["onboarding.next"].firstMatch
        for step in 1...3 {
            XCTAssertTrue(nextButton.waitForExistence(timeout: 5), "Expected Next button at onboarding step \(step)")
            nextButton.tap()
        }

        // Page 3: Risk Disclosure gate MUST keep Enter Confluence disabled until toggle is accepted
        XCTAssertTrue(
            app.staticTexts["Risk Disclosure"].waitForExistence(timeout: 6),
            "Expected Risk Disclosure page on final onboarding step"
        )
        let enterButton = app.buttons["onboarding.enterButton"].firstMatch
        XCTAssertTrue(enterButton.waitForExistence(timeout: 5))
        XCTAssertFalse(enterButton.isEnabled, "Enter Confluence must remain disabled before accepting Risk Disclosure")

        let disclosureSwitch = app.switches["onboarding.disclosureToggle"].firstMatch.exists
            ? app.switches["onboarding.disclosureToggle"].firstMatch
            : app.switches.firstMatch
        XCTAssertTrue(disclosureSwitch.waitForExistence(timeout: 5))
        disclosureSwitch.tap()

        // If SwiftUI Toggle hit target spanned full row, fall back to tapping right-hand switch thumb
        if !enterButton.isEnabled {
            disclosureSwitch.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }

        XCTAssertTrue(enterButton.isEnabled, "Enter Confluence must enable after accepting Risk Disclosure")
        enterButton.tap()

        // Main tab bar appears cleanly after onboarding completion
        XCTAssertTrue(
            app.tabBars.buttons["Signals"].waitForExistence(timeout: 8),
            "Main 5-tab navigation should appear immediately after completing onboarding"
        )
    }

    // MARK: - 2. 5-Tab Root Navigation Smoke

    @MainActor
    func testFiveTabNavigationAcrossAllRootTabs() {
        let app = launchApp(skipOnboarding: true, nativeChart: false)
        let tabs: [(tabTitle: String, navTitle: String)] = [
            ("Signals", "Confluence"),
            ("Journal", "Calibration Stats"),
            ("News", "News & Macro"),
            ("Markets", "Markets"),
            ("Settings", "Settings")
        ]

        XCTAssertTrue(app.tabBars.buttons["Signals"].waitForExistence(timeout: 10))
        for entry in tabs {
            let tabButton = app.tabBars.buttons[entry.tabTitle].firstMatch
            XCTAssertTrue(tabButton.waitForExistence(timeout: 5), "Tab '\(entry.tabTitle)' should exist")
            tabButton.tap()
            assertNavBarTitle(entry.navTitle, in: app)
        }
    }

    @MainActor
    private func element(withIdentifier id: String, in app: XCUIApplication) -> XCUIElement {
        let button = app.buttons[id].firstMatch
        if button.exists { return button }
        let cell = app.cells[id].firstMatch
        if cell.exists { return cell }
        return app.descendants(matching: .any)[id].firstMatch
    }

    // MARK: - 3. Settings Hub Controls & Appearance Drill-Down

    @MainActor
    func testSettingsHubControlsAndAppearanceDrillDown() {
        let app = launchApp(skipOnboarding: true, nativeChart: false)
        let settingsTab = app.tabBars.buttons["Settings"].firstMatch
        XCTAssertTrue(settingsTab.waitForExistence(timeout: 10))
        settingsTab.tap()
        assertNavBarTitle("Settings", in: app)

        // Drill down into Appearance & Feedback (top row in Settings List) and verify Theme & Accessibility section
        var appearanceRow = element(withIdentifier: "settings.row.appearance", in: app)
        if !appearanceRow.waitForExistence(timeout: 5) {
            appearanceRow = app.descendants(matching: .any)["settings.row.appearance"].firstMatch
        }
        XCTAssertTrue(appearanceRow.waitForExistence(timeout: 5), "Appearance & Feedback row must exist")
        appearanceRow.tap()

        assertNavBarTitle("Appearance & Feedback", in: app)
        let themeHeader = app.staticTexts["Theme & Accessibility"].firstMatch
        let upperThemeHeader = app.staticTexts["THEME & ACCESSIBILITY"].firstMatch
        XCTAssertTrue(
            themeHeader.waitForExistence(timeout: 5) || upperThemeHeader.waitForExistence(timeout: 2),
            "Theme & Accessibility section header should be visible inside Appearance & Feedback"
        )

        // Navigate back cleanly to Settings root
        let backButton = app.navigationBars.buttons.element(boundBy: 0)
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        assertNavBarTitle("Settings", in: app)

        // Toggle "Show Advanced Settings" and confirm value flips cleanly
        let advancedToggle = app.switches["settings.toggle.advanced"].firstMatch
        if !advancedToggle.exists || !advancedToggle.isHittable {
            app.swipeUp()
        }
        XCTAssertTrue(advancedToggle.waitForExistence(timeout: 5), "Advanced settings toggle must exist")
        let initialValue = advancedToggle.value as? String
        advancedToggle.tap()
        if (advancedToggle.value as? String) == initialValue {
            advancedToggle.coordinate(withNormalizedOffset: CGVector(dx: 0.92, dy: 0.5)).tap()
        }
        let updatedValue = advancedToggle.value as? String
        XCTAssertNotEqual(updatedValue, initialValue, "Toggling Show Advanced Settings must flip switch state")
    }

    // MARK: - 4. Markets Watchlist -> Native Full-Screen Chart Sheet Open & Clean Dismiss

    @MainActor
    func testMarketsWatchlistOpensAndDismissesFullScreenChartSheet() {
        let app = launchApp(skipOnboarding: true, nativeChart: true)
        let marketsTab = app.tabBars.buttons["Markets"].firstMatch
        XCTAssertTrue(marketsTab.waitForExistence(timeout: 10))
        marketsTab.tap()
        assertNavBarTitle("Markets", in: app)

        // Locate BTC/USDT row in watchlist (scrolling ScrollView if scanner/traps cards push it below fold)
        let scrollContainer = app.scrollViews.firstMatch
        var btcRow = element(withIdentifier: "markets.watchlist.row.BTC/USDT", in: app)
        var attempts = 0
        while (!btcRow.exists || !btcRow.isHittable) && attempts < 5 {
            if scrollContainer.exists {
                scrollContainer.swipeUp()
            } else {
                app.swipeUp()
            }
            btcRow = element(withIdentifier: "markets.watchlist.row.BTC/USDT", in: app)
            attempts += 1
        }
        XCTAssertTrue(btcRow.waitForExistence(timeout: 6), "BTC/USDT watchlist row should be reachable")
        btcRow.tap()

        // Verify FullScreenChartSheet opens with Done button and BTC/USDT navigation title
        let doneButton = element(withIdentifier: "chart.sheet.done", in: app)
        XCTAssertTrue(doneButton.waitForExistence(timeout: 8), "Full-screen chart sheet Done button should appear")

        let titlePredicate = NSPredicate(format: "label CONTAINS[c] %@", "BTC/USDT")
        let btcChartHeader = app.navigationBars.staticTexts.matching(titlePredicate).firstMatch
        let btcChartNavBar = app.navigationBars.matching(titlePredicate).firstMatch
        XCTAssertTrue(
            btcChartHeader.waitForExistence(timeout: 5) || btcChartNavBar.waitForExistence(timeout: 2),
            "Full-screen chart sheet should display BTC/USDT in its navigation bar"
        )

        // Dismiss sheet cleanly and return to Markets tab
        doneButton.tap()
        assertNavBarTitle("Markets", in: app, timeout: 6)
        XCTAssertFalse(doneButton.exists, "Full-screen chart sheet should dismiss cleanly")
    }
}
