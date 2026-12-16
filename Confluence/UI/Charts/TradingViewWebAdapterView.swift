import Foundation
import CryptoKit
import SwiftUI
import UIKit
import WebKit
import Observation
import SignalEngine

// MARK: - LiveContainer-Proof Encrypted Cookie Vault Record

internal struct PersistedWebCookieRecord: Codable, Sendable, Equatable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresEpochSeconds: TimeInterval?
    let isSecure: Bool
    let isHTTPOnly: Bool
    let sameSitePolicy: String?
    let version: Int

    init(
        name: String,
        value: String,
        domain: String,
        path: String = "/",
        expiresEpochSeconds: TimeInterval? = nil,
        isSecure: Bool = true,
        isHTTPOnly: Bool = true,
        sameSitePolicy: String? = nil,
        version: Int = 0
    ) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.expiresEpochSeconds = expiresEpochSeconds
        self.isSecure = isSecure
        self.isHTTPOnly = isHTTPOnly
        self.sameSitePolicy = sameSitePolicy
        self.version = version
    }

    init(cookie: HTTPCookie) {
        self.name = cookie.name
        self.value = cookie.value
        self.domain = cookie.domain
        self.path = cookie.path
        self.expiresEpochSeconds = cookie.expiresDate?.timeIntervalSince1970
        self.isSecure = cookie.isSecure
        self.isHTTPOnly = cookie.isHTTPOnly
        self.sameSitePolicy = cookie.sameSitePolicy?.rawValue
        self.version = cookie.version
    }

    func toHTTPCookie(nowEpochSeconds: TimeInterval) -> HTTPCookie? {
        guard TradingViewWebSessionManager.isStrictTradingViewCookieDomain(domain) else {
            return nil
        }
        if let exp = expiresEpochSeconds, exp <= nowEpochSeconds {
            return nil
        }
        var props: [HTTPCookiePropertyKey: Any] = [
            .name: name,
            .value: value,
            .domain: domain,
            .path: path,
            .version: version
        ]
        if let exp = expiresEpochSeconds {
            props[.expires] = Date(timeIntervalSince1970: exp)
        }
        if isSecure {
            props[.secure] = "TRUE"
        }
        if isHTTPOnly {
            props[HTTPCookiePropertyKey("HttpOnly")] = "TRUE"
        }
        if let sameSite = sameSitePolicy, !sameSite.isEmpty {
            props[.sameSitePolicy] = sameSite
        }
        return HTTPCookie(properties: props)
    }
}

internal enum CookieVaultLoadResult: Sendable, Equatable {
    case loaded([PersistedWebCookieRecord])
    case empty
    case transientFailure

    var records: [PersistedWebCookieRecord] {
        if case .loaded(let items) = self {
            return items
        }
        return []
    }
}

internal actor CookieVaultStorage {
    static let defaultSealedFileName = "tv_session_cookies.sealed"
    static let defaultLegacyPlaintextFileName = "tv_session_cookies.json"

    private let directoryURLProvider: @Sendable () -> URL?
    private let sealedFileName: String
    private let legacyFileName: String
    private let keyDataProvider: @Sendable () async throws -> Data
    private var clearedUpToGeneration: UInt64? = nil
    private var mutationSequence: UInt64 = 0
    private var clearedSequence: UInt64 = 0

    init(
        directoryURL: URL? = nil,
        sealedFileName: String = CookieVaultStorage.defaultSealedFileName,
        legacyFileName: String = CookieVaultStorage.defaultLegacyPlaintextFileName,
        keyDataProvider: (@Sendable () async throws -> Data)? = nil
    ) {
        if let explicitDir = directoryURL {
            self.directoryURLProvider = { explicitDir }
        } else {
            self.directoryURLProvider = {
                FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            }
        }
        self.sealedFileName = sealedFileName
        self.legacyFileName = legacyFileName
        self.keyDataProvider = keyDataProvider ?? {
            try await KeychainStore.shared.readOrCreateSymmetricKeyData()
        }
    }

    func sealedVaultURL() -> URL? {
        directoryURLProvider()?.appendingPathComponent(sealedFileName, isDirectory: false)
    }

    func legacyPlaintextURL() -> URL? {
        directoryURLProvider()?.appendingPathComponent(legacyFileName, isDirectory: false)
    }

    private func isWriteBlocked(generation: UInt64?, startSequence: UInt64) -> Bool {
        if clearedSequence > startSequence {
            return true
        }
        if let generation, let clearedGen = clearedUpToGeneration, generation <= clearedGen {
            return true
        }
        return false
    }

    @discardableResult
    func save(_ records: [PersistedWebCookieRecord], generation: UInt64? = nil) async -> Bool {
        await saveInternal(records, generation: generation, startSequence: mutationSequence)
    }

    private func saveInternal(
        _ records: [PersistedWebCookieRecord],
        generation: UInt64?,
        startSequence: UInt64
    ) async -> Bool {
        if isWriteBlocked(generation: generation, startSequence: startSequence) {
            return false
        }
        let filtered = records.filter {
            TradingViewWebSessionManager.isStrictTradingViewCookieDomain($0.domain)
        }
        guard !filtered.isEmpty else {
            clear(upToGeneration: generation)
            return true
        }
        guard let url = sealedVaultURL() else { return false }
        do {
            let keyData = try await keyDataProvider()
            if isWriteBlocked(generation: generation, startSequence: startSequence) {
                return false
            }
            guard keyData.count == 32 else { return false }
            let key = SymmetricKey(data: keyData)

            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

            let plaintext = try JSONEncoder().encode(filtered)
            let sealedBox = try AES.GCM.seal(plaintext, using: key)
            guard let combined = sealedBox.combined else { return false }

            if isWriteBlocked(generation: generation, startSequence: startSequence) {
                return false
            }
            try combined.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])

            var mutableURL = url
            var resourceValues = URLResourceValues()
            resourceValues.isExcludedFromBackup = true
            try? mutableURL.setResourceValues(resourceValues)

            // Ensure any legacy plaintext file is permanently removed ONLY after sealed storage succeeds on disk.
            if FileManager.default.fileExists(atPath: url.path),
               let legacy = legacyPlaintextURL(),
               FileManager.default.fileExists(atPath: legacy.path) {
                try? FileManager.default.removeItem(at: legacy)
            }
            return true
        } catch {
            // Non-fatal: WebKit's default store still holds cookies in-process.
            return false
        }
    }

    func load() async -> CookieVaultLoadResult {
        let startSequence = mutationSequence
        let fm = FileManager.default
        if let url = sealedVaultURL(), fm.fileExists(atPath: url.path) {
            let combined: Data
            do {
                combined = try Data(contentsOf: url)
            } catch {
                return .transientFailure
            }
            let keyData: Data
            do {
                keyData = try await keyDataProvider()
            } catch {
                return .transientFailure
            }
            if clearedSequence > startSequence {
                return .empty
            }
            guard keyData.count == 32 else {
                return .transientFailure
            }
            let key = SymmetricKey(data: keyData)
            guard let box = try? AES.GCM.SealedBox(combined: combined),
                  let plaintext = try? AES.GCM.open(box, using: key),
                  let records = try? JSONDecoder().decode([PersistedWebCookieRecord].self, from: plaintext)
            else {
                return .transientFailure
            }
            // Defensively remove any stray legacy plaintext file now that sealed vault decrypted cleanly.
            if let legacy = legacyPlaintextURL(), fm.fileExists(atPath: legacy.path) {
                try? fm.removeItem(at: legacy)
            }
            let valid = records.filter {
                TradingViewWebSessionManager.isStrictTradingViewCookieDomain($0.domain)
            }
            return valid.isEmpty ? .empty : .loaded(valid)
        }

        // One-time migration from legacy plaintext `tv_session_cookies.json` -> AES-GCM `.sealed` + delete plaintext.
        if let legacy = legacyPlaintextURL(), fm.fileExists(atPath: legacy.path) {
            let legacyData: Data
            do {
                legacyData = try Data(contentsOf: legacy)
            } catch {
                return .transientFailure
            }
            let migrated: [PersistedWebCookieRecord]
            if let decoded = try? JSONDecoder().decode([PersistedWebCookieRecord].self, from: legacyData) {
                migrated = decoded.filter {
                    TradingViewWebSessionManager.isStrictTradingViewCookieDomain($0.domain)
                }
            } else {
                migrated = []
            }

            if migrated.isEmpty {
                try? fm.removeItem(at: legacy)
                return .empty
            }

            let saved = await saveInternal(migrated, generation: nil, startSequence: startSequence)
            if clearedSequence > startSequence {
                return .empty
            }
            if saved, let sealedURL = sealedVaultURL(), fm.fileExists(atPath: sealedURL.path) {
                if fm.fileExists(atPath: legacy.path) {
                    try? fm.removeItem(at: legacy)
                }
                return .loaded(migrated)
            }
            // Keychain/disk save failed transiently: preserve legacy plaintext for retry on next unlock.
            return .transientFailure
        }

        return .empty
    }

    func clear(upToGeneration generation: UInt64? = nil) {
        mutationSequence &+= 1
        clearedSequence = mutationSequence
        if let generation {
            if let existing = clearedUpToGeneration {
                if generation > existing {
                    clearedUpToGeneration = generation
                }
            } else {
                clearedUpToGeneration = generation
            }
        }
        let fm = FileManager.default
        if let sealed = sealedVaultURL(), fm.fileExists(atPath: sealed.path) {
            try? fm.removeItem(at: sealed)
        }
        if let legacy = legacyPlaintextURL(), fm.fileExists(atPath: legacy.path) {
            try? fm.removeItem(at: legacy)
        }
    }
}

