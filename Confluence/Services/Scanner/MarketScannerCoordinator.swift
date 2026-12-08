import Foundation
import BackgroundTasks
import os
import SwiftUI
import SignalEngine

public enum AlertBannerKind: Sendable, Equatable {
    case strongSignal(TradeDirection)
    case trapAlert
    case macroRelease
}

public struct FloatingAlertBanner: Identifiable, Sendable, Equatable {
    public let id = UUID()
    public let kind: AlertBannerKind
    public let title: String
    public let subtitle: String
    public let targetSignalId: String?
}

public struct FeedHealthEntry: Identifiable, Sendable {
    public let id = UUID()
    public let name: String
    public let healthy: Bool
    public let latencyMs: Double
    public let detail: String
    public let successCount: Int
    public let failureCount: Int
    public let fallbackCount: Int
    public let lastLatencyMs: Double
    public let droppedFormingBars: Int
    public let closedBarCount: Int
    public let lastBarTimestampISO8601: String?
    public let lastError: String?

    public init(
        name: String,
        healthy: Bool,
        latencyMs: Double,
        detail: String,
        successCount: Int = 0,
        failureCount: Int = 0,
        fallbackCount: Int = 0,
        lastLatencyMs: Double? = nil,
        droppedFormingBars: Int = 0,
        closedBarCount: Int = 0,
        lastBarTimestampISO8601: String? = nil,
        lastError: String? = nil
    ) {
        self.name = name
        self.healthy = healthy
        self.latencyMs = latencyMs
        self.detail = detail
        self.successCount = successCount
        self.failureCount = failureCount
        self.fallbackCount = fallbackCount
        self.lastLatencyMs = lastLatencyMs ?? latencyMs
        self.droppedFormingBars = droppedFormingBars
        self.closedBarCount = closedBarCount
        self.lastBarTimestampISO8601 = lastBarTimestampISO8601
        self.lastError = lastError
    }
}

@MainActor
@Observable
public final class MarketScannerCoordinator {
    public static let backgroundTaskIdentifier = "com.bilal.confluence.refresh"
    public static let manualScanDebounceSeconds: TimeInterval = 5.0
    public static let macroNewsRefreshTTLSeconds: TimeInterval = 900.0 // 15 minutes
    public static let maxScanAssetConcurrency: Int = 3

    public var settings: AppSettingsStore
    public let store: ConfluenceDataStore
    public let diagnosticLog: DiagnosticLogStore
    public let crashLogStore: CrashLogStore

    private let http: URLSessionHTTPClient
    private let reachability: NetworkReachabilityMonitor
    private let cryptoRouter: CryptoOHLCVRouter
    private let tradFiRouter: TradFiOHLCVRouter
    private let okxPositioning: OKXPositioningAdapter
    private let cftcCOT: CFTCCOTAdapter
    private let orderFlowAdapter: CryptoOrderFlowAdapter
    private let calendarService: EconomicCalendarService
    private let newsService: BreakingNewsService
    private let geminiClient: GeminiJudgeClient
    private let deepseekClient: OpenAICompatibleJudgeClient
    private let openRouterClient: OpenAICompatibleJudgeClient
    public static let dismissedSignalsDefaultsKey = "confluence.dismissedSignalFingerprints.v1"
    public static let dismissedSignalTTLSeconds: TimeInterval = 14.0 * 86_400.0

    @ObservationIgnored private var dismissedSignalFingerprints: Set<String> = []
    @ObservationIgnored private var dismissedSignalTimestamps: [String: TimeInterval] = [:]
    @ObservationIgnored private var feedHealthMap: [String: FeedHealthEntry] = [:]
    @ObservationIgnored private var lastManualScanStartedAt: Date?
    @ObservationIgnored private var lastMacroNewsRefreshAt: Date?
    @ObservationIgnored private var macroNewsRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var macroNewsRefreshGeneration: UInt64 = 0

    public var didStoreFallbackToInMemory: Bool { store.didFallbackToInMemory }
    public var storeFallbackWarningText: String? { store.storeFallbackErrorMessage }

