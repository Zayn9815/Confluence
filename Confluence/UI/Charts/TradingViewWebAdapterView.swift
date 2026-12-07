import Foundation
import SwiftUI
import UIKit
import WebKit
import Observation
import SignalEngine

// MARK: - LiveContainer-Proof Cookie Vault Record

private struct PersistedWebCookieRecord: Codable, Sendable {
    let name: String
    let value: String
    let domain: String
    let path: String
    let expiresEpochSeconds: TimeInterval?
    let isSecure: Bool
    let isHTTPOnly: Bool
    let sameSitePolicy: String?
    let version: Int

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

private actor CookieVaultStorage {
    private let fileName: String

    init(fileName: String = "tv_session_cookies.json") {
        self.fileName = fileName
    }

    private func vaultURL() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent(fileName, isDirectory: false)
    }

    func save(_ records: [PersistedWebCookieRecord]) {
        guard let url = vaultURL() else { return }
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(records)
            try data.write(to: url, options: [.atomic, .completeFileProtection])
        } catch {
            // Non-fatal: WebKit's default store still holds cookies in-process.
        }
    }

    func load() -> [PersistedWebCookieRecord] {
        guard let url = vaultURL(),
              let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder().decode([PersistedWebCookieRecord].self, from: data)
        else { return [] }
        return records
    }

    func clear() {
        guard let url = vaultURL() else { return }
        try? FileManager.default.removeItem(at: url)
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
        guard message.frameInfo.isMainFrame else { return }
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

        let url = navigationAction.request.url
        if let targetFrame = navigationAction.targetFrame, !targetFrame.isMainFrame {
            // Subframes (chart widgets, OAuth/captcha embeds): allow only https/about:blank/blob; never hijack Safari.
            let scheme = url?.scheme?.lowercased() ?? ""
            let allowSubframe = scheme == "https"
                || scheme == "blob"
                || (scheme == "about" && (url?.absoluteString.lowercased().hasPrefix("about:blank") == true))
            decisionHandler(allowSubframe ? .allow : .cancel, preferences)
            return
        }

        switch TradingViewWebSessionManager.navigationDecision(for: url) {
        case .allow:
            decisionHandler(.allow, preferences)
        case .openExternally:
            if let url,
               navigationAction.navigationType == .linkActivated || navigationAction.targetFrame == nil {
                UIApplication.shared.open(url)
            }
            decisionHandler(.cancel, preferences)
        case .cancel:
            decisionHandler(.cancel, preferences)
        }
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
        if navigationAction.targetFrame == nil || navigationAction.targetFrame?.isMainFrame == false {
            switch TradingViewWebSessionManager.navigationDecision(for: navigationAction.request.url) {
            case .allow:
                webView.load(navigationAction.request)
            case .openExternally:
                if let url = navigationAction.request.url {
                    UIApplication.shared.open(url)
                }
            case .cancel:
                break
            }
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

// MARK: - Navigation Policy Decision

public enum TradingViewNavigationDecision: Equatable, Sendable {
    case allow
    case openExternally
    case cancel
}

// MARK: - Persistent TradingView Full Web Session Manager

/// Singleton persistent `WKWebView` session manager for **TradingView Full Web**.
/// - Lazily constructs the `WKWebView` ONLY when the user selects the `TradingView Web` engine.
/// - Preserves TradingView login, chart layouts, drawings, and watchlists across sheet dismissals,
///   app restarts, SideStore re-signs, and LiveContainer launches via an atomic JSON Cookie Vault
///   at `Application Support/tv_session_cookies.json` (never touching `Cookies.binarycookies` and
///   never hardcoding bundle IDs).
/// - Injects CSS/JS to suppress mobile web "Open in App" nag banners and enable 1-tap Clean Chart Mode.
@MainActor
@Observable
public final class TradingViewWebSessionManager {
    public static let shared = TradingViewWebSessionManager()
    public nonisolated static let idleTeardownSeconds: TimeInterval = 30.0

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
    private var lastSyncedKey: String? = nil
    private var lifecycleGeneration: UInt64 = 0
    private var isReseedingCookies: Bool = false
    private var hadStoredTVCookies: Bool = false
    private var cookieFlushTask: Task<Void, Never>?
    private var idleTeardownTask: Task<Void, Never>?
    private var backgroundFlushTaskID: UIBackgroundTaskIdentifier = .invalid
    private let cookieVault = CookieVaultStorage(fileName: "tv_session_cookies.json")

    private static let scriptBridgeName = "confluenceBridge"
    private static let defaultChartURLString = "https://www.tradingview.com/chart/"
    private static let safariUserAgent =
        "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"

    private init() {}

    /// Pure URL policy for TradingView embedded WebView navigations and popups.
    /// Allows `https` strictly on TradingView and OAuth sign-in/captcha hosts plus `about:blank`,
    /// routes other `https` links to external Safari, and cancels unsafe schemes (`file:`, `javascript:`, `http:`).
    public nonisolated static func navigationDecision(for url: URL?) -> TradingViewNavigationDecision {
        guard let url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        if scheme == "about" {
            return url.absoluteString.lowercased().hasPrefix("about:blank") ? .allow : .cancel
        }
        guard scheme == "https", let host = url.host?.lowercased(), !host.isEmpty else {
            return .cancel
        }
        if isAllowedEmbeddedHost(host) {
            return .allow
        }
        return .openExternally
    }

    private nonisolated static func isAllowedEmbeddedHost(_ host: String) -> Bool {
        let allowedDomains: [String] = [
            "tradingview.com",
            "accounts.google.com",
            "appleid.apple.com",
            "github.com",
            "facebook.com",
            "twitter.com",
            "x.com",
            "linkedin.com",
            "yahoo.com",
            "recaptcha.net",
            "gstatic.com",
            "google.com",
            "challenges.cloudflare.com"
        ]
        for domain in allowedDomains {
            if host == domain || host.hasSuffix("." + domain) {
                return true
            }
        }
        return false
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
            existing.configuration.defaultWebpagePreferences.preferredContentMode = preferDesktop ? .desktop : .mobile
            applyTheme(isDark: isDark, chartPalette: chartPalette, to: existing)
            if !hasLoadedInitialPage {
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
        config.preferences.javaScriptCanOpenWindowsAutomatically = true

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
        wv.customUserAgent = Self.safariUserAgent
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
    /// after 30 seconds off-screen so switching between signals stays fast while promptly reclaiming RAM
    /// on iPhone 12 (login & layouts remain preserved in WebKit + Cookie Vault).
    public func detachFromHost() {
        let gen = lifecycleGeneration
        scheduleCookieVaultFlush()
        idleTeardownTask?.cancel()
        idleTeardownTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(Self.idleTeardownSeconds))
            guard !Task.isCancelled, let self, self.lifecycleGeneration == gen else { return }
            if self.webView?.superview == nil {
                await self.teardownWebViewKeepingCookies(expectedGeneration: gen)
            }
        }
    }

    /// Responds to iOS memory warnings:
    /// - Off-screen (`superview == nil`): immediately tears down the `WKWebView` while preserving cookies/layout.
    /// - Actively mounted (`superview != nil`): flushes cookies and trims transient non-cookie WebKit memory/disk/fetch
    ///   caches + `URLCache` without destroying the user's active chart or TradingView login.
    public func handleMemoryWarning() {
        guard let wv = webView else { return }
        if wv.superview == nil {
            let gen = lifecycleGeneration
            idleTeardownTask?.cancel()
            idleTeardownTask = nil
            Task { @MainActor [weak self] in
                await self?.teardownWebViewKeepingCookies(expectedGeneration: gen)
            }
        } else {
            URLCache.shared.removeAllCachedResponses()
            Task { @MainActor [weak self] in
                await self?.persistCookiesNow()
                let transientCacheTypes: Set<String> = [
                    WKWebsiteDataTypeMemoryCache,
                    WKWebsiteDataTypeDiskCache,
                    WKWebsiteDataTypeFetchCache
                ]
                await WKWebsiteDataStore.default().removeData(
                    ofTypes: transientCacheTypes,
                    modifiedSince: .distantPast
                )
            }
        }
    }

    private func teardownWebViewKeepingCookies(expectedGeneration: UInt64) async {
        await persistCookiesNow()
        guard lifecycleGeneration == expectedGeneration, webView?.superview == nil else { return }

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

    public static func syncKey(for symbol: String, timeframe: Timeframe) -> String {
        let tvSymbol = TradingViewSymbolMapper.tradingViewSymbol(for: symbol)
        let tvInterval = TradingViewSymbolMapper.interval(for: timeframe)
        return "\(tvSymbol)|\(tvInterval)"
    }

    /// Synchronizes the persistent WebView to `(symbol, timeframe)` ONLY when the target pair/interval
    /// differs from `lastSyncedKey`, preserving any saved user chart layout path (`/chart/<layoutId>/`).
    public func syncIfNeeded(symbol: String, timeframe: Timeframe, isDark: Bool = true) {
        let key = Self.syncKey(for: symbol, timeframe: timeframe)
        guard lastSyncedKey != key else { return }
        syncToSymbol(symbol, timeframe: timeframe, isDark: isDark)
    }

    /// 1-tap **Sync Pair** action: navigates to the active Confluence symbol & timeframe while
    /// preserving any saved user chart layout path (`/chart/<layoutId>/`).
    public func syncToSymbol(_ symbol: String, timeframe: Timeframe, isDark: Bool = true) {
        guard let wv = webView else { return }
        loadErrorMessage = nil
        lastSyncedKey = Self.syncKey(for: symbol, timeframe: timeframe)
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

    // MARK: - Cookie Vault Persistence (LiveContainer & SideStore Safe, Off-MainActor I/O)

    /// Flushes `tradingview.com` cookies from `WKWebsiteDataStore.default().httpCookieStore`
    /// into `Application Support/tv_session_cookies.json` immediately on app backgrounding.
    public func flushCookieVaultOnBackground() {
        guard webView != nil else { return }
        cookieFlushTask?.cancel()
        if backgroundFlushTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundFlushTaskID)
            backgroundFlushTaskID = .invalid
        }
        let taskID = UIApplication.shared.beginBackgroundTask(withName: "ConfluenceTVCookieFlush") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.backgroundFlushTaskID != .invalid else { return }
                UIApplication.shared.endBackgroundTask(self.backgroundFlushTaskID)
                self.backgroundFlushTaskID = .invalid
            }
        }
        backgroundFlushTaskID = taskID
        Task { @MainActor [weak self] in
            await self?.persistCookiesNow()
            guard let self else { return }
            if self.backgroundFlushTaskID == taskID, taskID != .invalid {
                UIApplication.shared.endBackgroundTask(taskID)
                self.backgroundFlushTaskID = .invalid
            }
        }
    }

    fileprivate func scheduleCookieVaultFlush() {
        guard !isReseedingCookies else { return }
        cookieFlushTask?.cancel()
        cookieFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            await self?.persistCookiesNow()
        }
    }

    private func persistCookiesNow() async {
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        let allCookies = await cookieStore.allCookies()
        let tvCookies = allCookies.filter {
            let d = $0.domain.lowercased()
            return d == "tradingview.com" || d == ".tradingview.com" || d.hasSuffix(".tradingview.com")
        }
        if tvCookies.isEmpty {
            if hadStoredTVCookies {
                await cookieVault.clear()
                hadStoredTVCookies = false
            }
            return
        }

        hadStoredTVCookies = true
        let records = tvCookies.map(PersistedWebCookieRecord.init(cookie:))
        await cookieVault.save(records)
    }

    private func reseedCookiesFromVault() async {
        let records = await cookieVault.load()
        guard !records.isEmpty else { return }

        isReseedingCookies = true
        defer { isReseedingCookies = false }

        let now = Date().timeIntervalSince1970
        let validCookies = records.compactMap { $0.toHTTPCookie(nowEpochSeconds: now) }
        guard !validCookies.isEmpty else {
            await cookieVault.clear()
            hadStoredTVCookies = false
            return
        }

        hadStoredTVCookies = true
        let cookieStore = WKWebsiteDataStore.default().httpCookieStore
        for cookie in validCookies {
            if Task.isCancelled { break }
            await cookieStore.setCookie(cookie)
        }
    }

    // MARK: - Complete Sign-Out & Cache Wipe

    /// Fully clears TradingView login session, cookies (both WebKit store and JSON Cookie Vault),
    /// saved last chart URL, and tears down the retained `WKWebView` so in-memory JS auth resets completely.
    public func clearSessionAndCache() async {
        lifecycleGeneration &+= 1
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
        hasCompletedFirstPaint = false
        hadStoredTVCookies = false
        lastSyncedKey = nil
        canGoBack = false
        canGoForward = false
        estimatedProgress = 0
        isLoading = false
        currentURL = nil
        loadErrorMessage = nil
        consecutiveCrashReloadCount = 0

        // Delete persisted Cookie Vault file off-main-actor
        await cookieVault.clear()

        // Delete saved last chart URL
        UserDefaults.standard.removeObject(forKey: BackupArchiveService.tvLastChartURLDefaultsKey)

        // Remove all TradingView cookies & WebKit website data records
        let cookies = await store.httpCookieStore.allCookies()
        for cookie in cookies where cookie.domain.lowercased().contains("tradingview") {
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

    private func seedCookiesAndLoadInitial(
        webView wv: WKWebView,
        fallbackSymbol: String,
        fallbackTimeframe: Timeframe,
        isDark: Bool
    ) {
        let expectedGen = lifecycleGeneration
        hasLoadedInitialPage = true
        lastSyncedKey = Self.syncKey(for: fallbackSymbol, timeframe: fallbackTimeframe)
        let initialURL = Self.buildSyncURL(
            symbol: fallbackSymbol,
            timeframe: fallbackTimeframe,
            existingURL: savedChartURL(),
            isDark: isDark
        )

        Task { @MainActor [weak self, weak wv] in
            await self?.reseedCookiesWithTimeout(milliseconds: 1500)
            guard let self, let wv,
                  self.lifecycleGeneration == expectedGen,
                  self.webView === wv else { return }
            wv.load(URLRequest(url: initialURL))
        }
    }

    @MainActor
    private final class TimeoutGate {
        var didResume = false
    }

    private func reseedCookiesWithTimeout(milliseconds: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let gate = TimeoutGate()
            Task { @MainActor [weak self] in
                await self?.reseedCookiesFromVault()
                guard !gate.didResume else { return }
                gate.didResume = true
                continuation.resume()
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(milliseconds))
                guard !gate.didResume else { return }
                gate.didResume = true
                continuation.resume()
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
        isLoading = false
        hasCompletedFirstPaint = true
        estimatedProgress = 1.0
        loadErrorMessage = nil
        consecutiveCrashReloadCount = 0
        handleObservedURL(url)
        applyCleanModeJS()
        Task { @MainActor [weak self] in
            await self?.persistCookiesNow()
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

    fileprivate func handleWebContentProcessTerminated() {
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
        let target = savedChartURL() ?? currentURL ?? URL(string: Self.defaultChartURLString)!
        Task { @MainActor [weak self, weak wv] in
            await self?.reseedCookiesFromVault()
            guard let wv, wv.window != nil else { return }
            wv.load(URLRequest(url: target))
        }
    }

    fileprivate func handleScriptMessage(name: String, body: Any) {
        guard name == Self.scriptBridgeName else { return }
        if let dict = body as? [String: Any],
           let href = dict["href"] as? String,
           let url = URL(string: href) {
            handleObservedURL(url)
        }
    }

    private static func isStrictTradingViewHost(_ host: String) -> Bool {
        host == "tradingview.com" || host.hasSuffix(".tradingview.com")
    }

    private func persistChartURLIfEligible(_ url: URL) {
        guard let host = url.host?.lowercased(),
              Self.isStrictTradingViewHost(host),
              url.path.hasPrefix("/chart")
        else { return }
        UserDefaults.standard.set(url.absoluteString, forKey: BackupArchiveService.tvLastChartURLDefaultsKey)
    }

    private func savedChartURL() -> URL? {
        guard let raw = UserDefaults.standard.string(forKey: BackupArchiveService.tvLastChartURLDefaultsKey),
              let url = URL(string: raw),
              let host = url.host?.lowercased(),
              Self.isStrictTradingViewHost(host),
              url.path.hasPrefix("/chart")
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
          if (document && document.documentElement) {
            document.documentElement.classList.toggle('confluence-clean-mode', \(flag));
          }
        })();
        """
        wv.evaluateJavaScript(js, completionHandler: nil)
    }

    // MARK: - Injected CSS + JS Augmentation (Mobile App Banner Strip + Clean Mode)

    nonisolated static let injectedAugmentationJS: String = """
    (function() {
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

      var targetedSelector = '[data-name*="banner"], [class*="Banner"], [class*="banner"], [class*="toast"], [class*="Toast"], [class*="openInApp"], [class*="app-promo"]';

      function dismissNagElement(el) {
        try {
          if (!el || el.nodeType !== 1) return;
          if (el.getAttribute('role') === 'dialog') return;
          var txt = (el.textContent || '').trim();
          if (txt.length === 0 || txt.length >= 160) return;
          var lower = txt.toLowerCase();
          if ((lower.indexOf('open in app') !== -1 || lower.indexOf('get the mobile app') !== -1 || lower.indexOf('continue in app') !== -1) &&
              lower.indexOf('sign in') === -1 && lower.indexOf('log in') === -1) {
            el.style.setProperty('display', 'none', 'important');
          }
        } catch (_) {}
      }

      function sweepTargetedNags() {
        try {
          var candidates = document.querySelectorAll(targetedSelector);
          for (var i = 0; i < candidates.length; i++) {
            dismissNagElement(candidates[i]);
          }
        } catch (_) {}
      }

      // One-shot targeted sweeps on load (zero layout thrashing / zero forced reflows)
      sweepTargetedNags();
      setTimeout(sweepTargetedNags, 1200);
      setTimeout(sweepTargetedNags, 3500);

      // Narrow direct-child observer on document.body (no subtree traversal)
      if (document.body && typeof MutationObserver !== 'undefined') {
        var observer = new MutationObserver(function(mutations) {
          for (var m = 0; m < mutations.length; m++) {
            var added = mutations[m].addedNodes;
            for (var n = 0; n < added.length; n++) {
              var node = added[n];
              if (node && node.nodeType === 1) {
                dismissNagElement(node);
              }
            }
          }
        });
        observer.observe(document.body, { childList: true, subtree: false });
      }

      // Report SPA pushState / replaceState chart layout URL changes back to Swift
      var reportURL = function() {
        try {
          if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.confluenceBridge) {
            window.webkit.messageHandlers.confluenceBridge.postMessage({ href: window.location.href });
          }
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
    public let palette: ConfluencePalette

    public init(symbol: String, timeframeLabel: String, palette: ConfluencePalette) {
        self.symbol = symbol
        self.timeframeLabel = timeframeLabel
        self.palette = palette
    }

    private static let barOffsets: [(height: CGFloat, yShift: CGFloat, isBull: Bool)] = [
        (32, 18, true), (24, 8, false), (40, -6, true), (28, -14, true),
        (22, -4, false), (46, -18, true), (30, -28, true), (26, -16, false),
        (36, -24, true), (20, -10, false), (44, -26, true), (34, -36, true),
        (25, -28, false), (38, -32, true), (29, -40, true)
    ]

    public var body: some View {
        ZStack {
            palette.canvas

            VStack(spacing: 0) {
                Spacer()
                ForEach(0..<4, id: \.self) { _ in
                    Rectangle()
                        .fill(palette.hairlineDivider.opacity(0.45))
                        .frame(height: 0.75)
                    Spacer()
                }
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                ForEach(Array(Self.barOffsets.enumerated()), id: \.offset) { _, bar in
                    RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                        .fill(
                            (bar.isBull ? palette.longEmerald : palette.shortCrimson)
                                .opacity(palette.isLight ? 0.22 : 0.28)
                        )
                        .frame(width: 8, height: bar.height)
                        .offset(y: bar.yShift)
                }
            }
            .nativeShimmer()

            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(palette.champagneGold)
                    Text("Loading \(symbol) · \(timeframeLabel)…")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.primaryInk)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(palette.elevatedSurface.opacity(0.92), in: Capsule())
                .overlay(Capsule().strokeBorder(palette.border, lineWidth: 0.75))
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
    public let palette: ConfluencePalette
    public let isDark: Bool
    @Binding public var preferDesktop: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("tv_web_signin_tip_dismissed") private var isSignInTipDismissed: Bool = false

    private var session: TradingViewWebSessionManager {
        TradingViewWebSessionManager.shared
    }

    public init(
        symbol: String,
        timeframe: Timeframe,
        palette: ConfluencePalette,
        isDark: Bool,
        preferDesktop: Binding<Bool>
    ) {
        self.symbol = symbol
        self.timeframe = timeframe
        self.palette = palette
        self.isDark = isDark
        self._preferDesktop = preferDesktop
    }

    public var body: some View {
        let showSkeleton = (!session.hasCompletedFirstPaint || (session.isLoading && session.estimatedProgress < 0.72)) && session.loadErrorMessage == nil

        VStack(spacing: 0) {
            // Compact Liquid Glass utility bar
            HStack(spacing: 6) {
                Button {
                    session.syncToSymbol(symbol, timeframe: timeframe, isDark: isDark)
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 10, weight: .bold))
                        Text("Sync \(symbol)")
                            .font(.system(size: 10, weight: .bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(palette.onAccentInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(palette.champagneGold, in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                Group {
                    Button { session.goBack() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }
                    .disabled(!session.canGoBack)
                    .opacity(session.canGoBack ? 1.0 : 0.35)

                    Button { session.goForward() } label: {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }
                    .disabled(!session.canGoForward)
                    .opacity(session.canGoForward ? 1.0 : 0.35)

                    Button { session.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 26, height: 26)
                    }

                    Button {
                        preferDesktop.toggle()
                        session.setPreferDesktop(preferDesktop)
                    } label: {
                        Image(systemName: preferDesktop ? "desktopcomputer" : "iphone")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(preferDesktop ? palette.champagneGold : palette.primaryInk)
                            .frame(width: 26, height: 26)
                    }
                    .accessibilityLabel(preferDesktop ? "Desktop Web Mode" : "Mobile Web Mode")

                    Button {
                        session.toggleCleanMode()
                    } label: {
                        Image(systemName: session.isCleanModeEnabled ? "sparkles.rectangle.stack.fill" : "sparkles.rectangle.stack")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(session.isCleanModeEnabled ? palette.champagneGold : palette.primaryInk)
                            .frame(width: 26, height: 26)
                    }
                    .accessibilityLabel("Clean Chart Mode")
                }
                .foregroundStyle(palette.primaryInk)
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .confluenceLiquidGlass(cornerRadius: 12, borderColor: palette.border)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(palette.surface)

            // Fixed-height 2pt progress bar (never shifts WKWebView layout height while loading)
            ProgressView(value: min(1.0, max(0.0, session.estimatedProgress)))
                .progressViewStyle(.linear)
                .tint(palette.champagneGold)
                .frame(height: 2)
                .opacity((session.isLoading && session.estimatedProgress > 0 && session.estimatedProgress < 1.0) ? 1.0 : 0.0)

            // Dismissible 1-line Sign-In Tip
            if !isSignInTipDismissed {
                HStack(spacing: 6) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryInk)
                    Text("Sign in with TradingView email/username & password to keep layouts saved (Google blocks embedded WebView Sign-In).")
                        .font(.system(size: 10))
                        .foregroundStyle(palette.secondaryInk)
                        .lineLimit(2)
                    Spacer(minLength: 4)
                    Button {
                        isSignInTipDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(palette.tertiaryInk)
                            .padding(4)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(palette.elevatedSurface)
            }

            // Inline Offline / Error Retry Banner
            if let err = session.loadErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "wifi.exclamationmark")
                        .foregroundStyle(palette.shortCrimson)
                    Text(err)
                        .font(.caption2)
                        .foregroundStyle(palette.primaryInk)
                        .lineLimit(2)
                    Spacer()
                    Button("Retry") {
                        session.reload()
                    }
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(palette.onAccentInk)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(palette.champagneGold, in: Capsule())
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(palette.shortCrimson.opacity(0.14))
            }

            // Persistent WebView + Shimmer Loading Skeleton Overlay
            ZStack {
                TradingViewWebContainerView(
                    symbol: symbol,
                    timeframe: timeframe,
                    preferDesktop: preferDesktop,
                    isDark: isDark,
                    chartPalette: palette.chart
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showSkeleton {
                    ChartLoadingSkeletonView(
                        symbol: symbol,
                        timeframeLabel: timeframe.displayLabel,
                        palette: palette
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
        .onChange(of: preferDesktop) { _, newValue in
            session.setPreferDesktop(newValue)
        }
    }
}