// MARK: - Leak-Free Script Message Handler

@MainActor
private final class WeakTVScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: TradingViewWebSessionManager?

    init(owner: TradingViewWebSessionManager) {
        self.owner = owner
        super.init()
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard message.frameInfo.isMainFrame,
              message.frameInfo.securityOrigin.`protocol`.lowercased() == "https",
              TradingViewWebSessionManager.isStrictTradingViewHost(message.frameInfo.securityOrigin.host)
        else { return }
        owner?.handleScriptMessage(name: message.name, body: message.body)
    }
}

// MARK: - MainActor WebKit Delegate Bridge

@MainActor
private final class TradingViewWebDelegateProxy: NSObject, WKNavigationDelegate, WKUIDelegate, WKHTTPCookieStoreObserver {
    weak var manager: TradingViewWebSessionManager?

    init(manager: TradingViewWebSessionManager) {
        self.manager = manager
        super.init()
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        let preferDesktop = manager?.preferDesktop ?? false
        preferences.preferredContentMode = preferDesktop ? .desktop : .mobile

        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel, preferences)
            return
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            let lowerURL = url.absoluteString.lowercased()
            let isSubframe = (navigationAction.targetFrame?.isMainFrame == false)
            if lowerURL == "about:blank" || (isSubframe && lowerURL == "about:srcdoc") {
                decisionHandler(.allow, preferences)
            } else {
                decisionHandler(.cancel, preferences)
            }
            return
        }
        if scheme == "blob" {
            decisionHandler(.allow, preferences)
            return
        }
        if scheme == "https",
           let host = url.host?.lowercased(),
           TradingViewWebSessionManager.isAllowedWebNavigationHost(host) {
            decisionHandler(.allow, preferences)
            return
        }
        // Route external user-tapped HTTP(S) links out to Safari instead of hijacking the persistent WebView
        if navigationAction.navigationType == .linkActivated,
           (scheme == "https" || scheme == "http") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        decisionHandler(.cancel, preferences)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        manager?.handleNavigationStart()
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        manager?.handleObservedURL(webView.url)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        manager?.handleNavigationFinish(url: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        manager?.handleNavigationError(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        manager?.handleNavigationError(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        manager?.handleWebContentProcessTerminated()
    }

    // MARK: WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let url = navigationAction.request.url else { return nil }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "https",
           let host = url.host?.lowercased(),
           TradingViewWebSessionManager.isAllowedWebNavigationHost(host) {
            if navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == false {
                webView.load(navigationAction.request)
            }
        } else if navigationAction.navigationType == .linkActivated,
                  (scheme == "https" || scheme == "http") {
            UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        return nil
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async {
        await presentAlert(message: message)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo
    ) async -> Bool {
        await presentConfirm(message: message)
    }

    // MARK: WKHTTPCookieStoreObserver

    func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        manager?.scheduleCookieVaultFlush()
    }

    // MARK: Scene-Safe Alert Presentation (Never UIApplication.shared.windows)

    private func topMostViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
        let keyWindow = scenes
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
            ?? scenes.flatMap(\.windows).first
        var top = keyWindow?.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }

    @MainActor
    private final class ResumeOnce {
        var didResume = false
        var timeoutTask: Task<Void, Never>?
    }

    private func presentAlert(message: String) async {
        guard let presenter = topMostViewController(), presenter.presentedViewController == nil else { return }
        let state = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let resumeOnce: @MainActor () -> Void = {
                guard !state.didResume else { return }
                state.didResume = true
                state.timeoutTask?.cancel()
                state.timeoutTask = nil
                continuation.resume()
            }
            let alert = UIAlertController(title: "TradingView", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                resumeOnce()
            })
            presenter.present(alert, animated: true) {
                if alert.presentingViewController == nil {
                    resumeOnce()
                }
            }
            if !state.didResume {
                state.timeoutTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled, !state.didResume else { return }
                    alert.dismiss(animated: false)
                    resumeOnce()
                }
            }
        }
    }

    private func presentConfirm(message: String) async -> Bool {
        guard let presenter = topMostViewController(), presenter.presentedViewController == nil else { return false }
        let state = ResumeOnce()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            let resumeOnce: @MainActor (Bool) -> Void = { result in
                guard !state.didResume else { return }
                state.didResume = true
                state.timeoutTask?.cancel()
                state.timeoutTask = nil
                continuation.resume(returning: result)
            }
            let alert = UIAlertController(title: "TradingView", message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                resumeOnce(false)
            })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                resumeOnce(true)
            })
            presenter.present(alert, animated: true) {
                if alert.presentingViewController == nil {
                    resumeOnce(false)
                }
            }
            if !state.didResume {
                state.timeoutTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(30))
                    guard !Task.isCancelled, !state.didResume else { return }
                    alert.dismiss(animated: false)
                    resumeOnce(false)
                }
            }
        }
    }
}

// MARK: - Persistent TradingView Full Web Session Manager

/// Singleton persistent `WKWebView` session manager for **TradingView Full Web**.
/// - Lazily constructs the `WKWebView` ONLY when the user selects the `TradingView Web` engine.
/// - Preserves TradingView login, chart layouts, drawings, and watchlists across sheet dismissals,
///   app restarts, SideStore re-signs, and LiveContainer launches via an AES-GCM encrypted Cookie Vault
///   at `Application Support/tv_session_cookies.sealed` (backed by a device-only Keychain key and excluded
///   from iCloud/Finder backups; migrates and deletes legacy plaintext `tv_session_cookies.json`).
/// - Locks navigation strictly to TradingView + auth/captcha allowlist and suppresses mobile web
///   "Open in App" nag banners via zero-reflow `addedNodes` observation with 15s auto-disconnect.
@MainActor
@Observable
public final class TradingViewWebSessionManager {
    public static let shared = TradingViewWebSessionManager()

    public private(set) var canGoBack: Bool = false
    public private(set) var canGoForward: Bool = false
    public private(set) var estimatedProgress: Double = 0
    public private(set) var isLoading: Bool = false
    public private(set) var hasCompletedFirstPaint: Bool = false
    public private(set) var currentURL: URL? = nil
    public private(set) var loadErrorMessage: String? = nil
    public private(set) var isCleanModeEnabled: Bool = false
    public private(set) var preferDesktop: Bool = false

    public var hasRetainedWebView: Bool {
        webView != nil
    }