    // Live terminal state (strictly real fetched / computed data — zero mock signals or prints)
    public var signals: [TradeSignal] = [] {
        didSet { signalsMutationVersion &+= 1 }
    }
    public var activeTraps: [BehavioralTrap] = []
    public var calendarEvents: [EconomicEvent] = []
    public var calendarClusters: [MacroClusterImpulse] = []
    public var calendarSourceLabel: String = "Not Scanned Yet"
    public var breakingNews: [BreakingNewsItem] = []
    public var fearGreed: FearGreedSnapshot?
    public var headlineCalibrationSummary: CalibrationSummary = PassiveOutcomeEvaluator.summarize(records: [], filter: .headlineFixed)
    public var headlineCalibrationInclLiveTicksSummary: CalibrationSummary = PassiveOutcomeEvaluator.summarize(records: [], filter: .headlineFixed)
    public var closedCandleUnrederivedLiveTickCount: Int = 0
    public var calibrationSummary: CalibrationSummary = PassiveOutcomeEvaluator.summarize(records: [])
    public var confidenceCalibrator: ConfidenceCalibrator = .inactive
    public var outcomeRecords: [SignalOutcomeRecord] = [] {
        didSet { tradeLedgerVersion &+= 1 }
    }
    public var outcomeBySignalId: [String: SignalOutcomeRecord] = [:]
    @ObservationIgnored private var reconciledOutcomes: [SignalOutcomeRecord] = []
    public var strategyBreakdowns: [StrategyDiagnosticBreakdown] = []
    public var tradeLedger: [TradeLedgerSnapshot] = [] {
        didSet { tradeLedgerVersion &+= 1 }
    }
    public private(set) var tradeLedgerVersion: Int = 0
    public var trapLogs: [TrapLogSnapshot] = []
    public var journalEntries: [JournalEntrySnapshot] = []
    public var journalSummary: JournalSummaryStats = JournalSummaryStats.compute(entries: [], totalSystemStrongSignals: 0)
    public var correlationWarningsByFingerprint: [String: [CorrelationPairWarning]] = [:]
    public var netExposureSummary: NetExposureSummary = NetExposureSummary(exposures: [], concentratedClusters: [], totalStrongSignals: 0)
    private var cachedDisplaySignals: [TradeSignal] = []
    private var cachedDisplaySignalsUsedClusterCap: Bool = false
    private var cachedDisplaySignalsVersion: Int = -1
    private var signalsMutationVersion: Int = 0
    public var profileWinRateComparison: ProfileWinRateComparison = WinRateBreakdown.byActiveProfile(records: [], activeProfileKey: "")
    public var cryptoOrderFlowEdgeDelta: CryptoOrderFlowEdgeDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: [])
    public var traderPsychologyReport: TraderPsychologyCoachReport = PsychologyReportBuilder.buildBehavioralAudit(outcomes: [], activeProfile: ActiveStrategyProfile())
    public var takenTradeKeys: Set<String> = []
    public var takenTradeStats: TakenTradeStats = TakenTradeStats()
    public var backfireAICritiqueByFingerprint: [String: String] = [:]
    private var cachedClosedCandlesBySymbol: [String: [Candle]] = [:] {
        didSet { signalsMutationVersion &+= 1 }
    }
    @ObservationIgnored private var cachedClosedCandlesByTimeframe: [Timeframe: [String: [Candle]]] = [:]
    @ObservationIgnored private var cachedHTFCandlesBySymbol: [String: [Candle]] = [:]
    @ObservationIgnored private var cachedProviderBySymbol: [String: String] = [:]
    @ObservationIgnored private var cachedOrderFlowBySymbol: [String: OrderFlowSnapshot] = [:]
    @ObservationIgnored private var cachedOKXBySymbol: [String: OKXDerivativesSnapshot] = [:]
    @ObservationIgnored private var cachedCOTBySymbol: [String: [CFTCCOTRecord]] = [:]
    @ObservationIgnored private var reevaluationTask: Task<Void, Never>?

    // Notification Bell Inbox & Deep-Link Routing
    public var notifications: [NotificationItemSnapshot] = []
    public var unreadNotificationCount: Int = 0
    public var isNotificationInboxPresented: Bool = false
    public var pendingDeepLink: NavigationDeepLink?
    public var highlightedSignalFingerprint: String?
    public var highlightedNewsEventID: String?

    // Scanning, Quota & Diagnostics state
    public var isScanning: Bool = false
    public var scanProgressByMarket: [MarketClass: String] = [:]
    public var lastScanDate: Date?
    public var lastScanError: String?
    /// Set when a foreground scan is aborted before any network call (e.g. zero strategies enabled).
    public var scanBlockedMessage: String?
    public static let noStrategiesEnabledMessage = "Enable at least 1 strategy in Signal Rules & AI before scanning."
    public var scheduledPreNewsCount: Int = 0
    public var notificationStatusDescription: String = "Checking..."
    public var activeBanner: FloatingAlertBanner?
    public var newlyArrivedSignalIds: Set<String> = []
    public var feedHealthResults: [FeedHealthEntry] = []
    public var isCheckingHealth: Bool = false
    public var geminiDailyCallsUsed: Int = 0
    public var discoveredAIModels: [AIProviderOption: [AIModelInfo]] = [:]
    public var isTestingAIKey: Bool = false
    public var aiKeyTestMessage: String? = nil

    public let livePriceService: LivePriceService
    public let liveOrderFlowService: LiveOrderFlowService
    public let journalCoordinator: SignalJournalCoordinator
    public var journalSectionStats: [JournalSectionStat] = WinRateBreakdown.byJournalSection(entries: [])
    public var originWinRates: [OriginWinRateStat] = WinRateBreakdown.byOrigin(records: [])
    public var strengthBuckets: [StrengthBucketStat] = WinRateBreakdown.byStrengthBucket(records: [])
    public var nextScheduledScanEpochSeconds: TimeInterval? = nil
    @ObservationIgnored private var autoScanTask: Task<Void, Never>?
    @ObservationIgnored private var activeScanTask: Task<Void, Never>?
    @ObservationIgnored private var scanGeneration: UInt64 = 0

    public static let maxCachedBarsPerSymbol = 300

    public var scanUsageEstimate: ScanUsageEstimate {
        ScanSchedulePolicy.estimateDailyUsage(
            symbolCount: max(1, settings.activeWatchlistAssets.count),
            configuredMinutes: settings.payload.autoScanIntervalMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    public init(settings: AppSettingsStore, store: ConfluenceDataStore) {
        self.settings = settings
        self.store = store
        self.diagnosticLog = DiagnosticLogStore(store: store)
        self.crashLogStore = CrashLogStore(store: store)
        let client = URLSessionHTTPClient()
        self.http = client
        self.reachability = NetworkReachabilityMonitor()
        self.cryptoRouter = CryptoOHLCVRouter(http: client)
        self.tradFiRouter = TradFiOHLCVRouter(http: client)
        self.okxPositioning = OKXPositioningAdapter(http: client)
        self.cftcCOT = CFTCCOTAdapter(http: client)
        let ofAdapter = CryptoOrderFlowAdapter(http: client)
        self.orderFlowAdapter = ofAdapter
        self.calendarService = EconomicCalendarService(http: client)
        self.newsService = BreakingNewsService(http: client)
        self.geminiClient = GeminiJudgeClient(http: client)
        self.deepseekClient = OpenAICompatibleJudgeClient(provider: .deepseek, http: client)
        self.openRouterClient = OpenAICompatibleJudgeClient(provider: .openrouter, http: client)
        self.livePriceService = LivePriceService(http: client)
        self.liveOrderFlowService = LiveOrderFlowService(adapter: ofAdapter)
        self.journalCoordinator = SignalJournalCoordinator(store: store)
        self.liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)

        self.journalCoordinator.onStatsChanged = { [weak self] in
            guard let self else { return }
            self.trapLogs = self.store.fetchTrapLogs(limit: 300)
            self.recomputeCalibration()
            self.acquireActivePositionsLiveFeed()
        }
        self.journalCoordinator.onDiagnosticWarning = { [weak self] msg in
            guard let self else { return }
            self.diagnosticLog.log(.warn, category: .engine, message: msg)
        }

        loadDismissedSignalFingerprints()
        wireNotificationRouter()
        wireLivePriceMonitor()
        loadPersistedState()
    }

    /// Cancels any in-flight scan, switches the active entry timeframe (15m / 30m / 1H / 4H / 1D),
    /// keeps `htfTimeframe` strictly higher than `entryTimeframe`, clears stale candle caches,
    /// and immediately triggers a fresh scan.
    public func handleEntryTimeframeChanged(to newTF: Timeframe) {
        guard settings.payload.entryTimeframe != newTF || !isScanning else { return }
        if isScanning {
            diagnosticLog.log(.warn, category: .engine, message: "Cancelling in-flight scan due to timeframe switch -> \(newTF.displayLabel).")
        }
        activeScanTask?.cancel()
        activeScanTask = nil
        scanGeneration &+= 1
        isScanning = false
        settings.payload.entryTimeframe = newTF
        let safeHTF = AppSettingsStore.effectiveHTFTimeframe(for: newTF, configured: settings.payload.htfTimeframe)
        if settings.payload.htfTimeframe != safeHTF {
            settings.payload.htfTimeframe = safeHTF
        }
        cachedClosedCandlesBySymbol.removeAll(keepingCapacity: true)
        cachedHTFCandlesBySymbol.removeAll(keepingCapacity: true)
        lastManualScanStartedAt = Date()
        activeScanTask = Task { [weak self] in
            await self?.scanAllMarkets(isBackground: false)
        }
    }

    private func recordFeedHealth(
        key: String,
        displayName: String? = nil,
        success: Bool,
        didFallback: Bool = false,
        latencyMs: Double,
        detail: String,
        droppedFormingBars: Int = 0,
        closedBarCount: Int = 0,
        lastBarEpochSeconds: TimeInterval? = nil,
        errorText: String? = nil
    ) {
        let prev = feedHealthMap[key]
        let prevSuccess = prev?.successCount ?? 0
        let prevFailure = prev?.failureCount ?? 0
        let prevFallback = prev?.fallbackCount ?? 0
        let prevDropped = prev?.droppedFormingBars ?? 0
        let lastBarISO: String? = lastBarEpochSeconds.map {
            Date(timeIntervalSince1970: $0).ISO8601Format()
        } ?? prev?.lastBarTimestampISO8601
        let updated = FeedHealthEntry(
            name: displayName ?? prev?.name ?? key,
            healthy: success,
            latencyMs: latencyMs,
            detail: detail,
            successCount: prevSuccess + (success ? 1 : 0),
            failureCount: prevFailure + (success ? 0 : 1),
            fallbackCount: prevFallback + (didFallback ? 1 : 0),
            lastLatencyMs: latencyMs,
            droppedFormingBars: prevDropped + droppedFormingBars,
            closedBarCount: closedBarCount > 0 ? closedBarCount : (prev?.closedBarCount ?? 0),
            lastBarTimestampISO8601: lastBarISO,
            lastError: success ? prev?.lastError : errorText
        )
        feedHealthMap[key] = updated
        feedHealthResults = feedHealthMap.values.sorted { $0.name < $1.name }
    }

    /// Trims non-visible in-memory candle and order-flow caches under iOS memory pressure (iPhone 12 4GB RAM guard).
    public func trimNonVisibleCaches() {
        let keepSymbols = Set(signals.map(\.symbol)).union(journalCoordinator.openTrackedSymbols)
        cachedClosedCandlesBySymbol = cachedClosedCandlesBySymbol.reduce(into: [:]) { acc, pair in
            if keepSymbols.contains(pair.key) {
                acc[pair.key] = Array(pair.value.suffix(120))
            }
        }
        cachedHTFCandlesBySymbol.removeAll(keepingCapacity: false)
        cachedOrderFlowBySymbol.removeAll(keepingCapacity: false)
        diagnosticLog.log(.info, category: .engine, message: "Memory warning received: trimmed non-visible candle/order-flow caches.")
    }

    public func availableModels(for provider: AIProviderOption) -> [AIModelInfo] {
        if let fetched = discoveredAIModels[provider], !fetched.isEmpty {
            return fetched
        }
        return provider.fallbackModels
    }

    private func aiClient(for provider: AIProviderOption) -> any AIJudgeClient {
        switch provider {
        case .gemini: return geminiClient
        case .deepseek: return deepseekClient
        case .openrouter: return openRouterClient
        }
    }

    public func testSelectedAIProviderKey() async {
        let provider = settings.payload.aiProvider
        isTestingAIKey = true
        aiKeyTestMessage = nil
        defer { isTestingAIKey = false }

        guard let key = await KeychainStore.shared.read(provider.keychainKey), !key.isEmpty else {
            aiKeyTestMessage = "Save a \(provider.shortLabel) API key first."
            return
        }
        do {
            let models = try await aiClient(for: provider).listModels(apiKey: key)
            discoveredAIModels[provider] = models
            if let first = models.first, !models.contains(where: { $0.id == settings.payload.aiModelID }) {
                settings.payload.aiModelID = first.id
            }
            aiKeyTestMessage = "Connected to \(provider.displayName) · \(models.count) models listed."
            diagnosticLog.log(.info, category: .ai, message: "AI discovery (\(provider.shortLabel)): \(models.count) models.")
        } catch {
            aiKeyTestMessage = "Failed: \(SecretRedactor.redact(error.localizedDescription))"
            diagnosticLog.log(.warn, category: .ai, message: "AI key test failed (\(provider.shortLabel)): \(error.localizedDescription)")
        }
    }

    public func summarizeBreakingNewsImpact(headline: String, affectedAssets: [String]) async -> String? {
        guard settings.payload.geminiEnabled else { return nil }
        let provider = settings.payload.aiProvider
        guard let key = await KeychainStore.shared.read(provider.keychainKey), !key.isEmpty else { return nil }
        do {
            let summary = try await aiClient(for: provider).summarizeBreakingImpact(
                headline: headline,
                affectedAssets: affectedAssets,
                apiKey: key,
                dailyLimit: settings.payload.geminiDailyCallLimit,
                modelID: settings.payload.aiModelID
            )
            self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
            return summary
        } catch {
            diagnosticLog.log(.warn, category: .ai, message: "AI news summary (\(provider.shortLabel)) failed: \(error.localizedDescription)")
            return nil
        }
    }

    private func wireLivePriceMonitor() {
        livePriceService.updateModes(
            tradFi: settings.payload.tradFiLiveFeedMode,
            crypto: settings.payload.cryptoLiveFeedMode
        )
        livePriceService.onQuoteReceived = { [weak self] quote in
            guard let self else { return }
            self.handleLivePriceTick(quote)
        }
    }

    public func syncLiveFeedModesFromSettings() {
        livePriceService.updateModes(
            tradFi: settings.payload.tradFiLiveFeedMode,
            crypto: settings.payload.cryptoLiveFeedMode
        )
    }

    public func handleScenePhaseActive(_ isActive: Bool) {
        livePriceService.setForegroundActive(isActive)
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        liveOrderFlowService.setForegroundActive(isActive)
        if isActive {
            syncLiveFeedModesFromSettings()
            acquireActivePositionsLiveFeed()
            Task { [weak self] in
                guard let self else { return }
                let liveSnapshot = self.currentLivePriceSnapshot()
                var byTF = self.cachedClosedCandlesByTimeframe
                if !self.cachedClosedCandlesBySymbol.isEmpty {
                    byTF[self.settings.payload.entryTimeframe] = self.cachedClosedCandlesBySymbol
                }
                if byTF.isEmpty {
                    byTF[self.settings.payload.entryTimeframe] = [:]
                }
                await self.journalCoordinator.reconcileClosedCandlesByTimeframe(
                    candlesByTimeframeAndSymbol: byTF,
                    livePrices: liveSnapshot.prices,
                    livePriceTimestamps: liveSnapshot.timestamps
                )
            }
            scanOnOpenIfDue()
            restartAutoScanLoop()
        } else {
            stopAutoScanLoop()
            TradingViewWebSessionManager.shared.flushCookieVaultOnBackground()
        }
    }

    public func startScan(isBackground: Bool = false, forceRestart: Bool = false) {
        if !isBackground && !forceRestart {
            if isScanning { return }
            if let lastStart = lastManualScanStartedAt,
               Date().timeIntervalSince(lastStart) < Self.manualScanDebounceSeconds {
                return
            }
        }
        if forceRestart {
            if isScanning {
                diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Cancelling in-flight scan to restart.")
            }
            activeScanTask?.cancel()
            activeScanTask = nil
            scanGeneration &+= 1
            isScanning = false
        }
        if !isBackground {
            lastManualScanStartedAt = Date()
        }
        activeScanTask = Task { [weak self] in
            await self?.scanAllMarkets(isBackground: isBackground)
        }
    }

    public func scanOnOpenIfDue(nowEpochSeconds: TimeInterval = Date().timeIntervalSince1970) {
        guard !isScanning else { return }
        let due = ScanSchedulePolicy.shouldScanOnOpen(
            enabled: settings.payload.scanOnOpenEnabled,
            lastScanEpochSeconds: lastScanDate?.timeIntervalSince1970,
            nowEpochSeconds: nowEpochSeconds
        )
        guard due else { return }
        startScan(isBackground: false, forceRestart: true)
    }

    public func restartAutoScanLoop() {
        stopAutoScanLoop()
        let effectiveMinutes = ScanSchedulePolicy.effectiveIntervalMinutes(
            configuredMinutes: settings.payload.autoScanIntervalMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
        guard effectiveMinutes > 0 else {
            nextScheduledScanEpochSeconds = nil
            return
        }
        let now = Date().timeIntervalSince1970
        nextScheduledScanEpochSeconds = ScanSchedulePolicy.nextScanEpochSeconds(
            lastScanEpochSeconds: lastScanDate?.timeIntervalSince1970,
            configuredMinutes: settings.payload.autoScanIntervalMinutes,
            isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
            nowEpochSeconds: now
        )
        autoScanTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let minutes = ScanSchedulePolicy.effectiveIntervalMinutes(
                    configuredMinutes: self.settings.payload.autoScanIntervalMinutes,
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
                )
                guard minutes > 0 else {
                    self.nextScheduledScanEpochSeconds = nil
                    return
                }
                let nextEpoch = ScanSchedulePolicy.nextScanEpochSeconds(
                    lastScanEpochSeconds: self.lastScanDate?.timeIntervalSince1970,
                    configuredMinutes: self.settings.payload.autoScanIntervalMinutes,
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    nowEpochSeconds: Date().timeIntervalSince1970
                )
                self.nextScheduledScanEpochSeconds = nextEpoch
                let sleepSec = max(15.0, (nextEpoch ?? (Date().timeIntervalSince1970 + Double(minutes * 60))) - Date().timeIntervalSince1970)
                try? await Task.sleep(for: .seconds(sleepSec))
                if Task.isCancelled { return }
                // Re-check schedule after waking in case a manual scan ran during sleep
                let recheckEpoch = ScanSchedulePolicy.nextScanEpochSeconds(
                    lastScanEpochSeconds: self.lastScanDate?.timeIntervalSince1970,
                    configuredMinutes: self.settings.payload.autoScanIntervalMinutes,
                    isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                    nowEpochSeconds: Date().timeIntervalSince1970
                )
                if let recheckEpoch, recheckEpoch > Date().timeIntervalSince1970 + 5.0 {
                    self.nextScheduledScanEpochSeconds = recheckEpoch
                    continue
                }
                if !self.isScanning {
                    let scanTask: Task<Void, Never> = Task { @MainActor [weak self] in
                        guard let self else { return }
                        await self.scanAllMarkets(isBackground: false)
                    }
                    self.activeScanTask = scanTask
                    await withTaskCancellationHandler {
                        await scanTask.value
                    } onCancel: {
                        scanTask.cancel()
                    }
                }
            }
        }
    }

    public func stopAutoScanLoop() {
        autoScanTask?.cancel()
        autoScanTask = nil
    }

    public func acquireActivePositionsLiveFeed() {
        let trackedSyms = Array(Set(journalCoordinator.openTrackedSymbols)).sorted()
        if trackedSyms.isEmpty {
            livePriceService.release(owner: "positions_monitor")
        } else {
            livePriceService.acquire(owner: "positions_monitor", symbols: trackedSyms)
        }
    }

    private func currentLivePriceSnapshot() -> (prices: [String: Double], timestamps: [String: TimeInterval]) {
        var prices: [String: Double] = [:]
        var timestamps: [String: TimeInterval] = [:]
        for sym in Set(signals.map(\.symbol) + journalCoordinator.openTrackedSymbols) {
            if let q = livePriceService.latest(for: sym), q.price.isFinite, q.price > 0 {
                prices[sym] = q.price
                timestamps[sym] = q.asOfEpochSeconds
            } else if let lastBar = cachedClosedCandlesBySymbol[sym]?.last, lastBar.close.isFinite, lastBar.close > 0 {
                prices[sym] = lastBar.close
                timestamps[sym] = lastBar.closeTimeEpochSeconds
            }
        }
        return (prices, timestamps)
    }

    private func currentLivePricesMap() -> [String: Double] {
        currentLivePriceSnapshot().prices
    }

    public func handleLivePriceTick(_ quote: LivePriceQuote) {
        journalCoordinator.enqueueLiveQuote(quote)
    }

    private func wireNotificationRouter() {
        let router = NotificationCenterRouter.shared
        router.onForegroundSystemNotification = { [weak self] snapshot in
            guard let self else { return }
            self.recordNotification(snapshot)
        }
        router.onMarkReadById = { [weak self] id in
            guard let self else { return }
            self.markNotificationRead(id: id)
        }
        router.onDeepLink = { [weak self] link in
            guard let self else { return }
            self.pendingDeepLink = link
        }
    }

    public func loadPersistedState() {
        self.signals = store.fetchSignals(limit: 150)
        self.outcomeRecords = store.fetchOutcomeRecords()
        self.tradeLedger = store.fetchTradeLedger(limit: 300)
        self.trapLogs = store.fetchTrapLogs(limit: 300)
        self.journalEntries = store.fetchJournalEntries(limit: 500)
        self.journalCoordinator.loadFromStore()
        recomputeCalibration()
        recomputeCorrelations()
        reloadNotifications()
        for sig in signals {
            if let lastClose = sig.recentCandles.last?.close {
                livePriceService.seedReferenceClose(lastClose, for: sig.symbol)
            }
        }
        acquireActivePositionsLiveFeed()
        Task {
            self.geminiDailyCallsUsed = await geminiClient.dailyUsageCount()
            await refreshNotificationStatus()
        }
    }

    // MARK: - Trade Journal, Correlation Awareness, Broker Offsets & Backup/CSV (v1.4)

    public func recomputeJournalSummary() {
        let strongCount = signals.filter { $0.category == .strongSignal }.count
        self.journalSummary = JournalSummaryStats.compute(
            entries: journalEntries,
            totalSystemStrongSignals: max(strongCount, tradeLedger.count)
        )
    }

    public func recomputeCorrelations() {
        let useClusterCap = settings.payload.oneSignalPerCorrelatedCluster
        let activeList: [TradeSignal]
        if useClusterCap {
            activeList = CorrelationAnalyzer.filterOnePerCorrelatedCluster(
                signals: signals,
                candlesBySymbol: cachedClosedCandlesBySymbol
            )
        } else {
            activeList = signals
        }
        self.cachedDisplaySignals = activeList
        self.cachedDisplaySignalsUsedClusterCap = useClusterCap
        self.cachedDisplaySignalsVersion = self.signalsMutationVersion
        self.correlationWarningsByFingerprint = CorrelationAnalyzer.analyzeActiveSignals(
            signals: activeList,
            candlesBySymbol: cachedClosedCandlesBySymbol
        )
        self.netExposureSummary = CorrelationAnalyzer.netExposureSummary(signals: activeList)
    }

    /// Signals displayed in the feed (O(1) cached result honoring `oneSignalPerCorrelatedCluster` without recomputing Pearson matrices in `View.body`).
    public var displaySignals: [TradeSignal] {
        let useClusterCap = settings.payload.oneSignalPerCorrelatedCluster
        if useClusterCap == cachedDisplaySignalsUsedClusterCap
            && cachedDisplaySignalsVersion == signalsMutationVersion
            && (useClusterCap || cachedDisplaySignals.count == signals.count) {
            return cachedDisplaySignals
        }
        if useClusterCap {
            return CorrelationAnalyzer.filterOnePerCorrelatedCluster(
                signals: signals,
                candlesBySymbol: cachedClosedCandlesBySymbol
            )
        }
        return signals
    }

    public func cachedCandles(for symbol: String) -> [Candle] {
        cachedClosedCandlesBySymbol[symbol] ?? []
    }

    public func lastKnownPrice(for symbol: String) -> Double? {
        if let bar = cachedClosedCandlesBySymbol[symbol]?.last {
            return bar.close
        }
        if let sig = signals.first(where: { $0.symbol == symbol }) {
            return sig.recentCandles.last?.close ?? sig.levels?.entryMid
        }
        return nil
    }

    public func journalEntry(forSignalFingerprint fingerprint: String) -> JournalEntrySnapshot? {
        journalEntries.first { $0.signalFingerprint == fingerprint }
    }

    public func makeJournalDraft(from signal: TradeSignal) -> JournalEntrySnapshot {
        if let existing = journalEntry(forSignalFingerprint: signal.fingerprint) {
            return existing
        }
        let lv = settings.displayLevels(for: signal) ?? signal.levels
        let outcomeRec = outcomeBySignalId[signal.fingerprint]
        return JournalEntrySnapshot(
            signalFingerprint: signal.fingerprint,
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            timeframe: signal.timeframe,
            direction: signal.direction,
            plannedEntry: lv?.entryMid ?? signal.recentCandles.last?.close ?? 0,
            actualFillPrice: lv?.entryMid,
            stopLoss: lv?.stopLoss ?? 0,
            tp1: lv?.tp1 ?? 0,
            tp2: (lv?.isTP2Enabled == true) ? lv?.tp2 : nil,
            outcome: .open,
            systemRMultiple: outcomeRec?.isResolved == true ? outcomeRec?.rMultiple : nil,
            strategyIDs: signal.alignedStrategies.map(\.id),
            tags: [signal.regime.badgeLabel, signal.killzone.displayName],
            notes: "",
            takenAt: Date()
        )
    }

    public func saveJournalEntry(_ entry: JournalEntrySnapshot) {
        store.upsertJournalEntry(entry)
        self.journalEntries = store.fetchJournalEntries(limit: 500)
        recomputeJournalSummary()
    }

    public func deleteJournalEntry(id: String) {
        store.deleteJournalEntry(id: id)
        self.journalEntries = store.fetchJournalEntries(limit: 500)
        recomputeJournalSummary()
    }

    public func exportBackupArchiveURL() -> URL? {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        return BackupArchiveService.exportBackupFile(settings: settings.payload, store: store, appVersion: ver)
    }

    public func exportBackupJSONString() -> String? {
        let ver = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.5.0"
        return BackupArchiveService.exportBackupJSONString(settings: settings.payload, store: store, appVersion: ver)
    }

    public func importBackupArchive(from data: Data, mode: BackupImportMode) throws -> BackupImportSummary {
        let summary = try BackupArchiveService.restoreArchive(
            from: data,
            mode: mode,
            settingsStore: settings,
            dataStore: store
        )
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        loadPersistedState()
        diagnosticLog.log(
            .info,
            category: .engine,
            message: "Restored backup (\(mode.rawValue)): \(summary.signalsImported) signals, \(summary.outcomesImported) outcomes, \(summary.journalImported) journal entries."
        )
        return summary
    }

    public func exportTradeLedgerCSVURL() -> URL? {
        let csv = BackupArchiveService.buildTradeLedgerCSV(entries: tradeLedger)
        return BackupArchiveService.writeCSVToTemporaryFile(content: csv, filename: "Confluence_Trade_Ledger.csv")
    }

    public func exportJournalCSVURL() -> URL? {
        let tracked = journalCoordinator.allEntries
        let csv = tracked.isEmpty
            ? BackupArchiveService.buildJournalCSV(entries: journalEntries)
            : BackupArchiveService.buildTrackedJournalCSV(entries: tracked, takenCanonicalKeys: takenTradeKeys)
        return BackupArchiveService.writeCSVToTemporaryFile(content: csv, filename: "Confluence_Trade_Journal.csv")
    }

    public func reloadTakenTrades() {
        let records = store.fetchTakenTrades().filter(\.isTaken)
        self.takenTradeKeys = Set(records.map(\.canonicalKey))
        self.takenTradeStats = TakenTradeStats.compute(
            entries: journalCoordinator.allEntries,
            takenKeys: self.takenTradeKeys
        )
    }

    public func isTradeTaken(for signal: TradeSignal) -> Bool {
        let canonical = CanonicalSignalKey.make(for: signal)
        return takenTradeKeys.contains(canonical) || takenTradeKeys.contains(signal.fingerprint)
    }

    public func isTradeTaken(for entry: TrackedJournalTrade) -> Bool {
        TakenTradeStats.isTaken(entry, takenKeys: takenTradeKeys)
    }

    public func toggleTradeTaken(for signal: TradeSignal) {
        let canonical = CanonicalSignalKey.make(for: signal)
        let currentlyTaken = isTradeTaken(for: signal)
        if currentlyTaken {
            store.setTakenTrade(canonicalKey: canonical, isTaken: false)
            store.setTakenTrade(canonicalKey: signal.fingerprint, isTaken: false)
            takenTradeKeys.remove(canonical)
            takenTradeKeys.remove(signal.fingerprint)
        } else {
            store.setTakenTrade(canonicalKey: canonical, isTaken: true)
            takenTradeKeys.insert(canonical)
        }
        takenTradeStats = TakenTradeStats.compute(
            entries: journalCoordinator.allEntries,
            takenKeys: takenTradeKeys
        )
    }

    public func toggleTradeTaken(for entry: TrackedJournalTrade) {
        let canonical = entry.forensics?.canonicalKey ?? CanonicalSignalKey.make(
            symbol: entry.symbol,
            timeframe: entry.timeframe,
            section: entry.section,
            direction: entry.direction,
            barOpenEpochSeconds: entry.signalBarTimestamp
        )
        let currentlyTaken = isTradeTaken(for: entry)
        if currentlyTaken {
            store.setTakenTrade(canonicalKey: canonical, isTaken: false)
            store.setTakenTrade(canonicalKey: entry.id, isTaken: false)
            takenTradeKeys.remove(canonical)
            takenTradeKeys.remove(entry.id)
        } else {
            store.setTakenTrade(canonicalKey: canonical, isTaken: true)
            takenTradeKeys.insert(canonical)
        }
        takenTradeStats = TakenTradeStats.compute(
            entries: journalCoordinator.allEntries,
            takenKeys: takenTradeKeys
        )
    }

    public var canRequestBackfireAICritique: Bool {
        guard settings.payload.geminiEnabled else { return false }
        let limit = settings.payload.geminiDailyCallLimit
        return limit > 0 && AIDailyUsageTracker.currentCount() < limit
    }

    /// Lazily requests a display-only blunt AI counter-case when the user expands "Why This Could Backfire".
    /// Strictly read-only — never mutates signal category, score, levels, or gates, and strictly honors the shared daily cap.
    public func requestBackfireAICritique(for signal: TradeSignal) async -> String? {
        if let existing = backfireAICritiqueByFingerprint[signal.fingerprint], !existing.isEmpty {
            return existing
        }
        if let alreadyJudged = signal.aiJudgment?.invalidationCheck.trimmingCharacters(in: .whitespacesAndNewlines),
           !alreadyJudged.isEmpty {
            backfireAICritiqueByFingerprint[signal.fingerprint] = alreadyJudged
            return alreadyJudged
        }
        guard canRequestBackfireAICritique else { return nil }
        let provider = settings.payload.aiProvider
        guard let rawKey = await KeychainStore.shared.read(provider.keychainKey) else { return nil }
        let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return nil }
        let client = aiClient(for: provider)
        let dailyLimit = settings.payload.geminiDailyCallLimit
        let modelID = settings.payload.aiModelID
        guard let judgment = try? await client.judgeSignal(
            signal,
            apiKey: key,
            dailyLimit: dailyLimit,
            modelID: modelID
        ) else {
            self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
            return nil
        }
        self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
        let text = judgment.invalidationCheck.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        backfireAICritiqueByFingerprint[signal.fingerprint] = text
        return text
    }

    /// Recomputes Calibration KPIs (fixed headline + active custom filter), slice-aware Platt calibrator,
    /// Crypto Order Flow edge delta, active-profile stats, and adaptive Psychology coaching report immediately.
    public func recomputeCalibration() {
        let filter = settings.buildCalibrationFilterConfig()
        let activeProfile = settings.activeStrategyProfile
        let signalsByFP = store.fetchSignalsByFingerprint(limit: 500)
        let enriched: [SignalOutcomeRecord] = outcomeRecords.map { rec in
            if rec.riskRewardRatio != nil && rec.entryBarCloseEpochSeconds != nil && !rec.activeStrategyProfileKey.isEmpty && rec.canonicalKey != nil {
                return rec
            }
            let sig = signalsByFP[rec.signalId]
            return SignalOutcomeRecord(
                signalId: rec.signalId,
                symbol: rec.symbol,
                marketClass: rec.marketClass,
                category: rec.category,
                direction: rec.direction,
                predictedProbability: rec.predictedProbability,
                status: rec.status,
                netReturnPercent: rec.netReturnPercent,
                rMultiple: rec.rMultiple,
                strategyIds: rec.strategyIds,
                hadMacroCatalyst: rec.hadMacroCatalyst,
                resolvedAtEpochSeconds: rec.resolvedAtEpochSeconds,
                regime: rec.regime ?? sig?.regime,
                killzone: rec.killzone ?? sig?.killzone,
                timeframe: rec.timeframe ?? sig?.timeframe,
                dataProvider: rec.dataProvider ?? sig?.dataProvider,
                riskRewardRatio: rec.riskRewardRatio ?? sig?.levels?.riskRewardRatio,
                entryBarCloseEpochSeconds: rec.entryBarCloseEpochSeconds ?? sig?.barCloseEpochSeconds,
                lifecycleStatus: rec.lifecycleStatus,
                filledAtEpochSeconds: rec.filledAtEpochSeconds,
                fillWindowBars: rec.fillWindowBars,
                isLegacyImmediateFill: rec.isLegacyImmediateFill,
                origin: sig?.origin ?? rec.origin,
                activeStrategyProfileKey: rec.activeStrategyProfileKey.isEmpty ? (sig?.activeStrategyProfileKey ?? "") : rec.activeStrategyProfileKey,
                enabledStrategyIDsCSV: rec.enabledStrategyIDsCSV,
                orderFlowStatus: rec.orderFlowStatus == "off" ? (sig?.orderFlowStatus ?? rec.orderFlowStatus) : rec.orderFlowStatus,
                canonicalKey: rec.canonicalKey ?? sig.map { CanonicalSignalKey.make(for: $0) },
                fillSlippageR: rec.fillSlippageR
            )
        }
        let trackedEntries = journalCoordinator.allEntries
        var candlesBySymTF: [String: [Candle]] = [:]
        for (tf, bySym) in cachedClosedCandlesByTimeframe {
            for (sym, bars) in bySym where !bars.isEmpty {
                candlesBySymTF["\(sym)|\(tf.rawValue)"] = bars
            }
        }
        let activeEntryTFKey = settings.payload.entryTimeframe.rawValue
        for (sym, bars) in cachedClosedCandlesBySymbol where !bars.isEmpty {
            candlesBySymTF["\(sym)|\(activeEntryTFKey)"] = bars
        }
        var fingerprintsBySymTF: [String: [String]] = [:]
        for (fp, sig) in signalsByFP {
            let key = "\(sig.symbol)|\(sig.timeframe.rawValue)"
            fingerprintsBySymTF[key, default: []].append(fp)
            if !sig.recentCandles.isEmpty {
                var mergedBars = candlesBySymTF[key] ?? []
                mergedBars.append(contentsOf: sig.recentCandles)
                candlesBySymTF[key] = mergedBars
            }
        }
        let liveTickSymTFs = Set(
            trackedEntries
                .filter { !$0.isLookaheadQuarantined && $0.isLiveTickDrivenResolution }
                .map { "\($0.symbol)|\($0.timeframe.rawValue)" }
        )
        for key in liveTickSymTFs {
            if let fps = fingerprintsBySymTF[key] {
                for fp in fps {
                    if let replay = store.fetchReplayCandles(fingerprint: fp), !replay.candles.isEmpty {
                        candlesBySymTF[key, default: []].append(contentsOf: replay.candles)
                    }
                }
            }
        }
        for (key, bars) in candlesBySymTF {
            var dedup: [TimeInterval: Candle] = [:]
            for b in bars where b.isClosed {
                dedup[b.openTimeEpochSeconds] = b
            }
            candlesBySymTF[key] = dedup.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        }

        let reconciled = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: enriched,
            journalEntries: trackedEntries,
            includeLiveTicks: false,
            closedCandlesBySymbolTimeframe: candlesBySymTF
        )
        let reconciledInclLiveTicks = PassiveOutcomeEvaluator.reconcileWithJournal(
            records: enriched,
            journalEntries: trackedEntries,
            includeLiveTicks: true,
            closedCandlesBySymbolTimeframe: candlesBySymTF
        )
        self.closedCandleUnrederivedLiveTickCount = PassiveOutcomeEvaluator.countUnrederivedLiveTickExclusions(
            records: enriched,
            journalEntries: trackedEntries,
            closedCandlesBySymbolTimeframe: candlesBySymTF,
            filter: .headlineFixed
        )
        self.journalSectionStats = WinRateBreakdown.byJournalSection(entries: trackedEntries)

        let forwardTraps = trapLogs.filter { !$0.isBackfilled }
        let trapStats = TrapAccuracyStats(
            respectedCount: forwardTraps.filter { $0.postTrapOutcome == .respected }.count,
            invalidatedCount: forwardTraps.filter { $0.postTrapOutcome == .invalidated }.count,
            backfilledExcludedCount: trapLogs.count - forwardTraps.count
        )

        let recordCalibrator = ConfidenceCalibrator.fit(
            records: reconciled,
            filter: .headlineFixed,
            activeProfileKey: activeProfile.profileKey
        )
        if recordCalibrator.isActive {
            self.confidenceCalibrator = recordCalibrator
        } else {
            self.confidenceCalibrator = ConfidenceCalibrator.fit(journalEntries: trackedEntries)
        }
        self.headlineCalibrationSummary = PassiveOutcomeEvaluator.summarize(
            records: reconciled,
            trapStats: trapStats,
            filter: .headlineFixed
        )
        self.headlineCalibrationInclLiveTicksSummary = PassiveOutcomeEvaluator.summarize(
            records: reconciledInclLiveTicks,
            trapStats: trapStats,
            filter: .headlineFixed
        )
        self.calibrationSummary = PassiveOutcomeEvaluator.summarize(
            records: reconciled,
            trapStats: trapStats,
            filter: filter
        )
        self.reconciledOutcomes = reconciled
        self.strategyBreakdowns = PassiveOutcomeEvaluator.analyzeStrategyPerformance(records: reconciled, filter: filter)
        self.outcomeBySignalId = Dictionary(reconciled.map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })
        let trapSummaryItems = forwardTraps.map {
            TrapOutcomeSummaryItem(id: $0.trapKey, outcome: $0.postTrapOutcome)
        }
        self.originWinRates = WinRateBreakdown.byOrigin(
            records: reconciled,
            trapOutcomes: trapSummaryItems,
            filter: .headlineFixed
        )
        self.strengthBuckets = WinRateBreakdown.byStrengthBucket(
            records: reconciled,
            filter: .headlineFixed
        )
        self.profileWinRateComparison = WinRateBreakdown.byActiveProfile(
            records: reconciled,
            activeProfileKey: activeProfile.profileKey,
            filter: .headlineFixed
        )
        let journalOFDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(entries: trackedEntries)
        let recordOFDelta = WinRateBreakdown.cryptoOrderFlowEdgeDelta(records: reconciled, filter: .headlineFixed)
        self.cryptoOrderFlowEdgeDelta = journalOFDelta.totalSamples >= recordOFDelta.totalSamples
            ? journalOFDelta
            : recordOFDelta
        self.traderPsychologyReport = PsychologyReportBuilder.buildBehavioralAudit(
            outcomes: reconciled,
            journalEntries: trackedEntries,
            activeProfile: activeProfile,
            entryTimeframe: settings.payload.entryTimeframe
        )
        recomputeJournalSummary()
        reloadTakenTrades()
    }

    /// Shared Empirical-Bayes strategy weight calculator (`Beta(10, 10)` prior, `n >= 15`, clamped to `[0.75, 1.30]`)
    /// used identically across live scans, cached strategy-profile re-evaluation, and News-to-Trade evaluation.
    public func computeAdaptiveStrategyWeights() -> [String: Double] {
        var weights: [String: Double] = [:]
        for stat in calibrationSummary.strategyRankings where stat.totalResolved >= 15 {
            let shrunkWinRate = (Double(stat.wins) + 10.0) / (Double(stat.totalResolved) + 20.0)
            weights[stat.strategyId] = max(0.75, min(1.30, 0.5 + shrunkWinRate))
        }
        return weights
    }

    /// Instant off-main-actor re-evaluation triggered whenever any strategy toggle or Order Flow changes in Settings.
    /// Re-scores cached candles immediately (fetching fresh Crypto REST order flow if Order Flow was just turned ON)
    /// so Signals, Chart HUD, Calibration, and Psychology Reports reflect the new profile right away.
    public func reevaluateCachedSignalsForActiveStrategyProfile() {
        liveOrderFlowService.setEnabled(settings.payload.isOrderFlowEnabled)
        recomputeCalibration()

        reevaluationTask?.cancel()
        reevaluationTask = Task { [weak self] in
            // Tiny debounce so rapid multi-toggle taps coalesce cleanly
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, !Task.isCancelled else { return }

            let activeAssets = self.settings.activeWatchlistAssets
            let entryTF = self.settings.payload.entryTimeframe
            let orderFlowOn = self.settings.payload.isOrderFlowEnabled
            let positioningOn = self.settings.payload.positioningFeedsEnabled

            let weights = self.computeAdaptiveStrategyWeights()
            let engineConfig = self.settings.buildEngineConfig(reliabilityWeights: weights)
            let htfTF = engineConfig.htfTimeframe
            let calEvents = self.calendarEvents
            let newsItems = self.breakingNews
            let fgSnap = self.fearGreed
            let dismissedSnapshot = self.dismissedSignalFingerprints
            let clockSkew = await self.http.estimatedClockSkewSeconds()
            let nowEpoch = Date().timeIntervalSince1970 + clockSkew

            // Build candidate symbol -> cached candle map strictly matching `entryTF`
            var entryBySym = self.cachedClosedCandlesBySymbol
            let htfBySym = self.cachedHTFCandlesBySymbol
            var providerBySym = self.cachedProviderBySymbol
            for sig in self.signals where sig.timeframe == entryTF {
                if entryBySym[sig.symbol] == nil && !sig.recentCandles.isEmpty {
                    entryBySym[sig.symbol] = sig.recentCandles
                }
                if providerBySym[sig.symbol] == nil {
                    providerBySym[sig.symbol] = sig.dataProvider
                }
            }

            // If Order Flow was just enabled, fetch fresh Crypto REST snapshots for cached crypto pairs
            var ofBySym = self.cachedOrderFlowBySymbol
            if orderFlowOn {
                for asset in activeAssets where asset.marketClass == .crypto && entryBySym[asset.symbol] != nil {
                    if Task.isCancelled { return }
                    let existingAge = ofBySym[asset.symbol].map { nowEpoch - $0.timestampEpochSeconds } ?? 999
                    if existingAge > 15.0 {
                        if let fresh = await self.orderFlowAdapter.fetchSnapshot(
                            symbol: asset.symbol,
                            assetClass: .crypto,
                            referenceSpotPrice: entryBySym[asset.symbol]?.last?.close
                        ) {
                            ofBySym[asset.symbol] = fresh
                        }
                    }
                }
                self.cachedOrderFlowBySymbol = ofBySym
            }

            let entrySnap = entryBySym
            let htfSnap = htfBySym
            let provSnap = providerBySym
            let ofSnap = ofBySym
            let okxBySym = self.cachedOKXBySymbol
            let cotBySym = self.cachedCOTBySymbol

            let evalTask = Task.detached(priority: .userInitiated) { () -> (signals: [TradeSignal], evaluatedSymbols: Set<String>, regimes: [String: MarketRegime]) in
                var out: [TradeSignal] = []
                var evalSyms: Set<String> = []
                var regimes: [String: MarketRegime] = [:]
                for asset in activeAssets {
                    if Task.isCancelled { break }
                    guard let entryBars = entrySnap[asset.symbol], entryBars.count >= CandleHygieneEngine.minimumRequiredBars else {
                        continue
                    }
                    evalSyms.insert(asset.symbol)
                    let htfBars = (htfSnap[asset.symbol] ?? []).filter {
                        $0.isClosed && $0.closeTimeEpochSeconds <= nowEpoch
                    }
                    let provider = provSnap[asset.symbol] ?? "Cached Feed"
                    let cryptoOF = (orderFlowOn && asset.marketClass == .crypto) ? ofSnap[asset.symbol] : nil
                    let fg = (asset.marketClass == .crypto) ? fgSnap : nil
                    let sessionStatus = SessionCalendar.sessionStatus(asset: asset, at: nowEpoch)

                    var positioning: PositioningAssessment? = nil
                    if positioningOn {
                        if asset.marketClass == .crypto, let okx = okxBySym[asset.symbol], engineConfig.enabledStrategies.contains(.positioningOkx) {
                            positioning = PositioningAnalyzer.analyzeOKX(snapshot: okx, candles: entryBars, timeframe: entryTF, isLiveEvaluation: true)
                        }
                        let isOKXNeutral = positioning.map { $0.proDirection == .neutral && $0.retailCrowdDirection == .neutral } ?? true
                        if isOKXNeutral, let cot = cotBySym[asset.symbol], !cot.isEmpty, engineConfig.enabledStrategies.contains(.positioningCot) {
                            positioning = PositioningAnalyzer.analyzeCFTCCOT(records: cot, asOfEpochSeconds: nowEpoch) ?? positioning
                        }
                    }

                    if let sig = SignalEngine.evaluateSanitized(
                        asset: asset,
                        entryCandles: entryBars,
                        htfCandles: htfBars,
                        timeframe: entryTF,
                        htfTimeframe: htfTF,
                        positioning: positioning,
                        calendarEvents: calEvents,
                        breakingNews: newsItems,
                        fearGreed: fg,
                        config: engineConfig,
                        dataProvider: provider,
                        isMarketClosed: !sessionStatus.isOpen,
                        marketClosedReason: sessionStatus.closedReason,
                        nowEpochSeconds: nowEpoch,
                        orderFlowSnapshot: cryptoOF,
                        isLiveEvaluation: true
                    ) {
                        regimes[asset.symbol] = sig.regime
                        if !dismissedSnapshot.contains(sig.fingerprint) {
                            out.append(sig)
                        }
                    }
                }
                return (out, evalSyms, regimes)
            }
            let evalResult = await withTaskCancellationHandler {
                await evalTask.value
            } onCancel: {
                evalTask.cancel()
            }
            let reevaluated = evalResult.signals
            let evaluatedSymbols = evalResult.evaluatedSymbols

            guard !Task.isCancelled else { return }
            if !evaluatedSymbols.isEmpty {
                let existingGeneratedAtByFP: [String: TimeInterval] = Dictionary(
                    self.signals.compactMap { existing -> (String, TimeInterval)? in
                        guard existing.generatedAtEpochSeconds.isFinite, existing.generatedAtEpochSeconds > 0 else { return nil }
                        return (existing.fingerprint, existing.generatedAtEpochSeconds)
                    },
                    uniquingKeysWith: { first, _ in first }
                )
                var bySymbol: [String: TradeSignal] = [:]
                var persistedSignals: [TradeSignal] = []
                for sig in reevaluated {
                    var calibratedSig: TradeSignal
                    if self.confidenceCalibrator.isActive,
                       let p = self.confidenceCalibrator.calibratedProbability(forRawScore: sig.confidencePercent) {
                        calibratedSig = sig.withCalibratedProbability(p, sampleCount: self.confidenceCalibrator.sampleCount)
                    } else {
                        calibratedSig = sig
                    }
                    if let originalGenAt = existingGeneratedAtByFP[calibratedSig.fingerprint] {
                        calibratedSig = calibratedSig.withGeneratedAt(originalGenAt)
                    }
                    let persistedSig = self.store.upsertSignal(calibratedSig)
                    bySymbol[persistedSig.symbol] = persistedSig
                    persistedSignals.append(persistedSig)
                }
                // Replace matching-timeframe signals for ALL evaluated symbols (removing stale signals that now evaluate to nil)
                var merged = self.signals.filter { !($0.timeframe == entryTF && evaluatedSymbols.contains($0.symbol)) }
                merged.insert(contentsOf: bySymbol.values, at: 0)
                self.signals = merged.sorted { $0.generatedAtEpochSeconds > $1.generatedAtEpochSeconds }

                let liveSnapshot = self.currentLivePriceSnapshot()
                _ = self.journalCoordinator.captureFromScan(
                    signals: persistedSignals,
                    traps: [],
                    candlesBySymbol: entrySnap,
                    livePrices: liveSnapshot.prices,
                    timeframe: entryTF,
                    activeProfileKey: self.settings.activeStrategyProfile.profileKey,
                    regimeBySymbol: evalResult.regimes,
                    providerBySymbol: provSnap,
                    enableTP2Target: self.settings.payload.enableTP2Target,
                    now: nowEpoch
                )
                self.recomputeCalibration()
                self.recomputeCorrelations()
                self.diagnosticLog.log(
                    .info,
                    category: .engine,
                    message: "Re-evaluated \(evaluatedSymbols.count) cached pair(s) (\(bySymbol.count) active) for strategy profile \(self.settings.activeStrategyProfile.profileKey)."
                )
            }
        }
    }

    // MARK: - Notification Bell Inbox

    public func reloadNotifications() {
        self.notifications = store.fetchNotifications()
        self.unreadNotificationCount = store.unreadNotificationCount()
        NotificationCenterRouter.shared.syncAppBadgeCount(unreadNotificationCount)
    }

    @discardableResult
    public func recordNotification(_ item: NotificationItemSnapshot) -> Bool {
        let inserted = store.saveNotification(item)
        if inserted {
            reloadNotifications()
        }
        return inserted
    }

    public func markNotificationRead(id: String, read: Bool = true) {
        store.markNotificationRead(id: id, read: read)
        reloadNotifications()
    }

    public func markAllNotificationsRead() {
        store.markAllNotificationsRead()
        reloadNotifications()
    }

    public func deleteNotification(id: String) {
        store.deleteNotification(id: id)
        reloadNotifications()
    }

    public func clearAllNotifications() {
        store.clearAllNotifications()
        reloadNotifications()
    }

    public func handleNotificationTap(_ item: NotificationItemSnapshot) {
        markNotificationRead(id: item.id)
        isNotificationInboxPresented = false
        if let fp = item.signalFingerprint, !fp.isEmpty {
            let category: SignalCategory? = (item.type == .trapAlert) ? .trapAlert : .strongSignal
            pendingDeepLink = .signal(
                fingerprint: fp,
                category: category,
                market: item.marketClass,
                symbol: item.symbol
            )
        } else {
            pendingDeepLink = .news(eventID: item.eventID)
        }
    }

    public func refreshNotificationStatus() async {
        let status = await PreNewsNotificationScheduler.shared.authorizationStatus()
        switch status {
        case .authorized: notificationStatusDescription = "Authorized"
        case .provisional: notificationStatusDescription = "Provisional"
        case .denied: notificationStatusDescription = "Denied (Enable in iOS Settings)"
        case .notDetermined: notificationStatusDescription = "Not Requested"
        case .ephemeral: notificationStatusDescription = "Ephemeral"
        @unknown default: notificationStatusDescription = "Unknown"
        }
    }

    public func requestNotifications() async {
        _ = await PreNewsNotificationScheduler.shared.requestAuthorizationIfNeeded()
        await refreshNotificationStatus()
    }

    public func reschedulePreNewsCountdownsNow() async {
        guard settings.payload.economicCalendarEnabled else {
            self.scheduledPreNewsCount = await PreNewsNotificationScheduler.shared.reschedulePreNewsCountdowns(
                events: [],
                settings: settings.payload,
                nowEpochSeconds: Date().timeIntervalSince1970
            )
            return
        }
        self.scheduledPreNewsCount = await PreNewsNotificationScheduler.shared.reschedulePreNewsCountdowns(
            events: calendarEvents,
            settings: settings.payload,
            nowEpochSeconds: Date().timeIntervalSince1970
        )
    }

    /// Nearest upcoming exact-clock high-impact event within 60 minutes across ALL active watchlist assets.
    public var imminentPreNewsEvent: PreNewsShieldStatus? {
        let now = Date().timeIntervalSince1970
        let allActive = settings.activeWatchlistAssets
        var earliest: PreNewsShieldStatus? = nil
        for asset in allActive {
            if let shield = MacroSurpriseEngine.preNewsShield(
                for: asset,
                events: calendarEvents,
                nowEpochSeconds: now,
                blackoutMinutesBefore: 15,
                bannerHorizonMinutes: 60,
                minimumImportance: .high
            ) {
                if let current = earliest {
                    if shield.event.scheduledEpochSeconds < current.event.scheduledEpochSeconds {
                        earliest = shield
                    }
                } else {
                    earliest = shield
                }
            }
        }
        return earliest
    }

    // MARK: - Live Multi-Market Scan

    private struct AssetScanResult: Sendable {
        let asset: AssetDescriptor
        let entryResult: OHLCVFetchResult
        let sanitizedEntry: SanitizedCandleSeries
        let htfCandles: [Candle]
        let output: EngineAnalysisOutput
        let okxSnap: OKXDerivativesSnapshot?
        let cotRecords: [CFTCCOTRecord]
        let orderFlowSnap: OrderFlowSnapshot?
        let serverNow: TimeInterval
    }

    private enum AssetScanOutcome: Sendable {
        case success(AssetScanResult)
        case offline(AssetDescriptor, String)
        case cancelled
        case failure(AssetDescriptor, String, Double)
    }

    /// Refreshes Economic Calendar & Breaking News Radar asynchronously on a 15-minute TTL so OHLCV
    /// market scanning never blocks on macro/news HTTP requests.
    private func refreshMacroAndNewsIfStale(isBackground: Bool, force: Bool = false) {
        let now = Date()
        if !force,
           let last = lastMacroNewsRefreshAt,
           now.timeIntervalSince(last) < Self.macroNewsRefreshTTLSeconds,
           (!settings.payload.economicCalendarEnabled || !calendarEvents.isEmpty) {
            return
        }
        if macroNewsRefreshTask != nil && !force {
            return
        }
        lastMacroNewsRefreshAt = now
        macroNewsRefreshTask?.cancel()
        macroNewsRefreshGeneration &+= 1
        let refreshToken = macroNewsRefreshGeneration
        macroNewsRefreshTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.macroNewsRefreshGeneration == refreshToken {
                    self.macroNewsRefreshTask = nil
                }
            }
            let finnhubKey = await KeychainStore.shared.read(.finnhubAPIKey)

            if self.settings.payload.economicCalendarEnabled {
                let calStart = Date()
                let calResult = await self.calendarService.fetchCalendarEvents(minimumImportance: .medium)
                let calMs = Date().timeIntervalSince(calStart) * 1000.0
                guard !Task.isCancelled else { return }
                self.calendarEvents = calResult.events
                self.calendarSourceLabel = calResult.sourceLabel
                self.recordFeedHealth(
                    key: "calendar",
                    displayName: "Economic Calendar (\(calResult.sourceLabel))",
                    success: !calResult.events.isEmpty,
                    latencyMs: calMs,
                    detail: "\(calResult.events.count) events",
                    errorText: calResult.events.isEmpty ? "No events returned" : nil
                )
                let nowEpoch = Date().timeIntervalSince1970
                let clusters = MacroSurpriseEngine.buildClusters(events: calResult.events, nowEpochSeconds: nowEpoch)
                self.calendarClusters = clusters
                self.scheduledPreNewsCount = await PreNewsNotificationScheduler.shared.reschedulePreNewsCountdowns(
                    events: calResult.events,
                    settings: self.settings.payload,
                    nowEpochSeconds: nowEpoch
                )

                for cluster in clusters where abs(nowEpoch - cluster.clusterEpochSeconds) <= 3600 {
                    let id = "confluence.macro.\(cluster.currency).\(Int(cluster.clusterEpochSeconds))"
                    let item = NotificationItemSnapshot(
                        id: id,
                        createdAt: Date(timeIntervalSince1970: cluster.clusterEpochSeconds),
                        type: .newsReleaseImpact,
                        title: "Macro Release · \(cluster.currency)",
                        subtitle: cluster.headlineStrip,
                        symbol: cluster.currency,
                        eventID: cluster.results.first?.event.id ?? id,
                        isRead: false
                    )
                    if self.recordNotification(item), isBackground {
                        await PreNewsNotificationScheduler.shared.postMacroReleaseNotification(cluster, settings: self.settings.payload)
                    }
                }

                if let shield = self.imminentPreNewsEvent, shield.minutesUntilRelease <= 15 {
                    let id = "confluence.prenews.imminent.\(shield.event.id)"
                    let item = NotificationItemSnapshot(
                        id: id,
                        createdAt: Date(),
                        type: .preNewsCountdown,
                        title: "Pre-News Volatility Shield · \(shield.event.currency)",
                        subtitle: "\(shield.event.name) in \(max(1, shield.minutesUntilRelease))m",
                        symbol: shield.event.currency,
                        eventID: shield.event.id,
                        isRead: false
                    )
                    self.recordNotification(item)
                }
            }

            if self.settings.payload.breakingNewsRadarEnabled {
                let newsStart = Date()
                let newsRes = await self.newsService.fetchNewsAndSentiment(finnhubAPIKey: finnhubKey)
                let newsMs = Date().timeIntervalSince(newsStart) * 1000.0
                guard !Task.isCancelled else { return }
                self.breakingNews = newsRes.items
                self.fearGreed = newsRes.fearGreed
                self.recordFeedHealth(
                    key: "news",
                    displayName: "Breaking News & Sentiment",
                    success: !newsRes.items.isEmpty,
                    latencyMs: newsMs,
                    detail: "\(newsRes.items.count) headlines",
                    errorText: newsRes.items.isEmpty ? "No headlines returned" : nil
                )
            }
        }
    }

    private nonisolated static func scanSingleAsset(
        asset: AssetDescriptor,
        entryTF: Timeframe,
        htfTF: Timeframe,
        cryptoPrimary: CryptoExchangePreference,
        tradFiPref: TradFiProviderPreference,
        positioningOn: Bool,
        engineConfig: EngineConfig,
        calendarEvents: [EconomicEvent],
        breakingNews: [BreakingNewsItem],
        fearGreed: FearGreedSnapshot?,
        http: URLSessionHTTPClient,
        cryptoRouter: CryptoOHLCVRouter,
        tradFiRouter: TradFiOHLCVRouter,
        okxPositioning: OKXPositioningAdapter,
        cftcCOT: CFTCCOTAdapter,
        orderFlowAdapter: CryptoOrderFlowAdapter,
        logHook: @escaping ProviderLogHook
    ) async -> AssetScanOutcome {
        let start = Date()
        do {
            try Task.checkCancellation()
            let entryRes: OHLCVFetchResult
            let htfCandlesRaw: [Candle]

            if asset.marketClass == .crypto {
                if htfTF.seconds > entryTF.seconds {
                    async let eTask = cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        primary: cryptoPrimary,
                        onLog: logHook
                    )
                    async let hTask = cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: htfTF,
                        primary: cryptoPrimary,
                        onLog: logHook
                    )
                    let (e, h) = try await (eTask, hTask)
                    entryRes = e
                    htfCandlesRaw = h.candles
                } else {
                    entryRes = try await cryptoRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        primary: cryptoPrimary,
                        onLog: logHook
                    )
                    htfCandlesRaw = []
                }
            } else {
                if htfTF.seconds > entryTF.seconds {
                    async let eTask = tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        preference: tradFiPref,
                        onLog: logHook
                    )
                    async let hTask = tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: htfTF,
                        preference: tradFiPref,
                        onLog: logHook
                    )
                    let (e, h) = try await (eTask, hTask)
                    entryRes = e
                    htfCandlesRaw = h.candles
                } else {
                    entryRes = try await tradFiRouter.fetchCandles(
                        asset: asset,
                        timeframe: entryTF,
                        preference: tradFiPref,
                        onLog: logHook
                    )
                    htfCandlesRaw = []
                }
            }

            try Task.checkCancellation()

            var okxSnap: OKXDerivativesSnapshot? = nil
            var cotRecords: [CFTCCOTRecord] = []
            if positioningOn {
                if let swapId = asset.okxSwapInstId {
                    let oiPeriod = (entryTF == .d1) ? "1Dutc" : (entryTF == .h4 ? "4H" : "1H")
                    okxSnap = try? await okxPositioning.fetchSnapshot(instId: swapId, period: oiPeriod)
                } else if let code = asset.cftcContractCode {
                    cotRecords = (try? await cftcCOT.records(for: code)) ?? []
                }
            }

            var cryptoOrderFlowSnap: OrderFlowSnapshot? = nil
            if engineConfig.isOrderFlowEnabled && asset.marketClass == .crypto {
                cryptoOrderFlowSnap = await orderFlowAdapter.fetchSnapshot(
                    symbol: asset.symbol,
                    assetClass: asset.marketClass,
                    referenceSpotPrice: entryRes.candles.last?.close
                )
            }

            try Task.checkCancellation()
            let clockSkew = await http.estimatedClockSkewSeconds()
            let serverNow = Date().timeIntervalSince1970 + clockSkew

            let sanitized = CandleHygieneEngine.sanitize(
                rawCandles: entryRes.candles,
                symbol: asset.symbol,
                marketClass: asset.marketClass,
                timeframe: entryTF,
                providerName: entryRes.providerName,
                serverNowEpochSeconds: serverNow,
                clockSkewSeconds: clockSkew,
                asset: asset
            )
            let analyzed = SignalEngine.analyze(
                asset: asset,
                rawEntryCandles: entryRes.candles,
                rawHTFCandles: htfCandlesRaw,
                timeframe: entryTF,
                htfTimeframe: htfTF,
                okxDerivatives: okxSnap,
                cftcCOTRecords: cotRecords,
                calendarEvents: calendarEvents,
                breakingNews: breakingNews,
                fearGreed: asset.marketClass == .crypto ? fearGreed : nil,
                config: engineConfig,
                dataProvider: entryRes.providerName,
                serverNowEpochSeconds: serverNow,
                clockSkewSeconds: clockSkew,
                orderFlowSnapshot: cryptoOrderFlowSnap,
                isLiveEvaluation: true
            )

            return .success(AssetScanResult(
                asset: asset,
                entryResult: entryRes,
                sanitizedEntry: sanitized,
                htfCandles: htfCandlesRaw,
                output: analyzed,
                okxSnap: okxSnap,
                cotRecords: cotRecords,
                orderFlowSnap: cryptoOrderFlowSnap,
                serverNow: serverNow
            ))
        } catch is CancellationError {
            return .cancelled
        } catch let urlErr as URLError where urlErr.code == .cancelled {
            return .cancelled
        } catch {
            if Task.isCancelled { return .cancelled }
            if NetworkReachabilityMonitor.isOfflineError(error) {
                return .offline(asset, error.localizedDescription)
            }
            let elapsedMs = Date().timeIntervalSince(start) * 1000.0
            return .failure(asset, error.localizedDescription, elapsedMs)
        }
    }

    public func scanAllMarkets(isBackground: Bool = false) async {
        guard !isScanning else { return }
        // Zero-strategy guard: abort before any network call.
        guard !settings.payload.enabledStrategies.isEmpty else {
            lastScanError = Self.noStrategiesEnabledMessage
            if !isBackground { scanBlockedMessage = Self.noStrategiesEnabledMessage }
            diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Scan skipped: 0 strategies enabled.")
            return
        }
        // Instant offline preflight (< 0.1s exit, single WARN log, zero error spam)
        guard reachability.isOnline else {
            lastScanError = "Device is offline."
            diagnosticLog.log(.warn, category: isBackground ? .background : .engine, message: "Scan skipped: device is offline.")
            return
        }

        scanGeneration &+= 1
        let generation = scanGeneration
        isScanning = true
        lastScanError = nil
        newlyArrivedSignalIds = []
        scanProgressByMarket = [:]

        let scanStart = Date()
        let assets = settings.activeWatchlistAssets
        diagnosticLog.log(
            .info,
            category: isBackground ? .background : .engine,
            message: "Started \(isBackground ? "background" : "foreground") scan (\(assets.count) assets)."
        )

        defer {
            if generation == scanGeneration {
                isScanning = false
            }
        }

        let activeAIProvider = settings.payload.aiProvider
        let aiAPIKey = await KeychainStore.shared.read(activeAIProvider.keychainKey)

        let logHook: ProviderLogHook = { [weak self] sev, cat, msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let severity = DiagnosticSeverity(rawValue: sev) ?? .info
                let category = DiagnosticCategory(rawValue: cat) ?? .feed
                self.diagnosticLog.log(severity, category: category, message: msg)
            }
        }

        // 1. Refresh Economic Calendar & Breaking News (await up to 2.5s on initial empty scan so Pre-News Shield works on Scan #1)
        refreshMacroAndNewsIfStale(isBackground: isBackground)
        if settings.payload.economicCalendarEnabled && calendarEvents.isEmpty, let macroTask = macroNewsRefreshTask {
            let state = OSAllocatedUnfairLock<(
                continuation: CheckedContinuation<Void, Never>?,
                finished: Bool,
                waitTask: Task<Void, Never>?,
                timeoutTask: Task<Void, Never>?
            )>(initialState: (nil, false, nil, nil))

            let finishOnce: @Sendable () -> Void = {
                let (continuation, waitTask, timeoutTask) = state.withLock { box -> (
                    CheckedContinuation<Void, Never>?,
                    Task<Void, Never>?,
                    Task<Void, Never>?
                ) in
                    guard !box.finished else { return (nil, nil, nil) }
                    box.finished = true
                    let cont = box.continuation
                    box.continuation = nil
                    let wt = box.waitTask
                    box.waitTask = nil
                    let tt = box.timeoutTask
                    box.timeoutTask = nil
                    return (cont, wt, tt)
                }
                waitTask?.cancel()
                timeoutTask?.cancel()
                continuation?.resume()
            }

            await withTaskCancellationHandler {
                await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                    let shouldResumeImmediately = state.withLock { box -> Bool in
                        if box.finished || Task.isCancelled {
                            box.finished = true
                            return true
                        }
                        box.continuation = continuation
                        return false
                    }
                    if shouldResumeImmediately {
                        continuation.resume()
                        return
                    }

                    let waitTask = Task {
                        await macroTask.value
                        finishOnce()
                    }
                    let timeoutTask = Task {
                        try? await Task.sleep(for: .seconds(2.5))
                        finishOnce()
                    }

                    let cancelNow = state.withLock { box -> Bool in
                        if box.finished {
                            return true
                        }
                        box.waitTask = waitTask
                        box.timeoutTask = timeoutTask
                        return false
                    }
                    if cancelNow {
                        waitTask.cancel()
                        timeoutTask.cancel()
                    }
                }
            } onCancel: {
                finishOnce()
            }
        }
        guard !Task.isCancelled, generation == scanGeneration else { return }

        // 2. Build out-of-sample reliability weights with Beta-Binomial Empirical Bayes shrinkage (alpha0=10, beta0=10, n>=15)
        let weights = computeAdaptiveStrategyWeights()
        let engineConfig = settings.buildEngineConfig(reliabilityWeights: weights)
        let dedupHistory = store.recentDeduplicationHistory()
        let entryTF = settings.payload.entryTimeframe
        let htfTF = engineConfig.htfTimeframe
        let cryptoPrimary = settings.payload.cryptoPrimaryExchange
        let tradFiPref = settings.payload.tradFiProviderPreference
        let positioningOn = settings.payload.positioningFeedsEnabled
        let calendarSnapshot = calendarEvents
        let newsSnapshot = breakingNews
        let fgSnapshot = fearGreed

        let enabledAssets = MarketClass.allCases
            .filter { settings.payload.enabledMarkets.contains($0) }
            .flatMap { market in assets.filter { $0.marketClass == market } }

        var totalByMarket: [MarketClass: Int] = [:]
        var doneByMarket: [MarketClass: Int] = [:]
        for asset in enabledAssets {
            totalByMarket[asset.marketClass, default: 0] += 1
        }
        for (market, count) in totalByMarket {
            scanProgressByMarket[market] = "Scanning 0/\(count)..."
        }

        // 3. Parallel bounded TaskGroup (maxConcurrency = 3) with in-flight offline circuit breaker
        var scannedSignals: [TradeSignal] = []
        var scannedTraps: [BehavioralTrap] = []
        var sanitizedClosedBySymbol: [String: [Candle]] = [:]
        var regimeBySymbol: [String: MarketRegime] = [:]
        var providerBySymbol: [String: String] = [:]
        var errors: [String] = []
        let offlineTrip = OSAllocatedUnfairLock<Bool>(initialState: false)
        var abortedOffline = false

        let httpClient = self.http
        let cRouter = self.cryptoRouter
        let tRouter = self.tradFiRouter
        let okxAdapter = self.okxPositioning
        let cotAdapter = self.cftcCOT
        let ofAdapter = self.orderFlowAdapter

        // Existing linked TRAP_ALERT TP1 hits so TrapEvaluationHelper can credit post-activation TP1 hits
        let tp1HitTrapKeys = Set(
            journalCoordinator.allEntries
                .filter { $0.section == .trapAlerts && ($0.status == .winTP1 || $0.status == .winTP2 || $0.status == .winTrackingTP2) }
                .compactMap(\.trapKey)
        )

        var pendingNewArrivals: [(signal: TradeSignal, needsAI: Bool)] = []

        var nextIndex = 0
        await withTaskGroup(of: AssetScanOutcome.self) { group in
            @MainActor func enqueueNext() {
                guard nextIndex < enabledAssets.count else { return }
                let alreadyOffline = offlineTrip.withLock { $0 }
                guard !alreadyOffline, !Task.isCancelled, generation == scanGeneration else { return }
                let asset = enabledAssets[nextIndex]
                nextIndex += 1
                group.addTask(priority: .userInitiated) {
                    await Self.scanSingleAsset(
                        asset: asset,
                        entryTF: entryTF,
                        htfTF: htfTF,
                        cryptoPrimary: cryptoPrimary,
                        tradFiPref: tradFiPref,
                        positioningOn: positioningOn,
                        engineConfig: engineConfig,
                        calendarEvents: calendarSnapshot,
                        breakingNews: newsSnapshot,
                        fearGreed: fgSnapshot,
                        http: httpClient,
                        cryptoRouter: cRouter,
                        tradFiRouter: tRouter,
                        okxPositioning: okxAdapter,
                        cftcCOT: cotAdapter,
                        orderFlowAdapter: ofAdapter,
                        logHook: logHook
                    )
                }
            }

            let initialCount = min(Self.maxScanAssetConcurrency, enabledAssets.count)
            for _ in 0..<initialCount {
                enqueueNext()
            }

            while let outcome = await group.next() {
                if Task.isCancelled || generation != scanGeneration {
                    group.cancelAll()
                    break
                }

                switch outcome {
                case .cancelled:
                    break

                case .offline(let asset, let reason):
                    let wasTripped = offlineTrip.withLock { state in
                        let prev = state
                        state = true
                        return prev
                    }
                    if !wasTripped {
                        abortedOffline = true
                        self.lastScanError = "Device went offline during scan."
                        self.diagnosticLog.log(
                            .warn,
                            category: isBackground ? .background : .feed,
                            message: "Scan aborted: network connection lost while fetching \(asset.symbol) (\(reason))."
                        )
                        self.recordFeedHealth(
                            key: "ohlcv_\(asset.marketClass.rawValue)",
                            displayName: "\(asset.marketClass.displayName) OHLCV",
                            success: false,
                            latencyMs: 0,
                            detail: "Offline",
                            errorText: reason
                        )
                        group.cancelAll()
                    }

                case .failure(let asset, let errText, let elapsedMs):
                    let msg = "\(asset.symbol): \(errText)"
                    errors.append(msg)
                    diagnosticLog.log(.error, category: .feed, message: msg)
                    recordFeedHealth(
                        key: "ohlcv_\(asset.marketClass.rawValue)",
                        displayName: "\(asset.marketClass.displayName) OHLCV",
                        success: false,
                        latencyMs: elapsedMs,
                        detail: "\(asset.symbol) failed",
                        errorText: errText
                    )
                    doneByMarket[asset.marketClass, default: 0] += 1
                    let d = doneByMarket[asset.marketClass, default: 0]
                    let t = totalByMarket[asset.marketClass, default: 1]
                    scanProgressByMarket[asset.marketClass] = "\(d)/\(t) done"
                    enqueueNext()

                case .success(let res):
                    let asset = res.asset
                    if let snap = res.orderFlowSnap {
                        cachedOrderFlowBySymbol[asset.symbol] = snap
                    }
                    if let okx = res.okxSnap {
                        cachedOKXBySymbol[asset.symbol] = okx
                    }
                    if !res.cotRecords.isEmpty {
                        cachedCOTBySymbol[asset.symbol] = res.cotRecords
                    }
                    sanitizedClosedBySymbol[asset.symbol] = Array(res.sanitizedEntry.candles.suffix(Self.maxCachedBarsPerSymbol))
                    let sanitizedHTF = CandleHygieneEngine.sanitize(
                        rawCandles: res.htfCandles,
                        symbol: asset.symbol,
                        marketClass: asset.marketClass,
                        timeframe: htfTF,
                        providerName: res.entryResult.providerName,
                        serverNowEpochSeconds: res.serverNow,
                        clockSkewSeconds: 0,
                        enforceMinimumBars: false,
                        asset: asset
                    )
                    cachedHTFCandlesBySymbol[asset.symbol] = sanitizedHTF.report.isUsable
                        ? Array(sanitizedHTF.candles.suffix(Self.maxCachedBarsPerSymbol))
                        : []
                    cachedProviderBySymbol[asset.symbol] = res.entryResult.providerName
                    providerBySymbol[asset.symbol] = res.entryResult.providerName
                    regimeBySymbol[asset.symbol] = res.output.regimeAssessment.regime

                    recordFeedHealth(
                        key: "ohlcv_\(res.entryResult.providerName)",
                        displayName: "OHLCV · \(res.entryResult.providerName)",
                        success: true,
                        didFallback: res.entryResult.didFallback,
                        latencyMs: res.entryResult.latencyMs,
                        detail: "\(asset.symbol) \(entryTF.displayLabel) · \(res.sanitizedEntry.candles.count) closed bars",
                        droppedFormingBars: res.sanitizedEntry.report.droppedOpenBars,
                        closedBarCount: res.sanitizedEntry.candles.count,
                        lastBarEpochSeconds: res.sanitizedEntry.candles.last?.closeTimeEpochSeconds
                    )

                    if res.sanitizedEntry.report.droppedOpenBars > 0 {
                        diagnosticLog.log(
                            .info,
                            category: .engine,
                            message: "\(asset.symbol) \(entryTF.displayLabel) (\(res.entryResult.providerName)): dropped \(res.sanitizedEntry.report.droppedOpenBars) forming bar(s)."
                        )
                    }

                    // Record 4-stage Behavioral Traps + evaluate post-trap respect strictly forward
                    let atrApprox = res.sanitizedEntry.candles.suffix(14).map { $0.high - $0.low }.reduce(0, +) / Double(max(1, min(14, res.sanitizedEntry.candles.count)))
                    let posContext = res.okxSnap.map { "OKX Funding \(String(format: "%.4f%%", $0.currentFundingRate * 100))" }
                        ?? (!res.cotRecords.isEmpty ? "CFTC COT Active" : "Price-Action Only")
                    for trap in res.output.activeTraps {
                        let trapKey = "\(trap.symbol)|\(entryTF.rawValue)|\(trap.direction.rawValue)|\(Int(trap.triggerEpochSeconds))"
                        let respect = TrapEvaluationHelper.evaluateTrapRespect(
                            trap: trap,
                            subsequentClosedCandles: res.sanitizedEntry.candles,
                            atrReference: atrApprox,
                            linkedTP1Hit: tp1HitTrapKeys.contains(trapKey)
                        )
                        store.upsertTrapLog(
                            trap: trap,
                            timeframe: entryTF,
                            positioningContext: posContext,
                            candles: res.sanitizedEntry.candles,
                            postTrapOutcome: respect
                        )
                    }
                    scannedTraps.append(contentsOf: res.output.activeTraps)

                    if var signal = res.output.signal, !dismissedSignalFingerprints.contains(signal.fingerprint) {
                        // Display-only Platt probability (never alters raw confidencePercent or gating!)
                        if confidenceCalibrator.isActive,
                           let calProb = confidenceCalibrator.calibratedProbability(forRawScore: signal.confidencePercent) {
                            signal = signal.withCalibratedProbability(calProb, sampleCount: confidenceCalibrator.sampleCount)
                        }

                        let isNew = !ConfluenceScorer.shouldSuppressDuplicate(
                            fingerprint: signal.fingerprint,
                            symbol: signal.symbol,
                            direction: signal.direction,
                            nowEpochSeconds: res.serverNow,
                            recentHistory: dedupHistory,
                            cooldownSeconds: engineConfig.signalCooldownSeconds
                        )

                        if let existingGenAt = self.signals.first(where: { $0.fingerprint == signal.fingerprint })?.generatedAtEpochSeconds,
                           existingGenAt.isFinite, existingGenAt > 0 {
                            signal = signal.withGeneratedAt(existingGenAt)
                        }

                        let wantsAI = isNew
                            && settings.payload.geminiEnabled
                            && (aiAPIKey.map { !$0.isEmpty } ?? false)
                            && (signal.category == .strongSignal || signal.category == .trapAlert)

                        if isNew && (signal.category == .strongSignal || signal.category == .trapAlert) {
                            pendingNewArrivals.append((signal: signal, needsAI: wantsAI))
                        } else {
                            signal = store.upsertSignal(signal)
                            scannedSignals.append(signal)
                        }
                    }

                    doneByMarket[asset.marketClass, default: 0] += 1
                    let d = doneByMarket[asset.marketClass, default: 0]
                    let t = totalByMarket[asset.marketClass, default: 1]
                    scanProgressByMarket[asset.marketClass] = "\(d)/\(t) done"
                    enqueueNext()
                }
            }
        }

        if Task.isCancelled || abortedOffline || generation != scanGeneration {
            return
        }

        // 3b. Run optional AI second-opinion concurrently outside the OHLCV fetch loop so slow LLM responses
        // never stall remaining OHLCV asset fetches.
        if !pendingNewArrivals.isEmpty {
            let aiTargets = pendingNewArrivals.filter(\.needsAI).map(\.signal)
            var judgedByFP: [String: ReflexJudgment] = [:]
            if !aiTargets.isEmpty, let key = aiAPIKey, !key.isEmpty {
                let client = aiClient(for: activeAIProvider)
                let dailyLimit = settings.payload.geminiDailyCallLimit
                let modelID = settings.payload.aiModelID
                let providerLabel = activeAIProvider.shortLabel
                let aiResults: [(fingerprint: String, symbol: String, judgment: ReflexJudgment?)] = await withTaskGroup(
                    of: (fingerprint: String, symbol: String, judgment: ReflexJudgment?).self
                ) { group in
                    for sig in aiTargets {
                        group.addTask(priority: .utility) {
                            let judgment = try? await client.judgeSignal(
                                sig,
                                apiKey: key,
                                dailyLimit: dailyLimit,
                                modelID: modelID
                            )
                            return (fingerprint: sig.fingerprint, symbol: sig.symbol, judgment: judgment)
                        }
                    }
                    var out: [(fingerprint: String, symbol: String, judgment: ReflexJudgment?)] = []
                    while let res = await group.next() {
                        out.append(res)
                    }
                    return out
                }
                guard !Task.isCancelled, generation == scanGeneration else { return }
                self.geminiDailyCallsUsed = AIDailyUsageTracker.currentCount()
                for res in aiResults {
                    if let j = res.judgment {
                        judgedByFP[res.fingerprint] = j
                    } else {
                        diagnosticLog.log(.warn, category: .ai, message: "\(providerLabel) second-opinion skipped or failed for \(res.symbol).")
                    }
                }
            }

            for item in pendingNewArrivals {
                guard !Task.isCancelled, generation == scanGeneration else { return }
                var finalSig = item.signal
                if let judgment = judgedByFP[finalSig.fingerprint] {
                    finalSig = finalSig.withAIJudgment(judgment, threshold: settings.payload.geminiConfirmationThreshold)
                }
                finalSig = store.upsertSignal(finalSig)
                scannedSignals.append(finalSig)
                newlyArrivedSignalIds.insert(finalSig.id)
                await dispatchArrivalFeedback(for: finalSig, isBackground: isBackground)
            }
        }

        // 4. Multi-timeframe passive outcome evaluation & journal reconciliation:
        // Discover any open/pending prior signals or open journal trades on timeframes other than `entryTF`,
        // reuse already-fetched `htfTF` bars where possible, and fetch missing off-timeframe closed bars
        // (bounded concurrency, capped at 24 pairs per scan) so switching timeframes never strands open trades.
        let existingOutcomesById = Dictionary(
            store.fetchOutcomeRecords().map { ($0.signalId, $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let persisted = store.fetchSignals(limit: 250)

        var sanitizedClosedByTF: [Timeframe: [String: [Candle]]] = [entryTF: sanitizedClosedBySymbol]
        if !cachedHTFCandlesBySymbol.isEmpty {
            sanitizedClosedByTF[htfTF] = cachedHTFCandlesBySymbol
        }

        var offTFSeen: Set<String> = []
        var offTFPairs: [(asset: AssetDescriptor, timeframe: Timeframe)] = []
        func enqueueOffTF(symbol: String, timeframe: Timeframe) {
            guard timeframe != entryTF else { return }
            if let existingBars = sanitizedClosedByTF[timeframe]?[symbol], !existingBars.isEmpty { return }
            let key = "\(symbol)|\(timeframe.rawValue)"
            guard offTFSeen.insert(key).inserted,
                  let asset = WatchlistDefaults.descriptor(for: symbol)
            else { return }
            offTFPairs.append((asset, timeframe))
        }
        for pair in journalCoordinator.openTrackedSymbolTimeframes(excluding: entryTF) {
            enqueueOffTF(symbol: pair.symbol, timeframe: pair.timeframe)
        }
        for prior in persisted where prior.levels != nil && prior.timeframe != entryTF {
            if let existing = existingOutcomesById[prior.fingerprint], existing.isTerminal { continue }
            enqueueOffTF(symbol: prior.symbol, timeframe: prior.timeframe)
        }

        if !offTFPairs.isEmpty {
            let cappedPairs = Array(offTFPairs.prefix(24))
            let maxCachedBars = Self.maxCachedBarsPerSymbol
            let offSkew = await httpClient.estimatedClockSkewSeconds()
            let offServerNow = Date().timeIntervalSince1970 + offSkew
            let fetchedOffTF: [(symbol: String, timeframe: Timeframe, candles: [Candle])] = await withTaskGroup(
                of: (symbol: String, timeframe: Timeframe, candles: [Candle])?.self
            ) { group in
                var idx = 0
                @MainActor func spawnNext() {
                    guard idx < cappedPairs.count, !Task.isCancelled else { return }
                    let pair = cappedPairs[idx]
                    idx += 1
                    group.addTask(priority: .utility) {
                        do {
                            let res: OHLCVFetchResult
                            if pair.asset.marketClass == .crypto {
                                res = try await cRouter.fetchCandles(
                                    asset: pair.asset,
                                    timeframe: pair.timeframe,
                                    primary: cryptoPrimary
                                )
                            } else {
                                res = try await tRouter.fetchCandles(
                                    asset: pair.asset,
                                    timeframe: pair.timeframe,
                                    preference: tradFiPref
                                )
                            }
                            let sanitized = CandleHygieneEngine.sanitize(
                                rawCandles: res.candles,
                                symbol: pair.asset.symbol,
                                marketClass: pair.asset.marketClass,
                                timeframe: pair.timeframe,
                                providerName: res.providerName,
                                serverNowEpochSeconds: offServerNow,
                                clockSkewSeconds: 0,
                                enforceMinimumBars: false,
                                asset: pair.asset
                            )
                            guard !sanitized.candles.isEmpty else { return nil }
                            return (symbol: pair.asset.symbol, timeframe: pair.timeframe, candles: Array(sanitized.candles.suffix(maxCachedBars)))
                        } catch {
                            return nil
                        }
                    }
                }

                for _ in 0..<min(Self.maxScanAssetConcurrency, cappedPairs.count) {
                    spawnNext()
                }
                var collected: [(symbol: String, timeframe: Timeframe, candles: [Candle])] = []
                while let item = await group.next() {
                    if let item {
                        collected.append(item)
                    }
                    spawnNext()
                }
                return collected
            }
            for item in fetchedOffTF {
                sanitizedClosedByTF[item.timeframe, default: [:]][item.symbol] = item.candles
            }
        }
        guard !Task.isCancelled, generation == scanGeneration else { return }

        for prior in persisted where prior.levels != nil {
            if let existing = existingOutcomesById[prior.fingerprint], existing.isTerminal {
                continue
            }
            guard let freshBars = sanitizedClosedByTF[prior.timeframe]?[prior.symbol], !freshBars.isEmpty
            else { continue }
            // Merge cached replay window so sliding-window scans past 300 bars never lose the original fill window
            let cachedBars = store.fetchReplayCandles(fingerprint: prior.fingerprint)?.candles ?? []
            let combinedBars: [Candle] = cachedBars.isEmpty
                ? freshBars
                : ConfluenceDataStore.deduplicateAndSortCandles(cachedBars + freshBars)
            // Continuity guard: skip stateless re-evaluation if earliest available post-signal bar skipped past the fill window
            // (allow up to 4 days of wall-clock gap for non-crypto markets across overnight/weekend closures)
            let fillWindowSec = Double(PassiveOutcomeEvaluator.defaultFillWindowBars(for: prior.timeframe)) * prior.timeframe.seconds
            let maxContinuityGapSec: TimeInterval = (prior.marketClass == .crypto)
                ? fillWindowSec
                : max(fillWindowSec, 4.0 * 86_400.0)
            if let firstPost = combinedBars.first(where: { $0.openTimeEpochSeconds >= prior.barCloseEpochSeconds }),
               (firstPost.openTimeEpochSeconds - prior.barCloseEpochSeconds) > maxContinuityGapSec {
                continue
            }
            let outcome = PassiveOutcomeEvaluator.evaluate(signal: prior, subsequentClosedCandles: combinedBars)
            if outcome.status != .pending {
                store.updateOutcome(outcome)
                let mergedWindow = Self.buildReplayWindow(
                    preEntryCandles: prior.recentCandles,
                    subsequentCandles: combinedBars,
                    exitEpochSeconds: outcome.resolvedAtEpochSeconds,
                    timeframe: prior.timeframe
                )
                store.saveReplayCandles(
                    fingerprint: prior.fingerprint,
                    symbol: prior.symbol,
                    timeframe: prior.timeframe,
                    providerName: prior.dataProvider,
                    candles: mergedWindow
                )
            }
        }

        for (sym, bars) in sanitizedClosedBySymbol {
            if let lastClose = bars.last?.close, lastClose.isFinite, lastClose > 0 {
                livePriceService.seedReferenceClose(lastClose, for: sym)
            }
        }
        self.cachedClosedCandlesBySymbol = sanitizedClosedBySymbol
        for (tf, bySym) in sanitizedClosedByTF {
            self.cachedClosedCandlesByTimeframe[tf, default: [:]].merge(bySym) { _, latest in latest }
        }

        // Auto-capture scanned setups/traps into the 3-section Signal Journal & reconcile open trades across all timeframes
        let postScanNow = Date().timeIntervalSince1970
        let liveSnapshot = currentLivePriceSnapshot()
        let capturedJournalCount = journalCoordinator.captureFromScan(
            signals: scannedSignals,
            traps: scannedTraps,
            candlesBySymbol: sanitizedClosedBySymbol,
            livePrices: liveSnapshot.prices,
            timeframe: entryTF,
            activeProfileKey: settings.activeStrategyProfile.profileKey,
            regimeBySymbol: regimeBySymbol,
            providerBySymbol: providerBySymbol,
            enableTP2Target: settings.payload.enableTP2Target,
            now: postScanNow
        )
        await journalCoordinator.reconcileClosedCandlesByTimeframe(
            candlesByTimeframeAndSymbol: sanitizedClosedByTF,
            livePrices: liveSnapshot.prices,
            livePriceTimestamps: liveSnapshot.timestamps,
            now: postScanNow
        )
        guard !Task.isCancelled, generation == scanGeneration else { return }
        if capturedJournalCount > 0 {
            diagnosticLog.log(.info, category: .engine, message: "Auto-journal captured \(capturedJournalCount) new setup(s).")
        }
        acquireActivePositionsLiveFeed()

        self.activeTraps = scannedTraps
        self.signals = store.fetchSignals(limit: 150)
        self.outcomeRecords = store.fetchOutcomeRecords()
        self.tradeLedger = store.fetchTradeLedger(limit: 300)
        self.trapLogs = store.fetchTrapLogs(limit: 300)
        self.journalEntries = store.fetchJournalEntries(limit: 500)
        self.recomputeCalibration()
        self.recomputeCorrelations()
        self.lastScanDate = Date()

        let elapsed = Date().timeIntervalSince(scanStart)
        diagnosticLog.log(
            errors.isEmpty ? .info : .warn,
            category: isBackground ? .background : .engine,
            message: "Scan finished in \(String(format: "%.1fs", elapsed)) · \(scannedSignals.count) setups, \(scannedTraps.count) traps, \(errors.count) errors."
        )

        if !errors.isEmpty {
            self.lastScanError = errors.prefix(2).joined(separator: " • ")
        }
    }

    // MARK: - Permanent Signal Feed Deletion (Calibration Stats & Trade Ledger Preserved)

    public func deleteSignal(fingerprint: String) {
        recordDismissedFingerprints([fingerprint])
        store.deleteSignal(fingerprint: fingerprint)
        signals.removeAll { $0.fingerprint == fingerprint }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Deleted signal card \(fingerprint) (Calibration Stats preserved).")
    }

    public func deleteSignals(fingerprints: Set<String>) {
        guard !fingerprints.isEmpty else { return }
        recordDismissedFingerprints(fingerprints)
        store.deleteSignals(fingerprints: fingerprints)
        signals.removeAll { fingerprints.contains($0.fingerprint) }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Deleted \(fingerprints.count) selected signal card(s) (Calibration Stats preserved).")
    }

    public func deleteSignals(in category: SignalCategory) {
        let matching = Set(signals.filter { $0.category == category }.map(\.fingerprint))
        recordDismissedFingerprints(matching)
        store.deleteSignals(category: category)
        signals.removeAll { $0.category == category }
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared \(category.rawValue) tab (\(matching.count) cards; Calibration Stats preserved).")
    }

    public func deleteAllSignals() {
        recordDismissedFingerprints(Set(signals.map(\.fingerprint)))
        store.deleteAllSignals()
        signals = []
        recomputeCorrelations()
        diagnosticLog.log(.info, category: .engine, message: "Cleared all signal cards from Signals feed (Calibration Stats preserved).")
    }

    public func isSignalDismissed(_ fingerprint: String) -> Bool {
        dismissedSignalFingerprints.contains(fingerprint)
    }

    private func loadDismissedSignalFingerprints(now: TimeInterval = Date().timeIntervalSince1970) {
        guard let data = UserDefaults.standard.data(forKey: Self.dismissedSignalsDefaultsKey),
              let raw = try? JSONDecoder().decode([String: TimeInterval].self, from: data)
        else {
            dismissedSignalTimestamps = [:]
            dismissedSignalFingerprints = []
            return
        }
        let cutoff = now - Self.dismissedSignalTTLSeconds
        let fresh = raw.filter { $0.value.isFinite && $0.value >= cutoff }
        dismissedSignalTimestamps = fresh
        dismissedSignalFingerprints = Set(fresh.keys)
        if fresh.count != raw.count, let encoded = try? JSONEncoder().encode(fresh) {
            UserDefaults.standard.set(encoded, forKey: Self.dismissedSignalsDefaultsKey)
        }
    }

    private func recordDismissedFingerprints(_ fingerprints: Set<String>, now: TimeInterval = Date().timeIntervalSince1970) {
        guard !fingerprints.isEmpty else { return }
        let cutoff = now - Self.dismissedSignalTTLSeconds
        dismissedSignalTimestamps = dismissedSignalTimestamps.filter { $0.value.isFinite && $0.value >= cutoff }
        for fp in fingerprints {
            dismissedSignalTimestamps[fp] = now
        }
        dismissedSignalFingerprints = Set(dismissedSignalTimestamps.keys)
        if let encoded = try? JSONEncoder().encode(dismissedSignalTimestamps) {
            UserDefaults.standard.set(encoded, forKey: Self.dismissedSignalsDefaultsKey)
        }
    }

    // MARK: - Interactive News + Math Trade Evaluation

    public func evaluateNewsTrade(
        summary: NewsMarketSummary,
        symbol: String
    ) async -> NewsTradeEvaluation {
        guard let asset = WatchlistDefaults.descriptor(for: symbol) else {
            return NewsTradeEvaluation(
                symbol: symbol,
                newsBias: summary.headlineBias,
                verdict: .waitNoTrade,
                signal: nil,
                headlineSummary: "Symbol \(symbol) is not configured in Confluence watchlist.",
                alignmentNotes: [],
                requiredConfirmations: ["Select a supported watchlist asset."]
            )
        }

        let weights = computeAdaptiveStrategyWeights()
        let config = settings.buildEngineConfig(reliabilityWeights: weights)
        let entryTF = settings.payload.entryTimeframe
        let htfTF = config.htfTimeframe

        var entryCandles: [Candle] = []
        var htfCandles: [Candle] = []
        var providerName = "Cached Feed"

        do {
            if asset.marketClass == .crypto {
                async let eTask = cryptoRouter.fetchCandles(
                    asset: asset,
                    timeframe: entryTF,
                    primary: settings.payload.cryptoPrimaryExchange
                )
                async let hTask = cryptoRouter.fetchCandles(
                    asset: asset,
                    timeframe: htfTF,
                    primary: settings.payload.cryptoPrimaryExchange
                )
                let (eRes, hRes) = try await (eTask, hTask)
                entryCandles = eRes.candles
                htfCandles = hRes.candles
                providerName = eRes.providerName
            } else {
                async let eTask = tradFiRouter.fetchCandles(
                    asset: asset,
                    timeframe: entryTF,
                    preference: settings.payload.tradFiProviderPreference
                )
                async let hTask = tradFiRouter.fetchCandles(
                    asset: asset,
                    timeframe: htfTF,
                    preference: settings.payload.tradFiProviderPreference
                )
                let (eRes, hRes) = try await (eTask, hTask)
                entryCandles = eRes.candles
                htfCandles = hRes.candles
                providerName = eRes.providerName
            }
        } catch {
            // Honest fallback to last persisted signal candles if live feed rate-limits
            if let cachedSig = signals.first(where: { $0.symbol == asset.symbol && !$0.recentCandles.isEmpty }) {
                entryCandles = cachedSig.recentCandles
                providerName = "\(cachedSig.dataProvider) (Cached)"
            }
            diagnosticLog.log(.warn, category: .feed, message: "News analysis live candle fetch failed for \(symbol): \(error.localizedDescription)")
        }

        var okxSnap: OKXDerivativesSnapshot? = nil
        var cotRecords: [CFTCCOTRecord] = []
        if settings.payload.positioningFeedsEnabled {
            if let swapId = asset.okxSwapInstId {
                let oiPeriod = (entryTF == .d1) ? "1Dutc" : (entryTF == .h4 ? "4H" : "1H")
                okxSnap = try? await okxPositioning.fetchSnapshot(instId: swapId, period: oiPeriod)
            } else if let code = asset.cftcContractCode {
                cotRecords = (try? await cftcCOT.records(for: code)) ?? []
            }
        }

        var cryptoOrderFlowSnap: OrderFlowSnapshot? = nil
        if config.isOrderFlowEnabled && asset.marketClass == .crypto {
            cryptoOrderFlowSnap = await orderFlowAdapter.fetchSnapshot(
                symbol: asset.symbol,
                assetClass: .crypto,
                referenceSpotPrice: entryCandles.last?.close
            )
            if let snap = cryptoOrderFlowSnap {
                cachedOrderFlowBySymbol[asset.symbol] = snap
            }
        }

        let clockSkew = await http.estimatedClockSkewSeconds()
        let serverNow = Date().timeIntervalSince1970 + clockSkew

        let eval = NewsTradeAnalyzer.evaluateTrade(
            summary: summary,
            asset: asset,
            rawEntryCandles: entryCandles,
            rawHTFCandles: htfCandles,
            timeframe: entryTF,
            htfTimeframe: htfTF,
            okxDerivatives: okxSnap,
            cftcCOTRecords: cotRecords,
            calendarEvents: calendarEvents,
            breakingNews: breakingNews,
            fearGreed: fearGreed,
            config: config,
            dataProvider: providerName,
            serverNowEpochSeconds: serverNow,
            orderFlowSnapshot: cryptoOrderFlowSnap
        )

        if eval.verdict == .actionableSetup, let sig = eval.signal, sig.levels != nil {
            let newsSignal = store.upsertSignal(sig.withOrigin(.news))
            return NewsTradeEvaluation(
                symbol: eval.symbol,
                newsBias: eval.newsBias,
                verdict: eval.verdict,
                signal: newsSignal,
                headlineSummary: eval.headlineSummary,
                alignmentNotes: eval.alignmentNotes,
                requiredConfirmations: eval.requiredConfirmations
            )
        }
        return eval
    }

    // MARK: - Strategy Trade History & Trade Outcome Chart Replay

    public nonisolated static func buildReplayWindow(
        preEntryCandles: [Candle],
        subsequentCandles: [Candle],
        exitEpochSeconds: TimeInterval?,
        timeframe: Timeframe
    ) -> [Candle] {
        var byOpen: [Int: Candle] = [:]
        for bar in preEntryCandles where bar.isClosed {
            byOpen[Int(bar.openTimeEpochSeconds.rounded())] = bar
        }
        let maxClose: TimeInterval? = exitEpochSeconds.map { $0 + (timeframe.seconds * 12.0) }
        for bar in subsequentCandles where bar.isClosed {
            if let cap = maxClose, bar.closeTimeEpochSeconds > cap {
                continue
            }
            byOpen[Int(bar.openTimeEpochSeconds.rounded())] = bar
        }
        let sorted = byOpen.values.sorted { $0.openTimeEpochSeconds < $1.openTimeEpochSeconds }
        return Array(sorted.suffix(160))
    }

    /// Returns the exact strategy breakdown for `strategyId` under any `CalibrationFilterConfig`
    /// using the same journal-reconciled outcome pool as `Strategy Performance`.
    public func strategyBreakdown(
        forStrategyId strategyId: String,
        filter: CalibrationFilterConfig
    ) -> StrategyDiagnosticBreakdown? {
        let source = reconciledOutcomes.isEmpty ? outcomeRecords : reconciledOutcomes
        return PassiveOutcomeEvaluator.analyzeStrategyPerformance(records: source, filter: filter)
            .first { $0.strategyId == strategyId }
    }

    /// Returns recorded trades that included `strategyId`, merging journal-reconciled `SignalOutcomeRecord`,
    /// `TradeLedgerSnapshot`, automatic `TrackedJournalTrade`, and persisted `TradeSignal`.
    /// When `filter` is provided, strictly matches the exact `CalibrationFilterConfig` used by `Strategy Performance`.
    public func trades(
        forStrategyId strategyId: String,
        filter: CalibrationFilterConfig? = nil
    ) -> [StrategyTradeItem] {
        let signalsByFP = store.fetchSignalsByFingerprint(limit: 500)
        let outcomesByFP: [String: SignalOutcomeRecord] = outcomeBySignalId.isEmpty
            ? Dictionary(outcomeRecords.map { ($0.signalId, $0) }, uniquingKeysWith: { _, latest in latest })
            : outcomeBySignalId
        let ledgerByFP = Dictionary(tradeLedger.map { ($0.fingerprint, $0) }, uniquingKeysWith: { _, latest in latest })
        let journalById = Dictionary(
            journalCoordinator.allEntries.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let journalByCanonical = Dictionary(
            journalCoordinator.allEntries.map { (CanonicalSignalKey.make(for: $0), $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var fingerprints = Set<String>()
        for rec in outcomesByFP.values where rec.strategyIds.contains(strategyId) {
            fingerprints.insert(rec.signalId)
        }
        for entry in tradeLedger where entry.alignedStrategyIDs.contains(strategyId) {
            fingerprints.insert(entry.fingerprint)
        }
        for (fp, sig) in signalsByFP where sig.alignedStrategies.contains(where: { $0.id == strategyId }) && sig.levels != nil {
            fingerprints.insert(fp)
        }

        let canonicalKeyForLedger: (TradeLedgerSnapshot) -> String? = { ledger in
            let parts = ledger.fingerprint.split(separator: "|", omittingEmptySubsequences: false)
            guard parts.count == 5,
                  let cat = SignalCategory(rawValue: String(parts[2])),
                  let bucket = Int(parts[4])
            else { return nil }
            let closedBar = TimeInterval(bucket) * ledger.timeframe.seconds
            return CanonicalSignalKey.make(
                symbol: ledger.symbol,
                timeframe: ledger.timeframe,
                category: cat,
                direction: ledger.direction,
                closedBarEpochSeconds: closedBar
            )
        }

        var matchedCanonicalKeys = Set<String>()
        var matchedJournalIDs = Set<String>()
        var items: [StrategyTradeItem] = []

        for fp in fingerprints {
            let sig = signalsByFP[fp]
            let outcome = outcomesByFP[fp]
            let ledger = ledgerByFP[fp]
            let canonicalKey: String? = sig.map { CanonicalSignalKey.make(for: $0) }
                ?? outcome.flatMap { CanonicalSignalKey.make(for: $0) }
                ?? ledger.flatMap(canonicalKeyForLedger)
            let journal: TrackedJournalTrade? = journalById[fp]
                ?? canonicalKey.flatMap { journalByCanonical[$0] }
                ?? outcome.flatMap { out in
                    journalCoordinator.allEntries.first { CanonicalSignalKey.legacyMatches(outcome: out, trade: $0) }
                }

            if let cKey = canonicalKey {
                matchedCanonicalKeys.insert(cKey)
            }
            if let j = journal {
                matchedCanonicalKeys.insert(CanonicalSignalKey.make(for: j))
                matchedJournalIDs.insert(j.id)
            }

            let resolvedLevels: TradeLevels?
            if let sLevels = sig?.levels {
                resolvedLevels = sLevels
            } else if let l = ledger {
                let riskDist = abs(l.entryMid - l.stopLoss)
                let r1Dist = abs(l.tp1 - l.entryMid)
                let r2Dist = abs(l.tp2 - l.entryMid)
                let safeMid = max(l.entryMid, 1e-9)
                let safeRisk = max(riskDist, 1e-9)
                resolvedLevels = TradeLevels(
                    entryLow: l.entryLow,
                    entryHigh: l.entryHigh,
                    entryMid: l.entryMid,
                    stopLoss: l.stopLoss,
                    tp1: l.tp1,
                    tp2: l.tp2,
                    riskPercent: (riskDist / safeMid) * 100.0,
                    reward1Percent: (r1Dist / safeMid) * 100.0,
                    reward2Percent: (r2Dist / safeMid) * 100.0,
                    riskRewardRatio: r1Dist / safeRisk,
                    tp2RiskRewardRatio: r2Dist / safeRisk,
                    isTP2Enabled: abs(l.tp2 - l.tp1) > 1e-9
                )
            } else if let j = journal {
                let riskDist = abs(j.entryPrice - j.stopLoss)
                let r1Dist = abs(j.target1 - j.entryPrice)
                let r2Dist = abs(j.target2 - j.entryPrice)
                let safeMid = max(j.entryPrice, 1e-9)
                let safeRisk = max(riskDist, 1e-9)
                resolvedLevels = TradeLevels(
                    entryLow: j.entryZoneLow,
                    entryHigh: j.entryZoneHigh,
                    entryMid: j.entryPrice,
                    stopLoss: j.stopLoss,
                    tp1: j.target1,
                    tp2: j.target2,
                    riskPercent: (riskDist / safeMid) * 100.0,
                    reward1Percent: (r1Dist / safeMid) * 100.0,
                    reward2Percent: (r2Dist / safeMid) * 100.0,
                    riskRewardRatio: r1Dist / safeRisk,
                    tp2RiskRewardRatio: r2Dist / safeRisk,
                    isTP2Enabled: j.isTP2Enabled
                )
            } else {
                resolvedLevels = nil
            }

            guard let levels = resolvedLevels else { continue }

            let status: TradeLedgerStatus
            if let out = outcome {
                switch out.status {
                case .hitTP2: status = .tp2Win
                case .hitTP1: status = .tp1Win
                case .hitSL: status = .slLoss
                case .expired: status = .expired
                case .notFilled: status = .notFilled
                case .invalidated: status = .invalidated
                case .open: status = .open
                case .pending: status = .pending
                }
            } else if let l = ledger {
                status = l.status
            } else if let j = journal {
                switch j.status {
                case .winTP2: status = .tp2Win
                case .winTP1, .winTrackingTP2: status = .tp1Win
                case .loss: status = .slLoss
                case .expired: status = .expired
                case .live: status = .open
                case .pending: status = .pending
                }
            } else {
                status = .pending
            }

            let symbol = sig?.symbol ?? ledger?.symbol ?? outcome?.symbol ?? journal?.symbol ?? ""
            guard !symbol.isEmpty else { continue }
            let marketClass = sig?.marketClass ?? ledger?.marketClass ?? outcome?.marketClass ?? journal?.assetClass ?? .crypto
            let timeframe = sig?.timeframe ?? ledger?.timeframe ?? outcome?.timeframe ?? journal?.timeframe ?? .h1
            let direction = sig?.direction ?? ledger?.direction ?? outcome?.direction ?? journal?.direction ?? .neutral
            let conf = sig?.confidencePercent
                ?? ledger?.confidencePercent
                ?? journal?.score
                ?? ((outcome?.predictedProbability ?? 0.7) * 100.0)
            let category: SignalCategory = sig?.category
                ?? outcome?.category
                ?? journal.map { CanonicalSignalKey.category(for: $0.section) }
                ?? (conf >= 70.0 ? .strongSignal : .weakSignal)

            if let activeFilter = filter {
                if let out = outcome {
                    guard activeFilter.matchesRecord(out) else { continue }
                } else {
                    guard activeFilter.matchesCategory(category) else { continue }
                    if activeFilter.minimumConfidencePercent > 0 && conf + 1e-6 < activeFilter.minimumConfidencePercent {
                        continue
                    }
                    if activeFilter.minimumRiskReward > 0 && levels.riskRewardRatio + 1e-6 < activeFilter.minimumRiskReward {
                        continue
                    }
                }
            }

            let netR = outcome?.rMultiple ?? ledger?.netRMultiple ?? journal?.realizedR ?? 0.0
            let provider = sig?.dataProvider ?? ledger?.dataProvider ?? outcome?.dataProvider ?? journal?.forensics?.dataProvider ?? "Live Feed"
            let entryEpoch = sig?.barCloseEpochSeconds
                ?? outcome?.entryBarCloseEpochSeconds
                ?? journal.map { $0.signalBarTimestamp + $0.timeframe.seconds }
                ?? ledger?.createdAt.timeIntervalSince1970
                ?? Date().timeIntervalSince1970
            let exitEpoch = outcome?.resolvedAtEpochSeconds ?? ledger?.exitedAt?.timeIntervalSince1970 ?? journal?.closedAt
            let stratIDs = sig?.alignedStrategies.map(\.id)
                ?? ledger?.alignedStrategyIDs
                ?? outcome?.strategyIds
                ?? journal?.matchedStrategyIDs
                ?? [strategyId]

            items.append(StrategyTradeItem(
                fingerprint: fp,
                symbol: symbol,
                displayName: sig?.displayName ?? WatchlistDefaults.descriptor(for: symbol)?.displayName ?? symbol,
                marketClass: marketClass,
                timeframe: timeframe,
                direction: direction,
                category: category,
                confidencePercent: conf,
                levels: levels,
                status: status,
                netRMultiple: netR,
                dataProvider: provider,
                entryEpochSeconds: entryEpoch,
                exitEpochSeconds: exitEpoch,
                alignedStrategyIDs: stratIDs,
                sourceSignal: sig
            ))
        }

        // Append genuine journal-only fallback rows (never duplicating entries already matched above)
        for entry in journalCoordinator.allEntries where !entry.isLookaheadQuarantined && entry.matchedStrategyIDs.contains(strategyId) {
            let cKey = CanonicalSignalKey.make(for: entry)
            if matchedJournalIDs.contains(entry.id) || matchedCanonicalKeys.contains(cKey) || fingerprints.contains(entry.id) {
                continue
            }
            matchedJournalIDs.insert(entry.id)
            matchedCanonicalKeys.insert(cKey)

            guard !entry.symbol.isEmpty else { continue }
            let riskDist = abs(entry.entryPrice - entry.stopLoss)
            let r1Dist = abs(entry.target1 - entry.entryPrice)
            let r2Dist = abs(entry.target2 - entry.entryPrice)
            let safeMid = max(entry.entryPrice, 1e-9)
            let safeRisk = max(riskDist, 1e-9)
            let levels = TradeLevels(
                entryLow: entry.entryZoneLow,
                entryHigh: entry.entryZoneHigh,
                entryMid: entry.entryPrice,
                stopLoss: entry.stopLoss,
                tp1: entry.target1,
                tp2: entry.target2,
                riskPercent: (riskDist / safeMid) * 100.0,
                reward1Percent: (r1Dist / safeMid) * 100.0,
                reward2Percent: (r2Dist / safeMid) * 100.0,
                riskRewardRatio: r1Dist / safeRisk,
                tp2RiskRewardRatio: r2Dist / safeRisk,
                isTP2Enabled: entry.isTP2Enabled
            )

            let status: TradeLedgerStatus
            switch entry.status {
            case .winTP2: status = .tp2Win
            case .winTP1, .winTrackingTP2: status = .tp1Win
            case .loss: status = .slLoss
            case .expired: status = .expired
            case .live: status = .open
            case .pending: status = .pending
            }

            let category = CanonicalSignalKey.category(for: entry.section)
            if let activeFilter = filter {
                guard activeFilter.matchesCategory(category) else { continue }
                if activeFilter.minimumConfidencePercent > 0 && entry.score + 1e-6 < activeFilter.minimumConfidencePercent {
                    continue
                }
                if activeFilter.minimumRiskReward > 0 && levels.riskRewardRatio + 1e-6 < activeFilter.minimumRiskReward {
                    continue
                }
                let isLegacyImmediateFill = entry.forensics?.fillTriggerType == "legacy_immediate_fill"
                    || ((entry.status.isCountedWin || entry.status.isCountedLoss) && entry.filledAt == nil)
                if activeFilter.excludeLegacyImmediateFill && isLegacyImmediateFill {
                    continue
                }
                if status == .notFilled || status == .expired || status == .invalidated {
                    continue
                }
            }

            items.append(StrategyTradeItem(
                fingerprint: entry.id,
                symbol: entry.symbol,
                displayName: WatchlistDefaults.descriptor(for: entry.symbol)?.displayName ?? entry.symbol,
                marketClass: entry.assetClass,
                timeframe: entry.timeframe,
                direction: entry.direction,
                category: category,
                confidencePercent: entry.score,
                levels: levels,
                status: status,
                netRMultiple: entry.realizedR ?? 0.0,
                dataProvider: entry.forensics?.dataProvider ?? "Live Feed",
                entryEpochSeconds: entry.signalBarTimestamp + entry.timeframe.seconds,
                exitEpochSeconds: entry.closedAt,
                alignedStrategyIDs: entry.matchedStrategyIDs.isEmpty ? [strategyId] : entry.matchedStrategyIDs,
                sourceSignal: nil
            ))
        }

        return items.sorted { $0.entryEpochSeconds > $1.entryEpochSeconds }
    }

    /// Loads cached replay candles (Entry -> Exit) or fetches & merges a live historical window on demand.
    public func loadTradeReplayContext(for trade: StrategyTradeItem) async -> TradeReplayContext {
        if let cached = store.fetchReplayCandles(fingerprint: trade.fingerprint) {
            let hasExitCoverage: Bool
            if let exitTS = trade.exitEpochSeconds {
                hasExitCoverage = cached.candles.contains { $0.closeTimeEpochSeconds >= exitTS - trade.timeframe.seconds }
            } else {
                hasExitCoverage = true
            }
            if hasExitCoverage && cached.candles.count >= 10 {
                return TradeReplayContext(trade: trade, initialCandles: cached.candles, providerName: cached.providerName)
            }
        }

        let preEntry = trade.sourceSignal?.recentCandles ?? []
        if let fetched = try? await fetchChartCandles(
            symbol: trade.symbol,
            timeframe: trade.timeframe
        ) {
            let merged = Self.buildReplayWindow(
                preEntryCandles: preEntry,
                subsequentCandles: fetched.candles,
                exitEpochSeconds: trade.exitEpochSeconds,
                timeframe: trade.timeframe
            )
            if !merged.isEmpty {
                store.saveReplayCandles(
                    fingerprint: trade.fingerprint,
                    symbol: trade.symbol,
                    timeframe: trade.timeframe,
                    providerName: fetched.providerName,
                    candles: merged
                )
                return TradeReplayContext(trade: trade, initialCandles: merged, providerName: fetched.providerName)
            }
        }

        return TradeReplayContext(
            trade: trade,
            initialCandles: ConfluenceDataStore.deduplicateAndSortCandles(preEntry),
            providerName: trade.dataProvider
        )
    }

    /// Builds a `TradeReplayContext` directly from a `TrackedJournalTrade` so users can open
    /// Chart / Replay straight from any Journal card.
    public func loadTradeReplayContext(for entry: TrackedJournalTrade) async -> TradeReplayContext {
        let riskDist = max(abs(entry.anchorEntryPrice - entry.stopLoss), 1e-9)
        let riskPct = entry.anchorEntryPrice > 0 ? (riskDist / entry.anchorEntryPrice) * 100.0 : 0
        let reward1Dist = abs(entry.target1 - entry.anchorEntryPrice)
        let reward2Dist = abs(entry.target2 - entry.anchorEntryPrice)
        let levels = TradeLevels(
            entryLow: entry.entryZoneLow,
            entryHigh: entry.entryZoneHigh,
            entryMid: entry.anchorEntryPrice,
            stopLoss: entry.stopLoss,
            tp1: entry.target1,
            tp2: entry.target2,
            riskPercent: riskPct,
            reward1Percent: entry.anchorEntryPrice > 0 ? (reward1Dist / entry.anchorEntryPrice) * 100.0 : 0,
            reward2Percent: entry.anchorEntryPrice > 0 ? (reward2Dist / entry.anchorEntryPrice) * 100.0 : 0,
            riskRewardRatio: reward1Dist / riskDist,
            tp2RiskRewardRatio: reward2Dist / riskDist,
            isTP2Enabled: entry.hasDistinctTP2
        )
        let ledgerStatus: TradeLedgerStatus = {
            switch entry.status {
            case .pending: return .pending
            case .live: return .open
            case .winTrackingTP2, .winTP1: return .tp1Win
            case .winTP2: return .tp2Win
            case .loss: return .slLoss
            case .expired: return .expired
            }
        }()
        let category: SignalCategory = {
            switch entry.section {
            case .strongSignals: return .strongSignal
            case .weakAndFiltered: return .weakSignal
            case .trapAlerts: return .trapAlert
            }
        }()
        let displayName = WatchlistDefaults.descriptor(for: entry.symbol)?.displayName ?? entry.symbol
        let matchedSignal = signals.first(where: { $0.fingerprint == entry.id })
        let item = StrategyTradeItem(
            fingerprint: entry.id,
            symbol: entry.symbol,
            displayName: displayName,
            marketClass: entry.assetClass,
            timeframe: entry.timeframe,
            direction: entry.direction,
            category: category,
            confidencePercent: entry.score,
            levels: levels,
            status: ledgerStatus,
            netRMultiple: entry.realizedR ?? entry.liveRMultiple,
            dataProvider: entry.forensics?.dataProvider ?? "Confluence",
            entryEpochSeconds: entry.filledAt ?? entry.signalBarTimestamp,
            exitEpochSeconds: entry.closedAt,
            alignedStrategyIDs: entry.matchedStrategyIDs,
            sourceSignal: matchedSignal
        )
        return await loadTradeReplayContext(for: item)
    }

    // MARK: - Live In-Chart Timeframe Switcher (Automatic Routing)

    public func fetchChartCandles(
        symbol: String,
        timeframe: Timeframe,
        limit: Int = 500,
        endTimeEpochSeconds: TimeInterval? = nil
    ) async throws -> OHLCVFetchResult {
        guard let asset = WatchlistDefaults.descriptor(for: symbol) else {
            throw NetworkAdapterError.decodingFailed("Unknown symbol \(symbol)")
        }
        let logHook: ProviderLogHook = { [weak self] sev, cat, msg in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.diagnosticLog.log(
                    DiagnosticSeverity(rawValue: sev) ?? .info,
                    category: DiagnosticCategory(rawValue: cat) ?? .feed,
                    message: "[Chart] \(msg)"
                )
            }
        }

        let res: OHLCVFetchResult
        if asset.marketClass == .crypto {
            res = try await cryptoRouter.fetchCandles(
                asset: asset,
                timeframe: timeframe,
                limit: limit,
                endTimeEpochSeconds: endTimeEpochSeconds,
                primary: settings.payload.cryptoPrimaryExchange,
                onLog: logHook
            )
        } else {
            res = try await tradFiRouter.fetchCandles(
                asset: asset,
                timeframe: timeframe,
                preference: settings.payload.tradFiProviderPreference,
                limit: limit,
                endTimeEpochSeconds: endTimeEpochSeconds,
                onLog: logHook
            )
        }

        try Task.checkCancellation()
        let clockSkew = await http.estimatedClockSkewSeconds()
        let serverNow = Date().timeIntervalSince1970 + clockSkew
        let rawChartCandles = res.candles
        let chartProvider = res.providerName
        let sanitized = await Task.detached(priority: .userInitiated) {
            CandleHygieneEngine.sanitize(
                rawCandles: rawChartCandles,
                symbol: asset.symbol,
                marketClass: asset.marketClass,
                timeframe: timeframe,
                providerName: chartProvider,
                serverNowEpochSeconds: serverNow,
                clockSkewSeconds: clockSkew,
                enforceMinimumBars: false,
                asset: asset
            )
        }.value
        try Task.checkCancellation()

        if let latestClose = sanitized.candles.last?.close, endTimeEpochSeconds == nil {
            livePriceService.seedReferenceClose(latestClose, for: asset.symbol)
        }

        recordFeedHealth(
            key: "ohlcv_\(res.providerName)",
            displayName: "OHLCV · \(res.providerName)",
            success: true,
            didFallback: res.didFallback,
            latencyMs: res.latencyMs,
            detail: "Chart \(symbol) \(timeframe.displayLabel) · \(sanitized.candles.count) closed bars",
            droppedFormingBars: sanitized.report.droppedOpenBars,
            closedBarCount: sanitized.candles.count,
            lastBarEpochSeconds: sanitized.candles.last?.closeTimeEpochSeconds
        )

        diagnosticLog.log(
            .info,
            category: .feed,
            message: "Chart loaded \(symbol) \(timeframe.displayLabel) via \(res.providerName) (\(sanitized.candles.count) closed bars)."
        )

        return OHLCVFetchResult(
            candles: sanitized.candles,
            providerName: res.providerName,
            latencyMs: res.latencyMs,
            proxySymbolUsed: res.proxySymbolUsed,
            serverDateEpochSeconds: res.serverDateEpochSeconds,
            didFallback: res.didFallback
        )
    }

    // MARK: - Feed Health & Positioning Refresh

    public func refreshCOTManually() async {
        try? await cftcCOT.refreshAllTrackedContracts()
    }

    public func runFeedHealthCheck() async {
        guard !isCheckingHealth else { return }
        isCheckingHealth = true
        defer { isCheckingHealth = false }

        let btc = WatchlistDefaults.descriptor(for: "BTC/USDT")!
        let gold = WatchlistDefaults.descriptor(for: "XAU/USD")!

        // 1. Crypto OHLCV
        do {
            let res = try await cryptoRouter.fetchCandles(
                asset: btc,
                timeframe: .h1,
                limit: 10,
                primary: settings.payload.cryptoPrimaryExchange
            )
            recordFeedHealth(
                key: "health_crypto",
                displayName: "Crypto OHLCV (\(res.providerName))",
                success: true,
                didFallback: res.didFallback,
                latencyMs: res.latencyMs,
                detail: "\(res.candles.count) bars",
                closedBarCount: res.candles.count,
                lastBarEpochSeconds: res.candles.last?.closeTimeEpochSeconds
            )
        } catch {
            recordFeedHealth(
                key: "health_crypto",
                displayName: "Crypto OHLCV",
                success: false,
                latencyMs: 0,
                detail: error.localizedDescription,
                errorText: error.localizedDescription
            )
        }

        // 2. FX / Gold / Equities OHLCV
        do {
            let res = try await tradFiRouter.fetchCandles(
                asset: gold,
                timeframe: .h1,
                preference: settings.payload.tradFiProviderPreference
            )
            recordFeedHealth(
                key: "health_tradfi",
                displayName: "Metals/FX/Stocks (\(res.providerName))",
                success: true,
                didFallback: res.didFallback,
                latencyMs: res.latencyMs,
                detail: "\(res.candles.count) bars",
                closedBarCount: res.candles.count,
                lastBarEpochSeconds: res.candles.last?.closeTimeEpochSeconds
            )
        } catch {
            recordFeedHealth(
                key: "health_tradfi",
                displayName: "Metals/FX/Stocks OHLCV",
                success: false,
                latencyMs: 0,
                detail: error.localizedDescription,
                errorText: error.localizedDescription
            )
        }

        // 3. OKX Derivatives Positioning
        let okxStart = Date()
        do {
            let snap = try await okxPositioning.fetchSnapshot(instId: "BTC-USDT-SWAP", period: "1H", forceRefresh: true)
            let ms = Date().timeIntervalSince(okxStart) * 1000
            recordFeedHealth(
                key: "health_okx",
                displayName: "OKX Funding & OI",
                success: true,
                latencyMs: ms,
                detail: "Funding \(String(format: "%.4f%%", snap.currentFundingRate * 100))"
            )
        } catch {
            recordFeedHealth(
                key: "health_okx",
                displayName: "OKX Funding & OI",
                success: false,
                latencyMs: 0,
                detail: error.localizedDescription,
                errorText: error.localizedDescription
            )
        }

        // 4. CFTC COT Socrata JSON
        let cotStart = Date()
        do {
            let recs = try await cftcCOT.records(for: "088691", forceRefresh: true)
            let ms = Date().timeIntervalSince(cotStart) * 1000
            recordFeedHealth(
                key: "health_cot",
                displayName: "CFTC COT Socrata JSON",
                success: !recs.isEmpty,
                latencyMs: ms,
                detail: "\(recs.count) weekly reports",
                errorText: recs.isEmpty ? "0 weekly reports" : nil
            )
        } catch {
            recordFeedHealth(
                key: "health_cot",
                displayName: "CFTC COT Socrata JSON",
                success: false,
                latencyMs: 0,
                detail: error.localizedDescription,
                errorText: error.localizedDescription
            )
        }

        // 5. Economic Calendar
        let calStart = Date()
        let cal = await calendarService.fetchCalendarEvents(minimumImportance: .medium)
        let calMs = Date().timeIntervalSince(calStart) * 1000
        recordFeedHealth(
            key: "calendar",
            displayName: "Economic Calendar (\(cal.sourceLabel))",
            success: !cal.events.isEmpty,
            latencyMs: calMs,
            detail: "\(cal.events.count) events",
            errorText: cal.events.isEmpty ? "No events returned" : nil
        )

        // 6. Breaking News Radar
        let newsStart = Date()
        let finnhubKey = await KeychainStore.shared.read(.finnhubAPIKey)
        let news = await newsService.fetchNewsAndSentiment(finnhubAPIKey: finnhubKey)
        let newsMs = Date().timeIntervalSince(newsStart) * 1000
        recordFeedHealth(
            key: "news",
            displayName: "Breaking News & Sentiment",
            success: !news.items.isEmpty,
            latencyMs: newsMs,
            detail: "\(news.items.count) headlines",
            errorText: news.items.isEmpty ? "No headlines returned" : nil
        )

        diagnosticLog.log(.info, category: .feed, message: "Feed health check completed: \(feedHealthResults.filter(\.healthy).count)/\(feedHealthResults.count) healthy.")
    }

    // MARK: - Arrival Feedback & Persistent Notification Sync

    private func dispatchArrivalFeedback(for signal: TradeSignal, isBackground: Bool) async {
        let title: String
        if signal.category == .trapAlert, let td = signal.trapDirection {
            title = "\(td.rawValue) · \(signal.symbol)"
        } else {
            title = "\(signal.direction.rawValue.uppercased()) \(signal.symbol) · Score \(Int(signal.confidencePercent.rounded()))"
        }

        let item = NotificationItemSnapshot(
            id: "confluence.signal.\(signal.fingerprint)",
            createdAt: Date(timeIntervalSince1970: signal.generatedAtEpochSeconds),
            type: (signal.category == .trapAlert) ? .trapAlert : .strongSignal,
            title: title,
            subtitle: signal.psychologyReport.whatHappened,
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            timeframe: signal.timeframe,
            direction: signal.direction,
            confidence: signal.confidencePercent,
            signalFingerprint: signal.fingerprint,
            isRead: false
        )
        recordNotification(item)

        let decision = AlertRuleEvaluator.evaluateSignalAlert(
            signal: signal,
            globalMinScore: settings.payload.minimumConfidencePercent,
            rules: settings.payload.alertRules
        )
        guard decision.allowAnyDelivery else {
            if let reason = decision.suppressedReason {
                diagnosticLog.log(.info, category: .notification, message: "Suppressed alert for \(signal.symbol): \(reason)")
            }
            return
        }

        if isBackground {
            if decision.allowPush {
                await PreNewsNotificationScheduler.shared.postSignalNotification(signal, settings: settings.payload)
            }
        } else {
            if decision.allowBanner {
                let bannerKind: AlertBannerKind = (signal.category == .trapAlert) ? .trapAlert : .strongSignal(signal.direction)
                self.activeBanner = FloatingAlertBanner(
                    kind: bannerKind,
                    title: title,
                    subtitle: signal.psychologyReport.whatHappened,
                    targetSignalId: signal.fingerprint
                )
            }

            if decision.allowSound {
                let audioKind: AlertAudioKind = (signal.category == .trapAlert)
                    ? .trapWarning
                    : .tradeSignal(settings.payload.soundPreset)
                let soundAllowed = (signal.category == .trapAlert)
                    ? (settings.payload.inAppSignalSoundEnabled && settings.payload.trapAlertSoundEnabled)
                    : settings.payload.inAppSignalSoundEnabled

                SignalSoundEngine.shared.playAlert(
                    kind: audioKind,
                    soundEnabled: soundAllowed,
                    hapticsEnabled: settings.payload.hapticsEnabled
                )
            }
        }
    }

    // MARK: - BGAppRefreshTask Registration & Scheduling

    public func registerBackgroundTask() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.backgroundTaskIdentifier, using: nil) { [weak self] task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let guardBox = BGTaskCompletionGuard(task: refreshTask)
            let work = Task { @MainActor [weak self] in
                guard let self else {
                    guardBox.completeOnce(success: false)
                    return
                }
                self.scheduleNextBackgroundRefresh()
                self.activeScanTask?.cancel()
                self.scanGeneration &+= 1
                self.isScanning = false
                let bgScanTask: Task<Void, Never> = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.scanAllMarkets(isBackground: true)
                }
                self.activeScanTask = bgScanTask
                await withTaskCancellationHandler {
                    await bgScanTask.value
                } onCancel: {
                    bgScanTask.cancel()
                }
                guardBox.completeOnce(success: !Task.isCancelled)
            }
            refreshTask.expirationHandler = {
                work.cancel()
                guardBox.completeOnce(success: false)
            }
        }
    }

    public func scheduleNextBackgroundRefresh() {
        guard settings.payload.backgroundRefreshEnabled else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.backgroundTaskIdentifier)
            return
        }
        let req = BGAppRefreshTaskRequest(identifier: Self.backgroundTaskIdentifier)
        let interval = TimeInterval(max(15, settings.payload.backgroundRefreshIntervalMinutes) * 60)
        req.earliestBeginDate = Date(timeIntervalSinceNow: interval)
        try? BGTaskScheduler.shared.submit(req)
    }
}

private final class BGTaskCompletionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private let task: BGAppRefreshTask
    private var completed = false

    init(task: BGAppRefreshTask) {
        self.task = task
    }

    func completeOnce(success: Bool) {
        lock.lock()
        defer { lock.unlock() }
        guard !completed else { return }
        completed = true
        task.setTaskCompleted(success: success)
    }
}