    private var webView: WKWebView?
    private var delegateProxy: TradingViewWebDelegateProxy?
    private var scriptHandler: WeakTVScriptMessageHandler?
    private var urlObservation: NSKeyValueObservation?
    private var progressObservation: NSKeyValueObservation?
    private var backObservation: NSKeyValueObservation?
    private var forwardObservation: NSKeyValueObservation?
    private var hasLoadedInitialPage: Bool = false
    internal private(set) var hasCompletedInitialCookieReseed: Bool = false
    private var lastSyncedKey: String? = nil
    @ObservationIgnored internal private(set) var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored internal private(set) var cookieWriteGeneration: UInt64 = 0
    @ObservationIgnored private var reseedToken: UInt64 = 0
    @ObservationIgnored internal private(set) var isReseedingCookies: Bool = false
    @ObservationIgnored internal private(set) var isInitialLoadPending: Bool = false
    @ObservationIgnored internal private(set) var reseedTask: Task<Void, Never>?
    @ObservationIgnored internal private(set) var cookieFlushTask: Task<Void, Never>?
    @ObservationIgnored internal private(set) var backgroundFlushTask: Task<Void, Never>?
    @ObservationIgnored internal private(set) var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored private var backgroundFlushTaskID: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var backgroundFlushToken: UInt64 = 0
    private let cookieVault: CookieVaultStorage
    private let cookieRecordsProvider: (@MainActor () async -> [PersistedWebCookieRecord])?
    private let idleTeardownDelay: Duration
    private let cookieFlushDelay: Duration
    private let autoLoadInitialRequest: Bool

    private static let scriptBridgeName = "confluenceBridge"
    private static let defaultChartURLString = "https://www.tradingview.com/chart/"

    internal init(
        cookieVault: CookieVaultStorage = CookieVaultStorage(),
        cookieRecordsProvider: (@MainActor () async -> [PersistedWebCookieRecord])? = nil,
        idleTeardownDelay: Duration = .seconds(30),
        cookieFlushDelay: Duration = .milliseconds(500),
        autoLoadInitialRequest: Bool = true
    ) {
        self.cookieVault = cookieVault
        self.cookieRecordsProvider = cookieRecordsProvider
        self.idleTeardownDelay = idleTeardownDelay
        self.cookieFlushDelay = cookieFlushDelay
        self.autoLoadInitialRequest = autoLoadInitialRequest
    }

    // MARK: - Lazy WebView Lifecycle

    /// Returns the persistent `WKWebView`, creating it lazily and restoring any saved session cookies
    /// before firing the initial navigation.
    public func obtainWebView(
        initialSymbol: String,
        initialTimeframe: Timeframe,
        preferDesktop: Bool,
        isDark: Bool,
        chartPalette: ConfluenceChartPalette? = nil
    ) -> WKWebView {
        lifecycleGeneration &+= 1
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        if self.preferDesktop != preferDesktop {
            self.preferDesktop = preferDesktop
        }
        if let existing = webView {
            existing.customUserAgent = nil
            existing.configuration.defaultWebpagePreferences.preferredContentMode = preferDesktop ? .desktop : .mobile
            applyTheme(isDark: isDark, chartPalette: chartPalette, to: existing)
            if !hasLoadedInitialPage || isInitialLoadPending || isReseedingCookies {
                seedCookiesAndLoadInitial(
                    webView: existing,
                    fallbackSymbol: initialSymbol,
                    fallbackTimeframe: initialTimeframe,
                    isDark: isDark
                )
            }
            return existing
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.defaultWebpagePreferences.preferredContentMode = preferDesktop ? .desktop : .mobile
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let contentController = WKUserContentController()
        let userScript = WKUserScript(
            source: Self.injectedAugmentationJS,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        contentController.addUserScript(userScript)

        let bridge = WeakTVScriptMessageHandler(owner: self)
        self.scriptHandler = bridge
        contentController.add(bridge, name: Self.scriptBridgeName)
        config.userContentController = contentController

        let wv = WKWebView(frame: .zero, configuration: config)
        // Leave customUserAgent nil so WebKit emits the authentic native iOS / macOS Safari UA
        // matching preferredContentMode (.mobile vs .desktop) with zero stale iOS-version pinning.
        wv.customUserAgent = nil
        wv.allowsBackForwardNavigationGestures = false
        wv.isOpaque = false
        wv.scrollView.contentInsetAdjustmentBehavior = .never
        applyTheme(isDark: isDark, chartPalette: chartPalette, to: wv)

        let proxy = TradingViewWebDelegateProxy(manager: self)
        self.delegateProxy = proxy
        wv.navigationDelegate = proxy
        wv.uiDelegate = proxy
        config.websiteDataStore.httpCookieStore.add(proxy)

        installObservers(on: wv)
        self.webView = wv

        seedCookiesAndLoadInitial(
            webView: wv,
            fallbackSymbol: initialSymbol,
            fallbackTimeframe: initialTimeframe,
            isDark: isDark
        )
        return wv
    }

    /// Called when the chart sheet dismantles: flushes cookies and schedules an idle WebView teardown
    /// after 30 seconds off-screen so rapid chart switching stays instant while reclaiming 150–300 MB
    /// promptly when charts aren't being used (login & layouts remain preserved in WebKit + Cookie Vault).
    public func detachFromHost() {
        let gen = lifecycleGeneration
        let delay = idleTeardownDelay
        scheduleCookieVaultFlush()
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self, self.lifecycleGeneration == gen else { return }
            if self.webView?.superview == nil {
                await self.teardownWebViewKeepingCookies(expectedGeneration: gen)
            }
        }
    }

    /// Immediately tears down an off-screen `WKWebView` on iOS memory pressure while preserving
    /// TradingView session cookies and saved layout URL (never interrupts an actively mounted sheet).
    public func handleMemoryWarning() {
        guard webView != nil, webView?.superview == nil else { return }
        let gen = lifecycleGeneration
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            await self?.teardownWebViewKeepingCookies(expectedGeneration: gen)
        }
    }

    internal func teardownWebViewKeepingCookies(
        expectedGeneration: UInt64,
        persistCookiesFirst: Bool = true
    ) async {
        guard lifecycleGeneration == expectedGeneration, webView != nil, webView?.superview == nil else { return }
        if persistCookiesFirst {
            await persistCookiesNow(expectedGeneration: expectedGeneration)
        }
        guard lifecycleGeneration == expectedGeneration, let wv = webView, wv.superview == nil else { return }

        lifecycleGeneration &+= 1
        reseedToken &+= 1
        reseedTask?.cancel()
        reseedTask = nil
        isReseedingCookies = false
        isInitialLoadPending = false
        cookieFlushTask?.cancel()
        cookieFlushTask = nil
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        urlObservation?.invalidate()
        urlObservation = nil
        progressObservation?.invalidate()
        progressObservation = nil
        backObservation?.invalidate()
        forwardObservation?.invalidate()
        backObservation = nil
        forwardObservation = nil

        if let proxy = delegateProxy {
            WKWebsiteDataStore.default().httpCookieStore.remove(proxy)
        }
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.scriptBridgeName)
        wv.removeFromSuperview()

        webView = nil
        delegateProxy = nil
        scriptHandler = nil
        hasLoadedInitialPage = false
        hasCompletedInitialCookieReseed = false
        hasCompletedFirstPaint = false
        lastSyncedKey = nil
        isLoading = false
        estimatedProgress = 0
        consecutiveCrashReloadCount = 0
    }

    public func updateAppearance(isDark: Bool, chartPalette: ConfluenceChartPalette? = nil) {
        guard let wv = webView else { return }
        applyTheme(isDark: isDark, chartPalette: chartPalette, to: wv)
    }

    public func setPreferDesktop(_ newValue: Bool) {
        guard preferDesktop != newValue else { return }
        preferDesktop = newValue
        if let wv = webView {
            wv.customUserAgent = nil
            wv.configuration.defaultWebpagePreferences.preferredContentMode = newValue ? .desktop : .mobile
            wv.reload()
        }
    }

    public func setCleanMode(_ enabled: Bool) {
        isCleanModeEnabled = enabled
        applyCleanModeJS()
    }

    public func toggleCleanMode() {
        setCleanMode(!isCleanModeEnabled)
    }

    // MARK: - Navigation & Sync Controls

    public func goBack() {
        webView?.goBack()
    }

    public func goForward() {
        webView?.goForward()
    }

    public func reload() {
        loadErrorMessage = nil
        consecutiveCrashReloadCount = 0
        if let wv = webView {
            if wv.url == nil {
                let target = savedChartURL() ?? URL(string: Self.defaultChartURLString)!
                wv.load(URLRequest(url: target))
            } else {
                wv.reload()
            }
        }
    }

    /// Base pair/interval deduplication key (preserved for backward compatibility).
    public static func syncKey(for symbol: String, timeframe: Timeframe) -> String {
        let tvSymbol = TradingViewSymbolMapper.tradingViewSymbol(for: symbol)
        let tvInterval = TradingViewSymbolMapper.interval(for: timeframe)
        return "\(tvSymbol)|\(tvInterval)"
    }

    /// Theme-aware deduplication key so Dark/Light appearance switches reload `?theme=dark|light`.
    public static func syncKey(for symbol: String, timeframe: Timeframe, isDark: Bool) -> String {
        "\(syncKey(for: symbol, timeframe: timeframe))|\(isDark ? "dark" : "light")"
    }

    /// Synchronizes the persistent WebView to `(symbol, timeframe, isDark)` ONLY when the target tuple
    /// differs from `lastSyncedKey`, preserving any saved user chart layout path (`/chart/<layoutId>/`).
    /// While initial cookie reseed or load is pending, delegates through `seedCookiesAndLoadInitial` so
    /// navigation never bypasses cookie restoration or strands `hasCompletedInitialCookieReseed`.
    public func syncIfNeeded(symbol: String, timeframe: Timeframe, isDark: Bool = true) {
        let key = Self.syncKey(for: symbol, timeframe: timeframe, isDark: isDark)
        guard lastSyncedKey != key else { return }
        syncToSymbol(symbol, timeframe: timeframe, isDark: isDark)
    }

    /// 1-tap **Sync Pair** action: navigates to the active Confluence symbol & timeframe while
    /// preserving any saved user chart layout path (`/chart/<layoutId>/`).
    public func syncToSymbol(_ symbol: String, timeframe: Timeframe, isDark: Bool = true) {
        guard let wv = webView else { return }
        loadErrorMessage = nil
        if isInitialLoadPending || isReseedingCookies {
            seedCookiesAndLoadInitial(
                webView: wv,
                fallbackSymbol: symbol,
                fallbackTimeframe: timeframe,
                isDark: isDark
            )
            return
        }
        lastSyncedKey = Self.syncKey(for: symbol, timeframe: timeframe, isDark: isDark)
        let targetURL = Self.buildSyncURL(
            symbol: symbol,
            timeframe: timeframe,
            existingURL: currentURL ?? savedChartURL(),
            isDark: isDark
        )
        wv.load(URLRequest(url: targetURL))
    }

    /// Pure helper preserving `/chart/<layoutId>/` path while replacing `symbol`, `interval`, and `theme` query items.
    public static func buildSyncURL(
        symbol: String,
        timeframe: Timeframe,
        existingURL: URL?,
        isDark: Bool = true
    ) -> URL {
        let tvSymbol = TradingViewSymbolMapper.tradingViewSymbol(for: symbol)
        let tvInterval = TradingViewSymbolMapper.interval(for: timeframe)

        var basePath = "/chart/"
        if let url = existingURL,
           let host = url.host?.lowercased(),
           Self.isStrictTradingViewHost(host),
           url.path.hasPrefix("/chart") {
            basePath = url.path.isEmpty ? "/chart/" : url.path
        }

        var components = URLComponents()
        components.scheme = "https"
        components.host = "www.tradingview.com"
        components.path = basePath
        components.queryItems = [
            URLQueryItem(name: "symbol", value: tvSymbol),
            URLQueryItem(name: "interval", value: tvInterval),
            URLQueryItem(name: "theme", value: isDark ? "dark" : "light")
        ]
        return components.url ?? URL(string: defaultChartURLString)!
    }

    // MARK: - Cookie Vault Persistence (LiveContainer & SideStore Safe, AES-GCM Encrypted Off-MainActor I/O)

    /// Flushes `tradingview.com` cookies from `WKWebsiteDataStore.default().httpCookieStore`
    /// into the AES-GCM encrypted `Application Support/tv_session_cookies.sealed` vault immediately on app backgrounding,
    /// and immediately tears down any off-screen WebView to release WebContent RAM before Jetsam.
    public func flushCookieVaultOnBackground() {
        guard webView != nil else { return }
        let gen = lifecycleGeneration
        cookieFlushTask?.cancel()
        backgroundFlushTask?.cancel()
        idleTeardownTask?.cancel()
        idleTeardownTask = nil

        backgroundFlushToken &+= 1
        let flushToken = backgroundFlushToken
        if backgroundFlushTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundFlushTaskID)
            backgroundFlushTaskID = .invalid
        }
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "ConfluenceTVCookieFlush") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self,
                      self.backgroundFlushToken == flushToken,
                      self.backgroundFlushTaskID != .invalid
                else { return }
                UIApplication.shared.endBackgroundTask(self.backgroundFlushTaskID)
                self.backgroundFlushTaskID = .invalid
            }
        }
        backgroundFlushTaskID = taskID
        backgroundFlushTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.persistCookiesNow(expectedGeneration: gen)
            if !Task.isCancelled, self.lifecycleGeneration == gen, self.webView?.superview == nil {
                await self.teardownWebViewKeepingCookies(expectedGeneration: gen, persistCookiesFirst: false)
            }
            if self.backgroundFlushToken == flushToken, self.backgroundFlushTaskID == taskID, taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                self.backgroundFlushTaskID = .invalid
            }
        }
    }

    fileprivate func scheduleCookieVaultFlush() {
        guard !isReseedingCookies else { return }
        let gen = lifecycleGeneration
        let delay = cookieFlushDelay
        cookieFlushTask?.cancel()
        cookieFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            await self?.persistCookiesNow(expectedGeneration: gen)
        }
    }

    internal enum CookieReseedOutcome: Sendable, Equatable {
        case completedCleanly
        case transientFailure
        case timedOut
    }

    internal func persistCookieRecords(_ records: [PersistedWebCookieRecord], generation: UInt64? = nil) async {
        let effectiveWriteGeneration = generation ?? cookieWriteGeneration
        guard !isReseedingCookies, effectiveWriteGeneration == cookieWriteGeneration else { return }
        let tvRecords = records.filter {
            Self.isStrictTradingViewCookieDomain($0.domain)
        }
        if tvRecords.isEmpty {
            // Once initial reseed + page load completed cleanly (no timeout, no transient Keychain error),
            // empty TradingView cookies indicate sign-out: advance cookieWriteGeneration (never lifecycleGeneration)
            // before wiping so no in-flight same-generation save can overwrite the cleared vault and resurrect a
            // signed-out session, while off-screen WebView teardown hooks remain valid for the active lifecycle.
            if hasLoadedInitialPage && hasCompletedInitialCookieReseed {
                let clearedWriteGeneration = cookieWriteGeneration
                cookieWriteGeneration &+= 1
                cookieFlushTask?.cancel()
                cookieFlushTask = nil
                await cookieVault.clear(upToGeneration: clearedWriteGeneration)
            }
            return
        }

        await cookieVault.save(tvRecords, generation: effectiveWriteGeneration)
    }

    internal func persistCookiesNow(expectedGeneration: UInt64? = nil) async {
        guard !isReseedingCookies else { return }
        let gen = expectedGeneration ?? lifecycleGeneration
        guard lifecycleGeneration == gen else { return }
        let writeGen = cookieWriteGeneration
        let records: [PersistedWebCookieRecord]
        if let cookieRecordsProvider {
            records = await cookieRecordsProvider()
        } else {
            let cookieStore = WKWebsiteDataStore.default().httpCookieStore
            let allCookies = await cookieStore.allCookies()
            records = allCookies.map(PersistedWebCookieRecord.init(cookie:))
        }
        guard !isReseedingCookies,
              lifecycleGeneration == gen,
              cookieWriteGeneration == writeGen
        else { return }
        await persistCookieRecords(records, generation: writeGen)
    }

    @discardableResult
    private func reseedCookiesFromVault(
        expectedGeneration: UInt64,
        expectedReseedToken: UInt64
    ) async -> CookieReseedOutcome {
        defer {
            if reseedToken == expectedReseedToken {
                isReseedingCookies = false
            }
        }
        guard !Task.isCancelled,
              lifecycleGeneration == expectedGeneration,
              reseedToken == expectedReseedToken
        else { return .timedOut }
        isReseedingCookies = true

        let loadResult = await cookieVault.load()
        guard !Task.isCancelled,
              lifecycleGeneration == expectedGeneration,
              reseedToken == expectedReseedToken
        else { return .timedOut }
        switch loadResult {
        case .transientFailure:
            return .transientFailure
        case .empty:
            return .completedCleanly
        case .loaded(let records):
            let now = Date().timeIntervalSince1970
            let validCookies = records
                .filter { Self.isStrictTradingViewCookieDomain($0.domain) }
                .compactMap { $0.toHTTPCookie(nowEpochSeconds: now) }
                .filter { Self.isStrictTradingViewCookieDomain($0.domain) }
            guard !validCookies.isEmpty else { return .completedCleanly }

            let cookieStore = WKWebsiteDataStore.default().httpCookieStore
            for cookie in validCookies {
                guard !Task.isCancelled,
                      lifecycleGeneration == expectedGeneration,
                      reseedToken == expectedReseedToken
                else { return .timedOut }
                await cookieStore.setCookie(cookie)
            }
            guard !Task.isCancelled,
                  lifecycleGeneration == expectedGeneration,
                  reseedToken == expectedReseedToken
            else { return .timedOut }
            return .completedCleanly
        }
    }

    // MARK: - Complete Sign-Out & Cache Wipe

    /// Fully clears TradingView login session, cookies (both WebKit store and encrypted Cookie Vault),
    /// saved last chart URL, and tears down the retained `WKWebView` so in-memory JS auth resets completely.
    public func clearSessionAndCache() async {
        let clearedWriteGeneration = cookieWriteGeneration
        cookieWriteGeneration &+= 1
        lifecycleGeneration &+= 1
        reseedToken &+= 1
        reseedTask?.cancel()
        reseedTask = nil
        isReseedingCookies = false
        isInitialLoadPending = false
        cookieFlushTask?.cancel()
        cookieFlushTask = nil
        backgroundFlushTask?.cancel()
        backgroundFlushTask = nil
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        backgroundFlushToken &+= 1
        if backgroundFlushTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundFlushTaskID)
            backgroundFlushTaskID = .invalid
        }

        urlObservation?.invalidate()
        urlObservation = nil
        progressObservation?.invalidate()
        progressObservation = nil
        backObservation?.invalidate()
        forwardObservation?.invalidate()
        backObservation = nil
        forwardObservation = nil

        let store = WKWebsiteDataStore.default()
        if let proxy = delegateProxy {
            store.httpCookieStore.remove(proxy)
        }

        if let wv = webView {
            wv.stopLoading()
            wv.navigationDelegate = nil
            wv.uiDelegate = nil
            wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.scriptBridgeName)
            wv.removeFromSuperview()
        }
        webView = nil
        delegateProxy = nil
        scriptHandler = nil
        hasLoadedInitialPage = false
        hasCompletedInitialCookieReseed = false
        hasCompletedFirstPaint = false
        lastSyncedKey = nil
        canGoBack = false
        canGoForward = false
        estimatedProgress = 0
        isLoading = false
        currentURL = nil
        loadErrorMessage = nil
        consecutiveCrashReloadCount = 0

        // Delete persisted Cookie Vault files off-main-actor & reject any stale in-flight writes from older generations
        await cookieVault.clear(upToGeneration: clearedWriteGeneration)

        // Delete saved last chart URL
        UserDefaults.standard.removeObject(forKey: BackupArchiveService.tvLastChartURLDefaultsKey)

        // Remove all TradingView cookies & WebKit website data records
        let cookies = await store.httpCookieStore.allCookies()
        for cookie in cookies where Self.isStrictTradingViewCookieDomain(cookie.domain) {
            await store.httpCookieStore.deleteCookie(cookie)
        }

        let allTypes = WKWebsiteDataStore.allWebsiteDataTypes()
        let records = await store.dataRecords(ofTypes: allTypes)
        let tvRecords = records.filter { $0.displayName.lowercased().contains("tradingview") }
        if !tvRecords.isEmpty {
            await store.removeData(ofTypes: allTypes, for: tvRecords)
        }
    }

    // MARK: - Internal Delegate & Observer Callbacks

    internal func runInitialCookieReseed(
        timeoutMilliseconds: Int = 1500,
        expectedGeneration: UInt64? = nil
    ) async -> CookieReseedOutcome {
        let gen = expectedGeneration ?? lifecycleGeneration
        guard !Task.isCancelled, lifecycleGeneration == gen else { return .timedOut }
        hasLoadedInitialPage = true
        hasCompletedInitialCookieReseed = false
        let outcome = await reseedCookiesWithTimeout(milliseconds: timeoutMilliseconds, expectedGeneration: gen)
        guard !Task.isCancelled, lifecycleGeneration == gen else { return .timedOut }
        if outcome == .completedCleanly {
            hasCompletedInitialCookieReseed = true
        }
        return outcome
    }

    private func seedCookiesAndLoadInitial(
        webView wv: WKWebView,
        fallbackSymbol: String,
        fallbackTimeframe: Timeframe,
        isDark: Bool
    ) {
        let gen = lifecycleGeneration
        let expectedKey = Self.syncKey(for: fallbackSymbol, timeframe: fallbackTimeframe, isDark: isDark)
        hasLoadedInitialPage = true
        hasCompletedInitialCookieReseed = false
        isInitialLoadPending = true
        lastSyncedKey = expectedKey
        let initialURL = Self.buildSyncURL(
            symbol: fallbackSymbol,
            timeframe: fallbackTimeframe,
            existingURL: savedChartURL(),
            isDark: isDark
        )

        reseedTask?.cancel()
        reseedTask = Task { @MainActor [weak self, weak wv] in
            guard let self else { return }
            _ = await self.runInitialCookieReseed(timeoutMilliseconds: 1500, expectedGeneration: gen)
            guard !Task.isCancelled,
                  self.lifecycleGeneration == gen,
                  self.lastSyncedKey == expectedKey,
                  let wv,
                  wv === self.webView
            else { return }
            self.isInitialLoadPending = false
            if self.autoLoadInitialRequest {
                wv.load(URLRequest(url: initialURL))
            }
        }
    }

    @MainActor
    private final class TimeoutGate {
        var didResume = false
        var isCancelled = false
        var reseedTask: Task<Void, Never>?
        var timeoutTask: Task<Void, Never>?

        func cancelAll() {
            isCancelled = true
            reseedTask?.cancel()
            reseedTask = nil
            timeoutTask?.cancel()
            timeoutTask = nil
        }
    }

    private func reseedCookiesWithTimeout(
        milliseconds: Int,
        expectedGeneration: UInt64
    ) async -> CookieReseedOutcome {
        let gate = TimeoutGate()
        reseedToken &+= 1
        let token = reseedToken
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CookieReseedOutcome, Never>) in
                if gate.isCancelled || Task.isCancelled {
                    gate.didResume = true
                    if reseedToken == token {
                        isReseedingCookies = false
                    }
                    continuation.resume(returning: .timedOut)
                    return
                }
                gate.reseedTask = Task { @MainActor [weak self] in
                    let outcome = await self?.reseedCookiesFromVault(
                        expectedGeneration: expectedGeneration,
                        expectedReseedToken: token
                    ) ?? .transientFailure
                    guard !gate.didResume else { return }
                    gate.didResume = true
                    gate.timeoutTask?.cancel()
                    gate.timeoutTask = nil
                    gate.reseedTask = nil
                    continuation.resume(returning: outcome)
                }
                gate.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(milliseconds))
                    guard !Task.isCancelled, !gate.didResume else { return }
                    gate.didResume = true
                    gate.reseedTask?.cancel()
                    gate.reseedTask = nil
                    gate.timeoutTask = nil
                    if let self, self.reseedToken == token {
                        self.reseedToken &+= 1
                        self.isReseedingCookies = false
                    }
                    continuation.resume(returning: .timedOut)
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                gate.cancelAll()
                if let self, self.reseedToken == token {
                    self.reseedToken &+= 1
                    self.isReseedingCookies = false
                }
            }
        }
    }

    private func installObservers(on wv: WKWebView) {
        urlObservation = wv.observe(\.url, options: [.new]) { [weak self] _, change in
            let nextURL = change.newValue ?? nil
            Task { @MainActor [weak self] in
                self?.handleObservedURL(nextURL)
            }
        }
        progressObservation = wv.observe(\.estimatedProgress, options: [.new]) { [weak self] _, change in
            let prog = change.newValue ?? 0
            Task { @MainActor [weak self] in
                self?.estimatedProgress = prog
                self?.isLoading = (prog > 0 && prog < 1.0)
                if prog >= 0.85 {
                    self?.hasCompletedFirstPaint = true
                }
            }
        }
        backObservation = wv.observe(\.canGoBack, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? false
            Task { @MainActor [weak self] in
                self?.canGoBack = value
            }
        }
        forwardObservation = wv.observe(\.canGoForward, options: [.new]) { [weak self] _, change in
            let value = change.newValue ?? false
            Task { @MainActor [weak self] in
                self?.canGoForward = value
            }
        }
    }

    fileprivate func handleNavigationStart() {
        loadErrorMessage = nil
        isLoading = true
    }

    fileprivate func handleObservedURL(_ url: URL?) {
        guard let url else { return }
        currentURL = url
        persistChartURLIfEligible(url)
    }

    fileprivate func handleNavigationFinish(url: URL?) {
        let gen = lifecycleGeneration
        isLoading = false
        hasCompletedFirstPaint = true
        estimatedProgress = 1.0
        loadErrorMessage = nil
        consecutiveCrashReloadCount = 0
        handleObservedURL(url)
        applyCleanModeJS()
        Task { @MainActor [weak self] in
            await self?.persistCookiesNow(expectedGeneration: gen)
        }
    }

    fileprivate func handleNavigationError(_ error: Error) {
        isLoading = false
        let nsError = error as NSError
        // Ignore harmless navigation cancellation (-999) and WebKit frame load interrupted (102)
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }
        hasCompletedFirstPaint = true
        loadErrorMessage = nsError.localizedDescription
    }

    private var consecutiveCrashReloadCount: Int = 0

    internal func handleWebContentProcessTerminated() {
        guard let wv = webView else { return }
        // Do not reload an off-screen WebView or enter an infinite crash-reload loop
        guard wv.window != nil else {
            hasLoadedInitialPage = false
            return
        }
        guard consecutiveCrashReloadCount < 3 else {
            loadErrorMessage = "TradingView web process terminated repeatedly. Tap reload to retry."
            isLoading = false
            return
        }
        consecutiveCrashReloadCount += 1
        isInitialLoadPending = true
        let gen = lifecycleGeneration
        reseedToken &+= 1
        let token = reseedToken
        let target = savedChartURL() ?? currentURL ?? URL(string: Self.defaultChartURLString)!
        reseedTask?.cancel()
        reseedTask = Task { @MainActor [weak self, weak wv] in
            guard let self else { return }
            let outcome = await self.reseedCookiesFromVault(
                expectedGeneration: gen,
                expectedReseedToken: token
            )
            guard !Task.isCancelled,
                  self.lifecycleGeneration == gen,
                  self.reseedToken == token
            else { return }
            if outcome == .completedCleanly {
                self.hasCompletedInitialCookieReseed = true
            }
            guard let wv, wv === self.webView, wv.window != nil else { return }
            self.isInitialLoadPending = false
            if self.autoLoadInitialRequest {
                wv.load(URLRequest(url: target))
            }
        }
    }

    fileprivate func handleScriptMessage(name: String, body: Any) {
        guard name == Self.scriptBridgeName else { return }
        if let dict = body as? [String: Any],
           let href = dict["href"] as? String,
           let url = URL(string: href),
           url.scheme?.lowercased() == "https",
           let host = url.host,
           Self.isStrictTradingViewHost(host) {
            handleObservedURL(url)
        }
    }

    internal nonisolated static func isStrictTradingViewHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let lower = host.lowercased()
        guard URLSessionHTTPClient.isValidRFC1035Hostname(lower) else { return false }
        return lower == "tradingview.com" || lower.hasSuffix(".tradingview.com")
    }

    /// Strict navigation allowlist for TradingView web charts plus sign-in/captcha verification providers.
    internal nonisolated static func isAllowedWebNavigationHost(_ host: String) -> Bool {
        guard !host.isEmpty, host.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let lower = host.lowercased()
        guard URLSessionHTTPClient.isValidRFC1035Hostname(lower) else { return false }
        if isStrictTradingViewHost(lower) { return true }
        if lower == "appleid.apple.com" || lower == "idmsa.apple.com" { return true }
        if lower == "challenges.cloudflare.com" { return true }
        if lower == "hcaptcha.com" || lower.hasSuffix(".hcaptcha.com") { return true }
        if lower == "recaptcha.net" || lower.hasSuffix(".recaptcha.net") { return true }
        if lower == "accounts.google.com" { return true }
        return false
    }

    /// Validates an HTTP cookie domain (permitting a single optional RFC-6265 leading `.`) strictly against `tradingview.com`.
    internal nonisolated static func isStrictTradingViewCookieDomain(_ domain: String) -> Bool {
        guard !domain.isEmpty, domain.utf8.allSatisfy({ $0 < 0x80 }) else { return false }
        let lower = domain.lowercased()
        let normalizedHost = lower.hasPrefix(".") ? String(lower.dropFirst()) : lower
        guard !normalizedHost.isEmpty, !normalizedHost.hasPrefix(".") else { return false }
        return isStrictTradingViewHost(normalizedHost)
    }

    private func persistChartURLIfEligible(_ url: URL) {
        guard BackupArchiveService.isStrictTradingViewChartURL(url.absoluteString) else { return }
        UserDefaults.standard.set(url.absoluteString, forKey: BackupArchiveService.tvLastChartURLDefaultsKey)
    }

    private func savedChartURL() -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: BackupArchiveService.tvLastChartURLDefaultsKey),
              BackupArchiveService.isStrictTradingViewChartURL(raw),
              let url = URL(string: raw)
        else { return nil }
        return url
    }

    private func applyTheme(isDark: Bool, chartPalette: ConfluenceChartPalette? = nil, to wv: WKWebView) {
        let bg = chartPalette?.background.uiColor ?? (isDark
            ? UIColor(red: 11.0 / 255.0, green: 14.0 / 255.0, blue: 20.0 / 255.0, alpha: 1.0)
            : UIColor(red: 248.0 / 255.0, green: 247.0 / 255.0, blue: 244.0 / 255.0, alpha: 1.0))
        wv.backgroundColor = bg
        wv.scrollView.backgroundColor = bg
    }

    private func applyCleanModeJS() {
        guard let wv = webView else { return }
        let flag = isCleanModeEnabled ? "true" : "false"
        let js = """
        (function() {
          if (!/(^|\\.)tradingview\\.com$/i.test(window.location.hostname)) return;
          if (document && document.documentElement) {
            document.documentElement.classList.toggle('confluence-clean-mode', \(flag));
          }
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Injected CSS + JS Augmentation (Origin-Guarded, Zero-Reflow addedNodes Observer, 15s Auto-Disconnect)

    private static let injectedAugmentationJS: String = """
    (function() {
      if (!/(^|\\.)tradingview\\.com$/i.test(window.location.hostname)) return;
      if (window.__confluenceTVInjected) return;
      window.__confluenceTVInjected = true;

      var style = document.createElement('style');
      style.id = 'confluence-tv-augment-style';
      style.textContent = `
        /* Hide TradingView mobile web "Open in App / Get the Mobile App" nag banners without touching login dialogs */
        [data-name="mobile-app-banner"],
        [class*="mobileAppBanner"],
        [class*="appBanner"],
        [class*="openInApp"],
        [class*="smartBanner"],
        a[href*="tradingview.onelink.me"],
        div[class*="toast-wrapper"][class*="app"] {
          display: none !important;
          visibility: hidden !important;
          pointer-events: none !important;
          height: 0 !important;
          max-height: 0 !important;
          overflow: hidden !important;
        }

        /* 1-tap Clean Chart Mode: collapse non-essential marketing/footer chrome while preserving chart & drawing tools */
        html.confluence-clean-mode .tv-header,
        html.confluence-clean-mode [data-name="header-toolbar-promo"],
        html.confluence-clean-mode [class*="promoBanner"],
        html.confluence-clean-mode [class*="trialBanner"],
        html.confluence-clean-mode [class*="footer-chart-panel"] {
          display: none !important;
        }
      `;
      (document.head || document.documentElement).appendChild(style);

      function checkSingleNode(node) {
        try {
          if (!node || node.nodeType !== 1) return;
          if (node.getAttribute && node.getAttribute('role') === 'dialog') return;
          var tag = (node.tagName || '').toUpperCase();
          if (tag !== 'DIV' && tag !== 'SECTION' && tag !== 'ASIDE') return;
          var txt = (node.textContent || '').trim();
          if (txt.length > 0 && txt.length < 160) {
            var lower = txt.toLowerCase();
            if ((lower.indexOf('open in app') !== -1 || lower.indexOf('get the mobile app') !== -1 || lower.indexOf('continue in app') !== -1) &&
                lower.indexOf('sign in') === -1 && lower.indexOf('log in') === -1) {
              var rect = node.getBoundingClientRect();
              if (rect.height > 0 && rect.height < 130) {
                node.style.setProperty('display', 'none', 'important');
              }
            }
          }
        } catch (_) {}
      }

      function scanTargetedInitialBanners() {
        try {
          var targeted = document.querySelectorAll('[class*="Banner"], [class*="banner"], [class*="toast"], [data-name*="banner"]');
          for (var i = 0; i < targeted.length; i++) {
            checkSingleNode(targeted[i]);
          }
        } catch (_) {}
      }

      scanTargetedInitialBanners();

      var observer = null;
      var disconnectTimer = null;

      function stopObserver() {
        if (observer) {
          observer.disconnect();
        }
        if (disconnectTimer) {
          clearTimeout(disconnectTimer);
          disconnectTimer = null;
        }
      }

      function armObserverWindow() {
        if (!document.body) return;
        if (!observer) {
          observer = new MutationObserver(function(mutations) {
            for (var i = 0; i < mutations.length; i++) {
              var added = mutations[i].addedNodes;
              if (!added || added.length === 0) continue;
              for (var j = 0; j < added.length; j++) {
                var n = added[j];
                if (!n || n.nodeType !== 1) continue;
                checkSingleNode(n);
                if (n.querySelectorAll) {
                  var nested = n.querySelectorAll('[class*="Banner"], [class*="banner"], [class*="toast"], [data-name*="banner"]');
                  for (var k = 0; k < nested.length; k++) {
                    checkSingleNode(nested[k]);
                  }
                }
              }
            }
          });
        }
        observer.disconnect();
        observer.observe(document.body, { childList: true, subtree: true });
        if (disconnectTimer) clearTimeout(disconnectTimer);
        disconnectTimer = setTimeout(stopObserver, 15000);
      }

      armObserverWindow();

      // Report SPA pushState / replaceState chart layout URL changes back to Swift and re-arm brief nag observer
      var reportURL = function() {
        try {
          if (/(^|\\.)tradingview\\.com$/i.test(window.location.hostname) &&
              window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.confluenceBridge) {
            window.webkit.messageHandlers.confluenceBridge.postMessage({ href: window.location.href });
          }
          armObserverWindow();
        } catch (_) {}
      };
      var origPush = history.pushState;
      history.pushState = function() {
        var r = origPush.apply(this, arguments);
        reportURL();
        return r;
      };
      var origReplace = history.replaceState;
      history.replaceState = function() {
        var r = origReplace.apply(this, arguments);
        reportURL();
        return r;
      };
      window.addEventListener('popstate', reportURL);
    })();
    """
}

// MARK: - Container-Hosted Persistent WKWebView Bridge

private final class TradingViewHostContainerUIView: UIView {
    private(set) var attachedWebView: WKWebView?

    func mount(_ wv: WKWebView) {
        guard wv.superview !== self else {
            attachedWebView = wv
            return
        }
        wv.removeFromSuperview()
        wv.translatesAutoresizingMaskIntoConstraints = false
        addSubview(wv)
        NSLayoutConstraint.activate([
            wv.topAnchor.constraint(equalTo: topAnchor),
            wv.leadingAnchor.constraint(equalTo: leadingAnchor),
            wv.trailingAnchor.constraint(equalTo: trailingAnchor),
            wv.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
        attachedWebView = wv
    }
}

private struct TradingViewWebContainerView: UIViewRepresentable {
    let symbol: String
    let timeframe: Timeframe
    let preferDesktop: Bool
    let isDark: Bool
    let chartPalette: ConfluenceChartPalette

    @MainActor
    final class Coordinator {
        var mountTask: Task<Void, Never>?
        var lastBackgroundHex: String?
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> TradingViewHostContainerUIView {
        let host = TradingViewHostContainerUIView(frame: .zero)
        host.backgroundColor = chartPalette.background.uiColor
        context.coordinator.lastBackgroundHex = chartPalette.background.hexString

        // Defer WKWebView creation & mounting by 1 runloop turn so SwiftUI's .sheet presentation
        // animation stays 100% smooth (0 ms Main-Thread freeze) and NEVER mutates @Observable in makeUIView.
        let sym = symbol
        let tf = timeframe
        let desktop = preferDesktop
        let dark = isDark
        let pal = chartPalette
        context.coordinator.mountTask = Task { @MainActor [weak host] in
            await Task.yield()
            guard !Task.isCancelled, let host else { return }
            let wv = TradingViewWebSessionManager.shared.obtainWebView(
                initialSymbol: sym,
                initialTimeframe: tf,
                preferDesktop: desktop,
                isDark: dark,
                chartPalette: pal
            )
            host.mount(wv)
            TradingViewWebSessionManager.shared.syncIfNeeded(symbol: sym, timeframe: tf, isDark: dark)
        }
        return host
    }

    func updateUIView(_ uiView: TradingViewHostContainerUIView, context: Context) {
        // Strictly ZERO @Observable mutations and ZERO WebView allocations during updateUIView!
        let nextHex = chartPalette.background.hexString
        if context.coordinator.lastBackgroundHex != nextHex {
            context.coordinator.lastBackgroundHex = nextHex
            uiView.backgroundColor = chartPalette.background.uiColor
            TradingViewWebSessionManager.shared.updateAppearance(isDark: isDark, chartPalette: chartPalette)
        }
    }

    static func dismantleUIView(_ uiView: TradingViewHostContainerUIView, coordinator: Coordinator) {
        coordinator.mountTask?.cancel()
        coordinator.mountTask = nil
        for subview in uiView.subviews where subview is WKWebView {
            subview.removeFromSuperview()
        }
        TradingViewWebSessionManager.shared.detachFromHost()
    }
}

// MARK: - Chart Loading Shimmer Skeleton (Zero Blank Flash on Opening)

public struct ChartLoadingSkeletonView: View {
    public let symbol: String
    public let timeframeLabel: String

    @Environment(\.designTheme) private var theme

    public init(symbol: String, timeframeLabel: String) {
        self.symbol = symbol
        self.timeframeLabel = timeframeLabel
    }

    private static let barOffsets: [(height: CGFloat, yShift: CGFloat, isBull: Bool)] = [
        (32, 18, true), (24, 8, false), (40, -6, true), (28, -14, true),
        (22, -4, false), (46, -18, true), (30, -28, true), (26, -16, false),
        (36, -24, true), (20, -10, false), (44, -26, true), (34, -36, true),
        (25, -28, false), (38, -32, true), (29, -40, true)
    ]

    public var body: some View {
        ZStack {
            theme.chart.background.color

            VStack(spacing: 0) {
                Spacer()
                ForEach(0..<4, id: \.self) { _ in
                    Rectangle()
                        .fill(theme.hairline.opacity(0.6))
                        .frame(height: 0.75)
                    Spacer()
                }
            }
            .padding(.horizontal, DesignTokens.Spacing.lg)

            HStack(spacing: DesignTokens.Spacing.xs) {
                ForEach(Array(Self.barOffsets.enumerated()), id: \.offset) { _, bar in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(
                            (bar.isBull ? theme.chart.bullCandle.color : theme.chart.bearCandle.color)
                                .opacity(theme.isLight ? 0.22 : 0.28)
                        )
                        .frame(width: 8, height: bar.height)
                        .offset(y: bar.yShift)
                }
            }
            .nativeShimmer()

            VStack(spacing: DesignTokens.Spacing.xs) {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(theme.accent)
                    Text("Loading \(symbol) · \(timeframeLabel)…")
                        .font(DesignTokens.Typography.secondary.weight(.semibold))
                        .foregroundStyle(theme.textPrimary)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xs)
                .background(theme.surfaceElevated.opacity(0.94), in: Capsule())
                .overlay(Capsule().strokeBorder(theme.hairline, lineWidth: 0.75))
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Loading \(symbol) \(timeframeLabel) chart")
    }
}

// MARK: - TradingView Full Web Adapter View (Liquid Glass Utility Bar)

public struct TradingViewWebAdapterView: View {
    public let symbol: String
    public let timeframe: Timeframe
    public let isDark: Bool
    @Binding public var preferDesktop: Bool

    @Environment(\.designTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("tv_web_signin_tip_dismissed") private var isSignInTipDismissed: Bool = false

    private var session: TradingViewWebSessionManager {
        TradingViewWebSessionManager.shared
    }

    public init(
        symbol: String,
        timeframe: Timeframe,
        isDark: Bool,
        preferDesktop: Binding<Bool>
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.isDark = isDark
        self._preferDesktop = preferDesktop
    }

    public var body: some View {
        let showSkeleton = (!session.hasCompletedFirstPaint || (session.isLoading && session.estimatedProgress < 0.72)) && session.loadErrorMessage == nil

        VStack(spacing: 0) {
            // Compact utility bar: solid Sync pill kept outside glass; Liquid Glass wraps strictly the icon-only cluster
            HStack(spacing: DesignTokens.Spacing.xs) {
                Button {
                    session.syncToSymbol(symbol, timeframe: timeframe, isDark: isDark)
                } label: {
                    HStack(spacing: DesignTokens.Spacing.xxs) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.caption2.weight(.bold))
                        Text("Sync \(symbol)")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.onAccent)
                    .compactPillChrome(fill: theme.accent, horizontalPadding: DesignTokens.Spacing.sm)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Sync TradingView chart to \(symbol)")

                Spacer(minLength: DesignTokens.Spacing.xxs)

                HStack(spacing: 0) {
                    Button { session.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .minimumHitTarget()
                    }
                    .disabled(!session.canGoBack)
                    .opacity(session.canGoBack ? 1.0 : 0.35)
                    .accessibilityLabel("Go back")

                    Button { session.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .minimumHitTarget()
                    }
                    .disabled(!session.canGoForward)
                    .opacity(session.canGoForward ? 1.0 : 0.35)
                    .accessibilityLabel("Go forward")

                    Button { session.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .minimumHitTarget()
                    }
                    .accessibilityLabel("Reload TradingView chart")

                    Button {
                        preferDesktop.toggle()
                        session.setPreferDesktop(preferDesktop)
                    } label: {
                        Image(systemName: preferDesktop ? "desktopcomputer" : "iphone")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(preferDesktop ? theme.accent : theme.textPrimary)
                            .minimumHitTarget()
                    }
                    .accessibilityLabel(preferDesktop ? "Desktop Web Mode" : "Mobile Web Mode")

                    Button {
                        session.toggleCleanMode()
                    } label: {
                        Image(systemName: session.isCleanModeEnabled ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(session.isCleanModeEnabled ? theme.accent : theme.textPrimary)
                            .minimumHitTarget()
                    }
                    .accessibilityLabel(session.isCleanModeEnabled ? "Clean Chart Mode On" : "Clean Chart Mode Off")
                }
                .foregroundStyle(theme.textPrimary)
                .buttonStyle(.plain)
                .padding(.horizontal, DesignTokens.Spacing.xxs)
                .liquidGlassControl(.regular, in: Capsule(), interactive: false)
            }
            .padding(.horizontal, DesignTokens.Spacing.xs)
            .padding(.vertical, DesignTokens.Spacing.xxs)
            .background(theme.surface)

            // Fixed-height 2pt progress bar (never shifts WKWebView layout height while loading)
            ProgressView(value: min(1.0, max(0.0, session.estimatedProgress)))
                .progressViewStyle(.linear)
                .tint(theme.accent)
                .frame(height: 2)
                .opacity((session.isLoading && session.estimatedProgress > 0 && session.estimatedProgress < 1.0) ? 1.0 : 0.0)

            // Dismissible 1-line Sign-In Tip
            if !isSignInTipDismissed {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .accessibilityHidden(true)
                    Text("Sign in with TradingView email/username & password to keep layouts saved (Google blocks embedded WebView Sign-In).")
                        .font(.caption2)
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(2)
                    Spacer(minLength: DesignTokens.Spacing.xxs)
                    Button {
                        isSignInTipDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(theme.textTertiary)
                            .minimumHitTarget()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss sign-in tip")
                }
                .padding(.leading, DesignTokens.Spacing.md)
                .padding(.trailing, DesignTokens.Spacing.xxs)
                .background(theme.surfaceElevated)
            }

            // Inline Offline / Error Retry Banner
            if let err = session.loadErrorMessage {
                HStack(spacing: DesignTokens.Spacing.xs) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(theme.negative)
                        .accessibilityHidden(true)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(theme.textPrimary)
                        .lineLimit(2)
                    Spacer(minLength: DesignTokens.Spacing.xxs)
                    Button {
                        session.reload()
                    } label: {
                        Text("Retry")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(theme.onAccent)
                            .compactPillChrome(fill: theme.accent, horizontalPadding: DesignTokens.Spacing.sm)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.xxs)
                .background(theme.negative.opacity(0.14))
            }

            // Persistent WebView + Shimmer Loading Skeleton Overlay
            ZStack {
                TradingViewWebContainerView(
                    symbol: symbol,
                    timeframe: timeframe,
                    preferDesktop: preferDesktop,
                    isDark: isDark,
                    chartPalette: theme.chart
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showSkeleton {
                    ChartLoadingSkeletonView(
                        symbol: symbol,
                        timeframeLabel: timeframe.displayLabel
                    )
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: showSkeleton)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .onChange(of: "\(symbol)|\(timeframe.rawValue)") { _, _ in
            session.syncIfNeeded(symbol: symbol, timeframe: timeframe, isDark: isDark)
        }
        .onChange(of: isDark) { _, nextDark in
            session.updateAppearance(isDark: nextDark, chartPalette: theme.chart)
            session.syncIfNeeded(symbol: symbol, timeframe: timeframe, isDark: nextDark)
        }
        .onChange(of: preferDesktop) { _, newValue in
            session.setPreferDesktop(newValue)
        }
    }
}
